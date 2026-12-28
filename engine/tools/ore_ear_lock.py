#!/usr/bin/env python3
"""OREARLK1 exporter & verifier for OpenRamble `ore_ear` Voice Lock.

Converts a 32-bit `F.safetensors` Voice Lock lesson into a compact, 64-byte-
aligned, CRC32-checked `"OREARLK1"` sidecar bound to a target `zapformer-rnnt`
GGUF model (by layer widths, FDDT strides, and SHA-256 of the GGUF tensor table).

Usage:
  python3 engine/tools/ore_ear_lock.py \
      --lesson lesson/F.safetensors \
      --model  model/second-ear-Q8_0.gguf \
      --out    result/lesson.orearlk \
      [--dtype q8_0|q4_q8|f16|f32] [--verify]
"""
from __future__ import annotations

import argparse
import hashlib
import json
import struct
import zlib
from pathlib import Path
import numpy as np

MAGIC = b"OREARLK1"
VERSION = 1
HEADER_BYTES = 128
ENTRY_BYTES = 32
ALIGN = 64

DTYPE_F32 = 0
DTYPE_F16 = 1
DTYPE_Q8_0 = 2
DTYPE_Q4_Q8 = 3

DTYPE_NAMES = {
    "f32": DTYPE_F32,
    "f16": DTYPE_F16,
    "q8_0": DTYPE_Q8_0,
    "q4_q8": DTYPE_Q4_Q8,
}

FLAG_CRC32 = 1


def _align64(n: int) -> int:
    return (n + ALIGN - 1) & ~(ALIGN - 1)


def _pad64(raw: bytes) -> bytes:
    rem = len(raw) & (ALIGN - 1)
    return raw if rem == 0 else raw + (b"\x00" * (ALIGN - rem))


def load_safetensors(path: str | Path) -> dict[str, np.ndarray]:
    data = Path(path).read_bytes()
    if len(data) < 8:
        raise ValueError(f"Truncated safetensors: {path}")
    hlen = struct.unpack_from("<Q", data, 0)[0]
    hdr = json.loads(data[8 : 8 + hlen])
    base = 8 + hlen
    out: dict[str, np.ndarray] = {}
    for k, v in hdr.items():
        if k == "__metadata__":
            continue
        if v["dtype"] != "F32":
            raise ValueError(f"Expected F32 tensor {k}, got {v['dtype']}")
        s0, s1 = v["data_offsets"]
        arr = np.frombuffer(data, dtype="<f4", count=int(np.prod(v["shape"])), offset=base + s0)
        if (s1 - s0) != arr.nbytes:
            raise ValueError(f"Byte length mismatch for {k}")
        out[k] = arr.reshape(v["shape"]).copy()
    return out


