#!/usr/bin/env python3
"""Labelling speed on the card, from the label steps the small-scale chain ran, written into the probe report.

    $TRAIN_PY server/label_speed.py [--results $TRAIN_ROOT/server/trials] [--probe $TRAIN_ROOT/server/probe.json]
                                    [--price USD_PER_HOUR] [--budget 105]

Part 1 runs every trial at 1/100 scale (trials/run.py all --hours-scale 0.01), and the Russian, Hebrew
and English trials label real files there. Each label step records the hours it labelled and its
seconds. This reads those results and writes "labelling" into probe.json:

    per teacher   labelled hours per paid hour, on real files, and the hours and seconds behind it
    part 3        the hours part 3 labels for each teacher (below), the card hours and USD at that speed
    cut rule      part 3's labelling may cost at most --budget USD (TRAINING.md: 500 USD pay for training and
                  labelling, and training keeps 395). When it would cost more, the hours to label are cut for
                  every teacher by the same share, and the cut hours are written here.

Until now the cost of labelling came from published speeds. A short step measures the start of a model
too, so a teacher whose step labelled under a quarter of an hour of audio is marked as too short to trust.
"""
from __future__ import annotations

import argparse
import json
import os
from pathlib import Path

TRAIN_ROOT = Path(os.environ.get("TRAIN_ROOT", Path.home() / ".openramble/voice/train"))
PART3_HOURS = {"ru": 8002, "en": 4701, "he": 5657}      # fetch/lock.json: YODAS-Granary Russian and English, the Knesset
TOO_SHORT_HOURS = 0.25


def speeds(results: Path) -> dict:
    """{teacher: {"hours", "seconds", "labelled_hours_per_hour", "steps"}} over every label step in the results."""
    found: dict[str, dict] = {}
    for path in sorted(results.glob("*.json")):
        record = json.loads(path.read_text())
        for source, label in (record.get("labels") or {}).items():
            if not label.get("seconds") or not label.get("audio_hours"):
                continue                                   # a stand-in source, or a step that did not finish
            entry = found.setdefault(label["teacher"], {"hours": 0.0, "seconds": 0.0, "steps": []})
            entry["hours"] += label["audio_hours"]
            entry["seconds"] += label["seconds"]
            entry["steps"].append(f"{record['name']}: {source}")
    for entry in found.values():
        entry["labelled_hours_per_hour"] = entry["hours"] / entry["seconds"] * 3600
        entry["too_short_to_trust"] = entry["hours"] < TOO_SHORT_HOURS
    return found


def plan(found: dict, price: float, budget: float) -> dict:
    """Part 3's labelling at the measured speeds, and the cut that keeps it inside the budget."""
    rows, missing = {}, []
    for teacher, hours in PART3_HOURS.items():
        if teacher not in found:
            missing.append(teacher)
            continue
        card_hours = hours / found[teacher]["labelled_hours_per_hour"]
        rows[teacher] = {"hours_to_label": hours, "card_hours": round(card_hours, 2), "usd": round(card_hours * price, 2)}
    total = sum(row["usd"] for row in rows.values())
    out = {"teachers": rows, "usd": round(total, 2), "budget_usd": budget, "within_budget": total <= budget, "not_measured": missing}
    if total > budget:
        keep = budget / total
        out["cut"] = {"keep_share": round(keep, 3), "hours_to_label": {teacher: round(row["hours_to_label"] * keep) for teacher, row in rows.items()},
                      "rule": "every teacher's hours are cut by the same share, so the labelling fits its budget"}
    return out


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--results", type=Path, default=TRAIN_ROOT / "server" / "trials")
    parser.add_argument("--probe", type=Path, default=TRAIN_ROOT / "server" / "probe.json")
    parser.add_argument("--price", type=float, default=None, help="USD per card hour (default: the probe report's)")
    parser.add_argument("--budget", type=float, default=105.0)
    args = parser.parse_args()
    report = json.loads(args.probe.read_text()) if args.probe.exists() else {}
    price = args.price or report.get("usd_per_hour") or 2.5
    found = speeds(args.results)
    report["labelling"] = {"usd_per_hour": price, "measured": found, "part3": plan(found, price, args.budget)}
    args.probe.write_text(json.dumps(report, indent=1) + "\n")
    for teacher, entry in found.items():
        print(f"{teacher}: {entry['labelled_hours_per_hour']:.0f} labelled hours per paid hour ({entry['hours']:.2f} h in {entry['seconds']:.0f} s)"
              + (", too short to trust" if entry["too_short_to_trust"] else ""))
    part3 = report["labelling"]["part3"]
    print(f"part 3's labelling at these speeds: {part3['usd']:.2f} USD of {part3['budget_usd']:g}"
          + (f"; cut to {part3['cut']['keep_share'] * 100:.0f}% of the hours" if "cut" in part3 else "")
          + (f"; not measured: {', '.join(part3['not_measured'])}" if part3["not_measured"] else ""))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
