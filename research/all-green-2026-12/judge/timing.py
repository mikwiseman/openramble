#!/usr/bin/env python3
"""Measure warm, whole-recording engine speed on the exact quiet floor recordings."""
from __future__ import annotations

import argparse
import datetime
import json
import math
import os
import subprocess
import sys
import wave
from pathlib import Path

import numpy as np

from judge import group, index_rows, key, load_cohort, margins, save, sha


def parse_time(stdout):
    lines = stdout.strip().splitlines()
    if len(lines) != 3 or "median" not in lines[1] or len(lines[2].split("|")) != 7:
        raise ValueError("Invalid ore-cli time output")
    ms = float(lines[2].split("|")[2])
    if not math.isfinite(ms) or ms <= 0:
        raise ValueError("Invalid duration")
    return ms


def measure(engine, model, path):
    with wave.open(str(path)) as recording:
        if recording.getframerate() != 16000 or recording.getnchannels() != 1:
            raise ValueError("Expected 16 kHz mono")
        # clip_of() truncates the frame count. A fractional frame avoids rounding down.
        duration = (recording.getnframes() + 0.25) / 16000
    env = {k: v for k, v in os.environ.items() if not k.startswith("ORE_")}
    run = subprocess.run([str(engine.resolve()), "time", str(model), str(path), "1", "1", str(duration)],
                         capture_output=True, check=True, text=True, env={**env, "ORE_BEAM": "1"})
    return parse_time(run.stdout)


def evaluate(rows, captures):
    index = index_rows(captures)
    if not rows or set(index) != set(index_rows(rows)):
        raise ValueError("Incomplete speed pair")
    groups, values = {}, []
    for i, row in enumerate(rows):
        result = index[row["id"]]
        ms = [result["candidate"], result["release"]]
        if (result["audio_sha256"] != row["audio_sha256"]
                or not all(math.isfinite(x) and x > 0 for x in ms)):
            raise ValueError("Invalid recording or timing")
        groups.setdefault(group("quiet", row), []).append(i)
        values.append(ms)
    observed = np.asarray(values)
    clusters = list(groups.values())
    # Both sides see exactly the same group multiplicities, even for uneven clusters.
    medians = np.array([np.median(observed[[i for k in draw for i in clusters[k]]], axis=0)
                        for draw in margins.picks(len(clusters))])
    estimate, previous = map(float, np.median(observed, axis=0))
    def interval(x):
        return list(map(float, margins.intervals.interval(list(x))))
    low, high = interval(medians[:, 0] - medians[:, 1])
    return dict(p50_ms=estimate, margin=interval(medians[:, 0]), previous_ms=previous,
                previous_margin=interval(medians[:, 1]), groups=len(groups), clips=len(rows),
                cohort=key([(r["id"], r["audio_sha256"], group("quiet", r)) for r in rows]),
                paired=dict(gap=estimate - previous, margin=[low, high],
                            status="behind" if low > 0 else "first" if high < 0 else "level"))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("root", "floor-root", "engine", "release-engine", "model", "out"):
        parser.add_argument("--" + name, type=Path, required=True)
    args = parser.parse_args()
    os.umask(0o077)
    rows = load_cohort(args.root, "quiet", args.floor_root)
    captures = []
    engines = {"candidate": args.engine, "release": args.release_engine}
    binaries = {**engines, "model": args.model}
    digests = {name: sha(path) for name, path in binaries.items()}
    for index, row in enumerate(rows):
        if sys.platform == "darwin" and (Path.home() / ".openramble/release-window").exists():
            sys.exit("Release in progress. Restart the timing pair on an idle machine.")
        order = list(engines)[::1 if index % 2 == 0 else -1]
        answer = dict(id=row["id"], audio_sha256=row["audio_sha256"], order=order)
        for name in order:
            answer[name] = measure(engines[name], args.model, row["path"])
        if sha(row["path"]) != answer["audio_sha256"]:
            raise ValueError("Recording changed during timing")
        captures.append(answer)
    if digests != {name: sha(path) for name, path in binaries.items()}:
        raise ValueError("Timing binary or weights changed")
    result = dict(evaluate(rows, captures), device=os.uname().machine, platform=sys.platform,
                  scope="warm ore_run, one warmup, alternating AB/BA, one thread, beam 1",
                  sha256=digests, date=datetime.datetime.now(datetime.timezone.utc).isoformat())
    save(args.out / "speed.jsonl", "".join(json.dumps(r) + "\n" for r in captures))
    save(args.out / "speed.json", json.dumps(result, indent=2))
    print(json.dumps(result, indent=2))


if __name__ == "__main__":
    main()
