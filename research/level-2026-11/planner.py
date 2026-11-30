#!/usr/bin/env python3
"""What the file planner keeps of a long recording, at a given lowest floor.

    python3 planner.py <file.wav> [--lowest 1e-4] [--reference-json inputs.json --id mixed-60s]

A port of the gate of `PiecePlan` (FileAudioChunks.swift; apps/cli/src/plan.rs):
the floor of each second is the 10th-percentile frame of the minute around it,
never below `lowest`; a frame 6 dB above it is voiced; voiced frames under 2 s
apart form an island, an island with under 0.1 s of voiced frames is a click,
and each kept island gets 1 s on either side. Prints the seconds the planner
leaves out, and which stretches of 0.5 s or more are left out.
"""
from __future__ import annotations

import argparse

import numpy as np
import soundfile as sf

from levels import envelope

S = 50


def regions(env: np.ndarray, lowest: float) -> list[tuple[int, int]]:
    near = 60 * S
    islands: list[list[int]] = []
    threshold = 0.0
    for frame in range(len(env)):
        if frame == 0 or frame % S == 0:
            centre = (frame // S) * S + S // 2
            window = np.sort(env[max(0, centre - near // 2): min(centre + near // 2, len(env))])
            threshold = max(window[len(window) // 10], lowest) * 2
        if env[frame] <= threshold:
            continue
        if islands and frame - islands[-1][1] < 2 * S:
            islands[-1][1] = frame + 1
            islands[-1][2] += 1
        else:
            islands.append([frame, frame + 1, 1])
    out: list[tuple[int, int]] = []
    for start, end, voiced in islands:
        if voiced < S // 10:
            continue
        a, b = max(start - S, 0), min(end + S, len(env))
        if out and a <= out[-1][1]:
            out[-1] = (out[-1][0], max(out[-1][1], b))
        else:
            out.append((a, b))
    return out


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("wav")
    parser.add_argument("--lowest", type=float, default=1e-4)
    args = parser.parse_args()
    samples, _ = sf.read(args.wav, dtype="float32")
    env = envelope(samples.astype(np.float64))
    kept = regions(env, args.lowest)
    covered = sum(b - a for a, b in kept)
    print(f"{len(env) / S:.1f} s, kept {covered / S:.1f} s in {len(kept)} regions, left out {(len(env) - covered) / S:.1f} s")
    previous = 0
    for a, b in kept + [(len(env), len(env))]:
        if a - previous >= S // 2:
            print(f"  left out {previous / S:7.2f}-{a / S:7.2f} s")
        previous = b
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
