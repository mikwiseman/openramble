//! Tests for the Whisper round: pure voicing detector on made-up sounds,
//! state machine transitions, spoken/whispered pair marks, and text decks.

use std::f32::consts::PI;

use ramble_game::mark::{Delivery, RoundKind};
use ramble_game::voicing::{classify_frame, classify_utterance, is_whisper, VoiceState};
use ramble_game::whisper_round::{
    whisper_sets, WhisperEffect, WhisperEvent, WhisperGame, WhisperHint, WhisperPage, WhisperScene,
    WhisperVerdict,
};
use ramble_game::{WHISPER_EN, WHISPER_RU};

// ============================================================================
// Made-up sound generators (Klatt-style voiced vowels, whispers, noise, hum)
// ============================================================================

struct Lcg(u64);
impl Lcg {
    fn next_f32(&mut self) -> f32 {
        self.0 = self
            .0
            .wrapping_mul(6_364_136_223_846_793_005)
            .wrapping_add(1_442_695_040_888_963_407);
        let u = ((self.0 >> 33) as f32) / (u32::MAX as f32 * 0.5);
        u * 2.0 - 1.0
    }
}

struct Biquad {
    b0: f32,
    b1: f32,
    b2: f32,
    a1: f32,
    a2: f32,
    z1: f32,
    z2: f32,
}

impl Biquad {
    fn highpass(fc: f32, fs: f32) -> Self {
        let k = (PI * (fc / fs).clamp(0.0005, 0.45)).tan();
        let k2 = k * k;
        let norm = 1.0 / (1.0 + std::f32::consts::SQRT_2 * k + k2);
        Self {
            b0: norm,
            b1: -2.0 * norm,
            b2: norm,
            a1: 2.0 * (k2 - 1.0) * norm,
            a2: (1.0 - std::f32::consts::SQRT_2 * k + k2) * norm,
            z1: 0.0,
            z2: 0.0,
        }
    }

    fn lowpass(fc: f32, fs: f32) -> Self {
        let k = (PI * (fc / fs).clamp(0.0005, 0.45)).tan();
        let k2 = k * k;
        let norm = 1.0 / (1.0 + std::f32::consts::SQRT_2 * k + k2);
        Self {
            b0: k2 * norm,
            b1: 2.0 * k2 * norm,
            b2: k2 * norm,
            a1: 2.0 * (k2 - 1.0) * norm,
            a2: (1.0 - std::f32::consts::SQRT_2 * k + k2) * norm,
            z1: 0.0,
            z2: 0.0,
        }
    }

    fn resonator(freq: f32, bw: f32, fs: f32) -> Self {
        let r = (-PI * bw / fs).exp();
        let theta = 2.0 * PI * freq / fs;
        let gain = 1.0 - r;
        Self {
            b0: gain,
            b1: 0.0,
            b2: -gain * r,
            a1: -2.0 * r * theta.cos(),
            a2: r * r,
            z1: 0.0,
            z2: 0.0,
        }
    }

    fn tick(&mut self, x: f32) -> f32 {
        let y = self.b0 * x + self.z1;
        self.z1 = self.b1 * x - self.a1 * y + self.z2;
        self.z2 = self.b2 * x - self.a2 * y;
        y
    }
}

fn rms_db(samples: &[f32]) -> f32 {
    let p = samples
        .iter()
        .map(|&s| f64::from(s) * f64::from(s))
        .sum::<f64>()
        / samples.len().max(1) as f64;
    if p > 0.0 {
        (10.0 * p.log10()).max(-120.0) as f32
    } else {
        -120.0
    }
}

fn scale_db(buf: &mut [f32], target_db: f32) {
    let cur = rms_db(buf);
    if cur <= -119.0 {
        return;
    }
    let g = 10.0_f32.powf((target_db - cur) / 20.0);
    for s in buf.iter_mut() {
        *s = (*s * g).clamp(-1.0, 1.0);
    }
}

fn mix_into(dst: &mut [f32], src: &[f32]) {
    for (d, &s) in dst.iter_mut().zip(src) {
        *d = (*d + s).clamp(-1.0, 1.0);
    }
}

