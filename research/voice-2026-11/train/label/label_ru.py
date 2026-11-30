#!/usr/bin/env python3
"""Label Russian clips with both variants of GigaAM-v3 (and, with --check whisper, Whisper
large-v3-turbo as the check model), through the fork's transcribe-cli.

    $TRAIN_PY label/label_ru.py --manifest clips.jsonl --out DIR [--chunk 2000] [--backend auto]
                                [--batch-size 0] [--check e2e|whisper] [--limit N] [--dry-run]
    $TRAIN_PY label/merge_ru.py --dir DIR [--check e2e|whisper]    # then: the label rule, the training rows

The manifest is the project's (data/manifest.py: `audio`, and `offset` and `duration` for a
piece of a file), or any JSON list or JSON lines of clips with `path`; teachers.py says how
rows without an id are named and how audio transcribe-cli cannot read is cut to WAV. Clips
go through the plain variant and the variant with punctuation (and, with --check whisper,
Whisper large-v3-turbo at F16, told the language is Russian), --chunk clips per
transcribe-cli process. After each chunk the rows are appended, one per clip, to DIR/labels.jsonl:

    {...the manifest's fields, "id", "path", "duration", "plain", "e2e", "plain_error"?, "e2e_error"?}

and, with --check whisper, to DIR/check.jsonl:

    {"id", "text", "error"?}

Clips already in a file are skipped for that file, so a stopped run starts again where it
was, and a folder labelled before the check model existed gets only the check model.
DIR/label-summary.json says what every run did and how fast, one entry per run. --batch-size is passed to
transcribe-cli (utterances per batched call; 0 runs them one by one, as the boards did).
"""
from __future__ import annotations

import argparse
import json
import shutil
import sys
import time
from pathlib import Path

import teachers

