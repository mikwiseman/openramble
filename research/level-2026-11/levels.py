#!/usr/bin/env python3
"""The level of every test clip, measured the way the app measures it.

    python3 levels.py <manifest.json> [<manifest.json> ...] [--key fleurs] [--out levels.json]

A manifest is a JSON list of {"id", "path", ...}, or a dict of such lists, of
which `--key` picks one. For each clip: the whole clip's RMS, and the envelope
the planner already computes (`LoudnessEnvelope`: RMS of 20 ms frames after a
100 Hz high-pass), summarized as its floor (10th percentile), the share of
frames 6 dB above that floor, and the power mean of those frames, which is
what `SpeechLevel` calls the speech level. All in dBFS.
"""
from __future__ import annotations

import argparse
import json
from pathlib import Path

import numpy as np
import soundfile as sf
from scipy.signal import lfilter

FRAME = 320
# LoudnessEnvelope's biquad: second-order Butterworth high-pass at 100 Hz, 16 kHz.
B = [0.9726139, -2 * 0.9726139, 0.9726139]
A = [1.0, -1.9444777, 0.945978]


def db(x: float) -> float:
    return 20 * np.log10(max(x, 1e-12))


def envelope(samples: np.ndarray) -> np.ndarray:
    high = lfilter(B, A, samples.astype(np.float64))
    frames = int(np.ceil(len(high) / FRAME))
    padded = np.zeros(frames * FRAME)
    padded[: len(high)] = high ** 2
    counts = np.full(frames, FRAME, dtype=np.float64)
    if len(high) % FRAME:
        counts[-1] = len(high) % FRAME
    return np.sqrt(padded.reshape(frames, FRAME).sum(axis=1) / counts)


def measure(samples: np.ndarray) -> dict:
    env = envelope(samples)
    floor = max(float(np.percentile(env, 10, method="lower")), 1e-4)
    voiced = env > 2 * floor
    speech = float(np.sqrt(np.mean(env[voiced] ** 2))) if voiced.any() else 0.0
    return {
        "seconds": len(samples) / 16000,
        "rms": db(float(np.sqrt(np.mean(samples.astype(np.float64) ** 2)))),
        "peak": db(float(np.max(np.abs(samples)))),
        "floor": db(floor),
        "p95": db(float(np.percentile(env, 95))),
        "voiced_share": float(voiced.mean()),
        "speech": db(speech),
    }


def rows(spec: Path, key: str | None) -> list[dict]:
    data = json.loads(spec.read_text())
    if isinstance(data, dict):
        data = data[key]
    return data


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("manifests", type=Path, nargs="+")
    parser.add_argument("--key", default=None)
    parser.add_argument("--out", type=Path, default=None)
    args = parser.parse_args()
    result = {}
    for manifest in args.manifests:
        for clip in rows(manifest, args.key):
            samples, rate = sf.read(clip["path"], dtype="float32")
            assert rate == 16000 and samples.ndim == 1, clip["path"]
            result[clip["id"]] = {"language": clip.get("language"), **measure(samples)}
    groups: dict[str, list[dict]] = {}
    for key, entry in result.items():
        groups.setdefault(entry["language"] or "-", []).append(entry)
    for language, entries in sorted(groups.items()):
        print(f"{language}: {len(entries)} clips")
        for field in ("rms", "speech", "floor", "p95", "voiced_share"):
            values = np.array([e[field] for e in entries])
            q = np.percentile(values, [0, 5, 25, 50, 75, 95, 100])
            print(f"  {field:12s} " + " ".join(f"{v:7.2f}" for v in q))
    if args.out:
        args.out.write_text(json.dumps(result, indent=1) + "\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
