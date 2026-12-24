#!/usr/bin/env python3
"""Export linear lips-and-voice weights and anonymized Swift test fixtures.

Reads lab/small/data/final.pkl and real AMI numeric arrays from lab/small/data/
and runs them through the ORIGINAL Python functions extracted verbatim (via AST)
from lab/small/scripts/{simple,own,lin,fuse,evid,harm,decide,form2}.py.

Public-repository invariants enforced before writing:
- Total JSON fixture size strictly under 300 KB.
- Zero recording IDs, speaker IDs, meeting names, file paths, or spoken words
  in any output JSON fixture.
- Only AMI Corpus (CC BY 4.0) numeric arrays and deterministic synthetic inputs
  are used; never MOSI, Wikitongues, or non-commercial clips.
"""

from __future__ import annotations

import argparse
import ast
import hashlib
import json
import math
import os
import pickle
import re
import struct
from pathlib import Path
from typing import Any

import numpy as np
import torch
import torch.nn as nn


def extract_ast_items(script_path: Path, names: set[str], namespace: dict[str, Any]) -> None:
    """Compile and execute selected top-level defs/classes/assignments verbatim from script_path."""
    source = script_path.read_text(encoding="utf-8")
    tree = ast.parse(source, filename=str(script_path))
    selected: list[ast.stmt] = []
    found: set[str] = set()
    for node in tree.body:
        if isinstance(node, (ast.FunctionDef, ast.ClassDef)) and node.name in names:
            selected.append(node)
            found.add(node.name)
        elif isinstance(node, ast.Assign):
            targets = [t.id for t in node.targets if isinstance(t, ast.Name)]
            if any(t in names for t in targets):
                selected.append(node)
                found.update(t for t in targets if t in names)
    missing = names - found
    if missing:
        raise RuntimeError(f"Missing {sorted(missing)} in {script_path}")
    mod = ast.Module(body=selected, type_ignores=[])
    ast.fix_missing_locations(mod)
    code = compile(mod, filename=str(script_path), mode="exec")
    exec(code, namespace)


def load_original_python_functions(scripts_dir: Path) -> dict[str, Any]:
    """Load the original lips-and-voice functions verbatim from lab/small/scripts."""
    ns: dict[str, Any] = {
        "np": np,
        "torch": torch,
        "nn": nn,
    }
    extract_ast_items(scripts_dir / "simple.py", {"mel", "ctx"}, ns)
    extract_ast_items(scripts_dir / "own.py", {"lipin", "earin", "fit", "runs"}, ns)
    extract_ast_items(scripts_dir / "lin.py", {"Lin"}, ns)
    extract_ast_items(scripts_dir / "fuse.py", {"local", "lipfeat"}, ns)
    extract_ast_items(scripts_dir / "evid.py", {"LOUD", "around", "fe"}, ns)
    extract_ast_items(scripts_dir / "harm.py", {"load_ev"}, ns)
    extract_ast_items(scripts_dir / "decide.py", {"kept"}, ns)
    extract_ast_items(scripts_dir / "form2.py", {"stay"}, ns)
    return ns


def load_weights(path: Path) -> dict[str, Any]:
    """The weights as `export_weights_binary` takes them, from a pickle or from plain JSON numbers."""
    if path.suffix != ".json":
        return pickle.load(open(path, "rb"))
    raw = json.load(open(path, encoding="utf-8"))

    def array(x: dict[str, Any]) -> np.ndarray:
        return np.asarray(x["values"], dtype=x["dtype"]).reshape(x["shape"])

    def head(x: dict[str, Any]) -> tuple[Any, ...]:
        return array(x["mu"]), array(x["sd"]), array(x["clf"]["coef_"]), array(x["clf"]["intercept_"])

    matcher = raw["N"]
    return {
        **{name: array(matcher[name]) for name in ("V", "A", "B")},
        "mp": matcher["mp"],
        "mq": matcher["mq"],
        **{name: head(raw["M"][name]) for name in ("voice", "both")},
    }


