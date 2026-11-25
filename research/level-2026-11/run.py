#!/usr/bin/env python3
"""Recognize a manifest of clips with `asr-bench serve`, the app's own path.

The asr-bench runner of research/voice-2026-11/train/engine_run.py, with the
binary and the mode chosen here: `dictation` is `transcribe(samples:)`, the
path a take reaches, and `file` is `transcribe(fileURL:)`, the import path the
scorecard's hour suite uses.

    python3 run.py --bench <build>/release/asr-bench --model-dir <folder> \
        --manifest clips.json [--key fleurs] [--mode dictation|file] --out out.jsonl
"""
from __future__ import annotations

import argparse
import json
import os
import subprocess
import sys
from pathlib import Path

DENY_NETWORK = "(version 1) (allow default) (deny network*)"  # the scorecard's profile


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--bench", type=Path, required=True)
    parser.add_argument("--model-dir", type=Path, required=True)
    parser.add_argument("--manifest", type=Path, required=True)
    parser.add_argument("--key", default=None)
    parser.add_argument("--ids", default=None, help="comma-separated ids to keep")
    parser.add_argument("--mode", default="dictation", choices=["dictation", "file"])
    parser.add_argument("--out", type=Path, required=True)
    args = parser.parse_args()
    data = json.loads(args.manifest.read_text())
    rows = data[args.key] if isinstance(data, dict) else data
    if args.ids:
        wanted = set(args.ids.split(","))
        rows = [row for row in rows if row["id"] in wanted]
    env = {**os.environ, "WAI_ASR_MODEL_DIR": str(args.model_dir)}
    process = subprocess.Popen(["/usr/bin/sandbox-exec", "-p", DENY_NETWORK, str(args.bench), "serve"],
                               stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                               env=env, text=True, bufsize=1)

    def answer(accept):
        for line in process.stdout:
            try:
                obj = json.loads(line)
            except ValueError:
                continue
            if accept(obj):
                return obj
        raise RuntimeError("asr-bench serve exited")

    answer(lambda o: o.get("event") == "ready")
    args.out.parent.mkdir(parents=True, exist_ok=True)
    errors = 0
    with args.out.open("w") as sink:
        for index, clip in enumerate(rows):
            process.stdin.write(json.dumps({"id": str(index), "path": clip["path"], "mode": args.mode}) + "\n")
            process.stdin.flush()
            reply = answer(lambda o: o.get("id") == str(index))
            if "error" in reply:
                errors += 1
                print(f"{clip['id']}: {reply['error']}", file=sys.stderr)
            sink.write(json.dumps({"id": clip["id"], "language": clip.get("language"), "text": reply.get("text", ""),
                                   "error": reply.get("error"), "engine_seconds": reply.get("engineSeconds")},
                                  ensure_ascii=False) + "\n")
    process.stdin.close()
    process.wait(timeout=120)
    print(f"{len(rows)} clips, {errors} errors -> {args.out}")
    return 1 if errors else 0


if __name__ == "__main__":
    raise SystemExit(main())
