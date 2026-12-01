#!/usr/bin/env python3
"""Run one model file through the app's own path on suites of clips. The gates' runner.

    python3 boards/gate_run.py --model-dir DIR --out FOLDER --inputs FILE --suites a,b,c
                               [--prefix svq-] [--mode dictation|file] [--private] [--bench BINARY] [--limit N]

DIR holds exactly one GGUF file. Each suite of FILE (the scorecard's format) goes through
`asr-bench serve` with the network denied, as the scorecard runs it: `dictation` is the call a
finished take reaches, and `file` is the import path, one process per file, which is how the
hour files run. It writes FOLDER/<prefix><suite>.jsonl, one line per clip with the text and the
seconds of audio and of computing, and adds the suite's speed and peak memory to FOLDER/run.json
next to the size and hash of the model file. A suite that is already whole is skipped, so a run
that was stopped goes on where it was.

--private is for Mik's private clips. Their text never reaches a file or the screen: only the
totals the scorecard keeps (decodes, takes in the wrong alphabet, empty takes, per group) are
written, to FOLDER/private.json, which stays on this Mac.

--limit N takes only the first N clips of each suite. It is for trying the scripts, never for a score.

The binary is asr-bench built from the release the app ships. The default is the copy of the
0.45.0 build in ~/.openramble/voice/gate/asr-bench-0.45.0, and GATE_ASR_BENCH or --bench names
another. It waits while ~/.openramble/release-window exists.
"""
from __future__ import annotations

import argparse
import collections
import hashlib
import importlib.util
import json
import os
import re
import subprocess
import tempfile
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[2]
GATE = Path.home() / ".openramble/voice/gate"
BENCH = Path(os.environ.get("GATE_ASR_BENCH", GATE / "asr-bench-0.45.0" / "asr-bench"))
DENY_NETWORK = "(version 1) (allow default) (deny network*)"  # the scorecard's profile
WINDOW = Path.home() / ".openramble/release-window"


def quiet() -> None:
    while WINDOW.exists():
        print(f"{time.strftime('%H:%M:%S')} release window open, waiting", flush=True)
        time.sleep(60)


def digest(path: Path) -> str:
    done = hashlib.sha256()
    with path.open("rb") as handle:
        for block in iter(lambda: handle.read(1 << 20), b""):
            done.update(block)
    return done.hexdigest()


class Serve:
    """One `asr-bench serve`, network denied, measured by /usr/bin/time."""

    def __init__(self, bench: Path, model_dir: Path):
        self.errors = tempfile.NamedTemporaryFile("w+", suffix=".stderr")
        self.process = subprocess.Popen(
            ["/usr/bin/time", "-l", "/usr/bin/sandbox-exec", "-p", DENY_NETWORK, str(bench), "serve"],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=self.errors,
            env={**os.environ, "WAI_ASR_MODEL_DIR": str(model_dir)}, text=True, bufsize=1)
        self.count = 0
        self.ready = self.answer(lambda reply: reply.get("event") == "ready")

    def answer(self, accept) -> dict:
        for line in self.process.stdout:
            try:
                reply = json.loads(line)
            except ValueError:
                continue
            if accept(reply):
                return reply
        self.errors.seek(0)
        raise RuntimeError("asr-bench serve exited: " + self.errors.read()[-600:])

    def request(self, path: str, mode: str) -> dict:
        self.count += 1
        self.process.stdin.write(json.dumps({"id": str(self.count), "path": path, "mode": mode}) + "\n")
        self.process.stdin.flush()
        return self.answer(lambda reply: reply.get("id") == str(self.count))

    def close(self) -> int | None:
        self.process.stdin.close()
        self.process.wait(timeout=300)
        self.errors.seek(0)
        found = re.search(r"(\d+)\s+maximum resident set size", self.errors.read())
        return int(found.group(1)) if found else None


def measured(serve: Serve, replies: list[dict], rows: list[dict], max_rss: int | None) -> dict:
    audio = sum(r.get("audioSeconds") or 0.0 for r in replies)
    engine = sum(r.get("engineSeconds") or 0.0 for r in replies)
    return {"clips": len(rows), "answered": sum("error" not in r for r in replies), "audio_seconds": round(audio, 2),
            "engine_seconds": round(engine, 2), "wall_seconds": round(sum(r.get("wallSeconds") or 0.0 for r in replies), 2),
            "seconds_per_audio_hour": round(engine / audio * 3600, 1) if audio else None,
            "peak_memory_bytes": max((r.get("peakMemoryBytes") or 0 for r in replies), default=0),
            "peak_footprint_bytes": max((r.get("peakFootprintBytes") or 0 for r in replies), default=0),
            "max_rss_bytes": max_rss, "load_seconds": serve.ready.get("loadSeconds"),
            "warmup_seconds": serve.ready.get("warmupSeconds"), "runtime": serve.ready.get("runtime")}


