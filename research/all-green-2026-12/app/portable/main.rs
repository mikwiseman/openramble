//! Linux-only conformance example, staged alongside an unchanged ramble-core.
mod adapter;

use adapter::Portable;
use ramble_core::voice_lock::{
    VoiceEmbedder, VoiceLockAudioStats, VoiceLockDecision, VoiceLockGate, VoiceLockKeepReason,
    VoiceLockProfile, SAMPLE_RATE,
};
use serde_json::Value;
use std::fs;

const DEVICE: Option<&str> = Some("replay");
const SCORE_TOLERANCE: f32 = 0.02;

// Null hypothesis: attaching a backend to the default Rust similarity method
// is sufficient. Keep the weights fixed and change only the context for masks.
struct Retiled<'a>(&'a Portable<'a>);

impl VoiceEmbedder for Retiled<'_> {
    fn is_available(&self) -> bool {
        self.0.is_available()
    }

    fn embed(&self, samples: &[f32]) -> Option<Vec<f32>> {
        self.0.embed(samples)
    }
}

fn pcm(key: &Value) -> Vec<f32> {
    let name = key.as_str().unwrap();
    assert!(name.bytes().all(|c| c.is_ascii_alphanumeric() || c == b'-'));
    let bytes = fs::read(format!("{name}.f32")).expect("missing pilot audio");
    assert!(!bytes.is_empty() && bytes.len() % 4 == 0);
    let samples: Vec<_> = bytes
        .chunks_exact(4)
        .map(|w| f32::from_le_bytes(w.try_into().unwrap()))
        .collect();
    assert!(samples.iter().all(|v| v.is_finite() && v.abs() <= 1.0));
    samples
}

