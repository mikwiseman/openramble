#!/usr/bin/env python3
"""Every trial's result against Ultra, in one table, and the versions of a trial side by side.

    python3 trials/report.py [--all] [--margins NAME]

Reads $TRAIN_ROOT/server/trials/*.json (run.py writes one per trial). Runs at reduced scale
(--hours-scale below 1) are left out unless --all is given; their verdicts test the mechanics only.

Every number a rule reads stands with its margin: the range that holds 95% of it when the clips are
drawn again (intervals.py). The mark beside it is pass when the whole margin is on the good side of
the limit, FAIL when the whole margin is on the other side, and "not shown" when the limit lies
inside the margin. A check with several numbers has a row for each. A dash is a missing number.
The gain a model is judged by is marked "(decides)". A check marked "(watched)" is printed and is
in no rule. Under a check that is not shown stands what that leads to, which was written before
the run (trials.json, not_shown).

T1, the crowd trial, has versions. After the table they stand side by side: the verdict and
every check of the rule, then every condition of the crowd test, then the noise sets pooled.

T1b runs twice, with two seeds. For every set the two runs stand side by side: the second run's
word errors minus the first run's, next to half the width of the margin of a gap on that set.
The first number is the noise from one run to the next, and the second is what the choice of
clips alone moves. A gap between two versions that is no larger than these decides nothing.

--sets NAME prints every set one result measured, per language: word errors beside Ultra's with the
margin of the gap, and the share of clips with no error at all, which is what a person who dictates
feels: a draft that needs no edit. Two models are compared there by the clips only one of them got
clean, with the exact sign test.

--margins NAME reads one result, such as final-x0.01 from part 1, whose model is nearly the
starting model and is measured on the whole of every set. It lists every guard with its limit and
the margin its set gave, and says which limits are under their margin and must be raised first.
"""
from __future__ import annotations

import argparse
import json
import os
from pathlib import Path

RESULTS = Path(os.environ.get("TRAIN_ROOT", Path.home() / ".openramble/voice/train")) / "server" / "trials"


def shown(value, check: str) -> str:
    if value is None:
        return "-"
    if check == "kept" and isinstance(value, dict):
        return " ".join(f"{k} {v * 100:.1f}%" for k, v in value.items())
    if check == "punctuation" and isinstance(value, dict):
        return f"P {value['punctuation_f1'] * 100:.2f} C {value['capitals_f1'] * 100:.2f}"
    if check == "falling" and isinstance(value, list):
        return " ".join(f"{p['wer'] * 100:.1f}" for p in value) or "-"
    if check == "gate" and isinstance(value, float):
        return f"{value * 100:+.1f}% on average"
    if check == "crowd_limits" and isinstance(value, dict):
        return " ".join(f"{k} {v['bad_takes'] * 100:.0f}% {v['intruded']:.1f}" for k, v in value.items())
    if check == "words_per_minute" and isinstance(value, dict):
        return " ".join(f"{k} {v:.1f}" for k, v in value.items())
    if check == "below_reference" and isinstance(value, dict):
        return " ".join(f"{k} {v * 100:.2f}%" for k, v in value.items())
    if check in ("pieces",):
        return f"{value:+.2f} pt"
    if check == "gap":           # a share, in the unit its rule names: bad takes of 100, words a minute, words kept of 100
        return " ".join(f"{k} {v:.1f}" for k, v in value.items()) if isinstance(value, dict) else f"{value:.2f}"
    if check == "languages" and isinstance(value, dict):
        return "; ".join(f"{k}: {', '.join(v)}" for k, v in value.items() if v) or "none shown worse"
    if check == "silence" and isinstance(value, dict):
        return " ".join(f"{k} {v:.1f}" for k, v in value.items())
    if check == "edges":
        return f"{value} words"
    if isinstance(value, float):
        return f"{value * 100:.2f}%"
    return str(value)