def parse_gguf_model_identity(path: str | Path) -> dict:
    """Extracts tensor-table SHA-256, model width, and per-layer (width, fddt_stride) from GGUF."""
    with open(path, "rb") as f:
        # Read header + metadata + tensor table (for zapformer-rnnt < 256 KB; grow if needed).
        head = f.read(1 << 20)
        f.seek(0, 2)
        total_size = f.tell()

    def ensure(need: int) -> None:
        nonlocal head
        if need > len(head):
            with open(path, "rb") as f:
                head = f.read(min(total_size, max(need, len(head) * 2)))
        if need > len(head):
            raise ValueError("Truncated GGUF header")

    ensure(24)
    if head[:4] != b"GGUF":
        raise ValueError(f"Not a GGUF file: {path}")
    ver, n_tensors, n_kv = struct.unpack_from("<IQQ", head, 4)
    if ver != 3:
        raise ValueError(f"Expected GGUF v3, got v{ver}")

    scalar_sz = {0: 1, 1: 1, 2: 2, 3: 2, 4: 4, 5: 4, 6: 4, 7: 1, 10: 8, 11: 8, 12: 8}
    pos = 24
    arch = None

    def skip_val(vt: int, p: int) -> int:
        if vt in scalar_sz:
            ensure(p + scalar_sz[vt])
            return p + scalar_sz[vt]
        if vt == 8:
            ensure(p + 8)
            n = struct.unpack_from("<Q", head, p)[0]
            ensure(p + 8 + n)
            return p + 8 + n
        if vt == 9:
            ensure(p + 12)
            et, n = struct.unpack_from("<IQ", head, p)
            p += 12
            if et in scalar_sz:
                ensure(p + n * scalar_sz[et])
                return p + n * scalar_sz[et]
            if et == 8:
                for _ in range(n):
                    ensure(p + 8)
                    l = struct.unpack_from("<Q", head, p)[0]
                    ensure(p + 8 + l)
                    p += 8 + l
                return p
            raise ValueError(f"Unsupported GGUF array element type {et}")
        raise ValueError(f"Unsupported GGUF kv type {vt}")

    for _ in range(n_kv):
        ensure(pos + 8)
        kl = struct.unpack_from("<Q", head, pos)[0]
        ensure(pos + 8 + kl + 4)
        key = head[pos + 8 : pos + 8 + kl].decode("utf-8", errors="replace")
        pos += 8 + kl
        vt = struct.unpack_from("<I", head, pos)[0]
        pos += 4
        if key == "general.architecture" and vt == 8:
            ensure(pos + 8)
            sl = struct.unpack_from("<Q", head, pos)[0]
            ensure(pos + 8 + sl)
            arch = head[pos + 8 : pos + 8 + sl].decode("utf-8")
        pos = skip_val(vt, pos)

    if arch != "zapformer-rnnt":
        raise ValueError(f"Expected zapformer-rnnt GGUF, got architecture={arch!r}")

    table_start = pos
    tensors: dict[str, tuple[int, ...]] = {}
    for _ in range(n_tensors):
        ensure(pos + 8)
        nl = struct.unpack_from("<Q", head, pos)[0]
        ensure(pos + 8 + nl + 4)
        name = head[pos + 8 : pos + 8 + nl].decode("utf-8")
        pos += 8 + nl
        nd = struct.unpack_from("<I", head, pos)[0]
        pos += 4
        ensure(pos + 8 * nd + 12)
        dims = struct.unpack_from(f"<{nd}Q", head, pos)
        pos += 8 * nd + 12
        tensors[name] = dims
    table_end = pos

    if "fe.out.w" not in tensors:
        raise ValueError("GGUF missing fe.out.w")
    model_width = int(tensors["fe.out.w"][1])

    layer_specs: list[tuple[int, int]] = []
    s = 0
    while f"s{s}.proj" in tensors:
        in_dim, d = int(tensors[f"s{s}.proj"][0]), int(tensors[f"s{s}.proj"][1])
        pair = 2 if in_dim == 2 * model_width else 1
        if in_dim != model_width * pair:
            raise ValueError(f"Unexpected s{s}.proj dims {tensors[f's{s}.proj']}")
        n_stack_layers = int(tensors[f"s{s}.rs"][0]) - 1
        stride = 1 if pair == 2 else 2
        for _ in range(n_stack_layers):
            layer_specs.append((d, stride))
        s += 1

    return {
        "model_width": model_width,
        "layer_specs": layer_specs,
        "table_sha256": hashlib.sha256(head[table_start:table_end]).digest(),
        "table_bytes": table_end - table_start,
    }


def pack_mat(w: np.ndarray, fmt: int) -> bytes:
    """Packs a 2D float32 weight matrix [rows, cols] in fmt (F32, F16, Q8_0, or Q4_0=Q4_Q8)."""
    w = np.ascontiguousarray(w, dtype=np.float32)
    if w.ndim != 2:
        raise ValueError(f"Expected 2D matrix, got shape {w.shape}")
    rows, cols = w.shape
    if fmt == DTYPE_F32:
        return _pad64(w.astype("<f4").tobytes())
    if fmt == DTYPE_F16:
        return _pad64(w.astype("<f2").tobytes())
    if cols % 32 != 0:
        raise ValueError(f"Quantized matrix requires cols % 32 == 0, got {w.shape}")
    nb = cols // 32
    blks = w.reshape(rows, nb, 32)
    if fmt == DTYPE_Q8_0:
        amax = np.max(np.abs(blks), axis=2)
        d_f16 = (amax / np.float32(127.0)).astype("<f2")
        d_f32 = d_f16.astype(np.float32)
        inv = np.where(d_f32 != 0.0, 1.0 / np.where(d_f32 != 0.0, d_f32, 1.0), 0.0).astype(np.float32)
        q = np.clip(np.rint(blks * inv[:, :, None]), -127, 127).astype(np.int8)
        out = np.empty((rows, nb, 34), dtype=np.uint8)
        out[:, :, 0:2] = d_f16.view(np.uint8).reshape(rows, nb, 2)
        out[:, :, 2:34] = q.view(np.uint8)
        return _pad64(out.tobytes())
    if fmt == DTYPE_Q4_Q8:
        # Symmetric Q4_0: scale = amax / 7.0 in f16, q = clamp(rint(x / d), -7, 7) + 8 in [1..15], exact 0 -> 8.
        amax = np.max(np.abs(blks), axis=2)
        d_f16 = (amax / np.float32(7.0)).astype("<f2")
        d_f32 = d_f16.astype(np.float32)
        inv = np.where(d_f32 != 0.0, 1.0 / np.where(d_f32 != 0.0, d_f32, 1.0), 0.0).astype(np.float32)
        q = (np.clip(np.rint(blks * inv[:, :, None]), -7, 7).astype(np.int32) + 8).astype(np.uint8)
        packed = (q[:, :, 0:16] & 0x0F) | ((q[:, :, 16:32] & 0x0F) << 4)
        out = np.empty((rows, nb, 18), dtype=np.uint8)
        out[:, :, 0:2] = d_f16.view(np.uint8).reshape(rows, nb, 2)
        out[:, :, 2:18] = packed
        return _pad64(out.tobytes())
    raise ValueError(f"Unsupported matrix format {fmt}")


