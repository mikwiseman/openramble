#!/usr/bin/env python3
"""ORE Evaluation Board — honest, ABBA-interleaved, same-weights rival & product benchmark.

Three headline numbers per platform:
  1. Latency: real-take key-up -> text p50 / p95 / p99 (plus SupportLogs truth on Mac)
  2. Accuracy: WER vs reference + paired bootstrap 95% CI + lost words (deleted runs >= 3)
  3. Memory: peak physical memory footprint & max RSS (plus model size on disk & load time)

Everything else (parity, zero network symbols, short/quiet phrase onset, 1-hour completeness)
is reported as a Pass/Fail gate.

Usage:
  python3 board.py prepare
  python3 board.py run [--suite fleurs200|cadence5s|all] [--configs c1,c2,...] [--rounds 2]
  python3 board.py report
"""
from __future__ import annotations

import argparse
import glob
import json
import math
import os
import platform
import random
import re
import statistics
import subprocess
import sys
import tempfile
import time
import unicodedata
from pathlib import Path

import jiwer
import numpy as np
import soundfile as sf

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[1]
CACHE = Path(os.environ.get("ORE_BENCH_CACHE", "/tmp/ore-bench-cache"))
RESULTS_DIR = HERE / "results"
SCORECARD_INPUTS = Path.home() / ".openramble/voice/scorecard-root/scorecard-inputs.json"
SUPPORT_LOGS = Path.home() / "Library/Application Support/OpenRamble/SupportLogs"

# Models already on disk or cached in /tmp/ore-bench-cache
BASE_V3_GGUF = (
    Path.home()
    / ".openramble/release-models/parakeet-tdt-0.6b-v3-gguf"
    / "85ac09ea12fc4b1112fa76810059364bc6adc9de/parakeet-tdt-0.6b-v3-gguf/parakeet-tdt-0.6b-v3-Q8_0.gguf"
)
BASE_V3_COREML_RAW = (
    Path.home()
    / ".openramble/release-models/parakeet-tdt-0.6b-v3"
    / "aed02740059203c4a87495924f685de3722ae9ce/parakeet-tdt-0.6b-v3"
)
BASE_V3_COREML = CACHE / "fluidaudio/v3-dir"
VOICE_V3_Q4KM = (
    Path.home()
    / "Library/Application Support/OpenRamble/Models/openramble-voice-v3-gguf"
    / "08b5323757a4626772606265d04564639a031084/openramble-voice-v3-gguf/parakeet-ultra-Q4_K_M.gguf"
)
VOICE_V4_Q8 = (
    Path.home()
    / ".openramble/voice/v4/flagship/flagship-b6/q8_0/openramble-voice-v4-flagship-b6-Q8_0.gguf"
)
VOICE_V4_Q4 = (
    Path.home()
    / ".openramble/voice/v4/flagship/flagship-b6/q4_k_m/openramble-voice-v4-flagship-b6-Q4_K_M.gguf"
)
THESTAGE_Q8 = (
    Path.home()
    / ".openramble/voice/teachers/thewhisper-large-v3-turbo/thewhisper-large-v3-turbo-Q8_0.gguf"
)
APPLE_BIN = Path.home() / ".openramble/voice/teachers/apple/apple-transcribe"
TCPP_CLI = Path.home() / ".openramble/voice/train/tcpp-build/bin/transcribe-cli"
ORE_RUNNER = CACHE / "ore-build/ore_bench_runner"
FLUID_RUNNER = CACHE / "fluidaudio-v3-build/release/fluidaudio-v3-runner"
SHERPA_PY = CACHE / "sherpa-onnx/venv/bin/python"
SHERPA_MODEL = CACHE / "sherpa-onnx/models/v3-int8"
MLX_PY = CACHE / "parakeet-mlx/venv/bin/python"
MLX_MODEL = CACHE / "parakeet-mlx/models/v3"

WORD_RE = re.compile(r"[^\W_]+")


def norm(text: str) -> str:
    return " ".join(WORD_RE.findall(unicodedata.normalize("NFC", text).lower().replace("ё", "е")))


def pct(values: list[float], p: float) -> float | None:
    if not values:
        return None
    x = sorted(values)
    at = (len(x) - 1) * p
    lo, hi = int(at), math.ceil(at)
    return x[lo] + (x[hi] - x[lo]) * (at - lo)


