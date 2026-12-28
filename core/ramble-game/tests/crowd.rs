//! Tests for the background noise mixer (`ramble_game::crowd`).
//!
//! Note: `ramble-game/Cargo.toml` sets `[lints.rust] unsafe_code = "forbid"`,
//! which prevents implementing `unsafe trait GlobalAlloc` inside this test
//! target without modifying `Cargo.toml`. Zero-allocation behaviour of `fill`
//! is verified separately with an external counting allocator and documented in
//! `RESULT.md`.

use std::f64::consts::TAU;
use std::hint::black_box;
use std::time::Instant;

use ramble_game::crowd::Crowd;
use ramble_game::Guest;

const LOOP_RATE: u32 = 24_000;
const OUT_RATE: u32 = 48_000;
const OLD_SHARE: f64 = 0.45;
const TARGET_DB: f64 = -17.0;

/// Shares matching `web/voices/game/rules.js`: newest guest at 1, earlier ones
/// at 0.45, normalized so sum(share^2) == 1.
fn rule_shares(guests: &[Guest]) -> Vec<(Guest, f64)> {
    let raw: Vec<f64> = (0..guests.len())
        .map(|turn| {
            if turn + 1 == guests.len() {
                1.0
            } else {
                OLD_SHARE
            }
        })
        .collect();
    let whole = raw.iter().map(|s| s * s).sum::<f64>().sqrt();
    guests
        .iter()
        .copied()
        .zip(raw)
        .map(|(guest, share)| (guest, share / whole))
        .collect()
}

fn rms_db(samples: &[f32]) -> f64 {
    let power = samples
        .iter()
        .map(|&s| {
            let x = f64::from(s);
            x * x
        })
        .sum::<f64>()
        / samples.len() as f64;
    if power > 0.0 {
        (10.0 * power.log10()).max(-120.0)
    } else {
        -120.0
    }
}

fn max_jump(samples: &[f32]) -> f32 {
    samples
        .windows(2)
        .map(|pair| (pair[1] - pair[0]).abs())
        .fold(0.0_f32, f32::max)
}

/// Seamless periodic loop made of harmonics whose cycles divide `seconds`,
/// scaled to `target_db` RMS. Non-zero phase at t = 0 tests seam handling even
/// when the waveform crosses the boundary far from zero.
fn harmonic_loop(rate: u32, seconds: usize, base_hz: f64, phase: f64, target_db: f64) -> Vec<f32> {
    let len = rate as usize * seconds;
    let mut buf = Vec::with_capacity(len);
    for i in 0..len {
        let t = i as f64 / f64::from(rate);
        let value = 0.55 * (TAU * base_hz * t + phase).cos()
            + 0.30 * (TAU * (base_hz * 2.0) * t + phase * 1.7).sin()
            + 0.15 * (TAU * (base_hz * 3.0) * t + phase * 0.6).cos();
        buf.push(value as f32);
    }
    scale_to_db(&mut buf, target_db);
    buf
}

/// Periodic bandlimited multi-sine loop using distinct integer frequencies per
/// guest so any subset of the five guests is mutually orthogonal over the loop.
fn orthogonal_loops(rate: u32, seconds: usize, target_db: f64) -> [Vec<f32>; 5] {
    let sets: [[f64; 4]; 5] = [
        [131.0, 293.0, 619.0, 1451.0],
        [157.0, 353.0, 739.0, 1697.0],
        [191.0, 419.0, 881.0, 1973.0],
        [223.0, 487.0, 1013.0, 2267.0],
        [263.0, 563.0, 1171.0, 2591.0],
    ];
    std::array::from_fn(|idx| {
        let len = rate as usize * seconds;
        let freqs = sets[idx];
        let mut buf = Vec::with_capacity(len);
        for i in 0..len {
            let t = i as f64 / f64::from(rate);
            let mut sum = 0.0_f64;
            for (k, &hz) in freqs.iter().enumerate() {
                let amp = 1.0 / (k as f64 + 1.0);
                let phi = (idx * 7 + k * 3) as f64 * 0.41;
                sum += amp * (TAU * hz * t + phi).cos();
            }
            buf.push(sum as f32);
        }
        scale_to_db(&mut buf, target_db);
        buf
    })
}

