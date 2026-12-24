//! Pure, deterministic pause-only Voice Lock policy shared across platforms.
//!
//! Mirrors `Packages/DictationCore/Sources/DictationCore/VoiceLock.swift` so
//! macOS, iPhone, Windows, Linux, and Android enforce the exact same thresholds,
//! silent auto-enrollment filter, and fail-open safety gates.
//!
//! Raw microphone audio is never modified before speech recognition (`+0.00 pp`
//! speech regression). A voice is taught once and compared on every microphone
//! ([`choose_reference`]): emitted takes are suppressed only when speaker
//! similarity falls below `theta` (`0.20`) and none of the fail-open safety
//! gates apply (incomplete enrollment, short utterance, digital silence below
//! `-78 dBFS`, whispered speech, or unavailable speaker embeddings).
//!
//! Performs zero I/O: no files, no devices, no network, and no wall clock.

use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;
use std::ops::Range;

/// WeSpeaker ResNet34 embedding dimensionality.
pub const EMBEDDING_DIMENSION: usize = 256;
/// Default cosine similarity threshold separating the enrolled speaker from strangers.
pub const DEFAULT_THETA: f32 = 0.20;
/// Seconds of clean solo speech required before Voice Lock starts gating.
pub const DEFAULT_REQUIRED_ENROLLED_SECONDS: f64 = 12.0;
/// Minimum active voiced duration (seconds) eligible for stranger suppression.
pub const DEFAULT_MIN_VOICED_SECONDS: f64 = 0.45;
/// Digital silence floor (dBFS); audio quieter than this fails open.
pub const DEFAULT_QUIET_FLOOR_DBFS: f64 = -78.0;
/// Maximum low/high voicing ratio classified as whispered speech.
pub const DEFAULT_WHISPER_VOICING_CEILING: f64 = 0.85;
/// Minimum 300–6000 Hz spectral flatness classified as whispered speech.
pub const DEFAULT_WHISPER_FLATNESS_FLOOR: f64 = 0.22;
/// Minimum active voiced duration (seconds) required to enroll a clean take.
pub const DEFAULT_MIN_ENROLLMENT_VOICED_SECONDS: f64 = 1.5;
/// Minimum active RMS level (dBFS) required to enroll a clean take.
pub const DEFAULT_MIN_ENROLLMENT_RMS_DBFS: f64 = -48.0;
/// Maximum 300–6000 Hz spectral flatness accepted for enrollment.
/// Replaces the brittle `voicing_ratio >= 4.0` filter that rejected bright or
/// headset-mic speakers while still blocking whispers and broadband noise.
pub const DEFAULT_MAX_ENROLLMENT_SPECTRAL_FLATNESS: f64 = 0.25;
/// Minimum cosine similarity against the accumulating profile on the same mic
/// required to blend a new enrollment utterance (prevents bystander poisoning;
/// `p99` cross-speaker boundary on 40-speaker calibration is `0.395`, rejecting
/// ~99% of strangers while preserving legitimate multi-session owner clips).
pub const DEFAULT_MIN_ENROLLMENT_CONSISTENCY: f32 = 0.40;
/// Canonical 16 kHz mono sample rate used by speaker embeddings.
pub const SAMPLE_RATE: u32 = 16_000;
/// Minimum audio length (0.35 s at 16 kHz) for a stable speaker embedding.
pub const MINIMUM_VOICE_EMBEDDING_SAMPLES: usize = 5_600;

/// Default step duration (80 ms = 1280 samples at 16 kHz) for dense ResNet speaker curves.
pub const DEFAULT_CURVE_STEP_SECONDS: f64 = 0.08;
/// Cap on Parakeet TDT word span when sampling speaker similarity (TDT stretches
/// `end` across trailing pauses; sampling past onset would average silence).
pub const DEFAULT_TDT_ONSET_CAP_SECONDS: f64 = 0.48;
/// Viterbi owner-vs-stranger emission midpoint ceiling for per-word filtering.
pub const DEFAULT_VITERBI_LO_THRESHOLD: f32 = 0.35;
/// Fraction of `best_whole` used to scale `eff_lo` down in reverberant rooms
/// (`eff_lo = clamp(best_whole * lo_scale, lo_min, lo_threshold)`).
pub const DEFAULT_VITERBI_LO_SCALE: f32 = 0.48;
/// Floor for adaptive `eff_lo` in heavy reverb.
pub const DEFAULT_VITERBI_LO_MIN: f32 = 0.22;
/// Confident owner peak required before word-level suppression activates.
pub const DEFAULT_VITERBI_HI_OWNER_THRESHOLD: f32 = 0.50;
/// Confident stranger valley ceiling required before word-level suppression activates.
pub const DEFAULT_VITERBI_STRANGER_VALLEY_THRESHOLD: f32 = 0.30;
/// Fraction of `best_whole` used to scale `eff_valley` down in reverberant rooms
/// (`eff_valley = clamp(best_whole * stranger_valley_scale, stranger_valley_min, stranger_valley_threshold)`).
pub const DEFAULT_VITERBI_STRANGER_VALLEY_SCALE: f32 = 0.40;
/// Floor for adaptive `eff_valley` in heavy reverb.
pub const DEFAULT_VITERBI_STRANGER_VALLEY_MIN: f32 = 0.18;
/// Minimum owner-vs-valley contrast (`best_whole - min_word_score`) required
/// before word-level splitting activates (prevents reverberant owner-only dips
/// and simultaneous overlap from triggering word-level suppression).
pub const DEFAULT_VITERBI_SEPARATION_MARGIN: f32 = 0.40;
/// Whole-take threshold for pure-bystander suppression in word-filter mode.
pub const DEFAULT_VITERBI_WHOLE_THRESHOLD: f32 = 0.25;
/// Base Viterbi state-switch penalty between adjacent un-paused words.
pub const DEFAULT_VITERBI_SWITCH_PENALTY: f32 = 0.40;
/// Inter-word silence gap (seconds) that relaxes the switch penalty.
pub const DEFAULT_VITERBI_PAUSE_GAP_SECONDS: f64 = 0.30;
/// TDT-stretched word duration (seconds) indicating an implicit trailing pause.
pub const DEFAULT_VITERBI_TDT_STRETCHED_SPAN_SECONDS: f64 = 0.85;
/// Switch-penalty multiplier applied across a pause boundary (`0.40 * 0.04 = 0.016`).
pub const DEFAULT_VITERBI_PAUSE_PENALTY_SCALE: f32 = 0.04;
/// Minimum word duration weight (seconds) in Viterbi emission scoring.
pub const DEFAULT_VITERBI_MIN_WORD_DURATION_SECONDS: f64 = 0.15;
/// Maximum word duration weight (seconds) in Viterbi emission scoring.
pub const DEFAULT_VITERBI_MAX_WORD_DURATION_SECONDS: f64 = 0.50;

/// Maximum owner prototypes stored per microphone profile (1 immutable clean
/// anchor + up to 3 adaptive acoustic-regime prototypes).
pub const MAX_PROTOTYPES: usize = 4;
/// Rule 1: minimum active voiced duration (seconds) for adaptive prototype admission.
pub const DEFAULT_MIN_ADAPTATION_VOICED_SECONDS: f64 = 2.0;
/// Rule 1: maximum 300–6000 Hz spectral flatness for adaptive prototype admission.
pub const DEFAULT_MAX_ADAPTATION_SPECTRAL_FLATNESS: f64 = 0.25;
/// Rule 1: minimum active RMS (dBFS) for automatic adaptive prototype admission.
pub const DEFAULT_MIN_ADAPTATION_AUTO_RMS_DBFS: f64 = -44.0;
/// Rule 1: minimum active RMS (dBFS) for explicit user-confirmed ("Keep voice sample") admission.
pub const DEFAULT_MIN_ADAPTATION_MANUAL_RMS_DBFS: f64 = -52.0;
/// Rule 2: minimum cosine similarity between first-half and second-half voiced embeddings.
pub const DEFAULT_MIN_SPLIT_HALF_CONSISTENCY: f32 = 0.65;
/// Rule 3: minimum 10th-percentile 80 ms step similarity against the clip's own embedding.
pub const DEFAULT_MIN_STEP_SELF_P10: f32 = 0.45;
/// Rule 4: minimum cosine similarity against immutable Slot 0 (`anchorClean`) for automatic admission.
pub const DEFAULT_MIN_ANCHOR_AUTO_CONSISTENCY: f32 = 0.48;
/// Rule 4: minimum cosine similarity against immutable Slot 0 (`anchorClean`) for explicit user confirmation.
pub const DEFAULT_MIN_ANCHOR_MANUAL_CONSISTENCY: f32 = 0.35;
/// Rule 5: active RMS ceiling (dBFS) that routes a candidate to `quietClose`.
pub const DEFAULT_QUIET_SLOT_RMS_CEILING_DBFS: f64 = -30.0;
/// Rule 5: SNR ceiling (dB) that routes a non-quiet candidate to `noisyRoom`.
pub const DEFAULT_NOISY_SLOT_SNR_CEILING_DB: f64 = 12.0;
/// Rule 5: maximum similarity to existing prototypes allowed when replacing an occupied slot.
pub const DEFAULT_MAX_REDUNDANCY_SIMILARITY: f32 = 0.85;

/// Acoustic regime slot inside a `K=4` multi-prototype Voice Lock profile.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum VoiceLockPrototypeSlot {
    /// Slot 0: immutable clean anchor learned during onboarding.
    AnchorClean,
    /// Slot 1: quiet close-mic speech (`rms_dbfs < -30.0`).
    QuietClose,
    /// Slot 2: noisy / café room speech (`snr_db < 12.0`).
    NoisyRoom,
    /// Slot 3: normal-level alternate speaking style or cadence.
    AltStyle,
}

/// One L2-normalized 256-dim prototype inside a `version: 2` Voice Lock profile.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct VoiceLockPrototype {
    pub slot: VoiceLockPrototypeSlot,
    pub embedding: Vec<f32>,
    pub voiced_seconds: f64,
    #[serde(rename = "rmsDBFS")]
    pub rms_dbfs: f64,
    #[serde(rename = "snrDB", default, skip_serializing_if = "Option::is_none")]
    pub snr_db: Option<f64>,
    pub immutable: bool,
    pub updated_at: String,
}

impl VoiceLockPrototype {
    pub fn is_valid(&self) -> bool {
        self.embedding.len() == EMBEDDING_DIMENSION
            && self.embedding.iter().all(|v| v.is_finite())
            && self.voiced_seconds.is_finite()
            && self.rms_dbfs.is_finite()
    }
}

/// Locally learned on-device voiceprint for Voice Lock (`version: 2` schema,
/// backward compatible with `version: 1` JSON lacking `prototypes`).
///
/// `embedding` always holds the 256-float L2-normalized centroid (for global
/// FiLM conditioning and `v1` fallback). `prototypes` holds up to `K = 4`
/// regime prototypes with an immutable Slot 0 (`anchorClean`).
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct VoiceLockProfile {
    pub embedding: Vec<f32>,
    pub enrolled_seconds: f64,
    pub sample_count: usize,
    #[serde(rename = "enrolledDeviceUID")]
    pub enrolled_device_uid: Option<String>,
    pub updated_at: String,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub prototypes: Vec<VoiceLockPrototype>,
}

impl VoiceLockProfile {
    pub fn is_ready(&self) -> bool {
        self.is_ready_with(DEFAULT_REQUIRED_ENROLLED_SECONDS)
    }

    pub fn is_ready_with(&self, required_seconds: f64) -> bool {
        self.enrolled_seconds.is_finite()
            && self.enrolled_seconds >= required_seconds
            && self.embedding.len() == EMBEDDING_DIMENSION
            && self.embedding.iter().all(|v| v.is_finite())
    }

