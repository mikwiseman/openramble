//! Where a live take may be cut so the engine can start work before the person
//! stops talking.
//!
//! Direct port of `Packages/DictationCore/Sources/DictationCore/SpeechSegmenter.swift`.
//! Pure logic with no I/O, clock, or audio device: frame peaks and sample counts
//! go in, cut offsets come out.
//!
//! **The one rule that makes this safe: a cut is only ever placed inside
//! silence.** Never through speech, whatever it costs in latency. When someone
//! talks without pausing, no cut is offered and the segment simply grows, so
//! the take behaves like a whole-take decode rather than splitting words.

use std::time::Duration;

/// Default peak amplitude threshold above which a frame counts as speech.
pub const DEFAULT_SPEECH_PEAK: f32 = 0.02;

/// Tuning parameters for [`SpeechSegmenter`], matching the measured macOS defaults.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct SegmenterParameters {
    /// Silence at least this long may carry a cut (default: 700 ms).
    pub minimum_pause: Duration,
    /// Minimum pending audio before a pause is worth spending (default: 15 s).
    pub minimum_segment: Duration,
    /// Never hand the engine less than this (default: 2 s).
    pub minimum_submission: Duration,
    /// Once pending audio passes this, accept shorter pauses (default: 30 s).
    pub relax_after: Duration,
    /// Shortest pause accepted once `relax_after` has passed (default: 350 ms).
    pub relaxed_pause: Duration,
    /// A frame at or above this peak counts as speech (default: 0.02).
    pub speech_peak: f32,
}

impl Default for SegmenterParameters {
    fn default() -> Self {
        Self {
            minimum_pause: Duration::from_millis(700),
            minimum_segment: Duration::from_secs(15),
            minimum_submission: Duration::from_secs(2),
            relax_after: Duration::from_secs(30),
            relaxed_pause: Duration::from_millis(350),
            speech_peak: DEFAULT_SPEECH_PEAK,
        }
    }
}

/// Incremental pause detector that decides safe segment cut offsets during recording.
#[derive(Debug, Clone, PartialEq)]
pub struct SpeechSegmenter {
    parameters: SegmenterParameters,
    sample_rate: u32,
    pending_samples: usize,
    quiet_samples: Option<usize>,
    heard_speech: bool,
}

impl SpeechSegmenter {
    /// Create a segmenter with the shipped default parameters at `sample_rate` Hz.
    pub fn new(sample_rate: u32) -> Self {
        Self::with_parameters(SegmenterParameters::default(), sample_rate)
    }

    /// Create a segmenter with explicit parameters at `sample_rate` Hz.
    pub fn with_parameters(parameters: SegmenterParameters, sample_rate: u32) -> Self {
        Self {
            parameters,
            sample_rate,
            pending_samples: 0,
            quiet_samples: None,
            heard_speech: false,
        }
    }

    pub fn parameters(&self) -> SegmenterParameters {
        self.parameters
    }

    pub fn sample_rate(&self) -> u32 {
        self.sample_rate
    }

    fn samples(&self, duration: Duration) -> usize {
        (duration.as_secs_f64() * f64::from(self.sample_rate)) as usize
    }

    /// The pause length currently required to offer a cut, in samples.
    pub fn required_pause_samples(&self) -> usize {
        if self.pending_samples >= self.samples(self.parameters.relax_after) {
            self.samples(self.parameters.relaxed_pause)
        } else {
            self.samples(self.parameters.minimum_pause)
        }
    }

    /// Feed one frame of committed audio.
    ///
    /// `peak` is the frame's maximum absolute sample magnitude and `count` its
    /// sample count. Returns the cut offset **within the pending segment** when
    /// a qualifying pause is reached, or `None` to keep accumulating.
    ///
    /// The cut lands at the midpoint of the silence that earned it, leaving
    /// quiet on both sides of the seam.
    pub fn observe(&mut self, peak: f32, count: usize) -> Option<usize> {
        self.pending_samples += count;

        if peak >= self.parameters.speech_peak {
            self.heard_speech = true;
            self.quiet_samples = None;
            return None;
        }

        // Silence before the first word is not a pause between words.
        if !self.heard_speech {
            return None;
        }

        let quiet = self.quiet_samples.unwrap_or(0) + count;
        self.quiet_samples = Some(quiet);

        if quiet < self.required_pause_samples() {
            return None;
        }
        if self.pending_samples < self.samples(self.parameters.minimum_segment) {
            return None;
        }

        let cut = self.pending_samples - quiet / 2;

        // Never ship less than the engine can be trusted with.
        if cut < self.samples(self.parameters.minimum_submission) {
            return None;
        }

        self.pending_samples -= cut;
        self.quiet_samples = Some(quiet - quiet / 2);
        self.heard_speech = false;
        Some(cut)
    }

    /// Forget the pending segment, ready for a new take.
    pub fn reset(&mut self) {
        self.pending_samples = 0;
        self.quiet_samples = None;
        self.heard_speech = false;
    }

    /// Whether the pending audio is long enough to hand to the engine on its own.
    pub fn pending_is_submittable(&self) -> bool {
        self.pending_samples >= self.samples(self.parameters.minimum_submission)
    }