MARKS = {"pass": "pass", "fail": "FAIL", "not shown": "not shown", "incomplete": "-"}


def mark(check: dict) -> str:
    """The three-way mark of a check or of one of its numbers; a result written before the margins has only `pass`."""
    return MARKS[check.get("verdict") or {True: "pass", False: "fail"}.get(check.get("pass"), "incomplete")]


def margin(piece: dict) -> str:
    """A number with the range that holds 95% of it when the clips are drawn again."""
    if piece.get("value") is None or not piece.get("margin"):
        return "-"
    number = "{:+.2f}" if piece["unit"] == "points" else "{:.2f}"
    return f"{number.format(piece['value'])} [{number.format(piece['margin'][0])}, {number.format(piece['margin'][1])}] {piece['unit']}"


def check_rows(check: dict) -> list[tuple]:
    """(check, Ultra, trained, the number with its margin, mark, rule): one row, and one more for each number
    of a check that reads several."""
    parts = check.get("parts") or []
    rows = [(check["what"] + (" (decides)" if check.get("decides") else ""), shown(check.get("ultra"), check["check"]),
             shown(check.get("trained"), check["check"]), margin(parts[0]) if len(parts) == 1 else "", mark(check), check["limit"])]
    if len(parts) > 1:
        rows += [(f"  {piece['what']}" + (" (counts when it fails)" if piece.get("fails_only") else ""), "", "", margin(piece), mark(piece),
                  f"limit {piece['limit']:g}") for piece in parts]
    if check.get("leads_to"):
        rows.append(("  not shown leads to", "", "", "", "", check["leads_to"]))
    target = check.get("target")
    if target:
        # how far the run got towards the goal's own number, which is asked of the full run and of the file we ship
        reached = [p for p in target.get("parts", []) if p.get("margin")]
        rows.append(("  the goal", "", "", "; ".join(margin(p) for p in reached), {"pass": "reached", "fail": "not reached", "not shown": "not shown"}.get(target.get("verdict"), ""),
                     target.get("limit") or target["note"]))
    return rows


def set_rows(result: dict) -> list[tuple]:
    """Every measured set of a result, per language: word errors and the clips with no error at all, each beside
    Ultra's with the margin of the gap, then the clips only one of the two got clean with the exact sign test."""
    rows = []
    for name, languages in result.get("sets", {}).items():
        for language, entry in languages.items():
            if not entry.get("margin"):
                continue
            clean = entry.get("clean") or {}
            rows.append((name, language, f"{entry['clips']} in {entry.get('groups', entry['clips'])} {entry.get('by', 'clips')}",
                         f"{entry['ultra'] * 100:.2f}%", f"{entry['trained'] * 100:.2f}%",
                         f"{entry['gap_points']:+.2f} [{entry['margin'][0]:+.2f}, {entry['margin'][1]:+.2f}]",
                         f"{clean['ultra'] * 100:.1f}%" if clean else "", f"{clean['trained'] * 100:.1f}%" if clean else "",
                         f"{clean['gap_points']:+.1f} [{clean['margin'][0]:+.1f}, {clean['margin'][1]:+.1f}]" if clean and clean.get("margin") else "",
                         f"{clean['only_trained']} against {clean['only_ultra']}, p {clean['sign_test']:.3f}" if clean else ""))
    return rows


def table(rows: list[tuple]) -> None:
    widths = [max(len(str(row[i])) for row in rows) for i in range(len(rows[0]))]
    for row in rows:
        print("  ".join(str(cell).ljust(width) for cell, width in zip(row, widths)).rstrip())