def pack_vec_f32(v: np.ndarray) -> bytes:
    return _pad64(np.ascontiguousarray(v, dtype="<f4").tobytes())


def pack_fddt_mat(w: np.ndarray, is_f16: bool) -> bytes:
    w = np.ascontiguousarray(w, dtype=np.float32)
    return _pad64(w.astype("<f2" if is_f16 else "<f4").tobytes())


def build_orearlk1(
    tensors: dict[str, np.ndarray],
    model_id: dict,
    dtype: int = DTYPE_Q8_0,
    with_crc: bool = True,
) -> bytes:
    layer_specs = model_id["layer_specs"]
    n_layers = len(layer_specs)
    W = int(model_id["model_width"])
    sha256 = model_id["table_sha256"]
    if len(sha256) != 32:
        raise ValueError("Invalid model table SHA-256")

    def need(name: str, shape: tuple[int, ...]) -> np.ndarray:
        if name not in tensors:
            raise ValueError(f"Missing tensor {name}")
        arr = tensors[name]
        if tuple(arr.shape) != shape:
            raise ValueError(f"Tensor {name} shape {tuple(arr.shape)} != expected {shape}")
        return arr

    # Infer dimensions from layer 0 and late_fusion.
    film_rank, owner_dim = tensors["layers.0.spk_film.w1"].shape
    adapter_rank = int(tensors["layers.0.adapter_down.weight"].shape[0])
    fddt_dim = int(tensors["layers.0.spk_fddt.w"].shape[1])
    owner_proj_dim = int(tensors["late_fusion.owner_proj.weight"].shape[0])
    late_hidden = int(tensors["late_fusion.mlp_in.weight"].shape[0])
    late_fddt_stride = 2

    if owner_dim != 256 or fddt_dim != 4:
        raise ValueError(f"Unexpected owner_dim={owner_dim} or fddt_dim={fddt_dim}")

    own_fmt = dtype
    frm_fmt = DTYPE_Q8_0 if dtype == DTYPE_Q4_Q8 else dtype
    fddt_is_f16 = dtype != DTYPE_F32

    owner_buf = bytearray()
    layer_owner_offs: list[int] = []
    for k, (d, _st) in enumerate(layer_specs):
        p = f"layers.{k}."
        layer_owner_offs.append(len(owner_buf))
        owner_buf += pack_mat(need(p + "spk_film.w1", (film_rank, owner_dim)), own_fmt)
        owner_buf += pack_vec_f32(need(p + "spk_film.b1", (film_rank,)))
        owner_buf += pack_mat(need(p + "spk_film.w2", (2 * d, film_rank)), own_fmt)
        owner_buf += pack_vec_f32(need(p + "spk_film.b2", (2 * d,)))
        owner_buf += pack_mat(need(p + "adapter_film.weight", (2 * adapter_rank, owner_dim)), own_fmt)
        owner_buf += pack_vec_f32(need(p + "adapter_film.bias", (2 * adapter_rank,)))

    late_mlp_in_w = need("late_fusion.mlp_in.weight", (late_hidden, W + owner_proj_dim + fddt_dim))
    mlp_in_wy = late_mlp_in_w[:, :W]
    mlp_in_wo = late_mlp_in_w[:, W : W + owner_proj_dim]
    mlp_in_wf = late_mlp_in_w[:, W + owner_proj_dim :]

    late_owner_off = len(owner_buf)
    owner_buf += pack_mat(need("late_fusion.spk_film.w1", (film_rank, owner_dim)), own_fmt)
    owner_buf += pack_vec_f32(need("late_fusion.spk_film.b1", (film_rank,)))
    owner_buf += pack_mat(need("late_fusion.spk_film.w2", (2 * W, film_rank)), own_fmt)
    owner_buf += pack_vec_f32(need("late_fusion.spk_film.b2", (2 * W,)))
    owner_buf += pack_mat(need("late_fusion.owner_proj.weight", (owner_proj_dim, owner_dim)), own_fmt)
    owner_buf += pack_vec_f32(need("late_fusion.owner_proj.bias", (owner_proj_dim,)))
    owner_buf += pack_mat(mlp_in_wo, own_fmt)
    owner_region_bytes = len(owner_buf)

    frame_buf = bytearray()
    layer_frame_offs: list[int] = []
    for k, (d, _st) in enumerate(layer_specs):
        p = f"layers.{k}."
        layer_frame_offs.append(owner_region_bytes + len(frame_buf))
        frame_buf += pack_vec_f32(need(p + "adapter_norm.weight", (d,)))
        frame_buf += pack_vec_f32(need(p + "adapter_norm.bias", (d,)))
        frame_buf += pack_mat(need(p + "adapter_down.weight", (adapter_rank, d)), frm_fmt)
        frame_buf += pack_vec_f32(need(p + "adapter_down.bias", (adapter_rank,)))
        frame_buf += pack_fddt_mat(need(p + "adapter_fddt.weight", (2 * adapter_rank, fddt_dim)), fddt_is_f16)
        frame_buf += pack_vec_f32(need(p + "adapter_fddt.bias", (2 * adapter_rank,)))
        frame_buf += pack_mat(need(p + "adapter_up.weight", (d, adapter_rank)), frm_fmt)
        frame_buf += pack_vec_f32(need(p + "adapter_up.bias", (d,)))
        frame_buf += pack_fddt_mat(need(p + "spk_fddt.w", (2 * d, fddt_dim)), fddt_is_f16)
        frame_buf += pack_vec_f32(need(p + "spk_fddt.b", (2 * d,)))

    late_frame_off = owner_region_bytes + len(frame_buf)
    frame_buf += pack_vec_f32(need("late_fusion.in_norm.weight", (W,)))
    frame_buf += pack_vec_f32(need("late_fusion.in_norm.bias", (W,)))
    frame_buf += pack_mat(mlp_in_wy, frm_fmt)
    frame_buf += pack_fddt_mat(mlp_in_wf, fddt_is_f16)
    frame_buf += pack_vec_f32(need("late_fusion.mlp_in.bias", (late_hidden,)))
    frame_buf += pack_mat(need("late_fusion.mlp_out.weight", (W, late_hidden)), frm_fmt)
    frame_buf += pack_vec_f32(need("late_fusion.mlp_out.bias", (W,)))
    frame_buf += pack_fddt_mat(need("late_fusion.spk_fddt.w", (2 * W, fddt_dim)), fddt_is_f16)
    frame_buf += pack_vec_f32(need("late_fusion.spk_fddt.b", (2 * W,)))
    frame_region_bytes = len(frame_buf)

    data = bytes(owner_buf) + bytes(frame_buf)
    flags = FLAG_CRC32 if with_crc else 0
    data_crc = (zlib.crc32(data) & 0xFFFFFFFF) if with_crc else 0

    directory = bytearray()
    for k, (d, st) in enumerate(layer_specs):
        directory += struct.pack("<IIIIQQ", k, d, st, 0, layer_owner_offs[k], layer_frame_offs[k])
    dir_end = HEADER_BYTES + len(directory)
    dir_pad = b"\x00" * (_align64(dir_end) - dir_end)

    head_pre = MAGIC + struct.pack(
        "<IIIIIIIIIIIII",
        VERSION,
        flags,
        dtype,
        n_layers,
        W,
        owner_dim,
        fddt_dim,
        film_rank,
        adapter_rank,
        owner_proj_dim,
        late_hidden,
        late_fddt_stride,
        data_crc,
    )
    assert len(head_pre) == 60
    head_post = sha256 + struct.pack(
        "<QQQQ", late_owner_off, late_frame_off, owner_region_bytes, frame_region_bytes
    )
    assert len(head_post) == 64

    header_crc = 0
    if with_crc:
        c = zlib.crc32(head_pre)
        c = zlib.crc32(head_post, c)
        c = zlib.crc32(directory, c)
        c = zlib.crc32(dir_pad, c)
        header_crc = c & 0xFFFFFFFF

    return head_pre + struct.pack("<I", header_crc) + head_post + bytes(directory) + dir_pad + data


