#!/usr/bin/env python3
"""merge: matrices of a low rank go into a copy of the app's model file, as across.py puts them into the model. No other file is needed, and the engine stays as it is.

    merge.py MODEL.gguf OUT.gguf NUMBERS.npz

NUMBERS.npz: for each training t and each matrix, "t|name|b" [rows, rank] and "t|name|a" [rank, columns], names as in the training code. Their products are averaged over the
trainings, added to the file's 8-bit values and rounded to 8 bits again. "t|name|fold" [2, 1024], a scale and a shift, are left to ../daily-teach/fold.py.
"""
import re
import subprocess
import sys
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "daily-teach"))
import fold  # noqa: E402

NAMES = ((r"^encoder\.layers\.(\d+)\.", r"enc.blocks.\1."), (r"\.self_attn\.", ".attn."), (r"\.feed_forward(\d)\.", r".ff\1."), (r"\.pointwise_conv(\d)\.", r".pointwise\1."))
KIND = np.dtype([("size", "<f2"), ("q", "i1", 32)])         # Q8_0: 32 values share one scale


def place(name):
    for a, b in NAMES:
        name = re.sub(a, b, name)
    return name


def eight(x):
    """As ggml rounds, and as across.py does."""
    g = x.reshape(-1, 32)
    size = np.abs(g).max(1, keepdims=True) / 127
    q = np.divide(g, size, out=np.zeros_like(g), where=size > 0)
    out = np.empty(len(g), KIND)
    out["size"], out["q"] = size[:, 0], np.sign(q) * np.floor(np.abs(q) + .5)
    return out


def merge(model, to, numbers):
    t, n = fold.table(model)[0], np.load(numbers)
    times = sorted({k.split("|")[0] for k in n})
    names = sorted({k.split("|")[1] for k in n if k.endswith("|b")})
    subprocess.run(["/bin/cp", *(["-c"] if sys.platform == "darwin" else []), model, to], check=True)
    moved = []
    with open(to, "r+b") as f:
        for name in names:
            sizes, kind, at = t[place(name)]
            count = int(np.prod(sizes))
            assert kind == fold.Q8, f"{name} is not in 8 bits"
            f.seek(at)
            old = np.frombuffer(f.read(34 * (count // 32)), KIND)
            w = (old["size"].astype("f4")[:, None] * old["q"]).reshape(-1)
            with np.errstate(all="ignore"):         # Accelerate warns without a reason; the result is checked below
                more = sum(n[f"{s}|{name}|b"].astype("f8") @ n[f"{s}|{name}|a"].astype("f8") for s in times) / len(times)
            assert more.size == count and np.isfinite(more).all(), f"{name} has another size"
            new = eight((w + more.reshape(-1)).astype("f4"))
            moved.append(float(np.abs(more).mean() / np.abs(w).mean()))
            f.seek(at)
            f.write(new.tobytes())
    return len(names), len(times), sum(moved) / max(1, len(moved))


if __name__ == "__main__":
    if len(sys.argv) != 4:
        raise SystemExit(__doc__)
    print("%d matrices, %d trainings, on average %.4f of their size added" % merge(*sys.argv[1:]))
