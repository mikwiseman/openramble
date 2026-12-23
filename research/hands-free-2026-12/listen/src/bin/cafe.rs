//! Does a hands-free take end while other people go on talking?
//!
//!     cargo run --release --bin cafe -- MODEL_DIR WEIGHT_BIN LIST OUT.jsonl [--part K/N]
//!
//! LIST has a line for each take: OWNER_SAMPLE.wav, a tab, TAKE.wav. The take
//! goes on after the owner's last word, with the others. OUT gets when the
//! speech head hears anybody, when the owner's own words end with Voice Lock
//! on, and when words end with it off. No words are written.

use std::fs::File;
use std::io::{BufRead, BufReader, BufWriter, Write};
use std::path::Path;

use ramble_engine::{Engine, SpeakerConditioning, SpeakerEmbedder, Word};

fn read(path: &str) -> Result<Vec<f32>, String> {
    let (samples, rate) =
        ramble_audio::read_wav(Path::new(path)).map_err(|error| format!("{path}: {error}"))?;
    ramble_audio::resample(&samples, rate).map_err(|error| error.to_string())
}

fn times(words: &[Word]) -> String {
    let spans: Vec<String> = words
        .iter()
        .map(|word| format!("[{},{}]", word.start_ms, word.end_ms))
        .collect();
    format!("[{}]", spans.join(","))
}

fn main() -> Result<(), String> {
    let mut part = (0, 1);
    let mut plain = Vec::new();
    let mut arguments = std::env::args().skip(1);
    while let Some(argument) = arguments.next() {
        if argument == "--part" {
            let value = arguments.next().ok_or("--part K/N")?;
            let (k, n) = value.split_once('/').ok_or("--part K/N")?;
            part = (
                k.parse().map_err(|_| "--part K/N")?,
                n.parse().map_err(|_| "--part K/N")?,
            );
        } else {
            plain.push(argument);
        }
    }
    let [model, weights, list, out] = plain.as_slice() else {
        return Err("usage: cafe MODEL_DIR WEIGHT_BIN LIST OUT.jsonl [--part K/N]".into());
    };
    let engine =
        Engine::load_with_threads(Path::new(model), 1).map_err(|error| error.to_string())?;
    let speaker = SpeakerEmbedder::open_with_threads(Path::new(weights), 1)
        .map_err(|error| error.to_string())?;
    let list = BufReader::new(File::open(list).map_err(|error| error.to_string())?);
    let mut out = BufWriter::new(File::create(out).map_err(|error| error.to_string())?);

    for (number, line) in list.lines().enumerate() {
        let line = line.map_err(|error| error.to_string())?;
        if number % part.1 != part.0 || line.is_empty() {
            continue;
        }
        let (sample, take) = line.split_once('\t').ok_or("OWNER<tab>TAKE")?;
        let owner = speaker
            .embed(&read(sample)?)
            .map_err(|error| error.to_string())?;
        let samples = read(take)?;
        let heard = engine
            .speech_probabilities(&samples)
            .map_err(|error| error.to_string())?
            .ok_or("this model has no speech head")?;
        let speech: String = heard
            .probabilities
            .iter()
            .map(|p| if *p >= heard.threshold { '1' } else { '0' })
            .collect();
        let features = speaker
            .build_fddt(&samples, Some(&owner))
            .map_err(|error| error.to_string())?;
        let locked = engine
            .recognize_with_speaker_cond(
                &samples,
                Some(SpeakerConditioning {
                    owner_embedding: &owner,
                    fddt: Some(&features.features),
                    fddt_steps: features.steps,
                }),
            )
            .map_err(|error| error.to_string())?;
        if !locked.used_speaker_conditioning {
            return Err("Voice Lock did not run".into());
        }
        let open = engine
            .recognize(&samples)
            .map_err(|error| error.to_string())?;
        writeln!(
            out,
            "{{\"take\":\"{take}\",\"frame\":{},\"speech\":\"{speech}\",\"locked\":{},\"open\":{}}}",
            heard.frame_samples,
            times(&locked.words),
            times(&open.words)
        )
        .map_err(|error| error.to_string())?;
        out.flush().map_err(|error| error.to_string())?;
    }
    engine.shutdown();
    Ok(())
}