fn scale_to_db(buf: &mut [f32], target_db: f64) {
    let current = rms_db(buf);
    let gain = 10.0_f64.powf((target_db - current) / 20.0) as f32;
    for sample in buf.iter_mut() {
        *sample *= gain;
    }
}

fn render_chunked(crowd: &mut Crowd, total: usize, block: usize) -> Vec<f32> {
    let mut out = vec![0.0_f32; total];
    let mut offset = 0;
    while offset < total {
        let end = (offset + block).min(total);
        crowd.fill(&mut out[offset..end]);
        offset = end;
    }
    out
}

/// 1. No jump larger than the sound itself has, at the seam and at every change.
#[test]
fn no_jump_larger_than_the_sound_at_seam_and_changes() {
    for out_rate in [24_000_u32, 44_100, 48_000] {
        // Non-zero phase at t = 0 so a zero-padded resampler would click at the seam.
        let loop_2s = harmonic_loop(LOOP_RATE, 2, 220.0, 0.25, TARGET_DB);

        // Measure the steady signal's own maximum sample-to-sample jump across
        // three full loop wraps (including every seam).
        let mut steady = Crowd::new(out_rate);
        steady.lend(Guest::Radio, loop_2s.clone(), LOOP_RATE);
        steady.volume(1.0, 0.0);
        steady.guests(&[(Guest::Radio, 1.0)], 0.0);
        let one_loop = out_rate as usize * 2;
        let full = render_chunked(&mut steady, one_loop * 3, 480);

        // Split 6 s into 12 half-second chunks (>100 cycles of 220 Hz each). At
        // most 3 chunks can hold a seam wrap, so the minimum chunk max-jump is
        // guaranteed to be a seam-free interior measurement of the sound itself.
        let interior_jump = full
            .chunks_exact(one_loop / 4)
            .map(max_jump)
            .fold(f32::INFINITY, f32::min);
        let whole_jump = max_jump(&full);
        assert!(
            whole_jump <= interior_jump * 1.005,
            "rate={out_rate}: seam jump {whole_jump} exceeded seam-free interior {interior_jump}"
        );

        // Single-guest volume changes (including mid-move reversal and 0.3 s halt):
        // must never jump more than the steady loop itself.
        let mut vol_crowd = Crowd::new(out_rate);
        vol_crowd.lend(Guest::Radio, loop_2s.clone(), LOOP_RATE);
        vol_crowd.guests(&[(Guest::Radio, 1.0)], 0.5);
        let mut vol_stream = Vec::new();
        let mut push_vol = |c: &mut Crowd, seconds: f64| {
            let n = (seconds * f64::from(out_rate)).round() as usize;
            let start = vol_stream.len();
            vol_stream.resize(start + n, 0.0);
            c.fill(&mut vol_stream[start..]);
        };
        vol_crowd.volume(1.0, 0.5);
        push_vol(&mut vol_crowd, 0.2);
        vol_crowd.volume(0.3, 0.3);
        push_vol(&mut vol_crowd, 0.1);
        vol_crowd.volume(1.0, 0.25);
        push_vol(&mut vol_crowd, 0.6);
        vol_crowd.volume(0.0, 0.3);
        push_vol(&mut vol_crowd, 0.4);
        vol_crowd.volume(1.0, 0.3);
        push_vol(&mut vol_crowd, 0.5);
        let vol_jump = max_jump(&vol_stream);
        assert!(
            vol_jump <= interior_jump * 1.01,
            "rate={out_rate}: volume-change jump {vol_jump} exceeded sound jump {interior_jump}"
        );

        // Multi-guest changes: entering, mid-move interruption, removing, and
        // bringing a guest back mid-fade-out.
        let loops = orthogonal_loops(LOOP_RATE, 2, TARGET_DB);
        let mut crowd = Crowd::new(out_rate);
        for (guest, data) in Guest::ALL.into_iter().zip(&loops) {
            crowd.lend(guest, data.clone(), LOOP_RATE);
        }

        let mut stream = Vec::new();
        let mut change_points = Vec::new();
        let run = |stream: &mut Vec<f32>, c: &mut Crowd, seconds: f64| {
            let n = (seconds * f64::from(out_rate)).round() as usize;
            let start = stream.len();
            stream.resize(start + n, 0.0);
            c.fill(&mut stream[start..]);
        };

        // Fade in Radio + volume.
        crowd.volume(1.0, 0.5);
        crowd.guests(&rule_shares(&[Guest::Radio]), 0.5);
        run(&mut stream, &mut crowd, 0.2);

        // Interrupt mid-ramp: add Cafe and change volume target.
        change_points.push(stream.len());
        crowd.volume(0.6, 0.3);
        crowd.guests(&rule_shares(&[Guest::Radio, Guest::Cafe]), 0.5);
        run(&mut stream, &mut crowd, 0.15);

        // Interrupt again mid-ramp: add Neighbours, ramp volume back up.
        change_points.push(stream.len());
        crowd.volume(1.0, 0.25);
        crowd.guests(
            &rule_shares(&[Guest::Radio, Guest::Cafe, Guest::Neighbours]),
            0.5,
        );
        run(&mut stream, &mut crowd, 0.6);

        // Remove Cafe (starts fading out), then bring Cafe back mid-fade-out.
        change_points.push(stream.len());
        crowd.guests(&rule_shares(&[Guest::Radio, Guest::Neighbours]), 0.5);
        run(&mut stream, &mut crowd, 0.15);
        change_points.push(stream.len());
        crowd.guests(
            &rule_shares(&[
                Guest::Radio,
                Guest::Cafe,
                Guest::Neighbours,
                Guest::Band,
                Guest::Goose,
            ]),
            0.5,
        );
        // Ramp completes after 0.5 s; keep 2.0 s of steady 5-guest sound afterwards
        // with the exact same phase alignment as the reference sound itself.
        run(&mut stream, &mut crowd, 0.5);
        let steady_start = stream.len();
        run(&mut stream, &mut crowd, 2.0);
        let steady_end = stream.len();

        // Halt-style mute over 0.3 s, then resume.
        change_points.push(stream.len());
        crowd.volume(0.0, 0.3);
        run(&mut stream, &mut crowd, 0.4);
        change_points.push(stream.len());
        crowd.volume(1.0, 0.3);
        run(&mut stream, &mut crowd, 0.5);

        let steady_jump = max_jump(&stream[steady_start..steady_end]);
        for &at in &change_points {
            let lo = at.saturating_sub(32);
            let hi = (at + 32).min(stream.len());
            let at_change = max_jump(&stream[lo..hi]);
            assert!(
                at_change <= steady_jump,
                "rate={out_rate} at {at}: change jump {at_change} exceeded steady sound jump {steady_jump}"
            );
        }
        let overall_jump = max_jump(&stream);
        assert!(
            overall_jump <= steady_jump * 1.02,
            "rate={out_rate}: overall jump {overall_jump} exceeded steady sound jump {steady_jump}"
        );
        assert!(
            stream.iter().all(|s| s.is_finite() && s.abs() <= 1.0),
            "rate={out_rate}: output exceeded 1.0"
        );
    }
}

