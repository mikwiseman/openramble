#!/usr/bin/env python3
"""Writes the table in results/voice-v5.1-engine-0.76.md from the .json beside it and from the two older tables.

The .json holds what was read on 29 December 2026: "ramble" with its four readings (off-1 is Only me off and one guess),
and "others" with the two models that joined that day. The older models' numbers stay in the older tables.

    python3 research/crowded-rooms-2026-12/page_engine_076.py
"""

import json
import re
from pathlib import Path

HERE = Path(__file__).parent / "results"
NEW = HERE / "voice-v5.1-engine-0.76.json"
UNIT = {"wer_pct": "wrong words of 100", "owner_wer_pct": "wrong words of 100", "wpm": "words a minute",
        "words_per_100_clips": "words for 100 sounds", "reply_kept_pct": "% of replies kept"}
OTHERS = {"Cohere2": "Cohere 2", "TheWh": "TheWhisper", "Wh-Turb": "Whisper turbo", "Wh-v3": "Whisper large-v3",
          "PK-v3": "Parakeet v3", "PK-Ultra": "Parakeet Ultra", "Qwen3": "Qwen3-ASR"}
PAIRED = {"Cohere 2": "cohere-transcribe", "TheWhisper": "thewhisper", "GigaAM v4": "gigaam-v4",
          "GigaAM Multilingual v2": "gigaam-multilingual-v2", "CocktailASR-1": "cocktailasr-1"}


def table(path, has):
    """The first table with a column named `has`, as {suite: {column: cell}}."""
    lines = path.read_text(encoding="utf-8").splitlines()
    start = next(i for i, line in enumerate(lines) if line.startswith("| Suite") and has in line)
    names = [cell.strip() for cell in lines[start].strip("|").split("|")]
    rows = {}
    for line in lines[start + 2:]:
        if not line.startswith("|"):
            break
        cells = [cell.strip().replace("*", "") for cell in line.strip("|").split("|")]
        rows[re.match(r"`([^`]+)`", cells[0])[1] if cells[0].startswith("`") else cells[0]] = dict(zip(names, cells))
    return rows


def number(cell):
    return float(cell) if cell and re.fullmatch(r"-?[\d.]+", cell) else None


def standing(main, name, value):
    """Better, level or worse than one other model. Clip by clip where its texts are there, else by the rule's third point:
    our interval and the other's number, with our half width around it, may not touch."""
    pair = main.get("against", {}).get(PAIRED.get(name))
    if pair:
        return pair["status"]
    low, high = main["ci95"]
    half = (high - low) / 2
    if low - half > value:
        return "worse" if main["lower_is_better"] else "better"
    if high + half < value:
        return "better" if main["lower_is_better"] else "worse"
    return "level"


def rows():
    """One entry for every suite: Ramble's four readings, the older one, and all others on the same recordings."""
    new = json.loads(NEW.read_text(encoding="utf-8"))
    joined, new = new.get("others", {}), new["ramble"]
    rivals, before = table(HERE / "rivals-9-sealed-matrix.md", "PK-Ultra"), table(HERE / "voice-v5.1.md", "GigaAM-v4")
    out = {}
    for suite, off in new["off-1"].items():
        others = {title: number(rivals[suite][name]) for name, title in OTHERS.items()}
        giga = number(before.get(suite, {}).get("GigaAM-v4 (Profile OFF)"))
        if giga is None and suite == "H-RealRoom-SVQ-RU":
            giga = off["against"]["gigaam-v4"]["value"]  # The older table has no line for it.
        if giga is not None:
            others["GigaAM v4"] = giga
        others |= {name: read[suite]["value"] for name, read in joined.items() if suite in read}
        on = new.get("on-1", {}).get(suite)
        main = on or off
        who = (min if off["lower_is_better"] else max)(others, key=others.get)
        words = {name: standing(main, name, value) for name, value in others.items()}
        word = ("behind" if "worse" in words.values() else "level" if "level" in words.values() else "ahead")
        out[suite] = {"off": off, "on": on, "off-4": new.get("off-4", {}).get(suite), "on-4": new.get("on-4", {}).get(suite),
                      "before": [before.get(suite, {}).get(f"v5.1 Q8 Profile {state}", "") for state in ("OFF", "ON")],
                      "others": others, "who": who, "word": word, "words": words}
    return out


def cell(entry, wide=False):
    if not entry:
        return ""
    text = f"{entry['value']:.2f}"
    return text + (f" [{entry['ci95'][0]:.1f} to {entry['ci95'][1]:.1f}]" if wide else "")


def page():
    data = rows()
    titles = [*OTHERS.values(), "GigaAM v4", *json.loads(NEW.read_text(encoding="utf-8")).get("others", {})]
    four = any(row["off-4"] for row in data.values())
    head = ["Suite (clips, what is counted)", "Ramble", "Ramble, Only me", *(["Four guesses", "Four guesses, Only me"] if four else []),
            "Engine of 19 December", "The same, Only me", *titles, "Ramble is"]
    lines = ["| " + " | ".join(head) + " |", "|---|" + "---:|" * (len(head) - 2) + "---|"]
    for suite, row in data.items():
        old = [value if number(value) is not None else "" for value in row["before"]]
        others = [f"{row['others'][title]:.2f}" if row["others"].get(title) is not None else "" for title in titles]
        lines.append("| " + " | ".join([f"`{suite}` ({row['off']['clips']}, {UNIT[row['off']['metric']]})", cell(row["off"], True), cell(row["on"], True),
                                        *([cell(row["off-4"]), cell(row["on-4"])] if four else []), *old, *others, row["word"]]) + " |")
    return "\n".join(lines)


if __name__ == "__main__":
    target = HERE / "voice-v5.1-engine-0.76.md"
    text = target.read_text(encoding="utf-8")
    begin, end = "<!-- table: page_engine_076.py -->\n", "\n<!-- end of table -->"
    target.write_text(text[:text.index(begin) + len(begin)] + page() + text[text.index(end):], encoding="utf-8")
