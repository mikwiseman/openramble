#!/usr/bin/env python3
"""Score step 9 with the scorecard's own normalization and WER code (jiwer 4.0.0).

    uv run --quiet --with jiwer==4.0.0 python step9_score.py [--engine <asr-bench jsonl>]

For every condition and both clip orders, per language:

    wer       word error rate of that language's part against its FLEURS reference
    kept      share of that language's reference words found in the clip's whole output
              (counted with multiplicity, no alignment and no split needed)
    hits      share of reference words the alignment marks correct, in the part of the
              output that belongs to that language
    script    letters of that part's output written in the right script

A clip "loses more than half of one language" when `kept` is under 0.5 for it.
"""
from __future__ import annotations

import argparse
import collections
import json
import os
from pathlib import Path

from score import clips, scorecard

ROOT = Path(os.environ.get("TRAIN_ROOT", Path.home() / ".openramble/voice/train"))
NAMES = {"a": "a  whole clip, one decode",
         "b": "b  one encoder pass, halves decoded apart",
         "c": "c  one encoder pass, predictor reset at the pause",
         "d": "d  each utterance alone (upper bound)",
         "e": "e  encoders apart, one decode across both",
         "g": "g  shared features, encoder passes apart",
         "engine": "shipped file through asr-bench (whole clip)"}
ORDER = ["a", "b", "c", "d", "e", "g", "engine"]