    /// Returns the active normalized prototypes (up to `MAX_PROTOTYPES`),
    /// upgrading legacy `version: 1` profiles (`prototypes.is_empty()`) in
    /// memory to a single immutable `anchorClean` entry.
    pub fn effective_prototypes(&self) -> Vec<VoiceLockPrototype> {
        let mut valid: Vec<VoiceLockPrototype> = self
            .prototypes
            .iter()
            .filter(|p| p.is_valid())
            .take(MAX_PROTOTYPES)
            .cloned()
            .collect();
        if !valid.is_empty() {
            return valid;
        }
        if self.embedding.len() == EMBEDDING_DIMENSION
            && self.embedding.iter().all(|v| v.is_finite())
        {
            valid.push(VoiceLockPrototype {
                slot: VoiceLockPrototypeSlot::AnchorClean,
                embedding: self.embedding.clone(),
                voiced_seconds: self.enrolled_seconds,
                rms_dbfs: -24.0,
                snr_db: None,
                immutable: true,
                updated_at: self.updated_at.clone(),
            });
        }
        valid
    }

    /// Returns all active 256-dim prototype embeddings for multi-prototype FDDT/scan.
    pub fn prototype_embeddings(&self) -> Vec<Vec<f32>> {
        self.effective_prototypes()
            .into_iter()
            .map(|p| p.embedding)
            .collect()
    }

    /// Returns the immutable Slot 0 (`anchorClean`) embedding, falling back to
    /// `self.embedding` for legacy `version: 1` profiles.
    pub fn anchor_embedding(&self) -> Option<&[f32]> {
        if let Some(anchor) = self
            .prototypes
            .iter()
            .find(|p| p.slot == VoiceLockPrototypeSlot::AnchorClean && p.is_valid())
        {
            return Some(&anchor.embedding);
        }
        if self.embedding.len() == EMBEDDING_DIMENSION
            && self.embedding.iter().all(|v| v.is_finite())
        {
            return Some(&self.embedding);
        }
        None
    }
}

/// The name a voice is kept under when its microphone has none.
pub const DEFAULT_DEVICE_KEY: &str = "__default__";

/// The name a voice taught on this microphone is kept under.
pub fn device_key(device_uid: Option<&str>) -> &str {
    device_uid
        .filter(|uid| !uid.trim().is_empty())
        .unwrap_or(DEFAULT_DEVICE_KEY)
}

/// The known voice a take is compared with, on whatever microphone: the one
/// taught on this microphone (earlier versions kept one for each), or else the
/// one taught last. `None` before any voice is known.
///
/// A person teaches their voice once, and a take never changes a voice that is
/// known. Of 189 people heard over four microphones, a voice taught on one kept
/// 80 to 85 % of their words on every other, and 85 % on its own.
pub fn choose_reference<'a>(
    profiles: &'a BTreeMap<String, VoiceLockProfile>,
    active_device_uid: Option<&str>,
    required_seconds: f64,
) -> Option<&'a VoiceLockProfile> {
    profiles
        .get(device_key(active_device_uid))
        .filter(|own| own.is_ready_with(required_seconds))
        .or_else(|| {
            profiles
                .values()
                .filter(|voice| voice.is_ready_with(required_seconds))
                .max_by(|a, b| a.updated_at.cmp(&b.updated_at))
        })
}

/// How an adaptive prototype candidate was triggered.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum VoiceLockAdaptationTrigger {
    /// Background automatic admission during normal use.
    Automatic,
    /// Explicit user-confirmed "Keep voice sample" recalibration click.
    ManualUserConfirmed,
}

/// Pure inputs to the 5-rule Split-Half Anti-Poisoning Gate.
#[derive(Debug, Clone, PartialEq)]
pub struct VoiceLockAdaptationCandidate {
    pub embedding: Vec<f32>,
    pub first_half_embedding: Vec<f32>,
    pub second_half_embedding: Vec<f32>,
    pub step_self_similarities: Vec<f32>,
    pub stats: VoiceLockAudioStats,
    pub snr_db: Option<f64>,
    pub trigger: VoiceLockAdaptationTrigger,
}

/// Why the 5-rule Split-Half Anti-Poisoning Gate rejected a candidate sample.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum VoiceLockAdaptationRejection {
    ProfileNotReady,
    MicrophoneChanged,
    TooShort,
    TooQuiet,
    TooNoisy,
    InconsistentSplitHalf,
    MidClipIntrusion,
    AnchorMismatch,
    RedundantPrototype,
}

/// Pure outcome when a candidate passes all 5 Split-Half Anti-Poisoning rules.
#[derive(Debug, Clone, PartialEq)]
pub struct VoiceLockAdaptationOutcome {
    pub profile: VoiceLockProfile,
    pub slot: VoiceLockPrototypeSlot,
    pub replaced_existing: bool,
    pub split_half_similarity: f32,
    pub step_self_p10: f32,
    pub anchor_similarity: f32,
    pub max_existing_similarity: f32,
}

/// Active-frame acoustic measurements used by Voice Lock's enrollment filter
/// and fail-open safety checks.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct VoiceLockAudioStats {
    pub rms_dbfs: f64,
    pub voicing_ratio: f64,
    pub spectral_flatness: f64,
    pub voiced_seconds: f64,
}

impl VoiceLockAudioStats {
    /// A good piece of a lesson counts from its beginning to its end, with the
    /// breaths in it, so four lines are a whole voice. That knows a person as
    /// well as twice as much sound does: 13.0 wrong words of 100 in a cafe with
    /// a stranger beside them, with either (40 people of LibriSpeech).
    pub fn read_aloud(self, seconds: f64) -> Self {
        Self {
            voiced_seconds: self.voiced_seconds.max(seconds),
            ..self
        }
    }
}

/// Pure cross-platform policy deciding whether Voice Lock runs natively inside
/// a `TS-FastConformer` encoder or via post-hoc Viterbi word filtering.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct VoiceLockFilterMode {
    pub use_native_cond: bool,
    pub use_post_filter: bool,
}

impl VoiceLockFilterMode {
    /// Resolve the active Voice Lock path for `(has_speaker_cond, voice_lock_enabled)`.
    pub const fn resolve(has_speaker_cond: bool, voice_lock_enabled: bool) -> Self {
        Self {
            use_native_cond: voice_lock_enabled && has_speaker_cond,
            use_post_filter: voice_lock_enabled && !has_speaker_cond,
        }
    }
}

/// Why Voice Lock kept a take.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum VoiceLockKeepReason {
    ProfileNotReady,
    MicrophoneChanged,
    TooShort,
    TooQuiet,
    WhisperProfile,
    SimilarityUnavailable,
    SpeakerMatched,
}

/// Pure gating verdict for one recognized dictation take.
#[derive(Debug, Clone, Copy, PartialEq)]
pub enum VoiceLockDecision {
    Keep(VoiceLockKeepReason),
    SuppressStranger { score: f32 },
}

impl VoiceLockDecision {
    pub fn should_keep(self) -> bool {
        matches!(self, Self::Keep(_))
    }
}

/// Whole-clip and best active 2.0 s sub-window cosine similarity against the
/// enrolled voiceprint.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct VoiceSimilarity {
    pub whole: f32,
    pub max_sub_window: f32,
}

/// Pure word timing interval (in seconds from take start) for Viterbi filtering.
#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TimedWord {
    pub start_seconds: f64,
    pub end_seconds: f64,
}

/// Configuration for single-pass dense-curve 2-state Viterbi word filtering.
#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WordFilterConfig {
    pub step_seconds: f64,
    pub tdt_onset_cap_seconds: f64,
    pub lo_threshold: f32,
    pub lo_scale: f32,
    pub lo_min: f32,
    pub hi_owner_threshold: f32,
    pub stranger_valley_threshold: f32,
    pub stranger_valley_scale: f32,
    pub stranger_valley_min: f32,
    pub separation_margin: f32,
    pub whole_threshold: f32,
    pub switch_penalty: f32,
    pub pause_gap_seconds: f64,
    pub tdt_stretched_span_seconds: f64,
    pub pause_penalty_scale: f32,
    pub min_word_duration_seconds: f64,
    pub max_word_duration_seconds: f64,
}

impl Default for WordFilterConfig {
    fn default() -> Self {
        Self {
            step_seconds: DEFAULT_CURVE_STEP_SECONDS,
            tdt_onset_cap_seconds: DEFAULT_TDT_ONSET_CAP_SECONDS,
            lo_threshold: DEFAULT_VITERBI_LO_THRESHOLD,
            lo_scale: DEFAULT_VITERBI_LO_SCALE,
            lo_min: DEFAULT_VITERBI_LO_MIN,
            hi_owner_threshold: DEFAULT_VITERBI_HI_OWNER_THRESHOLD,
            stranger_valley_threshold: DEFAULT_VITERBI_STRANGER_VALLEY_THRESHOLD,
            stranger_valley_scale: DEFAULT_VITERBI_STRANGER_VALLEY_SCALE,
            stranger_valley_min: DEFAULT_VITERBI_STRANGER_VALLEY_MIN,
            separation_margin: DEFAULT_VITERBI_SEPARATION_MARGIN,
            whole_threshold: DEFAULT_VITERBI_WHOLE_THRESHOLD,
            switch_penalty: DEFAULT_VITERBI_SWITCH_PENALTY,
            pause_gap_seconds: DEFAULT_VITERBI_PAUSE_GAP_SECONDS,
            tdt_stretched_span_seconds: DEFAULT_VITERBI_TDT_STRETCHED_SPAN_SECONDS,
            pause_penalty_scale: DEFAULT_VITERBI_PAUSE_PENALTY_SCALE,
            min_word_duration_seconds: DEFAULT_VITERBI_MIN_WORD_DURATION_SECONDS,
            max_word_duration_seconds: DEFAULT_VITERBI_MAX_WORD_DURATION_SECONDS,
        }
    }
}

/// Outcome of pure per-word Voice Lock filtering.
///
/// `PassThrough` guarantees byte-identical raw output (e.g. when disabled,
/// unenrolled, short/quiet/whisper, mic switched, or double-anchor guard holds).
#[derive(Debug, Clone, PartialEq)]
pub enum VoiceLockWordFilterResult {
    PassThrough(VoiceLockKeepReason),
    SuppressAll { score: f32 },
    KeepSubset { kept_indices: Vec<usize> },
}

/// Single-pass dense speaker scan result against an enrolled voiceprint
/// (whole-clip cosine similarity plus 80 ms sliding-window similarity curve).
#[derive(Debug, Clone, PartialEq)]
pub struct VoiceSpeakerScan {
    pub whole_similarity: f32,
    pub step_similarities: Vec<f32>,
}

/// Pluggable on-device 256-dim speaker embedder (`ore_speaker.c`). Always
/// strictly offline; returning `None` fails open cleanly.
pub trait VoiceEmbedder: Send + Sync {
    /// True when the local speaker model and inference runtime are ready.
    fn is_available(&self) -> bool;

    /// Extracts one L2-normalized 256-dim speaker embedding from 16 kHz mono
    /// PCM samples (`[-1, 1]`) without altering input audio.
    fn embed(&self, samples: &[f32]) -> Option<Vec<f32>>;

    /// Runs a single-pass variable-length dense scan against `voiceprint`
    /// (2.0 s sliding-window CMVN, 80 ms step curve). Returns `None` when the
    /// backend only provides isolated embeddings, causing callers to fall back
    /// cleanly to whole-take gating.
    fn scan(&self, _samples: &[f32], _voiceprint: &[f32]) -> Option<VoiceSpeakerScan> {
        None
    }

