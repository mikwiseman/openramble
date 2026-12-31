//! Meeting segment planner (`MeetingSegmentPolicy`) and paragraph assembler
//! (`MeetingUtteranceAssembler`).
//!
//! Direct Rust port of:
//! - `Packages/DictationCore/Sources/DictationCore/MeetingSegmentPolicy.swift`
//! - `Packages/DictationCore/Sources/DictationCore/MeetingUtteranceAssembler.swift`
//!
//! Uses the exact same `ramble_core::segmenter::SpeechSegmenter` parameters
//! (`minimumSegment = 10 s`, `hardCap = 20 s`, `forcedCutWindow = 1 s`,
//! `speechPeak = 0.02` mic / `0.005` system).

use super::format::{MeetingChannel, MeetingSegmentRef, MeetingUtterance, MEETING_SAMPLE_RATE};
use ramble_core::segmenter::{peak_magnitude, SegmenterParameters, SpeechSegmenter};
use std::time::Duration;

/// How much silence a segment may begin with (1 s, matching macOS).
const LEADING_SILENCE: Duration = Duration::from_secs(1);

/// Tuning parameters for [`MeetingSegmentPolicy`].
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct MeetingSegmentParameters {
    pub speech: SegmenterParameters,
    pub hard_cap: Duration,
    pub forced_cut_window: Duration,
    pub preserve_quiet_audio: bool,
}

impl MeetingSegmentParameters {
    /// Default meeting parameters (`minimumSegment = 10 s`, `hardCap = 20 s`,
    /// `forcedCutWindow = 1 s`).
    pub fn meeting() -> Self {
        Self {
            speech: SegmenterParameters {
                minimum_segment: Duration::from_secs(10),
                ..SegmenterParameters::default()
            },
            hard_cap: Duration::from_secs(20),
            forced_cut_window: Duration::from_secs(1),
            preserve_quiet_audio: false,
        }
    }

    /// Channel-specific capture defaults: `0.02` for microphone, `0.005` for
    /// system audio. The Mac also reads a quiet voice in the microphone
    /// (`Parameters.quietVoice`); this app doesn't yet.
    pub fn capture(channel: MeetingChannel) -> Self {
        let mut params = Self::meeting();
        if channel == MeetingChannel::System {
            params.speech.speech_peak = 0.005;
        }
        params
    }
}

#[derive(Debug, Clone, Copy)]
struct ObservedFrame {
    peak: f32,
    count: usize,
}

/// Pure per-channel segment planner with pause cuts and a 20 s hard cap.
#[derive(Debug, Clone)]
pub struct MeetingSegmentPolicy {
    channel: MeetingChannel,
    parameters: MeetingSegmentParameters,
    sample_rate: u32,
    segmenter: SpeechSegmenter,
    segment_start: usize,
    end: usize,
    heard_speech: bool,
    recent: Vec<ObservedFrame>,
    recent_frames: usize,
}

impl MeetingSegmentPolicy {
    pub fn new(channel: MeetingChannel) -> Self {
        Self::with_parameters(
            channel,
            MeetingSegmentParameters::capture(channel),
            MEETING_SAMPLE_RATE,
            0,
        )
    }

    pub fn with_parameters(
        channel: MeetingChannel,
        parameters: MeetingSegmentParameters,
        sample_rate: u32,
        start_frame: usize,
    ) -> Self {
        Self {
            channel,
            parameters,
            sample_rate,
            segmenter: SpeechSegmenter::with_parameters(parameters.speech, sample_rate),
            segment_start: start_frame,
            end: start_frame,
            heard_speech: false,
            recent: Vec::new(),
            recent_frames: 0,
        }
    }

    fn frames(&self, duration: Duration) -> usize {
        (duration.as_secs_f64() * f64::from(self.sample_rate)) as usize
    }

    pub fn pending_frames(&self) -> usize {
        self.end.saturating_sub(self.segment_start)
    }

    /// Feed one block's peak and frame count; returns a completed segment if
    /// this block closed one.
    pub fn observe(&mut self, peak: f32, count: usize) -> Option<MeetingSegmentRef> {
        self.end += count;
        if peak >= self.parameters.speech.speech_peak {
            self.heard_speech = true;
        }
        self.remember(ObservedFrame { peak, count });

        // Slide start forward over leading silence before the first word.
        let leading = self.frames(LEADING_SILENCE);
        if !self.heard_speech
            && !self.parameters.preserve_quiet_audio
            && self.pending_frames() > leading
        {
            self.segment_start = self.end - leading;
            self.segmenter.reset();
            let _ = self.segmenter.observe(0.0, leading);
            return None;
        }

        if let Some(cut) = self.segmenter.observe(peak, count) {
            let segment = MeetingSegmentRef::new(self.channel, self.segment_start, cut);
            self.segment_start += cut;
            self.heard_speech = false;
            self.recent.clear();
            self.recent_frames = 0;
            return Some(segment);
        }

        if (self.heard_speech || self.parameters.preserve_quiet_audio)
            && self.pending_frames() >= self.frames(self.parameters.hard_cap)
            && !self.recent.is_empty()
        {
            return Some(self.force_cut());
        }

        None
    }

