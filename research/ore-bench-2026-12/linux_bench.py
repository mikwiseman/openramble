#!/usr/bin/env python3
"""Linux x86-64 ABBA rival & pw1/pw2 quantization benchmark runner (runs on Kamatera Xeon VM)."""
from __future__ import annotations

import json
import math
import os
import platform
import re
import statistics
import subprocess
import sys
import time
import unicodedata
from pathlib import Path

import jiwer
import numpy as np

ROOT = Path("/root/bench")
RESULTS = ROOT / "results"
WORD_RE = re.compile(r"[^\W_]+")


def norm(text: str) -> str:
    return " ".join(WORD_RE.findall(unicodedata.normalize("NFC", text).lower().replace("ё", "е")))


def pct(values: list[float], p: float) -> float:
    x = sorted(values)
    at = (len(x) - 1) * p
    lo, hi = int(at), math.ceil(at)
    return x[lo] + (x[hi] - x[lo]) * (at - lo)


def parse_time_v(stderr: str) -> dict:
    out = {}
    m = re.search(r"Maximum resident set size \(kbytes\):\s*(\d+)", stderr)
    if m:
        out["max_rss_mb"] = round(int(m.group(1)) / 1024.0, 1)
    return out


def count_deleted_runs(ref: str, hyp: str, min_run: int = 3) -> int:
    r_words, h_words = norm(ref).split(), norm(hyp).split()
    if not r_words:
        return 0
    out = jiwer.process_words(" ".join(r_words), " ".join(h_words))
    lost = 0
    for chunk in out.alignments[0]:
        if chunk.type == "delete" and (chunk.ref_end_idx - chunk.ref_start_idx) >= min_run:
            lost += chunk.ref_end_idx - chunk.ref_start_idx
    return lost


def clip_parts(ref: str, hyp: str) -> tuple[int, int]:
    r, h = norm(ref), norm(hyp)
    if not r:
        return len(h.split()), 0
    o = jiwer.process_words(r, h)
    return o.substitutions + o.deletions + o.insertions, o.hits + o.substitutions + o.deletions


def boot_delta(base_p: list[tuple[int, int]], cand_p: list[tuple[int, int]]) -> tuple[float, float, float]:
    rng = np.random.default_rng(20261209)
    n = len(base_p)
    be, bw = np.array([x[0] for x in base_p], float), np.array([x[1] for x in base_p], float)
    ce, cw = np.array([x[0] for x in cand_p], float), np.array([x[1] for x in cand_p], float)
    idx = rng.integers(0, n, size=(2000, n))
    diffs = 100.0 * (ce[idx].sum(1) / np.maximum(cw[idx].sum(1), 1.0) - be[idx].sum(1) / np.maximum(bw[idx].sum(1), 1.0))
    d = 100.0 * (ce.sum() / bw.sum() - be.sum() / bw.sum())
    lo, hi = np.percentile(diffs, [2.5, 97.5])
    return float(d), float(lo), float(hi)


def parse_tcpp(stdout: str, manifest_rows: list[dict]) -> list[dict]:
    parsed, load_s = [], 0.0
    for ln in stdout.splitlines():
        s = ln.strip()
        if not s.startswith("{"):
            continue
        obj = json.loads(s)
        if obj.get("type") == "batch_header":
            load_s = obj.get("load_ms", 0.0) / 1000.0
        elif "text" in obj:
            parsed.append(obj)
    assert len(parsed) == len(manifest_rows), f"tcpp {len(parsed)} vs {len(manifest_rows)}"
    out = [{"id": "__load__", "load_seconds": load_s}]
    for row, rec in zip(manifest_rows, parsed):
        wall_s = (rec.get("mel_ms", 0.0) + rec.get("encode_ms", 0.0) + rec.get("decode_ms", 0.0)) / 1000.0
        out.append({"id": row["id"], "text": rec.get("text", "").strip(), "wall_seconds": wall_s})
    return out