    /// Runs a single-pass variable-length dense scan against multiple `K`
    /// normalized 256-dim prototypes (`max_k cos(e, proto_k)`). Defaults to
    /// delegating single-prototype inputs to [`Self::scan`].
    fn scan_multi(&self, samples: &[f32], prototypes: &[Vec<f32>]) -> Option<VoiceSpeakerScan> {
        if prototypes.len() == 1 {
            return self.scan(samples, &prototypes[0]);
        }
        None
    }

    /// Runs a single-pass 80 ms frame-aligned `[T][4]` FDDT extraction against
    /// `voiceprint` for native `TS-FastConformer` conditioning. Returns
    /// `(row_major_features, steps)` or `None` when unavailable.
    fn build_fddt(&self, _samples: &[f32], _voiceprint: &[f32]) -> Option<(Vec<f32>, usize)> {
        None
    }

    /// Runs a single-pass 80 ms `[T][4]` FDDT extraction against `1..=K`
    /// normalized 256-dim prototypes (`max_k` per step). Defaults to delegating
    /// single-prototype inputs to [`Self::build_fddt`].
    fn build_fddt_multi(
        &self,
        samples: &[f32],
        prototypes: &[Vec<f32>],
    ) -> Option<(Vec<f32>, usize)> {
        if prototypes.len() == 1 {
            return self.build_fddt(samples, &prototypes[0]);
        }
        None
    }

    /// Computes whole-clip and max active 2.0 s sub-window cosine similarity
    /// against `voiceprint`. Matches `CoreMLSpeakerDiarizer.voiceSimilarity`.
    fn similarity(&self, samples: &[f32], voiceprint: &[f32]) -> Option<VoiceSimilarity> {
        if !self.is_available()
            || samples.len() < MINIMUM_VOICE_EMBEDDING_SAMPLES
            || voiceprint.len() != EMBEDDING_DIMENSION
        {
            return None;
        }
        let target = l2_normalize(voiceprint)?;
        let whole_emb = self.embed(samples).and_then(|v| l2_normalize(&v))?;
        if whole_emb.len() != EMBEDDING_DIMENSION {
            return None;
        }
        let whole_sim = cosine_similarity(&whole_emb, &target);
        let mut max_sub = whole_sim;

        for range in active_sub_window_ranges(samples, SAMPLE_RATE as usize) {
            if let Some(sub_emb) = self.embed(&samples[range]).and_then(|v| l2_normalize(&v)) {
                if sub_emb.len() == EMBEDDING_DIMENSION {
                    max_sub = max_sub.max(cosine_similarity(&sub_emb, &target));
                }
            }
        }

        Some(VoiceSimilarity {
            whole: whole_sim,
            max_sub_window: max_sub,
        })
    }
}

/// Fail-open embedder used when no local speaker model/runtime is installed.
#[derive(Debug, Default, Clone, Copy)]
pub struct UnavailableEmbedder;

impl VoiceEmbedder for UnavailableEmbedder {
    fn is_available(&self) -> bool {
        false
    }

    fn embed(&self, _samples: &[f32]) -> Option<Vec<f32>> {
        None
    }
}

/// L2-normalizes a vector; returns `None` for empty, near-zero, or non-finite input.
pub fn l2_normalize(vector: &[f32]) -> Option<Vec<f32>> {
    if vector.is_empty() {
        return None;
    }
    let mut sum_sq = 0.0_f32;
    for &value in vector {
        if !value.is_finite() {
            return None;
        }
        sum_sq += value * value;
    }
    let norm = sum_sq.sqrt();
    if norm <= 1e-6 {
        return None;
    }
    let inv = 1.0 / norm;
    Some(vector.iter().map(|&v| v * inv).collect())
}

/// Cosine similarity between two equal-length vectors, clamped to `[-1, 1]`.
pub fn cosine_similarity(a: &[f32], b: &[f32]) -> f32 {
    if a.len() != b.len() || a.is_empty() {
        return 0.0;
    }
    let mut dot = 0.0_f32;
    let mut norm_a = 0.0_f32;
    let mut norm_b = 0.0_f32;
    for (&x, &y) in a.iter().zip(b.iter()) {
        dot += x * y;
        norm_a += x * x;
        norm_b += y * y;
    }
    let denom = norm_a.sqrt() * norm_b.sqrt();
    if denom <= 1e-6 {
        return 0.0;
    }
    (dot / denom).clamp(-1.0, 1.0)
}

/// Linearly interpolated percentile `q` in `[0, 1]` over finite `f32` values.
/// Matches `VoiceLockGate.percentile` in Swift bit-for-bit.
pub fn percentile_f32(values: &[f32], q: f64) -> Option<f32> {
    if values.is_empty() || !q.is_finite() || values.iter().any(|v| !v.is_finite()) {
        return None;
    }
    let mut sorted = values.to_vec();
    sorted.sort_by(|a, b| a.total_cmp(b));
    let clamped_q = q.clamp(0.0, 1.0);
    let pos = clamped_q * (sorted.len() - 1) as f64;
    let lo = pos.floor() as usize;
    let hi = (lo + 1).min(sorted.len() - 1);
    let frac = (pos - lo as f64) as f32;
    Some(sorted[lo] + frac * (sorted[hi] - sorted[lo]))
}

/// Up to 5 evenly-spaced active 2.0 s sub-windows inside clips longer than 2.6 s.
/// Mirrors `CoreMLSpeakerDiarizer.activeSubWindowRanges` so user+stranger overlap
/// takes stay preserved when any 2.0 s window matches the enrolled speaker.
pub fn active_sub_window_ranges(samples: &[f32], sample_rate: usize) -> Vec<Range<usize>> {
    if sample_rate == 0 {
        return Vec::new();
    }
    let window_samples = 2 * sample_rate;
    let short_clip_threshold = (2.6 * sample_rate as f64) as usize;
    if samples.len() <= short_clip_threshold || samples.len() < window_samples {
        return Vec::new();
    }
    let max_start = samples.len() - window_samples;
    let window_count = ((samples.len() as f64 / (1.8 * sample_rate as f64)) as usize).clamp(2, 5);
    let mut ranges = Vec::with_capacity(window_count);
    for i in 0..window_count {
        let start = if window_count == 1 {
            0
        } else {
            ((i as f64 * max_start as f64) / (window_count - 1) as f64).floor() as usize
        };
        let end = (start + window_samples).min(samples.len());
        if slice_rms(&samples[start..end]) >= 0.002 {
            ranges.push(start..end);
        }
    }
    ranges
}

fn slice_rms(slice: &[f32]) -> f32 {
    if slice.is_empty() {
        return 0.0;
    }
    let sum_sq: f32 = slice.iter().map(|&s| s * s).sum();
    (sum_sq / slice.len() as f32).sqrt()
}

/// Why an active teaching sample was not added to a Voice Lock profile.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum VoiceLockEnrollmentRejection {
    TooShort,
    TooQuiet,
    TooNoisy,
    AnotherVoice,
}

/// How much sound of a lesson is judged at once. A piece with too little voice
/// in it, because the person took a breath between two lines, is not thrown
/// away: it is judged again together with the next second.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct VoiceLockLessonPiece {
    /// Judged once this much sound is there.
    pub seconds: f64,
}

impl VoiceLockLessonPiece {
    /// One line to read.
    pub const LINE: f64 = 3.5;
    const MORE: f64 = 1.0;
    /// Whoever says so little in so much time has stopped reading.
    const LONGEST: f64 = 10.5;

    pub const fn new() -> Self {
        Self {
            seconds: Self::LINE,
        }
    }

    /// Too little voice. Whether its sound stays for the next judgement.
    pub fn is_kept_with_too_little_voice(&mut self) -> bool {
        if self.seconds + Self::MORE > Self::LONGEST {
            self.begin_anew();
            return false;
        }
        self.seconds += Self::MORE;
        true
    }

    /// It was judged, or cleared.
    pub fn begin_anew(&mut self) {
        *self = Self::new();
    }
}

impl Default for VoiceLockLessonPiece {
    fn default() -> Self {
        Self::new()
    }
}

/// Pure, deterministic policy for on-device Voice Lock.
#[derive(Debug, Clone, PartialEq)]
pub struct VoiceLockGate {
    pub theta: f32,
    pub required_enrolled_seconds: f64,
    pub min_voiced_seconds: f64,
    pub quiet_floor_dbfs: f64,
    pub whisper_voicing_ceiling: f64,
    pub whisper_flatness_floor: f64,
    pub min_enrollment_voiced_seconds: f64,
    pub min_enrollment_rms_dbfs: f64,
    pub max_enrollment_spectral_flatness: f64,
    pub min_enrollment_consistency: f32,
}

impl Default for VoiceLockGate {
    fn default() -> Self {
        Self {
            theta: DEFAULT_THETA,
            required_enrolled_seconds: DEFAULT_REQUIRED_ENROLLED_SECONDS,
            min_voiced_seconds: DEFAULT_MIN_VOICED_SECONDS,
            quiet_floor_dbfs: DEFAULT_QUIET_FLOOR_DBFS,
            whisper_voicing_ceiling: DEFAULT_WHISPER_VOICING_CEILING,
            whisper_flatness_floor: DEFAULT_WHISPER_FLATNESS_FLOOR,
            min_enrollment_voiced_seconds: DEFAULT_MIN_ENROLLMENT_VOICED_SECONDS,
            min_enrollment_rms_dbfs: DEFAULT_MIN_ENROLLMENT_RMS_DBFS,
            max_enrollment_spectral_flatness: DEFAULT_MAX_ENROLLMENT_SPECTRAL_FLATNESS,
            min_enrollment_consistency: DEFAULT_MIN_ENROLLMENT_CONSISTENCY,
        }
    }
}

impl VoiceLockGate {
    pub fn new() -> Self {
        Self::default()
    }

    /// Diagnoses why a sample cannot be added to a Voice Lock profile during
    /// active teaching, or returns `None` when it is clean enough to embed.
    pub fn diagnose_enrollment(
        &self,
        stats: &VoiceLockAudioStats,
    ) -> Option<VoiceLockEnrollmentRejection> {
        if !stats.voiced_seconds.is_finite()
            || stats.voiced_seconds < self.min_enrollment_voiced_seconds
        {
            return Some(VoiceLockEnrollmentRejection::TooShort);
        }
        if !stats.rms_dbfs.is_finite() || stats.rms_dbfs < self.min_enrollment_rms_dbfs {
            return Some(VoiceLockEnrollmentRejection::TooQuiet);
        }
        let is_whisper = stats.voicing_ratio.is_finite()
            && stats.spectral_flatness.is_finite()
            && stats.voicing_ratio < self.whisper_voicing_ceiling
            && stats.spectral_flatness > self.whisper_flatness_floor;
        if !stats.spectral_flatness.is_finite()
            || stats.spectral_flatness > self.max_enrollment_spectral_flatness
            || is_whisper
        {
            return Some(VoiceLockEnrollmentRejection::TooNoisy);
        }
        None
    }

    /// True when a take is long enough, loud enough, and non-whisper/non-noise
    /// to contribute to enrollment (accepts bright and headset-mic voices).
    pub fn is_clean_enrollment_candidate(&self, stats: &VoiceLockAudioStats) -> bool {
        self.diagnose_enrollment(stats).is_none()
    }

