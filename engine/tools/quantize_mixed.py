#!/usr/bin/env python3
"""Mixed-precision GGUF quantization planner and tensor-type remapper for ORE.

Applies role-aware mixed precision across FastConformer-TDT GGUF checkpoints:
  - FastConformer encoder linear & 1x1 pointwise weights -> Q4_K (or Q8_0 fallback
    if the inner dimension is not a multiple of 256).
  - Decoder LSTM, joint network, and token embeddings -> preserved at Q8_0 or FP16
    (never quantized down to Q4_K, protecting spelling and rare-word accuracy).
  - Target-Speaker conditioning (FiLM / FDDT) -> preserved at FP16/FP32.
  - Side heads (VAD, EOT, affect, burst, speaker), layer norms, biases, batch
    norm parameters, and depthwise/pre-encode convs -> preserved untouched in FP32.

Usage:
    python3 quantize_mixed.py IN.gguf OUT.gguf
    python3 quantize_mixed.py IN.gguf --plan-only [--json]
"""
from __future__ import annotations

import argparse
import dataclasses
import json
import struct
import sys
from pathlib import Path

import numpy as np

# Reuse exact GGUF parser and ORE-matching Q8_0 / Q4_K block encoders.
_TOOLS_DIR = Path(__file__).resolve().parent
if str(_TOOLS_DIR) not in sys.path:
    sys.path.insert(0, str(_TOOLS_DIR))
import quantize_pw as qp  # noqa: E402

F32, F16, Q8_0, Q4_K = qp.F32, qp.F16, qp.Q8_0, qp.Q4_K
KIND_NAMES = {F32: "F32", F16: "F16", Q8_0: "Q8_0", Q4_K: "Q4_K"}
NAME_TO_KIND = {"f32": F32, "f16": F16, "q8_0": Q8_0, "q4_k": Q4_K}


@dataclasses.dataclass(frozen=True)
class TensorPlanItem:
    name: str
    role: str
    shape: tuple[int, ...]
    src_kind: int
    target_kind: int
    bytes_before: int
    bytes_after: int
    reason: str

    def to_dict(self) -> dict:
        return {
            "name": self.name,
            "role": self.role,
            "shape": list(self.shape),
            "src_dtype": KIND_NAMES.get(self.src_kind, str(self.src_kind)),
            "target_dtype": KIND_NAMES.get(self.target_kind, str(self.target_kind)),
            "bytes_before": self.bytes_before,
            "bytes_after": self.bytes_after,
            "reason": self.reason,
        }


@dataclasses.dataclass(frozen=True)
class QuantPlan:
    align: int
    items: list[TensorPlanItem]
    total_bytes_before: int
    total_bytes_after: int

    def to_dict(self) -> dict:
        counts: dict[str, int] = {}
        for it in self.items:
            k = KIND_NAMES.get(it.target_kind, str(it.target_kind))
            counts[k] = counts.get(k, 0) + 1
        return {
            "align": self.align,
            "n_tensors": len(self.items),
            "target_dtype_counts": counts,
            "total_bytes_before": self.total_bytes_before,
            "total_bytes_after": self.total_bytes_after,
            "compression_ratio": (
                self.total_bytes_before / self.total_bytes_after if self.total_bytes_after > 0 else 1.0
            ),
            "tensors": [it.to_dict() for it in self.items],
        }


def classify_tensor_role(name: str) -> str:
    """Maps a GGUF tensor name to its architectural precision role."""
    if name.startswith("enc.layers.") and (".spk_film." in name or ".spk_fddt." in name):
        return "conditioning"
    if name.startswith(("vad.", "eot.", "affect.", "burst.", "spk.")):
        return "side_head"
    if (
        name.endswith(".bias")
        or ".norm_" in name
        or ".bn." in name
        or ".pos_bias_" in name
        or ".depthwise." in name
        or name.startswith("enc.pre_encode.conv.")
    ):
        return "preserved_f32"
    if name == "pred.embed.weight" or ".embed." in name or "tok_embd" in name:
        return "embedding"
    if name.startswith(("pred.lstm.", "joint.")) and (
        name.endswith(".weight") or name.endswith(".Wx") or name.endswith(".Wh")
    ):
        return "decoder"
    if qp.is_pointwise_weight(name):
        return "encoder_pointwise"
    if name.startswith("enc.") and name.endswith(".weight"):
        return "encoder_linear"
    return "other"


