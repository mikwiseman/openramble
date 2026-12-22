//! Quiet speech in a dictation, brought up for the engine.
//!
//! A port of `Packages/LocalASR/Sources/LocalASR/WhisperGainProcessor.swift`
//! with `WhisperCalibration.whisper`, which are the source of truth: the same
//! frames, the same numbers, and tests that pin the same gains.
//!
//! It has no switch, because it decides by itself. On 120 clean clips (2,479
//! words) it never touched a voice at its ordinary level, and never cost words
//! where it did: 0.32 fewer wrong words in a hundred for a quiet voice, 0.24
//! where there was hum too. Where the room itself is loud it does nothing, since
//! louder noise is only more for the engine to mistake for words.
//!
//! Only what the engine hears changes. History keeps the recording as it was
//! made, and Voice Lock listens to that.

use std::borrow::Cow;

use crate::pauses::Envelope;

/// Speech quieter than this is raised.
const STARTS_BELOW: f32 = -38.0;
/// Where it is raised to.
const TARGET: f32 = -30.0;
const LARGEST_GAIN: f32 = 30.0;
/// A frame counts as speech above this, and this far above the room.
const QUIETEST_SPEECH: f32 = -76.0;
const ABOVE_THE_ROOM: f32 = 3.5;
/// A room this loud is left alone.
const LOUD_ROOM: f32 = -46.0;
/// The room is never raised past this.
const RAISED_ROOM: f32 = -42.0;
/// 80 ms of speech.
const LEAST_SPEECH: usize = 4;
/// Peaks above the knee are bent, so that a cough beside the microphone stays
/// under full scale.
const KNEE: f32 = 0.85;
const CEILING: f32 = 0.98;
const LOWEST: f32 = 1e-5;

fn dbfs(amplitude: f32) -> f32 {
    20.0 * amplitude.max(LOWEST).log10()
}

/// What a dictation, whose loudness this is, is multiplied by before the engine hears it: 1 unless its
/// speech is quiet and the room is quieter still.
pub fn quiet_dictation_gain(envelope: Envelope) -> f32 {
    let frames = envelope.finish();
    let mut sorted = frames.clone();
    sorted.sort_by(f32::total_cmp);
    let Some(room) = sorted.get(sorted.len() / 10).map(|frame| dbfs(*frame)) else {
        return 1.0;
    };

    let threshold = QUIETEST_SPEECH.max(room + ABOVE_THE_ROOM);
    let (mut power, mut voiced) = (0.0f32, 0usize);
    for frame in frames {
        if dbfs(frame) >= threshold {
            power += frame * frame;
            voiced += 1;
        }
    }
    if voiced < LEAST_SPEECH {
        return 1.0;
    }
    let speech = dbfs((power / voiced as f32).sqrt());
    // Written so that a sound that is not a number is left alone as well.
    if !(speech < STARTS_BELOW && room < LOUD_ROOM) {
        return 1.0;
    }
    let gain = (TARGET - speech).min(LARGEST_GAIN).min(RAISED_ROOM - room);
    10f32.powf(gain / 20.0)
}

/// What the engine hears of a dictation: a quiet voice raised, anything else
/// as it came, without copying.
pub fn raised(samples: &[f32]) -> Cow<'_, [f32]> {
    let mut envelope = Envelope::default();
    samples.iter().for_each(|sample| envelope.push(*sample));
    let gain = quiet_dictation_gain(envelope);
    if gain <= 1.0 {
        return Cow::Borrowed(samples);
    }
    let mut heard = samples.to_vec();
    raise(&mut heard, gain);
    Cow::Owned(heard)
}

/// Raise a stretch by the gain of the dictation it belongs to.
pub fn raise(samples: &mut [f32], gain: f32) {
    for sample in samples {
        *sample = bent(*sample * gain);
    }
}

fn bent(sample: f32) -> f32 {
    if !sample.is_finite() {
        return 0.0;
    }
    let size = sample.abs();
    if size <= KNEE {
        return sample;
    }
    let room = CEILING - KNEE;
    (KNEE + room * ((size - KNEE) / room).tanh()).copysign(sample)
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Speech-like noise at `dbfs` whose 20 ms frames swing around the level.
    /// The Swift tests' generator, number for number.
    fn speech(seconds: f64, at: f32, seed: u32, swing: f32) -> Vec<f32> {
        let level = 10f32.powf(at / 20.0) * 3f32.sqrt();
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

    /// A voice between two stretches of a room.
    fn dictation(voice: f32, room: f32) -> Vec<f32> {
        [
            speech(0.6, room, 99, 0.05),
            speech(2.0, voice, 7, 0.35),
            speech(0.6, room, 99, 0.05),
        ]
        .concat()
    }

    #[test]
    fn an_ordinary_voice_is_left_alone() {
        for level in [-18.0, -26.0, -34.0, -37.0] {
            let samples = dictation(level, -82.0);
            assert!(matches!(raised(&samples), Cow::Borrowed(_)), "{level} dBFS");
        }
    }

    #[test]
    fn a_quiet_voice_is_raised() {
        let samples = dictation(-56.0, -82.0);
        let heard = raised(&samples);
        let rms = |s: &[f32]| dbfs((s.iter().map(|x| x * x).sum::<f32>() / s.len() as f32).sqrt());
        assert!((rms(&heard[9_600..41_600]) - TARGET).abs() < 1.0);
        assert_eq!(heard.len(), samples.len());
    }

    #[test]
    fn a_loud_room_and_a_room_without_speech_are_left_alone() {
        for (name, samples) in [
            ("a cafe", dictation(-39.0, -40.0)),
            ("a cafe between words", dictation(-39.0, -45.0)),
            ("silence", vec![0.0; 48_000]),
            ("a steady hum", speech(4.0, -60.0, 1, 0.05)),
            (
                "a click",
                [
                    vec![0.0; 16_000],
                    speech(0.06, -50.0, 1, 0.3),
                    vec![0.0; 16_000],
                ]
                .concat(),
            ),
            ("nothing", Vec::new()),
            ("not a number", vec![f32::NAN; 16_000]),
        ] {
            assert!(matches!(raised(&samples), Cow::Borrowed(_)), "{name}");
        }
    }

    #[test]
    fn a_cough_beside_the_microphone_stays_under_full_scale() {
        let mut samples = dictation(-56.0, -82.0);
        samples[19_200] = 0.15;
        samples[19_201] = -0.4;
        let heard = raised(&samples);
        assert!(heard[19_200] > KNEE && heard[19_201] < -KNEE);
        assert!(heard.iter().all(|sample| sample.abs() <= CEILING));
    }

    /// The gains the Mac works out for the same audio.
    #[test]
    fn the_numbers_match_the_mac() {
        for (voice, room, gain) in PINNED {
            let mut envelope = Envelope::default();
            dictation(voice, room)
                .iter()
                .for_each(|x| envelope.push(*x));
            let ours = quiet_dictation_gain(envelope);
            assert!(
                (ours - gain).abs() < 1e-3 * gain,
                "{voice} in {room}: {ours} for {gain}"
            );
        }
    }

    const PINNED: [(f32, f32, f32); 6] = [
        (-37.0, -82.0, 1.0),
        (-40.0, -82.0, 3.194_080_8),
        (-56.0, -82.0, 20.153_284),
        (-68.0, -90.0, 31.622_776),
        (-50.0, -58.0, 6.490_845_7),
        (-44.0, -45.0, 1.693_812_1),
    ];
}
