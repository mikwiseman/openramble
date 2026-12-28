//! Half of the sound cleaner's sound and half of the recorded one: what is read
//! of a take in which others speak too (`VoiceCleaning`).
//!
//! Pure port of `HalfCleaned.swift` in `Packages/DictationCore`.
//!
//! The cleaner gives a voice back upside down and about 15 dB quieter. One
//! least-squares scalar factor for the whole take puts phase and level right
//! before mixing 50/50 with the recorded sound.

use std::ops::Range;

/// How much of the mixed sound comes from the scaled cleaned sound (`0.5`).
pub const SHARE: f32 = 0.5;

/// Mixes `recorded` and `cleaned` 50/50 after fitting one least-squares scale
/// factor `dot(recorded, cleaned) / dot(cleaned, cleaned)`.
///
/// Returns `None` when the lengths differ, when `cleaned` is empty or silent,
/// or when the factor is non-finite.
pub fn mix(recorded: &[f32], cleaned: &[f32]) -> Option<Vec<f32>> {
    if recorded.len() != cleaned.len() {
        return None;
    }
    mix_stretch(recorded, cleaned, 0..recorded.len())
}

/// Mixes a `stretch` of a take that is still being spoken, where more is
/// recorded than cleaned (`cleaned.len() <= recorded.len()`). The scale factor
/// is fitted over all of `cleaned`.
pub fn mix_stretch(recorded: &[f32], cleaned: &[f32], stretch: Range<usize>) -> Option<Vec<f32>> {
    if stretch.start > stretch.end || stretch.end > cleaned.len() || cleaned.len() > recorded.len()
    {
        return None;
    }
    let factor = fit_factor(cleaned, recorded)?;
    let of_cleaned = SHARE * factor;
    let of_recorded = 1.0 - SHARE;
    let mut out = Vec::with_capacity(stretch.len());
    for index in stretch {
        out.push(of_cleaned * cleaned[index] + of_recorded * recorded[index]);
    }
    Some(out)
}

/// Least-squares scalar bringing `cleaned` nearest to `recorded[..cleaned.len()]`.
fn fit_factor(cleaned: &[f32], recorded: &[f32]) -> Option<f32> {
    let mut both = 0.0_f64;
    let mut own = 0.0_f64;
    for (&r, &c) in recorded.iter().zip(cleaned.iter()) {
        let sample = f64::from(c);
        both += f64::from(r) * sample;
        own += sample * sample;
    }
    let factor = (both / own) as f32;
    factor.is_finite().then_some(factor)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sine(n: usize, freq: f32) -> Vec<f32> {
        (0..n)
            .map(|i| (2.0 * std::f32::consts::PI * freq * (i as f32 / 16_000.0)).sin())
            .collect()
    }

    #[test]
    fn inverted_and_quiet_cleaned_sound_is_restored_to_owner() {
        let owner = sine(4_000, 180.0);
        let stranger = sine(4_000, 410.0);
        let recorded: Vec<f32> = owner.iter().zip(&stranger).map(|(o, s)| o + s).collect();
        let cleaned: Vec<f32> = owner.iter().map(|o| -o / 5.45).collect();

        let mixed = mix(&recorded, &cleaned).expect("valid mix");
        assert_eq!(mixed.len(), recorded.len());
        // With orthogonal sines, factor ~ -5.45, so mix = owner + 0.5 * stranger.
        for i in 0..mixed.len() {
            let expected = owner[i] + 0.5 * stranger[i];
            assert!((mixed[i] - expected).abs() < 1e-3);
        }
    }

    #[test]
    fn refuses_silence_mismatch_out_of_range_and_non_finite() {
        let rec = sine(1_000, 200.0);
        assert!(mix(&rec, &vec![0.0; 1_000]).is_none());
        assert!(mix(&rec, &rec[..999]).is_none());
        assert!(mix(&[], &[]).is_none());
        assert!(mix_stretch(&rec, &rec[..500], 0..501).is_none());
        let reversed = Range {
            start: 400,
            end: 200,
        };
        assert!(mix_stretch(&rec, &rec[..500], reversed).is_none());
        let mut bad = rec.clone();
        bad[10] = f32::NAN;
        assert!(mix(&rec, &bad).is_none());
    }
}