MODELS = {"plain": "gigaam-v3-rnnt", "e2e": "gigaam-v3-e2e-rnnt", "check": "whisper-large-v3-turbo"}


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--manifest", type=Path, required=True)
    parser.add_argument("--out", type=Path, required=True, help="folder for labels.jsonl and label-summary.json")
    parser.add_argument("--chunk", type=int, default=2000, help="clips per transcribe-cli process")
    parser.add_argument("--backend", default="auto", help="transcribe-cli --backend: auto, cpu, metal, cuda")
    parser.add_argument("--batch-size", type=int, default=0, help="transcribe-cli --batch-size")
    parser.add_argument("--limit", type=int, default=0, help="only the first N clips of the manifest")
    parser.add_argument("--plain-model", type=Path, default=teachers.gguf_path(MODELS["plain"]))
    parser.add_argument("--e2e-model", type=Path, default=teachers.gguf_path(MODELS["e2e"]))
    parser.add_argument("--check-model", type=Path, default=teachers.gguf_path(MODELS["check"]))
    parser.add_argument("--check", choices=["e2e", "whisper"], default="e2e",
                        help="whisper: also run Whisper turbo, for merge_ru.py --check whisper")
    parser.add_argument("--dry-run", action="store_true", help="check the inputs and say what would run; write nothing")
    args = parser.parse_args()

    models = {"plain": args.plain_model, "e2e": args.e2e_model}
    if args.check == "whisper":
        models["check"] = args.check_model
    missing = [str(p) for p in [*models.values(), teachers.CLI] if not Path(p).exists()]
    clips = teachers.read_manifest(args.manifest, args.limit)
    labels, checks = args.out / "labels.jsonl", args.out / "check.jsonl"
    done = teachers.read_rows(labels, repair=not args.dry_run)
    checked = teachers.read_rows(checks, repair=not args.dry_run) if "check" in models else {c["id"]: {} for c in clips}
    pending = [clip for clip in clips if clip["id"] not in done or clip["id"] not in checked]
    absent = [clip["path"] for clip in pending if not Path(clip["path"]).exists()]
    plan = {"manifest": str(args.manifest), "clips": len(clips), "already_labelled": len(clips) - len(pending),
            "to_label": len(pending), "check": args.check, "to_check_only": sum(clip["id"] in done for clip in pending),
            "to_cut_to_wav": sum(not teachers.readable_as_is(c) for c in pending if Path(c["path"]).exists()),
            "audio_files_missing": len(absent), "models": {k: str(v) for k, v in models.items()},
            "cli": str(teachers.CLI), "backend": args.backend, "batch_size": args.batch_size, "chunk": args.chunk,
            "missing": missing}
    if args.dry_run or missing or absent:
        print(json.dumps(plan, indent=1))
        if absent:
            print(f"first missing audio file: {absent[0]}", file=sys.stderr)
        return 0 if args.dry_run and not missing and not absent else 2

    args.out.mkdir(parents=True, exist_ok=True)
    scratch = args.out / ".wav"
    seconds = {name: 0.0 for name in models}
    errors = {name: 0 for name in models}
    heard = {name: 0.0 for name in models}       # audio seconds each model answered this run
    audio = 0.0
    written = 0
    started = time.perf_counter()
    queue = pending
    while queue:
        chunk, queue = queue[: args.chunk], queue[args.chunk:]
        files = teachers.cli_paths(chunk, scratch)
        need = {"plain": [c for c in chunk if c["id"] not in done], "check": [c for c in chunk if c["id"] not in checked]}
        need["e2e"] = need["plain"]
        replies = {}
        for name, model in models.items():
            paths = list(dict.fromkeys(files[clip["id"]] for clip in need[name]))
            if not paths:
                replies[name] = {}
                continue
            t0 = time.perf_counter()
            replies[name] = teachers.run_cli(model, paths, args.out / f".{name}.list", args.backend, args.batch_size,
                                             language="ru" if name == "check" else None)
            seconds[name] += time.perf_counter() - t0
            heard[name] += sum(teachers.seconds_of(c) or 0.0 for c in need[name] if files[c["id"]] in replies[name])
        rows, check_rows, again = [], [], []
        for clip in chunk:
            path = files[clip["id"]]
            plain, e2e, check = (replies.get(name, {}).get(path) for name in ("plain", "e2e", "check"))
            labelled = clip["id"] in done or (plain is not None and e2e is not None)
            if not labelled or (clip["id"] not in checked and check is None):
                again.append(clip)               # transcribe-cli stopped before this clip: run it again
            if clip["id"] not in done and plain is not None and e2e is not None:
                duration = teachers.seconds_of(clip)
                row = {**clip, "duration": duration, "plain": plain.get("text", ""), "e2e": e2e.get("text", "")}
                for variant, reply in (("plain", plain), ("e2e", e2e)):
                    if reply.get("error"):
                        row[f"{variant}_error"] = reply["error"]
                        errors[variant] += 1
                audio += duration or 0.0
                rows.append(row)
                done[clip["id"]] = row
            if clip["id"] not in checked and check is not None:
                check_row = {"id": clip["id"], "text": check.get("text", "")}
                if check.get("error"):
                    check_row["error"] = check["error"]
                    errors["check"] += 1
                check_rows.append(check_row)
                checked[clip["id"]] = check_row
        teachers.append_rows(labels, rows)
        teachers.append_rows(checks, check_rows)
        shutil.rmtree(scratch, ignore_errors=True)
        written += len(rows)
        queue = again + queue
        wall = time.perf_counter() - started
        print(f"{len(done)}/{len(clips)} clips labelled" + (f", {len(checked)} checked" if "check" in models else "")
              + f", {audio / 3600:.2f} h of audio this run, "
              f"{audio / wall:.0f}x real time", flush=True)

    wall = time.perf_counter() - started
    this_run = {**plan, "labelled_now": written, "audio_hours_now": audio / 3600, "errors_now": errors,
                "wall_seconds": wall, "seconds_per_model": seconds,
                "audio_hours_per_hour": {name: (heard[name] / seconds[name] if seconds[name] else None)
                                         for name in models} | {"all": audio / wall if wall else None}}
    del this_run["missing"]
    path = args.out / "label-summary.json"
    earlier = json.loads(path.read_text()).get("runs", []) if path.exists() else []
    summary = {"rows_total": len(teachers.read_rows(labels)), "runs": earlier + [this_run]}
    path.write_text(json.dumps(summary, indent=1) + "\n")
    print(json.dumps(this_run, indent=1))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