    /// Like [`Self::enroll`], but reports the concrete reason a teaching sample
    /// was rejected so the teaching screen can guide the speaker.
    pub fn enroll_checked(
        &self,
        profile: Option<&VoiceLockProfile>,
        embedding: &[f32],
        stats: &VoiceLockAudioStats,
        active_device_uid: Option<&str>,
        updated_at: impl Into<String>,
    ) -> Result<VoiceLockProfile, VoiceLockEnrollmentRejection> {
        if let Some(reason) = self.diagnose_enrollment(stats) {
            return Err(reason);
        }
        if embedding.len() != EMBEDDING_DIMENSION {
            return Err(VoiceLockEnrollmentRejection::TooShort);
        }
        let Some(normalized) = l2_normalize(embedding) else {
            return Err(VoiceLockEnrollmentRejection::TooQuiet);
        };
        let updated_at = updated_at.into();

        if let Some(existing) = profile {
            if existing.embedding.len() == EMBEDDING_DIMENSION
                && existing.embedding.iter().all(|v| v.is_finite())
                && existing.enrolled_device_uid.as_deref() == active_device_uid
            {
                if existing.is_ready_with(self.required_enrolled_seconds) {
                    return Ok(existing.clone());
                }
                let consistency = cosine_similarity(&existing.embedding, &normalized);
                if !consistency.is_finite() || consistency < self.min_enrollment_consistency {
                    return Err(VoiceLockEnrollmentRejection::AnotherVoice);
                }
                let prev_weight = existing.enrolled_seconds.max(0.1) as f32;
                let new_weight = stats.voiced_seconds.max(0.1) as f32;
                let total_weight = prev_weight + new_weight;
                let mut blended = vec![0.0_f32; EMBEDDING_DIMENSION];
                for i in 0..EMBEDDING_DIMENSION {
                    blended[i] = (existing.embedding[i] * prev_weight + normalized[i] * new_weight)
                        / total_weight;
                }
                let Some(updated_embedding) = l2_normalize(&blended) else {
                    return Err(VoiceLockEnrollmentRejection::TooQuiet);
                };
                let new_enrolled_seconds = existing.enrolled_seconds + stats.voiced_seconds;
                let prototypes = if new_enrolled_seconds >= self.required_enrolled_seconds {
                    vec![VoiceLockPrototype {
                        slot: VoiceLockPrototypeSlot::AnchorClean,
                        embedding: updated_embedding.clone(),
                        voiced_seconds: new_enrolled_seconds,
                        rms_dbfs: stats.rms_dbfs,
                        snr_db: None,
                        immutable: true,
                        updated_at: updated_at.clone(),
                    }]
                } else {
                    Vec::new()
                };
                return Ok(VoiceLockProfile {
                    embedding: updated_embedding,
                    enrolled_seconds: new_enrolled_seconds,
                    sample_count: existing.sample_count + 1,
                    enrolled_device_uid: active_device_uid.map(str::to_string),
                    updated_at,
                    prototypes,
                });
            }
        }

        let prototypes = if stats.voiced_seconds >= self.required_enrolled_seconds {
            vec![VoiceLockPrototype {
                slot: VoiceLockPrototypeSlot::AnchorClean,
                embedding: normalized.clone(),
                voiced_seconds: stats.voiced_seconds,
                rms_dbfs: stats.rms_dbfs,
                snr_db: None,
                immutable: true,
                updated_at: updated_at.clone(),
            }]
        } else {
            Vec::new()
        };
        Ok(VoiceLockProfile {
            embedding: normalized,
            enrolled_seconds: stats.voiced_seconds,
            sample_count: 1,
            enrolled_device_uid: active_device_uid.map(str::to_string),
            updated_at,
            prototypes,
        })
    }

    /// Evaluates the deterministic 5-rule Split-Half Anti-Poisoning Gate and,
    /// if admitted, inserts or updates the matching non-anchor acoustic regime
    /// prototype while keeping Slot 0 (`anchorClean`) strictly immutable.
    pub fn admit_prototype(
        &self,
        profile: Option<&VoiceLockProfile>,
        candidate: &VoiceLockAdaptationCandidate,
        active_device_uid: Option<&str>,
        updated_at: impl Into<String>,
    ) -> Result<VoiceLockAdaptationOutcome, VoiceLockAdaptationRejection> {
        let Some(profile) = profile else {
            return Err(VoiceLockAdaptationRejection::ProfileNotReady);
        };
        if !profile.is_ready_with(self.required_enrolled_seconds) {
            return Err(VoiceLockAdaptationRejection::ProfileNotReady);
        }
        if active_device_uid != profile.enrolled_device_uid.as_deref() {
            return Err(VoiceLockAdaptationRejection::MicrophoneChanged);
        }
        let Some(anchor_raw) = profile.anchor_embedding() else {
            return Err(VoiceLockAdaptationRejection::ProfileNotReady);
        };
        let Some(norm_anchor) = l2_normalize(anchor_raw) else {
            return Err(VoiceLockAdaptationRejection::ProfileNotReady);
        };

        // Rule 1: Acoustic hygiene.
        let stats = &candidate.stats;
        if !stats.voiced_seconds.is_finite()
            || stats.voiced_seconds < DEFAULT_MIN_ADAPTATION_VOICED_SECONDS
        {
            return Err(VoiceLockAdaptationRejection::TooShort);
        }
        let min_rms = match candidate.trigger {
            VoiceLockAdaptationTrigger::Automatic => DEFAULT_MIN_ADAPTATION_AUTO_RMS_DBFS,
            VoiceLockAdaptationTrigger::ManualUserConfirmed => {
                DEFAULT_MIN_ADAPTATION_MANUAL_RMS_DBFS
            }
        };
        if !stats.rms_dbfs.is_finite() || stats.rms_dbfs < min_rms {
            return Err(VoiceLockAdaptationRejection::TooQuiet);
        }
        if !stats.spectral_flatness.is_finite()
            || stats.spectral_flatness > DEFAULT_MAX_ADAPTATION_SPECTRAL_FLATNESS
        {
            return Err(VoiceLockAdaptationRejection::TooNoisy);
        }
        if candidate.embedding.len() != EMBEDDING_DIMENSION
            || candidate.first_half_embedding.len() != EMBEDDING_DIMENSION
            || candidate.second_half_embedding.len() != EMBEDDING_DIMENSION
        {
            return Err(VoiceLockAdaptationRejection::TooShort);
        }
        let Some(norm_cand) = l2_normalize(&candidate.embedding) else {
            return Err(VoiceLockAdaptationRejection::TooQuiet);
        };
        let Some(norm_first) = l2_normalize(&candidate.first_half_embedding) else {
            return Err(VoiceLockAdaptationRejection::TooQuiet);
        };
        let Some(norm_second) = l2_normalize(&candidate.second_half_embedding) else {
            return Err(VoiceLockAdaptationRejection::TooQuiet);
        };

        // Rule 2: Split-half self-consistency (blocks owner+bystander mixed clips).
        let split_half_sim = cosine_similarity(&norm_first, &norm_second);
        if !split_half_sim.is_finite() || split_half_sim < DEFAULT_MIN_SPLIT_HALF_CONSISTENCY {
            return Err(VoiceLockAdaptationRejection::InconsistentSplitHalf);
        }

        // Rule 3: Dense 80 ms floor vs self (p10 >= 0.45 blocks mid-clip bystander bursts).
        let Some(step_self_p10) = percentile_f32(&candidate.step_self_similarities, 0.10) else {
            return Err(VoiceLockAdaptationRejection::MidClipIntrusion);
        };
        if !step_self_p10.is_finite() || step_self_p10 < DEFAULT_MIN_STEP_SELF_P10 {
            return Err(VoiceLockAdaptationRejection::MidClipIntrusion);
        }

        // Rule 4: Immutable clean anchor consistency (Slot 0 never drifts).
        let anchor_sim = cosine_similarity(&norm_cand, &norm_anchor);
        let min_anchor = match candidate.trigger {
            VoiceLockAdaptationTrigger::Automatic => DEFAULT_MIN_ANCHOR_AUTO_CONSISTENCY,
            VoiceLockAdaptationTrigger::ManualUserConfirmed => {
                DEFAULT_MIN_ANCHOR_MANUAL_CONSISTENCY
            }
        };
        if !anchor_sim.is_finite() || anchor_sim < min_anchor {
            return Err(VoiceLockAdaptationRejection::AnchorMismatch);
        }

        // Rule 5: Acoustic regime slot routing + diversity admission.
        let target_slot = if stats.rms_dbfs < DEFAULT_QUIET_SLOT_RMS_CEILING_DBFS {
            VoiceLockPrototypeSlot::QuietClose
        } else if candidate
            .snr_db
            .is_some_and(|snr| snr.is_finite() && snr < DEFAULT_NOISY_SLOT_SNR_CEILING_DB)
        {
            VoiceLockPrototypeSlot::NoisyRoom
        } else {
            VoiceLockPrototypeSlot::AltStyle
        };

        // Preserve immutable Slot 0 (`anchorClean`) at index 0, upgrading legacy v1 cleanly.
        let mut protos = profile.effective_prototypes();
        if let Some(pos) = protos
            .iter()
            .position(|p| p.slot == VoiceLockPrototypeSlot::AnchorClean)
        {
            if pos != 0 {
                let anchor = protos.remove(pos);
                protos.insert(0, anchor);
            }
            protos[0].immutable = true;
            protos[0].embedding = norm_anchor.clone();
        } else {
            protos.insert(
                0,
                VoiceLockPrototype {
                    slot: VoiceLockPrototypeSlot::AnchorClean,
                    embedding: norm_anchor.clone(),
                    voiced_seconds: profile.enrolled_seconds,
                    rms_dbfs: -24.0,
                    snr_db: None,
                    immutable: true,
                    updated_at: profile.updated_at.clone(),
                },
            );
            protos.truncate(MAX_PROTOTYPES);
        }

        let max_existing_sim = protos
            .iter()
            .map(|p| cosine_similarity(&norm_cand, &p.embedding))
            .fold(f32::NEG_INFINITY, f32::max);

        let existing_idx = protos
            .iter()
            .enumerate()
            .find(|(_, p)| p.slot == target_slot && !p.immutable)
            .map(|(i, _)| i);

        if existing_idx.is_some() && max_existing_sim >= DEFAULT_MAX_REDUNDANCY_SIMILARITY {
            return Err(VoiceLockAdaptationRejection::RedundantPrototype);
        }

        let updated_at = updated_at.into();
        let entry = VoiceLockPrototype {
            slot: target_slot,
            embedding: norm_cand,
            voiced_seconds: stats.voiced_seconds,
            rms_dbfs: stats.rms_dbfs,
            snr_db: candidate.snr_db.filter(|v| v.is_finite()),
            immutable: false,
            updated_at: updated_at.clone(),
        };

        let replaced_existing = if let Some(idx) = existing_idx {
            protos[idx] = entry;
            true
        } else {
            if protos.len() >= MAX_PROTOTYPES {
                protos.truncate(MAX_PROTOTYPES - 1);
            }
            protos.push(entry);
            false
        };

        // Recompute L2-normalized centroid for global FiLM and v1 fallback.
        let mut sum = vec![0.0_f32; EMBEDDING_DIMENSION];
        for proto in &protos {
            for (dst, &v) in sum.iter_mut().zip(proto.embedding.iter()) {
                *dst += v;
            }
        }
        let centroid = l2_normalize(&sum).unwrap_or(norm_anchor);

        let updated_profile = VoiceLockProfile {
            embedding: centroid,
            enrolled_seconds: profile.enrolled_seconds,
            sample_count: profile.sample_count + 1,
            enrolled_device_uid: profile.enrolled_device_uid.clone(),
            updated_at,
            prototypes: protos,
        };

        Ok(VoiceLockAdaptationOutcome {
            profile: updated_profile,
            slot: target_slot,
            replaced_existing,
            split_half_similarity: split_half_sim,
            step_self_p10,
            anchor_similarity: anchor_sim,
            max_existing_similarity: max_existing_sim,
        })
    }

