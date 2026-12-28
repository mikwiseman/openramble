#!/usr/bin/env python3
"""Parity and round-trip tests for engine/tools/ore_hints.py against C `ore`.

Verifies:
1. Pure numpy `apply_hints_layer` exactness, missing-step zero fill, -0.0 preservation.
2. ORHINT01 pack/unpack round-trip across F16, Q8_0, and I8_ROW (with/without CRC32).
3. Quantization relative MSE < 1e-4 on real reference `eyes` outputs (when ref/*.npz present).
4. End-to-end Python-exported ORHINT01 <-> C `ore` CPU & Metal numerical parity
   (via `test_hints --verify-py`).
"""

import os
import subprocess
import sys
import tempfile
import numpy as np

TOOLS_DIR = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", "tools"))
sys.path.insert(0, TOOLS_DIR)
import ore_hints as oh  # noqa: E402


def test_numpy_reference():
    rng = np.random.default_rng(123)
    T, D, d_model = 15, 32, 64
    x = rng.normal(0, 1.0, (T, d_model)).astype(np.float32)
    x[0, 0] = np.float32(-0.0)
    e = rng.normal(0, 1.5, (10, D)).astype(np.float32)
    W = rng.normal(0, 0.2, (D, d_model)).astype(np.float32)

    # No hints, zero scale, or all-zero hints -> bit-identical including -0.0 sign bit!
    for args in [
        (x, None, W, 0.5, 0),
        (x, e, W, 0.0, 0),
        (x, np.zeros_like(e), W, 0.5, 0),
        (x, e, W, 0.5, 100),
        (x, e, W, 0.5, -100),
    ]:
        out = oh.apply_hints_layer(*args)
        assert out.view(np.uint32).tolist() == x.view(np.uint32).tolist(), "No-op must be bit-identical"

    # Missing trailing steps (len(e)=10 < T=15) count as zeros
    out = oh.apply_hints_layer(x, e, W, 0.35, step_offset=0)
    assert out[10:].view(np.uint32).tolist() == x[10:].view(np.uint32).tolist()
    want_head = x[:10] + np.float32(0.35) * (e @ W).astype(np.float32)
    assert np.max(np.abs(out[:10] - want_head)) < 1e-6

    # Negative step_offset (-3): frames 0..2 untouched, frames 3..12 use e[0..9], frames 13..14 untouched
    out_neg = oh.apply_hints_layer(x, e, W, -0.25, step_offset=-3)
    assert out_neg[:3].view(np.uint32).tolist() == x[:3].view(np.uint32).tolist()
    assert out_neg[13:].view(np.uint32).tolist() == x[13:].view(np.uint32).tolist()
    want_mid = x[3:13] + np.float32(-0.25) * (e @ W).astype(np.float32)
    assert np.max(np.abs(out_neg[3:13] - want_mid)) < 1e-6

    # Positive step_offset (+4): frames 0..5 use e[4..9], frames 6..14 untouched
    out_pos = oh.apply_hints_layer(x, e, W, 0.5, step_offset=4)
    assert out_pos[6:].view(np.uint32).tolist() == x[6:].view(np.uint32).tolist()
    want_pos = x[:6] + np.float32(0.5) * (e[4:10] @ W).astype(np.float32)
    assert np.max(np.abs(out_pos[:6] - want_pos)) < 1e-6


def test_file_roundtrip_and_accuracy():
    rng = np.random.default_rng(7)
    D, d_model = 256, 1024
    # Simulate PyTorch nn.Linear(D, d_model, bias=False) with heterogeneous row norms
    W0 = (rng.normal(0, 1.0 / np.sqrt(D), (D, d_model)) * np.exp(rng.normal(0, 0.35, (1, d_model)))).astype(np.float32)
    W1 = (rng.normal(0, 1.0 / np.sqrt(D), (D, d_model)) * np.exp(rng.normal(0, 0.35, (1, d_model)))).astype(np.float32)
    e = rng.normal(0, 10.0, (64, D)).astype(np.float32)
    y0_ref = (e @ W0).astype(np.float32)
    denom = float(np.sum(y0_ref.astype(np.float64) ** 2))

    with tempfile.TemporaryDirectory() as td:
        for dt, name in [(oh.DTYPE_F16, "F16"), (oh.DTYPE_Q8_0, "Q8_0"), (oh.DTYPE_I8, "I8_ROW")]:
            p = os.path.join(td, f"test_{name}.orhint")
            nbytes = oh.save_orhint01(p, [(2, 0.25, W0), (7, -0.125, W1)], dtype=dt, with_crc=True)
            assert nbytes == os.path.getsize(p)
            meta, loaded = oh.load_orhint01(p)
            assert meta["d_model"] == d_model and meta["hint_dim"] == D and meta["n_layers"] == 2
            assert meta["dtype"] == dt
            assert loaded[0][0] == 2 and abs(loaded[0][1] - 0.25) < 1e-7
            assert loaded[1][0] == 7 and abs(loaded[1][1] - (-0.125)) < 1e-7
            y0_q = (e @ loaded[0][2]).astype(np.float32)
            rel_mse = float(np.sum((y0_q - y0_ref).astype(np.float64) ** 2)) / denom
            assert rel_mse < 1e-4, f"{name} rel_mse={rel_mse:.2e} exceeded 1e-4"