def export_weights_binary(final_pkl: dict[str, Any], out_path: Path) -> dict[str, Any]:
    """Export final.pkl verbatim into compact little-endian binary LVW1 format."""
    V = np.asarray(final_pkl["V"], dtype="<f4")
    mp = final_pkl["mp"]
    mq = final_pkl["mq"]
    A = np.asarray(final_pkl["A"], dtype="<f8")
    B = np.asarray(final_pkl["B"], dtype="<f8")
    v_mu, v_sd, v_coef, v_int = final_pkl["voice"]
    b_mu, b_sd, b_coef, b_int = final_pkl["both"]

    assert V.shape == (24, 252), f"Unexpected V shape: {V.shape}"
    assert np.all(np.asarray(mp) == 0), f"Non-zero mp not supported in LVW1: {mp}"
    assert np.all(np.asarray(mq) == 0), f"Non-zero mq not supported in LVW1: {mq}"
    assert A.shape == (234, 8), f"Unexpected A shape: {A.shape}"
    assert B.shape == (60, 8), f"Unexpected B shape: {B.shape}"

    v_mu = np.asarray(v_mu, dtype="<f8").reshape(15)
    v_sd = np.asarray(v_sd, dtype="<f8").reshape(15)
    v_coef = np.asarray(v_coef, dtype="<f8").reshape(15)
    v_int = float(np.asarray(v_int, dtype="<f8").reshape(1)[0])

    b_mu = np.asarray(b_mu, dtype="<f8").reshape(50)
    b_sd = np.asarray(b_sd, dtype="<f8").reshape(50)
    b_coef = np.asarray(b_coef, dtype="<f8").reshape(50)
    b_int = float(np.asarray(b_int, dtype="<f8").reshape(1)[0])

    for name, arr in [
        ("V", V), ("A", A), ("B", B),
        ("v_mu", v_mu), ("v_sd", v_sd), ("v_coef", v_coef),
        ("b_mu", b_mu), ("b_sd", b_sd), ("b_coef", b_coef),
    ]:
        assert np.isfinite(arr).all(), f"Non-finite value in {name}"
    assert math.isfinite(v_int) and math.isfinite(b_int)
    assert (v_sd > 0).all() and (b_sd > 0).all()

    header = struct.pack(
        "<4s7I",
        b"LVW1",
        252,  # mouthPixels (18 * 14)
        24,   # lipPCAComponents
        234,  # lipContextDim ((2 + 24) * 9)
        60,   # earContextDim (20 * 3)
        8,    # embeddingDim
        15,   # voiceFeatureDim
        50,   # bothFeatureDim
    )
    payload = b"".join([
        header,
        np.ascontiguousarray(V, dtype="<f4").tobytes(),
        np.ascontiguousarray(A, dtype="<f8").tobytes(),
        np.ascontiguousarray(B, dtype="<f8").tobytes(),
        np.ascontiguousarray(v_mu, dtype="<f8").tobytes(),
        np.ascontiguousarray(v_sd, dtype="<f8").tobytes(),
        np.ascontiguousarray(v_coef, dtype="<f8").tobytes(),
        struct.pack("<d", v_int),
        np.ascontiguousarray(b_mu, dtype="<f8").tobytes(),
        np.ascontiguousarray(b_sd, dtype="<f8").tobytes(),
        np.ascontiguousarray(b_coef, dtype="<f8").tobytes(),
        struct.pack("<d", b_int),
    ])
    out_path.parent.mkdir(parents=True, exist_ok=True)
    out_path.write_bytes(payload)
    return {
        "bytes": len(payload),
        "sha256": hashlib.sha256(payload).hexdigest(),
    }


def rlist(arr: np.ndarray, digits: int = 7) -> Any:
    """Convert numpy array to compact JSON-safe nested list with full-enough precision."""
    arr = np.asarray(arr)
    assert np.isfinite(arr).all(), "Non-finite value encountered in fixture output"
    if arr.ndim == 0:
        return round(float(arr), digits)
    if arr.ndim == 1:
        return [round(float(x), digits) for x in arr]
    return [rlist(row, digits) for row in arr]


def f32_exact(arr: np.ndarray) -> Any:
    """Compact float32 representation that round-trips cleanly back to Float32."""
    arr = np.asarray(arr, dtype=np.float32)
    assert np.isfinite(arr).all(), "Non-finite float32 input"
    if arr.ndim == 1:
        return [float(f"{float(x):.7g}") for x in arr]
    return [[float(f"{float(x):.7g}") for x in row] for row in arr]


def make_synthetic_pcm(num_samples: int, seed: int, quiet: bool = False) -> np.ndarray:
    """Deterministic speech-like harmonic + syllabic-envelope int16 PCM at 16 kHz."""
    rng = np.random.default_rng(seed)
    t = np.arange(num_samples, dtype=np.float64) / 16000.0
    env = 0.5 + 0.5 * np.sin(2.0 * np.pi * (3.7 + 0.3 * seed) * t + 0.4 * seed)
    env = np.where(env > 0.25, env, 0.05)
    f0 = 140.0 + 35.0 * np.sin(2.0 * np.pi * 1.3 * t + seed)
    phase = 2.0 * np.pi * np.cumsum(f0) / 16000.0
    sig = (
        0.55 * np.sin(phase)
        + 0.28 * np.sin(2.0 * phase + 0.3)
        + 0.14 * np.sin(3.0 * phase + 0.7)
        + 0.08 * np.sin(7.0 * phase)
        + 0.04 * rng.standard_normal(num_samples)
    ) * env
    scale = 0.015 if quiet else 0.45
    pcm = np.clip(np.round(sig * scale * 32767.0), -32768, 32767).astype(np.int16)
    return pcm


