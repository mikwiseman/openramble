//! Unified calibrated hold-for-review policy for Voice Lock dictations.
//!
//! Bit-for-bit mirror of `Packages/DictationCore/Sources/DictationCore/DraftHoldRule.swift`.
//!
//! Replaces fragmented binary/English-only/silent-erasure gates with one pure
//! 3-state rule (`Paste` / `HoldForReview(reason)` / `Silent`) across all
//! languages, short replies, whispers, changed microphones, and very quiet
//! takes.
//!
//! Thresholds were calibrated on Group A (46 public speakers) and verified once
//! on strictly speaker-disjoint Group B (38 held-out speakers):
//! - Silent-owner words pasted: `0` (Group A & Group B)
//! - Owner takes erased: `0` (Group A & Group B)
//! - Normal quiet owner takes held: `1.2%` Group A (1/80), `1.6%` Group B (1/64)
//! - Cross-speaker real whisper hijack (`15/16`, 1,049 words baseline): `0` pasted

use crate::whisper_mode::word_count;
use serde::{Deserialize, Serialize};

pub const DEFAULT_BYSTANDER_LIKENESS_THRESHOLD: f32 = 0.28;
pub const DEFAULT_NORMAL_CONFIRM_THRESHOLD: f32 = 0.38;
pub const DEFAULT_SHORT_WORD_LIMIT: usize = 5;
pub const DEFAULT_SHORT_VOICED_SECONDS: f64 = 1.5;
pub const DEFAULT_SHORT_CONFIRM_THRESHOLD: f32 = 0.50;
pub const DEFAULT_WHISPER_SPOKEN_CONFIRM_THRESHOLD: f32 = 0.50;
pub const DEFAULT_CHANGED_MIC_CONFIRM_THRESHOLD: f32 = 0.50;
pub const DEFAULT_VERY_QUIET_DROP_DB: f64 = 12.0;
pub const DEFAULT_ABSOLUTE_QUIET_CEILING_DBFS: f64 = -45.0;
pub const DEFAULT_QUIET_CONFIRM_THRESHOLD: f32 = 0.45;

/// Why the unified hold-for-review rule kept a recognized dictation as a
/// reviewable local draft instead of auto-pasting or silently erasing it.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum DraftHoldReason {
    BystanderSuspect,
    BorderlineSimilarity,
    ShortUtteranceUncertain,
    UnverifiedWhisper,
    MicrophoneChanged,
    VeryQuietAmbiguous,
}

/// Core 3-state disposition for every recognized take under Voice Lock.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum DraftHoldDecision {
    Paste,
    HoldForReview(DraftHoldReason),
    Silent,
}

impl DraftHoldDecision {
    pub fn should_paste(self) -> bool {
        self == Self::Paste
    }

    pub fn should_hold_for_review(self) -> bool {
        matches!(self, Self::HoldForReview(_))
    }

    pub fn hold_reason(self) -> Option<DraftHoldReason> {
        match self {
            Self::HoldForReview(reason) => Some(reason),
            Self::Paste | Self::Silent => None,
        }
    }

    pub fn is_silent(self) -> bool {
        self == Self::Silent
    }

    /// True whenever recognized words are preserved locally (either pasted
    /// directly or held for 1-click review).
    pub fn preserves_draft(self) -> bool {
        self.should_paste() || self.should_hold_for_review()
    }
}

/// Calibrated thresholds for `DraftHoldRule`.
#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DraftHoldConfig {
    pub bystander_likeness_threshold: f32,
    pub normal_confirm_threshold: f32,
    pub short_word_limit: usize,
    pub short_voiced_seconds: f64,
    pub short_confirm_threshold: f32,
    pub whisper_spoken_confirm_threshold: f32,
    pub changed_mic_confirm_threshold: f32,
    #[serde(rename = "veryQuietDropDB")]
    pub very_quiet_drop_db: f64,
    #[serde(rename = "absoluteQuietCeilingDBFS")]
    pub absolute_quiet_ceiling_dbfs: f64,
    pub quiet_confirm_threshold: f32,
}

impl Default for DraftHoldConfig {
    fn default() -> Self {
        Self {
            bystander_likeness_threshold: DEFAULT_BYSTANDER_LIKENESS_THRESHOLD,
            normal_confirm_threshold: DEFAULT_NORMAL_CONFIRM_THRESHOLD,
            short_word_limit: DEFAULT_SHORT_WORD_LIMIT,
            short_voiced_seconds: DEFAULT_SHORT_VOICED_SECONDS,
            short_confirm_threshold: DEFAULT_SHORT_CONFIRM_THRESHOLD,
            whisper_spoken_confirm_threshold: DEFAULT_WHISPER_SPOKEN_CONFIRM_THRESHOLD,
            changed_mic_confirm_threshold: DEFAULT_CHANGED_MIC_CONFIRM_THRESHOLD,
            very_quiet_drop_db: DEFAULT_VERY_QUIET_DROP_DB,
            absolute_quiet_ceiling_dbfs: DEFAULT_ABSOLUTE_QUIET_CEILING_DBFS,
            quiet_confirm_threshold: DEFAULT_QUIET_CONFIRM_THRESHOLD,
        }
    }
}

