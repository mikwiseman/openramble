//! The noise: five loops mixed into one sound, without a click and without an
//! allocation while it plays.

use std::f64::consts::PI;

use crate::{Guest, FRAME};

const GUEST_COUNT: usize = Guest::ALL.len();
const DEFAULT_RATE: u32 = 48_000;
const SILENCE_DB: f64 = -120.0;

/// Smooth C2 soft knee above this level: transparent below it, bounded by 1.0
/// above it, and with slope in (0, 1] everywhere so jumps never grow.
const KNEE: f64 = 0.8;
const HEADROOM: f64 = 1.0 - KNEE;

/// Half-width of the Kaiser-windowed sinc filter when upsampling (16 taps).
const FILTER_HALF: usize = 8;
/// Cap on half-width for strong downsampling so extreme ratios stay bounded.
const MAX_FILTER_HALF: usize = 64;
/// Kaiser shape parameter: ~68 dB stopband attenuation and <0.02 dB passband
/// droop up to 0.75 of Nyquist.
const KAISER_BETA: f64 = 6.5;
/// Fractional phase table resolution: table interpolation error is below -100 dB.
const FILTER_PHASES: usize = 256;

const SEED_STEP: u64 = 0x9e37_79b9_7f4a_7c15;

#[derive(Debug, Clone, Copy, Default)]
struct Ramp {
    value: f64,
    target: f64,
    step: f64,
    left: usize,
}

impl Ramp {
    fn to(&mut self, target: f64, seconds: f64, rate: u32) {
        let target = if target.is_finite() { target } else { 0.0 };
        self.target = target;
        if rate == 0 || !seconds.is_finite() || seconds <= 0.0 || target == self.value {
            self.value = target;
            self.step = 0.0;
            self.left = 0;
            return;
        }
        let steps = (seconds * f64::from(rate))
            .round()
            .clamp(1.0, usize::MAX as f64) as usize;
        self.left = steps;
        self.step = (target - self.value) / steps as f64;
    }

    #[inline]
    fn next(&mut self) -> f64 {
        if self.left > 0 {
            self.left -= 1;
            if self.left == 0 {
                self.value = self.target;
                self.step = 0.0;
            } else {
                self.value += self.step;
            }
        }
        self.value
    }
}

#[derive(Debug, Default)]
struct Slot {
    samples: Vec<f32>,
    pos: usize,
    gain: Ramp,
    active: bool,
    /// Samples advanced since this guest last entered, used to bound `loud`.
    played: usize,
}

#[derive(Debug)]
pub struct Crowd {
    rate: u32,
    slots: [Slot; GUEST_COUNT],
    volume: Ramp,
    played_ring: Vec<f32>,
    played_pos: usize,
    seed: u64,
}

impl Default for Crowd {
    fn default() -> Self {
        Crowd::new(DEFAULT_RATE)
    }
}

impl Crowd {
    /// `rate` is what the loudspeaker takes, for example 48 000.
    pub fn new(rate: u32) -> Crowd {
        let window = if rate == 0 {
            0
        } else {
            (f64::from(rate) * FRAME).round().max(1.0) as usize
        };
        Crowd {
            rate,
            slots: std::array::from_fn(|_| Slot::default()),
            volume: Ramp::default(),
            played_ring: vec![0.0; window],
            played_pos: 0,
            seed: SEED_STEP,
        }
    }

    /// Give a guest their loop: mono, at `rate`. Before that they are silent.
    pub fn lend(&mut self, guest: Guest, sound: Vec<f32>, rate: u32) {
        let idx = guest_index(guest);
        let input_len = sound.len();
        let resampled = if sound.is_empty() || rate == 0 || self.rate == 0 {
            Vec::new()
        } else if rate == self.rate {
            let mut clean = sound;
            for sample in &mut clean {
                if !sample.is_finite() {
                    *sample = 0.0;
                }
            }
            clean
        } else {
            resample_loop(&sound, rate, self.rate)
        };

        // Mix guest order and loop lengths so starting places differ without a clock or RNG.
        self.seed = mix64(
            self.seed.wrapping_add(SEED_STEP)
                ^ ((idx as u64 + 1) << 48)
                ^ (input_len as u64)
                ^ (resampled.len() as u64).rotate_left(17),
        );

        let start = if self.slots[idx].active && !resampled.is_empty() {
            self.next_start(idx, resampled.len())
        } else {
            0
        };
        let slot = &mut self.slots[idx];
        slot.samples = resampled;
        slot.pos = start;
        slot.played = 0;
    }

    /// Exactly these make noise, each with its share, reached within `seconds`.
    pub fn guests(&mut self, shares: &[(Guest, f64)], seconds: f64) {
        let mut targets = [0.0_f64; GUEST_COUNT];
        for &(guest, share) in shares {
            targets[guest_index(guest)] = if share.is_finite() {
                share.max(0.0)
            } else {
                0.0
            };
        }

        for (idx, target) in targets.into_iter().enumerate() {
            if target > 0.0 && !self.slots[idx].active {
                let len = self.slots[idx].samples.len();
                let start = self.next_start(idx, len);
                let slot = &mut self.slots[idx];
                slot.pos = start;
                slot.played = 0;
                slot.active = true;
            }
            let slot = &mut self.slots[idx];
            slot.gain.to(target, seconds, self.rate);
            if slot.gain.value == 0.0 && slot.gain.left == 0 {
                slot.active = false;
                slot.played = 0;
            }
        }
    }

