//! The recognizer.
//!
//! The only crate in this workspace that touches the recognition engine,
//! mirroring the rule the Mac already keeps: exactly one place may call it, so
//! the blast radius of an engine change is one place.
//!
//! The engine is ours and lives in `engine/`: plain C that `build.rs` compiles
//! into this crate. It runs on the processor, chooses its kernels for the
//! processor it finds when a model is opened, and needs nothing of the machine
//! that built it.
//!
//! What the shipping Mac app learned the hard way, kept here:
//!
//! - **Slowness must never become failure.** A model that took a long time
//!   because the machine was busy is still working. Killing the take discards the
//!   loaded model, which makes the next take colder and slower still — a spiral
//!   the person cannot escape. Cancellation exists for a person who pressed
//!   Escape, not for a clock.
//! - **A slower path is announced, never silent.** A processor without the
//!   instructions the fast kernels need still recognizes, several times more
//!   slowly, and the person is entitled to know which of the two they have.

use std::ops::Range;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex};

#[cfg(test)]
mod chain_tests;
#[allow(unsafe_code)]
mod ore;
pub use ore::cleaner::{
    VoiceCleaner, VoiceCleanerTake, CLEANER_MAX_OWNER, CLEANER_MIN_OWNER, CLEANER_MIN_SAMPLES,
    CLEANER_OWNER_DIM, CLEANER_SAMPLE_RATE,
};
pub use ore::lid::LanguageDetector;
pub use ore::second::{
    EarVocabularyEntry, EarVocabularyTier, EarWord, Scribe, ScribeLockDtype, ScribeMel,
    ScribeReadOptions, ScribeReading, ScribeStream, ScribeTimings, SecondReader, SecondStream,
    SecondWatch,
};
pub use ore::SpeedProbe;
mod piece;
pub use piece::PieceRetry;
mod report;
pub use report::{processor_notice, BackendReport};

/// Runs the one-time startup throughput probe (~1 s by default when
/// `target_ms == 0`) without touching disk or loading any model.
///
/// Pass `threads == 0` to let the engine choose `min(allowed_cpus, 8)`, where
/// `allowed_cpus` is `std::thread::available_parallelism()` (respecting
/// containers and processor affinity limits).
/// Intended to be called once at first start and persisted; never call during
/// a dictation take.
pub fn probe_machine_speed(threads: usize, target_ms: u32) -> Result<SpeedProbe, EngineError> {
    ore::probe_speed(threads, target_ms).map_err(|detail| EngineError::Run(detail.into()))
}

/// The kernel table name this processor will use (`"avx512"`, `"avxvnni"`,
/// `"avx2"`, `"neon"`, `"sse"`, `"generic"`), known without loading a model.
pub fn processor_kernels() -> String {
    ore::processor_kernels()
}

/// Dimension of a WeSpeaker ResNet34-LM voice embedding.
pub const SPEAKER_DIM: usize = ore::SPEAKER_DIM;
/// Samples per 80 ms WeSpeaker FDDT row at 16 kHz (`1280`).
pub const SPEAKER_STEP_SAMPLES: usize = ore::SPEAKER_STEP_SAMPLES;
/// Values per FDDT row (`[sim_short, sim_long, rel_energy, voiced]`).
pub const SPEAKER_FDDT_DIM: usize = ore::SPEAKER_FDDT_DIM;
/// `voiced` value written in parts belonging to the owner as a whole (`2.0`).
pub const SPEAKER_OWNER_PART: f32 = 2.0;

#[derive(Debug)]
pub enum EngineError {
    /// The model directory holds no loadable model.
    NoModel(PathBuf),
    Load(String),
    Run(String),
    /// The person pressed Escape.
    Cancelled,
}

impl std::fmt::Display for EngineError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            EngineError::NoModel(path) => {
                write!(f, "no model file in {}", path.display())
            }
            EngineError::Load(detail) => write!(f, "the recognizer could not start: {detail}"),
            EngineError::Run(detail) => write!(f, "the recognition failed: {detail}"),
            EngineError::Cancelled => write!(f, "cancelled"),
        }
    }
}

impl std::error::Error for EngineError {}

/// One recognized word and where it lies in the clip, in milliseconds.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Word {
    pub text: String,
    pub start_ms: u32,
    pub end_ms: u32,
}

/// The text of a clip with its words and their times.
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct Recognized {
    /// Exactly what [`Engine::transcribe`] returns for the same clip.
    pub text: String,
    /// The raw words in order, each trimmed and never empty.
    pub words: Vec<Word>,
    /// A piece stayed blank after the speech detector heard a voice.
    pub truncated: bool,
    /// True only when in-encoder Target-Speaker FastConformer conditioning
    /// (owner FiLM + 80 ms FDDT) ran across every segment of this recognition.
    /// Callers skip post-hoc Voice Lock word deletion when this is true.
    pub used_speaker_conditioning: bool,
}

/// Result of running the model's lightweight neural speech-detection head.
#[derive(Debug, Clone, PartialEq)]
pub struct SpeechProbabilities {
    /// Per-frame speech probabilities in `0.0..=1.0`.
    pub probabilities: Vec<f32>,
    /// Samples per VAD output frame (e.g. `1280` = 80 ms at 16 kHz).
    pub frame_samples: usize,
    /// Model's calibrated per-frame speech probability threshold.
    pub threshold: f32,
}

/// Output of one single-pass variable-length speaker scan against an owner voiceprint.
#[derive(Debug, Clone, PartialEq)]
pub struct SpeakerScan {
    /// Whole-clip cosine similarity in `[-1.0, 1.0]`.
    pub whole_similarity: f32,
    /// Per-step dense sliding-window cosine similarity curve (1 step = 80 ms).
    pub step_similarities: Vec<f32>,
    /// Duration of each curve step in seconds (`0.08` = 80 ms at 16 kHz).
    pub step_seconds: f64,
}

/// Row-major `[steps][4]` 80 ms FDDT features (`[sim_short, sim_long, rel_energy, voiced]`)
/// computed in one WeSpeaker ResNet34-LM pass for native `TS-FastConformer` conditioning.
#[derive(Debug, Clone, PartialEq)]
pub struct SpeakerFddt {
    pub features: Vec<f32>,
    pub steps: usize,
}

impl SpeakerFddt {
    /// Slices the 80 ms (`1280`-sample) FDDT rows covering `[start_sample, end_sample)`
    /// of the full recording, matching `SpeakerConditioning.sliced(startSample:endSample:)`.
    pub fn slice(&self, start_sample: usize, end_sample: usize) -> Self {
        let (features, steps) =
            slice_fddt_rows(&self.features, self.steps, start_sample, end_sample);
        Self { features, steps }
    }
}

/// Multi-mark FDDT output: 80 ms `[steps][4]` features plus the index of the
/// mark nearest over the loud half of the take for whole-take conditioning.
#[derive(Debug, Clone, PartialEq)]
pub struct SpeakerFddtMarks {
    pub features: Vec<f32>,
    pub steps: usize,
    pub best_prototype: usize,
}

impl SpeakerFddtMarks {
    /// Slices the 80 ms (`1280`-sample) FDDT rows covering `[start_sample, end_sample)`.
    pub fn slice(&self, start_sample: usize, end_sample: usize) -> Self {
        let (features, steps) =
            slice_fddt_rows(&self.features, self.steps, start_sample, end_sample);
        Self {
            features,
            steps,
            best_prototype: self.best_prototype,
        }
    }
}

fn slice_fddt_rows(
    features: &[f32],
    steps: usize,
    start_sample: usize,
    end_sample: usize,
) -> (Vec<f32>, usize) {
    if steps == 0 || end_sample <= start_sample {
        return (Vec::new(), 0);
    }
    let step = SPEAKER_STEP_SAMPLES;
    let dim = SPEAKER_FDDT_DIM;
    let t0 = (start_sample / step).min(steps - 1);
    let t1 = end_sample.div_ceil(step).min(steps).max(t0 + 1);
    let start = t0.saturating_mul(dim);
    let end = t1.saturating_mul(dim).min(features.len());
    if end <= start {
        return (Vec::new(), 0);
    }
    let out = features[start..end].to_vec();
    let out_steps = out.len() / dim;
    (out, out_steps)
}

/// Who spoke in a clip, in voiced 80 ms steps, together with the whole-clip
/// voice embedding (`ore_speaker_voices`).
#[derive(Debug, Clone, PartialEq)]
pub struct SpeakerVoices {
    /// Total voiced 80 ms steps in the clip.
    pub voiced: usize,
    /// Voiced steps in the owner's parts (or parts sounding like the longest one).
    pub one: usize,
    /// Subset of `one` whose seconds disagree (may hold two overlapping voices).
    pub mixed: usize,
    /// Longest part's voice embedding (zero when the owner is already known).
    pub mark: [f32; SPEAKER_DIM],
    /// Whole-clip voice embedding (bit-identical to `embed`, zero when too short or > 120 s).
    pub whole: [f32; SPEAKER_DIM],
}

impl SpeakerVoices {
    fn from_raw(raw: ore::RawSpeakerVoicesOut) -> Self {
        Self {
            voiced: raw.voiced,
            one: raw.one,
            mixed: raw.mixed,
            mark: raw.mark,
            whole: raw.whole,
        }
    }

    /// Returns the L2-normalized whole-clip voice embedding when present and finite.
    pub fn whole_voice(&self) -> Option<Vec<f32>> {
        if !self.whole.iter().all(|v| v.is_finite()) {
            return None;
        }
        let norm_sq: f64 = self
            .whole
            .iter()
            .map(|&v| f64::from(v) * f64::from(v))
            .sum();
        if !norm_sq.is_finite() || norm_sq <= 1e-12 {
            return None;
        }
        let inv = (norm_sq.sqrt()) as f32;
        Some(self.whole.iter().map(|&v| v / inv).collect())
    }
}

/// Multi-mark dense scan output: whole-clip and 80 ms curve similarities plus
/// the index of the mark nearest over the loud half of the take.
#[derive(Debug, Clone, PartialEq)]
pub struct SpeakerScanMarks {
    pub whole_similarity: f32,
    pub step_similarities: Vec<f32>,
    pub step_seconds: f64,
    pub best_prototype: usize,
}

/// Target-Speaker FastConformer conditioning inputs passed to
/// [`Engine::recognize_with_speaker_cond`].
#[derive(Debug, Clone, Copy)]
pub struct SpeakerConditioning<'a> {
    /// Enrolled 256-float owner voiceprint (L2-normalized by the engine).
    pub owner_embedding: &'a [f32],
    /// Optional row-major `[fddt_steps][4]` 80 ms FDDT features covering the
    /// clip passed to `recognize_with_speaker_cond`.
    pub fddt: Option<&'a [f32]>,
    /// Number of 80 ms rows in `fddt` (`0` for FiLM-only conditioning).
    pub fddt_steps: usize,
}

/// On-device variable-length WeSpeaker ResNet34-LM speaker embedder and scanner.
///
/// Reads the pinned 7,243,904-byte `weight.bin` (verified by SHA-256 before
/// loading) and runs entirely on OpenRamble's own C11 SIMD kernels and thread
/// pool with zero external dependencies and zero network access.
pub struct SpeakerEmbedder {
    speaker: Mutex<ore::Speaker>,
    report: BackendReport,
}

impl SpeakerEmbedder {
    /// Lowercase hex SHA-256 expected for the pinned `weight.bin`.
    pub fn expected_sha256() -> String {
        ore::speaker_expected_sha256()
    }

    /// Validates length, SHA-256 digest, and binary block layout of `weight.bin` bytes.
    pub fn validate_bytes(bytes: &[u8]) -> bool {
        ore::speaker_validate_bytes(bytes)
    }

    /// Opens `weight.bin` from disk with default thread selection.
    pub fn open(path: &Path) -> Result<Self, EngineError> {
        Self::open_with_threads(path, 0)
    }

