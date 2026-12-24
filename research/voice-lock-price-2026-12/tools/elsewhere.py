#!/usr/bin/env python3
"""The owner across the room or on a headset call: does the voice still resemble the sample?  elsewhere.py SET_DIR POOLS [MOST]
Quiet takes of the owner, heard through a simulated room, through a call's narrow band, and both. The voice sample stays as it was."""
import json, queue, sys
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import numpy as np, soundfile as sf, ear
from scipy.signal import butter, fftconvolve, resample_poly, sosfiltfilt
d, pools = Path(sys.argv[1]), Path(sys.argv[2]); most = int(sys.argv[3]) if len(sys.argv) > 3 else 200; rng = np.random.default_rng(5)
clips = [r for r in map(json.loads, open(d / "clips.jsonl")) if r["suite"].startswith("H-Quiet")]; clips = [clips[i] for i in sorted(rng.permutation(len(clips))[:most])]
rooms = [json.loads(l)["path"] for l in open(pools / "A-rir.jsonl")]; pick = [rooms[i] for i in rng.integers(len(rooms), size=len(clips))]
def room(x, p): h, _ = sf.read(p, dtype="float32"); return fftconvolve(x.astype("f8"), h / np.sqrt((h.astype("f8") ** 2).sum()))[: len(x)].astype("f4")
def call(x): y = resample_poly(resample_poly(x, 1, 2), 2, 1)[: len(x)]; return sosfiltfilt(butter(4, [300, 3400], "bandpass", fs=16000, output="sos"), y).astype("f4")
def spread(x): f = x[: len(x) // 400 * 400].reshape(-1, 400); e = 10 * np.log10((f ** 2).mean(1) + 1e-9); return float(np.percentile(e, 95) - np.percentile(e, 10))
m = ear.model(f"{ear.HOME}/models/q8.gguf"); free = queue.Queue(); [free.put(ear.Ear(m)) for _ in range(4)]
def one(a):
    r, p = a; e = free.get()
    try:
        x = ear.sound(r["path"]); v = e.voice(r["voice"]); out = dict(id=r["id"], owner=r["owner"], suite=r["suite"], seconds=r["seconds"])
        for n, y in (("as it is", x), ("room", room(x, p)), ("call", call(x)), ("room and call", call(room(x, p)))):
            y = np.ascontiguousarray(y); f, w, _ = e.near(y, v); out[n] = dict(best=float(np.sort(f[:, 1])[-3:].mean()), whole=w, spread=spread(y))
        return out
    finally: free.put(e)
with ThreadPoolExecutor(4) as ex: R = list(ex.map(one, zip(clips, pick)))
(d / "elsewhere.json").write_text(json.dumps(R))
for n in ("as it is", "room", "call", "room and call"):
    b = np.array([r[n]["best"] for r in R]); s = np.array([r[n]["spread"] for r in R]); print(f"{n:14} {len(R)} takes, best likeness 1/5/50%", np.round(np.percentile(b, [1, 5, 50]), 2), "| clear", int((s >= 25).sum()), "| clear and below .30 .34 .38:", [int(((s >= 25) & (b < t)).sum()) for t in (.30, .34, .38)])
