#!/usr/bin/env python3
"""Step 3: recognize the 200 frozen FLEURS clips with the PyTorch model.

One clip at a time (no padding between clips), greedy TDT. Four transcripts per clip:

    nemo        NeMo's own subsampler masks, NeMo's own decoder (greedy_batch from the v3 config)
    per_frame   NeMo's masks, this folder's greedy loop with NeMo's per-frame symbol cap
    global      NeMo's masks, the loop with kestrel's global symbol budget
    kestrel     kestrel's subsampler masks and kestrel's global budget: what the shipped file is told to do

    $TRAIN_PY step3_parity.py --device cpu
    $TRAIN_PY step3_parity.py --device mps

Writes one JSON line per clip to $TRAIN_ROOT/out/step3/pytorch-<device>.jsonl. Score with score.py.
"""
from __future__ import annotations

import argparse
import json
import time
from pathlib import Path

import torch

import ultra


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--device", default="cpu", choices=["cpu", "mps"])
    parser.add_argument("--limit", type=int, default=0)
    parser.add_argument("--suite", default="fleurs")
    parser.add_argument("--weights", default=None, help="a state_dict saved by step5_train.py; default is Ultra itself")
    parser.add_argument("--out", type=Path, default=None)
    args = parser.parse_args()

    ultra.setup_torch()
    ultra.quiet_nemo()
    model, _ = ultra.load_ultra()
    if args.weights:
        missing = model.load_state_dict(torch.load(args.weights, map_location="cpu", weights_only=True), strict=False)
        print(f"loaded {args.weights}: {missing}")
    model.eval()
    device = torch.device(args.device)
    model.encoder.to(device)

    clips = ultra.scorecard_inputs(args.suite)
    if args.limit:
        clips = clips[: args.limit]
    out = args.out or ultra.ROOT / "out" / "step3" / f"pytorch-{args.device}.jsonl"
    out.parent.mkdir(parents=True, exist_ok=True)

    audio_seconds = encoder_seconds = 0.0
    started = time.perf_counter()
    with out.open("w") as sink, torch.no_grad():
        for index, clip in enumerate(clips):
            wave = ultra.load_wav(clip["path"])
            feats, feat_len = ultra.features(model, [wave], device)
            t0 = time.perf_counter()
            encoded, encoded_len = ultra.encode(model, feats, feat_len, masking="nemo")
            encoded = encoded.to("cpu")
            encoder_seconds += time.perf_counter() - t0
            kestrel, kestrel_len = ultra.encode(model, feats, feat_len, masking="kestrel")
            kestrel = kestrel.to("cpu")
            valid = int(encoded_len[0])
            assert int(kestrel_len[0]) == valid
            frames = encoded[0, :valid]
            row = {
                "id": clip["id"], "language": clip["language"], "samples": len(wave),
                "mel_valid_frames": int(feat_len[0]), "encoder_frames": int(encoded.shape[1]), "encoder_valid": valid,
                "masking_max_abs_diff": float((kestrel[0, :valid] - frames).abs().max()),
                "nemo": ultra.nemo_decode(model, encoded, encoded_len.to("cpu"))[0],
                "per_frame": ultra.text_of(model, ultra.greedy_tdt(model, frames, "per_frame")),
                "global": ultra.text_of(model, ultra.greedy_tdt(model, frames, "global")),
                "kestrel": ultra.text_of(model, ultra.greedy_tdt(model, kestrel[0, :valid], "global")),
            }
            audio_seconds += len(wave) / ultra.SAMPLE_RATE
            sink.write(json.dumps(row, ensure_ascii=False) + "\n")
            sink.flush()
            if (index + 1) % 25 == 0:
                print(f"{index + 1}/{len(clips)} clips, {time.perf_counter() - started:.0f} s", flush=True)
    wall = time.perf_counter() - started
    summary = {"device": args.device, "clips": len(clips), "audio_seconds": audio_seconds, "wall_seconds": wall,
               "encoder_seconds_one_pass": encoder_seconds,
               "encoder_real_time_factor": audio_seconds / encoder_seconds if encoder_seconds else None,
               "peak_rss_bytes": ultra.peak_rss_bytes(), **ultra.mps_bytes(), "out": str(out)}
    print(json.dumps(summary, indent=2))
    out.with_suffix(".summary.json").write_text(json.dumps(summary, indent=2) + "\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