fn pink(len: usize, db: f32, seed: u64) -> Vec<f32> {
    let mut rng = Lcg(seed);
    let mut out = vec![0.0_f32; len];
    let (mut b0, mut b1, mut b2) = (0.0_f32, 0.0_f32, 0.0_f32);
    for d in &mut out {
        let w = rng.next_f32();
        b0 = 0.997 * b0 + w * 0.029;
        b1 = 0.985 * b1 + w * 0.032;
        b2 = 0.950 * b2 + w * 0.048;
        *d = b0 + b1 + b2 + w * 0.015;
    }
    scale_db(&mut out, db);
    out
}

fn hum(len: usize, fs: u32, f_mains: f32, db: f32) -> Vec<f32> {
    let mut out = vec![0.0_f32; len];
    for (i, d) in out.iter_mut().enumerate() {
        let t = i as f32 / fs as f32;
        *d = (2.0 * PI * f_mains * t).sin()
            + 0.45 * (2.0 * PI * 2.0 * f_mains * t + 0.4).sin()
            + 0.15 * (2.0 * PI * 3.0 * f_mains * t + 1.1).sin();
    }
    scale_db(&mut out, db);
    out
}

fn voiced_vowel(
    len: usize,
    fs: u32,
    f0_start: f32,
    f0_end: f32,
    breathiness: f32,
    db: f32,
    seed: u64,
) -> Vec<f32> {
    let mut rng = Lcg(seed);
    let fs_f = fs as f32;
    let mut r1 = Biquad::resonator(730.0, 90.0, fs_f);
    let mut r2 = Biquad::resonator(1090.0, 110.0, fs_f);
    let mut r3 = Biquad::resonator(2440.0, 170.0, fs_f);
    let mut out = vec![0.0_f32; len];
    let mut phase = 0.0_f32;
    for (i, d) in out.iter_mut().enumerate() {
        let frac = i as f32 / len.max(1) as f32;
        let f0 = f0_start + (f0_end - f0_start) * frac;
        phase += (f0 * (1.0 + 0.004 * rng.next_f32())) / fs_f;
        if phase >= 1.0 {
            phase -= 1.0;
        }
        let glottal = if phase < 0.40 {
            0.5 * (1.0 - (PI * phase / 0.40).cos())
        } else if phase < 0.56 {
            (0.5 * PI * (phase - 0.40) / 0.16).cos()
        } else {
            0.0
        } - 0.25;
        let src = glottal + rng.next_f32() * breathiness;
        *d = 0.55 * r1.tick(src) + 0.30 * r2.tick(src) + 0.15 * r3.tick(src);
    }
    scale_db(&mut out, db);
    out
}

fn whispered_vowel(len: usize, fs: u32, db: f32, seed: u64) -> Vec<f32> {
    let mut rng = Lcg(seed);
    let fs_f = fs as f32;
    let mut hp = Biquad::highpass(450.0, fs_f);
    let mut r1 = Biquad::resonator(850.0, 150.0, fs_f);
    let mut r2 = Biquad::resonator(1450.0, 180.0, fs_f);
    let mut r3 = Biquad::resonator(2650.0, 260.0, fs_f);
    let mut out = vec![0.0_f32; len];
    for d in &mut out {
        let w = hp.tick(rng.next_f32());
        *d = 0.25 * r1.tick(w) + 0.40 * r2.tick(w) + 0.35 * r3.tick(w) + 0.20 * w;
    }
    scale_db(&mut out, db);
    out
}

fn dark_whisper(len: usize, fs: u32, db: f32, seed: u64) -> Vec<f32> {
    let mut rng = Lcg(seed);
    let fs_f = fs as f32;
    let mut lp = Biquad::lowpass(900.0, fs_f);
    let mut r1 = Biquad::resonator(420.0, 120.0, fs_f);
    let mut r2 = Biquad::resonator(850.0, 150.0, fs_f);
    let mut out = vec![0.0_f32; len];
    for d in &mut out {
        let w = lp.tick(rng.next_f32());
        *d = 0.65 * r1.tick(w) + 0.35 * r2.tick(w);
    }
    scale_db(&mut out, db);
    out
}

// ============================================================================
// 1. Pure voicing function tests on made-up sounds
// ============================================================================

