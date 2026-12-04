#!/usr/bin/env python3
"""Label English clips with Qwen3-ASR 1.7B, kept when two of three models agree.

    $TRAIN_PY label/label_en.py --manifest clips.jsonl --out DIR [--backend cuda] [--batch-size 16]
                                [--chunk 2000] [--max-wer 0.05] [--limit N] [--dry-run] [--agree-only]

Four models run through the fork's transcribe-cli (teachers.py pins them; F16 on the card),
--batch-size clips per batched call, --chunk clips per process:

    qwen    Qwen3-ASR 1.7B, the teacher: the best words and punctuation of what we measured
    check   TheStage's thewhisper-large-v3-turbo, of Whisper's family
    third   Cohere Transcribe 03-2026, of a third family (Apache-2.0)
    ultra   Parakeet Ultra as the app ships it. It has no vote. It is only compared with the label.

The first two write DIR/labels.jsonl, one row per clip, appended after each chunk:

    {...the manifest's fields, "id", "path", "duration", "qwen", "check", "qwen_error"?, "check_error"?}

The other two write DIR/third.jsonl and DIR/ultra.jsonl, rows of {"id", "text", "error"?}. Each
of the three files is skipped for the clips it already holds, so a stopped run starts again where
it was, and a folder labelled under the old rule only needs the third model. Then the rule runs
over every row (it takes seconds) and writes, each time in full:

    DIR/train.jsonl     the kept clips as rows of the project's manifest (data/manifest.py), with
                        `teacher` (who wrote the label), `agreed` (who agrees with it), `wer` (the
                        closest agreeing model's word error rate against the label) and `ultra_wer`
    DIR/dropped.jsonl   the other clips, with the reason and the three texts
    DIR/summary.json    one entry per run (clips, hours, speed of each model) and the rule's counts

The rule (`pick`). Every text gets one normalizer, the scorecard's `norm` (scripts/scorecard: NFC,
lower case, runs of letters and digits), the one every word error rate in this project is
measured with. One model agrees with another when its words differ by at most --max-wer of the
other's words (word-level edit distance).

  1. Qwen3-ASR's text is the label when the check model or the third model agrees with it.
  2. Otherwise the check model's text is the label when the third model agrees with it. Qwen3-ASR
     then stands alone against two models of two other families.
  3. Otherwise the clip is dropped.

The label is always one model's whole text, as that model wrote it. Words are never voted on:
where Qwen3-ASR is not alone its text is the best of the three, and where it is alone it is by
far the worst (13.1% errors against 6.6% for the check model on those clips).

`ultra_wer` is Ultra's word error rate against the label, 0 when Ultra already writes the label's
words and 1 when it wrote nothing. Training can draw more often from the clips where it is high.

Why three. Under the old rule of the pair, Ultra differed from the kept labels in 2.5% of the
words on YouTube audio, and four fifths of the words where it differed sat in dropped clips. On
847 English clips with human references (FLEURS, and FLEURS under noise and with a second
voice; study/two_of_three.py, results/rule-en.json) the pair kept 62.5% of the clips with
2.42% label errors. With Cohere Transcribe as the third, 79.2% are kept with 2.92%. The 142
added clips have 4.94% label errors where Ultra makes 6.43%, so they still teach. Cohere
Transcribe gave cleaner labels than the six other candidates, which kept 79% to 84% with 3.1%
to 3.7%. Ultra itself as the third would add clips whose labels are no better than Ultra.

The manifest is the project's, or any JSON list or JSON lines of clips with `path`;
teachers.py says how rows without an id are named and how audio transcribe-cli cannot read
is cut to WAV. --qwen-model, --check-model, --third-model and --ultra-model take other files of
the same models (the Mac's Q8_0 ones, for a test).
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
TEACHERS = {"qwen": "qwen3-asr-1.7b", "check": "thewhisper-large-v3-turbo", "third": "cohere-transcribe",
            "ultra": "parakeet-ultra"}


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


WRITERS = {"qwen": "Qwen/Qwen3-ASR-1.7B", "check": "TheStageAI/thewhisper-large-v3-turbo"}


def rate_of(label: list[str], other: str | None) -> float | None:
    """The other text's word error rate against the label's words; None when either is missing."""
    if not label or other is None:
        return None
    return word_errors(label, norm(other).split()) / len(label)


def pick(qwen: str, check: str, third: str | None, max_wer: float) -> tuple[str | None, list[str], float | None]:
    """Two of three. (who writes the label, who agrees with it, the closest agreeing model's word error
    rate against the label), or (None, [], None) when no two of the three agree.

    Qwen3-ASR writes the label when the check model or the third model is within max_wer of its
    words. When neither is, and the third model is within max_wer of the check model's words, the
    check model writes the label: Qwen3-ASR then stands alone against two models of two other
    families. The label is always one model's whole text. Nothing is voted word by word, because
    Qwen3-ASR's words and punctuation are better than the others' wherever it is not alone.
    With third=None this is the old rule of the pair."""
    texts = {"qwen": qwen, "check": check, "third": third}
    for writer, others in (("qwen", ("check", "third")), ("check", ("third",))):
        label = norm(texts[writer] or "").split()
        rates = {name: rate_of(label, texts[name]) for name in others}
        agreed = [name for name in others if rates[name] is not None and rates[name] <= max_wer + 1e-9]
        if agreed:
            return writer, agreed, min(rates[name] for name in agreed)
    return None, [], None


def agree(out: Path, max_wer: float) -> dict:
    """Apply the rule to DIR/labels.jsonl with DIR/third.jsonl and DIR/ultra.jsonl, and write
    train.jsonl, dropped.jsonl and the counts."""
    rows = list(teachers.read_rows(out / "labels.jsonl", repair=False).values())
    third = teachers.read_rows(out / "third.jsonl", repair=False)
    ultra = teachers.read_rows(out / "ultra.jsonl", repair=False)
    kept, dropped, reasons, kept_by, pair_kept, differs = [], [], {}, {}, 0, 0
    for row in rows:
        other, ours = third.get(row["id"]), ultra.get(row["id"])
        usable = lambda name: None if row.get(f"{name}_error") else row[name]  # noqa: E731
        qwen, check = usable("qwen"), usable("check")
        if other is None or ours is None:
            writer, agreed, rate, reason = None, [], None, "not labelled yet"
        else:
            writer, agreed, rate = pick(qwen or "", check or "", None if other.get("error") else other.get("text", ""), max_wer)
            reason = None if writer else "no two agree"
        if reason:
            reasons[reason] = reasons.get(reason, 0) + 1
            dropped.append({"id": row["id"], "path": row["path"], "reason": reason, "qwen": row["qwen"], "check": row["check"],
                            "third": (other or {}).get("text")})
            continue
        text = (qwen if writer == "qwen" else check).strip()
        ultra_wer = rate_of(norm(text).split(), "" if ours.get("error") else ours.get("text", ""))
        pair_kept += pick(qwen or "", check or "", None, max_wer)[0] is not None
        differs += ultra_wer > 0
        key = f"{writer} with {' and '.join(agreed)}"
        kept_by[key] = kept_by.get(key, 0) + 1
        kept.append(teachers.training_row(row, text, "en", WRITERS[writer], agreed=agreed, wer=round(rate, 4),
                                          ultra_wer=round(ultra_wer, 4)))
    for name, items in (("train.jsonl", kept), ("dropped.jsonl", dropped)):
        (out / name).write_text("".join(json.dumps(item, ensure_ascii=False) + "\n" for item in items))
    hours = lambda items: sum(item.get("duration") or 0.0 for item in items) / 3600  # noqa: E731
    return {"clips": len(rows), "kept": len(kept), "kept_share": len(kept) / len(rows) if rows else None,
            "max_wer": max_wer, "kept_hours": hours(kept), "all_hours": hours(rows), "kept_by": kept_by,
            "kept_under_the_pair_rule": pair_kept, "kept_where_ultra_differs": differs,
            "share_of_kept_where_ultra_differs": differs / len(kept) if kept else None, "dropped": reasons}


def run_extra(name: str, model: Path, rows: list[dict], out: Path, args) -> dict:
    """One more model over every labelled clip that DIR/<name>.jsonl lacks, appended chunk by chunk:
    the third model, which votes, and Ultra, which is only compared with the label. English is
    forced for the third model; Ultra finds the language itself, as in the app."""
    sink = out / f"{name}.jsonl"
    done = teachers.read_rows(sink)
    queue = [row for row in rows if row["id"] not in done]
    scratch = out / ".wav"
    audio, started, total = 0.0, time.perf_counter(), len(queue)
    while queue:
        chunk, queue = queue[: args.chunk], queue[args.chunk:]
        files = teachers.cli_paths(chunk, scratch)
        replies = teachers.run_cli(model, list(dict.fromkeys(files[clip["id"]] for clip in chunk)), out / f".{name}.list",
                                   args.backend, args.batch_size, language=None if name == "ultra" else "en")
        written, again = [], []
        for clip in chunk:
            reply = replies.get(files[clip["id"]])
            if reply is None:                     # transcribe-cli stopped before this clip: run it again
                again.append(clip)
                continue
            written.append({"id": clip["id"], "text": reply.get("text", "")} | ({"error": reply["error"]} if reply.get("error") else {}))
            audio += teachers.seconds_of(clip) or 0.0
        teachers.append_rows(sink, written)
        shutil.rmtree(scratch, ignore_errors=True)
        queue = again + queue
        wall = time.perf_counter() - started
        print(f"{name}: {total - len(queue)}/{total} clips, {audio / wall:.0f}x real time", flush=True)
    wall = time.perf_counter() - started
    return {"model": str(model), "clips": total, "audio_hours": audio / 3600, "wall_seconds": wall,
            "audio_hours_per_hour": audio / wall if total and wall else None}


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
    parser.add_argument("--third-model", type=Path, default=teachers.gguf_path(TEACHERS["third"]))
    parser.add_argument("--ultra-model", type=Path, default=teachers.gguf_path(TEACHERS["ultra"]))
    parser.add_argument("--dry-run", action="store_true", help="check the inputs and say what would run; write nothing")
    parser.add_argument("--agree-only", action="store_true", help="only apply the rule to labels.jsonl again")
    args = parser.parse_args()

    models = {"qwen": args.qwen_model, "check": args.check_model}
    extra = {"third": args.third_model, "ultra": args.ultra_model}
    labels = args.out / "labels.jsonl"
    summary_path = args.out / "summary.json"
    if args.agree_only:
        summary = json.loads(summary_path.read_text()) if summary_path.exists() else {"runs": []}
        summary["rule"] = agree(args.out, args.max_wer)
        summary_path.write_text(json.dumps(summary, indent=1) + "\n")
        print(json.dumps(summary["rule"], indent=1))
        return 0

    missing = [str(p) for p in [*models.values(), *extra.values(), teachers.CLI] if not Path(p).exists()]
    clips = teachers.read_manifest(args.manifest, args.limit)
    done = teachers.read_rows(labels, repair=not args.dry_run)
    pending = [clip for clip in clips if clip["id"] not in done]
    absent = [clip["path"] for clip in pending if not Path(clip["path"]).exists()]
    wanted = {clip["id"] for clip in clips}
    plan = {"manifest": str(args.manifest), "clips": len(clips), "already_labelled": len(clips) - len(pending),
            "to_label": len(pending), "audio_files_missing": len(absent),
            "to_label_extra": {name: len(wanted - set(teachers.read_rows(args.out / f"{name}.jsonl", repair=False)))
                               for name in extra},
            "models": {k: str(v) for k, v in {**models, **extra}.items()}, "cli": str(teachers.CLI), "backend": args.backend,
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
    labelled = [row for row in teachers.read_rows(labels, repair=False).values() if row["id"] in wanted]
    extra_runs = {name: run_extra(name, model, labelled, args.out, args) for name, model in extra.items()}
    speeds = {name: (audio / seconds[name] if seconds[name] else None) for name in models}
    speeds |= {name: run["audio_hours_per_hour"] for name, run in extra_runs.items()}
    all_four = sum(1 / speed for speed in speeds.values() if speed)
    this_run = {**plan, "labelled_now": written, "audio_hours_now": audio / 3600, "errors_now": errors,
                "wall_seconds": wall, "seconds_per_teacher": seconds, "extra": extra_runs,
                "audio_hours_per_hour": speeds | {"both": audio / wall if wall else None,
                                                  "all": 1 / all_four if all_four and all(speeds.values()) else None}}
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
