#!/usr/bin/env python3
"""ore_addon.py - Convert PEFT-style LoRA .safetensors adapters into OpenRamble
ORLORA01 (.orlora) binary add-on files, and verify a matrix product against NumPy.

Supported base GGUF architectures (auto-detected from `general.architecture`):
  1. `cohere_v2`      -> ORE_ADDON_ARCH_SCRIBE (1) — encoder + writer/decoder
  2. `zapformer-rnnt` -> ORE_ADDON_ARCH_EAR    (2) — encoder
  3. `parakeet`       -> ORE_ADDON_ARCH_VOICE  (3) — encoder

================================================================================
DOCUMENTED LAYER-NAME MAPPING
================================================================================

Before matching, common PEFT wrappers are stripped from tensor keys:
  Prefixes: `base_model.model.`, `model.`, `module.`
  Suffixes: `.lora_A.weight`, `.lora_A.<adapter>.weight`, `.lora_A`,
            `.lora_B.weight`, `.lora_B.<adapter>.weight`, `.lora_B`

1. Scribe (`cohere_v2`) — Encoder (section=0, layer=0..n_layers-1):
   Slot  0 (FF1_UP)   : enc.blocks.{L}.ff1.gate_proj
                        encoder.(layers|blocks).{L}.(ff1|feed_forward1).gate_proj
   Slot  1 (FF1_UP2)  : enc.blocks.{L}.ff1.up_proj
                        encoder.(layers|blocks).{L}.(ff1|feed_forward1).up_proj
   Slot  2 (FF1_DOWN) : enc.blocks.{L}.ff1.down_proj
                        encoder.(layers|blocks).{L}.(ff1|feed_forward1).down_proj
   Slot  3 (ATT_Q)    : enc.blocks.{L}.attn.linear_q
                        encoder.(layers|blocks).{L}.(self_attn|attn).(linear_q|q_proj|q)
   Slot  4 (ATT_K)    : enc.blocks.{L}.attn.linear_k
                        encoder.(layers|blocks).{L}.(self_attn|attn).(linear_k|k_proj|k)
   Slot  5 (ATT_V)    : enc.blocks.{L}.attn.linear_v
                        encoder.(layers|blocks).{L}.(self_attn|attn).(linear_v|v_proj|v)
   Slot  6 (ATT_OUT)  : enc.blocks.{L}.attn.linear_out
                        encoder.(layers|blocks).{L}.(self_attn|attn).(linear_out|o_proj|out_proj|out)
   Slot  7 (FF2_UP)   : enc.blocks.{L}.ff2.gate_proj
                        encoder.(layers|blocks).{L}.(ff2|feed_forward2).gate_proj
   Slot  8 (FF2_UP2)  : enc.blocks.{L}.ff2.up_proj
                        encoder.(layers|blocks).{L}.(ff2|feed_forward2).up_proj
   Slot  9 (FF2_DOWN) : enc.blocks.{L}.ff2.down_proj
                        encoder.(layers|blocks).{L}.(ff2|feed_forward2).down_proj

   Scribe (`cohere_v2`) — Writer / Decoder (section=1, layer=0..n_writers-1):
   Slot  0 (SELF_Q)    : dec.blocks.{L}.self_attn.q       | decoder.(layers|blocks).{L}.self_attn.(q|q_proj)
   Slot  1 (SELF_K)    : dec.blocks.{L}.self_attn.k       | decoder.(layers|blocks).{L}.self_attn.(k|k_proj)
   Slot  2 (SELF_V)    : dec.blocks.{L}.self_attn.v       | decoder.(layers|blocks).{L}.self_attn.(v|v_proj)
   Slot  3 (SELF_OUT)  : dec.blocks.{L}.self_attn.out     | decoder.(layers|blocks).{L}.self_attn.(out|o_proj|out_proj)
   Slot  4 (CROSS_Q)   : dec.blocks.{L}.cross_attn.q      | decoder.(layers|blocks).{L}.(cross_attn|encoder_attn).(q|q_proj)
   Slot  5 (CROSS_K)   : dec.blocks.{L}.cross_attn.k      | decoder.(layers|blocks).{L}.(cross_attn|encoder_attn).(k|k_proj)
   Slot  6 (CROSS_V)   : dec.blocks.{L}.cross_attn.v      | decoder.(layers|blocks).{L}.(cross_attn|encoder_attn).(v|v_proj)
   Slot  7 (CROSS_OUT) : dec.blocks.{L}.cross_attn.out    | decoder.(layers|blocks).{L}.(cross_attn|encoder_attn).(out|o_proj|out_proj)
   Slot  8 (FF_GATE)   : dec.blocks.{L}.ffn.gate_proj     | decoder.(layers|blocks).{L}.(ffn|mlp).gate_proj
   Slot  9 (FF_UP)     : dec.blocks.{L}.ffn.up_proj       | decoder.(layers|blocks).{L}.(ffn|mlp).up_proj
   Slot 10 (FF_DOWN)   : dec.blocks.{L}.ffn.down_proj     | decoder.(layers|blocks).{L}.(ffn|mlp).down_proj

2. Ear (`zapformer-rnnt`) — Encoder (section=0, layer=0..n_layers-1):
   Supports both flat layer indices (`l{L}.*` / `encoder.layers.{L}.*`) and
   Track X's stack-local PEFT names
   `base_model.model.model.encoder.encoder.encoders.{S}.layers.{L}.{matrix}`,
   where `{S}` is mapped to flat layer `stack_offset[S] + L` using `s{S}.rs`
   from the base GGUF:
   Slot  0 (FF1_UP)   : l{L}.ff1a | ...feed_forward1.(in_proj|linear1) | ...ff1.in_proj
   Slot  2 (FF1_DOWN) : l{L}.ff1b | ...feed_forward1.(out_proj|linear2) | ...ff1.out_proj
   Slot  6 (ATT_OUT)  : l{L}.ao   | ...self_attn.out_proj | ...attn.ao
   Slot  7 (FF2_UP)   : l{L}.ff2a | ...feed_forward2.(in_proj|linear1) | ...ff2.in_proj
   Slot  9 (FF2_DOWN) : l{L}.ff2b | ...feed_forward2.(out_proj|linear2) | ...ff2.out_proj
   Slot 10 (ATT_QK)   : l{L}.qk   | ...self_attn.(qk_in_proj|in_proj_qk) | ...attn.qk
   Slot 11 (ATT_VG)   : l{L}.vg   | ...self_attn.(vg_in_proj|in_proj_vg) | ...attn.vg
   Slot 12 (CONV_IN)  : l{L}.ca   | ...conv_module.in_proj | ...conv.in_proj
   Slot 13 (CONV_OUT) : l{L}.cb   | ...conv_module.out_proj | ...conv.out_proj

3. Voice 5.1 (`parakeet` FastConformer) — Encoder (section=0, layer=0..n_layers-1):
   Slot  0 (FF1_UP)   : enc.blocks.{L}.ff1.linear1       | encoder.layers.{L}.(feed_forward1|ff1).linear1
   Slot  2 (FF1_DOWN) : enc.blocks.{L}.ff1.linear2       | encoder.layers.{L}.(feed_forward1|ff1).linear2
   Slot  3 (ATT_Q)    : enc.blocks.{L}.attn.linear_q     | encoder.layers.{L}.(self_attn|attn).(linear_q|q_proj)
   Slot  4 (ATT_K)    : enc.blocks.{L}.attn.linear_k     | encoder.layers.{L}.(self_attn|attn).(linear_k|k_proj)
   Slot  5 (ATT_V)    : enc.blocks.{L}.attn.linear_v     | encoder.layers.{L}.(self_attn|attn).(linear_v|v_proj)
   Slot  6 (ATT_OUT)  : enc.blocks.{L}.attn.linear_out   | encoder.layers.{L}.(self_attn|attn).(linear_out|out_proj|o_proj)
   Slot  7 (FF2_UP)   : enc.blocks.{L}.ff2.linear1       | encoder.layers.{L}.(feed_forward2|ff2).linear1
   Slot  9 (FF2_DOWN) : enc.blocks.{L}.ff2.linear2       | encoder.layers.{L}.(feed_forward2|ff2).linear2
   Slot 12 (CONV_IN)  : enc.blocks.{L}.conv.pointwise1   | encoder.layers.{L}.conv.pointwise_conv1
   Slot 13 (CONV_OUT) : enc.blocks.{L}.conv.pointwise2   | encoder.layers.{L}.conv.pointwise_conv2

================================================================================
USAGE
================================================================================

  # Convert a PEFT adapter directory (or .safetensors file) for a base GGUF:
  python3 ore_addon.py --base model.gguf --peft adapter_model.safetensors --out model.orlora

  # Inspect a base GGUF hash or an existing .orlora file:
  python3 ore_addon.py --inspect-gguf model.gguf
  python3 ore_addon.py --inspect-orlora model.orlora

  # Run built-in self-test (all 3 architectures + NumPy product verification):
  python3 ore_addon.py --self-test
"""