def _inner_dim(role: str, shape: tuple[int, ...]) -> int:
    if role == "encoder_pointwise" and len(shape) == 3 and shape[0] == 1:
        return int(shape[1])
    return int(shape[0]) if shape else 0


def _best_quant_for_dim(desired: int, inner_dim: int) -> int:
    if desired == Q4_K:
        if inner_dim % 256 == 0 and inner_dim > 0:
            return Q4_K
        if inner_dim % 32 == 0 and inner_dim > 0:
            return Q8_0
        return F16
    if desired == Q8_0:
        if inner_dim % 32 == 0 and inner_dim > 0:
            return Q8_0
        return F16
    return desired


def plan_tensor_precision(
    name: str,
    shape: tuple[int, ...],
    src_kind: int,
    *,
    encoder_kind: int = Q4_K,
    decoder_kind: int = Q8_0,
    conditioning_kind: int = F16,
) -> TensorPlanItem:
    """Computes the target dtype for one tensor while preserving ORE compatibility."""
    role = classify_tensor_role(name)
    before = qp.tensor_nbytes(shape, src_kind)
    inner = _inner_dim(role, shape)

    if src_kind not in (F32, F16):
        # Already quantized: keep intact rather than re-quantizing with compound error.
        return TensorPlanItem(name, role, shape, src_kind, src_kind, before, before, "already quantized")

    if role in ("encoder_linear", "encoder_pointwise"):
        target = _best_quant_for_dim(encoder_kind, inner)
        reason = f"FastConformer {role} quantized to {KIND_NAMES[target]}"
    elif role in ("decoder", "embedding"):
        # Never crush decoder/joint/embeddings to Q4_K.
        safe_dec = F16 if decoder_kind == F16 else Q8_0
        target = _best_quant_for_dim(safe_dec, inner)
        reason = f"{role} preserved at high precision ({KIND_NAMES[target]})"
    elif role == "conditioning":
        target = F16 if conditioning_kind == F16 else src_kind
        reason = f"speaker conditioning preserved at {KIND_NAMES[target]}"
    elif role == "side_head":
        target = src_kind
        reason = "side head kept native FP32 for zero-copy ORE binding"
    elif role == "preserved_f32":
        target = src_kind
        reason = "norm/bias/depthwise/pre-encode kept native FP32"
    else:
        target = src_kind
        reason = "unclassified tensor preserved untouched"

    after = qp.tensor_nbytes(shape, target)
    return TensorPlanItem(name, role, shape, src_kind, target, before, after, reason)


def plan_gguf(
    data: bytes,
    *,
    encoder_kind: int = Q4_K,
    decoder_kind: int = Q8_0,
    conditioning_kind: int = F16,
) -> QuantPlan:
    _, align, tensors = qp.parse_gguf(data)
    items = [
        plan_tensor_precision(
            name,
            shape,
            kind,
            encoder_kind=encoder_kind,
            decoder_kind=decoder_kind,
            conditioning_kind=conditioning_kind,
        )
        for name, shape, kind, _start in tensors
    ]
    return QuantPlan(
        align=align,
        items=items,
        total_bytes_before=sum(it.bytes_before for it in items),
        total_bytes_after=sum(it.bytes_after for it in items),
    )


def _convert_tensor(raw: bytes, shape: tuple[int, ...], src_kind: int, target_kind: int) -> tuple[bytes, float | None]:
    if target_kind == src_kind:
        return raw, None
    n_elem = int(np.prod(shape))
    w = np.frombuffer(raw, dtype="<f4" if src_kind == F32 else "<f2", count=n_elem).astype(np.float32, copy=False)
    if target_kind == Q4_K:
        return qp.quantize_q4_k(w)
    if target_kind == Q8_0:
        return qp.quantize_q8_0(w)
    if target_kind == F16:
        out_f16 = w.astype("<f2")
        recon = out_f16.astype(np.float32)
        rmse = float(np.sqrt(np.mean((recon - w) ** 2) / max(float(np.mean(w**2)), 1e-30)))
        return out_f16.tobytes(), rmse
    if target_kind == F32:
        return w.astype("<f4").tobytes(), 0.0
    raise ValueError(f"unsupported target dtype {target_kind}")