    /// Opens `weight.bin` from disk with an explicit thread count (`0` = default).
    pub fn open_with_threads(path: &Path, threads: usize) -> Result<Self, EngineError> {
        let speaker = ore::Speaker::open(path, threads).map_err(EngineError::Load)?;
        let report = BackendReport {
            kernels: speaker.kernels(),
            threads: speaker.threads(),
        };
        Ok(Self {
            speaker: Mutex::new(speaker),
            report,
        })
    }

    /// Opens from verified in-memory `weight.bin` bytes.
    pub fn open_bytes(bytes: &[u8], threads: usize) -> Result<Self, EngineError> {
        let speaker = ore::Speaker::open_bytes(bytes, threads).map_err(EngineError::Load)?;
        let report = BackendReport {
            kernels: speaker.kernels(),
            threads: speaker.threads(),
        };
        Ok(Self {
            speaker: Mutex::new(speaker),
            report,
        })
    }

    #[cfg(test)]
    pub(crate) fn open_synthetic(threads: usize) -> Result<Self, EngineError> {
        let speaker = ore::Speaker::open_synthetic(threads).map_err(EngineError::Load)?;
        let report = BackendReport {
            kernels: speaker.kernels(),
            threads: speaker.threads(),
        };
        Ok(Self {
            speaker: Mutex::new(speaker),
            report,
        })
    }

    /// Kernel table and thread count active for this speaker embedder.
    pub fn report(&self) -> &BackendReport {
        &self.report
    }

    /// Computes one isolated variable-length 256-dim L2-normalized speaker
    /// embedding (`cmvn_frames = 0`: `ORE_SPEAKER_DEFAULT_CMVN = 200`, 2.0 s
    /// sliding-window CMVN, zero tiling, exact zero cross-clip context bleed).
    pub fn embed(&self, samples: &[f32]) -> Result<Vec<f32>, EngineError> {
        let mut speaker = self
            .speaker
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        speaker.embed(samples, 0).map_err(|failure| match failure {
            ore::Failure::Aborted => EngineError::Cancelled,
            ore::Failure::Other(detail) => EngineError::Run(detail.into()),
        })
    }

    /// Runs ONE variable-length ResNet34 pass with 2.0 s sliding-window CMVN
    /// (`200` frames) and returns whole-clip similarity plus the dense 80 ms
    /// sliding-window (`1.28 s`) owner similarity curve.
    pub fn scan(
        &self,
        samples: &[f32],
        owner_embedding: &[f32],
    ) -> Result<SpeakerScan, EngineError> {
        self.scan_with_options(
            samples,
            owner_embedding,
            ore::SPEAKER_DEFAULT_CMVN_FRAMES as usize,
            ore::SPEAKER_DEFAULT_WIN_STEPS as usize,
        )
    }

    /// Same as [`Self::scan`] with explicit CMVN window (10 ms frames) and
    /// pooling window (80 ms steps).
    pub fn scan_with_options(
        &self,
        samples: &[f32],
        owner_embedding: &[f32],
        cmvn_frames: usize,
        win_steps: usize,
    ) -> Result<SpeakerScan, EngineError> {
        let mut speaker = self
            .speaker
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let raw = speaker
            .scan(
                samples,
                owner_embedding,
                i32::try_from(cmvn_frames).unwrap_or(ore::SPEAKER_DEFAULT_CMVN_FRAMES),
                i32::try_from(win_steps).unwrap_or(ore::SPEAKER_DEFAULT_WIN_STEPS),
            )
            .map_err(|failure| match failure {
                ore::Failure::Aborted => EngineError::Cancelled,
                ore::Failure::Other(detail) => EngineError::Run(detail.into()),
            })?;
        Ok(SpeakerScan {
            whole_similarity: raw.whole_similarity,
            step_similarities: raw.step_similarities,
            step_seconds: ore::SPEAKER_STEP_SAMPLES as f64
                / f64::from(ramble_audio::ENGINE_SAMPLE_RATE),
        })
    }

    /// Runs ONE variable-length ResNet34 pass across `1..=8` marks with
    /// per-mark handicaps (`ore_speaker_scan_marks`). A single zero-handicap
    /// mark is bit-identical to [`Self::scan`].
    pub fn scan_marks(
        &self,
        samples: &[f32],
        prototypes: &[&[f32]],
        handicaps: &[f32],
    ) -> Result<SpeakerScanMarks, EngineError> {
        let mut speaker = self
            .speaker
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let raw = speaker
            .scan_marks(
                samples,
                prototypes,
                handicaps,
                ore::SPEAKER_DEFAULT_CMVN_FRAMES,
                ore::SPEAKER_DEFAULT_WIN_STEPS,
            )
            .map_err(|failure| match failure {
                ore::Failure::Aborted => EngineError::Cancelled,
                ore::Failure::Other(detail) => EngineError::Run(detail.into()),
            })?;
        Ok(SpeakerScanMarks {
            whole_similarity: raw.whole_similarity,
            step_similarities: raw.step_similarities,
            step_seconds: ore::SPEAKER_STEP_SAMPLES as f64
                / f64::from(ramble_audio::ENGINE_SAMPLE_RATE),
            best_prototype: raw.best_prototype,
        })
    }

    /// Runs ONE variable-length ResNet34 pass (2.0 s sliding-window CMVN) and
    /// builds the 80 ms frame-aligned `[T][4]` FDDT feature matrix for native
    /// `TS-FastConformer` conditioning. Passing `owner_embedding = None` returns
    /// an all-zero matrix (Lock OFF).
    pub fn build_fddt(
        &self,
        samples: &[f32],
        owner_embedding: Option<&[f32]>,
    ) -> Result<SpeakerFddt, EngineError> {
        self.build_fddt_watching(samples, owner_embedding, None)
    }

    /// Like [`Self::build_fddt`], but a cancelled listen need not finish
    /// looking for the voice. Partial features are never returned.
    pub fn build_fddt_watching(
        &self,
        samples: &[f32],
        owner_embedding: Option<&[f32]>,
        stop: Option<&AtomicBool>,
    ) -> Result<SpeakerFddt, EngineError> {
        let mut speaker = self
            .speaker
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let raw = speaker
            .build_fddt(samples, owner_embedding, stop, false)
            .map_err(|failure| match failure {
                ore::Failure::Aborted => EngineError::Cancelled,
                ore::Failure::Other(detail) => EngineError::Run(detail.into()),
            })?;
        Ok(SpeakerFddt {
            features: raw.features,
            steps: raw.steps,
        })
    }

    /// Runs ONE variable-length ResNet34 pass across `0..=8` marks with
    /// per-mark handicaps (`ore_speaker_build_fddt_marks`). Per 80 ms the mark
    /// with the larger handicapped `sim_short + sim_long` gives both numbers,
    /// and `best_prototype` names the mark nearer over the loud half of the
    /// take for whole-take conditioning. One zero-handicap mark stays
    /// bit-identical to [`Self::build_fddt`].
    pub fn build_fddt_marks(
        &self,
        samples: &[f32],
        prototypes: &[&[f32]],
        handicaps: &[f32],
    ) -> Result<SpeakerFddtMarks, EngineError> {
        self.build_fddt_marks_watching(samples, prototypes, handicaps, None)
    }

    /// Like [`Self::build_fddt_marks`] with optional cooperative cancellation.
    pub fn build_fddt_marks_watching(
        &self,
        samples: &[f32],
        prototypes: &[&[f32]],
        handicaps: &[f32],
        stop: Option<&AtomicBool>,
    ) -> Result<SpeakerFddtMarks, EngineError> {
        let mut speaker = self
            .speaker
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let raw = speaker
            .build_fddt_marks(samples, prototypes, handicaps, stop)
            .map_err(|failure| match failure {
                ore::Failure::Aborted => EngineError::Cancelled,
                ore::Failure::Other(detail) => EngineError::Run(detail.into()),
            })?;
        Ok(SpeakerFddtMarks {
            features: raw.features,
            steps: raw.steps,
            best_prototype: raw.best_prototype,
        })
    }

    /// Like [`Self::build_fddt_marks_watching`], also returning row-major
    /// `[steps][prototypes.len()]` raw (unhandicapped) long-window similarities
    /// for the whisper-mode policy in the same single ResNet pass.
    pub fn build_fddt_marks_detail_watching(
        &self,
        samples: &[f32],
        prototypes: &[&[f32]],
        handicaps: &[f32],
        stop: Option<&AtomicBool>,
    ) -> Result<(SpeakerFddtMarks, Vec<f32>), EngineError> {
        let mut speaker = self
            .speaker
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let (raw, raw_long) = speaker
            .build_fddt_marks_detail(samples, prototypes, handicaps, stop)
            .map_err(|failure| match failure {
                ore::Failure::Aborted => EngineError::Cancelled,
                ore::Failure::Other(detail) => EngineError::Run(detail.into()),
            })?;
        Ok((
            SpeakerFddtMarks {
                features: raw.features,
                steps: raw.steps,
                best_prototype: raw.best_prototype,
            },
            raw_long,
        ))
    }

    /// Like [`Self::build_fddt_watching`], also returning the voice summary
    /// (`ore_speaker_last_voices`) captured atomically from the same pass.
    pub fn build_fddt_with_voices(
        &self,
        samples: &[f32],
        owner_embedding: Option<&[f32]>,
        stop: Option<&AtomicBool>,
    ) -> Result<(SpeakerFddt, SpeakerVoices), EngineError> {
        self.rows_and_voices(samples, owner_embedding, stop, false)
    }

    /// Optional desktop pass. Leave the ordinary reader alone if busy.
    /// Never use its accelerated reductions for enrollment or Voice Lock.
    pub fn try_helper_voices(
        &self,
        samples: &[f32],
        owner_embedding: &[f32],
        stop: Option<&AtomicBool>,
    ) -> Result<(SpeakerFddt, SpeakerVoices), EngineError> {
        self.rows_and_voices(samples, Some(owner_embedding), stop, true)
    }

    fn rows_and_voices(
        &self,
        samples: &[f32],
        owner_embedding: Option<&[f32]>,
        stop: Option<&AtomicBool>,
        helper: bool,
    ) -> Result<(SpeakerFddt, SpeakerVoices), EngineError> {
        let mut speaker = if helper {
            self.speaker
                .try_lock()
                .map_err(|_| EngineError::Cancelled)?
        } else {
            self.speaker.lock().unwrap_or_else(|e| e.into_inner())
        };
        let raw = speaker
            .build_fddt(samples, owner_embedding, stop, helper)
            .map_err(|failure| match failure {
                ore::Failure::Aborted => EngineError::Cancelled,
                ore::Failure::Other(detail) => EngineError::Run(detail.into()),
            })?;
        let voices = SpeakerVoices::from_raw(speaker.last_voices());
        Ok((
            SpeakerFddt {
                features: raw.features,
                steps: raw.steps,
            },
            voices,
        ))
    }

    /// Like [`Self::build_fddt_marks_watching`], also returning the voice summary
    /// (`ore_speaker_last_voices`) captured atomically from the same pass.
    pub fn build_fddt_marks_with_voices(
        &self,
        samples: &[f32],
        prototypes: &[&[f32]],
        handicaps: &[f32],
        stop: Option<&AtomicBool>,
    ) -> Result<(SpeakerFddtMarks, SpeakerVoices), EngineError> {
        let mut speaker = self
            .speaker
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let raw = speaker
            .build_fddt_marks(samples, prototypes, handicaps, stop)
            .map_err(|failure| match failure {
                ore::Failure::Aborted => EngineError::Cancelled,
                ore::Failure::Other(detail) => EngineError::Run(detail.into()),
            })?;
        let voices = SpeakerVoices::from_raw(speaker.last_voices());
        Ok((
            SpeakerFddtMarks {
                features: raw.features,
                steps: raw.steps,
                best_prototype: raw.best_prototype,
            },
            voices,
        ))
    }

    /// Returns what the most recent FDDT pass found (`ore_speaker_last_voices`).
    pub fn last_voices(&self) -> SpeakerVoices {
        let speaker = self
            .speaker
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        SpeakerVoices::from_raw(speaker.last_voices())
    }

