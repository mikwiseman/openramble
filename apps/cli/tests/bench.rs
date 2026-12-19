//! Unit and CLI contract tests for `openramble bench` (`speed` and `two-voices`).

use std::path::PathBuf;
use std::process::Command;

use openramble_cli::bench::{
    load_audio_16k_mono, parse_args, percentile, read_wav_16k_mono, sha256_bytes, sha256_file,
    sha256_prefix, summarize_speed, synthesize_probe_audio, BenchAction, TwoVoicesPass,
    TwoVoicesReport, DEFAULT_PROBE_SECONDS, DEFAULT_RUNS,
};
use openramble_cli::pool::CLI_BEAM_WIDTH;

fn strings(items: &[&str]) -> Vec<String> {
    items.iter().map(|s| (*s).to_string()).collect()
}

fn make_pcm16_wav(
    sample_rate: u32,
    channels: u16,
    samples: &[i16],
    with_list_chunk: bool,
) -> Vec<u8> {
    let data_bytes = (samples.len() * 2) as u32;
    let list_chunk: Vec<u8> = if with_list_chunk {
        let payload = b"INFO";
        let mut c = Vec::new();
        c.extend_from_slice(b"LIST");
        c.extend_from_slice(&(payload.len() as u32).to_le_bytes());
        c.extend_from_slice(payload);
        c
    } else {
        Vec::new()
    };
    let byte_rate = sample_rate * u32::from(channels) * 2;
    let block_align = channels * 2;
    let riff_size = 4 + (8 + 16) + list_chunk.len() as u32 + (8 + data_bytes);

    let mut out = Vec::with_capacity(riff_size as usize + 8);
    out.extend_from_slice(b"RIFF");
    out.extend_from_slice(&riff_size.to_le_bytes());
    out.extend_from_slice(b"WAVE");
    out.extend_from_slice(b"fmt ");
    out.extend_from_slice(&16u32.to_le_bytes());
    out.extend_from_slice(&1u16.to_le_bytes()); // PCM
    out.extend_from_slice(&channels.to_le_bytes());
    out.extend_from_slice(&sample_rate.to_le_bytes());
    out.extend_from_slice(&byte_rate.to_le_bytes());
    out.extend_from_slice(&block_align.to_le_bytes());
    out.extend_from_slice(&16u16.to_le_bytes());
    out.extend_from_slice(&list_chunk);
    out.extend_from_slice(b"data");
    out.extend_from_slice(&data_bytes.to_le_bytes());
    for &s in samples {
        out.extend_from_slice(&s.to_le_bytes());
    }
    out
}

fn make_f32_wav(sample_rate: u32, channels: u16, samples: &[f32]) -> Vec<u8> {
    let data_bytes = (samples.len() * 4) as u32;
    let byte_rate = sample_rate * u32::from(channels) * 4;
    let block_align = channels * 4;
    let riff_size = 4 + (8 + 16) + (8 + data_bytes);

    let mut out = Vec::with_capacity(riff_size as usize + 8);
    out.extend_from_slice(b"RIFF");
    out.extend_from_slice(&riff_size.to_le_bytes());
    out.extend_from_slice(b"WAVE");
    out.extend_from_slice(b"fmt ");
    out.extend_from_slice(&16u32.to_le_bytes());
    out.extend_from_slice(&3u16.to_le_bytes()); // IEEE float
    out.extend_from_slice(&channels.to_le_bytes());
    out.extend_from_slice(&sample_rate.to_le_bytes());
    out.extend_from_slice(&byte_rate.to_le_bytes());
    out.extend_from_slice(&block_align.to_le_bytes());
    out.extend_from_slice(&32u16.to_le_bytes());
    out.extend_from_slice(b"data");
    out.extend_from_slice(&data_bytes.to_le_bytes());
    for &s in samples {
        out.extend_from_slice(&s.to_le_bytes());
    }
    out
}

