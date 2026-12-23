//! Dual-track live audio capture for desktop meetings (microphone + system audio).
//!
//! - **Microphone (`channel: "microphone"`, L channel)**: the chosen one, or the
//!   system's own, via `cpal`.
//! - **System audio (`channel: "system"`, R channel)**:
//!   - **Windows**: WASAPI loopback via `cpal 0.18` (`default_output_device()` ->
//!     `default_output_config()` -> `build_input_stream`, which transparently sets
//!     `AUDCLNT_STREAMFLAGS_LOOPBACK`).
//!   - **Linux**: checks `cpal` input devices for a `.monitor` / `monitor of` source,
//!     then falls back cleanly to `pw-record` (PipeWire native sink monitor) and
//!     `parec` (PulseAudio / `pipewire-pulse` `@DEFAULT_MONITOR@`) raw s16le PCM
//!     streams on stdout so Ubuntu PipeWire works out of the box.
//!   - If system audio is unavailable or fails mid-recording, a `MeetingGap` is
//!     logged and the right channel is filled with silence without ever blocking
//!     microphone capture.

use super::aligner::{ChannelClock, DualChannelAligner, StreamResampler, DEFAULT_JITTER_FRAMES};
use super::format::{
    MeetingChannel, MeetingEndReason, MeetingGap, MeetingGapReason, MeetingInterval,
    SystemAudioSummary, MEETING_SAMPLE_RATE,
};
use super::writer::{MeetingWriter, WriterError};
use crate::adapters::microphone::{self, Closed, Hearing};
use cpal::traits::{DeviceTrait, HostTrait, StreamTrait};
use cpal::{FromSample, SampleFormat, SizedSample, I24, U24};
use std::collections::{BTreeMap, BTreeSet, VecDeque};
use std::path::Path;
use std::sync::atomic::{AtomicU64, AtomicUsize, Ordering};
use std::sync::{mpsc, Arc, Mutex, MutexGuard, OnceLock};
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant};

/// Above this amplitude counts as real audio rather than line noise, matching
/// `MeetingCapture.audibleThreshold` on macOS.
pub const AUDIBLE_THRESHOLD: f32 = 0.0005;

/// Errors that prevent a meeting recording from starting.
#[derive(Debug)]
pub enum MeetingCaptureError {
    NoMicrophone,
    PermissionDenied,
    AudioConfig(String),
    AudioStart(String),
    Writer(WriterError),
}

impl std::fmt::Display for MeetingCaptureError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            MeetingCaptureError::NoMicrophone => write!(
                f,
                "No microphone is available. Check that one is connected and allowed."
            ),
            MeetingCaptureError::PermissionDenied => {
                write!(f, "Allow Ramble to use the microphone in system settings.")
            }
            MeetingCaptureError::AudioConfig(detail) => {
                write!(f, "Audio capture could not be configured: {detail}")
            }
            MeetingCaptureError::AudioStart(detail) => {
                write!(f, "Audio capture could not be started: {detail}")
            }
            MeetingCaptureError::Writer(err) => write!(f, "Recording file error: {err}"),
        }
    }
}

impl std::error::Error for MeetingCaptureError {}

impl MeetingCaptureError {
    fn from_cpal(error: cpal::Error, stage: fn(String) -> Self) -> Self {
        if error.kind() == cpal::ErrorKind::PermissionDenied
            || error
                .message()
                .is_some_and(|msg| msg.ends_with("(os error -2147024891)"))
        {
            return Self::PermissionDenied;
        }
        stage(error.to_string())
    }
}

impl From<Closed> for MeetingCaptureError {
    fn from(closed: Closed) -> Self {
        match closed {
            Closed::NoDevice => Self::NoMicrophone,
            Closed::Configuration(error) => Self::from_cpal(error, Self::AudioConfig),
            Closed::Start(error) => Self::from_cpal(error, Self::AudioStart),
        }
    }
}

/// Summary produced when live dual-track capture stops cleanly.
#[derive(Debug, Clone)]
pub struct CaptureSummary {
    pub frame_count: usize,
    pub duration: f64,
    pub microphone_device_name: Option<String>,
    pub microphone_ever_delivered_audio: bool,
    pub system_audio: SystemAudioSummary,
    pub gaps: Vec<MeetingGap>,
    /// In seconds since it began, earlier pauses counted, as the Mac writes
    /// them. The sound knows nothing of them.
    pub pauses: Vec<MeetingInterval>,
    pub end_reason: MeetingEndReason,
}

/// Messages sent from capture threads into the single serial pipeline thread.
enum PipelineMessage {
    Block {
        channel: MeetingChannel,
        elapsed: Duration,
        samples_16k: Vec<f32>,
    },
    ChannelDown {
        channel: MeetingChannel,
        reason: MeetingGapReason,
    },
    /// Both sources are closed. Write what waits for the other side, and answer
    /// how long the recording is: there it goes on.
    Pause {
        settled: mpsc::Sender<usize>,
    },
    Stop {
        requested_reason: MeetingEndReason,
    },
}

/// The time of a recording. It has none between a pause and the first sound
/// after it, so the sound after a pause stands right behind the sound before it,
/// and on both sides at once: there is one clock for the two.
struct Clock {
    /// What was recorded before the sources were opened this time.
    before: Duration,
    /// When the first sound since then came, from whichever side.
    since: OnceLock<Instant>,
}

impl Clock {
    fn after(frames: usize) -> Arc<Self> {
        let nanoseconds = frames as u64 * 1_000_000_000 / u64::from(MEETING_SAMPLE_RATE);
        Arc::new(Clock {
            before: Duration::from_nanos(nanoseconds),
            since: OnceLock::new(),
        })
    }

    /// Run from `at` on, if no sound has come before.
    fn run_from(&self, at: Instant) {
        let _ = self.since.set(at);
    }

    fn at(&self, moment: Instant) -> Duration {
        let since = self.since.get();
        self.before + since.map_or(Duration::ZERO, |since| moment.duration_since(*since))
    }

    fn now(&self) -> Duration {
        self.at(Instant::now())
    }
}

/// Where one source puts what it hears, from its own thread.
#[derive(Clone)]
struct Timeline {
    clock: Arc<Clock>,
    tx: mpsc::Sender<PipelineMessage>,
    door: Arc<Mutex<Door>>,
    hearing: Arc<Hearing>,
}