from __future__ import annotations

import argparse
import hashlib
import json
import math
import os
import re
import struct
import sys
import tempfile
import zlib
from pathlib import Path
from typing import Any, BinaryIO

import numpy as np

ORLORA_MAGIC = b"ORLORA01"
ORLORA_VERSION = 1
ORLORA_FLAG_CRC32 = 1
ORLORA_DTYPE_F16 = 1
ORLORA_HEADER_BYTES = 96
ORLORA_ENTRY_BYTES = 40
ORLORA_ALIGN = 64
ORLORA_MIN_RANK = 1
ORLORA_MAX_RANK = 64

ARCH_SCRIBE = 1
ARCH_EAR = 2
ARCH_VOICE = 3

SEC_ENC = 0
SEC_DEC = 1

# Encoder slot IDs (matches engine/include/ore_addon.h)
ENC_FF1_UP = 0
ENC_FF1_UP2 = 1
ENC_FF1_DOWN = 2
ENC_ATT_Q = 3
ENC_ATT_K = 4
ENC_ATT_V = 5
ENC_ATT_OUT = 6
ENC_FF2_UP = 7
ENC_FF2_UP2 = 8
ENC_FF2_DOWN = 9
ENC_ATT_QK = 10
ENC_ATT_VG = 11
ENC_CONV_IN = 12
ENC_CONV_OUT = 13

# Decoder slot IDs (Scribe only)
DEC_SELF_Q = 0
DEC_SELF_K = 1
DEC_SELF_V = 2
DEC_SELF_OUT = 3
DEC_CROSS_Q = 4
DEC_CROSS_K = 5
DEC_CROSS_V = 6
DEC_CROSS_OUT = 7
DEC_FF_GATE = 8
DEC_FF_UP = 9
DEC_FF_DOWN = 10

ARCH_NAMES = {
    ARCH_SCRIBE: "scribe (cohere_v2)",
    ARCH_EAR: "ear (zapformer-rnnt)",
    ARCH_VOICE: "voice (parakeet)",
}

ENC_SLOT_NAMES = {
    ENC_FF1_UP: "ff1_up",
    ENC_FF1_UP2: "ff1_up2",
    ENC_FF1_DOWN: "ff1_down",
    ENC_ATT_Q: "att_q",
    ENC_ATT_K: "att_k",
    ENC_ATT_V: "att_v",
    ENC_ATT_OUT: "att_out",
    ENC_FF2_UP: "ff2_up",
    ENC_FF2_UP2: "ff2_up2",
    ENC_FF2_DOWN: "ff2_down",
    ENC_ATT_QK: "att_qk",
    ENC_ATT_VG: "att_vg",
    ENC_CONV_IN: "conv_in",
    ENC_CONV_OUT: "conv_out",
}

DEC_SLOT_NAMES = {
    DEC_SELF_Q: "self_q",
    DEC_SELF_K: "self_k",
    DEC_SELF_V: "self_v",
    DEC_SELF_OUT: "self_out",
    DEC_CROSS_Q: "cross_q",
    DEC_CROSS_K: "cross_k",
    DEC_CROSS_V: "cross_v",
    DEC_CROSS_OUT: "cross_out",
    DEC_FF_GATE: "ff_gate",
    DEC_FF_UP: "ff_up",
    DEC_FF_DOWN: "ff_down",
}


def align64(n: int) -> int:
    return (n + (ORLORA_ALIGN - 1)) & ~(ORLORA_ALIGN - 1)


# ---- Minimal GGUF reader & ORBASEH1 hash (exact match to ore_addon.c) ------

_GGUF_SCALAR_SIZES = {
    0: 1,  # UINT8
    1: 1,  # INT8
    2: 2,  # UINT16
    3: 2,  # INT16
    4: 4,  # UINT32
    5: 4,  # INT32
    6: 4,  # FLOAT32
    7: 1,  # BOOL
    10: 8,  # UINT64
    11: 8,  # INT64
    12: 8,  # FLOAT64
}


def _read_exact(f: BinaryIO, n: int) -> bytes:
    buf = f.read(n)
    if len(buf) != n:
        raise ValueError(f"unexpected EOF reading {n} bytes from GGUF")
    return buf


def _read_gguf_str(f: BinaryIO) -> str:
    (n,) = struct.unpack("<Q", _read_exact(f, 8))
    return _read_exact(f, n).decode("utf-8", errors="replace")


def _skip_gguf_value(f: BinaryIO, vtype: int) -> Any:
    if vtype == 8:  # STRING
        return _read_gguf_str(f)
    if vtype == 9:  # ARRAY
        elem_type, count = struct.unpack("<IQ", _read_exact(f, 12))
        if elem_type in _GGUF_SCALAR_SIZES:
            f.seek(_GGUF_SCALAR_SIZES[elem_type] * count, os.SEEK_CUR)
            return None
        for _ in range(count):
            _skip_gguf_value(f, elem_type)
        return None
    if vtype == 4:
        return struct.unpack("<I", _read_exact(f, 4))[0]
    if vtype == 5:
        return struct.unpack("<i", _read_exact(f, 4))[0]
    if vtype == 6:
        return struct.unpack("<f", _read_exact(f, 4))[0]
    if vtype in _GGUF_SCALAR_SIZES:
        f.seek(_GGUF_SCALAR_SIZES[vtype], os.SEEK_CUR)
        return None
    raise ValueError(f"unsupported GGUF metadata type {vtype}")


class GGUFInfo:
    def __init__(
        self,
        path: Path,
        file_size: int,
        header_end: int,
        data0: int,
        arch_str: str,
        arch_id: int,
        base_hash: bytes,
        tensors: dict[str, tuple[tuple[int, ...], int, int]],
    ) -> None:
        self.path = path
        self.file_size = file_size
        self.header_end = header_end
        self.data0 = data0
        self.arch_str = arch_str
        self.arch_id = arch_id
        self.base_hash = base_hash
        # name -> (dims, ggml_type, byte_offset_from_data0)
        self.tensors = tensors
        # For Ear (`zapformer-rnnt`), compute per-stack starting flat layer index from s{k}.rs
        self.ear_stack_offsets: list[int] = []
        if arch_id == ARCH_EAR:
            off_l = 0
            for s in range(16):
                key = f"s{s}.rs"
                if key not in tensors:
                    break
                self.ear_stack_offsets.append(off_l)
                dims_rs = tensors[key][0]
                off_l += max(0, int(dims_rs[0]) - 1)


