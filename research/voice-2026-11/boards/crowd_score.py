#!/usr/bin/env python3
"""Score a model on the crowd board (crowd_conditions.py), with the scorecard's own normalization.

    cd research/voice-2026-11/train
    uv run --quiet --with jiwer==4.0.0 --with numpy python ../boards/crowd_score.py <name>=<folder> ... [--out FILE] [--inputs FILE]

<folder> holds one <condition>.jsonl per condition, each line {"id", "text"}, and may hold
clean.jsonl, the same model on the same clips without a background. --inputs names another
build of the conditions: the crowd gate is ~/.openramble/voice/boards/crowd-gate/inputs.json.

Per condition and language, for clips where the speaker talks:

    wer          word errors against the speaker's reference
    bad_takes    share of clips with more than 25% word errors: what a person remembers
    intruded     background words that reached the output, per 100 reference words. A word
                 counts when the output holds it more often than the speaker's reference does
                 and a background talker said it. Short words match by chance, so only words
                 of four letters or more count, and `intruded_clean` is the same count on the
                 clean clips, which is the chance level.
    wrong_script share of clips whose output is mostly in the other alphabet
    degradation  word errors here minus the same model's word errors on the same clips in quiet,
                 the number Speech Robust Bench reports. Given when the folder holds clean.jsonl.

For the conditions where the speaker says nothing (only_*):

    words_per_minute   words written per minute of audio; the right answer is none
    clips_with_words   share of clips with any word

Every number has its margin next to it, as <number>_margin: the range that holds 95% of the
scores when the test is drawn again (boards/margins.py, which uses train/trials/intervals.py).
What is drawn is the sentence and not the clip: FLEURS names no speaker, and one sentence is
read by up to three people, so all the clips of a sentence are drawn together. `sentences` is
their count.
Every model after the first also has `against`: its numbers minus the first model's on the clips
both have, drawn together. A gap is `shown` when its margin does not hold zero. Otherwise it is
inside the noise, and this set cannot tell the two models apart on that number.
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
sys.path.insert(0, str(HERE))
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


# name in the output: (digits kept, factor on the ratio of the two sums)
NUMBERS = {"wer": (4, 1.0), "bad_takes": (3, 1.0), "intruded": (2, 100.0), "wrong_script": (3, 1.0),
           "intruded_clean": (2, 100.0), "words_per_minute": (2, 60.0), "clips_with_words": (3, 1.0)}


def columns(card, clips: list[dict], texts: dict, clean: dict, silent: bool) -> dict[str, tuple[list, list]]:
    """Per number, what every clip adds above and below the line: a number is one sum over the other."""
    import jiwer

    if silent:
        counts = [len(words(card, texts[r["id"]])) for r in clips]
        return {"words_per_minute": (counts, [r["seconds"] for r in clips]),
                "clips_with_words": ([c > 0 for c in counts], [1] * len(clips))}
    each = [card.wer_counts([(r["reference"], texts[r["id"]])]) for r in clips]
    said = [c["reference_words"] for c in each]
    rates = [jiwer.wer(card.norm(r["reference"]) or "-", card.norm(texts[r["id"]]) or "-") for r in clips]
    out = {"wer": ([c["substitutions"] + c["deletions"] + c["insertions"] for c in each], said),
           "bad_takes": ([w > BAD_TAKE for w in rates], [1] * len(clips)),
           "intruded": ([intruded(card, texts[r["id"]], r["reference"], r["background"]) for r in clips], said),
           "wrong_script": ([wrong_script(texts[r["id"]], r["language"]) for r in clips], [1] * len(clips))}
    quiet = [clean.get(r["id"].split("-", 1)[1]) for r in clips]
    if clean:
        # The same count on the clean output of the same clip: words that match a background text by chance.
        out["intruded_clean"] = ([intruded(card, text or "", r["reference"], r["background"])
                                  for r, text in zip(clips, quiet)], said)
    if clean and None not in quiet:
        counts = [card.wer_counts([(r["reference"], text)]) for r, text in zip(clips, quiet)]
        out["clean_wer"] = ([c["substitutions"] + c["deletions"] + c["insertions"] for c in counts], said)
    return out


def scored(found: dict[str, tuple[list, list]], groups: list[str]) -> dict:
    import margins

    row: dict = {"clips": len(groups), "sentences": len(set(groups))}
    for name, (top, bottom) in found.items():
        if name == "clean_wer":   # the loss against the same clips in quiet, drawn together with them
            loss = margins.gap(top, bottom, *found["wer"], groups=groups)
            row["degradation"], row["degradation_margin"] = round(loss["gap"], 4), [round(x, 4) for x in loss["margin"]]
            continue
        digits, scale = NUMBERS[name]
        value, margin = margins.ratio(top, bottom, scale, groups=groups)
        row[name], row[f"{name}_margin"] = round(value, digits), [round(x, digits) for x in margin]
    return row


def against(first: tuple, other: tuple, name: str) -> dict | None:
    """The other model minus the first one on the clips both have."""
    import margins

    (first_ids, first_columns, first_groups), (other_ids, other_columns, _) = first, other
    place_a, place_b = {i: n for n, i in enumerate(first_ids)}, {i: n for n, i in enumerate(other_ids)}
    shared = [i for i in first_ids if i in place_b]
    if not shared:
        return None
    groups = [first_groups[place_a[i]] for i in shared]
    row: dict = {"model": name, "clips": len(shared)}
    for number, (top, bottom) in other_columns.items():
        if number not in first_columns or number not in NUMBERS or number == "intruded_clean":
            continue
        digits, scale = NUMBERS[number]
        a_top, a_bottom = first_columns[number]
        found = margins.gap([a_top[place_a[i]] for i in shared], [a_bottom[place_a[i]] for i in shared],
                            [top[place_b[i]] for i in shared], [bottom[place_b[i]] for i in shared], scale, groups=groups)
        row[f"{number}_gap"] = round(found["gap"], digits)
        row[f"{number}_gap_margin"] = [round(x, digits) for x in found["margin"]]
        row[f"{number}_gap_shown"] = found["shown"]
    return row


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("models", nargs="+", help="<name>=<folder of condition.jsonl files>")
    parser.add_argument("--out", type=Path)
    parser.add_argument("--inputs", type=Path, default=INPUTS)
    args = parser.parse_args()
    card = scorecard()
    import margins

    inputs = json.loads(args.inputs.expanduser().read_text())
    # The sentence each clip's speaker read. A build made before rows carried it has the sentence as the
    # reference of the same clip in a condition where the speaker talks.
    read = {r["id"].split("-", 1)[1]: r["reference"] for rows in inputs.values() for r in rows if r["reference"]}
    result: dict = {}
    first: dict = {}   # (condition, language): the first model's clips, columns and sentences
    first_name = args.models[0].partition("=")[0]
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
                found = columns(card, clips, texts, clean, condition.startswith("only_"))
                groups = [margins.intervals.group_key({"sentence": r.get("sentence") or read[r["id"].split("-", 1)[1]]}, "sentence")
                          for r in clips]
                row = scored(found, groups)
                mine = ([r["id"] for r in clips], found, groups)
                if spec == args.models[0]:
                    first[condition, language] = mine
                elif (condition, language) in first and (gap := against(first[condition, language], mine, first_name)):
                    row["against"] = gap
                entry.setdefault(condition, {})[language] = row
        result[name] = entry
    text = json.dumps(result, ensure_ascii=False, indent=1)
    if args.out:
        args.out.write_text(text + "\n")
    for name, entry in result.items():
        print(f"== {name}")
        for condition, by_language in entry.items():
            for language, row in by_language.items():
                print(f"  {condition:13s} {language}  " + "  ".join(
                    f"{k} {v} [{row[k + '_margin'][0]}, {row[k + '_margin'][1]}]" for k, v in row.items()
                    if k in NUMBERS or k == "degradation"))
                gap = row.get("against")
                if gap:
                    print(f"  {'':13s}     against {gap['model']}: " + "  ".join(
                        f"{k} {gap[k + '_gap']:+} {'shown' if gap[k + '_gap_shown'] else 'inside the noise'}"
                        for k in NUMBERS if k + "_gap" in gap))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