#[test]
fn voicing_detects_wide_range_of_voiced_voices_regardless_of_loudness() {
    let f16 = 16_000;
    for (name, samples, fs) in [
        (
            "male_bass_85hz",
            voiced_vowel(800, f16, 85.0, 85.0, 0.04, -22.0, 1),
            f16,
        ),
        (
            "baritone_125hz",
            voiced_vowel(800, f16, 125.0, 125.0, 0.05, -20.0, 2),
            f16,
        ),
        (
            "alto_215hz",
            voiced_vowel(800, f16, 215.0, 215.0, 0.05, -20.0, 3),
            f16,
        ),
        (
            "soprano_350hz",
            voiced_vowel(800, f16, 350.0, 350.0, 0.04, -20.0, 4),
            f16,
        ),
        (
            "quiet_voiced_-44db",
            voiced_vowel(800, f16, 145.0, 145.0, 0.05, -44.0, 5),
            f16,
        ),
        (
            "breathy_voiced",
            voiced_vowel(800, f16, 165.0, 165.0, 0.24, -26.0, 6),
            f16,
        ),
        (
            "pitch_glide_130_210",
            voiced_vowel(800, f16, 130.0, 210.0, 0.05, -22.0, 7),
            f16,
        ),
        (
            "voiced_48khz",
            voiced_vowel(2400, 48_000, 120.0, 120.0, 0.05, -22.0, 8),
            48_000,
        ),
        (
            "voiced_8khz",
            voiced_vowel(400, 8_000, 220.0, 220.0, 0.05, -22.0, 9),
            8_000,
        ),
    ] {
        let out = classify_frame(&samples, fs);
        assert_eq!(
            out.state,
            VoiceState::Voiced,
            "{name} should be Voiced (got {:?}, voicing={:.3})",
            out.state,
            out.voicing
        );
    }
}

#[test]
fn voicing_detects_whispers_including_loud_dark_and_hum_contaminated() {
    let f16 = 16_000;
    let mut w_50 = whispered_vowel(800, f16, -32.0, 20);
    mix_into(&mut w_50, &hum(800, f16, 50.0, -38.0));
    let mut w_60 = whispered_vowel(800, f16, -32.0, 21);
    mix_into(&mut w_60, &hum(800, f16, 60.0, -34.0));
    let mut w_hvac = whispered_vowel(800, f16, -34.0, 22);
    mix_into(&mut w_hvac, &pink(800, -36.0, 23));

    for (name, samples, fs) in [
        ("normal_whisper", whispered_vowel(800, f16, -36.0, 10), f16),
        (
            "loud_close_whisper_-18db",
            whispered_vowel(800, f16, -18.0, 11),
            f16,
        ),
        (
            "quiet_whisper_-48db",
            whispered_vowel(800, f16, -48.0, 12),
            f16,
        ),
        ("dark_whisper_u", dark_whisper(800, f16, -32.0, 13), f16),
        ("whisper_plus_50hz_hum", w_50, f16),
        ("whisper_plus_60hz_hum", w_60, f16),
        ("whisper_plus_hvac", w_hvac, f16),
        (
            "whisper_48khz",
            whispered_vowel(2400, 48_000, -32.0, 14),
            48_000,
        ),
    ] {
        let out = classify_frame(&samples, fs);
        assert_eq!(
            out.state,
            VoiceState::Whispered,
            "{name} should be Whispered (got {:?}, voicing={:.3})",
            out.state,
            out.voicing
        );
    }
}

#[test]
fn voicing_handles_silence_clicks_hum_and_malformed_inputs_safely() {
    assert_eq!(classify_frame(&[], 16_000).state, VoiceState::Silent);
    assert_eq!(
        classify_frame(&[0.0; 800], 16_000).state,
        VoiceState::Silent
    );
    assert_eq!(classify_frame(&[0.0; 800], 0).state, VoiceState::Silent);
    assert_eq!(
        classify_frame(&[f32::NAN; 800], 16_000).state,
        VoiceState::Silent
    );
    assert_eq!(
        classify_frame(&pink(800, -64.0, 30), 16_000).state,
        VoiceState::Silent
    );
    assert_ne!(
        classify_frame(&hum(800, 16_000, 50.0, -42.0), 16_000).state,
        VoiceState::Voiced
    );
    assert_ne!(
        classify_frame(&hum(800, 16_000, 60.0, -40.0), 16_000).state,
        VoiceState::Voiced
    );

    let mut click = pink(800, -64.0, 31);
    click[300] = 0.7;
    click[301] = -0.6;
    click[302] = 0.3;
    assert_ne!(classify_frame(&click, 16_000).state, VoiceState::Voiced);
}

