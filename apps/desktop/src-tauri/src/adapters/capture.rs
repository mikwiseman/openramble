//! Getting audio off the microphone.
//!
//! cpal touches the device; everything decidable lives in [`TakeBuffer`], which
//! knows nothing about audio hardware and can therefore be tested without any.
//! That split is deliberate: the containment rules below are the ones that stop
//! a forgotten hotkey from eating a machine's memory, and they should not only
//! be exercisable on a developer's laptop with a microphone plugged in.

use super::microphone::{self, Closed, Heard, Hearing};
use crate::on_disk::{Sink, TakeFiles};
use crate::stream::{Piece, PieceSink};
use cpal::traits::DeviceTrait;
use cpal::{FromSample, SampleFormat, SizedSample, I24, U24};
use ramble_core::segmenter::{peak_magnitude, SegmenterEvent, SpeechSegmenter};
use std::sync::{Arc, Mutex};

/// How long one dictation may run before capture stops on its own.
///
/// Ten minutes. Not a guess at how long people talk — it is the answer to a
/// hotkey that never came back up, which happens for real: a key handler dies, a
/// remote-desktop session swallows the release, the person walks away. Without a
/// ceiling that take grows at 64 KB a second until something gives, and the
/// something is usually the whole machine rather than this app. Ten minutes of
/// 16 kHz mono is about 38 MB, which is survivable, and no honest dictation ever
/// reaches it.
pub const MAXIMUM_TAKE_SECONDS: usize = 600;

/// Says where a running take may be cut into pieces.
pub trait Cuts: Send {
    /// What to do with what waits, after `count` more samples of which the
    /// loudest is `peak`.
    fn observe(&mut self, peak: f32, count: usize) -> SegmenterEvent;
}

impl Cuts for SpeechSegmenter {
    fn observe(&mut self, peak: f32, count: usize) -> SegmenterEvent {
        self.observe_event(peak, count)
    }
}

/// A recording in progress.
///
/// Bounded by construction: once the ceiling is reached the buffer stops
/// accepting samples and remembers that it did, so the session can tell the
/// person their recording was cut short instead of silently handing back the
/// first ten minutes as though that were everything.
pub struct TakeBuffer {
    samples: Vec<f32>,
    /// Ten milliseconds.
    step: usize,
    limit: usize,
    truncated: bool,
    segmenter: Option<Box<dyn Cuts>>,
    segmented_offset: usize,
    /// How much of the samples the segmenter knows.
    observed: usize,
    on_piece: Option<PieceSink>,
    /// The same sound on its way to the disk, in case the app does not live to
    /// hand this buffer over.
    on_disk: Option<Sink>,
}

/// How a take is cut, and where its pieces go.
type Pieces<C, F> = (fn(u32) -> C, F);

/// Named only where a take is not cut.
type Whole = Pieces<SpeechSegmenter, fn(u32, Option<String>) -> PieceSink>;

impl TakeBuffer {
    pub fn new(sample_rate: u32) -> Self {
        let limit = sample_rate as usize * MAXIMUM_TAKE_SECONDS;
        // Room for all of it at once: a buffer that grows is copied while the
        // microphone waits, and what it does not hold is lost. Memory that is
        // not written to costs nothing.
        let mut samples = Vec::new();
        let _ = samples.try_reserve_exact(limit);
        TakeBuffer {
            samples,
            step: (sample_rate as usize / 100).max(1),
            limit,
            truncated: false,
            segmenter: None,
            segmented_offset: 0,
            observed: 0,
            on_piece: None,
            on_disk: None,
        }
    }

    pub fn with_segmenter(
        sample_rate: u32,
        segmenter: impl Cuts + 'static,
        on_piece: PieceSink,
    ) -> Self {
        TakeBuffer {
            segmenter: Some(Box::new(segmenter)),
            on_piece: Some(on_piece),
            ..Self::new(sample_rate)
        }
    }

    pub fn keep_on_disk(&mut self, sink: Sink) {
        self.on_disk = Some(sink);
    }

