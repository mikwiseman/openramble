//! `openramble bench`: reproducible on-device speed and two-voice verification.
//!
//! Two subcommands share the same engine and speaker-embedder stack as the
//! server and desktop apps, with zero network access and zero external crates
//! beyond `apps/cli`'s allowlist:
//!
//! - `openramble bench speed` measures cold load, first-run latency, steady
//!   median/p95 latency, and real-time factor (RTF) on either a deterministic
//!   synthetic probe or a directory of audio clips.
//! - `openramble bench two-voices` replays one byte-identical audio file with
//!   Lock OFF, Profile A, and Profile B (plus an optional absent Profile C),
//!   printing the audio SHA-256 alongside side-by-side transcripts and timing.

use std::fs::File;
use std::io::{Read, Seek, SeekFrom};
use std::path::{Path, PathBuf};
use std::time::Instant;

use ramble_engine::{Engine, SpeakerConditioning, SpeakerEmbedder};
use serde_json::{json, Value};
use sha2::{Digest, Sha256};

use crate::{decode, model, pool};

/// Default synthetic probe length for `openramble bench speed`.
pub const DEFAULT_PROBE_SECONDS: f64 = 10.0;
/// Default timed iterations for `openramble bench speed`.
pub const DEFAULT_RUNS: usize = 5;

/// Usage text for `openramble bench --help`.
pub fn usage() -> &'static str {
    concat!(
        "usage: openramble bench speed [options]\n",
        "       openramble bench two-voices --audio PATH --enroll-a PATH --enroll-b PATH [options]\n",
        "\n",
        "speed: measure cold load, steady-state latency and real-time factor (RTF)\n",
        "  --model PATH            .gguf file or folder (default $OPENRAMBLE_MODEL_DIR or ~/opt/openramble-models/parakeet-ultra-gguf)\n",
        "  --clips DIR             folder of audio files to benchmark (cannot combine with --seconds)\n",
        "  --seconds N             synthetic 16 kHz probe duration, 0.5-120 (default 10)\n",
        "  --runs N                timed iterations (default 5)\n",
        "  --threads N             engine threads (default 0 = engine auto)\n",
        "  --beam N                TDT beam width, 1-8 (default 4)\n",
        "  --json                  output JSON instead of a table\n",
        "\n",
        "two-voices: replay one byte-identical audio file with Lock OFF, Profile A, and Profile B\n",
        "  --audio PATH            multi-speaker audio file (required)\n",
        "  --enroll-a PATH         Speaker A enrollment clip (required)\n",
        "  --enroll-b PATH         Speaker B enrollment clip (required)\n",
        "  --enroll-c PATH         optional absent Speaker C enrollment clip\n",
        "  --model PATH            .gguf file or folder (default as above)\n",
        "  --speaker-model PATH    WeSpeaker weight.bin (default $OPENRAMBLE_SPEAKER_MODEL or ~/opt/openramble-models/speaker/weight.bin)\n",
        "  --threads N             engine threads (default 0 = engine auto)\n",
        "  --beam N                TDT beam width, 1-8 (default 4)\n",
        "  --json                  output JSON instead of a table\n",
    )
}

/// Parsed `openramble bench` invocation.
#[derive(Debug, Clone, PartialEq)]
pub enum BenchAction {
    Help,
    Speed(SpeedOptions),
    TwoVoices(TwoVoicesOptions),
}

#[derive(Debug, Clone, PartialEq)]
pub struct SpeedOptions {
    pub model: PathBuf,
    pub clips: Option<PathBuf>,
    pub seconds: f64,
    pub runs: usize,
    pub threads: usize,
    pub beam_width: usize,
    pub json: bool,
}

#[derive(Debug, Clone, PartialEq)]
pub struct TwoVoicesOptions {
    pub audio: PathBuf,
    pub enroll_a: PathBuf,
    pub enroll_b: PathBuf,
    pub enroll_c: Option<PathBuf>,
    pub model: PathBuf,
    pub speaker_model: Option<PathBuf>,
    pub threads: usize,
    pub beam_width: usize,
    pub json: bool,
}

#[derive(Debug, Clone, PartialEq)]
pub struct SpeedReport {
    pub model: String,
    pub model_sha256: String,
    pub model_sha256_prefix: String,
    pub kernels: String,
    pub threads: usize,
    pub beam_width: usize,
    pub has_speaker_cond: bool,
    pub load_ms: f64,
    pub audio_source: String,
    pub clip_count: usize,
    pub audio_seconds: f64,
    pub runs: usize,
    pub cold_ms: f64,
    pub steady_median_ms: f64,
    pub steady_p95_ms: f64,
    pub steady_min_ms: f64,
    pub steady_max_ms: f64,
    pub rtf: f64,
    pub x_realtime: f64,
    pub run_ms: Vec<f64>,
}

#[derive(Debug, Clone, PartialEq)]
pub struct TwoVoicesPass {
    pub label: String,
    pub enroll_sha256_prefix: Option<String>,
    pub transcript: String,
    pub word_count: usize,
    pub speaker_ms: f64,
    pub asr_ms: f64,
    pub total_ms: f64,
    pub used_speaker_conditioning: bool,
}

