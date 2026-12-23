#!/usr/bin/env python3
"""What the teaching costs on this computer, and whether it learns.

    measure.py cost LESSONS.jsonl WAVDIR MODEL.gguf PUBLIC [N ...]              one step with a minute of lessons and a minute of public clips, for each N
    measure.py learns LESSONS.jsonl WAVDIR MODEL.gguf PUBLIC HELD.jsonl N ...   the loss on lessons nobody taught, before and after; words are never shown
"""
import json
import resource
import subprocess
import sys
import threading
import time
from pathlib import Path

import mlx.core as mx

import teach
from model import Model


def rows(path):
    return [json.loads(x) for x in Path(path).read_text(encoding="utf-8").splitlines()]


def minute(rows, seconds=60):
    out = []
    for r in rows:
        if sum(x["duration"] for x in out) >= seconds:
            break
        out.append(r)
    return out


class Memory(threading.Thread):
    """The largest memory of this program without the pages of the model file, which the system can drop. Linux only; elsewhere the largest of all."""

    def __init__(self):
        super().__init__(daemon=True)
        self.most = 0
        self.start()

    def run(self):
        while Path("/proc/self/status").exists():
            self.most = max(self.most, next(int(x.split()[1]) * 1024 for x in open("/proc/self/status") if x.startswith("RssAnon")))
            time.sleep(.005)

    def __str__(self):
        return f"{(self.most or resource.getrusage(resource.RUSAGE_SELF).ru_maxrss) / 1e9:.2f} GB"


def cost(lessons, wavs, model, public, taught):
    memory, public, began = Memory(), sorted(Path(public).glob("*.wav")), time.time()
    pupil = teach.Pupil(Model(model, teach.device()), int(taught))
    some = pupil.lessons(minute(rows(lessons)), Path(wavs))
    seconds, others = sum(r["duration"] for r, _ in some), []
    while sum(p.stat().st_size for p in others) / 32000 < 60:
        others.append(public.pop())
    held = pupil.public(others)
    more = sum(p.stat().st_size for p in others) / 32000
    ready, times = time.time() - began, []
    p = pupil.zeros()
    adam = teach.Steps(p)
    for turn in range(3):       # the first one also finds the cells of the loss that matter
        now = [time.time()]
        g = pupil.zeros()
        for r, ids in some:
            g = teach.add(g, pupil.said(p, r, ids)[1], 1)
        mx.eval(g)
        now.append(time.time())
        for x, was in held:
            g = teach.add(g, pupil.moved(p, x, was)[1], 1)
        p = adam(p, g)
        times.append([(now[1] - now[0]) / seconds * 60, (time.time() - now[1]) / more * 60])
    first, last = times[0], [min(t[k] for t in times[1:]) for k in (0, 1)]
    print(f"{pupil.taught:2} blocks: ready {ready / (seconds + more) * 60:.1f} s a minute of sound; a minute of lessons {last[0]:.1f} s (the first time "
          f"{first[0]:.1f}), a minute of public clips {last[1]:.1f} s; {memory} in all, {mx.get_peak_memory() / 1e9:.2f} GB of it MLX's"
          f"{'; with checkpoints' if pupil.careful else ''}")


def wrong(pupil, p, lessons):
    """Words that differ from the text, as the number of changes needed."""
    out = 0
    for r, _ in lessons:
        a, b = (["".join(c for c in w if c.isalnum()) for w in t.lower().split()] for t in (r["text"], pupil.model.text(pupil.model.write(pupil(p, r["x"], True)))))
        row = list(range(len(b) + 1))
        for i, x in enumerate(a):
            last, row = row, [i + 1]
            for j, y in enumerate(b):
                row.append(min(last[j + 1] + 1, row[-1] + 1, last[j] + (x != y)))
        out += row[-1]
    return out


def learns(lessons, wavs, model, public, held, taught):
    pupil, began = teach.Pupil(Model(model, teach.device()), int(taught)), time.time()
    some, test = pupil.lessons(rows(lessons), Path(wavs)), pupil.lessons(rows(held), Path(held).with_suffix(""))
    seconds, paths = sum(r["duration"] for r, _ in some), sorted(Path(public).glob("*.wav"))
    others = pupil.public(paths)
    words = sum(len(r["text"].split()) for r, _ in test)

    def tell(name, p):
        away = sum(float(((pupil(p, x, True) - was.astype(mx.float32)) ** 2).sum()) for x, was in others)
        away /= sum(float((was.astype(mx.float32) ** 2).sum()) for _, was in others)
        print(f"{name}: loss a piece of text, lessons {teach.score(pupil, p, some, True):.4f}, held back {teach.score(pupil, p, test):.4f}; "
              f"wrong words held back {wrong(pupil, p, test)} of {words}; public clips moved by {away:.4f}", flush=True)
    print(f"{taught} blocks, {seconds / 60:.1f} min of lessons, ready after {time.time() - began:.0f} s", flush=True)
    tell("before", pupil.zeros())
    many = []
    for s in teach.SEEDS:
        now = time.time()
        many.append(teach.training(pupil, some, others, s, lambda x: print("  " + x, flush=True)))
        tell(f"training {s}, {time.time() - now:.0f} s", many[-1])
    tell("the average of the trainings", {k: sum(p[k] for p in many) / len(many) for k in many[0]})


if __name__ == "__main__":
    what, *rest = sys.argv[1:] or [""]
    if what == "cost" and len(rest) == 5:
        cost(*rest)
    elif what == "cost":            # each N in a program of its own, so that its memory is its own
        for n in rest[4:] or ("0", "4", "8", "32"):
            subprocess.run([sys.executable, __file__, what, *rest[:4], n], check=True)
    elif what == "learns":
        for n in rest[5:]:
            learns(*rest[:5], n)
    else:
        raise SystemExit(__doc__)