def dir_size_mb(path: Path) -> float:
    if path.is_file():
        return path.stat().st_size / 1e6
    if path.is_dir():
        return sum(p.stat().st_size for p in path.rglob("*") if p.is_file()) / 1e6
    return 0.0


def count_deleted_runs(ref: str, hyp: str, min_run: int = 3) -> int:
    r_words = norm(ref).split()
    h_words = norm(hyp).split()
    if not r_words:
        return 0
    out = jiwer.process_words(" ".join(r_words), " ".join(h_words))
    lost = 0
    for chunk in out.alignments[0]:
        if chunk.type == "delete":
            n = chunk.ref_end_idx - chunk.ref_start_idx
            if n >= min_run:
                lost += n
    return lost


def clip_wer_parts(ref: str, hyp: str) -> tuple[int, int]:
    r = norm(ref)
    h = norm(hyp)
    if not r:
        return (len(h.split()), 0)
    out = jiwer.process_words(r, h)
    errs = out.substitutions + out.deletions + out.insertions
    words = out.hits + out.substitutions + out.deletions
    return errs, words


def paired_bootstrap_wer_delta(
    base_parts: list[tuple[int, int]], cand_parts: list[tuple[int, int]], n_boot: int = 2000, seed: int = 20261209
) -> tuple[float, float, float]:
    """Return (delta_pct, ci_lo_pct, ci_hi_pct) where negative = candidate better than base."""
    n = len(base_parts)
    assert n == len(cand_parts) and n > 0
    be = np.array([x[0] for x in base_parts], dtype=np.float64)
    bw = np.array([x[1] for x in base_parts], dtype=np.float64)
    ce = np.array([x[0] for x in cand_parts], dtype=np.float64)
    cw = np.array([x[1] for x in cand_parts], dtype=np.float64)
    delta = 100.0 * (ce.sum() / cw.sum() - be.sum() / bw.sum())
    rng = np.random.default_rng(seed)
    idx = rng.integers(0, n, size=(n_boot, n))
    b_wer = be[idx].sum(axis=1) / np.maximum(bw[idx].sum(axis=1), 1.0)
    c_wer = ce[idx].sum(axis=1) / np.maximum(cw[idx].sum(axis=1), 1.0)
    diffs = 100.0 * (c_wer - b_wer)
    lo, hi = np.percentile(diffs, [2.5, 97.5])
    return float(delta), float(lo), float(hi)


def ensure_pcm16_wav(src: Path, dst: Path) -> float:
    """Convert any 16 kHz WAV (including float32) to standard 16-bit PCM WAV so every runner reads identical bits."""
    if not dst.exists():
        dst.parent.mkdir(parents=True, exist_ok=True)
        samples, sr = sf.read(str(src), dtype="float32", always_2d=False)
        if samples.ndim > 1:
            samples = samples.mean(axis=1)
        assert sr == 16000, f"{src}: expected 16kHz, got {sr}"
        sf.write(str(dst), samples, 16000, subtype="PCM_16")
    info = sf.info(str(dst))
    return float(info.duration)


def prepare() -> None:
    sc = json.loads(SCORECARD_INPUTS.read_text())
    wav_dir = CACHE / "wav16"
    fleurs_rows = []
    for r in sc["fleurs"]:
        src = Path(r["path"])
        dst = wav_dir / f"{r['id']}.wav"
        dur = ensure_pcm16_wav(src, dst)
        fleurs_rows.append({
            "id": r["id"],
            "path": str(dst),
            "language": r["language"],
            "reference": r["reference"],
            "duration_seconds": round(dur, 3),
        })

    # Warmup row: first EN clip (excluded from all metrics)
    warmup = {"id": "__warmup__", "path": fleurs_rows[0]["path"]}

    # Representative 10-clip cadence5s set: 5 EN + 5 RU spanning ~4s..16s
    cadence_rows = []
    for lang in ("en", "ru"):
        pool = sorted((r for r in fleurs_rows if r["language"] == lang), key=lambda x: x["duration_seconds"])
        targets = [4.0, 6.0, 8.5, 11.5, 15.0]
        used = set()
        for t in targets:
            best = min((r for r in pool if r["id"] not in used), key=lambda r: abs(r["duration_seconds"] - t))
            used.add(best["id"])
            cadence_rows.append(best)

    (CACHE / "manifests").mkdir(parents=True, exist_ok=True)
    RESULTS_DIR.mkdir(parents=True, exist_ok=True)
    for name, items in (("fleurs200", fleurs_rows), ("cadence5s", cadence_rows)):
        (RESULTS_DIR / f"{name}.meta.json").write_text(json.dumps(items, ensure_ascii=False, indent=2) + "\n")
        with (CACHE / "manifests" / f"{name}.jsonl").open("w") as f:
            for row in [warmup] + [{"id": x["id"], "path": x["path"]} for x in items]:
                f.write(json.dumps(row) + "\n")
        with (CACHE / "manifests" / f"{name}.list").open("w") as f:
            for row in [warmup] + [{"id": x["id"], "path": x["path"]} for x in items]:
                f.write(row["path"] + "\n")
    print(f"Prepared fleurs200 ({len(fleurs_rows)} clips, {sum(x['duration_seconds'] for x in fleurs_rows):.1f}s) "
          f"and cadence5s ({len(cadence_rows)} clips)")


