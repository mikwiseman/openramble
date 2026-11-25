#!/usr/bin/env python3
"""Step 7: weights after training -> GGUF -> Q4_K_M -> the engine, and the same weights in PyTorch.

    $TRAIN_PY step7_export.py --weights $TRAIN_ROOT/out/train/full-mps/weights.pt --name after-training

Writes, under $TRAIN_ROOT/out/step7/<name>/:
    hf/                       the Hugging Face folder the fork's converter reads
    parakeet-ultra/*.gguf     full precision
    q4km/*.gguf               what would ship
    pytorch.jsonl             20 check clips recognized by PyTorch with these weights
    asr-bench-f32.jsonl       the same clips through asr-bench, full-precision file
    asr-bench-q4km.jsonl      the same clips through asr-bench, 4-bit file

Then compare (see README.md): PyTorch against the full-precision file must agree;
the 4-bit file differs from both only by what 4-bit weights do.
"""
from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

import torch

import gguf_diff
import ultra
from train import split_clips

SHIPPED = ultra.ROOT / "shipped-link" / "parakeet-ultra-Q4_K_M.gguf"


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--weights", type=Path, required=True)
    parser.add_argument("--name", default="after-training")
    parser.add_argument("--clips", type=int, default=20)
    parser.add_argument("--bake-fake-quant", action="store_true", help="write the engine's 8-bit rows into the weights first (step 8)")
    args = parser.parse_args()
    ultra.setup_torch()
    ultra.quiet_nemo()
    model, _ = ultra.load_ultra()
    result = model.load_state_dict(torch.load(args.weights, map_location="cpu", weights_only=True), strict=False)
    print(f"trained weights loaded; missing {sorted(result.missing_keys)}, unexpected {sorted(result.unexpected_keys)}")
    if args.bake_fake_quant:
        import fake_quant

        fake_quant.attach(model)["bake"]()
    model.eval()
    out = ultra.ROOT / "out" / "step7" / args.name
    paths = ultra.export_all(model, out, dtype="float32")

    _, check = split_clips()
    half = args.clips // 2
    clips = check[:half] + check[25 : 25 + half]
    ids = out / "clips.txt"
    ids.write_text("\n".join(c["id"] for c in clips) + "\n")
    with (out / "pytorch.jsonl").open("w") as sink, torch.no_grad():
        for clip in clips:
            feats, feat_len = ultra.features(model, [ultra.load_wav(clip["path"])])
            encoded, encoded_len = ultra.encode(model, feats, feat_len, masking="kestrel")
            tokens = ultra.greedy_tdt(model, encoded[0, : int(encoded_len[0])], "global")
            sink.write(json.dumps({"id": clip["id"], "language": clip["language"], "text": ultra.text_of(model, tokens)},
                                  ensure_ascii=False) + "\n")
    here = Path(__file__).resolve().parent
    for label, folder in (("f32", Path(paths["f32"]).parent), ("q4km", Path(paths["q4km"]).parent)):
        ultra.run([sys.executable, here / "engine_run.py", "asr-bench", "--model-dir", folder, "--ids", ids,
                   "--out", out / f"asr-bench-{label}.jsonl"], stdout=open(out / f"asr-bench-{label}.log", "w"))

    against = gguf_diff.compare(gguf_diff.describe(Path(paths["q4km"])), gguf_diff.describe(SHIPPED))
    tensors = against["tensors"]
    speech_head = [name for name in tensors["bytes_differ"] if name.startswith("vad.")]
    summary = {"weights": str(args.weights), "paths": paths, "clips": len(clips),
               "against_shipped": {"tensors": tensors["a"], "identical": tensors["identical"], "bytes_differ": len(tensors["bytes_differ"]),
                                   "type_or_shape_differs": tensors["type_or_shape_differs"],
                                   "speech_head_tensors_changed": speech_head,
                                   "metadata_differs": sorted(against["fields"]["different"]),
                                   "metadata_only_shipped": against["fields"]["only_in_b"]},
               "sizes": {k: Path(v).stat().st_size for k, v in paths.items() if k in ("f32", "q4km")}}
    print(json.dumps(summary, indent=1))
    (here / "results" / f"step7_{args.name}.json").write_text(json.dumps(summary, indent=1) + "\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
