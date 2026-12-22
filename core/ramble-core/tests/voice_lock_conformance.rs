use ramble_core::voice_lock::{
    choose_reference, device_key, TimedWord, VoiceLockAdaptationCandidate,
    VoiceLockAdaptationRejection, VoiceLockAdaptationTrigger, VoiceLockAudioStats,
    VoiceLockFilterMode, VoiceLockGate, VoiceLockKeepReason, VoiceLockProfile, VoiceLockPrototype,
    VoiceLockPrototypeSlot, VoiceLockWordFilterResult, WordFilterConfig, EMBEDDING_DIMENSION,
};
use serde::Deserialize;
use std::collections::BTreeMap;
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
                prototypes: Vec::new(),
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

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct KnownVoiceFixture {
    #[serde(rename = "enrolledDeviceUID")]
    enrolled_device_uid: Option<String>,
    enrolled_seconds: f64,
    updated_at: String,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct ReferenceFixture {
    name: String,
    profiles: Vec<KnownVoiceFixture>,
    #[serde(rename = "activeDeviceUID")]
    active_device_uid: Option<String>,
    expected_key: Option<String>,
}

#[test]
fn voice_lock_reference_matches_shared_conformance_fixtures() {
    let fixture_path = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("../conformance/fixtures/voice-lock-reference.jsonl");
    let raw = std::fs::read_to_string(&fixture_path)
        .expect("voice-lock-reference.jsonl conformance fixture must exist");
    let mut count = 0usize;
    for line in raw.lines().filter(|l| !l.trim().is_empty()) {
        let case: ReferenceFixture =
            serde_json::from_str(line).expect("valid reference fixture json");
        let known: BTreeMap<String, VoiceLockProfile> = case
            .profiles
            .into_iter()
            .map(|voice| {
                (
                    device_key(voice.enrolled_device_uid.as_deref()).to_owned(),
                    VoiceLockProfile {
                        embedding: vec_at_cosine(1.0, 1),
                        enrolled_seconds: voice.enrolled_seconds,
                        sample_count: 3,
                        enrolled_device_uid: voice.enrolled_device_uid,
                        updated_at: voice.updated_at,
                        prototypes: Vec::new(),
                    },
                )
            })
            .collect();
        let chosen = choose_reference(
            &known,
            case.active_device_uid.as_deref(),
            VoiceLockGate::new().required_enrolled_seconds,
        );
        assert_eq!(
            chosen.map(|voice| device_key(voice.enrolled_device_uid.as_deref())),
            case.expected_key.as_deref(),
            "case `{}` failed",
            case.name
        );
        count += 1;
    }
    assert!(
        count >= 7,
        "expected at least 7 reference cases, ran {count}"
    );
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct ExistingSlotFixture {
    slot: VoiceLockPrototypeSlot,
    cos_anchor: f32,
    axis: usize,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct PrototypeCaseFixture {
    name: String,
    profile_ready: bool,
    enrolled_seconds: f64,
    #[serde(rename = "enrolledDeviceUID")]
    enrolled_device_uid: Option<String>,
    #[serde(rename = "activeDeviceUID")]
    active_device_uid: Option<String>,
    legacy_v1: bool,
    existing_slots: Vec<ExistingSlotFixture>,
    trigger: VoiceLockAdaptationTrigger,
    stats: StatsFixture,
    #[serde(rename = "snrDB")]
    snr_db: Option<f64>,
    cand_cos_anchor: f32,
    cand_axis: usize,
    split_half_cos: f32,
    step_self_similarities: Vec<f32>,
    expected_outcome: String,
    expected_slot: Option<VoiceLockPrototypeSlot>,
    expected_replaced: Option<bool>,
    expected_proto_count: Option<usize>,
    expected_rejection: Option<VoiceLockAdaptationRejection>,
}

fn vec_at_cosine(cos_to_e0: f32, axis: usize) -> Vec<f32> {
    let mut v = vec![0.0_f32; EMBEDDING_DIMENSION];
    let c = cos_to_e0.clamp(-1.0, 1.0);
    v[0] = c;
    v[axis] = (1.0 - c * c).max(0.0).sqrt();
    v
}

#[test]
fn voice_lock_prototypes_match_shared_conformance_fixtures() {
    let fixture_path = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("../conformance/fixtures/voice-lock-prototypes.jsonl");
    let raw = std::fs::read_to_string(&fixture_path)
        .expect("voice-lock-prototypes.jsonl conformance fixture must exist");
    let gate = VoiceLockGate::new();
    let anchor = vec_at_cosine(1.0, 1);

    let mut count = 0usize;
    for line in raw.lines().filter(|l| !l.trim().is_empty()) {
        let tc: PrototypeCaseFixture = serde_json::from_str(line).expect("valid prototype fixture");
        let mut protos = Vec::new();
        if !tc.legacy_v1 {
            protos.push(VoiceLockPrototype {
                slot: VoiceLockPrototypeSlot::AnchorClean,
                embedding: anchor.clone(),
                voiced_seconds: tc.enrolled_seconds,
                rms_dbfs: -22.0,
                snr_db: None,
                immutable: true,
                updated_at: "2026-12-15T00:00:00Z".into(),
            });
            for slot in &tc.existing_slots {
                protos.push(VoiceLockPrototype {
                    slot: slot.slot,
                    embedding: vec_at_cosine(slot.cos_anchor, slot.axis),
                    voiced_seconds: 2.5,
                    rms_dbfs: -34.0,
                    snr_db: Some(15.0),
                    immutable: false,
                    updated_at: "2026-12-15T01:00:00Z".into(),
                });
            }
        }
        let profile = if tc.profile_ready {
            Some(VoiceLockProfile {
                embedding: anchor.clone(),
                enrolled_seconds: tc.enrolled_seconds,
                sample_count: 3,
                enrolled_device_uid: tc.enrolled_device_uid.clone(),
                updated_at: "2026-12-15T00:00:00Z".into(),
                prototypes: protos,
            })
        } else {
            None
        };

        let candidate = VoiceLockAdaptationCandidate {
            embedding: vec_at_cosine(tc.cand_cos_anchor, tc.cand_axis),
            first_half_embedding: vec_at_cosine(1.0, 4),
            second_half_embedding: vec_at_cosine(tc.split_half_cos, 4),
            step_self_similarities: tc.step_self_similarities.clone(),
            stats: VoiceLockAudioStats {
                rms_dbfs: tc.stats.rms_dbfs,
                voicing_ratio: tc.stats.voicing_ratio,
                spectral_flatness: tc.stats.spectral_flatness,
                voiced_seconds: tc.stats.voiced_seconds,
            },
            snr_db: tc.snr_db,
            trigger: tc.trigger,
        };

        let got = gate.admit_prototype(
            profile.as_ref(),
            &candidate,
            tc.active_device_uid.as_deref(),
            "2026-12-19T12:00:00Z",
        );

        match tc.expected_outcome.as_str() {
            "admit" => {
                let outcome = got.unwrap_or_else(|e| {
                    panic!("case `{}` expected admit, got rejection {:?}", tc.name, e)
                });
                assert_eq!(
                    Some(outcome.slot),
                    tc.expected_slot,
                    "case `{}` slot mismatch",
                    tc.name
                );
                assert_eq!(
                    Some(outcome.replaced_existing),
                    tc.expected_replaced,
                    "case `{}` replaced mismatch",
                    tc.name
                );
                assert_eq!(
                    Some(outcome.profile.prototypes.len()),
                    tc.expected_proto_count,
                    "case `{}` prototype count mismatch",
                    tc.name
                );
                // Slot 0 immutable clean anchor invariant must always hold.
                assert_eq!(
                    outcome.profile.prototypes[0].slot,
                    VoiceLockPrototypeSlot::AnchorClean,
                    "case `{}` lost Slot 0 anchor",
                    tc.name
                );
                assert!(
                    outcome.profile.prototypes[0].immutable,
                    "case `{}` Slot 0 must remain immutable",
                    tc.name
                );
                assert_eq!(
                    outcome.profile.prototypes[0].embedding, anchor,
                    "case `{}` Slot 0 anchor embedding drifted",
                    tc.name
                );
            }
            "reject" => {
                let err = got.expect_err(&format!("case `{}` expected reject", tc.name));
                assert_eq!(
                    Some(err),
                    tc.expected_rejection,
                    "case `{}` rejection mismatch",
                    tc.name
                );
            }
            other => panic!("unknown expectedOutcome `{other}` in `{}`", tc.name),
        }
        count += 1;
    }
    assert!(
        count >= 16,
        "expected at least 16 prototype conformance cases, ran {count}"
    );
}

#[test]
fn voice_lock_v1_json_upgrades_cleanly_and_v2_round_trips() {
    let mut emb = vec![0.0_f32; EMBEDDING_DIMENSION];
    emb[0] = 1.0;
    let v1_json = serde_json::json!({
        "embedding": emb,
        "enrolledSeconds": 14.0,
        "sampleCount": 3,
        "enrolledDeviceUID": "BuiltInMic",
        "updatedAt": "2026-12-10T00:00:00Z"
    });
    let profile: VoiceLockProfile =
        serde_json::from_value(v1_json).expect("v1 profile JSON must deserialize");
    assert!(profile.prototypes.is_empty());
    let eff = profile.effective_prototypes();
    assert_eq!(eff.len(), 1);
    assert_eq!(eff[0].slot, VoiceLockPrototypeSlot::AnchorClean);
    assert!(eff[0].immutable);
    assert_eq!(eff[0].embedding, emb);

    // Admit a quietClose prototype and verify v2 JSON round-trips with both prototypes.
    let gate = VoiceLockGate::new();
    let cand = VoiceLockAdaptationCandidate {
        embedding: vec_at_cosine(0.70, 1),
        first_half_embedding: vec_at_cosine(1.0, 4),
        second_half_embedding: vec_at_cosine(0.85, 4),
        step_self_similarities: vec![0.80; 10],
        stats: VoiceLockAudioStats {
            rms_dbfs: -35.0,
            voicing_ratio: 8.0,
            spectral_flatness: 0.08,
            voiced_seconds: 2.5,
        },
        snr_db: Some(15.0),
        trigger: VoiceLockAdaptationTrigger::Automatic,
    };
    let outcome = gate
        .admit_prototype(
            Some(&profile),
            &cand,
            Some("BuiltInMic"),
            "2026-12-19T12:00:00Z",
        )
        .expect("quiet prototype admitted");
    let encoded = serde_json::to_value(&outcome.profile).expect("v2 serializes");
    assert_eq!(encoded["prototypes"].as_array().unwrap().len(), 2);
    assert_eq!(encoded["prototypes"][0]["slot"], "anchorClean");
    assert_eq!(encoded["prototypes"][0]["immutable"], true);
    assert_eq!(encoded["prototypes"][1]["slot"], "quietClose");
    assert_eq!(encoded["prototypes"][1]["immutable"], false);
    assert_eq!(encoded["prototypes"][1]["rmsDBFS"], -35.0);
    assert_eq!(encoded["prototypes"][1]["snrDB"], 15.0);
    let round_trip: VoiceLockProfile = serde_json::from_value(encoded).expect("v2 deserializes");
    assert_eq!(round_trip, outcome.profile);
}
