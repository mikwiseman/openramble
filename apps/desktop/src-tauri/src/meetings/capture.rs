//! Dual-track live audio capture for desktop meetings (microphone + system audio).
//!
//! - **Microphone (`channel: "microphone"`, L channel)**: default input via `cpal`.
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
    MeetingChannel, MeetingEndReason, MeetingGap, MeetingGapReason, SystemAudioSummary,
    MEETING_SAMPLE_RATE,
};
use super::writer::{MeetingWriter, WriterError};
use crate::adapters::capture::Recording;
use cpal::traits::{DeviceTrait, HostTrait, StreamTrait};
use cpal::{FromSample, SampleFormat, SizedSample, I24, U24};
use std::collections::{BTreeMap, BTreeSet};
use std::path::Path;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{mpsc, Arc};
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

/// Summary produced when live dual-track capture stops cleanly.
#[derive(Debug, Clone)]
pub struct CaptureSummary {
    pub frame_count: usize,
    pub duration: f64,
    pub microphone_device_name: Option<String>,
    pub microphone_ever_delivered_audio: bool,
    pub system_audio: SystemAudioSummary,
    pub gaps: Vec<MeetingGap>,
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
    Stop {
        requested_reason: MeetingEndReason,
    },
}

/// Live system-audio capture handle (either in-process `cpal` or a PipeWire /
/// PulseAudio subprocess reader on Linux).
enum SystemCaptureHandle {
    Cpal(cpal::Stream),
    #[cfg(target_os = "linux")]
    Subprocess {
        stop: Arc<std::sync::atomic::AtomicBool>,
        child: Arc<std::sync::Mutex<Option<std::process::Child>>>,
        reader: Option<JoinHandle<()>>,
    },
}