#[derive(Debug, Clone, PartialEq)]
pub struct TwoVoicesReport {
    pub model: String,
    pub model_sha256: String,
    pub model_sha256_prefix: String,
    pub speaker_model_sha256: String,
    pub speaker_model_sha256_prefix: String,
    pub kernels: String,
    pub threads: usize,
    pub beam_width: usize,
    pub has_speaker_cond: bool,
    pub audio_path: String,
    pub audio_sha256: String,
    pub audio_sha256_prefix: String,
    pub audio_seconds: f64,
    pub passes: Vec<TwoVoicesPass>,
}

pub fn default_model_path() -> PathBuf {
    std::env::var("OPENRAMBLE_MODEL_DIR")
        .map(PathBuf::from)
        .unwrap_or_else(|_| {
            PathBuf::from(std::env::var("HOME").unwrap_or_default())
                .join("opt/openramble-models/parakeet-ultra-gguf")
        })
}

fn default_speaker_candidates(model_file: &Path) -> Vec<PathBuf> {
    let mut out = Vec::new();
    if let Ok(env_path) = std::env::var("OPENRAMBLE_SPEAKER_MODEL") {
        if !env_path.trim().is_empty() {
            out.push(PathBuf::from(env_path));
        }
    }
    if let Some(parent) = model_file.parent() {
        out.push(parent.join("weight.bin"));
    }
    if let Ok(home) = std::env::var("HOME") {
        if !home.is_empty() {
            out.push(PathBuf::from(home).join("opt/openramble-models/speaker/weight.bin"));
        }
    }
    out
}

/// Parse arguments after `openramble bench`.
pub fn parse_args(args: &[String]) -> Result<BenchAction, String> {
    let Some((first, rest)) = args.split_first() else {
        return Ok(BenchAction::Help);
    };
    match first.as_str() {
        "-h" | "--help" | "help" => Ok(BenchAction::Help),
        "speed" => parse_speed_args(rest),
        "two-voices" => parse_two_voices_args(rest),
        other => Err(format!(
            "unknown bench subcommand `{other}` (expected `speed` or `two-voices`)"
        )),
    }
}

fn parse_speed_args(args: &[String]) -> Result<BenchAction, String> {
    let mut model = default_model_path();
    let mut clips: Option<PathBuf> = None;
    let mut seconds: Option<f64> = None;
    let mut runs: usize = DEFAULT_RUNS;
    let mut threads: usize = 0;
    let mut beam_width: usize = pool::CLI_BEAM_WIDTH;
    let mut json = false;

    let mut iter = args.iter();
    while let Some(arg) = iter.next() {
        let mut value = |name: &str| {
            iter.next()
                .cloned()
                .ok_or_else(|| format!("{name} needs a value"))
        };
        match arg.as_str() {
            "-h" | "--help" => return Ok(BenchAction::Help),
            "--model" | "--model-dir" => model = PathBuf::from(value(arg)?),
            "--clips" => clips = Some(PathBuf::from(value("--clips")?)),
            "--seconds" => {
                let parsed: f64 = value("--seconds")?
                    .parse()
                    .map_err(|_| "bad --seconds (expected number in 0.5..=120)")?;
                if !parsed.is_finite() || !(0.5..=120.0).contains(&parsed) {
                    return Err("--seconds must be between 0.5 and 120".into());
                }
                seconds = Some(parsed);
            }
            "--runs" => {
                runs = value("--runs")?
                    .parse()
                    .ok()
                    .filter(|n| *n >= 1)
                    .ok_or("--runs must be at least 1")?;
            }
            "--threads" => {
                threads = value("--threads")?
                    .parse()
                    .map_err(|_| "bad --threads (expected non-negative integer)")?;
            }
            "--beam" => {
                beam_width = value("--beam")?
                    .parse()
                    .ok()
                    .filter(|n| (1..=8).contains(n))
                    .ok_or("--beam must be between 1 and 8")?;
            }
            "--json" => json = true,
            other => return Err(format!("bench speed does not take `{other}`")),
        }
    }

    if clips.is_some() && seconds.is_some() {
        return Err("cannot combine --clips and --seconds".into());
    }

    Ok(BenchAction::Speed(SpeedOptions {
        model,
        clips,
        seconds: seconds.unwrap_or(DEFAULT_PROBE_SECONDS),
        runs,
        threads,
        beam_width,
        json,
    }))
}

