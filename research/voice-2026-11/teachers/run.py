#!/usr/bin/env python3
"""Recognize the test sets with one GGUF model through the fork's transcribe-cli.

The same batch call as train/engine_run.py's `cli` runner, plus what a bake-off of
many models needs: a language hint per set (every set holds one language), the
backend of choice, peak memory from /usr/bin/time -l, and speed without model
loading. One model, one set at a time, six threads.

    python3 run.py --name whisper-large-v3 --model <file.gguf> --sets en,ru,he [--backend auto]
                   [--no-hint] [--extra "--no-itn"] [--limit 5] [--force]

--sets takes set names from common.SETS or a language (en, ru, he) for all its sets.
Transcripts: ~/.openramble/voice/teachers/out/<name>/<set>.jsonl
Runs:        ~/.openramble/voice/teachers/out/<name>/runs.json
"""
from __future__ import annotations

import argparse
import json
import re
import shlex
import subprocess
import time
from pathlib import Path

from common import CLI, OUT, SETS, SETS_OF, THREADS, clips, duration

APPLE_LOCALE = {"en": "en-US", "ru": "ru-RU", "he": "he-IL"}


def expand(spec: str) -> list[str]:
    names: list[str] = []
    for part in spec.split(","):
        names += SETS_OF.get(part, [part])
    unknown = [n for n in names if n not in SETS]
    if unknown:
        raise SystemExit(f"unknown sets: {unknown}")
    return names


def time_field(stderr: str, label: str) -> int | None:
    match = re.search(r"^\s*(\d+)\s+" + re.escape(label) + r"\s*$", stderr, re.M)
    return int(match.group(1)) if match else None


def run_set(model: Path, set_name: str, out_dir: Path, backend: str, hint: bool, extra: list[str],
            limit: int, timeout: int) -> dict:
    rows = clips(set_name)
    rows = rows[:limit] if limit else rows
    language = SETS[set_name][2]
    listing = out_dir / f"{set_name}.list"
    listing.write_text("".join(r["path"] + "\n" for r in rows))
    if backend == "apple":  # `model` is the apple-transcribe tool built from apple/main.swift
        command = ["/usr/bin/time", "-l", str(model), "run", APPLE_LOCALE[language], str(listing)]
    else:
        command = ["/usr/bin/time", "-l", str(CLI), "-m", str(model), "--batch", str(listing), "--batch-jsonl",
                   "--quiet", "--backend", backend, "--threads", THREADS, "--timestamps", "none"]
        command += (["-l", language] if hint else []) + extra
    started = time.perf_counter()
    try:
        # Byte-level tokenizers can emit a broken UTF-8 sequence in Hebrew; keep it visible as U+FFFD.
        done = subprocess.run(command, capture_output=True, encoding="utf-8", errors="replace", timeout=timeout)
    except subprocess.TimeoutExpired:
        return {"set": set_name, "error": f"timeout after {timeout} s"}
    wall = time.perf_counter() - started
    listing.unlink()
    lines = [json.loads(line) for line in done.stdout.splitlines() if line.startswith("{")]
    header = next((x for x in lines if x.get("type") == "batch_header"), {})
    replies = [x for x in lines if "file" in x]
    summary = {"set": set_name, "language": language, "hint": hint, "backend": backend, "extra": extra,
               "clips": len(rows), "answered": len(replies), "returncode": done.returncode,
               "wall_seconds": wall, "load_ms": header.get("load_ms"),
               "audio_seconds": sum(duration(r["path"]) for r in rows),
               "max_rss_bytes": time_field(done.stderr, "maximum resident set size"),
               "peak_footprint_bytes": time_field(done.stderr, "peak memory footprint")}
    if done.returncode != 0 or [x["file"] for x in replies] != [r["path"] for r in rows]:
        tail = "\n".join(line for line in done.stderr.splitlines()
                         if "ggml_metal" not in line and "sched buffer" not in line)[-1500:]
        summary["error"] = f"answered {len(replies)} of {len(rows)} files, rc {done.returncode}: {tail}"
        if not replies:
            return summary
    summary["nonempty"] = sum(bool(x.get("text")) for x in replies)
    by_path = {x["file"]: x for x in replies}
    with (out_dir / f"{set_name}.jsonl").open("w") as sink:
        for row in rows:
            reply = by_path.get(row["path"], {})
            timing = {k: reply[k] for k in reply if k.endswith("_ms")}
            sink.write(json.dumps({"id": row["id"], "language": language, "text": reply.get("text", ""),
                                   "missing": row["path"] not in by_path, **timing}, ensure_ascii=False) + "\n")
    summary["compute_seconds"] = wall - (summary["load_ms"] or 0) / 1000
    summary["seconds_per_audio_hour"] = summary["compute_seconds"] / summary["audio_seconds"] * 3600
    return summary


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--name", required=True)
    parser.add_argument("--model", type=Path, required=True)
    parser.add_argument("--sets", required=True)
    parser.add_argument("--backend", default="auto")
    parser.add_argument("--no-hint", action="store_true", help="do not pass the set's language")
    parser.add_argument("--extra", default="", help="more transcribe-cli options, as one string")
    parser.add_argument("--limit", type=int, default=0)
    parser.add_argument("--timeout", type=int, default=3 * 3600)
    parser.add_argument("--force", action="store_true", help="run sets that already have a result")
    args = parser.parse_args()
    out_dir = OUT / args.name
    out_dir.mkdir(parents=True, exist_ok=True)
    runs_file = out_dir / "runs.json"
    runs = json.loads(runs_file.read_text()) if runs_file.exists() else {}
    runs["_model"] = {"path": str(args.model), "bytes": args.model.stat().st_size}
    for set_name in expand(args.sets):
        if set_name in runs and "error" not in runs[set_name] and not args.force and not args.limit:
            print(f"{args.name} {set_name}: done before, skipped", flush=True)
            continue
        summary = run_set(args.model, set_name, out_dir, args.backend, not args.no_hint,
                          shlex.split(args.extra), args.limit, args.timeout)
        if not summary.get("nonempty") and not args.no_hint and args.backend != "apple":
            # Some families take no language hint at all ("run: unsupported language" for every
            # file, so every text is empty); run once more without it and say so.
            first_error = summary.get("error", "")
            summary = run_set(args.model, set_name, out_dir, args.backend, False,
                              shlex.split(args.extra), args.limit, args.timeout)
            summary["hint_refused"] = first_error[-500:]
        runs[set_name] = summary
        runs_file.write_text(json.dumps(runs, indent=1) + "\n")
        speed = summary.get("seconds_per_audio_hour")
        print(f"{args.name} {set_name}: {summary.get('answered')}/{summary.get('clips')} clips"
              + (f", {speed:.0f} s per audio hour" if speed else "")
              + (f", ERROR {summary['error'][:300]}" if "error" in summary else ""), flush=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