    /// Go on as `whole`, which begins with what was heard until now: a person
    /// speaks while the microphone is still opening.
    fn go_on_in(&mut self, mut whole: TakeBuffer) {
        whole.push(&self.samples);
        *self = whole;
    }

    pub fn push(&mut self, incoming: &[f32]) {
        if self.samples.len() >= self.limit {
            self.truncated = true;
            return;
        }
        let room = self.limit - self.samples.len();
        let accepted = if incoming.len() > room {
            self.truncated = true;
            &incoming[..room]
        } else {
            incoming
        };
        self.samples.extend_from_slice(accepted);
        if let Some(disk) = &self.on_disk {
            let _ = disk.send(accepted.to_vec());
        }

        if let (Some(segmenter), Some(tell)) = (&mut self.segmenter, &mut self.on_piece) {
            // Always ten milliseconds, however much a microphone gives at a
            // time: a pause that becomes a cut then ends where it was heard
            // already.
            for heard in self.samples[self.observed..].chunks_exact(self.step) {
                self.observed += heard.len();
                let pending = &self.samples[self.segmented_offset..self.observed];
                let up_to = |offset: usize| pending[..offset.min(pending.len())].to_vec();
                match segmenter.observe(peak_magnitude(heard), heard.len()) {
                    SegmenterEvent::None => {}
                    SegmenterEvent::StartSpeculative { end_offset } => {
                        tell(Piece::MaybeLast(up_to(end_offset)));
                    }
                    SegmenterEvent::CancelSpeculative => tell(Piece::SpokenOn),
                    SegmenterEvent::Commit { cut_offset } => {
                        let segment = up_to(cut_offset);
                        self.segmented_offset += segment.len();
                        tell(Piece::Finished(segment));
                    }
                }
            }
        }
    }

    pub fn samples(&self) -> &[f32] {
        &self.samples
    }

    /// Take and clear accumulated samples while keeping capture running.
    pub fn drain_samples(&mut self) -> Vec<f32> {
        (self.segmented_offset, self.observed) = (0, 0);
        std::mem::take(&mut self.samples)
    }

    /// Did the recording hit the ceiling? The person is told when it did.
    pub fn was_truncated(&self) -> bool {
        self.truncated
    }

    pub fn is_empty(&self) -> bool {
        self.samples.is_empty()
    }

    /// Hand back the recording and whether it hit the ceiling, together.
    ///
    /// Together on purpose. These were two calls once, and taking the samples
    /// reset the flag — so the truncation was read back as false every single
    /// time and nobody was ever told their recording had been cut short. One
    /// call cannot be made in the wrong order.
    pub fn take(&mut self) -> (Vec<f32>, bool) {
        let truncated = self.truncated;
        self.truncated = false;
        (self.segmented_offset, self.observed) = (0, 0);
        self.segmenter = None;
        self.on_piece = None;
        self.on_disk = None;
        let mut samples = std::mem::take(&mut self.samples);
        // Muted devices can supply frames of digital silence instead of stopping.
        if samples.iter().all(|sample| *sample == 0.0) {
            samples.clear();
        }
        (samples, truncated)
    }

    /// How loud the last `window` samples are, from 0 for silence to 1 for
    /// a voice close to the microphone.
    ///
    /// What the take block's skyline stands on. Read from what was really
    /// captured, so a muted microphone draws a flat row and never a voice.
    pub fn level(&self, window: usize) -> f32 {
        let recent = &self.samples[self.samples.len().saturating_sub(window)..];
        if recent.is_empty() {
            return 0.0;
        }
        let power = recent.iter().map(|sample| sample * sample).sum::<f32>() / recent.len() as f32;
        // -50 dBFS is a quiet room, -15 a voice close to the microphone.
        let decibels = 10.0 * power.max(f32::MIN_POSITIVE).log10();
        ((decibels + 50.0) / 35.0).clamp(0.0, 1.0)
    }
}

#[derive(Debug)]
pub enum CaptureError {
    NoDevice,
    PermissionDenied,
    Configuration(String),
    Start(String),
}