fn parse_two_voices_args(args: &[String]) -> Result<BenchAction, String> {
    let mut audio: Option<PathBuf> = None;
    let mut enroll_a: Option<PathBuf> = None;
    let mut enroll_b: Option<PathBuf> = None;
    let mut enroll_c: Option<PathBuf> = None;
    let mut model = default_model_path();
    let mut speaker_model: Option<PathBuf> = None;
    let mut threads: usize = 0;
    let mut beam_width: usize = pool::CLI_BEAM_WIDTH;
    let mut json = false;

    let mut iter = args.iter();
    while let Some(arg) = iter.next() {
        let mut value = |name: &str| {
            iter.next()
                .cloned()
                .ok_or_else(|| format!("{name} needs a value"))
        };
        match arg.as_str() {
            "-h" | "--help" => return Ok(BenchAction::Help),
            "--audio" => audio = Some(PathBuf::from(value("--audio")?)),
            "--enroll-a" => enroll_a = Some(PathBuf::from(value("--enroll-a")?)),
            "--enroll-b" => enroll_b = Some(PathBuf::from(value("--enroll-b")?)),
            "--enroll-c" => enroll_c = Some(PathBuf::from(value("--enroll-c")?)),
            "--model" | "--model-dir" => model = PathBuf::from(value(arg)?),
            "--speaker-model" => speaker_model = Some(PathBuf::from(value("--speaker-model")?)),
            "--threads" => {
                threads = value("--threads")?
                    .parse()
                    .map_err(|_| "bad --threads (expected non-negative integer)")?;
            }
            "--beam" => {
                beam_width = value("--beam")?
                    .parse()
                    .ok()
                    .filter(|n| (1..=8).contains(n))
                    .ok_or("--beam must be between 1 and 8")?;
            }
            "--json" => json = true,
            other => return Err(format!("bench two-voices does not take `{other}`")),
        }
    }

    let audio = audio.ok_or("bench two-voices requires --audio PATH")?;
    let enroll_a = enroll_a.ok_or("bench two-voices requires --enroll-a PATH")?;
    let enroll_b = enroll_b.ok_or("bench two-voices requires --enroll-b PATH")?;

    Ok(BenchAction::TwoVoices(TwoVoicesOptions {
        audio,
        enroll_a,
        enroll_b,
        enroll_c,
        model,
        speaker_model,
        threads,
        beam_width,
        json,
    }))
}

/// Lowercase 64-character SHA-256 hex digest of a byte slice.
pub fn sha256_bytes(bytes: &[u8]) -> String {
    let mut hasher = Sha256::new();
    hasher.update(bytes);
    hex_lower(&hasher.finalize())
}

/// Lowercase 64-character SHA-256 hex digest of a file on disk.
pub fn sha256_file(path: &Path) -> Result<String, String> {
    let mut file = File::open(path).map_err(|e| format!("{}: {e}", path.display()))?;
    let mut hasher = Sha256::new();
    let mut buf = [0u8; 64 * 1024];
    loop {
        let n = file
            .read(&mut buf)
            .map_err(|e| format!("{}: {e}", path.display()))?;
        if n == 0 {
            break;
        }
        hasher.update(&buf[..n]);
    }
    Ok(hex_lower(&hasher.finalize()))
}

/// First 12 hex characters of a SHA-256 digest.
pub fn sha256_prefix(hex: &str) -> String {
    hex.chars().take(12).collect()
}

fn hex_lower(bytes: &[u8]) -> String {
    let mut out = String::with_capacity(bytes.len() * 2);
    for byte in bytes {
        use std::fmt::Write;
        let _ = write!(&mut out, "{byte:02x}");
    }
    out
}

