//! Dual-channel timeline alignment (`ChannelClock` + `DualChannelAligner`) and
//! drift-free streaming resampling to 16 kHz.
//!
//! Direct Rust port of `ChannelClock.swift` and `DualChannelAligner.swift`.
//! Pure logic — no I/O, no audio hardware, no OS clock — so every edge case
//! (late blocks, dead channel silence fill, clock skew resync) is tested cleanly.

use super::format::{MeetingChannel, MEETING_SAMPLE_RATE};
use std::collections::{BTreeMap, BTreeSet};

/// 50 ms at 16 kHz, matching `ChannelClock.defaultResyncThresholdFrames`.
pub const DEFAULT_RESYNC_THRESHOLD_FRAMES: usize = 800;

/// 320 ms at 16 kHz, matching `DualChannelAligner.defaultJitterFrames`.
pub const DEFAULT_JITTER_FRAMES: usize = 5_120;

/// Where a block of audio lands on the recording's 16 kHz timeline.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Placement {
    Contiguous {
        start_frame: usize,
    },
    Resynchronized {
        start_frame: usize,
        skew_frames: isize,
    },
}

impl Placement {
    pub fn start_frame(self) -> usize {
        match self {
            Placement::Contiguous { start_frame }
            | Placement::Resynchronized { start_frame, .. } => start_frame,
        }
    }
}

/// Coarse host-time anchor + fine running sample count for one audio stream.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ChannelClock {
    resync_threshold_frames: usize,
    base_frame: usize,
    expected_next: Option<usize>,
}

impl ChannelClock {
    pub fn new(start_frame: usize) -> Self {
        Self::with_threshold(DEFAULT_RESYNC_THRESHOLD_FRAMES, start_frame)
    }

    pub fn with_threshold(resync_threshold_frames: usize, start_frame: usize) -> Self {
        Self {
            resync_threshold_frames,
            base_frame: start_frame,
            expected_next: None,
        }
    }

    pub fn place(&mut self, host_frame: Option<usize>, sample_count: usize) -> Placement {
        let placement = match (host_frame, self.expected_next) {
            (None, None) => Placement::Contiguous {
                start_frame: self.base_frame,
            },
            (None, Some(expected)) => Placement::Contiguous {
                start_frame: expected,
            },
            (Some(host), None) => Placement::Contiguous {
                start_frame: host.max(self.base_frame),
            },
            (Some(host), Some(expected)) => {
                let skew = host as isize - expected as isize;
                if skew.unsigned_abs() > self.resync_threshold_frames {
                    Placement::Resynchronized {
                        start_frame: host.max(self.base_frame),
                        skew_frames: skew,
                    }
                } else {
                    Placement::Contiguous {
                        start_frame: expected,
                    }
                }
            }
        };
        self.expected_next = Some(placement.start_frame().saturating_add(sample_count));
        placement
    }

    pub fn reset(&mut self, start_frame: usize) {
        self.base_frame = start_frame;
        self.expected_next = None;
    }
}

/// One sample-locked stereo stretch emitted by [`DualChannelAligner`].
#[derive(Debug, Clone, PartialEq)]
pub struct Emission {
    pub start_frame: usize,
    pub microphone: Vec<f32>,
    pub system: Vec<f32>,
}

impl Emission {
    pub fn frame_count(&self) -> usize {
        self.microphone.len()
    }
}

#[derive(Debug, Clone)]
struct PendingBlock {
    start: usize,
    samples: Vec<f32>,
}

impl PendingBlock {
    fn end(&self) -> usize {
        self.start + self.samples.len()
    }
}

/// Two independently timed mono streams aligned onto one monotonic 16 kHz stereo timeline.
///
/// One dead or stalled channel never blocks the file: missing spans on an active
/// channel are filled with silence and counted in `gap_frames`.
#[derive(Debug, Clone)]
pub struct DualChannelAligner {
    jitter_frames: usize,
    active_channels: BTreeSet<MeetingChannel>,
    pending: BTreeMap<MeetingChannel, Vec<PendingBlock>>,
    emitted_frames: usize,
    newest_frame_seen: usize,
    gap_frames: BTreeMap<MeetingChannel, usize>,
    dropped_late_frames: BTreeMap<MeetingChannel, usize>,
}

impl DualChannelAligner {
    pub fn new(active_channels: BTreeSet<MeetingChannel>, jitter_frames: usize) -> Self {
        Self {
            jitter_frames,
            active_channels,
            pending: BTreeMap::new(),
            emitted_frames: 0,
            newest_frame_seen: 0,
            gap_frames: BTreeMap::new(),
            dropped_late_frames: BTreeMap::new(),
        }
    }

    pub fn emitted_frames(&self) -> usize {
        self.emitted_frames
    }

    pub fn gap_frames(&self, channel: MeetingChannel) -> usize {
        self.gap_frames.get(&channel).copied().unwrap_or(0)
    }

    pub fn dropped_late_frames(&self, channel: MeetingChannel) -> usize {
        self.dropped_late_frames.get(&channel).copied().unwrap_or(0)
    }

