#!/usr/bin/env python3
"""ORHINT01 reference, quantizer, and binary exporter for OpenRamble `ore`.

Exact contract for the teaching side (PyTorch / numpy)
------------------------------------------------------
In Voice 5.1's FastConformer encoder (`ore_encoder.c`, `ore_metal.m`), for each
encoder layer `l` in `0 .. n_layers - 1`:

1. Input `x` has shape `(T, d_model)` in float32:
   - `l == 0`: output of `pre_encode` (`enc.pre_encode.out` + bias).
   - `l > 0`:  output of `blocks[l - 1].norm_out` (AFTER previous layer's norm).
2. If Voice Lock (`spk_film` / `spk_fddt`) is active on layer `l`, it modulates
   `x` first: `x = x * (1 + gamma_g + gamma_f) + (beta_g + beta_f)`.
3. **Hints are added here — AFTER previous `norm_out` (and after Voice Lock if
   active) and STRICTLY BEFORE `blocks[l].norm_ff1`**, directly on the float32
   residual stream `x`:

       for t in range(T):
           idx = step_offset + t
           if 0 <= idx < len(e):
               x[t] += s_l * (e[idx] @ W_l)   # W_l: (D, d_model), no bias

   - Missing steps (`idx < 0` or `idx >= len(e)`) count as all zeros (`x[t]`
     unchanged).
   - `s_l` is one plain float32 scalar (no extra `tanh` or `1/sqrt(D)` at run
     time; if training uses `s_l = tanh(g_l)`, export the evaluated float value).
   - Because `x` is the residual stream, the addition enters both `norm_ff1(x)`
     and the residual path `x + 0.5 * ff1(norm_ff1(x))`.

PyTorch layer-entry equivalent
------------------------------
    # W_proj = nn.Linear(D, d_model, bias=False)  # weight shape: (d_model, D) == W_l.T
    # gate_l = nn.Parameter(torch.zeros(()))      # zero-init so camera-off/init == Voice 5.1
    if e is not None and scale != 0.0:
        # e aligned to x with missing steps zero-filled: shape (B, T, D)
        x = x + scale * W_proj(e)
    xn = layer.norm_feed_forward1(x)
"""

import struct
import zlib
import numpy as np

MAGIC = b"ORHINT01"
HEADER_BYTES = 32
ENTRY_BYTES = 16
ALIGN = 64

DTYPE_F16 = 1    # IEEE float16 [d_model, D]
DTYPE_Q8_0 = 2   # group-32 Q8_0 [d_model, D // 32] * 34 B
DTYPE_I8 = 3     # per-row symmetric int8: float32[d_model] (padded to 64 B) + int8[d_model, D]

FLAG_DATA_CRC32 = 1


def _align64(n: int) -> int:
    return (n + ALIGN - 1) & ~(ALIGN - 1)


def apply_hints_layer(
    x: np.ndarray,
    e: np.ndarray,
    W_D_by_dmodel: np.ndarray,
    scale: float,
    step_offset: int = 0,
) -> np.ndarray:
    """Exact numpy reference for one hinted encoder layer entry (before norm_ff1).

    Args:
        x: float32 array of shape (T, d_model), residual stream entering layer l
           (after previous norm_out and Voice Lock conditioning, before norm_ff1).
        e: float32 array of shape (n_steps, D), 80 ms hint vectors, or None.
        W_D_by_dmodel: float32 array of shape (D, d_model), projection without bias.
           (For PyTorch `nn.Linear(D, d_model, bias=False)`, pass `linear.weight.T`.)
        scale: scalar s_l (float).
        step_offset: global 80 ms step index of `x[0]` (0 for whole takes).

    Returns:
        Updated float32 array of shape (T, d_model). When `e is None`, `scale == 0`,
        or `e` is all zeros, returns a bit-identical copy of `x`.
    """
    out = np.array(x, dtype=np.float32, copy=True)
    if e is None or scale == 0.0:
        return out
    e_f32 = np.asarray(e, dtype=np.float32)
    if e_f32.size == 0 or not np.any(e_f32 != 0.0):
        return out
    T, d_model = out.shape
    n_steps, D = e_f32.shape
    W = np.asarray(W_D_by_dmodel, dtype=np.float32)
    if W.shape != (D, d_model):
        raise ValueError(f"Expected W shape {(D, d_model)}, got {W.shape}")

    t0 = max(0, -step_offset)
    t1 = min(T, n_steps - step_offset)
    if t0 >= t1:
        return out
    src0 = step_offset + t0
    delta = (e_f32[src0 : src0 + (t1 - t0)] @ W).astype(np.float32)
    out[t0:t1] = out[t0:t1] + np.float32(scale) * delta
    return out


