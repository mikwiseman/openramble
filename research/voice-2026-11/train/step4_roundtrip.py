#!/usr/bin/env python3
"""Step 4: the export path with no training.

Ultra's file -> NeMo model in PyTorch -> written back out -> fork's converter ->
F32 GGUF -> transcribe-quantize -> Q4_K_M GGUF. Then prove what came out:

  * every tensor written back equals Ultra's own tensor (float32 export), and the
    file written in the source precision equals Ultra's file tensor for tensor;
  * the Q4_K_M GGUF is compared with the shipped one key by key and tensor by tensor.

Recognition with asr-bench is a separate command (engine_run.py), see README.md.

    $TRAIN_PY step4_roundtrip.py
"""
from __future__ import annotations

import json
import time
from pathlib import Path

import torch
from safetensors.torch import load_file

import gguf_diff
import ultra

SHIPPED = (Path.home() / "Library/Application Support/OpenRamble/Models/parakeet-ultra-gguf"
           / "a1539be1b849ea7463b88343e5277b373d0c4ea9/parakeet-ultra-gguf/parakeet-ultra-Q4_K_M.gguf")


def main() -> int:
    ultra.setup_torch()
    ultra.quiet_nemo()
    out = ultra.ROOT / "out" / "step4" / "roundtrip"
    model, report = ultra.load_ultra()
    original = load_file(str(ultra.fetch.ultra_dir() / "model.safetensors"), device="cpu")

    # In the source precision: must reproduce Ultra's file tensor for tensor, bit for bit.
    exact = load_file(str(ultra.export_hf(model, out / "hf-source-precision", dtype="source") / "model.safetensors"))
    exact_same = sorted(original) == sorted(exact) and all(
        original[k].dtype == exact[k].dtype and torch.equal(original[k], exact[k]) for k in original)
    # In float32, the form a trained model is exported in: equal values, wider type.
    started = time.perf_counter()
    paths = ultra.export_all(model, out, dtype="float32")
    written = load_file(str(Path(paths["hf"]) / "model.safetensors"))
    values_same = sorted(original) == sorted(written) and all(
        torch.equal(original[k].to(written[k].dtype), written[k]) for k in original)
    print(f"written back in source precision, identical to Ultra's file: {exact_same}")
    print(f"written back in float32, every value equal to Ultra's: {values_same}")

    comparison = gguf_diff.compare(gguf_diff.describe(Path(paths["q4km"])), gguf_diff.describe(SHIPPED))
    tensors = comparison["tensors"]
    print(f"Q4_K_M from this pilot against the shipped file: {tensors['identical']} of {tensors['b']} tensors "
          f"identical (type, shape, bytes); bytes differ in {len(tensors['bytes_differ'])}; "
          f"metadata keys that differ: {sorted(comparison['fields']['different'])}; "
          f"only here: {comparison['fields']['only_in_a']}; only shipped: {comparison['fields']['only_in_b']}")

    result = {"load_report": report, "source_precision_file_identical": exact_same,
              "float32_values_identical": values_same, "paths": paths,
              "export_seconds": time.perf_counter() - started,
              "sizes": {k: Path(v).stat().st_size for k, v in paths.items() if k in ("f32", "q4km")},
              "against_shipped": comparison}
    path = Path(__file__).resolve().parent / "results" / "step4_roundtrip.json"
    path.write_text(json.dumps(result, ensure_ascii=False, indent=1) + "\n")
    print(f"wrote {path}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
