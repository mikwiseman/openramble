#!/usr/bin/env python3
"""How often two or three teachers agree, and how good the labels they agree on are.

The plan keeps a clip only when two teachers agree. For every clip both teachers
recognized, the clip's word error rate of one teacher against the other is the
disagreement. For thresholds of 0, 5, 10 and 20 percent this prints the share of
clips kept, and the word errors against the human reference of the kept labels
(the first teacher's text) and of the dropped ones.

With three teachers it also scores a word vote: the other two transcripts are
aligned to the first one's words, and each word position takes the word at least
two of the three agree on, else the first teacher's word. A word both others insert
at the same place is inserted.

    uv run --quiet --with jiwer==4.0.0 python agree.py ru gigaam-v3-rnnt qwen3-asr-1.7b [third]

Normalization and WER are the scorecard's (`norm`, `wer_counts`), through train/score.py.
Writes results/agree-<language>-<names>.json.
"""
from __future__ import annotations

import importlib.util
import json
import sys
from collections import Counter

import jiwer

from common import HERE, OUT, RESULTS, SETS_OF, clips, read_jsonl

spec = importlib.util.spec_from_file_location("train_score", HERE.parent / "train" / "score.py")
train_score = importlib.util.module_from_spec(spec)
spec.loader.exec_module(train_score)
card = train_score.scorecard()

THRESHOLDS = (0.0, 0.05, 0.10, 0.20)


def texts(name: str, set_name: str) -> dict[str, str]:
    path = OUT / name / f"{set_name}.jsonl"
    return {r["id"]: r.get("text", "") for r in read_jsonl(path)} if path.exists() else {}


def clip_wer(a: str, b: str) -> float:
    """Word errors of b against a, both normalized; two empty texts agree."""
    a, b = card.norm(a), card.norm(b)
    if not a:
        return 0.0 if not b else 1.0
    return jiwer.wer(a, b) if b else 1.0


def vote(pivot: str, others: list[str]) -> str:
    """A word vote of three transcripts, aligned to the pivot's words."""
    words = card.norm(pivot).split()
    if not words:
        # The pivot heard nothing: keep the others' text only if they agree with each other.
        a, b = (card.norm(o) for o in others)
        return a if a and a == b else ""
    slots = [Counter({w: 1}) for w in words]  # one slot per pivot word
    gaps: list[Counter] = [Counter() for _ in range(len(words) + 1)]  # insertions before each slot
    for other in others:
        hyp = card.norm(other).split()
        if not hyp:
            for slot in slots:
                slot[""] += 1
            continue
        for chunk in jiwer.process_words(" ".join(words), " ".join(hyp)).alignments[0]:
            if chunk.type in ("equal", "substitute"):
                for k in range(chunk.ref_end_idx - chunk.ref_start_idx):
                    slots[chunk.ref_start_idx + k][hyp[chunk.hyp_start_idx + k]] += 1
            elif chunk.type == "delete":
                for k in range(chunk.ref_start_idx, chunk.ref_end_idx):
                    slots[k][""] += 1
            else:  # insert before ref_start_idx
                gaps[chunk.ref_start_idx][" ".join(hyp[chunk.hyp_start_idx:chunk.hyp_end_idx])] += 1
    out: list[str] = []
    for i in range(len(words) + 1):
        inserted, count = gaps[i].most_common(1)[0] if gaps[i] else ("", 0)
        if count >= 2:
            out.append(inserted)
        if i < len(words):
            word, count = slots[i].most_common(1)[0]
            out.append(word if count >= 2 else words[i])
    return " ".join(w for w in out if w)


def wer_of(pairs):
    counts = card.wer_counts(pairs)
    return None if counts is None else {"wer": counts["wer"], "reference_words": counts["reference_words"],
                                        "clips": counts["n"]}


STUDENT = "ultra-q4km-cpu"  # the model we train; its errors on the kept clips are what it can learn


