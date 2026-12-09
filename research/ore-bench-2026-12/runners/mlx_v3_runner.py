#!/usr/bin/env python3
"""parakeet-mlx base Parakeet v3 GPU runner for the ORE Evaluation Board."""
from __future__ import annotations

import argparse
import json
import sys
import time
from pathlib import Path

import mlx.core as mx
import numpy as np
import parakeet_mlx.parakeet as parakeet_module
import soundfile as sf
from mlx.utils import tree_flatten, tree_unflatten
from parakeet_mlx.utils import from_config


def read_wav(path: str) -> np.ndarray:
    samples, sr = sf.read(path, dtype="float32", always_2d=False)
    if samples.ndim > 1:
        samples = samples.mean(axis=1)
    if sr != 16000:
        raise SystemExit(f"{path}: expected 16000 Hz, got {sr}")
    return np.ascontiguousarray(samples, dtype=np.float32)


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--model-dir", type=Path, required=True)
    ap.add_argument("--dtype", default="bfloat16", choices=["bfloat16", "float16", "float32"])
    ap.add_argument("--idle-ms", type=int, default=0)
    ap.add_argument("manifest", type=Path)
    ap.add_argument("out", type=Path)
    args = ap.parse_args()

    dtype = getattr(mx, args.dtype)
    rows = [json.loads(line) for line in args.manifest.read_text().splitlines() if line.strip()]
    preloaded: dict[str, mx.array] = {}
    parakeet_module.load_audio = lambda path, sample_rate, dt: preloaded[str(path)]

    t0 = time.perf_counter()
    model = from_config(json.loads((args.model_dir / "config.json").read_text()))
    model.load_weights(str(args.model_dir / "model.safetensors"))
    weights = [(k, v.astype(dtype)) for k, v in tree_flatten(model.parameters())]
    model.update(tree_unflatten(weights))
    mx.eval(model.parameters())
    load_s = time.perf_counter() - t0
    print(f"load_seconds {load_s:.3f}", file=sys.stderr, flush=True)

    with args.out.open("w") as out:
        out.write(json.dumps({
            "id": "__load__", "load_seconds": load_s,
            "runner": f"parakeet-mlx, mlx {mx.__version__}",
            "dtype": args.dtype, "device": str(mx.default_device()),
        }) + "\n")
        out.flush()
        for idx, row in enumerate(rows):
            samples = read_wav(row["path"])
            preloaded[row["path"]] = mx.array(samples)
            mx.eval(preloaded[row["path"]])
            if idx > 0 and args.idle_ms > 0:
                time.sleep(args.idle_ms / 1000.0)
            s0 = time.perf_counter()
            result = model.transcribe(row["path"], dtype=dtype)
            wall = time.perf_counter() - s0
            del preloaded[row["path"]]
            out.write(json.dumps({
                "id": row["id"], "text": result.text.strip(),
                "audio_seconds": len(samples) / 16000.0, "wall_seconds": wall,
            }, ensure_ascii=False) + "\n")
            out.flush()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
