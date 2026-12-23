//! Offline post-recording acoustic echo cancellation (speaker bleed suppression).
//!
//! Runs over the aligned 16 kHz stereo recording `(microphone, system)` AFTER
//! capture and BEFORE segmenting/transcribing the microphone channel. The raw
//! stereo `audio.wav` on disk is never overwritten.
//!
//! Algorithm:
//! 1. **Active-system check**: if the system track is effectively silent,
//!    returns the microphone track untouched.
//! 2. **Coarse-to-fine delay estimation**: normalized cross-correlation over
//!    sliding windows finds the exact acoustic + pipeline delay `lag` (in
//!    `[-160, +2400]` samples = `-10 ms .. +150 ms` at 16 kHz) to 1-sample
//!    precision. If no significant correlation is present (e.g. headphones),
//!    bypasses echo cancellation cleanly.
//! 3. **Two-pass double-talk-protected NLMS FIR filter**: learns the room
//!    impulse response (`L = 256` taps = 16 ms centered around `lag`) on Pass 1
//!    with double-talk step-size attenuation so simultaneous near-end speech
//!    does not corrupt the weights, then cancels the echo from sample 0 on
//!    Pass 2 with gentle tracking.
//! 4. **A look at the result**: where too few frames became quieter there was
//!    no echo, and the microphone track stays as it was; where one frame became
//!    louder, that frame does.
//! 5. **Residual echo gating**: on frames where the linear canceller removed
//!    the bulk of microphone energy and no uncorrelated near-end speech is
//!    present, smoothly attenuates nonlinear speaker reverb tail while leaving
//!    simultaneous near-end user speech at unity gain.

/// Minimum system RMS before we look for speaker bleed.
const SYSTEM_ACTIVE_RMS: f32 = 0.002;
/// Minimum normalized cross-correlation to engage echo cancellation
/// (distinguishes speaker bleed from headphones with zero bleed).
const MIN_ECHO_CORRELATION: f32 = 0.14;
/// A quieter microphone frame says nothing about an echo.
const MIC_ACTIVE_RMS: f32 = 0.0005;
/// The share of frames that has to get quieter before an echo is believed.
/// On 264 pairs of real voices without an echo it was 0.06 at most.
const MIN_QUIETER_SHARE: f32 = 0.10;
/// Maximum positive acoustic + OS pipeline delay searched (150 ms at 16 kHz).
const MAX_POSITIVE_LAG: isize = 2_400;
/// Small negative lag allowance (-10 ms at 16 kHz) for capture timestamp jitter.
const MAX_NEGATIVE_LAG: isize = -160;
/// Coarse lag step during initial search (0.5 ms at 16 kHz).
const COARSE_LAG_STEP: isize = 8;
/// Adaptive FIR filter length (16 ms at 16 kHz).
const FILTER_TAPS: usize = 256;
/// Pre-cursor taps before peak lag so fractional/early reflections are covered.
const PRE_TAPS: isize = 24;
/// Frame size for double-talk detection and residual suppression (20 ms at 16 kHz).
const FRAME_SIZE: usize = 320;

/// Diagnostic summary returned alongside the echo-cleaned microphone audio.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct EchoRemovalReport {
    /// Whether echo cancellation engaged (false when system silent or headphones).
    pub applied: bool,
    /// Estimated acoustic delay in samples (`mic[n]` echoes `system[n - lag]`).
    pub estimated_lag_samples: Option<isize>,
    /// Peak normalized cross-correlation found at `estimated_lag_samples`.
    pub peak_correlation: f32,
}