enum Door {
    /// Nobody knows yet whether this microphone is the one: what it has heard,
    /// and when.
    Waiting(Vec<(Instant, Vec<f32>)>),
    Open,
    /// One that hangs can still say a word after it was closed, and that must
    /// not land in what is recorded then.
    Closed,
}

impl Timeline {
    fn new(clock: Arc<Clock>, tx: mpsc::Sender<PipelineMessage>) -> Self {
        Timeline {
            clock,
            tx,
            door: Arc::new(Mutex::new(Door::Open)),
            hearing: Arc::default(),
        }
    }

    /// The same for another source.
    fn behind(&self, door: Door) -> Self {
        Timeline {
            door: Arc::new(Mutex::new(door)),
            hearing: Arc::default(),
            ..self.clone()
        }
    }

    fn hear(&self, channel: MeetingChannel, samples_16k: Vec<f32>) {
        self.hearing.heard();
        let at = Instant::now();
        match &mut *self.door() {
            _ if samples_16k.is_empty() => {}
            Door::Waiting(heard) => heard.push((at, samples_16k)),
            Door::Open => self.send(channel, at, samples_16k),
            Door::Closed => {}
        }
    }

    fn lose(&self, channel: MeetingChannel, reason: MeetingGapReason) {
        if !matches!(*self.door(), Door::Closed) {
            let _ = self
                .tx
                .send(PipelineMessage::ChannelDown { channel, reason });
        }
    }

    /// Nothing more comes from it, and nobody else would say so.
    #[cfg(target_os = "linux")]
    fn end(&self, channel: MeetingChannel, reason: MeetingGapReason) {
        self.hearing.failed(cpal::ErrorKind::DeviceNotAvailable);
        self.lose(channel, reason);
    }

    /// This one is heard, with what it said while it waited.
    fn open(&self, channel: MeetingChannel) {
        let mut door = self.door();
        if let Door::Waiting(heard) = std::mem::replace(&mut *door, Door::Open) {
            for (at, samples_16k) in heard {
                self.send(channel, at, samples_16k);
            }
        }
    }

    fn close(&self) {
        *self.door() = Door::Closed;
    }

    fn send(&self, channel: MeetingChannel, at: Instant, samples_16k: Vec<f32>) {
        self.clock.run_from(at);
        let _ = self.tx.send(PipelineMessage::Block {
            channel,
            elapsed: self.clock.at(at),
            samples_16k,
        });
    }

    fn door(&self) -> MutexGuard<'_, Door> {
        self.door.lock().unwrap_or_else(|p| p.into_inner())
    }
}

/// How loud each side is now, written by the pipeline and read without waiting.
struct Levels {
    began: Instant,
    /// The level as the bits of a float, and above it when it was measured, in
    /// milliseconds.
    sides: [AtomicU64; 2],
}

impl Levels {
    /// A side that says nothing for so long is silent: Windows sends no sound at
    /// all while the computer plays none.
    const FRESH_MS: u64 = 300;

    fn new() -> Self {
        Levels {
            began: Instant::now(),
            sides: Default::default(),
        }
    }

    fn time(&self) -> u64 {
        self.began.elapsed().as_millis() as u64
    }

    fn note(&self, channel: MeetingChannel, level: f32, at_ms: u64) {
        let both = at_ms << 32 | u64::from(level.to_bits());
        self.sides[channel.channel_index()].store(both, Ordering::Relaxed);
    }

    /// The louder of the two sides.
    fn louder(&self, now_ms: u64) -> f32 {
        let level = |side: &AtomicU64| {
            let both = side.load(Ordering::Relaxed);
            let is_fresh = now_ms.saturating_sub(both >> 32) < Self::FRESH_MS;
            if is_fresh {
                f32::from_bits(both as u32)
            } else {
                0.0
            }
        };
        self.sides.iter().map(level).fold(0.0, f32::max)
    }
}

/// The last twelfth of a second of one side, and how loud it is: from 0 at
/// -50 dBFS, a quiet room, to 1 at -15, as the take block draws a voice.
#[derive(Default)]
struct Meter(VecDeque<f32>);

impl Meter {
    const WINDOW: usize = MEETING_SAMPLE_RATE as usize / 12;

    fn hear(&mut self, samples: &[f32]) -> f32 {
        self.0
            .extend(&samples[samples.len().saturating_sub(Self::WINDOW)..]);
        let too_many = self.0.len().saturating_sub(Self::WINDOW);
        self.0.drain(..too_many);
        let power = self.0.iter().map(|sample| sample * sample).sum::<f32>();
        let power = power / self.0.len().max(1) as f32;
        let decibels = 10.0 * power.max(f32::MIN_POSITIVE).log10();
        ((decibels + 50.0) / 35.0).clamp(0.0, 1.0)
    }
}

/// Live system-audio capture handle (either in-process `cpal` or a PipeWire /
/// PulseAudio subprocess reader on Linux).
enum SystemCaptureHandle {
    Cpal(cpal::Stream),
    #[cfg(target_os = "linux")]
    Subprocess {
        stop: Arc<std::sync::atomic::AtomicBool>,
        child: Arc<Mutex<Option<std::process::Child>>>,
        reader: Option<JoinHandle<()>>,
    },
    #[cfg(test)]
    Nothing,
}

impl SystemCaptureHandle {
    fn stop(self) {
        match self {
            #[cfg(test)]
            SystemCaptureHandle::Nothing => {}
            SystemCaptureHandle::Cpal(stream) => drop(stream),
            #[cfg(target_os = "linux")]
            SystemCaptureHandle::Subprocess {
                stop,
                child,
                reader,
            } => {
                stop.store(true, Ordering::SeqCst);
                if let Ok(mut guard) = child.lock() {
                    if let Some(mut proc) = guard.take() {
                        let _ = proc.kill();
                        let _ = proc.wait();
                    }
                }
                if let Some(handle) = reader {
                    let _ = handle.join();
                }
            }
        }
    }
}

/// The microphone and the sound of the computer, while they are open.
struct Sources {
    /// Nothing only in a test.
    microphone: Option<cpal::Stream>,
    microphone_name: Option<String>,
    system: Option<SystemCaptureHandle>,
    /// How the sound of the computer comes here.
    transport: Option<String>,
    timelines: [Timeline; 2],
}