def verify_orearlk1(path: str | Path, expected_sha256: bytes | None = None) -> dict:
    buf = Path(path).read_bytes()
    if len(buf) < HEADER_BYTES or buf[:8] != MAGIC:
        raise ValueError("Invalid OREARLK1 magic or truncated header")
    fields = struct.unpack_from("<IIIIIIIIIIIIII", buf, 8)
    (
        ver, flags, dtype, n_layers, W, owner_dim, fddt_dim,
        film_rank, adapter_rank, owner_proj_dim, late_hidden,
        late_stride, data_crc, header_crc,
    ) = fields
    sha256 = buf[64:96]
    late_owner_off, late_frame_off, owner_bytes, frame_bytes = struct.unpack_from("<QQQQ", buf, 96)
    data_start = _align64(HEADER_BYTES + n_layers * ENTRY_BYTES)
    if len(buf) != data_start + owner_bytes + frame_bytes:
        raise ValueError(f"Size mismatch: {len(buf)} != {data_start + owner_bytes + frame_bytes}")
    if flags & FLAG_CRC32:
        c = zlib.crc32(buf[:60])
        c = zlib.crc32(buf[64:data_start], c) & 0xFFFFFFFF
        if c != header_crc:
            raise ValueError(f"Header CRC32 mismatch: {c:#x} != {header_crc:#x}")
        dc = zlib.crc32(buf[data_start:]) & 0xFFFFFFFF
        if dc != data_crc:
            raise ValueError(f"Data CRC32 mismatch: {dc:#x} != {data_crc:#x}")
    if expected_sha256 is not None and sha256 != expected_sha256:
        raise ValueError("Model tensor-table SHA-256 mismatch")
    return {
        "bytes": len(buf),
        "dtype": dtype,
        "n_layers": n_layers,
        "model_width": W,
        "owner_bytes": owner_bytes,
        "frame_bytes": frame_bytes,
        "sha256": sha256.hex(),
    }