/// Remove speaker bleed from `microphone` using the sample-aligned `system` track.
///
/// Always returns a buffer the exact same length as `microphone`, and that one
/// itself where there is nothing to remove: an hour of it is 230 MB.
pub fn remove_echo(microphone: Vec<f32>, system: &[f32]) -> (Vec<f32>, EchoRemovalReport) {
    let n = microphone.len().min(system.len());
    if n < FRAME_SIZE * 2 || rms(&system[..n]) < SYSTEM_ACTIVE_RMS || rms(&microphone[..n]) < 1e-4 {
        return (
            microphone,
            EchoRemovalReport {
                applied: false,
                estimated_lag_samples: None,
                peak_correlation: 0.0,
            },
        );
    }

    let (best_lag, best_corr) = estimate_delay(&microphone[..n], &system[..n]);
    if best_corr < MIN_ECHO_CORRELATION {
        return (
            microphone,
            EchoRemovalReport {
                applied: false,
                estimated_lag_samples: None,
                peak_correlation: best_corr,
            },
        );
    }

    let base_delay = best_lag - PRE_TAPS;
    let mut weights = [0.0_f32; FILTER_TAPS];

    // Pass 1: learn the room impulse response (twice on short recordings so the
    // filter is already fully converged before sample 0 of Pass 2).
    let warmup_passes = if n < 160_000 { 2 } else { 1 };
    for _ in 0..warmup_passes {
        run_nlms_pass(
            &microphone[..n],
            &system[..n],
            base_delay,
            &mut weights,
            0.35,
            false,
        );
    }

    // Pass 2: cancel echo from sample 0 with gentle tracking (handles slight
    // room/volume changes over long meetings without disturbing near-end voice).
    let (mut cleaned, echo) = run_nlms_pass(
        &microphone[..n],
        &system[..n],
        base_delay,
        &mut weights,
        0.08,
        true,
    );

    // An echo that is there makes frames quieter where it goes. Two people
    // who talk at once can agree by chance, and then nothing gets quieter: the
    // filter would only write their voice into the owner's.
    if quieter_share(&microphone[..n], &system[..n], &cleaned) < MIN_QUIETER_SHARE {
        return (
            microphone,
            EchoRemovalReport {
                applied: false,
                estimated_lag_samples: None,
                peak_correlation: best_corr,
            },
        );
    }
    keep_where_louder(&microphone[..n], &mut cleaned);

    // Stage 3: smooth residual suppression on far-end-only frames where linear
    // cancellation already dominated (leaves simultaneous near-end speech intact).
    suppress_residual(&echo, &mut cleaned);

    // Preserve any trailing samples if `microphone` was longer than `system`.
    if microphone.len() > n {
        cleaned.extend_from_slice(&microphone[n..]);
    }

    (
        cleaned,
        EchoRemovalReport {
            applied: true,
            estimated_lag_samples: Some(best_lag),
            peak_correlation: best_corr,
        },
    )
}

/// Coarse-to-fine sliding normalized cross-correlation to find the acoustic lag
/// where `mic[t]` best correlates with `system[t - lag]`.
fn estimate_delay(mic: &[f32], sys: &[f32]) -> (isize, f32) {
    let n = mic.len().min(sys.len());
    // Select up to 12 active 0.5-second windows where system audio is loudest
    // (gives fast, accurate delay estimation even on a 2-hour meeting or heavy double-talk).
    let win = 8_000.min(n);
    let mut windows: Vec<(usize, f32)> = Vec::new();
    let mut start = 0;
    while start + win <= n {
        let energy = rms(&sys[start..start + win]);
        if energy >= SYSTEM_ACTIVE_RMS {
            // Lower mic/sys ratio first (far-end-only windows have crispest correlation).
            windows.push((start, rms(&mic[start..start + win]) / energy.max(1e-6)));
        }
        start += win;
    }
    if windows.is_empty() {
        windows.push((0, 0.0));
    }
    // Prefer windows with strongest system audio and lowest mic/sys ratio (pure far-end).
    windows.sort_by(|a, b| a.1.total_cmp(&b.1));
    windows.truncate(8);

    let max_lag = MAX_POSITIVE_LAG.min((n as isize) / 2);
    let min_lag = MAX_NEGATIVE_LAG.max(-((n as isize) / 2));

    let mut best_lag = 0isize;
    let mut best_corr = 0.0_f32;

    // Coarse search (step 8 samples = 0.5 ms).
    let mut lag = min_lag;
    while lag <= max_lag {
        let corr = best_window_correlation(mic, sys, &windows, win, lag);
        if corr > best_corr {
            best_corr = corr;
            best_lag = lag;
        }
        lag += COARSE_LAG_STEP;
    }

    // Fine 1-sample search around coarse peak.
    let fine_lo = (best_lag - COARSE_LAG_STEP * 2).max(min_lag);
    let fine_hi = (best_lag + COARSE_LAG_STEP * 2).min(max_lag);
    for fine_lag in fine_lo..=fine_hi {
        let corr = best_window_correlation(mic, sys, &windows, win, fine_lag);
        if corr > best_corr {
            best_corr = corr;
            best_lag = fine_lag;
        }
    }

    (best_lag, best_corr)
}

