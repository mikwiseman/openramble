//! Does the recognizer actually recognize?
//!
//! Unit tests can prove the model file is found and that a fallback is
//! announced. They cannot prove that audio goes in and words come out, and that
//! is the only claim this crate really makes.
//!
//! So this test speaks a known sentence, transcribes it, and checks the words
//! came back. It needs the model installed, so it skips on a machine without one
//! rather than failing — an absent 739 MB download is not a defect in this code.

use ramble_engine::Engine;
use ramble_model::{Manifest, ModelState, ModelStore};
use std::path::PathBuf;
use std::process::Command;
use std::sync::OnceLock;

const SHIPPING_MANIFEST: &str =
    include_str!("../../../Packages/LocalASR/Sources/LocalASR/Resources/model-manifest.json");

const SPOKEN: &str = "Checking work without the Internet";

/// `OPENRAMBLE_TEST_MODEL_DIR` (or `OPENRAMBLE_MODEL_DIR`) names a folder
/// holding a `.gguf` directly (a Linux server, CI, or a cached quantization);
/// otherwise the Mac app's store.
fn installed_model() -> Option<PathBuf> {
    for var in ["OPENRAMBLE_TEST_MODEL_DIR", "OPENRAMBLE_MODEL_DIR"] {
        if let Ok(directory) = std::env::var(var) {
            if !directory.trim().is_empty() {
                return Some(PathBuf::from(directory));
            }
        }
    }
    let root = match std::env::var("OPENRAMBLE_SUPPORT_ROOT") {
        Ok(root) => PathBuf::from(root).join("Models"),
        Err(_) => PathBuf::from(std::env::var("HOME").ok()?)
            .join("Library/Application Support/OpenRamble/Models"),
    };
    let store = ModelStore::new(Manifest::parse(SHIPPING_MANIFEST).ok()?, root);
    (store.state() == ModelState::Ready).then(|| store.engine_directory())
}

/// Speech to transcribe: `OPENRAMBLE_TEST_AUDIO` if set, the repository's
/// existing probe if a build left one, otherwise synthesized on macOS the same
/// way the smoke test does. Cached once per test binary so parallel tests do
/// not race on `say`/`afconvert` writing the same file.
fn speech() -> Option<(Vec<f32>, u32)> {
    static CACHED: OnceLock<Option<(Vec<f32>, u32)>> = OnceLock::new();
    CACHED
        .get_or_init(|| {
            if let Ok(path) = std::env::var("OPENRAMBLE_TEST_AUDIO") {
                if !path.trim().is_empty() {
                    return ramble_audio::read_wav(std::path::Path::new(&path)).ok();
                }
            }
            let existing = PathBuf::from(".build-zero-network/probe-en.wav");
            let existing = if existing.exists() {
                existing
            } else {
                PathBuf::from("../../.build-zero-network/probe-en.wav")
            };
            if existing.exists() {
                return ramble_audio::read_wav(&existing).ok();
            }

            if !cfg!(target_os = "macos") {
                return None;
            }
            let directory =
                std::env::temp_dir().join(format!("ramble-engine-speech-{}", std::process::id()));
            std::fs::create_dir_all(&directory).ok()?;
            let aiff = directory.join("probe.aiff");
            let wav = directory.join("probe.wav");
            Command::new("say")
                .args(["-v", "Samantha", "-o"])
                .arg(&aiff)
                .arg(SPOKEN)
                .status()
                .ok()?
                .success()
                .then_some(())?;
            Command::new("afconvert")
                .args(["-f", "WAVE", "-d", "LEI16@16000", "-c", "1"])
                .arg(&aiff)
                .arg(&wav)
                .status()
                .ok()?
                .success()
                .then_some(())?;
            ramble_audio::read_wav(&wav).ok()
        })
        .clone()
}

#[test]
fn spoken_words_come_back_as_text() {
    let Some(model_directory) = installed_model() else {
        eprintln!("no installed model; skipping the recognition check");
        return;
    };
    let Some((samples, rate)) = speech() else {
        eprintln!("no speech to transcribe; skipping the recognition check");
        return;
    };
    let samples = ramble_audio::resample(&samples, rate).expect("resample");

    let engine = Engine::load(&model_directory).expect("the model must load");
    eprintln!("backend: {:?}", engine.report());
    if let Some(notice) = engine.report().notice() {
        eprintln!("notice: {notice}");
    }

    let text = engine
        .transcribe(&samples)
        .expect("recognition must succeed");
    eprintln!("heard: {text:?}");

    let lowered = text.to_lowercase();
    for word in ["checking", "work", "internet"] {
        assert!(
            lowered.contains(word),
            "expected {word:?} in the transcript, got {text:?}"
        );
    }

    engine.shutdown();
}

