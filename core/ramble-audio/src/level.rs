//! The level the engine hears.
//!
//! A port of `Packages/LocalASR/Sources/LocalASR/SpeechLevel.swift`, which is
//! the source of truth: the same frames, the same thresholds, and tests that
//! pin the same numbers. The measurements behind every constant are in
//! `research/level-2026-11`.
//!
//! Quiet speech under −70 dBFS is raised to −50 dBFS. Ordinary speech passes
//! through untouched, audio with no speech in it is never raised, and stretches
//! between pauses are intentionally not levelled so background talkers in pauses
//! are never amplified.

use std::borrow::Cow;
use std::ops::Range;

/// 20 ms at 16 kHz, the planner's frame.
const FRAME: usize = 320;

/// The 20 ms loudness of a piece and which of its frames are voiced.
///
/// A frame is voiced when it stands 6 dB above the piece's floor, its
/// 10th-percentile frame. The floor is never taken below −100 dBFS: a 16-bit
/// file rounds its quietest passages to digital zero, and with no lowest floor
/// every rounding speck would count as speech.
struct Voicing {
    envelope: Vec<f32>,
    threshold: f32,
}

const LOWEST_FLOOR: f32 = 1e-5;

impl Voicing {
    fn new(samples: &[f32]) -> Self {
        let envelope = envelope(samples);
        let mut sorted = envelope.clone();
        sorted.sort_by(f32::total_cmp);
        let floor = sorted.get(sorted.len() / 10).copied().unwrap_or(0.0);
        Voicing {
            envelope,
            threshold: 2.0 * floor.max(LOWEST_FLOOR),
        }
    }

    /// The power mean of the voiced frames in `frames`, and how many there are.
    fn level(&self, frames: Range<usize>) -> (f32, usize) {
        let mut power = 0.0f32;
        let mut voiced = 0;
        for &frame in &self.envelope[frames] {
            if frame > self.threshold {
                power += frame * frame;
                voiced += 1;
            }
        }
        let level = if voiced == 0 {
            0.0
        } else {
            (power / voiced as f32).sqrt()
        };
        (level, voiced)
    }
}

/// The RMS of every 20 ms frame after a second-order Butterworth high-pass at
/// 100 Hz, so rumble, hum and the swell of pink noise do not count as
/// loudness. The server's `Envelope` (`apps/cli/src/decode.rs`) and the Mac's
/// `LoudnessEnvelope`, computed the same way.
fn envelope(samples: &[f32]) -> Vec<f32> {
    const GAIN: f32 = 0.972_613_9;
    const A1: f32 = -1.944_477_7;
    const A2: f32 = 0.945_978;
    let (mut x1, mut x2, mut y1, mut y2) = (0.0f32, 0.0f32, 0.0f32, 0.0f32);
    let mut frames = Vec::with_capacity(samples.len().div_ceil(FRAME));
    let (mut sum, mut count) = (0.0f32, 0usize);
    for &sample in samples {
        let high = GAIN * (sample - 2.0 * x1 + x2) - A1 * y1 - A2 * y2;
        (x2, x1, y2, y1) = (x1, sample, y1, high);
        sum += high * high;
        count += 1;
        if count == FRAME {
            frames.push((sum / count as f32).sqrt());
            (sum, count) = (0.0, 0);
        }
    }
    if count > 0 {
        frames.push((sum / count as f32).sqrt());
    }
    frames
}

/// Speech quieter than this is raised: −70 dBFS. The model reads speech about
/// as well anywhere from −20 to −60 dBFS and loses words below it, and no clean
/// clip of the 1,422 test clips is quieter than −68.5 dBFS.
pub const QUIETEST_SPEECH: f32 = 3.162_277_7e-4;
/// Where quiet speech is raised to: −50 dBFS, where the quiet test clips
/// lost the fewest words.
pub const QUIET_TARGET: f32 = 3.162_277_7e-3;
/// Neither rule raises anything by more than 40 dB.
pub const LARGEST_GAIN: f32 = 100.0;
/// 0.1 s of voiced frames: under this a piece holds no speech, the planner's
/// click rule.
const LEAST_VOICED_SPEECH: usize = 5;

/// What a piece is multiplied by so its speech is not too quiet: 1 unless the
/// speech is under [`QUIETEST_SPEECH`], and always 1 for a piece without speech,
/// since louder noise is only more for the model to mistake for words.
pub fn quiet_speech_gain(samples: &[f32]) -> f32 {
    let voicing = Voicing::new(samples);
    let (level, voiced) = voicing.level(0..voicing.envelope.len());
    if voiced < LEAST_VOICED_SPEECH || level >= QUIETEST_SPEECH {
        return 1.0;
    }
    (QUIET_TARGET / level).min(LARGEST_GAIN)
}

