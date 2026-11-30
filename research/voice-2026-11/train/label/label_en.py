#!/usr/bin/env python3
"""Label English clips with Qwen3-ASR 1.7B, checked against TheStage's thewhisper-large-v3-turbo.

    $TRAIN_PY label/label_en.py --manifest clips.jsonl --out DIR [--backend cuda] [--batch-size 16]
                                [--chunk 2000] [--max-wer 0.05] [--limit N] [--dry-run] [--agree-only]

Both teachers run through the fork's transcribe-cli at F16 (teachers.py pins them), with
English forced, --batch-size clips per batched call, --chunk clips per process. After each
chunk the rows are appended to DIR/labels.jsonl, one per clip:

    {...the manifest's fields, "id", "path", "duration", "qwen", "check", "qwen_error"?, "check_error"?}

Clips already there are skipped, so a stopped run starts again where it was. Then the rule
runs over every row (it takes seconds) and writes, each time in full:

    DIR/train.jsonl     the kept clips as rows of the project's manifest (data/manifest.py), as
                        merge_ru.py writes them: the label is Qwen3-ASR's text as written, with
                        the clip's `wer` against the check model
    DIR/dropped.jsonl   the other clips, with the reason and both texts
    DIR/summary.json    one entry per run (clips, hours, speed of each teacher) and the rule's counts

The rule. Both texts get one normalizer, the scorecard's `norm` (scripts/scorecard: NFC,
lower case, runs of letters and digits), the one every word error rate in this project is
measured with. A clip is kept when the check model's words differ from Qwen3-ASR's by at most
--max-wer of Qwen3-ASR's words (word-level edit distance). On 847 English FLEURS clips with
noise (../../teachers/README.md) this rule kept 62% at 2.42% errors against the human
references; with a second voice in the background it dropped the clips where Qwen3-ASR wrote
the other speaker's words.

The manifest is the project's, or any JSON list or JSON lines of clips with `path`;
teachers.py says how rows without an id are named and how audio transcribe-cli cannot read
is cut to WAV. --qwen-model and --check-model take other files of the same models (the Mac's
Q8_0 ones, for a test).
"""
from __future__ import annotations

import argparse
import importlib.util
import json
import shutil
import sys
import time
from pathlib import Path

import teachers

REPO = Path(__file__).resolve().parents[4]
TEACHERS = {"qwen": "qwen3-asr-1.7b", "check": "thewhisper-large-v3-turbo"}


def scorecard_norm():
    spec = importlib.util.spec_from_file_location("openramble_scorecard", REPO / "scripts/scorecard/scorecard.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module.norm


norm = scorecard_norm()


def word_errors(reference: list[str], hypothesis: list[str]) -> int:
    """Word-level edit distance (substitutions, deletions and insertions)."""
    previous = list(range(len(hypothesis) + 1))
    for i, word in enumerate(reference, 1):
        current = [i]
        for j, other in enumerate(hypothesis, 1):
            current.append(min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + (word != other)))
        previous = current
    return previous[-1]


def decide(row: dict, max_wer: float) -> tuple[float | None, str | None]:
    """(the check model's word error rate against Qwen3-ASR, the reason to drop or None)."""
    if row.get("qwen_error") or row.get("check_error"):
        return None, "error"
    label = norm(row["qwen"]).split()
    if not label:
        return None, "empty"
    rate = word_errors(label, norm(row["check"]).split()) / len(label)
    return rate, None if rate <= max_wer + 1e-9 else "check differs"