/// A clip far shorter than the mel front-end's two-frame minimum.
///
/// Without padding this is where NaNs enter the decoder. It must return
/// something — empty text is a fine answer — rather than crashing or hanging.
#[test]
fn a_clip_too_short_to_contain_speech_does_not_poison_the_engine() {
    let Some(model_directory) = installed_model() else {
        eprintln!("no installed model; skipping");
        return;
    };
    let engine = Engine::load(&model_directory).expect("the model must load");
    let text = engine
        .transcribe(&vec![0.0_f32; 200])
        .expect("a short clip must not fail");
    assert!(!text.contains("NaN"), "got {text:?}");
    engine.shutdown();
}

/// Word times are what a server caller reads; the text must not change
/// because they were asked for.
#[test]
fn words_come_back_with_times_inside_the_clip_and_the_same_text() {
    let Some(model_directory) = installed_model() else {
        eprintln!("no installed model; skipping");
        return;
    };
    let Some((samples, rate)) = speech() else {
        eprintln!("no speech to transcribe; skipping");
        return;
    };
    let samples = ramble_audio::resample(&samples, rate).expect("resample");
    let clip_ms = (samples.len() * 1000 / 16_000) as u32;

    let engine = Engine::load(&model_directory).expect("the model must load");
    let recognized = engine
        .recognize(&samples)
        .expect("recognition must succeed");
    assert!(!recognized.truncated);
    assert!(!recognized.words.is_empty(), "no words for {recognized:?}");

    let (mut last_start, mut last_end) = (0, 0);
    for word in &recognized.words {
        assert!(!word.text.is_empty() && word.text.trim() == word.text);
        assert!(word.start_ms <= word.end_ms, "{word:?}");
        assert!(word.end_ms <= clip_ms, "{word:?} beyond {clip_ms} ms");
        assert!(
            word.start_ms >= last_start && word.end_ms >= last_end,
            "{word:?}"
        );
        (last_start, last_end) = (word.start_ms, word.end_ms);
    }

    let joined: Vec<&str> = recognized.words.iter().map(|w| w.text.as_str()).collect();
    assert_eq!(joined.join(" "), recognized.text.trim());
    assert_eq!(
        recognized.text,
        engine
            .transcribe(&samples)
            .expect("recognition must succeed")
    );
    engine.shutdown();
}

#[test]
fn vocabulary_boost_and_span_scoring_work_through_ffi() {
    let Some(model_directory) = installed_model() else {
        eprintln!("no installed model; skipping");
        return;
    };
    let Some((samples, rate)) = speech() else {
        eprintln!("no speech to transcribe; skipping");
        return;
    };
    let samples = ramble_audio::resample(&samples, rate).expect("resample");

    let engine = Engine::load(&model_directory).expect("the model must load");
    engine
        .set_vocabulary(&["OpenRamble", "Qwen", "Claude Code"])
        .expect("setting vocabulary must succeed");
    // Re-setting the identical list is a safe no-op.
    engine
        .set_vocabulary(&["OpenRamble", "Qwen", "Claude Code"])
        .expect("re-setting identical vocabulary must succeed");
    let recognized = engine
        .recognize(&samples)
        .expect("recognition with vocabulary must succeed");
    assert!(
        recognized.text.to_lowercase().contains("internet"),
        "vocabulary must not distort ordinary speech: {:?}",
        recognized.text
    );
    let languages = ["en-US".to_owned(), "ru".to_owned()];
    engine
        .set_languages(&languages)
        .expect("setting languages must succeed");
    let known = engine
        .recognize(&samples)
        .expect("recognition with languages must succeed");
    assert_eq!(
        known.text, recognized.text,
        "the person's languages leave a take of many words alone"
    );
    engine
        .set_languages(&[])
        .expect("clearing the languages must succeed");
    if let Some(first) = recognized.words.first() {
        let matched = engine
            .score_span(&first.text, first.start_ms, first.end_ms)
            .expect("score_span must score recognized word");
        let mismatched = engine
            .score_span("xylophone", first.start_ms, first.end_ms)
            .expect("score_span must score mismatched word");
        assert!(
            matched > mismatched,
            "expected matched ({matched}) > mismatched ({mismatched}) for {:?}",
            first.text
        );
    }
    engine
        .set_vocabulary(&[] as &[&str])
        .expect("clearing vocabulary must succeed");
    engine.shutdown();
}