#[test]
fn utterance_classifier_distinguishes_spoken_whispered_and_leaked_takes() {
    let f16 = 16_000;
    let mut spoken = Vec::new();
    let mut whispered = Vec::new();
    let mut leaked = Vec::new();
    for k in 0..32 {
        let is_pause = k % 8 == 7;
        if is_pause {
            spoken.extend(pink(800, -64.0, 100 + k));
            whispered.extend(pink(800, -64.0, 200 + k));
            leaked.extend(pink(800, -64.0, 300 + k));
        } else {
            spoken.extend(voiced_vowel(800, f16, 140.0, 145.0, 0.05, -22.0, 400 + k));
            whispered.extend(whispered_vowel(800, f16, -34.0, 500 + k));
            if (12..18).contains(&k) {
                leaked.extend(voiced_vowel(800, f16, 155.0, 160.0, 0.06, -26.0, 600 + k));
            } else {
                leaked.extend(whispered_vowel(800, f16, -34.0, 700 + k));
            }
        }
    }

    let u_spoken = classify_utterance(&spoken, f16);
    assert_eq!(u_spoken.state, VoiceState::Voiced);
    assert!(!is_whisper(&spoken, f16));

    let u_whisper = classify_utterance(&whispered, f16);
    assert_eq!(u_whisper.state, VoiceState::Whispered);
    assert!(is_whisper(&whispered, f16));
    assert!(u_whisper.voiced_ratio < 0.08);

    let u_leaked = classify_utterance(&leaked, f16);
    assert_eq!(u_leaked.state, VoiceState::Voiced);
    assert!(!is_whisper(&leaked, f16));
    assert!(u_leaked.max_voiced_run >= 3);
}

// ============================================================================
// 2. Whisper Round state machine & scoring tests
// ============================================================================

fn six_pages() -> Vec<WhisperPage> {
    whisper_sets("en")
        .into_iter()
        .next()
        .expect("en whisper deck")
        .pages
}

fn pass_room(game: &mut WhisperGame) {
    assert_eq!(game.view().scene, WhisperScene::Room);
    for _ in 0..50 {
        let _ = game.step(WhisperEvent::Frame {
            level: -64.0,
            clipped: 0.0,
            voicing: 0.0,
            is_voiced: false,
        });
        if game.view().scene != WhisperScene::Room {
            break;
        }
    }
    assert_eq!(game.view().scene, WhisperScene::Page);
}