#[test]
fn parse_args_help_and_defaults() {
    assert_eq!(parse_args(&[]).unwrap(), BenchAction::Help);
    assert_eq!(
        parse_args(&strings(&["--help"])).unwrap(),
        BenchAction::Help
    );
    assert_eq!(
        parse_args(&strings(&["speed", "--help"])).unwrap(),
        BenchAction::Help
    );
    assert_eq!(
        parse_args(&strings(&["two-voices", "-h"])).unwrap(),
        BenchAction::Help
    );

    match parse_args(&strings(&["speed"])).unwrap() {
        BenchAction::Speed(opts) => {
            assert_eq!(opts.clips, None);
            assert_eq!(opts.seconds, DEFAULT_PROBE_SECONDS);
            assert_eq!(opts.runs, DEFAULT_RUNS);
            assert_eq!(opts.threads, 0);
            assert_eq!(opts.beam_width, CLI_BEAM_WIDTH);
            assert!(!opts.json);
        }
        other => panic!("unexpected action: {other:?}"),
    }

    match parse_args(&strings(&[
        "speed",
        "--model",
        "/tmp/v5.2.gguf",
        "--clips",
        "/tmp/clips",
        "--runs",
        "7",
        "--threads",
        "4",
        "--beam",
        "1",
        "--json",
    ]))
    .unwrap()
    {
        BenchAction::Speed(opts) => {
            assert_eq!(opts.model, PathBuf::from("/tmp/v5.2.gguf"));
            assert_eq!(opts.clips, Some(PathBuf::from("/tmp/clips")));
            assert_eq!(opts.runs, 7);
            assert_eq!(opts.threads, 4);
            assert_eq!(opts.beam_width, 1);
            assert!(opts.json);
        }
        other => panic!("unexpected action: {other:?}"),
    }

    match parse_args(&strings(&[
        "two-voices",
        "--audio",
        "mix.wav",
        "--enroll-a",
        "a.wav",
        "--enroll-b",
        "b.wav",
        "--enroll-c",
        "c.wav",
        "--model",
        "model.gguf",
        "--speaker-model",
        "weight.bin",
        "--threads",
        "2",
        "--beam",
        "4",
        "--json",
    ]))
    .unwrap()
    {
        BenchAction::TwoVoices(opts) => {
            assert_eq!(opts.audio, PathBuf::from("mix.wav"));
            assert_eq!(opts.enroll_a, PathBuf::from("a.wav"));
            assert_eq!(opts.enroll_b, PathBuf::from("b.wav"));
            assert_eq!(opts.enroll_c, Some(PathBuf::from("c.wav")));
            assert_eq!(opts.model, PathBuf::from("model.gguf"));
            assert_eq!(opts.speaker_model, Some(PathBuf::from("weight.bin")));
            assert_eq!(opts.threads, 2);
            assert_eq!(opts.beam_width, 4);
            assert!(opts.json);
        }
        other => panic!("unexpected action: {other:?}"),
    }
}

#[test]
fn parse_args_rejects_invalid_combinations() {
    assert!(parse_args(&strings(&["unknown"])).is_err());
    assert!(parse_args(&strings(&["speed", "--clips", "dir", "--seconds", "5"])).is_err());
    assert!(parse_args(&strings(&["speed", "--seconds", "0.1"])).is_err());
    assert!(parse_args(&strings(&["speed", "--seconds", "121"])).is_err());
    assert!(parse_args(&strings(&["speed", "--runs", "0"])).is_err());
    assert!(parse_args(&strings(&["speed", "--beam", "0"])).is_err());
    assert!(parse_args(&strings(&["speed", "--beam", "9"])).is_err());
    assert!(parse_args(&strings(&["speed", "--bogus"])).is_err());
    assert!(parse_args(&strings(&["speed", "--runs"])).is_err());

    assert!(parse_args(&strings(&["two-voices"])).is_err());
    assert!(parse_args(&strings(&["two-voices", "--audio", "a.wav"])).is_err());
    assert!(parse_args(&strings(&[
        "two-voices",
        "--audio",
        "a.wav",
        "--enroll-a",
        "ea.wav"
    ]))
    .is_err());
    assert!(parse_args(&strings(&[
        "two-voices",
        "--audio",
        "a.wav",
        "--enroll-a",
        "ea.wav",
        "--enroll-b",
        "eb.wav",
        "--bogus",
    ]))
    .is_err());
}

#[test]
fn pure_rust_wav_reader_handles_pcm16_stereo_float32_and_errors() {
    // PCM-16 mono with an extra LIST chunk before data.
    let mono = make_pcm16_wav(16_000, 1, &[0, 16_384, -16_384, 32_767], true);
    let samples = read_wav_16k_mono(&mono).unwrap();
    assert_eq!(samples.len(), 4);
    assert!((samples[0] - 0.0).abs() < 1e-6);
    assert!((samples[1] - 0.5).abs() < 1e-6);
    assert!((samples[2] + 0.5).abs() < 1e-6);

    // PCM-16 stereo downmixes to (L + R) / 2.
    let stereo = make_pcm16_wav(16_000, 2, &[16_384, -16_384, 16_384, 16_384], false);
    let downmixed = read_wav_16k_mono(&stereo).unwrap();
    assert_eq!(downmixed.len(), 2);
    assert!(downmixed[0].abs() < 1e-6);
    assert!((downmixed[1] - 0.5).abs() < 1e-6);

    // IEEE float32 mono sanitizes NaN to 0.0.
    let f32_wav = make_f32_wav(16_000, 1, &[0.25, f32::NAN, -0.75]);
    let f32_samples = read_wav_16k_mono(&f32_wav).unwrap();
    assert_eq!(f32_samples, vec![0.25, 0.0, -0.75]);

    // Errors on invalid headers, wrong sample rate, or empty data.
    assert!(read_wav_16k_mono(b"not a wav").is_err());
    let wrong_rate = make_pcm16_wav(48_000, 1, &[0, 100], false);
    assert!(read_wav_16k_mono(&wrong_rate).is_err());
    let empty_data = make_pcm16_wav(16_000, 1, &[], false);
    assert!(read_wav_16k_mono(&empty_data).is_err());

    // End-to-end file load through load_audio_16k_mono without ffmpeg.
    let dir = tempfile::tempdir().unwrap();
    let wav_path = dir.path().join("probe.wav");
    std::fs::write(&wav_path, &mono).unwrap();
    let loaded = load_audio_16k_mono(&wav_path).unwrap();
    assert_eq!(loaded.len(), 4);
}