def pack_matrix(W_D_by_dmodel: np.ndarray, dtype: int) -> bytes:
    """Quantizes/packs W (shape D x d_model) into an ORHINT01 layer blob."""
    W = np.asarray(W_D_by_dmodel, dtype=np.float32)
    if W.ndim != 2:
        raise ValueError("W must be 2D (D, d_model)")
    D, d_model = W.shape
    WT = np.ascontiguousarray(W.T, dtype=np.float32)  # [d_model, D]

    if dtype == DTYPE_F16:
        raw = WT.astype(np.float16).tobytes()
    elif dtype == DTYPE_Q8_0:
        if D % 32 != 0:
            raise ValueError(f"Q8_0 requires D multiple of 32, got {D}")
        nb = D // 32
        blocks = WT.reshape(d_model, nb, 32)
        amax = np.max(np.abs(blocks), axis=2)
        scales_f16 = (amax / np.float32(127.0)).astype(np.float16)
        scales_f32 = scales_f16.astype(np.float32)
        inv = np.where(scales_f32 != 0.0, 1.0 / scales_f32, 0.0).astype(np.float32)
        q = np.clip(np.rint(blocks * inv[:, :, None]), -127, 127).astype(np.int8)
        # Interleave 2-byte f16 scale + 32-byte int8 payload per block
        out = np.empty((d_model, nb, 34), dtype=np.uint8)
        out[:, :, 0:2] = scales_f16.view(np.uint8).reshape(d_model, nb, 2)
        out[:, :, 2:34] = q.view(np.uint8)
        raw = out.tobytes()
    elif dtype == DTYPE_I8:
        amax = np.max(np.abs(WT), axis=1)
        row_scales = (amax / np.float32(127.0)).astype(np.float32)
        inv = np.where(row_scales != 0.0, 1.0 / row_scales, 0.0).astype(np.float32)
        q = np.clip(np.rint(WT * inv[:, None]), -127, 127).astype(np.int8)
        scale_bytes = row_scales.tobytes()
        scale_pad = b"\x00" * (_align64(len(scale_bytes)) - len(scale_bytes))
        raw = scale_bytes + scale_pad + q.tobytes()
    else:
        raise ValueError(f"Unsupported dtype {dtype}")

    pad = _align64(len(raw)) - len(raw)
    return raw + (b"\x00" * pad)


def unpack_matrix(blob: bytes, d_model: int, hint_dim: int, dtype: int) -> np.ndarray:
    """Unpacks one ORHINT01 layer blob back to float32 W of shape (D, d_model)."""
    if dtype == DTYPE_F16:
        WT = np.frombuffer(blob, dtype=np.float16, count=d_model * hint_dim).reshape(d_model, hint_dim).astype(np.float32)
    elif dtype == DTYPE_Q8_0:
        nb = hint_dim // 32
        arr = np.frombuffer(blob, dtype=np.uint8, count=d_model * nb * 34).reshape(d_model, nb, 34)
        scales = arr[:, :, 0:2].copy().view(np.float16).reshape(d_model, nb, 1).astype(np.float32)
        q = arr[:, :, 2:34].view(np.int8).astype(np.float32)
        WT = (q * scales).reshape(d_model, hint_dim)
    elif dtype == DTYPE_I8:
        scale_len = _align64(d_model * 4)
        scales = np.frombuffer(blob, dtype=np.float32, count=d_model)
        q = np.frombuffer(blob, dtype=np.int8, count=d_model * hint_dim, offset=scale_len).reshape(d_model, hint_dim)
        WT = q.astype(np.float32) * scales[:, None]
    else:
        raise ValueError(f"Unsupported dtype {dtype}")
    return np.ascontiguousarray(WT.T, dtype=np.float32)


