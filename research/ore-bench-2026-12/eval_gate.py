#!/usr/bin/env python3
"""Paired 6-room + full 1,422 FLEURS + full 1,029-clip crowd-gate evaluator.

Uses feat/ore-sota's ore-cli (which includes 12c09850 short-phrase onset fix
and 670de512 Greek final sigma fix) so every WER gate and paired beam=1 vs
beam=4 decision is measured on current production code with paired bootstrap
95% confidence intervals.

Usage:
  python3 eval_gate.py --cli PATH --gguf PATH --out DIR [--beam 1] [--full-crowd-gate]
  python3 eval_gate.py --compare BASE_DIR CAND_DIR [--full-crowd-gate]
"""
from __future__ import annotations

import argparse
import json
import os
import subprocess
import sys
import tempfile
import time
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO / "research/voice-2026-11/train"))
sys.path.insert(0, str(REPO / "research/voice-2026-11/boards"))

import gate_report as gr  # noqa: E402
import margins  # noqa: E402
from score import scorecard  # noqa: E402

VOICE_DATA = Path.home() / ".openramble/voice"
CROWD_GATE_INPUTS = VOICE_DATA / "boards/crowd-gate/inputs.json"

CORE_SUITES = [
    ("scorecard", "fleurs_full", ""),
    ("noise", "voice5", "noise-"),
    ("crowd", "babble4_5", "crowd-"),
    ("crowd", "only_far1", "crowd-"),
    ("crowd", "only_babble4", "crowd-"),
    ("crowd", "after10", "crowd-"),
]

CROWD_GATE_SUITES = [
    ("crowd-gate", "babble4_5", "cg-"),
    ("crowd-gate", "far1_5", "cg-"),
    ("crowd-gate", "only_far1", "cg-"),
    ("crowd-gate", "only_babble4", "cg-"),
    ("crowd-gate", "after10", "cg-"),
]


def load_crowd_gate_clips(suite: str, lang: str | None) -> list[dict]:
    data = json.loads(CROWD_GATE_INPUTS.read_text())
    return [r for r in data[suite] if lang is None or r.get("language") == lang]


def run_suite(cli: Path, gguf: Path, rows: list[dict], out_jsonl: Path, beam: int, threads: int) -> dict:
    if out_jsonl.exists():
        existing = [json.loads(x) for x in out_jsonl.read_text().splitlines() if x.strip()]
        if {r["id"] for r in existing} == {r["id"] for r in rows}:
            return {"skipped": True, "clips": len(rows)}

    with tempfile.NamedTemporaryFile("w", suffix=".txt", delete=False) as tf:
        for r in rows:
            tf.write(r["path"] + "\n")
        list_path = Path(tf.name)

    env = {**os.environ, "ORE_WHOLE": "1", "ORE_BEAM": str(beam)}
    t0 = time.perf_counter()
    try:
        proc = subprocess.run(
            [str(cli), "dump", str(gguf), str(list_path), str(threads)],
            capture_output=True, text=True, env=env, check=True,
        )
    finally:
        list_path.unlink(missing_ok=True)
    wall = time.perf_counter() - t0
    lines = [l for l in proc.stdout.splitlines() if l.strip()]
    if len(lines) != len(rows):
        raise RuntimeError(f"Expected {len(rows)} lines from ore-cli, got {len(lines)}; stderr={proc.stderr[-300:]}")
    tmp = out_jsonl.with_suffix(".jsonl.part")
    with tmp.open("w") as f:
        for row, line in zip(rows, lines):
            parts = line.split("\t")
            text = parts[1] if len(parts) > 1 else ""
            if text in ("UNREADABLE", "FAILED"):
                text = ""
            f.write(json.dumps({"id": row["id"], "language": row.get("language"), "text": text}, ensure_ascii=False) + "\n")
    tmp.replace(out_jsonl)
    return {"skipped": False, "clips": len(rows), "wall_s": round(wall, 2), "stderr": proc.stderr.strip()}