/// Pure-Rust WAV parser for standard 16 kHz PCM-16 or IEEE-float-32 mono/stereo
/// files so `openramble bench` works without `ffmpeg` on WAV inputs.
pub fn read_wav_16k_mono(bytes: &[u8]) -> Result<Vec<f32>, String> {
    if bytes.len() < 44 || &bytes[0..4] != b"RIFF" || &bytes[8..12] != b"WAVE" {
        return Err("not a RIFF/WAVE file".into());
    }
    let mut offset = 12usize;
    let mut audio_format: Option<u16> = None;
    let mut channels: Option<u16> = None;
    let mut sample_rate: Option<u32> = None;
    let mut bits_per_sample: Option<u16> = None;
    let mut data_slice: Option<&[u8]> = None;

    while offset + 8 <= bytes.len() {
        let id = &bytes[offset..offset + 4];
        let size = u32::from_le_bytes([
            bytes[offset + 4],
            bytes[offset + 5],
            bytes[offset + 6],
            bytes[offset + 7],
        ]) as usize;
        let payload_start = offset + 8;
        let payload_end = payload_start.saturating_add(size).min(bytes.len());
        if id == b"fmt " {
            if payload_end - payload_start < 16 {
                return Err("truncated WAV fmt chunk".into());
            }
            let fmt = &bytes[payload_start..payload_end];
            audio_format = Some(u16::from_le_bytes([fmt[0], fmt[1]]));
            channels = Some(u16::from_le_bytes([fmt[2], fmt[3]]));
            sample_rate = Some(u32::from_le_bytes([fmt[4], fmt[5], fmt[6], fmt[7]]));
            bits_per_sample = Some(u16::from_le_bytes([fmt[14], fmt[15]]));
        } else if id == b"data" {
            data_slice = Some(&bytes[payload_start..payload_end]);
            break;
        }
        let padded = size + (size & 1);
        offset = payload_start.saturating_add(padded);
    }

    let fmt = audio_format.ok_or("WAV missing fmt chunk")?;
    let ch = channels.ok_or("WAV missing channel count")?;
    let rate = sample_rate.ok_or("WAV missing sample rate")?;
    let bps = bits_per_sample.ok_or("WAV missing bit depth")?;
    let data = data_slice.ok_or("WAV missing data chunk")?;

    if rate != decode::RATE as u32 {
        return Err(format!("WAV sample rate is {rate} Hz (expected 16000 Hz)"));
    }
    if ch != 1 && ch != 2 {
        return Err(format!("WAV has {ch} channels (expected mono or stereo)"));
    }

    let ch_usize = usize::from(ch);
    match (fmt, bps) {
        (1, 16) => {
            let frame_bytes = 2 * ch_usize;
            let frame_count = data.len() / frame_bytes;
            let mut out = Vec::with_capacity(frame_count);
            for frame in data[..frame_count * frame_bytes].chunks_exact(frame_bytes) {
                if ch == 1 {
                    let s = i16::from_le_bytes([frame[0], frame[1]]);
                    out.push(f32::from(s) / 32768.0);
                } else {
                    let l = f32::from(i16::from_le_bytes([frame[0], frame[1]])) / 32768.0;
                    let r = f32::from(i16::from_le_bytes([frame[2], frame[3]])) / 32768.0;
                    out.push(0.5 * (l + r));
                }
            }
            if out.is_empty() {
                return Err("WAV contains zero audio samples".into());
            }
            Ok(out)
        }
        (3, 32) => {
            let frame_bytes = 4 * ch_usize;
            let frame_count = data.len() / frame_bytes;
            let mut out = Vec::with_capacity(frame_count);
            for frame in data[..frame_count * frame_bytes].chunks_exact(frame_bytes) {
                let sanitize = |v: f32| if v.is_finite() { v } else { 0.0 };
                if ch == 1 {
                    let s = f32::from_le_bytes([frame[0], frame[1], frame[2], frame[3]]);
                    out.push(sanitize(s));
                } else {
                    let l = sanitize(f32::from_le_bytes([frame[0], frame[1], frame[2], frame[3]]));
                    let r = sanitize(f32::from_le_bytes([frame[4], frame[5], frame[6], frame[7]]));
                    out.push(0.5 * (l + r));
                }
            }
            if out.is_empty() {
                return Err("WAV contains zero audio samples".into());
            }
            Ok(out)
        }
        _ => Err(format!(
            "unsupported WAV encoding (format={fmt}, bits={bps}; expected 16-bit PCM or 32-bit float)"
        )),
    }
}

/// Load any supported audio file into 16 kHz mono f32 samples.
///
/// Uses the pure-Rust 16 kHz WAV fast path first; falls back to `decode::decode`
/// (ffmpeg) for non-WAV formats or non-16 kHz sample rates.
pub fn load_audio_16k_mono(path: &Path) -> Result<Vec<f32>, String> {
    let bytes = std::fs::read(path).map_err(|e| format!("{}: {e}", path.display()))?;
    if bytes.len() >= 12 && &bytes[0..4] == b"RIFF" && &bytes[8..12] == b"WAVE" {
        if let Ok(samples) = read_wav_16k_mono(&bytes) {
            return Ok(samples);
        }
    }

    let file = File::open(path).map_err(|e| format!("{}: {e}", path.display()))?;
    let mut decoded = decode::decode(file, &std::env::temp_dir(), f64::INFINITY, &|| false)
        .map_err(|e| format!("{}: {e}", path.display()))?;
    decoded
        .pcm
        .seek(SeekFrom::Start(0))
        .map_err(|e| format!("{}: {e}", path.display()))?;
    let byte_len = usize::try_from(decoded.samples)
        .ok()
        .and_then(|n| n.checked_mul(4))
        .ok_or_else(|| format!("{}: decoded audio too large", path.display()))?;
    let mut raw = vec![0u8; byte_len];
    decoded
        .pcm
        .read_exact(&mut raw)
        .map_err(|e| format!("{}: {e}", path.display()))?;
    let mut samples = Vec::with_capacity(decoded.samples as usize);
    for chunk in raw.chunks_exact(4) {
        samples.push(f32::from_le_bytes([chunk[0], chunk[1], chunk[2], chunk[3]]));
    }
    Ok(samples)
}

/// Deterministic 16 kHz speech-band probe waveform used by `bench speed --seconds`.
pub fn synthesize_probe_audio(seconds: f64) -> Vec<f32> {
    let count = ((seconds * decode::RATE as f64).round() as usize).max(1600);
    let mut out = Vec::with_capacity(count);
    let sr = decode::RATE as f64;
    for i in 0..count {
        let t = i as f64 / sr;
        // Syllable-like 3.5 Hz amplitude envelope over speech-band harmonics.
        let env = 0.5 * (1.0 - (2.0 * std::f64::consts::PI * 3.5 * t).cos());
        let carrier = 0.55 * (2.0 * std::f64::consts::PI * 165.0 * t).sin()
            + 0.30 * (2.0 * std::f64::consts::PI * 495.0 * t).sin()
            + 0.15 * (2.0 * std::f64::consts::PI * 1120.0 * t).sin();
        out.push((0.25 * env * carrier) as f32);
    }
    out
}