    /// Updates or starts the rolling L2-normalized voiceprint from a clean solo
    /// take. Returns `None` when the take is unsuitable, the embedding is
    /// malformed, or the utterance fails pairwise consistency against an
    /// in-progress profile on the same microphone (`< min_enrollment_consistency`).
    /// Switching microphones starts clean re-adaptation on the new device while
    /// keeping gating fail-open until `required_enrolled_seconds`.
    pub fn enroll(
        &self,
        profile: Option<&VoiceLockProfile>,
        embedding: &[f32],
        stats: &VoiceLockAudioStats,
        active_device_uid: Option<&str>,
        updated_at: impl Into<String>,
    ) -> Option<VoiceLockProfile> {
        self.enroll_checked(profile, embedding, stats, active_device_uid, updated_at)
            .ok()
    }

    /// Fast pre-check for fail-open safety conditions that can be decided
    /// before invoking speaker inference.
    pub fn precheck_fail_open(
        &self,
        stats: &VoiceLockAudioStats,
        active_device_uid: Option<&str>,
        profile: Option<&VoiceLockProfile>,
    ) -> Option<VoiceLockKeepReason> {
        let Some(profile) = profile else {
            return Some(VoiceLockKeepReason::ProfileNotReady);
        };
        if !profile.is_ready_with(self.required_enrolled_seconds) {
            return Some(VoiceLockKeepReason::ProfileNotReady);
        }
        if active_device_uid != profile.enrolled_device_uid.as_deref() {
            return Some(VoiceLockKeepReason::MicrophoneChanged);
        }
        if !stats.voiced_seconds.is_finite() || stats.voiced_seconds < self.min_voiced_seconds {
            return Some(VoiceLockKeepReason::TooShort);
        }
        if !stats.rms_dbfs.is_finite() || stats.rms_dbfs < self.quiet_floor_dbfs {
            return Some(VoiceLockKeepReason::TooQuiet);
        }
        if stats.voicing_ratio.is_finite()
            && stats.spectral_flatness.is_finite()
            && stats.voicing_ratio < self.whisper_voicing_ceiling
            && stats.spectral_flatness > self.whisper_flatness_floor
        {
            return Some(VoiceLockKeepReason::WhisperProfile);
        }
        None
    }

    /// Evaluates whether an emitted dictation take belongs to the enrolled user
    /// or should be suppressed as stranger bleed during a pause.
    pub fn evaluate(
        &self,
        stats: &VoiceLockAudioStats,
        whole_similarity: Option<f32>,
        max_sub_window_similarity: Option<f32>,
        active_device_uid: Option<&str>,
        profile: Option<&VoiceLockProfile>,
    ) -> VoiceLockDecision {
        if let Some(reason) = self.precheck_fail_open(stats, active_device_uid, profile) {
            return VoiceLockDecision::Keep(reason);
        }

        let best = [whole_similarity, max_sub_window_similarity]
            .into_iter()
            .flatten()
            .filter(|v| v.is_finite())
            .reduce(f32::max);

        let Some(score) = best else {
            return VoiceLockDecision::Keep(VoiceLockKeepReason::SimilarityUnavailable);
        };
        if score >= self.theta {
            VoiceLockDecision::Keep(VoiceLockKeepReason::SpeakerMatched)
        } else {
            VoiceLockDecision::SuppressStranger { score }
        }
    }

    /// Pure 2-state Viterbi per-word speaker filter over a single-pass dense
    /// speaker similarity curve (80 ms steps, 2.0 s sliding-window CMVN).
    ///
    /// Guarantees:
    /// - Byte-identical `PassThrough` when disabled, unenrolled, mic switched,
    ///   short, quiet, whispered, or curve unavailable.
    /// - Samples each word at its TDT speech onset `[start, min(end, start + 0.48 s)]`
    ///   so words stretched across a 4 s thinking pause never average silence.
    /// - Double-anchor guard (`max_word >= hi_owner` AND `min_word < valley`)
    ///   keeps quiet returning owner speech and uncertain overlaps intact.
    #[allow(clippy::too_many_arguments)]
    pub fn viterbi_filter_words(
        &self,
        enabled: bool,
        stats: &VoiceLockAudioStats,
        active_device_uid: Option<&str>,
        profile: Option<&VoiceLockProfile>,
        words: &[TimedWord],
        whole_similarity: Option<f32>,
        step_similarities: Option<&[f32]>,
        config: &WordFilterConfig,
    ) -> VoiceLockWordFilterResult {
        if !enabled {
            return VoiceLockWordFilterResult::PassThrough(VoiceLockKeepReason::ProfileNotReady);
        }
        if let Some(reason) = self.precheck_fail_open(stats, active_device_uid, profile) {
            return VoiceLockWordFilterResult::PassThrough(reason);
        }
        let Some(whole_sim) = whole_similarity.filter(|v| v.is_finite()) else {
            return VoiceLockWordFilterResult::PassThrough(
                VoiceLockKeepReason::SimilarityUnavailable,
            );
        };
        let Some(curve) =
            step_similarities.filter(|c| !c.is_empty() && c.iter().all(|v| v.is_finite()))
        else {
            return VoiceLockWordFilterResult::PassThrough(
                VoiceLockKeepReason::SimilarityUnavailable,
            );
        };
        if words.is_empty()
            || !config.step_seconds.is_finite()
            || config.step_seconds <= 0.0
            || !config.tdt_onset_cap_seconds.is_finite()
            || config.tdt_onset_cap_seconds <= 0.0
        {
            return VoiceLockWordFilterResult::PassThrough(
                VoiceLockKeepReason::SimilarityUnavailable,
            );
        }

        let n_steps = curve.len();
        let mut word_scores = Vec::with_capacity(words.len());
        for word in words {
            if !word.start_seconds.is_finite()
                || !word.end_seconds.is_finite()
                || word.start_seconds < 0.0
                || word.end_seconds < word.start_seconds
            {
                return VoiceLockWordFilterResult::PassThrough(
                    VoiceLockKeepReason::SimilarityUnavailable,
                );
            }
            let t0 = word.start_seconds;
            let t1 = word.end_seconds.min(t0 + config.tdt_onset_cap_seconds);
            let lo = (t0 / config.step_seconds)
                .floor()
                .clamp(0.0, (n_steps - 1) as f64) as usize;
            let hi = (t1 / config.step_seconds)
                .ceil()
                .clamp((lo + 1) as f64, n_steps as f64) as usize;
            let sum: f64 = curve[lo..hi].iter().map(|&v| f64::from(v)).sum();
            word_scores.push((sum / (hi - lo) as f64) as f32);
        }

        let max_w = word_scores
            .iter()
            .copied()
            .fold(f32::NEG_INFINITY, f32::max);
        let min_w = word_scores.iter().copied().fold(f32::INFINITY, f32::min);
        let best_whole = whole_sim.max(max_w);

        if best_whole < config.whole_threshold {
            return VoiceLockWordFilterResult::SuppressAll { score: best_whole };
        }
        let eff_valley = if config.stranger_valley_scale > 0.0 {
            (best_whole * config.stranger_valley_scale).clamp(
                config
                    .stranger_valley_min
                    .min(config.stranger_valley_threshold),
                config.stranger_valley_threshold,
            )
        } else {
            config.stranger_valley_threshold
        };
        if best_whole < config.hi_owner_threshold
            || min_w >= eff_valley
            || (best_whole - min_w) < config.separation_margin
        {
            return VoiceLockWordFilterResult::PassThrough(VoiceLockKeepReason::SpeakerMatched);
        }

        let n = words.len();
        let mut dp0 = vec![0.0_f64; n];
        let mut dp1 = vec![0.0_f64; n];
        let mut bt0 = vec![0_u8; n];
        let mut bt1 = vec![1_u8; n];

        let eff_lo = if config.lo_scale > 0.0 {
            (best_whole * config.lo_scale)
                .clamp(config.lo_min.min(config.lo_threshold), config.lo_threshold)
        } else {
            config.lo_threshold
        };
        let lo_th = f64::from(eff_lo);
        let base_pen = f64::from(config.switch_penalty);
        let pause_scale = f64::from(config.pause_penalty_scale);

        for i in 0..n {
            let dur = (words[i].end_seconds - words[i].start_seconds).clamp(
                config.min_word_duration_seconds,
                config.max_word_duration_seconds,
            );
            let e1 = (f64::from(word_scores[i]) - lo_th) * dur;
            let e0 = -e1;
            if i == 0 {
                dp0[0] = e0;
                dp1[0] = e1;
                bt0[0] = 0;
                bt1[0] = 1;
            } else {
                let gap = words[i].start_seconds - words[i - 1].end_seconds;
                let prev_span = words[i - 1].end_seconds - words[i - 1].start_seconds;
                let has_pause = gap >= config.pause_gap_seconds
                    || prev_span >= config.tdt_stretched_span_seconds;
                let pen = base_pen * if has_pause { pause_scale } else { 1.0 };

                let from0_to0 = dp0[i - 1];
                let from1_to0 = dp1[i - 1] - pen;
                if from0_to0 >= from1_to0 {
                    dp0[i] = from0_to0 + e0;
                    bt0[i] = 0;
                } else {
                    dp0[i] = from1_to0 + e0;
                    bt0[i] = 1;
                }

                let from1_to1 = dp1[i - 1];
                let from0_to1 = dp0[i - 1] - pen;
                if from1_to1 >= from0_to1 {
                    dp1[i] = from1_to1 + e1;
                    bt1[i] = 1;
                } else {
                    dp1[i] = from0_to1 + e1;
                    bt1[i] = 0;
                }
            }
        }

        let mut state = vec![0_u8; n];
        state[n - 1] = u8::from(dp1[n - 1] >= dp0[n - 1]);
        for i in (0..n - 1).rev() {
            state[i] = if state[i + 1] == 1 {
                bt1[i + 1]
            } else {
                bt0[i + 1]
            };
        }

        let kept: Vec<usize> = (0..n).filter(|&i| state[i] == 1).collect();
        if kept.is_empty() {
            VoiceLockWordFilterResult::SuppressAll { score: best_whole }
        } else if kept.len() == n {
            VoiceLockWordFilterResult::PassThrough(VoiceLockKeepReason::SpeakerMatched)
        } else {
            VoiceLockWordFilterResult::KeepSubset { kept_indices: kept }
        }
    }