#[test]
fn whisper_round_plays_six_paired_takes_and_never_loses_on_missed_asr_words() {
    let pages = six_pages();
    assert_eq!(pages.len(), 6);
    let mut game = WhisperGame::new(pages.clone(), "en".into(), Vec::new());
    pass_room(&mut game);

    let mut kept_marks = Vec::new();
    let mut open_take: Option<usize> = None;

    for take in 0..12 {
        let view = game.view();
        assert_eq!(view.scene, WhisperScene::Page, "take {take}");
        let expected_delivery = if take % 2 == 0 {
            Delivery::Spoken
        } else {
            Delivery::Whispered
        };
        assert_eq!(view.delivery, expected_delivery, "take {take}");
        assert_eq!(view.reeds_asleep, expected_delivery == Delivery::Whispered);

        // Read the page: voiced on spoken takes, unvoiced breathy on whispered takes!
        let mut kept_now = false;
        for step_idx in 0..220 {
            let speaking = step_idx < 75;
            let ev = if speaking {
                if expected_delivery == Delivery::Spoken {
                    WhisperEvent::Frame {
                        level: -22.0,
                        clipped: 0.0,
                        voicing: 0.88,
                        is_voiced: true,
                    }
                } else {
                    // Quiet unvoiced whisper: only ~10 dB over -64 dB room floor!
                    WhisperEvent::Frame {
                        level: -52.0,
                        clipped: 0.0,
                        voicing: 0.14,
                        is_voiced: false,
                    }
                }
            } else {
                WhisperEvent::Frame {
                    level: -64.0,
                    clipped: 0.0,
                    voicing: 0.0,
                    is_voiced: false,
                }
            };
            for eff in game.step(ev) {
                match eff {
                    WhisperEffect::Begin { take: t, .. } => open_take = Some(t),
                    WhisperEffect::Keep { take: t, mark } => {
                        assert_eq!(t, take);
                        open_take = None;
                        kept_marks.push(mark);
                        kept_now = true;
                    }
                    WhisperEffect::Drop { .. } => open_take = None,
                }
            }
            if kept_now {
                break;
            }
        }
        assert!(kept_now, "take {take} did not finish");

        // Recognizer misses ALL words on whispered takes (simulating harsh ASR failure!).
        let recognized = if expected_delivery == Delivery::Spoken {
            Some(pages[take / 2].text.clone())
        } else if take % 4 == 1 {
            Some("completely wrong words".into())
        } else {
            None
        };
        let _ = game.step(WhisperEvent::Written {
            take,
            words: recognized,
        });

        // Advance through Done scene.
        for _ in 0..40 {
            for eff in game.step(WhisperEvent::Frame {
                level: -64.0,
                clipped: 0.0,
                voicing: 0.0,
                is_voiced: false,
            }) {
                if let WhisperEffect::Begin { take: t, .. } = eff {
                    open_take = Some(t);
                }
            }
            if matches!(game.view().scene, WhisperScene::Page | WhisperScene::Over) {
                break;
            }
        }
    }

    assert!(open_take.is_none());
    assert_eq!(game.view().scene, WhisperScene::Over);
    assert_eq!(kept_marks.len(), 12);

    // Every pair shares page_id & pair_id, alternating Spoken and Whispered!
    for pair in 0..6 {
        let spoken = &kept_marks[pair * 2];
        let whispered = &kept_marks[pair * 2 + 1];
        assert_eq!(spoken.round, RoundKind::Whisper);
        assert_eq!(whispered.round, RoundKind::Whisper);
        assert_eq!(spoken.delivery, Delivery::Spoken);
        assert_eq!(whispered.delivery, Delivery::Whispered);
        assert_eq!(spoken.page_id, pages[pair].id);
        assert_eq!(whispered.page_id, pages[pair].id);
        assert_eq!(spoken.pair_id, Some(pages[pair].id.clone()));
        assert_eq!(whispered.pair_id, Some(pages[pair].id.clone()));
        assert!(spoken.file_stem().ends_with(".spoken"));
        assert!(whispered.file_stem().ends_with(".whispered"));
        let json = whispered.to_json();
        assert!(json.contains("\"delivery\":\"whispered\""));
        assert!(json.contains(&format!("\"pair_id\":\"{}\"", pages[pair].id)));
    }

    // CRITICAL: all 6 whispered pages scored Slept even though ASR missed everything!
    let outcome = game.outcome();
    assert_eq!(outcome.slept, 6);
    assert_eq!(outcome.total_pages, 6);
    assert_eq!(outcome.whispered_done, 6);
    for pair in 0..6 {
        let line = &game.view().lines[pair * 2 + 1];
        assert_eq!(line.verdict, WhisperVerdict::Slept);
        assert!(
            line.height >= 0.85,
            "whisper reed height must not collapse on missed ASR"
        );
    }
}

#[test]
fn speaking_aloud_during_whisper_take_wakes_the_goose_and_offers_warm_retry() {
    let mut game = WhisperGame::new(six_pages(), "en".into(), Vec::new());
    pass_room(&mut game);

    // Finish take 0 (spoken aloud) via Next after speaking.
    for _ in 0..40 {
        let _ = game.step(WhisperEvent::Frame {
            level: -22.0,
            clipped: 0.0,
            voicing: 0.9,
            is_voiced: true,
        });
    }
    let _ = game.step(WhisperEvent::Next);
    for _ in 0..40 {
        let _ = game.step(WhisperEvent::Frame {
            level: -64.0,
            clipped: 0.0,
            voicing: 0.0,
            is_voiced: false,
        });
        if game.view().scene == WhisperScene::Page {
            break;
        }
    }
    assert_eq!(game.view().delivery, Delivery::Whispered);
    assert!(game.view().reeds_asleep);

    // Speaking aloud on the whisper take wakes the goose.
    for _ in 0..30 {
        let _ = game.step(WhisperEvent::Frame {
            level: -24.0,
            clipped: 0.0,
            voicing: 0.92,
            is_voiced: true,
        });
    }
    let view = game.view();
    assert!(
        !view.reeds_asleep,
        "speaking aloud must wake the sleeping goose"
    );
    assert_eq!(view.hint, Some(WhisperHint::Woke));

    // Pressing Next on first try retries gently once; on second try if still voiced, records Woke warmly.
    let effects = game.step(WhisperEvent::Next);
    assert!(effects
        .iter()
        .any(|e| matches!(e, WhisperEffect::Drop { take: 1 })));
    for _ in 0..6 {
        let _ = game.step(WhisperEvent::Frame {
            level: -64.0,
            clipped: 0.0,
            voicing: 0.0,
            is_voiced: false,
        });
    }
    // Second try: speak aloud again, then finish.
    for _ in 0..30 {
        let _ = game.step(WhisperEvent::Frame {
            level: -24.0,
            clipped: 0.0,
            voicing: 0.90,
            is_voiced: true,
        });
    }
    let effects = game.step(WhisperEvent::Next);
    assert!(effects
        .iter()
        .any(|e| matches!(e, WhisperEffect::Keep { take: 1, .. })));
    assert_eq!(game.view().lines[1].verdict, WhisperVerdict::Woke);

    // The same heading covers any number of pages that woke the goose.
    assert_eq!(game.outcome().slept, 0);
    let words: serde_json::Value = serde_json::from_str(ramble_game::WORDS).unwrap();
    let title = words["ru"]["whisperEndSome"].as_str().unwrap();
    assert!(!title.contains("почти"), "{title}");
}