fn best_window_correlation(
    mic: &[f32],
    sys: &[f32],
    windows: &[(usize, f32)],
    win_len: usize,
    lag: isize,
) -> f32 {
    let mut best = 0.0_f32;
    let n = mic.len().min(sys.len()) as isize;
    for &(start, _) in windows {
        let end = (start + win_len).min(n as usize);
        let mut dot = 0.0_f64;
        let mut em = 0.0_f64;
        let mut es = 0.0_f64;
        let first = (start as isize).max(lag).max(0) as usize;
        let last = (end as isize).min(n + lag).min(n) as usize;
        if last <= first + 160 {
            continue;
        }
        for (i, &mic_sample) in mic.iter().enumerate().take(last).skip(first) {
            let s_idx = (i as isize - lag) as usize;
            let m = f64::from(mic_sample);
            let s = f64::from(sys[s_idx]);
            dot += m * s;
            em += m * m;
            es += s * s;
        }
        let denom = (em * es).sqrt();
        if denom > 1e-9 {
            // Absolute correlation handles polarity-inverted speakers/mics too.
            let corr = (dot.abs() / denom) as f32;
            if corr > best {
                best = corr;
            }
        }
    }
    best
}

/// Run one NLMS adaptive FIR pass with frame-level double-talk protection.
/// With `capture_output` it returns the cleaned track and, for every frame, the
/// energy of the echo that was predicted in it.
fn run_nlms_pass(
    mic: &[f32],
    sys: &[f32],
    base_delay: isize,
    weights: &mut [f32; FILTER_TAPS],
    base_mu: f32,
    capture_output: bool,
) -> (Vec<f32>, Vec<f32>) {
    let n = mic.len().min(sys.len());
    let mut error_out = if capture_output {
        vec![0.0_f32; n]
    } else {
        Vec::new()
    };
    let mut echo_energy = Vec::new();

    // Written twice, so that the last `FILTER_TAPS` samples always lie in one
    // piece, the newest first.
    let mut ring = [0.0_f32; FILTER_TAPS * 2];
    let mut ring_pos = 0usize;
    let mut ref_power = 0.0_f32;
    let eps = 1e-4_f32;

    // Pre-fill ring buffer with samples before index 0 if base_delay < 0.
    let mut frame_mic_energy = 0.0_f32;
    let mut frame_err_energy = 0.0_f32;
    let mut frame_sys_energy = 0.0_f32;
    let mut frame_count = 0usize;
    let mut dtd_scale = 1.0_f32;

    // Keep weights bounded to prevent any numerical drift.
    const MAX_WEIGHT: f32 = 4.0;

    for i in 0..n {
        let ref_idx = i as isize - base_delay;
        let x_new = if ref_idx >= 0 && (ref_idx as usize) < n {
            sys[ref_idx as usize]
        } else {
            0.0
        };

        // Update circular reference buffer and incremental power.
        ring_pos = (ring_pos + FILTER_TAPS - 1) % FILTER_TAPS;
        let oldest = ring[ring_pos];
        ring[ring_pos] = x_new;
        ring[ring_pos + FILTER_TAPS] = x_new;
        let past = &ring[ring_pos..ring_pos + FILTER_TAPS];
        ref_power = (ref_power - oldest * oldest + x_new * x_new).max(0.0);

        // Compute FIR prediction y_hat = sum(w[k] * x[n - k]).
        let mut y_hat = 0.0_f32;
        for (w, x) in weights.iter().zip(past) {
            y_hat += w * x;
        }

        let m = mic[i];
        let err = m - y_hat;

        if capture_output {
            error_out[i] = err;
            if i % FRAME_SIZE == 0 {
                echo_energy.push(0.0);
            }
            echo_energy[i / FRAME_SIZE] += y_hat * y_hat;
        }

        frame_mic_energy += m * m;
        frame_err_energy += err * err;
        frame_sys_energy += x_new * x_new;
        frame_count += 1;

        if frame_count == FRAME_SIZE {
            // Double-talk detector: when error energy is comparable to or larger
            // than the reference-scaled signal, near-end speech is likely active
            // — slow down adaptation sharply so the filter never cancels the user.
            let sys_rms = (frame_sys_energy / FRAME_SIZE as f32).sqrt();
            if sys_rms < SYSTEM_ACTIVE_RMS {
                dtd_scale = 0.0;
            } else {
                let erle_ratio = frame_err_energy / frame_mic_energy.max(1e-8);
                // If mic energy is much louder than system energy, likely near-end voice.
                let mic_over_sys = frame_mic_energy / frame_sys_energy.max(1e-8);
                dtd_scale = if mic_over_sys > 4.0 && erle_ratio > 0.35 {
                    0.02
                } else if erle_ratio > 0.65 && capture_output {
                    0.05
                } else {
                    1.0
                };
            }
            frame_mic_energy = 0.0;
            frame_err_energy = 0.0;
            frame_sys_energy = 0.0;
            frame_count = 0;
        }

        // Normalized LMS update when reference carries meaningful energy.
        if ref_power > 1e-5 && dtd_scale > 0.0 {
            // Soft-clip update error against extreme double-talk spikes.
            let step = (base_mu * dtd_scale) / (ref_power + eps);
            let delta_scale = step * err;
            for (w, x) in weights.iter_mut().zip(past) {
                *w = (*w + delta_scale * x).clamp(-MAX_WEIGHT, MAX_WEIGHT);
            }
        }
    }

    (error_out, echo_energy)
}

