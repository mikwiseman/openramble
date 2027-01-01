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
/// anchor + up to 3 adaptive/optional regime marks).
pub const MAX_PROTOTYPES: usize = 4;
/// Likeness subtracted from both short and long similarity of a whispered mark
/// so whispering strangers stay rejected while owner whispers pass.
pub const DEFAULT_WHISPERED_HANDICAP: f32 = 0.15;
/// Target duration (~10 s) for teaching an optional second-language mark.
pub const DEFAULT_REQUIRED_ADDITIONAL_MARK_SECONDS: f64 = 10.0;
/// Measured required duration for teaching a whispered mark at setup (12 s;
/// at 5 s the Lock gains only half as much).
pub const DEFAULT_REQUIRED_WHISPERED_MARK_SECONDS: f64 = 12.0;
/// Minimum active RMS (dBFS) accepted during whisper teaching (14 dB below
/// spoken enrollment, still 16 dB above the -78 dBFS digital floor).
pub const DEFAULT_MIN_WHISPER_ENROLLMENT_RMS_DBFS: f64 = -62.0;
/// Measured same-person floor comparing a whispered chunk against the spoken
/// anchor (`Slot 0`). This is a check against a mix-up, not a lock on the
/// door: in a quiet room it refuses 1.9% of owners and lets in 4.2% of
/// others of the same sex; in a noisy room it refuses 17%, so setup asks
/// the person to whisper closer and in a quiet place.
pub const DEFAULT_MIN_WHISPER_ANCHOR_CONSISTENCY: f32 = 0.30;
/// How far under the loudness of the spoken mark the voice band of a whisper
/// lies at least. Real whispers of 20 people lie 24 to 42 dB under it (5 to 95
/// of 100 pieces), those at a MacBook 29 to 31, their speech -3 to 9.
pub const DEFAULT_WHISPER_UNDER_SPOKEN_DB: f64 = 15.0;
/// The most voice a whisper may have, against the person's own speech.
pub const DEFAULT_WHISPER_SHARE_OF_SPOKEN_VOICING: f64 = 0.3;
/// And for everybody. Whispers in the hum of a MacBook reach 45.
pub const DEFAULT_WHISPER_VOICING_WALL: f64 = 60.0;
/// With less than this nothing is whispered, or too far from the microphone.
pub const DEFAULT_MIN_WHISPER_BREATH_RISE_DB: f64 = 4.0;
/// High-pass cutoff (Hz) applied before pitch periodicity so room hum under 200 Hz
/// does not mask a whisper at a MacBook.
pub const DEFAULT_WHISPER_HIGH_PASS_HZ: f64 = 300.0;
/// From the second try on a piece with less of a pitch than this is a whisper, too.
pub const DEFAULT_MOST_PITCH_OF_A_WHISPER: f64 = 0.45;
/// From the second try on. An empty room can come near this, but what is taken for a
/// whisper still has to be the person's voice.
pub const DEFAULT_MIN_SECOND_TRY_BREATH_RISE_DB: f64 = 3.0;
pub const DEFAULT_MIN_SECOND_TRY_RMS_DBFS: f64 = -70.0;
/// The likeness to the spoken mark from the second try on. A soft whisper beside a fan
/// is less like it than one in silence, a room without anybody far less.
pub const DEFAULT_MIN_SECOND_TRY_ANCHOR_CONSISTENCY: f32 = 0.20;
/// Same-person floor comparing a second-language spoken chunk against the primary spoken anchor.
pub const DEFAULT_MIN_OTHER_LANGUAGE_ANCHOR_CONSISTENCY: f32 =
    DEFAULT_MIN_ANCHOR_MANUAL_CONSISTENCY;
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

/// How a stored Voice Lock mark was spoken.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum VoiceLockPrototypeKind {
    /// Normal voiced speech (no similarity handicap).
    Spoken,
    /// Whispered speech (`DEFAULT_WHISPERED_HANDICAP` subtracted from similarity).
    Whispered,
}

/// Acoustic regime slot inside a multi-prototype Voice Lock profile.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum VoiceLockPrototypeSlot {
    /// Slot 0: immutable clean anchor learned during onboarding.
    AnchorClean,
    /// Slot 1: quiet close-mic speech (`rms_dbfs < -30.0`).
    QuietClose,
    /// Slot 2: noisy / café room speech (`snr_db < 12.0`).
    NoisyRoom,
    /// Slot 3: normal-level alternate speaking style or second language.
    AltStyle,
    /// Whispered voice mark with a `0.15` similarity handicap.
    Whispered,
}

impl VoiceLockPrototypeSlot {
    /// Default speaking kind for this slot when omitted by an older profile file.
    pub const fn default_kind(self) -> VoiceLockPrototypeKind {
        match self {
            Self::Whispered => VoiceLockPrototypeKind::Whispered,
            Self::AnchorClean | Self::QuietClose | Self::NoisyRoom | Self::AltStyle => {
                VoiceLockPrototypeKind::Spoken
            }
        }
    }

    /// Default likeness handicap subtracted from short and long similarities.
    pub const fn default_handicap(self) -> f32 {
        match self {
            Self::Whispered => DEFAULT_WHISPERED_HANDICAP,
            Self::AnchorClean | Self::QuietClose | Self::NoisyRoom | Self::AltStyle => 0.0,
        }
    }

    /// True for slots recognized by pre-whisper readers (`v2` schema).
    pub const fn is_legacy_slot(self) -> bool {
        !matches!(self, Self::Whispered)
    }
}

/// One L2-normalized 256-dim prototype inside a `version: 2` Voice Lock profile.
#[derive(Debug, Clone, PartialEq)]
pub struct VoiceLockPrototype {
    pub slot: VoiceLockPrototypeSlot,
    pub kind: VoiceLockPrototypeKind,
    pub handicap: f32,
    pub embedding: Vec<f32>,
    pub voiced_seconds: f64,
    pub rms_dbfs: f64,
    pub snr_db: Option<f64>,
    pub immutable: bool,
    pub updated_at: String,
}

#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct VoiceLockPrototypeWire {
    slot: VoiceLockPrototypeSlot,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    kind: Option<VoiceLockPrototypeKind>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    handicap: Option<f32>,
    embedding: Vec<f32>,
    voiced_seconds: f64,
    #[serde(rename = "rmsDBFS")]
    rms_dbfs: f64,
    #[serde(rename = "snrDB", default, skip_serializing_if = "Option::is_none")]
    snr_db: Option<f64>,
    immutable: bool,
    updated_at: String,
}

impl Serialize for VoiceLockPrototype {
    fn serialize<S: serde::Serializer>(&self, serializer: S) -> Result<S::Ok, S::Error> {
        let wire = VoiceLockPrototypeWire {
            slot: self.slot,
            kind: (!self.slot.is_legacy_slot() || self.kind != self.slot.default_kind())
                .then_some(self.kind),
            handicap: (!self.slot.is_legacy_slot()
                || self.handicap != self.slot.default_handicap())
            .then_some(self.handicap),
            embedding: self.embedding.clone(),
            voiced_seconds: self.voiced_seconds,
            rms_dbfs: self.rms_dbfs,
            snr_db: self.snr_db,
            immutable: self.immutable,
            updated_at: self.updated_at.clone(),
        };
        wire.serialize(serializer)
    }
}

impl<'de> Deserialize<'de> for VoiceLockPrototype {
    fn deserialize<D: serde::Deserializer<'de>>(deserializer: D) -> Result<Self, D::Error> {
        let wire = VoiceLockPrototypeWire::deserialize(deserializer)?;
        Ok(Self {
            slot: wire.slot,
            kind: wire.kind.unwrap_or_else(|| wire.slot.default_kind()),
            handicap: wire
                .handicap
                .unwrap_or_else(|| wire.slot.default_handicap()),
            embedding: wire.embedding,
            voiced_seconds: wire.voiced_seconds,
            rms_dbfs: wire.rms_dbfs,
            snr_db: wire.snr_db,
            immutable: wire.immutable,
            updated_at: wire.updated_at,
        })
    }
}

impl VoiceLockPrototype {
    pub fn is_valid(&self) -> bool {
        self.embedding.len() == EMBEDDING_DIMENSION
            && self.embedding.iter().all(|v| v.is_finite())
            && self.voiced_seconds.is_finite()
            && self.rms_dbfs.is_finite()
            && self.handicap.is_finite()
            && self.handicap >= 0.0
    }
}

/// Locally learned on-device voiceprint for Voice Lock (`version: 2` schema,
/// backward compatible with `version: 1` JSON lacking `prototypes` and
/// forward compatible with older `version: 2` readers that only recognize
/// legacy slot names inside `prototypes`).
///
/// `embedding` holds the 256-float L2-normalized spoken anchor/centroid (for
/// `v1` fallback). `prototypes` holds up to `K = 4` regime marks with an
/// immutable Slot 0 (`anchorClean`). Non-legacy slots (such as `whispered`)
/// serialize under `extraPrototypes` so older readers ignore them instead of
/// failing to decode the profile.
#[derive(Debug, Clone, PartialEq)]
pub struct VoiceLockProfile {
    pub embedding: Vec<f32>,
    pub enrolled_seconds: f64,
    pub sample_count: usize,
    pub enrolled_device_uid: Option<String>,
    pub updated_at: String,
    pub prototypes: Vec<VoiceLockPrototype>,
    /// The person's own ordinary speech: energy of 80 to 450 Hz against 1.5 to
    /// 6 kHz, the geometric middle of the lesson. A whisper is judged against
    /// it. `None` for a voice taught before this was kept.
    pub spoken_voicing_ratio: Option<f64>,
}

fn usable_ratio(ratio: f64) -> Option<f64> {
    (ratio.is_finite() && ratio > 0.0).then_some(ratio)
}

#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct VoiceLockProfileWire {
    embedding: Vec<f32>,
    enrolled_seconds: f64,
    sample_count: usize,
    #[serde(rename = "enrolledDeviceUID")]
    enrolled_device_uid: Option<String>,
    updated_at: String,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    prototypes: Vec<VoiceLockPrototype>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    extra_prototypes: Vec<VoiceLockPrototype>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    spoken_voicing_ratio: Option<f64>,
}

impl Serialize for VoiceLockProfile {
    fn serialize<S: serde::Serializer>(&self, serializer: S) -> Result<S::Ok, S::Error> {
        let legacy: Vec<VoiceLockPrototype> = self
            .prototypes
            .iter()
            .filter(|p| p.slot.is_legacy_slot())
            .cloned()
            .collect();
        let extra: Vec<VoiceLockPrototype> = self
            .prototypes
            .iter()
            .filter(|p| !p.slot.is_legacy_slot())
            .cloned()
            .collect();
        let wire = VoiceLockProfileWire {
            embedding: self.embedding.clone(),
            enrolled_seconds: self.enrolled_seconds,
            sample_count: self.sample_count,
            enrolled_device_uid: self.enrolled_device_uid.clone(),
            updated_at: self.updated_at.clone(),
            prototypes: legacy,
            extra_prototypes: extra,
            spoken_voicing_ratio: self.spoken_voicing_ratio,
        };
        wire.serialize(serializer)
    }
}

