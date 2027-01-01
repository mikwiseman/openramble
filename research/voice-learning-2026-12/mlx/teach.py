#!/usr/bin/env python3
"""Teaches OpenRamble's own speech model one person's voice, on that person's own computer. Nothing is sent anywhere.

    teach.py LESSONS.jsonl WAVDIR MODEL.gguf OUT [--blocks N] [--public DIR]

LESSONS.jsonl   {"id", "audio", "duration", "text"} a line, audio being a path inside WAVDIR; 16,000 values a second, at most 30 seconds each
--blocks N      teach only what enters the last N of the 32 blocks (32: all of them, 0: a scale and a shift on what the encoder puts out); 4 if not given
--public DIR    WAV files of other people, on which the encoder's output is held to what it is now; without them nothing holds it. A file with an .npz beside
                it is heard with Voice Lock on; where that says the lock's owner is silent, words cost something too. crowd.py makes such a folder
OUT             s1.f16, s2.f16, s3.f16, one a training: for each block 1,024 scales and 1,024 shifts, half floats, zeros where nothing was taught. That is what
                ../../daily-teach/fold.py writes into the model file. With N = 0 a file has 2,048 numbers alone; see README.md for their place.

The recipe is that of ../../daily-teach/server/learn.py, and so are its numbers. What differs, and what is missing, is in README.md.

What comes before the first taught block never changes, so it runs once and its output is kept in half floats. The trainings then run the last N blocks alone.
Clips go through one by one and their gradients are added up: the same as a batch, without padding, and with the memory of the longest clip.
"""
import argparse
import json
import os
import random
import shutil
import sys
import time
from collections import namedtuple
from pathlib import Path

import mlx.core as mx
import numpy as np

from loss import tdt
from model import Model, block, sound, table

sys.path.append(str(Path(__file__).resolve().parents[2] / "daily-teach/server"))
from learn import HOLD, PASSES, QUIET, RATE, SEEDS, batches

WARM, MOST = 10, 1.0        # steps until the full rate, and the length a gradient is cut to
NEAR = 1e-20                # cells of the loss that a smaller share of the ways passes the first time a lesson is seen are left out from then on
KEPT = 33_000               # numbers a frame that each block keeps for the way back, measured; with checkpoints only one block does


Clip = namedtuple("Clip", "x was who empty")    # of other people: what enters the first taught block, the encoder's output, who the lock listens to (or None)