    /// Counts voices in a clip without an owner sample (`ore_speaker_count_voices`).
    pub fn count_voices(&self, samples: &[f32]) -> Result<SpeakerVoices, EngineError> {
        let mut speaker = self
            .speaker
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let raw = speaker
            .count_voices(samples)
            .map_err(|failure| match failure {
                ore::Failure::Aborted => EngineError::Cancelled,
                ore::Failure::Other(detail) => EngineError::Run(detail.into()),
            })?;
        Ok(SpeakerVoices::from_raw(raw))
    }

    /// Precomputes ResNet frames on a growing clip while a key is held
    /// (`ore_speaker_work_ahead`). Subsequent FDDT/embed/voice calls on the
    /// same clip or a prefix are bit-identical and leave only the tail to do.
    pub fn work_ahead(
        &self,
        samples: &[f32],
        stop: Option<&AtomicBool>,
    ) -> Result<(), EngineError> {
        let mut speaker = self
            .speaker
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        speaker
            .work_ahead(samples, stop)
            .map_err(|failure| match failure {
                ore::Failure::Aborted => EngineError::Cancelled,
                ore::Failure::Other(detail) => EngineError::Run(detail.into()),
            })
    }

    /// Optional background precomputation that yields immediately when the
    /// ordinary speaker pass already holds the embedder.
    pub fn try_work_ahead(
        &self,
        samples: &[f32],
        stop: Option<&AtomicBool>,
    ) -> Result<(), EngineError> {
        let Ok(mut speaker) = self.speaker.try_lock() else {
            return Err(EngineError::Cancelled);
        };
        speaker
            .work_ahead(samples, stop)
            .map_err(|failure| match failure {
                ore::Failure::Aborted => EngineError::Cancelled,
                ore::Failure::Other(detail) => EngineError::Run(detail.into()),
            })
    }

    /// Forgets the clip cached by [`Self::work_ahead`] (`ore_speaker_forget`).
    pub fn forget(&self) {
        let mut speaker = self
            .speaker
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        speaker.forget();
    }

    /// Non-blocking [`Self::forget`] for delivery paths that must never wait
    /// behind an in-flight background worker.
    pub fn try_forget(&self) {
        if let Ok(mut speaker) = self.speaker.try_lock() {
            speaker.forget();
        }
    }
}

/// A read-only mmap-backed CompactBPELM (`.orlm` v1) trigram language model
/// for optional mass-preserving non-blank LM re-ranking during beam decoding.
pub struct BpeLm {
    inner: Arc<ore::BpeLm>,
}

impl BpeLm {
    /// Opens a `.orlm` v1 file via read-only mmap and validates its header and CSR bounds.
    pub fn open(path: &Path) -> Result<Self, EngineError> {
        let lm = ore::BpeLm::open(path).map_err(EngineError::Load)?;
        Ok(Self {
            inner: Arc::new(lm),
        })
    }

    /// Opens a `.orlm` v1 language model from verified in-memory bytes.
    pub fn open_bytes(bytes: &[u8]) -> Result<Self, EngineError> {
        let lm = ore::BpeLm::open_bytes(bytes).map_err(EngineError::Load)?;
        Ok(Self {
            inner: Arc::new(lm),
        })
    }
}

/// What may change while a recognition runs. It is looked at between its steps.
#[derive(Clone, Copy, Default)]
pub struct Watch<'a> {
    /// Nobody needs the words once this is set: the recognition ends soon, with
    /// [`EngineError::Cancelled`].
    pub stop: Option<&'a AtomicBool>,
    /// Somebody waits for the words only once this is set. Until then half of
    /// the processors stay free for the rest of the computer.
    pub awaited: Option<&'a AtomicBool>,
}

/// Where a clip was cut out of a longer recording whose text is put together
/// again. A phrase the person taught may lie across a cut.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct Cut {
    pub before: bool,
    pub after: bool,
}

/// A loaded recognizer.
///
/// The session is behind a mutex because two takes must not decode through one
/// session at once. Dictation is inherently one-at-a-time, so the lock is never
/// contended in practice; it exists to make that a compile-time fact rather
/// than a hope.
pub struct Engine {
    recognizer: Mutex<ore::Recognizer>,
    /// Whether the next clips are pieces of longer recordings.
    cut: Mutex<Cut>,
    /// Beside the recognizer, for what must not wait for a recognition.
    model: Arc<ore::Model>,
    report: BackendReport,
    /// Whether the loaded GGUF carries native TS-FastConformer conditioning
    /// weights (global 256-d owner FiLM and/or 80 ms FDDT). Immutable for the
    /// lifetime of the loaded model.
    has_speaker_cond: bool,
    /// True only when the last `recognize` call ran as a single segment so the
    /// session's cached encoder frames match clip-global word timestamps.
    last_single_run: AtomicBool,
    /// How many recognitions were begun.
    runs: AtomicU64,
}

impl Engine {
    /// Load the model in a directory for one person dictating: one
    /// recognition at a time, on as many threads as the machine has, at most
    /// four.
    ///
    /// The engine's threads take their work from a shared counter and never
    /// wait for one another, so a busy machine slows a recognition down
    /// without stalling it (research/own-engine-2026-11, the ledger's rows on
    /// threads under load).
    ///
    /// The engine wants a file, the installer produces a directory, so the
    /// single `.gguf` inside is found here rather than making every caller know
    /// the filename.
    pub fn load(model_directory: &Path) -> Result<Self, EngineError> {
        Self::load_with_threads(model_directory, 0)
    }

    /// Load with a fixed number of threads. The server runs several engines
    /// side by side, each on one thread.
    pub fn load_with_threads(model_directory: &Path, threads: usize) -> Result<Self, EngineError> {
        let model_path = model_file(model_directory)
            .ok_or_else(|| EngineError::NoModel(model_directory.to_path_buf()))?;
        // The weights stay memory-mapped: engines loaded from one file share
        // its pages, and the OS can drop them under pressure instead of
        // swapping them. Installs replace a model by renaming a new directory
        // into place, never by rewriting the mapped file.
        Self::load_file(&model_path, threads)
    }

    /// Open the exact file the caller verified, even in a folder shared by
    /// several speech models.
    pub fn load_file(path: &Path, threads: usize) -> Result<Self, EngineError> {
        let recognizer = ore::Recognizer::open(path, threads).map_err(EngineError::Load)?;
        Ok(Self::from_recognizer(recognizer))
    }

    /// An independent session on the same mapped weights, with fresh settings,
    /// buffers and word scores. This need not wait for the other session.
    pub fn new_session(&self) -> Result<Self, EngineError> {
        let recognizer = ore::Recognizer::on_model(Arc::clone(&self.model), self.report.threads)
            .map_err(EngineError::Load)?;
        Ok(Self::from_recognizer(recognizer))
    }

    fn from_recognizer(recognizer: ore::Recognizer) -> Self {
        let report = BackendReport {
            kernels: recognizer.kernels(),
            threads: recognizer.threads(),
        };
        let has_speaker_cond = recognizer.has_speaker_cond();
        Engine {
            model: recognizer.model(),
            recognizer: Mutex::new(recognizer),
            cut: Mutex::default(),
            report,
            has_speaker_cond,
            last_single_run: AtomicBool::new(false),
            runs: AtomicU64::new(0),
        }
    }

    /// Whether the loaded model carries native Target-Speaker FastConformer
    /// conditioning weights (FiLM and/or 80 ms FDDT). Legacy v3/v4 models
    /// return `false`.
    pub fn has_speaker_cond(&self) -> bool {
        self.has_speaker_cond
    }

    /// Whether post-hoc Voice Lock filtering should run for this loaded model
    /// (`voice_lock_enabled && !has_speaker_cond()`), delegating directly to
    /// `ore_speaker_use_post_filter`.
    pub fn use_post_filter(&self, voice_lock_enabled: bool) -> bool {
        let recognizer = self
            .recognizer
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        recognizer.use_post_filter(voice_lock_enabled)
    }

    /// Base model `"ORBASEH1"` SHA-256 fingerprint for matching `.orlora` add-ons.
    pub fn base_hash(&self) -> Option<[u8; 32]> {
        self.model.base_hash()
    }

    /// Whether an `"ORLORA01"` add-on is currently attached to this model.
    pub fn has_addon(&self) -> bool {
        self.model.has_addon()
    }

    /// Loads an `"ORLORA01"` add-on from disk, or unloads when `path` is `None`.
    /// Refuses if another session shares this mapped model (`Engine::new_session`).
    pub fn load_addon(&mut self, path: Option<&Path>) -> Result<(), EngineError> {
        let mut recognizer = self
            .recognizer
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        // `self.model` + `recognizer.model` hold the two Arc references when unshared.
        recognizer.load_addon(path, 2).map_err(EngineError::Load)
    }

    /// Loads an `"ORLORA01"` add-on from memory, or unloads when `bytes` is `None`.
    pub fn load_addon_bytes(&mut self, bytes: Option<&[u8]>) -> Result<(), EngineError> {
        let mut recognizer = self
            .recognizer
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        recognizer
            .load_addon_bytes(bytes, 2)
            .map_err(EngineError::Load)
    }

    /// Detaches any loaded `"ORLORA01"` add-on without reloading the base model.
    pub fn unload_addon(&mut self) -> Result<(), EngineError> {
        self.load_addon(None)
    }

    /// Switches the loaded `"ORLORA01"` add-on on or off for subsequent takes.
    pub fn set_addon_enabled(&self, enabled: bool) {
        self.recognizer
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .set_addon_enabled(enabled);
    }

    /// Whether the `"ORLORA01"` add-on switch is currently enabled on this session.
    pub fn addon_enabled(&self) -> bool {
        self.recognizer
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .addon_enabled()
    }

    /// What the recognizer is actually running on.
    pub fn report(&self) -> &BackendReport {
        &self.report
    }