/// Nearest-rank percentile over a non-empty sorted slice (`pct` in `0.0..=100.0`).
pub fn percentile(sorted: &[f64], pct: f64) -> f64 {
    if sorted.is_empty() {
        return 0.0;
    }
    if sorted.len() == 1 {
        return sorted[0];
    }
    let clamped = pct.clamp(0.0, 100.0) / 100.0;
    let pos = clamped * (sorted.len() - 1) as f64;
    let lo = pos.floor() as usize;
    let hi = pos.ceil() as usize;
    if lo == hi {
        sorted[lo]
    } else {
        let frac = pos - lo as f64;
        sorted[lo] + frac * (sorted[hi] - sorted[lo])
    }
}

/// Build a [`SpeedReport`] from raw timings (pure, deterministic, unit-testable).
#[allow(clippy::too_many_arguments)]
pub fn summarize_speed(
    model_name: String,
    model_sha256: String,
    kernels: String,
    threads: usize,
    beam_width: usize,
    has_speaker_cond: bool,
    load_ms: f64,
    audio_source: String,
    clip_count: usize,
    audio_seconds: f64,
    run_ms: Vec<f64>,
) -> SpeedReport {
    let cold_ms = run_ms.first().copied().unwrap_or(0.0);
    // Steady-state distribution excludes the first run when multiple runs exist.
    let steady_slice = if run_ms.len() > 1 {
        &run_ms[1..]
    } else {
        &run_ms[..]
    };
    let mut sorted = steady_slice.to_vec();
    sorted.sort_by(|a, b| a.total_cmp(b));
    let steady_median_ms = percentile(&sorted, 50.0);
    let steady_p95_ms = percentile(&sorted, 95.0);
    let steady_min_ms = sorted.first().copied().unwrap_or(0.0);
    let steady_max_ms = sorted.last().copied().unwrap_or(0.0);
    let audio_ms = (audio_seconds * 1000.0).max(1e-9);
    let rtf = steady_median_ms / audio_ms;
    let x_realtime = if steady_median_ms > 0.0 {
        audio_ms / steady_median_ms
    } else {
        0.0
    };
    let model_sha256_prefix = sha256_prefix(&model_sha256);

    SpeedReport {
        model: model_name,
        model_sha256,
        model_sha256_prefix,
        kernels,
        threads,
        beam_width,
        has_speaker_cond,
        load_ms,
        audio_source,
        clip_count,
        audio_seconds,
        runs: run_ms.len(),
        cold_ms,
        steady_median_ms,
        steady_p95_ms,
        steady_min_ms,
        steady_max_ms,
        rtf,
        x_realtime,
        run_ms,
    }
}

impl SpeedReport {
    pub fn to_json(&self) -> Value {
        json!({
            "bench": "speed",
            "model": self.model,
            "model_sha256": self.model_sha256,
            "model_sha256_prefix": self.model_sha256_prefix,
            "kernels": self.kernels,
            "threads": self.threads,
            "beam_width": self.beam_width,
            "has_speaker_cond": self.has_speaker_cond,
            "load_ms": round2(self.load_ms),
            "audio_source": self.audio_source,
            "clip_count": self.clip_count,
            "audio_seconds": round3(self.audio_seconds),
            "runs": self.runs,
            "cold_ms": round2(self.cold_ms),
            "steady_median_ms": round2(self.steady_median_ms),
            "steady_p95_ms": round2(self.steady_p95_ms),
            "steady_min_ms": round2(self.steady_min_ms),
            "steady_max_ms": round2(self.steady_max_ms),
            "rtf": round4(self.rtf),
            "x_realtime": round2(self.x_realtime),
            "run_ms": self.run_ms.iter().map(|v| round2(*v)).collect::<Vec<_>>(),
        })
    }

    pub fn format_table(&self) -> String {
        let mut out = String::new();
        use std::fmt::Write;
        let _ = writeln!(out, "OpenRamble Bench — Speed");
        let _ = writeln!(
            out,
            "  model          : {} (sha256:{})",
            self.model, self.model_sha256_prefix
        );
        let _ = writeln!(
            out,
            "  backend        : {} kernels, {} threads, beam {}, speaker-cond {}",
            self.kernels,
            self.threads,
            self.beam_width,
            if self.has_speaker_cond { "yes" } else { "no" }
        );
        let _ = writeln!(
            out,
            "  audio          : {} ({} clip{}, {:.2} s total)",
            self.audio_source,
            self.clip_count,
            if self.clip_count == 1 { "" } else { "s" },
            self.audio_seconds
        );
        let _ = writeln!(out, "  cold load      : {:.1} ms", self.load_ms);
        let _ = writeln!(out, "  run 1 (cold)   : {:.1} ms", self.cold_ms);
        let _ = writeln!(
            out,
            "  steady median  : {:.1} ms (p95 {:.1} ms, min {:.1} ms, max {:.1} ms; {} run{})",
            self.steady_median_ms,
            self.steady_p95_ms,
            self.steady_min_ms,
            self.steady_max_ms,
            self.runs,
            if self.runs == 1 { "" } else { "s" }
        );
        let _ = writeln!(
            out,
            "  speed          : {:.4} RTF ({:.1}x real-time)",
            self.rtf, self.x_realtime
        );
        out
    }
}

