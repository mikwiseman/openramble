//! Replay `GenerateFixtures --voice-lock core/conformance/fixtures/voice-lock.jsonl`.
use ramble_core::voice_lock::{phrases, VoiceLockDecision, VoiceLockKeepReason};
use serde::Deserialize;

#[derive(Deserialize)]
struct Example {
    signal: Vec<(usize, f32)>,
    times: Vec<(f64, f64)>,
    keep: Vec<bool>,
    ranges: Vec<(usize, usize)>,
    indices: Vec<usize>,
}

#[test]
fn matches_swift_phrase_boundaries_and_retained_words() {
    let source = include_str!("../../conformance/fixtures/voice-lock.jsonl");
    assert!(!source.is_empty());
    for line in source.lines() {
        let example: Example = serde_json::from_str(line).unwrap();
        let samples: Vec<_> = example
            .signal
            .into_iter()
            .flat_map(|(count, level)| std::iter::repeat_n(level, count))
            .collect();
        let decisions: Vec<_> = example
            .keep
            .into_iter()
            .map(|keep| {
                if keep {
                    VoiceLockDecision::Keep(VoiceLockKeepReason::SpeakerMatched)
                } else {
                    VoiceLockDecision::SuppressStranger { score: 0.1 }
                }
            })
            .collect();
        let ranges = phrases::ranges(&samples);
        assert!(ranges.iter().map(|r| (r.start, r.end)).eq(example.ranges));
        assert_eq!(
            phrases::kept_indices(&example.times, &ranges, &decisions),
            example.indices
        );
    }
}
