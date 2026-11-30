//! The level the engine hears.
//!
//! A port of `Packages/LocalASR/Sources/LocalASR/SpeechLevel.swift`, which is
//! the source of truth: the same frames, the same thresholds, and tests that
//! pin the same numbers. The measurements behind every constant are in
//! `research/level-2026-11`.
//!
//! Two rules, applied in this order to each run the engine is given:
//!
//! 1. The stretches between pauses are brought to one level. A quieter
//!    recording joined to a louder one in another language is dropped by the
//!    model; brought to the louder one's level, it mostly is not.
//! 2. Quiet speech is raised. Under −70 dBFS the model loses words, so speech
//!    that quiet is raised to −50 dBFS.
//!
//! Ordinary speech passes through untouched, and audio with no speech in it is
//! never raised.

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

/// 0.3 s of unvoiced frames separate two stretches.
const PAUSE_FRAMES: usize = 15;
/// 1 s of voiced frames make a stretch; anything shorter, a breath or a cough,
/// only rides the gain around it.
const LEAST_VOICED_STRETCH: usize = 50;
/// 10 dB: a stretch closer than this to the loudest one is left alone.
pub const STRETCH_SPREAD: f32 = 3.162_277_7;

/// A stretch: its frames and its level.
#[derive(Debug, Clone, PartialEq)]
pub struct Stretch {
    pub frames: Range<usize>,
    pub level: f32,
}

/// The stretches of a piece, in order: speech that no pause of 0.3 s or more
/// interrupts, holding at least a second of voiced frames.
pub fn stretches(samples: &[f32]) -> Vec<Stretch> {
    let voicing = Voicing::new(samples);
    let mut runs: Vec<Range<usize>> = Vec::new();
    for (frame, &loudness) in voicing.envelope.iter().enumerate() {
        if loudness <= voicing.threshold {
            continue;
        }
        match runs.last_mut() {
            Some(last) if frame - last.end < PAUSE_FRAMES => last.end = frame + 1,
            _ => runs.push(frame..frame + 1),
        }
    }
    runs.into_iter()
        .filter_map(|run| {
            let (level, voiced) = voicing.level(run.clone());
            (voiced >= LEAST_VOICED_STRETCH).then_some(Stretch { frames: run, level })
        })
        .collect()
}

/// The gain of each stretch: the loudest one's level over its own when that is
/// more than [`STRETCH_SPREAD`], at most [`LARGEST_GAIN`], otherwise 1.
pub fn stretch_gains(stretches: &[Stretch]) -> Vec<f32> {
    let loudest = stretches.iter().map(|s| s.level).fold(0.0f32, f32::max);
    stretches
        .iter()
        .map(|stretch| {
            let ratio = loudest / stretch.level;
            if ratio > STRETCH_SPREAD {
                ratio.min(LARGEST_GAIN)
            } else {
                1.0
            }
        })
        .collect()
}

/// The piece with its stretches brought to one level. The gain holds over each
/// stretch and slides across each pause, so the engine hears no step.
pub fn level_stretches(samples: &[f32]) -> Cow<'_, [f32]> {
    let found = stretches(samples);
    let gain = stretch_gains(&found);
    if gain.iter().all(|&g| g == 1.0) {
        return Cow::Borrowed(samples);
    }
    let mut out = samples.to_vec();
    let at = |frame: usize| (frame * FRAME).min(samples.len());
    for (index, stretch) in found.iter().enumerate() {
        // From the end of the previous stretch, or the start of the piece, to
        // the end of this one: a slide across the pause, then a hold.
        let from = if index == 0 {
            0
        } else {
            at(found[index - 1].frames.end)
        };
        let start = at(stretch.frames.start);
        let end = if index == found.len() - 1 {
            samples.len()
        } else {
            at(stretch.frames.end)
        };
        let previous = gain[index.saturating_sub(1)];
        for (step, value) in out[from..start].iter_mut().enumerate() {
            let through = (step + 1) as f32 / (start - from + 1) as f32;
            *value *= previous + (gain[index] - previous) * through;
        }
        for value in &mut out[start..end] {
            *value *= gain[index];
        }
    }
    Cow::Owned(out)
}

