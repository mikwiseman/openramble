use ramble_core::voice_lock::{
    choose_reference, device_key, TimedWord, VoiceLockAdaptationCandidate,
    VoiceLockAdaptationRejection, VoiceLockAdaptationTrigger, VoiceLockAudioStats,
    VoiceLockEnrollmentRejection, VoiceLockExtraMark, VoiceLockFilterMode, VoiceLockGate,
    VoiceLockKeepReason, VoiceLockPendingMark, VoiceLockProfile, VoiceLockPrototype,
    VoiceLockPrototypeKind, VoiceLockPrototypeSlot, VoiceLockWhisperSigns,
    VoiceLockWordFilterResult, WordFilterConfig, DEFAULT_WHISPERED_HANDICAP, EMBEDDING_DIMENSION,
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
                spoken_voicing_ratio: None,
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
                        spoken_voicing_ratio: None,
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
                kind: VoiceLockPrototypeKind::Spoken,
                handicap: 0.0,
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
                    kind: slot.slot.default_kind(),
                    handicap: slot.slot.default_handicap(),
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
                spoken_voicing_ratio: None,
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

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct MarkStepCaseFixture {
    name: String,
    short_similarities: Vec<f32>,
    long_similarities: Vec<f32>,
    handicaps: Vec<f32>,
    expected_short: f32,
    expected_long: f32,
    expected_index: usize,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct MarkSignsFixture {
    #[serde(rename = "voiceBandDBFS")]
    voice_band_dbfs: f64,
    voicing_ratio: f64,
    #[serde(rename = "breathRiseDB")]
    breath_rise_db: f64,
    #[serde(default)]
    pitch: Option<f64>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct MarkSoundCaseFixture {
    name: String,
    hum: f64,
    breath: f64,
    voice: f64,
    expected: MarkSignsFixture,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct MarkWhisperAudioCaseFixture {
    name: String,
    hum: f64,
    brown: f64,
    breath: f64,
    voice: f64,
    f0: f64,
    jitter: f64,
    fan: f64,
    expected_is_whisper_audio: bool,
    expected_legacy_is_whisper_audio: bool,
    expected_enrollment_rejection: Option<VoiceLockEnrollmentRejection>,
    expected_precheck_reason: Option<VoiceLockKeepReason>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct MarkEnrollChunkFixture {
    stats: StatsFixture,
    signs: Option<MarkSignsFixture>,
    cos_anchor: f32,
    axis: usize,
    /// A whisper of this lesson was refused before.
    #[serde(default)]
    again: bool,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct MarkEnrollCaseFixture {
    name: String,
    spoken_voicing_ratio: Option<f64>,
    mode: VoiceLockExtraMark,
    chunks: Vec<MarkEnrollChunkFixture>,
    expected_outcome: String,
    expected_rejection: Option<VoiceLockEnrollmentRejection>,
    expected_slot: Option<VoiceLockPrototypeSlot>,
    expected_kind: Option<VoiceLockPrototypeKind>,
    expected_handicap: Option<f32>,
    expected_proto_count: Option<usize>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct ViterbiWhisperCaseFixture {
    name: String,
    has_whispered_mark: bool,
    stats: StatsFixture,
    words: Vec<[f64; 2]>,
    whole_similarity: f32,
    step_similarities: Vec<f32>,
    expected_kind: String,
    expected_reason: Option<VoiceLockKeepReason>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct VoiceLockMarksFixtureFile {
    sound_cases: Vec<MarkSoundCaseFixture>,
    whisper_audio_cases: Vec<MarkWhisperAudioCaseFixture>,
    step_cases: Vec<MarkStepCaseFixture>,
    enrollment_cases: Vec<MarkEnrollCaseFixture>,
    viterbi_whisper_cases: Vec<ViterbiWhisperCaseFixture>,
}

/// 3.5 s of synthetic MacBook room audio (60 + 120 Hz hum, brown noise, shaped
/// whisper breath, optional voiced harmonics and fan), matching `GenerateFixtures`.
fn macbook_room_sound(
    hum: f64,
    brown: f64,
    breath: f64,
    voice: f64,
    f0: f64,
    jitter: f64,
    fan: f64,
) -> Vec<f32> {
    let count = 56_000_usize;
    let mut state: u64 = 0x1234_5678_9ABC_DEF0;
    let (mut prev_w, mut b1, mut b2, mut b_hp, mut lp1) = (0.0_f64, 0.0, 0.0, 0.0, 0.0);
    let (mut y1, mut y2, mut f1_1, mut f1_2, mut ph) = (0.0_f64, 0.0, 0.0, 0.0, 0.0);
    let a1_2 = -2.0 * 0.90 * (2.0 * std::f64::consts::PI * 1_800.0 / 16_000.0).cos();
    let a2_2 = 0.90 * 0.90;
    let a1_1 = -2.0 * 0.88 * (2.0 * std::f64::consts::PI * 650.0 / 16_000.0).cos();
    let a2_1 = 0.88 * 0.88;
    let harmonics = [
        (1.0_f64, 1.0_f64),
        (2.0, 0.72),
        (3.0, 0.48),
        (4.0, 0.34),
        (5.0, 0.24),
        (6.0, 0.16),
        (7.0, 0.10),
    ];
    let mut out = Vec::with_capacity(count);
    for i in 0..count {
        state = state
            .wrapping_mul(6_364_136_223_846_793_005)
            .wrapping_add(1_442_695_040_888_963_407);
        let w = ((state >> 33) & 0x7FFF_FFFF) as f64 / f64::from(0x7FFF_FFFF) * 2.0 - 1.0;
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
        let turn = 2.0 * std::f64::consts::PI * (i as f64) / 16_000.0;
        let burst = (turn * 1.5).sin().max(0.0).powi(2);
        let hm = 0.55 * (turn * 60.0).sin() + 0.83 * (turn * 120.0 + 0.7).sin();
        ph += 2.0 * std::f64::consts::PI * f0 * (1.0 + 0.06 * (turn * 0.7).sin() + jitter * w)
            / 16_000.0;
        let folds = if voice == 0.0 {
            0.0
        } else {
            0.5 * harmonics
                .iter()
                .map(|&(k, a)| a * (k * ph).sin())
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

/// 3.5 s of a room: a steady hum at 120 Hz that swells a little, breath in
/// bursts and a voice in the same bursts, as the generator makes it in Swift.
fn room_signal(hum: f64, breath: f64, voice: f64) -> Vec<f32> {
    let mut state: u64 = 0x1234_5678_9ABC_DEF0;
    let mut last = 0.0_f64;
    (0..56_000)
        .map(|i| {
            state = state
                .wrapping_mul(6_364_136_223_846_793_005)
                .wrapping_add(1_442_695_040_888_963_407);
            let white = ((state >> 33) & 0x7FFF_FFFF) as f64 / f64::from(0x7FFF_FFFF) * 2.0 - 1.0;
            let hiss = white - 0.65 * last;
            last = white;
            let turn = 2.0 * std::f64::consts::PI * f64::from(i) / 16_000.0;
            let burst = (turn * 1.3).sin().max(0.0).powi(2);
            let folds =
                (turn * 150.0).sin() + 0.5 * (turn * 300.0).sin() + 0.02 * (turn * 2_100.0).sin();
            (hum * (1.0 + 0.2 * (turn * 0.7).sin()) * (turn * 120.0).sin()
                + (0.0004 + breath * burst) * hiss
                + voice * burst * folds) as f32
        })
        .collect()
}

#[test]
fn voice_lock_marks_match_shared_conformance_fixtures() {
    let fixture_path = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("../conformance/fixtures/voice-lock-marks.json");
    let raw = std::fs::read_to_string(&fixture_path)
        .expect("voice-lock-marks.json conformance fixture must exist");
    let fixture: VoiceLockMarksFixtureFile =
        serde_json::from_str(&raw).expect("valid marks fixture json");
    let gate = VoiceLockGate::new();
    let config = WordFilterConfig::default();
    let anchor = vec_at_cosine(1.0, 1);
    let base_profile = VoiceLockProfile {
        embedding: anchor.clone(),
        enrolled_seconds: 14.0,
        sample_count: 4,
        enrolled_device_uid: Some("mic-a".into()),
        updated_at: "2026-12-15T00:00:00Z".into(),
        prototypes: vec![VoiceLockPrototype {
            slot: VoiceLockPrototypeSlot::AnchorClean,
            kind: VoiceLockPrototypeKind::Spoken,
            handicap: 0.0,
            embedding: anchor,
            voiced_seconds: 14.0,
            rms_dbfs: -22.0,
            snr_db: None,
            immutable: true,
            updated_at: "2026-12-15T00:00:00Z".into(),
        }],
        spoken_voicing_ratio: None,
    };

    assert_eq!(fixture.sound_cases.len(), 4);
    for tc in &fixture.sound_cases {
        let got = VoiceLockGate::whisper_signs(&room_signal(tc.hum, tc.breath, tc.voice), 16_000);
        for (name, got, want) in [
            ("band", got.voice_band_dbfs, tc.expected.voice_band_dbfs),
            ("ratio", got.voicing_ratio, tc.expected.voicing_ratio),
            ("breath", got.breath_rise_db, tc.expected.breath_rise_db),
        ] {
            assert!(
                (got - want).abs() <= 1e-6 * want.abs().max(1.0),
                "sound case `{}` {name}: got {got}, want {want}",
                tc.name
            );
        }
    }

    assert_eq!(fixture.whisper_audio_cases.len(), 8);
    for tc in &fixture.whisper_audio_cases {
        let samples = macbook_room_sound(
            tc.hum, tc.brown, tc.breath, tc.voice, tc.f0, tc.jitter, tc.fan,
        );
        let stats = VoiceLockGate::analyze_audio(&samples, 16_000);
        assert_eq!(
            VoiceLockGate::is_whisper_samples(&samples, 16_000),
            tc.expected_is_whisper_audio,
            "whisper audio case `{}` is_whisper_samples",
            tc.name
        );
        assert_eq!(
            gate.is_whisper_audio(&stats),
            tc.expected_legacy_is_whisper_audio,
            "whisper audio case `{}` legacy is_whisper_audio",
            tc.name
        );
        assert_eq!(
            gate.diagnose_enrollment_samples(&stats, &samples, 16_000),
            tc.expected_enrollment_rejection,
            "whisper audio case `{}` diagnose_enrollment_samples",
            tc.name
        );
        assert_eq!(
            gate.precheck_fail_open(&stats, Some("mic-a"), Some(&base_profile)),
            tc.expected_precheck_reason,
            "whisper audio case `{}` precheck_fail_open",
            tc.name
        );
    }

    assert!(fixture.step_cases.len() >= 7);
    for tc in &fixture.step_cases {
        let (got_s, got_l, got_idx) = VoiceLockGate::select_step_marks(
            &tc.short_similarities,
            &tc.long_similarities,
            &tc.handicaps,
        )
        .unwrap_or_else(|| panic!("step case `{}` returned None", tc.name));
        assert_eq!(got_idx, tc.expected_index, "step case `{}` index", tc.name);
        assert!(
            (got_s - tc.expected_short).abs() < 1e-6,
            "step case `{}` short: got {got_s}, want {}",
            tc.name,
            tc.expected_short
        );
        assert!(
            (got_l - tc.expected_long).abs() < 1e-6,
            "step case `{}` long: got {got_l}, want {}",
            tc.name,
            tc.expected_long
        );
    }

    assert!(fixture.enrollment_cases.len() >= 27);
    for tc in &fixture.enrollment_cases {
        let mut pending: Option<VoiceLockPendingMark> = None;
        let mut completed: Option<VoiceLockProfile> = None;
        let mut rejection: Option<VoiceLockEnrollmentRejection> = None;
        let mut teacher = base_profile.clone();
        teacher.spoken_voicing_ratio = tc.spoken_voicing_ratio;
        for chunk in &tc.chunks {
            let stats = VoiceLockAudioStats {
                rms_dbfs: chunk.stats.rms_dbfs,
                voicing_ratio: chunk.stats.voicing_ratio,
                spectral_flatness: chunk.stats.spectral_flatness,
                voiced_seconds: chunk.stats.voiced_seconds,
            };
            let signs = match &chunk.signs {
                Some(s) => VoiceLockWhisperSigns {
                    voice_band_dbfs: s.voice_band_dbfs,
                    voicing_ratio: s.voicing_ratio,
                    breath_rise_db: s.breath_rise_db,
                    pitch: s.pitch,
                },
                None => (&stats).into(),
            };
            let emb = vec_at_cosine(chunk.cos_anchor, chunk.axis);
            match gate.enroll_extra_mark_checked(
                tc.mode,
                &teacher,
                pending.as_ref(),
                &emb,
                &stats,
                Some(&signs),
                chunk.again,
                tc.mode.required_seconds(),
                "2026-12-19T12:00:00Z",
            ) {
                Ok((p, done)) => {
                    pending = Some(p);
                    completed = done;
                }
                Err(reason) => {
                    rejection = Some(reason);
                    break;
                }
            }
            if completed.is_some() {
                break;
            }
        }
        match tc.expected_outcome.as_str() {
            "reject" => {
                assert_eq!(
                    rejection, tc.expected_rejection,
                    "enrollment case `{}` rejection mismatch",
                    tc.name
                );
            }
            "completed" => {
                let done = completed.unwrap_or_else(|| {
                    panic!(
                        "enrollment case `{}` expected completed, got rejection {:?}",
                        tc.name, rejection
                    )
                });
                let mark = done
                    .mark(tc.mode.slot())
                    .expect("completed profile must carry enrolled mark");
                assert_eq!(Some(mark.slot), tc.expected_slot, "case `{}`", tc.name);
                assert_eq!(Some(mark.kind), tc.expected_kind, "case `{}`", tc.name);
                assert!(
                    (mark.handicap - tc.expected_handicap.unwrap()).abs() < 1e-6,
                    "case `{}` handicap mismatch",
                    tc.name
                );
                assert_eq!(
                    Some(done.prototypes.len()),
                    tc.expected_proto_count,
                    "case `{}` proto count",
                    tc.name
                );
            }
            "accumulating" => {
                assert!(rejection.is_none(), "case `{}` unexpected reject", tc.name);
                assert!(
                    completed.is_none() && pending.is_some(),
                    "case `{}` expected accumulating",
                    tc.name
                );
            }
            other => panic!("unknown expectedOutcome `{other}` in `{}`", tc.name),
        }
    }

    assert!(fixture.viterbi_whisper_cases.len() >= 3);
    for tc in &fixture.viterbi_whisper_cases {
        let profile = if tc.has_whispered_mark {
            base_profile.with_mark(
                VoiceLockPrototype {
                    slot: VoiceLockPrototypeSlot::Whispered,
                    kind: VoiceLockPrototypeKind::Whispered,
                    handicap: DEFAULT_WHISPERED_HANDICAP,
                    embedding: vec_at_cosine(0.25, 2),
                    voiced_seconds: 10.5,
                    rms_dbfs: -42.0,
                    snr_db: None,
                    immutable: false,
                    updated_at: "2026-12-19T12:00:00Z".into(),
                },
                "2026-12-19T12:00:00Z",
            )
        } else {
            base_profile.clone()
        };
        let stats = VoiceLockAudioStats {
            rms_dbfs: tc.stats.rms_dbfs,
            voicing_ratio: tc.stats.voicing_ratio,
            spectral_flatness: tc.stats.spectral_flatness,
            voiced_seconds: tc.stats.voiced_seconds,
        };
        let words: Vec<TimedWord> = tc
            .words
            .iter()
            .map(|&[start_seconds, end_seconds]| TimedWord {
                start_seconds,
                end_seconds,
            })
            .collect();
        let got = gate.viterbi_filter_words(
            true,
            &stats,
            Some("mic-a"),
            Some(&profile),
            &words,
            Some(tc.whole_similarity),
            Some(&tc.step_similarities),
            &config,
        );
        match tc.expected_kind.as_str() {
            "passThrough" => {
                assert_eq!(
                    got,
                    VoiceLockWordFilterResult::PassThrough(tc.expected_reason.unwrap()),
                    "viterbi whisper case `{}`",
                    tc.name
                );
            }
            "suppressAll" => {
                assert!(
                    matches!(got, VoiceLockWordFilterResult::SuppressAll { .. }),
                    "viterbi whisper case `{}` expected SuppressAll, got {:?}",
                    tc.name,
                    got
                );
            }
            other => panic!("unexpected kind `{other}` in `{}`", tc.name),
        }
    }
}

#[test]
fn whispered_mark_json_stays_compatible_with_old_reader_and_removes_cleanly() {
    #[derive(Deserialize)]
    #[serde(rename_all = "camelCase")]
    enum OldSlot {
        AnchorClean,
        QuietClose,
        NoisyRoom,
        AltStyle,
    }
    #[derive(Deserialize)]
    #[serde(rename_all = "camelCase")]
    struct OldPrototype {
        slot: OldSlot,
        embedding: Vec<f32>,
    }
    #[derive(Deserialize)]
    #[serde(rename_all = "camelCase")]
    struct OldProfile {
        embedding: Vec<f32>,
        #[serde(default)]
        prototypes: Vec<OldPrototype>,
    }

    let anchor = vec_at_cosine(1.0, 1);
    let whisper_emb = vec_at_cosine(0.25, 2);
    let lang_emb = vec_at_cosine(0.55, 3);
    let base = VoiceLockProfile {
        embedding: anchor.clone(),
        enrolled_seconds: 14.0,
        sample_count: 4,
        enrolled_device_uid: Some("BuiltInMic".into()),
        updated_at: "2026-12-15T00:00:00Z".into(),
        prototypes: vec![VoiceLockPrototype {
            slot: VoiceLockPrototypeSlot::AnchorClean,
            kind: VoiceLockPrototypeKind::Spoken,
            handicap: 0.0,
            embedding: anchor.clone(),
            voiced_seconds: 14.0,
            rms_dbfs: -22.0,
            snr_db: None,
            immutable: true,
            updated_at: "2026-12-15T00:00:00Z".into(),
        }],
        spoken_voicing_ratio: None,
    };
    let with_both = base
        .with_mark(
            VoiceLockPrototype {
                slot: VoiceLockPrototypeSlot::Whispered,
                kind: VoiceLockPrototypeKind::Whispered,
                handicap: DEFAULT_WHISPERED_HANDICAP,
                embedding: whisper_emb.clone(),
                voiced_seconds: 10.5,
                rms_dbfs: -42.0,
                snr_db: None,
                immutable: false,
                updated_at: "2026-12-19T12:00:00Z".into(),
            },
            "2026-12-19T12:00:00Z",
        )
        .with_mark(
            VoiceLockPrototype {
                slot: VoiceLockPrototypeSlot::AltStyle,
                kind: VoiceLockPrototypeKind::Spoken,
                handicap: 0.0,
                embedding: lang_emb.clone(),
                voiced_seconds: 10.2,
                rms_dbfs: -24.0,
                snr_db: None,
                immutable: false,
                updated_at: "2026-12-19T12:05:00Z".into(),
            },
            "2026-12-19T12:05:00Z",
        );

    let json = serde_json::to_string(&with_both).expect("serializes");
    // Old reader parses without failing and sees only legacy slots (anchorClean + altStyle).
    let old: OldProfile = serde_json::from_str(&json).expect("old reader must not break");
    assert_eq!(old.embedding, anchor);
    assert_eq!(old.prototypes.len(), 2);
    assert!(matches!(old.prototypes[0].slot, OldSlot::AnchorClean));
    assert!(matches!(old.prototypes[1].slot, OldSlot::AltStyle));
    assert_eq!(old.prototypes[1].embedding, lang_emb);

    // New reader round-trips identically with all 3 marks and handicaps intact.
    let round_trip: VoiceLockProfile = serde_json::from_str(&json).expect("new reader round-trips");
    assert_eq!(round_trip, with_both);
    assert!(round_trip.has_whispered_mark());
    assert!(round_trip.has_other_language_mark());
    assert_eq!(
        round_trip.prototype_handicaps(),
        vec![0.0, 0.0, DEFAULT_WHISPERED_HANDICAP]
    );

    // Removing whispered leaves anchor + other language untouched.
    let no_whisper = round_trip.removing_mark(VoiceLockPrototypeSlot::Whispered, "t2");
    assert!(!no_whisper.has_whispered_mark());
    assert!(no_whisper.has_other_language_mark());
    assert_eq!(no_whisper.prototypes.len(), 2);
    assert_eq!(no_whisper.embedding, anchor);

    // Removing anchorClean is a no-op (only full profile deletion forgets the voice).
    assert_eq!(
        no_whisper.removing_mark(VoiceLockPrototypeSlot::AnchorClean, "t3"),
        no_whisper
    );
}

#[test]
fn whisper_mode_matches_shared_conformance_fixtures() {
    use ramble_core::whisper_mode::{
        decide, leader, WhisperModeLanguage, WhisperModeLeader, WhisperModeReason,
        WhisperModeSource, WhisperModeStep,
    };

    #[derive(Deserialize)]
    #[serde(rename_all = "camelCase")]
    struct DecisionCase {
        name: String,
        has_whispered_mark: bool,
        steps: Vec<WhisperModeStep>,
        first_text: String,
        second_text: Option<String>,
        expected_is_whisper_mode: bool,
        expected_source: WhisperModeSource,
        expected_reason: WhisperModeReason,
        expected_text: String,
        expected_margin: f64,
        expected_mean_whispered_long: f64,
        expected_person_steps: usize,
    }

    #[derive(Deserialize)]
    #[serde(rename_all = "camelCase")]
    struct LeaderCase {
        name: String,
        language: WhisperModeLanguage,
        has_english_scribe: bool,
        has_russian_taught_ear: bool,
        has_russian_ear: bool,
        expected_leader: Option<WhisperModeLeader>,
    }

    #[derive(Deserialize)]
    #[serde(rename_all = "camelCase")]
    struct FixtureFile {
        decision_cases: Vec<DecisionCase>,
        leader_cases: Vec<LeaderCase>,
    }

    let path =
        PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../conformance/fixtures/whisper-mode.json");
    let raw = std::fs::read_to_string(&path).expect("whisper-mode.json readable");
    let fixtures: FixtureFile = serde_json::from_str(&raw).expect("whisper-mode.json valid");
    assert_eq!(fixtures.decision_cases.len(), 20);
    assert_eq!(fixtures.leader_cases.len(), 5);

    for dc in &fixtures.decision_cases {
        let got = decide(
            dc.has_whispered_mark,
            &dc.steps,
            &dc.first_text,
            dc.second_text.as_deref(),
        );
        assert_eq!(
            got.is_whisper_mode, dc.expected_is_whisper_mode,
            "{}",
            dc.name
        );
        assert_eq!(got.source, dc.expected_source, "{}", dc.name);
        assert_eq!(got.reason, dc.expected_reason, "{}", dc.name);
        assert_eq!(got.text, dc.expected_text, "{}", dc.name);
        assert!(
            (got.assessment.margin - dc.expected_margin).abs() < 1e-6,
            "{}: margin got {} expected {}",
            dc.name,
            got.assessment.margin,
            dc.expected_margin
        );
        assert!(
            (got.assessment.mean_whispered_long - dc.expected_mean_whispered_long).abs() < 1e-6,
            "{}: mean_whispered_long got {} expected {}",
            dc.name,
            got.assessment.mean_whispered_long,
            dc.expected_mean_whispered_long
        );
        assert_eq!(
            got.assessment.person_steps, dc.expected_person_steps,
            "{}",
            dc.name
        );
    }

    for lc in &fixtures.leader_cases {
        let got = leader(
            lc.language,
            lc.has_english_scribe,
            lc.has_russian_taught_ear,
            lc.has_russian_ear,
        );
        assert_eq!(got, lc.expected_leader, "{}", lc.name);
    }
}