/// 2. The loudness of five guests together is that of one, within 1 dB.
#[test]
fn five_guests_match_loudness_of_one_within_one_db() {
    let loops = orthogonal_loops(LOOP_RATE, 4, TARGET_DB);

    for volume in [1.0_f64, 0.5] {
        let mut one = Crowd::new(OUT_RATE);
        one.lend(Guest::Radio, loops[0].clone(), LOOP_RATE);
        one.volume(volume, 0.0);
        one.guests(&rule_shares(&[Guest::Radio]), 0.0);
        let one_samples = render_chunked(&mut one, OUT_RATE as usize * 4, 480);
        let one_db = rms_db(&one_samples);

        let mut five = Crowd::new(OUT_RATE);
        for (guest, data) in Guest::ALL.into_iter().zip(&loops) {
            five.lend(guest, data.clone(), LOOP_RATE);
        }
        five.volume(volume, 0.0);
        five.guests(&rule_shares(&Guest::ALL), 0.0);
        let five_samples = render_chunked(&mut five, OUT_RATE as usize * 4, 480);
        let five_db = rms_db(&five_samples);

        let diff = (five_db - one_db).abs();
        assert!(
            diff < 1.0,
            "volume={volume}: one={one_db:.2} dB, five={five_db:.2} dB (diff={diff:.2} dB)"
        );
        assert!(
            (one.played() - one_db).abs() < 0.5,
            "played() should track one-guest loudness: {} vs {one_db}",
            one.played()
        );
        assert!(
            (five.played() - five_db).abs() < 0.8,
            "played() should track five-guest loudness: {} vs {five_db}",
            five.played()
        );
    }
}