def parse_time_l(stderr: str) -> dict:
    out = {}
    for key, pat in (
        ("max_rss_bytes", r"(\d+)\s+maximum resident set size"),
        ("peak_footprint_bytes", r"(\d+)\s+peak memory footprint"),
        ("real_seconds", r"([\d.]+)\s+real"),
    ):
        m = re.search(pat, stderr)
        if m:
            out[key] = float(m.group(1))
    return out


def parse_tcpp_output(stdout: str, manifest_rows: list[dict]) -> list[dict]:
    parsed = []
    load_s = 0.0
    for ln in stdout.splitlines():
        s = ln.strip()
        if not s.startswith("{"):
            continue
        obj = json.loads(s)
        if obj.get("type") == "batch_header":
            load_s = obj.get("load_ms", 0.0) / 1000.0
        elif "text" in obj:
            parsed.append(obj)
    if len(parsed) != len(manifest_rows):
        raise RuntimeError(f"transcribe-cli got {len(parsed)} rows vs {len(manifest_rows)}")
    out = [{"id": "__load__", "load_seconds": load_s}]
    for row, rec in zip(manifest_rows, parsed):
        wall_s = (rec.get("mel_ms", 0.0) + rec.get("encode_ms", 0.0) + rec.get("decode_ms", 0.0)) / 1000.0
        out.append({
            "id": row["id"],
            "text": rec.get("text", "").strip(),
            "wall_seconds": wall_s,
            "mel_ms": rec.get("mel_ms", 0.0),
            "encode_ms": rec.get("encode_ms", 0.0),
            "decode_ms": rec.get("decode_ms", 0.0),
        })
    return out


def parse_apple_output(stdout: str, manifest_rows: list[dict]) -> list[dict]:
    parsed = []
    for ln in stdout.splitlines():
        s = ln.strip()
        if s.startswith("{"):
            obj = json.loads(s)
            if "text" in obj or "path" in obj:
                parsed.append(obj)
    out = [{"id": "__load__", "load_seconds": 0.0}]
    for row, rec in zip(manifest_rows, parsed):
        out.append({
            "id": row["id"],
            "text": rec.get("text", "").strip(),
            "wall_seconds": rec.get("seconds", rec.get("elapsed_s", rec.get("wall_seconds", 0.0))),
        })
    return out