def measures_list(full_crowd_gate: bool) -> list[dict]:
    ms = [
        {"key": "en_fleurs", "label": "EN Quiet (FLEURS 647)", "board": "scorecard", "suite": "fleurs_full", "prefix": "", "lang": "en", "metric": "wer", "scale": 100.0},
        {"key": "ru_fleurs", "label": "RU Quiet (FLEURS 775)", "board": "scorecard", "suite": "fleurs_full", "prefix": "", "lang": "ru", "metric": "wer", "scale": 100.0},
        {"key": "en_voice5", "label": "EN Over 1 voice (-5 dB)", "board": "noise", "suite": "voice5", "prefix": "noise-", "lang": "en", "metric": "wer", "scale": 100.0},
        {"key": "ru_voice5", "label": "RU Over 1 voice (-5 dB)", "board": "noise", "suite": "voice5", "prefix": "noise-", "lang": "ru", "metric": "wer", "scale": 100.0},
    ]
    if full_crowd_gate:
        ms += [
            {"key": "en_cg_far1", "label": "EN Over 1 voice 1029-gate (far1_5)", "board": "crowd-gate", "suite": "far1_5", "prefix": "cg-", "lang": "en", "metric": "wer", "scale": 100.0},
            {"key": "ru_cg_far1", "label": "RU Over 1 voice 1029-gate (far1_5)", "board": "crowd-gate", "suite": "far1_5", "prefix": "cg-", "lang": "ru", "metric": "wer", "scale": 100.0},
            {"key": "en_cg_babble", "label": "EN 4-voice crowd 1029-gate (babble4_5)", "board": "crowd-gate", "suite": "babble4_5", "prefix": "cg-", "lang": "en", "metric": "wer", "scale": 100.0},
            {"key": "ru_cg_babble", "label": "RU 4-voice crowd 1029-gate (babble4_5)", "board": "crowd-gate", "suite": "babble4_5", "prefix": "cg-", "lang": "ru", "metric": "wer", "scale": 100.0},
            {"key": "en_cg_only_far1", "label": "EN Think 1 voice 1029-gate (wpm)", "board": "crowd-gate", "suite": "only_far1", "prefix": "cg-", "lang": "en", "metric": "silent", "scale": 60.0},
            {"key": "ru_cg_only_far1", "label": "RU Think 1 voice 1029-gate (wpm)", "board": "crowd-gate", "suite": "only_far1", "prefix": "cg-", "lang": "ru", "metric": "silent", "scale": 60.0},
            {"key": "en_cg_only_babble", "label": "EN Think 4 voices 1029-gate (wpm)", "board": "crowd-gate", "suite": "only_babble4", "prefix": "cg-", "lang": "en", "metric": "silent", "scale": 60.0},
            {"key": "ru_cg_only_babble", "label": "RU Think 4 voices 1029-gate (wpm)", "board": "crowd-gate", "suite": "only_babble4", "prefix": "cg-", "lang": "ru", "metric": "silent", "scale": 60.0},
            {"key": "en_cg_after10", "label": "EN After10 1029-gate bad (%)", "board": "crowd-gate", "suite": "after10", "prefix": "cg-", "lang": "en", "metric": "bad", "scale": 100.0},
            {"key": "ru_cg_after10", "label": "RU After10 1029-gate bad (%)", "board": "crowd-gate", "suite": "after10", "prefix": "cg-", "lang": "ru", "metric": "bad", "scale": 100.0},
        ]
    else:
        ms += [
            {"key": "en_crowd", "label": "EN 4-voice crowd (-5 dB)", "board": "crowd", "suite": "babble4_5", "prefix": "crowd-", "lang": "en", "metric": "wer", "scale": 100.0},
            {"key": "ru_crowd", "label": "RU 4-voice crowd (-5 dB)", "board": "crowd", "suite": "babble4_5", "prefix": "crowd-", "lang": "ru", "metric": "wer", "scale": 100.0},
            {"key": "en_far1", "label": "EN Think 1 voice (wpm)", "board": "crowd", "suite": "only_far1", "prefix": "crowd-", "lang": "en", "metric": "silent", "scale": 60.0},
            {"key": "ru_far1", "label": "RU Think 1 voice (wpm)", "board": "crowd", "suite": "only_far1", "prefix": "crowd-", "lang": "ru", "metric": "silent", "scale": 60.0},
            {"key": "en_babble4", "label": "EN Think 4 voices (wpm)", "board": "crowd", "suite": "only_babble4", "prefix": "crowd-", "lang": "en", "metric": "silent", "scale": 60.0},
            {"key": "ru_babble4", "label": "RU Think 4 voices (wpm)", "board": "crowd", "suite": "only_babble4", "prefix": "crowd-", "lang": "ru", "metric": "silent", "scale": 60.0},
            {"key": "en_after10", "label": "EN After10 bad (%)", "board": "crowd", "suite": "after10", "prefix": "crowd-", "lang": "en", "metric": "bad", "scale": 100.0},
            {"key": "ru_after10", "label": "RU After10 bad (%)", "board": "crowd", "suite": "after10", "prefix": "crowd-", "lang": "ru", "metric": "bad", "scale": 100.0},
        ]
    return ms