/// 3. Blocks of 1, 7, 480 and 4096 samples give the same sound.
#[test]
fn block_sizes_give_the_same_sound() {
    let loops = orthogonal_loops(LOOP_RATE, 2, TARGET_DB);

    let run_scenario = |block: usize| -> (Vec<f32>, f64, [f32; 5]) {
        let mut crowd = Crowd::new(OUT_RATE);
        for (guest, data) in Guest::ALL.into_iter().zip(&loops) {
            crowd.lend(guest, data.clone(), LOOP_RATE);
        }
        let mut out = Vec::new();
        let mut fill_exact = |c: &mut Crowd, count: usize| {
            let mut left = count;
            let mut tmp = vec![0.0_f32; block];
            while left > 0 {
                let take = left.min(block);
                c.fill(&mut tmp[..take]);
                out.extend_from_slice(&tmp[..take]);
                left -= take;
            }
        };

        crowd.volume(0.8, 0.2);
        crowd.guests(&rule_shares(&[Guest::Radio]), 0.25);
        fill_exact(&mut crowd, 6_000);

        // Mid-ramp change in both volume and guests.
        crowd.volume(1.0, 0.15);
        crowd.guests(&rule_shares(&[Guest::Radio, Guest::Cafe, Guest::Band]), 0.3);
        fill_exact(&mut crowd, 18_000);

        // Fade to all five guests and let them run.
        crowd.guests(&rule_shares(&Guest::ALL), 0.2);
        fill_exact(&mut crowd, 24_000);

        let louds = Guest::ALL.map(|g| crowd.loud(g));
        (out, crowd.played(), louds)
    };

    let (reference, ref_played, ref_louds) = run_scenario(1);
    for block in [7_usize, 480, 4096] {
        let (actual, played, louds) = run_scenario(block);
        assert_eq!(actual, reference, "block size {block} diverged from 1");
        assert!(
            (played - ref_played).abs() < 1e-9,
            "block size {block}: played {played} vs {ref_played}"
        );
        for (g, (&a, &r)) in Guest::ALL.into_iter().zip(louds.iter().zip(&ref_louds)) {
            assert!(
                (a - r).abs() < 1e-6,
                "block size {block} guest {g:?}: loud {a} vs {r}"
            );
        }
    }
}