def config_catalog() -> dict[str, dict]:
    return {
        # --- Same weights: NVIDIA base parakeet-tdt-0.6b-v3 ---
        "ore-metal-v3-q8": {
            "group": "same_weights_v3",
            "label": "ORE Metal (Q8_0)",
            "weights": "Base Parakeet v3 (Q8_0)",
            "model_mb": round(dir_size_mb(BASE_V3_GGUF), 1),
            "supports_cadence": True,
            "kind": "jsonl",
            "cmd": lambda m, o, idle: [
                str(ORE_RUNNER), "--model", str(BASE_V3_GGUF), "--kernels", "metal", "--threads", "4",
                *(["--idle-ms", str(idle), "--freeze-ms", "45", "--prewarm"] if idle else []),
                str(m), str(o),
            ],
        },
        "ore-cpu-v3-q8": {
            "group": "same_weights_v3",
            "label": "ORE CPU 4t (Q8_0)",
            "weights": "Base Parakeet v3 (Q8_0)",
            "model_mb": round(dir_size_mb(BASE_V3_GGUF), 1),
            "supports_cadence": False,
            "kind": "jsonl",
            "cmd": lambda m, o, idle: [
                str(ORE_RUNNER), "--model", str(BASE_V3_GGUF), "--kernels", "neon", "--threads", "4",
                str(m), str(o),
            ],
        },
        "tcpp-metal-v3-q8": {
            "group": "same_weights_v3",
            "label": "transcribe.cpp Metal (Q8_0)",
            "weights": "Base Parakeet v3 (Q8_0)",
            "model_mb": round(dir_size_mb(BASE_V3_GGUF), 1),
            "supports_cadence": False,
            "kind": "tcpp",
            "cmd": lambda lst: [
                str(TCPP_CLI), "-m", str(BASE_V3_GGUF), "--batch", str(lst),
                "--batch-jsonl", "--quiet", "--backend", "metal", "--threads", "4", "--timestamps", "none",
            ],
        },
        "tcpp-cpu-v3-q8": {
            "group": "same_weights_v3",
            "label": "transcribe.cpp CPU 4t (Q8_0)",
            "weights": "Base Parakeet v3 (Q8_0)",
            "model_mb": round(dir_size_mb(BASE_V3_GGUF), 1),
            "supports_cadence": False,
            "kind": "tcpp",
            "cmd": lambda lst: [
                str(TCPP_CLI), "-m", str(BASE_V3_GGUF), "--batch", str(lst),
                "--batch-jsonl", "--quiet", "--backend", "cpu", "--threads", "4", "--timestamps", "none",
            ],
        },
        "fluidaudio-ane-v3": {
            "group": "same_weights_v3",
            "label": "FluidAudio CoreML (ANE)",
            "weights": "Base Parakeet v3 (CoreML)",
            "model_mb": round(dir_size_mb(BASE_V3_COREML_RAW), 1),
            "supports_cadence": True,
            "memory_note": "ANE hides model outside process footprint",
            "kind": "jsonl",
            "cmd": lambda m, o, idle: [
                str(FLUID_RUNNER), "--model-dir", str(BASE_V3_COREML), "--units", "ane",
                *(["--idle-ms", str(idle)] if idle else []),
                str(m), str(o),
            ],
        },
        "sherpa-cpu-v3-int8": {
            "group": "same_weights_v3",
            "label": "sherpa-onnx CPU 4t (int8)",
            "weights": "Base Parakeet v3 (ONNX int8)",
            "model_mb": round(dir_size_mb(SHERPA_MODEL), 1),
            "supports_cadence": False,
            "kind": "jsonl",
            "cmd": lambda m, o, idle: [
                str(SHERPA_PY), "-I", str(HERE / "runners/sherpa_v3_runner.py"),
                "--model-dir", str(SHERPA_MODEL), "--provider", "cpu", "--threads", "4",
                str(m), str(o),
            ],
        },
        "mlx-gpu-v3-bf16": {
            "group": "same_weights_v3",
            "label": "parakeet-mlx GPU (bf16)",
            "weights": "Base Parakeet v3 (MLX bf16)",
            "model_mb": round(dir_size_mb(MLX_MODEL), 1),
            "supports_cadence": True,
            "kind": "jsonl",
            "cmd": lambda m, o, idle: [
                str(MLX_PY), "-I", str(HERE / "runners/mlx_v3_runner.py"),
                "--model-dir", str(MLX_MODEL), "--dtype", "bfloat16",
                *(["--idle-ms", str(idle)] if idle else []),
                str(m), str(o),
            ],
        },
        # --- Product reference row: DIFFERENT WEIGHTS (clearly separated!) ---
        "ore-metal-voice-v3-q4km": {
            "group": "product_ref",
            "label": "ORE Metal (Voice v3 Q4_K_M — shipped)",
            "weights": "OpenRamble Voice v3 (Q4_K_M)",
            "model_mb": round(dir_size_mb(VOICE_V3_Q4KM), 1),
            "supports_cadence": True,
            "kind": "jsonl",
            "cmd": lambda m, o, idle: [
                str(ORE_RUNNER), "--model", str(VOICE_V3_Q4KM), "--kernels", "metal", "--threads", "4",
                *(["--idle-ms", str(idle), "--freeze-ms", "45", "--prewarm"] if idle else []),
                str(m), str(o),
            ],
        },
        "ore-metal-voice-v4-q8": {
            "group": "product_ref",
            "label": "ORE Metal (Voice v4 flagship Q8_0)",
            "weights": "OpenRamble Voice v4 flagship-b6 (Q8_0)",
            "model_mb": round(dir_size_mb(VOICE_V4_Q8), 1),
            "supports_cadence": True,
            "kind": "jsonl",
            "cmd": lambda m, o, idle: [
                str(ORE_RUNNER), "--model", str(VOICE_V4_Q8), "--kernels", "metal", "--threads", "4",
                *(["--idle-ms", str(idle), "--freeze-ms", "45", "--prewarm"] if idle else []),
                str(m), str(o),
            ],
        },
        "thestage-metal-q8": {
            "group": "product_ref",
            "label": "TheStage Whisper Turbo (Metal Q8_0)",
            "weights": "TheStage Whisper Large-v3 Turbo (Q8_0)",
            "model_mb": round(dir_size_mb(THESTAGE_Q8), 1),
            "supports_cadence": False,
            "kind": "tcpp",
            "cmd": lambda lst: [
                str(TCPP_CLI), "-m", str(THESTAGE_Q8), "--batch", str(lst),
                "--batch-jsonl", "--quiet", "--backend", "metal", "--threads", "4", "--timestamps", "none",
            ],
        },
    }