/// Among the frames where both tracks have sound, the share that became at
/// least 3 dB quieter.
fn quieter_share(mic: &[f32], sys: &[f32], cleaned: &[f32]) -> f32 {
    let (mut heard, mut quieter) = (0_u32, 0_u32);
    let tracks = mic.chunks(FRAME_SIZE).zip(sys.chunks(FRAME_SIZE));
    for ((mic, sys), cleaned) in tracks.zip(cleaned.chunks(FRAME_SIZE)) {
        let was = rms(mic);
        if was < MIC_ACTIVE_RMS || rms(sys) < SYSTEM_ACTIVE_RMS {
            continue;
        }
        heard += 1;
        if rms(cleaned) < was * std::f32::consts::FRAC_1_SQRT_2 {
            quieter += 1;
        }
    }
    quieter as f32 / heard.max(1) as f32
}

/// Taking an echo out can only make a frame quieter. Where it became louder,
/// the filter was wrong there, and the frame stays as the microphone heard it.
fn keep_where_louder(mic: &[f32], cleaned: &mut [f32]) {
    let mut before = 0.0_f32;
    for (mic, cleaned) in mic.chunks(FRAME_SIZE).zip(cleaned.chunks_mut(FRAME_SIZE)) {
        let share = if rms(cleaned) < rms(mic) { 1.0 } else { 0.0 };
        // Over the frame, not at once, so that nothing clicks.
        let step = (share - before) / mic.len() as f32;
        for (k, (is, was)) in cleaned.iter_mut().zip(mic).enumerate() {
            *is = was + (*is - was) * (before + step * (k + 1) as f32);
        }
        before = share;
    }
}

/// Smoothly attenuate residual nonlinear echo on far-end-only frames while
/// keeping unity gain on simultaneous near-end user speech.
fn suppress_residual(echo_energy: &[f32], cleaned: &mut [f32]) {
    let mut prev_gain = 1.0_f32;

    for (frame, e_pred) in cleaned.chunks_mut(FRAME_SIZE).zip(echo_energy) {
        let len = frame.len() as f32;
        let mut e_err = 0.0_f32;
        for sample in frame.iter() {
            e_err += sample * sample;
        }
        let pred_rms = (e_pred / len).sqrt();
        let err_rms = (e_err / len).sqrt();

        // When predicted echo is active and the residual is small relative to
        // the cancelled echo (far-end-only frame, no near-end speech), gently
        // suppress the remaining reverb/nonlinearity. When near-end speech is
        // present (`err_rms` comparable to or larger than `pred_rms`), keep gain = 1.0.
        let target_gain = if pred_rms > 0.004 && err_rms < pred_rms * 0.28 {
            let ratio = (err_rms / (pred_rms * 0.28)).clamp(0.0, 1.0);
            0.08 + 0.92 * ratio * ratio
        } else {
            1.0
        };

        // Smooth sample-by-sample gain ramp across the frame to avoid clicks.
        let inv_len = 1.0 / len;
        for (k, sample) in frame.iter_mut().enumerate() {
            let t = (k as f32 + 1.0) * inv_len;
            let gain = prev_gain + (target_gain - prev_gain) * t;
            *sample *= gain;
        }
        prev_gain = target_gain;
    }
}