/// 4. The sum never exceeds 1.0 and bends smoothly instead of clipping hard.
#[test]
fn sum_never_exceeds_one_and_bends_smoothly() {
    // Five identical full-scale ramps so linear sum reaches > 2.0 at volume 1.0.
    let len = OUT_RATE as usize;
    let ramp: Vec<f32> = (0..len)
        .map(|i| (i as f32 / (len - 1) as f32) * 0.98)
        .collect();
    let mut crowd = Crowd::new(OUT_RATE);
    for guest in Guest::ALL {
        crowd.lend(guest, ramp.clone(), OUT_RATE);
    }
    crowd.volume(1.0, 0.0);
    crowd.guests(&rule_shares(&Guest::ALL), 0.0);

    let ramp_out = render_chunked(&mut crowd, len, 512);
    assert!(
        ramp_out.iter().all(|&s| s.is_finite() && s.abs() <= 1.0),
        "five-guest ramp exceeded 1.0"
    );

    // Also test a pure steady peak of 1.0 across all 5 guests (linear sum = 2.081).
    let ones = vec![1.0_f32; 4096];
    let mut hot = Crowd::new(OUT_RATE);
    for guest in Guest::ALL {
        hot.lend(guest, ones.clone(), OUT_RATE);
    }
    hot.volume(1.0, 0.0);
    hot.guests(&rule_shares(&Guest::ALL), 0.0);
    let mut hot_out = vec![0.0_f32; 4096];
    hot.fill(&mut hot_out);
    assert!(hot_out.iter().all(|&s| s.is_finite() && s.abs() <= 1.0));

    // Check smooth curve on a single guest pushed with share 1.4: exact identity
    // below 0.8, strictly bounded below 1.0 above 0.8, and no hard-clip flat-top.
    let mut single = Crowd::new(OUT_RATE);
    let sine: Vec<f32> = (0..4096)
        .map(|i| (TAU * i as f64 / 4096.0).sin() as f32)
        .collect();
    single.lend(Guest::Radio, sine, OUT_RATE);
    single.volume(1.0, 0.0);
    single.guests(&[(Guest::Radio, 1.4)], 0.0);
    let out = render_chunked(&mut single, 4096, 512);
    let peak = out.iter().map(|s| s.abs()).fold(0.0_f32, f32::max);
    assert!(
        peak > 0.95 && peak < 1.0,
        "expected soft ceiling, got {peak}"
    );
    // A hard clipper would hold many identical 1.0 samples; soft limiting does not.
    let at_one = out.iter().filter(|&&s| s.abs() >= 1.0).count();
    assert_eq!(at_one, 0, "hard clipping hit 1.0 on {at_one} samples");

    // Below the 0.8 knee, output is untouched (linear identity).
    let mut linear = Crowd::new(OUT_RATE);
    let quiet: Vec<f32> = (0..1024)
        .map(|i| 0.5 * (TAU * i as f64 / 1024.0).sin() as f32)
        .collect();
    linear.lend(Guest::Radio, quiet.clone(), OUT_RATE);
    linear.volume(1.0, 0.0);
    linear.guests(&[(Guest::Radio, 1.0)], 0.0);
    let lin_out = render_chunked(&mut linear, 1024, 256);
    assert!(
        (rms_db(&lin_out) - rms_db(&quiet)).abs() < 1e-4,
        "signal below knee should not be compressed"
    );
}

/// 5. A second of five mixed guests takes under 2 ms of one core in release.
#[test]
fn one_second_takes_under_two_milliseconds_in_release() {
    let loops = orthogonal_loops(LOOP_RATE, 4, TARGET_DB);
    let mut crowd = Crowd::new(OUT_RATE);
    for (guest, data) in Guest::ALL.into_iter().zip(&loops) {
        crowd.lend(guest, data.clone(), LOOP_RATE);
    }
    crowd.volume(1.0, 0.5);
    crowd.guests(&rule_shares(&Guest::ALL), 0.5);

    let mut block = vec![0.0_f32; 480];
    // Warm up caches and branch predictors.
    for _ in 0..100 {
        crowd.fill(&mut block);
        black_box(&block);
    }

    let mut times_ms = [0.0_f64; 5];
    for slot in &mut times_ms {
        // Trigger a fresh ramp each pass so the timed run exercises ramping too.
        crowd.volume(0.95, 1.0);
        crowd.guests(&rule_shares(&Guest::ALL), 1.0);
        let start = Instant::now();
        for _ in 0..100 {
            crowd.fill(&mut block);
            black_box(&block);
        }
        *slot = start.elapsed().as_secs_f64() * 1000.0;
    }
    times_ms.sort_by(f64::total_cmp);
    let median_ms = times_ms[times_ms.len() / 2];

    if !cfg!(debug_assertions) {
        assert!(
            median_ms < 2.0,
            "1 s of 5 guests at 48 kHz took {median_ms:.3} ms (runs: {times_ms:?})"
        );
    }
}