impl CaptureError {
    fn from_audio_error(error: cpal::Error, stage: fn(String) -> Self) -> Self {
        // CPAL reports WASAPI's E_ACCESSDENIED as a generic backend error
        // and keeps the numeric HRESULT in its message.
        if error.kind() == cpal::ErrorKind::PermissionDenied
            || error
                .message()
                .is_some_and(|message| message.ends_with("(os error -2147024891)"))
        {
            return Self::PermissionDenied;
        }
        stage(error.to_string())
    }
}

impl std::fmt::Display for CaptureError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            // Said the way a person would understand it, not the way the audio
            // stack phrases it.
            CaptureError::NoDevice => write!(
                f,
                "No microphone is available. Check that one is connected and that \
                 Ramble is allowed to use it."
            ),
            CaptureError::PermissionDenied => {
                f.write_str("Allow Ramble to use the microphone in system settings.")
            }
            CaptureError::Configuration(detail) => {
                write!(f, "The microphone could not be configured: {detail}")
            }
            CaptureError::Start(detail) => {
                write!(f, "The microphone could not be started: {detail}")
            }
        }
    }
}

impl std::error::Error for CaptureError {}

impl From<Closed> for CaptureError {
    fn from(closed: Closed) -> Self {
        match closed {
            Closed::NoDevice => Self::NoDevice,
            Closed::Configuration(error) => Self::from_audio_error(error, Self::Configuration),
            Closed::Start(error) => Self::from_audio_error(error, Self::Start),
        }
    }
}

/// A live microphone stream writing into a shared buffer.
///
/// Dropping this stops the capture, which is what makes "the light goes out when
/// we are not listening" true by construction rather than by remembering to call
/// something.
pub struct Capture {
    /// Nothing only in tests, where there is no microphone.
    _stream: Option<cpal::Stream>,
    hearing: Arc<Hearing>,
    buffer: Arc<Mutex<TakeBuffer>>,
    sample_rate: u32,
    channels: u16,
    device_uid: Option<String>,
    device_name: Option<String>,
}

fn input_stream<T: SizedSample>(
    device: &cpal::Device,
    config: cpal::StreamConfig,
    buffer: &Arc<Mutex<TakeBuffer>>,
    hearing: &Arc<Hearing>,
) -> Result<cpal::Stream, cpal::Error>
where
    f32: FromSample<T>,
{
    let channels = config.channels;
    let sink = Arc::clone(buffer);
    let (hearing, for_errors) = (Arc::clone(hearing), Arc::clone(hearing));
    device.build_input_stream(
        config,
        move |data: &[T], _| {
            hearing.heard();
            let mono = ramble_audio::prepare::to_mono_with(data, channels, |sample| {
                cpal::Sample::to_sample(*sample)
            });
            if let Ok(mut buffer) = sink.lock() {
                buffer.push(&mono);
            }
        },
        move |error| {
            eprintln!("microphone error: {error}");
            for_errors.failed(error.kind());
        },
        None,
    )
}

/// The stream that puts what `heard` hears into `buffer`, and tells `hearing`.
fn stream(
    heard: &Heard,
    buffer: &Arc<Mutex<TakeBuffer>>,
    hearing: &Arc<Hearing>,
) -> Result<cpal::Stream, cpal::Error> {
    let device = &heard.device;
    let config = microphone::stream_config(device, &heard.config);
    match heard.config.sample_format() {
        SampleFormat::F32 => input_stream::<f32>(device, config, buffer, hearing),
        SampleFormat::F64 => input_stream::<f64>(device, config, buffer, hearing),
        SampleFormat::I8 => input_stream::<i8>(device, config, buffer, hearing),
        SampleFormat::I16 => input_stream::<i16>(device, config, buffer, hearing),
        SampleFormat::I24 => input_stream::<I24>(device, config, buffer, hearing),
        SampleFormat::I32 => input_stream::<i32>(device, config, buffer, hearing),
        SampleFormat::I64 => input_stream::<i64>(device, config, buffer, hearing),
        SampleFormat::U8 => input_stream::<u8>(device, config, buffer, hearing),
        SampleFormat::U16 => input_stream::<u16>(device, config, buffer, hearing),
        SampleFormat::U24 => input_stream::<U24>(device, config, buffer, hearing),
        SampleFormat::U32 => input_stream::<u32>(device, config, buffer, hearing),
        SampleFormat::U64 => input_stream::<u64>(device, config, buffer, hearing),
        format => Err(cpal::Error::with_message(
            cpal::ErrorKind::UnsupportedConfig,
            format!("Unsupported microphone sample format: {format}."),
        )),
    }
}