def analyse(language: str, names: list[str], set_names: list[str]) -> dict:
    rows = []  # (reference, [text of each teacher])
    student = {}
    for set_name in set_names:
        outputs = [texts(n, set_name) for n in names]
        student_texts = texts(STUDENT, set_name)
        for clip in clips(set_name):
            if all(clip["id"] in o for o in outputs):
                rows.append((clip["reference"], [o[clip["id"]] for o in outputs]))
                if clip["id"] in student_texts:
                    student[len(rows) - 1] = student_texts[clip["id"]]
    if not rows:
        return {"clips": 0}
    result = {"clips": len(rows),
              "each": {n: wer_of([(r, t[i]) for r, t in rows]) for i, n in enumerate(names)}}
    disagreement = [clip_wer(t[0], t[1]) for _, t in rows]
    total_words = sum(len(card.norm(r).split()) for r, _ in rows)
    result["pair"] = {"a": names[0], "b": names[1], "thresholds": {}}
    for threshold in THRESHOLDS:
        kept = [row for row, d in zip(rows, disagreement) if d <= threshold + 1e-9]
        dropped = [row for row, d in zip(rows, disagreement) if d > threshold + 1e-9]
        kept_index = [i for i, d in enumerate(disagreement) if d <= threshold + 1e-9]
        result["pair"]["thresholds"][f"{threshold:.2f}"] = {
            "kept_share": len(kept) / len(rows),
            "kept_word_share": sum(len(card.norm(r).split()) for r, _ in kept) / total_words,
            "kept_a": wer_of([(r, t[0]) for r, t in kept]),
            "kept_b": wer_of([(r, t[1]) for r, t in kept]),
            "dropped_a": wer_of([(r, t[0]) for r, t in dropped]),
            # What the student (Ultra, shipped) gets wrong on the kept clips: the room left to learn.
            "kept_student": wer_of([(rows[i][0], student[i]) for i in kept_index if i in student]),
        }
    result["student_all"] = wer_of([(rows[i][0], student[i]) for i in range(len(rows)) if i in student])
    if len(names) == 3:
        voted = [(r, vote(t[0], t[1:])) for r, t in rows]
        result["vote"] = wer_of(voted)
        # Keep a clip when any two of the three agree within 5%, labelled by the better-ranked one of that pair.
        kept = []
        for r, t in rows:
            for i, j in ((0, 1), (0, 2), (1, 2)):
                if clip_wer(t[i], t[j]) <= 0.05 + 1e-9:
                    kept.append((r, t[i]))
                    break
        result["two_of_three_5pct"] = {"kept_share": len(kept) / len(rows), "kept": wer_of(kept)}
    return result


def main() -> int:
    language, names = sys.argv[1], sys.argv[2:]
    report = {"language": language, "teachers": names, "sets": {}}
    groups = {s: [s] for s in SETS_OF[language]}
    groups["all"] = SETS_OF[language]
    groups["clean"] = [s for s in SETS_OF[language] if not s.startswith(("pink", "voice"))]
    for group, set_names in groups.items():
        report["sets"][group] = analyse(language, names, set_names)
        entry = report["sets"][group]
        if not entry["clips"]:
            continue
        five = entry["pair"]["thresholds"]["0.05"]
        line = (f"{group:15s} n={entry['clips']:5d} "
                + " ".join(f"{n}={entry['each'][n]['wer'] * 100:.2f}%" for n in names)
                + f" | agree<=5%: kept {five['kept_share'] * 100:.0f}% wer {five['kept_a']['wer'] * 100:.2f}%"
                if five["kept_a"] else "")
        if five.get("kept_student"):
            line += f" | Ultra on kept {five['kept_student']['wer'] * 100:.2f}% (all {entry['student_all']['wer'] * 100:.2f}%)"
        if "vote" in entry:
            line += f" | vote {entry['vote']['wer'] * 100:.2f}%"
        print(line)
    RESULTS.mkdir(parents=True, exist_ok=True)
    (RESULTS / f"agree-{language}-{'+'.join(names)}.json").write_text(json.dumps(report, indent=1) + "\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
