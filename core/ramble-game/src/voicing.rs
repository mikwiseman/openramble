//! Pure voicing classifier on raw audio: distinguishes voiced speech from
//! whispered (unvoiced breathy) speech and silence without heap allocations.
//!
//! Uses an 85 Hz Butterworth high-pass filter, anti-aliased decimation to a
//! ~4 kHz pitch subband, energy-weighted dual overlapping 18 ms prefix-energy
//! YIN (CMNDF) windows, short-lag two-period persistence checking (rejecting
//! damped narrow-formant whisper noise), formant/hum discrimination, and an
//! impulse crest-factor gate.

use std::f32::consts::PI;

use crate::loud::FRAME;

/// Silence floor in dB below which a frame holds no speech.
const SILENCE_FLOOR_DB: f32 = -58.0;
/// Voicing threshold in 0...1 separating voiced phonation from whisper.
const VOICED_THRESHOLD: f32 = 0.57;
/// Crest factor above which a frame is treated as an impulsive click/tap.
const CLICK_CREST_LIMIT: f32 = 11.0;
/// Sample level counted as clipped.
const CLIP_THRESHOLD: f32 = 0.999;

/// Acoustic classification of one audio frame or whole utterance.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum VoiceState {
    Silent,
    Whispered,
    Voiced,
}

/// Voicing measurement of one frame (~25–50 ms of mono PCM).
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct FrameVoicing {
    pub state: VoiceState,
    /// Continuous voicing strength in 0...1 (0 = unvoiced/whisper, 1 = periodic voiced).
    pub voicing: f64,
    /// Frame loudness in dB, floored at -120.
    pub level_db: f64,
    /// Estimated fundamental frequency in Hz when periodic, or `None`.
    pub pitch_hz: Option<f64>,
}

/// Voicing summary across an entire utterance (slice of mono PCM).
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct UtteranceVoicing {
    pub state: VoiceState,
    /// Share of non-silent frames that were voiced, 0...1.
    pub voiced_ratio: f64,
    pub active_frames: usize,
    pub voiced_frames: usize,
    /// Longest run of consecutive voiced frames (catches brief spoken leaks).
    pub max_voiced_run: usize,
    /// Mean voicing score over active frames.
    pub mean_voicing: f64,
}

/// 2nd-order Butterworth biquad (Direct Form II Transposed).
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

    #[inline]
    fn tick(&mut self, x: f32) -> f32 {
        let y = self.b0 * x + self.z1;
        self.z1 = self.b1 * x - self.a1 * y + self.z2;
        self.z2 = self.b2 * x - self.a2 * y;
        y
    }
}

#[inline]
fn dot_f32(a: &[f32], b: &[f32]) -> f32 {
    let mut s0 = 0.0_f32;
    let mut s1 = 0.0_f32;
    let mut s2 = 0.0_f32;
    let mut s3 = 0.0_f32;
    let chunks = a.len() / 4;
    for k in 0..chunks {
        let i = k * 4;
        s0 += a[i] * b[i];
        s1 += a[i + 1] * b[i + 1];
        s2 += a[i + 2] * b[i + 2];
        s3 += a[i + 3] * b[i + 3];
    }
    let mut sum = (s0 + s1) + (s2 + s3);
    for i in (chunks * 4)..a.len() {
        sum += a[i] * b[i];
    }
    sum
}

#[inline]
fn raw_level_and_clipped(samples: &[f32]) -> (f64, f64) {
    if samples.is_empty() {
        return (-120.0, 0.0);
    }
    let mut sum_sq = 0.0_f64;
    let mut clipped = 0usize;
    for &raw in samples {
        if !raw.is_finite() {
            continue;
        }
        let v = f64::from(raw);
        sum_sq += v * v;
        if raw.abs() >= CLIP_THRESHOLD {
            clipped += 1;
        }
    }
    let power = sum_sq / samples.len() as f64;
    let level_db = if power > 0.0 {
        (10.0 * power.log10()).max(-120.0)
    } else {
        -120.0
    };
    (level_db, clipped as f64 / samples.len() as f64)
}

