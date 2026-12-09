#!/usr/bin/env python3
"""Quantize Parakeet FastConformer 1x1 pointwise conv weights (pw1/pw2) in GGUF.

ggml's transcribe-quantize skips `enc.blocks.*.conv.pointwise{1,2}.weight` because
their GGUF shape is `(1, in_ch, out_ch)` (`dims[0] == 1`), leaving 48 tensors
(151 MB, ~31% of a Q4_K_M file and ~30% of CPU encoder runtime) in F16.

ORE's `bind_matrix(..., conv=1)` and both its CPU (`ore_encoder.c`) and Metal
(`ore_metal.m`) GEMM kernels natively execute Q8_0 and Q4_K pointwise convs.

Usage:
    python3 quantize_pw.py IN.gguf OUT.gguf --type q8_0|q4_k
"""
from __future__ import annotations

import argparse
import io
import struct
import sys
from pathlib import Path

import numpy as np

F32, F16, Q8_0, Q4_K = 0, 1, 8, 12
Q8_DTYPE = np.dtype([("d", "<f2"), ("q", "i1", (32,))])
Q4K_DTYPE = np.dtype([("d", "<f2"), ("dmin", "<f2"), ("scales", "u1", (12,)), ("qs", "u1", (128,))])
SIZE = {F32: (1, 4), F16: (1, 2), Q8_0: (32, 34), Q4_K: (256, 144)}
SCALAR = {0: "B", 1: "b", 2: "H", 3: "h", 4: "I", 5: "i", 6: "f", 7: "?", 10: "Q", 11: "q", 12: "d"}


def _read(f: io.BytesIO, fmt: str):
    return struct.unpack(fmt, f.read(struct.calcsize(fmt)))


def _read_str(f: io.BytesIO) -> str:
    (n,) = _read(f, "<Q")
    return f.read(n).decode("utf-8", "replace")


def _read_value(f: io.BytesIO, kind: int):
    if kind in SCALAR:
        return _read(f, "<" + SCALAR[kind])[0]
    if kind == 8:
        return _read_str(f)
    if kind == 9:
        (inner,) = _read(f, "<I")
        (n,) = _read(f, "<Q")
        return [_read_value(f, inner) for _ in range(n)]
    raise ValueError(f"unknown GGUF value type {kind}")


def parse_gguf(data: bytes):
    f = io.BytesIO(data)
    if f.read(4) != b"GGUF":
        raise SystemExit("not a GGUF file")
    _read(f, "<I")  # version
    (n_tensors,) = _read(f, "<Q")
    (n_kv,) = _read(f, "<Q")
    meta = {}
    for _ in range(n_kv):
        key = _read_str(f)
        (kind,) = _read(f, "<I")
        meta[key] = _read_value(f, kind)
    head = data[: f.tell()]
    infos = []
    for _ in range(n_tensors):
        name = _read_str(f)
        (ndims,) = _read(f, "<I")
        shape = _read(f, f"<{ndims}Q")
        (kind,) = _read(f, "<I")
        (offset,) = _read(f, "<Q")
        infos.append((name, shape, kind, offset))
    align = int(meta.get("general.alignment", 32))
    base = (f.tell() + align - 1) // align * align
    return head, align, [(n, s, k, base + o) for n, s, k, o in infos]


def tensor_nbytes(shape, kind: int) -> int:
    per, size = SIZE[kind]
    return int(np.prod(shape)) // per * size


def quantize_q8_0(weights: np.ndarray) -> tuple[bytes, float]:
    """Exact ggml Q8_0 quantization: 32 elements per block, fp16 scale + 32 int8."""
    w = weights.astype(np.float32, copy=False).reshape(-1, 32)
    amax = np.max(np.abs(w), axis=1)
    d = (amax / 127.0).astype(np.float16)
    d_f32 = d.astype(np.float32)
    inv = np.divide(1.0, d_f32, out=np.zeros_like(d_f32), where=d_f32 > 0.0)
    q = np.clip(np.rint(w * inv[:, None]), -127, 127).astype(np.int8)
    out = np.empty(w.shape[0], dtype=Q8_DTYPE)
    out["d"] = d
    out["q"] = q
    recon = q.astype(np.float32) * d_f32[:, None]
    rel_rmse = float(np.sqrt(np.mean((recon - w) ** 2) / max(float(np.mean(w ** 2)), 1e-30)))
    return out.tobytes(), rel_rmse


