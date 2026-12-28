//! Decides when to start cleaning other voices out of a take and when to keep
//! the reading of the cleaned sound.
//!
//! Pure port of `VoiceCleaning.swift` and `VoiceCleanerSource` timing limits in
//! `Packages/DictationCore`. Pure numbers and text counts — zero I/O, no clock.
//!
//! Marks are row-major `[T][4]` 80 ms features from `ore_speaker_build_fddt`:
//! `[sim_short, sim_long, rel_energy, voiced]`.
//!
//! These thresholds were chosen on one half of the validation clips and held on
//! the other. Do not change them.

use serde::{Deserialize, Serialize};

/// Floats per 80 ms step in the FDDT mark array.
pub const MARK_STRIDE: usize = 4;
/// 4th mark (`voiced`) must exceed this to count a step as voiced.
pub const VOICED_THRESHOLD: f32 = 0.5;
/// Fewest voiced steps (~1 s at 80 ms per step) before cleaning may start.
pub const MINIMUM_VOICED_STEPS: usize = 12;
/// 1st mark (`sim_short`) strictly below this counts as another voice.
pub const OTHER_VOICE_LIKENESS_THRESHOLD: f32 = 0.25;
/// Minimum share of voiced steps below [`OTHER_VOICE_LIKENESS_THRESHOLD`].
pub const MINIMUM_OTHER_VOICE_SHARE: f64 = 0.20;
/// Fewest words of the plain text the cleaned one must still have.
pub const MINIMUM_WORD_SHARE: f64 = 0.5;

/// Maximum wait after key-up for cleaning, marks/likeness, and re-reading
/// (`VoiceCleanerSource.postKeyUpLimit`).
pub const POST_KEY_UP_LIMIT_MS: u64 = 1_500;
/// Portion of [`POST_KEY_UP_LIMIT_MS`] reserved for text pipeline, paste, and
/// timer jitter (`VoiceCleanerSource.timeToInsert`).
pub const TIME_TO_INSERT_MS: u64 = 200;
/// Hard deadline after key-up for the cleaner chain (`1_300 ms`).
pub const CLEANER_DEADLINE_MS: u64 = POST_KEY_UP_LIMIT_MS - TIME_TO_INSERT_MS;

/// Counts of voiced steps and low-likeness voiced steps over an FDDT mark array.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]
pub struct MarksSummary {
    pub voiced_steps: usize,
    pub other_voice_steps: usize,
}

impl MarksSummary {
    /// Creates a summary, clamping `other_voice_steps <= voiced_steps`.
    pub fn new(voiced_steps: usize, other_voice_steps: usize) -> Self {
        Self {
            voiced_steps,
            other_voice_steps: other_voice_steps.min(voiced_steps),
        }
    }

    /// Fraction of voiced steps whose short-window likeness is under 0.25,
    /// or `None` when there are no voiced steps.
    pub fn other_voice_share(&self) -> Option<f64> {
        if self.voiced_steps == 0 {
            return None;
        }
        Some(self.other_voice_steps as f64 / self.voiced_steps as f64)
    }

    /// Whether at least 12 voiced steps have been heard and at least 0.20 of
    /// them have short-window likeness under 0.25.
    pub fn should_start(&self) -> bool {
        self.voiced_steps >= MINIMUM_VOICED_STEPS
            && self
                .other_voice_share()
                .is_some_and(|share| share >= MINIMUM_OTHER_VOICE_SHARE)
    }

    /// Whether the share over the whole take is still at least 0.20 (with at
    /// least 12 voiced steps).
    pub fn should_clean(&self) -> bool {
        self.should_start()
    }
}

/// Counts voiced steps (`mark[3] > 0.5`) and those whose short-window likeness
/// is strictly below 0.25 (`mark[0] < 0.25`). Malformed arrays whose length is
/// not a multiple of 4 return an empty summary.
pub fn summarize(marks: &[f32]) -> MarksSummary {
    if marks.is_empty() || marks.len() % MARK_STRIDE != 0 {
        return MarksSummary::default();
    }
    let mut voiced = 0usize;
    let mut other = 0usize;
    for chunk in marks.chunks_exact(MARK_STRIDE) {
        let likeness = chunk[0];
        let is_voiced = chunk[3];
        if is_voiced.is_finite() && is_voiced > VOICED_THRESHOLD && likeness.is_finite() {
            voiced += 1;
            if likeness < OTHER_VOICE_LIKENESS_THRESHOLD {
                other += 1;
            }
        }
    }
    MarksSummary {
        voiced_steps: voiced,
        other_voice_steps: other,
    }
}