#[inline]
fn cmnd_window(
    sub: &[f32],
    prefix: &[f32],
    start: usize,
    w: usize,
    tau_min: usize,
    tau_max: usize,
) -> (f32, usize) {
    let e0 = prefix[start + w] - prefix[start];
    if e0 < 1e-10 {
        return (0.0, tau_min);
    }
    let base = &sub[start..start + w];
    let mut running = 0.0_f32;
    let mut min_cmnd = 1.0_f32;
    let mut best_tau = tau_min;
    let mut cmnds = [1.0_f32; 128];

    for tau in 1..=tau_max {
        let e_tau = prefix[start + tau + w] - prefix[start + tau];
        let corr = dot_f32(base, &sub[start + tau..start + tau + w]);
        let diff = (e0 + e_tau - 2.0 * corr).max(0.0);
        running += diff;
        if running > 1e-10 {
            let cmnd = diff * tau as f32 / running;
            if tau < cmnds.len() {
                cmnds[tau] = cmnd;
            }
            if tau >= tau_min && cmnd < min_cmnd {
                min_cmnd = cmnd;
                best_tau = tau;
            }
        }
    }

    let p1 = (1.0 - min_cmnd).clamp(0.0, 1.0);
    // For short lags (f0 > ~250 Hz), verify periodicity survives a second period:
    // damped F1 formant noise decays exponentially, while vocal folds keep oscillating.
    let two_tau = best_tau * 2;
    let short_lag_cap = ((tau_min as f32) * 1.8).ceil() as usize;
    let p = if best_tau <= short_lag_cap && two_tau < tau_max && two_tau + 1 < cmnds.len() {
        let lo = two_tau.saturating_sub(2).max(tau_min);
        let hi = (two_tau + 2).min(tau_max).min(cmnds.len() - 1);
        let mut min_2 = 1.0_f32;
        for &c in &cmnds[lo..=hi] {
            if c < min_2 {
                min_2 = c;
            }
        }
        let p2 = (1.0 - min_2).clamp(0.0, 1.0);
        (p1 * p2).sqrt()
    } else {
        p1
    };
    (p, best_tau)
}

/// Classifies one frame of mono audio (typically 50 ms, e.g. 800 samples at 16 kHz)
/// as `Silent`, `Whispered`, or `Voiced`. Pure and allocation-free.
pub fn classify_frame(samples: &[f32], sample_rate: u32) -> FrameVoicing {
    let (level_db, _) = raw_level_and_clipped(samples);
    classify_frame_with_level(samples, sample_rate, level_db)
}

/// Computes `(level_db, clipped, FrameVoicing)` for one frame in one call.
pub fn frame_stats(samples: &[f32], sample_rate: u32) -> (f64, f64, FrameVoicing) {
    let (level_db, clipped) = raw_level_and_clipped(samples);
    let voicing = classify_frame_with_level(samples, sample_rate, level_db);
    (level_db, clipped, voicing)
}

/// Also applies to rounds which receive only the level of each frame.
pub(crate) fn below_silence_floor(level_db: f64) -> bool {
    (level_db as f32) < SILENCE_FLOOR_DB
}

fn classify_frame_with_level(samples: &[f32], sample_rate: u32, level_db: f64) -> FrameVoicing {
    if samples.len() < 64 || sample_rate < 4_000 || below_silence_floor(level_db) {
        return FrameVoicing {
            state: VoiceState::Silent,
            voicing: 0.0,
            level_db,
            pitch_hz: None,
        };
    }

    let fs = sample_rate as f32;
    let decim = (sample_rate / 4_000).max(1) as usize;
    let sub_fs = fs / decim as f32;

    let mut hp_rumble = Biquad::highpass(85.0, fs);
    let mut lp_sub = Biquad::lowpass((0.42 * sub_fs).min(1750.0), fs);
    let mut hp_formant = Biquad::highpass(220.0, fs);

    let mut sub = [0.0_f32; 320];
    let mut sub_len = 0usize;
    let mut e_total = 0.0_f32;
    let mut e_low = 0.0_f32;
    let mut e_formant = 0.0_f32;
    let mut peak_abs = 0.0_f32;

    let max_in = (sub.len() * decim).min(samples.len());
    let mut acc = 0.0_f32;
    let mut count = 0usize;
    let inv_d = 1.0 / decim as f32;

    for &raw in &samples[..max_in] {
        let s = if raw.is_finite() { raw } else { 0.0 };
        let x = hp_rumble.tick(s);
        let ax = x.abs();
        if ax > peak_abs {
            peak_abs = ax;
        }
        e_total += x * x;
        let lo = lp_sub.tick(x);
        e_low += lo * lo;
        let fm = hp_formant.tick(lo);
        e_formant += fm * fm;

        acc += lo;
        count += 1;
        if count == decim {
            if sub_len < sub.len() {
                sub[sub_len] = acc * inv_d;
                sub_len += 1;
            }
            acc = 0.0;
            count = 0;
        }
    }

    let rms_clean = (e_total / max_in as f32).sqrt();
    let clean_db = if rms_clean > 0.0 {
        20.0 * rms_clean.log10()
    } else {
        -120.0
    };
    if clean_db < SILENCE_FLOOR_DB || sub_len < 32 {
        return FrameVoicing {
            state: VoiceState::Silent,
            voicing: 0.0,
            level_db,
            pitch_hz: None,
        };
    }

    let crest = peak_abs / (rms_clean + 1e-12);
    if crest > CLICK_CREST_LIMIT {
        return FrameVoicing {
            state: VoiceState::Whispered,
            voicing: 0.05,
            level_db,
            pitch_hz: None,
        };
    }

    let mut prefix = [0.0_f32; 321];
    for i in 0..sub_len {
        prefix[i + 1] = prefix[i] + sub[i] * sub[i];
    }

    let tau_min = ((sub_fs / 430.0).floor() as usize).max(2);
    let tau_max = ((sub_fs / 75.0).ceil() as usize).min(sub_len / 2);
    if tau_max <= tau_min + 2 {
        return FrameVoicing {
            state: VoiceState::Whispered,
            voicing: 0.0,
            level_db,
            pitch_hz: None,
        };
    }

    let want_w = ((sub_fs * 0.018).round() as usize).max(28);
    let max_w = sub_len - tau_max;
    let w = want_w.min(max_w);
    let span = w + tau_max;
    let (p1, t1) = cmnd_window(&sub, &prefix, 0, w, tau_min, tau_max);
    let e1 = (prefix[w] - prefix[0]).max(1e-12);
    let (periodicity, best_tau) = if sub_len > span + 8 {
        let start2 = sub_len - span;
        let (p2, t2) = cmnd_window(&sub, &prefix, start2, w, tau_min, tau_max);
        let e2 = (prefix[start2 + w] - prefix[start2]).max(1e-12);
        let p = (e1 * p1 + e2 * p2) / (e1 + e2);
        let t = if e2 * p2 >= e1 * p1 { t2 } else { t1 };
        (p, t)
    } else {
        (p1, t1)
    };

    let low_share = (e_low / (e_total + 1e-12)).clamp(0.0, 1.0);
    let f0_est = sub_fs / best_tau as f32;
    let formant_share = (e_formant / (e_low + 1e-12)).clamp(0.0, 1.0);

    let pure_hum = f0_est <= 145.0 && formant_share < 0.22;
    let hum_under_whisper = f0_est <= 145.0 && formant_share < 0.35 && low_share < 0.55;
    let energy_weight = ((low_share - 0.12) / 0.33).clamp(0.0, 1.0);

    let voicing = if pure_hum || hum_under_whisper {
        (periodicity * 0.22).clamp(0.0, 1.0)
    } else {
        (periodicity * (0.35 + 0.65 * energy_weight)).clamp(0.0, 1.0)
    };

    let state = if voicing >= VOICED_THRESHOLD {
        VoiceState::Voiced
    } else {
        VoiceState::Whispered
    };
    let pitch_hz = (state == VoiceState::Voiced).then_some(f64::from(f0_est));

    FrameVoicing {
        state,
        voicing: f64::from(voicing),
        level_db,
        pitch_hz,
    }
}

