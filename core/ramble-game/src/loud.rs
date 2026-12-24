//! Loudness in dB, 0 for the loudest a microphone can say. A port of
//! `web/voices/loud.js`, held to it by `tests/rules-recorded.json`.

/// Loudness is measured over so many seconds.
pub const FRAME: f64 = 0.05;
/// Below this a microphone gives nothing at all: it is switched off.
const SILENT: f64 = -95.0;

/// What a take holds: how loud its loud frames are (the voice), how loud its
/// quiet ones (everything else), and for how many seconds somebody speaks.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Measure {
    pub voice: f64,
    pub room: f64,
    pub spoken: f64,
}

/// What went wrong with a take read in quiet.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Trouble {
    Silent,
    Little,
    Close,
}

pub fn decibels(power: f64) -> f64 {
    if power > 0.0 {
        (10.0 * power.log10()).max(-120.0)
    } else {
        -120.0
    }
}

/// The value that `part` of all values stay under.
pub fn percentile(values: &[f64], part: f64) -> f64 {
    if values.is_empty() {
        return -120.0;
    }
    let mut sorted = values.to_vec();
    sorted.sort_by(f64::total_cmp);
    let index = ((part * sorted.len() as f64).floor().max(0.0) as usize).min(sorted.len() - 1);
    sorted[index]
}

/// Loudness of a stretch of frames as an ear adds it up.
pub fn mean(levels: &[f64]) -> f64 {
    if levels.is_empty() {
        return -120.0;
    }
    let sum: f64 = levels
        .iter()
        .map(|&level| 10.0_f64.powf(level / 10.0))
        .sum();
    decibels(sum / levels.len() as f64)
}

/// What a take holds: how loud its loud frames are (the voice), how loud its
/// quiet ones (everything else), and for how many seconds somebody speaks.
pub fn measure(levels: &[f64]) -> Measure {
    let voice = percentile(levels, 0.9);
    let room = percentile(levels, 0.1);
    let line = (room + 8.0).max(voice - 20.0);
    let spoken = levels.iter().filter(|&&level| level >= line).count() as f64 * FRAME;
    Measure {
        voice,
        room,
        spoken,
    }
}

/// The fewest seconds of voice in which `text` can be read aloud. Most people
/// read 15 letters a second, and nobody 32.
fn fastest(text: &str) -> f64 {
    text.chars().count() as f64 / 32.0
}

/// Whether a take read in quiet has trouble. `peaks` is the part of its samples
/// that hit the end of the scale.
pub fn trouble(levels: &[f64], peaks: f64, text: &str) -> Option<Trouble> {
    let measured = measure(levels);
    if measured.voice <= SILENT {
        return Some(Trouble::Silent);
    }
    if peaks > 0.001 {
        return Some(Trouble::Close);
    }
    if measured.voice - measured.room < 6.0 || measured.spoken < fastest(text) {
        return Some(Trouble::Little);
    }
    None
}