def inspect_gguf(path: Path) -> GGUFInfo:
    file_size = path.stat().st_size
    with path.open("rb") as f:
        magic = _read_exact(f, 4)
        if magic != b"GGUF":
            raise ValueError(f"{path}: not a GGUF file")
        version, n_tensors, n_kv = struct.unpack("<IQQ", _read_exact(f, 20))
        if version not in (2, 3):
            raise ValueError(f"{path}: unsupported GGUF version {version}")

        alignment = 32
        arch_str = ""
        for _ in range(n_kv):
            k = _read_gguf_str(f)
            (vtype,) = struct.unpack("<I", _read_exact(f, 4))
            val = _skip_gguf_value(f, vtype)
            if k == "general.alignment" and isinstance(val, int) and val > 0:
                alignment = val
            elif k == "general.architecture" and isinstance(val, str):
                arch_str = val

        tensors: dict[str, tuple[tuple[int, ...], int, int]] = {}
        for _ in range(n_tensors):
            name = _read_gguf_str(f)
            (n_dims,) = struct.unpack("<I", _read_exact(f, 4))
            dims = struct.unpack(f"<{n_dims}Q", _read_exact(f, 8 * n_dims))
            ttype, offset = struct.unpack("<IQ", _read_exact(f, 12))
            tensors[name] = (dims, ttype, offset)

        header_end = f.tell()
        data0 = (header_end + alignment - 1) // alignment * alignment

        # Exact "ORBASEH1" base fingerprint matching ore_addon_gguf_hash() in ore_addon.c
        f.seek(0)
        hdr_sha = hashlib.sha256(_read_exact(f, header_end)).digest()
        tail_len = file_size - header_end
        h = hashlib.sha256()
        h.update(b"ORBASEH1")
        h.update(struct.pack("<QQ", file_size, header_end))
        h.update(hdr_sha)
        if tail_len <= 16384:
            if tail_len > 0:
                f.seek(header_end)
                h.update(_read_exact(f, tail_len))
        else:
            span = tail_len - 256
            q, r = divmod(span, 63)
            for i in range(64):
                off = header_end + q * i + (r * i) // 63
                f.seek(off)
                h.update(_read_exact(f, 256))
        base_hash = h.digest()

    if arch_str == "cohere_v2":
        arch_id = ARCH_SCRIBE
    elif arch_str == "zapformer-rnnt":
        arch_id = ARCH_EAR
    elif arch_str == "parakeet":
        arch_id = ARCH_VOICE
    else:
        raise ValueError(f"{path}: unsupported GGUF architecture '{arch_str}'")

    return GGUFInfo(
        path=path,
        file_size=file_size,
        header_end=header_end,
        data0=data0,
        arch_str=arch_str,
        arch_id=arch_id,
        base_hash=base_hash,
        tensors=tensors,
    )


def gguf_slot_tensor_name(arch_id: int, section: int, layer: int, slot: int) -> str:
    if arch_id == ARCH_SCRIBE:
        if section == SEC_ENC:
            m = {
                ENC_FF1_UP: "ff1.gate_proj.weight",
                ENC_FF1_UP2: "ff1.up_proj.weight",
                ENC_FF1_DOWN: "ff1.down_proj.weight",
                ENC_ATT_Q: "attn.linear_q.weight",
                ENC_ATT_K: "attn.linear_k.weight",
                ENC_ATT_V: "attn.linear_v.weight",
                ENC_ATT_OUT: "attn.linear_out.weight",
                ENC_FF2_UP: "ff2.gate_proj.weight",
                ENC_FF2_UP2: "ff2.up_proj.weight",
                ENC_FF2_DOWN: "ff2.down_proj.weight",
                ENC_CONV_IN: "conv.pointwise1.weight",
                ENC_CONV_OUT: "conv.pointwise2.weight",
            }
            return f"enc.blocks.{layer}.{m[slot]}"
        m_dec = {
            DEC_SELF_Q: "self_attn.q.weight",
            DEC_SELF_K: "self_attn.k.weight",
            DEC_SELF_V: "self_attn.v.weight",
            DEC_SELF_OUT: "self_attn.out.weight",
            DEC_CROSS_Q: "cross_attn.q.weight",
            DEC_CROSS_K: "cross_attn.k.weight",
            DEC_CROSS_V: "cross_attn.v.weight",
            DEC_CROSS_OUT: "cross_attn.out.weight",
            DEC_FF_GATE: "ffn.gate_proj.weight",
            DEC_FF_UP: "ffn.up_proj.weight",
            DEC_FF_DOWN: "ffn.down_proj.weight",
        }
        return f"dec.blocks.{layer}.{m_dec[slot]}"
    if arch_id == ARCH_EAR:
        m_ear = {
            ENC_FF1_UP: "ff1a.w",
            ENC_FF1_DOWN: "ff1b.w",
            ENC_ATT_QK: "qk.w",
            ENC_ATT_VG: "vg.w",
            ENC_ATT_OUT: "ao.w",
            ENC_FF2_UP: "ff2a.w",
            ENC_FF2_DOWN: "ff2b.w",
            ENC_CONV_IN: "ca.w",
            ENC_CONV_OUT: "cb.w",
        }
        return f"l{layer}.{m_ear[slot]}"
    if arch_id == ARCH_VOICE:
        m_v = {
            ENC_FF1_UP: "ff1.linear1.weight",
            ENC_FF1_DOWN: "ff1.linear2.weight",
            ENC_ATT_Q: "attn.linear_q.weight",
            ENC_ATT_K: "attn.linear_k.weight",
            ENC_ATT_V: "attn.linear_v.weight",
            ENC_ATT_OUT: "attn.linear_out.weight",
            ENC_FF2_UP: "ff2.linear1.weight",
            ENC_FF2_DOWN: "ff2.linear2.weight",
            ENC_CONV_IN: "conv.pointwise1.weight",
            ENC_CONV_OUT: "conv.pointwise2.weight",
        }
        return f"enc.blocks.{layer}.{m_v[slot]}"
    raise ValueError(f"unknown arch {arch_id}")


# ---- Layer-name mapping from PEFT keys to (section, layer, slot) -----------

_PREFIX_RE = re.compile(r"^(?:base_model\.model\.|model\.|module\.)+")
_LORA_SUFFIX_RE = re.compile(
    r"^(?P<stem>.+?)\.(?P<ab>lora_[AB])(?:\.[^.]+)?(?:\.weight)?$"
)

