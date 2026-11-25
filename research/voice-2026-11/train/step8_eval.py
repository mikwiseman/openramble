#!/usr/bin/env python3
"""Step 8, the small test: what the engine's 8-bit format costs, made from full-precision weights.

Ledger E1 measured the format on rows rebuilt from the 4-bit file and could not try
the full-precision weights ("No such copy of Parakeet Ultra is on this Mac"). Here
the same rounding is applied to Ultra's own weights in PyTorch (fake_quant.py), with
no training, and the frozen FLEURS clips are recognized four ways:

    full        full-precision weights and activations
    rows        the ten matrices per block as 8-bit rows, one scale per row
    rows+256    and their inputs as 8-bit, one scale per frame per 256 columns (the accurate kernel)
    rows+frame  and their inputs as 8-bit, one scale per frame (the fast kernel)

    $TRAIN_PY step8_eval.py --device mps [--suite fleurs_full]
    uv run --quiet --with jiwer==4.0.0 python score.py wer ...   (see README.md)
"""
from __future__ import annotations

import argparse
import json
import time
from pathlib import Path

import torch

import fake_quant
import ultra

VARIANTS = [("full", False, None), ("rows", True, None), ("rows+256", True, "256"), ("rows+frame", True, "frame")]


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--device", default="mps", choices=["cpu", "mps", "cuda"])
    parser.add_argument("--suite", default="fleurs")
    parser.add_argument("--limit", type=int, default=0)
    parser.add_argument("--per-language", type=int, default=0, help="only the first N clips of each language")
    args = parser.parse_args()
    ultra.setup_torch()
    ultra.quiet_nemo()
    model, _ = ultra.load_ultra()
    model.eval()
    device = torch.device(args.device)
    model.encoder.to(device)
    clips = ultra.scorecard_inputs(args.suite)
    if args.limit:
        clips = clips[: args.limit]
    if args.per_language:
        clips = [c for language in ("en", "ru") for c in [x for x in clips if x["language"] == language][: args.per_language]]
    out = ultra.ROOT / "out" / "step8"
    out.mkdir(parents=True, exist_ok=True)
    summary = {"suite": args.suite, "clips": len(clips), "weights": fake_quant.describe(model),
               "values_in_8_bit_rows": sum(m.weight.numel() for _, m in fake_quant.engine_modules(model)),
               "values_in_model": sum(p.numel() for p in model.parameters())}
    print(json.dumps(summary, indent=1))
    for name, rows, activations in VARIANTS:
        handle = fake_quant.attach(model, activations=activations) if rows else None
        started = time.perf_counter()
        with (out / f"{args.suite}-{name}.jsonl").open("w") as sink, torch.no_grad():
            for clip in clips:
                feats, feat_len = ultra.features(model, [ultra.load_wav(clip["path"])], device)
                encoded, encoded_len = ultra.encode(model, feats, feat_len, masking="kestrel")
                tokens = ultra.greedy_tdt(model, encoded[0, : int(encoded_len[0])].to("cpu"), "global")
                sink.write(json.dumps({"id": clip["id"], "language": clip["language"], "text": ultra.text_of(model, tokens)},
                                      ensure_ascii=False) + "\n")
        if handle:
            handle["detach"]()
        print(f"{name}: {len(clips)} clips in {time.perf_counter() - started:.0f} s", flush=True)
    (Path(__file__).resolve().parent / "results" / f"step8_format_{args.suite}.json").write_text(json.dumps(summary, indent=1) + "\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
