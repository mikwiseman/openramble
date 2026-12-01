#!/usr/bin/env python3
"""How wrong the kept labels are, measured on clips that people transcribed.

    $TRAIN_PY label/study/label_quality.py sample --lang en --manifest GATE.jsonl --out DIR [--clips 400] [--seed 1]
    $TRAIN_PY label/study/label_quality.py sample --lang he --parquet FILE --out DIR [--clips 300] [--seed 1]
    ... the real labeller on DIR/clips.jsonl, into DIR/labels:
        $TRAIN_PY   label/label_en.py --manifest DIR/clips.jsonl --out DIR/labels
        $WHISPER_PY label/label_he.py all --manifest DIR/clips.jsonl --out DIR/labels
    $TRAIN_PY label/study/label_quality.py report --lang en|he --dir DIR --set "what the clips are"

The published practice is one number: the word errors of the teacher's label, after our filter,
on a sample that has human labels. The sample must be speech as people talk, from a set we do
not train on, and it goes through the same scripts as the training audio.

  sample  English: clips of at least one second drawn with a fixed seed from a manifest whose text
          is a person's transcript (a gate manifest of data/build.py). Hebrew: clips drawn the same
          way from a parquet file with the audio inside and a `sentence` column (ivrit.ai's
          crowd-transcribe-v5), each uuid once, written to DIR/audio. Writes DIR/clips.jsonl.
  report  reads DIR/clips.jsonl and DIR/labels and writes results/label-quality-<lang>.json: the
          share of clips and hours the rule keeps, the word errors of the kept labels against the
          people's text, each model's word errors alone, and what the dropped clips hold. English
          is given under the old rule of the pair and under two of three, with how far Ultra is
          from the kept labels. Hebrew is given at the rule's 0.20 and at 0.10 and 0.30.

Words are compared as each language's label rule compares them: English with the scorecard's
norm, Hebrew with label_he.normalize. No human text is written to the result file.
"""
from __future__ import annotations

import argparse
import json
import random
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
LABEL = HERE.parent
sys.path.insert(0, str(LABEL))

import teachers  # noqa: E402
from label_en import norm, pick, word_errors  # noqa: E402
from label_he import cer, normalize  # noqa: E402


def shown(path) -> str:
    """A path from the home folder, so the result file can live in the repository."""
    path = str(path)
    return "~" + path[len(str(Path.home())):] if path.startswith(str(Path.home())) else path


def sample_en(manifest: Path, out: Path, count: int, seed: int, least: float) -> list[dict]:
    rows = [json.loads(line) for line in manifest.read_text().splitlines() if line.strip()]
    rows = [row for row in rows if row["duration"] >= least and row["text"].strip()]
    return sorted(random.Random(seed).sample(rows, min(count, len(rows))), key=lambda row: row["id"])


def sample_he(parquet: Path, out: Path, count: int, seed: int) -> list[dict]:
    import pyarrow.parquet as pq

    file = pq.ParquetFile(parquet)
    table = file.read(columns=["uuid", "sentence", "extra_data"]).to_pylist()
    first = {}
    for index, record in enumerate(table):
        if (record["sentence"] or "").strip():
            first.setdefault(record["uuid"], index)
    chosen = set(random.Random(seed).sample(sorted(first.values()), min(count, len(first))))
    (out / "audio").mkdir(parents=True, exist_ok=True)
    rows, index = [], 0
    for batch in file.iter_batches(columns=["audio"], batch_size=64):
        for audio in batch.column("audio").to_pylist():
            if index in chosen:
                suffix = Path(audio.get("path") or "x.mp3").suffix or ".mp3"
                path = out / "audio" / f"{parquet.stem}-{index:05d}{suffix}"
                path.write_bytes(audio["bytes"])
                rows.append({"id": f"{parquet.stem}-{index:05d}", "audio": str(path), "offset": 0.0,
                             "duration": round(float((table[index]["extra_data"] or {}).get("duration") or 0.0), 3),
                             "text": " ".join(table[index]["sentence"].split()), "language": "he",
                             "source": "ivrit-crowd-transcribe-v5-test", "license": "ivrit.ai-license", "use": "test"})
            index += 1
    return rows