def make_synthetic_lips(
    num_frames: int,
    seed: int,
    envelope: np.ndarray | None = None,
    seen_mask: np.ndarray | None = None,
) -> tuple[np.ndarray, np.ndarray, np.ndarray]:
    """Deterministic (p[N,2], m[N,14,18] uint8, seen[N] bool) mouth sequence."""
    rng = np.random.default_rng(seed)
    t = np.arange(num_frames, dtype=np.float64) / 25.0
    if envelope is None:
        envelope = 0.5 + 0.5 * np.sin(2.0 * np.pi * 3.7 * t + 0.4 * seed)
    else:
        envelope = np.asarray(envelope, dtype=np.float64)[:num_frames]

    opening = (0.04 + 0.11 * envelope + 0.005 * np.cos(2.0 * np.pi * 1.9 * t)).astype(np.float32)
    width = (0.34 + 0.05 * np.sin(2.0 * np.pi * 2.1 * t + 0.2) - 0.02 * envelope).astype(np.float32)
    p = np.stack([opening, width], axis=1).astype(np.float32)

    yy, xx = np.mgrid[0:14, 0:18].astype(np.float64)
    cy, cx = 6.5, 8.5
    mouth = np.empty((num_frames, 14, 18), dtype=np.uint8)
    base_noise = rng.normal(0.0, 4.0, size=(14, 18))
    for i in range(num_frames):
        ry = 1.5 + 3.8 * float(envelope[i])
        rx = 5.2 - 0.6 * float(envelope[i])
        dist = ((yy - cy) / ry) ** 2 + ((xx - cx) / rx) ** 2
        # Dark interior when open, brighter lips around it
        img = 148.0 - 95.0 * np.exp(-dist * 1.4) + 18.0 * np.exp(-((dist - 1.3) ** 2) * 2.0)
        img = img + base_noise + rng.normal(0.0, 1.5, size=(14, 18))
        mouth[i] = np.clip(np.round(img), 0, 255).astype(np.uint8)

    if seen_mask is None:
        seen = np.ones(num_frames, dtype=bool)
    else:
        seen = np.asarray(seen_mask, dtype=bool)[:num_frames]
    return p, mouth, seen