    /// What reads the whole model file into memory, for a thread of its own. It
    /// holds neither this engine nor a recognition up.
    ///
    /// Loading only maps the file. Without this the first recognition after a
    /// start, or after the system took the memory for something else, waits for
    /// the disk: nine hundred megabytes is two seconds on an SSD and nine on a
    /// hard disk. A file that is in memory costs a few milliseconds.
    pub fn read_ahead(&self) -> impl FnOnce() + Send + 'static {
        let model = Arc::clone(&self.model);
        move || model.read_ahead()
    }

    /// Build the tables that recognition keeps from run to run, once. Otherwise
    /// the first dictation waits for them, and again the first longer one.
    pub fn prepare(&self) {
        self.recognizer
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .prepare();
    }

    /// The engine's version.
    pub fn version() -> String {
        ore::version()
    }

    /// Set the words and names the decoder favours during recognition.
    ///
    /// Empty or whitespace-only entries are ignored and duplicates are removed
    /// case-sensitively while preserving order. Passing an empty slice clears
    /// the active vocabulary.
    pub fn set_vocabulary<S: AsRef<str>>(&self, terms: &[S]) -> Result<(), EngineError> {
        let cleaned = normalize_vocabulary(terms);
        let mut recognizer = self
            .recognizer
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        recognizer
            .set_vocabulary(&cleaned)
            .map_err(|failure| match failure {
                ore::Failure::Aborted => EngineError::Cancelled,
                ore::Failure::Other(detail) => EngineError::Run(detail.into()),
            })
    }

    /// Set what the person's own dictionary looks for in the finished text, each
    /// with whether its Russian case endings count: `ramble_text::taught_forms`.
    ///
    /// Such places stay as they were heard. Whoever taught "клод" for "Claude"
    /// would otherwise get "cloud", which their entry doesn't find. An empty slice
    /// clears the list.
    pub fn set_taught(&self, forms: &[(String, bool)]) -> Result<(), EngineError> {
        let mut recognizer = self
            .recognizer
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        recognizer
            .set_taught(forms)
            .map_err(|failure| match failure {
                ore::Failure::Aborted => EngineError::Cancelled,
                ore::Failure::Other(detail) => EngineError::Run(detail.into()),
            })
    }

    /// Say whether the next clips were cut out of a longer recording. Clips that
    /// are cut in here, because they are longer than a run, need nobody to say so.
    pub fn set_cut(&self, cut: Cut) {
        *self
            .cut
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner()) = cut;
    }

    /// Say which languages the person writes in, such as "en" and "ru-RU". One
    /// to four words that came out in somebody else's letters are then read
    /// again in theirs; more words are what they were. An empty slice clears
    /// the list, and a language the engine has no letters for turns this off.
    pub fn set_languages(&self, codes: &[String]) -> Result<(), EngineError> {
        let mut recognizer = self
            .recognizer
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        recognizer
            .set_languages(codes)
            .map_err(|failure| match failure {
                ore::Failure::Aborted => EngineError::Cancelled,
                ore::Failure::Other(detail) => EngineError::Run(detail.into()),
            })
    }

    /// Sets the transducer decoder beam width (`1` = greedy default, `2..=8` = TDT beam search).
    pub fn set_beam_width(&self, width: usize) {
        let mut recognizer = self
            .recognizer
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        recognizer.set_beam_width(width);
    }

    /// Sets the additive blank-logit penalty (subtracted from blank logit, clamped to `[-4, 4]`; default `0.0`).
    pub fn set_blank_bias(&self, bias: f32) {
        let mut recognizer = self
            .recognizer
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        recognizer.set_blank_bias(bias);
    }

    /// Sets the per-token beam ranking reward in nats (clamped to `[-2, 2]`; default `0.0`).
    pub fn set_token_reward(&self, reward: f32) {
        let mut recognizer = self
            .recognizer
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        recognizer.set_token_reward(reward);
    }

    /// Whether English that came out without commas, full stops and capitals
    /// gets them (on by default). Off is for measuring.
    pub fn set_marks(&self, enabled: bool) {
        let mut recognizer = self
            .recognizer
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        recognizer.set_marks(enabled);
    }

    /// For words that go into someone's text: leaves out what an editor would
    /// cross out because it only came out while the next thought loaded, and
    /// hears a take again that the model was not sure of. A device too slow to
    /// do that within [`LISTENING_AGAIN_MS`] leaves the second part out. Off by
    /// default, so the server and the benchmarks write what was said.
    pub fn set_for_dictation(&self, enabled: bool) {
        let mut recognizer = self
            .recognizer
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        recognizer.set_for_dictation(enabled, if enabled { LISTENING_AGAIN_MS } else { 0 });
    }

    /// Attaches (or detaches when `lm` is `None` or `weight <= 0`) a CompactBPELM
    /// for mass-preserving non-blank LM re-ranking in beam mode (`beam_width >= 2`).
    pub fn set_bpe_lm(&self, lm: Option<&BpeLm>, weight: f32, token_bonus: f32) {
        let mut recognizer = self
            .recognizer
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        recognizer.set_bpe_lm(
            lm.map(|handle| Arc::clone(&handle.inner)),
            weight,
            token_bonus,
        );
    }

    /// How sure Voice was of each nonempty word. Available only for the
    /// indicated single run, while its sound is still here for scoring.
    pub fn word_certainties(&self, run: u64) -> Option<Vec<f64>> {
        let recognizer = self.recognizer.lock().ok()?;
        if self.runs() != run || !self.last_single_run.load(Ordering::Acquire) {
            return None;
        }
        recognizer.word_certainties()
    }

    /// Forced-align `text` against the encoder frames of the last
    /// single-segment run covering `[start_ms, end_ms]`, returning the average
    /// acoustic log-likelihood per frame (`<= 0`, higher is better).
    pub fn score_span(&self, text: &str, start_ms: u32, end_ms: u32) -> Option<f32> {
        if !self.last_single_run.load(Ordering::Acquire) {
            return None;
        }
        let mut recognizer = self
            .recognizer
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        recognizer.score_span(text, i64::from(start_ms), i64::from(end_ms))
    }

    /// The number of the last recognition. As long as it stays the same,
    /// [`Self::score_span`] answers about the sound of that one.
    pub fn runs(&self) -> u64 {
        self.runs.load(Ordering::Acquire)
    }

    /// Recognize 16 kHz mono audio.
    ///
    /// Long clips are cut into runs of at most [`MAX_RUN_SAMPLES`].
    pub fn transcribe(&self, samples: &[f32]) -> Result<String, EngineError> {
        self.recognize(samples).map(|recognized| recognized.text)
    }

    /// Recognize 16 kHz mono audio and say where each word lies.
    pub fn recognize(&self, samples: &[f32]) -> Result<Recognized, EngineError> {
        self.recognize_with_speaker_cond(samples, None)
    }

    /// Recognize 16 kHz mono audio with optional native `TS-FastConformer`
    /// speaker conditioning.
    ///
    /// Conditioning is applied only when `self.has_speaker_cond()` is `true`
    /// and `speaker_cond` is `Some(...)`. An RAII guard unconditionally resets
    /// session conditioning to cleared (`NULL`) on every exit path (success,
    /// error, cancellation, or panic) so an owner voiceprint never leaks into
    /// a subsequent unconditioned dictation.
    pub fn recognize_with_speaker_cond(
        &self,
        samples: &[f32],
        speaker_cond: Option<SpeakerConditioning<'_>>,
    ) -> Result<Recognized, EngineError> {
        self.recognize_watching(Watch::default(), samples, speaker_cond)
    }

    /// The same for words that nobody waits for yet.
    pub fn recognize_watching(
        &self,
        watch: Watch<'_>,
        samples: &[f32],
        speaker_cond: Option<SpeakerConditioning<'_>>,
    ) -> Result<Recognized, EngineError> {
        self.recognize_inner(watch, samples, speaker_cond, None)
    }

    /// Read all emitted token probabilities with their raw transcript, before
    /// any later segment or recognition can clear this session's tokens.
    pub fn recognize_scored(
        &self,
        watch: Watch<'_>,
        samples: &[f32],
        speaker_cond: Option<SpeakerConditioning<'_>>,
    ) -> Result<(Recognized, Vec<f64>), EngineError> {
        let mut tokens = Vec::new();
        let words = self.recognize_inner(watch, samples, speaker_cond, Some(&mut tokens))?;
        Ok((words, tokens))
    }

    fn recognize_inner(
        &self,
        watch: Watch<'_>,
        samples: &[f32],
        speaker_cond: Option<SpeakerConditioning<'_>>,
        mut tokens: Option<&mut Vec<f64>>,
    ) -> Result<Recognized, EngineError> {
        struct SpeakerCondGuard<'a>(&'a mut ore::Recognizer);
        impl Drop for SpeakerCondGuard<'_> {
            fn drop(&mut self) {
                self.0.clear_speaker_cond();
            }
        }

        let mut recognizer = self
            .recognizer
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let guard = SpeakerCondGuard(&mut recognizer);
        guard.0.clear_speaker_cond();

        self.last_single_run.store(false, Ordering::Release);
        self.runs.fetch_add(1, Ordering::Release);
        let mut whole = Recognized::default();
        let mut texts: Vec<String> = Vec::new();
        let segments = runs(samples);
        let is_single = segments.len() == 1;
        let last = segments.len().saturating_sub(1);
        let cut = *self
            .cut
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let active_cond = if self.has_speaker_cond {
            speaker_cond
        } else {
            None
        };
        let mut previous = 0;
        let mut retried = false;
        for (index, run) in segments.into_iter().enumerate() {
            let offset = clip_ms(run.start);
            guard.0.set_cut(Cut {
                before: cut.before || index > 0,
                after: cut.after || index < last,
            });
            if let Some(cond) = active_cond {
                let (fddt_slice, slice_steps) = slice_fddt_for_run(cond, &run);
                guard
                    .0
                    .set_speaker_cond(cond.owner_embedding, fddt_slice, slice_steps)
                    .map_err(|failure| match failure {
                        ore::Failure::Aborted => EngineError::Cancelled,
                        ore::Failure::Other(detail) => EngineError::Run(detail.into()),
                    })?;
            }
            let prepared = ramble_audio::prepare_for_engine(&samples[run.clone()]);
            let mut part = recognized(guard.0.run(&prepared, watch), clip_ms(run.len()))?;
            if index > 0 && active_cond.is_none() && part.text.trim().is_empty() {
                let pair = PieceRetry::new(
                    &samples[previous..run.end],
                    run.start - previous,
                    ramble_audio::ENGINE_SAMPLE_RATE,
                );
                let (boundary, window) = pair.probe();
                if Self::probabilities(guard.0, window)?.is_some_and(|vad| {
                    speech_detected_after(
                        &vad.probabilities,
                        boundary,
                        vad.frame_samples,
                        vad.threshold,
                    )
                }) {
                    retried = true;
                    part = pair.read(&texts[index - 1], |audio| {
                        guard.0.set_cut(Cut {
                            before: cut.before || audio.len() < run.end,
                            after: cut.after || index < last,
                        });
                        let prepared = ramble_audio::prepare_for_engine(audio);
                        recognized(guard.0.run(&prepared, watch), clip_ms(audio.len()))
                    })?;
                    whole.truncated |= part.truncated;
                }
            }
            previous = run.start;
            // A combined read has token scores for the old words too. They
            // cannot be attributed to the recovered suffix.
            if let Some(tokens) = tokens.as_deref_mut().filter(|_| !retried) {
                let before = tokens.len();
                if guard.0.tokens(tokens).is_none()
                    || (before == tokens.len() && !part.text.is_empty())
                {
                    return Err(EngineError::Run("missing token scores".into()));
                }
            }
            texts.push(part.text);
            whole.words.extend(part.words.into_iter().map(|word| Word {
                start_ms: word.start_ms + offset,
                end_ms: word.end_ms + offset,
                ..word
            }));
        }
        self.last_single_run.store(is_single, Ordering::Release);
        if let Some(tokens) = tokens.filter(|_| retried) {
            tokens.clear();
        }
        whole.text = joined(texts);
        whole.used_speaker_conditioning = active_cond.is_some();
        Ok(whole)
    }

    /// Release the model and stop the engine's threads.
    ///
    /// Dropping the engine does the same. Callers name the moment so that it
    /// happens on the thread that owns the engine, before the process exits.
    pub fn shutdown(self) {
        drop(self);
    }

    /// Whether the loaded model carries a built-in neural speech-detection head.
    pub fn has_vad(&self) -> bool {
        let recognizer = self
            .recognizer
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        recognizer.has_vad()
    }

    /// Runs the model's lightweight neural speech-detection head on mono 16 kHz
    /// samples without waiting for long-form (> 30 s) mode. Returns `Ok(None)`
    /// when the loaded model carries no VAD head.
    pub fn speech_probabilities(
        &self,
        samples: &[f32],
    ) -> Result<Option<SpeechProbabilities>, EngineError> {
        let mut recognizer = self
            .recognizer
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        Self::probabilities(&mut recognizer, samples)
    }

    fn probabilities(
        recognizer: &mut ore::Recognizer,
        samples: &[f32],
    ) -> Result<Option<SpeechProbabilities>, EngineError> {
        if !recognizer.has_vad() {
            return Ok(None);
        }
        let frame_samples = recognizer.vad_frame_samples();
        let threshold = recognizer.vad_threshold();
        let probabilities = match recognizer.vad_probs(samples) {
            Ok(Some(p)) => p,
            Ok(None) => return Ok(None),
            Err(ore::Failure::Aborted) => return Err(EngineError::Cancelled),
            Err(ore::Failure::Other(detail)) => return Err(EngineError::Run(detail.into())),
        };
        Ok(Some(SpeechProbabilities {
            probabilities,
            frame_samples,
            threshold,
        }))
    }

    /// Runs the model's lightweight neural speech-detection head on mono 16 kHz
    /// samples without waiting for long-form (> 30 s) mode. Returns `Ok(None)`
    /// when the loaded model has no VAD head.
    pub fn vad_probs(&self, samples: &[f32]) -> Result<Option<Vec<f32>>, EngineError> {
        Ok(self
            .speech_probabilities(samples)?
            .map(|vad| vad.probabilities))
    }

    /// Returns `Ok(Some(true))` when the neural VAD head hears speech at or
    /// after `cut_sample` in `samples`, `Ok(Some(false))` when silent, or
    /// `Ok(None)` when the model carries no VAD head.
    pub fn has_speech_after(
        &self,
        cut_sample: usize,
        samples: &[f32],
    ) -> Result<Option<bool>, EngineError> {
        let Some(vad) = self.speech_probabilities(samples)? else {
            return Ok(None);
        };
        Ok(Some(speech_detected_after(
            &vad.probabilities,
            cut_sample,
            vad.frame_samples,
            vad.threshold,
        )))
    }
}

