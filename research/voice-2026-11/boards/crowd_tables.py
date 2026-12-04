#!/usr/bin/env python3
"""Print the tables of CROWD.md that compare models, from the scores with their margins.

    python3 boards/crowd_tables.py
    python3 boards/crowd_tables.py gate

It reads boards/results/crowd.json (boards/crowd_score.py) and boards/results/svq.json
(boards/svq.py). Our own number carries its margin in brackets: the range that holds 95% of the
scores when the test is drawn again, by sentence on the crowd test and by speaker on Google's
recordings. Another model's number ends in "~" when its gap to ours is inside the noise, which
means the test cannot tell the two models apart on that number.

`gate` prints the crowd gate's tables from boards/results/crowd-gate.json: the model we ship on
every condition, and FluidVoice's two models where the crowd trial takes its limits from. There
every model's number has its own margin.
"""
from __future__ import annotations

import json
import sys
from pathlib import Path

RESULTS = Path(__file__).resolve().parent / "results"
MODELS = {"ultra": "Ours", "fluid-speech-pro": "FluidVoice Pro", "fluid-speech-mini": "FluidVoice Mini", "apple": "Apple",
          "thewhisper-turbo": "TheStage Whisper", "whisper-turbo": "Whisper turbo"}
OVERLAP = {"far1_5": "One far voice, 5 dB under you", "cross5": "One near voice in another language",
           "babble4_10": "Four far voices, 10 dB under", "babble4_5": "Four far voices, 5 dB under",
           "babble4_0": "Four far voices, as loud as you", "babble8_5": "Eight far voices, 5 dB under"}
LATE = {"after15": "Keeps talking for 5 s after you stop, 15 dB under you", "after10": "The same, 10 dB under you",
        "before15": "Talks for 4 s before you start, 15 dB under you"}
# number: (factor, digits, sign after it)
SHOWN = {"wer": (100, 1, "%"), "bad_takes": (100, 0, "%"), "intruded": (1, 1, ""), "words_per_minute": (1, 0, ""),
         "inserted": (100, 1, "%"), "degradation": (100, 1, "")}


def one(row: dict | None, number: str, ours: bool, gap: dict | None = None, digits: int | None = None) -> str:
    if not row or number not in row:
        return ""
    factor, usual, sign = SHOWN[number]
    digits = usual if digits is None else digits
    text = f"{row[number] * factor:.{digits}f}{sign}"
    if ours:
        low, high = (x * factor for x in row[f"{number}_margin"])
        return f"{text} [{low:.{digits}f}, {high:.{digits}f}]"
    gap = gap if gap is not None else row.get("against", {})
    return text + ("" if gap.get(f"{number}_gap_shown", True) else " ~")


def cells(board: dict, condition: str, language: str, numbers: tuple[str, ...]) -> list[str]:
    out = []
    for model in MODELS:
        row = board.get(model, {}).get(condition, {}).get(language)
        out.append(" / ".join(one(row, number, model == "ultra") for number in numbers) if row else "")
    return out


def table(header: list[str], rows: list[list[str]]) -> None:
    print("| " + " | ".join(header) + " |")
    print("|" + "---|" * (len(header) - len(MODELS)) + "---:|" * len(MODELS))
    for row in rows:
        print("| " + " | ".join(row) + " |")
    print()


def gate() -> None:
    board = json.loads((RESULTS / "crowd-gate.json").read_text())
    names = {"ultra": "Ours", "fluid-speech-pro": "FluidVoice Pro", "fluid-speech-mini": "FluidVoice Mini"}
    languages = {"en": "English", "ru": "Russian"}

    def cell(model: str, condition: str, language: str, numbers: tuple[str, ...]) -> str:
        row = board.get(model, {}).get(condition, {}).get(language)
        if not row:
            return ""
        shown = row.get("against", {})
        return " / ".join(one(row, number, True) + ("" if shown.get(f"{number}_gap_shown", True) else " ~") for number in numbers)

    some = board["ultra"]["far1_5"]
    print(f"{some['en']['clips']} English clips of {some['en']['sentences']} sentences, "
          f"{some['ru']['clips']} Russian clips of {some['ru']['sentences']} sentences\n")
    print("| A far voice | Language | Ours | FluidVoice Pro |\n|---|---|---:|---:|")
    for language in languages:
        for condition, name in LATE.items():
            print(f"| {name} | {languages[language]} | {cell('ultra', condition, language, ('wer', 'bad_takes', 'intruded'))} | "
                  f"{cell('fluid-speech-pro', condition, language, ('wer', 'bad_takes', 'intruded'))} |")
    late = [board["fluid-speech-pro"][c][l] for c in LATE for l in languages if l in board.get("fluid-speech-pro", {}).get(c, {})]
    if late:
        bad, behind = max(late, key=lambda r: r["bad_takes"]), max(late, key=lambda r: r["intruded"])
        print(f"\nPro's worst: {one(bad, 'bad_takes', True)} bad takes, {one(behind, 'intruded', True)} of their words per 100\n")
    print("| One other voice | Language | " + " | ".join(names.values()) + " |\n|---|---|---:|---:|---:|")
    for language in languages:
        for condition in ("far1_5", "cross5"):
            print(f"| {OVERLAP[condition]} | {languages[language]} | "
                  + " | ".join(cell(model, condition, language, ("wer",)) for model in names) + " |")
    print("\n| The model we ship | English | Russian |\n|---|---:|---:|")
    for condition in ("babble4_10", "babble4_5", "babble4_0", "babble8_5"):
        print(f"| {OVERLAP[condition]}: word errors | " + " | ".join(cell("ultra", condition, l, ("wer",)) for l in languages) + " |")
    for condition, name in (("only_far1", "You say nothing, one far voice"), ("only_babble4", "You say nothing, four far voices")):
        print(f"| {name}: words a minute | " + " | ".join(cell("ultra", condition, l, ("words_per_minute",)) for l in languages) + " |")