impl TwoVoicesReport {
    pub fn to_json(&self) -> Value {
        let passes: Vec<Value> = self
            .passes
            .iter()
            .map(|p| {
                json!({
                    "label": p.label,
                    "enroll_sha256_prefix": p.enroll_sha256_prefix,
                    "transcript": p.transcript,
                    "word_count": p.word_count,
                    "speaker_ms": round2(p.speaker_ms),
                    "asr_ms": round2(p.asr_ms),
                    "total_ms": round2(p.total_ms),
                    "used_speaker_conditioning": p.used_speaker_conditioning,
                })
            })
            .collect();
        json!({
            "bench": "two-voices",
            "model": self.model,
            "model_sha256": self.model_sha256,
            "model_sha256_prefix": self.model_sha256_prefix,
            "speaker_model_sha256": self.speaker_model_sha256,
            "speaker_model_sha256_prefix": self.speaker_model_sha256_prefix,
            "kernels": self.kernels,
            "threads": self.threads,
            "beam_width": self.beam_width,
            "has_speaker_cond": self.has_speaker_cond,
            "audio_path": self.audio_path,
            "audio_sha256": self.audio_sha256,
            "audio_sha256_prefix": self.audio_sha256_prefix,
            "audio_seconds": round3(self.audio_seconds),
            "passes": passes,
        })
    }

    pub fn format_table(&self) -> String {
        let mut out = String::new();
        use std::fmt::Write;
        let _ = writeln!(
            out,
            "OpenRamble Bench — Two Voices (Byte-Identical Audio Proof)"
        );
        let _ = writeln!(
            out,
            "  audio          : {} ({:.2} s)",
            self.audio_path, self.audio_seconds
        );
        let _ = writeln!(out, "  audio sha256   : {}", self.audio_sha256);
        let _ = writeln!(
            out,
            "  model          : {} (sha256:{})",
            self.model, self.model_sha256_prefix
        );
        let _ = writeln!(
            out,
            "  speaker model  : weight.bin (sha256:{})",
            self.speaker_model_sha256_prefix
        );
        let _ = writeln!(
            out,
            "  backend        : {} kernels, {} threads, beam {}, speaker-cond {}",
            self.kernels,
            self.threads,
            self.beam_width,
            if self.has_speaker_cond { "yes" } else { "no" }
        );
        let _ = writeln!(out);
        let _ = writeln!(
            out,
            "  {:<12} {:>7} {:>9} {:>9}  transcript",
            "pass", "words", "spk ms", "asr ms"
        );
        let _ = writeln!(
            out,
            "  {:<12} {:>7} {:>9} {:>9}  ----------",
            "----", "-----", "------", "------"
        );
        for pass in &self.passes {
            let shown = if pass.transcript.is_empty() {
                "<empty>"
            } else {
                pass.transcript.as_str()
            };
            let _ = writeln!(
                out,
                "  {:<12} {:>7} {:>9.1} {:>9.1}  {}",
                pass.label, pass.word_count, pass.speaker_ms, pass.asr_ms, shown
            );
        }
        out
    }
}

fn round2(v: f64) -> f64 {
    (v * 100.0).round() / 100.0
}

fn round3(v: f64) -> f64 {
    (v * 1000.0).round() / 1000.0
}

fn round4(v: f64) -> f64 {
    (v * 10_000.0).round() / 10_000.0
}

/// Resolve a `--model` argument that may be either a `.gguf` file or a directory
/// containing one. When given a single file, creates a temporary directory holding
/// a symlink to that file so `Engine::load_with_threads` finds it without copying.
struct ResolvedModel {
    _temp: Option<tempfile::TempDir>,
    load_dir: PathBuf,
    model_file: PathBuf,
}

fn resolve_model(path: &Path) -> Result<ResolvedModel, String> {
    if !path.exists() {
        return Err(format!("model path does not exist: {}", path.display()));
    }
    if path.is_dir() {
        let model_file = ramble_engine::model_file(path)
            .ok_or_else(|| format!("no .gguf model in {}", path.display()))?;
        return Ok(ResolvedModel {
            _temp: None,
            load_dir: path.to_path_buf(),
            model_file,
        });
    }
    if path.extension().and_then(|e| e.to_str()) != Some("gguf") {
        return Err(format!("model file must end in .gguf: {}", path.display()));
    }
    let canonical = std::fs::canonicalize(path).map_err(|e| format!("{}: {e}", path.display()))?;
    let name = canonical
        .file_name()
        .ok_or_else(|| format!("invalid model path: {}", path.display()))?;
    let temp = tempfile::tempdir().map_err(|e| format!("tempdir failed: {e}"))?;
    let link = temp.path().join(name);
    #[cfg(unix)]
    std::os::unix::fs::symlink(&canonical, &link)
        .map_err(|e| format!("failed to link model file: {e}"))?;
    #[cfg(not(unix))]
    std::fs::copy(&canonical, &link).map_err(|e| format!("failed to stage model file: {e}"))?;
    Ok(ResolvedModel {
        load_dir: temp.path().to_path_buf(),
        _temp: Some(temp),
        model_file: canonical,
    })
}