/// Classifies an entire utterance by stepping 50 ms frames across `samples`.
/// An utterance is `Voiced` when at least 14% of active frames are voiced OR
/// 3 consecutive frames (~150 ms) are voiced (catching spoken leaks mid-whisper).
pub fn classify_utterance(samples: &[f32], sample_rate: u32) -> UtteranceVoicing {
    if samples.is_empty() || sample_rate < 4_000 {
        return UtteranceVoicing {
            state: VoiceState::Silent,
            voiced_ratio: 0.0,
            active_frames: 0,
            voiced_frames: 0,
            max_voiced_run: 0,
            mean_voicing: 0.0,
        };
    }

    let step = ((f64::from(sample_rate) * FRAME).round() as usize).max(64);
    let mut active_frames = 0usize;
    let mut voiced_frames = 0usize;
    let mut max_voiced_run = 0usize;
    let mut cur_run = 0usize;
    let mut voicing_sum = 0.0_f64;

    if samples.len() < step {
        let out = classify_frame(samples, sample_rate);
        if out.state != VoiceState::Silent {
            active_frames = 1;
            voicing_sum = out.voicing;
            if out.state == VoiceState::Voiced {
                voiced_frames = 1;
                max_voiced_run = 1;
            }
        }
    } else {
        for chunk in samples.chunks_exact(step) {
            let out = classify_frame(chunk, sample_rate);
            if out.state != VoiceState::Silent {
                active_frames += 1;
                voicing_sum += out.voicing;
                if out.state == VoiceState::Voiced {
                    voiced_frames += 1;
                    cur_run += 1;
                    if cur_run > max_voiced_run {
                        max_voiced_run = cur_run;
                    }
                } else {
                    cur_run = 0;
                }
            } else {
                cur_run = 0;
            }
        }
    }

    let voiced_ratio = if active_frames > 0 {
        voiced_frames as f64 / active_frames as f64
    } else {
        0.0
    };
    let mean_voicing = if active_frames > 0 {
        voicing_sum / active_frames as f64
    } else {
        0.0
    };
    let state = if active_frames == 0 {
        VoiceState::Silent
    } else if voiced_ratio >= 0.14 || max_voiced_run >= 3 {
        VoiceState::Voiced
    } else {
        VoiceState::Whispered
    };

    UtteranceVoicing {
        state,
        voiced_ratio,
        active_frames,
        voiced_frames,
        max_voiced_run,
        mean_voicing,
    }
}

/// Convenience predicate: true when `samples` contains active speech that stayed whispered.
pub fn is_whisper(samples: &[f32], sample_rate: u32) -> bool {
    let report = classify_utterance(samples, sample_rate);
    report.active_frames > 0 && report.state == VoiceState::Whispered
}