    /// Pure Rust active-frame audio analyzer matching `VoiceLockGate.analyzeAudio`:
    /// 25 ms frames, 10 ms hop, 95th-percentile active-frame gate, 512-point Hann
    /// FFT voicing ratio (80–450 Hz / 1500–6000 Hz) and spectral flatness
    /// (300–6000 Hz).
    pub fn analyze_audio(samples: &[f32], sample_rate: u32) -> VoiceLockAudioStats {
        let silent = VoiceLockAudioStats {
            rms_dbfs: -90.0,
            voicing_ratio: 0.0,
            spectral_flatness: 1.0,
            voiced_seconds: 0.0,
        };
        if sample_rate == 0 {
            return silent;
        }
        let sr = f64::from(sample_rate);
        let frame_length = (0.025 * sr) as usize;
        let hop_length = ((0.010 * sr) as usize).max(1);
        if frame_length == 0 || samples.len() < frame_length {
            return silent;
        }

        let frame_count = 1 + (samples.len() - frame_length) / hop_length;
        let mut frame_mean_sq = vec![0.0_f64; frame_count];
        let mut frame_rms = vec![0.0_f64; frame_count];
        let inv_frame_len = 1.0 / frame_length as f64;

        for f in 0..frame_count {
            let start = f * hop_length;
            let mut sum_sq = 0.0_f64;
            for &sample in &samples[start..start + frame_length] {
                let s = f64::from(sample);
                sum_sq += s * s;
            }
            let mean_sq = sum_sq * inv_frame_len;
            frame_mean_sq[f] = mean_sq;
            frame_rms[f] = (mean_sq + 1e-12).sqrt();
        }

        let peak_rms = percentile95(&frame_rms);
        let active_threshold = (peak_rms * 0.20).max(1e-4);

        let mut active_indices = Vec::with_capacity(frame_count);
        for (f, &rms) in frame_rms.iter().enumerate() {
            if rms >= active_threshold {
                active_indices.push(f);
            }
        }

        let voiced_seconds = (active_indices.len() * hop_length) as f64 / sr;
        let analyzed_indices: Vec<usize> = if active_indices.len() >= 3 {
            active_indices
        } else {
            (0..frame_count).collect()
        };

        let active_sum_mean_sq: f64 = analyzed_indices.iter().map(|&idx| frame_mean_sq[idx]).sum();
        let active_rms = (active_sum_mean_sq / analyzed_indices.len() as f64 + 1e-12).sqrt();
        let rms_dbfs = 20.0 * active_rms.max(1e-6).log10();

        let max_fft_frames = 400_usize;
        let fft_indices: Vec<usize> = if analyzed_indices.len() <= max_fft_frames {
            analyzed_indices
        } else {
            let last = (analyzed_indices.len() - 1) as f64;
            (0..max_fft_frames)
                .map(|i| {
                    let pos = ((i as f64) * last / (max_fft_frames - 1) as f64).round() as usize;
                    analyzed_indices[pos]
                })
                .collect()
        };

        let mut fft_size = 512_usize;
        while fft_size < frame_length {
            fft_size <<= 1;
        }
        let half_bins = fft_size / 2;
        let freq_step = sr / fft_size as f64;

        let mut low_bins = Vec::new();
        let mut high_bins = Vec::new();
        let mut flatness_bins = Vec::new();
        for k in 0..=half_bins {
            let freq = k as f64 * freq_step;
            if (80.0..=450.0).contains(&freq) {
                low_bins.push(k);
            }
            if (1500.0..=6000.0).contains(&freq) {
                high_bins.push(k);
            }
            if (300.0..=6000.0).contains(&freq) {
                flatness_bins.push(k);
            }
        }

        let denom = (frame_length.saturating_sub(1)).max(1) as f64;
        let window: Vec<f64> = (0..frame_length)
            .map(|n| 0.5 - 0.5 * (2.0 * std::f64::consts::PI * n as f64 / denom).cos())
            .collect();

        let plan = Radix2Fft::new(fft_size);
        let mut re = vec![0.0_f64; fft_size];
        let mut im = vec![0.0_f64; fft_size];

        let mut low_energy_sum = 0.0_f64;
        let mut high_energy_sum = 0.0_f64;
        let mut flatness_sum = 0.0_f64;

        for &frame_index in &fft_indices {
            let start = frame_index * hop_length;
            for n in 0..frame_length {
                re[n] = f64::from(samples[start + n]) * window[n];
                im[n] = 0.0;
            }
            for n in frame_length..fft_size {
                re[n] = 0.0;
                im[n] = 0.0;
            }
            plan.forward(&mut re, &mut im);

            for &k in &low_bins {
                low_energy_sum += re[k] * re[k] + im[k] * im[k] + 1e-12;
            }
            for &k in &high_bins {
                high_energy_sum += re[k] * re[k] + im[k] * im[k] + 1e-12;
            }
            if !flatness_bins.is_empty() {
                let mut log_sum = 0.0_f64;
                let mut arith_sum = 0.0_f64;
                for &k in &flatness_bins {
                    let p = re[k] * re[k] + im[k] * im[k] + 1e-12;
                    log_sum += p.ln();
                    arith_sum += p;
                }
                let inv_band = 1.0 / flatness_bins.len() as f64;
                let geom_mean = (log_sum * inv_band).exp();
                let arith_mean = arith_sum * inv_band;
                if arith_mean > 0.0 {
                    flatness_sum += geom_mean / arith_mean;
                }
            }
        }

        let analyzed_count = fft_indices.len() as f64;
        let low_mean = if low_bins.is_empty() {
            0.0
        } else {
            low_energy_sum / (analyzed_count * low_bins.len() as f64)
        };
        let high_mean = if high_bins.is_empty() {
            1e-12
        } else {
            high_energy_sum / (analyzed_count * high_bins.len() as f64)
        };
        let voicing_ratio = low_mean / high_mean.max(1e-12);
        let spectral_flatness = if flatness_bins.is_empty() {
            1.0
        } else {
            flatness_sum / analyzed_count
        };

        VoiceLockAudioStats {
            rms_dbfs,
            voicing_ratio,
            spectral_flatness,
            voiced_seconds,
        }
    }
}

/// A take in which nothing resembles the owner has its nearest stretch under
/// this likeness, in the short window and in the long one.
pub const STRANGER_ALONE_LIKENESS: f32 = 0.22;
/// From this many decibels between loud and soft a take counts as clear sound. A
/// crowd or music fills the gaps, and there the owner's own likeness drops.
pub const STRANGER_ALONE_CLEAR_DB: f64 = 18.0;
/// Under this share of sound above 5 kHz a take is a phone-quality call, where
/// the owner's likeness drops too.
pub const STRANGER_ALONE_NARROW_DB: f64 = -55.0;

/// Whether a whole take is somebody else's: clear sound in which no part
/// resembles the owner. A model that knows the owner still writes such a take
/// now and then, because nobody else is there to compare with.
///
/// `fddt` are the features the recognizer already got, four a step of 80 ms:
/// short and long likeness, log10 level against the middle level, voiced.
/// `samples` are the same take at 16 kHz. Only for a whole take, never for single
/// words, and only to hold it back in History, never to throw it away.
/// The numbers were chosen and tested in `research/voice-lock-price-2026-12`.
pub fn is_stranger_alone(fddt: &[f32], samples: &[f32]) -> bool {
    if fddt.is_empty() || fddt.len() % 4 != 0 || !fddt.iter().all(|v| v.is_finite()) {
        return false;
    }
    // The short window sees one word of the owner between two of a stranger.
    for window in 0..2 {
        let mut likeness: Vec<f32> = fddt.chunks_exact(4).map(|step| step[window]).collect();
        likeness.sort_by(|a, b| b.total_cmp(a));
        let nearest = &likeness[..likeness.len().min(3)];
        if nearest.iter().sum::<f32>() / nearest.len() as f32 >= STRANGER_ALONE_LIKENESS {
            return false;
        }
    }
    let levels: Vec<f64> = fddt
        .chunks_exact(4)
        .map(|step| 20.0 * f64::from(step[2]))
        .collect();
    percentile(&levels, 0.95) - percentile(&levels, 0.10) >= STRANGER_ALONE_CLEAR_DB
        && share_above_five_khz(samples) >= STRANGER_ALONE_NARROW_DB
}

/// Sound between 5 and 7.5 kHz against 300 to 3400 Hz in decibels, over the
/// louder half of a 16 kHz take. Nothing to measure counts as narrow.
fn share_above_five_khz(samples: &[f32]) -> f64 {
    const SIZE: usize = 512;
    let energies: Vec<f64> = samples
        .chunks_exact(SIZE)
        .map(|frame| frame.iter().map(|&x| f64::from(x) * f64::from(x)).sum())
        .collect();
    if energies.is_empty() {
        return f64::NEG_INFINITY;
    }
    let middle = percentile(&energies, 0.5);
    let plan = Radix2Fft::new(SIZE);
    let (mut re, mut im) = (vec![0.0_f64; SIZE], vec![0.0_f64; SIZE]);
    let (mut low, mut high) = (0.0_f64, 0.0_f64);
    for (frame, _) in samples
        .chunks_exact(SIZE)
        .zip(&energies)
        .filter(|(_, &e)| e >= middle)
    {
        for (n, &x) in frame.iter().enumerate() {
            let turn = 2.0 * std::f64::consts::PI * n as f64 / (SIZE - 1) as f64;
            re[n] = f64::from(x) * (0.5 - 0.5 * turn.cos());
            im[n] = 0.0;
        }
        plan.forward(&mut re, &mut im);
        for k in 0..=SIZE / 2 {
            let hz = k as f64 * f64::from(SAMPLE_RATE) / SIZE as f64;
            let power = re[k] * re[k] + im[k] * im[k];
            if (300.0..=3400.0).contains(&hz) {
                low += power;
            } else if (5000.0..=7500.0).contains(&hz) {
                high += power;
            }
        }
    }
    10.0 * ((high + 1e-12) / (low + 1e-12)).log10()
}

fn percentile95(values: &[f64]) -> f64 {
    percentile(values, 0.95)
}

fn percentile(values: &[f64], q: f64) -> f64 {
    if values.is_empty() {
        return 0.0;
    }
    let mut sorted = values.to_vec();
    sorted.sort_by(|a, b| a.total_cmp(b));
    let position = q * (sorted.len() - 1) as f64;
    let lower = position.floor() as usize;
    let upper = (lower + 1).min(sorted.len() - 1);
    let fraction = position - lower as f64;
    sorted[lower] + fraction * (sorted[upper] - sorted[lower])
}

/// Minimal in-place iterative radix-2 Cooley-Tukey FFT with precomputed tables.
struct Radix2Fft {
    size: usize,
    bit_reverse: Vec<usize>,
    cos_table: Vec<f64>,
    sin_table: Vec<f64>,
}

impl Radix2Fft {
    fn new(size: usize) -> Self {
        let bits = size.trailing_zeros() as usize;
        let mut bit_reverse = vec![0_usize; size];
        for (i, slot) in bit_reverse.iter_mut().enumerate() {
            let mut x = i;
            let mut r = 0_usize;
            for _ in 0..bits {
                r = (r << 1) | (x & 1);
                x >>= 1;
            }
            *slot = r;
        }

        let half = size / 2;
        let mut cos_table = vec![0.0_f64; half];
        let mut sin_table = vec![0.0_f64; half];
        for k in 0..half {
            let angle = -2.0 * std::f64::consts::PI * k as f64 / size as f64;
            cos_table[k] = angle.cos();
            sin_table[k] = angle.sin();
        }
        Self {
            size,
            bit_reverse,
            cos_table,
            sin_table,
        }
    }

