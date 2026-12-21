"""The near-far rule, reference implementation for the evaluation.

Write the people near the microphone, leave out clearly quieter phrases farther away.
Phrases are cut where 300 ms pass without speech; a phrase's level is its loud frames
above the room floor; a phrase more than `thr_db` under the loudest phrase is left out.
Grouping by voice: a left-out phrase whose voice matches a kept phrase comes back.

Pure functions of samples (and, for grouping, embeddings), so the shipping Swift and
Rust ports can follow them line by line.
"""
from __future__ import annotations

import numpy as np

SR = 16000
FRAME = 320  # 20 ms


def frames_energy(x: np.ndarray) -> np.ndarray:
    n = len(x) // FRAME
    if n == 0:
        return np.zeros(0)
    f = x[: n * FRAME].astype(np.float64).reshape(n, FRAME)
    return (f * f).mean(1)


def phrases(x: np.ndarray, *, gap_frames: int = 15, min_frames: int = 8, floor_q: float = 10,
            on_ratio: float = 2.2, peak_ratio: float = 0.004, level_q: float = 80, min_ref_frames: int = 0):
    """-> (list of (a, b) inclusive frame ranges, list of levels in dB above floor, floor)."""
    e = frames_energy(x)
    if len(e) == 0:
        return [], [], 0.0
    floor = float(np.percentile(e, floor_q))
    s = np.convolve(e, np.ones(5) / 5, "same")
    on = np.flatnonzero(s > max(floor * on_ratio, float(np.percentile(s, 95)) * peak_ratio))
    seg: list[list[int]] = []
    for i in on:
        if seg and i - seg[-1][1] <= gap_frames:
            seg[-1][1] = int(i)
        else:
            seg.append([int(i), int(i)])
    seg = [(a, b) for a, b in seg if b - a >= min_frames]
    lev = [10 * np.log10(max(float(np.percentile(e[a: b + 1], level_q)) - floor, 1e-12)) for a, b in seg]
    return seg, lev, floor


def decide(seg, lev, thr_db: float, *, min_ref_frames: int = 0):
    """-> list of bools, True = left out. The reference is the loudest phrase at least
    `min_ref_frames` long (all phrases when none is that long)."""
    if not seg:
        return []
    cand = [v for (a, b), v in zip(seg, lev) if b - a + 1 >= min_ref_frames] or lev
    m = max(cand)
    return [v < m - thr_db for v in lev]


def regroup(x, seg, left, embed, *, tau: float, min_frames: int = 25):
    """Grouping by voice: a left-out phrase of at least `min_frames` whose embedding is within
    `tau` cosine of any kept phrase's comes back. `embed(pcm) -> unit vector or None`."""
    kept = [embed(x[a * FRAME:(b + 1) * FRAME]) for (a, b), l in zip(seg, left) if not l and b - a + 1 >= min_frames]
    kept = [k for k in kept if k is not None]
    if not kept:
        return list(left)
    K = np.stack(kept)
    out = []
    for (a, b), l in zip(seg, left):
        if l and b - a + 1 >= min_frames:
            e = embed(x[a * FRAME:(b + 1) * FRAME])
            if e is not None and float((K @ e).max()) >= tau:
                out.append(False)
                continue
        out.append(l)
    return out


def ranges(seg, left, *, pad_before: int = 5, pad_after: int = 6):
    """Left-out sample ranges (padded, as near2.py did)."""
    return [(max(0, a - pad_before) * FRAME, (b + pad_after) * FRAME) for (a, b), l in zip(seg, left) if l]


def apply_mask(x: np.ndarray, rngs, gain: float = 0.003) -> np.ndarray:
    y = x.copy()
    for i, j in rngs:
        y[i:j] *= gain
    return y


def gate_outside(x: np.ndarray, seg, left, *, pad_before: int = 5, pad_after: int = 10, gain: float = 0.003):
    """Keep only the kept phrases (padded); everything else, background included, goes quiet."""
    keep = np.zeros(len(x), dtype=bool)
    for (a, b), l in zip(seg, left):
        if not l:
            keep[max(0, a - pad_before) * FRAME:(b + pad_after) * FRAME] = True
    y = x.copy()
    y[~keep] *= gain
    return y


def filter_words(words, seg, left, *, pad_before: int = 5, pad_after: int = 6):
    """Word-level variant: a word whose middle falls in a left-out phrase is left out.
    -> (kept words, left-out words)."""
    r = [(i / SR, j / SR) for i, j in ranges(seg, left, pad_before=pad_before, pad_after=pad_after)]
    kept, out = [], []
    for w in words:
        mid = (w[1] + w[2]) / 2
        (out if any(a <= mid < b for a, b in r) else kept).append(w)
    return kept, out