_SCRIBE_ENC_MAP = {
    "ff1.gate_proj": ENC_FF1_UP,
    "feed_forward1.gate_proj": ENC_FF1_UP,
    "ff1.up_proj": ENC_FF1_UP2,
    "feed_forward1.up_proj": ENC_FF1_UP2,
    "ff1.down_proj": ENC_FF1_DOWN,
    "feed_forward1.down_proj": ENC_FF1_DOWN,
    "attn.linear_q": ENC_ATT_Q,
    "attn.q_proj": ENC_ATT_Q,
    "attn.q": ENC_ATT_Q,
    "self_attn.linear_q": ENC_ATT_Q,
    "self_attn.q_proj": ENC_ATT_Q,
    "self_attn.q": ENC_ATT_Q,
    "attn.linear_k": ENC_ATT_K,
    "attn.k_proj": ENC_ATT_K,
    "attn.k": ENC_ATT_K,
    "self_attn.linear_k": ENC_ATT_K,
    "self_attn.k_proj": ENC_ATT_K,
    "self_attn.k": ENC_ATT_K,
    "attn.linear_v": ENC_ATT_V,
    "attn.v_proj": ENC_ATT_V,
    "attn.v": ENC_ATT_V,
    "self_attn.linear_v": ENC_ATT_V,
    "self_attn.v_proj": ENC_ATT_V,
    "self_attn.v": ENC_ATT_V,
    "attn.linear_out": ENC_ATT_OUT,
    "attn.out_proj": ENC_ATT_OUT,
    "attn.o_proj": ENC_ATT_OUT,
    "attn.out": ENC_ATT_OUT,
    "self_attn.linear_out": ENC_ATT_OUT,
    "self_attn.out_proj": ENC_ATT_OUT,
    "self_attn.o_proj": ENC_ATT_OUT,
    "self_attn.out": ENC_ATT_OUT,
    "ff2.gate_proj": ENC_FF2_UP,
    "feed_forward2.gate_proj": ENC_FF2_UP,
    "ff2.up_proj": ENC_FF2_UP2,
    "feed_forward2.up_proj": ENC_FF2_UP2,
    "ff2.down_proj": ENC_FF2_DOWN,
    "feed_forward2.down_proj": ENC_FF2_DOWN,
    "conv.pointwise1": ENC_CONV_IN,
    "conv.pointwise_conv1": ENC_CONV_IN,
    "conv_module.in_proj": ENC_CONV_IN,
    "conv.pointwise2": ENC_CONV_OUT,
    "conv.pointwise_conv2": ENC_CONV_OUT,
    "conv_module.out_proj": ENC_CONV_OUT,
}

_SCRIBE_DEC_MAP = {
    "self_attn.q": DEC_SELF_Q,
    "self_attn.q_proj": DEC_SELF_Q,
    "self_attn.k": DEC_SELF_K,
    "self_attn.k_proj": DEC_SELF_K,
    "self_attn.v": DEC_SELF_V,
    "self_attn.v_proj": DEC_SELF_V,
    "self_attn.out": DEC_SELF_OUT,
    "self_attn.o_proj": DEC_SELF_OUT,
    "self_attn.out_proj": DEC_SELF_OUT,
    "cross_attn.q": DEC_CROSS_Q,
    "cross_attn.q_proj": DEC_CROSS_Q,
    "encoder_attn.q_proj": DEC_CROSS_Q,
    "cross_attn.k": DEC_CROSS_K,
    "cross_attn.k_proj": DEC_CROSS_K,
    "encoder_attn.k_proj": DEC_CROSS_K,
    "cross_attn.v": DEC_CROSS_V,
    "cross_attn.v_proj": DEC_CROSS_V,
    "encoder_attn.v_proj": DEC_CROSS_V,
    "cross_attn.out": DEC_CROSS_OUT,
    "cross_attn.o_proj": DEC_CROSS_OUT,
    "cross_attn.out_proj": DEC_CROSS_OUT,
    "encoder_attn.o_proj": DEC_CROSS_OUT,
    "encoder_attn.out_proj": DEC_CROSS_OUT,
    "ffn.gate_proj": DEC_FF_GATE,
    "mlp.gate_proj": DEC_FF_GATE,
    "ffn.up_proj": DEC_FF_UP,
    "mlp.up_proj": DEC_FF_UP,
    "ffn.down_proj": DEC_FF_DOWN,
    "mlp.down_proj": DEC_FF_DOWN,
}

_EAR_ENC_MAP = {
    "ff1a": ENC_FF1_UP,
    "ff1.in_proj": ENC_FF1_UP,
    "feed_forward1.in_proj": ENC_FF1_UP,
    "feed_forward1.linear1": ENC_FF1_UP,
    "ff1b": ENC_FF1_DOWN,
    "ff1.out_proj": ENC_FF1_DOWN,
    "feed_forward1.out_proj": ENC_FF1_DOWN,
    "feed_forward1.linear2": ENC_FF1_DOWN,
    "qk": ENC_ATT_QK,
    "attn.qk": ENC_ATT_QK,
    "self_attn.qk_in_proj": ENC_ATT_QK,
    "self_attn.in_proj_qk": ENC_ATT_QK,
    "vg": ENC_ATT_VG,
    "attn.vg": ENC_ATT_VG,
    "self_attn.vg_in_proj": ENC_ATT_VG,
    "self_attn.in_proj_vg": ENC_ATT_VG,
    "ao": ENC_ATT_OUT,
    "attn.ao": ENC_ATT_OUT,
    "self_attn.out_proj": ENC_ATT_OUT,
    "ca": ENC_CONV_IN,
    "conv.in_proj": ENC_CONV_IN,
    "conv_module.in_proj": ENC_CONV_IN,
    "cb": ENC_CONV_OUT,
    "conv.out_proj": ENC_CONV_OUT,
    "conv_module.out_proj": ENC_CONV_OUT,
    "ff2a": ENC_FF2_UP,
    "ff2.in_proj": ENC_FF2_UP,
    "feed_forward2.in_proj": ENC_FF2_UP,
    "feed_forward2.linear1": ENC_FF2_UP,
    "ff2b": ENC_FF2_DOWN,
    "ff2.out_proj": ENC_FF2_DOWN,
    "feed_forward2.out_proj": ENC_FF2_DOWN,
    "feed_forward2.linear2": ENC_FF2_DOWN,
}

_VOICE_ENC_MAP = {
    "ff1.linear1": ENC_FF1_UP,
    "feed_forward1.linear1": ENC_FF1_UP,
    "ff1.linear2": ENC_FF1_DOWN,
    "feed_forward1.linear2": ENC_FF1_DOWN,
    "attn.linear_q": ENC_ATT_Q,
    "self_attn.linear_q": ENC_ATT_Q,
    "attn.q_proj": ENC_ATT_Q,
    "self_attn.q_proj": ENC_ATT_Q,
    "attn.linear_k": ENC_ATT_K,
    "self_attn.linear_k": ENC_ATT_K,
    "attn.k_proj": ENC_ATT_K,
    "self_attn.k_proj": ENC_ATT_K,
    "attn.linear_v": ENC_ATT_V,
    "self_attn.linear_v": ENC_ATT_V,
    "attn.v_proj": ENC_ATT_V,
    "self_attn.v_proj": ENC_ATT_V,
    "attn.linear_out": ENC_ATT_OUT,
    "self_attn.linear_out": ENC_ATT_OUT,
    "attn.out_proj": ENC_ATT_OUT,
    "self_attn.out_proj": ENC_ATT_OUT,
    "attn.o_proj": ENC_ATT_OUT,
    "self_attn.o_proj": ENC_ATT_OUT,
    "ff2.linear1": ENC_FF2_UP,
    "feed_forward2.linear1": ENC_FF2_UP,
    "ff2.linear2": ENC_FF2_DOWN,
    "feed_forward2.linear2": ENC_FF2_DOWN,
    "conv.pointwise1": ENC_CONV_IN,
    "conv.pointwise_conv1": ENC_CONV_IN,
    "conv.pointwise2": ENC_CONV_OUT,
    "conv.pointwise_conv2": ENC_CONV_OUT,
}


