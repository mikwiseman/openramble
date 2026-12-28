//! Pure policy deciding whether a take with a whispered mark runs in Whisper
//! Mode, which second recognizer leads there, and which text is written.
//!
//! Bit-for-bit mirror of `Packages/DictationCore/Sources/DictationCore/WhisperMode.swift`.
//!
//! - Over the quarter of the take that is most like the person (the 80 ms steps
//!   with the highest long-window likeness to either of their marks; a step
//!   without a voice is like nobody, 0), mean likeness to the whispered mark
//!   minus mean likeness to the spoken mark strictly over `0.07`, with at least
//!   `0.36` to the whispered mark itself, enters whisper mode; under that only
//!   others talk. (Loudness says nothing here: colleagues are as loud as a
//!   whisper.) Without a whispered mark, whisper mode never runs and today's
//!   rules stay unchanged.
//! - Inside whisper mode the second model leads (English: `OreScribe`, told
//!   whose voice to follow where it has the lesson for that; Russian: the taught
//!   ear if present, else the ear). Voice 5.1's text is written instead when the
//!   second model has under half of its words.
//! - Outside whisper mode today's rules stay to the letter: an unlocked second
//!   model must never lead there.

use serde::{Deserialize, Serialize};

/// `(mean_whispered_long - mean_spoken_long)` of the person's quarter must be
/// strictly over this margin to enter whisper mode.
pub const WHISPER_MODE_MARGIN: f64 = 0.07;

/// The person's quarter must be at least this much like the whispered mark to
/// enter whisper mode.
pub const WHISPER_MODE_MIN_LIKENESS: f64 = 0.36;

/// The share of the steps, the ones most like the person, that is asked
/// (`PersonsQuarter.share` on the Mac).
pub const WHISPER_MODE_PERSON_SHARE: f64 = 0.25;

/// Minimum word-count share the second model must reach relative to Voice 5.1
/// before leading; strictly under half keeps Voice 5.1's text (`second * 2 < first`).
pub const WHISPER_MODE_MIN_SECOND_WORD_SHARE: f64 = 0.5;

/// Duration of one speaker likeness row (80 ms, matching `ore_speaker`).
pub const WHISPER_MODE_STEP_SECONDS: f64 = 0.08;

/// Language with a second recognizer.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum WhisperModeLanguage {
    Russian,
    English,
}

/// One 80 ms row of raw (unhandicapped) long-window likenesses and loudness.
#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WhisperModeStep {
    pub spoken_long: f32,
    pub whispered_long: f32,
    pub loudness: f32,
    pub is_voiced: bool,
}

/// What the person's quarter of one take says.
#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WhisperModeAssessment {
    pub is_active: bool,
    pub mean_spoken_long: f64,
    pub mean_whispered_long: f64,
    pub margin: f64,
    pub person_steps: usize,
    pub voiced_steps: usize,
}

/// Which second recognizer leads inside whisper mode.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum WhisperModeLeader {
    EnglishScribe,
    RussianTaughtEar,
    RussianEar,
}

/// Which text source won.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum WhisperModeSource {
    Today,
    First,
    Second,
    Empty,
}

/// Why a decision was made.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum WhisperModeReason {
    NoWhisperedMark,
    NoVoicedSteps,
    /// Not like a whisper, or not like the owner's.
    BelowMargin,
    SecondLed,
    FirstKeptShortSecond,
    SecondLedFromSilence,
    BothEmpty,
}

/// Final decision of the pure whisper-mode policy.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WhisperModeDecision {
    pub is_whisper_mode: bool,
    pub source: WhisperModeSource,
    pub text: String,
    pub reason: WhisperModeReason,
    pub assessment: WhisperModeAssessment,
}

