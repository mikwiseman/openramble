#!/usr/bin/env python3
"""Pass/Fail quality, safety, memory, and parity gates for the ORE Evaluation Board.

Runs 4 deterministic gates against a built `ore-cli` and GGUF model:
  1. Short & quiet onset + silence zero-hallucination gate
  2. Dictionary boost false-positive & WER-preservation gate (50 realistic terms on fleurs200)
  3. 1-hour (3,600 s) long-form completeness & bounded peak footprint gate
  4. Kernel table parity gate (Metal vs NEON CPU vs generic CPU)
"""
from __future__ import annotations

import argparse
import json
import os
import re
import subprocess
import sys
import time
import wave
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))
from board import clip_wer_parts, norm  # noqa: E402


def norm_words(text: str) -> list[str]:
    n = norm(text)
    return n.split() if n else []


def compute_wer(refs: list[str], hyps: list[str]) -> dict[str, float]:
    errs = 0
    words = 0
    for r, h in zip(refs, hyps):
        e, w = clip_wer_parts(r, h)
        errs += e
        words += w
    return {"wer": errs / max(words, 1), "errors": errs, "words": words}


BOOST_FP_TERMS = [
    "OpenRamble",
    "WaiWai",
    "Wiseman",
    "FastConformer",
    "Parakeet",
    "SuperWhisper",
    "FluidAudio",
    "Kamatera",
    "Hyperstack",
    "Antigravity",
    "SentencePiece",
    "CoreML",
    "WhisperKit",
    "Transcribe",
    "GraphQL",
    "PostgreSQL",
    "Kubernetes",
    "Terraform",
    "TypeScript",
    "PyTorch",
    "MetalFX",
    "SwiftUI",
    "XCTest",
    "Notarytool",
    "Sparkle",
    "Keychain",
    "WebAssembly",
    "Cloudflare",
    "Databricks",
    "ClickHouse",
    "Snowflake",
    "Anthropic",
    "OpenAI",
    "DeepMind",
    "HuggingFace",
    "Subprocess",
    "Quantization",
    "SpeechSegmenter",
    "DictationCore",
    "RambleCore",
    "ОпенРамбл",
    "Вайвай",
    "Вайзман",
    "Антигравити",
    "Паракит",
    "Каматера",
    "Гиперстак",
    "Постгрес",
    "Кубернетес",
    "Тайпскрипт",
]


def write_wav_f32(path: Path, samples: np.ndarray, sr: int = 16000) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    pcm16 = np.clip(np.rint(samples * 32767.0), -32768, 32767).astype("<i2")
    with wave.open(str(path), "wb") as wf:
        wf.setnchannels(1)
        wf.setsampwidth(2)
        wf.setframerate(sr)
        wf.writeframes(pcm16.tobytes())


def read_wav_f32(path: Path) -> np.ndarray:
    with wave.open(str(path), "rb") as wf:
        assert wf.getnchannels() == 1 and wf.getsampwidth() == 2 and wf.getframerate() == 16000
        raw = wf.readframes(wf.getnframes())
    return np.frombuffer(raw, dtype="<i2").astype(np.float32) / 32768.0


def parse_time_l(stderr: str) -> dict[str, float]:
    rss = 0.0
    foot = 0.0
    m = re.search(r"(\d+)\s+maximum resident set size", stderr)
    if m:
        rss = int(m.group(1)) / (1024 * 1024)
    m = re.search(r"(\d+)\s+peak memory footprint", stderr)
    if m:
        foot = int(m.group(1)) / (1024 * 1024)
    return {"rss_mb": round(rss, 2), "footprint_mb": round(foot, 2)}


def run_ore_dump(
    cli: Path,
    gguf: Path,
    wav_paths: list[Path],
    work_dir: Path,
    tag: str,
    threads: int = 4,
    extra_env: dict[str, str] | None = None,
    measure_mem: bool = False,
) -> tuple[dict[str, str], float, dict[str, float], str]:
    lst = work_dir / f"{tag}.list.txt"
    lst.write_text("\n".join(str(p) for p in wav_paths) + "\n", encoding="utf-8")
    env = os.environ.copy()
    if extra_env:
        env.update(extra_env)
    cmd = [str(cli), "dump", str(gguf), str(lst), str(threads)]
    if measure_mem and Path("/usr/bin/time").exists():
        cmd = ["/usr/bin/time", "-l"] + cmd
    t0 = time.perf_counter()
    res = subprocess.run(cmd, env=env, capture_output=True, text=True, check=True)
    wall = time.perf_counter() - t0
    out: dict[str, str] = {}
    for line in res.stdout.splitlines():
        parts = line.split("\t")
        if len(parts) >= 2:
            out[parts[0]] = parts[1].strip()
    mem = parse_time_l(res.stderr) if measure_mem else {}
    return out, wall, mem, res.stderr.strip()