def map_module_name(
    arch_id: int, raw_stem: str, ear_stack_offsets: list[int] | None = None
) -> tuple[int, int, int]:
    """Maps a PEFT module stem (prefixes/lora_A/B already stripped) to (section, layer, slot)."""
    stem = _PREFIX_RE.sub("", raw_stem)
    if arch_id == ARCH_SCRIBE:
        m = re.match(r"^(?:enc|encoder|conformer)\.(?:blocks|layers)\.(\d+)\.(.+)$", stem)
        if m:
            layer, sub = int(m.group(1)), m.group(2)
            if sub in _SCRIBE_ENC_MAP:
                return (SEC_ENC, layer, _SCRIBE_ENC_MAP[sub])
        m = re.match(r"^(?:dec|decoder)\.(?:blocks|layers)\.(\d+)\.(.+)$", stem)
        if m:
            layer, sub = int(m.group(1)), m.group(2)
            if sub in _SCRIBE_DEC_MAP:
                return (SEC_DEC, layer, _SCRIBE_DEC_MAP[sub])
        raise ValueError(f"unrecognized Scribe (cohere_v2) LoRA target: '{raw_stem}'")

    if arch_id == ARCH_EAR:
        # Track X stacked Zapformer PEFT naming:
        #   [encoder.]encoder.encoders.{stack}.layers.{layer}.{matrix}
        m = re.match(r"^(?:encoder\.)*encoders\.(\d+)\.layers\.(\d+)\.(.+)$", stem)
        if m:
            stack_idx, local_layer, sub = int(m.group(1)), int(m.group(2)), m.group(3)
            if sub in _EAR_ENC_MAP:
                if not ear_stack_offsets or stack_idx >= len(ear_stack_offsets):
                    raise ValueError(
                        f"stack {stack_idx} not found in base GGUF s*.rs metadata (offsets={ear_stack_offsets})"
                    )
                return (SEC_ENC, ear_stack_offsets[stack_idx] + local_layer, _EAR_ENC_MAP[sub])
        m = re.match(r"^(?:l(\d+)|encoder\.(?:layers|blocks)\.(\d+))\.(.+)$", stem)
        if m:
            layer = int(m.group(1) if m.group(1) is not None else m.group(2))
            sub = m.group(3)
            if sub in _EAR_ENC_MAP:
                return (SEC_ENC, layer, _EAR_ENC_MAP[sub])
        raise ValueError(f"unrecognized Ear (zapformer-rnnt) LoRA target: '{raw_stem}'")

    if arch_id == ARCH_VOICE:
        m = re.match(r"^(?:enc|encoder|conformer)\.(?:blocks|layers)\.(\d+)\.(.+)$", stem)
        if m:
            layer, sub = int(m.group(1)), m.group(2)
            if sub in _VOICE_ENC_MAP:
                return (SEC_ENC, layer, _VOICE_ENC_MAP[sub])
        raise ValueError(f"unrecognized Voice 5.1 (parakeet) LoRA target: '{raw_stem}'")

    raise ValueError(f"unsupported arch {arch_id}")


# ---- Pure-Python + NumPy .safetensors reader/writer ------------------------

def read_safetensors(path: Path) -> tuple[dict[str, np.ndarray], dict[str, str]]:
    with path.open("rb") as f:
        (hdr_len,) = struct.unpack("<Q", _read_exact(f, 8))
        header = json.loads(_read_exact(f, hdr_len).decode("utf-8"))
        data_base = 8 + hdr_len
        sf_meta: dict[str, str] = {}
        if isinstance(header.get("__metadata__"), dict):
            sf_meta = {str(k): str(v) for k, v in header["__metadata__"].items()}
        out: dict[str, np.ndarray] = {}
        for name, meta in header.items():
            if name == "__metadata__":
                continue
            dtype_str = meta["dtype"]
            shape = tuple(int(x) for x in meta["shape"])
            start, end = int(meta["data_offsets"][0]), int(meta["data_offsets"][1])
            f.seek(data_base + start)
            raw = _read_exact(f, end - start)
            if dtype_str == "F32":
                arr = np.frombuffer(raw, dtype="<f4").reshape(shape).copy()
            elif dtype_str == "F16":
                arr = np.frombuffer(raw, dtype="<f2").reshape(shape).astype(np.float32)
            elif dtype_str == "BF16":
                u16 = np.frombuffer(raw, dtype="<u2").reshape(shape)
                u32 = u16.astype(np.uint32) << 16
                arr = u32.view(np.float32).copy()
            elif dtype_str == "F64":
                arr = np.frombuffer(raw, dtype="<f8").reshape(shape).astype(np.float32)
            else:
                raise ValueError(f"{path}: unsupported safetensors dtype '{dtype_str}' on '{name}'")
            out[name] = arr
    return out, sf_meta


def write_safetensors(path: Path, tensors: dict[str, np.ndarray]) -> None:
    header: dict[str, Any] = {}
    blobs: list[bytes] = []
    offset = 0
    for name, arr in tensors.items():
        if arr.dtype == np.float16:
            dt = "F16"
            raw = np.ascontiguousarray(arr, dtype="<f2").tobytes()
        else:
            dt = "F32"
            raw = np.ascontiguousarray(arr, dtype="<f4").tobytes()
        header[name] = {
            "dtype": dt,
            "shape": list(arr.shape),
            "data_offsets": [offset, offset + len(raw)],
        }
        blobs.append(raw)
        offset += len(raw)
    hdr_bytes = json.dumps(header, separators=(",", ":")).encode("utf-8")
    with path.open("wb") as f:
        f.write(struct.pack("<Q", len(hdr_bytes)))
        f.write(hdr_bytes)
        for blob in blobs:
            f.write(blob)


# ---- ORLORA01 packer & reader ----------------------------------------------

def resolve_scale(
    stem: str,
    rank: int,
    config: dict[str, Any] | None,
    sf_meta: dict[str, str] | None,
    override_scale: float | None,
    override_alpha: float | None,
) -> float:
    if override_scale is not None:
        return float(override_scale)
    if override_alpha is not None:
        return float(override_alpha) / float(rank)
    if sf_meta:
        if "scale" in sf_meta:
            return float(sf_meta["scale"])
        if "lora_alpha" in sf_meta:
            return float(sf_meta["lora_alpha"]) / float(rank)
    if config:
        alpha = float(config.get("lora_alpha", rank))
        use_rslora = bool(config.get("use_rslora", False))
        # PEFT alpha_pattern matches by module suffix/key
        alpha_pattern = config.get("alpha_pattern") or {}
        for pat, pat_alpha in alpha_pattern.items():
            if stem == pat or stem.endswith("." + pat) or stem.endswith(pat):
                alpha = float(pat_alpha)
                break
        return alpha / math.sqrt(float(rank)) if use_rslora else alpha / float(rank)
    return 1.0


