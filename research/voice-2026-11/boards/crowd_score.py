#!/usr/bin/env python3
"""Score a model on the crowd board (crowd_conditions.py), with the scorecard's own normalization.

    cd research/voice-2026-11/train
    uv run --quiet --with jiwer==4.0.0 python ../boards/crowd_score.py <name>=<folder> ... [--out FILE]

<folder> holds one <condition>.jsonl per condition, each line {"id", "text"}, and may hold
clean.jsonl, the same model on the frozen 200 clips without a background.

Per condition and language, for clips where the speaker talks:

    wer          word errors against the speaker's reference
    bad_takes    share of clips with more than 25% word errors: what a person remembers
    intruded     background words that reached the output, per 100 reference words. A word
                 counts when the output holds it more often than the speaker's reference does
                 and a background talker said it. Short words match by chance, so only words
                 of four letters or more count, and `intruded_clean` is the same count on the
                 clean clips, which is the chance level.
    wrong_script share of clips whose output is mostly in the other alphabet

For the conditions where the speaker says nothing (only_*):

    words_per_minute   words written per minute of audio; the right answer is none
    clips_with_words   share of clips with any word
"""
from __future__ import annotations

import argparse
import collections
import json
import sys
import unicodedata
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent / "train"))
from score import scorecard  # noqa: E402

INPUTS = Path.home() / ".openramble/voice/boards/crowd/inputs.json"
BAD_TAKE = 0.25
SCRIPT = {"en": "LATIN", "ru": "CYRILLIC"}


def words(card, text: str) -> list[str]:
    return card.norm(text).split()


def wrong_script(text: str, language: str) -> bool:
    counts = collections.Counter()
    for ch in text:
        if ch.isalpha():
            name = unicodedata.name(ch, "")
            counts[next((k for k in ("LATIN", "CYRILLIC") if name.startswith(k)), "OTHER")] += 1
    return bool(counts) and counts.most_common(1)[0][0] != SCRIPT[language]


def intruded(card, output: str, reference: str, background: list[dict]) -> int:
    out, ref = collections.Counter(words(card, output)), collections.Counter(words(card, reference))
    said = collections.Counter(w for b in background for w in words(card, b["text"]))
    return sum(min(out[w] - ref[w], said[w]) for w in out if len(w) >= 4 and out[w] > ref[w] and said[w])


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("models", nargs="+", help="<name>=<folder of condition.jsonl files>")
    parser.add_argument("--out", type=Path)
    args = parser.parse_args()
    card = scorecard()
    import jiwer

    inputs = json.loads(INPUTS.read_text())
    result: dict = {}
    for spec in args.models:
        name, _, folder = spec.partition("=")
        folder = Path(folder).expanduser()
        entry: dict = {}
        clean = {}
        if (folder / "clean.jsonl").exists():
            clean = {json.loads(line)["id"]: json.loads(line).get("text", "")
                     for line in (folder / "clean.jsonl").read_text().splitlines() if line.strip()}
        for condition, rows in inputs.items():
            path = folder / f"{condition}.jsonl"
            if not path.exists():
                continue
            texts = {json.loads(line)["id"]: json.loads(line).get("text", "")
                     for line in path.read_text().splitlines() if line.strip()}
            for language in ("en", "ru"):
                clips = [r for r in rows if r["language"] == language and r["id"] in texts]
                if not clips:
                    continue
                if condition.startswith("only_"):
                    counts = [len(words(card, texts[r["id"]])) for r in clips]
                    minutes = sum(r["seconds"] for r in clips) / 60.0
                    entry.setdefault(condition, {})[language] = {
                        "clips": len(clips), "words_per_minute": round(sum(counts) / minutes, 2),
                        "clips_with_words": round(sum(c > 0 for c in counts) / len(clips), 3)}
                    continue
                pairs = [(r["reference"], texts[r["id"]]) for r in clips]
                per_clip = [jiwer.wer(card.norm(ref) or "-", card.norm(hyp) or "-") for ref, hyp in pairs]
                reference_words = sum(len(words(card, r["reference"])) for r in clips)
                row = {"clips": len(clips), "wer": round(card.wer_counts(pairs)["wer"], 4),
                       "bad_takes": round(sum(w > BAD_TAKE for w in per_clip) / len(clips), 3),
                       "intruded": round(100.0 * sum(intruded(card, texts[r["id"]], r["reference"], r["background"])
                                                     for r in clips) / reference_words, 2),
                       "wrong_script": round(sum(wrong_script(texts[r["id"]], language) for r in clips) / len(clips), 3)}
                if clean:
                    # The same count on the clean output of the same clip: words that match a background text by chance.
                    row["intruded_clean"] = round(100.0 * sum(
                        intruded(card, clean.get(r["id"].split("-", 1)[1], ""), r["reference"], r["background"])
                        for r in clips) / reference_words, 2)
                entry.setdefault(condition, {})[language] = row
        result[name] = entry
    text = json.dumps(result, ensure_ascii=False, indent=1)
    if args.out:
        args.out.write_text(text + "\n")
    for name, entry in result.items():
        print(f"== {name}")
        for condition, by_language in entry.items():
            for language, row in by_language.items():
                print(f"  {condition:13s} {language}  " + "  ".join(f"{k} {v}" for k, v in row.items() if k != "clips"))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