def main() -> int:
    RESULTS.mkdir(parents=True, exist_ok=True)
    meta = json.loads((ROOT / "fleurs200.meta.json").read_text())
    # Rewrite paths inside /root/bench/wav16
    wav_dir = ROOT / "wav16"
    for r in meta:
        r["path"] = str(wav_dir / f"{r['id']}.wav")
    warmup = {"id": "__warmup__", "path": meta[0]["path"]}
    manifest = ROOT / "fleurs200.jsonl"
    list_file = ROOT / "fleurs200.list"
    rows_all = [warmup] + [{"id": r["id"], "path": r["path"]} for r in meta]
    manifest.write_text("\n".join(json.dumps(r) for r in rows_all) + "\n")
    list_file.write_text("\n".join(r["path"] for r in rows_all) + "\n")

    ore = str(ROOT / "ore-build/ore_bench_runner")
    tcpp = str(ROOT / "tcpp/build/bin/transcribe-cli")
    py = str(ROOT / "venv/bin/python")
    v3_q8 = str(ROOT / "models/v3/parakeet-tdt-0.6b-v3-Q8_0.gguf")
    v3_pwq8 = str(ROOT / "models/v3/parakeet-tdt-0.6b-v3-Q8_0-pw-q8.gguf")
    v3_pwq4k = str(ROOT / "models/v3/parakeet-tdt-0.6b-v3-Q8_0-pw-q4k.gguf")
    sherpa_dir = str(ROOT / "models/sherpa-v3-int8")

    configs = [
        ("ore-cpu-base", "ORE x86_64 CPU 4t (Q8_0, pw=F16)", "jsonl",
         [ore, "--model", v3_q8, "--threads", "4", str(manifest)], v3_q8),
        ("ore-cpu-pwq8", "ORE x86_64 CPU 4t (Q8_0, pw=Q8_0)", "jsonl",
         [ore, "--model", v3_pwq8, "--threads", "4", str(manifest)], v3_pwq8),
        ("ore-cpu-pwq4k", "ORE x86_64 CPU 4t (Q8_0, pw=Q4_K)", "jsonl",
         [ore, "--model", v3_pwq4k, "--threads", "4", str(manifest)], v3_pwq4k),
        ("tcpp-cpu-q8", "transcribe.cpp x86_64 CPU 4t (Q8_0)", "tcpp",
         [tcpp, "-m", v3_q8, "--batch", str(list_file), "--batch-jsonl", "--quiet", "--backend", "cpu", "--threads", "4", "--timestamps", "none"], v3_q8),
        ("sherpa-cpu-int8", "sherpa-onnx x86_64 CPU 4t (int8)", "jsonl",
         [py, "-I", str(ROOT / "sherpa_v3_runner.py"), "--model-dir", sherpa_dir, "--provider", "cpu", "--threads", "4", str(manifest)], sherpa_dir),
    ]

    # ABBA: round 1 forward, round 2 reversed
    for r in (1, 2):
        order = configs if r == 1 else list(reversed(configs))
        rdir = RESULTS / f"r{r}"
        rdir.mkdir(parents=True, exist_ok=True)
        for name, label, kind, cmd, _ in order:
            out_jsonl = rdir / f"{name}.jsonl"
            out_time = rdir / f"{name}.time.json"
            if out_jsonl.exists() and out_time.exists() and out_jsonl.stat().st_size > 1000:
                print(f"[linux r{r}] {name} (cached)", flush=True)
                continue
            print(f"[linux r{r}] {name} ...", flush=True)
            t0 = time.perf_counter()
            if kind == "jsonl":
                proc = subprocess.run(["/usr/bin/time", "-v", *cmd, str(out_jsonl)], capture_output=True, text=True, check=True)
                tinfo = parse_time_v(proc.stderr)
            else:
                proc = subprocess.run(["/usr/bin/time", "-v", *cmd], capture_output=True, text=True, check=True)
                tinfo = parse_time_v(proc.stderr)
                parsed = parse_tcpp(proc.stdout, rows_all)
                out_jsonl.write_text("\n".join(json.dumps(x, ensure_ascii=False) for x in parsed) + "\n")
            tinfo["outer_wall_s"] = round(time.perf_counter() - t0, 2)
            out_time.write_text(json.dumps(tinfo, indent=2) + "\n")
            print(f"  done in {tinfo['outer_wall_s']}s  rss={tinfo.get('max_rss_mb')} MB", flush=True)

    # Score all configs
    audio_total = sum(m["duration_seconds"] for m in meta)
    summary = {"machine": platform.platform(), "cpu": subprocess.check_output("lscpu | grep 'Model name'", shell=True, text=True).strip(), "configs": {}}
    parts_by_cfg = {}
    for name, label, _, _, mpath in configs:
        walls, loads, rsses = [], [], []
        texts = {}
        for r in (1, 2):
            tinfo = json.loads((RESULTS / f"r{r}/{name}.time.json").read_text())
            if tinfo.get("max_rss_mb"):
                rsses.append(tinfo["max_rss_mb"])
            for ln in (RESULTS / f"r{r}/{name}.jsonl").read_text().splitlines():
                if not ln.strip():
                    continue
                obj = json.loads(ln)
                if obj["id"] == "__load__":
                    loads.append(obj.get("load_seconds", 0.0))
                elif obj["id"] != "__warmup__":
                    walls.append(obj["wall_seconds"] * 1000.0)
                    texts.setdefault(obj["id"], obj.get("text", ""))
        p_en, p_ru, p_all = [], [], []
        lost = 0
        for m in meta:
            e, w = clip_parts(m["reference"], texts[m["id"]])
            p_all.append((e, w))
            (p_en if m["language"] == "en" else p_ru).append((e, w))
            lost += count_deleted_runs(m["reference"], texts[m["id"]])
        parts_by_cfg[name] = p_all
        p = Path(mpath)
        disk_mb = p.stat().st_size / 1e6 if p.is_file() else sum(x.stat().st_size for x in p.rglob("*") if x.is_file()) / 1e6
        rtf = (sum(walls) / 1000.0) / (audio_total * 2.0)
        summary["configs"][name] = {
            "label": label,
            "p50_ms": round(pct(walls, 0.50), 1),
            "p95_ms": round(pct(walls, 0.95), 1),
            "p99_ms": round(pct(walls, 0.99), 1),
            "x_realtime": round(1.0 / rtf, 1),
            "wer_en": round(100.0 * sum(e for e, _ in p_en) / sum(w for _, w in p_en), 2),
            "wer_ru": round(100.0 * sum(e for e, _ in p_ru) / sum(w for _, w in p_ru), 2),
            "wer_pooled": round(100.0 * sum(e for e, _ in p_all) / sum(w for _, w in p_all), 2),
            "lost_words": lost,
            "max_rss_mb": round(max(rsses), 0) if rsses else None,
            "disk_mb": round(disk_mb, 0),
            "load_s": round(statistics.median(loads), 2) if loads else None,
        }

    base_p = parts_by_cfg["ore-cpu-base"]
    for name, s in summary["configs"].items():
        if name != "ore-cpu-base":
            d, lo, hi = boot_delta(base_p, parts_by_cfg[name])
            s["wer_delta_pp"] = [round(d, 2), round(lo, 2), round(hi, 2)]

    (RESULTS / "linux_board.json").write_text(json.dumps(summary, indent=2) + "\n")
    print("\n=== LINUX x86-64 ABBA BOARD (fleurs200, 200 clips, 34.3 min) ===")
    for name, s in summary["configs"].items():
        dstr = "baseline" if "wer_delta_pp" not in s else f"{s['wer_delta_pp'][0]:+.2f} [{s['wer_delta_pp'][1]:+.2f}, {s['wer_delta_pp'][2]:+.2f}]"
        print(f"  {s['label']:38s}  p50={s['p50_ms']:6.1f}  p95={s['p95_ms']:6.1f}  p99={s['p99_ms']:6.1f} ms  {s['x_realtime']:4.1f}x  WER={s['wer_pooled']:.2f}% ({dstr})  lost={s['lost_words']}  RSS={s['max_rss_mb']:.0f}MB  disk={s['disk_mb']:.0f}MB")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