fn resolve_speaker_model(explicit: Option<&Path>, model_file: &Path) -> Result<PathBuf, String> {
    if let Some(path) = explicit {
        if path.is_file() {
            return Ok(path.to_path_buf());
        }
        return Err(format!("speaker model not found: {}", path.display()));
    }
    let candidates = default_speaker_candidates(model_file);
    for candidate in &candidates {
        if candidate.is_file() {
            return Ok(candidate.clone());
        }
    }
    Err(format!(
        "speaker model weight.bin not found (pass --speaker-model PATH or set OPENRAMBLE_SPEAKER_MODEL; checked {})",
        candidates
            .iter()
            .map(|p| p.display().to_string())
            .collect::<Vec<_>>()
            .join(", ")
    ))
}

fn collect_clips(dir: &Path) -> Result<Vec<PathBuf>, String> {
    if !dir.is_dir() {
        return Err(format!("clips directory does not exist: {}", dir.display()));
    }
    let allowed = [
        "wav", "flac", "mp3", "m4a", "ogg", "opus", "aac", "caf", "aiff",
    ];
    let mut files = Vec::new();
    let entries = std::fs::read_dir(dir).map_err(|e| format!("{}: {e}", dir.display()))?;
    for entry in entries {
        let entry = entry.map_err(|e| format!("{}: {e}", dir.display()))?;
        let path = entry.path();
        if path.is_file() {
            let ext = path
                .extension()
                .and_then(|e| e.to_str())
                .map(str::to_ascii_lowercase);
            if ext.as_deref().is_some_and(|e| allowed.contains(&e)) {
                files.push(path);
            }
        }
    }
    files.sort();
    if files.is_empty() {
        return Err(format!(
            "no supported audio clips found in {}",
            dir.display()
        ));
    }
    Ok(files)
}

/// Execute `openramble bench ...` and print either the formatted table or JSON.
pub fn run(args: &[String]) -> Result<(), String> {
    match parse_args(args)? {
        BenchAction::Help => {
            print!("{}", usage());
            Ok(())
        }
        BenchAction::Speed(options) => {
            let report = run_speed(&options)?;
            if options.json {
                let text = serde_json::to_string_pretty(&report.to_json())
                    .map_err(|e| format!("JSON formatting failed: {e}"))?;
                println!("{text}");
            } else {
                print!("{}", report.format_table());
            }
            Ok(())
        }
        BenchAction::TwoVoices(options) => {
            let report = run_two_voices(&options)?;
            if options.json {
                let text = serde_json::to_string_pretty(&report.to_json())
                    .map_err(|e| format!("JSON formatting failed: {e}"))?;
                println!("{text}");
            } else {
                print!("{}", report.format_table());
            }
            Ok(())
        }
    }
}

pub fn run_speed(options: &SpeedOptions) -> Result<SpeedReport, String> {
    let resolved = resolve_model(&options.model)?;
    let model_sha256 = sha256_file(&resolved.model_file)?;
    let model_name = model::stem(&resolved.model_file);

    let (audio_source, clips): (String, Vec<Vec<f32>>) = match &options.clips {
        Some(dir) => {
            let paths = collect_clips(dir)?;
            let mut decoded = Vec::with_capacity(paths.len());
            for p in &paths {
                decoded.push(load_audio_16k_mono(p)?);
            }
            (dir.display().to_string(), decoded)
        }
        None => (
            format!("synthetic {:.1} s probe", options.seconds),
            vec![synthesize_probe_audio(options.seconds)],
        ),
    };
    let total_samples: usize = clips.iter().map(Vec::len).sum();
    let audio_seconds = total_samples as f64 / decode::RATE as f64;

    let load_started = Instant::now();
    let engine = Engine::load_with_threads(&resolved.load_dir, options.threads)
        .map_err(|e| e.to_string())?;
    engine.set_beam_width(options.beam_width);
    let load_ms = load_started.elapsed().as_secs_f64() * 1000.0;
    let backend = engine.report().clone();
    let has_speaker_cond = engine.has_speaker_cond();

    let mut run_ms = Vec::with_capacity(options.runs);
    let mut failure: Option<String> = None;
    for _ in 0..options.runs {
        let iter_started = Instant::now();
        for samples in &clips {
            if let Err(err) = engine.recognize(samples) {
                failure = Some(err.to_string());
                break;
            }
        }
        if failure.is_some() {
            break;
        }
        run_ms.push(iter_started.elapsed().as_secs_f64() * 1000.0);
    }
    engine.shutdown();
    if let Some(err) = failure {
        return Err(err);
    }

    Ok(summarize_speed(
        model_name,
        model_sha256,
        backend.kernels,
        backend.threads,
        options.beam_width,
        has_speaker_cond,
        load_ms,
        audio_source,
        clips.len(),
        audio_seconds,
        run_ms,
    ))
}

