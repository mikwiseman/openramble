//! A take in which others talk near the microphone and the person says nothing.
//!
//! Mirror of `Packages/DictationCore/Sources/DictationCore/OthersOnly.swift`, where the
//! numbers are told. It takes a person's words away, so the caller asks only where their
//! own loudness is known for this very microphone, turned up as it is.

use crate::whisper_mode::{WhisperModeStep, WHISPER_MODE_PERSON_SHARE, WHISPER_MODE_STEP_SECONDS};

/// Under so much likeness to both marks the quarter is nobody in particular.
pub const OTHERS_ONLY_MOST_LIKENESS: f64 = 0.22;
/// The same with the ordinary mark alone, for English words.
pub const OTHERS_ONLY_MOST_LIKENESS_UNTAUGHT: f64 = 0.18;
/// At least so many decibels softer than the person speaks the quarter is.
pub const OTHERS_ONLY_LEAST_SOFTER: f64 = 12.0;
/// With less than 4 s of voices nobody can be told apart.
pub const OTHERS_ONLY_LEAST_VOICED_STEPS: usize = 50;

/// What the Lock knows of a take, one row for every 80 ms.
#[derive(Debug, Clone, Copy)]
pub enum OthersOnlyRows<'a> {
    /// The person has taught their voice and their whisper.
    BothMarks(&'a [WhisperModeStep]),
    /// Only their voice: four numbers a row, long likeness second, voiced last.
    SpokenMark(&'a [f32]),
}

/// Whether nobody of theirs is in the take.
///
/// `samples` is the sound as it was recorded, 16 kHz; `own` how loud the person speaks
/// here, in dBFS; `is_english` whether English words were heard.
pub fn holds_only_others(
    rows: OthersOnlyRows<'_>,
    samples: &[f32],
    own: f64,
    is_english: bool,
) -> bool {
    let (likeness, voiced, border): (Vec<f32>, usize, f64) = match rows {
        OthersOnlyRows::BothMarks(steps) => (
            steps
                .iter()
                .map(|s| {
                    if s.spoken_long.is_finite() && s.whispered_long.is_finite() {
                        s.spoken_long.max(s.whispered_long)
                    } else {
                        f32::NAN
                    }
                })
                .collect(),
            steps.iter().filter(|s| s.is_voiced).count(),
            OTHERS_ONLY_MOST_LIKENESS,
        ),
        OthersOnlyRows::SpokenMark(lock) => {
            if !is_english {
                return false;
            }
            (
                lock.chunks_exact(4).map(|row| row[1]).collect(),
                lock.chunks_exact(4).filter(|row| row[3] > 0.0).count(),
                OTHERS_ONLY_MOST_LIKENESS_UNTAUGHT,
            )
        }
    };
    if !own.is_finite()
        || voiced < OTHERS_ONLY_LEAST_VOICED_STEPS
        || likeness.iter().any(|l| !l.is_finite())
    {
        return false;
    }

    let mut sorted = likeness.clone();
    sorted.sort_by(|a, b| b.total_cmp(a));
    let quarter = ((sorted.len() as f64 * WHISPER_MODE_PERSON_SHARE).ceil() as usize).max(1);
    let least = sorted[quarter - 1];
    let places: Vec<usize> = (0..likeness.len())
        .filter(|&i| likeness[i] >= least)
        .collect();
    let person = places.iter().map(|&i| f64::from(likeness[i])).sum::<f64>() / places.len() as f64;
    if person >= border {
        return false;
    }

    let length = (WHISPER_MODE_STEP_SECONDS * 16_000.0) as usize;
    let (mut energy, mut count) = (0.0_f64, 0_usize);
    for step in places
        .iter()
        .filter_map(|&i| samples.get(i * length..(i + 1) * length))
    {
        energy += step
            .iter()
            .map(|&s| f64::from(s) * f64::from(s))
            .sum::<f64>();
        count += length;
    }
    count > 0
        && energy.is_finite()
        && 10.0 * (energy / count as f64 + 1e-12).log10() <= own - OTHERS_ONLY_LEAST_SOFTER
}

#[cfg(test)]
mod tests {
    use super::*;

    fn steps(count: usize, likeness: f32, is_voiced: bool) -> Vec<WhisperModeStep> {
        vec![
            WhisperModeStep {
                spoken_long: likeness,
                whispered_long: likeness / 2.0,
                loudness: 0.0,
                is_voiced,
            };
            count
        ]
    }

    /// `decibels` under full scale, for as many steps.
    fn sound(count: usize, decibels: f64) -> Vec<f32> {
        vec![10_f64.powf(decibels / 20.0) as f32; count * 1_280]
    }

    fn holds(steps: &[WhisperModeStep], samples: &[f32]) -> bool {
        holds_only_others(OthersOnlyRows::BothMarks(steps), samples, -20.0, false)
    }

    #[test]
    fn only_others_are_hardly_like_the_person_and_far_softer() {
        assert!(holds(&steps(80, 0.2, true), &sound(80, -40.0)));
        assert!(!holds(&steps(80, 0.23, true), &sound(80, -40.0)));
        assert!(!holds(&steps(80, 0.2, true), &sound(80, -31.5)));
        assert!(holds(&steps(80, 0.2, true), &sound(80, -32.5)));
    }

    #[test]
    fn their_quarter_is_asked_and_not_the_others_ones_around_it() {
        let take = [steps(75, 0.1, true), steps(25, 0.2, true)].concat();
        assert!(!holds(
            &take,
            &[sound(75, -45.0), sound(25, -20.0)].concat()
        ));
        assert!(holds(&take, &[sound(75, -20.0), sound(25, -45.0)].concat()));
    }

    #[test]
    fn with_too_little_to_go_by_nobody_is_left_out() {
        assert!(!holds(&steps(49, 0.2, true), &sound(49, -40.0)));
        let pauses = [steps(49, 0.2, true), steps(200, 0.0, false)].concat();
        assert!(!holds(&pauses, &sound(249, -40.0)));
        assert!(holds(&steps(50, 0.2, true), &sound(50, -40.0)));
        assert!(!holds(&[], &[]));
        assert!(!holds(&steps(80, f32::NAN, true), &sound(80, -40.0)));
        assert!(!holds(&steps(80, 0.2, true), &[]));
        let (known, quiet) = (steps(80, 0.2, true), sound(80, -40.0));
        let rows = OthersOnlyRows::BothMarks(&known);
        assert!(!holds_only_others(rows, &quiet, f64::NAN, false));
    }

    #[test]
    fn with_the_ordinary_mark_alone_only_english_words_are_left_out_and_later() {
        let holds = |likeness: f32, decibels: f64, voiced: usize, is_english: bool| {
            let lock: Vec<f32> = (0..80)
                .flat_map(|i| [0.9, likeness, 0.9, if i < voiced { 1.0 } else { 0.0 }])
                .collect();
            let sound = sound(80, decibels);
            holds_only_others(OthersOnlyRows::SpokenMark(&lock), &sound, -20.0, is_english)
        };
        assert!(holds(0.17, -40.0, 80, true));
        assert!(!holds(0.19, -40.0, 80, true));
        assert!(!holds(0.17, -40.0, 80, false));
        assert!(!holds(0.17, -31.5, 80, true));
        assert!(!holds(0.17, -40.0, 49, true));
    }
}