impl Sources {
    fn open(timeline: &Timeline, capture_system: bool) -> Result<Self, MeetingCaptureError> {
        // The microphone first: without it there is no recording. A chosen one
        // that was given up says nothing in it, also if it opens later.
        let tried = Arc::new(Mutex::new(Some(Vec::<Timeline>::new())));
        let (all, whole) = (Arc::clone(&tried), timeline.clone());
        let microphone = microphone::open(move |heard| {
            let timeline = whole.behind(Door::Waiting(Vec::new()));
            match &mut *all.lock().unwrap_or_else(|p| p.into_inner()) {
                Some(all) => all.push(timeline.clone()),
                None => timeline.close(),
            }
            let stream = build_cpal_input_stream(
                &heard.device,
                heard.config,
                MeetingChannel::Microphone,
                &timeline,
            )?;
            Ok((stream, timeline))
        });
        if let Ok(microphone) = &microphone {
            microphone.with.open(MeetingChannel::Microphone);
        }
        let tried = tried.lock().unwrap_or_else(|p| p.into_inner()).take();
        for given_up in tried.iter().flatten() {
            let is_heard =
                |it: &microphone::Open<Timeline>| Arc::ptr_eq(&it.with.door, &given_up.door);
            if !microphone.as_ref().is_ok_and(is_heard) {
                given_up.close();
            }
        }
        let microphone = microphone?;

        // System audio best-effort: its failure NEVER blocks the microphone.
        let of_system = timeline.behind(Door::Open);
        let system = capture_system
            .then(|| {
                let host = microphone::system().ok_or("there is no sound system")?;
                open_system_audio(&host, &of_system)
            })
            .and_then(|opened| {
                let failed = |reason: &String| {
                    eprintln!("Meeting system audio unavailable (recording mic only): {reason}");
                    of_system.lose(MeetingChannel::System, MeetingGapReason::SystemAudioStalled);
                };
                opened.inspect_err(failed).ok()
            });
        let (system, transport) = system.unzip();
        timeline.clock.run_from(Instant::now());
        Ok(Sources {
            microphone: Some(microphone.stream),
            microphone_name: microphone.heard.name,
            system,
            transport,
            timelines: [microphone.with, of_system],
        })
    }

    /// Where the microphone puts what it hears.
    fn of_microphone(&self) -> &Timeline {
        &self.timelines[MeetingChannel::Microphone.channel_index()]
    }

    /// Nothing is heard after this, and the light of the microphone goes out.
    fn close(self) {
        if let Some(system) = self.system {
            system.stop();
        }
        drop(self.microphone);
        self.timelines.iter().for_each(Timeline::close);
    }
}

/// An active dual-track meeting recording writing incrementally to `.incomplete/<id>/`.
pub struct LiveMeetingCapture {
    /// Nothing while it is paused: the microphone is closed then, not only not
    /// listened to.
    sources: Option<Sources>,
    capture_system: bool,
    timeline: Timeline,
    worker: Option<JoinHandle<CaptureSummary>>,
    frames_written: Arc<AtomicUsize>,
    levels: Arc<Levels>,
    began: Instant,
    /// When the pause that is now began, and those before it.
    paused_at: Option<Duration>,
    pauses: Vec<MeetingInterval>,
}

impl LiveMeetingCapture {
    /// Open `audio.wav` + `peaks.bin` inside `directory` and start dual-track capture.
    pub fn start(directory: &Path, capture_system: bool) -> Result<Self, MeetingCaptureError> {
        let mut writer = MeetingWriter::new(directory);
        writer.open().map_err(MeetingCaptureError::Writer)?;

        let (tx, rx) = mpsc::channel::<PipelineMessage>();
        let timeline = Timeline::new(Clock::after(0), tx);
        let sources = Sources::open(&timeline, capture_system)?;
        Self::write(writer, timeline, rx, capture_system, Some(sources))
    }

    /// Write what comes along `timeline`, from `sources`.
    fn write(
        writer: MeetingWriter,
        timeline: Timeline,
        rx: mpsc::Receiver<PipelineMessage>,
        capture_system: bool,
        sources: Option<Sources>,
    ) -> Result<Self, MeetingCaptureError> {
        let mut active_channels = BTreeSet::new();
        active_channels.insert(MeetingChannel::Microphone);
        if capture_system {
            active_channels.insert(MeetingChannel::System);
        }

        let frames_written = Arc::new(AtomicUsize::new(0));
        let levels = Arc::new(Levels::new());
        let (frames_counter, levels_for_worker) =
            (Arc::clone(&frames_written), Arc::clone(&levels));
        let microphone_name = sources.as_ref().and_then(|it| it.microphone_name.clone());
        let transport = sources.as_ref().and_then(|it| it.transport.clone());
        let worker = thread::Builder::new()
            .name("openramble-meeting-pipeline".into())
            .spawn(move || {
                run_pipeline_worker(
                    writer,
                    rx,
                    active_channels,
                    frames_counter,
                    &levels_for_worker,
                    microphone_name,
                    capture_system,
                    transport,
                )
            });
        let worker = match worker {
            Ok(worker) => worker,
            Err(err) => {
                if let Some(sources) = sources {
                    sources.close();
                }
                return Err(MeetingCaptureError::AudioStart(err.to_string()));
            }
        };

        Ok(Self {
            sources,
            capture_system,
            timeline,
            worker: Some(worker),
            frames_written,
            levels,
            began: Instant::now(),
            paused_at: None,
            pauses: Vec::new(),
        })
    }

    /// Close both sources until `resume`. What was heard before is on the disk
    /// when this returns.
    pub fn pause(&mut self) {
        let Some(sources) = self.sources.take() else {
            return;
        };
        sources.close();
        self.settle();
        self.paused_at = Some(self.began.elapsed());
    }

    /// Open both sources again, with the microphone that is to be heard now.
    /// When that fails the recording stays paused.
    pub fn resume(&mut self) -> Result<(), MeetingCaptureError> {
        if self.sources.is_none() {
            let sources = Sources::open(&self.timeline, self.capture_system)?;
            self.sources = Some(sources);
            self.end_pause();
        }
        Ok(())
    }