    fn forward(&self, re: &mut [f64], im: &mut [f64]) {
        for i in 0..self.size {
            let j = self.bit_reverse[i];
            if i < j {
                re.swap(i, j);
                im.swap(i, j);
            }
        }
        let mut len = 2_usize;
        while len <= self.size {
            let half = len >> 1;
            let step = self.size / len;
            let mut i = 0_usize;
            while i < self.size {
                let mut table_idx = 0_usize;
                for j in 0..half {
                    let wr = self.cos_table[table_idx];
                    let wi = self.sin_table[table_idx];
                    table_idx += step;
                    let u = i + j;
                    let v = u + half;
                    let tr = wr * re[v] - wi * im[v];
                    let ti = wr * im[v] + wi * re[v];
                    re[v] = re[u] - tr;
                    im[v] = im[u] - ti;
                    re[u] += tr;
                    im[u] += ti;
                }
                i += len;
            }
            len <<= 1;
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn unit_vector(dominant: usize, jitter: f32) -> Vec<f32> {
        let mut v = vec![jitter; EMBEDDING_DIMENSION];
        v[dominant] = 1.0;
        l2_normalize(&v).expect("non-zero vector normalizes")
    }

    /// Matches `VoiceLockTests.voicedSpeechSignal` in Swift.
    fn voiced_speech_signal(
        duration_seconds: f64,
        amplitude: f32,
        fundamental_hz: f64,
    ) -> Vec<f32> {
        let count = (duration_seconds * f64::from(SAMPLE_RATE)) as usize;
        let two_pi = 2.0 * std::f64::consts::PI;
        (0..count)
            .map(|i| {
                let t = i as f64 / f64::from(SAMPLE_RATE);
                let s = 0.75 * (two_pi * fundamental_hz * t).sin()
                    + 0.25 * (two_pi * (fundamental_hz * 2.0) * t).sin();
                amplitude * s as f32
            })
            .collect()
    }

    /// Matches `VoiceLockTests.whisperLikeNoiseSignal` in Swift (same LCG seed).
    fn whisper_like_noise_signal(duration_seconds: f64, amplitude: f32) -> Vec<f32> {
        let count = (duration_seconds * f64::from(SAMPLE_RATE)) as usize;
        let mut state: u64 = 0x1234_5678_9ABC_DEF0;
        let mut prev = 0.0_f32;
        let mut out = Vec::with_capacity(count);
        for _ in 0..count {
            state = state
                .wrapping_mul(6_364_136_223_846_793_005)
                .wrapping_add(1_442_695_040_888_963_407);
            let raw = ((state >> 32) as u32 as i32) as f32 / i32::MAX as f32;
            let high_passed = raw - 0.95 * prev;
            prev = raw;
            out.push(amplitude * high_passed);
        }
        out
    }

    struct StubEmbedder<F>(F);

    impl<F> VoiceEmbedder for StubEmbedder<F>
    where
        F: Fn(&[f32]) -> Option<Vec<f32>> + Send + Sync,
    {
        fn is_available(&self) -> bool {
            true
        }

        fn embed(&self, samples: &[f32]) -> Option<Vec<f32>> {
            (self.0)(samples)
        }
    }

    /// Two halves of a line with a breath between them: the first is not enough,
    /// and it counts together with the second.
    #[test]
    fn a_breath_between_two_lines_throws_no_voice_away() {
        let mut sound = voiced_speech_signal(1.0, 0.20, 160.0);
        sound.extend(vec![0.0; 2 * 16_000 + 3_200]);
        sound.extend(voiced_speech_signal(4.0, 0.20, 160.0));
        let judge = |piece: &VoiceLockLessonPiece| {
            let heard = &sound[..(piece.seconds * 16_000.0) as usize];
            VoiceLockGate::new().diagnose_enrollment(&VoiceLockGate::analyze_audio(heard, 16_000))
        };

        let mut piece = VoiceLockLessonPiece::new();
        assert_eq!(judge(&piece), Some(VoiceLockEnrollmentRejection::TooShort));
        assert!(piece.is_kept_with_too_little_voice());
        assert_eq!(piece.seconds, 4.5);
        assert_eq!(judge(&piece), None);
        piece.begin_anew();
        assert_eq!(piece.seconds, VoiceLockLessonPiece::LINE);
    }

    /// Whoever breathes between the lines reads each of them once.
    #[test]
    fn four_lines_are_a_whole_voice() {
        let gate = VoiceLockGate::new();
        let embedding = vec![1.0_f32; EMBEDDING_DIMENSION];
        let mut sound = voiced_speech_signal(2.3, 0.20, 160.0);
        sound.extend(vec![0.0; 16_000 * 12 / 10]);
        let heard = VoiceLockGate::analyze_audio(&sound, 16_000);
        assert!(heard.voiced_seconds < 2.6);
        let mut voice = None;
        for line in 1..=4 {
            let stats = heard.read_aloud(VoiceLockLessonPiece::LINE);
            let next = gate.enroll_checked(voice.as_ref(), &embedding, &stats, None, "");
            voice = Some(next.unwrap());
            assert_eq!(voice.as_ref().unwrap().is_ready(), line == 4);
        }
    }

    /// A click now and then never becomes a voice, and is not kept for ever.
    #[test]
    fn whoever_stopped_reading_begins_anew() {
        let mut piece = VoiceLockLessonPiece::new();
        let mut kept = 0;
        while piece.is_kept_with_too_little_voice() {
            kept += 1;
        }
        assert_eq!(kept, 7);
        assert_eq!(piece, VoiceLockLessonPiece::new());
    }

    #[test]
    fn analyze_audio_distinguishes_voiced_speech_from_whisper_and_silence() {
        let voiced = voiced_speech_signal(2.0, 0.20, 160.0);
        let voiced_stats = VoiceLockGate::analyze_audio(&voiced, SAMPLE_RATE);
        assert!(voiced_stats.voiced_seconds > 1.5);
        assert!(voiced_stats.rms_dbfs > -30.0);
        assert!(voiced_stats.voicing_ratio > 10.0);
        assert!(voiced_stats.spectral_flatness < 0.20);

        let whisper = whisper_like_noise_signal(2.0, 0.08);
        let whisper_stats = VoiceLockGate::analyze_audio(&whisper, SAMPLE_RATE);
        assert!(whisper_stats.voiced_seconds > 1.5);
        assert!(whisper_stats.voicing_ratio < DEFAULT_WHISPER_VOICING_CEILING);
        assert!(whisper_stats.spectral_flatness > DEFAULT_WHISPER_FLATNESS_FLOOR);

        let silence = vec![0.0_f32; SAMPLE_RATE as usize * 2];
        let silence_stats = VoiceLockGate::analyze_audio(&silence, SAMPLE_RATE);
        assert!(silence_stats.voiced_seconds.abs() < 0.001);
        assert!(silence_stats.rms_dbfs < DEFAULT_QUIET_FLOOR_DBFS);
    }

    #[test]
    fn auto_enrollment_accumulates_twelve_seconds_and_rejects_unclean_takes() {
        let gate = VoiceLockGate::new();
        let device_uid = Some("BuiltInMicrophoneDevice");

        let short = VoiceLockAudioStats {
            rms_dbfs: -22.0,
            voicing_ratio: 12.0,
            spectral_flatness: 0.05,
            voiced_seconds: 1.2,
        };
        let quiet = VoiceLockAudioStats {
            rms_dbfs: -52.0,
            voicing_ratio: 12.0,
            spectral_flatness: 0.05,
            voiced_seconds: 3.0,
        };
        let whisper = VoiceLockAudioStats {
            rms_dbfs: -25.0,
            voicing_ratio: 0.4,
            spectral_flatness: 0.45,
            voiced_seconds: 3.0,
        };
        let noisy_flat = VoiceLockAudioStats {
            rms_dbfs: -24.0,
            voicing_ratio: 3.2,
            spectral_flatness: 0.30,
            voiced_seconds: 3.0,
        };
        let bright_voice = VoiceLockAudioStats {
            rms_dbfs: -24.0,
            voicing_ratio: 2.5,
            spectral_flatness: 0.14,
            voiced_seconds: 3.0,
        };
        let clean = VoiceLockAudioStats {
            rms_dbfs: -22.0,
            voicing_ratio: 11.5,
            spectral_flatness: 0.06,
            voiced_seconds: 4.0,
        };

        assert!(!gate.is_clean_enrollment_candidate(&short));
        assert!(!gate.is_clean_enrollment_candidate(&quiet));
        assert!(!gate.is_clean_enrollment_candidate(&whisper));
        assert!(!gate.is_clean_enrollment_candidate(&noisy_flat));
        assert!(gate.is_clean_enrollment_candidate(&bright_voice));
        assert!(gate.is_clean_enrollment_candidate(&clean));

        assert!(gate
            .enroll(
                None,
                &unit_vector(0, 0.0),
                &short,
                device_uid,
                "2026-12-10T00:00:00Z"
            )
            .is_none());
        assert!(gate
            .enroll(
                None,
                &unit_vector(0, 0.0),
                &whisper,
                device_uid,
                "2026-12-10T00:00:00Z"
            )
            .is_none());
        assert!(gate
            .enroll(
                None,
                &[1.0, 0.0, 0.0],
                &clean,
                device_uid,
                "2026-12-10T00:00:00Z"
            )
            .is_none());

        let mut profile: Option<VoiceLockProfile> = None;
        for i in 0..3 {
            let emb = unit_vector(0, i as f32 * 0.01);
            profile = gate.enroll(
                profile.as_ref(),
                &emb,
                &clean,
                device_uid,
                format!("2026-12-10T00:00:0{i}Z"),
            );
            let p = profile.as_ref().expect("enrollment succeeds");
            if i == 0 {
                // Inconsistent bystander utterance (< 0.40 cosine) must be rejected without poisoning.
                assert!(gate
                    .enroll(
                        Some(p),
                        &unit_vector(1, 0.0),
                        &clean,
                        device_uid,
                        "2026-12-10T00:00:09Z"
                    )
                    .is_none());
            }
            if i < 2 {
                assert!(!p.is_ready(), "must remain not ready below 12.0 s");
            }
        }

        let enrolled = profile.expect("completed profile");
        assert!(enrolled.is_ready());
        assert!((enrolled.enrolled_seconds - 12.0).abs() < 1e-3);
        assert_eq!(enrolled.sample_count, 3);
        assert_eq!(enrolled.enrolled_device_uid.as_deref(), device_uid);
        assert_eq!(enrolled.embedding.len(), EMBEDDING_DIMENSION);

        let norm = enrolled
            .embedding
            .iter()
            .map(|&v| v * v)
            .sum::<f32>()
            .sqrt();
        assert!((norm - 1.0).abs() < 1e-4);

        // Once ready on the same microphone, further takes do not drift the profile.
        let after_ready = gate
            .enroll(
                Some(&enrolled),
                &unit_vector(5, 0.0),
                &clean,
                device_uid,
                "2026-12-10T00:01:00Z",
            )
            .expect("returns existing");
        assert_eq!(after_ready, enrolled);
    }

    #[test]
    fn gate_rejects_stranger_and_keeps_user_and_overlap_at_theta_zero_point_two_zero() {
        let gate = VoiceLockGate::new();
        assert!((gate.theta - 0.20).abs() < 1e-6);

        let device_uid = Some("BuiltInMicrophoneDevice");
        let ready = VoiceLockProfile {
            embedding: unit_vector(0, 0.0),
            enrolled_seconds: 12.5,
            sample_count: 4,
            enrolled_device_uid: device_uid.map(str::to_string),
            updated_at: "2026-12-10T00:00:00Z".into(),
            prototypes: Vec::new(),
        };
        let normal = VoiceLockAudioStats {
            rms_dbfs: -26.0,
            voicing_ratio: 9.0,
            spectral_flatness: 0.08,
            voiced_seconds: 2.5,
        };

        // Stranger pause clip (< 0.20) -> suppress.
        let stranger = gate.evaluate(&normal, Some(0.09), Some(0.09), device_uid, Some(&ready));
        assert_eq!(
            stranger,
            VoiceLockDecision::SuppressStranger { score: 0.09 }
        );
        assert!(!stranger.should_keep());

        // Same-speaker speech (>= 0.20) -> 0% dropped clips.
        for sim in [0.20_f32, 0.35, 0.62, 0.78, 0.94] {
            let decision = gate.evaluate(&normal, Some(sim), Some(sim), device_uid, Some(&ready));
            assert_eq!(
                decision,
                VoiceLockDecision::Keep(VoiceLockKeepReason::SpeakerMatched)
            );
            assert!(decision.should_keep());
        }

        // Overlap take (whole < 0.20, one 2 s sub-window >= 0.20) -> keep.
        let overlap = gate.evaluate(&normal, Some(0.12), Some(0.36), device_uid, Some(&ready));
        assert_eq!(
            overlap,
            VoiceLockDecision::Keep(VoiceLockKeepReason::SpeakerMatched)
        );
    }

    #[test]
    fn all_fail_open_safety_gates_keep_speech_even_with_low_similarity() {
        let gate = VoiceLockGate::new();
        let built_in = Some("BuiltInMicrophoneDevice");
        let headset = Some("USB-Headset-Input");
        let ready = VoiceLockProfile {
            embedding: unit_vector(0, 0.0),
            enrolled_seconds: 14.0,
            sample_count: 5,
            enrolled_device_uid: built_in.map(str::to_string),
            updated_at: "2026-12-10T00:00:00Z".into(),
            prototypes: Vec::new(),
        };
        let normal = VoiceLockAudioStats {
            rms_dbfs: -25.0,
            voicing_ratio: 10.0,
            spectral_flatness: 0.07,
            voiced_seconds: 2.0,
        };

        // 1. Incomplete enrollment (< 12s) or absent profile -> fail-open.
        let partial = VoiceLockProfile {
            enrolled_seconds: 11.9,
            ..ready.clone()
        };
        assert_eq!(
            gate.evaluate(&normal, Some(0.01), Some(0.01), built_in, Some(&partial)),
            VoiceLockDecision::Keep(VoiceLockKeepReason::ProfileNotReady)
        );
        assert_eq!(
            gate.evaluate(&normal, Some(0.01), Some(0.01), built_in, None),
            VoiceLockDecision::Keep(VoiceLockKeepReason::ProfileNotReady)
        );

        // 2. Short utterance (< 0.45s) -> fail-open.
        let short = VoiceLockAudioStats {
            voiced_seconds: 0.44,
            ..normal
        };
        assert_eq!(
            gate.evaluate(&short, Some(0.01), Some(0.01), built_in, Some(&ready)),
            VoiceLockDecision::Keep(VoiceLockKeepReason::TooShort)
        );

        // 3. Digital silence (< -78 dBFS) -> fail-open.
        let too_quiet = VoiceLockAudioStats {
            rms_dbfs: -78.5,
            ..normal
        };
        assert_eq!(
            gate.evaluate(&too_quiet, Some(0.01), Some(0.01), built_in, Some(&ready)),
            VoiceLockDecision::Keep(VoiceLockKeepReason::TooQuiet)
        );

        // 4. Whisper spectral profile -> fail-open.
        let whisper = VoiceLockAudioStats {
            rms_dbfs: -38.0,
            voicing_ratio: 0.60,
            spectral_flatness: 0.31,
            voiced_seconds: 2.2,
        };
        assert_eq!(
            gate.evaluate(&whisper, Some(0.01), Some(0.01), built_in, Some(&ready)),
            VoiceLockDecision::Keep(VoiceLockKeepReason::WhisperProfile)
        );

        // 5. Microphone change -> fail-open and clean re-adaptation.
        assert_eq!(
            gate.evaluate(&normal, Some(0.01), Some(0.01), headset, Some(&ready)),
            VoiceLockDecision::Keep(VoiceLockKeepReason::MicrophoneChanged)
        );
        let readapting = gate
            .enroll(
                Some(&ready),
                &unit_vector(2, 0.0),
                &VoiceLockAudioStats {
                    rms_dbfs: -22.0,
                    voicing_ratio: 8.0,
                    spectral_flatness: 0.06,
                    voiced_seconds: 3.5,
                },
                headset,
                "2026-12-10T00:02:00Z",
            )
            .expect("starts fresh enrollment on new mic");
        assert_eq!(readapting.enrolled_device_uid.as_deref(), headset);
        assert!((readapting.enrolled_seconds - 3.5).abs() < 1e-3);
        assert_eq!(readapting.sample_count, 1);
        assert!(!readapting.is_ready());

        // 6. Unavailable similarity / embedding runtime -> fail-open.
        assert_eq!(
            gate.evaluate(&normal, None, None, built_in, Some(&ready)),
            VoiceLockDecision::Keep(VoiceLockKeepReason::SimilarityUnavailable)
        );
    }

    #[test]
    fn embedder_similarity_handles_amplitude_invariance_subwindows_and_unavailable_runtime() {
        let user_vec = unit_vector(0, 0.0);
        let stranger_vec = unit_vector(1, 0.0);

        // Unavailable embedder fails open.
        let samples = voiced_speech_signal(4.0, 0.20, 160.0);
        assert!(UnavailableEmbedder
            .similarity(&samples, &user_vec)
            .is_none());

        // Amplitude-invariant embedder: quiet (-30 dB) copy keeps high similarity.
        let amplitude_invariant = StubEmbedder(|clip: &[f32]| {
            // Compute normalized spectral signature independent of gain.
            let peak = clip.iter().map(|s| s.abs()).fold(0.0_f32, f32::max);
            if peak < 1e-6 {
                return None;
            }
            let first_nonzero = clip.iter().copied().find(|s| s.abs() > peak * 0.1)?;
            let sign = if first_nonzero >= 0.0 { 1.0 } else { -1.0 };
            let mut v = vec![0.0_f32; EMBEDDING_DIMENSION];
            v[0] = sign;
            l2_normalize(&v)
        });
        let quiet_copy: Vec<f32> = samples.iter().map(|&s| s * 0.03).collect();
        let sim = amplitude_invariant
            .similarity(&quiet_copy, &user_vec)
            .expect("quiet speech produces similarity");
        assert!(sim.whole >= 0.99);

        // Overlap clip: first half stranger, second half user -> sub-window saves the take!
        let mut overlap = vec![-0.2_f32; SAMPLE_RATE as usize * 2];
        overlap.extend(vec![0.2_f32; SAMPLE_RATE as usize * 2]);
        let overlap_embedder = StubEmbedder(move |clip: &[f32]| {
            let mean: f32 = clip.iter().sum::<f32>() / clip.len().max(1) as f32;
            if mean > 0.05 {
                Some(user_vec.clone())
            } else {
                Some(stranger_vec.clone())
            }
        });
        let overlap_sim = overlap_embedder
            .similarity(&overlap, &unit_vector(0, 0.0))
            .expect("overlap similarity");
        assert!(overlap_sim.whole < DEFAULT_THETA);
        assert!(overlap_sim.max_sub_window >= 0.99);
    }

    #[test]
    fn profile_json_matches_macos_schema() {
        let profile = VoiceLockProfile {
            embedding: unit_vector(3, 0.0),
            enrolled_seconds: 12.5,
            sample_count: 4,
            enrolled_device_uid: Some("BuiltInMicrophoneDevice".into()),
            updated_at: "2026-12-10T17:00:00Z".into(),
            prototypes: Vec::new(),
        };
        let value = serde_json::to_value(&profile).expect("serializes");
        assert_eq!(value["enrolledDeviceUID"], "BuiltInMicrophoneDevice");
        assert_eq!(value["enrolledSeconds"], 12.5);
        assert_eq!(value["sampleCount"], 4);
        assert_eq!(value["updatedAt"], "2026-12-10T17:00:00Z");
        let round_trip: VoiceLockProfile = serde_json::from_value(value).expect("deserializes");
        assert_eq!(round_trip, profile);
    }

    #[test]
    fn enroll_checked_diagnoses_quiet_noisy_short_and_other_voice() {
        let gate = VoiceLockGate::new();
        let owner = unit_vector(0, 0.0);
        let stranger = unit_vector(1, 0.0);
        let clean = VoiceLockAudioStats {
            rms_dbfs: -24.0,
            voicing_ratio: 10.0,
            spectral_flatness: 0.08,
            voiced_seconds: 4.0,
        };
        let short = VoiceLockAudioStats {
            voiced_seconds: 1.0,
            ..clean
        };
        let quiet = VoiceLockAudioStats {
            rms_dbfs: -52.0,
            ..clean
        };
        let noisy = VoiceLockAudioStats {
            spectral_flatness: 0.35,
            ..clean
        };

        assert_eq!(
            gate.diagnose_enrollment(&short),
            Some(VoiceLockEnrollmentRejection::TooShort)
        );
        assert_eq!(
            gate.diagnose_enrollment(&quiet),
            Some(VoiceLockEnrollmentRejection::TooQuiet)
        );
        assert_eq!(
            gate.diagnose_enrollment(&noisy),
            Some(VoiceLockEnrollmentRejection::TooNoisy)
        );
        assert_eq!(gate.diagnose_enrollment(&clean), None);

        let p1 = gate
            .enroll_checked(None, &owner, &clean, Some("MicA"), "t1")
            .expect("first clean sample accepted");
        assert_eq!(
            gate.enroll_checked(Some(&p1), &stranger, &clean, Some("MicA"), "t2"),
            Err(VoiceLockEnrollmentRejection::AnotherVoice)
        );
        let p2 = gate
            .enroll_checked(Some(&p1), &owner, &clean, Some("MicA"), "t3")
            .expect("second owner sample accepted");
        let p3 = gate
            .enroll_checked(Some(&p2), &owner, &clean, Some("MicA"), "t4")
            .expect("third owner sample finishes 12s");
        assert!(p3.is_ready_with(gate.required_enrolled_seconds));
    }

    /// Steps of 80 ms with this likeness, every fourth one a pause this much softer.
    fn take(likeness: &[f32], pause_db: f32) -> Vec<f32> {
        likeness
            .iter()
            .enumerate()
            .flat_map(|(t, &near)| {
                let level = if t % 4 == 3 { -pause_db / 20.0 } else { 0.0 };
                [near, near, level, 1.0]
            })
            .collect()
    }

    fn tones(hz: &[f64]) -> Vec<f32> {
        (0..32_000)
            .map(|n| {
                let t = f64::from(n) / f64::from(SAMPLE_RATE);
                hz.iter()
                    .map(|f| 0.1 * (2.0 * std::f64::consts::PI * f * t).sin())
                    .sum::<f64>() as f32
            })
            .collect()
    }

    #[test]
    fn a_stranger_alone_is_clear_sound_in_which_nothing_resembles_the_owner() {
        let wide = tones(&[500.0, 1200.0, 6000.0]);
        let stranger = take(&[0.2; 40], 30.0);
        assert!(is_stranger_alone(&stranger, &wide));

        // One short reply of the owner is enough to keep the take.
        let mut answered = [0.2; 40];
        answered[20..23].fill(0.6);
        assert!(!is_stranger_alone(&take(&answered, 30.0), &wide));
        // Also when only the short window sees it.
        let mut one_word = stranger.clone();
        (20..23).for_each(|step| one_word[4 * step] = 0.6);
        assert!(!is_stranger_alone(&one_word, &wide));
        // Just over the limit it stays.
        assert!(!is_stranger_alone(
            &take(&[STRANGER_ALONE_LIKENESS + 0.01; 40], 30.0),
            &wide
        ));
    }

    #[test]
    fn a_take_in_a_crowd_or_on_a_call_is_never_taken_for_a_stranger() {
        let wide = tones(&[500.0, 1200.0, 6000.0]);
        let crowd = take(&[0.2; 40], 15.0);
        assert!(!is_stranger_alone(&crowd, &wide));

        let call = tones(&[500.0, 1200.0]);
        assert!(!is_stranger_alone(&take(&[0.2; 40], 30.0), &call));
    }

    #[test]
    fn features_that_cannot_be_read_hold_nothing_back() {
        let wide = tones(&[500.0, 6000.0]);
        assert!(!is_stranger_alone(&[], &wide));
        assert!(!is_stranger_alone(&[0.1, 0.1, -1.0], &wide));
        assert!(!is_stranger_alone(&[0.1, f32::NAN, -1.0, 1.0], &wide));
        assert!(!is_stranger_alone(&take(&[0.2; 40], 30.0), &[]));
    }
}