def crowd_cell(entry: dict | None) -> str:
    """One condition of the crowd test, English and Russian pooled: word errors / bad takes / background
    words per 100 of the speaker's / clips in the wrong alphabet, or words a minute where the speaker says nothing."""
    rows = list(((entry or {}).get("crowd") or {}).values())
    if not rows:
        return "-"
    if "words" in rows[0]:
        return f"{sum(r['words'] for r in rows) / sum(r['minutes'] for r in rows):.1f} a minute"
    clips, words = sum(r["clips"] for r in rows), sum(r["reference_words"] for r in rows)
    errors = [entry[language]["errors"] for language in ("en", "ru") if language in entry]
    return (f"{sum(errors) / words * 100:.1f}% / {sum(r['bad'] for r in rows) / clips * 100:.0f}% / "
            f"{sum(r['background_words'] for r in rows) / words * 100:.1f} / "
            f"{sum(r['wrong_script'] * r['clips'] for r in rows) / clips * 100:.0f}%")


def pooled_cell(scores: dict, names: list[str]) -> str:
    found = [scores[name][language] for name in names for language in ("en", "ru") if language in scores.get(name, {})]
    if len(found) != 2 * len(names):
        return "-"
    return f"{sum(f['errors'] for f in found) / sum(f['reference_words'] for f in found) * 100:.2f}%"


def between_runs(first: dict, second: dict) -> list[tuple]:
    """Two runs of one mix, per set and language: (set, language, clips, Ultra, the first run, the second, the second
    minus the first in points, half the width of the margin of a gap on this set, which is larger)."""
    rows = []
    for name, languages in second.get("sets", {}).items():
        for language, mine in languages.items():
            theirs = first.get("sets", {}).get(name, {}).get(language)
            if not theirs or not theirs.get("margin") or not mine.get("margin"):
                continue
            gap = (mine["trained"] - theirs["trained"]) * 100
            half = max(m[1] - m[0] for m in (theirs["margin"], mine["margin"])) / 2
            rows.append((name, language, str(mine["clips"]), f"{mine['ultra'] * 100:.2f}%", f"{theirs['trained'] * 100:.2f}%",
                         f"{mine['trained'] * 100:.2f}%", f"{gap:+.2f}", f"{half:.2f}",
                         "more than the margin" if abs(gap) > half + 1e-9 else "inside the margin"))
    return rows


def guard_margins(result: dict) -> list[tuple]:
    """Every guard of a result, and every group of the part 3 rule: (check, number, the loss it refuses, margin, half
    the margin's width, what to do). EVAL.md: a guard's set is large enough when half the margin's width is at most
    half the refused loss, so that a model which changed nothing passes almost always."""
    rows = []
    for check in result.get("rule", []):
        guards = check.get("parts", [])[1:] if check["check"] == "gate" else check.get("parts", []) if check.get("kind") == "guard" else []
        for piece in guards:
            if not piece.get("margin") or piece["unit"] != "points":
                continue
            half = (piece["margin"][1] - piece["margin"][0]) / 2
            small = half > abs(piece["limit"]) / 2 + 1e-9         # EVAL.md: half the margin's width at most half the refused loss
            rows.append((check["what"], piece["what"], f"{abs(piece['limit']):g}", f"{piece['margin'][0]:+.2f} to {piece['margin'][1]:+.2f}",
                         f"{half:.2f}", f"the set is too small for this loss: it needs {(half / (abs(piece['limit']) / 2)) ** 2:.1f} times the clips" if small else ""))
    return rows