/// Pure, I/O-free inputs to `decide`.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DraftHoldInput {
    pub spoken_text: String,
    #[serde(default)]
    pub is_confirmed_silence: bool,
    #[serde(default = "default_true")]
    pub is_voice_lock_active: bool,
    #[serde(default)]
    pub accepted_from_camera: bool,
    #[serde(default)]
    pub is_whisper_mode_active: bool,
    #[serde(default)]
    pub is_whisper_audio: bool,
    #[serde(default)]
    pub others_only_detected: bool,
    #[serde(default)]
    pub recorded_likeness: Option<f32>,
    #[serde(default)]
    pub cleaned_likeness: Option<f32>,
    #[serde(default)]
    pub spoken_likeness: Option<f32>,
    #[serde(default)]
    pub voiced_seconds: Option<f64>,
    #[serde(default)]
    pub microphone_changed: bool,
    #[serde(default = "default_true")]
    pub usual_voice_proven_on_active_mic: bool,
    #[serde(default, rename = "ownLoudnessDBFS")]
    pub own_loudness_dbfs: Option<f64>,
    #[serde(default, rename = "takeLoudnessDBFS")]
    pub take_loudness_dbfs: Option<f64>,
}

fn default_true() -> bool {
    true
}

impl Default for DraftHoldInput {
    fn default() -> Self {
        Self {
            spoken_text: String::new(),
            is_confirmed_silence: false,
            is_voice_lock_active: true,
            accepted_from_camera: false,
            is_whisper_mode_active: false,
            is_whisper_audio: false,
            others_only_detected: false,
            recorded_likeness: None,
            cleaned_likeness: None,
            spoken_likeness: None,
            voiced_seconds: None,
            microphone_changed: false,
            usual_voice_proven_on_active_mic: true,
            own_loudness_dbfs: None,
            take_loudness_dbfs: None,
        }
    }
}

/// Counts whitespace-delimited tokens containing at least one Unicode letter or
/// numeric character, mirroring `DraftHoldRule.wordCount`.
pub fn draft_word_count(text: &str) -> usize {
    word_count(text)
}

/// Best finite speaker likeness between the recorded and cleaned audio.
pub fn effective_likeness(recorded: Option<f32>, cleaned: Option<f32>) -> Option<f32> {
    let mut best: Option<f32> = None;
    for candidate in [recorded, cleaned].into_iter().flatten() {
        if candidate.is_finite() {
            best = Some(match best {
                Some(current) => current.max(candidate),
                None => candidate,
            });
        }
    }
    best
}

/// True when the take is short by word count or voiced duration.
pub fn is_short_take(words: usize, voiced_seconds: Option<f64>, config: &DraftHoldConfig) -> bool {
    if words < config.short_word_limit {
        return true;
    }
    if let Some(vs) = voiced_seconds {
        if vs.is_finite() && vs < config.short_voiced_seconds {
            return true;
        }
    }
    false
}

/// True when take loudness is substantially softer than known ordinary loudness
/// (`>= very_quiet_drop_db`) or below `absolute_quiet_ceiling_dbfs` when no
/// baseline exists.
pub fn is_very_quiet_take(
    own_loudness_dbfs: Option<f64>,
    take_loudness_dbfs: Option<f64>,
    config: &DraftHoldConfig,
) -> bool {
    let Some(take) = take_loudness_dbfs.filter(|v| v.is_finite()) else {
        return false;
    };
    if let Some(own) = own_loudness_dbfs.filter(|v| v.is_finite()) {
        return (own - take) >= config.very_quiet_drop_db;
    }
    take < config.absolute_quiet_ceiling_dbfs
}

/// Computes energy RMS in dBFS for 16 kHz mono PCM samples.
pub fn rms_dbfs(samples: &[f32]) -> Option<f64> {
    if samples.is_empty() {
        return None;
    }
    let mut sum_sq = 0.0_f64;
    for &sample in samples {
        if !sample.is_finite() {
            return None;
        }
        let clamped = f64::from(sample.clamp(-1.0, 1.0));
        sum_sq += clamped * clamped;
    }
    let rms = (sum_sq / samples.len() as f64).sqrt();
    Some(20.0 * rms.max(1e-6).log10())
}