def load_col(run_dir: Path, m: dict) -> dict[str, tuple]:
    p = run_dir / f"{m['prefix']}{m['suite']}.jsonl"
    if not p.exists():
        return {}
    lines = {r["id"]: r for r in map(json.loads, filter(str.strip, p.read_text().splitlines()))}
    clips = load_crowd_gate_clips(m["suite"], m["lang"]) if m["board"] == "crowd-gate" else gr.clips_of(m["board"], m["suite"], m["lang"])
    out = {}
    for clip in clips:
        if clip["id"] in lines:
            found = gr.per_clip(m["metric"], clip, lines[clip["id"]].get("text", ""))
            if found is not None:
                grp = clip.get("source") or clip.get("id") if m["board"] == "crowd-gate" else gr.group_of(m["board"], clip)
                out[clip["id"]] = (*found, grp)
    return out


def compare(base_dir: Path, cand_dir: Path, full_crowd_gate: bool) -> dict:
    gr.CARD = scorecard()
    res = {}
    print(f"\n{'Measure':40s} | {'Base':>7s} | {'Cand':>7s} | {'Delta [95% CI]':>22s} | {'Verdict'}")
    print("-" * 92)
    for m in measures_list(full_crowd_gate):
        b = load_col(base_dir, m)
        c = load_col(cand_dir, m)
        shared = sorted(b.keys() & c.keys())
        if not shared:
            continue
        ta, ba = [b[k][0] for k in shared], [b[k][1] for k in shared]
        tb, bb = [c[k][0] for k in shared], [c[k][1] for k in shared]
        g = [b[k][2] for k in shared]
        bv, _ = margins.ratio(ta, ba, scale=m["scale"], groups=g)
        cv, _ = margins.ratio(tb, bb, scale=m["scale"], groups=g)
        gap = margins.gap(ta, ba, tb, bb, m["scale"], groups=g)
        d, (lo, hi) = gap["gap"], gap["margin"]
        verdict = "BETTER" if hi < 0 else ("WORSE" if lo > 0 else "tie/noise")
        res[m["key"]] = {
            "label": m["label"], "n": len(shared),
            "base": round(bv, 2), "cand": round(cv, 2),
            "delta": round(d, 2), "ci95": [round(lo, 2), round(hi, 2)],
            "verdict": verdict,
        }
        print(f"{m['label']:40s} | {bv:7.2f} | {cv:7.2f} | {d:+6.2f} [{lo:+6.2f}, {hi:+6.2f}] | {verdict}")
    return res


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--cli", type=Path)
    ap.add_argument("--gguf", type=Path)
    ap.add_argument("--out", type=Path)
    ap.add_argument("--beam", type=int, default=1)
    ap.add_argument("--threads", type=int, default=4)
    ap.add_argument("--full-crowd-gate", action="store_true")
    ap.add_argument("--compare", nargs=2, type=Path, default=None)
    ap.add_argument("--save-json", type=Path, default=None)
    args = ap.parse_args()

    gr.CARD = scorecard()
    if args.compare:
        res = compare(args.compare[0], args.compare[1], args.full_crowd_gate)
        if args.save_json:
            args.save_json.write_text(json.dumps(res, indent=2) + "\n")
        return 0

    assert args.cli and args.gguf and args.out
    args.out.mkdir(parents=True, exist_ok=True)
    suites = (
        [("scorecard", "fleurs_full", ""), ("noise", "voice5", "noise-")] + CROWD_GATE_SUITES
        if args.full_crowd_gate
        else CORE_SUITES
    )
    meta = {"gguf": str(args.gguf), "beam": args.beam, "suites": {}}
    for board, suite, prefix in suites:
        rows = load_crowd_gate_clips(suite, None) if board == "crowd-gate" else gr.clips_of(board, suite, None)
        out_jsonl = args.out / f"{prefix}{suite}.jsonl"
        print(f"[{args.out.name}] {prefix}{suite} ({len(rows)} clips, beam={args.beam}) ...", flush=True)
        info = run_suite(args.cli, args.gguf, rows, out_jsonl, args.beam, args.threads)
        meta["suites"][f"{prefix}{suite}"] = info
        print(f"  -> {info}", flush=True)
    (args.out / "meta.json").write_text(json.dumps(meta, indent=2) + "\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