/// Verify `played` and `loud` match silence (-120 dB / 0.0), volume scaling,
/// and the `(dB + 38) / 28` curve from `crowd.js`.
#[test]
fn played_and_loud_follow_specification() {
    let mut crowd = Crowd::new(OUT_RATE);
    assert_eq!(crowd.played(), -120.0);
    for guest in Guest::ALL {
        assert_eq!(crowd.loud(guest), 0.0);
    }

    let radio_loop = harmonic_loop(LOOP_RATE, 2, 300.0, 0.0, -17.0);
    crowd.lend(Guest::Radio, radio_loop, LOOP_RATE);
    crowd.volume(1.0, 0.0);
    crowd.guests(&[(Guest::Radio, 1.0)], 0.0);

    let _ = render_chunked(&mut crowd, OUT_RATE as usize / 4, 480);
    assert!(
        (crowd.played() - (-17.0)).abs() < 0.2,
        "played was {}",
        crowd.played()
    );
    let expected_loud = ((-17.0_f64 + 38.0) / 28.0) as f32;
    assert!(
        (crowd.loud(Guest::Radio) - expected_loud).abs() < 0.03,
        "loud was {}, expected {expected_loud}",
        crowd.loud(Guest::Radio)
    );
    assert_eq!(crowd.loud(Guest::Cafe), 0.0);

    // Turning volume down by 12 dB lowers `played` by 12 dB, while `loud`
    // stays the guest's own level (matching `crowd.js`).
    crowd.volume(0.25, 0.0);
    let _ = render_chunked(&mut crowd, OUT_RATE as usize / 4, 480);
    assert!(
        (crowd.played() - (-29.04)).abs() < 0.25,
        "played at 0.25 volume was {}",
        crowd.played()
    );
    assert!(
        (crowd.loud(Guest::Radio) - expected_loud).abs() < 0.03,
        "loud should ignore master volume while playing: {}",
        crowd.loud(Guest::Radio)
    );

    // Silence returns -120 dB and 0.0 loud.
    crowd.volume(0.0, 0.0);
    let _ = render_chunked(&mut crowd, OUT_RATE as usize / 4, 480);
    assert_eq!(crowd.played(), -120.0);
    assert_eq!(crowd.loud(Guest::Radio), 0.0);
}

