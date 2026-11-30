#!/usr/bin/env python3
"""Every trial's result against Ultra, in one table.

    python3 trials/report.py [--all]

Reads $TRAIN_ROOT/server/trials/*.json (run.py writes one per trial). Runs at reduced scale
(--hours-scale below 1) are left out unless --all is given; their verdicts test the mechanics only.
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
    if check in ("pieces",):
        return f"{value:+.2f} pt"
    if check == "edges":
        return f"{value} words"
    if isinstance(value, float):
        return f"{value * 100:.2f}%"
    return str(value)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--all", action="store_true", help="also the runs at reduced scale")
    args = parser.parse_args()
    rows = []
    for path in sorted(RESULTS.glob("*.json")):
        result = json.loads(path.read_text())
        if result.get("mechanics_only") and not args.all:
            continue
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
    header = ("trial", "verdict", "check", "Ultra", "trained", "", "rule")
    widths = [max(len(str(r[i])) for r in rows + [header]) for i in range(len(header))]
    for row in [header] + rows:
        print("  ".join(str(cell).ljust(width) for cell, width in zip(row, widths)).rstrip())
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
