#!/usr/bin/env python3
"""The same takes with the lock on, but with a shorter voice sample.  samples.py SET_DIR KIND[,KIND] SECONDS|FOLDER[,...] [WORKERS]
SECONDS cuts the usual sample. FOLDER takes the sample of the same name from SET_DIR/FOLDER.
The apps ask for at least 12 seconds of voice. A test may hold much shorter samples; this shows what that alone costs."""
import json, queue, sys
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import numpy as np, ear
d, kinds = Path(sys.argv[1]), sys.argv[2].split(","); lengths = sys.argv[3].split(","); W = int(sys.argv[4]) if len(sys.argv) > 4 else 4
clips = [r for r in map(json.loads, open(d / "clips.jsonl")) if r["suite"] in kinds and (d / "ear" / f"{r['id']}.npz").exists()]     # only what read.py has read
m = ear.model(f"{ear.HOME}/models/q8.gguf"); free = queue.Queue(); [free.put(ear.Ear(m)) for _ in range(W)]
def one(job):
    s, r = job; p = d / "samples" / s / f"{r['id']}.json"
    if p.exists(): return
    e = free.get()
    try:
        k = f"{r['voice']}@{s}"
        if k not in e.voices:
            v = ear.sound(r["voice"])[: int(float(s) * 16000)].copy() if s.isdigit() else ear.sound(d / s / Path(r["voice"]).name).copy(); u = np.zeros(256, "f4"); assert ear.lib.ear_voice(e.e, ear.fp(v), len(v), ear.fp(u)) == 0; e.voices[k] = u
        x = ear.sound(r["path"]); f, whole, _ = e.near(x, e.voices[k]); t, words, _, _ = e.read(x, e.voices[k], f)
        q = p.with_suffix(".tmp"); q.write_text(json.dumps(dict(on=t, whole=whole), ensure_ascii=False)); q.rename(p)
    finally: free.put(e)
for s in lengths: (d / "samples" / s).mkdir(parents=True, exist_ok=True)
with ThreadPoolExecutor(W) as ex: list(ex.map(one, [(s, r) for s in lengths for r in clips]))