def main() -> None:
    ap = argparse.ArgumentParser(description="Build an OREARLK1 Voice Lock sidecar from F.safetensors and a GGUF model.")
    ap.add_argument("--lesson", required=True, help="Path to 32-bit F.safetensors")
    ap.add_argument("--model", required=True, help="Target zapformer-rnnt GGUF file")
    ap.add_argument("--out", required=True, help="Output .orearlk file path")
    ap.add_argument("--dtype", default="q8_0", choices=list(DTYPE_NAMES), help="Weight format (default: q8_0)")
    ap.add_argument("--no-crc", action="store_true", help="Omit CRC32 checksums")
    ap.add_argument("--verify", action="store_true", help="Verify written file after writing")
    args = ap.parse_args()

    model_id = parse_gguf_model_identity(args.model)
    tensors = load_safetensors(args.lesson)
    blob = build_orearlk1(tensors, model_id, dtype=DTYPE_NAMES[args.dtype], with_crc=not args.no_crc)

    out_p = Path(args.out)
    out_p.parent.mkdir(parents=True, exist_ok=True)
    out_p.write_bytes(blob)
    print(
        f"wrote {out_p} ({len(blob):,} bytes = {len(blob)/1e6:.2f} MB, dtype={args.dtype}, "
        f"layers={len(model_id['layer_specs'])}, sha256={model_id['table_sha256'].hex()[:16]}...)"
    )
    if args.verify:
        info = verify_orearlk1(out_p, expected_sha256=model_id["table_sha256"])
        print(
            f"verified ok: owner_region={info['owner_bytes']/1e6:.2f} MB, "
            f"frame_region={info['frame_bytes']/1e6:.2f} MB"
        )


if __name__ == "__main__":
    main()