    /// How many samples are waiting in the current pending segment.
    pub fn pending_sample_count(&self) -> usize {
        self.pending_samples
    }
}

/// Peak absolute magnitude of a PCM frame.
pub fn peak_magnitude(samples: &[f32]) -> f32 {
    samples
        .iter()
        .fold(0.0_f32, |peak, &sample| peak.max(sample.abs()))
}

/// Decide how many already-recognized segments to keep and where the final tail
/// begins when a streamed take ends.
///
/// If the remaining tail is shorter than `min_tail_samples`, the last committed
/// segment is folded back into the tail so the decoder never receives an
/// unreliable sub-2-second fragment on its own.
///
/// Returns `(kept_segment_count, tail_start_sample)`.
pub fn tail_start_after_segments(
    total_samples: usize,
    segment_sample_counts: &[usize],
    min_tail_samples: usize,
) -> (usize, usize) {
    let consumed: usize = segment_sample_counts.iter().sum();
    let mut kept = segment_sample_counts.len();
    let mut tail_start = consumed.min(total_samples);

    if total_samples.saturating_sub(tail_start) < min_tail_samples {
        if let Some(&last) = segment_sample_counts.last() {
            kept -= 1;
            tail_start = tail_start.saturating_sub(last);
        }
    }

    (kept, tail_start)
}

#[cfg(test)]
mod tests {
    use super::*;

    const RATE: u32 = 16_000;
    const FRAME: usize = 2048;
    const SPEECH: f32 = 0.5;
    const QUIET: f32 = 0.0;

    fn samples(seconds: f64) -> usize {
        (seconds * f64::from(RATE)) as usize
    }

    fn mechanism() -> SegmenterParameters {
        SegmenterParameters {
            minimum_pause: Duration::from_millis(700),
            minimum_segment: Duration::from_secs(4),
            ..SegmenterParameters::default()
        }
    }

    fn feed(segmenter: &mut SpeechSegmenter, level: f32, seconds: f64) -> Vec<usize> {
        let mut cuts = Vec::new();
        let mut remaining = samples(seconds);
        while remaining > 0 {
            let count = FRAME.min(remaining);
            if let Some(cut) = segmenter.observe(level, count) {
                cuts.push(cut);
            }
            remaining -= count;
        }
        cuts
    }

    #[test]
    fn unbroken_speech_is_never_cut() {
        let mut segmenter = SpeechSegmenter::new(RATE);
        let cuts = feed(&mut segmenter, SPEECH, 300.0);
        assert!(cuts.is_empty(), "speech must never be cut");
    }

    #[test]
    fn a_pause_shorter_than_required_does_not_cut() {
        let mut segmenter = SpeechSegmenter::new(RATE);
        feed(&mut segmenter, SPEECH, 10.0);
        let cuts = feed(&mut segmenter, QUIET, 0.4);
        assert!(cuts.is_empty());
    }

    #[test]
    fn silence_before_the_first_word_is_not_a_pause() {
        let mut segmenter = SpeechSegmenter::new(RATE);
        let cuts = feed(&mut segmenter, QUIET, 10.0);
        assert!(cuts.is_empty());
    }

    #[test]
    fn a_pause_before_enough_audio_has_accumulated_does_not_cut() {
        let mut segmenter = SpeechSegmenter::new(RATE);
        feed(&mut segmenter, SPEECH, 1.0);
        let cuts = feed(&mut segmenter, QUIET, 2.0);
        assert!(cuts.is_empty());
    }

    #[test]
    fn a_qualifying_pause_cuts_in_the_middle_of_the_silence() {
        let mut segmenter = SpeechSegmenter::with_parameters(mechanism(), RATE);
        feed(&mut segmenter, SPEECH, 10.0);
        let cuts = feed(&mut segmenter, QUIET, 1.0);
        assert_eq!(cuts.len(), 1);
        let expected = samples(10.0) + samples(0.35);
        assert!(cuts[0].abs_diff(expected) <= FRAME);
    }

    #[test]
    fn both_sides_of_the_seam_are_silent() {
        let mut segmenter = SpeechSegmenter::with_parameters(mechanism(), RATE);
        feed(&mut segmenter, SPEECH, 10.0);
        let cuts = feed(&mut segmenter, QUIET, 1.0);
        assert_eq!(cuts.len(), 1);
        assert!(cuts[0] > samples(10.0) - FRAME);
    }

    #[test]
    fn offsets_are_relative_to_the_segment() {
        let mut segmenter = SpeechSegmenter::with_parameters(mechanism(), RATE);
        let mut cuts = Vec::new();
        for _ in 0..3 {
            feed(&mut segmenter, SPEECH, 10.0);
            cuts.extend(feed(&mut segmenter, QUIET, 1.0));
        }
        assert_eq!(cuts.len(), 3);
        let expected = samples(10.0) + samples(0.35);
        for cut in cuts {
            assert!(cut.abs_diff(expected) <= samples(1.2));
        }
    }