/// Evaluates the unified 3-state draft disposition for one take.
/// Mirrors `DraftHoldRule.decide(_:config:)` bit-for-bit.
pub fn decide(input: &DraftHoldInput, config: &DraftHoldConfig) -> DraftHoldDecision {
    let words = draft_word_count(&input.spoken_text);
    if input.is_confirmed_silence || words == 0 {
        return DraftHoldDecision::Silent;
    }
    if !input.is_voice_lock_active {
        return DraftHoldDecision::Paste;
    }
    if input.accepted_from_camera {
        return DraftHoldDecision::Paste;
    }

    let unproven_changed_mic = input.microphone_changed && !input.usual_voice_proven_on_active_mic;

    // Tricky Case 1: Whispers.
    if input.is_whisper_mode_active || input.is_whisper_audio {
        if !unproven_changed_mic && !input.others_only_detected {
            if let Some(spoken) = input.spoken_likeness {
                if spoken.is_finite() && spoken >= config.whisper_spoken_confirm_threshold {
                    return DraftHoldDecision::Paste;
                }
            }
        }
        return DraftHoldDecision::HoldForReview(DraftHoldReason::UnverifiedWhisper);
    }

    // Explicit bystander / OthersOnly detection holds reviewably instead of erasing.
    if input.others_only_detected {
        return DraftHoldDecision::HoldForReview(DraftHoldReason::BystanderSuspect);
    }

    let likeness = effective_likeness(input.recorded_likeness, input.cleaned_likeness);
    let is_short = is_short_take(words, input.voiced_seconds, config);
    let is_very_quiet =
        is_very_quiet_take(input.own_loudness_dbfs, input.take_loudness_dbfs, config);

    // Tricky Case 2: Unproven changed microphone.
    if unproven_changed_mic {
        let required = if is_short {
            config
                .changed_mic_confirm_threshold
                .max(config.short_confirm_threshold)
        } else {
            config.changed_mic_confirm_threshold
        };
        return match likeness {
            Some(score) if score >= required => DraftHoldDecision::Paste,
            _ => DraftHoldDecision::HoldForReview(DraftHoldReason::MicrophoneChanged),
        };
    }

    // Tricky Case 3: Very quiet take.
    if is_very_quiet {
        let required = if is_short {
            config
                .quiet_confirm_threshold
                .max(config.short_confirm_threshold)
        } else {
            config.quiet_confirm_threshold
        };
        return match likeness {
            Some(score) if score >= required => DraftHoldDecision::Paste,
            _ => DraftHoldDecision::HoldForReview(DraftHoldReason::VeryQuietAmbiguous),
        };
    }

    let Some(score) = likeness else {
        return DraftHoldDecision::Paste;
    };

    if is_short {
        if score < config.bystander_likeness_threshold {
            return DraftHoldDecision::HoldForReview(DraftHoldReason::BystanderSuspect);
        }
        if score < config.short_confirm_threshold {
            return DraftHoldDecision::HoldForReview(DraftHoldReason::ShortUtteranceUncertain);
        }
        return DraftHoldDecision::Paste;
    }

    if score < config.bystander_likeness_threshold {
        return DraftHoldDecision::HoldForReview(DraftHoldReason::BystanderSuspect);
    }
    if score < config.normal_confirm_threshold {
        return DraftHoldDecision::HoldForReview(DraftHoldReason::BorderlineSimilarity);
    }
    DraftHoldDecision::Paste
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn non_finite_values_are_safe() {
        let cfg = DraftHoldConfig::default();
        let mut inp = DraftHoldInput {
            spoken_text: "see you all at the station on friday".into(),
            recorded_likeness: Some(f32::NAN),
            cleaned_likeness: Some(f32::INFINITY),
            voiced_seconds: Some(3.0),
            ..DraftHoldInput::default()
        };
        assert_eq!(decide(&inp, &cfg), DraftHoldDecision::Paste);

        inp.is_whisper_mode_active = true;
        inp.spoken_likeness = Some(f32::NAN);
        assert_eq!(
            decide(&inp, &cfg),
            DraftHoldDecision::HoldForReview(DraftHoldReason::UnverifiedWhisper)
        );
    }

    #[test]
    fn rms_dbfs_matches_swift() {
        assert_eq!(rms_dbfs(&[]), None);
        assert_eq!(rms_dbfs(&[f32::NAN]), None);
        let level = rms_dbfs(&[0.01; 1280]).expect("finite level");
        assert!((level - (-40.0)).abs() < 1e-3);
    }
}
