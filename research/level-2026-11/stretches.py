#!/usr/bin/env python3
"""Stretches between pauses, and the gains that bring them to one level.

The prototype of `StretchLevels` in LocalASR, on the same 20 ms envelope:

- A frame is voiced when it stands 6 dB above the floor of the piece (its
  10th-percentile frame, never under -100 dBFS), as the planner decides.
- A stretch is a run of voiced frames that no pause of `pause` seconds or more
  interrupts, holding at least `least` seconds of voiced frames. Shorter runs
  (a breath, a click) are not stretches and only ride the gain around them.
- A stretch's level is the power mean of its voiced frames.
- A stretch more than `spread` dB under the loudest one is raised to it, by
  at most `cap` dB. Within `spread`, nothing changes.
- The gain holds over each stretch and slides linearly across each pause.

    python3 stretches.py survey <manifest.json> [--key fleurs_full]   share of clips each setting touches
"""
from __future__ import annotations

import argparse
import itertools
import json
from pathlib import Path

import numpy as np
import soundfile as sf

from levels import FRAME, envelope

LOWEST = 1e-5


def stretches(env: np.ndarray, pause: float, least: float) -> list[tuple[int, int, float]]:
    """(first frame, end frame, level) of each stretch, in order."""
    floor = max(float(np.sort(env)[len(env) // 10]), LOWEST)
    voiced = env > 2 * floor
    pause_frames = max(1, int(round(pause * 50)))
    least_frames = max(1, int(round(least * 50)))
    runs: list[list[int]] = []  # [start, end, voiced count]
    for frame in np.flatnonzero(voiced):
        if runs and frame - runs[-1][1] < pause_frames:
            runs[-1][1] = frame + 1
            runs[-1][2] += 1
        else:
            runs.append([frame, frame + 1, 1])
    out = []
    for start, end, count in runs:
        if count < least_frames:
            continue
        part = env[start:end]
        level = float(np.sqrt(np.mean(part[part > 2 * floor] ** 2)))
        out.append((start, end, level))
    return out


def gains(found: list[tuple[int, int, float]], spread: float, cap: float) -> list[float]:
    if not found:
        return []
    loudest = max(level for _, _, level in found)
    ratio, most = 10 ** (spread / 20), 10 ** (cap / 20)
    return [1.0 if loudest / level <= ratio else min(loudest / level, most) for _, _, level in found]


def curve(samples: int, found: list[tuple[int, int, float]], gain: list[float]) -> np.ndarray | None:
    """The gain of every sample, or None when every gain is one."""
    if all(g == 1.0 for g in gain):
        return None
    out = np.empty(samples)
    first_start = found[0][0] * FRAME
    out[: min(first_start, samples)] = gain[0]
    for index, (start, end, _) in enumerate(found):
        a, b = start * FRAME, min(end * FRAME, samples)
        out[a:b] = gain[index]
        if index + 1 < len(found):
            c = min(found[index + 1][0] * FRAME, samples)
            if c > b:
                out[b:c] = np.linspace(gain[index], gain[index + 1], c - b + 2)[1:-1]
    last_end = min(found[-1][1] * FRAME, samples)
    out[last_end:] = gain[-1]
    return out


def level(samples: np.ndarray, pause: float, least: float, spread: float, cap: float) -> np.ndarray:
    found = stretches(envelope(samples), pause, least)
    shape = curve(len(samples), found, gains(found, spread, cap))
    return samples if shape is None else samples * shape


def survey(args) -> None:
    data = json.loads(args.manifest.read_text())
    clips = data[args.key] if isinstance(data, dict) else data
    envs = []
    for clip in clips:
        samples, _ = sf.read(clip["path"], dtype="float32")
        envs.append((clip.get("language"), envelope(samples.astype(np.float64))))
    for pause, least, spread in itertools.product((0.2, 0.3, 0.5), (0.5, 0.75, 1.0, 1.5), (6, 10)):
        touched = {}
        for language, env in envs:
            found = stretches(env, pause, least)
            hit = any(g != 1.0 for g in gains(found, spread, 40))
            touched.setdefault(language, [0, 0])
            touched[language][0] += hit
            touched[language][1] += 1
        print(f"pause {pause:4.2f} least {least:3.1f} spread {spread:2d}: "
              + "  ".join(f"{k} {v[0]}/{v[1]}" for k, v in touched.items()))


def main() -> int:
    parser = argparse.ArgumentParser()
    sub = parser.add_subparsers(dest="command", required=True)
    s = sub.add_parser("survey")
    s.add_argument("manifest", type=Path)
    s.add_argument("--key", default=None)
    args = parser.parse_args()
    survey(args)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