def pack_orlora(
    arch_id: int,
    base_hash: bytes,
    entries: list[dict[str, Any]],
) -> bytes:
    if len(base_hash) != 32:
        raise ValueError("base_hash must be 32 bytes")
    if not entries or len(entries) > 1024:
        raise ValueError(f"entry count must be 1..1024 (got {len(entries)})")

    entries = sorted(entries, key=lambda e: (e["section"], e["layer"], e["slot"]))
    # Reject duplicates
    for i in range(1, len(entries)):
        k0 = (entries[i - 1]["section"], entries[i - 1]["layer"], entries[i - 1]["slot"])
        k1 = (entries[i]["section"], entries[i]["layer"], entries[i]["slot"])
        if k0 == k1:
            raise ValueError(f"duplicate target {k1}")

    n = len(entries)
    data_start = align64(ORLORA_HEADER_BYTES + n * ORLORA_ENTRY_BYTES)
    dir_pad = data_start - (ORLORA_HEADER_BYTES + n * ORLORA_ENTRY_BYTES)

    dir_bytes = bytearray()
    data_bytes = bytearray()
    for e in entries:
        rank = int(e["rank"])
        in_dim = int(e["in_dim"])
        out_dim = int(e["out_dim"])
        scale = float(e["scale"])
        if not (ORLORA_MIN_RANK <= rank <= ORLORA_MAX_RANK):
            raise ValueError(f"rank {rank} outside {ORLORA_MIN_RANK}..{ORLORA_MAX_RANK}")
        if not math.isfinite(scale):
            raise ValueError(f"non-finite scale {scale}")

        a_f16 = np.ascontiguousarray(e["a"], dtype="<f2")
        b_f16 = np.ascontiguousarray(e["b"], dtype="<f2")
        if a_f16.shape != (rank, in_dim):
            raise ValueError(f"A shape {a_f16.shape} != ({rank}, {in_dim})")
        if b_f16.shape != (out_dim, rank):
            raise ValueError(f"B shape {b_f16.shape} != ({out_dim}, {rank})")
        if not np.all(np.isfinite(a_f16)) or not np.all(np.isfinite(b_f16)):
            raise ValueError(
                f"non-finite FP16 weight in sec={e['section']} layer={e['layer']} slot={e['slot']}"
            )

        a_off = len(data_bytes)
        a_raw = a_f16.tobytes()
        data_bytes.extend(a_raw)
        data_bytes.extend(b"\x00" * (align64(len(a_raw)) - len(a_raw)))

        b_off = len(data_bytes)
        b_raw = b_f16.tobytes()
        data_bytes.extend(b_raw)
        data_bytes.extend(b"\x00" * (align64(len(b_raw)) - len(b_raw)))

        dir_bytes.extend(
            struct.pack(
                "<HHHHIIfIQQ",
                int(e["section"]),
                int(e["layer"]),
                int(e["slot"]),
                rank,
                in_dim,
                out_dim,
                scale,
                0,
                a_off,
                b_off,
            )
        )

    data_crc32 = zlib.crc32(data_bytes) & 0xFFFFFFFF
    hdr_prefix = struct.pack(
        "<8sIIIIIII",
        ORLORA_MAGIC,
        ORLORA_VERSION,
        ORLORA_FLAG_CRC32,
        arch_id,
        ORLORA_DTYPE_F16,
        n,
        0,
        data_crc32,
    )
    hdr_suffix = base_hash + struct.pack("<QQQ", len(data_bytes), 0, 0)
    tail_hdr = hdr_suffix + dir_bytes + (b"\x00" * dir_pad)
    header_crc32 = zlib.crc32(hdr_prefix + tail_hdr) & 0xFFFFFFFF
    return hdr_prefix + struct.pack("<I", header_crc32) + tail_hdr + bytes(data_bytes)


def read_orlora(path: Path) -> dict[str, Any]:
    blob = path.read_bytes()
    if len(blob) < ORLORA_HEADER_BYTES:
        raise ValueError("orlora file too small")
    magic, version, flags, arch, dtype, n_entries, r0, dcrc, hcrc = struct.unpack_from(
        "<8sIIIIIIII", blob, 0
    )
    if magic != ORLORA_MAGIC:
        raise ValueError(f"bad magic {magic!r}")
    if version != ORLORA_VERSION:
        raise ValueError(f"unsupported version {version}")
    if dtype != ORLORA_DTYPE_F16:
        raise ValueError(f"unsupported dtype {dtype}")
    base_hash = blob[40:72]
    (data_bytes, r1, r2) = struct.unpack_from("<QQQ", blob, 72)
    if r0 or r1 or r2:
        raise ValueError("nonzero reserved header fields")
    data_start = align64(ORLORA_HEADER_BYTES + n_entries * ORLORA_ENTRY_BYTES)
    if len(blob) != data_start + data_bytes:
        raise ValueError(f"size mismatch: {len(blob)} != {data_start + data_bytes}")
    if flags & ORLORA_FLAG_CRC32:
        got_h = zlib.crc32(blob[:36] + blob[40:data_start]) & 0xFFFFFFFF
        if got_h != hcrc:
            raise ValueError(f"header CRC32 mismatch ({got_h:#x} != {hcrc:#x})")
        got_d = zlib.crc32(blob[data_start:]) & 0xFFFFFFFF
        if got_d != dcrc:
            raise ValueError(f"data CRC32 mismatch ({got_d:#x} != {dcrc:#x})")

    entries = []
    for i in range(n_entries):
        sec, layer, slot, rank, in_dim, out_dim, scale, res, a_off, b_off = struct.unpack_from(
            "<HHHHIIfIQQ", blob, ORLORA_HEADER_BYTES + i * ORLORA_ENTRY_BYTES
        )
        if res != 0:
            raise ValueError("nonzero entry reserved field")
        a = np.frombuffer(
            blob, dtype="<f2", count=rank * in_dim, offset=data_start + a_off
        ).reshape((rank, in_dim)).copy()
        b = np.frombuffer(
            blob, dtype="<f2", count=out_dim * rank, offset=data_start + b_off
        ).reshape((out_dim, rank)).copy()
        entries.append(
            {
                "section": sec,
                "layer": layer,
                "slot": slot,
                "rank": rank,
                "in_dim": in_dim,
                "out_dim": out_dim,
                "scale": scale,
                "a": a,
                "b": b,
            }
        )
    return {
        "arch": arch,
        "flags": flags,
        "base_hash": base_hash,
        "entries": entries,
    }


def _maybe_read_base_f32_matrix(gguf: GGUFInfo, tname: str, in_dim: int, out_dim: int) -> np.ndarray | None:
    if tname not in gguf.tensors:
        return None
    dims, ttype, off = gguf.tensors[tname]
    if dims != (in_dim, out_dim) or ttype not in (0, 1):  # F32=0, F16=1
        return None
    with gguf.path.open("rb") as f:
        f.seek(gguf.data0 + off)
        if ttype == 0:
            raw = _read_exact(f, in_dim * out_dim * 4)
            return np.frombuffer(raw, dtype="<f4").reshape((out_dim, in_dim)).astype(np.float64)
        raw = _read_exact(f, in_dim * out_dim * 2)
        return np.frombuffer(raw, dtype="<f2").reshape((out_dim, in_dim)).astype(np.float64)