#[test]
fn sha256_helpers_match_known_digest_and_file() {
    let digest = sha256_bytes(b"abc");
    assert_eq!(
        digest,
        "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
    );
    assert_eq!(sha256_prefix(&digest), "ba7816bf8f01");

    let dir = tempfile::tempdir().unwrap();
    let file = dir.path().join("sample.bin");
    std::fs::write(&file, b"abc").unwrap();
    assert_eq!(sha256_file(&file).unwrap(), digest);
    assert!(sha256_file(&dir.path().join("missing.bin")).is_err());
}

#[test]
fn synthetic_probe_is_deterministic_finite_and_exact_length() {
    let a = synthesize_probe_audio(2.5);
    let b = synthesize_probe_audio(2.5);
    assert_eq!(a.len(), 40_000);
    assert_eq!(a, b);
    assert!(a.iter().all(|s| s.is_finite() && s.abs() <= 1.0));
    let rms =
        (a.iter().map(|s| f64::from(*s) * f64::from(*s)).sum::<f64>() / a.len() as f64).sqrt();
    assert!(rms > 0.05 && rms < 0.4, "unexpected probe RMS: {rms}");
}

#[test]
fn speed_report_json_and_table_compute_exact_metrics() {
    assert_eq!(percentile(&[10.0, 20.0, 30.0, 40.0], 50.0), 25.0);
    let report = summarize_speed(
        "openramble-voice-v5.2-Q8_0".into(),
        "36073af6314986cbdf0e43a77e2978c8d4a4757d863c61ff67f262df362e7009".into(),
        "AVX2".into(),
        4,
        4,
        true,
        412.5,
        "synthetic 10.0 s probe".into(),
        1,
        10.0,
        vec![500.0, 200.0, 220.0, 240.0, 260.0],
    );

    // Cold run is 500 ms; steady runs are [200, 220, 240, 260] -> median 230 ms.
    assert_eq!(report.cold_ms, 500.0);
    assert!((report.steady_median_ms - 230.0).abs() < 1e-6);
    assert!((report.rtf - 0.023).abs() < 1e-6);
    assert!((report.x_realtime - (10_000.0 / 230.0)).abs() < 1e-4);

    let json = report.to_json();
    assert_eq!(json["bench"], "speed");
    assert_eq!(json["model_sha256_prefix"], "36073af63149");
    assert_eq!(json["threads"], 4);
    assert_eq!(json["beam_width"], 4);
    assert_eq!(json["has_speaker_cond"], true);
    assert_eq!(json["cold_ms"], 500.0);
    assert_eq!(json["steady_median_ms"], 230.0);

    let table = report.format_table();
    assert!(table.contains("openramble-voice-v5.2-Q8_0"));
    assert!(table.contains("sha256:36073af63149"));
    assert!(table.contains("AVX2 kernels, 4 threads, beam 4, speaker-cond yes"));
    assert!(table.contains("0.0230 RTF"));
}