impl Capture {
    /// Record for the lesson, which keeps no sound.
    pub fn start() -> Result<Self, CaptureError> {
        Self::start_inner(None::<Whole>, None)
    }

    /// Record a dictation, and put its sound on the disk meanwhile.
    pub fn start_kept(files: &mut TakeFiles) -> Result<Self, CaptureError> {
        Self::start_inner(None::<Whole>, Some(files))
    }

    /// The same, and emit pause-bounded segments via
    /// `make_sink(sample_rate, device_uid)` while the person is still speaking.
    /// `make_cuts(sample_rate)` says where the pauses are.
    pub fn start_streaming<C, F>(
        files: &mut TakeFiles,
        make_cuts: fn(u32) -> C,
        make_sink: F,
    ) -> Result<Self, CaptureError>
    where
        C: Cuts + 'static,
        F: FnOnce(u32, Option<String>) -> PieceSink,
    {
        Self::start_inner(Some((make_cuts, make_sink)), Some(files))
    }

    fn start_inner<C, F>(
        pieces: Option<Pieces<C, F>>,
        files: Option<&mut TakeFiles>,
    ) -> Result<Self, CaptureError>
    where
        C: Cuts + 'static,
        F: FnOnce(u32, Option<String>) -> PieceSink,
    {
        let open = microphone::open(|heard| {
            let buffer = TakeBuffer::new(heard.config.sample_rate());
            let buffer = Arc::new(Mutex::new(buffer));
            let hearing = Arc::default();
            Ok((stream(heard, &buffer, &hearing)?, (buffer, hearing)))
        })?;
        let (heard, (buffer, hearing)) = (open.heard, open.with);
        let sample_rate = heard.config.sample_rate();
        let device_uid = heard.uid;
        let device_name = heard.name;
        // Only now is it certain which microphone hears, and at what rate.
        let mut whole = match pieces {
            Some((make_cuts, make_sink)) => TakeBuffer::with_segmenter(
                sample_rate,
                make_cuts(sample_rate),
                make_sink(sample_rate, device_uid.clone()),
            ),
            None => TakeBuffer::new(sample_rate),
        };
        if let Some(files) = files {
            whole.keep_on_disk(files.open(sample_rate));
        }
        buffer
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .go_on_in(whole);

        Ok(Capture {
            _stream: Some(open.stream),
            hearing,
            buffer,
            sample_rate,
            channels: heard.config.channels(),
            device_uid,
            device_name,
        })
    }

    pub fn sample_rate(&self) -> u32 {
        self.sample_rate
    }

    /// Check the audio at release, before the double-tap wait adds more.
    pub(crate) fn should_suggest_longer_hold(&self, held: std::time::Duration) -> bool {
        let buffer = self.buffer.lock().unwrap_or_else(|e| e.into_inner());
        ramble_core::empty_take::should_suggest_longer_hold(
            held,
            buffer.samples(),
            self.sample_rate,
        )
    }