class Pupil:
    """The model with the numbers that are taught: {"scale", "shift"}, each [blocks taught, 1024], or one row for the encoder's output."""

    def __init__(self, model, taught):
        if not 0 <= taught <= model.blocks:
            raise SystemExit(f"--blocks is 0 to {model.blocks}")
        mx.set_cache_limit(memory() // 32)      # else buffers of many sizes stay behind on a graphics processor
        self.model, self.taught, self.first = model, taught, model.blocks - taught
        self.weights = [model.block(i) for i in range(self.first, model.blocks)]
        self.careful, self.nothing = False, model.past([])
        self.unit = mx.ones((max(1, taught), 1))        # what a shift of 1 means, for each block; see measured()

    def zeros(self):
        return {k: mx.zeros((max(1, self.taught), self.model.d)) for k in ("scale", "shift")}

    def one(self, x, scale, shift, w, who):
        x = x.astype(mx.float32) * (1 + scale) + shift
        return block(x.astype(self.model.dtype), w, self.model.heads, who) if w else x

    def __call__(self, p, x, who=None, at_once=False):
        """From what enters the first taught block to the encoder's output. at_once: compute it block by block now, with no way back, in little memory."""
        for i, w in enumerate(self.weights or [None]):
            step = mx.checkpoint(self.one) if self.careful else self.one
            x = step(x, p["scale"][i], p["shift"][i] * self.unit[i], w, who)
            if at_once:
                mx.eval(x)
        return x.astype(mx.float32)

    # ---- what is done once ----

    def ready(self, sounds, whos=None):
        """What enters the first taught block, for each clip, in half floats."""
        xs = []
        for s in sounds:
            xs.append(self.model.front(s))
            mx.eval(xs[-1])
        xs = [x.astype(mx.float16) for x in self.model.through(xs, range(self.first), whos)]
        mx.eval(xs)
        longest = max(map(len, xs))
        self.careful |= longest * KEPT * self.taught * self.model.dtype.size > memory() / 16
        return xs

    def measured(self, lessons):
        """From now on a shift counts in the size of the values it moves: the root of the mean square of all that enters the block, over the lessons."""
        size, frames = [0] * len(self.unit), sum(len(r["x"]) for r, _ in lessons)
        for r, _ in lessons:
            x = r["x"].astype(mx.float32)
            for i, w in enumerate(self.weights or [None]):
                size[i] = size[i] + (x ** 2).sum()
                x = block(x.astype(self.model.dtype), w, self.model.heads).astype(mx.float32) if w else x
            mx.eval(size)
        self.unit = mx.sqrt(mx.stack(size) / (frames * self.model.d))[:, None]

    def lessons(self, rows, folder):
        """[(row, ids)] in the form batches() takes; the row also holds what the model needs. A text it cannot write teaches nothing, nor does a clip that is too long."""
        rows = [(r, i) for r in rows if (i := self.model.ids(r["text"])) and r["duration"] <= 30]
        if not rows:
            raise SystemExit("no lesson can be used")
        for (r, ids), x in zip(rows, self.ready([sound(folder / r["audio"]) for r, _ in rows])):
            r["x"], r["past"], r["near"] = x, self.model.past(ids), None
            mx.eval(r["past"])
        return rows

    def public(self, paths):
        whos, empty = zip(*map(beside, paths))
        xs = self.ready([sound(p) for p in paths], whos)
        return [Clip(x, self(self.zeros(), x, who, True).astype(mx.float16), who, e) for x, who, e in zip(xs, whos, empty)]

    # ---- one clip: what it says and its gradient, not yet divided by the size of its batch, so that half floats do not run out of digits ----

    def said(self, p, r, ids):
        """Forward alone first, then forward and back. Done in one, everything the blocks compute would stay in memory while the loss is worked out."""
        enc, kept = self(p, r["x"], at_once=True), {}

        def f(enc):
            out, kept["loss"], passed = tdt(self.model, enc, r["past"], ids, r["near"])
            if r["near"] is None:
                r["near"] = passed > NEAR
            return out
        slope = mx.grad(f)(enc)
        mx.eval(slope)
        way = mx.value_and_grad(lambda p: (self(p, r["x"]) * slope).sum())(p)
        mx.eval(way)            # with the value, so that it goes forward first and drops on the way what the way back does not need
        return kept["loss"], way[1]

    def moved(self, p, c, price=0):
        """The gradient of how far the output of a public clip is from what it was, squared, plus price times what words cost there."""
        def f(p):
            enc = self(p, c.x, c.who)
            far = ((enc - c.was.astype(mx.float32)) ** 2).sum()
            return far + price * self.words(enc)[0] if price else far
        _, g = mx.value_and_grad(f)(p)
        mx.eval(g)
        return g

    def words(self, enc):
        """What it costs that words can be written at all: the loss of the empty text, as a number with its gradient and as it is."""
        return tdt(self.model, enc, self.nothing, [])[:2]


def beside(path):
    """Who Voice Lock listens to in this clip and whether that person is silent in it; nobody if no file says so."""
    if not (f := path.with_suffix(".npz")).exists():
        return None, False
    x = np.load(f)
    return (mx.array(x["voice"]), mx.array(x["curve"])), bool(x["empty"])


def memory():
    return os.sysconf("SC_PAGE_SIZE") * os.sysconf("SC_PHYS_PAGES")


def add(a, b, times):
    return {k: a[k] + times * b[k] for k in a}


class Steps:
    """AdamW without decay, as PyTorch computes it, after the gradient is cut to MOST."""

    def __init__(self, p, rate=RATE):
        self.n, self.m, self.v, self.rate = 0, p, p, rate        # p is all zeros at the start

    def __call__(self, p, g):
        long = mx.sqrt(sum((x ** 2).sum() for x in g.values()))
        g = {k: x * mx.minimum(1, MOST / (long + 1e-6)) for k, x in g.items()}
        self.n += 1
        rate = self.rate * min(1, self.n / WARM)
        self.m = {k: .9 * self.m[k] + .1 * g[k] for k in g}
        self.v = {k: .999 * self.v[k] + .001 * g[k] ** 2 for k in g}
        p = {k: p[k] - rate * (self.m[k] / (1 - .9 ** self.n)) / (mx.sqrt(self.v[k] / (1 - .999 ** self.n)) + 1e-8) for k in p}
        mx.eval(p, self.m, self.v)
        return p


def decks(public, rng, frames=750):
    """The public clips in batches of 60 seconds, without end, each clip once before any comes again."""
    while public:
        now = []
        for c in rng.sample(public, len(public)):
            now.append(c)
            if sum(len(c.x) for c in now) >= frames:
                yield now
                now = []
        if now:
            yield now


def training(pupil, lessons, public, seed, tell=print):
    rng = random.Random(seed)
    p, deck = pupil.zeros(), decks(public, rng)
    step = Steps(p)
    for turn in range(PASSES):
        loss = size = 0
        for now in batches(lessons, rng):
            g, pieces = pupil.zeros(), sum(len(i) for _, i in now)
            for r, ids in now:
                one, slope = pupil.said(p, r, ids)
                g, loss, size = add(g, slope, 1 / pieces), loss + one, size + len(ids)
            held = next(deck, [])
            whole, silent = sum(float((c.was.astype(mx.float32) ** 2).sum()) for c in held), sum(len(c.x) for c in held if c.empty)
            for c in held:      # words are paid for by the frame of the silent clips, as in our training code (row_normalized_empty_label_loss)
                g = add(g, pupil.moved(p, c, QUIET / silent * whole / HOLD if c.empty else 0), HOLD / whole)
            p = step(p, g)
        tell(f"training {seed}, pass {turn + 1}: {loss / size:.4f} a piece of text")
    return p


def score(pupil, p, lessons, keep=False):
    """The loss a piece of text over all lessons. keep: remember the cells that matter, as a training does; without it every cell is counted each time."""
    whole = 0
    for r, ids in lessons:
        _, one, passed = tdt(pupil.model, pupil(p, r["x"], at_once=True), r["past"], ids, r["near"])
        whole += one
        if keep and r["near"] is None:
            r["near"] = passed > NEAR
    return whole / sum(len(i) for _, i in lessons)


def plain(pupil, p):
    """The numbers as fold.py reads them."""
    each = np.stack([np.array(p["scale"]), np.array(p["shift"] * pupil.unit)], 1)
    if pupil.taught:
        each = np.concatenate([np.zeros((pupil.first, *each.shape[1:])), each])
    return each.astype("<f2").tobytes()


def fold_output(model, to, strength, paths):
    """What fold.py does for the blocks, done for the encoder's output (N = 0): the last norm's weight and bias take the numbers in, exactly."""
    places, d = table(model)[0], 1024
    n = strength * np.mean([np.frombuffer(Path(p).read_bytes(), "<f2").astype("f8") for p in paths], 0)
    if len(n) != 2 * d or not np.all(np.abs(n) < 1):
        raise SystemExit("these are not numbers for the encoder's output")
    shutil.copyfile(model, to)
    os.chmod(to, 0o600)
    whole = np.memmap(to, np.uint8, "r+")
    last = max((k for k in places if k.endswith(".norm_out.weight")), key=lambda k: int(k.split(".")[2]))
    weight, bias = (whole[at:at + 4 * d].view("<f4") for _, _, at in (places[last], places[last[:-6] + "bias"]))
    weight *= 1 + n[:d]
    bias[:] = bias * (1 + n[:d]) + n[d:]
    whole.flush()


def device():
    """The type of numbers the blocks run in: half floats where there is a graphics processor, for a common processor is slow with them."""
    return mx.float16 if mx.metal.is_available() else mx.float32


def main():
    a = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    for name in ("lessons", "wavs", "model", "out"):
        a.add_argument(name, type=Path)
    a.add_argument("--blocks", type=int, default=4)
    a.add_argument("--public", type=Path)
    a.add_argument("--sized", action="store_true", help="a shift counts in the size of the values it moves, so that it learns as fast as a scale")
    a.add_argument("--exact", action="store_true", help="float32 also on a graphics processor, to see what half floats change")
    a = a.parse_args()
    began = time.time()
    files = sorted(a.public.glob("*.wav")) if a.public else []
    if a.public and not files:
        raise SystemExit("no WAV files in the folder of public clips; without them a lesson can break Voice Lock")
    pupil = Pupil(Model(a.model, mx.float32 if a.exact else device()), a.blocks)
    rows = [json.loads(x) for x in a.lessons.read_text(encoding="utf-8").splitlines()]
    lessons = pupil.lessons(rows, a.wavs)
    if a.sized:
        pupil.measured(lessons)
    seconds, paths = sum(r["duration"] for r, _ in lessons), []
    for f in random.Random(0).sample(files, len(files)):
        paths.append(f)
        if sum(p.stat().st_size for p in paths) / 32000 >= seconds:       # as much as there are lessons
            break
    public = pupil.public(paths) if paths else []
    print(f"{len(lessons)} lessons of {len(rows)}, {seconds / 60:.1f} min; {len(public)} public clips, {sum(c.who is not None for c in public)} with the lock on; "
          f"ready after {time.time() - began:.0f} s")
    os.umask(0o077)         # what is learned from a voice is for its owner's eyes only
    a.out.mkdir(parents=True, exist_ok=True)
    for s in SEEDS:
        (a.out / f"s{s}.f16").write_bytes(plain(pupil, training(pupil, lessons, public, s)))
    print(f"done after {time.time() - began:.0f} s, at most {mx.get_peak_memory() / 1e9:.2f} GB")


if __name__ == "__main__":
    main()
