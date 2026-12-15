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
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Mutex;

#[allow(unsafe_code)]
mod ore;
mod report;
pub use report::{processor_notice, BackendReport};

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
    /// Always false: this model's decoder has no output budget that stops it
    /// before the end of the clip. Kept for the callers that report it.
    pub truncated: bool,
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

    /// Kernel table and thread count active for this speaker embedder.
    pub fn report(&self) -> &BackendReport {
        &self.report
    }

    /// Computes one isolated variable-length 256-dim L2-normalized speaker
    /// embedding (`cmvn_frames = 0`: per-clip utterance CMVN, zero tiling,
    /// exact zero cross-clip context bleed).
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
}

/// A loaded recognizer.
///
/// The session is behind a mutex because two takes must not decode through one
/// session at once. Dictation is inherently one-at-a-time, so the lock is never
/// contended in practice; it exists to make that a compile-time fact rather
/// than a hope.
pub struct Engine {
    recognizer: Mutex<ore::Recognizer>,
    report: BackendReport,
    /// True only when the last `recognize` call ran as a single segment so the
    /// session's cached encoder frames match clip-global word timestamps.
    last_single_run: AtomicBool,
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
        let recognizer = ore::Recognizer::open(&model_path, threads).map_err(EngineError::Load)?;
        let report = BackendReport {
            kernels: recognizer.kernels(),
            threads: recognizer.threads(),
        };
        Ok(Engine {
            recognizer: Mutex::new(recognizer),
            report,
            last_single_run: AtomicBool::new(false),
        })
    }

    /// What the recognizer is actually running on.
    pub fn report(&self) -> &BackendReport {
        &self.report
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

    /// Recognize 16 kHz mono audio.
    ///
    /// Long clips are cut into runs of at most [`MAX_RUN_SAMPLES`].
    pub fn transcribe(&self, samples: &[f32]) -> Result<String, EngineError> {
        self.recognize(samples).map(|recognized| recognized.text)
    }

    /// Recognize 16 kHz mono audio and say where each word lies.
    pub fn recognize(&self, samples: &[f32]) -> Result<Recognized, EngineError> {
        let mut recognizer = self
            .recognizer
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        self.last_single_run.store(false, Ordering::Release);
        let mut whole = Recognized::default();
        let mut texts = Vec::new();
        let segments = runs(samples);
        let is_single = segments.len() == 1;
        for run in segments {
            let offset = clip_ms(run.start);
            let prepared = ramble_audio::prepare_for_engine(&samples[run.clone()]);
            let part = recognized(recognizer.run(&prepared), clip_ms(run.len()))?;
            texts.push(part.text);
            whole.words.extend(part.words.into_iter().map(|word| Word {
                start_ms: word.start_ms + offset,
                end_ms: word.end_ms + offset,
                ..word
            }));
        }
        self.last_single_run.store(is_single, Ordering::Release);
        whole.text = joined(texts);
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
pub const MAX_RUN_SAMPLES: usize = 30 * ramble_audio::ENGINE_SAMPLE_RATE as usize;

/// Where to cut audio into runs of at most [`MAX_RUN_SAMPLES`]: in the middle
/// of the quietest 20 ms frame of the last 5 s before each limit, so a cut
/// lands in a pause whenever the speaker made one.
fn runs(samples: &[f32]) -> Vec<Range<usize>> {
    const FRAME: usize = 320;
    const SEARCH: usize = 5 * 16_000;
    let energy = |at: usize| samples[at..at + FRAME].iter().map(|s| s * s).sum::<f32>();
    let mut runs = Vec::new();
    let mut start = 0;
    while samples.len() - start > MAX_RUN_SAMPLES {
        let limit = start + MAX_RUN_SAMPLES;
        let cut = (limit - SEARCH..=limit - FRAME)
            .step_by(FRAME)
            .min_by(|&a, &b| energy(a).total_cmp(&energy(b)))
            .map_or(limit, |frame| frame + FRAME / 2);
        runs.push(start..cut);
        start = cut;
    }
    runs.push(start..samples.len());
    runs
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
    })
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
    fn a_long_run_is_cut_in_the_last_pause_before_thirty_seconds() {
        // Speech with one 200 ms pause at 27 s and another at 12 s.
        let mut samples = vec![0.3f32; 70 * 16_000];
        for pause in [12 * 16_000, 27 * 16_000] {
            samples[pause..pause + 3_200].fill(0.0);
        }
        let first = runs(&samples)[0].clone();
        assert!(
            (27 * 16_000..27 * 16_000 + 3_200).contains(&first.end),
            "cut at {}",
            first.end
        );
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
}