/// Verify deterministic start offset depends on `lend` order and loop length,
/// and moves to a new place when a guest starts again after fading out.
#[test]
fn start_offset_varies_with_lend_order_length_and_reentry() {
    let a = harmonic_loop(LOOP_RATE, 2, 110.0, 0.1, TARGET_DB);
    let b = harmonic_loop(LOOP_RATE, 2, 137.0, 0.4, TARGET_DB);
    let longer = harmonic_loop(LOOP_RATE, 3, 110.0, 0.1, TARGET_DB);

    let first_chunk = |order_ab: bool, use_longer: bool| -> Vec<f32> {
        let mut c = Crowd::new(LOOP_RATE);
        let radio = if use_longer {
            longer.clone()
        } else {
            a.clone()
        };
        if order_ab {
            c.lend(Guest::Radio, radio, LOOP_RATE);
            c.lend(Guest::Cafe, b.clone(), LOOP_RATE);
        } else {
            c.lend(Guest::Cafe, b.clone(), LOOP_RATE);
            c.lend(Guest::Radio, radio, LOOP_RATE);
        }
        c.volume(1.0, 0.0);
        c.guests(&[(Guest::Radio, 1.0)], 0.0);
        render_chunked(&mut c, 256, 256)
    };

    let s_ab = first_chunk(true, false);
    let s_ab_again = first_chunk(true, false);
    let s_ba = first_chunk(false, false);
    let s_long = first_chunk(true, true);

    assert_eq!(
        s_ab, s_ab_again,
        "same lend order and lengths must be deterministic"
    );
    assert_ne!(
        s_ab, s_ba,
        "different lend order must give a different start"
    );
    assert_ne!(
        s_ab, s_long,
        "different loop length must give a different start"
    );

    // On one Crowd, fading Radio out and starting again must begin somewhere else.
    let mut c = Crowd::new(LOOP_RATE);
    c.lend(Guest::Radio, a, LOOP_RATE);
    c.volume(1.0, 0.0);
    c.guests(&[(Guest::Radio, 1.0)], 0.0);
    let game_one = render_chunked(&mut c, 256, 256);

    c.guests(&[], 0.02);
    let _ = render_chunked(&mut c, 1024, 256);

    c.guests(&[(Guest::Radio, 1.0)], 0.0);
    let game_two = render_chunked(&mut c, 256, 256);
    assert_ne!(
        game_one, game_two,
        "next game must start at a different place"
    );
}

/// Verify the resampler preserves high frequencies (unlike linear interpolation)
/// and suppresses aliasing when downsampling.
#[test]
fn resampler_preserves_passband_and_rejects_aliasing() {
    // 8 kHz tone at 24 kHz resampled to 48 kHz and 44.1 kHz: linear
    // interpolation drops 8 kHz by ~3.6 dB; Kaiser-sinc keeps it within 0.1 dB.
    let pure_8k: Vec<f32> = (0..LOOP_RATE as usize)
        .map(|i| 0.2 * (TAU * 8_000.0 * i as f64 / f64::from(LOOP_RATE)).sin() as f32)
        .collect();
    let in_db = rms_db(&pure_8k);

    for target_rate in [44_100_u32, 48_000] {
        let mut crowd = Crowd::new(target_rate);
        crowd.lend(Guest::Radio, pure_8k.clone(), LOOP_RATE);
        crowd.volume(1.0, 0.0);
        crowd.guests(&[(Guest::Radio, 1.0)], 0.0);
        let out = render_chunked(&mut crowd, target_rate as usize, 480);
        let out_db = rms_db(&out);
        assert!(
            (out_db - in_db).abs() < 0.1,
            "rate={target_rate}: 8 kHz tone drifted from {in_db:.2} to {out_db:.2} dB"
        );
    }

    // Downsampling 48 kHz -> 24 kHz: a 16 kHz tone is above 12 kHz Nyquist and
    // must be attenuated by at least 50 dB rather than folding back loudly.
    let alias_tone: Vec<f32> = (0..OUT_RATE as usize)
        .map(|i| 0.5 * (TAU * 16_000.0 * i as f64 / f64::from(OUT_RATE)).sin() as f32)
        .collect();
    let alias_in_db = rms_db(&alias_tone);
    let mut down = Crowd::new(LOOP_RATE);
    down.lend(Guest::Radio, alias_tone, OUT_RATE);
    down.volume(1.0, 0.0);
    down.guests(&[(Guest::Radio, 1.0)], 0.0);
    let out = render_chunked(&mut down, LOOP_RATE as usize, 480);
    let attenuation = alias_in_db - rms_db(&out);
    assert!(
        attenuation > 50.0,
        "downsampling 48->24 kHz attenuated 16 kHz by only {attenuation:.1} dB"
    );
}
