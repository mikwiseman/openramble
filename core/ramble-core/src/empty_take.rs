//! EmptyTakeFallback.swift and SilentTakePolicy in DictationState.swift.
//! The caller owns the audio and words. A subset must only restore those
//! words, even if a larger candidate was previously speaker-conditioned.
use crate::session::DurationPolicy;
use crate::voice_lock::{
    VoiceLockDecision, VoiceLockKeepReason, VoiceLockWordFilterResult, DEFAULT_THETA,
};
use std::time::Duration;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Cause {
    Whisper,
    Eyes,
    CleanerOrHelper,
    StreamedTail,
    ModelFailedOrLate,
    Stranger,
    LockUnavailable,
    Cleanup,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Reading {
    Plain,
    Committed,
    Helper,
}

#[derive(Debug, Clone, Copy)]
pub enum Evidence<'a> {
    Unavailable,
    Spoken {
        whole: Option<f32>,
        best_window: Option<f32>,
    },
    Gate(VoiceLockDecision),
    Filter(&'a VoiceLockWordFilterResult),
    Mouth(bool),
}

#[derive(Debug, Clone, Copy)]
pub struct Candidate<'a> {
    pub reading: Reading,
    pub has_content: bool,
    pub conditioned: bool,
    pub evidence: Evidence<'a>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Decision<'a> {
    KeepFinal,
    Restore {
        index: usize,
        subset: Option<&'a [usize]>,
    },
    StayEmpty {
        keep_for_unlock: bool,
    },
}

fn matches(score: Option<f32>) -> bool {
    score.is_some_and(|s| s.is_finite() && s >= DEFAULT_THETA)
}

/// The caller computes content using the same letter, number and symbol
/// test on both final and candidate text. Failed checks are never proof.
pub fn decide<'a>(
    final_has_content: bool,
    cause: Cause,
    locked: bool,
    candidates: &[Candidate<'a>],
) -> Decision<'a> {
    use VoiceLockWordFilterResult::{KeepSubset, PassThrough};
    if final_has_content {
        return Decision::KeepFinal;
    }
    let stay = Decision::StayEmpty {
        keep_for_unlock: match cause {
            Cause::Cleanup => false,
            Cause::Stranger
            | Cause::LockUnavailable
            | Cause::StreamedTail
            | Cause::ModelFailedOrLate => true,
            _ => locked,
        },
    };
    if matches!(
        cause,
        Cause::Cleanup | Cause::Stranger | Cause::LockUnavailable
    ) {
        return stay;
    }

    // Prefer earlier Voice 5.1 words over any helper candidate.
    for helper in [false, true] {
        if helper && cause != Cause::CleanerOrHelper {
            break;
        }
        for (index, c) in candidates.iter().enumerate() {
            if !c.has_content
                || helper != (c.reading == Reading::Helper)
                || (matches!(cause, Cause::Whisper | Cause::Eyes) && c.reading != Reading::Plain)
            {
                continue;
            }
            let restore = |subset| Decision::Restore { index, subset };
            if !locked {
                return restore(None);
            }
            if cause == Cause::Eyes {
                if matches!(c.evidence, Evidence::Mouth(true)) {
                    return restore(None);
                }
                continue;
            }
            let fits = match c.evidence {
                Evidence::Filter(KeepSubset { kept_indices }) if !kept_indices.is_empty() => {
                    return restore(Some(kept_indices))
                }
                Evidence::Filter(PassThrough(VoiceLockKeepReason::SpeakerMatched))
                | Evidence::Gate(VoiceLockDecision::Keep(VoiceLockKeepReason::SpeakerMatched))
                | Evidence::Mouth(true) => true,
                Evidence::Spoken { whole, best_window } => {
                    matches(whole)
                        || ((cause != Cause::Whisper || c.conditioned) && matches(best_window))
                }
                Evidence::Unavailable => {
                    cause == Cause::CleanerOrHelper && !helper && c.conditioned
                }
                _ => false,
            };
            if fits {
                return restore(None);
            }
        }
    }
    stay
}

/// For a discarded push-to-talk recording. A late microphone can leave
/// less sound than the length of the press.
pub fn should_suggest_longer_hold(held: Duration, samples: &[f32], rate: u32) -> bool {
    const TAP: f64 = 0.250;
    if rate == 0 {
        return false;
    }
    let recorded = samples.len() as f64 / rate as f64;
    (TAP..DurationPolicy::MINIMUM_HOLD_FOR_SILENT_INPUT_SECONDS).contains(&held.as_secs_f64())
        && (TAP..DurationPolicy::MINIMUM_SECONDS).contains(&recorded)
        && !heard_only_silence(samples)
}

/// At 16 kHz a complete microphone block can prove that even one step
/// of the saved PCM changed. An absent buffer cannot prove silence.
pub fn heard_only_silence(samples: &[f32]) -> bool {
    let Some(&first) = samples.first() else {
        return false;
    };
    if samples.len() < 160 {
        return !samples
            .iter()
            .any(|s| s.abs() >= crate::segmenter::DEFAULT_SPEECH_PEAK);
    }
    (first.abs() <= 0.001 || first.abs() >= 1.0)
        && !samples.iter().any(|s| (s - first).abs() >= 1.0 / 32768.0)
}