/// At a MacBook the room hums at -50 dB, as even as a voice. A real whisper
/// there comes to -47 dB and the page read aloud to -20 dB, so every frame of
/// the whisper is measured as voiced.
#[test]
fn the_hum_of_a_macbook_under_a_whisper_does_not_wake_the_goose() {
    fn frames(game: &mut WhisperGame, count: usize, level: f64) {
        for _ in 0..count {
            let _ = game.step(WhisperEvent::Frame {
                level,
                clipped: 0.0,
                voicing: 0.8,
                is_voiced: true,
            });
        }
    }
    let mut game = WhisperGame::new(six_pages(), "en".into(), Vec::new());
    while game.view().scene == WhisperScene::Room {
        frames(&mut game, 1, -52.0);
    }
    frames(&mut game, 40, -20.0);
    let _ = game.step(WhisperEvent::Next);
    while game.view().scene != WhisperScene::Page {
        frames(&mut game, 1, -52.0);
    }
    assert_eq!(game.view().delivery, Delivery::Whispered);
    frames(&mut game, 60, -47.0);
    assert!(game.view().reeds_asleep, "a whisper must not wake it");
    assert_eq!(game.view().hint, None);

    // A low voice in the same hum still does.
    frames(&mut game, 10, -36.0);
    assert!(!game.view().reeds_asleep);
    assert_eq!(game.view().hint, Some(WhisperHint::Woke));
}

#[test]
fn embedded_whisper_decks_have_twelve_pages_per_language_and_full_alphabet_spread() {
    for (lang, raw, alphabet) in [
        ("en", WHISPER_EN, "abcdefghijklmnopqrstuvwxyz"),
        ("ru", WHISPER_RU, "абвгдеёжзийклмнопрстуфхцчшщъыьэюя"),
    ] {
        assert!(!raw.is_empty());
        let sets = whisper_sets(lang);
        assert_eq!(sets.len(), 2, "{lang}: expected 2 sets of 6 pages");
        let pages: Vec<_> = sets.iter().flat_map(|s| s.pages.iter()).collect();
        assert_eq!(pages.len(), 12, "{lang}: expected 12 pages");
        let combined: String = pages
            .iter()
            .map(|p| p.text.to_lowercase())
            .collect::<Vec<_>>()
            .join(" ");
        for ch in alphabet.chars() {
            assert!(combined.contains(ch), "{lang}: missing letter {ch}");
        }
        for page in pages {
            assert!(!page.text.contains('!'), "{}: exclamation mark", page.id);
        }
    }
    assert!(whisper_sets("de").is_empty());
}