/// What the engine hears of a piece: its stretches brought to one level, then
/// quiet speech raised. Ordinary speech is returned as it came.
pub fn levelled(samples: &[f32]) -> Cow<'_, [f32]> {
    let stretched = level_stretches(samples);
    let gain = quiet_speech_gain(&stretched);
    if gain == 1.0 {
        return stretched;
    }
    Cow::Owned(stretched.iter().map(|sample| sample * gain).collect())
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

    #[test]
    fn one_voice_at_one_level_is_left_alone() {
        let piece = join(&[
            silence(2.0),
            speech(6.0, -40.0, 1, 0.4),
            silence(0.5),
            speech(6.0, -46.0, 2, 0.4),
            silence(1.0),
        ]);
        assert!(matches!(level_stretches(&piece), Cow::Borrowed(_)));
    }

    #[test]
    fn a_quieter_stretch_after_a_pause_is_brought_to_the_louder_ones_level() {
        let loud = speech(6.0, -37.0, 1, 0.4);
        let quiet = speech(6.0, -53.0, 2, 0.4);
        for (first, second, name) in [
            (&loud, &quiet, "quiet second"),
            (&quiet, &loud, "quiet first"),
        ] {
            let piece = join(&[
                silence(2.0),
                first.clone(),
                silence(0.5),
                second.clone(),
                silence(1.0),
            ]);
            let levelled = level_stretches(&piece);
            assert_eq!(levelled.len(), piece.len(), "{name}");
            assert!(
                (rms(&levelled[seconds(2.0, 8.0)]) + 37.0).abs() < 0.5,
                "{name}"
            );
            assert!(
                (rms(&levelled[seconds(8.5, 14.5)]) + 37.0).abs() < 0.5,
                "{name}"
            );
            let louder = if first == &loud {
                seconds(2.0, 8.0)
            } else {
                seconds(8.5, 14.5)
            };
            assert_eq!(
                levelled[louder.clone()],
                piece[louder],
                "the louder stretch is untouched: {name}"
            );
        }
    }

    #[test]
    fn a_short_quiet_sound_is_not_a_stretch() {
        let piece = join(&[
            silence(2.0),
            speech(6.0, -37.0, 1, 0.4),
            silence(0.5),
            speech(0.6, -60.0, 2, 0.4),
            silence(2.0),
        ]);
        assert!(matches!(level_stretches(&piece), Cow::Borrowed(_)));
    }

    #[test]
    fn a_pause_shorter_than_a_third_of_a_second_does_not_separate() {
        let piece = join(&[
            silence(2.0),
            speech(6.0, -37.0, 1, 0.4),
            silence(0.2),
            speech(6.0, -53.0, 2, 0.4),
            silence(1.0),
        ]);
        assert!(matches!(level_stretches(&piece), Cow::Borrowed(_)));
    }

    #[test]
    fn a_stretch_is_raised_by_at_most_forty_decibels() {
        let piece = join(&[
            silence(2.0),
            speech(6.0, -20.0, 1, 0.4),
            silence(0.5),
            speech(6.0, -75.0, 2, 0.4),
            silence(1.0),
        ]);
        let levelled = level_stretches(&piece);
        let raised = rms(&levelled[seconds(8.5, 14.5)]) - rms(&piece[seconds(8.5, 14.5)]);
        assert!((raised - 40.0).abs() < 0.01, "{raised}");
    }

    #[test]
    fn the_gain_slides_across_the_pause() {
        let hum = speech(14.5, -90.0, 9, 0.02);
        let piece: Vec<f32> = join(&[
            silence(2.0),
            speech(6.0, -37.0, 1, 0.4),
            silence(0.5),
            speech(6.0, -53.0, 2, 0.4),
        ])
        .iter()
        .zip(&hum)
        .map(|(a, b)| a + b)
        .collect();
        let levelled = level_stretches(&piece);
        let gains: Vec<f32> = levelled
            .iter()
            .zip(&piece)
            .map(|(out, given)| if *given == 0.0 { 1.0 } else { out / given })
            .collect();
        let pause = seconds(8.0, 8.5);
        assert!((gains[pause.start - 1] - 1.0).abs() < 0.01);
        assert!((dbfs(gains[pause.end + 16_000]) - 16.0).abs() < 0.6);
        let steps = gains[pause.clone()].windows(2).map(|w| (w[1] - w[0]).abs());
        assert!(steps.fold(0.0, f32::max) < 0.01, "no step inside the pause");
        assert!(
            gains[pause].windows(2).all(|w| w[1] >= w[0] - 1e-4),
            "the gain only climbs"
        );
    }

    /// The numbers the Swift suite pins for the same audio, so the two ports
    /// cannot drift apart unnoticed.
    #[test]
    fn the_numbers_match_the_mac() {
        let quiet = join(&[silence(1.0), speech(8.0, -80.0, 1, 0.4), silence(1.0)]);
        assert!((quiet_speech_gain(&quiet) - PINNED_QUIET_GAIN).abs() < 1e-3 * PINNED_QUIET_GAIN);
        let piece = join(&[
            silence(2.0),
            speech(6.0, -37.0, 1, 0.4),
            silence(0.5),
            speech(6.0, -53.0, 2, 0.4),
            silence(1.0),
        ]);
        let found = stretches(&piece);
        assert_eq!(
            found.iter().map(|s| s.frames.clone()).collect::<Vec<_>>(),
            PINNED_STRETCH_FRAMES
        );
        let gains = stretch_gains(&found);
        assert_eq!(gains[0], 1.0);
        assert!((gains[1] - PINNED_STRETCH_GAIN).abs() < 1e-3 * PINNED_STRETCH_GAIN);
    }

    const PINNED_QUIET_GAIN: f32 = 31.126_837;
    const PINNED_STRETCH_FRAMES: [Range<usize>; 2] = [100..401, 425..726];
    const PINNED_STRETCH_GAIN: f32 = 6.348_821_6;
}