def kept(card, reference: str, output: str) -> tuple[int, int]:
    """How many reference words occur in the output, each output word used once."""
    available = collections.Counter(card.norm(output).split())
    words = card.norm(reference).split()
    found = 0
    for word in words:
        if available[word] > 0:
            available[word] -= 1
            found += 1
    return found, len(words)


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--rows", type=Path, default=ROOT / "out" / "step9" / "mixed.jsonl")
    parser.add_argument("--engine", type=Path, default=None, help="asr-bench output on the same clips (condition a, shipped file)")
    parser.add_argument("--out", type=Path, default=Path(__file__).resolve().parent / "results" / "step9_mixed.json")
    args = parser.parse_args()
    card = scorecard()
    reference = {key: clip["reference"] for key, clip in clips("fleurs").items()}
    rows = [json.loads(line) for line in args.rows.read_text().splitlines()]
    engine = {}
    if args.engine and args.engine.exists():
        engine = {r["id"]: r["text"] for r in map(json.loads, args.engine.read_text().splitlines())}
    extra = {}
    if args.rows.with_name("mixed-extra.jsonl").exists():
        extra = {r["id"]: r for r in map(json.loads, args.rows.with_name("mixed-extra.jsonl").read_text().splitlines())}

    table = collections.OrderedDict()
    clip_kept = {}
    for row in rows:
        conditions = dict(row["conditions"])
        conditions.update(extra.get(row["id"], {}).get("conditions", {}))
        if row["id"] in engine:
            conditions["engine"] = {"whole": engine[row["id"]]}
        per_clip = clip_kept.setdefault(row["id"], {})
        for name, parts in conditions.items():
            whole = parts.get("whole") or (parts["first"] + " " + parts["second"])
            lost = {}
            for slot in ("first", "second"):
                found, total = kept(card, reference[row[slot]], whole)
                lost[row[f"{slot}_language"]] = (found, total)
            per_clip[name] = {language: found / total for language, (found, total) in lost.items()}
            for order in (row["order"], "both"):
                key = (row["silence_seconds"], name, order)
                entry = table.setdefault(key, {"clips": 0, "pairs": {"ru": [], "en": []}, "kept": {"ru": [0, 0], "en": [0, 0]},
                                               "letters": {"ru": [0, 0], "en": [0, 0]}, "lost": {"ru": 0, "en": 0},
                                               "lost_any": 0, "empty": {"ru": 0, "en": 0}})
                entry["clips"] += 1
                for slot in ("first", "second"):
                    language = row[f"{slot}_language"]
                    if slot in parts:
                        entry["pairs"][language].append((reference[row[slot]], parts[slot]))
                        latin, cyrillic = card.script_counts(parts[slot])
                        entry["letters"][language][0] += latin if language == "en" else cyrillic
                        entry["letters"][language][1] += latin + cyrillic
                        entry["empty"][language] += not card.norm(parts[slot])
                    found, total = lost[language]
                    entry["kept"][language][0] += found
                    entry["kept"][language][1] += total
                    entry["lost"][language] += bool(total and found / total < 0.5)
                entry["lost_any"] += any(total and found / total < 0.5 for found, total in lost.values())

    result = []
    for (silence, name, order), entry in table.items():
        line = {"silence_seconds": silence, "condition": name, "order": order, "clips": entry["clips"],
                "clips_losing_over_half_of_a_language": entry["lost_any"]}
        for language in ("ru", "en"):
            counts = card.wer_counts(entry["pairs"][language]) if entry["pairs"][language] else None
            found, total = entry["kept"][language]
            right, letters = entry["letters"][language]
            line[language] = {
                "wer": counts["wer"] if counts else None,
                "hits": (counts["reference_words"] - counts["substitutions"] - counts["deletions"]) / counts["reference_words"] if counts else None,
                "deletion_rate": counts["deletion_rate"] if counts else None,
                "kept": found / total if total else None,
                "reference_words": total,
                "right_script": right / letters if letters else None,
                "clips_losing_over_half": entry["lost"][language],
                "parts_with_no_words": entry["empty"][language] if entry["pairs"][language] else None,
            }
        result.append(line)
    orders = ["ru_first", "en_first", "en+en", "ru+ru", "both"]
    result.sort(key=lambda r: (r["silence_seconds"] != 0.5, r["silence_seconds"], orders.index(r["order"]),
                               ORDER.index(r["condition"])))

    def cell(value, percent=True):
        return "   -  " if value is None else (f"{value * 100:5.1f}%" if percent else f"{value:6d}")

    for silence in sorted({r["silence_seconds"] for r in result}, key=lambda s: (s != 0.5, s)):
        print(f"\nsilence between the utterances: {silence} s")
        a, b = ("1st", "2nd") if args.rows.name == "control.jsonl" else ("RU", "EN")
        if a == "1st":
            print("control: both utterances are in one language; the columns are the first and the second utterance")
        print(f"{'condition':52s} {'order':9s} | {a + ' wer':>7s} {a + ' kept':>7s} {a + ' hits':>7s} | {b + ' wer':>7s} {b + ' kept':>7s} {b + ' hits':>7s} | lose >half ({a}, {b}, clips)")
        for line in result:
            if line["silence_seconds"] != silence:
                continue
            ru, en = line["ru"], line["en"]
            print(f"{NAMES.get(line['condition'], line['condition']):52s} {line['order']:9s} | {cell(ru['wer'])} {cell(ru['kept'])} {cell(ru['hits'])} "
                  f"| {cell(en['wer'])} {cell(en['kept'])} {cell(en['hits'])} | {ru['clips_losing_over_half']:2d} {en['clips_losing_over_half']:2d} "
                  f"{line['clips_losing_over_half_of_a_language']:2d} of {line['clips']}")
    # How much does the encoder's output for the first utterance change because another language follows?
    similarity = {}
    by_id = {row["id"]: row for row in rows}
    for key, item in extra.items():
        if key not in by_id:
            continue
        row = by_id[key]
        language = row["first_language"]
        outcome = "kept" if clip_kept[key]["a"][language] >= 0.5 else "lost"
        similarity.setdefault(f"{language} first, {language} {outcome} in a", []).append(item["first_utterance_similarity"]["mean"])
    if similarity:
        print("\ncosine similarity of the encoder's output for the first utterance: whole clip against the utterance alone")
        for name in sorted(similarity):
            values = similarity[name]
            print(f"  {name:34s} clips {len(values):2d}  mean {sum(values) / len(values):.3f}  lowest {min(values):.3f}  highest {max(values):.3f}")
    args.out.parent.mkdir(exist_ok=True)
    args.out.write_text(json.dumps({"rows": result, "first_utterance_similarity": similarity, "kept_per_clip": clip_kept},
                                   indent=1) + "\n")
    print(f"\nwrote {args.out}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