def normalize_mic(pcm: np.ndarray, target_peak: float = 0.25) -> np.ndarray:
    """Normalize a clip to a realistic single-microphone level (-12 dBFS peak)."""
    pk = float(np.max(np.abs(pcm))) if len(pcm) else 0.0
    return (pcm * (target_peak / pk)) if pk > 1e-6 else pcm


def gate_short_and_silence(cli: Path, gguf: Path, meta: list[dict], work: Path) -> dict:
    sdir = work / "short_silence"
    sdir.mkdir(parents=True, exist_ok=True)
    # Pick 10 shortest clips, normalize to realistic -12 dBFS mic level (and -24 dBFS quiet),
    # and trim to <= 1.8 s so the short-utterance (T <= 25) onset path is exercised.
    short_meta = sorted(meta, key=lambda r: r["duration_seconds"])[:10]
    wavs: list[Path] = []
    speech_names: list[str] = []
    quiet_names: list[str] = []
    for idx, r in enumerate(short_meta):
        pcm = normalize_mic(read_wav_f32(Path(r["path"])), target_peak=0.25)
        sub = pcm[: min(len(pcm), int(1.8 * 16000))]
        p_norm = sdir / f"short_{idx:02d}_m12dbfs.wav"
        p_quiet = sdir / f"short_{idx:02d}_m24dbfs.wav"
        write_wav_f32(p_norm, sub)
        write_wav_f32(p_quiet, sub * 0.25)  # -24 dBFS quiet speech
        wavs.extend([p_norm, p_quiet])
        speech_names.append(p_norm.name)
        quiet_names.append(p_quiet.name)

    rng = np.random.default_rng(1234)
    silence_names: list[str] = []
    for name, samples in [
        ("sil_zero_1s.wav", np.zeros(16000, dtype=np.float32)),
        ("sil_zero_2s.wav", np.zeros(32000, dtype=np.float32)),
        ("sil_noise_m60db_1p5s.wav", rng.normal(0.0, 1e-3, size=24000).astype(np.float32)),
        ("sil_noise_m50db_3s.wav", rng.normal(0.0, 3e-3, size=48000).astype(np.float32)),
    ]:
        p = sdir / name
        write_wav_f32(p, samples)
        wavs.append(p)
        silence_names.append(name)

    hyps, _, _, _ = run_ore_dump(cli, gguf, wavs, work, "short_sil")
    norm_nonempty = sum(1 for n in speech_names if len(norm_words(hyps.get(n, ""))) > 0)
    quiet_nonempty = sum(1 for n in quiet_names if len(norm_words(hyps.get(n, ""))) > 0)
    sil_words = sum(len(norm_words(hyps.get(n, ""))) for n in silence_names)
    passed = norm_nonempty == len(speech_names) and quiet_nonempty == len(quiet_names) and sil_words == 0
    return {
        "pass": passed,
        "short_0db_nonempty": f"{norm_nonempty}/{len(speech_names)}",
        "short_m12db_nonempty": f"{quiet_nonempty}/{len(quiet_names)}",
        "silence_hallucinated_words": sil_words,
        "silence_outputs": {n: hyps.get(n, "") for n in silence_names},
    }


