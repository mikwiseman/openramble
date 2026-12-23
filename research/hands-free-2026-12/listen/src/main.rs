//! What Ramble hears in the pauses of a take.
//!
//!     cargo run --release -- MODEL_DIR LIST OUT.jsonl [--part K/N] [--no-text]
//!
//! LIST has one WAV a line. OUT gets one line of JSON for each: the loudest
//! sample of every 100 ms, and every silence of a second or longer in which the
//! model's speech head hears nobody, with the words before it, as the app would
//! have written them there. The words stay in OUT, so OUT stays where the takes
//! are. `pauses.py` turns it into counts.

use std::fs::File;
use std::io::{BufRead, BufReader, BufWriter, Write};
use std::path::Path;

use ramble_engine::Engine;

const RATE: usize = 16_000;
/// A silence shorter than this ends no take under any rule that is tried.
const SHORTEST: usize = RATE;
/// What the app keeps after the last word when it writes early.
const TAIL: usize = RATE * 2 / 5;
/// The words before a pause are read from the last cut, as in the app.
const REACH: usize = 20 * RATE;

fn quoted(text: &str) -> String {
    let mut out = String::from("\"");
    for letter in text.chars() {
        match letter {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            c if (c as u32) < 0x20 => out.push(' '),
            c => out.push(c),
        }
    }
    out.push('"');
    out
}

fn main() -> Result<(), String> {
    let mut words = true;
    let mut part = (0, 1);
    let mut plain = Vec::new();
    let mut arguments = std::env::args().skip(1);
    while let Some(argument) = arguments.next() {
        match argument.as_str() {
            "--no-text" => words = false,
            "--part" => {
                let value = arguments.next().ok_or("--part K/N")?;
                let (k, n) = value.split_once('/').ok_or("--part K/N")?;
                part = (
                    k.parse().map_err(|_| "--part K/N")?,
                    n.parse().map_err(|_| "--part K/N")?,
                );
            }
            _ => plain.push(argument),
        }
    }
    let [model, list, out] = plain.as_slice() else {
        return Err("usage: listen MODEL_DIR LIST OUT.jsonl [--part K/N] [--no-text]".into());
    };
    let threads = std::env::var("THREADS")
        .ok()
        .and_then(|n| n.parse().ok())
        .unwrap_or(1);
    let engine =
        Engine::load_with_threads(Path::new(model), threads).map_err(|error| error.to_string())?;
    let list = BufReader::new(File::open(list).map_err(|error| error.to_string())?);
    let mut out = BufWriter::new(File::create(out).map_err(|error| error.to_string())?);

    for (number, line) in list.lines().enumerate() {
        let path = line.map_err(|error| error.to_string())?;
        if number % part.1 != part.0 || path.is_empty() {
            continue;
        }
        let Ok((samples, rate)) = ramble_audio::read_wav(Path::new(&path)) else {
            eprintln!("line {number}: not readable");
            continue;
        };
        let samples = ramble_audio::resample(&samples, rate).map_err(|error| error.to_string())?;
        let peaks: Vec<String> = samples
            .chunks(RATE / 10)
            .map(|chunk| {
                let peak = chunk.iter().fold(0.0f32, |peak, s| peak.max(s.abs()));
                format!("{peak:.4}")
            })
            .collect();
        let Some(heard) = engine
            .speech_probabilities(&samples)
            .map_err(|error| error.to_string())?
        else {
            return Err("this model has no speech head".into());
        };
        let speech: Vec<bool> = heard
            .probabilities
            .iter()
            .map(|p| *p >= heard.threshold)
            .collect();

        // Silences between speech, and the one after the last word.
        let mut pauses = Vec::new();
        let mut quiet_from = None;
        let mut spoke = false;
        for frame in 0..=speech.len() {
            let speaks = speech.get(frame).copied();
            match speaks {
                Some(false) => quiet_from = quiet_from.or(Some(frame)),
                Some(true) | None => {
                    if let (true, Some(from)) = (spoke, quiet_from) {
                        let start = from * heard.frame_samples;
                        let end = (frame * heard.frame_samples).min(samples.len());
                        if end - start >= SHORTEST || speaks.is_none() {
                            pauses.push((start, end, speaks.is_none()));
                        }
                    } else if spoke && speaks.is_none() {
                        pauses.push((samples.len(), samples.len(), true));
                    }
                    quiet_from = None;
                    spoke |= speaks == Some(true);
                }
            }
        }

        let mut texts = Vec::new();
        for (index, (start, end, last)) in pauses.iter().enumerate() {
            let text = if words {
                let from = pauses[..index]
                    .iter()
                    .map(|(a, b, _)| (a + b) / 2)
                    .find(|cut| start - cut.min(start) <= REACH)
                    .unwrap_or_else(|| start.saturating_sub(REACH));
                let from = if *start <= REACH { 0 } else { from };
                let to = (start + TAIL).min(samples.len());
                engine
                    .transcribe(&samples[from..to])
                    .map_err(|error| error.to_string())?
            } else {
                String::new()
            };
            texts.push(format!(
                "{{\"start\":{:.2},\"end\":{:.2},\"last\":{last},\"text\":{}}}",
                *start as f32 / RATE as f32,
                *end as f32 / RATE as f32,
                quoted(&text)
            ));
        }
        writeln!(
            out,
            "{{\"path\":{},\"seconds\":{:.2},\"peaks\":[{}],\"pauses\":[{}]}}",
            quoted(&path),
            samples.len() as f32 / RATE as f32,
            peaks.join(","),
            texts.join(",")
        )
        .map_err(|error| error.to_string())?;
    }
    out.flush().map_err(|error| error.to_string())?;
    engine.shutdown();
    Ok(())
}