def build_matcher_fixture(ns: dict[str, Any], net: Any) -> dict[str, Any]:
    """Generate matcher, mel, earin, lipin, local, and lipfeat fixtures via original functions."""
    mel_fn = ns["mel"]
    earin_fn = ns["earin"]
    lipin_fn = ns["lipin"]
    local_fn = ns["local"]
    lipfeat_fn = ns["lipfeat"]

    # 1. Raw PCM -> mel -> earin -> Lin.ear cases (kept compact in int16 JSON)
    pcm_specs = [
        ("case_0_speech_like_4_frames", 4 * 640, 11, False),
        ("case_1_tail_truncation", 3 * 640 + 317, 23, False),
        ("case_2_quiet_signal", 5 * 640, 37, True),
    ]
    mel_cases = []
    for name, n_samples, seed, quiet in pcm_specs:
        pcm = make_synthetic_pcm(n_samples, seed, quiet=quiet)
        mel_out = mel_fn(pcm)
        ear_in = earin_fn(pcm)
        with torch.no_grad():
            ear_emb = net.ear(torch.from_numpy(ear_in)[None])[0].numpy()
        mel_cases.append({
            "case": name,
            "pcmInt16": pcm.tolist(),
            "expectedMel": rlist(mel_out, 6),
            "expectedEarIn": rlist(ear_in, 6),
            "expectedEarEmbedding": rlist(ear_emb, 6),
        })

    # 2. Lip sequence -> lipin -> Lin.lips cases (using real final.pkl V and A)
    small_store: dict[str, tuple[np.ndarray, np.ndarray, np.ndarray]] = {}
    ns["small"] = lambda key: small_store.get(key)

    lip_cases = []
    seen_gap = np.ones(12, dtype=bool)
    seen_gap[5] = False
    for name, n_frames, seed, s_mask in [
        ("case_0_all_seen_10", 10, 101, None),
        ("case_1_with_gap_12", 12, 202, seen_gap),
    ]:
        p, m, s = make_synthetic_lips(n_frames, seed, seen_mask=s_mask)
        p = np.round(p, 6).astype(np.float32)
        small_store[name] = (p, m, s)
        v_norm, s_out = lipin_fn(name)
        with torch.no_grad():
            lip_emb = net.lips(torch.from_numpy(v_norm)[None])[0].numpy()
        lip_cases.append({
            "case": name,
            "openings": rlist(p[:, 0], 6),
            "widths": rlist(p[:, 1], 6),
            "seen": [bool(x) for x in s_out],
            "mouthPixels": [frame.reshape(-1).tolist() for frame in m],
            "expectedLipInSampleRows": {
                "0": rlist(v_norm[0, :12], 6),
                "last": rlist(v_norm[-1, :12], 6),
            },
            "expectedLipEmbedding": rlist(lip_emb, 6),
        })

    # 3. End-to-end lipfeat case (raw PCM + lips -> lipfeat via original fuse.py:lipfeat)
    n_e2e = 14
    pcm_e2e = make_synthetic_pcm(n_e2e * 640, 303)
    # Derive lip envelope from PCM RMS per 640-sample frame so lips move with sound
    rms = np.sqrt((pcm_e2e.astype(np.float64) / 32768.0).reshape(n_e2e, 640) ** 2).mean(axis=1)
    env_e2e = np.clip(rms / (rms.max() + 1e-6), 0.0, 1.0)
    p_e2e, m_e2e, s_e2e = make_synthetic_lips(n_e2e, 303, envelope=env_e2e)
    p_e2e = np.round(p_e2e, 6).astype(np.float32)
    small_store["e2e_14"] = (p_e2e, m_e2e, s_e2e)
    T_e2e = 8  # 8 * 80ms = 640ms
    lf_e2e_0 = lipfeat_fn(net, "e2e_14", pcm_e2e, T_e2e, late=0)
    lf_e2e_pos = lipfeat_fn(net, "e2e_14", pcm_e2e, T_e2e, late=2)
    lf_e2e_neg = lipfeat_fn(net, "e2e_14", pcm_e2e, T_e2e, late=-1)
    e2e_lipfeat_case = {
        "case": "case_0_end_to_end_14_frames",
        "pcmInt16": pcm_e2e.tolist(),
        "openings": rlist(p_e2e[:, 0], 6),
        "widths": rlist(p_e2e[:, 1], 6),
        "seen": [bool(x) for x in s_e2e],
        "mouthPixels": [frame.reshape(-1).tolist() for frame in m_e2e],
        "stepCount": T_e2e,
        "expectedDelay0": rlist(lf_e2e_0, 6),
        "expectedDelayPos2": rlist(lf_e2e_pos, 6),
        "expectedDelayNeg1": rlist(lf_e2e_neg, 6),
    }

    # 4. Longer local() + lipfeat-from-embeddings cases (including < 13 frames trap & > 50 frames)
    # Build embeddings by running real final.pkl matcher on longer synthetic clips (don't store raw PCM/pixels).
    lipfeat_embedding_cases = []
    for name, n_frames, seed, late, T_steps, unseen_slice in [
        ("case_0_long_56_delay0", 56, 401, 0, 28, None),
        ("case_1_long_56_delay_pos3_partial_seen", 56, 401, 3, 28, slice(18, 28)),
        ("case_2_long_56_delay_neg2", 56, 402, -2, 28, None),
        ("case_3_short_8_under_2s_convolve_trap", 8, 403, 0, 5, None),
    ]:
        pcm_l = make_synthetic_pcm(n_frames * 640, seed)
        rms_l = np.sqrt(((pcm_l.astype(np.float64) / 32768.0).reshape(n_frames, 640) ** 2).mean(axis=1))
        env_l = np.clip(rms_l / (rms_l.max() + 1e-6), 0.0, 1.0)
        s_l = np.ones(n_frames, dtype=bool)
        if unseen_slice is not None:
            s_l[unseen_slice] = False
        p_l, m_l, s_l = make_synthetic_lips(n_frames, seed, envelope=env_l, seen_mask=s_l)
        small_store[name] = (p_l, m_l, s_l)
        v_norm, _ = lipin_fn(name)
        a_norm = earin_fn(pcm_l)
        with torch.no_grad():
            p_emb = net.lips(torch.from_numpy(v_norm)[None])[0].numpy()
            q_emb = net.ear(torch.from_numpy(a_norm)[None])[0].numpy()

        # Exact expected lipfeat from original fuse.py:lipfeat
        lf = lipfeat_fn(net, name, pcm_l, T_steps, late=late)

        # Also record exact local() on unrolled p_emb, q_emb for h=12 and h=25
        f12 = local_fn(p_emb, q_emb, 12)
        f25 = local_fn(p_emb, q_emb, 25)
        lipfeat_embedding_cases.append({
            "case": name,
            "lipEmbedding": rlist(p_emb, 6),
            "earEmbedding": rlist(q_emb, 6),
            "openings": rlist(p_l[:, 0], 6),
            "seen": [bool(x) for x in s_l],
            "delayPictures": late,
            "stepCount": T_steps,
            "expectedLocal12Corr": rlist(f12[0], 6),
            "expectedLocal12LipStd": rlist(f12[2], 6),
            "expectedLocal25Corr": rlist(f25[0], 6),
            "expectedLipFeatures": rlist(lf, 6),
        })

    return {
        "melCases": mel_cases,
        "lipCases": lip_cases,
        "endToEndLipFeatureCase": e2e_lipfeat_case,
        "lipFeatureEmbeddingCases": lipfeat_embedding_cases,
    }


