#!/usr/bin/env python3
"""What labelling 10,000 hours costs on a rented H100 at 2.50 USD an hour, per teacher.

Published GPU speeds come from notes/compute.md (times real time). They are H200
figures from the Open ASR Leaderboard; the one model measured on both cards there,
Parakeet 0.6B, ran at 4,693x on an H100 and 6,322x on an H200, so H100 = 0.74 x H200.
A teacher without a published figure is scaled from the nearest published model
of the same kind by the ratio of the two speeds measured on this Mac:

    H100(model) = H100(reference) x Mac speed(model) / Mac speed(reference)

Mac speeds are the FLEURS sets, eight clips per call on the graphics chip, so they
compare like with like. The result is a rough figure, good to about two times.

    python3 cost.py
"""
from __future__ import annotations

import json

from common import RESULTS

PRICE = 2.50
HOURS = 10_000
H100_PER_H200 = 4693 / 6322
H200 = {  # times real time, short-form, notes/compute.md section 3
    "whisper-large-v3": 471, "whisper-large-v3-turbo": 809, "canary-1b-v2": 1854,
    "canary-qwen-2.5b": 882, "qwen3-asr-1.7b": 836, "parakeet": 6322,
}
# model: (reference with a published speed, Mac model whose speed stands for the reference)
SCALED = {
    "gigaam-v3-rnnt": ("parakeet", "hebrew-parakeet"),
    "gigaam-v3-e2e-rnnt": ("parakeet", "hebrew-parakeet"),
    "fluid-speech-pro": ("parakeet", None),  # the same network as Parakeet v3 in the Transformers file
    "hebrew-parakeet": ("parakeet", None),
    "thewhisper-large-v3-turbo": ("whisper-large-v3-turbo", None),  # the same network as turbo
    "cohere-transcribe": ("canary-qwen-2.5b", "canary-qwen-2.5b"),
    "voxtral-mini-4b-realtime": ("qwen3-asr-1.7b", "qwen3-asr-1.7b"),
}


def mac_speed(model: str) -> float | None:
    """Times real time on this Mac over the FLEURS sets the model ran."""
    path = RESULTS / f"{model}.json"
    if not path.exists():
        return None
    sets = json.loads(path.read_text())["sets"]
    runs = [sets[s] for s in ("en_fleurs", "ru_fleurs", "he_fleurs") if s in sets and sets[s].get("compute_seconds")]
    if not runs:
        return None
    return sum(r["audio_seconds"] for r in runs) / sum(r["compute_seconds"] for r in runs)


def h100(model: str) -> tuple[float | None, str]:
    if model in H200:
        return H200[model] * H100_PER_H200, "published"
    reference, stand_in = SCALED[model]
    base = H200[reference] * H100_PER_H200
    if stand_in is None:
        return base, f"same network as {reference}"
    mine, theirs = mac_speed(model), mac_speed(stand_in)
    if not mine or not theirs:
        return None, "not measured"
    return base * mine / theirs, f"scaled from {reference} by Mac speeds"


def main() -> None:
    rows = {}
    for model in list(H200)[:-1] + list(SCALED):
        speed, how = h100(model)
        if speed is None:
            rows[model] = {"how": how}
            continue
        gpu_hours = HOURS / speed
        rows[model] = {"h100_times_real_time": round(speed), "how": how, "mac_times_real_time": mac_speed(model),
                       "gpu_hours_10k": round(gpu_hours, 1), "usd_10k": round(gpu_hours * PRICE, 2),
                       "usd_10k_with_25pct_overhead": round(gpu_hours * PRICE * 1.25, 2)}
        print(f"{model:28s} H100 {speed:6.0f}x  {gpu_hours:6.1f} GPU-h  {gpu_hours * PRICE:7.2f} USD  ({how})")
    (RESULTS / "cost.json").write_text(json.dumps(rows, indent=1) + "\n")


if __name__ == "__main__":
    main()