    pub fn is_paused(&self) -> bool {
        self.sources.is_none()
    }

    /// Calls `then` when the microphone is unplugged while it is open.
    pub fn when_microphone_is_lost(&self, then: impl FnOnce() + Send + 'static) {
        if let Some(sources) = &self.sources {
            sources.of_microphone().hearing.when_lost(then);
        }
    }

    pub fn microphone_is_lost(&self) -> bool {
        let sources = self.sources.as_ref();
        sources.is_some_and(|sources| sources.of_microphone().hearing.is_lost())
    }

    /// Go on without the microphone, which is gone. The sound of the computer
    /// is still recorded. With nothing else to hear the recording pauses: a
    /// headset that is unplugged takes that sound with it.
    pub fn go_on_without_microphone(&mut self) {
        let Some(sources) = &self.sources else {
            return;
        };
        let [microphone, system] = &sources.timelines;
        let reason = MeetingGapReason::MicrophoneUnavailable;
        microphone.lose(MeetingChannel::Microphone, reason);
        if sources.system.is_none() || system.hearing.has_failed() {
            self.pause();
        }
    }

    /// Everything heard so far is written, and the clock stands where it ends.
    fn settle(&mut self) {
        let (settled, frames) = mpsc::channel();
        let _ = self.timeline.tx.send(PipelineMessage::Pause { settled });
        let frames = frames
            .recv()
            .unwrap_or_else(|_| self.frames_written.load(Ordering::Relaxed));
        self.timeline.clock = Clock::after(frames);
    }

    fn end_pause(&mut self) {
        if let Some(start) = self.paused_at.take() {
            self.pauses.push(MeetingInterval {
                start: start.as_secs_f64(),
                end: self.began.elapsed().as_secs_f64(),
            });
        }
    }

    /// How long the recording is, without its pauses.
    pub fn elapsed_seconds(&self) -> f64 {
        let by_frames = frames_to_secs(self.frames_written.load(Ordering::Relaxed));
        by_frames.max(self.timeline.clock.now().as_secs_f64())
    }

    pub fn system_audio_active(&self) -> bool {
        let sources = self.sources.as_ref();
        sources.is_some_and(|sources| sources.system.is_some())
    }

    /// How loud it is now, from 0 to 1: the louder of the two sides.
    pub fn level(&self) -> f32 {
        if self.is_paused() {
            return 0.0;
        }
        self.levels.louder(self.levels.time())
    }

    /// One that runs and has heard a second, for whoever has no microphone.
    #[cfg(test)]
    pub(crate) fn that_heard_a_second(directory: &Path, capture_system: bool) -> Self {
        let mut writer = MeetingWriter::new(directory);
        writer.open().unwrap();
        let (tx, rx) = mpsc::channel();
        let timeline = Timeline::new(Clock::after(0), tx);
        let sources = Sources {
            microphone: None,
            microphone_name: None,
            system: capture_system.then_some(SystemCaptureHandle::Nothing),
            transport: None,
            timelines: [timeline.behind(Door::Open), timeline.behind(Door::Open)],
        };
        for (timeline, channel) in sources.timelines.iter().zip(MeetingChannel::ALL) {
            if channel == MeetingChannel::Microphone || capture_system {
                timeline.hear(channel, vec![0.25; 16_000]);
            }
        }
        Self::write(writer, timeline, rx, capture_system, Some(sources)).unwrap()
    }

    /// Unplugs one of the two.
    #[cfg(test)]
    pub(crate) fn lose(&self, channel: MeetingChannel) {
        let timelines = &self.sources.as_ref().unwrap().timelines;
        timelines[channel.channel_index()]
            .hearing
            .failed(cpal::ErrorKind::DeviceNotAvailable);
    }

    /// Stop both sources, flush alignment jitter window, seal WAV + peaks, and return summary.
    pub fn stop(mut self, reason: MeetingEndReason) -> CaptureSummary {
        // The sources first, so that no new sound arrives.
        if let Some(sources) = self.sources.take() {
            sources.close();
        }
        self.end_pause();

        let _ = self.timeline.tx.send(PipelineMessage::Stop {
            requested_reason: reason,
        });
        if let Some(worker) = self.worker.take() {
            if let Ok(summary) = worker.join() {
                return CaptureSummary {
                    pauses: self.pauses,
                    ..summary
                };
            }
        }
        let frame_count = self.frames_written.load(Ordering::Relaxed);
        CaptureSummary {
            frame_count,
            duration: frames_to_secs(frame_count),
            microphone_device_name: None,
            microphone_ever_delivered_audio: false,
            system_audio: SystemAudioSummary {
                was_requested: self.capture_system,
                ever_delivered_buffers: false,
                ever_delivered_audio: false,
                output_transport: None,
            },
            gaps: Vec::new(),
            pauses: self.pauses,
            end_reason: MeetingEndReason::WriteFailed,
        }
    }
}