impl<'de> Deserialize<'de> for VoiceLockProfile {
    fn deserialize<D: serde::Deserializer<'de>>(deserializer: D) -> Result<Self, D::Error> {
        let wire = VoiceLockProfileWire::deserialize(deserializer)?;
        let prototypes = Self::merge_prototypes(wire.prototypes, wire.extra_prototypes);
        Ok(Self {
            embedding: wire.embedding,
            enrolled_seconds: wire.enrolled_seconds,
            sample_count: wire.sample_count,
            enrolled_device_uid: wire.enrolled_device_uid,
            updated_at: wire.updated_at,
            prototypes,
            spoken_voicing_ratio: wire.spoken_voicing_ratio.and_then(usable_ratio),
        })
    }
}

impl VoiceLockProfile {
    fn merge_prototypes(
        legacy: Vec<VoiceLockPrototype>,
        extra: Vec<VoiceLockPrototype>,
    ) -> Vec<VoiceLockPrototype> {
        if extra.is_empty() {
            return legacy;
        }
        let mut merged: Vec<VoiceLockPrototype> = Vec::with_capacity(legacy.len() + extra.len());
        for proto in legacy.into_iter().chain(extra) {
            if let Some(existing) = merged.iter_mut().find(|p| p.slot == proto.slot) {
                if !existing.immutable {
                    *existing = proto;
                }
            } else {
                merged.push(proto);
            }
        }
        merged
    }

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
                kind: VoiceLockPrototypeKind::Spoken,
                handicap: 0.0,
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

    /// Returns per-mark likeness handicaps aligned with [`Self::prototype_embeddings`].
    pub fn prototype_handicaps(&self) -> Vec<f32> {
        self.effective_prototypes()
            .into_iter()
            .map(|p| p.handicap)
            .collect()
    }

    /// True when the profile holds a whispered voice mark.
    pub fn has_whispered_mark(&self) -> bool {
        self.effective_prototypes().iter().any(|p| {
            p.slot == VoiceLockPrototypeSlot::Whispered
                || p.kind == VoiceLockPrototypeKind::Whispered
        })
    }

    /// True when the profile holds a second-language / alternate spoken mark.
    pub fn has_other_language_mark(&self) -> bool {
        self.effective_prototypes()
            .iter()
            .any(|p| p.slot == VoiceLockPrototypeSlot::AltStyle)
    }

    /// Returns the active mark in `slot`, if present.
    pub fn mark(&self, slot: VoiceLockPrototypeSlot) -> Option<VoiceLockPrototype> {
        self.effective_prototypes()
            .into_iter()
            .find(|p| p.slot == slot)
    }

    /// Returns a copy with `mark` installed or updated in its slot while
    /// keeping Slot 0 (`anchorClean`) strictly immutable and legacy slots
    /// ordered before non-legacy slots for exact JSON round-trips.
    pub fn with_mark(&self, mark: VoiceLockPrototype, updated_at: impl Into<String>) -> Self {
        if mark.slot == VoiceLockPrototypeSlot::AnchorClean || !mark.is_valid() {
            return self.clone();
        }
        let Some(anchor_raw) = self.anchor_embedding() else {
            return self.clone();
        };
        let Some(norm_anchor) = l2_normalize(anchor_raw) else {
            return self.clone();
        };
        let mut list = self.effective_prototypes();
        if let Some(pos) = list
            .iter()
            .position(|p| p.slot == VoiceLockPrototypeSlot::AnchorClean)
        {
            if pos != 0 {
                let anchor = list.remove(pos);
                list.insert(0, anchor);
            }
            list[0].immutable = true;
            list[0].embedding = norm_anchor.clone();
        } else {
            list.insert(
                0,
                VoiceLockPrototype {
                    slot: VoiceLockPrototypeSlot::AnchorClean,
                    kind: VoiceLockPrototypeKind::Spoken,
                    handicap: 0.0,
                    embedding: norm_anchor.clone(),
                    voiced_seconds: self.enrolled_seconds,
                    rms_dbfs: -24.0,
                    snr_db: None,
                    immutable: true,
                    updated_at: self.updated_at.clone(),
                },
            );
        }

        if let Some(idx) = list
            .iter()
            .position(|p| p.slot == mark.slot && !p.immutable)
        {
            list[idx] = mark;
        } else {
            while list.len() >= MAX_PROTOTYPES {
                let evict = list
                    .iter()
                    .rposition(|p| {
                        !p.immutable
                            && matches!(
                                p.slot,
                                VoiceLockPrototypeSlot::NoisyRoom
                                    | VoiceLockPrototypeSlot::QuietClose
                            )
                    })
                    .or_else(|| list.iter().rposition(|p| !p.immutable));
                if let Some(idx) = evict {
                    list.remove(idx);
                } else {
                    break;
                }
            }
            list.push(mark);
        }

        let mut ordered: Vec<VoiceLockPrototype> = list
            .iter()
            .filter(|p| p.slot.is_legacy_slot())
            .cloned()
            .collect();
        ordered.extend(list.into_iter().filter(|p| !p.slot.is_legacy_slot()));

        Self {
            embedding: norm_anchor,
            enrolled_seconds: self.enrolled_seconds,
            sample_count: self.sample_count,
            enrolled_device_uid: self.enrolled_device_uid.clone(),
            updated_at: updated_at.into(),
            prototypes: ordered,
            spoken_voicing_ratio: self.spoken_voicing_ratio,
        }
    }

    /// Returns a copy with any non-immutable mark in `slot` removed.
    /// The immutable `anchorClean` mark cannot be removed here; delete the
    /// whole profile to forget the voice.
    pub fn removing_mark(
        &self,
        slot: VoiceLockPrototypeSlot,
        updated_at: impl Into<String>,
    ) -> Self {
        if slot == VoiceLockPrototypeSlot::AnchorClean {
            return self.clone();
        }
        let current = self.effective_prototypes();
        let remaining: Vec<VoiceLockPrototype> = current
            .iter()
            .filter(|p| p.immutable || p.slot != slot)
            .cloned()
            .collect();
        if remaining.len() == current.len() {
            return self.clone();
        }
        let anchor = remaining
            .iter()
            .find(|p| p.slot == VoiceLockPrototypeSlot::AnchorClean)
            .map(|p| p.embedding.clone())
            .unwrap_or_else(|| self.embedding.clone());
        Self {
            embedding: anchor,
            enrolled_seconds: self.enrolled_seconds,
            sample_count: self.sample_count,
            enrolled_device_uid: self.enrolled_device_uid.clone(),
            updated_at: updated_at.into(),
            prototypes: remaining,
            spoken_voicing_ratio: self.spoken_voicing_ratio,
        }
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
    ///
    /// It never counts for more than twice the voice in it. Whoever pauses for
    /// long would otherwise be done with 3 seconds of voice, and with a voice
    /// known from so little, sentences of a long dictation go missing.
    pub fn read_aloud(self, seconds: f64) -> Self {
        let most = 2.0 * self.voiced_seconds;
        Self {
            voiced_seconds: self.voiced_seconds.max(seconds.min(most)),
            ..self
        }
    }
}

/// What tells a whisper from a voice in one piece of a lesson.
///
/// A whisper has no vocal folds in it, so the band where they are (80 to
/// 450 Hz) falls far below the person's own speech, and what is left is breath
/// (1.5 to 6 kHz). A MacBook hums in the first band, louder than a whisper is
/// there. So a band counts only in the steps where it rises over its own
/// quietest tenth.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct VoiceLockWhisperSigns {
    /// Loudness of 80 to 450 Hz over the active steps, with the room in it.
    pub voice_band_dbfs: f64,
    /// Energy of 80 to 450 Hz against 1.5 to 6 kHz, each without the room.
    pub voicing_ratio: f64,
    /// How far 1.5 to 6 kHz rises over its quietest tenth. In a silent room
    /// with nobody whispering it stays at about 3 dB.
    pub breath_rise_db: f64,
    /// How much of a pitch the piece has, 0 to 1, as `WhenToLook` measures it on the
    /// Mac. A whisper has none. Nothing where nobody measured it.
    pub pitch: Option<f64>,
}

impl From<&VoiceLockAudioStats> for VoiceLockWhisperSigns {
    /// Where only the plain statistics are known: all the sound could be voice,
    /// and the breath is taken for granted.
    fn from(stats: &VoiceLockAudioStats) -> Self {
        Self {
            voice_band_dbfs: stats.rms_dbfs,
            voicing_ratio: stats.voicing_ratio,
            breath_rise_db: f64::INFINITY,
            pitch: None,
        }
    }
}