/// Whether the marks heard so far call for starting the voice cleaner.
pub fn should_start(marks: &[f32]) -> bool {
    summarize(marks).should_start()
}

/// Whether the cleaned sound is no less like the owner than the plain one.
/// Known before the cleaned sound is read, so a cleaning that failed costs
/// nobody a reading.
pub fn is_nearer(cleaned: Option<f32>, plain: Option<f32>) -> bool {
    match (cleaned, plain) {
        (Some(c), Some(p)) if c.is_finite() && p.is_finite() => c >= p,
        _ => false,
    }
}

/// Counts whitespace-separated tokens containing at least one letter or digit.
pub fn word_count(text: &str) -> usize {
    text.split_whitespace()
        .filter(|tok| tok.chars().any(|c| c.is_alphabetic() || c.is_numeric()))
        .count()
}

/// Whether the cleaned reading replaces the plain one at the end of a take.
///
/// True only when:
/// - the whole take still has at least 12 voiced steps and a low-likeness share
///   of at least 0.20;
/// - Voice 5.1 produced non-empty text for the plain sound;
/// - Voice 5.1 produced non-empty text for the cleaned sound;
/// - whole-take owner likeness in the cleaned sound is finite and no lower than
///   in the plain sound;
/// - the cleaned text has at least half as many words as the plain one.
pub fn should_use_cleaned(
    summary: MarksSummary,
    plain_text: &str,
    cleaned_text: &str,
    plain_likeness: Option<f32>,
    cleaned_likeness: Option<f32>,
) -> bool {
    if !summary.should_clean() {
        return false;
    }
    if plain_text.trim().is_empty() || cleaned_text.trim().is_empty() {
        return false;
    }
    is_nearer(cleaned_likeness, plain_likeness)
        && (word_count(cleaned_text) as f64) >= MINIMUM_WORD_SHARE * (word_count(plain_text) as f64)
}

/// Convenience helper computing [`MarksSummary`] from the whole take's plain marks.
pub fn should_use_cleaned_from_marks(
    plain_marks: &[f32],
    plain_text: &str,
    cleaned_text: &str,
    plain_likeness: Option<f32>,
    cleaned_likeness: Option<f32>,
) -> bool {
    should_use_cleaned(
        summarize(plain_marks),
        plain_text,
        cleaned_text,
        plain_likeness,
        cleaned_likeness,
    )
}

/// Nearest cosine similarity between an L2-normalized (or unnormalized) whole-clip
/// voice embedding and `1..=8` owner prototypes (`OreSpeakerEngine.likeness`).
/// Returns `None` if `voice` or any prototype is empty, wrong length, zero, or non-finite.
pub fn cosine_likeness_to_nearest(voice: &[f32], prototypes: &[&[f32]]) -> Option<f32> {
    if voice.is_empty() || prototypes.is_empty() || prototypes.len() > 8 {
        return None;
    }
    let v_norm = l2_norm(voice)?;
    let mut best = -1.0_f32;
    for proto in prototypes {
        if proto.len() != voice.len() {
            return None;
        }
        let p_norm = l2_norm(proto)?;
        let mut dot = 0.0_f64;
        for (&a, &b) in voice.iter().zip(proto.iter()) {
            dot += f64::from(a) * f64::from(b);
        }
        let cos = (dot / (v_norm * p_norm)) as f32;
        if !cos.is_finite() {
            return None;
        }
        best = best.max(cos);
    }
    Some(best)
}

fn l2_norm(v: &[f32]) -> Option<f64> {
    if !v.iter().all(|x| x.is_finite()) {
        return None;
    }
    let sum_sq: f64 = v.iter().map(|&x| f64::from(x) * f64::from(x)).sum();
    if !sum_sq.is_finite() || sum_sq <= 1e-12 {
        return None;
    }
    Some(sum_sq.sqrt())
}

/// Numbers-only summary of what [`should_use_cleaned`] did across a batch of
/// takes (`VoiceCleaningCounts` in `VoiceCleaningAudit.swift`). Never carries
/// words, transcripts, or file paths.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct VoiceCleaningCounts {
    pub takes: usize,
    pub would_clean: usize,
    pub cleaned_counted: usize,
    pub lost_four_or_more_words: usize,
    pub skipped: usize,
}

