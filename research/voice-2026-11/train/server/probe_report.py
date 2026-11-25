#!/usr/bin/env python3
"""probe.sh's report: training speed and memory per batch size, and what money part 3 would cost.

    $TRAIN_PY server/probe_report.py --runs $TRAIN_ROOT/server/probe-runs.jsonl --out $TRAIN_ROOT/server/probe.json
                                     [--loader loader-speed.json] [--price USD_PER_HOUR]

--runs holds one line per train.py run probe.sh made: {"kind", "name", "batch_seconds", "minutes",
"exit", "log", "folder"}, where kind is speed, checkpoint or resume; each folder holds train.py's
summary.json and log.jsonl. Only the speed runs count for the verdict.

Two speeds per run. train.py's own (`audio_hours_per_hour`) times each step from its first
computation to the optimizer's end, so it leaves out any wait for the next batch. The
end-to-end one is all the audio the run trained over its --max-minutes, warm-up included: what
the bill sees. The verdict uses the end-to-end speed when there is one. --loader embeds the
loader's own speed (data.loader), for telling a slow loader from a slow card. The price defaults to Hyperstack's list
price for the card's name (TRAINING.md and notes/compute.md, 25 November 2026), or
$GPU_USD_PER_HOUR.

The stop rule of money part 1 (TRAINING.md): "If the speed makes the plan cost more than the
cap, we cut the data." Part 3 trains the combined run for two passes over about 15,000 hours,
30,000 hours of audio, and its 500 USD also pays for labelling those hours (about 30 to 105 USD
at TRAINING.md's 20 to 70 USD per 10,000 hours). So training must cost at most 395 USD.
"""
from __future__ import annotations

import argparse
import json
import os
import subprocess
from pathlib import Path

PRICES = [("H100", "PCIe", 2.50), ("H100", "", 3.20), ("A100", "", 1.35)]   # Hyperstack list, USD per hour
PART3_AUDIO_HOURS = 15_000 * 2
PART3_TRAINING_BUDGET_USD = 500 - 105


def gpu() -> dict:
    try:
        line = subprocess.run(["nvidia-smi", "--query-gpu=name,driver_version,memory.total,compute_cap",
                               "--format=csv,noheader"], capture_output=True, text=True, check=True).stdout.splitlines()[0]
        name, driver, memory, capability = (part.strip() for part in line.split(","))
        return {"name": name, "driver": driver, "memory": memory, "compute_capability": capability}
    except (OSError, subprocess.CalledProcessError, IndexError, ValueError):
        return {"name": None}


def list_price(name: str | None) -> float | None:
    for model, variant, price in PRICES:
        if name and model in name and variant in name:
            return price
    return None


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--runs", type=Path, required=True)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--loader", type=Path, default=None, help="data.loader's speed JSON")
    parser.add_argument("--price", type=float, default=float(os.environ["GPU_USD_PER_HOUR"]) if os.environ.get("GPU_USD_PER_HOUR") else None)
    args = parser.parse_args()
    card = gpu()
    price = args.price if args.price is not None else list_price(card["name"])
    runs = []
    for line in args.runs.read_text().splitlines():
        if not line.strip():
            continue
        run = json.loads(line)
        summary_path = Path(run["folder"]) / "summary.json"
        log = Path(run["log"]).read_text(errors="replace") if Path(run.get("log", "")).is_file() else ""
        entry = {"kind": run.get("kind", "speed"), "name": run["name"], "batch_seconds": run.get("batch_seconds"), "exit": run["exit"],
                 "out_of_memory": "out of memory" in log.lower(), "log": run.get("log")}
        if run["exit"] == 0 and summary_path.exists():
            summary = json.loads(summary_path.read_text())
            speed = summary.get("speed", {})
            hours_per_hour = speed.get("audio_hours_per_wall_hour")
            steps = Path(run["folder"]) / "log.jsonl"
            if run.get("minutes") and steps.exists():
                audio = sum(json.loads(line)["audio_seconds"] for line in steps.read_text().splitlines() if line.strip())
                entry["end_to_end_audio_hours_per_hour"] = audio / 3600 / (run["minutes"] / 60)
            entry |= {"steps_timed": speed.get("steps_timed"),
                      "seconds_per_step_median": speed.get("seconds_per_step_median"),
                      "clips_per_step_mean": speed.get("clips_per_step_mean"),
                      "audio_hours_per_hour": hours_per_hour,
                      "peak_cuda_gb": (summary.get("peak_memory_bytes") or {}).get("cuda", 0) / 1e9,
                      "loss_first_5": summary.get("train_loss_first_5"), "loss_last_5": summary.get("train_loss_last_5")}
            billed = entry.get("end_to_end_audio_hours_per_hour") or hours_per_hour
            if billed and price:
                entry["usd_per_1000_audio_hours"] = round(1000 / billed * price, 2)
                entry["part3_training_usd"] = round(PART3_AUDIO_HOURS / billed * price, 1)
        elif log:
            entry["log_tail"] = log.strip().splitlines()[-5:]
        runs.append(entry)
    billed = lambda run: run.get("end_to_end_audio_hours_per_hour") or run.get("audio_hours_per_hour")
    measured = [run for run in runs if run["kind"] == "speed" and billed(run)]
    best = max(measured, key=billed, default=None)
    verdict = None
    if best and price:
        cost = best["part3_training_usd"]
        verdict = {"best_batch_seconds": best["batch_seconds"], "audio_hours_per_hour": billed(best),
                   "end_to_end": "end_to_end_audio_hours_per_hour" in best,
                   "part3_training_usd": cost, "part3_training_budget_usd": PART3_TRAINING_BUDGET_USD,
                   "within_budget": cost <= PART3_TRAINING_BUDGET_USD,
                   "data_hours_that_fit_in_two_passes": int(PART3_TRAINING_BUDGET_USD / price * billed(best) / 2)}
    loader = json.loads(args.loader.read_text()) if args.loader and args.loader.exists() else None
    report = {"gpu": card, "usd_per_hour": price, "runs": runs, "verdict": verdict, "loader_alone": loader,
              "rule": "part 3 trains 30,000 hours of audio (15,000 h, two passes); its training must cost at most "
                      f"{PART3_TRAINING_BUDGET_USD} USD, or the data is cut to data_hours_that_fit_in_two_passes"}
    args.out.parent.mkdir(parents=True, exist_ok=True)
    args.out.write_text(json.dumps(report, indent=1) + "\n")
    print(json.dumps(report, indent=1))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
