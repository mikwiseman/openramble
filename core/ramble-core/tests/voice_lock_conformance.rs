use ramble_core::voice_lock::{
    TimedWord, VoiceLockAudioStats, VoiceLockFilterMode, VoiceLockGate, VoiceLockKeepReason,
    VoiceLockProfile, VoiceLockWordFilterResult, WordFilterConfig, EMBEDDING_DIMENSION,
};
use serde::Deserialize;
use std::path::PathBuf;

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct StatsFixture {
    #[serde(rename = "rmsDBFS")]
    rms_dbfs: f64,
    voicing_ratio: f64,
    spectral_flatness: f64,
    voiced_seconds: f64,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct CaseFixture {
    name: String,
    enabled: bool,
    profile_ready: bool,
    enrolled_seconds: f64,
    #[serde(rename = "enrolledDeviceUID")]
    enrolled_device_uid: Option<String>,
    #[serde(rename = "activeDeviceUID")]
    active_device_uid: Option<String>,
    stats: StatsFixture,
    words: Vec<[f64; 2]>,
    whole_similarity: Option<f32>,
    step_similarities: Option<Vec<f32>>,
    expected_kind: String,
    expected_reason: Option<VoiceLockKeepReason>,
    expected_kept: Option<Vec<usize>>,
}

#[test]
fn voice_lock_viterbi_matches_shared_conformance_fixtures() {
    let fixture_path =
        PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../conformance/fixtures/voice-lock.jsonl");
    let raw = std::fs::read_to_string(&fixture_path)
        .expect("voice-lock.jsonl conformance fixture must exist");
    let gate = VoiceLockGate::new();
    let config = WordFilterConfig::default();

    let mut count = 0usize;
    for line in raw.lines().filter(|l| !l.trim().is_empty()) {
        let case: CaseFixture = serde_json::from_str(line).expect("valid fixture json");
        let stats = VoiceLockAudioStats {
            rms_dbfs: case.stats.rms_dbfs,
            voicing_ratio: case.stats.voicing_ratio,
            spectral_flatness: case.stats.spectral_flatness,
            voiced_seconds: case.stats.voiced_seconds,
        };
        let profile = if case.profile_ready {
            let mut emb = vec![0.0_f32; EMBEDDING_DIMENSION];
            emb[0] = 1.0;
            Some(VoiceLockProfile {
                embedding: emb,
                enrolled_seconds: case.enrolled_seconds,
                sample_count: 3,
                enrolled_device_uid: case.enrolled_device_uid.clone(),
                updated_at: "2026-12-15T00:00:00Z".into(),
            })
        } else {
            None
        };
        let words: Vec<TimedWord> = case
            .words
            .iter()
            .map(|&[start_seconds, end_seconds]| TimedWord {
                start_seconds,
                end_seconds,
            })
            .collect();

        let got = gate.viterbi_filter_words(
            case.enabled,
            &stats,
            case.active_device_uid.as_deref(),
            profile.as_ref(),
            &words,
            case.whole_similarity,
            case.step_similarities.as_deref(),
            &config,
        );

        match case.expected_kind.as_str() {
            "passThrough" => {
                let want = case
                    .expected_reason
                    .expect("expectedReason for passThrough");
                assert_eq!(
                    got,
                    VoiceLockWordFilterResult::PassThrough(want),
                    "case `{}` failed",
                    case.name
                );
            }
            "suppressAll" => {
                assert!(
                    matches!(got, VoiceLockWordFilterResult::SuppressAll { .. }),
                    "case `{}` expected SuppressAll, got {:?}",
                    case.name,
                    got
                );
            }
            "keepSubset" => {
                let want = case.expected_kept.expect("expectedKept for keepSubset");
                assert_eq!(
                    got,
                    VoiceLockWordFilterResult::KeepSubset { kept_indices: want },
                    "case `{}` failed",
                    case.name
                );
            }
            other => panic!("unknown expectedKind `{other}` in `{}`", case.name),
        }
        count += 1;
    }
    assert!(
        count >= 19,
        "expected at least 19 voice-lock conformance cases, ran {count}"
    );
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct PolicyFixture {
    name: String,
    has_speaker_cond: bool,
    voice_lock_enabled: bool,
    use_native_cond: bool,
    use_post_filter: bool,
}

#[test]
fn voice_lock_policy_matches_shared_conformance_fixtures() {
    let fixture_path = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("../conformance/fixtures/voice-lock-policy.jsonl");
    let raw = std::fs::read_to_string(&fixture_path)
        .expect("voice-lock-policy.jsonl conformance fixture must exist");
    let mut count = 0usize;
    for line in raw.lines().filter(|l| !l.trim().is_empty()) {
        let case: PolicyFixture = serde_json::from_str(line).expect("valid policy fixture json");
        let got = VoiceLockFilterMode::resolve(case.has_speaker_cond, case.voice_lock_enabled);
        assert_eq!(
            got,
            VoiceLockFilterMode {
                use_native_cond: case.use_native_cond,
                use_post_filter: case.use_post_filter,
            },
            "policy case `{}` failed",
            case.name
        );
        count += 1;
    }
    assert_eq!(count, 4, "expected 4 policy matrix cases, ran {count}");
}