impl VoiceCleaningCounts {
    /// Numbers-only report line set.
    pub fn formatted(&self) -> String {
        let mut lines = vec![
            format!("takes: {}", self.takes),
            format!("would_clean: {}", self.would_clean),
            format!("cleaned_counted: {}", self.cleaned_counted),
            format!("lost_four_or_more_words: {}", self.lost_four_or_more_words),
        ];
        if self.skipped > 0 {
            lines.push(format!("skipped: {}", self.skipped));
        }
        lines.join("\n")
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn marks(voiced: usize, other: usize, unvoiced: usize) -> Vec<f32> {
        let mut out = Vec::with_capacity((voiced + unvoiced) * MARK_STRIDE);
        for _ in 0..other {
            out.extend_from_slice(&[0.10, 0.10, 0.0, 1.0]);
        }
        for _ in other..voiced {
            out.extend_from_slice(&[0.75, 0.75, 0.0, 1.0]);
        }
        for _ in 0..unvoiced {
            out.extend_from_slice(&[0.0, 0.0, -2.0, 0.0]);
        }
        out
    }

    #[test]
    fn start_boundaries_match_swift() {
        assert!(!should_start(&[]));
        assert!(!should_start(&[0.1, 0.1, 0.0])); // malformed length
        assert!(!should_start(&marks(11, 11, 5))); // below 12 voiced steps
        assert!(!should_start(&marks(12, 2, 0))); // 2/12 = 0.166 < 0.20
        assert!(should_start(&marks(12, 3, 0))); // 3/12 = 0.25 >= 0.20
        assert!(should_start(&marks(15, 3, 10))); // 3/15 = 0.20 exact
        assert!(!should_start(&marks(16, 3, 0))); // 3/16 = 0.1875 < 0.20
    }

    #[test]
    fn thresholds_are_strict_on_voiced_and_likeness() {
        // voiced == 0.5 is NOT voiced; likeness == 0.25 is NOT other voice.
        let mut m = Vec::new();
        for _ in 0..12 {
            m.extend_from_slice(&[0.25, 0.25, 0.0, 1.0]);
        }
        let s = summarize(&m);
        assert_eq!(s.voiced_steps, 12);
        assert_eq!(s.other_voice_steps, 0);
        assert!(!s.should_start());

        let mut border_voiced = Vec::new();
        for _ in 0..12 {
            border_voiced.extend_from_slice(&[0.10, 0.10, 0.0, 0.5]);
        }
        assert_eq!(summarize(&border_voiced).voiced_steps, 0);
    }

    #[test]
    fn non_finite_marks_are_ignored() {
        let mut m = marks(12, 3, 0);
        m[0] = f32::NAN;
        m[7] = f32::INFINITY;
        let s = summarize(&m);
        assert_eq!(s.voiced_steps, 10);
        assert_eq!(s.other_voice_steps, 1);
    }

    #[test]
    fn should_use_cleaned_enforces_every_guard() {
        let ok = MarksSummary::new(15, 3);
        assert!(should_use_cleaned(
            ok,
            "one two three four",
            "one two",
            Some(0.4),
            Some(0.4)
        ));
        // Below 0.5 word share -> refused
        assert!(!should_use_cleaned(
            ok,
            "one two three four five",
            "one two",
            Some(0.4),
            Some(0.6)
        ));
        // Cleaned likeness lower -> refused
        assert!(!should_use_cleaned(
            ok,
            "one two",
            "one two",
            Some(0.5),
            Some(0.49)
        ));
        // Missing or non-finite likeness -> refused
        assert!(!should_use_cleaned(ok, "one", "one", None, Some(0.5)));
        assert!(!should_use_cleaned(
            ok,
            "one",
            "one",
            Some(0.5),
            Some(f32::NAN)
        ));
        // Empty plain or cleaned -> refused
        assert!(!should_use_cleaned(ok, "   ", "one", Some(0.4), Some(0.6)));
        assert!(!should_use_cleaned(
            ok,
            "one",
            "  \n ",
            Some(0.4),
            Some(0.6)
        ));
        // Diluted whole-take share -> refused
        assert!(!should_use_cleaned(
            MarksSummary::new(20, 3),
            "one two",
            "one two",
            Some(0.4),
            Some(0.6)
        ));
    }
}