pub fn rms(samples: &[f32]) -> f32 {
    if samples.is_empty() {
        return 0.0;
    }
    let energy: f64 = samples.iter().map(|&s| f64::from(s) * f64::from(s)).sum();
    (energy / samples.len() as f64).sqrt() as f32
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Deterministic speech-like broadband test signal (pseudo-random filtered noise + formants)
    /// so correlation has a sharp physical peak rather than periodic sine ambiguity.
    fn speech_like_signal(len: usize, seed: u64, amplitude: f32) -> Vec<f32> {
        let mut state = seed;
        let mut prev1 = 0.0_f32;
        let mut prev2 = 0.0_f32;
        let mut out = Vec::with_capacity(len);
        for i in 0..len {
            // xorshift64*
            state ^= state >> 12;
            state ^= state << 25;
            state ^= state >> 27;
            let u = ((state.wrapping_mul(0x2545_F491_4F6C_DD1D) >> 40) as f32 / 16_777_216.0) * 2.0
                - 1.0;
            // Simple 2-pole low-pass + speech syllable envelope (~4 Hz).
            let env = 0.5
                + 0.5
                    * (i as f32 * 4.0 * std::f32::consts::TAU / 16_000.0)
                        .sin()
                        .max(0.0);
            let shaped = 0.55 * u + 0.35 * prev1 + 0.10 * prev2;
            prev2 = prev1;
            prev1 = shaped;
            out.push(shaped * env * amplitude);
        }
        out
    }

    #[test]
    fn suppresses_delayed_attenuated_speaker_bleed_by_more_than_12_db_while_preserving_near_end_speech(
    ) {
        // 6 seconds at 16 kHz:
        // - 0..3 s: far-end talks alone (pure speaker bleed into mic)
        // - 3..6 s: double-talk (near-end user speaks over the far-end echo)
        let total = 96_000;
        let delay = 512; // 32 ms acoustic + pipeline delay
        let sys = speech_like_signal(total, 0xA11C_E001, 0.45);
        let mut near_end = vec![0.0_f32; total];
        let user_voice = speech_like_signal(48_000, 0x0B0B_0002, 0.35);
        near_end[48_000..].copy_from_slice(&user_voice);

        // Simulate realistic multi-tap room echo (direct path 0.45 + reflection at +24 samples).
        let mut mic = vec![0.0_f32; total];
        for i in 0..total {
            let direct = if i >= delay {
                0.45 * sys[i - delay]
            } else {
                0.0
            };
            let refl = if i >= delay + 24 {
                -0.14 * sys[i - delay - 24]
            } else {
                0.0
            };
            mic[i] = near_end[i] + direct + refl;
        }

        let (cleaned, report) = remove_echo(mic.clone(), &sys);
        assert!(
            report.applied,
            "echo canceller must engage on speaker bleed"
        );
        let lag = report.estimated_lag_samples.expect("lag must be estimated");
        assert!(
            (lag - delay as isize).abs() <= 4,
            "expected lag near {delay}, got {lag}"
        );

        // 1. Far-end-only stretch (0.5 s .. 2.8 s): echo suppression >= 12 dB.
        let raw_echo_rms = rms(&mic[8_000..44_800]);
        let cleaned_echo_rms = rms(&cleaned[8_000..44_800]);
        let suppression_db = 20.0 * (raw_echo_rms / cleaned_echo_rms.max(1e-9)).log10();
        assert!(
            suppression_db >= 12.0,
            "expected >= 12 dB echo suppression, got {suppression_db:.2} dB (raw={raw_echo_rms:.4}, cleaned={cleaned_echo_rms:.4})"
        );

        // 2. Double-talk stretch (3.2 s .. 5.8 s): near-end speech stays intact!
        let slice_start = 51_200;
        let slice_end = 92_800;
        let mut dot = 0.0_f64;
        let mut en = 0.0_f64;
        let mut ec = 0.0_f64;
        for i in slice_start..slice_end {
            let target = f64::from(near_end[i]);
            let actual = f64::from(cleaned[i]);
            dot += target * actual;
            en += target * target;
            ec += actual * actual;
        }
        let near_end_corr = (dot / (en * ec).sqrt()) as f32;
        let near_end_rms = rms(&near_end[slice_start..slice_end]);
        let cleaned_doubletalk_rms = rms(&cleaned[slice_start..slice_end]);
        assert!(
            near_end_corr >= 0.90,
            "simultaneous near-end speech correlation dropped: {near_end_corr:.3}"
        );
        assert!(
            (cleaned_doubletalk_rms / near_end_rms) >= 0.85,
            "near-end speech amplitude attenuated too much: {:.3}",
            cleaned_doubletalk_rms / near_end_rms
        );
    }

    /// A voice as vowels are: a pitch that wanders and its overtones. Two of
    /// them agree for half a second by chance, which noise never does.
    fn sung_vowels(len: usize, pitch: f32, wander: f32) -> Vec<f32> {
        let mut phase = 0.0_f32;
        (0..len)
            .map(|i| {
                let t = i as f32 / 16_000.0;
                phase += pitch * (1.0 + 0.2 * (t * wander * 2.0).sin()) / 16_000.0;
                let turn = phase.fract() * std::f32::consts::TAU;
                let syllable = (t * 3.0 * std::f32::consts::TAU + wander).sin().max(0.0);
                (1..=6)
                    .map(|n| (turn * n as f32).sin() / n as f32)
                    .sum::<f32>()
                    * 0.12
                    * syllable
            })
            .collect()
    }

    #[test]
    fn two_voices_in_headphones_do_not_get_into_each_other() {
        for (mine, theirs) in [(118.0, 122.0), (105.0, 210.0), (180.0, 176.0)] {
            let mic = sung_vowels(96_000, mine, 2.1);
            let sys = sung_vowels(96_000, theirs, 3.7);
            assert!(
                estimate_delay(&mic, &sys).1 >= MIN_ECHO_CORRELATION,
                "the pair has to look like an echo at first"
            );

            let (cleaned, report) = remove_echo(mic.clone(), &sys);
            assert!(!report.applied, "{mine} against {theirs}");
            assert_eq!(cleaned, mic);
        }
    }

    #[test]
    fn taking_an_echo_out_never_adds_sound() {
        let theirs = speech_like_signal(96_000, 0xA11C_E001, 0.45);
        let mut mic = vec![0.0_f32; 96_000];
        mic[64_000..].copy_from_slice(&sung_vowels(32_000, 118.0, 2.1));
        for i in 700..mic.len() {
            mic[i] += 0.3 * theirs[i - 700];
        }

        let (cleaned, report) = remove_echo(mic.clone(), &theirs);
        assert!(report.applied);
        // After the first second and a half, in which the filter finds the room.
        assert!(rms(&cleaned[24_000..60_000]) < 0.1 * rms(&mic[24_000..60_000]));
        for (was, is) in mic.chunks(FRAME_SIZE).zip(cleaned.chunks(FRAME_SIZE)) {
            assert!(
                rms(is) <= rms(was) * 1.05 + 1e-4,
                "{} -> {}",
                rms(was),
                rms(is)
            );
        }
    }

    #[test]
    fn headphones_with_zero_bleed_pass_microphone_through_untouched() {
        let total = 48_000;
        let sys = speech_like_signal(total, 0x1111_2222, 0.4);
        let mic = speech_like_signal(total, 0x9999_8888, 0.3);

        let given = mic.clone();
        let place = given.as_ptr();
        let (cleaned, report) = remove_echo(given, &sys);
        assert!(!report.applied);
        assert_eq!(cleaned, mic);
        assert_eq!(cleaned.as_ptr(), place, "an hour of sound was copied");
    }
}
