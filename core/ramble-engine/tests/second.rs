use ramble_engine::{EngineError, SecondReader, SecondWatch};
use std::time::{Duration, Instant};

#[test]
fn neither_reader_accepts_a_short_or_missing_file() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("model.gguf");
    for exists in [false, true] {
        if exists {
            std::fs::write(&path, b"GGUF").unwrap();
        }
        assert!(matches!(
            SecondReader::ear(&path, 1),
            Err(EngineError::Load(_))
        ));
        assert!(matches!(
            SecondReader::scribe(&path, 1),
            Err(EngineError::Load(_))
        ));
    }
}

#[test]
fn a_deadline_can_only_shorten_a_reading() {
    let watch = SecondWatch::default();
    assert!(!watch.stopped());
    watch.finish_by(Instant::now());
    watch.finish_by(Instant::now() + Duration::from_secs(60));
    assert!(watch.stopped());
    let other = SecondWatch::default();
    other.cancel();
    assert!(other.stopped());
}

// Use a real local file or a tiny network from engine/tests/test_second_stream.c.
#[test]
#[ignore = "set OPENRAMBLE_TEST_EAR or OPENRAMBLE_TEST_SCRIBE to a local GGUF"]
fn cancellation_and_stream_state_belong_to_one_take() {
    let mut reader = if let Some(path) = std::env::var_os("OPENRAMBLE_TEST_EAR") {
        SecondReader::ear(path.as_ref(), 2)
    } else {
        let path = std::env::var_os("OPENRAMBLE_TEST_SCRIBE").unwrap();
        SecondReader::scribe(path.as_ref(), 2)
    }
    .unwrap();
    let audio = vec![0.01; 16_000];
    let watch = SecondWatch::default();
    let read = reader.read(&audio, "", &watch).unwrap();
    let cancelled = SecondWatch::default();
    cancelled.cancel();
    assert!(matches!(
        reader.read(&audio, "", &cancelled),
        Err(EngineError::Cancelled)
    ));
    let mut stream = reader.stream(1).unwrap();
    stream.push(&audio, &watch).unwrap();
    assert!(matches!(
        stream.finish("", &cancelled),
        Err(EngineError::Cancelled)
    ));
    let mut next = reader.stream(1).unwrap();
    for part in audio.chunks(1600) {
        next.push(part, &watch).unwrap();
    }
    assert!(next.finish(&read, &watch).unwrap() == read);
    assert!(reader.read(&audio, "", &watch).unwrap() == read);
}

/// A public clip whose English reading ends after just a word boundary.
#[test]
#[ignore = "set OPENRAMBLE_TEST_SCRIBE and OPENRAMBLE_TEST_SCRIBE_BLANK to the model and a word-mark WAV"]
fn a_finished_word_boundary_is_a_usable_empty_answer() {
    let path = std::env::var_os("OPENRAMBLE_TEST_SCRIBE").unwrap();
    let mut reader = SecondReader::scribe(path.as_ref(), 2).unwrap();
    let clip = std::env::var_os("OPENRAMBLE_TEST_SCRIBE_BLANK").unwrap();
    let (samples, rate) = ramble_audio::read_wav(clip.as_ref()).unwrap();
    assert_eq!(rate, 16_000);
    let reading = reader
        .read_scribe(&samples, "", Default::default(), &SecondWatch::default())
        .unwrap();
    assert!(reading.timings.pieces > 0);
    assert_eq!(reading.usable_text(), Some(""));
}