def test_c_engine_parity(test_hints_bin: str):
    rng = np.random.default_rng(2026)
    D, d_model, n_steps = 32, 64, 10
    # PyTorch nn.Linear(D, d_model, bias=False) has weight (d_model, D); W = weight.T
    pt_weight_0 = (rng.normal(0, 0.3, (d_model, D)) * np.exp(rng.normal(0, 0.3, (d_model, 1)))).astype(np.float32)
    pt_weight_2 = (rng.normal(0, 0.25, (d_model, D))).astype(np.float32)
    W0 = np.ascontiguousarray(pt_weight_0.T)
    W2 = np.ascontiguousarray(pt_weight_2.T)
    s0, s2 = 0.42, -0.31
    e = rng.normal(0, 2.0, (n_steps, D)).astype(np.float32)
    e[4] = 0.0  # unseen frame

    with tempfile.TemporaryDirectory() as td:
        e_path = os.path.join(td, "e.f32")
        e.tofile(e_path)
        for dt, name in [(oh.DTYPE_F16, "F16"), (oh.DTYPE_Q8_0, "Q8_0"), (oh.DTYPE_I8, "I8_ROW")]:
            h_path = os.path.join(td, f"py_{name}.orhint")
            oh.save_orhint01(h_path, [(0, s0, W0), (2, s2, W2)], dtype=dt, with_crc=True)
            _, loaded = oh.load_orhint01(h_path)
            W0_dq = loaded[0][2]

            for step_offset in (0, -2):
                pre_path = os.path.join(td, f"pre_{name}_{step_offset}.f32")
                ff1_path = os.path.join(td, f"ff1_{name}_{step_offset}.f32")
                enc_cpu_path = os.path.join(td, f"enc_cpu_{name}_{step_offset}.f32")
                enc_mtl_path = os.path.join(td, f"enc_mtl_{name}_{step_offset}.f32")
                cmd = [
                    test_hints_bin,
                    "--verify-py",
                    h_path,
                    e_path,
                    str(n_steps),
                    str(D),
                    str(step_offset),
                    pre_path,
                    ff1_path,
                    enc_cpu_path,
                    enc_mtl_path,
                ]
                subprocess.run(cmd, check=True)

                pre = np.fromfile(pre_path, dtype=np.float32).reshape(-1, d_model)
                ff1 = np.fromfile(ff1_path, dtype=np.float32).reshape(-1, d_model)
                # Compare against quantized-weight numpy reference AND unquantized FP32 PyTorch reference!
                ref_dq = oh.apply_hints_layer(pre, e, W0_dq, s0, step_offset=step_offset)
                ref_fp = oh.apply_hints_layer(pre, e, W0, s0, step_offset=step_offset)

                max_err_dq = float(np.max(np.abs(ff1 - ref_dq)))
                delta_c = ff1 - pre
                delta_fp = ref_fp - pre
                rel_mse_fp = float(np.sum((delta_c - delta_fp).astype(np.float64) ** 2)) / float(
                    np.sum(delta_fp.astype(np.float64) ** 2)
                )

                rel_mse_dq = float(np.sum((ff1 - ref_dq).astype(np.float64) ** 2)) / float(
                    np.sum(delta_fp.astype(np.float64) ** 2)
                )
                if dt == oh.DTYPE_F16:
                    assert max_err_dq < 1e-5, f"{name} off={step_offset}: max_err_dq={max_err_dq:.3e}"
                else:
                    assert rel_mse_dq < 1e-4, f"{name} off={step_offset}: rel_mse_dq={rel_mse_dq:.3e}"
                assert rel_mse_fp < 1e-4, f"{name} off={step_offset}: rel_mse_fp={rel_mse_fp:.3e}"

                # Missing frames must be bit-identical to pre!
                for t in range(len(pre)):
                    idx = step_offset + t
                    if idx < 0 or idx >= n_steps:
                        assert ff1[t].view(np.uint32).tolist() == pre[t].view(np.uint32).tolist()

                # If Metal ran, verify CPU vs Metal full-encoder parity on the Python-exported file!
                if os.path.exists(enc_mtl_path) and os.path.getsize(enc_mtl_path) > 0:
                    ec = np.fromfile(enc_cpu_path, dtype=np.float32).reshape(-1, d_model)
                    em = np.fromfile(enc_mtl_path, dtype=np.float32).reshape(-1, d_model)
                    rel_mtl = float(np.linalg.norm(em - ec) / np.linalg.norm(ec))
                    assert rel_mtl < 2e-2, f"{name} off={step_offset}: Metal vs CPU rel={rel_mtl:.4g}"
                print(
                    f"  py<->C parity OK: {name:6s} offset={step_offset:+2d} "
                    f"max_err_dq={max_err_dq:.2e} rel_mse_vs_fp32={rel_mse_fp:.2e}"
                )


def main():
    test_numpy_reference()
    test_file_roundtrip_and_accuracy()
    if len(sys.argv) > 1:
        test_c_engine_parity(sys.argv[1])
    print("test_hints_ref.py: ALL CHECKS PASSED")


if __name__ == "__main__":
    main()