def quantize_gguf_mixed(
    input_path: Path,
    output_path: Path,
    *,
    encoder_kind: int = Q4_K,
    decoder_kind: int = Q8_0,
    conditioning_kind: int = F16,
) -> dict:
    data = input_path.read_bytes()
    head, align, tensors = qp.parse_gguf(data)
    plan = plan_gguf(
        data,
        encoder_kind=encoder_kind,
        decoder_kind=decoder_kind,
        conditioning_kind=conditioning_kind,
    )

    infos = bytearray()
    blobs: list[tuple[int, bytes]] = []
    offset = 0
    rmses: list[float] = []
    remapped = 0

    for (name, shape, src_kind, start), item in zip(tensors, plan.items):
        raw = data[start : start + qp.tensor_nbytes(shape, src_kind)]
        out_raw, rmse = _convert_tensor(raw, shape, src_kind, item.target_kind)
        if item.target_kind != src_kind:
            remapped += 1
        if rmse is not None:
            rmses.append(rmse)
        encoded = name.encode("utf-8")
        infos += struct.pack("<Q", len(encoded)) + encoded + struct.pack("<I", len(shape))
        infos += struct.pack(f"<{len(shape)}Q", *shape) + struct.pack("<IQ", item.target_kind, offset)
        blobs.append((offset, out_raw))
        offset = (offset + len(out_raw) + align - 1) // align * align

    output_path.parent.mkdir(parents=True, exist_ok=True)
    with output_path.open("wb") as out:
        out.write(head)
        out.write(infos)
        out.write(b"\0" * ((-out.tell()) % align))
        base = out.tell()
        for start, raw in blobs:
            out.write(b"\0" * (base + start - out.tell()))
            out.write(raw)

    summary = plan.to_dict()
    summary["remapped_tensors"] = remapped
    summary["file_bytes_before"] = len(data)
    summary["file_bytes_after"] = output_path.stat().st_size
    summary["mean_rel_rmse"] = float(np.mean(rmses)) if rmses else 0.0
    summary["max_rel_rmse"] = float(np.max(rmses)) if rmses else 0.0
    return summary


def main() -> int:
    ap = argparse.ArgumentParser(description="Mixed-precision GGUF quantization planner & remapper for ORE.")
    ap.add_argument("input", type=Path)
    ap.add_argument("output", type=Path, nargs="?", default=None)
    ap.add_argument("--encoder-type", choices=["q4_k", "q8_0"], default="q4_k")
    ap.add_argument("--decoder-type", choices=["q8_0", "f16"], default="q8_0")
    ap.add_argument("--conditioning-type", choices=["f16", "f32"], default="f16")
    ap.add_argument("--plan-only", action="store_true")
    ap.add_argument("--json", action="store_true")
    args = ap.parse_args()

    enc_kind = NAME_TO_KIND[args.encoder_type]
    dec_kind = NAME_TO_KIND[args.decoder_type]
    cond_kind = NAME_TO_KIND[args.conditioning_type]

    if args.plan_only:
        plan = plan_gguf(
            args.input.read_bytes(),
            encoder_kind=enc_kind,
            decoder_kind=dec_kind,
            conditioning_kind=cond_kind,
        )
        if args.json:
            print(json.dumps(plan.to_dict(), indent=2))
        else:
            d = plan.to_dict()
            print(
                f"plan: {d['n_tensors']} tensors, {d['total_bytes_before'] / 1e6:.2f} MB -> "
                f"{d['total_bytes_after'] / 1e6:.2f} MB ({d['compression_ratio']:.2f}x), "
                f"counts={d['target_dtype_counts']}"
            )
        return 0

    if args.output is None:
        ap.error("output path is required unless --plan-only is specified")

    report = quantize_gguf_mixed(
        args.input,
        args.output,
        encoder_kind=enc_kind,
        decoder_kind=dec_kind,
        conditioning_kind=cond_kind,
    )
    if args.json:
        print(json.dumps(report, indent=2))
    else:
        print(
            f"mixed-quantized {report['remapped_tensors']}/{report['n_tensors']} tensors: "
            f"file {report['file_bytes_before'] / 1e6:.2f} MB -> {report['file_bytes_after'] / 1e6:.2f} MB "
            f"({report['compression_ratio']:.2f}x), mean rel RMSE = {100.0 * report['mean_rel_rmse']:.3f}%"
        )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