#[test]
fn whisper_game_end_to_end_with_raw_synthetic_pcm_audio_frames() {
    let f16 = 16_000u32;
    let pages = vec![six_pages()[0].clone()];
    let mut game = WhisperGame::new(pages, "en".into(), Vec::new());

    // Measure quiet room using real synthetic room noise frames.
    for k in 0..50u64 {
        let _ = game.step(WhisperEvent::AudioFrame {
            samples: pink(800, -64.0, 1000 + k),
            sample_rate: f16,
        });
        if game.view().scene == WhisperScene::Page {
            break;
        }
    }
    assert_eq!(game.view().scene, WhisperScene::Page);
    assert_eq!(game.view().delivery, Delivery::Spoken);

    // Spoken pass with real synthetic voiced vowels, then silence.
    for k in 0..220u64 {
        let samples = if k < 85 {
            voiced_vowel(800, f16, 135.0, 145.0, 0.05, -22.0, 2000 + k)
        } else {
            pink(800, -64.0, 2500 + k)
        };
        let _ = game.step(WhisperEvent::AudioFrame {
            samples,
            sample_rate: f16,
        });
        if matches!(game.view().scene, WhisperScene::Done { .. }) {
            break;
        }
    }
    assert_eq!(
        game.view().scene,
        WhisperScene::Done {
            verdict: WhisperVerdict::Spoken
        }
    );

    // Advance into whisper pass.
    for k in 0..40u64 {
        let _ = game.step(WhisperEvent::AudioFrame {
            samples: pink(800, -64.0, 3000 + k),
            sample_rate: f16,
        });
        if game.view().scene == WhisperScene::Page {
            break;
        }
    }
    assert_eq!(game.view().delivery, Delivery::Whispered);
    assert!(game.view().reeds_asleep);

    // Whisper pass with real synthetic whispered vowels -> nothing wakes!
    for k in 0..260u64 {
        let samples = if k < 95 {
            whispered_vowel(800, f16, -34.0, 4000 + k)
        } else {
            pink(800, -64.0, 4500 + k)
        };
        let _ = game.step(WhisperEvent::AudioFrame {
            samples,
            sample_rate: f16,
        });
        if matches!(game.view().scene, WhisperScene::Done { .. }) {
            break;
        }
    }
    assert_eq!(
        game.view().scene,
        WhisperScene::Done {
            verdict: WhisperVerdict::Slept
        }
    );
    assert!(game.view().reeds_asleep);
    assert_eq!(game.outcome().slept, 1);
}

#[test]
fn whisper_halt_resume_and_again_preserve_completed_takes() {
    let mut game = WhisperGame::new(six_pages(), "en".into(), Vec::new());
    pass_room(&mut game);

    // Complete take 0 (spoken).
    for _ in 0..80 {
        let _ = game.step(WhisperEvent::Frame {
            level: -22.0,
            clipped: 0.0,
            voicing: 0.9,
            is_voiced: true,
        });
    }
    let _ = game.step(WhisperEvent::Next);
    for _ in 0..40 {
        let _ = game.step(WhisperEvent::Frame {
            level: -64.0,
            clipped: 0.0,
            voicing: 0.0,
            is_voiced: false,
        });
        if game.view().scene == WhisperScene::Page {
            break;
        }
    }
    assert_eq!(game.view().take, 1);

    // Halt drops open whisper take and pauses.
    let effects = game.step(WhisperEvent::Halt);
    assert!(effects
        .iter()
        .any(|e| matches!(e, WhisperEffect::Drop { take: 1 })));
    assert_eq!(game.view().scene, WhisperScene::Paused);
    assert_eq!(game.view().lines.len(), 1);

    // Resume restarts take 1 with the goose asleep.
    let effects = game.step(WhisperEvent::Resume);
    assert!(effects
        .iter()
        .any(|e| matches!(e, WhisperEffect::Begin { take: 1, .. })));
    assert_eq!(game.view().scene, WhisperScene::Page);
    assert!(game.view().reeds_asleep);

    // Again drops and retries take 1 cleanly.
    let effects = game.step(WhisperEvent::Again);
    assert!(effects
        .iter()
        .any(|e| matches!(e, WhisperEffect::Drop { take: 1 })));
    for _ in 0..5 {
        let _ = game.step(WhisperEvent::Frame {
            level: -64.0,
            clipped: 0.0,
            voicing: 0.0,
            is_voiced: false,
        });
    }
    assert_eq!(game.view().scene, WhisperScene::Page);
    assert_eq!(game.view().take, 1);
}