    #[test]
    fn shipped_defaults_refuse_to_cut_an_ordinary_take_and_cut_long_takes() {
        let mut ordinary = SpeechSegmenter::new(RATE);
        feed(&mut ordinary, SPEECH, 10.0);
        let mut cuts = feed(&mut ordinary, QUIET, 1.5);
        cuts.extend(feed(&mut ordinary, SPEECH, 4.5));
        assert!(cuts.is_empty());

        let mut long = SpeechSegmenter::new(RATE);
        feed(&mut long, SPEECH, 20.0);
        assert_eq!(feed(&mut long, QUIET, 1.5).len(), 1);
    }

    #[test]
    fn a_tail_shorter_than_submission_floor_is_not_cut_off_on_its_own() {
        let mut segmenter = SpeechSegmenter::with_parameters(
            SegmenterParameters {
                minimum_pause: Duration::from_millis(700),
                minimum_segment: Duration::from_millis(500),
                minimum_submission: Duration::from_secs(2),
                ..SegmenterParameters::default()
            },
            RATE,
        );
        feed(&mut segmenter, SPEECH, 0.6);
        let cuts = feed(&mut segmenter, QUIET, 1.0);
        assert!(cuts.is_empty());
    }

    #[test]
    fn pending_is_submittable_tracks_the_floor() {
        let mut segmenter = SpeechSegmenter::new(RATE);
        feed(&mut segmenter, SPEECH, 1.0);
        assert!(!segmenter.pending_is_submittable());
        feed(&mut segmenter, SPEECH, 2.0);
        assert!(segmenter.pending_is_submittable());
    }

    #[test]
    fn threshold_relaxes_once_segment_is_long_and_never_cuts_speech() {
        let mut segmenter = SpeechSegmenter::with_parameters(
            SegmenterParameters {
                minimum_pause: Duration::from_millis(700),
                minimum_segment: Duration::from_secs(4),
                minimum_submission: Duration::from_secs(2),
                relax_after: Duration::from_secs(20),
                relaxed_pause: Duration::from_millis(350),
                speech_peak: DEFAULT_SPEECH_PEAK,
            },
            RATE,
        );
        feed(&mut segmenter, SPEECH, 10.0);
        assert!(feed(&mut segmenter, QUIET, 0.4).is_empty());
        feed(&mut segmenter, SPEECH, 15.0);
        assert_eq!(feed(&mut segmenter, QUIET, 0.4).len(), 1);

        let mut unbroken = SpeechSegmenter::with_parameters(
            SegmenterParameters {
                relax_after: Duration::from_secs(5),
                relaxed_pause: Duration::from_millis(350),
                ..SegmenterParameters::default()
            },
            RATE,
        );
        assert!(feed(&mut unbroken, SPEECH, 120.0).is_empty());
    }

    #[test]
    fn reset_and_brief_word_dips() {
        let mut segmenter = SpeechSegmenter::new(RATE);
        feed(&mut segmenter, SPEECH, 10.0);
        segmenter.reset();
        assert_eq!(segmenter.pending_sample_count(), 0);
        assert!(feed(&mut segmenter, QUIET, 5.0).is_empty());

        feed(&mut segmenter, SPEECH, 10.0);
        let mut cuts = Vec::new();
        for _ in 0..10 {
            cuts.extend(feed(&mut segmenter, QUIET, 0.12));
            cuts.extend(feed(&mut segmenter, SPEECH, 0.3));
        }
        assert!(cuts.is_empty());
    }

    #[test]
    fn short_tail_merges_back_with_last_segment() {
        let counts = [240_000, 260_000];
        // Tail of 1.0 s (< 2.0 s) folds back with the second segment.
        assert_eq!(
            tail_start_after_segments(516_000, &counts, 32_000),
            (1, 240_000)
        );
        // Tail of 3.0 s (>= 2.0 s) stays independent.
        assert_eq!(
            tail_start_after_segments(548_000, &counts, 32_000),
            (2, 500_000)
        );
        // Zero-length tail also folds back with the last segment cleanly? Wait:
        // when remaining == 0, tail is empty (0 < min_tail), re-decoding last is safe
        // only if remaining > 0; wait — Swift checks `samples.count - tailStart < minimumTailSamples`
        // unconditionally, which merges the last segment back so trailing breath is never dropped.
        assert_eq!(
            tail_start_after_segments(500_000, &counts, 32_000),
            (1, 240_000)
        );
    }

    #[test]
    fn works_at_48khz_capture_rate() {
        let mut segmenter = SpeechSegmenter::new(48_000);
        let frame = 4800; // 100 ms
        for _ in 0..180 {
            assert!(segmenter.observe(0.5, frame).is_none());
        }
        let mut cut = None;
        for _ in 0..10 {
            if let Some(c) = segmenter.observe(0.0, frame) {
                cut = Some(c);
                break;
            }
        }
        let cut = cut.expect("18 s speech + 1 s silence must cut at 48 kHz");
        // Midpoint of 700 ms silence after 18 s -> ~18.35 s = ~880,800 samples.
        assert!(cut.abs_diff(880_800) <= frame);
    }
}