#[test]
fn two_voices_report_json_and_table_include_audio_sha256_and_passes() {
    let report = TwoVoicesReport {
        model: "openramble-voice-v5.2-Q8_0".into(),
        model_sha256: "36073af6314986cbdf0e43a77e2978c8d4a4757d863c61ff67f262df362e7009".into(),
        model_sha256_prefix: "36073af63149".into(),
        speaker_model_sha256: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
            .into(),
        speaker_model_sha256_prefix: "aaaaaaaaaaaa".into(),
        kernels: "AVX2".into(),
        threads: 4,
        beam_width: 4,
        has_speaker_cond: true,
        audio_path: "overlap.wav".into(),
        audio_sha256: "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad".into(),
        audio_sha256_prefix: "ba7816bf8f01".into(),
        audio_seconds: 6.4,
        passes: vec![
            TwoVoicesPass {
                label: "lock_off".into(),
                enroll_sha256_prefix: None,
                transcript: "Meet me at two in room four".into(),
                word_count: 7,
                speaker_ms: 0.0,
                asr_ms: 140.0,
                total_ms: 140.0,
                used_speaker_conditioning: false,
            },
            TwoVoicesPass {
                label: "profile_a".into(),
                enroll_sha256_prefix: Some("111111111111".into()),
                transcript: "Meet me at two".into(),
                word_count: 4,
                speaker_ms: 48.0,
                asr_ms: 145.0,
                total_ms: 193.0,
                used_speaker_conditioning: true,
            },
            TwoVoicesPass {
                label: "profile_b".into(),
                enroll_sha256_prefix: Some("222222222222".into()),
                transcript: "Room four is booked".into(),
                word_count: 4,
                speaker_ms: 47.0,
                asr_ms: 144.0,
                total_ms: 191.0,
                used_speaker_conditioning: true,
            },
            TwoVoicesPass {
                label: "profile_c".into(),
                enroll_sha256_prefix: Some("333333333333".into()),
                transcript: String::new(),
                word_count: 0,
                speaker_ms: 46.0,
                asr_ms: 138.0,
                total_ms: 184.0,
                used_speaker_conditioning: true,
            },
        ],
    };

    let json = report.to_json();
    assert_eq!(json["bench"], "two-voices");
    assert_eq!(
        json["audio_sha256"],
        "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
    );
    assert_eq!(json["passes"].as_array().unwrap().len(), 4);
    assert_eq!(json["passes"][1]["label"], "profile_a");
    assert_eq!(json["passes"][3]["word_count"], 0);

    let table = report.format_table();
    assert!(table.contains("ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"));
    assert!(table.contains("profile_a"));
    assert!(table.contains("Meet me at two"));
    assert!(table.contains("profile_c"));
    assert!(table.contains("<empty>"));
}

#[test]
fn cli_binary_help_and_graceful_missing_file_errors() {
    let bin = env!("CARGO_BIN_EXE_openramble");

    let top_help = Command::new(bin).arg("--help").output().unwrap();
    assert!(top_help.status.success());
    let top_stdout = String::from_utf8_lossy(&top_help.stdout);
    assert!(top_stdout.contains("openramble bench speed"));
    assert!(top_stdout.contains("openramble bench two-voices"));

    let bench_help = Command::new(bin)
        .args(["bench", "--help"])
        .output()
        .unwrap();
    assert!(bench_help.status.success());
    let bench_stdout = String::from_utf8_lossy(&bench_help.stdout);
    assert!(bench_stdout.contains("openramble bench speed"));
    assert!(bench_stdout.contains("openramble bench two-voices"));
    assert!(bench_stdout.contains("--enroll-a PATH"));
    assert!(bench_stdout.contains("--speaker-model PATH"));

    let missing_model = Command::new(bin)
        .args([
            "bench",
            "speed",
            "--model",
            "/nonexistent/openramble-missing.gguf",
        ])
        .output()
        .unwrap();
    assert!(!missing_model.status.success());
    let err_model = String::from_utf8_lossy(&missing_model.stderr);
    assert!(
        err_model.contains("model path does not exist"),
        "stderr: {err_model}"
    );

    let missing_audio = Command::new(bin)
        .args([
            "bench",
            "two-voices",
            "--audio",
            "/nonexistent/mix.wav",
            "--enroll-a",
            "/nonexistent/a.wav",
            "--enroll-b",
            "/nonexistent/b.wav",
        ])
        .output()
        .unwrap();
    assert!(!missing_audio.status.success());
    let err_audio = String::from_utf8_lossy(&missing_audio.stderr);
    assert!(
        err_audio.contains("/nonexistent/mix.wav"),
        "stderr: {err_audio}"
    );

    // Existing WAV files with missing model fail cleanly before engine load.
    let dir = tempfile::tempdir().unwrap();
    let wav = make_pcm16_wav(16_000, 1, &[0; 1600], false);
    let mix = dir.path().join("mix.wav");
    let a = dir.path().join("a.wav");
    let b = dir.path().join("b.wav");
    std::fs::write(&mix, &wav).unwrap();
    std::fs::write(&a, &wav).unwrap();
    std::fs::write(&b, &wav).unwrap();

    let missing_two_model = Command::new(bin)
        .args([
            "bench",
            "two-voices",
            "--audio",
            mix.to_str().unwrap(),
            "--enroll-a",
            a.to_str().unwrap(),
            "--enroll-b",
            b.to_str().unwrap(),
            "--model",
            "/nonexistent/model.gguf",
        ])
        .output()
        .unwrap();
    assert!(!missing_two_model.status.success());
    let err_two_model = String::from_utf8_lossy(&missing_two_model.stderr);
    assert!(
        err_two_model.contains("model path does not exist"),
        "stderr: {err_two_model}"
    );
}