    /// A reader can fall behind without queuing audio on the microphone
    /// thread. Never drain capture or keep a cancelled take's buffer alive.
    pub(crate) fn follow(&self) -> impl FnMut() -> Vec<f32> + Send + 'static {
        let buffer = Arc::downgrade(&self.buffer);
        let limit = self.sample_rate as usize;
        let mut offset = 0;
        move || {
            let Some(buffer) = buffer.upgrade() else {
                return Vec::new();
            };
            let Ok(take) = buffer.try_lock() else {
                return Vec::new();
            };
            let next = take.samples().get(offset..).unwrap_or_default();
            let part = next[..limit.min(next.len())].to_vec();
            offset += part.len();
            part
        }
    }

    pub fn channels(&self) -> u16 {
        self.channels
    }

    /// Stable identifier for the active microphone used for this capture,
    /// so Voice Lock fails open and re-adapts cleanly after a mic switch.
    pub fn device_uid(&self) -> Option<&str> {
        self.device_uid.as_deref()
    }

    /// Display name of the exact microphone that was opened for this capture.
    pub fn device_name(&self) -> Option<&str> {
        self.device_name.as_deref()
    }

    /// How loud the last twelfth of a second was, from 0 to 1. Drawn by the
    /// take block while it listens; never kept.
    pub fn level(&self) -> f32 {
        let window = (self.sample_rate / 12) as usize;
        self.buffer
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .level(window)
    }

    /// Whether the microphone is gone. What it heard until then is still here.
    pub fn is_lost(&self) -> bool {
        self.hearing.is_lost()
    }

    /// Calls `then` when the microphone is lost, unless the capture ends first.
    pub fn when_lost(&self, then: impl FnOnce() + Send + 'static) {
        self.hearing.when_lost(then);
    }

    /// One that has heard `samples`, for whoever has no microphone.
    #[cfg(test)]
    pub(crate) fn that_heard(samples: &[f32]) -> Self {
        let sample_rate = ramble_audio::ENGINE_SAMPLE_RATE;
        let mut buffer = TakeBuffer::new(sample_rate);
        buffer.push(samples);
        Capture {
            _stream: None,
            hearing: Arc::default(),
            buffer: Arc::new(Mutex::new(buffer)),
            sample_rate,
            channels: 1,
            device_uid: None,
            device_name: None,
        }
    }

    /// Unplugs it.
    #[cfg(test)]
    pub(crate) fn lose(&self) {
        self.hearing.failed(cpal::ErrorKind::DeviceNotAvailable);
    }

    /// Drain buffered samples without stopping the stream (used by Voice Lock teaching).
    pub fn drain_samples(&self) -> Vec<f32> {
        self.buffer
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .drain_samples()
    }

    /// Stop and hand back what was recorded, at the engine's rate.
    pub fn finish(self) -> (Vec<f32>, bool) {
        self.buffer
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .take()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn following_never_drains_capture_or_waits_for_a_busy_microphone() {
        let capture = Capture::that_heard(&[0.1; 19_000]);
        let mut follow = capture.follow();
        let mut guard = capture.buffer.lock().unwrap();
        assert!(follow().is_empty());
        guard.push(&[0.2; 300]);
        drop(guard);
        let mut got = follow();
        assert_eq!(got.len(), 16_000);
        got.extend(follow());
        assert_eq!(got.len(), 19_300);
        assert!(follow().is_empty());
        assert!(got == capture.finish().0);
        assert!(follow().is_empty());
    }

    #[test]
    fn denied_microphone_explains_how_to_continue() {
        let failure = CaptureError::from_audio_error(
            cpal::Error::with_message(
                cpal::ErrorKind::BackendError,
                "Failed to initialize audio client: Access is denied. (os error -2147024891)",
            ),
            CaptureError::Configuration,
        );
        assert!(matches!(failure, CaptureError::PermissionDenied));
        assert_eq!(
            failure.to_string(),
            "Allow Ramble to use the microphone in system settings."
        );
    }

    #[test]
    fn samples_accumulate_in_order() {
        let mut buffer = TakeBuffer::new(16_000);
        buffer.push(&[1.0, 2.0]);
        buffer.push(&[3.0]);
        assert_eq!(buffer.samples(), &[1.0, 2.0, 3.0]);
        assert!(!buffer.was_truncated());
    }

    /// What the buffer has is what the disk gets, up to the ceiling and no
    /// further, and the file ends with the take.
    #[test]
    fn the_disk_hears_what_the_buffer_keeps() {
        let mut buffer = TakeBuffer::new(1);
        let (sink, disk) = std::sync::mpsc::channel();
        buffer.keep_on_disk(sink);
        buffer.push(&[0.5; 10]);
        buffer.push(&vec![0.25; MAXIMUM_TAKE_SECONDS]);
        let (samples, _) = buffer.take();
        buffer.push(&[0.1; 3]);
        let written: Vec<f32> = disk.iter().flatten().collect();
        assert_eq!(written, samples);
    }

    /// PipeWire gives 1,024 samples at a time, which end nowhere near a round
    /// number of milliseconds.
    #[test]
    fn a_cut_ends_where_the_pause_was_heard_already() {
        for (rate, given) in [(48_000, 1_024), (48_000, 480), (44_100, 4_096), (44_100, 7)] {
            let ends = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
            let told = std::sync::Arc::clone(&ends);
            let mut buffer = TakeBuffer::with_segmenter(
                rate,
                SpeechSegmenter::new(rate),
                Box::new(move |piece| {
                    told.lock().unwrap().push(match piece {
                        Piece::MaybeLast(sound) => ("early", sound.len()),
                        Piece::Finished(sound) => ("cut", sound.len()),
                        Piece::SpokenOn => ("spoken on", 0),
                    });
                }),
            );
            let mut sound = vec![0.5; 16 * rate as usize + 321];
            sound.extend(vec![0.0; rate as usize]);
            sound.chunks(given).for_each(|part| buffer.push(part));
            let ends = ends.lock().unwrap();
            assert_eq!(ends.len(), 2, "{rate} Hz, {given} at a time: {ends:?}");
            assert_eq!((ends[0].0, ends[1].0), ("early", "cut"));
            assert_eq!(ends[0].1, ends[1].1, "{rate} Hz, {given} at a time");
        }
    }

    /// The microphone hears before it is known where its sound goes. The disk
    /// and the segments get those first samples too, before all others.
    #[test]
    fn what_is_said_while_the_microphone_opens_is_not_lost() {
        let mut buffer = TakeBuffer::new(16_000);
        buffer.push(&[0.1, 0.2]);
        let (sink, disk) = std::sync::mpsc::channel();
        let mut whole = TakeBuffer::new(16_000);
        whole.keep_on_disk(sink);
        buffer.go_on_in(whole);
        buffer.push(&[0.3]);
        assert_eq!(buffer.take().0, [0.1, 0.2, 0.3]);
        assert_eq!(disk.iter().flatten().collect::<Vec<_>>(), [0.1, 0.2, 0.3]);
    }

    /// The forgotten-hotkey case. Without the ceiling this grows until the
    /// machine, not the app, is what gives way.
    #[test]
    fn a_recording_that_never_ends_stops_at_the_ceiling() {
        let mut buffer = TakeBuffer::new(10);
        let limit = 10 * MAXIMUM_TAKE_SECONDS;
        buffer.push(&vec![0.5; limit + 1000]);

        assert_eq!(buffer.samples().len(), limit);
        assert!(
            buffer.was_truncated(),
            "the person must be told the recording was cut short"
        );
    }

    /// It would be copied on the thread that hears the microphone.
    #[test]
    fn the_longest_recording_is_never_moved() {
        let mut buffer = TakeBuffer::new(16_000);
        let place = buffer.samples().as_ptr();
        for _ in 0..MAXIMUM_TAKE_SECONDS {
            buffer.push(&[0.5; 16_000]);
        }
        assert_eq!(buffer.samples().as_ptr(), place);
    }

    #[test]
    fn a_chunk_that_straddles_the_ceiling_keeps_what_fits() {
        let mut buffer = TakeBuffer::new(1);
        let limit = MAXIMUM_TAKE_SECONDS;
        buffer.push(&vec![0.5; limit - 2]);
        assert!(!buffer.was_truncated());

        buffer.push(&[0.5; 10]);
        assert_eq!(buffer.samples().len(), limit);
        assert!(buffer.was_truncated());
    }

    #[test]
    fn pushing_after_the_ceiling_changes_nothing_but_the_flag() {
        let mut buffer = TakeBuffer::new(1);
        buffer.push(&vec![0.5; MAXIMUM_TAKE_SECONDS + 5]);
        let length = buffer.samples().len();
        buffer.push(&[0.5; 100]);
        assert_eq!(buffer.samples().len(), length);
    }

    #[test]
    fn taking_the_recording_leaves_the_buffer_ready_for_the_next_one() {
        let mut buffer = TakeBuffer::new(16_000);
        buffer.push(&[1.0, 2.0]);
        let (samples, truncated) = buffer.take();
        assert_eq!(samples, vec![1.0, 2.0]);
        assert!(!truncated);
        assert!(buffer.is_empty());
        assert!(!buffer.was_truncated());
    }

    /// Taking the recording must report the truncation that happened, not the
    /// state of the buffer afterwards.
    ///
    /// This was wrong: taking the samples cleared the flag first, so every
    /// truncated recording was handed over as though it were complete and the
    /// ceiling might as well not have existed.
    #[test]
    fn a_truncated_recording_still_says_so_when_it_is_taken() {
        let mut buffer = TakeBuffer::new(1);
        buffer.push(&vec![0.5; MAXIMUM_TAKE_SECONDS + 10]);
        let (samples, truncated) = buffer.take();
        assert_eq!(samples.len(), MAXIMUM_TAKE_SECONDS);
        assert!(
            truncated,
            "the person must be told the recording was cut short"
        );
        // And the next take starts clean.
        assert!(!buffer.was_truncated());
    }

    #[test]
    fn taking_an_all_zero_capture_reports_no_audio() {
        let mut buffer = TakeBuffer::new(16_000);
        buffer.push(&[0.0; 32_000]);
        let (samples, truncated) = buffer.take();
        assert!(samples.is_empty());
        assert!(!truncated);

        buffer.push(&[0.0, 0.000_001, 0.0]);
        assert_eq!(buffer.take().0, [0.0, 0.000_001, 0.0]);
    }

    /// Silence, and a microphone that gives nothing at all, draw no voice.
    #[test]
    fn silence_has_no_level() {
        let mut buffer = TakeBuffer::new(16_000);
        assert_eq!(buffer.level(1_000), 0.0);
        buffer.push(&[0.0; 4_000]);
        assert_eq!(buffer.level(1_000), 0.0);
        // A noise floor at -60 dBFS is still silence.
        buffer.push(&[0.001; 4_000]);
        assert_eq!(buffer.level(1_000), 0.0);
    }

    /// A voice close to the microphone fills the skyline; an ordinary one
    /// stands most of the way up.
    #[test]
    fn a_voice_has_a_level_on_a_decibel_scale() {
        let mut buffer = TakeBuffer::new(16_000);
        buffer.push(&[0.5; 2_000]);
        assert_eq!(buffer.level(1_000), 1.0);

        let mut ordinary = TakeBuffer::new(16_000);
        // An RMS of 0.05 is -26 dBFS.
        ordinary.push(&[0.05, -0.05].repeat(1_000));
        let level = ordinary.level(1_000);
        assert!((0.6..0.75).contains(&level), "{level}");
    }

    /// The skyline follows what is said now, not what was said before.
    #[test]
    fn only_the_last_window_counts() {
        let mut buffer = TakeBuffer::new(16_000);
        buffer.push(&[0.5; 8_000]);
        buffer.push(&[0.0; 1_000]);
        assert_eq!(buffer.level(1_000), 0.0);
    }

    #[test]
    fn the_ceiling_is_ten_minutes() {
        assert_eq!(MAXIMUM_TAKE_SECONDS, 600);
        // About 38 MB at 16 kHz mono float — survivable, and no honest
        // dictation reaches it.
        let bytes = 16_000 * MAXIMUM_TAKE_SECONDS * std::mem::size_of::<f32>();
        assert!(bytes < 40 * 1024 * 1024, "{bytes} bytes");
    }
}