impl SystemCaptureHandle {
    fn stop(self) {
        match self {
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

/// An active dual-track meeting recording writing incrementally to `.incomplete/<id>/`.
pub struct LiveMeetingCapture {
    _mic_stream: cpal::Stream,
    _recording: Recording,
    system_handle: Option<SystemCaptureHandle>,
    tx: mpsc::Sender<PipelineMessage>,
    worker: Option<JoinHandle<CaptureSummary>>,
    frames_written: Arc<AtomicUsize>,
    system_audio_active: bool,
    started_instant: Instant,
}

impl LiveMeetingCapture {
    /// Open `audio.wav` + `peaks.bin` inside `directory` and start dual-track capture.
    pub fn start(directory: &Path, capture_system: bool) -> Result<Self, MeetingCaptureError> {
        let recording = Recording::begins();
        let mut writer = MeetingWriter::new(directory);
        writer.open().map_err(MeetingCaptureError::Writer)?;

        let host = cpal::default_host();
        let (mic_device, mic_config) = open_default_microphone(&host)?;
        let mic_device_name = mic_device.description().ok().map(|d| d.name().to_string());

        let anchor = Instant::now();
        let (tx, rx) = mpsc::channel::<PipelineMessage>();
        let frames_written = Arc::new(AtomicUsize::new(0));

        // Open microphone stream first — mandatory for a meeting recording.
        let mic_stream = build_cpal_input_stream(
            &mic_device,
            mic_config,
            MeetingChannel::Microphone,
            anchor,
            tx.clone(),
        )
        .map_err(|e| MeetingCaptureError::from_cpal(e, MeetingCaptureError::AudioConfig))?;

        // Open system audio best-effort — failure NEVER blocks microphone capture.
        let (mut system_handle, output_transport, system_started) = if capture_system {
            match open_system_audio(&host, anchor, tx.clone()) {
                Ok((handle, transport)) => (Some(handle), Some(transport), true),
                Err(reason) => {
                    eprintln!("Meeting system audio unavailable (recording mic only): {reason}");
                    let _ = tx.send(PipelineMessage::ChannelDown {
                        channel: MeetingChannel::System,
                        reason: MeetingGapReason::SystemAudioStalled,
                    });
                    (None, None, false)
                }
            }
        } else {
            (None, None, false)
        };

        let mut active_channels = BTreeSet::new();
        active_channels.insert(MeetingChannel::Microphone);
        if capture_system {
            active_channels.insert(MeetingChannel::System);
        }

        let frames_counter = Arc::clone(&frames_written);
        let mic_name_for_worker = mic_device_name.clone();
        let worker = match thread::Builder::new()
            .name("openramble-meeting-pipeline".into())
            .spawn(move || {
                run_pipeline_worker(
                    writer,
                    rx,
                    active_channels,
                    frames_counter,
                    mic_name_for_worker,
                    capture_system,
                    output_transport,
                )
            }) {
            Ok(worker) => worker,
            Err(err) => {
                if let Some(handle) = system_handle.take() {
                    handle.stop();
                }
                return Err(MeetingCaptureError::AudioStart(err.to_string()));
            }
        };

        if let Err(err) = mic_stream.play() {
            if let Some(handle) = system_handle.take() {
                handle.stop();
            }
            let _ = tx.send(PipelineMessage::Stop {
                requested_reason: MeetingEndReason::WriteFailed,
            });
            let _ = worker.join();
            return Err(MeetingCaptureError::from_cpal(
                err,
                MeetingCaptureError::AudioStart,
            ));
        }

        Ok(Self {
            _mic_stream: mic_stream,
            _recording: recording,
            system_handle,
            tx,
            worker: Some(worker),
            frames_written,
            system_audio_active: system_started,
            started_instant: anchor,
        })
    }

    pub fn elapsed_seconds(&self) -> f64 {
        let by_frames =
            self.frames_written.load(Ordering::Relaxed) as f64 / f64::from(MEETING_SAMPLE_RATE);
        by_frames.max(self.started_instant.elapsed().as_secs_f64())
    }

    pub fn system_audio_active(&self) -> bool {
        self.system_audio_active
    }

    /// Stop both sources, flush alignment jitter window, seal WAV + peaks, and return summary.
    pub fn stop(mut self, reason: MeetingEndReason) -> CaptureSummary {
        // Stop system audio first and microphone stream next so no new callbacks arrive.
        if let Some(handle) = self.system_handle.take() {
            handle.stop();
        }
        drop(self._mic_stream);

        let _ = self.tx.send(PipelineMessage::Stop {
            requested_reason: reason,
        });
        if let Some(worker) = self.worker.take() {
            if let Ok(summary) = worker.join() {
                return summary;
            }
        }
        CaptureSummary {
            frame_count: self.frames_written.load(Ordering::Relaxed),
            duration: self.frames_written.load(Ordering::Relaxed) as f64
                / f64::from(MEETING_SAMPLE_RATE),
            microphone_device_name: None,
            microphone_ever_delivered_audio: false,
            system_audio: SystemAudioSummary {
                was_requested: self.system_audio_active,
                ever_delivered_buffers: false,
                ever_delivered_audio: false,
                output_transport: None,
            },
            gaps: Vec::new(),
            end_reason: MeetingEndReason::WriteFailed,
        }
    }
}

/// Single serial pipeline worker: aligns incoming microphone & system blocks onto
/// one monotonic 16 kHz stereo timeline and flushes them directly to disk.
fn run_pipeline_worker(
    mut writer: MeetingWriter,
    rx: mpsc::Receiver<PipelineMessage>,
    active_channels: BTreeSet<MeetingChannel>,
    frames_written: Arc<AtomicUsize>,
    microphone_device_name: Option<String>,
    system_requested: bool,
    output_transport: Option<String>,
) -> CaptureSummary {
    let mut aligner = DualChannelAligner::new(active_channels, DEFAULT_JITTER_FRAMES);
    let mut clocks: BTreeMap<MeetingChannel, ChannelClock> = BTreeMap::new();
    clocks.insert(MeetingChannel::Microphone, ChannelClock::new(0));
    clocks.insert(MeetingChannel::System, ChannelClock::new(0));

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
        end_reason,
    }
}

fn frames_to_secs(frames: usize) -> f64 {
    frames as f64 / f64::from(MEETING_SAMPLE_RATE)
}

fn open_default_microphone(
    host: &cpal::Host,
) -> Result<(cpal::Device, cpal::SupportedStreamConfig), MeetingCaptureError> {
    let device = host
        .default_input_device()
        .ok_or(MeetingCaptureError::NoMicrophone)?;
    let config = device.default_input_config();
    #[cfg(windows)]
    let (device, config) = match config {
        Err(error) => {
            let Some(endpoint) = device.id().ok().and_then(|id| host.device_by_id(&id)) else {
                return Err(MeetingCaptureError::from_cpal(
                    error,
                    MeetingCaptureError::AudioConfig,
                ));
            };
            let config = endpoint.default_input_config();
            (endpoint, config)
        }
        Ok(config) => (device, Ok(config)),
    };
    let config =
        config.map_err(|e| MeetingCaptureError::from_cpal(e, MeetingCaptureError::AudioConfig))?;
    Ok((device, config))
}

/// Build a `cpal` input stream (works for both microphones and Windows WASAPI
/// loopback render endpoints) that converts any sample format to mono 16 kHz.
fn build_cpal_input_stream(
    device: &cpal::Device,
    supported: cpal::SupportedStreamConfig,
    channel: MeetingChannel,
    anchor: Instant,
    tx: mpsc::Sender<PipelineMessage>,
) -> Result<cpal::Stream, cpal::Error> {
    let format = supported.sample_format();
    let config: cpal::StreamConfig = supported.into();
    match format {
        SampleFormat::F32 => build_typed_input_stream::<f32>(device, config, channel, anchor, tx),
        SampleFormat::F64 => build_typed_input_stream::<f64>(device, config, channel, anchor, tx),
        SampleFormat::I8 => build_typed_input_stream::<i8>(device, config, channel, anchor, tx),
        SampleFormat::I16 => build_typed_input_stream::<i16>(device, config, channel, anchor, tx),
        SampleFormat::I24 => build_typed_input_stream::<I24>(device, config, channel, anchor, tx),
        SampleFormat::I32 => build_typed_input_stream::<i32>(device, config, channel, anchor, tx),
        SampleFormat::I64 => build_typed_input_stream::<i64>(device, config, channel, anchor, tx),
        SampleFormat::U8 => build_typed_input_stream::<u8>(device, config, channel, anchor, tx),
        SampleFormat::U16 => build_typed_input_stream::<u16>(device, config, channel, anchor, tx),
        SampleFormat::U24 => build_typed_input_stream::<U24>(device, config, channel, anchor, tx),
        SampleFormat::U32 => build_typed_input_stream::<u32>(device, config, channel, anchor, tx),
        SampleFormat::U64 => build_typed_input_stream::<u64>(device, config, channel, anchor, tx),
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
    anchor: Instant,
    tx: mpsc::Sender<PipelineMessage>,
) -> Result<cpal::Stream, cpal::Error>
where
    f32: FromSample<T>,
{
    let channels = config.channels;
    let mut resampler = StreamResampler::to_engine_rate(config.sample_rate);
    let err_tx = tx.clone();

    device.build_input_stream(
        config,
        move |data: &[T], _| {
            let mono = ramble_audio::prepare::to_mono_with(data, channels, |sample| {
                cpal::Sample::to_sample(*sample)
            });
            let samples_16k = resampler.process(&mono);
            if !samples_16k.is_empty() {
                let _ = tx.send(PipelineMessage::Block {
                    channel,
                    elapsed: anchor.elapsed(),
                    samples_16k,
                });
            }
        },
        move |error| {
            eprintln!("meeting {channel:?} stream error: {error}");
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
            let _ = err_tx.send(PipelineMessage::ChannelDown { channel, reason });
        },
        None,
    )
}

/// Platform-specific system audio (loopback / monitor) capture.
#[cfg(windows)]
fn open_system_audio(
    host: &cpal::Host,
    anchor: Instant,
    tx: mpsc::Sender<PipelineMessage>,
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
    let stream = build_cpal_input_stream(&device, config, MeetingChannel::System, anchor, tx)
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
    anchor: Instant,
    tx: mpsc::Sender<PipelineMessage>,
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
                    if let Ok(stream) = build_cpal_input_stream(
                        &device,
                        config,
                        MeetingChannel::System,
                        anchor,
                        tx.clone(),
                    ) {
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
        anchor,
        tx.clone(),
    ) {
        return Ok((handle, "pipewire-monitor".to_string()));
    }

    // 3. Fallback to PulseAudio / pipewire-pulse `parec` on `@DEFAULT_MONITOR@`.
    if let Ok(handle) = spawn_linux_pcm_monitor("parec", &PAREC_ARGS, anchor, tx) {
        return Ok((handle, "pulseaudio-monitor".to_string()));
    }

    Err("no PipeWire/PulseAudio monitor source available".into())
}

#[cfg(not(any(windows, target_os = "linux")))]
fn open_system_audio(
    host: &cpal::Host,
    anchor: Instant,
    tx: mpsc::Sender<PipelineMessage>,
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
                    if let Ok(stream) = build_cpal_input_stream(
                        &device,
                        config,
                        MeetingChannel::System,
                        anchor,
                        tx.clone(),
                    ) {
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
    anchor: Instant,
    tx: mpsc::Sender<PipelineMessage>,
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
    let child_arc = Arc::new(std::sync::Mutex::new(Some(child)));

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
                            let _ = tx.send(PipelineMessage::ChannelDown {
                                channel: MeetingChannel::System,
                                reason: MeetingGapReason::SystemAudioStalled,
                            });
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
                        let samples_16k = decode_s16le_pcm(&bytes);
                        if !samples_16k.is_empty() {
                            let _ = tx.send(PipelineMessage::Block {
                                channel: MeetingChannel::System,
                                elapsed: anchor.elapsed(),
                                samples_16k,
                            });
                        }
                    }
                    Err(_) => {
                        if !stop_reader.load(Ordering::Relaxed) {
                            let _ = tx.send(PipelineMessage::ChannelDown {
                                channel: MeetingChannel::System,
                                reason: MeetingGapReason::SystemAudioStalled,
                            });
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
}