def agree(out: Path, max_wer: float) -> dict:
    rows = list(teachers.read_rows(out / "labels.jsonl", repair=False).values())
    kept, dropped, reasons, rates = [], [], {}, []
    for row in rows:
        rate, reason = decide(row, max_wer)
        if rate is not None:
            rates.append(rate)
        if reason:
            reasons[reason] = reasons.get(reason, 0) + 1
            dropped.append({"id": row["id"], "path": row["path"], "reason": reason, "wer": rate,
                            "qwen": row["qwen"], "check": row["check"]})
            continue
        kept.append(teachers.training_row(row, row["qwen"].strip(), "en", "Qwen/Qwen3-ASR-1.7B",
                                          check="TheStageAI/thewhisper-large-v3-turbo", wer=round(rate, 4)))
    for name, items in (("train.jsonl", kept), ("dropped.jsonl", dropped)):
        (out / name).write_text("".join(json.dumps(item, ensure_ascii=False) + "\n" for item in items))
    rates.sort()
    return {"clips": len(rows), "kept": len(kept), "kept_share": len(kept) / len(rows) if rows else None,
            "max_wer": max_wer, "kept_hours": sum(item["duration"] or 0.0 for item in kept) / 3600,
            "all_hours": sum(row.get("duration") or 0.0 for row in rows) / 3600, "dropped": reasons,
            "wer_median": rates[len(rates) // 2] if rates else None}


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--manifest", type=Path, required=True)
    parser.add_argument("--out", type=Path, required=True, help="folder for labels.jsonl, train.jsonl and summary.json")
    parser.add_argument("--chunk", type=int, default=2000, help="clips per transcribe-cli process")
    parser.add_argument("--backend", default="auto", help="transcribe-cli --backend: auto, cpu, metal, cuda")
    parser.add_argument("--batch-size", type=int, default=16, help="transcribe-cli --batch-size")
    parser.add_argument("--max-wer", type=float, default=0.05)
    parser.add_argument("--limit", type=int, default=0, help="only the first N clips of the manifest")
    parser.add_argument("--qwen-model", type=Path, default=teachers.gguf_path(TEACHERS["qwen"]))
    parser.add_argument("--check-model", type=Path, default=teachers.gguf_path(TEACHERS["check"]))
    parser.add_argument("--dry-run", action="store_true", help="check the inputs and say what would run; write nothing")
    parser.add_argument("--agree-only", action="store_true", help="only apply the rule to labels.jsonl again")
    args = parser.parse_args()

    models = {"qwen": args.qwen_model, "check": args.check_model}
    labels = args.out / "labels.jsonl"
    summary_path = args.out / "summary.json"
    if args.agree_only:
        summary = json.loads(summary_path.read_text()) if summary_path.exists() else {"runs": []}
        summary["rule"] = agree(args.out, args.max_wer)
        summary_path.write_text(json.dumps(summary, indent=1) + "\n")
        print(json.dumps(summary["rule"], indent=1))
        return 0

    missing = [str(p) for p in [*models.values(), teachers.CLI] if not Path(p).exists()]
    clips = teachers.read_manifest(args.manifest, args.limit)
    done = teachers.read_rows(labels, repair=not args.dry_run)
    pending = [clip for clip in clips if clip["id"] not in done]
    absent = [clip["path"] for clip in pending if not Path(clip["path"]).exists()]
    plan = {"manifest": str(args.manifest), "clips": len(clips), "already_labelled": len(clips) - len(pending),
            "to_label": len(pending), "audio_files_missing": len(absent),
            "models": {k: str(v) for k, v in models.items()}, "cli": str(teachers.CLI), "backend": args.backend,
            "batch_size": args.batch_size, "chunk": args.chunk, "missing": missing}
    if args.dry_run or missing or absent:
        print(json.dumps(plan, indent=1))
        if absent:
            print(f"first missing audio file: {absent[0]}", file=sys.stderr)
        return 0 if args.dry_run and not missing and not absent else 2

    args.out.mkdir(parents=True, exist_ok=True)
    scratch = args.out / ".wav"
    seconds = {name: 0.0 for name in models}
    errors = {name: 0 for name in models}
    audio, written = 0.0, 0
    started = time.perf_counter()
    queue = pending
    while queue:
        chunk, queue = queue[: args.chunk], queue[args.chunk:]
        files = teachers.cli_paths(chunk, scratch)
        paths = list(dict.fromkeys(files[clip["id"]] for clip in chunk))
        replies = {}
        for name, model in models.items():
            t0 = time.perf_counter()
            replies[name] = teachers.run_cli(model, paths, args.out / f".{name}.list", args.backend, args.batch_size,
                                             language="en")
            seconds[name] += time.perf_counter() - t0
        rows, again = [], []
        for clip in chunk:
            qwen, check = (replies[name].get(files[clip["id"]]) for name in models)
            if qwen is None or check is None:     # transcribe-cli stopped before this clip: run it again
                again.append(clip)
                continue
            duration = teachers.seconds_of(clip)
            row = {**clip, "duration": duration, "qwen": qwen.get("text", ""), "check": check.get("text", "")}
            for name, reply in (("qwen", qwen), ("check", check)):
                if reply.get("error"):
                    row[f"{name}_error"] = reply["error"]
                    errors[name] += 1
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
                "wall_seconds": wall, "seconds_per_teacher": seconds,
                "audio_hours_per_hour": {name: (audio / seconds[name] if seconds[name] else None) for name in models}
                | {"both": audio / wall if wall else None}}
    del this_run["missing"]
    summary = json.loads(summary_path.read_text()) if summary_path.exists() else {"runs": []}
    summary["runs"].append(this_run)
    summary["rule"] = agree(args.out, args.max_wer)
    summary["rows_total"] = summary["rule"]["clips"]
    summary_path.write_text(json.dumps(summary, indent=1) + "\n")
    print(json.dumps({"this_run": this_run, "rule": summary["rule"]}, indent=1))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
