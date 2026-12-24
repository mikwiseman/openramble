//! Reads takes the way the desktop app does (dictation.rs, `recognize_slot`),
//! after its own meeting echo canceller where the job asks for it.
//! One JSON job a line: id, mic, [play], [enroll], echo, lock, skip_same.
//! MODEL_DIR weight.bin JOBS.jsonl OUT.jsonl THREADS. What OUT has already is left out.
use std::collections::{HashMap, HashSet};
use std::io::{BufRead, Write};
use std::path::Path;
use std::time::Instant;

use ramble_audio::quiet;
use ramble_engine::{Engine, SpeakerConditioning, SpeakerEmbedder};
use serde_json::{json, Value};

#[allow(dead_code)]
#[path = "../../../../apps/desktop/src-tauri/src/meetings/echo.rs"]
mod echo;

const BEAM: usize = 4; // DESKTOP_BEAM_WIDTH

fn wav(path: &str) -> Vec<f32> {
    let (samples, rate) = ramble_audio::read_wav(Path::new(path)).unwrap_or_else(|e| panic!("{path}: {e}"));
    assert_eq!(rate, 16_000, "{path}");
    samples
}

fn main() {
    let a: Vec<String> = std::env::args().skip(1).collect();
    let (model, weights, jobs, out) = (&a[0], &a[1], &a[2], &a[3]);
    let threads: usize = a[4].parse().unwrap();
    let engine = Engine::load_with_threads(Path::new(model), threads).expect("engine");
    engine.set_beam_width(BEAM);
    assert!(engine.has_speaker_cond());
    let speaker = SpeakerEmbedder::open_with_threads(Path::new(weights), threads).expect("speaker");
    let done: HashSet<String> = std::fs::read_to_string(out)
        .unwrap_or_default()
        .lines()
        .filter_map(|l| serde_json::from_str::<Value>(l).ok())
        .filter_map(|v| v["id"].as_str().map(str::to_owned))
        .collect();
    let mut file = std::fs::OpenOptions::new().create(true).append(true).open(out).unwrap();
    let mut voices: HashMap<String, Vec<f32>> = HashMap::new();
    let text = std::fs::File::open(jobs).unwrap();
    for line in std::io::BufReader::new(text).lines() {
        let job: Value = serde_json::from_str(&line.unwrap()).unwrap();
        let id = job["id"].as_str().unwrap();
        if done.contains(id) {
            continue;
        }
        let mut mic = wav(job["mic"].as_str().unwrap());
        let before = mic.clone();
        let mut row = json!({"id": id, "seconds": mic.len() as f64 / 16_000.0});
        if job["echo"] == true {
            let played = wav(job["play"].as_str().unwrap());
            let t = Instant::now();
            let (cleaned, report) = echo::remove_echo(mic, &played);
            mic = cleaned;
            row["echo_ms"] = json!(t.elapsed().as_millis() as u64);
            row["applied"] = json!(report.applied);
            row["lag"] = json!(report.estimated_lag_samples);
            row["corr"] = json!(report.peak_correlation);
            row["same"] = json!(mic == before);
        }
        // What the canceller left alone was read already, as it came.
        if !(job["skip_same"] == true && row["same"] == true) {
            let t = Instant::now();
            let heard = if job["lock"] == true {
                let enroll = job["enroll"].as_str().unwrap().to_owned();
                let owner = voices
                    .entry(enroll.clone())
                    .or_insert_with(|| speaker.embed(&wav(&enroll)).expect("embed"))
                    .clone();
                let fddt = speaker.build_fddt(&mic, Some(&owner)).expect("fddt");
                engine
                    .recognize_with_speaker_cond(
                        &quiet::raised(&mic),
                        Some(SpeakerConditioning {
                            owner_embedding: &owner,
                            fddt: Some(&fddt.features),
                            fddt_steps: fddt.steps,
                        }),
                    )
                    .expect("recognize")
            } else {
                engine.recognize(&quiet::raised(&mic)).expect("recognize")
            };
            row["asr_ms"] = json!(t.elapsed().as_millis() as u64);
            row["text"] = json!(heard.text);
            row["words"] = json!(heard
                .words
                .iter()
                .map(|w| json!([w.text, w.start_ms, w.end_ms]))
                .collect::<Vec<_>>());
        }
        writeln!(file, "{row}").unwrap();
        file.flush().unwrap();
    }
    engine.shutdown();
}