def line(row: dict, reply: dict) -> str:
    return json.dumps({"id": row["id"], "language": row.get("language"), "text": reply.get("text", ""),
                       "error": reply.get("error"), "audio_seconds": reply.get("audioSeconds"),
                       "engine_seconds": reply.get("engineSeconds"), "wall_seconds": reply.get("wallSeconds")},
                      ensure_ascii=False) + "\n"


def run_suite(bench: Path, model_dir: Path, rows: list[dict], out: Path, mode: str) -> dict:
    scratch = out.with_suffix(".jsonl.part")
    replies, rss = [], None
    with scratch.open("w") as sink:
        if mode == "file":  # one process per file, launch to exit, as the scorecard's hour suite
            for row in rows:
                quiet()
                serve = Serve(bench, model_dir)
                replies.append(serve.request(row["path"], "file"))
                rss = max(rss or 0, serve.close() or 0)
                sink.write(line(row, replies[-1]))
                sink.flush()
        else:
            serve = Serve(bench, model_dir)
            for row in rows:
                quiet()
                replies.append(serve.request(row["path"], "dictation"))
                sink.write(line(row, replies[-1]))
            rss = serve.close()
    scratch.replace(out)
    return measured(serve, replies, rows, rss)


def run_private(bench: Path, model_dir: Path, rows: list[dict]) -> tuple[dict, dict]:
    """The scorecard's count for its private suite, kept as totals. No text is stored or shown."""
    spec = importlib.util.spec_from_file_location("openramble_scorecard", REPO / "scripts/scorecard/scorecard.py")
    card = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(card)
    totals: dict = collections.defaultdict(lambda: {"decodes": 0, "wrong": 0, "empty": 0})
    serve = Serve(bench, model_dir)
    replies = []
    for row in rows:
        quiet()
        reply = serve.request(row["path"], "dictation")
        flip = card.wrong_script(*card.script_counts(reply.pop("text", "")), row.get("language", "en"))
        replies.append(reply)
        for key in (row.get("group", "all"), "total"):
            totals[key]["decodes"] += 1
            totals[key]["wrong"] += flip is True
            totals[key]["empty"] += flip is None
    return dict(totals), measured(serve, replies, rows, serve.close())


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--model-dir", type=Path, required=True)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--inputs", type=Path, required=True)
    parser.add_argument("--suites", required=True, help="suite names of the inputs file, with commas between")
    parser.add_argument("--prefix", default="", help="put before each suite's name in the output")
    parser.add_argument("--mode", choices=["dictation", "file"], default="dictation")
    parser.add_argument("--private", action="store_true")
    parser.add_argument("--bench", type=Path, default=BENCH)
    parser.add_argument("--limit", type=int, default=0, help="only the first clips of each suite, to try the scripts")
    args = parser.parse_args()
    model_dir = args.model_dir.expanduser().resolve()
    ggufs = [p for p in model_dir.iterdir() if p.suffix == ".gguf"]
    if len(ggufs) != 1:
        raise SystemExit(f"{model_dir} must hold exactly one GGUF file, found {len(ggufs)}")
    args.out.mkdir(parents=True, exist_ok=True)
    record = args.out / "run.json"
    runs = json.loads(record.read_text()) if record.exists() else {}
    size = ggufs[0].stat().st_size
    if runs.get("_model", {}).get("bytes") != size or runs["_model"].get("file") != ggufs[0].name:
        runs["_model"] = {"file": ggufs[0].name, "bytes": size, "sha256": digest(ggufs[0].resolve())}
    commit = args.bench.parent / "SOURCE_COMMIT"
    runs["_bench"] = {"sha256": digest(args.bench), "source_commit": commit.read_text().strip() if commit.exists() else None}
    inputs = json.loads(args.inputs.expanduser().read_text())
    for suite in args.suites.split(","):
        rows, name = inputs[suite][: args.limit or None], args.prefix + suite
        if args.private:
            if (args.out / "private.json").exists():
                continue
            totals, runs[name] = run_private(args.bench, model_dir, rows)
            (args.out / "private.json").write_text(json.dumps(totals, indent=1) + "\n")
        else:
            out = args.out / f"{name}.jsonl"
            if out.exists() and name in runs and {json.loads(x)["id"] for x in out.read_text().splitlines() if x.strip()} \
                    == {row["id"] for row in rows}:
                continue
            runs[name] = run_suite(args.bench, model_dir, rows, out, args.mode)
        runs[name]["mode"] = args.mode
        record.write_text(json.dumps(runs, indent=1) + "\n")
        done = runs[name]
        print(f"{time.strftime('%H:%M:%S')} {name}: {done['clips']} clips, {done['answered']} answered, "
              f"{done['seconds_per_audio_hour']} s per audio hour, peak {done['peak_memory_bytes'] / 1e9:.2f} GB", flush=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