def main() -> None:
    if sys.argv[1:] == ["gate"]:
        gate()
        return
    crowd = json.loads((RESULTS / "crowd.json").read_text())
    rows = [[name, *cells(crowd, condition, "en", ("wer",))] for condition, name in OVERLAP.items()]
    rows.append(["A far voice keeps talking after you stop (15 dB under): word errors, bad takes, their words per 100 of yours",
                 *cells(crowd, "after15", "en", ("wer", "bad_takes", "intruded"))])
    rows.append(["You say nothing, four voices behind: words a minute", *cells(crowd, "only_babble4", "en", ("words_per_minute",))])
    table(["Condition", *MODELS.values()], rows)

    rows = [[name, {"en": "English", "ru": "Russian"}[language], *cells(crowd, condition, language, ("wer", "bad_takes", "intruded"))]
            for language in ("en", "ru") for condition, name in LATE.items()]
    table(["A far voice", "Language", *MODELS.values()], rows)

    rows = [[name, {"en": "English", "ru": "Russian"}[language],
             *[one(crowd.get(model, {}).get(condition, {}).get(language), "degradation", True) for model in MODELS]]
            for language in ("en", "ru") for condition, name in OVERLAP.items()]
    table(["Condition", "Language", *MODELS.values()], rows)

    for language in ("en", "ru"):
        spans = {model: [crowd[model][c][language]["wer"] * 100 for c in ("babble4_10", "babble4_5", "babble4_0", "babble8_5")]
                 for model in ("ultra", "fluid-speech-pro")}
        print(f"{language}, four and eight voices: ours {min(spans['ultra']):.1f}% to {max(spans['ultra']):.1f}%, "
              f"Pro {min(spans['fluid-speech-pro']):.1f}% to {max(spans['fluid-speech-pro']):.1f}%")
    print()

    svq = json.loads((RESULTS / "svq.json").read_text())
    models = {"ultra": "Ours", "fluid-speech-pro": "FluidVoice Pro", "fluid-speech-mini": "FluidVoice Mini", "apple": "Apple"}
    print("| Background speech | Clips | " + " | ".join(models.values()) + " |")
    print("|---|---:|" + "---:|" * len(models))
    for language, name in (("en", "English"), ("ru", "Russian")):
        whole, sample = f"{language}_background_speech", f"{language}_background_speech_sample"
        print(f"| {name}, every clip, {svq['ultra'][whole]['speakers']} speakers | {svq['ultra'][whole]['clips']:,} | {one(svq['ultra'][whole], 'wer', True)} | | | |")
        for label, number in (("the sample", "wer"), ("bad takes on the sample", "bad_takes"), ("inserted words on the sample", "inserted")):
            line = []
            for model in models:
                row = svq.get(model, {}).get(sample)
                gap = svq.get(model, {}).get("against_ultra", {}).get(sample, {})
                line.append(one(row, number, model == "ultra", gap, digits=1))
            print(f"| {name}, {label} | {svq['ultra'][sample]['clips']:,} | " + " | ".join(line) + " |")
    print()

    # The test speakers' part of each sample: what a model's final claim is measured on.
    print("| Background speech, the test speakers | Clips | Speakers | " + " | ".join(models.values()) + " |")
    print("|---|---:|---:|" + "---:|" * len(models))
    for language, name in (("en", "English"), ("ru", "Russian")):
        test = f"{language}_background_speech_test"
        for label, number in (("word errors", "wer"), ("bad takes", "bad_takes"), ("inserted words", "inserted")):
            line = [one(svq.get(model, {}).get(test), number, model == "ultra", svq.get(model, {}).get("against_ultra", {}).get(test, {}),
                        digits=1) for model in models]
            print(f"| {name}, {label} | {svq['ultra'][test]['clips']:,} | {svq['ultra'][test]['speakers']} | " + " | ".join(line) + " |")


if __name__ == "__main__":
    main()
