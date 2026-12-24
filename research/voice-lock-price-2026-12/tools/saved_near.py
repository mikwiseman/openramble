#!/usr/bin/env python3
"""The likeness numbers for clips whose texts are already saved, so that rule.py can count them.  saved_near.py SET_DIR ON.tsv [WORKERS]"""
import json, queue, sys
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import numpy as np, ear
d = Path(sys.argv[1]); W = int(sys.argv[3]) if len(sys.argv) > 3 else 4; (d / "ear").mkdir(exist_ok=True)
T = {f[0]: f[1] if len(f) > 1 else "" for f in (l.rstrip("\n").split("\t") for l in open(sys.argv[2], encoding="utf-8"))}
clips = [r for r in map(json.loads, open(d / "clips.jsonl")) if Path(r["path"]).name in T]
m = ear.model(f"{ear.HOME}/models/q8.gguf"); free = queue.Queue(); [free.put(ear.Ear(m)) for _ in range(W)]
def one(r):
    p = d / "ear" / f"{r['id']}.npz"
    if p.exists(): return
    e = free.get()
    try:
        x = ear.sound(r["path"]); f, whole, t = e.near(x, e.voice(r["voice"])); none = np.zeros((0, 640), "f2")
        np.savez(p.with_suffix(".tmp.npz"), on=none, off=none, near=f, speech=e.speech(x), say=json.dumps(dict(on=T[Path(r["path"]).name], off=None, onw=[], offw=[], whole=whole, ms=[t, 0, 0]), ensure_ascii=False))
        p.with_suffix(".tmp.npz").rename(p)
    finally: free.put(e)
with ThreadPoolExecutor(W) as ex: list(ex.map(one, clips))
print(len(clips), "clips")