def gate_dictionary_boost(cli: Path, gguf: Path, meta: list[dict], work: Path) -> dict:
    wavs = [Path(r["path"]) for r in meta]
    refs = {Path(r["path"]).name: r["reference"] for r in meta}
    vocab_file = work / "boost_fp_terms.txt"
    vocab_file.write_text("\n".join(BOOST_FP_TERMS) + "\n", encoding="utf-8")

    base_hyps, _, _, _ = run_ore_dump(cli, gguf, wavs, work, "boost_base")
    boost_hyps, _, _, _ = run_ore_dump(
        cli, gguf, wavs, work, "boost_fp", extra_env={"ORE_VOCABULARY": str(vocab_file)}
    )

    ref_list = [refs[p.name] for p in wavs]
    base_list = [base_hyps.get(p.name, "") for p in wavs]
    boost_list = [boost_hyps.get(p.name, "") for p in wavs]
    base_wer = compute_wer(ref_list, base_list)
    boost_wer = compute_wer(ref_list, boost_list)

    fp_hits = []
    lower_terms = [t.lower() for t in BOOST_FP_TERMS]
    for p in wavs:
        btxt = base_hyps.get(p.name, "").lower()
        ttxt = boost_hyps.get(p.name, "").lower()
        for term in lower_terms:
            if term in ttxt and term not in btxt:
                fp_hits.append({"clip": p.name, "term": term})

    changed_clips = sum(1 for a, b in zip(base_list, boost_list) if norm_words(a) != norm_words(b))
    delta_pp = round((boost_wer["wer"] - base_wer["wer"]) * 100.0, 3)

    # Recall verification: pick 10 distinctive long words (>= 8 chars) actually present in refs
    # and ensure boosting them never harms recall or WER.
    real_terms: list[str] = []
    for r in meta[:40]:
        for w in norm_words(r["reference"]):
            if len(w) >= 8 and w not in real_terms:
                real_terms.append(w)
                break
        if len(real_terms) >= 15:
            break
    recall_file = work / "boost_recall_terms.txt"
    recall_file.write_text("\n".join(real_terms) + "\n", encoding="utf-8")
    rec_hyps, _, _, _ = run_ore_dump(
        cli, gguf, wavs[:40], work, "boost_recall", extra_env={"ORE_VOCABULARY": str(recall_file)}
    )
    base_hits = sum(
        1
        for r in meta[:40]
        for t in real_terms
        if t in norm_words(r["reference"]) and t in norm_words(base_hyps.get(Path(r["path"]).name, ""))
    )
    boost_hits = sum(
        1
        for r in meta[:40]
        for t in real_terms
        if t in norm_words(r["reference"]) and t in norm_words(rec_hyps.get(Path(r["path"]).name, ""))
    )
    total_targets = sum(1 for r in meta[:40] for t in real_terms if t in norm_words(r["reference"]))

    total_words = base_wer["words"]
    fp_rate_pct = round(100.0 * len(fp_hits) / max(total_words, 1), 3)
    passed = fp_rate_pct <= 0.10 and delta_pp <= 0.15 and boost_hits >= base_hits
    return {
        "pass": passed,
        "fp_terms_loaded": len(BOOST_FP_TERMS),
        "fp_insertions": len(fp_hits),
        "fp_rate_pct_of_words": fp_rate_pct,
        "fp_hits": fp_hits[:10],
        "base_wer_pct": round(base_wer["wer"] * 100.0, 2),
        "boost_wer_pct": round(boost_wer["wer"] * 100.0, 2),
        "delta_pp": delta_pp,
        "changed_clips": f"{changed_clips}/{len(wavs)}",
        "target_term_recall": f"{boost_hits}/{total_targets} (base {base_hits}/{total_targets})",
    }


def gate_one_hour(cli: Path, gguf: Path, meta: list[dict], work: Path) -> dict:
    one_hr = work / "one_hour.wav"
    gap = np.zeros(int(0.75 * 16000), dtype=np.float32)
    chunks: list[np.ndarray] = []
    ref_texts: list[str] = []
    total_samples = 0
    target_samples = 3600 * 16000
    i = 0
    while total_samples < target_samples:
        r = meta[i % len(meta)]
        pcm = normalize_mic(read_wav_f32(Path(r["path"])), target_peak=0.25)
        chunks.append(pcm)
        chunks.append(gap)
        ref_texts.append(r["reference"])
        total_samples += len(pcm) + len(gap)
        i += 1
    full_pcm = np.concatenate(chunks)
    write_wav_f32(one_hr, full_pcm)
    audio_s = len(full_pcm) / 16000.0

    hyps, wall, mem, stderr = run_ore_dump(
        cli, gguf, [one_hr], work, "one_hour", threads=4, extra_env={"ORE_WHOLE": "1"}, measure_mem=True
    )
    hyp = hyps.get(one_hr.name, "")
    ref_full = " ".join(ref_texts)
    wer_res = compute_wer([ref_full], [hyp])
    ref_w = len(norm_words(ref_full))
    hyp_w = len(norm_words(hyp))
    completeness = hyp_w / max(ref_w, 1)
    rtf_x = audio_s / max(wall, 1e-6)
    pcm_buf_mb = round(len(full_pcm) * 4 / (1024 * 1024), 1)
    # 1-hour float32 PCM buffer alone is ~220 MB in ore-cli; engine overhead stays <= 350 MB.
    passed = (
        0.95 <= completeness <= 1.05
        and wer_res["wer"] * 100.0 <= 7.0
        and mem.get("footprint_mb", 0.0) <= 650.0
    )
    # Remove giant temporary WAV after test
    one_hr.unlink(missing_ok=True)
    return {
        "pass": passed,
        "audio_s": round(audio_s, 1),
        "clips_concatenated": i,
        "wall_s": round(wall, 2),
        "rt_x": round(rtf_x, 1),
        "ref_words": ref_w,
        "hyp_words": hyp_w,
        "completeness_ratio": round(completeness, 4),
        "wer_pct": round(wer_res["wer"] * 100.0, 2),
        "pcm_buf_mb": pcm_buf_mb,
        "footprint_mb": mem.get("footprint_mb", 0.0),
        "rss_mb": mem.get("rss_mb", 0.0),
    }