def verify_matrix_product_numpy(
    gguf: GGUFInfo,
    orlora_path: Path,
    src_pairs: dict[tuple[int, int, int], tuple[np.ndarray, np.ndarray, float]],
) -> tuple[float, float]:
    """Reads the written .orlora file back and compares one full matrix product
    y = W x + s * B (A x) against a NumPy float64 reference computed from the
    source .safetensors weights. Returns (max_abs_err_vs_f16, max_abs_err_vs_src)."""
    parsed = read_orlora(orlora_path)
    if parsed["arch"] != gguf.arch_id:
        raise AssertionError("arch mismatch in written .orlora")
    if parsed["base_hash"] != gguf.base_hash:
        raise AssertionError("base_hash mismatch in written .orlora")

    e = parsed["entries"][0]
    key = (e["section"], e["layer"], e["slot"])
    src_a, src_b, src_scale = src_pairs[key]
    in_dim, out_dim = e["in_dim"], e["out_dim"]
    tname = gguf_slot_tensor_name(gguf.arch_id, e["section"], e["layer"], e["slot"])

    rng = np.random.default_rng(42)
    W = _maybe_read_base_f32_matrix(gguf, tname, in_dim, out_dim)
    if W is None:
        W = rng.standard_normal((out_dim, in_dim), dtype=np.float64) * (1.0 / math.sqrt(in_dim))
    X = rng.standard_normal((5, in_dim), dtype=np.float64)

    # Engine formula from the .orlora FP16 blobs:
    A_or = e["a"].astype(np.float64)
    B_or = e["b"].astype(np.float64)
    s_or = float(e["scale"])
    Z_or = X @ A_or.T
    Y_or = (X @ W.T) + s_or * (Z_or @ B_or.T)

    # Exact fused W_eff = W + s * (B @ A) check (tests associative equivalence):
    W_eff = W + s_or * (B_or @ A_or)
    Y_fused = X @ W_eff.T
    err_exact = float(np.max(np.abs(Y_or - Y_fused)))

    # Source PEFT float32/bf16 weights check (tests FP16 quantization fidelity):
    Y_src = (X @ W.T) + float(src_scale) * ((X @ src_a.astype(np.float64).T) @ src_b.astype(np.float64).T)
    err_vs_src = float(np.max(np.abs(Y_or - Y_src)))
    return err_exact, err_vs_src


def convert(
    base_gguf: Path,
    peft_path: Path,
    out_path: Path,
    config_path: Path | None = None,
    override_scale: float | None = None,
    override_alpha: float | None = None,
    strict_unknown: bool = True,
    run_check: bool = True,
) -> dict[str, Any]:
    gguf = inspect_gguf(base_gguf)

    if peft_path.is_dir():
        sf_path = peft_path / "adapter_model.safetensors"
        if config_path is None and (peft_path / "adapter_config.json").is_file():
            config_path = peft_path / "adapter_config.json"
    else:
        sf_path = peft_path
        if config_path is None and (peft_path.parent / "adapter_config.json").is_file():
            config_path = peft_path.parent / "adapter_config.json"

    config: dict[str, Any] | None = None
    if config_path is not None and config_path.is_file():
        config = json.loads(config_path.read_text(encoding="utf-8"))

    tensors, sf_meta = read_safetensors(sf_path)
    grouped: dict[str, dict[str, np.ndarray]] = {}
    for k, arr in tensors.items():
        m = _LORA_SUFFIX_RE.match(k)
        if not m:
            if strict_unknown:
                raise ValueError(f"unexpected non-LoRA tensor '{k}' in {sf_path}")
            continue
        grouped.setdefault(m.group("stem"), {})[m.group("ab")] = arr

    entries: list[dict[str, Any]] = []
    src_pairs: dict[tuple[int, int, int], tuple[np.ndarray, np.ndarray, float]] = {}

    for stem, pair in sorted(grouped.items()):
        if "lora_A" not in pair or "lora_B" not in pair:
            raise ValueError(f"incomplete LoRA pair for '{stem}': keys={list(pair.keys())}")
        sec, layer, slot = map_module_name(gguf.arch_id, stem, gguf.ear_stack_offsets)
        tname = gguf_slot_tensor_name(gguf.arch_id, sec, layer, slot)
        if tname not in gguf.tensors:
            raise ValueError(f"base GGUF has no tensor '{tname}' for '{stem}'")
        dims, _, _ = gguf.tensors[tname]
        if len(dims) == 2:
            exp_in, exp_out = int(dims[0]), int(dims[1])
        elif len(dims) == 3 and dims[0] == 1:
            exp_in, exp_out = int(dims[1]), int(dims[2])
        else:
            raise ValueError(f"expected 2D/1xKxN base tensor '{tname}', got dims={dims}")

        a = pair["lora_A"]
        b = pair["lora_B"]
        if a.ndim != 2 or b.ndim != 2:
            raise ValueError(f"expected 2D LoRA weights for '{stem}', got A={a.shape}, B={b.shape}")
        rank = int(a.shape[0])
        if a.shape != (rank, exp_in) or b.shape != (exp_out, rank):
            raise ValueError(
                f"shape mismatch for '{stem}' ({tname}): got A={a.shape}, B={b.shape}; "
                f"expected A=({rank}, {exp_in}), B=({exp_out}, {rank})"
            )
        scale = resolve_scale(stem, rank, config, sf_meta, override_scale, override_alpha)
        entries.append(
            {
                "section": sec,
                "layer": layer,
                "slot": slot,
                "rank": rank,
                "in_dim": exp_in,
                "out_dim": exp_out,
                "scale": scale,
                "a": a.astype(np.float16),
                "b": b.astype(np.float16),
            }
        )
        src_pairs[(sec, layer, slot)] = (a, b, scale)

    blob = pack_orlora(gguf.arch_id, gguf.base_hash, entries)
    out_path.write_bytes(blob)

    res: dict[str, Any] = {
        "arch": ARCH_NAMES[gguf.arch_id],
        "base_hash": gguf.base_hash.hex(),
        "entries": len(entries),
        "bytes": len(blob),
    }
    if run_check:
        err_exact, err_src = verify_matrix_product_numpy(gguf, out_path, src_pairs)
        res["numpy_err_exact"] = err_exact
        res["numpy_err_vs_src"] = err_src
        if err_exact > 1e-10:
            raise AssertionError(f"NumPy matrix product exactness check failed: {err_exact:.3e}")
        if err_src > 5e-2:
            raise AssertionError(f"NumPy matrix product FP16 fidelity check failed: {err_src:.3e}")
    return res


# ---- Self-test (no external models or builds required) ---------------------

def _write_min_gguf(path: Path, arch: str, tensors: list[tuple[str, np.ndarray]], pad_tail: int = 0) -> None:
    def gg_str(s: str) -> bytes:
        b = s.encode("utf-8")
        return struct.pack("<Q", len(b)) + b

    kv = bytearray()
    kv.extend(gg_str("general.architecture") + struct.pack("<I", 8) + gg_str(arch))
    kv.extend(gg_str("general.alignment") + struct.pack("<II", 4, 32))

    hdr = bytearray(b"GGUF" + struct.pack("<IQQ", 3, len(tensors), 2) + kv)
    off = 0
    for name, arr in tensors:
        raw_n = arr.size * 4
        # GGUF dims[0]=in_dim, dims[1]=out_dim for arr shape (out_dim, in_dim)
        out_dim, in_dim = arr.shape
        hdr.extend(gg_str(name) + struct.pack("<IQQIQ", 2, in_dim, out_dim, 0, off))
        off = (off + raw_n + 31) & ~31
    if len(hdr) & 31:
        hdr.extend(b"\x00" * (32 - (len(hdr) & 31)))

    with path.open("wb") as f:
        f.write(hdr)
        for _, arr in tensors:
            raw = np.ascontiguousarray(arr, dtype="<f4").tobytes()
            f.write(raw)
            if len(raw) & 31:
                f.write(b"\x00" * (32 - (len(raw) & 31)))
        if pad_tail > 0:
            f.write(b"\x2a" * pad_tail)