/// Returns whether any VAD frame at or after `cut_sample` reaches `threshold`.
fn speech_detected_after(
    probs: &[f32],
    cut_sample: usize,
    frame_samples: usize,
    threshold: f32,
) -> bool {
    if frame_samples == 0 || probs.is_empty() {
        return false;
    }
    let first_frame = cut_sample / frame_samples;
    probs
        .get(first_frame..)
        .is_some_and(|tail| tail.iter().any(|&p| p >= threshold))
}

/// The longest audio the engine is given in one run: 30 seconds.
///
/// Parakeet Ultra segments a longer run itself, at pauses its own speech head
/// finds, and that head can miss the speech at the start of a piece that
/// begins mid-sentence and drop it without a trace. The engine keeps that
/// behaviour of transcribe.cpp 0.4.1, so longer audio is cut here, the bound
/// the Mac's file chunker keeps too.
pub const MAX_RUN_SAMPLES: usize = MAX_RUN_SECONDS * ramble_audio::ENGINE_SAMPLE_RATE as usize;

/// How much longer a dictation may take when the model was not sure of it and
/// hears it again. The same on the Mac, the iPhone and Android.
pub const LISTENING_AGAIN_MS: i32 = 300;
const MAX_RUN_SECONDS: usize = 30;

/// Where to cut audio into runs of at most [`MAX_RUN_SAMPLES`]: at the
/// recording's own pauses, the server's rule. Nothing is left out.
fn runs(samples: &[f32]) -> Vec<Range<usize>> {
    ramble_audio::pauses::pieces(samples, MAX_RUN_SECONDS)
}

/// The text of consecutive runs. One run's text is returned exactly as the
/// engine gave it.
fn joined(mut texts: Vec<String>) -> String {
    if texts.len() == 1 {
        return texts.remove(0);
    }
    texts
        .iter()
        .map(|text| text.trim())
        .filter(|text| !text.is_empty())
        .collect::<Vec<_>>()
        .join(" ")
}

/// The length of a 16 kHz clip in whole milliseconds.
fn clip_ms(samples: usize) -> u32 {
    let ms = samples as u64 * 1000 / u64::from(ramble_audio::ENGINE_SAMPLE_RATE);
    u32::try_from(ms).unwrap_or(u32::MAX)
}

/// What a run produced, in this crate's terms. An abort is the caller's own
/// cancellation.
fn recognized(
    outcome: Result<ore::Heard, ore::Failure>,
    clip_ms: u32,
) -> Result<Recognized, EngineError> {
    let heard = match outcome {
        Ok(heard) => heard,
        Err(ore::Failure::Aborted) => return Err(EngineError::Cancelled),
        Err(ore::Failure::Other(detail)) => return Err(EngineError::Run(detail.into())),
    };
    let clamp = |ms: i64| ms.clamp(0, i64::from(clip_ms)) as u32;
    let words = heard
        .words
        .into_iter()
        .filter_map(|word| {
            let text = word.text.trim();
            if text.is_empty() {
                return None;
            }
            let start_ms = clamp(word.t0_ms);
            Some(Word {
                text: text.to_string(),
                start_ms,
                end_ms: clamp(word.t1_ms).max(start_ms),
            })
        })
        .collect();
    Ok(Recognized {
        text: heard.text,
        words,
        truncated: false,
        used_speaker_conditioning: false,
    })
}

/// Slices row-major `[T][4]` FDDT features to the 80 ms (`1280`-sample) frames
/// covering `run`.
fn slice_fddt_for_run<'a>(cond: SpeakerConditioning<'a>, run: &Range<usize>) -> (&'a [f32], usize) {
    let Some(fddt) = cond.fddt else {
        return (&[], 0);
    };
    let available = cond.fddt_steps.min(fddt.len() / ore::SPEAKER_FDDT_DIM);
    if available == 0 || run.is_empty() {
        return (&[], 0);
    }
    let step = ore::SPEAKER_STEP_SAMPLES;
    let t0 = (run.start / step).min(available - 1);
    let t1 = run.end.div_ceil(step).clamp(t0 + 1, available);
    let slice = &fddt[t0 * ore::SPEAKER_FDDT_DIM..t1 * ore::SPEAKER_FDDT_DIM];
    (slice, t1 - t0)
}

/// Clean and deduplicate vocabulary terms while keeping caller priority order.
fn normalize_vocabulary<S: AsRef<str>>(terms: &[S]) -> Vec<String> {
    let mut seen = std::collections::HashSet::new();
    let mut cleaned = Vec::new();
    for term in terms {
        let trimmed = term.as_ref().trim();
        if trimmed.is_empty() || trimmed.contains('\0') {
            continue;
        }
        if seen.insert(trimmed.to_string()) {
            cleaned.push(trimmed.to_string());
        }
    }
    cleaned
}

