//! Conformance replay of Swift-recorded fixtures for `voice_cleaning`,
//! `half_cleaned`, and `chain` (`core/conformance/fixtures/`).
//!
//! Expected outputs in these JSON files were recorded by running
//! `Packages/DictationCore` via `core/conformance/generator`, never written by hand.

use ramble_core::chain::{
    can_start_fresh_english_writing, cleaner_deadline_ms, english_deadline_for_take_ms,
    english_deadline_ms, english_mix_wait_ms, is_in_time, is_whisper_eligible, second_ear_limit_ms,
    should_hear_ahead, should_read_whole, ENGLISH_PATIENCE_MS, ENGLISH_READS_WHOLE_SECS,
    LEADING_EAR_LONGEST_SAMPLES, LONGEST_WHISPER_SAMPLES, WHISPER_PATIENCE_MS,
};
use ramble_core::half_cleaned;
use ramble_core::voice_cleaning::{self, CLEANER_DEADLINE_MS};
use serde::Deserialize;

#[derive(Deserialize)]
#[serde(untagged)]
enum FlexFloat {
    Num(f64),
    Special(String),
}

impl FlexFloat {
    fn to_f32(&self) -> f32 {
        match self {
            FlexFloat::Num(v) => *v as f32,
            FlexFloat::Special(s) => match s.as_str() {
                "NaN" => f32::NAN,
                "Inf" | "+Inf" | "Infinity" => f32::INFINITY,
                "-Inf" | "-Infinity" => f32::NEG_INFINITY,
                other => panic!("unexpected float token: {other}"),
            },
        }
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct VoiceCleaningFixture {
    name: String,
    marks_runs: Option<Vec<Vec<FlexFloat>>>,
    raw_marks: Option<Vec<FlexFloat>>,
    plain_text: String,
    cleaned_text: String,
    plain_likeness: Option<FlexFloat>,
    cleaned_likeness: Option<FlexFloat>,
    voiced_steps: usize,
    other_voice_steps: usize,
    other_voice_share: Option<f64>,
    should_start: bool,
    should_clean: bool,
    is_nearer: bool,
    should_use_cleaned: bool,
}

#[test]
fn voice_cleaning_matches_swift() {
    let fixtures: Vec<VoiceCleaningFixture> = serde_json::from_str(include_str!(
        "../../conformance/fixtures/voice-cleaning.json"
    ))
    .expect("voice-cleaning.json parses");
    assert!(
        fixtures.len() >= 95,
        "voice-cleaning corpus shrank to {}",
        fixtures.len()
    );

    for fx in &fixtures {
        let marks: Vec<f32> = if let Some(raw) = &fx.raw_marks {
            raw.iter().map(FlexFloat::to_f32).collect()
        } else if let Some(runs) = &fx.marks_runs {
            runs.iter()
                .flat_map(|run| {
                    let count = run[0].to_f32() as usize;
                    let row: Vec<f32> = run[1..].iter().map(FlexFloat::to_f32).collect();
                    std::iter::repeat_n(row, count).flatten()
                })
                .collect()
        } else {
            Vec::new()
        };

        let summary = voice_cleaning::summarize(&marks);
        assert_eq!(
            summary.voiced_steps, fx.voiced_steps,
            "{}: voicedSteps",
            fx.name
        );
        assert_eq!(
            summary.other_voice_steps, fx.other_voice_steps,
            "{}: otherVoiceSteps",
            fx.name
        );
        match (summary.other_voice_share(), fx.other_voice_share) {
            (None, None) => {}
            (Some(a), Some(b)) => {
                assert!(
                    (a - b).abs() < 1e-12,
                    "{}: otherVoiceShare rust={a} swift={b}",
                    fx.name
                );
            }
            (a, b) => panic!(
                "{}: otherVoiceShare mismatch rust={a:?} swift={b:?}",
                fx.name
            ),
        }
        assert_eq!(
            voice_cleaning::should_start(&marks),
            fx.should_start,
            "{}: shouldStart",
            fx.name
        );
        assert_eq!(
            summary.should_clean(),
            fx.should_clean,
            "{}: shouldClean",
            fx.name
        );

        let plain_like = fx.plain_likeness.as_ref().map(FlexFloat::to_f32);
        let cleaned_like = fx.cleaned_likeness.as_ref().map(FlexFloat::to_f32);
        assert_eq!(
            voice_cleaning::is_nearer(cleaned_like, plain_like),
            fx.is_nearer,
            "{}: isNearer",
            fx.name
        );
        assert_eq!(
            voice_cleaning::should_use_cleaned_from_marks(
                &marks,
                &fx.plain_text,
                &fx.cleaned_text,
                plain_like,
                cleaned_like,
            ),
            fx.should_use_cleaned,
            "{}: shouldUseCleaned",
            fx.name
        );
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct HalfCleanedFixture {
    name: String,
    recorded: Vec<FlexFloat>,
    cleaned: Vec<FlexFloat>,
    stretch: Option<Vec<i64>>,
    mixed: Option<Vec<FlexFloat>>,
}

#[test]
fn half_cleaned_matches_swift() {
    let fixtures: Vec<HalfCleanedFixture> =
        serde_json::from_str(include_str!("../../conformance/fixtures/half-cleaned.json"))
            .expect("half-cleaned.json parses");
    assert!(
        fixtures.len() >= 50,
        "half-cleaned corpus shrank to {}",
        fixtures.len()
    );

    for fx in &fixtures {
        let rec: Vec<f32> = fx.recorded.iter().map(FlexFloat::to_f32).collect();
        let cln: Vec<f32> = fx.cleaned.iter().map(FlexFloat::to_f32).collect();
        let actual = if let Some(st) = &fx.stretch {
            if st.len() == 2 && st[0] >= 0 && st[1] >= 0 {
                half_cleaned::mix_stretch(&rec, &cln, (st[0] as usize)..(st[1] as usize))
            } else {
                None
            }
        } else {
            half_cleaned::mix(&rec, &cln)
        };

        match (&actual, &fx.mixed) {
            (None, None) => {}
            (Some(got), Some(exp)) => {
                assert_eq!(got.len(), exp.len(), "{}: length", fx.name);
                for (i, (&g, e)) in got.iter().zip(exp.iter()).enumerate() {
                    let ev = e.to_f32();
                    assert!(
                        (g - ev).abs() <= 1e-5,
                        "{}: sample[{i}] rust={g} swift={ev}",
                        fx.name
                    );
                }
            }
            (a, b) => panic!(
                "{}: Option mismatch rust={} swift={}",
                fx.name,
                a.is_some(),
                b.is_some()
            ),
        }
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct ChainSettleFixtures {
    second_ear_limits: Vec<LimitFixture>,
    policy: Vec<PolicyFixture>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct LimitFixture {
    name: String,
    samples: usize,
    limit_ms: u64,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct PolicyFixture {
    name: String,
    kind: String,
    samples: Option<usize>,
    early_has_begun: Option<bool>,
    has_leading_english: Option<bool>,
    asked_ms: Option<u64>,
    waiting_since_ms: Option<u64>,
    patience_ms: Option<u64>,
    cleaner_deadline_ms: Option<u64>,
    is_word_for_word: Option<bool>,
    cleaner_used: Option<bool>,
    is_english: Option<bool>,
    released_ms: Option<u64>,
    now_ms: Option<u64>,
    expected_bool: Option<bool>,
    expected_bool2: Option<bool>,
    expected_int: Option<u64>,
    expected_int2: Option<u64>,
    expected_int3: Option<u64>,
}

#[test]
fn chain_limits_and_policy_match_swift() {
    let fixtures: ChainSettleFixtures =
        serde_json::from_str(include_str!("../../conformance/fixtures/chain-settle.json"))
            .expect("chain-settle.json parses");
    assert!(fixtures.second_ear_limits.len() >= 15);
    assert!(fixtures.policy.len() >= 25);

    for lc in &fixtures.second_ear_limits {
        assert_eq!(
            second_ear_limit_ms(lc.samples),
            lc.limit_ms,
            "{}: second_ear_limit_ms",
            lc.name
        );
    }

    for pc in &fixtures.policy {
        match pc.kind.as_str() {
            "constants" => {
                assert_eq!(Some(CLEANER_DEADLINE_MS), pc.expected_int, "{}", pc.name);
                assert_eq!(Some(ENGLISH_PATIENCE_MS), pc.expected_int2, "{}", pc.name);
                assert_eq!(
                    Some(ENGLISH_READS_WHOLE_SECS.round() as u64),
                    pc.expected_int3,
                    "{}",
                    pc.name
                );
            }
            "v140Constants" => {
                assert_eq!(
                    Some(LEADING_EAR_LONGEST_SAMPLES as u64),
                    pc.expected_int,
                    "{}",
                    pc.name
                );
                assert_eq!(
                    Some(LONGEST_WHISPER_SAMPLES as u64),
                    pc.expected_int2,
                    "{}",
                    pc.name
                );
                assert_eq!(Some(WHISPER_PATIENCE_MS), pc.expected_int3, "{}", pc.name);
            }
            "lengthGate" => {
                let n = pc.samples.unwrap();
                assert_eq!(
                    Some(should_hear_ahead(
                        n,
                        pc.early_has_begun.unwrap(),
                        pc.has_leading_english.unwrap(),
                    )),
                    pc.expected_bool,
                    "{}: should_hear_ahead",
                    pc.name
                );
                assert_eq!(
                    Some(should_read_whole(n)),
                    pc.expected_bool2,
                    "{}: should_read_whole",
                    pc.name
                );
            }
            "englishDeadline" => {
                let asked = pc.asked_ms.unwrap();
                let pat = pc.patience_ms.unwrap();
                let got = if let Some(n) = pc.samples {
                    english_deadline_for_take_ms(
                        asked,
                        pc.waiting_since_ms,
                        n,
                        pat,
                        pc.cleaner_deadline_ms,
                    )
                } else {
                    english_deadline_ms(asked, pat, pc.cleaner_deadline_ms)
                };
                assert_eq!(Some(got), pc.expected_int, "{}: english_deadline", pc.name);
                assert_eq!(
                    Some(english_mix_wait_ms(pat)),
                    pc.expected_int2,
                    "{}: english_mix_wait_ms",
                    pc.name
                );
            }
            "mayLeadRussian" => {
                // Full `may_lead_russian` with text language/is_for/is_mixed is replayed in
                // `ramble-text/tests/conformance.rs`; here we also verify whisper length eligibility.
                let n = pc.samples.unwrap();
                assert_eq!(
                    Some(is_whisper_eligible(n)),
                    pc.expected_bool2,
                    "{}: is_whisper_eligible",
                    pc.name
                );
            }
            "freshWriting" => {
                let ok = can_start_fresh_english_writing(
                    pc.has_leading_english.unwrap(),
                    pc.is_word_for_word.unwrap(),
                    pc.cleaner_used.unwrap(),
                    pc.is_english.unwrap(),
                )
                .is_ok();
                assert_eq!(Some(ok), pc.expected_bool, "{}: freshWriting", pc.name);
            }
            "cleanerDeadline" => {
                let released = pc.released_ms.unwrap();
                let now = pc.now_ms.unwrap();
                let deadline = cleaner_deadline_ms(released);
                assert_eq!(Some(deadline), pc.expected_int, "{}: deadline", pc.name);
                assert_eq!(
                    Some(is_in_time(now, deadline)),
                    pc.expected_bool,
                    "{}: is_in_time",
                    pc.name
                );
            }
            other => panic!("unknown policy kind: {other}"),
        }
    }
}