def build_delay_fixture(ns: dict[str, Any], net: Any) -> dict[str, Any]:
    """Generate runs(), fit(), delay search, and Form 2 Guard 2 calibration fixtures."""
    runs_fn = ns["runs"]
    fit_fn = ns["fit"]
    lipin_fn = ns["lipin"]
    earin_fn = ns["earin"]

    small_store: dict[str, tuple[np.ndarray, np.ndarray, np.ndarray]] = {}
    ns["small"] = lambda key: small_store.get(key)

    # 1. runs(seen, least=40) edge cases
    mask_solid = [True] * 50
    mask_gap4 = [True] * 25 + [False] * 4 + [True] * 25  # 4-frame gap bridged (< 0.2s)
    mask_gap5 = [True] * 25 + [False] * 5 + [True] * 25  # 5-frame gap splits (each < 40 -> empty!)
    mask_gap5_long = [True] * 42 + [False] * 5 + [True] * 41  # splits into 2 valid runs
    # Mean <= 0.85 rejected: 40 frames with 6 False -> 34/40 = 0.85 (not > 0.85!)
    mask_exact_85 = [True] * 40
    for idx in (4, 10, 16, 22, 28, 34):
        mask_exact_85[idx] = False
    # 35/40 = 0.875 > 0.85 -> accepted!
    mask_above_85 = [True] * 40
    for idx in (4, 11, 18, 25, 32):
        mask_above_85[idx] = False
    mask_short = [True] * 39

    runs_cases = []
    for name, mask, least in [
        ("solid_50", mask_solid, 40),
        ("gap_4_bridged", mask_gap4, 40),
        ("gap_5_splits_too_short", mask_gap5, 40),
        ("gap_5_two_runs", mask_gap5_long, 40),
        ("seen_fraction_exact_085_rejected", mask_exact_85, 40),
        ("seen_fraction_0875_accepted", mask_above_85, 40),
        ("short_39_rejected", mask_short, 40),
    ]:
        out = runs_fn(np.array(mask, dtype=bool), least)
        runs_cases.append({
            "case": name,
            "least": least,
            "seen": mask,
            "expectedRuns": [[int(a), int(b)] for a, b in out],
        })

    # 2. Delay search & multi-take calibration using real final.pkl embeddings
    def make_pair(n_frames: int, seed: int, true_delay: int | None, unseen_ranges: list[tuple[int, int]] = ()) -> tuple[np.ndarray, np.ndarray, np.ndarray]:
        pcm = make_synthetic_pcm(n_frames * 640, seed)
        rms = np.sqrt(((pcm.astype(np.float64) / 32768.0).reshape(n_frames, 640) ** 2).mean(axis=1))
        env = np.clip(rms / (rms.max() + 1e-6), 0.0, 1.0)
        if true_delay is None:
            # Uncorrelated lips from different seed/frequency
            p_raw, m_raw, s_raw = make_synthetic_lips(n_frames, seed + 999)
        else:
            # Sound is `true_delay` frames later than lips -> shift lip envelope by -true_delay
            env_lips = np.roll(env, -true_delay)
            p_raw, m_raw, s_raw = make_synthetic_lips(n_frames, seed, envelope=env_lips)
        for lo, hi in unseen_ranges:
            s_raw[lo:hi] = False
        key = f"pair_{seed}_{true_delay}_{n_frames}"
        small_store[key] = (p_raw, m_raw, s_raw)
        v_norm, _ = lipin_fn(key)
        a_norm = earin_fn(pcm)
        with torch.no_grad():
            p_emb = net.lips(torch.from_numpy(v_norm)[None])[0].numpy()
            q_emb = net.ear(torch.from_numpy(a_norm)[None])[0].numpy()
        return p_emb, q_emb, s_raw

    def eval_delay_original(takes: list[tuple[np.ndarray, np.ndarray, np.ndarray]], lo_d: int, hi_d: int) -> dict[str, Any]:
        """Exact delay accumulation from decide.py / form2.py using original runs() and fit()."""
        acc = []
        for p_emb, q_emb, s_raw in takes:
            p_t = torch.from_numpy(p_emb)
            q_t = torch.from_numpy(q_emb)
            for a, b in runs_fn(s_raw, 40):
                b = min(b, len(q_t), len(p_t))
                n = b - a
                if n >= 40:
                    row = [
                        float(fit_fn(p_t[a:b][max(0, -k):n - max(0, k)], q_t[a:b][max(0, k):n - max(0, -k)]))
                        for k in range(lo_d, hi_d + 1)
                    ]
                    acc.append((n, np.array(row, dtype=np.float64)))
        if not acc:
            return {
                "totalFrames": 0,
                "meanFits": [],
                "bestDelay": 0,
                "bestFit": 0.0,
                "proven": False,
            }
        total = int(sum(n for n, _ in acc))
        weighted = sum(n * row for n, row in acc)
        means = weighted / total
        best_idx = int(np.argmax(means))
        best_delay = best_idx + lo_d
        best_fit = float(means[best_idx])
        return {
            "totalFrames": total,
            "meanFits": rlist(means, 6),
            "bestDelay": best_delay,
            "bestFit": round(best_fit, 6),
            "proven": best_fit >= 0.12,
        }

    # Build a strongly correlated synthetic embedding pair shifted by known delays so
    # delay peak and Guard 2 pass/fail are cleanly exercised alongside real-matcher pairs.
    # For real-matcher pairs we use Lin.lips/Lin.ear; we also include a direct embedding-space
    # shifted pair (derived from real Lin.ear outputs) so we guarantee a high-correlation (>0.12)
    # peak at exact shifts +3 and -4!
    p_m0, q_m0, s_m0 = make_pair(60, 501, 0)
    # Real Lin.ear embeddings shifted by +3 and -4 (with slight deterministic noise) to test
    # exact delay recovery and Guard 2 >= 0.12 across multi-take accumulation!
    rng = np.random.default_rng(777)
    q_s1 = make_pair(55, 502, 0)[1]
    p_s1 = (np.roll(q_s1, -3, axis=0) + 0.35 * rng.standard_normal(q_s1.shape)).astype(np.float32)
    s_s1 = np.ones(55, dtype=bool)
    s_s1[20:23] = False  # 3-frame gap (< 0.2s) bridged

    q_s2 = make_pair(52, 503, 0)[1]
    p_s2 = (np.roll(q_s2, -3, axis=0) + 0.35 * rng.standard_normal(q_s2.shape)).astype(np.float32)
    s_s2 = np.ones(52, dtype=bool)

    q_neg = make_pair(54, 504, 0)[1]
    p_neg = (np.roll(q_neg, 4, axis=0) + 0.40 * rng.standard_normal(q_neg.shape)).astype(np.float32)
    s_neg = np.ones(54, dtype=bool)

    p_uncorr, q_uncorr, s_uncorr = make_pair(50, 505, None)

    delay_cases = []
    for name, takes, lo_d, hi_d in [
        ("case_0_real_matcher_pair_range8", [(p_m0, q_m0, s_m0)], -8, 8),
        ("case_1_delay_pos3_multi_take_range10", [(p_s1, q_s1, s_s1), (p_s2, q_s2, s_s2)], -10, 10),
        ("case_2_delay_neg4_range10", [(p_neg, q_neg, s_neg)], -10, 10),
        ("case_3_uncorrelated_guard2_fail", [(p_uncorr, q_uncorr, s_uncorr)], -10, 10),
    ]:
        quantized_takes = [
            (np.round(p_e, 5).astype(np.float32), np.round(q_e, 5).astype(np.float32), s_e)
            for p_e, q_e, s_e in takes
        ]
        expected = eval_delay_original(quantized_takes, lo_d, hi_d)
        delay_cases.append({
            "case": name,
            "minDelay": lo_d,
            "maxDelay": hi_d,
            "takes": [
                {
                    "lipEmbedding": rlist(p_e, 5),
                    "earEmbedding": rlist(q_e, 5),
                    "seen": [bool(x) for x in s_e],
                }
                for p_e, q_e, s_e in quantized_takes
            ],
            "expected": expected,
        })

    return {
        "runsCases": runs_cases,
        "delayCases": delay_cases,
    }


