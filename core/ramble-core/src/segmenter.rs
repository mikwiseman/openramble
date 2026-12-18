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

/// Post-cut peak below this (-54 dBFS) is digital/room floor and needs no
/// neural VAD re-check at key-up. Between this floor and `speech_peak`, the
/// neural speech head decides whether a whispered trailing word arrived.
pub const DEFAULT_NEURAL_VAD_FLOOR: f32 = 0.002;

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
    /// Silence at least this long after speech triggers a speculative decode
    /// while the key is still held (any take >= `minimum_submission`, default: 350 ms).
    /// Zero disables speculative finish.
    pub speculative_pause: Duration,
    /// Trailing recorded audio kept past the last speech frame in a speculative
    /// decode so soft final words and decays are never clipped (default: 400 ms).
    pub speculative_trailing_pad: Duration,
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
            speculative_pause: Duration::from_millis(350),
            speculative_trailing_pad: Duration::from_millis(400),
        }
    }
}

/// What a frame of audio tells the caller to do with the pending segment.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SegmenterEvent {
    /// Keep accumulating; nothing to start, cancel, or commit.
    None,
    /// Speech paused long enough to start a speculative decode of
    /// `pending[..end_offset]` while the key is still held. The pending
    /// segment is not committed yet; if speech resumes, cancel this decode.
    StartSpeculative { end_offset: usize },
    /// Speech resumed while a speculative decode was active. Immediately abort
    /// any in-flight speculative work and discard its result.
    CancelSpeculative,
    /// Silence qualified for a permanent segment cut at `cut_offset` within
    /// the pending segment.
    Commit { cut_offset: usize },
}

/// Incremental pause detector that decides safe segment cut offsets and
/// speculative end-of-speech triggers during recording.
#[derive(Debug, Clone, PartialEq)]
pub struct SpeechSegmenter {
    parameters: SegmenterParameters,
    sample_rate: u32,
    pending_samples: usize,
    quiet_samples: Option<usize>,
    heard_speech: bool,
    speculative_end: Option<usize>,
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
            speculative_end: None,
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

    /// Feed one frame of committed audio and return the full segmenter event
    /// (speculative start, speculative cancel, permanent commit, or none).
    pub fn observe_event(&mut self, peak: f32, count: usize) -> SegmenterEvent {
        self.pending_samples += count;

        if peak >= self.parameters.speech_peak {
            self.heard_speech = true;
            self.quiet_samples = None;
            if self.speculative_end.take().is_some() {
                return SegmenterEvent::CancelSpeculative;
            }
            return SegmenterEvent::None;
        }

        // Silence before the first word is not a pause between words.
        if !self.heard_speech {
            return SegmenterEvent::None;
        }

        let quiet = self.quiet_samples.unwrap_or(0) + count;
        self.quiet_samples = Some(quiet);

        if quiet >= self.required_pause_samples()
            && self.pending_samples >= self.samples(self.parameters.minimum_segment)
        {
            let cut = self.pending_samples - quiet / 2;

            // Never ship less than the engine can be trusted with.
            if cut >= self.samples(self.parameters.minimum_submission) {
                self.pending_samples -= cut;
                self.quiet_samples = Some(quiet - quiet / 2);
                self.heard_speech = false;
                self.speculative_end = None;
                return SegmenterEvent::Commit { cut_offset: cut };
            }
        }

        let spec_pause = self.samples(self.parameters.speculative_pause);
        if self.speculative_end.is_none() && spec_pause > 0 && quiet >= spec_pause {
            let last_speech = self.pending_samples - quiet;
            let pad =
                quiet.min(spec_pause.max(self.samples(self.parameters.speculative_trailing_pad)));
            let end_offset = self.pending_samples.min(last_speech + pad);
            if end_offset >= self.samples(self.parameters.minimum_submission) {
                self.speculative_end = Some(end_offset);
                return SegmenterEvent::StartSpeculative { end_offset };
            }
        }

        SegmenterEvent::None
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
        match self.observe_event(peak, count) {
            SegmenterEvent::Commit { cut_offset } => Some(cut_offset),
            _ => None,
        }
    }

    /// Forget the pending segment, ready for a new take.
    pub fn reset(&mut self) {
        self.pending_samples = 0;
        self.quiet_samples = None;
        self.heard_speech = false;
        self.speculative_end = None;
    }

