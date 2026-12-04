#!/usr/bin/env python3
"""Recognize scorecard clips with a GGUF file, through the engine itself.

Two runners:

    asr-bench   the shipping path: `asr-bench serve` built from this repository
                (Packages/LocalASR), driven as the scorecard drives it, network denied.
                Takes the folder that holds exactly one GGUF file.
    cli         the fork's own transcribe-cli (built by CMake at the fork's HEAD),
                batch mode. Used to run the full-precision GGUF on CPU or Metal.

    $TRAIN_PY engine_run.py asr-bench --model-dir <folder> --out <file.jsonl> [--limit N] [--manifest clips.json]
    $TRAIN_PY engine_run.py cli --model <file.gguf> --backend cpu --out <file.jsonl>
"""
from __future__ import annotations

import argparse
import json
import os
import subprocess
import sys
import time
from pathlib import Path

ROOT = Path(os.environ.get("TRAIN_ROOT", Path.home() / ".openramble/voice/train"))
ASR_BENCH = ROOT / "asr-bench-build" / "release" / "asr-bench"
CLI = Path(os.environ.get("TCPP_BUILD", ROOT / "tcpp-build")) / "bin" / "transcribe-cli"
DENY_NETWORK = "(version 1) (allow default) (deny network*)"  # the scorecard's profile
THREADS = os.environ.get("TRAIN_THREADS", "6")


def clips(suite: str, limit: int, ids: Path | None, manifest: Path | None = None) -> list[dict]:
    if manifest:
        rows = json.loads(manifest.read_text())  # a list of {"id", "language", "path"}
    else:
        path = Path(os.environ.get("SCORECARD_INPUTS",
                                   Path.home() / ".openramble/voice/scorecard-root/scorecard-inputs.json"))
        rows = json.loads(path.read_text())[suite]
    if ids:
        wanted = set(ids.read_text().split())
        rows = [r for r in rows if r["id"] in wanted]
    return rows[:limit] if limit else rows


def run_asr_bench(model_dir: Path, rows: list[dict], out: Path) -> dict:
    ggufs = [p for p in model_dir.iterdir() if p.suffix == ".gguf"]
    if len(ggufs) != 1:
        sys.exit(f"{model_dir} must hold exactly one GGUF file, found {len(ggufs)}")
    env = {**os.environ, "WAI_ASR_MODEL_DIR": str(model_dir)}
    process = subprocess.Popen(["/usr/bin/sandbox-exec", "-p", DENY_NETWORK, str(ASR_BENCH), "serve"],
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

    ready = answer(lambda o: o.get("event") == "ready")
    engine_seconds = audio_seconds = 0.0
    with out.open("w") as sink:
        for index, clip in enumerate(rows):
            process.stdin.write(json.dumps({"id": str(index), "path": clip["path"], "mode": "dictation"}) + "\n")
            process.stdin.flush()
            reply = answer(lambda o: o.get("id") == str(index))
            if "error" in reply:
                print(f"{clip['id']}: {reply['error']}", file=sys.stderr)
            engine_seconds += reply.get("engineSeconds") or 0.0
            audio_seconds += reply.get("audioSeconds") or 0.0
            sink.write(json.dumps({"id": clip["id"], "language": clip["language"], "text": reply.get("text", ""),
                                   "error": reply.get("error"), "engine_seconds": reply.get("engineSeconds")},
                                  ensure_ascii=False) + "\n")
    process.stdin.close()
    process.wait(timeout=120)
    return {"runner": "asr-bench", "model": str(ggufs[0]), "runtime": ready.get("runtime"),
            "load_seconds": ready.get("loadSeconds"), "clips": len(rows), "audio_seconds": audio_seconds,
            "engine_seconds": engine_seconds, "peak_memory_bytes": reply.get("peakMemoryBytes") if rows else None}


def run_cli(model: Path, rows: list[dict], out: Path, backend: str) -> dict:
    listing = out.with_suffix(".list")
    listing.write_text("".join(clip["path"] + "\n" for clip in rows))
    started = time.perf_counter()
    done = subprocess.run([str(CLI), "-m", str(model), "--batch", str(listing), "--batch-jsonl", "--quiet",
                           "--backend", backend, "--threads", THREADS, "--timestamps", "none"],
                          capture_output=True, text=True)
    wall = time.perf_counter() - started
    if done.returncode != 0:
        sys.exit(f"transcribe-cli failed ({done.returncode}): {done.stderr[-2000:]}")
    replies = [json.loads(line) for line in done.stdout.splitlines() if line.startswith("{")]
    replies = [reply for reply in replies if "file" in reply]  # the first line is a batch header
    if [reply["file"] for reply in replies] != [clip["path"] for clip in rows]:
        sys.exit(f"transcribe-cli answered {len(replies)} of {len(rows)} files: {done.stderr[-2000:]}")
    with out.open("w") as sink:
        for clip, reply in zip(rows, replies):
            sink.write(json.dumps({"id": clip["id"], "language": clip["language"], "text": reply.get("text", ""),
                                   "raw": {k: v for k, v in reply.items() if k != "text"}}, ensure_ascii=False) + "\n")
    listing.unlink()
    return {"runner": "transcribe-cli", "backend": backend, "model": str(model), "clips": len(rows),
            "wall_seconds": wall}


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("runner", choices=["asr-bench", "cli"])
    parser.add_argument("--model-dir", type=Path)
    parser.add_argument("--model", type=Path)
    parser.add_argument("--backend", default="cpu")
    parser.add_argument("--suite", default="fleurs")
    parser.add_argument("--limit", type=int, default=0)
    parser.add_argument("--ids", type=Path, default=None, help="a file of clip ids to keep")
    parser.add_argument("--manifest", type=Path, default=None, help="clips from this JSON list instead of the scorecard's")
    parser.add_argument("--out", type=Path, required=True)
    args = parser.parse_args()
    rows = clips(args.suite, args.limit, args.ids, args.manifest)
    args.out.parent.mkdir(parents=True, exist_ok=True)
    if args.runner == "asr-bench":
        summary = run_asr_bench(args.model_dir, rows, args.out)
    else:
        summary = run_cli(args.model, rows, args.out, args.backend)
    summary["out"] = str(args.out)
    print(json.dumps(summary, indent=2))
    args.out.with_suffix(".summary.json").write_text(json.dumps(summary, indent=2) + "\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