/// What the engine hears of a piece: quiet speech raised; ordinary speech is
/// returned as it came without copying.
pub fn levelled(samples: &[f32]) -> Cow<'_, [f32]> {
    let gain = quiet_speech_gain(samples);
    if gain == 1.0 {
        return Cow::Borrowed(samples);
    }
    Cow::Owned(samples.iter().map(|sample| sample * gain).collect())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn amplitude(dbfs: f32) -> f32 {
        10f32.powf(dbfs / 20.0)
    }

    fn dbfs(amplitude: f32) -> f32 {
        20.0 * amplitude.log10()
    }

    /// Speech-like noise at `dbfs` RMS whose 20 ms frames swing by up to
    /// ±`swing` around the level. The Swift tests' generator, number for
    /// number.
    fn speech(seconds: f64, at: f32, seed: u32, swing: f32) -> Vec<f32> {
        let level = amplitude(at) * 3f32.sqrt();
        let mut frame_state = seed.wrapping_mul(2_654_435_761).wrapping_add(1);
        let mut noise = seed.wrapping_mul(747_796_405).wrapping_add(2_891_336_453);
        let mut loudness = 1.0f32;
        (0..(seconds * 16_000.0) as usize)
            .map(|index| {
                if index % 320 == 0 {
                    frame_state = frame_state
                        .wrapping_mul(1_664_525)
                        .wrapping_add(1_013_904_223);
                    loudness =
                        1.0 - swing + 2.0 * swing * (frame_state >> 8) as f32 / (1u32 << 24) as f32;
                }
                noise = noise.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
                level * loudness * ((noise >> 8) as f32 / (1u32 << 23) as f32 - 1.0)
            })
            .collect()
    }

    fn silence(seconds: f64) -> Vec<f32> {
        vec![0.0; (seconds * 16_000.0) as usize]
    }

    fn join(parts: &[Vec<f32>]) -> Vec<f32> {
        parts.concat()
    }

    fn rms(samples: &[f32]) -> f32 {
        dbfs((samples.iter().map(|s| s * s).sum::<f32>() / samples.len() as f32).sqrt())
    }

    fn seconds(from: f64, to: f64) -> Range<usize> {
        (from * 16_000.0) as usize..(to * 16_000.0) as usize
    }

    #[test]
    fn speech_at_an_ordinary_level_passes_through_untouched() {
        for level in [-20.0, -40.0, -60.0, -68.0] {
            let piece = join(&[silence(1.0), speech(8.0, level, 1, 0.4), silence(1.0)]);
            assert_eq!(quiet_speech_gain(&piece), 1.0, "{level} dBFS");
            assert!(matches!(levelled(&piece), Cow::Borrowed(_)), "{level} dBFS");
        }
    }

    #[test]
    fn quiet_speech_is_raised_to_minus_fifty_decibels() {
        for level in [-72.0f32, -80.0, -88.0] {
            let piece = join(&[silence(1.0), speech(8.0, level, 1, 0.4), silence(1.0)]);
            let raised = levelled(&piece);
            assert!(
                (dbfs(quiet_speech_gain(&piece)) - (-50.0 - level)).abs() < 0.5,
                "{level} dBFS"
            );
            assert!(
                (rms(&raised[seconds(1.0, 9.0)]) + 50.0).abs() < 0.5,
                "{level} dBFS"
            );
        }
    }

    #[test]
    fn the_gain_is_at_most_forty_decibels() {
        let piece = join(&[silence(1.0), speech(8.0, -93.0, 1, 0.1), silence(1.0)]);
        assert_eq!(quiet_speech_gain(&piece), 100.0);
    }

    #[test]
    fn a_piece_without_speech_is_never_raised() {
        let pieces = [
            ("digital silence", silence(10.0)),
            ("steady noise at -80 dBFS", speech(10.0, -80.0, 1, 0.05)),
            ("steady noise at -95 dBFS", speech(10.0, -95.0, 1, 0.05)),
            (
                "a click in silence",
                join(&[silence(5.0), speech(0.06, -75.0, 1, 0.4), silence(5.0)]),
            ),
            ("nothing at all", Vec::new()),
        ];
        for (name, piece) in pieces {
            assert_eq!(quiet_speech_gain(&piece), 1.0, "{name}");
            assert!(matches!(levelled(&piece), Cow::Borrowed(_)), "{name}");
        }
    }

    /// The number the Swift suite pins for the same audio, so the two ports
    /// cannot drift apart unnoticed.
    #[test]
    fn the_numbers_match_the_mac() {
        let quiet = join(&[silence(1.0), speech(8.0, -80.0, 1, 0.4), silence(1.0)]);
        assert!((quiet_speech_gain(&quiet) - PINNED_QUIET_GAIN).abs() < 1e-3 * PINNED_QUIET_GAIN);
    }

    #[test]
    fn quieter_voice_in_a_pause_is_not_amplified() {
        let speaker = speech(6.0, -37.0, 1, 0.4);
        let background = speech(6.0, -53.0, 2, 0.4);
        for (first, second, name) in [
            (&speaker, &background, "after"),
            (&background, &speaker, "before"),
        ] {
            let piece = join(&[
                silence(2.0),
                first.clone(),
                silence(0.5),
                second.clone(),
                silence(1.0),
            ]);
            assert!(
                matches!(levelled(&piece), Cow::Borrowed(_)),
                "pause voice must stay untouched: {name}"
            );
        }
    }

    const PINNED_QUIET_GAIN: f32 = 31.126_837;
}