/// Builds `WhisperModeStep` rows from `[T][4]` FDDT and `[T][proto_count]` raw
/// long-window similarities.
pub fn steps_from_fddt(
    fddt: &[f32],
    raw_long_similarities: &[f32],
    prototype_count: usize,
    spoken_index: usize,
    whispered_index: usize,
) -> Vec<WhisperModeStep> {
    let count = fddt.len() / 4;
    if count == 0
        || prototype_count == 0
        || spoken_index >= prototype_count
        || whispered_index >= prototype_count
        || raw_long_similarities.len() < count * prototype_count
    {
        return Vec::new();
    }
    let mut out = Vec::with_capacity(count);
    for t in 0..count {
        let f_base = t * 4;
        let r_base = t * prototype_count;
        out.push(WhisperModeStep {
            spoken_long: raw_long_similarities[r_base + spoken_index],
            whispered_long: raw_long_similarities[r_base + whispered_index],
            loudness: fddt[f_base + 2],
            is_voiced: fddt[f_base + 3] > 0.0,
        });
    }
    out
}

/// Evaluates whether the take is in whisper mode using the quarter of its 80 ms
/// steps that is most like the person, whether by the whispered or by the spoken
/// mark (steps exactly as like as the last one count, too). Without a single
/// voiced step there is nobody to tell anything about.
pub fn assess(has_whispered_mark: bool, steps: &[WhisperModeStep]) -> WhisperModeAssessment {
    if !has_whispered_mark {
        return WhisperModeAssessment {
            is_active: false,
            mean_spoken_long: 0.0,
            mean_whispered_long: 0.0,
            margin: 0.0,
            person_steps: 0,
            voiced_steps: 0,
        };
    }

    let heard: Vec<&WhisperModeStep> = steps
        .iter()
        .filter(|s| {
            s.spoken_long.is_finite() && s.whispered_long.is_finite() && s.loudness.is_finite()
        })
        .collect();
    let voiced_steps = heard.iter().filter(|s| s.is_voiced).count();

    if voiced_steps == 0 {
        return WhisperModeAssessment {
            is_active: false,
            mean_spoken_long: 0.0,
            mean_whispered_long: 0.0,
            margin: 0.0,
            person_steps: 0,
            voiced_steps: 0,
        };
    }

    let likeness = |s: &WhisperModeStep| s.spoken_long.max(s.whispered_long);
    let mut sorted: Vec<f32> = heard.iter().map(|s| likeness(s)).collect();
    sorted.sort_by(|a, b| b.total_cmp(a));
    let quarter = ((heard.len() as f64 * WHISPER_MODE_PERSON_SHARE).ceil() as usize).max(1);
    let least = sorted[quarter - 1];
    let person: Vec<&WhisperModeStep> =
        heard.into_iter().filter(|s| likeness(s) >= least).collect();

    let denom = person.len() as f64;
    let mean_spoken_long = person.iter().map(|s| f64::from(s.spoken_long)).sum::<f64>() / denom;
    let mean_whispered_long = person
        .iter()
        .map(|s| f64::from(s.whispered_long))
        .sum::<f64>()
        / denom;
    let margin = mean_whispered_long - mean_spoken_long;

    WhisperModeAssessment {
        is_active: margin > WHISPER_MODE_MARGIN && mean_whispered_long >= WHISPER_MODE_MIN_LIKENESS,
        mean_spoken_long,
        mean_whispered_long,
        margin,
        person_steps: person.len(),
        voiced_steps,
    }
}

/// Selects which second recognizer leads inside whisper mode.
pub fn leader(
    language: WhisperModeLanguage,
    has_english_scribe: bool,
    has_russian_taught_ear: bool,
    has_russian_ear: bool,
) -> Option<WhisperModeLeader> {
    match language {
        WhisperModeLanguage::English => {
            if has_english_scribe {
                Some(WhisperModeLeader::EnglishScribe)
            } else {
                None
            }
        }
        WhisperModeLanguage::Russian => {
            if has_russian_taught_ear {
                Some(WhisperModeLeader::RussianTaughtEar)
            } else if has_russian_ear {
                Some(WhisperModeLeader::RussianEar)
            } else {
                None
            }
        }
    }
}

/// Counts spoken words (whitespace-delimited tokens containing at least one
/// Unicode letter or digit).
pub fn word_count(text: &str) -> usize {
    text.split_whitespace()
        .filter(|tok| tok.chars().any(|c| c.is_alphanumeric()))
        .count()
}

