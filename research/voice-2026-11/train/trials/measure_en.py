#!/usr/bin/env python3
"""The counts of every clip of an English set after the Open ASR Leaderboard's English normalizer.

    $TRAIN_PY trials/measure_en.py EVAL_DIR SET [SET ...]

The leaderboard scores English with its own copy of Whisper's English rules, which write numbers as
digits, unify spellings and remove fillers. The scorecard's norm does none of this, so the two disagree
on every number and spelling. This writes EVAL_DIR/SET.english.measure.json, the table `english` that a
rule names with "table": "english": per clip its errors, its reference words, one for the clip, and one
when the clip has no error at all. A clip whose reference is empty after normalization is left out, as
the leaderboard leaves it out. The rules are whisper_normalizer's EnglishTextNormalizer, the package the
pilot's environment pins, so this runs with $TRAIN_PY and needs nothing new; the words are aligned by
the plain edit distance, which gives the count of errors any aligner gives.
"""
from __future__ import annotations

import json
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))

from intervals import group_key  # noqa: E402


def word_errors(reference: list[str], hypothesis: list[str]) -> int:
    previous = list(range(len(hypothesis) + 1))
    for i, word in enumerate(reference, 1):
        current = [i]
        for j, other in enumerate(hypothesis, 1):
            current.append(min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + (word != other)))
        previous = current
    return previous[-1]


def english(clips: list[dict], texts: dict, normalize) -> dict:
    rows, groups = [], []
    for clip in clips:
        reference = normalize(clip.get("reference") or "").split()
        if clip["id"] not in texts or clip.get("language") != "en" or not reference:
            continue
        errors = word_errors(reference, normalize(texts[clip["id"]]).split())
        rows.append([clip["id"], errors, len(reference), 1, int(errors == 0)])
        groups.append(group_key(clip))
    return {"each": {"english": {"columns": ["errors", "words", "clip", "clean"], "rows": {"en": rows} if rows else {},
                                 "groups": {"en": groups} if rows else {}}},
            "english": {"clips": len(rows), "wer": sum(r[1] for r in rows) / max(sum(r[2] for r in rows), 1),
                        "clean": sum(r[4] for r in rows) / max(len(rows), 1),
                        "normalization": "whisper_normalizer EnglishTextNormalizer, the leaderboard's English rules"}}


def main(argv: list[str]) -> int:
    if len(argv) < 2 or argv[0] in ("-h", "--help"):
        print(__doc__)
        return 0
    from whisper_normalizer.english import EnglishTextNormalizer

    normalize = EnglishTextNormalizer()
    folder = Path(argv[0])
    for name in argv[1:]:
        clips = json.loads((folder / f"{name}.clips.json").read_text())[name]
        texts = {r["id"]: r["text"] for r in map(json.loads, (folder / f"{name}.jsonl").read_text().splitlines()) if r}
        result = english(clips, texts, normalize)
        (folder / f"{name}.english.measure.json").write_text(json.dumps(result, ensure_ascii=False) + "\n")
        print(f"{folder.name} {name} english: {json.dumps(result['english'])}", flush=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
