//! A person's voice in a café that is not there.
//!
//! Right after the lesson Ramble shows what the lesson was good for: the first
//! lines the person has just read, with a café around them and a stranger who
//! never stops talking, before, between and after the lines. Nothing plays and
//! nobody goes anywhere; the sounds are added up here, and the engine hears the
//! sum twice, with the voice and without it.
//!
//! Loudness is chosen so that the difference is plain and the task is fair: the
//! stranger is 3 dB under the person, as somebody at the next table is, and the
//! café 10 dB. Over 40 readers of LibriSpeech that gave 10 wrong words of 100
//! with the voice and 91 without it.

/// A person is brought to this loudness, and the café is recorded for it.
const VOICE: f32 = 0.05;
/// The stranger alone, before the person begins and after they end.
const BEFORE: f32 = 2.0;
const AFTER: f32 = 1.2;
/// Two lines of the lesson end somewhere here, seconds.
const SHORTEST: f32 = 5.5;
const LONGEST: f32 = 9.0;
/// Too little to show anything.
const LEAST: f32 = 3.0;
const RATE: usize = crate::ENGINE_SAMPLE_RATE as usize;
const FRAME: usize = RATE / 40;

fn at(seconds: f32) -> usize {
    (seconds * RATE as f32) as usize
}

fn energies(samples: &[f32]) -> Vec<f32> {
    let energy = |frame: &[f32]| frame.iter().map(|one| one * one).sum::<f32>() / FRAME as f32;
    samples.chunks_exact(FRAME).map(energy).collect()
}

/// How loud the voice is while it speaks. The room between the words does not
/// count.
fn loudness(samples: &[f32]) -> f32 {
    let frames = energies(samples);
    let loudest = frames.iter().copied().fold(0.0, f32::max);
    let voiced: Vec<f32> = frames
        .into_iter()
        .filter(|one| *one > 0.01 * loudest)
        .collect();
    if voiced.is_empty() {
        return 0.0;
    }
    (voiced.iter().sum::<f32>() / voiced.len() as f32).sqrt()
}

/// The first two lines or so: from the first word to the stillest quarter of a
/// second in which the second line can end.
fn first_lines(lesson: &[f32]) -> &[f32] {
    let frames = energies(lesson);
    let loudest = frames.iter().copied().fold(0.0, f32::max);
    let first = frames.iter().position(|one| *one > 0.01 * loudest);
    let lesson = &lesson[first.unwrap_or(0).saturating_sub(4) * FRAME..];
    if lesson.len() <= at(LONGEST) {
        return lesson;
    }
    let frames = energies(&lesson[..at(LONGEST)]);
    let still = RATE / 4 / FRAME;
    let from = at(SHORTEST) / FRAME;
    let end = (from..frames.len() - still)
        .min_by(|a, b| {
            let sum = |begin: usize| frames[begin..begin + still].iter().sum::<f32>();
            sum(*a).total_cmp(&sum(*b))
        })
        .map_or(lesson.len(), |begin| (begin + still / 2) * FRAME);
    &lesson[..end]
}

/// The lesson as it would have sounded in the café: 16 kHz mono, like both of
/// its parts. `None` when there is too little of a voice.
pub fn in_the_cafe(lesson: &[f32], cafe: &[f32]) -> Option<Vec<f32>> {
    let voice = first_lines(lesson);
    let loud = loudness(voice);
    if voice.len() < at(LEAST) || loud <= 0.0 || cafe.is_empty() {
        return None;
    }
    let mut mix: Vec<f32> = cafe
        .iter()
        .copied()
        .cycle()
        .take(at(BEFORE) + voice.len() + at(AFTER))
        .collect();
    for (sum, own) in mix[at(BEFORE)..].iter_mut().zip(voice) {
        *sum += own * VOICE / loud;
    }
    let peak = mix.iter().fold(0.0_f32, |peak, one| peak.max(one.abs()));
    let gain = 0.9 / peak.max(0.2);
    mix.iter_mut().for_each(|one| *one *= gain);
    Some(mix)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn tone(seconds: f32, amplitude: f32) -> Vec<f32> {
        (0..at(seconds))
            .map(|n| amplitude * (n as f32 * 0.09).sin())
            .collect()
    }

    /// Two lines with a pause, and more after them.
    fn lesson(amplitude: f32) -> Vec<f32> {
        let mut lesson = vec![0.0; at(0.6)];
        for seconds in [3.0, 3.2, 3.1] {
            lesson.extend(tone(seconds, amplitude));
            lesson.extend(vec![0.0; at(0.5)]);
        }
        lesson
    }

    #[test]
    fn two_lines_stand_in_the_cafe_with_the_stranger_around_them() {
        let cafe = tone(20.0, 0.01);
        let mix = in_the_cafe(&lesson(0.1), &cafe).unwrap();
        // 0.1 s before the first word, two lines and the pause between them,
        // and a part of the pause after them.
        let own = mix.len() as f32 / RATE as f32 - BEFORE - AFTER;
        assert!((6.8..7.4).contains(&own), "{own}");
        assert!(mix.iter().all(|one| one.abs() <= 0.901));
        let quiet = loudness(&mix[..at(BEFORE)]);
        assert!(loudness(&mix[at(BEFORE + 0.2)..at(BEFORE + 2.0)]) > 4.0 * quiet);
        assert!(quiet > 0.0, "somebody talks before the person does");
    }

    /// A far microphone and a near one are in the same café.
    #[test]
    fn a_quiet_voice_and_a_loud_one_sound_the_same() {
        let cafe = tone(20.0, 0.01);
        let [quiet, loud] = [0.004, 0.4].map(|one| in_the_cafe(&lesson(one), &cafe).unwrap());
        assert_eq!(quiet.len(), loud.len());
        assert!(quiet.iter().zip(&loud).all(|(a, b)| (a - b).abs() < 0.01));
    }

    #[test]
    fn nothing_is_made_of_silence_or_of_one_word() {
        let cafe = tone(5.0, 0.01);
        assert_eq!(in_the_cafe(&[], &cafe), None);
        assert_eq!(in_the_cafe(&vec![0.0; at(14.0)], &cafe), None);
        assert_eq!(in_the_cafe(&tone(1.0, 0.1), &cafe), None);
        assert_eq!(in_the_cafe(&lesson(0.1), &[]), None);
    }
}
