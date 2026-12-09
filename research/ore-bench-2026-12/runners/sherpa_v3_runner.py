#!/usr/bin/env python3
"""sherpa-onnx base Parakeet v3 int8 runner for the ORE Evaluation Board."""
from __future__ import annotations

import argparse
import json
import sys
import time
from pathlib import Path

import numpy as np
import sherpa_onnx
import soundfile as sf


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
    ap.add_argument("--provider", default="cpu", choices=["cpu", "coreml"])
    ap.add_argument("--threads", type=int, default=4)
    ap.add_argument("--idle-ms", type=int, default=0)
    ap.add_argument("manifest", type=Path)
    ap.add_argument("out", type=Path)
    args = ap.parse_args()

    rows = [json.loads(line) for line in args.manifest.read_text().splitlines() if line.strip()]
    t0 = time.perf_counter()
    recognizer = sherpa_onnx.OfflineRecognizer.from_transducer(
        encoder=str(args.model_dir / "encoder.int8.onnx"),
        decoder=str(args.model_dir / "decoder.int8.onnx"),
        joiner=str(args.model_dir / "joiner.int8.onnx"),
        tokens=str(args.model_dir / "tokens.txt"),
        model_type="nemo_transducer",
        decoding_method="greedy_search",
        num_threads=args.threads,
        provider=args.provider,
    )
    load_s = time.perf_counter() - t0
    print(f"load_seconds {load_s:.3f}", file=sys.stderr, flush=True)

    with args.out.open("w") as out:
        out.write(json.dumps({
            "id": "__load__", "load_seconds": load_s,
            "runner": f"sherpa-onnx {sherpa_onnx.__version__}",
            "provider": args.provider, "threads": args.threads,
        }) + "\n")
        out.flush()
        for idx, row in enumerate(rows):
            samples = read_wav(row["path"])
            if idx > 0 and args.idle_ms > 0:
                time.sleep(args.idle_ms / 1000.0)
            s0 = time.perf_counter()
            stream = recognizer.create_stream()
            stream.accept_waveform(16000, samples)
            recognizer.decode_stream(stream)
            text = stream.result.text.strip()
            wall = time.perf_counter() - s0
            out.write(json.dumps({
                "id": row["id"], "text": text,
                "audio_seconds": len(samples) / 16000.0, "wall_seconds": wall,
            }, ensure_ascii=False) + "\n")
            out.flush()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
