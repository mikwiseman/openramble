#!/usr/bin/env python3
"""Unit tests for sdk/python/openramble_ore.py against compiled libore."""
from __future__ import annotations

import math
import struct
import sys
import tempfile
import time
import unittest
from pathlib import Path

SDK_PY_DIR = Path(__file__).resolve().parent
if str(SDK_PY_DIR) not in sys.path:
    sys.path.insert(0, str(SDK_PY_DIR))

import openramble_ore as ore  # noqa: E402


def _write_synthetic_gguf(path: Path) -> None:
    """Writes a minimal valid Parakeet TDT GGUF v3 file for end-to-end SDK tests."""
    NL, D, NH, DFF, KK, NMEL, SC, PH, JH, PV, ND = 1, 16, 2, 32, 3, 16, 4, 4, 8, 3, 2

    def pack_str(s: str) -> bytes:
        b = s.encode("utf-8")
        return struct.pack("<Q", len(b)) + b

    def kv_str(k: str, v: str) -> bytes:
        return pack_str(k) + struct.pack("<I", 8) + pack_str(v)

    def kv_u32(k: str, v: int) -> bytes:
        return pack_str(k) + struct.pack("<II", 4, v)

    def kv_i32(k: str, v: int) -> bytes:
        return pack_str(k) + struct.pack("<Ii", 5, v)

    def kv_f32(k: str, v: float) -> bytes:
        return pack_str(k) + struct.pack("<If", 6, v)

    def kv_bool(k: str, v: bool) -> bytes:
        return pack_str(k) + struct.pack("<IB", 7, 1 if v else 0)

    def zeros(n: int) -> bytes:
        return b"\x00" * (n * 4)

    def ones(n: int) -> bytes:
        return struct.pack(f"<{n}f", *([1.0] * n))

    tensors: list[tuple[str, tuple[int, ...], bytes]] = [
        ("enc.pre_encode.conv.0.weight", (3, 3, 1, SC), zeros(3 * 3 * SC)),
        ("enc.pre_encode.conv.0.bias", (SC,), ones(SC)),
        ("enc.pre_encode.conv.2.weight", (3, 3, 1, SC), zeros(3 * 3 * SC)),
        ("enc.pre_encode.conv.2.bias", (SC,), ones(SC)),
        ("enc.pre_encode.conv.3.weight", (1, 1, SC, SC), zeros(SC * SC)),
        ("enc.pre_encode.conv.3.bias", (SC,), zeros(SC)),
        ("enc.pre_encode.conv.5.weight", (3, 3, 1, SC), zeros(3 * 3 * SC)),
        ("enc.pre_encode.conv.5.bias", (SC,), ones(SC)),
        ("enc.pre_encode.conv.6.weight", (1, 1, SC, SC), zeros(SC * SC)),
        ("enc.pre_encode.conv.6.bias", (SC,), zeros(SC)),
        ("enc.pre_encode.out.weight", (SC * (NMEL // 8), D), zeros(SC * (NMEL // 8) * D)),
        ("enc.pre_encode.out.bias", (D,), ones(D)),
    ]
    for l in range(NL):
        p = f"enc.blocks.{l}."
        tensors += [
            (p + "norm_ff1.weight", (D,), ones(D)),
            (p + "norm_ff1.bias", (D,), zeros(D)),
            (p + "ff1.linear1.weight", (D, DFF), zeros(D * DFF)),
            (p + "ff1.linear2.weight", (DFF, D), zeros(DFF * D)),
            (p + "norm_attn.weight", (D,), ones(D)),
            (p + "norm_attn.bias", (D,), zeros(D)),
            (p + "attn.linear_q.weight", (D, D), zeros(D * D)),
            (p + "attn.linear_k.weight", (D, D), zeros(D * D)),
            (p + "attn.linear_v.weight", (D, D), zeros(D * D)),
            (p + "attn.linear_out.weight", (D, D), zeros(D * D)),
            (p + "attn.linear_pos.weight", (D, D), zeros(D * D)),
            (p + "attn.pos_bias_u", (D // NH, NH), zeros(D)),
            (p + "attn.pos_bias_v", (D // NH, NH), zeros(D)),
            (p + "norm_conv.weight", (D,), ones(D)),
            (p + "norm_conv.bias", (D,), zeros(D)),
            (p + "conv.pointwise1.weight", (1, D, 2 * D), zeros(2 * D * D)),
            (p + "conv.pointwise2.weight", (1, D, D), zeros(D * D)),
            (p + "conv.depthwise.weight", (KK, 1, D), zeros(KK * D)),
            (p + "conv.bn.weight", (D,), ones(D)),
            (p + "conv.bn.bias", (D,), zeros(D)),
            (p + "conv.bn.running_mean", (D,), zeros(D)),
            (p + "conv.bn.running_var", (D,), ones(D)),
            (p + "norm_ff2.weight", (D,), ones(D)),
            (p + "norm_ff2.bias", (D,), zeros(D)),
            (p + "ff2.linear1.weight", (D, DFF), zeros(D * DFF)),
            (p + "ff2.linear2.weight", (DFF, D), zeros(DFF * D)),
            (p + "norm_out.weight", (D,), ones(D)),
            (p + "norm_out.bias", (D,), zeros(D)),
        ]
    tensors += [
        ("pred.embed.weight", (PH, PV), zeros(PH * PV)),
        ("pred.lstm.0.Wx", (PH, 4 * PH), zeros(4 * PH * PH)),
        ("pred.lstm.0.Wh", (PH, 4 * PH), zeros(4 * PH * PH)),
        ("pred.lstm.0.bias", (4 * PH,), zeros(4 * PH)),
        ("joint.enc.weight", (D, JH), zeros(D * JH)),
        ("joint.enc.bias", (JH,), zeros(JH)),
        ("joint.pred.weight", (PH, JH), zeros(PH * JH)),
        ("joint.pred.bias", (JH,), zeros(JH)),
        ("joint.out.weight", (JH, PV + ND), zeros(JH * (PV + ND))),
        ("joint.out.bias", (PV + ND,), struct.pack("<5f", 6.0, 1.0, 0.5, 0.0, 8.0)),
    ]

    kvs = [
        kv_str("general.architecture", "parakeet"),
        kv_str("stt.parakeet.head_kind", "tdt"),
        kv_str("stt.parakeet.encoder.att_context_style", "regular"),
        kv_str("stt.parakeet.encoder.conv_norm_type", "batch_norm"),
        kv_str("stt.parakeet.joint.activation", "relu"),
        kv_str("stt.frontend.type", "mel"),
        kv_str("stt.frontend.window", "hann"),
        kv_str("stt.frontend.normalize", "per_feature"),
        kv_u32("stt.parakeet.encoder.n_layers", NL),
        kv_u32("stt.parakeet.encoder.d_model", D),
        kv_u32("stt.parakeet.encoder.n_heads", NH),
        kv_u32("stt.parakeet.encoder.d_ff", DFF),
        kv_u32("stt.parakeet.encoder.conv_kernel", KK),
        kv_u32("stt.parakeet.encoder.subsampling_factor", 8),
        kv_u32("stt.parakeet.encoder.subsampling_channels", SC),
        kv_bool("stt.parakeet.encoder.use_bias", False),
        kv_bool("stt.parakeet.encoder.xscaling", False),
        kv_i32("stt.parakeet.encoder.att_context_left", -1),
        kv_i32("stt.parakeet.encoder.att_context_right", -1),
        kv_u32("stt.parakeet.predictor.hidden", PH),
        kv_u32("stt.parakeet.predictor.n_layers", 1),
        kv_u32("stt.parakeet.predictor.vocab", PV),
        kv_u32("stt.parakeet.joint.hidden", JH),
        kv_u32("stt.parakeet.joint.num_extra_outputs", ND),
        kv_u32("tokenizer.ggml.blank_token_id", PV - 1),
        kv_u32("stt.frontend.num_mels", NMEL),
        kv_u32("stt.frontend.sample_rate", 16000),
        kv_u32("stt.frontend.n_fft", 512),
        kv_u32("stt.frontend.win_length", 400),
        kv_u32("stt.frontend.hop_length", 160),
        kv_f32("stt.frontend.f_min", 0.0),
        kv_f32("stt.frontend.f_max", 8000.0),
        kv_f32("stt.frontend.pre_emphasis", 0.97),
        kv_f32("stt.frontend.dither", 0.0),
        pack_str("stt.parakeet.tdt.durations") + struct.pack("<IIQII", 9, 4, ND, 0, 1),
        pack_str("tokenizer.ggml.tokens")
        + struct.pack("<IIQ", 9, 8, PV)
        + pack_str("\u2581hello")
        + pack_str("\u2581world")
        + pack_str("<blk>"),
    ]

    out = bytearray()
    out += b"GGUF"
    out += struct.pack("<IQQ", 3, len(tensors), len(kvs))
    for kv in kvs:
        out += kv

    off = 0
    for name, shape, raw in tensors:
        out += pack_str(name) + struct.pack("<I", len(shape))
        out += struct.pack(f"<{len(shape)}Q", *shape) + struct.pack("<IQ", 0, off)
        off = (off + len(raw) + 31) & ~31
    while len(out) & 31:
        out.append(0)
    for _name, _shape, raw in tensors:
        out += raw
        while len(out) & 31:
            out.append(0)
    path.write_bytes(bytes(out))


class PythonSdkTest(unittest.TestCase):
    def test_version_and_backend_caps(self):
        ver = ore.ore_version()
        self.assertRegex(ver, r"^\d+\.\d+\.\d+")
        caps = ore.backend_caps()
        self.assertGreaterEqual(caps.cpu_cores, 1)
        self.assertTrue(len(caps.cpu_kernels) > 0)
        self.assertTrue(len(caps.active_backend) > 0)

    def test_preroll_and_dsp_helpers(self):
        with ore.OrePreRoll(duration_ms=400, sample_rate=16000) as rb:
            self.assertEqual(rb.capacity, 6400)
            rb.push([float(i) for i in range(8000)])
            self.assertEqual(rb.available, 6400)
            snap = rb.snapshot()
            self.assertEqual(len(snap), 6400)
            self.assertEqual(snap[0], 1600.0)
            self.assertEqual(snap[-1], 7999.0)
            drained = rb.drain()
            self.assertEqual(len(drained), 6400)
            self.assertEqual(rb.available, 0)

        whisper_pcm = [0.01 * math.sin(2.0 * math.pi * 300.0 * i / 16000.0) for i in range(3200)]
        lifted, gain = ore.whisper_lift(whisper_pcm)
        self.assertGreater(gain, 2.5)
        self.assertLess(max(abs(v) for v in lifted), 1.0)

        rumble_pcm = [0.4 * math.sin(2.0 * math.pi * 25.0 * i / 16000.0) for i in range(4800)]
        cleaned, clicks = ore.clean_frame(rumble_pcm)
        self.assertEqual(clicks, 0)
        rms_in = math.sqrt(sum(v * v for v in rumble_pcm[1600:]) / 3200)
        rms_out = math.sqrt(sum(v * v for v in cleaned[1600:]) / 3200)
        self.assertLess(rms_out, rms_in * 0.25)

    def test_trie_3000_terms_via_ctypes(self):
        with ore.OreTrie(initial_capacity=9000) as tr:
            for i in range(3000):
                toks = [100 + (i % 150), 500 + ((i // 10) % 200), 1000 + (i % 700), 2000 + i]
                tier = ore.ORE_VOCAB_TIER_USER if i < 200 else ore.ORE_VOCAB_TIER_CONTEXT
                tr.insert(toks, tier=tier)
            tr.finalize()
            self.assertEqual(tr.term_count, 3000)

            t0 = time.perf_counter()
            step = tr.next(0, 100)
            step = tr.next(step.next_state, 500)
            step = tr.next(step.next_state, 1000)
            step = tr.next(step.next_state, 2000)
            elapsed_ms = (time.perf_counter() - t0) * 1000.0
            self.assertTrue(step.is_end)
            self.assertEqual(step.depth, 4)
            self.assertEqual(step.tier, ore.ORE_VOCAB_TIER_USER)
            self.assertLess(elapsed_ms, 5.0)

    def test_model_session_stream_and_pass_end_to_end(self):
        with tempfile.TemporaryDirectory() as td:
            gguf_path = Path(td) / "tiny.gguf"
            _write_synthetic_gguf(gguf_path)

            pcm = [
                0.14 * math.sin(2.0 * math.pi * 210.0 * i / 16000.0)
                + 0.10 * math.sin(2.0 * math.pi * 685.0 * i / 16000.0)
                + 0.06 * math.sin(2.0 * math.pi * 1420.0 * i / 16000.0)
                for i in range(3200)
            ]

            with ore.OreModel(gguf_path) as model:
                self.assertEqual(model.decoder_arch, "tdt")
                with ore.OreSession(model, threads=1) as primary, ore.OreSession(model, threads=1) as fast:
                    primary.set_vocabulary_weighted([("hello", ore.ORE_VOCAB_TIER_USER, 1.0)])
                    res = primary.run_pass(pcm)
                    self.assertTrue(len(res.text) > 0)
                    self.assertGreater(len(res.words), 0)

                    with ore.OreStream(primary, fast_session=fast, step_ms=480, fast_step_ms=160) as stream:
                        stream.feed(pcm)
                        peek = stream.peek()
                        self.assertTrue(peek.used_fast_pass)
                        self.assertTrue(len(peek.full_text) > 0)

                        stream.feed(pcm)
                        stream.feed(pcm)
                        final = stream.flush()
                        self.assertTrue(final.is_final)
                        self.assertEqual(final.n_tentative_words, 0)
                        self.assertGreater(final.n_committed_words, 0)


if __name__ == "__main__":
    unittest.main()
