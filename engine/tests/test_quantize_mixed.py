#!/usr/bin/env python3
"""Unit tests for engine/tools/quantize_mixed.py."""
from __future__ import annotations

import json
import struct
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

import numpy as np

TOOLS_DIR = Path(__file__).resolve().parent.parent / "tools"
sys.path.insert(0, str(TOOLS_DIR))
import quantize_pw as qp  # noqa: E402
import quantize_mixed as qm  # noqa: E402


def dequant_q8_0(raw: bytes) -> np.ndarray:
    blocks = np.frombuffer(raw, dtype=qp.Q8_DTYPE)
    return (blocks["q"].astype(np.float32) * blocks["d"].astype(np.float32)[:, None]).reshape(-1)


def dequant_q4_k_ref(raw: bytes) -> np.ndarray:
    """Reference Q4_K unpacker matching engine/src/ore_base.h (`ore_q4k_scales`)."""
    assert len(raw) % 144 == 0
    nb = len(raw) // 144
    out = np.empty(nb * 256, dtype=np.float32)
    for b in range(nb):
        blk = raw[b * 144 : (b + 1) * 144]
        d = float(np.frombuffer(blk[0:2], dtype="<f2")[0])
        dmin = float(np.frombuffer(blk[2:4], dtype="<f2")[0])
        s = blk[4:16]
        sc = [0] * 8
        mn = [0] * 8
        for j in range(4):
            sc[j] = s[j] & 63
            mn[j] = s[j + 4] & 63
            sc[j + 4] = (s[j + 8] & 0x0F) | ((s[j] >> 6) << 4)
            mn[j + 4] = (s[j + 8] >> 4) | ((s[j + 4] >> 6) << 4)
        qs = blk[16:144]
        for g in range(8):
            d1 = d * sc[g]
            m1 = dmin * mn[g]
            for i in range(32):
                q = (qs[(g // 2) * 32 + i] >> ((g & 1) * 4)) & 0x0F
                out[b * 256 + g * 32 + i] = d1 * q - m1
    return out


def make_synthetic_mixed_gguf(
    tensors: list[tuple[str, tuple[int, ...], int, bytes]],
    align: int = 32,
) -> bytes:
    """Build a minimal valid GGUF v3 file with metadata KVs and tensors."""
    out = bytearray()
    out += b"GGUF"
    out += struct.pack("<IQQ", 3, len(tensors), 2)
    # KV 1: general.architecture = "parakeet" (string = type 8)
    k1, v1 = b"general.architecture", b"parakeet"
    out += struct.pack("<Q", len(k1)) + k1 + struct.pack("<IQ", 8, len(v1)) + v1
    # KV 2: general.alignment = align (uint32 = type 4)
    k2 = b"general.alignment"
    out += struct.pack("<Q", len(k2)) + k2 + struct.pack("<II", 4, align)

    offset = 0
    blobs = []
    for name, shape, kind, raw in tensors:
        nb = name.encode("utf-8")
        out += struct.pack("<Q", len(nb)) + nb + struct.pack("<I", len(shape))
        out += struct.pack(f"<{len(shape)}Q", *shape) + struct.pack("<IQ", kind, offset)
        blobs.append((offset, raw))
        offset = (offset + len(raw) + align - 1) // align * align
    out += b"\0" * ((-len(out)) % align)
    base = len(out)
    for start, raw in blobs:
        out += b"\0" * (base + start - len(out))
        out += raw
    return bytes(out)


class QuantizeMixedTest(unittest.TestCase):
    def _build_fixture(self):
        rng = np.random.default_rng(1234)
        arrays = {
            # FastConformer encoder weights -> should become Q4_K
            "enc.blocks.0.ff1.linear1.weight": (
                (512, 8),
                qp.F32,
                rng.normal(0.0, 0.12, size=(512, 8)).astype("<f4"),
            ),
            "enc.blocks.0.attn.linear_q.weight": (
                (512, 4),
                qp.F16,
                rng.normal(0.0, 0.12, size=(512, 4)).astype("<f2"),
            ),
            "enc.blocks.0.conv.pointwise1.weight": (
                (1, 256, 4),
                qp.F16,
                rng.normal(0.0, 0.12, size=(1, 256, 4)).astype("<f2"),
            ),
            # Decoder, joint, embeddings -> preserved at Q8_0 / FP16 (never Q4_K)
            "pred.embed.weight": (
                (256, 8),
                qp.F32,
                rng.normal(0.0, 0.15, size=(256, 8)).astype("<f4"),
            ),
            "pred.lstm.0.Wx": (
                (256, 4),
                qp.F32,
                rng.normal(0.0, 0.15, size=(256, 4)).astype("<f4"),
            ),
            "joint.out.weight": (
                (256, 6),
                qp.F16,
                rng.normal(0.0, 0.15, size=(256, 6)).astype("<f2"),
            ),
            # Target-Speaker conditioning -> preserved at FP16 (never Q4_K)
            "enc.layers.0.spk_film.w1": (
                (256, 16),
                qp.F32,
                rng.normal(0.0, 0.10, size=(256, 16)).astype("<f4"),
            ),
            "enc.layers.0.spk_fddt.w": (
                (4, 32),
                qp.F32,
                rng.normal(0.0, 0.10, size=(4, 32)).astype("<f4"),
            ),
            # Side heads, norms, biases, depthwise -> untouched F32
            "vad.proj.weight": (
                (1, 64, 16),
                qp.F32,
                rng.normal(0.0, 0.10, size=(1, 64, 16)).astype("<f4"),
            ),
            "eot.head.weight": (
                (64,),
                qp.F32,
                rng.normal(0.0, 0.10, size=(64,)).astype("<f4"),
            ),
            "enc.blocks.0.norm_ff1.weight": (
                (512,),
                qp.F32,
                np.ones(512, dtype="<f4"),
            ),
            "enc.blocks.0.conv.depthwise.weight": (
                (9, 1, 64),
                qp.F32,
                rng.normal(0.0, 0.10, size=(9, 1, 64)).astype("<f4"),
            ),
        }
        tensors = [(name, shape, kind, arr.tobytes()) for name, (shape, kind, arr) in arrays.items()]
        return arrays, make_synthetic_mixed_gguf(tensors, align=32)

    def test_planner_assigns_expected_mixed_dtypes(self):
        _, gguf_bytes = self._build_fixture()
        plan = qm.plan_gguf(gguf_bytes)
        by_name = {item.name: item for item in plan.items}

        # Encoder linear + pointwise -> Q4_K
        self.assertEqual(by_name["enc.blocks.0.ff1.linear1.weight"].target_kind, qp.Q4_K)
        self.assertEqual(by_name["enc.blocks.0.attn.linear_q.weight"].target_kind, qp.Q4_K)
        self.assertEqual(by_name["enc.blocks.0.conv.pointwise1.weight"].target_kind, qp.Q4_K)

        # Decoder, joint, embeddings -> Q8_0 (never Q4_K)
        self.assertEqual(by_name["pred.embed.weight"].target_kind, qp.Q8_0)
        self.assertEqual(by_name["pred.lstm.0.Wx"].target_kind, qp.Q8_0)
        self.assertEqual(by_name["joint.out.weight"].target_kind, qp.Q8_0)

        # Conditioning -> F16; side heads & norms -> F32
        self.assertEqual(by_name["enc.layers.0.spk_film.w1"].target_kind, qp.F16)
        self.assertEqual(by_name["enc.layers.0.spk_fddt.w"].target_kind, qp.F16)
        self.assertEqual(by_name["vad.proj.weight"].target_kind, qp.F32)
        self.assertEqual(by_name["eot.head.weight"].target_kind, qp.F32)
        self.assertEqual(by_name["enc.blocks.0.norm_ff1.weight"].target_kind, qp.F32)
        self.assertEqual(by_name["enc.blocks.0.conv.depthwise.weight"].target_kind, qp.F32)

        self.assertLess(plan.total_bytes_after, plan.total_bytes_before)

    def test_roundtrip_mixed_remap_and_cli_plan_json(self):
        arrays, gguf_bytes = self._build_fixture()
        with tempfile.TemporaryDirectory() as td:
            inp = Path(td) / "model-fp.gguf"
            outp = Path(td) / "model-mixed.gguf"
            inp.write_bytes(gguf_bytes)

            # 1. --plan-only --json reports structured plan without creating output
            plan_res = subprocess.run(
                [sys.executable, str(TOOLS_DIR / "quantize_mixed.py"), str(inp), "--plan-only", "--json"],
                capture_output=True,
                text=True,
                check=True,
            )
            plan_json = json.loads(plan_res.stdout)
            self.assertEqual(plan_json["n_tensors"], len(arrays))
            self.assertLess(plan_json["total_bytes_after"], plan_json["total_bytes_before"])

            # 2. Full rewrite & round-trip verification of GGUF header, alignment, and values
            subprocess.run(
                [sys.executable, str(TOOLS_DIR / "quantize_mixed.py"), str(inp), str(outp)],
                capture_output=True,
                text=True,
                check=True,
            )
            out_bytes = outp.read_bytes()
            self.assertTrue(out_bytes.startswith(b"GGUF"))
            self.assertLess(len(out_bytes), len(gguf_bytes))

            _, align, parsed = qp.parse_gguf(out_bytes)
            self.assertEqual(align, 32)
            self.assertEqual(len(parsed), len(arrays))
            by_name = {n: (s, k, off) for n, s, k, off in parsed}

            for name, (shape, _src_kind, ref_arr) in arrays.items():
                got_shape, got_kind, off = by_name[name]
                self.assertEqual(got_shape, shape)
                self.assertEqual(off % align, 0)
                raw = out_bytes[off : off + qp.tensor_nbytes(got_shape, got_kind)]
                ref = ref_arr.astype(np.float32).reshape(-1)
                if got_kind == qp.Q4_K:
                    recon = dequant_q4_k_ref(raw)
                    rel_rmse = float(np.sqrt(np.mean((recon - ref) ** 2) / np.mean(ref**2)))
                    self.assertLess(rel_rmse, 0.10, f"Q4_K rmse too high for {name}: {rel_rmse}")
                elif got_kind == qp.Q8_0:
                    recon = dequant_q8_0(raw)
                    rel_rmse = float(np.sqrt(np.mean((recon - ref) ** 2) / np.mean(ref**2)))
                    self.assertLess(rel_rmse, 0.01, f"Q8_0 rmse too high for {name}: {rel_rmse}")
                elif got_kind == qp.F16:
                    recon = np.frombuffer(raw, dtype="<f2").astype(np.float32)
                    rel_rmse = float(np.sqrt(np.mean((recon - ref) ** 2) / np.mean(ref**2)))
                    self.assertLess(rel_rmse, 0.002, f"F16 rmse too high for {name}: {rel_rmse}")
                else:
                    # F32 preserved byte-for-byte
                    self.assertEqual(raw, ref_arr.tobytes())

    def test_f16_decoder_mode_preserves_decoder_in_fp16(self):
        _, gguf_bytes = self._build_fixture()
        plan = qm.plan_gguf(gguf_bytes, decoder_kind=qp.F16)
        by_name = {item.name: item for item in plan.items}
        self.assertEqual(by_name["pred.embed.weight"].target_kind, qp.F16)
        self.assertEqual(by_name["pred.lstm.0.Wx"].target_kind, qp.F16)
        self.assertEqual(by_name["joint.out.weight"].target_kind, qp.F16)
        self.assertEqual(by_name["enc.blocks.0.ff1.linear1.weight"].target_kind, qp.Q4_K)


if __name__ == "__main__":
    unittest.main()