    /// The loudness of all together, 0...1, reached within `seconds`.
    pub fn volume(&mut self, volume: f64, seconds: f64) {
        let target = if volume.is_finite() {
            volume.clamp(0.0, 1.0)
        } else {
            0.0
        };
        self.volume.to(target, seconds, self.rate);
    }

    /// The next samples, mono. Never allocates, never waits.
    pub fn fill(&mut self, out: &mut [f32]) {
        if out.is_empty() {
            return;
        }
        if self.rate == 0 {
            out.fill(0.0);
            return;
        }

        for dst in out.iter_mut() {
            let vol = self.volume.next();
            let mut sum = 0.0_f64;
            for slot in &mut self.slots {
                if !slot.active {
                    continue;
                }
                let gain = slot.gain.next();
                if !slot.samples.is_empty() {
                    let sample = slot.samples[slot.pos];
                    slot.pos += 1;
                    if slot.pos == slot.samples.len() {
                        slot.pos = 0;
                    }
                    slot.played = slot.played.saturating_add(1);
                    sum += f64::from(sample) * gain;
                }
                if gain == 0.0 && slot.gain.left == 0 {
                    slot.active = false;
                    slot.played = 0;
                }
            }
            *dst = soft_limit(sum * vol);
        }

        self.record_played(out);
    }

    /// How loud the last FRAME of what `fill` gave was, in dB.
    pub fn played(&self) -> f64 {
        if self.played_ring.is_empty() {
            return SILENCE_DB;
        }
        let sum_sq: f64 = self
            .played_ring
            .iter()
            .map(|&sample| {
                let s = f64::from(sample);
                s * s
            })
            .sum();
        decibels(sum_sq / self.played_ring.len() as f64)
    }

    /// How loud a guest is by themselves now, 0...1. Only drawn.
    pub fn loud(&self, guest: Guest) -> f32 {
        if self.volume.value <= 0.0 || self.played_ring.is_empty() {
            return 0.0;
        }
        let slot = &self.slots[guest_index(guest)];
        if !slot.active || slot.gain.value <= 0.0 || slot.samples.is_empty() || slot.played == 0 {
            return 0.0;
        }
        let window = self.played_ring.len();
        let count = slot.played.min(window);
        let len = slot.samples.len();
        let mut sum_sq = 0.0_f64;
        let mut idx = slot.pos;
        for _ in 0..count {
            idx = if idx == 0 { len - 1 } else { idx - 1 };
            let s = f64::from(slot.samples[idx]);
            sum_sq += s * s;
        }
        let db = decibels(sum_sq / window as f64);
        ((db + 38.0) / 28.0).clamp(0.0, 1.0) as f32
    }

    fn next_start(&mut self, idx: usize, len: usize) -> usize {
        if len <= 1 {
            return 0;
        }
        self.seed =
            mix64(self.seed.wrapping_add(SEED_STEP) ^ ((idx as u64 + 1) << 32) ^ (len as u64));
        (self.seed as usize) % len
    }

    fn record_played(&mut self, out: &[f32]) {
        let ring_len = self.played_ring.len();
        if ring_len == 0 {
            return;
        }
        if out.len() >= ring_len {
            self.played_ring
                .copy_from_slice(&out[out.len() - ring_len..]);
            self.played_pos = 0;
            return;
        }
        let first = (ring_len - self.played_pos).min(out.len());
        self.played_ring[self.played_pos..self.played_pos + first].copy_from_slice(&out[..first]);
        let rest = out.len() - first;
        if rest > 0 {
            self.played_ring[..rest].copy_from_slice(&out[first..]);
            self.played_pos = rest;
        } else {
            self.played_pos += first;
            if self.played_pos == ring_len {
                self.played_pos = 0;
            }
        }
    }
}

fn guest_index(guest: Guest) -> usize {
    match guest {
        Guest::Radio => 0,
        Guest::Cafe => 1,
        Guest::Neighbours => 2,
        Guest::Band => 3,
        Guest::Goose => 4,
    }
}

fn sanitize(sample: f32) -> f32 {
    if sample.is_finite() {
        sample
    } else {
        0.0
    }
}

fn decibels(power: f64) -> f64 {
    if power > 0.0 {
        (10.0 * power.log10()).max(SILENCE_DB)
    } else {
        SILENCE_DB
    }
}

#[inline]
fn soft_limit(sample: f64) -> f32 {
    let abs = sample.abs();
    if abs <= KNEE {
        return sample as f32;
    }
    if !abs.is_finite() {
        return 0.0;
    }
    let shaped = KNEE + HEADROOM * ((abs - KNEE) / HEADROOM).tanh();
    (shaped.copysign(sample) as f32).clamp(-1.0, 1.0)
}