    pub fn reset(&mut self, to_frame: usize) {
        self.pending.clear();
        self.emitted_frames = to_frame;
        self.newest_frame_seen = to_frame;
        self.gap_frames.clear();
        self.dropped_late_frames.clear();
    }

    pub fn ingest(
        &mut self,
        channel: MeetingChannel,
        mut start_frame: usize,
        mut samples: Vec<f32>,
    ) {
        if start_frame < self.emitted_frames {
            let late = samples.len().min(self.emitted_frames - start_frame);
            *self.dropped_late_frames.entry(channel).or_insert(0) += late;
            samples.drain(..late);
            start_frame = self.emitted_frames;
        }
        if samples.is_empty() {
            return;
        }

        let block = PendingBlock {
            start: start_frame,
            samples,
        };
        let end = block.end();
        let blocks = self.pending.entry(channel).or_default();
        let insert_at = blocks
            .iter()
            .position(|existing| existing.start > block.start)
            .unwrap_or(blocks.len());
        blocks.insert(insert_at, block);
        if end > self.newest_frame_seen {
            self.newest_frame_seen = end;
        }
    }

    /// Emit everything older than `jitter_frames` behind the newest frame seen.
    pub fn drain(&mut self) -> Option<Emission> {
        let target = self.newest_frame_seen.saturating_sub(self.jitter_frames);
        self.emit(target)
    }

    /// Flush all buffered audio at the end of a recording.
    pub fn flush(&mut self) -> Option<Emission> {
        self.emit(self.newest_frame_seen)
    }

    fn emit(&mut self, target: usize) -> Option<Emission> {
        if target <= self.emitted_frames {
            return None;
        }
        let count = target - self.emitted_frames;
        let base = self.emitted_frames;
        let microphone = self.take(MeetingChannel::Microphone, base, count);
        let system = self.take(MeetingChannel::System, base, count);
        self.emitted_frames = target;
        Some(Emission {
            start_frame: base,
            microphone,
            system,
        })
    }

    fn take(&mut self, channel: MeetingChannel, base: usize, count: usize) -> Vec<f32> {
        let mut out = vec![0.0_f32; count];
        if !self.active_channels.contains(&channel) {
            return out;
        }
        let end_window = base + count;
        let mut covered = 0usize;
        let mut remaining = Vec::new();
        let existing = self.pending.remove(&channel).unwrap_or_default();

        for block in existing {
            if block.end() <= base {
                continue;
            }
            if block.start >= end_window {
                remaining.push(block);
                continue;
            }
            let from = block.start.max(base);
            let to = block.end().min(end_window);
            let len = to - from;
            let src_offset = from - block.start;
            let dst_offset = from - base;
            out[dst_offset..dst_offset + len]
                .copy_from_slice(&block.samples[src_offset..src_offset + len]);
            covered += len;

            if block.end() > end_window {
                let keep_from = end_window - block.start;
                remaining.push(PendingBlock {
                    start: end_window,
                    samples: block.samples[keep_from..].to_vec(),
                });
            }
        }

        if !remaining.is_empty() {
            self.pending.insert(channel, remaining);
        }
        *self.gap_frames.entry(channel).or_insert(0) += count.saturating_sub(covered);
        out
    }
}

/// Stateful anti-aliased windowed-sinc streaming resampler to 16 kHz mono.
///
/// Keeps a small input ring and continuous fractional phase so live chunks
/// from 44.1 kHz / 48 kHz / 96 kHz devices concatenate with zero boundary
/// clicks and zero cumulative sample drift over multi-hour meetings.
pub struct StreamResampler {
    from_rate: u32,
    to_rate: u32,
    step: f64,
    cutoff: f64,
    half_width: usize,
    buffer: Vec<f32>,
    phase: f64,
}

impl StreamResampler {
    pub fn to_engine_rate(from_rate: u32) -> Self {
        Self::new(from_rate, MEETING_SAMPLE_RATE)
    }

    pub fn new(from_rate: u32, to_rate: u32) -> Self {
        let safe_from = from_rate.max(1);
        let safe_to = to_rate.max(1);
        let step = f64::from(safe_from) / f64::from(safe_to);
        // Anti-aliasing cutoff below Nyquist of target rate.
        let cutoff = (0.45 / step.max(1.0)).min(0.45);
        let half_width = if safe_from == safe_to {
            0
        } else {
            ((8.0 * step.max(1.0)).ceil() as usize).clamp(8, 64)
        };
        Self {
            from_rate: safe_from,
            to_rate: safe_to,
            step,
            cutoff,
            half_width,
            buffer: vec![0.0_f32; half_width],
            phase: half_width as f64,
        }
    }