/// The geometric middle of the lesson so far and one more piece. A lesson that
/// began before the ratio was kept stays without one.
fn blended_ratio(known: Option<f64>, weight: f64, stats: &VoiceLockAudioStats) -> Option<f64> {
    let known = known?;
    let Some(ratio) = usable_ratio(stats.voicing_ratio) else {
        return Some(known);
    };
    let before = weight.max(0.1);
    let new = stats.voiced_seconds.max(0.1);
    Some(((known.ln() * before + ratio.ln() * new) / (before + new)).exp())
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

    /// Runs a single-pass variable-length dense scan against multiple `K`
    /// normalized 256-dim prototypes with per-mark handicaps (`max_k clamp(cos - h_k, -1, 1)`).
    fn scan_marks(
        &self,
        samples: &[f32],
        prototypes: &[Vec<f32>],
        handicaps: &[f32],
    ) -> Option<VoiceSpeakerScan> {
        if prototypes.len() == 1 && handicaps.first().copied().unwrap_or(0.0) == 0.0 {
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

    /// Like [`Self::build_fddt`] for a recognition that may be cancelled.
    fn build_fddt_watching(
        &self,
        samples: &[f32],
        voiceprint: &[f32],
        _stop: Option<&std::sync::atomic::AtomicBool>,
    ) -> Option<(Vec<f32>, usize)> {
        self.build_fddt(samples, voiceprint)
    }

    /// Runs a single-pass 80 ms `[T][4]` FDDT extraction against `1..=K`
    /// normalized 256-dim prototypes. Defaults to delegating single-prototype
    /// inputs to [`Self::build_fddt`].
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

    /// Runs a single-pass 80 ms `[T][4]` FDDT extraction against `1..=K`
    /// marks with per-mark handicaps, returning `(features, steps, best_mark)`.
    fn build_fddt_marks(
        &self,
        samples: &[f32],
        prototypes: &[Vec<f32>],
        handicaps: &[f32],
        stop: Option<&std::sync::atomic::AtomicBool>,
    ) -> Option<(Vec<f32>, usize, usize)> {
        if prototypes.len() == 1 && handicaps.first().copied().unwrap_or(0.0) == 0.0 {
            let (features, steps) = self.build_fddt_watching(samples, &prototypes[0], stop)?;
            return Some((features, steps, 0));
        }
        None
    }

    /// Computes whole-clip and max active 2.0 s sub-window handicapped
    /// similarity across all active marks of `profile`.
    fn similarity_for_profile(
        &self,
        samples: &[f32],
        profile: &VoiceLockProfile,
    ) -> Option<VoiceSimilarity> {
        let protos = profile.effective_prototypes();
        if protos.is_empty() {
            return None;
        }
        if protos.len() == 1 && protos[0].handicap == 0.0 {
            return self.similarity(samples, &protos[0].embedding);
        }
        if !self.is_available() || samples.len() < MINIMUM_VOICE_EMBEDDING_SAMPLES {
            return None;
        }
        let whole_emb = self.embed(samples).and_then(|v| l2_normalize(&v))?;
        let (whole_sim, _) = VoiceLockGate::best_similarity(&whole_emb, &protos)?;
        let mut max_sub = whole_sim;
        for range in active_sub_window_ranges(samples, SAMPLE_RATE as usize) {
            if let Some(sub_emb) = self.embed(&samples[range]).and_then(|v| l2_normalize(&v)) {
                if let Some((sim, _)) = VoiceLockGate::best_similarity(&sub_emb, &protos) {
                    max_sub = max_sub.max(sim);
                }
            }
        }
        Some(VoiceSimilarity {
            whole: whole_sim,
            max_sub_window: max_sub,
        })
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
    NotAWhisper,
}

/// Optional extra speaking mode taught on top of the primary spoken anchor.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum VoiceLockExtraMark {
    /// Whispered speech (`slot: Whispered`, `kind: Whispered`, handicap `0.15`).
    Whispered,
    /// A second spoken language (`slot: AltStyle`, `kind: Spoken`, handicap `0.0`).
    OtherLanguage,
}

impl VoiceLockExtraMark {
    pub const fn slot(self) -> VoiceLockPrototypeSlot {
        match self {
            Self::Whispered => VoiceLockPrototypeSlot::Whispered,
            Self::OtherLanguage => VoiceLockPrototypeSlot::AltStyle,
        }
    }

    pub const fn kind(self) -> VoiceLockPrototypeKind {
        match self {
            Self::Whispered => VoiceLockPrototypeKind::Whispered,
            Self::OtherLanguage => VoiceLockPrototypeKind::Spoken,
        }
    }

    pub const fn handicap(self) -> f32 {
        match self {
            Self::Whispered => DEFAULT_WHISPERED_HANDICAP,
            Self::OtherLanguage => 0.0,
        }
    }

    /// Required duration for active setup (12 s for whisper, 10 s for other language).
    pub const fn required_seconds(self) -> f64 {
        match self {
            Self::Whispered => DEFAULT_REQUIRED_WHISPERED_MARK_SECONDS,
            Self::OtherLanguage => DEFAULT_REQUIRED_ADDITIONAL_MARK_SECONDS,
        }
    }
}

/// In-progress accumulation of an optional extra mark (whispered or second
/// language) before it reaches `required_seconds` and is committed onto a
/// ready [`VoiceLockProfile`].
#[derive(Debug, Clone, PartialEq)]
pub struct VoiceLockPendingMark {
    pub mode: VoiceLockExtraMark,
    pub embedding: Vec<f32>,
    pub enrolled_seconds: f64,
    pub weighted_rms_dbfs: f64,
    pub sample_count: usize,
}

impl VoiceLockPendingMark {
    pub fn average_rms_dbfs(&self) -> f64 {
        if self.enrolled_seconds > 0.0 {
            self.weighted_rms_dbfs / self.enrolled_seconds
        } else {
            -36.0
        }
    }

    pub fn is_ready_with(&self, required_seconds: f64) -> bool {
        self.enrolled_seconds.is_finite()
            && self.enrolled_seconds >= required_seconds
            && self.embedding.len() == EMBEDDING_DIMENSION
            && self.embedding.iter().all(|v| v.is_finite())
    }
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

    /// True when active-frame audio statistics match whispered speech.
    pub fn is_whisper_audio(&self, stats: &VoiceLockAudioStats) -> bool {
        stats.voicing_ratio.is_finite()
            && stats.spectral_flatness.is_finite()
            && stats.voicing_ratio < self.whisper_voicing_ceiling
            && stats.spectral_flatness > self.whisper_flatness_floor
    }

    /// True when raw PCM `samples` sound whispered even inside a room hum under 200 Hz:
    /// the 1.5–6 kHz breath band rises at least `DEFAULT_MIN_WHISPER_BREATH_RISE_DB` (4 dB)
    /// over its quietest tenth (`whisper_signs`), and after a 4th-order Butterworth high-pass
    /// at `DEFAULT_WHISPER_HIGH_PASS_HZ` (300 Hz) pitch periodicity (`WhenToLook`) stays below
    /// `DEFAULT_MOST_PITCH_OF_A_WHISPER` (0.45).
    /// Mirrors `VoiceLockGate.isWhisperAudio(samples:sampleRate:)` in `DictationCore`.
    pub fn is_whisper_samples(samples: &[f32], sample_rate: u32) -> bool {
        if sample_rate < 8_000 || samples.is_empty() || !samples.iter().all(|v| v.is_finite()) {
            return false;
        }
        let signs = Self::whisper_signs(samples, sample_rate);
        if !signs.breath_rise_db.is_finite()
            || signs.breath_rise_db < DEFAULT_MIN_WHISPER_BREATH_RISE_DB
        {
            return false;
        }
        when_to_look_voicing(samples, sample_rate, Some(DEFAULT_WHISPER_HIGH_PASS_HZ))
            .is_some_and(|pitch| pitch.is_finite() && pitch < DEFAULT_MOST_PITCH_OF_A_WHISPER)
    }

    /// Subtracts `handicap` from a raw cosine similarity and clamps to `[-1, 1]`.
    /// A zero handicap returns `raw_similarity` bit-identically.
    pub fn handicapped_similarity(raw_similarity: f32, handicap: f32) -> f32 {
        if handicap == 0.0 {
            return raw_similarity;
        }
        (raw_similarity - handicap).clamp(-1.0, 1.0)
    }

    /// Best handicapped similarity and winning mark index across `prototypes`.
    /// Lower index breaks ties so Slot 0 (`anchorClean`) wins on equality.
    pub fn best_similarity(
        embedding: &[f32],
        prototypes: &[VoiceLockPrototype],
    ) -> Option<(f32, usize)> {
        if embedding.len() != EMBEDDING_DIMENSION || prototypes.is_empty() {
            return None;
        }
        let norm_emb = l2_normalize(embedding)?;
        let mut best_sim = f32::NEG_INFINITY;
        let mut best_idx: Option<usize> = None;
        for (idx, proto) in prototypes.iter().enumerate() {
            if !proto.is_valid() {
                continue;
            }
            let Some(norm_proto) = l2_normalize(&proto.embedding) else {
                continue;
            };
            let raw = cosine_similarity(&norm_emb, &norm_proto);
            let score = Self::handicapped_similarity(raw, proto.handicap);
            if best_idx.is_none() || score > best_sim {
                best_sim = score;
                best_idx = Some(idx);
            }
        }
        best_idx
            .filter(|_| best_sim.is_finite())
            .map(|i| (best_sim, i))
    }

    /// Per 80 ms step, picks the mark whose sum `sim_short + sim_long` (after
    /// subtracting its handicap from both) is largest, and returns BOTH numbers
    /// from that winning mark. Mirrors `ore_speaker_build_fddt_marks` bit-for-bit.
    pub fn select_step_marks(
        short_similarities: &[f32],
        long_similarities: &[f32],
        handicaps: &[f32],
    ) -> Option<(f32, f32, usize)> {
        let count = short_similarities.len();
        if count == 0 || long_similarities.len() != count || handicaps.len() != count {
            return None;
        }
        let mut best_short = 0.0_f32;
        let mut best_long = 0.0_f32;
        let mut best_sum = f32::NEG_INFINITY;
        let mut best_idx = 0_usize;
        for k in 0..count {
            let h = handicaps[k];
            if !short_similarities[k].is_finite()
                || !long_similarities[k].is_finite()
                || !h.is_finite()
                || h < 0.0
            {
                return None;
            }
            let s = Self::handicapped_similarity(short_similarities[k], h);
            let l = Self::handicapped_similarity(long_similarities[k], h);
            let sum = s + l;
            if k == 0 || sum > best_sum {
                best_sum = sum;
                best_short = s;
                best_long = l;
                best_idx = k;
            }
        }
        Some((best_short, best_long, best_idx))
    }

    /// Selects the mark nearest (after handicap) to the loud-half embedding
    /// for the whole-take voice print.
    pub fn select_whole_take_mark(
        loud_half_embedding: &[f32],
        prototypes: &[VoiceLockPrototype],
    ) -> Option<usize> {
        Self::best_similarity(loud_half_embedding, prototypes).map(|(_, idx)| idx)
    }

    /// Whether a piece of a lesson is whispered, judged against the same
    /// person's ordinary speech at the same microphone.
    ///
    /// Counted on pieces of 3.5 s: 176 of 180 real whispers of 20 people pass
    /// and all 7 at a MacBook; of their ordinary speech 0 of 148, made 12 dB
    /// softer 2 of 95, silent lips 0 of 5.
    pub fn is_whispered(&self, signs: &VoiceLockWhisperSigns, spoken: &VoiceLockProfile) -> bool {
        if !signs.voice_band_dbfs.is_finite() || !signs.voicing_ratio.is_finite() {
            return false;
        }
        let marks = spoken.effective_prototypes();
        let Some(anchor) = marks
            .iter()
            .find(|p| p.slot == VoiceLockPrototypeSlot::AnchorClean)
            .or_else(|| marks.first())
        else {
            return false;
        };
        let under = anchor.rms_dbfs - signs.voice_band_dbfs;
        if under.is_nan() || under < DEFAULT_WHISPER_UNDER_SPOKEN_DB {
            return false;
        }
        let own = spoken.spoken_voicing_ratio.map_or(f64::INFINITY, |r| {
            r * DEFAULT_WHISPER_SHARE_OF_SPOKEN_VOICING
        });
        signs.voicing_ratio < own.min(DEFAULT_WHISPER_VOICING_WALL)
    }

    /// Whether a piece has no pitch and isn't louder than the person's taught voice. The room's
    /// hum, a fan and music count as voice in the two signs of `is_whispered`, and how much voice
    /// the person has changes from day to day, as does a microphone that is turned down. Speech
    /// keeps its pitch through all of that. Being softer alone would let ordinary speech in.
    fn has_no_pitch(&self, signs: &VoiceLockWhisperSigns, spoken: &VoiceLockProfile) -> bool {
        let Some(pitch) = signs.pitch.filter(|p| p.is_finite()) else {
            return false;
        };
        let marks = spoken.effective_prototypes();
        let Some(anchor) = marks
            .iter()
            .find(|p| p.slot == VoiceLockPrototypeSlot::AnchorClean)
            .or_else(|| marks.first())
        else {
            return false;
        };
        signs.voice_band_dbfs.is_finite()
            && pitch < DEFAULT_MOST_PITCH_OF_A_WHISPER
            && signs.voice_band_dbfs <= anchor.rms_dbfs
    }

    /// Diagnoses why a sample cannot be added to an optional extra mark
    /// (`Whispered` or `OtherLanguage`), or returns `None` when acceptable.
    /// `signs` are needed for a whisper only: without them nothing is one.
    /// `again`: a whisper of this lesson was refused before. The person has been told how
    /// to whisper by then, so what comes is the best there is, and only a voice with a pitch,
    /// an empty room or somebody else still counts for nothing.
    pub fn diagnose_extra_mark(
        &self,
        mode: VoiceLockExtraMark,
        stats: &VoiceLockAudioStats,
        signs: Option<&VoiceLockWhisperSigns>,
        anchor_profile: &VoiceLockProfile,
        again: bool,
    ) -> Option<VoiceLockEnrollmentRejection> {
        match mode {
            VoiceLockExtraMark::OtherLanguage => self.diagnose_enrollment(stats),
            VoiceLockExtraMark::Whispered => {
                if !stats.voiced_seconds.is_finite()
                    || stats.voiced_seconds < self.min_enrollment_voiced_seconds
                {
                    return Some(VoiceLockEnrollmentRejection::TooShort);
                }
                let (quietest, rise) = if again {
                    (
                        DEFAULT_MIN_SECOND_TRY_RMS_DBFS,
                        DEFAULT_MIN_SECOND_TRY_BREATH_RISE_DB,
                    )
                } else {
                    (
                        DEFAULT_MIN_WHISPER_ENROLLMENT_RMS_DBFS,
                        DEFAULT_MIN_WHISPER_BREATH_RISE_DB,
                    )
                };
                if !stats.rms_dbfs.is_finite() || stats.rms_dbfs < quietest {
                    return Some(VoiceLockEnrollmentRejection::TooQuiet);
                }
                let Some(signs) = signs else {
                    return Some(VoiceLockEnrollmentRejection::NotAWhisper);
                };
                if signs.breath_rise_db.is_nan() || signs.breath_rise_db < rise {
                    return Some(VoiceLockEnrollmentRejection::TooQuiet);
                }
                let counts = self.is_whispered(signs, anchor_profile)
                    || (again && self.has_no_pitch(signs, anchor_profile));
                (!counts).then_some(VoiceLockEnrollmentRejection::NotAWhisper)
            }
        }
    }

    /// Accumulates one chunk toward an optional extra mark (`Whispered` or
    /// `OtherLanguage`) on top of an already-ready spoken `anchor_profile`.
    /// `again`: a whisper of this lesson was refused before.
    #[allow(clippy::too_many_arguments)]
    pub fn enroll_extra_mark_checked(
        &self,
        mode: VoiceLockExtraMark,
        anchor_profile: &VoiceLockProfile,
        pending: Option<&VoiceLockPendingMark>,
        embedding: &[f32],
        stats: &VoiceLockAudioStats,
        signs: Option<&VoiceLockWhisperSigns>,
        again: bool,
        required_seconds: f64,
        updated_at: impl Into<String>,
    ) -> Result<(VoiceLockPendingMark, Option<VoiceLockProfile>), VoiceLockEnrollmentRejection>
    {
        if !anchor_profile.is_ready_with(self.required_enrolled_seconds) {
            return Err(VoiceLockEnrollmentRejection::TooShort);
        }
        let Some(anchor_raw) = anchor_profile.anchor_embedding() else {
            return Err(VoiceLockEnrollmentRejection::TooShort);
        };
        let Some(norm_anchor) = l2_normalize(anchor_raw) else {
            return Err(VoiceLockEnrollmentRejection::TooShort);
        };
        if let Some(reason) = self.diagnose_extra_mark(mode, stats, signs, anchor_profile, again) {
            return Err(reason);
        }
        if embedding.len() != EMBEDDING_DIMENSION {
            return Err(VoiceLockEnrollmentRejection::TooShort);
        }
        let Some(normalized) = l2_normalize(embedding) else {
            return Err(VoiceLockEnrollmentRejection::TooQuiet);
        };

        let anchor_floor = match mode {
            VoiceLockExtraMark::Whispered if again => DEFAULT_MIN_SECOND_TRY_ANCHOR_CONSISTENCY,
            VoiceLockExtraMark::Whispered => DEFAULT_MIN_WHISPER_ANCHOR_CONSISTENCY,
            VoiceLockExtraMark::OtherLanguage => DEFAULT_MIN_OTHER_LANGUAGE_ANCHOR_CONSISTENCY,
        };
        let anchor_sim = cosine_similarity(&norm_anchor, &normalized);
        if !anchor_sim.is_finite() || anchor_sim < anchor_floor {
            return Err(VoiceLockEnrollmentRejection::AnotherVoice);
        }

        let updated_pending = if let Some(existing) = pending.filter(|p| {
            p.mode == mode
                && p.embedding.len() == EMBEDDING_DIMENSION
                && p.embedding.iter().all(|v| v.is_finite())
        }) {
            let self_sim = cosine_similarity(&existing.embedding, &normalized);
            if !self_sim.is_finite() || self_sim < self.min_enrollment_consistency {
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
            let blended_anchor_sim = cosine_similarity(&norm_anchor, &updated_embedding);
            if !blended_anchor_sim.is_finite() || blended_anchor_sim < anchor_floor {
                return Err(VoiceLockEnrollmentRejection::AnotherVoice);
            }
            VoiceLockPendingMark {
                mode,
                embedding: updated_embedding,
                enrolled_seconds: existing.enrolled_seconds + stats.voiced_seconds,
                weighted_rms_dbfs: existing.weighted_rms_dbfs
                    + stats.rms_dbfs * stats.voiced_seconds,
                sample_count: existing.sample_count + 1,
            }
        } else {
            VoiceLockPendingMark {
                mode,
                embedding: normalized,
                enrolled_seconds: stats.voiced_seconds,
                weighted_rms_dbfs: stats.rms_dbfs * stats.voiced_seconds,
                sample_count: 1,
            }
        };

        if !updated_pending.is_ready_with(required_seconds) {
            return Ok((updated_pending, None));
        }

        let updated_at = updated_at.into();
        let mark = VoiceLockPrototype {
            slot: mode.slot(),
            kind: mode.kind(),
            handicap: mode.handicap(),
            embedding: updated_pending.embedding.clone(),
            voiced_seconds: updated_pending.enrolled_seconds,
            rms_dbfs: updated_pending.average_rms_dbfs(),
            snr_db: None,
            immutable: false,
            updated_at: updated_at.clone(),
        };
        let completed = anchor_profile.with_mark(mark, updated_at);
        Ok((updated_pending, Some(completed)))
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
        if !stats.spectral_flatness.is_finite()
            || stats.spectral_flatness > self.max_enrollment_spectral_flatness
            || self.is_whisper_audio(stats)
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

    /// Like [`Self::diagnose_enrollment`], also rejecting whispers masked by low-frequency
    /// room hum using [`Self::is_whisper_samples`].
    pub fn diagnose_enrollment_samples(
        &self,
        stats: &VoiceLockAudioStats,
        samples: &[f32],
        sample_rate: u32,
    ) -> Option<VoiceLockEnrollmentRejection> {
        if let Some(reason) = self.diagnose_enrollment(stats) {
            return Some(reason);
        }
        if Self::is_whisper_samples(samples, sample_rate) {
            return Some(VoiceLockEnrollmentRejection::TooNoisy);
        }
        None
    }

    /// Sample-aware variant of [`Self::is_clean_enrollment_candidate`].
    pub fn is_clean_enrollment_candidate_samples(
        &self,
        stats: &VoiceLockAudioStats,
        samples: &[f32],
        sample_rate: u32,
    ) -> bool {
        self.diagnose_enrollment_samples(stats, samples, sample_rate)
            .is_none()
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
                        kind: VoiceLockPrototypeKind::Spoken,
                        handicap: 0.0,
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
                    spoken_voicing_ratio: blended_ratio(
                        existing.spoken_voicing_ratio,
                        existing.enrolled_seconds,
                        stats,
                    ),
                });
            }
        }

        let prototypes = if stats.voiced_seconds >= self.required_enrolled_seconds {
            vec![VoiceLockPrototype {
                slot: VoiceLockPrototypeSlot::AnchorClean,
                kind: VoiceLockPrototypeKind::Spoken,
                handicap: 0.0,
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
            spoken_voicing_ratio: usable_ratio(stats.voicing_ratio),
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
                    kind: VoiceLockPrototypeKind::Spoken,
                    handicap: 0.0,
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
            kind: target_slot.default_kind(),
            handicap: target_slot.default_handicap(),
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
            spoken_voicing_ratio: profile.spoken_voicing_ratio,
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
        // Intentionally uses legacy stats-only `is_whisper_audio` rather than
        // sample-based whisper detection: app callers treat `PassThrough(WhisperProfile)`
        // as unverified suppression without running speaker comparison (and turn off
        // crowd-pause review), so widening it would regress owners' whispers.
        if !profile.has_whispered_mark() && self.is_whisper_audio(stats) {
            return Some(VoiceLockKeepReason::WhisperProfile);
        }
        None
    }

    /// Check the unraised sound against the profile selected for this recording.
    pub fn should_hold_stranger(
        &self,
        fddt: &[f32],
        samples: &[f32],
        profile: &VoiceLockProfile,
    ) -> bool {
        if !is_stranger_alone(fddt, samples) {
            return false;
        }
        let stats = Self::analyze_audio(samples, SAMPLE_RATE);
        // The ordinary precheck allows a whisper once a whispered mark is taught.
        // The hum of a room hides one from the statistics, so ask the sound too.
        !self.is_whisper_audio(&stats)
            && !Self::is_whisper_samples(samples, SAMPLE_RATE)
            && self
                .precheck_fail_open(
                    &stats,
                    profile.enrolled_device_uid.as_deref(),
                    Some(profile),
                )
                .is_none()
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

    /// The signs of a whisper in one piece of a lesson, of at most 8 s: a longer
    /// one is looked at in 800 steps spread over it. The steps are those of
    /// `analyze_audio`: 25 ms, one every 10 ms.
    /// Mirrors `VoiceLockGate.whisperSigns` in `DictationCore`.
    pub fn whisper_signs(samples: &[f32], sample_rate: u32) -> VoiceLockWhisperSigns {
        const MOST: usize = 800;
        let none = VoiceLockWhisperSigns {
            voice_band_dbfs: -90.0,
            voicing_ratio: 0.0,
            breath_rise_db: 0.0,
            pitch: None,
        };
        let sr = f64::from(sample_rate);
        let frame_length = (0.025 * sr) as usize;
        let hop_length = ((0.010 * sr) as usize).max(1);
        if frame_length <= 1 || samples.len() < frame_length {
            return none;
        }
        let frame_count = 1 + (samples.len() - frame_length) / hop_length;
        let loudness: Vec<f64> = (0..frame_count)
            .map(|f| {
                let frame = &samples[f * hop_length..f * hop_length + frame_length];
                let sum: f64 = frame.iter().map(|&s| f64::from(s) * f64::from(s)).sum();
                (sum / frame_length as f64 + 1e-12).sqrt()
            })
            .collect();
        let active_threshold = (percentile95(&loudness) * 0.20).max(1e-4);

        let steps: Vec<usize> = if frame_count <= MOST {
            (0..frame_count).collect()
        } else {
            (0..MOST)
                .map(|i| (i as f64 * (frame_count - 1) as f64 / (MOST - 1) as f64).round() as usize)
                .collect()
        };

        let mut fft_size = 512_usize;
        while fft_size < frame_length {
            fft_size <<= 1;
        }
        let window: Vec<f64> = (0..frame_length)
            .map(|n| {
                0.5 - 0.5
                    * (2.0 * std::f64::consts::PI * n as f64 / (frame_length - 1) as f64).cos()
            })
            .collect();
        let bin_hz = sr / fft_size as f64;
        let bins = |low: f64, high: f64| -> Vec<usize> {
            (0..=fft_size / 2)
                .filter(|&k| (low..=high).contains(&(k as f64 * bin_hz)))
                .collect()
        };
        let voice_bins = bins(80.0, 450.0);
        let breath_bins = bins(1500.0, 6000.0);
        if voice_bins.is_empty() || breath_bins.is_empty() {
            return none;
        }

        let plan = Radix2Fft::new(fft_size);
        let mut re = vec![0.0_f64; fft_size];
        let mut im = vec![0.0_f64; fft_size];
        let mut voice = Vec::with_capacity(steps.len());
        let mut breath = Vec::with_capacity(steps.len());
        for &step in &steps {
            for n in 0..fft_size {
                re[n] = if n < frame_length {
                    f64::from(samples[step * hop_length + n]) * window[n]
                } else {
                    0.0
                };
                im[n] = 0.0;
            }
            plan.forward(&mut re, &mut im);
            let mean = |bins: &[usize]| -> f64 {
                bins.iter()
                    .fold(0.0, |sum, &k| sum + re[k] * re[k] + im[k] * im[k] + 1e-12)
                    / bins.len() as f64
            };
            voice.push(mean(&voice_bins));
            breath.push(mean(&breath_bins));
        }

        let quiet_voice = percentile_at(&voice, 0.10);
        let quiet_breath = percentile_at(&breath, 0.10);
        let mut active: Vec<usize> = (0..steps.len())
            .filter(|&i| loudness[steps[i]] >= active_threshold)
            .collect();
        if active.len() < 3 {
            active = (0..steps.len()).collect();
        }
        let count = active.len() as f64;
        let voice_mean = active.iter().map(|&i| voice[i]).sum::<f64>() / count;
        // The hum of a room changes by 3 dB from step to step, so a voice has to
        // stand 6 dB over it; breath is steadier in its wider band.
        let above = |band: &[f64], floor: f64| -> f64 {
            active
                .iter()
                .map(|&i| band[i])
                .filter(|&e| e > floor)
                .sum::<f64>()
                / count
        };
        let voice_above = above(&voice, 4.0 * quiet_voice);
        let breath_above = above(&breath, 2.0 * quiet_breath);
        // Both halves of the spectrum, over the energy of the window.
        let scale = 2.0 / (fft_size as f64 * window.iter().map(|w| w * w).sum::<f64>());
        VoiceLockWhisperSigns {
            voice_band_dbfs: 10.0 * (voice_mean * voice_bins.len() as f64 * scale + 1e-12).log10(),
            voicing_ratio: voice_above / breath_above.max(1e-12),
            breath_rise_db: 10.0 * (percentile_at(&breath, 0.90) / quiet_breath).log10(),
            pitch: None,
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
    percentile_at(&levels, 0.95) - percentile_at(&levels, 0.10) >= STRANGER_ALONE_CLEAR_DB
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
    let middle = percentile_at(&energies, 0.5);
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
    percentile_at(values, 0.95)
}

struct WhenToLookBiquad {
    b0: f64,
    b1: f64,
    b2: f64,
    a1: f64,
    a2: f64,
}

impl WhenToLookBiquad {
    fn high_pass(fc: f64, q: f64, sr: f64) -> Self {
        let w0 = 2.0 * std::f64::consts::PI * fc / sr;
        let c = w0.cos();
        let s = w0.sin();
        let alpha = s / (2.0 * q);
        let a0 = 1.0 + alpha;
        Self {
            b0: (1.0 + c) / (2.0 * a0),
            b1: -(1.0 + c) / a0,
            b2: (1.0 + c) / (2.0 * a0),
            a1: (-2.0 * c) / a0,
            a2: (1.0 - alpha) / a0,
        }
    }

    fn butterworth_hp(fc: f64, sr: f64) -> Self {
        let w0 = 2.0 * std::f64::consts::PI * fc / sr;
        let c = w0.cos();
        let s = w0.sin();
        let alpha = s / 2.0_f64.sqrt();
        let a0 = 1.0 + alpha;
        Self {
            b0: (1.0 + c) / (2.0 * a0),
            b1: -(1.0 + c) / a0,
            b2: (1.0 + c) / (2.0 * a0),
            a1: (-2.0 * c) / a0,
            a2: (1.0 - alpha) / a0,
        }
    }

    fn butterworth_lp(fc: f64, sr: f64) -> Self {
        let w0 = 2.0 * std::f64::consts::PI * fc / sr;
        let c = w0.cos();
        let s = w0.sin();
        let alpha = s / 2.0_f64.sqrt();
        let a0 = 1.0 + alpha;
        Self {
            b0: (1.0 - c) / (2.0 * a0),
            b1: (1.0 - c) / a0,
            b2: (1.0 - c) / (2.0 * a0),
            a1: (-2.0 * c) / a0,
            a2: (1.0 - alpha) / a0,
        }
    }

    fn apply_in_place(&self, x: &mut [f64]) {
        let (mut x1, mut x2, mut y1, mut y2) = (0.0, 0.0, 0.0, 0.0);
        for slot in x.iter_mut() {
            let xi = *slot;
            let yi = self.b0 * xi + self.b1 * x1 + self.b2 * x2 - self.a1 * y1 - self.a2 * y2;
            *slot = yi;
            x2 = x1;
            x1 = xi;
            y2 = y1;
            y1 = yi;
        }
    }
}

fn py_round(v: f64) -> usize {
    v.round_ties_even().max(0.0) as usize
}

fn dot_slice(a: &[f64], b: &[f64]) -> f64 {
    a.iter()
        .zip(b.iter())
        .fold(0.0, |acc, (&x, &y)| acc + x * y)
}

fn nacf_two_period(
    xp: &[f64],
    start: usize,
    seg_len: usize,
    lag_min: usize,
    lag_max: usize,
    ext_max: usize,
) -> f64 {
    let w = seg_len.saturating_sub(ext_max);
    if w < 16 {
        return 0.0;
    }
    let seg = &xp[start..start + seg_len];
    let mean = seg.iter().sum::<f64>() / seg_len as f64;
    let s: Vec<f64> = seg.iter().map(|&v| v - mean).collect();
    let e0 = dot_slice(&s[..w], &s[..w]);
    if e0 <= 1e-18 {
        return 0.0;
    }

    let mut r = vec![0.0_f64; ext_max + 1];
    let mut et = dot_slice(&s[lag_min..lag_min + w], &s[lag_min..lag_min + w]);
    for tau in lag_min..=ext_max {
        if tau > lag_min {
            let old_v = s[tau - 1];
            let new_v = s[tau - 1 + w];
            et = et - old_v * old_v + new_v * new_v;
            if et < 0.0 {
                et = dot_slice(&s[tau..tau + w], &s[tau..tau + w]);
            }
        }
        if et > 1e-18 {
            r[tau] = dot_slice(&s[..w], &s[tau..tau + w]) / (e0 * et).sqrt();
        }
    }

    let mut best = 0.0_f64;
    for tau in lag_min..=lag_max {
        let mut eff = r[tau];
        let t2 = 2 * tau;
        if t2 < ext_max {
            let v2 = r[t2 - 1].max(r[t2]).max(r[t2 + 1]);
            if v2 < eff {
                eff = v2;
            }
        }
        let t3 = 3 * tau;
        if t3 < ext_max {
            let v3 = r[t3 - 1].max(r[t3]).max(r[t3 + 1]);
            if v3 < eff {
                eff = v3;
            }
        }
        if eff > best {
            best = eff;
        }
    }
    best.clamp(0.0, 1.0)
}

/// Pitch periodicity (`WhenToLook.voicing`) in `0..=1`, optionally after a
/// 4th-order Butterworth high-pass at `cut_below_hz`.
/// Mirrors `WhenToLook.voicing(samples:sampleRate:cutBelowHz:)` in `DictationCore`.
fn when_to_look_voicing(
    samples: &[f32],
    sample_rate: u32,
    cut_below_hz: Option<f64>,
) -> Option<f64> {
    const MIN_PEAK: f64 = 1e-7;
    const MIN_DURATION_SEC: f64 = 0.1;
    const DEAD_FRAME_POWER_RATIO: f64 = 1e-6;
    const FRAME_MS: f64 = 0.020;
    const HOP_MS: f64 = 0.010;
    const ACTIVE_PEAK_PERCENTILE: f64 = 0.98;
    const ACTIVE_DYNAMIC_RATIO: f64 = 1e-2;
    const VOICING_PERCENTILE: f64 = 0.75;
    const MAX_VOICING_FRAMES: usize = 100;
    const F0_MIN_HZ: f64 = 75.0;
    const F0_MAX_HZ: f64 = 400.0;

    if sample_rate < 8_000 {
        return None;
    }
    let sr = f64::from(sample_rate);
    let n = samples.len();
    let min_samples = 32.max(py_round(MIN_DURATION_SEC * sr));
    if n < min_samples {
        return None;
    }

    let mut x = Vec::with_capacity(n);
    let mut sum_raw = 0.0_f64;
    for &raw in samples {
        let v = f64::from(raw);
        if !v.is_finite() {
            return None;
        }
        x.push(v);
        sum_raw += v;
    }

    if let Some(fc) = cut_below_hz.filter(|&fc| fc.is_finite() && fc > 0.0 && fc < 0.5 * sr) {
        let raw_mean = sum_raw / n as f64;
        for slot in &mut x {
            *slot -= raw_mean;
        }
        let q1 = 1.0 / (2.0 * (std::f64::consts::PI / 8.0).cos());
        let q2 = 1.0 / (2.0 * (3.0 * std::f64::consts::PI / 8.0).cos());
        WhenToLookBiquad::high_pass(fc, q1, sr).apply_in_place(&mut x);
        WhenToLookBiquad::high_pass(fc, q2, sr).apply_in_place(&mut x);
    }

    let clip_mean = x.iter().sum::<f64>() / n as f64;
    let mut peak = 0.0_f64;
    for slot in &mut x {
        let v = *slot - clip_mean;
        *slot = v;
        let av = v.abs();
        if av > peak {
            peak = av;
        }
    }
    if !peak.is_finite() || peak < MIN_PEAK {
        return None;
    }
    let inv_peak = 1.0 / peak;
    for slot in &mut x {
        *slot *= inv_peak;
    }

    let hop = 8.max(py_round(HOP_MS * sr));
    let frame_len = 16.max(py_round(FRAME_MS * sr));
    let n_raw = n / hop;
    if n_raw < 5 {
        return None;
    }

    let inv_hop = 1.0 / hop as f64;
    let mut raw_pow = vec![0.0_f64; n_raw];
    let mut raw_max = 0.0_f64;
    for (i, slot) in raw_pow.iter_mut().enumerate() {
        let slice = &x[i * hop..i * hop + hop];
        let p = dot_slice(slice, slice) * inv_hop;
        *slot = p;
        if p > raw_max {
            raw_max = p;
        }
    }
    if raw_max <= 0.0 {
        return None;
    }

    let dead_thr = raw_max * DEAD_FRAME_POWER_RATIO;
    let mut first_nz = 0_usize;
    while first_nz < n_raw && raw_pow[first_nz] < dead_thr {
        first_nz += 1;
    }
    let mut last_nz = n_raw - 1;
    while last_nz >= first_nz && raw_pow[last_nz] < dead_thr {
        if last_nz == 0 {
            return None;
        }
        last_nz -= 1;
    }
    if last_nz < first_nz {
        return None;
    }

    let s_start = first_nz * hop;
    let s_end = n.min((last_nz + 1) * hop);
    let mut x_trim = x[s_start..s_end].to_vec();
    if x_trim.len() < frame_len {
        return None;
    }

    let lp_speech = 5000.0_f64.min(0.45 * sr);
    let mut xb = x_trim.clone();
    WhenToLookBiquad::butterworth_hp(200.0, sr).apply_in_place(&mut xb);
    WhenToLookBiquad::butterworth_lp(lp_speech, sr).apply_in_place(&mut xb);

    let n_frames = 1 + (xb.len() - frame_len) / hop;
    if n_frames < 3 {
        return None;
    }

    let inv_flen = 1.0 / frame_len as f64;
    let mut sm = vec![0.0_f64; n_frames];
    let mut sm_max = 0.0_f64;
    for (i, slot) in sm.iter_mut().enumerate() {
        let slice = &xb[i * hop..i * hop + frame_len];
        let val = dot_slice(slice, slice) * inv_flen;
        *slot = val;
        if val > sm_max {
            sm_max = val;
        }
    }
    if sm_max <= 1e-18 {
        return None;
    }

    let p98 = percentile_at(&sm, ACTIVE_PEAK_PERCENTILE);
    let act_thr = p98 * ACTIVE_DYNAMIC_RATIO;
    let mut active_idx: Vec<usize> = (0..n_frames).filter(|&i| sm[i] >= act_thr).collect();
    if active_idx.is_empty() {
        active_idx = (0..n_frames).collect();
    }

    let decim = 1.max(py_round(sr / 8000.0));
    let sr_p = sr / decim as f64;
    let lp_pitch = 3200.0_f64.min(0.40 * sr_p);
    WhenToLookBiquad::butterworth_hp(65.0, sr).apply_in_place(&mut x_trim);
    let lp_coef = WhenToLookBiquad::butterworth_lp(lp_pitch, sr);
    lp_coef.apply_in_place(&mut x_trim);
    lp_coef.apply_in_place(&mut x_trim);

    let xp: Vec<f64> = x_trim.into_iter().step_by(decim).collect();
    let lag_min = 4.max(py_round(sr_p / F0_MAX_HZ));
    let lag_max = (lag_min + 2).max(py_round(sr_p / F0_MIN_HZ));
    let ext_max = (lag_max + 2).max(py_round(sr_p * 0.020));
    let corr_win = 16.max(py_round(sr_p * 0.030));
    let seg_len = corr_win + ext_max;

    let stride = 2.max(active_idx.len() / MAX_VOICING_FRAMES);
    let mut voicing_scores = Vec::new();
    let mut j = 0_usize;
    while j < active_idx.len() {
        let s0 = (active_idx[j] * hop) / decim;
        if s0 + seg_len <= xp.len() {
            voicing_scores.push(nacf_two_period(&xp, s0, seg_len, lag_min, lag_max, ext_max));
        }
        j += stride;
    }
    if voicing_scores.is_empty() && xp.len() >= seg_len {
        voicing_scores.push(nacf_two_period(&xp, 0, seg_len, lag_min, lag_max, ext_max));
    }
    if voicing_scores.is_empty() {
        return None;
    }
    Some(percentile_at(&voicing_scores, VOICING_PERCENTILE))
}

fn percentile_at(values: &[f64], share: f64) -> f64 {
    if values.is_empty() {
        return 0.0;
    }
    let mut sorted = values.to_vec();
    sorted.sort_by(|a, b| a.total_cmp(b));
    let position = share * (sorted.len() - 1) as f64;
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

    /// Whoever pauses for long inside every piece reads on, until half the
    /// lesson is voice.
    #[test]
    fn long_pauses_are_not_a_whole_voice() {
        let gate = VoiceLockGate::new();
        let embedding = vec![1.0_f32; EMBEDDING_DIMENSION];
        let mut sound = voiced_speech_signal(1.5, 0.20, 160.0);
        sound.extend(vec![0.0; 16_000 * 9]);
        let heard = VoiceLockGate::analyze_audio(&sound, 16_000);
        assert!((1.5..2.0).contains(&heard.voiced_seconds));
        let mut voice = None;
        for piece in 1..=4 {
            let stats = heard.read_aloud(10.5);
            let next = gate.enroll_checked(voice.as_ref(), &embedding, &stats, None, "");
            voice = Some(next.unwrap());
            assert_eq!(voice.as_ref().unwrap().is_ready(), piece == 4);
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
            spoken_voicing_ratio: None,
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
            spoken_voicing_ratio: None,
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
            spoken_voicing_ratio: None,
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

    #[test]
    fn handicapped_marks_step_selection_and_one_mark_bit_identity() {
        assert!((DEFAULT_WHISPERED_HANDICAP - 0.15).abs() < 1e-7);

        let s_raw: f32 = 0.43125;
        let l_raw: f32 = -0.1875;
        let (s1, l1, idx1) =
            VoiceLockGate::select_step_marks(&[s_raw], &[l_raw], &[0.0]).expect("one mark");
        assert_eq!(idx1, 0);
        assert_eq!(s1.to_bits(), s_raw.to_bits());
        assert_eq!(l1.to_bits(), l_raw.to_bits());

        let (ws, wl, widx) = VoiceLockGate::select_step_marks(
            &[0.40, 0.60],
            &[0.50, 0.62],
            &[0.0, DEFAULT_WHISPERED_HANDICAP],
        )
        .expect("two marks");
        assert_eq!(widx, 1);
        assert!((ws - 0.45).abs() < 1e-6);
        assert!((wl - 0.47).abs() < 1e-6);

        let (cs, cl, cidx) =
            VoiceLockGate::select_step_marks(&[0.40, 0.60], &[0.50, 0.25], &[0.0, 0.0])
                .expect("coupled");
        assert_eq!(cidx, 0);
        assert!((cs - 0.40).abs() < 1e-6);
        assert!((cl - 0.50).abs() < 1e-6);

        // Whole-take loud-half mark selection with whispered 0.15 handicap.
        let p0 = VoiceLockPrototype {
            slot: VoiceLockPrototypeSlot::AnchorClean,
            kind: VoiceLockPrototypeKind::Spoken,
            handicap: 0.0,
            embedding: unit_vector(0, 0.0),
            voiced_seconds: 12.0,
            rms_dbfs: -24.0,
            snr_db: None,
            immutable: true,
            updated_at: "t0".into(),
        };
        let p1 = VoiceLockPrototype {
            slot: VoiceLockPrototypeSlot::Whispered,
            kind: VoiceLockPrototypeKind::Whispered,
            handicap: DEFAULT_WHISPERED_HANDICAP,
            embedding: unit_vector(1, 0.0),
            voiced_seconds: 10.5,
            rms_dbfs: -42.0,
            snr_db: None,
            immutable: false,
            updated_at: "t0".into(),
        };
        let protos = [p0, p1];
        // Slightly closer to p1 raw (cos 0.78 vs 0.63), but after 0.15 handicap p1 = 0.63 == p0 -> tie goes to 0.
        let mut emb_near0 = vec![0.0_f32; EMBEDDING_DIMENSION];
        emb_near0[0] = 0.75;
        emb_near0[1] = (1.0 - 0.75_f32 * 0.75).sqrt();
        assert_eq!(
            VoiceLockGate::select_whole_take_mark(&emb_near0, &protos),
            Some(0)
        );
        // Much closer to p1 raw (cos 0.95 vs 0.31) -> after 0.15 handicap p1 = 0.80 > 0.31 -> picks 1.
        let mut emb_near1 = vec![0.0_f32; EMBEDDING_DIMENSION];
        emb_near1[1] = 0.95;
        emb_near1[0] = (1.0 - 0.95_f32 * 0.95).sqrt();
        let (best_sim, best_idx) =
            VoiceLockGate::best_similarity(&emb_near1, &protos).expect("best sim");
        assert_eq!(best_idx, 1);
        assert!((best_sim - (0.95 - DEFAULT_WHISPERED_HANDICAP)).abs() < 1e-5);
        assert_eq!(
            VoiceLockGate::select_whole_take_mark(&emb_near1, &protos),
            Some(1)
        );
    }

    #[test]
    fn extra_marks_whisper_and_other_language_enroll_remove_and_two_mics() {
        let gate = VoiceLockGate::new();
        let anchor = unit_vector(0, 0.0);
        let base = VoiceLockProfile {
            embedding: anchor.clone(),
            enrolled_seconds: 12.0,
            sample_count: 4,
            enrolled_device_uid: Some("BuiltInMic".into()),
            updated_at: "t0".into(),
            prototypes: Vec::new(),
            spoken_voicing_ratio: None,
        };

        let whisper_stats = VoiceLockAudioStats {
            rms_dbfs: -45.0,
            voicing_ratio: 0.35,
            spectral_flatness: 0.35,
            voiced_seconds: 3.5,
        };
        let spoken_stats = VoiceLockAudioStats {
            rms_dbfs: -24.0,
            voicing_ratio: 8.5,
            spectral_flatness: 0.08,
            voiced_seconds: 3.5,
        };

        // Spoken rejected as NotAWhisper for whispered mode; whisper fails open only without whispered mark.
        assert_eq!(
            gate.diagnose_extra_mark(
                VoiceLockExtraMark::Whispered,
                &spoken_stats,
                Some(&(&spoken_stats).into()),
                &base,
                false,
            ),
            Some(VoiceLockEnrollmentRejection::NotAWhisper)
        );
        assert_eq!(
            gate.precheck_fail_open(&whisper_stats, Some("BuiltInMic"), Some(&base)),
            Some(VoiceLockKeepReason::WhisperProfile)
        );

        let vec_cos = |axis: usize, cos: f32| {
            let mut v = vec![0.0_f32; EMBEDDING_DIMENSION];
            v[0] = cos;
            v[axis] = (1.0 - cos * cos).max(0.0).sqrt();
            v
        };

        // Below same-person whisper mix-up floor (0.30) rejected as AnotherVoice.
        assert_eq!(
            gate.enroll_extra_mark_checked(
                VoiceLockExtraMark::Whispered,
                &base,
                None,
                &vec_cos(1, 0.25),
                &whisper_stats,
                Some(&(&whisper_stats).into()),
                false,
                VoiceLockExtraMark::Whispered.required_seconds(),
                "t1",
            ),
            Err(VoiceLockEnrollmentRejection::AnotherVoice)
        );

        // Enroll 12 s whisper mark cleanly (3 chunks = 10.5 s still accumulating; 4th completes).
        let mut pending = None;
        let mut with_whisper = None;
        for (idx, c) in [0.35_f32, 0.34, 0.36, 0.33].into_iter().enumerate() {
            let (p, done) = gate
                .enroll_extra_mark_checked(
                    VoiceLockExtraMark::Whispered,
                    &base,
                    pending.as_ref(),
                    &vec_cos(1, c),
                    &whisper_stats,
                    Some(&(&whisper_stats).into()),
                    false,
                    VoiceLockExtraMark::Whispered.required_seconds(),
                    "t2",
                )
                .expect("whisper chunk accepted");
            if idx < 3 {
                assert!(
                    done.is_none(),
                    "whisper must require 12 s, not complete early"
                );
            }
            pending = Some(p);
            with_whisper = done;
        }
        let with_whisper = with_whisper.expect("whisper mark completed");
        assert!(with_whisper.has_whispered_mark());
        assert_eq!(
            with_whisper.prototype_handicaps(),
            vec![0.0, DEFAULT_WHISPERED_HANDICAP]
        );
        assert_eq!(
            gate.precheck_fail_open(&whisper_stats, Some("BuiltInMic"), Some(&with_whisper)),
            None
        );

        // Same enrollment path adds second language (AltStyle, Spoken, 0.0 handicap).
        let mut lang_pending = None;
        let mut with_both = None;
        for c in [0.55_f32, 0.56, 0.54] {
            let (p, done) = gate
                .enroll_extra_mark_checked(
                    VoiceLockExtraMark::OtherLanguage,
                    &with_whisper,
                    lang_pending.as_ref(),
                    &vec_cos(3, c),
                    &spoken_stats,
                    None,
                    false,
                    DEFAULT_REQUIRED_ADDITIONAL_MARK_SECONDS,
                    "t3",
                )
                .expect("other language chunk accepted");
            lang_pending = Some(p);
            with_both = done;
        }
        let with_both = with_both.expect("other language mark completed");
        assert!(with_both.has_whispered_mark());
        assert!(with_both.has_other_language_mark());
        assert_eq!(with_both.prototypes.len(), 3);

        // Individual removal leaves remaining marks and anchor intact; anchor is immutable.
        let no_whisper = with_both.removing_mark(VoiceLockPrototypeSlot::Whispered, "t4");
        assert!(!no_whisper.has_whispered_mark());
        assert!(no_whisper.has_other_language_mark());
        let anchor_only = no_whisper.removing_mark(VoiceLockPrototypeSlot::AltStyle, "t5");
        assert_eq!(anchor_only.prototypes.len(), 1);
        let still_anchor = anchor_only.removing_mark(VoiceLockPrototypeSlot::AnchorClean, "t6");
        assert_eq!(still_anchor.prototypes.len(), 1);

        // Two microphones maintain distinct profiles via choose_reference.
        let mic_b = VoiceLockProfile {
            embedding: unit_vector(5, 0.0),
            enrolled_seconds: 12.0,
            sample_count: 4,
            enrolled_device_uid: Some("AirPodsPro".into()),
            updated_at: "t7".into(),
            prototypes: Vec::new(),
            spoken_voicing_ratio: None,
        };
        let mut by_mic = std::collections::BTreeMap::new();
        by_mic.insert("BuiltInMic".to_string(), with_whisper.clone());
        by_mic.insert("AirPodsPro".to_string(), mic_b.clone());
        assert!(choose_reference(&by_mic, Some("BuiltInMic"), 12.0)
            .expect("mic A")
            .has_whispered_mark());
        assert!(!choose_reference(&by_mic, Some("AirPodsPro"), 12.0)
            .expect("mic B")
            .has_whispered_mark());
    }

    /// The limits were first set on made noise and refused every real whisper.
    /// These are the numbers of real ones: the middle and the edges of 180
    /// pieces of 20 people, and those at a MacBook with its hum.
    #[test]
    fn real_whispers_count_and_ordinary_speech_does_not() {
        let gate = VoiceLockGate::new();
        let person = |loudness: f64, ratio: Option<f64>| VoiceLockProfile {
            embedding: unit_vector(0, 0.0),
            enrolled_seconds: 14.0,
            sample_count: 4,
            enrolled_device_uid: Some("BuiltInMic".into()),
            updated_at: "t0".into(),
            prototypes: vec![VoiceLockPrototype {
                slot: VoiceLockPrototypeSlot::AnchorClean,
                kind: VoiceLockPrototypeKind::Spoken,
                handicap: 0.0,
                embedding: unit_vector(0, 0.0),
                voiced_seconds: 14.0,
                rms_dbfs: loudness,
                snr_db: None,
                immutable: true,
                updated_at: "t0".into(),
            }],
            spoken_voicing_ratio: ratio,
        };
        let stats = VoiceLockAudioStats {
            rms_dbfs: -49.0,
            voicing_ratio: 150.0,
            spectral_flatness: 0.1,
            voiced_seconds: 3.4,
        };
        let verdict = |band: f64, ratio: f64, breath: f64, of: &VoiceLockProfile| {
            let signs = VoiceLockWhisperSigns {
                voice_band_dbfs: band,
                voicing_ratio: ratio,
                breath_rise_db: breath,
                pitch: None,
            };
            gate.diagnose_extra_mark(
                VoiceLockExtraMark::Whispered,
                &stats,
                Some(&signs),
                of,
                false,
            )
        };
        let not = Some(VoiceLockEnrollmentRejection::NotAWhisper);
        let reader = person(-36.0, Some(90.0));
        assert_eq!(verdict(-69.0, 1.4, 43.0, &reader), None);
        assert_eq!(verdict(-60.0, 7.7, 35.0, &reader), None);
        let at_macbook = person(-22.0, Some(246.0));
        assert_eq!(verdict(-52.0, 45.0, 4.6, &at_macbook), None);
        assert_eq!(verdict(-52.0, 45.0, 4.6, &person(-22.0, None)), None);

        // The same people speaking, and speaking softly.
        assert_eq!(verdict(-39.0, 90.0, 51.0, &reader), not);
        assert_eq!(verdict(-53.0, 75.0, 20.0, &reader), not);
        assert_eq!(verdict(-59.0, 40.0, 9.0, &reader), not);
        assert_eq!(verdict(-25.0, 164.0, 14.0, &at_macbook), not);
        // Moving lips without a sound: the hum alone is no whisper.
        assert_eq!(
            verdict(-52.0, 36.0, 2.9, &at_macbook),
            Some(VoiceLockEnrollmentRejection::TooQuiet)
        );
        // Without its signs nothing counts as a whisper.
        assert_eq!(
            gate.diagnose_extra_mark(VoiceLockExtraMark::Whispered, &stats, None, &reader, false),
            not
        );
    }

    /// A person who had taught the voice softly whispered and stayed at 0%: the hum of the
    /// room lay nearer to that voice than the limit allows, and nothing ever ended it.
    #[test]
    fn from_the_second_try_on_a_voice_without_a_pitch_is_enough() {
        let gate = VoiceLockGate::new();
        let verdict =
            |rms: f64, band: f64, ratio: f64, breath: f64, pitch, own: Option<f64>, again| {
                let softly_taught = VoiceLockProfile {
                    embedding: unit_vector(0, 0.0),
                    enrolled_seconds: 14.0,
                    sample_count: 4,
                    enrolled_device_uid: Some("BuiltInMic".into()),
                    updated_at: "t0".into(),
                    prototypes: vec![VoiceLockPrototype {
                        slot: VoiceLockPrototypeSlot::AnchorClean,
                        kind: VoiceLockPrototypeKind::Spoken,
                        handicap: 0.0,
                        embedding: unit_vector(0, 0.0),
                        voiced_seconds: 14.0,
                        rms_dbfs: -37.7,
                        snr_db: None,
                        immutable: true,
                        updated_at: "t0".into(),
                    }],
                    spoken_voicing_ratio: own,
                };
                let stats = VoiceLockAudioStats {
                    rms_dbfs: rms,
                    voicing_ratio: 150.0,
                    spectral_flatness: 0.1,
                    voiced_seconds: 3.4,
                };
                let signs = VoiceLockWhisperSigns {
                    voice_band_dbfs: band,
                    voicing_ratio: ratio,
                    breath_rise_db: breath,
                    pitch,
                };
                gate.diagnose_extra_mark(
                    VoiceLockExtraMark::Whispered,
                    &stats,
                    Some(&signs),
                    &softly_taught,
                    again,
                )
            };
        let not = Some(VoiceLockEnrollmentRejection::NotAWhisper);
        let far = Some(VoiceLockEnrollmentRejection::TooQuiet);
        let own = Some(246.0);
        let whisper = Some(0.25);
        // Breathy, and only 7 dB under a softly taught voice.
        assert_eq!(verdict(-50.0, -45.0, 22.0, 6.0, whisper, own, false), not);
        assert_eq!(verdict(-50.0, -45.0, 22.0, 6.0, whisper, own, true), None);
        // With music in it. It counts without the person's own ratio, too.
        assert_eq!(verdict(-50.0, -47.0, 160.0, 9.0, whisper, own, false), not);
        assert_eq!(verdict(-50.0, -47.0, 160.0, 9.0, whisper, own, true), None);
        assert_eq!(verdict(-50.0, -47.0, 160.0, 9.0, whisper, None, true), None);
        // Barely over the room, with the microphone turned down.
        assert_eq!(verdict(-62.4, -60.0, 22.0, 3.2, whisper, own, false), far);
        assert_eq!(verdict(-62.4, -60.0, 22.0, 3.2, whisper, own, true), None);

        // A voice as usual never counts. Neither does it with the microphone turned down, or
        // where the lesson found far more voice in the person than there is on other days.
        let spoken = Some(0.5);
        assert_eq!(verdict(-50.0, -38.0, 200.0, 20.0, spoken, own, true), not);
        assert_eq!(verdict(-50.0, -50.0, 160.0, 20.0, spoken, own, true), not);
        assert_eq!(
            verdict(-50.0, -40.0, 670.0, 20.0, spoken, Some(2_334.0), true),
            not
        );
        // Louder than the voice was, whatever it is, and a pitch that nobody measured.
        assert_eq!(verdict(-50.0, -37.0, 160.0, 20.0, whisper, own, true), not);
        assert_eq!(verdict(-50.0, -47.0, 160.0, 9.0, None, own, true), not);
        // An empty room and silence.
        assert_eq!(verdict(-50.0, -52.0, 36.0, 2.9, whisper, own, true), far);
        assert_eq!(verdict(-74.0, -75.0, 22.0, 6.0, whisper, own, true), far);
    }

    #[test]
    fn the_lesson_keeps_how_much_voice_the_person_has_and_marks_do_not_lose_it() {
        let gate = VoiceLockGate::new();
        let piece = |ratio: f64| VoiceLockAudioStats {
            rms_dbfs: -30.0,
            voicing_ratio: ratio,
            spectral_flatness: 0.05,
            voiced_seconds: 3.5,
        };
        let mut taught: Option<VoiceLockProfile> = None;
        for ratio in [40.0, 90.0, 160.0, 90.0] {
            taught = Some(
                gate.enroll_checked(
                    taught.as_ref(),
                    &unit_vector(0, 0.0),
                    &piece(ratio),
                    Some("BuiltInMic"),
                    "t1",
                )
                .expect("a clean piece"),
            );
        }
        let profile = taught.expect("taught");
        let middle = (40.0_f64 * 90.0 * 160.0 * 90.0).powf(0.25);
        assert!((profile.spoken_voicing_ratio.expect("kept") - middle).abs() < 1e-6);

        let mark = VoiceLockPrototype {
            slot: VoiceLockPrototypeSlot::Whispered,
            kind: VoiceLockPrototypeKind::Whispered,
            handicap: DEFAULT_WHISPERED_HANDICAP,
            embedding: unit_vector(1, 0.0),
            voiced_seconds: 12.0,
            rms_dbfs: -48.0,
            snr_db: None,
            immutable: false,
            updated_at: "t2".into(),
        };
        let with = profile.with_mark(mark, "t2");
        let without = with.removing_mark(VoiceLockPrototypeSlot::Whispered, "t3");
        assert_eq!(with.spoken_voicing_ratio, profile.spoken_voicing_ratio);
        assert_eq!(without.spoken_voicing_ratio, profile.spoken_voicing_ratio);
        let read: VoiceLockProfile =
            serde_json::from_str(&serde_json::to_string(&with).expect("json")).expect("json");
        assert_eq!(read, with);

        // A voice taught before this was kept has none, and gets none halfway.
        let mut old = profile;
        old.spoken_voicing_ratio = None;
        old.enrolled_seconds = 3.5;
        let more = gate
            .enroll_checked(
                Some(&old),
                &unit_vector(0, 0.0),
                &piece(90.0),
                Some("BuiltInMic"),
                "t4",
            )
            .expect("a clean piece");
        assert_eq!(more.spoken_voicing_ratio, None);
    }

    #[allow(clippy::too_many_arguments)]
    fn macbook_room_sound(
        seconds: f64,
        hum: f64,
        brown: f64,
        breath: f64,
        voice: f64,
        f0: f64,
        fan: f64,
        jitter: f64,
    ) -> Vec<f32> {
        let count = (seconds * f64::from(SAMPLE_RATE)) as usize;
        let mut state: u64 = 0x1234_5678_9ABC_DEF0;
        let (mut prev_w, mut b1, mut b2, mut b_hp, mut lp1) = (0.0, 0.0, 0.0, 0.0, 0.0);
        let (mut y1, mut y2, mut f1_1, mut f1_2, mut ph) = (0.0, 0.0, 0.0, 0.0, 0.0);
        let a1_2 = -2.0 * 0.90 * (2.0 * std::f64::consts::PI * 1800.0 / 16_000.0).cos();
        let a2_2 = 0.90 * 0.90;
        let a1_1 = -2.0 * 0.88 * (2.0 * std::f64::consts::PI * 650.0 / 16_000.0).cos();
        let a2_1 = 0.88 * 0.88;
        const HARMONICS: [(f64, f64); 8] = [
            (1.0, 1.0),
            (2.0, 0.7),
            (3.0, 0.5),
            (4.0, 0.4),
            (5.0, 0.3),
            (6.0, 0.2),
            (8.0, 0.12),
            (10.0, 0.08),
        ];
        let mut out = Vec::with_capacity(count);
        for i in 0..count {
            state = state
                .wrapping_mul(6_364_136_223_846_793_005)
                .wrapping_add(1_442_695_040_888_963_407);
            let w = ((state >> 33) & 0x7FFF_FFFF) as f64 / f64::from(0x7FFF_FFFF_u32) * 2.0 - 1.0;
            let hp = w - 0.85 * prev_w;
            prev_w = w;
            lp1 = 0.55 * lp1 + 0.45 * hp;
            let y = 0.25 * lp1 - a1_2 * y1 - a2_2 * y2;
            y2 = y1;
            y1 = y;
            let z = 0.16 * lp1 - a1_1 * f1_1 - a2_1 * f1_2;
            f1_2 = f1_1;
            f1_1 = z;
            b1 = 0.96 * b1 + 0.04 * w;
            b2 = 0.96 * b2 + 0.04 * b1;
            b_hp = 0.992 * b_hp + 0.008 * b2;
            let bn = (b2 - b_hp) * 14.0;
            let turn = 2.0 * std::f64::consts::PI * i as f64 / 16_000.0;
            let burst = (turn * 1.5).sin().max(0.0).powi(2);
            let hm = 0.55 * (turn * 60.0).sin() + 0.83 * (turn * 120.0 + 0.7).sin();
            ph += 2.0 * std::f64::consts::PI * f0 * (1.0 + 0.06 * (turn * 0.7).sin() + jitter * w)
                / 16_000.0;
            let folds = if voice == 0.0 {
                0.0
            } else {
                0.5 * HARMONICS
                    .iter()
                    .map(|&(h, amp)| amp * (h * ph).sin())
                    .sum::<f64>()
            };
            out.push(
                (hum * hm
                    + brown * bn
                    + (0.0002 + breath * burst) * (y + z)
                    + voice * burst * folds
                    + fan * (0.8 * w + 0.35 * (turn * 180.0).sin())) as f32,
            );
        }
        out
    }

    #[test]
    fn macbook_room_hum_whisper_detected_without_false_positives_or_precheck_regression() {
        let gate = VoiceLockGate::new();
        let whisper_in_hum = macbook_room_sound(3.5, 0.009, 0.009, 0.025, 0.0, 120.0, 0.0, 0.0);
        let legacy = VoiceLockGate::analyze_audio(&whisper_in_hum, SAMPLE_RATE);
        assert!(legacy.voicing_ratio > 100.0);
        assert!(legacy.spectral_flatness < 0.12);
        assert!(!gate.is_whisper_audio(&legacy));

        // Sample-based check hears whispers in MacBook hum and clean rooms alike.
        assert!(VoiceLockGate::is_whisper_samples(
            &whisper_in_hum,
            SAMPLE_RATE
        ));
        assert!(VoiceLockGate::is_whisper_samples(
            &macbook_room_sound(3.5, 0.0, 0.0, 0.025, 0.0, 120.0, 0.0, 0.0),
            SAMPLE_RATE
        ));
        let dc_whisper: Vec<f32> = whisper_in_hum.iter().map(|&s| s + 0.05).collect();
        assert!(VoiceLockGate::is_whisper_samples(&dc_whisper, SAMPLE_RATE));

        // Enrollment rejects the MacBook-hum whisper, while precheck_fail_open stays untouched
        // so shipping fail-closed callers still run speaker comparison on owners' whispers.
        assert_eq!(
            gate.diagnose_enrollment_samples(&legacy, &whisper_in_hum, SAMPLE_RATE),
            Some(VoiceLockEnrollmentRejection::TooNoisy)
        );
        let profile = VoiceLockProfile {
            embedding: unit_vector(0, 0.0),
            enrolled_seconds: 12.0,
            sample_count: 4,
            enrolled_device_uid: Some("BuiltInMic".into()),
            updated_at: "t1".into(),
            prototypes: Vec::new(),
            spoken_voicing_ratio: None,
        };
        assert_eq!(
            gate.precheck_fail_open(&legacy, Some("BuiltInMic"), Some(&profile)),
            None
        );

        // Room hum alone, spoken male/female in hum, hoarse voice, loud fan, silence, and NaN
        // must never be called whispers.
        for (label, samples) in [
            (
                "room only",
                macbook_room_sound(3.5, 0.009, 0.009, 0.0, 0.0, 120.0, 0.0, 0.0),
            ),
            (
                "spoken male in hum",
                macbook_room_sound(3.5, 0.009, 0.009, 0.003, 0.06, 120.0, 0.0, 0.0),
            ),
            (
                "spoken female in hum",
                macbook_room_sound(3.5, 0.009, 0.009, 0.003, 0.06, 230.0, 0.0, 0.0),
            ),
            (
                "hoarse voice in hum",
                macbook_room_sound(3.5, 0.009, 0.009, 0.012, 0.04, 115.0, 0.0, 0.03),
            ),
            (
                "spoken beside loud fan",
                macbook_room_sound(3.5, 0.005, 0.005, 0.003, 0.05, 130.0, 0.025, 0.0),
            ),
            (
                "fan only",
                macbook_room_sound(3.5, 0.0, 0.0, 0.0, 0.0, 120.0, 0.025, 0.0),
            ),
            ("silence", vec![0.0_f32; 56_000]),
            ("nan", {
                let mut v = whisper_in_hum.clone();
                v[100] = f32::NAN;
                v
            }),
        ] {
            assert!(
                !VoiceLockGate::is_whisper_samples(&samples, SAMPLE_RATE),
                "{label} must not be classified as a whisper"
            );
        }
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
    fn stranger_check_leaves_whispers_to_the_whisper_rule_even_with_a_whispered_mark() {
        let gate = VoiceLockGate::new();
        let profile = VoiceLockProfile {
            embedding: unit_vector(0, 0.0),
            enrolled_seconds: 12.0,
            sample_count: 4,
            enrolled_device_uid: Some("mic".into()),
            updated_at: "t0".into(),
            spoken_voicing_ratio: None,
            prototypes: vec![VoiceLockPrototype {
                slot: VoiceLockPrototypeSlot::Whispered,
                kind: VoiceLockPrototypeKind::Whispered,
                handicap: DEFAULT_WHISPERED_HANDICAP,
                embedding: unit_vector(1, 0.0),
                voiced_seconds: 12.0,
                rms_dbfs: -40.0,
                snr_db: None,
                immutable: true,
                updated_at: "t0".into(),
            }],
        };
        let rows = take(&[0.2; 40], 30.0);
        let speech = tones(&[150.0, 500.0, 1200.0, 6000.0]);
        let whisper = whisper_like_noise_signal(2.0, 0.08);
        assert!(is_stranger_alone(&rows, &whisper));
        assert!(!gate.should_hold_stranger(&rows, &whisper, &profile));
        // Nor a whisper over the hum of the room, which sounds voiced at first.
        let hummed: Vec<f32> = whisper
            .iter()
            .zip(tones(&[60.0, 120.0, 180.0]))
            .map(|(w, hum)| w + 0.3 * hum)
            .collect();
        assert!(is_stranger_alone(&rows, &hummed));
        assert!(!gate.is_whisper_audio(&VoiceLockGate::analyze_audio(&hummed, SAMPLE_RATE)));
        assert!(!gate.should_hold_stranger(&rows, &hummed, &profile));
        assert!(gate.should_hold_stranger(&rows, &speech, &profile));
        assert!(!gate.should_hold_stranger(&rows, &speech[..1600], &profile));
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