def run_one(suite: str, round_idx: int, cfg_name: str, cfg: dict) -> None:
    manifest = CACHE / "manifests" / f"{suite}.jsonl"
    list_file = CACHE / "manifests" / f"{suite}.list"
    manifest_rows = [json.loads(ln) for ln in manifest.read_text().splitlines() if ln.strip()]
    idle_ms = 5000 if suite == "cadence5s" else 0
    if suite == "cadence5s" and not cfg.get("supports_cadence"):
        return

    out_dir = RESULTS_DIR / suite / f"r{round_idx}"
    out_dir.mkdir(parents=True, exist_ok=True)
    out_jsonl = out_dir / f"{cfg_name}.jsonl"
    out_meta = out_dir / f"{cfg_name}.time.json"

    print(f"[{suite} r{round_idx}] running {cfg_name} ...", flush=True)
    t0 = time.perf_counter()
    if cfg["kind"] == "jsonl":
        cmd = ["/usr/bin/time", "-l", *cfg["cmd"](manifest, out_jsonl, idle_ms)]
        proc = subprocess.run(cmd, capture_output=True, text=True, check=True)
        mem = parse_time_l(proc.stderr)
    elif cfg["kind"] == "tcpp":
        cmd = ["/usr/bin/time", "-l", *cfg["cmd"](list_file)]
        proc = subprocess.run(cmd, capture_output=True, text=True, check=True)
        mem = parse_time_l(proc.stderr)
        rows = parse_tcpp_output(proc.stdout, manifest_rows)
        with out_jsonl.open("w") as f:
            for r in rows:
                f.write(json.dumps(r, ensure_ascii=False) + "\n")
    else:
        raise ValueError(cfg["kind"])

    wall = time.perf_counter() - t0
    mem["outer_wall_seconds"] = round(wall, 3)
    out_meta.write_text(json.dumps(mem, indent=2) + "\n")
    rss_mb = (mem.get("max_rss_bytes") or 0) / 1e6
    fp_mb = (mem.get("peak_footprint_bytes") or 0) / 1e6
    print(f"  done in {wall:.1f}s  footprint={fp_mb:.0f} MB  rss={rss_mb:.0f} MB", flush=True)


def run_suite(suite: str, names: list[str], rounds: int) -> None:
    catalog = config_catalog()
    for r in range(1, rounds + 1):
        # ABBA ordering: odd rounds forward, even rounds reversed
        order = names if (r % 2 == 1) else list(reversed(names))
        for name in order:
            run_one(suite, r, name, catalog[name])


