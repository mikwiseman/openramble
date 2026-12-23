//! How loud a recording is along its length: the wind in which the reeds of its
//! line stand in History (`design/motion/README.md`, `apps/desktop/ui/line.js`).
//!
//! It is measured from the sound when the line is to be drawn and kept nowhere.

use std::path::Path;

use crate::wav::WavError;

/// The fewest reeds of a line, and the most.
const REEDS: std::ops::RangeInclusive<f64> = 12.0..=100.0;

/// How many reeds a recording of `seconds` leaves. Twice as long is not twice as
/// wide, or an hour would leave a dictation nothing.
pub fn reeds_in(seconds: f64) -> usize {
    (16.0 * seconds.max(0.0).sqrt())
        .clamp(*REEDS.start(), *REEDS.end())
        .round() as usize
}

/// How loud a recording is along its length.
#[derive(Debug, Clone, PartialEq, Default)]
pub struct Wind {
    pub seconds: f64,
    /// One value for each reed, first to last: the mean loudness of its part in
    /// half decibels below the loudest a file can hold. 0 is that, 255 is silence.
    pub parts: Vec<u8>,
}

/// The loudness of `count` equal parts. `samples` holds `total` values, -1 to 1.
fn measure(samples: impl Iterator<Item = f64>, total: usize, count: usize) -> Vec<u8> {
    let count = count.min(total);
    let mut powers = vec![0.0; count];
    let end_of = |part: usize| (part + 1) * total / count;
    let mut part = 0;
    for (at, sample) in samples.take(total).enumerate() {
        if at == end_of(part) {
            part += 1;
        }
        powers[part] += sample * sample;
    }
    let parts = powers.iter().enumerate();
    parts
        .map(|(part, power)| {
            let long = end_of(part) - part * total / count;
            // Silence is infinitely quiet, and that is 255 too.
            (-20.0 * (power / long as f64).log10()).round() as u8
        })
        .collect()
}

/// The wind of a sound that is in memory.
pub fn of_samples(samples: &[f32], rate: u32) -> Wind {
    let seconds = samples.len() as f64 / f64::from(rate.max(1));
    let total = samples.len();
    let samples = samples.iter().copied().map(f64::from);
    Wind {
        seconds,
        parts: measure(samples, total, reeds_in(seconds)),
    }
}

/// The wind of a sound file. It is read from its beginning to its end and never
/// held as a whole.
pub fn of_file(path: &Path) -> Result<Wind, WavError> {
    let mut reader = hound::WavReader::open(path)?;
    let spec = reader.spec();
    let seconds = f64::from(reader.duration()) / f64::from(spec.sample_rate.max(1));
    let total = reader.len() as usize;
    let count = reeds_in(seconds);
    let parts = if spec.sample_format == hound::SampleFormat::Float {
        let samples = reader.samples::<f32>().map_while(Result::ok);
        measure(samples.map(f64::from), total, count)
    } else {
        let full = f64::from(1_u32 << (spec.bits_per_sample - 1));
        let samples = reader.samples::<i32>().map_while(Result::ok);
        measure(samples.map(|one| f64::from(one) / full), total, count)
    };
    Ok(Wind { seconds, parts })
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde::Deserialize;

    #[derive(Deserialize)]
    struct Golden {
        line: Line,
    }
    #[derive(Deserialize)]
    struct Line {
        sound: Sound,
        counts: Vec<Count>,
        wind: Vec<u8>,
    }
    #[derive(Deserialize)]
    struct Sound {
        rate: u32,
        part: usize,
        loud: Vec<i32>,
    }
    #[derive(Deserialize)]
    struct Count {
        seconds: f64,
        reeds: usize,
    }

    /// What every platform is held to.
    fn golden() -> Line {
        let numbers = include_str!("../../../design/motion/golden.json");
        serde_json::from_str::<Golden>(numbers).unwrap().line
    }

    fn samples(sound: &Sound) -> Vec<i16> {
        (0..sound.loud.len() * sound.part)
            .map(|at| (((at * 37) % 201) as i32 - 100) * sound.loud[at / sound.part])
            .map(|one| one as i16)
            .collect()
    }

    #[test]
    fn a_longer_recording_has_more_reeds_and_an_hour_no_more_than_a_line() {
        for Count { seconds, reeds } in golden().counts {
            assert_eq!(reeds_in(seconds), reeds, "{seconds} s");
        }
    }

    #[test]
    fn a_file_and_a_sound_in_memory_have_the_wind_of_every_platform() {
        let line = golden();
        let samples = samples(&line.sound);
        let folder = tempfile::tempdir().unwrap();
        let file = folder.path().join("take.wav");
        let spec = hound::WavSpec {
            channels: 1,
            sample_rate: line.sound.rate,
            bits_per_sample: 16,
            sample_format: hound::SampleFormat::Int,
        };
        let mut writer = hound::WavWriter::create(&file, spec).unwrap();
        for &sample in &samples {
            writer.write_sample(sample).unwrap();
        }
        writer.finalize().unwrap();
        let seconds = samples.len() as f64 / f64::from(line.sound.rate);
        let wind = Wind {
            seconds,
            parts: line.wind,
        };
        assert_eq!(of_file(&file).unwrap(), wind);
        let held: Vec<f32> = samples
            .iter()
            .map(|&one| f32::from(one) / 32768.0)
            .collect();
        assert_eq!(of_samples(&held, line.sound.rate), wind);
    }

    #[test]
    fn nothing_has_no_wind_and_three_samples_have_three_reeds() {
        assert_eq!(of_samples(&[], 16_000), Wind::default());
        assert_eq!(of_samples(&[1.0; 3], 16_000).parts, [0; 3]);
    }
}