    /// Whether a speculative end-of-speech decode is currently active.
    pub fn is_speculative_active(&self) -> bool {
        self.speculative_end.is_some()
    }

    /// Pending-relative end offset of the active speculative decode, if any.
    pub fn speculative_end_offset(&self) -> Option<usize> {
        self.speculative_end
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

/// Peak absolute magnitude in `samples[cut..]`, or `0.0` when no samples follow `cut`.
pub fn post_cut_peak(samples: &[f32], cut: usize) -> f32 {
    samples.get(cut..).map_or(0.0, peak_magnitude)
}

/// Whether a speculative decode covering
/// `samples[speculative_base_offset .. speculative_base_offset + speculative_sample_count]`
/// is safe to reuse on the fast peak check at key-up (before optional neural VAD
/// verification for sub-threshold whispers).
pub fn can_reuse_speculative(
    samples: &[f32],
    consumed_samples: usize,
    speculative_base_offset: usize,
    speculative_sample_count: usize,
    minimum_submission_samples: usize,
    speech_peak: f32,
) -> bool {
    if speculative_base_offset != consumed_samples
        || speculative_sample_count < minimum_submission_samples
        || speculative_sample_count == 0
    {
        return false;
    }
    let Some(speculative_end) = speculative_base_offset.checked_add(speculative_sample_count)
    else {
        return false;
    };
    if speculative_end > samples.len() {
        return false;
    }
    post_cut_peak(samples, speculative_end) < speech_peak
}

/// Whether the remaining audio after `consumed_samples` (following at least one
/// committed segment cut) is silent on the fast peak check and can be skipped
/// at key-up instead of discarding and re-decoding the last committed segment.
pub fn can_skip_silent_tail(samples: &[f32], consumed_samples: usize, speech_peak: f32) -> bool {
    if consumed_samples == 0 || consumed_samples > samples.len() {
        return false;
    }
    post_cut_peak(samples, consumed_samples) < speech_peak
}

/// Decide how many already-recognized segments to keep and where the final tail
/// begins when a streamed take ends.
///
/// If the remaining tail is shorter than `min_tail_samples`, the last committed
/// segment is folded back into the tail so the decoder never receives an
/// unreliable fragment on its own.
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
                ..SegmenterParameters::default()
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
        // Android and desktop keep context through a 2.76 s final phrase.
        assert_eq!(
            tail_start_after_segments(544_160, &counts, 48_000),
            (1, 240_000)
        );
        assert_eq!(
            tail_start_after_segments(548_000, &counts, 48_000),
            (2, 500_000)
        );
        // A zero-length tail falls back to the previous segment too.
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

    fn feed_events(
        segmenter: &mut SpeechSegmenter,
        level: f32,
        seconds: f64,
    ) -> Vec<SegmenterEvent> {
        let mut events = Vec::new();
        let mut remaining = samples(seconds);
        while remaining > 0 {
            let count = FRAME.min(remaining);
            let event = segmenter.observe_event(level, count);
            if event != SegmenterEvent::None {
                events.push(event);
            }
            remaining -= count;
        }
        events
    }

    #[test]
    fn speculative_finish_triggers_on_five_second_take_without_committing() {
        let mut segmenter = SpeechSegmenter::new(RATE);
        assert!(feed_events(&mut segmenter, SPEECH, 4.5).is_empty());
        assert!(!segmenter.is_speculative_active());

        let events = feed_events(&mut segmenter, QUIET, 0.6);
        assert_eq!(events.len(), 1);
        let SegmenterEvent::StartSpeculative { end_offset } = events[0] else {
            panic!("expected StartSpeculative, got {:?}", events[0]);
        };
        assert!(end_offset >= samples(4.5) + samples(0.35));
        assert!(end_offset <= samples(4.5) + samples(0.4) + FRAME);
        assert!(segmenter.is_speculative_active());
        assert_eq!(segmenter.speculative_end_offset(), Some(end_offset));
        assert_eq!(segmenter.pending_sample_count(), samples(5.1));
    }

    #[test]
    fn resumed_speech_cancels_speculative_and_retriggers_with_full_pending_audio() {
        let mut segmenter = SpeechSegmenter::new(RATE);
        feed_events(&mut segmenter, SPEECH, 3.0);
        let first = feed_events(&mut segmenter, QUIET, 0.5);
        assert!(matches!(
            first.as_slice(),
            [SegmenterEvent::StartSpeculative { .. }]
        ));

        let resumed = feed_events(&mut segmenter, SPEECH, 2.0);
        assert_eq!(resumed, vec![SegmenterEvent::CancelSpeculative]);
        assert!(!segmenter.is_speculative_active());
        assert_eq!(segmenter.speculative_end_offset(), None);

        let second = feed_events(&mut segmenter, QUIET, 0.5);
        assert_eq!(second.len(), 1);
        let SegmenterEvent::StartSpeculative { end_offset } = second[0] else {
            panic!("expected second StartSpeculative, got {:?}", second[0]);
        };
        assert!(end_offset >= samples(5.5) + samples(0.35));
        assert_eq!(segmenter.pending_sample_count(), samples(6.0));
    }

    #[test]
    fn quiet_trailing_word_at_minus_24_dbfs_is_never_clipped() {
        let mut segmenter = SpeechSegmenter::new(RATE);
        let minus_24_dbfs: f32 = 0.063;
        feed_events(&mut segmenter, SPEECH, 3.0);
        let first = feed_events(&mut segmenter, QUIET, 0.45);
        let SegmenterEvent::StartSpeculative {
            end_offset: first_end,
        } = first[0]
        else {
            panic!("expected StartSpeculative");
        };

        let quiet_word = feed_events(&mut segmenter, minus_24_dbfs, 0.6);
        assert_eq!(quiet_word, vec![SegmenterEvent::CancelSpeculative]);

        let final_pause = feed_events(&mut segmenter, QUIET, 0.5);
        let SegmenterEvent::StartSpeculative {
            end_offset: final_end,
        } = final_pause[0]
        else {
            panic!("expected StartSpeculative after quiet trailing word");
        };
        assert!(final_end > first_end + samples(0.6));
    }

    #[test]
    fn speculative_respects_floor_and_promotes_to_commit_on_long_pause() {
        let mut short = SpeechSegmenter::new(RATE);
        feed_events(&mut short, SPEECH, 1.0);
        assert!(feed_events(&mut short, QUIET, 0.8).is_empty());

        let mut long = SpeechSegmenter::new(RATE);
        feed_events(&mut long, SPEECH, 16.0);
        let events = feed_events(&mut long, QUIET, 1.0);
        assert_eq!(events.len(), 2);
        assert!(matches!(events[0], SegmenterEvent::StartSpeculative { .. }));
        assert!(matches!(events[1], SegmenterEvent::Commit { .. }));
        assert!(!long.is_speculative_active());
    }

    #[test]
    fn can_reuse_speculative_rejects_post_cut_quiet_speech() {
        let mut audio = vec![0.3_f32; samples(4.5)];
        audio.extend(vec![0.0_f32; samples(0.6)]);
        assert!(can_reuse_speculative(
            &audio,
            0,
            0,
            samples(4.85),
            samples(2.0),
            DEFAULT_SPEECH_PEAK,
        ));
        for s in &mut audio[samples(4.9)..samples(5.05)] {
            *s = 0.063; // -24 dBFS
        }
        assert!(!can_reuse_speculative(
            &audio,
            0,
            0,
            samples(4.85),
            samples(2.0),
            DEFAULT_SPEECH_PEAK,
        ));
    }

    #[test]
    fn silent_tail_after_committed_cut_can_be_skipped() {
        let mut silent = vec![0.35_f32; samples(16.0)];
        silent.extend(vec![0.0_f32; samples(0.85)]);
        assert!(can_skip_silent_tail(
            &silent,
            samples(16.35),
            DEFAULT_SPEECH_PEAK,
        ));

        let mut speech_tail = vec![0.35_f32; samples(16.85)];
        assert!(!can_skip_silent_tail(
            &speech_tail,
            samples(16.35),
            DEFAULT_SPEECH_PEAK,
        ));
        // Quiet -24 dBFS trailing word in tail must NOT be skipped.
        silent[samples(16.5)..samples(16.8)].fill(0.063);
        assert!(!can_skip_silent_tail(
            &silent,
            samples(16.35),
            DEFAULT_SPEECH_PEAK,
        ));
        speech_tail.clear();
    }
}
