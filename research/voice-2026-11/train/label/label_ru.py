#!/usr/bin/env python3
"""Label Russian clips with both variants of GigaAM-v3, through the fork's transcribe-cli.

    $TRAIN_PY label/label_ru.py --manifest clips.jsonl --out DIR [--chunk 2000] [--backend auto]
                                [--batch-size 0] [--limit N] [--dry-run]
    $TRAIN_PY label/merge_ru.py --dir DIR          # then: the label rule, and the training rows

The manifest is the project's (data/manifest.py: `audio`, and `offset` and `duration` for a
piece of a file), or any JSON list or JSON lines of clips with `path`; teachers.py says how
rows without an id are named and how audio transcribe-cli cannot read is cut to WAV. Clips
go through the plain variant and then the variant with punctuation, --chunk clips per
transcribe-cli process. After each chunk the rows are appended to DIR/labels.jsonl, one per
clip:

    {...the manifest's fields, "id", "path", "duration", "plain", "e2e", "plain_error"?, "e2e_error"?}

Clips already in labels.jsonl are skipped, so a stopped run starts again where it was.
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

VARIANTS = ("plain", "e2e")
MODELS = {"plain": "gigaam-v3-rnnt", "e2e": "gigaam-v3-e2e-rnnt"}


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
    parser.add_argument("--dry-run", action="store_true", help="check the inputs and say what would run; write nothing")
    args = parser.parse_args()

    models = {"plain": args.plain_model, "e2e": args.e2e_model}
    missing = [str(p) for p in [*models.values(), teachers.CLI] if not Path(p).exists()]
    clips = teachers.read_manifest(args.manifest, args.limit)
    labels = args.out / "labels.jsonl"
    done = teachers.read_rows(labels, repair=not args.dry_run)
    pending = [clip for clip in clips if clip["id"] not in done]
    absent = [clip["path"] for clip in pending if not Path(clip["path"]).exists()]
    plan = {"manifest": str(args.manifest), "clips": len(clips), "already_labelled": len(clips) - len(pending),
            "to_label": len(pending), "to_cut_to_wav": sum(not teachers.readable_as_is(c) for c in pending if Path(c["path"]).exists()),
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
    seconds = {variant: 0.0 for variant in VARIANTS}
    errors = {variant: 0 for variant in VARIANTS}
    audio = 0.0
    written = 0
    started = time.perf_counter()
    queue = pending
    while queue:
        chunk, queue = queue[: args.chunk], queue[args.chunk:]
        files = teachers.cli_paths(chunk, scratch)
        paths = list(dict.fromkeys(files[clip["id"]] for clip in chunk))
        replies = {}
        for variant in VARIANTS:
            t0 = time.perf_counter()
            replies[variant] = teachers.run_cli(models[variant], paths, args.out / f".{variant}.list",
                                                args.backend, args.batch_size)
            seconds[variant] += time.perf_counter() - t0
        rows, again = [], []
        for clip in chunk:
            plain, e2e = (replies[variant].get(files[clip["id"]]) for variant in VARIANTS)
            if plain is None or e2e is None:   # transcribe-cli stopped before this clip: run it again
                again.append(clip)
                continue
            duration = teachers.seconds_of(clip)
            row = {**clip, "duration": duration, "plain": plain.get("text", ""), "e2e": e2e.get("text", "")}
            for variant, reply in (("plain", plain), ("e2e", e2e)):
                if reply.get("error"):
                    row[f"{variant}_error"] = reply["error"]
                    errors[variant] += 1
            audio += duration or 0.0
            rows.append(row)
        teachers.append_rows(labels, rows)
        shutil.rmtree(scratch, ignore_errors=True)
        written += len(rows)
        queue = again + queue
        wall = time.perf_counter() - started
        print(f"{len(done) + written}/{len(clips)} clips labelled, {audio / 3600:.2f} h of audio this run, "
              f"{audio / wall:.0f}x real time", flush=True)

    wall = time.perf_counter() - started
    this_run = {**plan, "labelled_now": written, "audio_hours_now": audio / 3600, "errors_now": errors,
                "wall_seconds": wall, "seconds_per_variant": seconds,
                "audio_hours_per_hour": {variant: (audio / seconds[variant] if seconds[variant] else None)
                                         for variant in VARIANTS} | {"both": audio / wall if wall else None}}
    del this_run["missing"]
    path = args.out / "label-summary.json"
    earlier = json.loads(path.read_text()).get("runs", []) if path.exists() else []
    summary = {"rows_total": len(teachers.read_rows(labels)), "runs": earlier + [this_run]}
    path.write_text(json.dumps(summary, indent=1) + "\n")
    print(json.dumps(this_run, indent=1))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
