#!/usr/bin/env python3
"""Parakeet Ultra's published weights at full precision in PyTorch, decoded as fluid_pro.py decodes.

The app ships Ultra as a 4-bit file. A vendor that measures "Parakeet Ultra" measures the
published weights, so a gap between its number and ours can be the 4-bit file and not the test.
This runs the published file (the one train/fetch.py pins) through the same greedy loop as
fluid_pro.py, with nothing of the app around it.

    source ../train/env.sh
    $TRAIN_PY ultra_full.py --sets svq_background_speech_sample_en

Writes ~/.openramble/voice/teachers/out/parakeet-ultra-full/<set>.jsonl and runs.json.
"""
from __future__ import annotations

import fluid_pro  # puts ../train on the path
import ultra


def load(device: str):
    model, report = ultra.load_ultra(attach_vad_head=False)   # the speech head only cuts audio over 30 seconds
    model.preprocessor.to("cpu")
    model.encoder.to(device)
    model.decoder.to(device)
    model.joint.to(device)
    return model, {key: report[key] for key in ("loaded", "missing", "unexpected", "shape_mismatches")}


if __name__ == "__main__":
    fluid_pro.NAME = "parakeet-ultra-full"
    fluid_pro.WEIGHTS = ultra.fetch.ultra_dir() / "model.safetensors"
    fluid_pro.load = load
    raise SystemExit(fluid_pro.main())