fn main() {
    // run.sh verifies the staged assets before starting this private process.
    let bytes = fs::read("weight.bin").expect("missing speaker weights");
    assert!(Portable::from_verified(&bytes[..bytes.len() - 1]).is_none());
    let speaker = Portable::from_verified(&bytes).expect("unsupported model layout");
    assert!(speaker.is_available());
    assert!(speaker.embed(&[0.0; 5600]).is_none());
    assert!(speaker.embed(&[0.5; 5599]).is_none());
    let case: Value = serde_json::from_slice(&fs::read("case.json").unwrap()).unwrap();
    let gate = VoiceLockGate::new();
    let mut profiles = Vec::new();
    let mut accepted: Vec<Vec<(Vec<f32>, VoiceLockAudioStats)>> = Vec::new();

    let tones: Vec<_> = (0..192_320)
        .map(|i| {
            let phase = std::f64::consts::TAU * f64::from(i % 80) / 80.0;
            (0.1 * (phase.sin() + (phase * 2.0).sin())) as f32
        })
        .collect();
    let stats = VoiceLockGate::analyze_audio(&tones, SAMPLE_RATE);
    println!(
        "Non-speech control eligible {}, active seconds {:.2}",
        gate.is_clean_enrollment_candidate(&stats),
        stats.voiced_seconds
    );

    for who in 0_usize..3 {
        let mut profile = None;
        let mut learned = Vec::new();
        for key in case["enroll"][who].as_array().unwrap() {
            let samples = pcm(key);
            let stats = VoiceLockGate::analyze_audio(&samples, SAMPLE_RATE);
            if !gate.is_clean_enrollment_candidate(&stats) {
                continue;
            }
            let v = speaker
                .embed(&samples)
                .expect("enrollment inference failed");
            profile = gate.enroll(profile.as_ref(), &v, &stats, DEVICE, "test");
            learned.push((v, stats));
            if profile.as_ref().is_some_and(VoiceLockProfile::is_ready) {
                break;
            }
        }
        let profile = profile.expect("missing profile");
        assert!(profile.is_ready());
        assert!((profile.enrolled_seconds - case["seconds"][who].as_f64().unwrap()).abs() < 1e-6);
        println!(
            "Enrollment {} clips, {:.2} active seconds",
            learned.len(),
            profile.enrolled_seconds
        );
        profiles.push(profile);
        accepted.push(learned);
    }

    // Negative control. A's first accepted clip, then B until ready on the
    // same input. Does acoustic eligibility alone notice the speaker switch?
    let mut mixed = None;
    for (v, stats) in accepted[0].iter().take(1).chain(&accepted[1]) {
        mixed = gate.enroll(mixed.as_ref(), v, stats, DEVICE, "test");
        if mixed.as_ref().is_some_and(VoiceLockProfile::is_ready) {
            break;
        }
    }
    let mixed = mixed.unwrap();
    println!(
        "Mixed enrollment ready {}, clips {}",
        mixed.is_ready(),
        mixed.sample_count
    );

    let query = pcm(&case["query"]);
    let stats = VoiceLockGate::analyze_audio(&query, SAMPLE_RATE);
    println!(
        "Two-speaker query eligible for enrollment {}, active seconds {:.2}",
        gate.is_clean_enrollment_candidate(&stats),
        stats.voiced_seconds
    );
    let mut delta = 0.0_f32;
    let mut decisions = 0;
    let mut disagreements = 0;
    let mut roles = [false; 2];
    let mut mixed_kept = [0; 2];
    let mut swapped = 0;
    let sections = case["sections"].as_array().unwrap();
    // Boundaries are from saved Swift. No ASR, word selection or phrase policy runs.
    for (index, section) in sections
        .iter()
        .map(Some)
        .chain(std::iter::once(None))
        .enumerate()
    {
        let (samples, expected) = match section {
            Some(s) => {
                let b = &s["bounds"];
                let lo = b[0].as_u64().unwrap() as usize;
                let hi = b[1].as_u64().unwrap() as usize;
                (&query[lo..hi], &s["scores"])
            }
            None => (&query[..], &case["whole"]),
        };
        let stats = VoiceLockGate::analyze_audio(samples, SAMPLE_RATE);
        let features = speaker.query(samples).expect("query inference failed");
        if index == 0 {
            let p = &profiles[1].embedding;
            let masked = features.against(p).unwrap();
            let retiled = Retiled(&speaker).similarity(samples, p).unwrap();
            assert!((retiled.whole - masked.whole).abs() < 1e-5);
            let reference = expected[1][1].as_f64().unwrap() as f32;
            println!("First A section with B profile, best-score gap vs Swift. Masked {:.6}, retiled {:.6}",
                     masked.max_sub_window - reference, retiled.max_sub_window - reference);
        }
        assert!(features.against(&[f32::NAN; 256]).is_none());
        assert!(features.against(&[f32::MAX; 256]).is_none());
        assert!(features.against(&[0.0; 256]).is_none());
        assert!(features.against(&[1.0; 255]).is_none());
        let mut keeps = [false; 3];
        for (i, p) in profiles.iter().enumerate() {
            let score = features.against(&p.embedding).expect("invalid score");
            let decision = gate.evaluate(
                &stats,
                Some(score.whole),
                Some(score.max_sub_window),
                DEVICE,
                Some(p),
            );
            assert!(matches!(
                decision,
                VoiceLockDecision::Keep(VoiceLockKeepReason::SpeakerMatched)
                    | VoiceLockDecision::SuppressStranger { .. }
            ));
            for (j, actual) in [score.whole, score.max_sub_window].iter().enumerate() {
                let reference = expected[i][j].as_f64().unwrap() as f32;
                assert!(actual.is_finite() && reference.is_finite());
                delta = delta.max((actual - reference).abs());
            }
            keeps[i] = decision.should_keep();
            if keeps[i] != expected[i][2].as_bool().unwrap() {
                disagreements += 1;
            }
            decisions += 1;
        }
        if let Some(s) = section {
            let role = s["role"].as_u64().unwrap() as usize;
            roles[role] |= keeps[role] && !keeps[1 - role];
            if keeps[0] != keeps[1] {
                swapped += 1;
            }
            if mixed.is_ready() {
                let score = features.against(&mixed.embedding).unwrap();
                let decision = gate.evaluate(
                    &stats,
                    Some(score.whole),
                    Some(score.max_sub_window),
                    DEVICE,
                    Some(&mixed),
                );
                if decision.should_keep() {
                    mixed_kept[role] += 1;
                }
            }
        }
    }
    println!(
        "{} scores, max absolute gap {delta:.6}, {disagreements}/{decisions} decision changes",
        decisions * 2
    );
    println!(
        "A/B swaps changed {swapped}/{} section decisions. Mixed profile kept A/B {:?}",
        sections.len(),
        mixed_kept
    );
    assert_eq!(decisions, 15, "missing reference comparisons");
    assert!(roles.iter().all(|hit| *hit), "no two-way swap");
    assert!(
        delta <= SCORE_TOLERANCE && disagreements == 0,
        "Swift comparison failed"
    );
}