/// Matches macOS `OreAdapterTests.testNeuralVADDetectsQuietTrailingSpeechAndIgnoresSilence`
/// on the pure-C kernels (macOS, Ubuntu x86, Windows x86):
/// 1. Trailing silence after the cut reports `false`.
/// 2. A quiet `-24 dBFS` trailing speech clip placed 500 ms after main speech
///    with cut at `speech.len() + 6_400` (400 ms after speech ends) reports `true`.
#[test]
fn neural_vad_detects_quiet_trailing_speech_and_ignores_silence() {
    let Some(model_directory) = installed_model() else {
        eprintln!("no installed model; set OPENRAMBLE_TEST_MODEL_DIR to run the live VAD check");
        return;
    };
    let Some((raw_samples, rate)) = speech() else {
        eprintln!("no speech audio; set OPENRAMBLE_TEST_AUDIO to run the live VAD check");
        return;
    };
    let raw = ramble_audio::resample(&raw_samples, rate).expect("resample");
    let raw_peak = raw
        .iter()
        .fold(0.0_f32, |acc, &sample| acc.max(sample.abs()));
    let scale = if raw_peak > 1e-6 {
        0.25 / raw_peak
    } else {
        1.0
    };
    let speech: Vec<f32> = raw
        .iter()
        .take(3 * 16_000)
        .map(|&sample| sample * scale)
        .collect(); // -12 dBFS
    let quiet_word: Vec<f32> = raw
        .iter()
        .take(16_000)
        .map(|&sample| sample * scale * 0.25)
        .collect(); // -24 dBFS

    let engine = Engine::load(&model_directory).expect("the model must load");
    eprintln!("vad backend: {:?}", engine.report());
    if !engine.has_vad() {
        eprintln!("loaded model has no neural VAD head; skipping");
        engine.shutdown();
        return;
    }

    // Speech + 1.0 s trailing silence -> cut 400 ms after speech must report NO speech after cut.
    let cut_sample = speech.len() + 6_400;
    let mut silent_tail = Vec::with_capacity(speech.len() + 16_000);
    silent_tail.extend_from_slice(&speech);
    silent_tail.resize(speech.len() + 16_000, 0.0);

    let probs = engine
        .speech_probabilities(&silent_tail)
        .expect("speech_probabilities must succeed")
        .expect("model with has_vad() must return speech probabilities");
    assert!(
        probs.probabilities.len() > 10,
        "expected > 10 VAD frames, got {}",
        probs.probabilities.len()
    );
    assert_eq!(probs.frame_samples, 1_280);
    assert!(
        probs.threshold > 0.0 && probs.threshold < 1.0,
        "unexpected VAD threshold: {}",
        probs.threshold
    );

    let speech_in_silence = engine
        .has_speech_after(cut_sample, &silent_tail)
        .expect("has_speech_after on silent tail must succeed");
    assert_eq!(
        speech_in_silence,
        Some(false),
        "trailing silence after 400 ms pad must not trigger VAD"
    );

    // Speech + 0.5 s pause + quiet (-24 dBFS) trailing speech + 0.5 s silence
    // -> cut 400 ms after speech (100 ms before quiet_word) MUST detect the quiet trailing speech.
    let mut quiet_tail = Vec::with_capacity(speech.len() + 8_000 + quiet_word.len() + 8_000);
    quiet_tail.extend_from_slice(&speech);
    quiet_tail.resize(speech.len() + 8_000, 0.0);
    quiet_tail.extend_from_slice(&quiet_word);
    quiet_tail.resize(quiet_tail.len() + 8_000, 0.0);

    let speech_in_quiet = engine
        .has_speech_after(cut_sample, &quiet_tail)
        .expect("has_speech_after on quiet tail must succeed");
    eprintln!(
        "vad: kernels={} frames={} frame_samples={} threshold={:.3} speech_samples={} cut_sample={} silent={:?} quiet={:?}",
        engine.report().kernels,
        probs.probabilities.len(),
        probs.frame_samples,
        probs.threshold,
        speech.len(),
        cut_sample,
        speech_in_silence,
        speech_in_quiet
    );
    assert_eq!(
        speech_in_quiet,
        Some(true),
        "-24 dBFS trailing word after cut must be detected by neural VAD"
    );

    engine.shutdown();
}