/// Single serial pipeline worker: aligns incoming microphone & system blocks onto
/// one monotonic 16 kHz stereo timeline and flushes them directly to disk.
#[allow(clippy::too_many_arguments)]
fn run_pipeline_worker(
    mut writer: MeetingWriter,
    rx: mpsc::Receiver<PipelineMessage>,
    active_channels: BTreeSet<MeetingChannel>,
    frames_written: Arc<AtomicUsize>,
    levels: &Levels,
    microphone_device_name: Option<String>,
    system_requested: bool,
    output_transport: Option<String>,
) -> CaptureSummary {
    let mut aligner = DualChannelAligner::new(active_channels, DEFAULT_JITTER_FRAMES);
    let mut clocks: BTreeMap<MeetingChannel, ChannelClock> = BTreeMap::new();
    clocks.insert(MeetingChannel::Microphone, ChannelClock::new(0));
    clocks.insert(MeetingChannel::System, ChannelClock::new(0));

    let mut meters = [Meter::default(), Meter::default()];
    let mut mic_ever_audio = false;
    let mut sys_ever_buffers = false;
    let mut sys_ever_audio = false;
    let mut gaps: Vec<MeetingGap> = Vec::new();
    let mut down_since: BTreeMap<MeetingChannel, (usize, MeetingGapReason)> = BTreeMap::new();
    let mut write_failed = false;
    let mut requested_reason = MeetingEndReason::StoppedByUser;

    while let Ok(msg) = rx.recv() {
        match msg {
            PipelineMessage::Block {
                channel,
                elapsed,
                samples_16k,
            } => {
                if write_failed || samples_16k.is_empty() {
                    continue;
                }
                let level = meters[channel.channel_index()].hear(&samples_16k);
                levels.note(channel, level, levels.time());
                let peak = samples_16k.iter().fold(0.0_f32, |acc, &s| acc.max(s.abs()));
                match channel {
                    MeetingChannel::Microphone => {
                        if peak >= AUDIBLE_THRESHOLD {
                            mic_ever_audio = true;
                        }
                    }
                    MeetingChannel::System => {
                        sys_ever_buffers = true;
                        if peak >= AUDIBLE_THRESHOLD {
                            sys_ever_audio = true;
                        }
                    }
                }

                // Close any open gap once buffers resume on this channel.
                if let Some((start_frame, reason)) = down_since.remove(&channel) {
                    let end_frame = writer.frame_count();
                    if end_frame > start_frame {
                        gaps.push(MeetingGap {
                            channel,
                            start: frames_to_secs(start_frame),
                            end: frames_to_secs(end_frame),
                            reason,
                        });
                    }
                }

                let host_frame =
                    (elapsed.as_secs_f64() * f64::from(MEETING_SAMPLE_RATE)).round() as usize;
                let placement = clocks
                    .entry(channel)
                    .or_insert_with(|| ChannelClock::new(0))
                    .place(Some(host_frame), samples_16k.len());
                aligner.ingest(channel, placement.start_frame(), samples_16k);

                if let Some(emission) = aligner.drain() {
                    if writer
                        .append(&emission.microphone, &emission.system)
                        .is_err()
                    {
                        write_failed = true;
                    } else {
                        frames_written.store(writer.frame_count(), Ordering::Relaxed);
                    }
                }
            }
            PipelineMessage::ChannelDown { channel, reason } => {
                down_since
                    .entry(channel)
                    .or_insert_with(|| (writer.frame_count(), reason));
            }
            PipelineMessage::Pause { settled } => {
                // The side that was heard less far gets silence up to the end
                // of the other, so that both go on at the same place.
                if let Some(emission) = aligner.flush().filter(|_| !write_failed) {
                    write_failed = writer
                        .append(&emission.microphone, &emission.system)
                        .is_err();
                    frames_written.store(writer.frame_count(), Ordering::Relaxed);
                }
                let end = aligner.emitted_frames();
                for clock in clocks.values_mut() {
                    clock.reset(end);
                }
                let _ = settled.send(end);
            }
            PipelineMessage::Stop {
                requested_reason: reason,
            } => {
                requested_reason = reason;
                break;
            }
        }
    }

    if !write_failed {
        if let Some(emission) = aligner.flush() {
            if writer
                .append(&emission.microphone, &emission.system)
                .is_err()
            {
                write_failed = true;
            }
        }
    }

    let final_frames = writer.frame_count();
    frames_written.store(final_frames, Ordering::Relaxed);

    for (channel, (start_frame, reason)) in down_since {
        gaps.push(MeetingGap {
            channel,
            start: frames_to_secs(start_frame),
            end: frames_to_secs(final_frames),
            reason,
        });
    }

    let finish_failed = writer.finish().is_err();
    let end_reason = if write_failed || finish_failed || writer.has_write_failure() {
        MeetingEndReason::WriteFailed
    } else {
        requested_reason
    };

    CaptureSummary {
        frame_count: final_frames,
        duration: frames_to_secs(final_frames),
        microphone_device_name,
        microphone_ever_delivered_audio: mic_ever_audio,
        system_audio: SystemAudioSummary {
            was_requested: system_requested,
            ever_delivered_buffers: sys_ever_buffers,
            ever_delivered_audio: sys_ever_audio,
            output_transport,
        },
        gaps,
        pauses: Vec::new(),
        end_reason,
    }
}

fn frames_to_secs(frames: usize) -> f64 {
    frames as f64 / f64::from(MEETING_SAMPLE_RATE)
}

/// Build a `cpal` input stream (works for both microphones and Windows WASAPI
/// loopback render endpoints) that converts any sample format to mono 16 kHz.
fn build_cpal_input_stream(
    device: &cpal::Device,
    supported: cpal::SupportedStreamConfig,
    channel: MeetingChannel,
    timeline: &Timeline,
) -> Result<cpal::Stream, cpal::Error> {
    let format = supported.sample_format();
    let config = microphone::stream_config(device, &supported);
    match format {
        SampleFormat::F32 => build_typed_input_stream::<f32>(device, config, channel, timeline),
        SampleFormat::F64 => build_typed_input_stream::<f64>(device, config, channel, timeline),
        SampleFormat::I8 => build_typed_input_stream::<i8>(device, config, channel, timeline),
        SampleFormat::I16 => build_typed_input_stream::<i16>(device, config, channel, timeline),
        SampleFormat::I24 => build_typed_input_stream::<I24>(device, config, channel, timeline),
        SampleFormat::I32 => build_typed_input_stream::<i32>(device, config, channel, timeline),
        SampleFormat::I64 => build_typed_input_stream::<i64>(device, config, channel, timeline),
        SampleFormat::U8 => build_typed_input_stream::<u8>(device, config, channel, timeline),
        SampleFormat::U16 => build_typed_input_stream::<u16>(device, config, channel, timeline),
        SampleFormat::U24 => build_typed_input_stream::<U24>(device, config, channel, timeline),
        SampleFormat::U32 => build_typed_input_stream::<u32>(device, config, channel, timeline),
        SampleFormat::U64 => build_typed_input_stream::<u64>(device, config, channel, timeline),
        other => Err(cpal::Error::with_message(
            cpal::ErrorKind::UnsupportedConfig,
            format!("unsupported sample format: {other}"),
        )),
    }
}