def summarize_support_logs() -> dict:
    """Numeric/metadata-only summary of real Mac takes from SupportLogs (never reads text)."""
    files = sorted(glob.glob(str(SUPPORT_LOGS / "events-*.jsonl")))
    pre_ore_6_10 = []
    ore_6_10 = []
    ore_all_eng = []
    ore_all_freeze = []
    ore_all_total = []
    ore_all_paste = []
    for path in files:
        for line in open(path):
            try:
                ev = json.loads(line)
            except Exception:
                continue
            if ev.get("event") != "dictationCompleted":
                continue
            rec = ev.get("recognition") or {}
            build = int(ev.get("build", 0) or 0)
            audio_ms = rec.get("audioMilliseconds")
            eng_ms = rec.get("engineMilliseconds")
            freeze_ms = rec.get("freezeMilliseconds")
            paste_ms = rec.get("pasteMilliseconds")
            tot_ms = ev.get("milliseconds")
            seg = rec.get("streamedSegments", 0)
            if audio_ms is None or eng_ms is None:
                continue
            if build >= 94:
                ore_all_eng.append(eng_ms)
                if freeze_ms is not None:
                    ore_all_freeze.append(freeze_ms)
                if tot_ms is not None:
                    ore_all_total.append(tot_ms)
                if paste_ms is not None:
                    ore_all_paste.append(paste_ms)
                if seg == 0 and 6000 <= audio_ms <= 10000:
                    ore_6_10.append(eng_ms)
            else:
                if seg == 0 and 6000 <= audio_ms <= 10000:
                    pre_ore_6_10.append(eng_ms)
    return {
        "files": len(files),
        "pre_ore_6_10s": {"n": len(pre_ore_6_10), "p50": pct(pre_ore_6_10, 0.5), "p90": pct(pre_ore_6_10, 0.9)},
        "ore_6_10s": {"n": len(ore_6_10), "p50": pct(ore_6_10, 0.5), "p90": pct(ore_6_10, 0.9), "p95": pct(ore_6_10, 0.95)},
        "ore_all": {
            "n": len(ore_all_eng),
            "freeze_p50": pct(ore_all_freeze, 0.5),
            "engine_p50": pct(ore_all_eng, 0.5),
            "engine_p95": pct(ore_all_eng, 0.95),
            "total_p50": pct(ore_all_total, 0.5),
            "total_p95": pct(ore_all_total, 0.95),
            "paste_p50": pct(ore_all_paste, 0.5),
        },
    }


def score_config(suite: str, cfg_name: str, meta_rows: list[dict], rounds: list[int]) -> dict | None:
    meta_by_id = {r["id"]: r for r in meta_rows}
    all_walls = []
    all_keyups = []
    load_times = []
    footprints = []
    rsses = []
    texts_by_id: dict[str, str] = {}

    for r in rounds:
        p = RESULTS_DIR / suite / f"r{r}" / f"{cfg_name}.jsonl"
        tp = RESULTS_DIR / suite / f"r{r}" / f"{cfg_name}.time.json"
        if not p.exists():
            continue
        if tp.exists():
            tinfo = json.loads(tp.read_text())
            if tinfo.get("peak_footprint_bytes"):
                footprints.append(tinfo["peak_footprint_bytes"] / 1e6)
            if tinfo.get("max_rss_bytes"):
                rsses.append(tinfo["max_rss_bytes"] / 1e6)
        for ln in p.read_text().splitlines():
            if not ln.strip():
                continue
            obj = json.loads(ln)
            rid = obj["id"]
            if rid == "__load__":
                load_times.append(obj.get("load_seconds", 0.0))
                continue
            if rid == "__warmup__" or rid not in meta_by_id:
                continue
            all_walls.append(obj["wall_seconds"] * 1000.0)
            if "keyup_seconds" in obj:
                all_keyups.append(obj["keyup_seconds"] * 1000.0)
            if rid not in texts_by_id:
                texts_by_id[rid] = obj.get("text", "")

    if not all_walls:
        return None

    # WER EN, RU, Pooled + lost words
    parts_en, parts_ru, parts_all = [], [], []
    lost_words = 0
    total_audio_s = 0.0
    for row in meta_rows:
        hyp = texts_by_id.get(row["id"], "")
        e, w = clip_wer_parts(row["reference"], hyp)
        parts_all.append((e, w))
        if row["language"] == "en":
            parts_en.append((e, w))
        elif row["language"] == "ru":
            parts_ru.append((e, w))
        lost_words += count_deleted_runs(row["reference"], hyp, min_run=3)
        total_audio_s += row["duration_seconds"]

    def wer_pct(ps):
        tw = sum(w for _, w in ps)
        return 100.0 * sum(e for e, _ in ps) / tw if tw else 0.0

    # RTF from total wall across rounds / total audio across rounds
    n_rounds_present = len(all_walls) / max(len(meta_rows), 1)
    rtf = (sum(all_walls) / 1000.0) / max(total_audio_s * n_rounds_present, 1e-6)

    return {
        "n_clips": len(meta_rows),
        "n_samples": len(all_walls),
        "p50_ms": round(pct(all_walls, 0.50), 1),
        "p95_ms": round(pct(all_walls, 0.95), 1),
        "p99_ms": round(pct(all_walls, 0.99), 1),
        "keyup_p50_ms": round(pct(all_keyups, 0.50), 1) if all_keyups else None,
        "rtf": round(rtf, 4),
        "x_realtime": round(1.0 / rtf, 1) if rtf > 0 else None,
        "wer_en": round(wer_pct(parts_en), 2),
        "wer_ru": round(wer_pct(parts_ru), 2),
        "wer_pooled": round(wer_pct(parts_all), 2),
        "lost_words": lost_words,
        "load_s": round(statistics.median(load_times), 2) if load_times else None,
        "footprint_mb": round(max(footprints), 0) if footprints else None,
        "rss_mb": round(max(rsses), 0) if rsses else None,
        "_parts_all": parts_all,
    }