def errors(pairs: list[tuple[list[str], list[str]]]) -> float | None:
    """Pooled word error rate of (reference words, written words) pairs."""
    words = sum(len(reference) for reference, _ in pairs)
    return sum(word_errors(reference, written) for reference, written in pairs) / words if words else None


def hours(clips: list[dict]) -> float:
    return sum(float(clip.get("duration") or 0.0) for clip in clips) / 3600


def report_en(clips: list[dict], labels: Path, max_wer: float = 0.05) -> dict:
    rows = teachers.read_rows(labels / "labels.jsonl", repair=False)
    third = teachers.read_rows(labels / "third.jsonl", repair=False)
    ultra = teachers.read_rows(labels / "ultra.jsonl", repair=False)
    clips = [clip for clip in clips if clip["id"] in rows and clip["id"] in third and clip["id"] in ultra]
    words = lambda text: norm(text or "").split()  # noqa: E731
    reference = {clip["id"]: words(clip["text"]) for clip in clips}
    texts = {clip["id"]: {"qwen": rows[clip["id"]]["qwen"], "check": rows[clip["id"]]["check"],
                          "third": third[clip["id"]].get("text", ""), "ultra": ultra[clip["id"]].get("text", "")} for clip in clips}

    def rule(with_third: bool) -> dict:
        kept = []
        for clip in clips:
            t = texts[clip["id"]]
            writer, agreed, _ = pick(t["qwen"], t["check"], t["third"] if with_third else None, max_wer)
            if writer:
                kept.append((clip, writer, t[writer]))
        ids = {clip["id"] for clip, _, _ in kept}
        dropped = [clip for clip in clips if clip["id"] not in ids]
        differ = [clip for clip, _, label in kept if words(label) != words(texts[clip["id"]]["ultra"])]
        label_words = sum(len(words(label)) for _, _, label in kept)
        return {"kept_clips": len(kept), "kept_share_of_clips": len(kept) / len(clips),
                "kept_share_of_hours": hours([clip for clip, _, _ in kept]) / hours(clips),
                "written_by": {name: sum(writer == name for _, writer, _ in kept) for name in ("qwen", "check")},
                "label_errors_on_kept": errors([(reference[clip["id"]], words(label)) for clip, _, label in kept]),
                "ultra_errors_on_kept": errors([(reference[clip["id"]], words(texts[clip["id"]]["ultra"])) for clip, _, _ in kept]),
                "share_of_kept_clips_where_ultra_differs_from_the_label": len(differ) / len(kept) if kept else None,
                "ultra_against_the_label_on_kept": (sum(word_errors(words(label), words(texts[clip["id"]]["ultra"]))
                                                        for clip, _, label in kept) / label_words) if label_words else None,
                "qwen_errors_on_dropped": errors([(reference[clip["id"]], words(texts[clip["id"]]["qwen"])) for clip in dropped]),
                "ultra_errors_on_dropped": errors([(reference[clip["id"]], words(texts[clip["id"]]["ultra"])) for clip in dropped])}

    return {"clips": len(clips), "hours": hours(clips), "reference_words": sum(len(r) for r in reference.values()),
            "max_wer": max_wer, "normalizer": "the scorecard's norm (scripts/scorecard): lower case, runs of letters and digits",
            "errors_alone_on_all_clips": {name: errors([(reference[i], words(t[name])) for i, t in texts.items()])
                                          for name in ("qwen", "check", "third", "ultra")},
            "before_the_pair_rule": rule(False), "after_two_of_three": rule(True)}