    /// Emit any remaining spoken tail at the end of the recording.
    pub fn flush(&mut self) -> Option<MeetingSegmentRef> {
        let segment = if (self.heard_speech || self.parameters.preserve_quiet_audio)
            && self.end > self.segment_start
        {
            Some(MeetingSegmentRef::new(
                self.channel,
                self.segment_start,
                self.end - self.segment_start,
            ))
        } else {
            None
        };
        self.segment_start = self.end;
        self.segmenter.reset();
        self.heard_speech = false;
        self.recent.clear();
        self.recent_frames = 0;
        segment
    }

    fn remember(&mut self, frame: ObservedFrame) {
        self.recent.push(frame);
        self.recent_frames += frame.count;
        let window = self.frames(self.parameters.forced_cut_window);
        while self.recent.len() > 1 && self.recent_frames - self.recent[0].count >= window {
            let removed = self.recent.remove(0);
            self.recent_frames -= removed.count;
        }
    }

    /// Cut at the end of the quietest frame inside `forced_cut_window` (ties
    /// go to the newest frame), then replay the trailing frames into a fresh
    /// segmenter so nothing is dropped.
    fn force_cut(&mut self) -> MeetingSegmentRef {
        let mut quietest = 0usize;
        for index in 0..self.recent.len() {
            if self.recent[index].peak <= self.recent[quietest].peak {
                quietest = index;
            }
        }
        let after = self.recent[quietest + 1..].to_vec();
        let remainder: usize = after.iter().map(|f| f.count).sum();
        let cut_frame = self.end - remainder;
        let segment = MeetingSegmentRef::new(
            self.channel,
            self.segment_start,
            cut_frame - self.segment_start,
        );

        self.segment_start = cut_frame;
        self.segmenter.reset();
        self.heard_speech = false;
        self.recent.clear();
        self.recent_frames = 0;
        for frame in after {
            let _ = self.segmenter.observe(frame.peak, frame.count);
            if frame.peak >= self.parameters.speech.speech_peak {
                self.heard_speech = true;
            }
            self.remember(frame);
        }
        segment
    }
}

/// Plan segments over one full channel buffer in 100 ms steps.
pub fn plan_channel_segments(
    channel: MeetingChannel,
    samples: &[f32],
    sample_rate: u32,
) -> Vec<MeetingSegmentRef> {
    let mut policy = MeetingSegmentPolicy::with_parameters(
        channel,
        MeetingSegmentParameters::capture(channel),
        sample_rate,
        0,
    );
    let step = (sample_rate / 10).max(1) as usize; // 100 ms frames
    let mut segments = Vec::new();
    for chunk in samples.chunks(step) {
        if let Some(seg) = policy.observe(peak_magnitude(chunk), chunk.len()) {
            segments.push(seg);
        }
    }
    if let Some(tail) = policy.flush() {
        segments.push(tail);
    }
    segments
}

/// One decoded segment on the recording's timeline, ready for paragraph assembly.
#[derive(Debug, Clone, PartialEq)]
pub struct DecodedSegment {
    pub channel: MeetingChannel,
    pub start: f64,
    pub end: f64,
    pub text: String,
    pub is_failed: bool,
}

/// Merges decoded segments into readable speaker paragraphs.
///
/// Exact port of `MeetingUtteranceAssembler.swift` (`gap = 1.2 s`,
/// `softDuration = 12 s`, `hardDuration = 40 s`).
#[derive(Debug, Clone)]
pub struct MeetingUtteranceAssembler {
    gap: f64,
    soft_duration: f64,
    hard_duration: f64,
    open: Option<MeetingUtterance>,
}

impl Default for MeetingUtteranceAssembler {
    fn default() -> Self {
        Self {
            gap: 1.2,
            soft_duration: 12.0,
            hard_duration: 40.0,
            open: None,
        }
    }
}

impl MeetingUtteranceAssembler {
    pub fn append(&mut self, segment: DecodedSegment) -> Vec<MeetingUtterance> {
        let text = segment.text.trim();
        if !segment.is_failed && text.is_empty() {
            return Vec::new();
        }
        let mut closed = Vec::new();
        if let Some(current) = self.open.as_ref() {
            if self.should_close(current, &segment) {
                closed.push(self.open.take().expect("just checked"));
            }
        }
        if let Some(current) = self.open.as_mut() {
            if !segment.is_failed {
                current.end = current.end.max(segment.end);
                if current.text.is_empty() {
                    current.text = text.to_string();
                } else {
                    current.text.push(' ');
                    current.text.push_str(text);
                }
                return closed;
            }
        }
        let next = MeetingUtterance::new(
            segment.channel,
            segment.start,
            segment.end,
            if segment.is_failed { "" } else { text },
            segment.is_failed,
        );
        if segment.is_failed {
            closed.push(next);
            self.open = None;
        } else {
            self.open = Some(next);
        }
        closed
    }