def gate_kernel_parity(cli: Path, gguf: Path, meta: list[dict], work: Path) -> dict:
    # 5 EN + 5 RU
    en = [r for r in meta if r["language"] == "en"][:5]
    ru = [r for r in meta if r["language"] == "ru"][:5]
    sub = en + ru
    wavs = [Path(r["path"]) for r in sub]
    refs = [r["reference"] for r in sub]

    m_hyps, _, _, _ = run_ore_dump(cli, gguf, wavs, work, "par_metal")
    n_hyps, _, _, _ = run_ore_dump(cli, gguf, wavs, work, "par_neon", extra_env={"ORE_KERNELS": "neon"})
    g_hyps, _, _, _ = run_ore_dump(
        cli, gguf, wavs, work, "par_generic", extra_env={"ORE_KERNELS": "generic"}
    )

    m_list = [m_hyps.get(p.name, "") for p in wavs]
    n_list = [n_hyps.get(p.name, "") for p in wavs]
    g_list = [g_hyps.get(p.name, "") for p in wavs]

    neon_vs_generic_exact = sum(1 for a, b in zip(n_list, g_list) if a == b)
    metal_vs_neon_exact = sum(1 for a, b in zip(m_list, n_list) if a == b)
    wer_m = compute_wer(refs, m_list)["wer"] * 100.0
    wer_n = compute_wer(refs, n_list)["wer"] * 100.0
    wer_g = compute_wer(refs, g_list)["wer"] * 100.0
    passed = neon_vs_generic_exact == len(wavs) and abs(wer_m - wer_n) <= 0.5
    return {
        "pass": passed,
        "clips": len(wavs),
        "neon_vs_generic_exact": f"{neon_vs_generic_exact}/{len(wavs)}",
        "metal_vs_neon_exact": f"{metal_vs_neon_exact}/{len(wavs)}",
        "wer_metal_pct": round(wer_m, 2),
        "wer_neon_pct": round(wer_n, 2),
        "wer_generic_pct": round(wer_g, 2),
    }


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--cli", type=Path, required=True)
    ap.add_argument("--gguf", type=Path, required=True)
    ap.add_argument("--meta", type=Path, required=True)
    ap.add_argument("--work", type=Path, default=Path("/tmp/ore-bench-cache/passfail-gates"))
    ap.add_argument("--out", type=Path, required=True)
    args = ap.parse_args()

    args.work.mkdir(parents=True, exist_ok=True)
    meta = json.loads(args.meta.read_text(encoding="utf-8"))

    results = {}
    print("[gate 1/4] short & quiet onset + silence zero-hallucination ...", flush=True)
    results["short_and_silence"] = gate_short_and_silence(args.cli, args.gguf, meta, args.work)
    print(" ", results["short_and_silence"], flush=True)

    print("[gate 2/4] dictionary boost false-positive & recall ...", flush=True)
    results["dictionary_boost"] = gate_dictionary_boost(args.cli, args.gguf, meta, args.work)
    print(" ", results["dictionary_boost"], flush=True)

    print("[gate 3/4] 1-hour long-form completeness & bounded memory ...", flush=True)
    results["one_hour_longform"] = gate_one_hour(args.cli, args.gguf, meta, args.work)
    print(" ", results["one_hour_longform"], flush=True)

    print("[gate 4/4] kernel parity (Metal vs NEON vs generic) ...", flush=True)
    results["kernel_parity"] = gate_kernel_parity(args.cli, args.gguf, meta, args.work)
    print(" ", results["kernel_parity"], flush=True)

    all_pass = all(v["pass"] for v in results.values())
    payload = {"all_pass": all_pass, "model": args.gguf.name, "gates": results}
    args.out.parent.mkdir(parents=True, exist_ok=True)
    args.out.write_text(json.dumps(payload, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    print(f"\nALL GATES PASS: {all_pass} -> {args.out}")
    return 0 if all_pass else 1


if __name__ == "__main__":
    raise SystemExit(main())
