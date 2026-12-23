#!/usr/bin/env python3
"""The voice in a take against many other voices (the usual score normalisation of speaker checking).  voices.py SET_DIR POOL|CROWD.npz [WORKERS]
Keeps, for every take, the numbers of the whole take and of its stretch that is nearest to the owner, and one recording of each person of POOL as the crowd."""
import json, queue, sys
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import numpy as np, ear
d, pool = Path(sys.argv[1]), Path(sys.argv[2]); W = int(sys.argv[3]) if len(sys.argv) > 3 else 4; LONG = 25          # 2 s
m = ear.model(f"{ear.HOME}/models/q8.gguf"); free = queue.Queue(); [free.put(ear.Ear(m)) for _ in range(W)]
def embed(e, x):
    u = np.zeros(256, "f4"); return u if len(x) >= 5600 and ear.lib.ear_voice(e.e, ear.fp(np.ascontiguousarray(x)), len(x), ear.fp(u)) == 0 else None
def with_ear(f):
    def g(a):
        e = free.get()
        try: return f(e, a)
        finally: free.put(e)
    return g
@with_ear
def take(e, r):
    p = d / "voices" / f"{r['id']}.npz"
    if p.exists(): return
    x = ear.sound(r["path"]); near = np.load(d / "ear" / f"{r['id']}.npz")["near"]; T = len(near); L = min(LONG, T)
    s = np.convolve(near[:, 1], np.ones(5) / 5, "same"); k = int(np.argmax(s)); a = max(0, min(k - L // 2, T - L)); w = embed(e, x[a * 1280 : (a + L) * 1280]); h = embed(e, x)
    q = p.with_suffix(".tmp.npz"); np.savez(q, whole=h if h is not None else np.zeros(256, "f4"), best=w if w is not None else np.zeros(256, "f4"), at=a, owner=e.voice(r["voice"])); q.rename(p)
(d / "voices").mkdir(exist_ok=True)
clips = [r for r in map(json.loads, open(d / "clips.jsonl")) if (d / "ear" / f"{r['id']}.npz").exists()]
clips.sort(key=lambda r: not (r["suite"].startswith(("CR-Bystander", "CR-Pause"))))          # strangers alone first
if sys.argv[2].endswith(".npz"): (d / "crowd.npz").write_bytes(pool.read_bytes())          # the same crowd as another set
if not (d / "crowd.npz").exists():
    one = {}
    for l in ("en", "ru"):
        for r in map(json.loads, open(f"{pool}-{l}.jsonl")): one.setdefault(r["speaker"], (l, r["path"]))
    who = sorted(one); two = with_ear(lambda e, w: embed(e, ear.sound(one[w][1])))
    with ThreadPoolExecutor(W) as ex: v = list(ex.map(two, who))
    ok = [i for i, u in enumerate(v) if u is not None]; np.savez(d / "crowd.npz", who=[who[i] for i in ok], lang=[one[who[i]][0] for i in ok], v=np.stack([v[i] for i in ok]))
with ThreadPoolExecutor(W) as ex: list(ex.map(take, clips))
print(len(clips))