fn build_typed_input_stream<T: SizedSample>(
    device: &cpal::Device,
    config: cpal::StreamConfig,
    channel: MeetingChannel,
    timeline: &Timeline,
) -> Result<cpal::Stream, cpal::Error>
where
    f32: FromSample<T>,
{
    let channels = config.channels;
    let mut resampler = StreamResampler::to_engine_rate(config.sample_rate);
    let (timeline, for_errors) = (timeline.clone(), timeline.clone());

    device.build_input_stream(
        config,
        move |data: &[T], _| {
            let mono = ramble_audio::prepare::to_mono_with(data, channels, |sample| {
                cpal::Sample::to_sample(*sample)
            });
            timeline.hear(channel, resampler.process(&mono));
        },
        move |error| {
            eprintln!("meeting {channel:?} stream error: {error}");
            for_errors.hearing.failed(error.kind());
            let reason = match channel {
                MeetingChannel::Microphone => MeetingGapReason::MicrophoneUnavailable,
                MeetingChannel::System => {
                    if error.kind() == cpal::ErrorKind::StreamInvalidated
                        || error.kind() == cpal::ErrorKind::DeviceNotAvailable
                    {
                        MeetingGapReason::SystemAudioRouteChange
                    } else {
                        MeetingGapReason::SystemAudioStalled
                    }
                }
            };
            for_errors.lose(channel, reason);
        },
        None,
    )
}

/// Platform-specific system audio (loopback / monitor) capture.
#[cfg(windows)]
fn open_system_audio(
    host: &cpal::Host,
    timeline: &Timeline,
) -> Result<(SystemCaptureHandle, String), String> {
    let device = host
        .default_output_device()
        .ok_or_else(|| "no default output device for WASAPI loopback".to_string())?;
    let (device, config) = match device.default_output_config() {
        Ok(cfg) => (device, cfg),
        Err(error) => {
            let endpoint = device
                .id()
                .ok()
                .and_then(|id| host.device_by_id(&id))
                .ok_or_else(|| format!("WASAPI loopback config failed: {error}"))?;
            let cfg = endpoint
                .default_output_config()
                .map_err(|e| format!("WASAPI loopback endpoint config failed: {e}"))?;
            (endpoint, cfg)
        }
    };

    let transport = device
        .description()
        .ok()
        .map(|d| format!("wasapi-loopback:{}", d.name()))
        .unwrap_or_else(|| "wasapi-loopback".to_string());

    // In cpal 0.18, calling `build_input_stream` on an eRender output device
    // transparently sets `AUDCLNT_STREAMFLAGS_LOOPBACK`.
    let stream = build_cpal_input_stream(&device, config, MeetingChannel::System, timeline)
        .map_err(|e| format!("WASAPI loopback stream failed: {e}"))?;
    stream
        .play()
        .map_err(|e| format!("WASAPI loopback play failed: {e}"))?;
    Ok((SystemCaptureHandle::Cpal(stream), transport))
}

/// `parec` hands over two seconds at a time unless it is told not to. By then
/// the timeline has gone on without them, and most of what the computer played
/// is dropped as late.
#[cfg(target_os = "linux")]
const PAREC_ARGS: [&str; 6] = [
    "--raw",
    "--format=s16le",
    "--rate=16000",
    "--channels=1",
    "--device=@DEFAULT_MONITOR@",
    "--latency-msec=40",
];

#[cfg(target_os = "linux")]
fn open_system_audio(
    host: &cpal::Host,
    timeline: &Timeline,
) -> Result<(SystemCaptureHandle, String), String> {
    // 1. Prefer an exposed `.monitor` input device via cpal when available.
    if let Ok(devices) = host.input_devices() {
        for device in devices {
            let name = device
                .description()
                .ok()
                .map(|d| d.name().to_string())
                .unwrap_or_default();
            if is_linux_monitor_device_name(&name) {
                if let Ok(config) = device.default_input_config() {
                    if let Ok(stream) =
                        build_cpal_input_stream(&device, config, MeetingChannel::System, timeline)
                    {
                        if stream.play().is_ok() {
                            return Ok((
                                SystemCaptureHandle::Cpal(stream),
                                format!("alsa-monitor:{name}"),
                            ));
                        }
                    }
                }
            }
        }
    }

    // 2. Fallback to PipeWire native `pw-record` capturing the default sink monitor.
    if let Ok(handle) = spawn_linux_pcm_monitor(
        "pw-record",
        &[
            "--raw",
            "--format=s16",
            "--rate=16000",
            "--channels=1",
            "--target=@DEFAULT_AUDIO_SINK@",
            "--properties={stream.capture.sink=true}",
            "-",
        ],
        timeline,
    ) {
        return Ok((handle, "pipewire-monitor".to_string()));
    }

    // 3. Fallback to PulseAudio / pipewire-pulse `parec` on `@DEFAULT_MONITOR@`.
    if let Ok(handle) = spawn_linux_pcm_monitor("parec", &PAREC_ARGS, timeline) {
        return Ok((handle, "pulseaudio-monitor".to_string()));
    }

    Err("no PipeWire/PulseAudio monitor source available".into())
}

#[cfg(not(any(windows, target_os = "linux")))]
fn open_system_audio(
    host: &cpal::Host,
    timeline: &Timeline,
) -> Result<(SystemCaptureHandle, String), String> {
    // On macOS, desktop Tauri is mainly a dev/test host (macOS ships the native
    // Swift app with Core Audio process taps). Use a loopback virtual device if
    // one is installed; otherwise gracefully record microphone-only.
    if let Ok(devices) = host.input_devices() {
        for device in devices {
            let name = device
                .description()
                .ok()
                .map(|d| d.name().to_string())
                .unwrap_or_default();
            if is_linux_monitor_device_name(&name) {
                if let Ok(config) = device.default_input_config() {
                    if let Ok(stream) =
                        build_cpal_input_stream(&device, config, MeetingChannel::System, timeline)
                    {
                        if stream.play().is_ok() {
                            return Ok((
                                SystemCaptureHandle::Cpal(stream),
                                format!("loopback:{name}"),
                            ));
                        }
                    }
                }
            }
        }
    }
    Err("system audio loopback is not active on this host".into())
}

/// Whether an audio input device name looks like an output monitor / loopback source.
pub fn is_linux_monitor_device_name(name: &str) -> bool {
    let lower = name.to_ascii_lowercase();
    lower.contains(".monitor")
        || lower.starts_with("monitor of ")
        || lower.contains(" monitor")
        || lower.contains("loopback")
}