def report() -> None:
    catalog = config_catalog()
    board: dict = {
        "generated_at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        "machine": f"{platform.machine()} / macOS {platform.mac_ver()[0]}",
        "support_logs": summarize_support_logs(),
        "suites": {},
    }

    for suite in ("fleurs200", "cadence5s"):
        meta_file = RESULTS_DIR / f"{suite}.meta.json"
        if not meta_file.exists():
            continue
        meta_rows = json.loads(meta_file.read_text())
        suite_dir = RESULTS_DIR / suite
        if not suite_dir.exists():
            continue
        rounds = sorted(int(p.name[1:]) for p in suite_dir.glob("r*") if p.is_dir() and p.name[1:].isdigit())
        scored = {}
        for name, cfg in catalog.items():
            s = score_config(suite, name, meta_rows, rounds)
            if s is not None:
                scored[name] = {**s, "label": cfg["label"], "group": cfg["group"], "weights": cfg["weights"],
                                "model_mb": cfg["model_mb"], "memory_note": cfg.get("memory_note")}

        # Paired bootstrap vs ORE Metal Base Parakeet v3 Q8_0
        base = scored.get("ore-metal-v3-q8")
        for name, s in scored.items():
            if base is not None and name != "ore-metal-v3-q8":
                d, lo, hi = paired_bootstrap_wer_delta(base["_parts_all"], s["_parts_all"])
                s["wer_delta_vs_ore_v3"] = {"delta_pp": round(d, 2), "ci95": [round(lo, 2), round(hi, 2)]}
        for s in scored.values():
            s.pop("_parts_all", None)
        board["suites"][suite] = scored

    (HERE / "board.json").write_text(json.dumps(board, indent=2, ensure_ascii=False) + "\n")

    # Render clean Markdown board
    md = [
        "# ORE Evaluation Board (2026-12)",
        "",
        f"Measured on `{board['machine']}` (Apple M4 Pro, 24 GB) with ABBA interleaved rounds (`r1` forward, `r2` reversed), `/usr/bin/time -l`, exact `scorecard.py` normalization + `jiwer 4.0.0`, paired bootstrap 95% CI (2,000 resamples).",
        "",
    ]

    sl = board["support_logs"]
    md += [
        "## 0. Mac Real-Take Ground Truth (`SupportLogs`, 2026-12-02..08)",
        "",
        "Real takes on Mik's Mac are the ground truth for Mac latency, not idle `asr-bench`.",
        "",
        "| Cohort | Takes | Engine p50 | Engine p90 | Freeze p50 | Key-up -> Text p50 | Key-up -> Paste p50 |",
        "|---|---:|---:|---:|---:|---:|---:|",
        f"| Pre-ORE (`transcribe.cpp` Metal, 6-10 s non-streamed) | {sl['pre_ore_6_10s']['n']} | {sl['pre_ore_6_10s']['p50']:.0f} ms | {sl['pre_ore_6_10s']['p90']:.0f} ms | — | — | — |",
        f"| ORE Metal before Step 2 fix (6-10 s non-streamed) | {sl['ore_6_10s']['n']} | {sl['ore_6_10s']['p50']:.0f} ms | {sl['ore_6_10s']['p90']:.0f} ms | — | — | — |",
        f"| ORE Metal before Step 2 fix (all takes) | {sl['ore_all']['n']} | {sl['ore_all']['engine_p50']:.0f} ms | {sl['ore_all']['engine_p95']:.0f} ms (p95) | {sl['ore_all']['freeze_p50']:.0f} ms | {sl['ore_all']['total_p50']:.0f} ms | {sl['ore_all']['paste_p50']:.0f} ms |",
        "",
    ]

    def emit_table(suite: str, group: str, title: str):
        rows = [v for v in board["suites"].get(suite, {}).values() if v["group"] == group]
        if not rows:
            return
        md.append(f"## {title}")
        md.append("")
        md.append("| Runtime | Weights | p50 / p95 / p99 (ms) | Speed (xRT) | EN WER | RU WER | Pooled WER (Δ vs ORE v3, 95% CI) | Lost words | Peak Footprint / RSS | Disk | Load |")
        md.append("|---|---|---:|---:|---:|---:|---|---:|---:|---:|---:|")
        for r in rows:
            delta_str = "baseline"
            if "wer_delta_vs_ore_v3" in r:
                d = r["wer_delta_vs_ore_v3"]
                delta_str = f"{d['delta_pp']:+.2f} pp [{d['ci95'][0]:+.2f}, {d['ci95'][1]:+.2f}]"
            fp = f"{r['footprint_mb']:.0f} / {r['rss_mb']:.0f} MB" if r["footprint_mb"] is not None else "—"
            if r.get("memory_note"):
                fp += "*"
            load = f"{r['load_s']:.2f} s" if r["load_s"] is not None else "—"
            md.append(
                f"| {r['label']} | {r['weights']} | {r['p50_ms']:.1f} / {r['p95_ms']:.1f} / {r['p99_ms']:.1f} | "
                f"{r['x_realtime']}x | {r['wer_en']:.2f}% | {r['wer_ru']:.2f}% | "
                f"**{r['wer_pooled']:.2f}%** ({delta_str}) | {r['lost_words']} | {fp} | {r['model_mb']:.0f} MB | {load} |"
            )
        md.append("")
        if any(r.get("memory_note") for r in rows):
            md.append("_* CoreML Neural Engine keeps model weights outside process memory; reported footprint excludes the ANE model._")
            md.append("")

    emit_table("fleurs200", "same_weights_v3", "1. Same-Weights Rival Board — Base Parakeet v3 (`fleurs200`, 200 clips, 34.3 min, ABBA)")
    emit_table("cadence5s", "same_weights_v3", "2. 5-Second Idle Cadence Board — Real-Take GPU/ANE Wakeup (`cadence5s`, 10 clips, 5 s idle between takes, ABBA)")
    emit_table("fleurs200", "product_ref", "3. Product Reference Row — Different Weights (`fleurs200`, clearly separated from same-weights engine comparison)")
    emit_table("cadence5s", "product_ref", "4. Product Reference Row — 5-Second Idle Cadence (`cadence5s`)")

    (HERE / "BOARD.md").write_text("\n".join(md) + "\n")
    print(f"Wrote {HERE / 'BOARD.md'} and {HERE / 'board.json'}")


def main() -> int:
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest="cmd", required=True)
    sub.add_parser("prepare")
    rp = sub.add_parser("run")
    rp.add_argument("--suite", choices=["fleurs200", "cadence5s", "all"], default="all")
    rp.add_argument("--configs", default=None)
    rp.add_argument("--rounds", type=int, default=2)
    sub.add_parser("report")
    args = ap.parse_args()

    if args.cmd == "prepare":
        prepare()
    elif args.cmd == "run":
        catalog = config_catalog()
        names = args.configs.split(",") if args.configs else list(catalog.keys())
        suites = ["fleurs200", "cadence5s"] if args.suite == "all" else [args.suite]
        for s in suites:
            run_suite(s, names, args.rounds)
    elif args.cmd == "report":
        report()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
