#!/usr/bin/env python3
"""Every trial's result against Ultra, in one table, and the versions of a trial side by side.

    python3 trials/report.py [--all]

Reads $TRAIN_ROOT/server/trials/*.json (run.py writes one per trial). Runs at reduced scale
(--hours-scale below 1) are left out unless --all is given; their verdicts test the mechanics only.

T1, the crowd trial, has versions. After the table they stand side by side: the verdict and
every check of the rule, then every condition of the crowd test, then the noise sets pooled.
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
    if check == "edges":
        return f"{value} words"
    if isinstance(value, float):
        return f"{value * 100:.2f}%"
    return str(value)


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
            mark = "pass" if mine["pass"] else "FAIL" if mine["pass"] is False else "-"
            cells.append(f"{shown(mine.get('trained'), check['check'])} {mark}")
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
    args = parser.parse_args()
    rows = []
    versions: dict[tuple, list[dict]] = {}
    for path in sorted(RESULTS.glob("*.json")):
        result = json.loads(path.read_text())
        if result.get("mechanics_only") and not args.all:
            continue
        if result.get("version_of"):
            versions.setdefault((result["version_of"], result.get("hours_scale")), []).append(result)
        name = result["name"] + (" (mechanics only)" if result.get("mechanics_only") else "")
        verdict = result["verdict"].upper()
        for index, check in enumerate(result.get("rule", [])):
            mark = "pass" if check["pass"] else "FAIL" if check["pass"] is False else "-"
            rows.append((name if index == 0 else "", verdict if index == 0 else "", check["what"],
                         shown(check.get("ultra"), check["check"]), shown(check.get("trained"), check["check"]), mark, check["limit"]))
        if result.get("error"):
            rows.append(("", "", f"stopped: {result['error']}", "", "", "", ""))
    if not rows:
        print(f"no trial results in {RESULTS}" + ("" if args.all else " (runs at reduced scale need --all)"))
        return 0
    table([("trial", "verdict", "check", "Ultra", "trained", "", "rule")] + rows)
    for (parent, _), results in sorted(versions.items(), key=lambda item: str(item[0])):
        side_by_side(parent, results)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