def build_evidence_and_word_choice_fixtures(
    ns: dict[str, Any],
    data_dir: Path,
    readings_dir: Path,
    final_pkl: dict[str, Any],
) -> tuple[dict[str, Any], dict[str, Any]]:
    """Generate anonymized evidence and Form 2 word-choice fixtures from real AMI data."""
    fe_fn = ns["fe"]
    load_ev_fn = ns["load_ev"]
    kept_fn = ns["kept"]
    stay_fn = ns["stay"]

    ev_voice = load_ev_fn(final_pkl, "voice")
    ev_both = load_ev_fn(final_pkl, "both")

    X, _who, F, _Y, V, _O = pickle.load(open(data_dir / "fuse-choose.pkl", "rb"))
    T_extra, _TY, _WT = pickle.load(open(data_dir / "extra.pkl", "rb"))
    H: dict[str, Any] = {}
    with open(readings_dir / "heard-meetings-choose.jsonl", encoding="utf-8") as fh:
        for line in fh:
            r = json.loads(line)
            if r.get("lock", 1):
                H[r["id"]] = r

    # --- Evidence cases (real AMI FDDT + lipfeat) ---
    # Selected strictly from AMI CC BY 4.0 data; NO IDs or text enter JSON!
    ev_specs: list[tuple[str, np.ndarray, np.ndarray, bool]] = [
        ("case_0_high_face", V["alone-FEE036-0"], F["alone-FEE036-0"], False),
        ("case_1_partial_face", V["turns-FEE021-1"], F["turns-FEE021-1"], False),
        ("case_2_no_face", V["only-FEE021-0"], F["only-FEE021-0"], False),
        ("case_3_unvoiced_gap_22", T_extra["still-MEE008-58"][1], T_extra["still-MEE008-58"][2], True),
    ]
    # Also add an all-unvoiced case derived from real AMI slice with voiced column zeroed
    v_unv = V["alone-FEE036-0"][:16].copy()
    v_unv[:, 3] = 0.0
    l_unv = F["alone-FEE036-0"][:16].copy()
    ev_specs.append(("case_4_all_unvoiced", v_unv, l_unv, False))

    evidence_cases = []
    for name, v_arr, l_arr, include_feature_spot in ev_specs:
        v_arr = np.asarray(v_arr, dtype=np.float32)
        l_arr = np.asarray(l_arr, dtype=np.float32)
        fv = fe_fn(v_arr, l_arr, "voice")
        fb = fe_fn(v_arr, l_arr, "both")
        pv = ev_voice(fv)
        pb = ev_both(fb)
        entry: dict[str, Any] = {
            "case": name,
            "fddt": f32_exact(v_arr),
            "lipFeatures": f32_exact(l_arr),
            "expectedVoiceEvidence": rlist(pv, 6),
            "expectedBothEvidence": rlist(pb, 6),
        }
        if include_feature_spot:
            # Include 4 representative rows of full fe('voice') and fe('both') to pinpoint any around()/fe() drift
            spot_indices = [0, 35, 50, len(v_arr) - 1]
            entry["expectedVoiceFeatureRows"] = {str(idx): rlist(fv[idx], 6) for idx in spot_indices}
            entry["expectedBothFeatureRows"] = {str(idx): rlist(fb[idx], 6) for idx in spot_indices}
        evidence_cases.append(entry)

    evidence_fixture = {"cases": evidence_cases}

    # --- Form 2 Word Choice cases (real AMI FDDT + lipfeat + anonymized [startMs, endMs] intervals) ---
    def kept_indices_from_original(func: Any, intervals: list[tuple[int, int]], *args: Any) -> list[int]:
        """Run original kept()/stay() with synthetic token markers to recover exact kept indices."""
        wd = [(a, b, f"W{idx}") for idx, (a, b) in enumerate(intervals)]
        joined = func(wd, *args)
        tokens = set(joined.split())
        return [idx for idx in range(len(intervals)) if f"W{idx}" in tokens]

    wc_specs: list[tuple[str, np.ndarray, np.ndarray, list[tuple[int, int]]]] = [
        (
            "case_0_owner_alone_all_kept",
            V["alone-FEE036-0"],
            F["alone-FEE036-0"],
            [(int(a), int(b)) for a, b, _ in H["alone-FEE036-0"]["words"]],
        ),
        (
            "case_1_stranger_only_all_dropped",
            V["only-MEE034-1"],
            F["only-MEE034-1"],
            [(int(a), int(b)) for a, b, _ in H["only-MEE034-1"]["words"]],
        ),
        (
            "case_2_partial_face_mixed",
            V["turns-FEE021-1"],
            F["turns-FEE021-1"],
            [(int(a), int(b)) for a, b, _ in H["turns-FEE021-1"]["words"]],
        ),
        (
            "case_3_face_edge_one_kept",
            V["only-FEE036-1"],
            F["only-FEE036-1"],
            [(int(a), int(b)) for a, b, _ in H["only-FEE036-1"]["words"]],
        ),
        (
            "case_4_zero_face_all_kept",
            V["only-FEE021-0"],
            F["only-FEE021-0"],
            [(int(a), int(b)) for a, b, _ in H["only-FEE021-0"]["words"]],
        ),
        (
            "case_5_guard1_rescues_owner_word",
            V["over-MIE083-0"],
            F["only-MEE034-0"][: len(V["over-MIE083-0"])],
            [(int(a), int(b)) for a, b, _ in H["over-MIE083-0"]["words"]],
        ),
    ]

    wc_cases = []
    for name, v_arr, l_arr, intervals in wc_specs:
        v_arr = np.asarray(v_arr, dtype=np.float32)
        l_arr = np.asarray(l_arr, dtype=np.float32)
        pv = ev_voice(fe_fn(v_arr, l_arr, "voice"))
        pb = ev_both(fe_fn(v_arr, l_arr, "both"))
        pv_q = np.round(pv, 6)
        pb_q = np.round(pb, 6)
        fc = l_arr[:, 0] > 0
        kept_f1 = kept_indices_from_original(kept_fn, intervals, pb_q, fc, -2.5)
        kept_f2 = kept_indices_from_original(stay_fn, intervals, pb_q, pv_q, fc)
        # Ensure quantization to 6 decimals did not alter any word decision
        assert kept_f1 == kept_indices_from_original(kept_fn, intervals, pb, fc, -2.5)
        assert kept_f2 == kept_indices_from_original(stay_fn, intervals, pb, pv, fc)
        all_idx = list(range(len(intervals)))

        # Verify Guard 1 actually differs on case_5
        if name == "case_5_guard1_rescues_owner_word":
            assert len(kept_f2) > len(kept_f1), "Expected Guard 1 to rescue at least one word"

        wc_cases.append({
            "case": name,
            "voiceEvidence": rlist(pv_q, 6),
            "bothEvidence": rlist(pb_q, 6),
            "faceSeen": [bool(x) for x in fc],
            "wordIntervalsMs": [[a, b] for a, b in intervals],
            "expectedKeptForm1": kept_f1,
            "expectedKeptForm2Proven": kept_f2,
            "expectedKeptForm2Unproven": all_idx,
        })

    word_choice_fixture = {
        "thresholds": {
            "bothEvidence": -2.5,
            "voiceGuard": 0.0,
            "calibrationBestFit": 0.12,
        },
        "cases": wc_cases,
    }
    return evidence_fixture, word_choice_fixture