def build_orhint01_bytes(
    layers,
    dtype: int = DTYPE_I8,
    with_crc: bool = True,
) -> bytes:
    """Builds an ORHINT01 binary buffer from `layers = [(layer_idx, scale, W_D_by_dmodel), ...]`."""
    if not layers:
        raise ValueError("layers must be non-empty")
    layers_sorted = sorted(layers, key=lambda item: int(item[0]))
    D, d_model = np.asarray(layers_sorted[0][2]).shape
    blobs = []
    for i, (lidx, scale, W) in enumerate(layers_sorted):
        if i > 0 and int(lidx) <= int(layers_sorted[i - 1][0]):
            raise ValueError(f"Duplicate layer index {lidx}")
        W_arr = np.asarray(W, dtype=np.float32)
        if W_arr.shape != (D, d_model):
            raise ValueError(f"Layer {lidx} shape {W_arr.shape} != {(D, d_model)}")
        blobs.append(pack_matrix(W_arr, dtype))

    stride = len(blobs[0])
    data = b"".join(blobs)
    flags = FLAG_DATA_CRC32 if with_crc else 0
    crc = (zlib.crc32(data) & 0xFFFFFFFF) if with_crc else 0

    header = MAGIC + struct.pack("<IIIIII", flags, d_model, D, len(layers_sorted), dtype, crc)
    entries = bytearray()
    for k, (lidx, scale, _) in enumerate(layers_sorted):
        entries += struct.pack("<IfQ", int(lidx), float(scale), k * stride)
    table_end = HEADER_BYTES + len(entries)
    pad = b"\x00" * (_align64(table_end) - table_end)
    return header + bytes(entries) + pad + data


def save_orhint01(path: str, layers, dtype: int = DTYPE_I8, with_crc: bool = True) -> int:
    """Writes an ORHINT01 file to `path` and returns the byte length."""
    buf = build_orhint01_bytes(layers, dtype=dtype, with_crc=with_crc)
    with open(path, "wb") as f:
        f.write(buf)
    return len(buf)


def load_orhint01(path: str):
    """Reads and validates an ORHINT01 file, returning (meta_dict, [(layer_idx, scale, W_D_by_dmodel), ...])."""
    with open(path, "rb") as f:
        buf = f.read()
    if len(buf) < HEADER_BYTES or buf[:8] != MAGIC:
        raise ValueError("Invalid ORHINT01 magic or header")
    flags, d_model, hint_dim, n_layers, dtype, crc = struct.unpack("<IIIIII", buf[8:32])
    data_start = _align64(HEADER_BYTES + n_layers * ENTRY_BYTES)
    if flags & FLAG_DATA_CRC32:
        got = zlib.crc32(buf[data_start:]) & 0xFFFFFFFF
        if got != crc:
            raise ValueError(f"CRC32 mismatch: got {got:#x}, expected {crc:#x}")
    layers = []
    for k in range(n_layers):
        lidx, scale, off = struct.unpack("<IfQ", buf[HEADER_BYTES + k * ENTRY_BYTES : HEADER_BYTES + (k + 1) * ENTRY_BYTES])
        W = unpack_matrix(buf[data_start + off :], d_model, hint_dim, dtype)
        layers.append((lidx, scale, W))
    meta = dict(flags=flags, d_model=d_model, hint_dim=hint_dim, n_layers=n_layers, dtype=dtype, crc=crc)
    return meta, layers