    /// Push mono input samples at `from_rate` and receive resampled `to_rate` samples.
    pub fn process(&mut self, input: &[f32]) -> Vec<f32> {
        if input.is_empty() {
            return Vec::new();
        }
        if self.from_rate == self.to_rate {
            return input.to_vec();
        }

        self.buffer.extend_from_slice(input);
        let needed_after = self.half_width + 1;
        if self.buffer.len() <= needed_after {
            return Vec::new();
        }

        let max_pos = (self.buffer.len() - needed_after) as f64;
        let estimated = ((max_pos - self.phase) / self.step).max(0.0) as usize + 2;
        let mut out = Vec::with_capacity(estimated);

        let hw = self.half_width as isize;
        let hw_f = self.half_width as f64;
        let scale = 2.0 * self.cutoff;

        while self.phase < max_pos {
            let center = self.phase.floor() as isize;
            let frac = self.phase - center as f64;
            let mut sum = 0.0_f64;
            let mut norm = 0.0_f64;

            for k in -hw..=hw {
                let idx = center + k;
                if idx < 0 || (idx as usize) >= self.buffer.len() {
                    continue;
                }
                let x = k as f64 - frac;
                let win_pos = x / hw_f;
                if win_pos.abs() >= 1.0 {
                    continue;
                }
                // Hann window over [-half_width, +half_width]
                let window = 0.5 * (1.0 + (std::f64::consts::PI * win_pos).cos());
                let arg = std::f64::consts::PI * scale * x;
                let sinc = if arg.abs() < 1e-9 {
                    1.0
                } else {
                    arg.sin() / arg
                };
                let weight = sinc * window * scale;
                sum += f64::from(self.buffer[idx as usize]) * weight;
                norm += weight;
            }
            let sample = if norm.abs() > 1e-9 {
                (sum / norm) as f32
            } else {
                0.0
            };
            out.push(sample);
            self.phase += self.step;
        }

        // Discard consumed samples while preserving left filter history.
        let keep_from = (self.phase.floor() as usize).saturating_sub(self.half_width);
        if keep_from > 0 && keep_from <= self.buffer.len() {
            self.buffer.drain(..keep_from);
            self.phase -= keep_from as f64;
        }
        out
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn channel_clock_uses_sample_count_within_threshold_and_resyncs_beyond() {
        let mut clock = ChannelClock::new(0);
        assert_eq!(
            clock.place(Some(100), 1_600),
            Placement::Contiguous { start_frame: 100 }
        );
        // 200 frames of jitter <= 800 threshold stays contiguous.
        assert_eq!(
            clock.place(Some(1_900), 1_600),
            Placement::Contiguous { start_frame: 1_700 }
        );
        // 1,200 frames skew > 800 resynchronizes.
        assert_eq!(
            clock.place(Some(4_500), 1_600),
            Placement::Resynchronized {
                start_frame: 4_500,
                skew_frames: 1_200
            }
        );
    }

    #[test]
    fn dead_system_channel_fills_silence_without_blocking_microphone() {
        let active = BTreeSet::from([MeetingChannel::Microphone, MeetingChannel::System]);
        let mut aligner = DualChannelAligner::new(active, 1_600);

        aligner.ingest(MeetingChannel::Microphone, 0, vec![0.5; 4_800]);
        let emission = aligner.drain().expect("mic must advance without system");
        assert_eq!(emission.start_frame, 0);
        assert_eq!(emission.frame_count(), 3_200);
        assert!(emission.microphone.iter().all(|&s| (s - 0.5).abs() < 1e-6));
        assert!(emission.system.iter().all(|&s| s == 0.0));
        assert_eq!(aligner.gap_frames(MeetingChannel::System), 3_200);
        assert_eq!(aligner.gap_frames(MeetingChannel::Microphone), 0);

        // System wakes up at frame 3200; flush emits both aligned.
        aligner.ingest(MeetingChannel::System, 3_200, vec![-0.25; 1_600]);
        let tail = aligner.flush().unwrap();
        assert_eq!(tail.start_frame, 3_200);
        assert_eq!(tail.frame_count(), 1_600);
        assert!(tail.microphone.iter().all(|&s| (s - 0.5).abs() < 1e-6));
        assert!(tail.system.iter().all(|&s| (s + 0.25).abs() < 1e-6));
    }

    #[test]
    fn streaming_resampler_converts_48khz_chunks_to_16khz_smoothly() {
        let mut resampler = StreamResampler::to_engine_rate(48_000);
        let mut out = Vec::new();
        // Feed 1 second of 440 Hz sine wave in 20 ms chunks (960 samples at 48 kHz).
        for chunk_idx in 0..50 {
            let chunk: Vec<f32> = (0..960)
                .map(|i| {
                    let t = (chunk_idx * 960 + i) as f32 / 48_000.0;
                    (t * 440.0 * std::f32::consts::TAU).sin() * 0.5
                })
                .collect();
            out.extend(resampler.process(&chunk));
        }
        // ~16,000 samples (minus small filter lookahead latency).
        assert!(
            (15_950..=16_050).contains(&out.len()),
            "got {} samples",
            out.len()
        );
        // Steady-state amplitude should stay close to 0.5 with no boundary spikes.
        let peak = out[100..out.len() - 100]
            .iter()
            .fold(0.0_f32, |acc, &s| acc.max(s.abs()));
        assert!((0.46..=0.54).contains(&peak), "peak={peak}");
    }
}
