#!/usr/bin/env python3
"""Unit tests for engine/tools/quantize_pw.py."""
from __future__ import annotations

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


def dequant_q8_0(raw: bytes) -> np.ndarray:
    blocks = np.frombuffer(raw, dtype=qp.Q8_DTYPE)
    return (blocks["q"].astype(np.float32) * blocks["d"].astype(np.float32)[:, None]).reshape(-1)


def dequant_q4_k_ore(raw: bytes) -> np.ndarray:
    """Reference dequantizer matching ore_q4k_scales + ore_model.c line-for-line."""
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


def make_synthetic_gguf(tensors: list[tuple[str, tuple[int, ...], int, bytes]], align: int = 32) -> bytes:
    """Build a minimal valid GGUF v3 file with one metadata KV (general.alignment)."""
    out = bytearray()
    out += b"GGUF"
    out += struct.pack("<IQQ", 3, len(tensors), 1)
    # KV: general.alignment (uint32 = type 4)
    k = b"general.alignment"
    out += struct.pack("<Q", len(k)) + k + struct.pack("<II", 4, align)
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


class QuantizePwTest(unittest.TestCase):
    def test_q8_0_roundtrip_and_edge_cases(self):
        rng = np.random.default_rng(42)
        w = np.concatenate(
            [
                rng.normal(0.0, 0.25, size=256).astype(np.float32),
                np.zeros(32, dtype=np.float32),
                np.linspace(0.1, 1.0, 32, dtype=np.float32),
                np.linspace(-1.0, -0.1, 32, dtype=np.float32),
            ]
        )
        raw, rel_rmse = qp.quantize_q8_0(w)
        self.assertEqual(len(raw), (len(w) // 32) * 34)
        self.assertLess(rel_rmse, 0.01)
        recon = dequant_q8_0(raw)
        np.testing.assert_allclose(recon[256:288], 0.0, atol=0.0)
        self.assertLess(float(np.max(np.abs(recon - w))), 0.01)

    def test_q4_k_roundtrip_matches_ore_unpacker(self):
        rng = np.random.default_rng(7)
        w = np.concatenate(
            [
                rng.normal(0.0, 0.2, size=512).astype(np.float32),
                np.zeros(256, dtype=np.float32),
                np.linspace(0.05, 0.9, 256, dtype=np.float32),
                np.linspace(-0.9, -0.05, 256, dtype=np.float32),
            ]
        )
        raw, rel_rmse = qp.quantize_q4_k(w)
        self.assertEqual(len(raw), (len(w) // 256) * 144)
        self.assertLess(rel_rmse, 0.10)
        recon = dequant_q4_k_ore(raw)
        np.testing.assert_allclose(recon[512:768], 0.0, atol=0.0)
        got_rmse = float(np.sqrt(np.mean((recon - w) ** 2) / np.mean(w**2)))
        self.assertAlmostEqual(got_rmse, rel_rmse, places=5)

    def test_gguf_rewrite_only_quantizes_pointwise(self):
        rng = np.random.default_rng(99)
        pw1 = rng.normal(0.0, 0.15, size=(1, 256, 4)).astype("<f2")
        pw2 = rng.normal(0.0, 0.15, size=(1, 256, 2)).astype("<f4")
        dw = rng.normal(0.0, 0.15, size=(9, 1, 256)).astype("<f2")
        non_mult = rng.normal(0.0, 0.15, size=(1, 16, 2)).astype("<f2")

        src_bytes = make_synthetic_gguf(
            [
                ("enc.blocks.0.conv.pointwise1.weight", (1, 256, 4), qp.F16, pw1.tobytes()),
                ("enc.blocks.0.conv.depthwise.weight", (9, 1, 256), qp.F16, dw.tobytes()),
                ("enc.blocks.0.conv.pointwise2.weight", (1, 256, 2), qp.F32, pw2.tobytes()),
                ("enc.blocks.1.conv.pointwise1.weight", (1, 16, 2), qp.F16, non_mult.tobytes()),
            ]
        )

        with tempfile.TemporaryDirectory() as td:
            inp = Path(td) / "in.gguf"
            inp.write_bytes(src_bytes)
            for qtype, want_kind, deq in [
                ("q8_0", qp.Q8_0, dequant_q8_0),
                ("q4_k", qp.Q4_K, dequant_q4_k_ore),
            ]:
                outp = Path(td) / f"out-{qtype}.gguf"
                res = subprocess.run(
                    [sys.executable, str(TOOLS_DIR / "quantize_pw.py"), str(inp), str(outp), "--type", qtype],
                    capture_output=True,
                    text=True,
                    check=True,
                )
                self.assertIn("quantized 2 pw1/pw2 tensors", res.stdout)
                out_bytes = outp.read_bytes()
                _, align, parsed = qp.parse_gguf(out_bytes)
                self.assertEqual(align, 32)
                by_name = {n: (s, k, off) for n, s, k, off in parsed}

                # Non-pointwise and non-multiple tensors remain untouched byte-for-byte.
                self.assertEqual(by_name["enc.blocks.0.conv.depthwise.weight"][1], qp.F16)
                dw_off = by_name["enc.blocks.0.conv.depthwise.weight"][2]
                self.assertEqual(out_bytes[dw_off : dw_off + len(dw.tobytes())], dw.tobytes())
                self.assertEqual(by_name["enc.blocks.1.conv.pointwise1.weight"][1], qp.F16)

                # Quantized tensors decode cleanly.
                for name, ref in [
                    ("enc.blocks.0.conv.pointwise1.weight", pw1.astype(np.float32).reshape(-1)),
                    ("enc.blocks.0.conv.pointwise2.weight", pw2.astype(np.float32).reshape(-1)),
                ]:
                    shape, kind, off = by_name[name]
                    self.assertEqual(kind, want_kind)
                    self.assertEqual(off % align, 0)
                    raw = out_bytes[off : off + qp.tensor_nbytes(shape, kind)]
                    recon = deq(raw)
                    rel_rmse = float(np.sqrt(np.mean((recon - ref) ** 2) / np.mean(ref**2)))
                    self.assertLess(rel_rmse, 0.01 if qtype == "q8_0" else 0.10)


if __name__ == "__main__":
    unittest.main()