/// The `.gguf` in a directory: the first by name if there are several.
pub fn model_file(directory: &Path) -> Option<PathBuf> {
    let mut candidates: Vec<PathBuf> = std::fs::read_dir(directory)
        .ok()?
        .flatten()
        .map(|entry| entry.path())
        .filter(|path| {
            path.extension()
                .and_then(|extension| extension.to_str())
                .is_some_and(|extension| extension.eq_ignore_ascii_case("gguf"))
        })
        .collect();
    // Sorted so a directory that somehow holds two produces the same answer on
    // every launch rather than whatever the filesystem enumerated first.
    candidates.sort();
    candidates.into_iter().next()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn engine_word(text: &str, t0_ms: i64, t1_ms: i64) -> ore::Word {
        ore::Word {
            text: text.into(),
            t0_ms,
            t1_ms,
        }
    }

    fn heard(text: &str, words: Vec<ore::Word>) -> Result<ore::Heard, ore::Failure> {
        Ok(ore::Heard {
            text: text.into(),
            words,
        })
    }

    #[test]
    fn word_times_are_clamped_into_the_clip_and_never_end_before_they_start() {
        let outcome = heard(
            "early late inverted",
            vec![
                engine_word("early", -40, 300),
                engine_word("late", 900, 1_400),
                engine_word("inverted", 700, 650),
            ],
        );
        let clamped = recognized(outcome, 1_000).unwrap();
        assert_eq!(
            clamped.words,
            vec![
                Word {
                    text: "early".into(),
                    start_ms: 0,
                    end_ms: 300
                },
                Word {
                    text: "late".into(),
                    start_ms: 900,
                    end_ms: 1_000
                },
                Word {
                    text: "inverted".into(),
                    start_ms: 700,
                    end_ms: 700
                },
            ]
        );
        assert_eq!(clamped.text, "early late inverted");
        assert!(!clamped.truncated);
    }

    #[test]
    fn empty_words_are_dropped_and_the_order_is_kept() {
        let outcome = heard(
            "one two",
            vec![
                engine_word(" one", 0, 100),
                engine_word("  ", 100, 120),
                engine_word("", 120, 130),
                engine_word("two ", 130, 300),
            ],
        );
        let words: Vec<String> = recognized(outcome, 1_000)
            .unwrap()
            .words
            .into_iter()
            .map(|word| word.text)
            .collect();
        assert_eq!(words, ["one", "two"]);
    }

    #[test]
    fn an_abort_is_a_cancellation_and_other_failures_stay_failures() {
        assert!(matches!(
            recognized(Err(ore::Failure::Aborted), 1_000),
            Err(EngineError::Cancelled)
        ));
        assert!(matches!(
            recognized(Err(ore::Failure::Other("bad")), 1_000),
            Err(EngineError::Run(_))
        ));
    }

    #[test]
    fn a_file_that_is_not_a_model_fails_to_load_with_a_reason() {
        let directory = tempfile::tempdir().unwrap();
        std::fs::write(directory.path().join("model.gguf"), b"not a model").unwrap();
        match Engine::load(directory.path()) {
            Err(EngineError::Load(detail)) => assert!(!detail.is_empty()),
            other => panic!("expected a load failure, got {:?}", other.err()),
        }
    }

    #[test]
    fn the_engine_states_its_version() {
        let version = Engine::version();
        assert!(version.split('.').count() >= 2, "{version}");
    }

    #[test]
    fn the_clip_length_is_counted_in_milliseconds_of_16_khz_audio() {
        assert_eq!(clip_ms(16_000), 1_000);
        assert_eq!(clip_ms(8), 0);
        assert_eq!(clip_ms(24_000), 1_500);
    }

    #[test]
    fn a_directory_without_a_model_says_so_rather_than_panicking() {
        let directory = tempfile::tempdir().unwrap();
        assert!(matches!(
            Engine::load(directory.path()),
            Err(EngineError::NoModel(_))
        ));
    }

    #[test]
    fn the_model_file_is_found_by_extension_and_chosen_deterministically() {
        let directory = tempfile::tempdir().unwrap();
        std::fs::write(directory.path().join("notes.txt"), b"x").unwrap();
        assert_eq!(model_file(directory.path()), None);

        std::fs::write(directory.path().join("b-model.gguf"), b"x").unwrap();
        std::fs::write(directory.path().join("a-model.gguf"), b"x").unwrap();
        // The same answer every launch, not whatever the filesystem listed first.
        assert_eq!(
            model_file(directory.path()).unwrap().file_name().unwrap(),
            "a-model.gguf"
        );
    }

    #[test]
    fn no_run_is_longer_than_thirty_seconds_and_runs_cover_the_audio_in_order() {
        for seconds in [1.0, 29.9, 30.0, 30.02, 34.0, 61.5, 600.0] {
            let samples = vec![0.1f32; (seconds * 16_000.0) as usize];
            let runs = runs(&samples);
            assert!(
                runs.iter().all(|run| run.len() <= MAX_RUN_SAMPLES),
                "{seconds} s"
            );
            assert_eq!(runs.first().unwrap().start, 0);
            assert_eq!(runs.last().unwrap().end, samples.len());
            assert!(runs.windows(2).all(|pair| pair[0].end == pair[1].start));
        }
        assert_eq!(runs(&vec![0.1f32; MAX_RUN_SAMPLES]).len(), 1);
    }

    #[test]
    fn texts_of_several_runs_are_joined_by_one_space_and_one_run_is_untouched() {
        assert_eq!(joined(vec![" one ".into()]), " one ");
        assert_eq!(
            joined(vec![" one".into(), "".into(), "two ".into()]),
            "one two"
        );
    }

    #[test]
    fn vocabulary_terms_are_trimmed_deduplicated_and_sanitized() {
        let cleaned = normalize_vocabulary(&[
            "  Qwen  ",
            "",
            "   ",
            "Claude Code",
            "Qwen",
            "bad\0term",
            "Cursor",
        ]);
        assert_eq!(cleaned, vec!["Qwen", "Claude Code", "Cursor"]);
    }

    #[test]
    fn vad_frame_offset_and_threshold_logic_ignore_pre_cut_speech_and_catch_trailing_speech() {
        const FRAME_SAMPLES: usize = 1_280; // 80 ms at 16 kHz
        const THRESHOLD: f32 = 0.5;

        // 2.0 s speech (25 frames = 32_000 samples) + 1.0 s trailing silence (13 frames).
        // Cut is derived from actual speech length + 400 ms (6_400 samples = 5 frames),
        // landing at frame 30 — never hardcoded to 3.4 s.
        let speech_samples = 2 * 16_000;
        let cut_sample = speech_samples + 6_400; // frame 30
        let mut silent_tail_probs = vec![0.02_f32; 38];
        silent_tail_probs[..25].fill(0.95);
        assert!(!speech_detected_after(
            &silent_tail_probs,
            cut_sample,
            FRAME_SAMPLES,
            THRESHOLD
        ));

        // Speech placed 500 ms after main speech (frame 31..35) with probability right at threshold.
        let mut quiet_tail_probs = silent_tail_probs.clone();
        quiet_tail_probs[31] = THRESHOLD;
        assert!(speech_detected_after(
            &quiet_tail_probs,
            cut_sample,
            FRAME_SAMPLES,
            THRESHOLD
        ));

        // Strictly below threshold after the cut must stay false.
        let mut below_threshold = silent_tail_probs.clone();
        below_threshold[30] = THRESHOLD - 0.001;
        assert!(!speech_detected_after(
            &below_threshold,
            cut_sample,
            FRAME_SAMPLES,
            THRESHOLD
        ));

        // Speech strictly before the cut (frame 29) does not leak across the boundary;
        // a cut inside frame 30 (frame 30 + 1279 samples) floors to frame 30.
        let mut on_boundary = vec![0.0_f32; 38];
        on_boundary[29] = 0.99;
        assert!(!speech_detected_after(
            &on_boundary,
            cut_sample,
            FRAME_SAMPLES,
            THRESHOLD
        ));
        on_boundary[30] = 0.75;
        assert!(speech_detected_after(
            &on_boundary,
            cut_sample + FRAME_SAMPLES - 1,
            FRAME_SAMPLES,
            THRESHOLD
        ));
        assert!(!speech_detected_after(
            &on_boundary,
            cut_sample + FRAME_SAMPLES,
            FRAME_SAMPLES,
            THRESHOLD
        ));

        // Degenerate / out-of-range inputs fail closed to false.
        assert!(!speech_detected_after(&[0.99], 0, 0, THRESHOLD));
        assert!(!speech_detected_after(&[], 0, FRAME_SAMPLES, THRESHOLD));
        assert!(!speech_detected_after(
            &on_boundary,
            on_boundary.len() * FRAME_SAMPLES,
            FRAME_SAMPLES,
            THRESHOLD
        ));
    }

    #[test]
    fn speaker_embedder_rejects_corrupt_or_missing_weights_before_load() {
        assert_eq!(SpeakerEmbedder::expected_sha256().len(), 64);
        assert!(!SpeakerEmbedder::validate_bytes(&[]));
        assert!(!SpeakerEmbedder::validate_bytes(&[0u8; 64]));
        assert!(matches!(
            SpeakerEmbedder::open_bytes(&[0u8; 64], 1),
            Err(EngineError::Load(_))
        ));
        let dir = tempfile::tempdir().unwrap();
        let bad_file = dir.path().join("bad-weight.bin");
        std::fs::write(&bad_file, b"not-valid-weights").unwrap();
        assert!(matches!(
            SpeakerEmbedder::open(&bad_file),
            Err(EngineError::Load(_))
        ));
    }

    /// Writes a minimal valid Parakeet TDT GGUF (`d_model=16`, 1 layer, 3 tokens)
    /// optionally carrying native `TS-FastConformer` FiLM + FDDT weights so tests
    /// can exercise real `ore_model_open` / `ore_run` / `ore_session_set_speaker_cond`
    /// without external model files.
    fn write_synthetic_gguf(path: &Path, with_ts: bool) {
        const D: u64 = 16;
        const DFF: u64 = 32;
        const C: u64 = 8;
        const NMELS: u64 = 8;
        const KK: u64 = 3;
        const PH: u64 = 8;
        const JH: u64 = 8;
        const NVOCAB: u64 = 3; // blank = 2, pieces = [" hello", " world"]
        const NDUR: u64 = 2;
        const JN: u64 = NVOCAB + NDUR;
        const FILM_R: u64 = 4;

        fn push_str(buf: &mut Vec<u8>, s: &str) {
            buf.extend_from_slice(&(s.len() as u64).to_le_bytes());
            buf.extend_from_slice(s.as_bytes());
        }
        fn kv_u32(buf: &mut Vec<u8>, k: &str, v: u32) {
            push_str(buf, k);
            buf.extend_from_slice(&4u32.to_le_bytes());
            buf.extend_from_slice(&v.to_le_bytes());
        }
        fn kv_f32(buf: &mut Vec<u8>, k: &str, v: f32) {
            push_str(buf, k);
            buf.extend_from_slice(&6u32.to_le_bytes());
            buf.extend_from_slice(&v.to_le_bytes());
        }
        fn kv_bool(buf: &mut Vec<u8>, k: &str, v: bool) {
            push_str(buf, k);
            buf.extend_from_slice(&7u32.to_le_bytes());
            buf.push(u8::from(v));
        }
        fn kv_str(buf: &mut Vec<u8>, k: &str, v: &str) {
            push_str(buf, k);
            buf.extend_from_slice(&8u32.to_le_bytes());
            push_str(buf, v);
        }
        fn kv_str_array(buf: &mut Vec<u8>, k: &str, items: &[&str]) {
            push_str(buf, k);
            buf.extend_from_slice(&9u32.to_le_bytes());
            buf.extend_from_slice(&8u32.to_le_bytes());
            buf.extend_from_slice(&(items.len() as u64).to_le_bytes());
            for item in items {
                push_str(buf, item);
            }
        }
        fn kv_i32(buf: &mut Vec<u8>, k: &str, v: i32) {
            push_str(buf, k);
            buf.extend_from_slice(&5u32.to_le_bytes());
            buf.extend_from_slice(&v.to_le_bytes());
        }
        fn kv_u32_array(buf: &mut Vec<u8>, k: &str, items: &[u32]) {
            push_str(buf, k);
            buf.extend_from_slice(&9u32.to_le_bytes());
            buf.extend_from_slice(&4u32.to_le_bytes());
            buf.extend_from_slice(&(items.len() as u64).to_le_bytes());
            for &v in items {
                buf.extend_from_slice(&v.to_le_bytes());
            }
        }

        let mut kv = Vec::new();
        let mut n_kv = 0u64;
        kv_str(&mut kv, "general.architecture", "parakeet");
        n_kv += 1;
        kv_str(&mut kv, "stt.parakeet.head_kind", "tdt");
        n_kv += 1;
        kv_str(&mut kv, "stt.parakeet.encoder.att_context_style", "regular");
        n_kv += 1;
        kv_str(&mut kv, "stt.parakeet.encoder.conv_norm_type", "batch_norm");
        n_kv += 1;
        kv_str(&mut kv, "stt.parakeet.joint.activation", "relu");
        n_kv += 1;
        kv_str(&mut kv, "stt.frontend.type", "mel");
        n_kv += 1;
        kv_str(&mut kv, "stt.frontend.window", "hann");
        n_kv += 1;
        kv_str(&mut kv, "stt.frontend.normalize", "per_feature");
        n_kv += 1;
        kv_u32(&mut kv, "stt.parakeet.encoder.n_layers", 1);
        n_kv += 1;
        kv_u32(&mut kv, "stt.parakeet.encoder.d_model", D as u32);
        n_kv += 1;
        kv_u32(&mut kv, "stt.parakeet.encoder.n_heads", 2);
        n_kv += 1;
        kv_u32(&mut kv, "stt.parakeet.encoder.d_ff", DFF as u32);
        n_kv += 1;
        kv_u32(&mut kv, "stt.parakeet.encoder.conv_kernel", KK as u32);
        n_kv += 1;
        kv_u32(&mut kv, "stt.parakeet.encoder.subsampling_factor", 8);
        n_kv += 1;
        kv_u32(
            &mut kv,
            "stt.parakeet.encoder.subsampling_channels",
            C as u32,
        );
        n_kv += 1;
        kv_bool(&mut kv, "stt.parakeet.encoder.use_bias", false);
        n_kv += 1;
        kv_bool(&mut kv, "stt.parakeet.encoder.xscaling", false);
        n_kv += 1;
        kv_i32(&mut kv, "stt.parakeet.encoder.att_context_left", -1);
        n_kv += 1;
        kv_i32(&mut kv, "stt.parakeet.encoder.att_context_right", -1);
        n_kv += 1;
        kv_u32(&mut kv, "stt.parakeet.predictor.hidden", PH as u32);
        n_kv += 1;
        kv_u32(&mut kv, "stt.parakeet.predictor.n_layers", 1);
        n_kv += 1;
        kv_u32(&mut kv, "stt.parakeet.predictor.vocab", NVOCAB as u32);
        n_kv += 1;
        kv_u32(&mut kv, "stt.parakeet.joint.hidden", JH as u32);
        n_kv += 1;
        kv_u32(&mut kv, "stt.parakeet.joint.num_extra_outputs", NDUR as u32);
        n_kv += 1;
        kv_u32(
            &mut kv,
            "tokenizer.ggml.blank_token_id",
            (NVOCAB - 1) as u32,
        );
        n_kv += 1;
        kv_u32(&mut kv, "stt.frontend.num_mels", NMELS as u32);
        n_kv += 1;
        kv_u32(&mut kv, "stt.frontend.sample_rate", 16_000);
        n_kv += 1;
        kv_u32(&mut kv, "stt.frontend.n_fft", 512);
        n_kv += 1;
        kv_u32(&mut kv, "stt.frontend.win_length", 400);
        n_kv += 1;
        kv_u32(&mut kv, "stt.frontend.hop_length", 160);
        n_kv += 1;
        kv_f32(&mut kv, "stt.frontend.f_min", 0.0);
        n_kv += 1;
        kv_f32(&mut kv, "stt.frontend.f_max", 8000.0);
        n_kv += 1;
        kv_f32(&mut kv, "stt.frontend.pre_emphasis", 0.97);
        n_kv += 1;
        kv_f32(&mut kv, "stt.frontend.dither", 0.0);
        n_kv += 1;
        kv_u32_array(&mut kv, "stt.parakeet.tdt.durations", &[0, 1]);
        n_kv += 1;
        kv_str_array(
            &mut kv,
            "tokenizer.ggml.tokens",
            &["▁hello", "▁world", "<blk>"],
        );
        n_kv += 1;
        if with_ts {
            kv_u32(&mut kv, "openramble.ts.has_film", 1);
            n_kv += 1;
            kv_u32(&mut kv, "openramble.ts.film_dim", 256);
            n_kv += 1;
            kv_u32(&mut kv, "openramble.ts.film_rank", FILM_R as u32);
            n_kv += 1;
            kv_u32(&mut kv, "openramble.ts.has_fddt", 1);
            n_kv += 1;
            kv_u32(&mut kv, "openramble.ts.fddt_dim", 4);
            n_kv += 1;
        }

        let mut tensors: Vec<(String, Vec<u64>, Vec<f32>)> = Vec::new();
        let mut add = |name: &str, dims: &[u64], data: Vec<f32>| {
            let expected: usize = dims.iter().map(|&d| d as usize).product();
            assert_eq!(data.len(), expected, "shape mismatch for {name}");
            tensors.push((name.to_string(), dims.to_vec(), data));
        };
        let ones = |n: usize| vec![1.0_f32; n];
        let zeros = |n: usize| vec![0.0_f32; n];

        add(
            "enc.pre_encode.conv.0.weight",
            &[3, 3, 1, C],
            vec![0.05; (3 * 3 * C) as usize],
        );
        add("enc.pre_encode.conv.0.bias", &[C], zeros(C as usize));
        add(
            "enc.pre_encode.conv.2.weight",
            &[3, 3, 1, C],
            vec![0.05; (3 * 3 * C) as usize],
        );
        add("enc.pre_encode.conv.2.bias", &[C], zeros(C as usize));
        add(
            "enc.pre_encode.conv.3.weight",
            &[1, 1, C, C],
            vec![0.05; (C * C) as usize],
        );
        add("enc.pre_encode.conv.3.bias", &[C], zeros(C as usize));
        add(
            "enc.pre_encode.conv.5.weight",
            &[3, 3, 1, C],
            vec![0.05; (3 * 3 * C) as usize],
        );
        add("enc.pre_encode.conv.5.bias", &[C], zeros(C as usize));
        add(
            "enc.pre_encode.conv.6.weight",
            &[1, 1, C, C],
            vec![0.05; (C * C) as usize],
        );
        add("enc.pre_encode.conv.6.bias", &[C], zeros(C as usize));
        add(
            "enc.pre_encode.out.weight",
            &[C * (NMELS / 8), D],
            vec![0.1; (C * (NMELS / 8) * D) as usize],
        );
        add("enc.pre_encode.out.bias", &[D], zeros(D as usize));

        // Encoder layer 0 (nonzero norm_out_b shift on channel 0 differentiates
        // FiLM-conditioned vs unconditioned hidden state after LayerNorm).
        add("enc.blocks.0.norm_ff1.weight", &[D], ones(D as usize));
        add("enc.blocks.0.norm_ff1.bias", &[D], zeros(D as usize));
        add(
            "enc.blocks.0.ff1.linear1.weight",
            &[D, DFF],
            vec![0.02; (D * DFF) as usize],
        );
        add(
            "enc.blocks.0.ff1.linear2.weight",
            &[DFF, D],
            vec![0.02; (DFF * D) as usize],
        );
        add("enc.blocks.0.norm_attn.weight", &[D], ones(D as usize));
        add("enc.blocks.0.norm_attn.bias", &[D], zeros(D as usize));
        add(
            "enc.blocks.0.attn.linear_q.weight",
            &[D, D],
            vec![0.02; (D * D) as usize],
        );
        add(
            "enc.blocks.0.attn.linear_k.weight",
            &[D, D],
            vec![0.02; (D * D) as usize],
        );
        add(
            "enc.blocks.0.attn.linear_v.weight",
            &[D, D],
            vec![0.02; (D * D) as usize],
        );
        add(
            "enc.blocks.0.attn.linear_out.weight",
            &[D, D],
            vec![0.02; (D * D) as usize],
        );
        add(
            "enc.blocks.0.attn.linear_pos.weight",
            &[D, D],
            vec![0.02; (D * D) as usize],
        );
        add(
            "enc.blocks.0.attn.pos_bias_u",
            &[D / 2, 2],
            zeros(D as usize),
        );
        add(
            "enc.blocks.0.attn.pos_bias_v",
            &[D / 2, 2],
            zeros(D as usize),
        );
        add("enc.blocks.0.norm_conv.weight", &[D], ones(D as usize));
        add("enc.blocks.0.norm_conv.bias", &[D], zeros(D as usize));
        add(
            "enc.blocks.0.conv.pointwise1.weight",
            &[1, D, 2 * D],
            vec![0.02; (2 * D * D) as usize],
        );
        add(
            "enc.blocks.0.conv.depthwise.weight",
            &[KK, 1, D],
            vec![0.1; (KK * D) as usize],
        );
        add("enc.blocks.0.conv.bn.weight", &[D], ones(D as usize));
        add("enc.blocks.0.conv.bn.bias", &[D], zeros(D as usize));
        add("enc.blocks.0.conv.bn.running_mean", &[D], zeros(D as usize));
        add("enc.blocks.0.conv.bn.running_var", &[D], ones(D as usize));
        add(
            "enc.blocks.0.conv.pointwise2.weight",
            &[1, D, D],
            vec![0.02; (D * D) as usize],
        );
        add("enc.blocks.0.norm_ff2.weight", &[D], ones(D as usize));
        add("enc.blocks.0.norm_ff2.bias", &[D], zeros(D as usize));
        add(
            "enc.blocks.0.ff2.linear1.weight",
            &[D, DFF],
            vec![0.02; (D * DFF) as usize],
        );
        add(
            "enc.blocks.0.ff2.linear2.weight",
            &[DFF, D],
            vec![0.02; (DFF * D) as usize],
        );
        add("enc.blocks.0.norm_out.weight", &[D], ones(D as usize));
        add("enc.blocks.0.norm_out.bias", &[D], zeros(D as usize));

        if with_ts {
            // Break symmetry across channels ONLY when FiLM + FDDT fire:
            // fddt[t][0] > 0 shifts channel 0 positive and channel 1 negative,
            // moving post-LayerNorm channel 0 up so joint emits token 0 once!
            add(
                "enc.layers.0.spk_film.w1",
                &[256, FILM_R],
                vec![0.25; (256 * FILM_R) as usize],
            );
            add(
                "enc.layers.0.spk_film.b1",
                &[FILM_R],
                vec![1.0; FILM_R as usize],
            );
            add(
                "enc.layers.0.spk_film.w2",
                &[FILM_R, 2 * D],
                zeros((FILM_R * 2 * D) as usize),
            );
            add(
                "enc.layers.0.spk_film.b2",
                &[2 * D],
                zeros((2 * D) as usize),
            );
            let mut fw = vec![0.0_f32; (4 * 2 * D) as usize];
            fw[(D as usize) * 4] = 20.0; // beta_f[0] = +20 * fddt[t][0]
            fw[(D as usize + 1) * 4] = -20.0; // beta_f[1] = -20 * fddt[t][0]
            add("enc.layers.0.spk_fddt.w", &[4, 2 * D], fw);
            add("enc.layers.0.spk_fddt.b", &[2 * D], zeros((2 * D) as usize));
        }

        // Decoder & Joint: joint.enc reads channel 0 (post-norm_out); unconditioned
        // channel 0 is ~0 -> blank wins; conditioned channel 0 is ~+2.8 -> token 0 wins!
        add(
            "pred.embed.weight",
            &[PH, NVOCAB],
            zeros((PH * NVOCAB) as usize),
        );
        add(
            "pred.lstm.0.Wx",
            &[PH, 4 * PH],
            zeros((4 * PH * PH) as usize),
        );
        add(
            "pred.lstm.0.Wh",
            &[PH, 4 * PH],
            zeros((4 * PH * PH) as usize),
        );
        add("pred.lstm.0.bias", &[4 * PH], zeros((4 * PH) as usize));
        let mut j_enc_w = vec![0.0_f32; (D * JH) as usize];
        j_enc_w[0] = 5.0; // row 0 reads enc channel 0
        add("joint.enc.weight", &[D, JH], j_enc_w);
        add("joint.enc.bias", &[JH], zeros(JH as usize));
        add("joint.pred.weight", &[PH, JH], zeros((PH * JH) as usize));
        add("joint.pred.bias", &[JH], zeros(JH as usize));
        let mut j_out_w = vec![0.0_f32; (JH * JN) as usize];
        j_out_w[0] = 2.0; // row 0 ("▁hello") reads joint hidden[0]
        add("joint.out.weight", &[JH, JN], j_out_w);
        let mut j_out_b = vec![0.0_f32; JN as usize];
        j_out_b[0] = -10.0; // token 0 suppressed unless FiLM pushes channel 0 up
        j_out_b[1] = -20.0;
        j_out_b[2] = 0.0; // blank wins by default
        j_out_b[4] = 5.0; // duration 1 wins so decoder advances cleanly
        add("joint.out.bias", &[JN], j_out_b);

        let mut header = Vec::new();
        header.extend_from_slice(b"GGUF");
        header.extend_from_slice(&3u32.to_le_bytes());
        header.extend_from_slice(&(tensors.len() as u64).to_le_bytes());
        header.extend_from_slice(&n_kv.to_le_bytes());
        header.extend_from_slice(&kv);

        let mut data_off = 0u64;
        for (name, dims, data) in &tensors {
            push_str(&mut header, name);
            header.extend_from_slice(&(dims.len() as u32).to_le_bytes());
            for &d in dims {
                header.extend_from_slice(&d.to_le_bytes());
            }
            header.extend_from_slice(&0u32.to_le_bytes()); // F32
            header.extend_from_slice(&data_off.to_le_bytes());
            let bytes = (data.len() * 4) as u64;
            data_off = (data_off + bytes + 31) & !31;
        }
        let pad = (32 - (header.len() % 32)) % 32;
        header.resize(header.len() + pad, 0);

        let mut file_bytes = header;
        for (_, _, data) in &tensors {
            let start = file_bytes.len();
            for &v in data {
                file_bytes.extend_from_slice(&v.to_le_bytes());
            }
            let written = file_bytes.len() - start;
            let tpad = (32 - (written % 32)) % 32;
            file_bytes.resize(file_bytes.len() + tpad, 0);
        }
        std::fs::write(path, file_bytes).unwrap();
    }

    /// A second of something that is not silence.
    fn tone() -> Vec<f32> {
        let at = |i: i32, hertz: f32| (i as f32 * hertz * std::f32::consts::TAU / 16_000.0).sin();
        (0..16_000)
            .map(|i| (0.6 + 0.4 * at(i, 3.0)) * (0.2 * at(i, 180.0) + 0.1 * at(i, 1_750.0)))
            .collect()
    }

    #[test]
    fn words_that_can_wait_stop_when_told_and_the_next_ones_are_whole() {
        let dir = tempfile::tempdir().unwrap();
        write_synthetic_gguf(&dir.path().join("small.gguf"), false);
        let engine = Engine::load_with_threads(dir.path(), 1).unwrap();
        let whole = engine.recognize(&tone()).unwrap();

        let stop = AtomicBool::new(true);
        let watch = Watch {
            stop: Some(&stop),
            awaited: None,
        };
        let last = engine.runs();
        assert!(matches!(
            engine.recognize_watching(watch, &tone(), None),
            Err(EngineError::Cancelled)
        ));
        assert_ne!(engine.runs(), last, "the sound of the one before is gone");
        // What an earlier recognition looked at says nothing about the next one.
        assert_eq!(engine.recognize(&tone()).unwrap(), whole);
        stop.store(false, Ordering::Relaxed);
        let again = engine.recognize_watching(watch, &tone(), None);
        assert_eq!(again.unwrap(), whole);
    }

    #[test]
    fn two_sessions_share_only_the_model() {
        let dir = tempfile::tempdir().unwrap();
        write_synthetic_gguf(&dir.path().join("small.gguf"), false);
        let words = Engine::load_with_threads(dir.path(), 1).unwrap();
        let expected = words.recognize(&tone()).unwrap();
        let other = words.new_session().unwrap();
        assert!(Arc::ptr_eq(&words.model, &other.model));
        let last = words.runs();
        {
            let _busy = other.recognizer.lock().unwrap();
            assert!(words.recognizer.try_lock().is_ok());
        }
        assert_eq!(other.recognize(&tone()).unwrap(), expected);
        assert_eq!(words.runs(), last);
        drop(words);
        assert_eq!(other.recognize(&tone()).unwrap(), expected);
    }

    /// Whoever waits gets every thread at once, and whoever comes next starts
    /// with every thread.
    #[test]
    fn words_nobody_waits_for_yet_are_the_same_words() {
        let dir = tempfile::tempdir().unwrap();
        write_synthetic_gguf(&dir.path().join("small.gguf"), false);
        let engine = Engine::load_with_threads(dir.path(), 4).unwrap();
        let clip = tone().repeat(12);
        let whole = engine.recognize(&clip).unwrap();
        for awaited in [false, true] {
            let watch = Watch {
                stop: None,
                awaited: Some(&AtomicBool::new(awaited)),
            };
            let heard = engine.recognize_watching(watch, &clip, None);
            assert_eq!(heard.unwrap(), whole);
            assert_eq!(engine.recognizer.lock().unwrap().threads(), 4);
        }
    }

    /// The model is read while a person speaks, and that can take seconds. A
    /// recognition holds the recognizer meanwhile, and neither waits.
    #[test]
    fn the_model_is_read_ahead_without_the_recognizer_and_after_it() {
        let dir = tempfile::tempdir().unwrap();
        write_synthetic_gguf(&dir.path().join("small.gguf"), false);
        let engine = Engine::load_with_threads(dir.path(), 1).unwrap();
        let recognizing = engine.recognizer.lock().unwrap();
        let read_ahead = engine.read_ahead();
        std::thread::spawn(read_ahead).join().unwrap();
        drop(recognizing);
        let after_the_engine = engine.read_ahead();
        drop(engine);
        after_the_engine();
    }

    #[test]
    fn a_prepared_engine_hears_the_same() {
        let dir = tempfile::tempdir().unwrap();
        write_synthetic_gguf(&dir.path().join("small.gguf"), false);
        let plain = Engine::load_with_threads(dir.path(), 1).unwrap();
        let prepared = Engine::load_with_threads(dir.path(), 1).unwrap();
        prepared.prepare();
        for seconds in [1, 12, 28] {
            let clip = tone().repeat(seconds);
            assert_eq!(
                prepared.recognize(&clip).unwrap(),
                plain.recognize(&clip).unwrap()
            );
        }
    }

    #[test]
    fn speaker_cond_detection_and_raii_reset_work_end_to_end() {
        let legacy_dir = tempfile::tempdir().unwrap();
        write_synthetic_gguf(&legacy_dir.path().join("legacy.gguf"), false);
        let legacy = Engine::load_with_threads(legacy_dir.path(), 1).unwrap();
        assert!(!legacy.has_speaker_cond());
        assert!(!legacy.use_post_filter(false));
        assert!(legacy.use_post_filter(true));

        let ts_dir = tempfile::tempdir().unwrap();
        write_synthetic_gguf(&ts_dir.path().join("ts.gguf"), true);
        let ts = Engine::load_with_threads(ts_dir.path(), 1).unwrap();
        assert!(ts.has_speaker_cond());
        assert!(!ts.use_post_filter(false));
        assert!(!ts.use_post_filter(true));

        // Verify C `ore_speaker_use_post_filter` + `has_speaker_cond` match the
        // shared cross-platform conformance fixture across all 4 matrix cells.
        let fixture_path = Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("../conformance/fixtures/voice-lock-policy.jsonl");
        let raw = std::fs::read_to_string(&fixture_path)
            .expect("voice-lock-policy.jsonl conformance fixture must exist");
        let parse_bool = |line: &str, key: &str| -> bool {
            let needle = format!("\"{key}\":");
            let rest = line
                .split_once(&needle)
                .unwrap_or_else(|| panic!("missing `{key}` in `{line}`"))
                .1;
            if rest.starts_with("true") {
                true
            } else if rest.starts_with("false") {
                false
            } else {
                panic!("non-boolean `{key}` in `{line}`");
            }
        };
        let mut policy_rows = 0usize;
        for line in raw.lines().filter(|l| !l.trim().is_empty()) {
            let has_cond = parse_bool(line, "hasSpeakerCond");
            let enabled = parse_bool(line, "voiceLockEnabled");
            let want_native = parse_bool(line, "useNativeCond");
            let want_post = parse_bool(line, "usePostFilter");
            let eng = if has_cond { &ts } else { &legacy };
            assert_eq!(eng.has_speaker_cond() && enabled, want_native);
            assert_eq!(eng.use_post_filter(enabled), want_post);
            policy_rows += 1;
        }
        assert_eq!(policy_rows, 4);

        let clip: Vec<f32> = (0..16_000)
            .map(|i| {
                let t = i as f32 / 16_000.0;
                let env = 0.5 + 0.5 * (2.0 * std::f32::consts::PI * 3.0 * t).sin();
                let carrier = 0.15 * (2.0 * std::f32::consts::PI * 180.0 * t).sin()
                    + 0.10 * (2.0 * std::f32::consts::PI * 430.0 * t).sin()
                    + 0.08 * (2.0 * std::f32::consts::PI * 910.0 * t).cos()
                    + 0.05 * (2.0 * std::f32::consts::PI * 1_750.0 * t).sin();
                env * carrier
            })
            .collect();
        let owner = vec![1.0_f32 / 16.0; ore::SPEAKER_DIM];
        let mut fddt = vec![0.0_f32; 13 * 4];
        fddt[0] = 1.0; // fire token 0 on frame 0 only
        fddt[3] = 1.0;

        // Legacy model ignores speaker_cond and always reports used_speaker_conditioning == false.
        let leg_res = legacy
            .recognize_with_speaker_cond(
                &clip,
                Some(SpeakerConditioning {
                    owner_embedding: &owner,
                    fddt: Some(&fddt),
                    fddt_steps: 13,
                }),
            )
            .unwrap();
        assert!(!leg_res.used_speaker_conditioning);

        // TS model unconditioned baseline: blank ("") and used_speaker_conditioning == false.
        let ts_off_before = ts.recognize(&clip).unwrap();
        assert!(!ts_off_before.used_speaker_conditioning);

        // TS model conditioned run: used_speaker_conditioning == true and FiLM/FDDT changes output.
        let ts_on = ts
            .recognize_with_speaker_cond(
                &clip,
                Some(SpeakerConditioning {
                    owner_embedding: &owner,
                    fddt: Some(&fddt),
                    fddt_steps: 13,
                }),
            )
            .unwrap();
        assert!(ts_on.used_speaker_conditioning);
        assert_ne!(
            ts_on.text, ts_off_before.text,
            "TS-FastConformer FiLM+FDDT conditioning must take effect on conditioned run"
        );

        // RAII reset proof: immediately following unconditioned run matches baseline identically!
        let ts_off_after = ts.recognize(&clip).unwrap();
        assert!(!ts_off_after.used_speaker_conditioning);
        assert_eq!(ts_off_after, ts_off_before);

        // Error-path RAII reset proof: invalid conditioning returns Err and leaves session clean.
        let bad_emb = vec![0.0_f32; 10];
        assert!(ts
            .recognize_with_speaker_cond(
                &clip,
                Some(SpeakerConditioning {
                    owner_embedding: &bad_emb,
                    fddt: None,
                    fddt_steps: 0,
                }),
            )
            .is_err());
        let ts_off_after_err = ts.recognize(&clip).unwrap();
        assert_eq!(ts_off_after_err, ts_off_before);

        // Beam width, token reward, blank bias, and optional .orlm BpeLm FFI lifecycle:
        // verify clean attach, run under beam=4 + mass-preserving LM, and detach.
        let mut orlm = Vec::new();
        orlm.extend_from_slice(b"ORLM");
        orlm.extend_from_slice(&1u16.to_le_bytes()); // version
        orlm.extend_from_slice(&3u16.to_le_bytes()); // order
        orlm.extend_from_slice(&3u16.to_le_bytes()); // vocab
        orlm.extend_from_slice(&5u16.to_le_bytes()); // ext_vocab
        orlm.extend_from_slice(&5u32.to_le_bytes()); // n1
        orlm.extend_from_slice(&0u32.to_le_bytes()); // n2
        orlm.extend_from_slice(&0u32.to_le_bytes()); // n3
        orlm.extend_from_slice(&0u32.to_le_bytes()); // flags
        for _ in 0..5 {
            orlm.extend_from_slice(&0xbc00u16.to_le_bytes()); // -1.0 in f16
            orlm.extend_from_slice(&0x0000u16.to_le_bytes()); // 0.0 bow
            orlm.extend_from_slice(&0u32.to_le_bytes()); // bi_end
        }
        let lm = BpeLm::open_bytes(&orlm).expect("valid synthetic .orlm must load");
        assert!(BpeLm::open_bytes(&orlm[..12]).is_err());
        ts.set_beam_width(4);
        ts.set_token_reward(0.0);
        ts.set_blank_bias(0.0);
        ts.set_bpe_lm(Some(&lm), 0.20, 0.0);
        let beam_lm_res = ts.recognize(&clip).unwrap();
        assert_eq!(beam_lm_res.text, ts_off_before.text);
        ts.set_bpe_lm(None, 0.0, 0.0);
        ts.set_beam_width(1);
    }

    #[test]
    fn orlora_addon_load_switch_refuse_and_unload() {
        let dir = tempfile::tempdir().unwrap();
        write_synthetic_gguf(&dir.path().join("voice.gguf"), false);
        let mut eng = Engine::load_with_threads(dir.path(), 1).unwrap();
        assert!(!eng.has_addon());
        assert!(!eng.addon_enabled());
        let base_hash = eng.base_hash().expect("base model hash");

        // Build a minimal valid ORLORA01 blob (rank=4 on enc layer 0 ff1.l1: 16 -> 32, no CRC flag).
        let build_blob = |hash: [u8; 32], arch: u32| -> Vec<u8> {
            let ds = 192usize; // align64(96 + 40)
            let a_bytes = 4 * 16 * 2; // 128 (64-byte aligned)
            let b_bytes = 32 * 4 * 2; // 256 (64-byte aligned)
            let data_bytes = (a_bytes + b_bytes) as u64;
            let mut buf = vec![0u8; ds + data_bytes as usize];
            buf[0..8].copy_from_slice(b"ORLORA01");
            buf[8..12].copy_from_slice(&1u32.to_le_bytes()); // version
            buf[12..16].copy_from_slice(&0u32.to_le_bytes()); // flags
            buf[16..20].copy_from_slice(&arch.to_le_bytes()); // arch
            buf[20..24].copy_from_slice(&1u32.to_le_bytes()); // F16
            buf[24..28].copy_from_slice(&1u32.to_le_bytes()); // n_entries
            buf[40..72].copy_from_slice(&hash);
            buf[72..80].copy_from_slice(&data_bytes.to_le_bytes());
            // Directory entry: sec=0, layer=0, slot=0 (FF1_UP), rank=4, in=16, out=32, scale=0.25
            buf[96..98].copy_from_slice(&0u16.to_le_bytes());
            buf[98..100].copy_from_slice(&0u16.to_le_bytes());
            buf[100..102].copy_from_slice(&0u16.to_le_bytes());
            buf[102..104].copy_from_slice(&4u16.to_le_bytes());
            buf[104..108].copy_from_slice(&16u32.to_le_bytes());
            buf[108..112].copy_from_slice(&32u32.to_le_bytes());
            buf[112..116].copy_from_slice(&0.25f32.to_le_bytes());
            buf[120..128].copy_from_slice(&0u64.to_le_bytes());
            buf[128..136].copy_from_slice(&(a_bytes as u64).to_le_bytes());
            // Fill A and B with FP16 0.5 (0x3800).
            for chunk in buf[ds..].chunks_exact_mut(2) {
                chunk.copy_from_slice(&0x3800u16.to_le_bytes());
            }
            buf
        };

        // Wrong base hash and wrong arch are refused cleanly while base continues working.
        let mut wrong_hash = base_hash;
        wrong_hash[0] ^= 0xff;
        assert!(eng
            .load_addon_bytes(Some(&build_blob(wrong_hash, 3)))
            .is_err());
        assert!(!eng.has_addon());
        assert!(eng
            .load_addon_bytes(Some(&build_blob(base_hash, 1)))
            .is_err());
        assert!(!eng.has_addon());

        // Valid add-on loads, defaults OFF, switches ON/OFF cleanly, and unloads.
        let valid = build_blob(base_hash, 3);
        let clip = vec![0.05_f32; 8_000];
        let base_out = eng.recognize(&clip).unwrap();

        eng.load_addon_bytes(Some(&valid)).unwrap();
        assert!(eng.has_addon());
        assert!(!eng.addon_enabled());
        assert_eq!(eng.recognize(&clip).unwrap(), base_out);

        eng.set_addon_enabled(true);
        assert!(eng.addon_enabled());
        let _on_out = eng.recognize(&clip).unwrap();

        eng.set_addon_enabled(false);
        assert!(!eng.addon_enabled());
        assert_eq!(eng.recognize(&clip).unwrap(), base_out);

        // Shared session refuses model-level add-on mutation until dropped.
        let sibling = eng.new_session().unwrap();
        assert!(eng.unload_addon().is_err());
        drop(sibling);

        eng.unload_addon().unwrap();
        assert!(!eng.has_addon());
    }

    #[test]
    fn fddt_slicing_aligns_multi_segment_runs_to_80ms_grid() {
        let owner = [0.0_f32; ore::SPEAKER_DIM];
        let mut fddt = Vec::new();
        for t in 0..50 {
            fddt.extend_from_slice(&[t as f32, 0.0, 0.0, 1.0]);
        }
        let cond = SpeakerConditioning {
            owner_embedding: &owner,
            fddt: Some(&fddt),
            fddt_steps: 50,
        };
        let (slice, steps) = slice_fddt_for_run(cond, &(10 * 1_280..25 * 1_280));
        assert_eq!(steps, 15);
        assert_eq!(slice.len(), 60);
        assert_eq!(slice[0], 10.0);
        assert_eq!(slice[(steps - 1) * 4], 24.0);
    }
}