def quantize_q4_k(weights: np.ndarray) -> tuple[bytes, float]:
    """Vectorized ggml Q4_K quantization: 256-element super-blocks (8 x 32 sub-blocks).

    Matches `ore_q4k_scales` / `dequantize_row_q4_K`:
      value = (d * sc[g]) * q - (dmin * mn[g]),  q in [0..15], sc,mn in [0..63].
    """
    w = weights.astype(np.float32, copy=False).reshape(-1, 8, 32)
    nb = w.shape[0]
    # Sub-block mins (clamped <= 0 so -min >= 0) and maxes (clamped >= 0).
    sub_min = np.minimum(w.min(axis=2), 0.0)  # (nb, 8), <= 0
    sub_max = np.maximum(w.max(axis=2), 0.0)  # (nb, 8), >= 0
    # Positive min offset m_g = -sub_min, scale s_g = (sub_max - sub_min) / 15
    m_f = -sub_min                            # (nb, 8), >= 0
    s_f = (sub_max - sub_min) / 15.0          # (nb, 8), >= 0

    # Super-block scales d and dmin (fp16) mapping sub-block [0..max] onto [0..63]
    d_f = np.max(s_f, axis=1) / 63.0          # (nb,)
    dm_f = np.max(m_f, axis=1) / 63.0         # (nb,)
    d_h = d_f.astype(np.float16)
    dm_h = dm_f.astype(np.float16)
    d_eff = d_h.astype(np.float32)
    dm_eff = dm_h.astype(np.float32)

    inv_d = np.divide(1.0, d_eff, out=np.zeros_like(d_eff), where=d_eff > 0.0)[:, None]
    inv_dm = np.divide(1.0, dm_eff, out=np.zeros_like(dm_eff), where=dm_eff > 0.0)[:, None]
    sc = np.clip(np.rint(s_f * inv_d), 0, 63).astype(np.uint8)   # (nb, 8)
    mn = np.clip(np.rint(m_f * inv_dm), 0, 63).astype(np.uint8)  # (nb, 8)

    # Recompute quantized sub-block scale & min, then quantize weights to [0..15]
    d1 = d_eff[:, None] * sc.astype(np.float32)     # (nb, 8)
    m1 = dm_eff[:, None] * mn.astype(np.float32)    # (nb, 8)
    inv_d1 = np.divide(1.0, d1, out=np.zeros_like(d1), where=d1 > 0.0)
    q = np.clip(np.rint((w + m1[:, :, None]) * inv_d1[:, :, None]), 0, 15).astype(np.uint8)  # (nb, 8, 32)

    # Pack 6-bit sc[0..7] and mn[0..7] into 12 bytes matching ore_q4k_scales:
    #   scales[0..3] = (sc[0..3] & 63) | ((sc[4..7] >> 4) << 6)
    #   scales[4..7] = (mn[0..3] & 63) | ((mn[4..7] >> 4) << 6)
    #   scales[8..11] = (sc[4..7] & 0xF) | ((mn[4..7] & 0xF) << 4)
    scales = np.empty((nb, 12), dtype=np.uint8)
    scales[:, 0:4] = (sc[:, 0:4] & 0x3F) | ((sc[:, 4:8] >> 4) << 6)
    scales[:, 4:8] = (mn[:, 0:4] & 0x3F) | ((mn[:, 4:8] >> 4) << 6)
    scales[:, 8:12] = (sc[:, 4:8] & 0x0F) | ((mn[:, 4:8] & 0x0F) << 4)

    # Pack 8x32 4-bit nibbles into 4x32 bytes: low nibble = even g, high nibble = odd g
    qs = (q[:, 0::2, :] | (q[:, 1::2, :] << 4)).reshape(nb, 128)

    out = np.empty(nb, dtype=Q4K_DTYPE)
    out["d"] = d_h
    out["dmin"] = dm_h
    out["scales"] = scales
    out["qs"] = qs

    recon = d1[:, :, None] * q.astype(np.float32) - m1[:, :, None]
    rel_rmse = float(np.sqrt(np.mean((recon - w) ** 2) / max(float(np.mean(w ** 2)), 1e-30)))
    return out.tobytes(), rel_rmse


def is_pointwise_weight(name: str) -> bool:
    return name.startswith("enc.blocks.") and (
        name.endswith(".conv.pointwise1.weight") or name.endswith(".conv.pointwise2.weight")
    )


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("input", type=Path)
    ap.add_argument("output", type=Path)
    ap.add_argument("--type", choices=["q8_0", "q4_k"], default="q8_0")
    args = ap.parse_args()

    data = args.input.read_bytes()
    head, align, tensors = parse_gguf(data)
    target_kind = Q8_0 if args.type == "q8_0" else Q4_K
    quant_fn = quantize_q8_0 if args.type == "q8_0" else quantize_q4_k

    infos = bytearray()
    blobs = []
    offset = 0
    n_quant = 0
    bytes_before = 0
    bytes_after = 0
    rmses = []

    per = SIZE[target_kind][0]
    for name, shape, kind, start in tensors:
        raw = data[start : start + tensor_nbytes(shape, kind)]
        if is_pointwise_weight(name) and kind in (F32, F16) and len(shape) == 3 and shape[0] == 1 and shape[1] % per == 0:
            n_elem = int(np.prod(shape))
            w = np.frombuffer(raw, dtype="<f4" if kind == F32 else "<f2", count=n_elem)
            bytes_before += len(raw)
            raw, rmse = quant_fn(w)
            bytes_after += len(raw)
            rmses.append(rmse)
            kind = target_kind
            n_quant += 1
        encoded = name.encode("utf-8")
        infos += struct.pack("<Q", len(encoded)) + encoded + struct.pack("<I", len(shape))
        infos += struct.pack(f"<{len(shape)}Q", *shape) + struct.pack("<IQ", kind, offset)
        blobs.append((offset, raw))
        offset = (offset + len(raw) + align - 1) // align * align

    args.output.parent.mkdir(parents=True, exist_ok=True)
    with args.output.open("wb") as out:
        out.write(head)
        out.write(infos)
        out.write(b"\0" * ((-out.tell()) % align))
        base = out.tell()
        for start, raw in blobs:
            out.write(b"\0" * (base + start - out.tell()))
            out.write(raw)

    print(
        f"quantized {n_quant} pw1/pw2 tensors to {args.type.upper()}: "
        f"{bytes_before / 1e6:.1f} MB -> {bytes_after / 1e6:.1f} MB "
        f"(saved {(bytes_before - bytes_after) / 1e6:.1f} MB), "
        f"file {len(data) / 1e6:.1f} MB -> {args.output.stat().st_size / 1e6:.1f} MB, "
        f"mean rel RMSE = {100.0 * float(np.mean(rmses)):.3f}% (max {100.0 * float(np.max(rmses)):.3f}%)"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