/// Decode raw 16 kHz mono signed 16-bit little-endian PCM bytes into normalized `f32` samples.
pub fn decode_s16le_pcm(bytes: &[u8]) -> Vec<f32> {
    let count = bytes.len() / 2;
    let mut out = Vec::with_capacity(count);
    for i in 0..count {
        let sample = i16::from_le_bytes([bytes[i * 2], bytes[i * 2 + 1]]);
        out.push(f32::from(sample) / 32_768.0);
    }
    out
}

#[cfg(target_os = "linux")]
fn spawn_linux_pcm_monitor(
    program: &str,
    args: &[&str],
    timeline: &Timeline,
) -> Result<SystemCaptureHandle, String> {
    use std::io::Read;
    use std::process::{Command, Stdio};

    let mut child = Command::new(program)
        .args(args)
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .spawn()
        .map_err(|e| format!("{program} spawn failed: {e}"))?;

    // Give the audio daemon a brief moment to reject missing Pulse/PipeWire sockets.
    thread::sleep(Duration::from_millis(60));
    if let Ok(Some(status)) = child.try_wait() {
        return Err(format!("{program} exited immediately with {status}"));
    }

    let mut stdout = child
        .stdout
        .take()
        .ok_or_else(|| format!("{program} produced no stdout pipe"))?;
    let stop = Arc::new(std::sync::atomic::AtomicBool::new(false));
    let stop_reader = Arc::clone(&stop);
    let timeline = timeline.clone();
    let child_arc = Arc::new(Mutex::new(Some(child)));

    let reader = thread::Builder::new()
        .name(format!("openramble-{program}-monitor"))
        .spawn(move || {
            // 40 ms chunks at 16 kHz mono s16le = 640 frames = 1280 bytes.
            let mut buf = [0u8; 1_280];
            let mut carry: Option<u8> = None;
            while !stop_reader.load(Ordering::Relaxed) {
                match stdout.read(&mut buf) {
                    Ok(0) => {
                        if !stop_reader.load(Ordering::Relaxed) {
                            let reason = MeetingGapReason::SystemAudioStalled;
                            timeline.end(MeetingChannel::System, reason);
                        }
                        break;
                    }
                    Ok(n) => {
                        let mut bytes = Vec::with_capacity(n + usize::from(carry.is_some()));
                        if let Some(prev) = carry.take() {
                            bytes.push(prev);
                        }
                        bytes.extend_from_slice(&buf[..n]);
                        if bytes.len() % 2 == 1 {
                            carry = bytes.pop();
                        }
                        timeline.hear(MeetingChannel::System, decode_s16le_pcm(&bytes));
                    }
                    Err(_) => {
                        if !stop_reader.load(Ordering::Relaxed) {
                            let reason = MeetingGapReason::SystemAudioStalled;
                            timeline.end(MeetingChannel::System, reason);
                        }
                        break;
                    }
                }
            }
        })
        .map_err(|e| format!("{program} reader thread failed: {e}"))?;

    Ok(SystemCaptureHandle::Subprocess {
        stop,
        child: child_arc,
        reader: Some(reader),
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::meetings::writer::read_stereo_wav;

    #[test]
    fn linux_monitor_device_matcher_finds_monitor_sources_and_ignores_mics() {
        assert!(is_linux_monitor_device_name(
            "alsa_output.pci-0000_00_1f.3.analog-stereo.monitor"
        ));
        assert!(is_linux_monitor_device_name(
            "Monitor of Built-in Audio Analog Stereo"
        ));
        assert!(is_linux_monitor_device_name("PipeWire Loopback"));
        assert!(!is_linux_monitor_device_name("Built-in Microphone"));
        assert!(!is_linux_monitor_device_name("Logitech USB Headset"));
    }

    /// What comes later than the aligner waits is lost, so the pieces have to be
    /// a good deal shorter than that.
    #[cfg(target_os = "linux")]
    #[test]
    fn pulseaudio_hands_the_system_sound_over_before_it_is_late() {
        let latency = PAREC_ARGS
            .iter()
            .find_map(|arg| arg.strip_prefix("--latency-msec="))
            .and_then(|milliseconds| milliseconds.parse::<usize>().ok())
            .expect("without it parec waits for two seconds of sound");
        let frames = latency * MEETING_SAMPLE_RATE as usize / 1_000;
        assert!(frames * 4 <= DEFAULT_JITTER_FRAMES);
    }

    #[test]
    fn decode_s16le_pcm_matches_wav_scale() {
        let mut bytes = Vec::new();
        bytes.extend_from_slice(&16_384_i16.to_le_bytes());
        bytes.extend_from_slice(&(-16_384_i16).to_le_bytes());
        bytes.extend_from_slice(&0_i16.to_le_bytes());
        let samples = decode_s16le_pcm(&bytes);
        assert_eq!(samples, vec![0.5, -0.5, 0.0]);
    }

    #[test]
    fn pipeline_worker_aligns_tracks_and_records_system_gap_without_blocking_mic() {
        let dir = std::env::temp_dir().join(format!(
            "openramble-meeting-pipeline-{}-{:?}",
            std::process::id(),
            std::thread::current().id()
        ));
        let _ = std::fs::remove_dir_all(&dir);
        let mut writer = MeetingWriter::new(&dir);
        writer.open().unwrap();

        let (tx, rx) = mpsc::channel();
        let counter = Arc::new(AtomicUsize::new(0));
        let active = BTreeSet::from([MeetingChannel::Microphone, MeetingChannel::System]);
        let handle = thread::spawn({
            let counter = Arc::clone(&counter);
            move || {
                run_pipeline_worker(
                    writer,
                    rx,
                    active,
                    counter,
                    &Levels::new(),
                    Some("Test Mic".into()),
                    true,
                    Some("wasapi-loopback".into()),
                )
            }
        });

        // System audio stalls immediately, while mic delivers 1 second of audio.
        tx.send(PipelineMessage::ChannelDown {
            channel: MeetingChannel::System,
            reason: MeetingGapReason::SystemAudioStalled,
        })
        .unwrap();
        for i in 0..10 {
            tx.send(PipelineMessage::Block {
                channel: MeetingChannel::Microphone,
                elapsed: Duration::from_millis(i * 100),
                samples_16k: vec![0.25; 1_600],
            })
            .unwrap();
        }
        tx.send(PipelineMessage::Stop {
            requested_reason: MeetingEndReason::StoppedByUser,
        })
        .unwrap();

        let summary = handle.join().unwrap();
        assert_eq!(summary.frame_count, 16_000);
        assert_eq!(summary.end_reason, MeetingEndReason::StoppedByUser);
        assert!(summary.microphone_ever_delivered_audio);
        assert!(!summary.system_audio.ever_delivered_buffers);
        assert_eq!(summary.gaps.len(), 1);
        assert_eq!(summary.gaps[0].channel, MeetingChannel::System);
        assert_eq!(summary.gaps[0].reason, MeetingGapReason::SystemAudioStalled);

        let (mic, sys, rate) = read_stereo_wav(&dir.join("audio.wav")).unwrap();
        assert_eq!(rate, 16_000);
        assert_eq!(mic.len(), 16_000);
        assert!(sys.iter().all(|&s| s == 0.0));
        let _ = std::fs::remove_dir_all(&dir);
    }

    fn send(capture: &LiveMeetingCapture, channel: MeetingChannel, tenth: u64, loud: f32) {
        // Sound comes by the clock of the capture, a tenth of a second at a time.
        let elapsed = capture.timeline.clock.before + Duration::from_millis(tenth * 100);
        let block = PipelineMessage::Block {
            channel,
            elapsed,
            samples_16k: vec![loud; 1_600],
        };
        capture.timeline.tx.send(block).unwrap();
    }

    /// A pause leaves neither sound nor time on either side, and the sides are
    /// together again after it although one of them was heard less far before.
    #[test]
    fn a_pause_is_not_in_the_recording_and_both_sides_go_on_together() {
        let dir =
            std::env::temp_dir().join(format!("openramble-meeting-pause-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        let mut writer = MeetingWriter::new(&dir);
        writer.open().unwrap();
        let (tx, rx) = mpsc::channel();
        let timeline = Timeline::new(Clock::after(0), tx);
        // Without its sources, which are closed in a pause anyway.
        let mut capture = LiveMeetingCapture::write(writer, timeline, rx, true, None).unwrap();
        let (you, them) = (MeetingChannel::Microphone, MeetingChannel::System);

        for tenth in 0..10 {
            send(&capture, you, tenth, 0.25);
            if tenth < 8 {
                send(&capture, them, tenth, 0.5);
            }
        }
        for pause in 0..2 {
            capture.settle();
            capture.paused_at = Some(Duration::from_secs(1 + pause));
            std::thread::sleep(Duration::from_millis(60));
            assert_eq!(capture.elapsed_seconds(), 1.0 + pause as f64);
            assert_eq!(capture.level(), 0.0);
            capture.end_pause();
            for tenth in 0..10 {
                send(&capture, them, tenth, 0.0625);
                send(&capture, you, tenth, 0.125);
            }
        }

        let summary = capture.stop(MeetingEndReason::StoppedByUser);
        assert_eq!(summary.frame_count, 48_000);
        assert_eq!(summary.end_reason, MeetingEndReason::StoppedByUser);
        let began: Vec<f64> = summary.pauses.iter().map(|pause| pause.start).collect();
        assert_eq!(began, [1.0, 2.0]);
        let (mic, sys, _) = read_stereo_wav(&dir.join("audio.wav")).unwrap();
        let is = |sound: &[f32], loud: f32| sound.iter().all(|it| (it - loud).abs() < 0.001);
        assert!(is(&mic[..16_000], 0.25) && is(&mic[16_000..], 0.125));
        assert!(is(&sys[..12_800], 0.5) && is(&sys[12_800..16_000], 0.0));
        assert!(is(&sys[16_000..], 0.0625));
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn the_clock_stands_until_the_first_sound_and_goes_on_where_it_was() {
        let clock = Clock::after(24_000);
        let start = Instant::now();
        assert_eq!(clock.now(), Duration::from_millis(1_500));
        clock.run_from(start);
        clock.run_from(start + Duration::from_secs(9));
        let later = clock.at(start + Duration::from_millis(250));
        assert_eq!(later, Duration::from_millis(1_750));
    }

    /// Until it is known which microphone is heard, each keeps what it hears to
    /// itself, and one that was given up is never in the recording.
    #[test]
    fn only_the_microphone_that_is_heard_is_in_the_recording() {
        let you = MeetingChannel::Microphone;
        let (tx, rx) = mpsc::channel();
        let whole = Timeline::new(Clock::after(0), tx);
        let [given_up, heard] = [0, 1].map(|_| whole.behind(Door::Waiting(Vec::new())));
        given_up.hear(you, vec![0.5; 160]);
        heard.hear(you, vec![0.25; 160]);
        assert!(rx.try_recv().is_err());
        given_up.close();
        heard.open(you);
        given_up.hear(you, vec![0.5; 160]);
        given_up.lose(you, MeetingGapReason::MicrophoneUnavailable);
        heard.hear(you, vec![0.125; 160]);

        let came: Vec<_> = rx.try_iter().collect();
        let first = |message: &PipelineMessage| match message {
            PipelineMessage::Block {
                elapsed,
                samples_16k,
                ..
            } => (samples_16k[0], *elapsed),
            _ => panic!("nothing was lost"),
        };
        assert_eq!(came.len(), 2);
        assert_eq!(first(&came[0]), (0.25, Duration::ZERO));
        assert_eq!(first(&came[1]).0, 0.125);
    }

    #[test]
    fn the_level_is_that_of_the_louder_side_and_ends_with_its_sound() {
        let levels = Levels::new();
        assert_eq!(levels.louder(0), 0.0);
        levels.note(MeetingChannel::Microphone, 0.25, 1_000);
        levels.note(MeetingChannel::System, 0.75, 900);
        assert_eq!(levels.louder(1_100), 0.75);
        assert_eq!(levels.louder(1_250), 0.25, "the computer plays nothing now");
        assert_eq!(levels.louder(2_000), 0.0);

        let mut meter = Meter::default();
        assert_eq!(meter.hear(&[0.0; 160]), 0.0);
        assert_eq!(meter.hear(&vec![0.5; 16_000]), 1.0);
        let quiet = meter.hear(&vec![0.01; 16_000]);
        assert!((quiet - 10.0 / 35.0).abs() < 0.001, "-40 dBFS, {quiet}");
    }
}
