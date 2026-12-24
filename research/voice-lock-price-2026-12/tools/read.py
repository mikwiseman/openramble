#!/usr/bin/env python3
"""Reads every clip of a set with the lock on and off and keeps both readings.  read.py SET_DIR [WORKERS] [SECONDS] [KINDS,FIRST] [KINDS,WITH,OFF]
Without the last one every kind is read with the lock off too."""
import json, sys, time, queue
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import numpy as np, ear
d = Path(sys.argv[1]); W = int(sys.argv[2]) if len(sys.argv) > 2 else 4
clips = [json.loads(l) for l in open(d / "clips.jsonl")]; (d / "ear").mkdir(exist_ok=True)
clips.sort(key=lambda r: int(r["id"].rsplit("-", 1)[1]))        # every kind side by side, so that a part is a fair part
first = sys.argv[4].split(",") if len(sys.argv) > 4 else []; clips.sort(key=lambda r: r["suite"] not in first)
both = sys.argv[5].split(",") if len(sys.argv) > 5 else None
m = ear.model(f"{ear.HOME}/models/q8.gguf"); free = queue.Queue(); [free.put(ear.Ear(m)) for _ in range(W)]
def one(r):
    p = d / "ear" / f"{r['id']}.npz"
    if p.exists(): return
    e = free.get()
    try:
        x = ear.sound(r["path"]); v = e.voice(r["voice"]); f, whole, t0 = e.near(x, v); on, onw, a, t1 = e.read(x, v, f); off, offw, b, t2 = e.read(x) if both is None or r["suite"] in both else (None, [], np.zeros((0, 640)), 0.)
        np.savez(p.with_suffix(".tmp.npz"), on=a.astype("f2"), off=b.astype("f2"), near=f, speech=e.speech(x),
                 say=json.dumps(dict(on=on, off=off, onw=onw, offw=offw, whole=whole, ms=[t0, t1, t2]), ensure_ascii=False))
        p.with_suffix(".tmp.npz").rename(p)
    finally: free.put(e)
end = time.time() + float(sys.argv[3]) if len(sys.argv) > 3 and float(sys.argv[3]) else 1e18
with ThreadPoolExecutor(W) as ex: list(ex.map(lambda r: one(r) if time.time() < end else None, clips))
print(len(list((d / "ear").glob("*.npz"))), "of", len(clips))