    pub fn flush(&mut self) -> Vec<MeetingUtterance> {
        self.open.take().into_iter().collect()
    }

    fn should_close(&self, current: &MeetingUtterance, next: &DecodedSegment) -> bool {
        if current.is_failed || next.is_failed {
            return true;
        }
        if next.channel != current.channel {
            return true;
        }
        if next.start - current.end > self.gap {
            return true;
        }
        let duration = current.end - current.start;
        if duration >= self.hard_duration {
            return true;
        }
        if duration >= self.soft_duration && ends_sentence(&current.text) {
            return true;
        }
        false
    }
}

fn ends_sentence(text: &str) -> bool {
    for ch in text.chars().rev() {
        if matches!(ch, '"' | '\'' | '»' | ')' | ']' | '”' | '’') {
            continue;
        }
        return matches!(ch, '.' | '!' | '?' | '…');
    }
    false
}

#[cfg(test)]
mod tests {
    use super::*;

    fn frames(secs: f64) -> usize {
        (secs * 16_000.0) as usize
    }

    #[test]
    fn speech_peak_thresholds_match_macos_mic_002_and_system_0005() {
        // Quiet 0.01 audio is ignored on microphone (< 0.02) but captured on system (>= 0.005).
        let quiet_voice = vec![0.01_f32; frames(3.0)];
        let mic_segs = plan_channel_segments(MeetingChannel::Microphone, &quiet_voice, 16_000);
        let sys_segs = plan_channel_segments(MeetingChannel::System, &quiet_voice, 16_000);

        assert!(mic_segs.is_empty(), "0.01 must stay below mic 0.02 floor");
        assert_eq!(sys_segs.len(), 1, "0.01 must clear system 0.005 floor");
        assert_eq!(sys_segs[0].channel, MeetingChannel::System);
        assert_eq!(sys_segs[0].start_frame, 0);
        assert_eq!(sys_segs[0].frame_count, frames(3.0));
    }

    #[test]
    fn leading_silence_slides_forward_keeping_one_second_pad() {
        let mut policy = MeetingSegmentPolicy::new(MeetingChannel::Microphone);
        // 5 seconds of silence, then 2 seconds of speech.
        for _ in 0..50 {
            assert!(policy.observe(0.0, 1_600).is_none());
        }
        for _ in 0..20 {
            assert!(policy.observe(0.3, 1_600).is_none());
        }
        let tail = policy.flush().expect("speech tail must be emitted");
        // 1 second of leading silence before speech at frame 80_000 => start at 64_000.
        assert_eq!(tail.start_frame, frames(4.0));
        assert_eq!(tail.frame_count, frames(3.0));
    }

    #[test]
    fn continuous_speech_forces_cut_at_20s_hard_cap_on_quietest_frame_in_last_second() {
        let mut policy = MeetingSegmentPolicy::new(MeetingChannel::Microphone);
        let mut emitted = Vec::new();
        // 19 seconds of loud continuous speech (0.4), then 1 second containing a dip (0.05) at 19.4 s.
        for tenth in 0..200 {
            let peak = if tenth == 194 { 0.05 } else { 0.4 };
            if let Some(seg) = policy.observe(peak, 1_600) {
                emitted.push(seg);
            }
        }
        assert_eq!(emitted.len(), 1, "hardCap at 20 s must force a cut");
        // Cut should land right after frame 194 (i.e. 19.5 s = 312_000 frames).
        assert_eq!(emitted[0].start_frame, 0);
        assert_eq!(emitted[0].frame_count, frames(19.5));

        let tail = policy.flush().expect("remainder after forced cut");
        assert_eq!(tail.start_frame, frames(19.5));
        assert_eq!(tail.frame_count, frames(0.5));
    }

    #[test]
    fn utterance_assembler_merges_same_speaker_and_splits_on_channel_change() {
        let mut asm = MeetingUtteranceAssembler::default();
        assert!(asm
            .append(DecodedSegment {
                channel: MeetingChannel::Microphone,
                start: 0.0,
                end: 3.0,
                text: "First part.".into(),
                is_failed: false,
            })
            .is_empty());
        assert!(asm
            .append(DecodedSegment {
                channel: MeetingChannel::Microphone,
                start: 3.5,
                end: 6.0,
                text: "Second part.".into(),
                is_failed: false,
            })
            .is_empty());
        let closed = asm.append(DecodedSegment {
            channel: MeetingChannel::System,
            start: 6.2,
            end: 8.0,
            text: "Reply from them.".into(),
            is_failed: false,
        });
        assert_eq!(closed.len(), 1);
        assert_eq!(closed[0].channel, MeetingChannel::Microphone);
        assert_eq!(closed[0].text, "First part. Second part.");

        let rest = asm.flush();
        assert_eq!(rest.len(), 1);
        assert_eq!(rest[0].channel, MeetingChannel::System);
        assert_eq!(rest[0].text, "Reply from them.");
    }
}