#[test]
fn next_cannot_keep_silence_as_either_half_of_a_pair() {
    let mut game = WhisperGame::new(six_pages(), "en".into(), Vec::new());
    pass_room(&mut game);
    let frame = |level, is_voiced| WhisperEvent::Frame {
        level,
        clipped: 0.0,
        voicing: if is_voiced { 0.9 } else { 0.0 },
        is_voiced,
    };
    for take in 0..2 {
        for level in [-120.0, -64.0, -120.0] {
            for _ in 0..20 {
                game.step(frame(level, false));
            }
            assert_eq!(
                game.step(WhisperEvent::Next),
                [WhisperEffect::Drop { take }]
            );
            assert_eq!(game.view().lines.len(), take);
            assert_eq!(game.outcome().slept, 0);
            assert!(game.view().hint.is_some());
            for _ in 0..3 {
                game.step(frame(-64.0, false));
            }
        }
        for _ in 0..20 {
            game.step(frame(-30.0, take == 0));
        }
        assert!(matches!(game.step(WhisperEvent::Next).as_slice(),
            [WhisperEffect::Keep { take: index, .. }] if *index == take));
        for _ in 0..30 {
            game.step(frame(-64.0, false));
        }
    }
    assert_eq!(game.outcome().slept, 1);
}

#[test]
fn silent_frames_above_a_muted_room_do_not_count_as_a_whisper() {
    let mut game = WhisperGame::new(six_pages(), "en".into(), Vec::new());
    let audio = |sample| WhisperEvent::AudioFrame {
        samples: vec![sample; 800],
        sample_rate: 16_000,
    };
    for _ in 0..42 {
        game.step(audio(0.0));
    }
    for _ in 0..20 {
        game.step(WhisperEvent::Frame {
            level: -20.0,
            clipped: 0.0,
            voicing: 0.9,
            is_voiced: true,
        });
    }
    game.step(WhisperEvent::Next);
    for _ in 0..30 {
        game.step(audio(0.0));
    }
    assert_eq!(game.view().take, 1);
    let quiet = 0.0005;
    assert_eq!(
        classify_frame(&[quiet; 800], 16_000).state,
        VoiceState::Silent
    );
    for _ in 0..30 {
        game.step(audio(quiet));
    }
    assert_eq!(
        game.step(WhisperEvent::Next),
        [WhisperEffect::Drop { take: 1 }]
    );
    assert_eq!(game.outcome().slept, 0);
}

#[test]
fn a_muted_room_cannot_turn_silent_level_frames_into_a_spoken_take() {
    let mut game = WhisperGame::new(six_pages(), "en".into(), Vec::new());
    let frame = |level| WhisperEvent::Frame {
        level,
        clipped: 0.0,
        voicing: 0.0,
        is_voiced: false,
    };
    for _ in 0..42 {
        game.step(frame(-120.0));
    }
    for _ in 0..20 {
        game.step(frame(-66.0));
    }
    assert_eq!(
        game.step(WhisperEvent::Next),
        [WhisperEffect::Drop { take: 0 }]
    );
    assert!(game.view().lines.is_empty());
}

#[test]
fn the_whisper_round_can_end_with_no_sleeps_and_one_word() {
    let pages = six_pages();
    let first = pages[0].text.split_whitespace().next().unwrap().to_owned();
    let mut game = WhisperGame::new(pages, "en".into(), Vec::new());
    pass_room(&mut game);

    // One spoken take and two voiced attempts at each whisper.
    for _ in 0..6 * 3 {
        for _ in 0..30 {
            game.step(WhisperEvent::Frame {
                level: -24.0,
                clipped: 0.0,
                voicing: 0.9,
                is_voiced: true,
            });
        }
        game.step(WhisperEvent::Next);
        for _ in 0..30 {
            game.step(WhisperEvent::Frame {
                level: -64.0,
                clipped: 0.0,
                voicing: 0.0,
                is_voiced: false,
            });
        }
    }
    game.step(WhisperEvent::Written {
        take: 1,
        words: Some(first),
    });
    let outcome = game.outcome();
    assert_eq!(game.view().scene, WhisperScene::Over);
    assert_eq!((outcome.slept, outcome.total_pages), (0, 6));
    assert_eq!(outcome.whisper_words_caught, 1);

    // The title covers every non-perfect score. The bonus has a single template.
    let words: serde_json::Value = serde_json::from_str(ramble_game::WORDS).unwrap();
    let title = words["en"]["whisperEndSome"].as_str().unwrap();
    let bonus = words["en"]["whisperEndCaught"]
        .as_str()
        .unwrap()
        .replace("{n}", &outcome.whisper_words_caught.to_string());
    assert!(bonus.contains('1'));
    assert!(
        !title.contains("most") && !bonus.contains("1 whispered words"),
        "{title} {bonus}"
    );
}
