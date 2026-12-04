//! The last step before the engine sees the audio.

/// What the recognizer requires. Everything is resampled to this.
pub const ENGINE_SAMPLE_RATE: u32 = 16_000;

/// Bring a clip to a level the engine reads well ([`crate::level::levelled`]).
///
/// Short clips are passed through without appending digital zeros: `ore`
/// already returns cleanly on clips shorter than three mel frames, while
/// synthetic 0.0 padding shifts per-clip mel normalization and suppresses
/// short phrases. Returns the input untouched when its level is ordinary, so
/// the common case allocates nothing.
pub fn prepare_for_engine(samples: &[f32]) -> std::borrow::Cow<'_, [f32]> {
    crate::level::levelled(samples)
}

/// Fold interleaved channels down to mono by averaging.
///
/// Averaging rather than taking the first channel: on a stereo input where the
/// speaker is closer to one microphone, dropping a channel throws away half the
/// signal-to-noise the device collected.
pub fn to_mono(interleaved: &[f32], channels: u16) -> Vec<f32> {
    to_mono_with(interleaved, channels, |&sample| sample)
}

/// Convert samples to normalized floats while folding their channels down to mono.
pub fn to_mono_with<T>(interleaved: &[T], channels: u16, to_float: impl Fn(&T) -> f32) -> Vec<f32> {
    if channels <= 1 {
        return interleaved.iter().map(to_float).collect();
    }
    interleaved
        .chunks(usize::from(channels))
        .map(|frame| frame.iter().map(&to_float).sum::<f32>() / frame.len() as f32)
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_short_clip_is_not_padded_with_digital_zeros() {
        let samples = vec![0.25; 100];
        let prepared = prepare_for_engine(&samples);
        assert!(matches!(prepared, std::borrow::Cow::Borrowed(_)));
        assert_eq!(prepared.len(), 100);
        assert_eq!(prepared[0], 0.25);
        assert_eq!(*prepared.last().unwrap(), 0.25);
    }

    #[test]
    fn a_normal_clip_is_passed_through_without_copying() {
        let samples = vec![0.25; 20_001];
        let prepared = prepare_for_engine(&samples);
        assert!(matches!(prepared, std::borrow::Cow::Borrowed(_)));
        assert_eq!(prepared.len(), samples.len());
    }

    #[test]
    fn an_empty_clip_stays_empty() {
        let prepared = prepare_for_engine(&[]);
        assert!(prepared.is_empty());
    }

    #[test]
    fn stereo_folds_down_by_averaging_both_channels() {
        // Averaging, not picking a channel: a speaker closer to one microphone
        // would otherwise lose half the signal the device collected.
        assert_eq!(to_mono(&[1.0, 0.0, 0.5, 0.5], 2), vec![0.5, 0.5]);
        assert_eq!(to_mono(&[1.0, 2.0, 3.0], 1), vec![1.0, 2.0, 3.0]);
    }
}