/// SplitMix64 finalizer: spreads small differences in order or length across all bits.
fn mix64(mut x: u64) -> u64 {
    x = (x ^ (x >> 30)).wrapping_mul(0xbf58_476d_1ce4_e5b9);
    x = (x ^ (x >> 27)).wrapping_mul(0x94d0_49bb_1331_11eb);
    x ^ (x >> 31)
}

fn sinc(x: f64) -> f64 {
    if x.abs() < 1e-12 {
        1.0
    } else {
        let px = PI * x;
        px.sin() / px
    }
}

/// Zeroth-order modified Bessel function of the first kind, for the Kaiser window.
fn bessel_i0(x: f64) -> f64 {
    let mut sum = 1.0;
    let mut term = 1.0;
    let half_sq = 0.25 * x * x;
    for k in 1..32 {
        let kf = f64::from(k);
        term *= half_sq / (kf * kf);
        sum += term;
        if term < 1e-15 * sum {
            break;
        }
    }
    sum
}

#[inline]
fn dot(samples: &[f32], weights: &[f32]) -> f32 {
    let mut acc = 0.0_f32;
    for (&s, &w) in samples.iter().zip(weights) {
        acc += s * w;
    }
    acc
}

/// Resample a periodic loop from `from_rate` to `to_rate` with circular
/// boundaries so the seam is filtered like every interior sample.
///
/// It takes a while and allocates. Whoever shares a `Crowd` with the thread of
/// a loudspeaker calls it outside of the lock, and lends the result.
pub fn resample_loop(input: &[f32], from_rate: u32, to_rate: u32) -> Vec<f32> {
    if input.is_empty() || from_rate == 0 || to_rate == 0 {
        return Vec::new();
    }
    let in_len = input.len();
    let out_len = ((in_len as f64) * f64::from(to_rate) / f64::from(from_rate))
        .round()
        .max(1.0) as usize;
    let step = in_len as f64 / out_len as f64;
    let down_ratio = (1.0 / step).min(1.0);
    let (cutoff, half) = if down_ratio < 1.0 {
        let half = (FILTER_HALF as f64 / down_ratio).ceil() as usize;
        (0.92 * down_ratio, half.clamp(FILTER_HALF, MAX_FILTER_HALF))
    } else {
        (1.0, FILTER_HALF)
    };
    let taps = 2 * half;
    let left = half - 1;

    // Precompute polyphase filter rows so the sample loop does no trigonometry.
    let i0_beta = bessel_i0(KAISER_BETA);
    let mut table = vec![0.0_f32; (FILTER_PHASES + 1) * taps];
    let mut row_f64 = vec![0.0_f64; taps];
    for p in 0..=FILTER_PHASES {
        let frac = p as f64 / FILTER_PHASES as f64;
        let mut row_sum = 0.0_f64;
        for (t, cell) in row_f64.iter_mut().enumerate() {
            let j = t as isize - left as isize;
            let x = frac - j as f64;
            let u = x / half as f64;
            let weight = if u.abs() >= 1.0 {
                0.0
            } else {
                let win = bessel_i0(KAISER_BETA * (1.0 - u * u).sqrt()) / i0_beta;
                cutoff * sinc(cutoff * x) * win
            };
            *cell = weight;
            row_sum += weight;
        }
        let inv = if row_sum != 0.0 { 1.0 / row_sum } else { 1.0 };
        let dst = &mut table[p * taps..(p + 1) * taps];
        for (out_w, &w) in dst.iter_mut().zip(&row_f64) {
            *out_w = (w * inv) as f32;
        }
    }

    // Pad both ends circularly so the inner loop reads contiguous slices.
    let mut ring = Vec::with_capacity(in_len + taps);
    for r in 0..(in_len + taps) {
        let src_idx = (r as isize - left as isize).rem_euclid(in_len as isize) as usize;
        ring.push(sanitize(input[src_idx]));
    }

    let mut out = Vec::with_capacity(out_len);
    for k in 0..out_len {
        let pos = k as f64 * step;
        let floor = pos.floor();
        let base = (floor as usize) % in_len;
        let frac = pos - floor;

        if cutoff == 1.0 && frac == 0.0 {
            out.push(ring[base + left]);
            continue;
        }

        let phase = frac * FILTER_PHASES as f64;
        let p0 = (phase.floor() as usize).min(FILTER_PHASES - 1);
        let blend = (phase - p0 as f64) as f32;
        let window = &ring[base..base + taps];
        let w0 = &table[p0 * taps..(p0 + 1) * taps];
        let sample = if blend == 0.0 {
            dot(window, w0)
        } else {
            let w1 = &table[(p0 + 1) * taps..(p0 + 2) * taps];
            let a = dot(window, w0);
            let b = dot(window, w1);
            a + (b - a) * blend
        };
        out.push(sample);
    }

    out
}