/// Applies the full whisper-mode decision rule.
pub fn decide(
    has_whispered_mark: bool,
    steps: &[WhisperModeStep],
    first_text: &str,
    second_text: Option<&str>,
) -> WhisperModeDecision {
    if !has_whispered_mark {
        return WhisperModeDecision {
            is_whisper_mode: false,
            source: WhisperModeSource::Today,
            text: first_text.to_string(),
            reason: WhisperModeReason::NoWhisperedMark,
            assessment: assess(false, steps),
        };
    }

    let assessment = assess(true, steps);
    if assessment.voiced_steps == 0 {
        return WhisperModeDecision {
            is_whisper_mode: false,
            source: WhisperModeSource::Today,
            text: first_text.to_string(),
            reason: WhisperModeReason::NoVoicedSteps,
            assessment,
        };
    }
    if !assessment.is_active {
        return WhisperModeDecision {
            is_whisper_mode: false,
            source: WhisperModeSource::Today,
            text: first_text.to_string(),
            reason: WhisperModeReason::BelowMargin,
            assessment,
        };
    }

    let first_words = word_count(first_text);
    let cleaned_second = second_text.unwrap_or("").trim();
    let second_words = word_count(cleaned_second);

    if first_words == 0 {
        if second_words == 0 {
            return WhisperModeDecision {
                is_whisper_mode: true,
                source: WhisperModeSource::Empty,
                text: String::new(),
                reason: WhisperModeReason::BothEmpty,
                assessment,
            };
        }
        return WhisperModeDecision {
            is_whisper_mode: true,
            source: WhisperModeSource::Second,
            text: cleaned_second.to_string(),
            reason: WhisperModeReason::SecondLedFromSilence,
            assessment,
        };
    }

    if second_words * 2 < first_words {
        return WhisperModeDecision {
            is_whisper_mode: true,
            source: WhisperModeSource::First,
            text: first_text.to_string(),
            reason: WhisperModeReason::FirstKeptShortSecond,
            assessment,
        };
    }

    WhisperModeDecision {
        is_whisper_mode: true,
        source: WhisperModeSource::Second,
        text: cleaned_second.to_string(),
        reason: WhisperModeReason::SecondLed,
        assessment,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn row(spoken: f32, whispered: f32, loudness: f32, voiced: bool) -> WhisperModeStep {
        WhisperModeStep {
            spoken_long: spoken,
            whispered_long: whispered,
            loudness,
            is_voiced: voiced,
        }
    }

    #[test]
    fn no_whispered_mark_keeps_today_unchanged() {
        let rows = vec![
            row(0.10, 0.55, -1.0, true),
            row(0.10, 0.55, 0.5, true),
            row(0.10, 0.55, 1.0, true),
        ];
        let d = decide(false, &rows, "first words", Some("second words"));
        assert!(!d.is_whisper_mode);
        assert_eq!(d.source, WhisperModeSource::Today);
        assert_eq!(d.reason, WhisperModeReason::NoWhisperedMark);
        assert_eq!(d.text, "first words");
    }

    #[test]
    fn ordinary_speech_and_exact_007_boundary_stay_outside_whisper_mode() {
        // Ordinary spoken take: spoken >> whispered.
        let ordinary = vec![
            row(0.70, 0.35, -0.5, true),
            row(0.72, 0.36, 0.2, true),
            row(0.74, 0.34, 0.8, true),
            row(0.71, 0.35, 1.1, true),
        ];
        let d_ord = decide(true, &ordinary, "hello world", Some("other words"));
        assert!(!d_ord.is_whisper_mode);
        assert_eq!(d_ord.source, WhisperModeSource::Today);
        assert_eq!(d_ord.reason, WhisperModeReason::BelowMargin);

        // Exact 0.07 margin is NOT strictly over 0.07 -> stays outside whisper mode.
        let boundary = vec![row(0.30, 0.37, -0.5, true), row(0.30, 0.37, 0.5, true)];
        let d_eq = decide(true, &boundary, "hello world", Some("other words"));
        assert!(!d_eq.is_whisper_mode);
        assert_eq!(d_eq.source, WhisperModeSource::Today);
        assert_eq!(d_eq.reason, WhisperModeReason::BelowMargin);
    }

    #[test]
    fn the_steps_most_like_the_person_decide_however_loud_the_others_are() {
        let talk: Vec<WhisperModeStep> = (0..6)
            .map(|i| row(0.16, 0.08, 0.4 + i as f32 / 10.0, true))
            .collect();
        let mut office = vec![row(0.24, 0.52, -0.9, true), row(0.25, 0.50, -0.7, true)];
        office.extend(talk.iter().copied());
        let whisper = decide(true, &office, "one two", Some("one two three"));
        assert!(whisper.is_whisper_mode);
        assert_eq!(whisper.assessment.person_steps, 2);
        assert_eq!(whisper.source, WhisperModeSource::Second);
        assert_eq!(whisper.reason, WhisperModeReason::SecondLed);

        // The same colleagues without the person.
        assert!(!assess(true, &talk).is_active);

        // The person speaks, and somebody beside them whispers a little like them.
        let spoken = vec![
            row(0.10, 0.60, 0.5, true),
            row(0.10, 0.60, 1.0, true),
            row(0.65, 0.40, -1.5, true),
            row(0.65, 0.40, -1.0, true),
        ];
        let ordinary = decide(true, &spoken, "one two", Some("other text"));
        assert_eq!(ordinary.assessment.person_steps, 2);
        assert!(!ordinary.is_whisper_mode);
        assert_eq!(ordinary.source, WhisperModeSource::Today);
        assert_eq!(ordinary.reason, WhisperModeReason::BelowMargin);
    }

    #[test]
    fn whisper_mode_second_leads_unless_under_half_of_first_words() {
        let rows = vec![
            row(0.20, 0.45, -0.4, true),
            row(0.20, 0.46, 0.1, true),
            row(0.20, 0.48, 0.6, true),
            row(0.20, 0.47, 1.0, true),
        ];
        // Second has 3 of 6 words (exact half) -> second leads.
        let exact_half = decide(true, &rows, "one two three four five six", Some("a b c"));
        assert_eq!(exact_half.source, WhisperModeSource::Second);
        assert_eq!(exact_half.reason, WhisperModeReason::SecondLed);
        assert_eq!(exact_half.text, "a b c");

        // Second has 2 of 6 words (under half) -> Voice 5.1 kept.
        let under_half = decide(true, &rows, "one two three four five six", Some("a b"));
        assert_eq!(under_half.source, WhisperModeSource::First);
        assert_eq!(under_half.reason, WhisperModeReason::FirstKeptShortSecond);
        assert_eq!(under_half.text, "one two three four five six");

        // Second has 2 of 5 words (under half: 2*2=4 < 5) -> Voice 5.1 kept.
        let odd_under = decide(true, &rows, "one two three four five", Some("a b"));
        assert_eq!(odd_under.source, WhisperModeSource::First);
        assert_eq!(odd_under.reason, WhisperModeReason::FirstKeptShortSecond);

        // Missing second text -> Voice 5.1 kept.
        let missing = decide(true, &rows, "one two", None);
        assert_eq!(missing.source, WhisperModeSource::First);
        assert_eq!(missing.reason, WhisperModeReason::FirstKeptShortSecond);
    }

    #[test]
    fn only_the_owners_own_whisper_enters_whisper_mode() {
        // Owner whisper dropped by Voice 5.1, likeness over 0.36 -> second speaks.
        let owner = vec![row(0.10, 0.37, -0.3, true), row(0.10, 0.37, 0.4, true)];
        let ok = decide(true, &owner, "", Some("quiet note"));
        assert!(ok.is_whisper_mode);
        assert_eq!(ok.source, WhisperModeSource::Second);
        assert_eq!(ok.reason, WhisperModeReason::SecondLedFromSilence);
        assert_eq!(ok.text, "quiet note");

        // A stranger whispers: more like the whispered mark than the spoken one, and like neither.
        let stranger_whisper = vec![
            row(0.14, 0.35, -0.2, true),
            row(0.14, 0.35, 0.5, true),
            row(0.14, 0.35, 0.9, true),
        ];
        for first in ["", "their words"] {
            let blocked = decide(true, &stranger_whisper, first, Some("stranger words"));
            assert!(!blocked.is_whisper_mode);
            assert_eq!(blocked.source, WhisperModeSource::Today);
            assert_eq!(blocked.reason, WhisperModeReason::BelowMargin);
            assert_eq!(blocked.text, first);
        }

        // Talking stranger only: both low, margin <= 0.07 -> outside whisper mode.
        let stranger_talk = vec![row(0.03, 0.02, -0.2, true), row(0.04, 0.05, 0.6, true)];
        let outside = decide(true, &stranger_talk, "", Some("stranger talk"));
        assert!(!outside.is_whisper_mode);
        assert_eq!(outside.source, WhisperModeSource::Today);
        assert_eq!(outside.reason, WhisperModeReason::BelowMargin);

        // Both empty -> BothEmpty.
        let both_empty = decide(true, &owner, "  ", Some("..."));
        assert_eq!(both_empty.source, WhisperModeSource::Empty);
        assert_eq!(both_empty.reason, WhisperModeReason::BothEmpty);
    }

    #[test]
    fn very_short_takes_under_one_second_behave_cleanly() {
        // 0 steps -> NoVoicedSteps.
        let empty = decide(true, &[], "hi", Some("hi"));
        assert!(!empty.is_whisper_mode);
        assert_eq!(empty.reason, WhisperModeReason::NoVoicedSteps);

        // Unvoiced-only 0.4 s (5 steps) -> NoVoicedSteps.
        let unvoiced = vec![row(0.1, 0.5, -1.0, false); 5];
        let d_unv = decide(true, &unvoiced, "", Some("noise"));
        assert!(!d_unv.is_whisper_mode);
        assert_eq!(d_unv.reason, WhisperModeReason::NoVoicedSteps);

        // Single voiced 80 ms step (0.08 s): a quarter of it is still one step.
        let one_step = vec![row(0.15, 0.40, 0.0, true)];
        let d_one = decide(true, &one_step, "yes", Some("yes"));
        assert!(d_one.is_whisper_mode);
        assert_eq!(d_one.assessment.person_steps, 1);
        assert_eq!(d_one.source, WhisperModeSource::Second);

        // Short 0.64 s take (8 steps, 6 voiced) with empty Voice 5.1 and strong whisper.
        let short_8 = vec![
            row(0.0, 0.0, -2.0, false),
            row(0.18, 0.40, -0.5, true),
            row(0.18, 0.42, -0.1, true),
            row(0.18, 0.44, 0.2, true),
            row(0.18, 0.46, 0.5, true),
            row(0.18, 0.45, 0.7, true),
            row(0.18, 0.47, 0.9, true),
            row(0.0, 0.0, -2.0, false),
        ];
        let d_short = decide(true, &short_8, "", Some("done"));
        assert!(d_short.is_whisper_mode);
        assert_eq!(d_short.assessment.voiced_steps, 6);
        assert_eq!(d_short.assessment.person_steps, 2);
        assert_eq!(d_short.source, WhisperModeSource::Second);
        assert_eq!(d_short.reason, WhisperModeReason::SecondLedFromSilence);
    }

    #[test]
    fn pauses_count_for_the_quarter() {
        let mut rows = vec![row(0.0, 0.0, -2.0, false); 4];
        rows.extend([
            row(0.10, 0.20, 0.2, true),
            row(0.10, 0.20, 0.3, true),
            row(0.20, 0.40, 0.8, true),
            row(0.20, 0.42, 0.9, true),
        ]);
        let a = assess(true, &rows);
        assert_eq!(a.person_steps, 2);
        assert!((a.margin - 0.21).abs() < 1e-6);
        assert!(a.is_active);
        assert_eq!(assess(true, &rows[4..]).person_steps, 1);
    }

    #[test]
    fn leader_selection_matches_language_rules() {
        assert_eq!(
            leader(WhisperModeLanguage::English, true, true, true),
            Some(WhisperModeLeader::EnglishScribe)
        );
        assert_eq!(
            leader(WhisperModeLanguage::English, false, true, true),
            None
        );
        assert_eq!(
            leader(WhisperModeLanguage::Russian, true, true, true),
            Some(WhisperModeLeader::RussianTaughtEar)
        );
        assert_eq!(
            leader(WhisperModeLanguage::Russian, true, false, true),
            Some(WhisperModeLeader::RussianEar)
        );
        assert_eq!(
            leader(WhisperModeLanguage::Russian, true, false, false),
            None
        );
    }
}