def assert_anonymized(json_texts: dict[str, str], data_dir: Path) -> None:
    """Fail if any AMI/recording/speaker ID or meeting code appears in generated fixtures."""
    forbidden_tokens: set[str] = set()
    for fname in ("choose2.json", "freshall.json", "calib.json", "teach.json", "lang.json", "ruover.json"):
        p = data_dir / fname
        if not p.exists():
            continue
        for row in json.load(open(p, encoding="utf-8")):
            for key in ("id", "spk", "meet"):
                val = row.get(key)
                if isinstance(val, str) and len(val) >= 4:
                    forbidden_tokens.add(val)

    # Also check regex for AMI speaker/meeting patterns like ES2009b, IS1002b, MEE033, FEE036
    ami_pat = re.compile(r"\b(?:ES|IS|TS)\d{4}[a-d]\b|\b[MF][EI][EO]\d{3}\b")
    for name, text in json_texts.items():
        m = ami_pat.search(text)
        if m:
            raise AssertionError(f"AMI identifier {m.group(0)!r} leaked into {name}")
        for tok in forbidden_tokens:
            if tok in text:
                raise AssertionError(f"Recording/speaker token {tok!r} leaked into {name}")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--lab-dir",
        type=Path,
        default=Path(__file__).resolve().parents[2] / "lab" / "small",
        help="Path to lab/small directory containing scripts/, data/, readings/",
    )
    parser.add_argument(
        "--app-dir",
        type=Path,
        default=Path(__file__).resolve().parents[1],
        help="Path to app/ directory",
    )
    parser.add_argument(
        "--weights",
        type=Path,
        help="Weights as a pickle or as JSON numbers (default: final.pkl in lab-dir/data)",
    )
    args = parser.parse_args()

    scripts_dir = args.lab_dir / "scripts"
    data_dir = args.lab_dir / "data"
    readings_dir = args.lab_dir / "readings"

    ns = load_original_python_functions(scripts_dir)
    final_pkl = load_weights(args.weights or data_dir / "final.pkl")

    # 1. Export bundled weights
    weights_path = (
        args.app_dir
        / "Packages"
        / "DictationCore"
        / "Sources"
        / "DictationCore"
        / "Resources"
        / "lips-voice-final.bin"
    )
    w_info = export_weights_binary(final_pkl, weights_path)

    # Instantiate original Lin matcher with the same weights
    net = ns["Lin"]()
    net.V = final_pkl["V"]
    net.mp = final_pkl["mp"]
    net.mq = final_pkl["mq"]
    net.A = final_pkl["A"]
    net.B = final_pkl["B"]

    # 2. Generate fixtures
    fixtures_dir = (
        args.app_dir
        / "Packages"
        / "DictationCore"
        / "Tests"
        / "DictationCoreTests"
        / "Fixtures"
    )
    fixtures_dir.mkdir(parents=True, exist_ok=True)

    matcher_data = build_matcher_fixture(ns, net)
    delay_data = build_delay_fixture(ns, net)
    evidence_data, word_choice_data = build_evidence_and_word_choice_fixtures(
        ns, data_dir, readings_dir, final_pkl
    )

    outputs = {
        "lips-voice-matcher.json": matcher_data,
        "lips-voice-delay.json": delay_data,
        "lips-voice-evidence.json": evidence_data,
        "lips-voice-word-choice.json": word_choice_data,
    }

    serialized: dict[str, str] = {}
    total_bytes = 0
    for fname, obj in outputs.items():
        text = json.dumps(obj, separators=(",", ":"), allow_nan=False) + "\n"
        serialized[fname] = text
        total_bytes += len(text.encode("utf-8"))

    assert_anonymized(serialized, data_dir)

    max_bytes = 300 * 1024
    if total_bytes >= max_bytes:
        raise AssertionError(f"Fixtures exceed 300 KB budget: {total_bytes} bytes >= {max_bytes}")

    for fname, text in serialized.items():
        (fixtures_dir / fname).write_text(text, encoding="utf-8")

    print(f"Weights: {weights_path} ({w_info['bytes']} bytes, sha256={w_info['sha256'][:16]}...)")
    for fname, text in serialized.items():
        print(f"Fixture: {fixtures_dir / fname} ({len(text.encode('utf-8'))} bytes)")
    print(f"Total fixture JSON size: {total_bytes} bytes ({total_bytes / 1024:.1f} KB / 300 KB limit)")


if __name__ == "__main__":
    main()