def report_he(clips: list[dict], labels: Path) -> dict:
    whisper = teachers.read_rows(labels / "whisper.jsonl", repair=False)
    parakeet = teachers.read_rows(labels / "parakeet.jsonl", repair=False)
    clips = [clip for clip in clips if clip["id"] in whisper and clip["id"] in parakeet]
    words = lambda text: normalize(text or "").split()  # noqa: E731
    reference = {clip["id"]: words(clip["text"]) for clip in clips}
    teacher = {clip["id"]: whisper[clip["id"]].get("text", "") for clip in clips}
    check = {clip["id"]: parakeet[clip["id"]].get("text", "") for clip in clips}
    rate = {i: (cer(teacher[i], check[i]) if normalize(teacher[i]) else None) for i in teacher}

    def rule(limit: float) -> dict:
        kept = [clip for clip in clips if rate[clip["id"]] is not None and rate[clip["id"]] <= limit]
        ids = {clip["id"] for clip in kept}
        dropped = [clip for clip in clips if clip["id"] not in ids]
        return {"kept_clips": len(kept), "kept_share_of_clips": len(kept) / len(clips),
                "kept_share_of_hours": hours(kept) / hours(clips),
                "label_errors_on_kept": errors([(reference[c["id"]], words(teacher[c["id"]])) for c in kept]),
                "label_character_errors_on_kept": (sum(cer(c["text"], teacher[c["id"]]) * len(normalize(c["text"])) for c in kept)
                                                   / max(1, sum(len(normalize(c["text"])) for c in kept))),
                "check_model_errors_on_kept": errors([(reference[c["id"]], words(check[c["id"]])) for c in kept]),
                "teacher_errors_on_dropped": errors([(reference[c["id"]], words(teacher[c["id"]])) for c in dropped]),
                "empty_labels": sum(rate[c["id"]] is None for c in clips)}

    return {"clips": len(clips), "hours": hours(clips), "reference_words": sum(len(r) for r in reference.values()),
            "normalizer": "label_he.normalize: no vowel marks, no quote inside a word, no punctuation",
            "errors_alone_on_all_clips": {"whisper_ivrit_turbo": errors([(reference[i], words(teacher[i])) for i in teacher]),
                                          "hebrew_parakeet": errors([(reference[i], words(check[i])) for i in check])},
            "rules": {f"cer_{limit:.2f}": rule(limit) for limit in (0.10, 0.20, 0.30)}, "rule_in_use": "cer_0.20"}


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("step", choices=["sample", "report"])
    parser.add_argument("--lang", required=True, choices=["en", "he"])
    parser.add_argument("--manifest", type=Path, help="sample, English: a manifest with a person's transcript as the text")
    parser.add_argument("--parquet", type=Path, help="sample, Hebrew: a parquet file with audio, uuid and sentence")
    parser.add_argument("--out", type=Path, help="sample: the folder for clips.jsonl")
    parser.add_argument("--dir", type=Path, help="report: the folder with clips.jsonl and labels/")
    parser.add_argument("--set", default="", help="report: what the clips are, in one sentence")
    parser.add_argument("--clips", type=int, default=0)
    parser.add_argument("--seed", type=int, default=1)
    parser.add_argument("--min-seconds", type=float, default=1.0)
    args = parser.parse_args()
    if args.step == "sample":
        args.out.mkdir(parents=True, exist_ok=True)
        rows = (sample_en(args.manifest, args.out, args.clips or 400, args.seed, args.min_seconds) if args.lang == "en"
                else sample_he(args.parquet, args.out, args.clips or 300, args.seed))
        (args.out / "clips.jsonl").write_text("".join(json.dumps(row, ensure_ascii=False) + "\n" for row in rows))
        print(f"{len(rows)} clips, {hours(rows) * 60:.1f} minutes -> {args.out / 'clips.jsonl'}")
        return 0
    clips = [json.loads(line) for line in (args.dir / "clips.jsonl").read_text().splitlines() if line.strip()]
    result = report_en(clips, args.dir / "labels") if args.lang == "en" else report_he(clips, args.dir / "labels")
    result = {"what": args.set, "sample": f"{len(clips)} clips drawn with seed {args.seed}", "labels": shown(args.dir / "labels"), **result}
    path = LABEL / "results" / f"label-quality-{args.lang}.json"
    path.write_text(json.dumps(result, ensure_ascii=False, indent=1) + "\n")
    print(json.dumps(result, ensure_ascii=False, indent=1))
    print(f"wrote {path}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