pub fn run_two_voices(options: &TwoVoicesOptions) -> Result<TwoVoicesReport, String> {
    // Validate input files and compute SHA-256 upfront so missing files fail fast
    // before loading a multi-hundred-megabyte model.
    let audio_sha256 = sha256_file(&options.audio)?;
    let enroll_a_sha = sha256_file(&options.enroll_a)?;
    let enroll_b_sha = sha256_file(&options.enroll_b)?;
    let enroll_c_sha = match &options.enroll_c {
        Some(path) => Some(sha256_file(path)?),
        None => None,
    };

    let audio_samples = load_audio_16k_mono(&options.audio)?;
    let enroll_a_samples = load_audio_16k_mono(&options.enroll_a)?;
    let enroll_b_samples = load_audio_16k_mono(&options.enroll_b)?;
    let enroll_c_samples = match &options.enroll_c {
        Some(path) => Some(load_audio_16k_mono(path)?),
        None => None,
    };
    let audio_seconds = audio_samples.len() as f64 / decode::RATE as f64;

    let resolved = resolve_model(&options.model)?;
    let model_sha256 = sha256_file(&resolved.model_file)?;
    let model_name = model::stem(&resolved.model_file);
    let speaker_path =
        resolve_speaker_model(options.speaker_model.as_deref(), &resolved.model_file)?;
    let speaker_model_sha256 = sha256_file(&speaker_path)?;

    let speaker = SpeakerEmbedder::open_with_threads(&speaker_path, options.threads)
        .map_err(|e| e.to_string())?;
    let engine = Engine::load_with_threads(&resolved.load_dir, options.threads)
        .map_err(|e| e.to_string())?;
    engine.set_beam_width(options.beam_width);
    let backend = engine.report().clone();
    let has_speaker_cond = engine.has_speaker_cond();
    if !has_speaker_cond {
        eprintln!(
            "openramble bench: note: model `{model_name}` has no native TS-FastConformer weights (v5+ required for in-encoder separation)"
        );
    }

    let result = (|| -> Result<Vec<TwoVoicesPass>, String> {
        let mut passes = Vec::with_capacity(if enroll_c_samples.is_some() { 4 } else { 3 });

        // Pass 1: Lock OFF (unconditioned).
        let t0 = Instant::now();
        let off = engine
            .recognize(&audio_samples)
            .map_err(|e| e.to_string())?;
        let off_ms = t0.elapsed().as_secs_f64() * 1000.0;
        let off_words = off.text.split_whitespace().count();
        passes.push(TwoVoicesPass {
            label: "lock_off".into(),
            enroll_sha256_prefix: None,
            transcript: off.text,
            word_count: off_words,
            speaker_ms: 0.0,
            asr_ms: off_ms,
            total_ms: off_ms,
            used_speaker_conditioning: off.used_speaker_conditioning,
        });

        let mut run_profile =
            |label: &str, enroll_samples: &[f32], enroll_sha: &str| -> Result<(), String> {
                let spk_t0 = Instant::now();
                let owner_emb = speaker.embed(enroll_samples).map_err(|e| e.to_string())?;
                let fddt = speaker
                    .build_fddt(&audio_samples, Some(&owner_emb))
                    .map_err(|e| e.to_string())?;
                let speaker_ms = spk_t0.elapsed().as_secs_f64() * 1000.0;

                let asr_t0 = Instant::now();
                let recognized = engine
                    .recognize_with_speaker_cond(
                        &audio_samples,
                        Some(SpeakerConditioning {
                            owner_embedding: &owner_emb,
                            fddt: Some(&fddt.features),
                            fddt_steps: fddt.steps,
                        }),
                    )
                    .map_err(|e| e.to_string())?;
                let asr_ms = asr_t0.elapsed().as_secs_f64() * 1000.0;
                let word_count = recognized.text.split_whitespace().count();
                passes.push(TwoVoicesPass {
                    label: label.into(),
                    enroll_sha256_prefix: Some(sha256_prefix(enroll_sha)),
                    transcript: recognized.text,
                    word_count,
                    speaker_ms,
                    asr_ms,
                    total_ms: speaker_ms + asr_ms,
                    used_speaker_conditioning: recognized.used_speaker_conditioning,
                });
                Ok(())
            };

        run_profile("profile_a", &enroll_a_samples, &enroll_a_sha)?;
        run_profile("profile_b", &enroll_b_samples, &enroll_b_sha)?;
        if let (Some(c_samples), Some(c_sha)) = (&enroll_c_samples, &enroll_c_sha) {
            run_profile("profile_c", c_samples, c_sha)?;
        }
        Ok(passes)
    })();

    engine.shutdown();
    let passes = result?;

    Ok(TwoVoicesReport {
        model: model_name,
        model_sha256_prefix: sha256_prefix(&model_sha256),
        model_sha256,
        speaker_model_sha256_prefix: sha256_prefix(&speaker_model_sha256),
        speaker_model_sha256,
        kernels: backend.kernels,
        threads: backend.threads,
        beam_width: options.beam_width,
        has_speaker_cond,
        audio_path: options.audio.display().to_string(),
        audio_sha256_prefix: sha256_prefix(&audio_sha256),
        audio_sha256,
        audio_seconds,
        passes,
    })
}