def side_by_side(parent: str, results: list[dict]) -> None:
    """The versions of one trial in columns: the rule, then what was measured beside it."""
    results = sorted(results, key=lambda r: r["trial"])
    first = results[0]
    print(f"\n{parent}, its versions side by side" + (" (mechanics only)" if first.get("mechanics_only") else ""))
    rows = [("", "Ultra", *[r["name"] for r in results], "rule"), ("verdict", "", *[r["verdict"].upper() for r in results], "")]
    for index, check in enumerate(first.get("rule", [])):
        cells = []
        for result in results:
            mine = result["rule"][index] if index < len(result.get("rule", [])) else {"pass": None}
            cells.append(f"{shown(mine.get('trained'), check['check'])} {mark(mine)}")
        rows.append((check["what"], shown(check.get("ultra"), check["check"]), *cells, check["limit"]))
    ultra = first.get("scores", {}).get("ultra", {})
    trained = [r.get("scores", {}).get("trained", {}) for r in results]
    conditions = [name for name in ultra if "crowd" in ultra[name]] or [name for name in trained[0] if "crowd" in trained[0][name]]
    if conditions:
        rows.append(("", "", *[""] * len(results), ""))
        rows.append(("the crowd test, English and Russian pooled", "", *[""] * len(results),
                     "word errors / bad takes / background words per 100 / wrong alphabet"))
        for name in conditions:
            rows.append((name, crowd_cell(ultra.get(name)), *[crowd_cell(scores.get(name)) for scores in trained], ""))
    noise = [name for name in ("pink10", "pink5", "pink0", "voice10", "voice5", "echo") if name in ultra]
    if noise:
        rows.append((f"the {len(noise)} noise sets pooled", pooled_cell(ultra, noise), *[pooled_cell(scores, noise) for scores in trained],
                     "word errors, not in the rule"))
    table(rows)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--all", action="store_true", help="also the runs at reduced scale")
    parser.add_argument("--margins", metavar="NAME", help="one result: every guard's limit beside the margin its set gave")
    parser.add_argument("--sets", metavar="NAME", help="one result: every measured set, word errors and clips with no error, beside Ultra")
    args = parser.parse_args()
    if args.sets:
        result = json.loads((RESULTS / f"{args.sets}.json").read_text())
        print(f"{result['name']}: every measured set" + (" (mechanics only)" if result.get("mechanics_only") else ""))
        table([("set", "", "clips, and what is drawn", "Ultra", "trained", "gap, points", "clean, Ultra", "clean, trained", "gap, points",
                "clean only in trained against only in Ultra")] + set_rows(result))
        return 0
    if args.margins:
        result = json.loads((RESULTS / f"{args.margins}.json").read_text())
        found = guard_margins(result)
        print(f"{result['name']}: the margin each guard's set gave" + (" (mechanics only: its model is nearly the starting model)"
                                                                         if result.get("mechanics_only") else ""))
        table([("check", "number", "the loss it refuses", "margin, points", "half its width", "")] + found if found else [("no guard with a margin in this result",)])
        return 0
    rows = []
    runs: dict[tuple, dict] = {}
    versions: dict[tuple, list[dict]] = {}
    for path in sorted(RESULTS.glob("*.json")):
        result = json.loads(path.read_text())
        if result.get("mechanics_only") and not args.all:
            continue
        runs[(result.get("trial"), result.get("hours_scale"))] = result
        if result.get("version_of"):
            versions.setdefault((result["version_of"], result.get("hours_scale")), []).append(result)
        name = result["name"] + (" (mechanics only)" if result.get("mechanics_only") else "")
        verdict = result["verdict"].upper()
        for index, row in enumerate(row for check in result.get("rule", []) for row in check_rows(check)):
            rows.append((name if index == 0 else "", verdict if index == 0 else "", *row))
        if result.get("error"):
            rows.append(("", "", f"stopped: {result['error']}", "", "", "", "", ""))
    if not rows:
        print(f"no trial results in {RESULTS}" + ("" if args.all else " (runs at reduced scale need --all)"))
        return 0
    table([("trial", "verdict", "check", "Ultra", "trained", "the number and its margin", "", "rule")] + rows)
    for (parent, _), results in sorted(versions.items(), key=lambda item: str(item[0])):
        side_by_side(parent, results)
    for (_, scale), second in sorted(runs.items(), key=str):
        first = runs.get((second.get("second_run_of"), scale))
        found = between_runs(first, second) if first else []
        if found:
            print(f"\n{second['name']} against {first['name']}: two runs of one mix" + (" (mechanics only)" if second.get("mechanics_only") else ""))
            table([("set", "", "clips", "Ultra", "first run", "second run", "second minus first, points", "half the margin of a gap", "")] + found)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