def run_self_test() -> None:
    rng = np.random.default_rng(12345)
    with tempfile.TemporaryDirectory(prefix="ore_addon_py_") as td:
        root = Path(td)
        cases = [
            (
                "scribe",
                "cohere_v2",
                [
                    ("enc.blocks.0.attn.linear_q.weight", rng.standard_normal((64, 64), np.float32) * 0.1),
                    ("enc.blocks.1.ff1.gate_proj.weight", rng.standard_normal((128, 64), np.float32) * 0.1),
                    ("dec.blocks.0.cross_attn.v.weight", rng.standard_normal((64, 64), np.float32) * 0.1),
                    ("dec.blocks.0.ffn.down_proj.weight", rng.standard_normal((64, 128), np.float32) * 0.1),
                ],
                [
                    ("base_model.model.encoder.layers.0.self_attn.q_proj", 16, 64, 64),
                    ("base_model.model.encoder.layers.1.feed_forward1.gate_proj", 8, 64, 128),
                    ("base_model.model.decoder.layers.0.encoder_attn.v_proj", 16, 64, 64),
                    ("base_model.model.decoder.layers.0.mlp.down_proj", 4, 128, 64),
                ],
                0,
            ),
            (
                "ear",
                "zapformer-rnnt",
                [
                    ("l0.ff1a.w", rng.standard_normal((128, 64), np.float32) * 0.1),
                    ("l2.qk.w", rng.standard_normal((128, 64), np.float32) * 0.1),
                    ("l2.ao.w", rng.standard_normal((64, 64), np.float32) * 0.1),
                ],
                [
                    ("base_model.model.encoder.layers.0.ff1.in_proj", 16, 64, 128),
                    ("base_model.model.encoder.layers.2.self_attn.in_proj_qk", 12, 64, 128),
                    ("base_model.model.l2.ao", 64, 64, 64),
                ],
                40000,  # exercises > 16 KB sampled tail path in ORBASEH1
            ),
            (
                "voice",
                "parakeet",
                [
                    ("enc.blocks.0.ff1.linear1.weight", rng.standard_normal((128, 64), np.float32) * 0.1),
                    ("enc.blocks.3.attn.linear_out.weight", rng.standard_normal((64, 64), np.float32) * 0.1),
                ],
                [
                    ("base_model.model.encoder.layers.0.feed_forward1.linear1", 16, 64, 128),
                    ("base_model.model.encoder.layers.3.self_attn.linear_out", 32, 64, 64),
                ],
                0,
            ),
        ]

        for label, arch, gg_tensors, peft_specs, pad_tail in cases:
            gg_path = root / f"{label}.gguf"
            _write_min_gguf(gg_path, arch, gg_tensors, pad_tail=pad_tail)

            sf_dir = root / f"peft_{label}"
            sf_dir.mkdir()
            sf_tensors: dict[str, np.ndarray] = {}
            for stem, rank, in_dim, out_dim in peft_specs:
                # Exact FP16 weights so NumPy check verifies zero quantization drift too
                a = (rng.standard_normal((rank, in_dim)) * 0.08).astype(np.float16)
                b = (rng.standard_normal((out_dim, rank)) * 0.08).astype(np.float16)
                sf_tensors[f"{stem}.lora_A.default.weight"] = a
                sf_tensors[f"{stem}.lora_B.default.weight"] = b
            write_safetensors(sf_dir / "adapter_model.safetensors", sf_tensors)
            (sf_dir / "adapter_config.json").write_text(
                json.dumps({"r": 16, "lora_alpha": 32, "use_rslora": False}), encoding="utf-8"
            )

            out_path = root / f"{label}.orlora"
            res = convert(gg_path, sf_dir, out_path, run_check=True)
            assert res["entries"] == len(peft_specs)
            assert res["numpy_err_exact"] < 1e-12, res
            assert res["numpy_err_vs_src"] < 1e-12, res

            # Flip 1 byte in tail of GGUF -> ORBASEH1 hash must change!
            alt_path = root / f"{label}_alt.gguf"
            raw = bytearray(gg_path.read_bytes())
            raw[-1] ^= 0x01
            alt_path.write_bytes(raw)
            h0 = inspect_gguf(gg_path).base_hash
            h1 = inspect_gguf(alt_path).base_hash
            assert h0 != h1, f"{label}: ORBASEH1 failed to detect tail byte flip"

            print(
                f"self-test {label}: ok  entries={res['entries']}  bytes={res['bytes']}  "
                f"hash={res['base_hash'][:16]}...  numpy_max_err={res['numpy_err_vs_src']:.2e}"
            )
    print("ore_addon.py self-test: ALL PASSED")


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description="Convert PEFT .safetensors LoRA to OpenRamble ORLORA01 (.orlora)")
    ap.add_argument("--base", type=Path, help="Base model .gguf file")
    ap.add_argument("--peft", type=Path, help="PEFT adapter .safetensors file or adapter directory")
    ap.add_argument("--out", type=Path, help="Output .orlora file")
    ap.add_argument("--config", type=Path, default=None, help="Optional adapter_config.json")
    ap.add_argument("--scale", type=float, default=None, help="Explicit scale s (overrides alpha/rank)")
    ap.add_argument("--alpha", type=float, default=None, help="Explicit lora_alpha (s = alpha / rank)")
    ap.add_argument("--allow-unknown", action="store_true", help="Skip non-LoRA tensors in .safetensors")
    ap.add_argument("--no-check", action="store_true", help="Skip post-write NumPy matrix product check")
    ap.add_argument("--inspect-gguf", type=Path, default=None, help="Print GGUF arch and ORBASEH1 hash")
    ap.add_argument("--inspect-orlora", type=Path, default=None, help="Verify and summarize an .orlora file")
    ap.add_argument("--self-test", action="store_true", help="Run built-in conversion and NumPy checks")
    args = ap.parse_args(argv)

    if args.self_test:
        run_self_test()
        return 0
    if args.inspect_gguf:
        info = inspect_gguf(args.inspect_gguf)
        print(f"arch:       {info.arch_str} ({ARCH_NAMES[info.arch_id]})")
        print(f"file_bytes: {info.file_size}")
        print(f"header_end: {info.header_end}")
        print(f"tensors:    {len(info.tensors)}")
        print(f"base_hash:  {info.base_hash.hex()}")
        return 0
    if args.inspect_orlora:
        parsed = read_orlora(args.inspect_orlora)
        print(f"arch:      {ARCH_NAMES.get(parsed['arch'], parsed['arch'])}")
        print(f"flags:     {parsed['flags']:#x}")
        print(f"base_hash: {parsed['base_hash'].hex()}")
        print(f"entries:   {len(parsed['entries'])}")
        for e in parsed["entries"]:
            sname = (ENC_SLOT_NAMES if e["section"] == SEC_ENC else DEC_SLOT_NAMES).get(e["slot"], str(e["slot"]))
            sec = "enc" if e["section"] == SEC_ENC else "dec"
            print(
                f"  {sec}.L{e['layer']:02d}.{sname:<9s}  rank={e['rank']:2d}  "
                f"{e['in_dim']}->{e['out_dim']}  scale={e['scale']:.6g}"
            )
        return 0

    if not (args.base and args.peft and args.out):
        ap.error("--base, --peft, and --out are required (or pass --self-test / --inspect-*)")

    res = convert(
        base_gguf=args.base,
        peft_path=args.peft,
        out_path=args.out,
        config_path=args.config,
        override_scale=args.scale,
        override_alpha=args.alpha,
        strict_unknown=not args.allow_unknown,
        run_check=not args.no_check,
    )
    print(json.dumps(res, indent=2))
    return 0


if __name__ == "__main__":
    sys.exit(main())
