#!/usr/bin/env python3
"""Copies of test clips with their level changed, written as 32-bit float WAV.

    python3 prep.py <manifest.json> [--key fleurs] --rule level:-30 --out-dir <dir>

Float files carry exactly the samples the app would hand the engine, so a rule
tried here measures the rule and not the rounding of a 16-bit file. Writes
<dir>/manifest.json in engine_run.py's format.

Rules:
    level:X     scale the clip so its speech level (levels.py) is X dBFS
    gain:G      multiply by 10^(G/20)
    raise:T:C   raise a clip whose speech level is under T dBFS to T, by at most
                C dB; a clip without speech is left alone
    quiet:B:T:C raise a clip whose speech level is under B dBFS to T, by at most
                C dB; a clip without speech is left alone
    stretch:P:M:S:C  bring the stretches between pauses to one level (stretches.py)
"""
from __future__ import annotations

import argparse
import json
from pathlib import Path

import numpy as np
import soundfile as sf

import stretches
from levels import envelope, measure

LOWEST = 1e-5  # -100 dBFS: below the rounding of a 16-bit file, so quiet files still measure
MIN_VOICED = 5  # 0.1 s of voiced 20 ms frames, the planner's click rule


def speech_level(samples: np.ndarray) -> float | None:
    """The power mean of the frames 6 dB above the floor (the 10th-percentile
    frame), or None when fewer than MIN_VOICED frames are."""
    env = envelope(samples)
    floor = max(float(np.sort(env)[len(env) // 10]), LOWEST)
    voiced = env[env > 2 * floor]
    if len(voiced) < MIN_VOICED:
        return None
    return float(np.sqrt(np.mean(voiced ** 2)))


def apply(rule: str, samples: np.ndarray) -> np.ndarray:
    name, _, value = rule.partition(":")
    if name == "level":
        speech = measure(samples)["speech"]
        return samples * 10 ** ((float(value) - speech) / 20)
    if name == "gain":
        return samples * 10 ** (float(value) / 20)
    if name == "raise":
        target, cap = (10 ** (float(v) / 20) for v in value.split(":"))
        level = speech_level(samples)
        if level is None or level >= target:
            return samples
        return samples * min(target / level, cap)
    if name == "quiet":
        below, target, cap = (10 ** (float(v) / 20) for v in value.split(":"))
        level = speech_level(samples)
        if level is None or level >= below:
            return samples
        return samples * min(target / level, cap)
    if name == "stretch":
        pause, least, spread, cap = (float(v) for v in value.split(":"))
        return stretches.level(samples, pause, least, spread, cap)
    raise SystemExit(f"unknown rule {rule}")


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("manifest", type=Path)
    parser.add_argument("--key", default=None)
    parser.add_argument("--rule", required=True)
    parser.add_argument("--out-dir", type=Path, required=True)
    args = parser.parse_args()
    data = json.loads(args.manifest.read_text())
    clips = data[args.key] if isinstance(data, dict) else data
    args.out_dir.mkdir(parents=True, exist_ok=True)
    manifest = []
    changed = 0
    for clip in clips:
        samples, rate = sf.read(clip["path"], dtype="float32")
        out = args.out_dir / (clip["id"] + ".wav")
        source = samples.astype(np.float64)
        result = apply(args.rule, source)
        changed += result is not source
        sf.write(str(out), result.astype(np.float32), rate, subtype="FLOAT")
        manifest.append({**clip, "path": str(out)})
    (args.out_dir / "manifest.json").write_text(json.dumps(manifest, ensure_ascii=False, indent=1) + "\n")
    print(f"{len(manifest)} clips in {args.out_dir}, {changed} changed")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
