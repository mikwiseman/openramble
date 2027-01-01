#!/usr/bin/env python3
"""A second way to teach: beside every matrix of the encoder and of the joint network stands a thin one of rank 8, and nothing else is taught.

    thin.py teach LESSONS.jsonl WAVDIR MODEL.gguf OUT.gguf        a copy of the model file with what these lessons taught
    thin.py cost LESSONS.jsonl WAVDIR MODEL.gguf [thin|today]     what a minute of lessons costs on this computer in one pass; without a way, one after the other
    thin.py reference LESSONS.jsonl WAVDIR MODEL.gguf OUT.safetensors     the slope of the shortest lesson, for ThinTests.swift in Packages/LessonHelper
    thin.py same LESSONS.jsonl WAVDIR MODEL.gguf                  whether half floats on the graphics processor give the slopes of whole ones on the common one

y = W x + B A x, with A [8, in] and B [out, 8]. That is 9.3 million numbers where teach.py has 65,536. The recipe is another one, too: 20 passes over the lessons,
each time a tenth slower, as it is or a tenth faster, with three bands of tones and three moments blanked and a tenth of what enters A left out; one training,
and no clips of other people. The model file is written once more afterwards, with W + B A in its 8 bits.

The clips of a step go forward together, block by block, and only what enters each block is kept. On the way back each block is computed once more, as in the
app's own helper (Packages/LessonHelper, Pupil.swift). So what is left out by chance has to be the same both times, and every block gets its own key. One clip after
the other, as teach.py has it, is slow here: a graphics processor needs nearly as long to begin a little work as to do much, and a sentence is little.
"""
import json
import os
import random
import shutil
import subprocess
import sys
import time
from pathlib import Path

import mlx.core as mx
import numpy as np

import model as net
import teach
from loss import tdt
from model import Model, block, sound

RANK, PASSES, RATE, DROP, SPEEDS, STEP, CELLS = 8, 20, 3e-4, .1, (.9, 1.0, 1.1), 30, 60000
MATRICES = ("ff1.linear1", "ff1.linear2", "attn.linear_q", "attn.linear_k", "attn.linear_v", "attn.linear_out", "attn.linear_pos", "conv.pointwise1", "conv.pointwise2",
            "ff2.linear1", "ff2.linear2")
JOINT = ("enc", "pred", "out")


class Beside:
    """A matrix of the model with a thin one beside it. key: what leaves out a tenth of what enters the thin one; none outside of lessons."""

    def __init__(self, w, a, b, key=None):
        self.w, self.a, self.b, self.key = w, a, b, key

    def thin(self, x, kept=None):
        """In whole floats: it is little work, and its slopes are small."""
        x = x.astype(mx.float32)
        if self.key is not None:
            kept = mx.random.bernoulli(1 - DROP, x.shape, key=self.key)
        return ((x if kept is None else x * kept / (1 - DROP)) @ self.a.T) @ self.b.T


def times(x, w):
    return x @ w.w.T + w.thin(x).astype(x.dtype) if isinstance(w, Beside) else x @ w.T


net.times = times


def hide(p, rng):
    """Three bands of tones and three moments of the picture are blanked, so that no lesson looks the same twice."""
    p = p.copy()
    for _ in range(3):
        w = rng.randrange(21)
        a = rng.randrange(p.shape[1] - w)
        p[:, a:a + w] = 0
        w = rng.randrange(max(1, len(p) // 15))
        a = rng.randrange(max(1, len(p) - w))
        p[a:a + w] = 0
    return p


def paced(x, speed):
    return x if speed == 1 else np.interp(np.arange(0, len(x) - 1, speed), np.arange(len(x)), x).astype("f4")


class Joint:
    """The network that decides, with thin matrices beside its three. What loss.py asks of a model."""

    def __init__(self, model, p, keys, shape):
        w = lambda n, key: Beside(model.w[f"joint.{n}.weight"], *p[n], key)
        self.model, self.blank, self.durations, self.kept = model, model.blank, model.durations, None
        self.enc, self.pred, self.out = w("enc", keys and keys[0]), w("pred", keys and keys[1]), w("out", None)
        if keys:        # the same cell is asked twice, and has to get the same answer
            self.kept = mx.random.bernoulli(1 - DROP, (*shape, model.w["joint.out.weight"].shape[1]), key=keys[2])

    def heard(self, enc):
        return times(enc.astype(mx.float32), self.enc) + self.model.w["joint.enc.bias"]

    def past(self, x):
        return times(x, self.pred) + self.model.w["joint.pred.bias"]

    def joint(self, heard, past, cells):
        x = mx.maximum(heard + past, 0)
        y = x @ self.out.w.T + self.out.thin(x, None if self.kept is None else self.kept[cells]) + self.model.w["joint.out.bias"]
        return y[..., :self.blank + 1], y[..., self.blank + 1:]


class Pupil:
    def __init__(self, model):
        mx.set_cache_limit(teach.memory() // 32)
        self.model, self.blocks = model, [model.block(i) for i in range(model.blocks)]
        far = np.arange(model.longest - 1, -model.longest, -1)[:, None] * np.exp(-np.log(10000) / model.d * np.arange(0, model.d, 2))
        self.waves = mx.array(np.stack([np.sin(far), np.cos(far)], -1).reshape(len(far), model.d).astype("f4"))

    def start(self, seed):
        """[each block's {name: [A, B]}, the joint network's]. B is nothing, so nothing has changed yet."""
        key = mx.random.key(seed)

        def pair(into, out):
            nonlocal key
            key, now = mx.random.split(key)
            return [mx.random.uniform(-1, 1, (RANK, into), key=now) / into ** .5, mx.zeros((out, RANK))]
        d = self.model.d
        sizes = lambda w, n: (d, d) if n == "attn.linear_pos" else w[n + ".weight"].shape[::-1]
        p = [{n: pair(*sizes(w, n)) for n in MATRICES} for w in self.blocks]
        return [*p, {n: pair(*self.model.w[f"joint.{n}.weight"].shape[::-1]) for n in JOINT}]

    def one(self, i, x, p, keys, real=None):
        w = dict(self.blocks[i])
        for k, n in enumerate(MATRICES):
            key = None if keys is None else keys[k]
            if n == "attn.linear_pos":
                t, most = x.shape[-2], self.model.longest
                near = Beside(None, *p[n], key).thin(self.waves[most - t:most + t - 1]).reshape(2 * t - 1, self.model.heads, -1).swapaxes(0, 1)
                w["places"] = w["places"][:, most - t:most + t - 1] + near.astype(self.model.dtype)
            else:
                w[n + ".weight"] = Beside(w[n + ".weight"], *p[n], key)
        return block(x.astype(self.model.dtype), w, self.model.heads, real=real)

    def forward(self, p, x, keys=None, real=None):
        kept = []
        for i in range(len(self.blocks)):
            kept.append(x)
            x = self.one(i, x, p[i], keys and keys[i], real)
            mx.async_eval(x)        # the next block is prepared while this one is computed
        return x.astype(mx.float32), kept

    def words(self, ids):
        """What the network that remembers the words says before the first piece and after each. A lesson changes nothing in it."""
        x, state = self.model.start()
        out = [x]
        for i in ids:
            x, state = self.model.lstm(self.model.w["pred.embed.weight"][i], state)
            out.append(x)
        out = mx.stack(out)
        mx.eval(out)
        return out

    def slope(self, p, clips, key=None):
        """The loss of some clips and its slope for every number, not yet divided by their pieces. clips: [(what enters the first block, words(ids), ids, near)].
        near: an empty list the first time, then the cells of the loss that matter."""
        keys = None if key is None else [list(mx.random.split(k, len(MATRICES))) for k in mx.random.split(key, len(self.blocks) + 1)]
        long = [len(x) for x, *_ in clips]
        whole = lambda x: mx.pad(x, [(0, max(long) - len(x)), (0, 0)])
        real = None if len(set(long)) == 1 else mx.arange(max(long)) < mx.array(long)[:, None]
        enc, kept = self.forward(p, mx.stack([whole(x) for x, *_ in clips]), keys, real)
        loss, slope, last = 0, [], [mx.zeros_like(x) for ab in p[-1].values() for x in ab]
        named = lambda flat, names: {n: flat[2 * k:2 * k + 2] for k, n in enumerate(names)}
        for c, (_, words, ids, near) in enumerate(clips):
            now = None if keys is None else [mx.random.split(k, len(clips))[c] for k in keys[-1][:3]]

            def price(enc, flat):
                nonlocal loss
                j = Joint(self.model, named(flat, JOINT), now, (len(enc), len(words)))
                out, one, passed = tdt(j, enc, j.past(words), ids, near[0] if near else None)
                loss += one
                if not near:
                    near.append(passed > teach.NEAR)
                return out
            mine, more = mx.grad(price, argnums=(0, 1))(enc[c, :long[c]], [x for ab in p[-1].values() for x in ab])
            slope.append(whole(mine))
            last = [a + b for a, b in zip(last, more)]
            mx.eval(slope[-1], last)
        out, slope = [named(last, JOINT)], mx.stack(slope).astype(self.model.dtype)
        for i in reversed(range(len(self.blocks))):
            flat = [y for n in MATRICES for y in p[i][n]]
            _, (slope, *g) = mx.vjp(lambda x, *flat: [self.one(i, x, named(flat, MATRICES), keys and keys[i], real)], [kept[i].astype(self.model.dtype), *flat], [slope])
            mx.async_eval(slope, g)
            out.append(named(g, MATRICES))
        return loss, out[::-1]


def leaves(p):
    return [y for d in p for ab in d.values() for y in ab]


def like(p, flat):
    flat = iter(flat)
    return [{n: [next(flat), next(flat)] for n in d} for d in p]


def join(p):
    """All numbers as one row: a step over one long row is one piece of work, over 700 short ones it is 700."""
    return mx.concatenate([x.flatten() for x in leaves(p)])


def part(p, flat):
    old = leaves(p)
    ends = np.cumsum([x.size for x in old]).tolist()
    return like(p, [flat[b - x.size:b].reshape(x.shape) for x, b in zip(old, ends)])


class Lessons:
    """The clips with their texts, each as three pictures: a tenth slower, as it is, a tenth faster."""

    def __init__(self, pupil, rows, folder):
        self.pupil, self.items, self.pictures = pupil, [], {}
        for r in rows:
            ids = pupil.model.ids(r["text"])
            if ids:
                pcm = sound(Path(folder) / r["audio"])
                self.pictures[r["id"]] = [pupil.model.mel(paced(pcm, s))[:-1] for s in SPEEDS]
                self.items.append(({**r, "duration": len(pcm) / 16000, "words": pupil.words(ids), "near": [[] for _ in SPEEDS]}, ids))

    def clip(self, r, ids, rng=None):
        """One clip as slope() takes it: at any of the speeds and with parts of the picture blanked, or as it is."""
        speed = 1 if rng is None else rng.randrange(3)
        p = self.pictures[r["id"]][speed]
        p = p if rng is None else hide(p, rng)
        return self.pupil.model.enter(np.pad(p, ((0, 1), (0, 0))), len(p)), r["words"], ids, r["near"][speed]


def training(lessons, seed=1, passes=PASSES, tell=print):
    pupil, rng, key = lessons.pupil, random.Random(seed), mx.random.key(seed)
    p = pupil.start(seed)
    flat = join(p)
    step = teach.Steps({"all": mx.zeros_like(flat)}, RATE)
    for turn in range(passes):
        loss = size = 0
        for now in teach.batches(lessons.items, rng, STEP, CELLS):
            pieces = sum(len(i) for _, i in now)
            key, mine = mx.random.split(key)
            one, slope = pupil.slope(p, [lessons.clip(r, ids, rng) for r, ids in now], mine)
            loss, size = loss + one, size + pieces
            flat = step({"all": flat}, {"all": join(slope) / pieces})["all"]
            p = part(p, flat)
        tell(f"pass {turn + 1}: {loss / size:.4f} a piece of text")
    return p


def eight(x):
    """The bytes of a matrix in the file's 8 bits: 32 values of a row share one half float, which says how much a step is."""
    g = x.reshape(-1, 32).astype("f4")
    size = np.abs(g).max(1, keepdims=True) / 127
    q = g / np.where(size > 0, size, 1)
    out = np.empty((len(g), 34), "u1")
    out[:, :2], out[:, 2:] = size.astype("<f2").view("u1"), (np.sign(q) * np.floor(np.abs(q) + .5)).astype("i1").view("u1")
    return out.tobytes()


def save(model, p, to):
    """The model file once more, with W + B A in place of every W."""
    shutil.copyfile(model.file.bytes.filename, to)
    os.chmod(to, 0o600)         # what is learned from a voice is for its owner's eyes only
    with open(to, "r+b") as f:
        for i, d in enumerate(p):
            for n, (a, b) in d.items():
                name = f"joint.{n}.weight" if i == model.blocks else f"enc.blocks.{i}.{n}.weight"
                w = model.file(name)
                f.seek(model.file.places[name][2])
                f.write(eight(w + np.array(b @ a).reshape(w.shape)))


def teach_all(lessons, wavs, model, out):
    began, m = time.time(), Model(model, teach.device())
    some = Lessons(Pupil(m), [json.loads(x) for x in Path(lessons).read_text(encoding="utf-8").splitlines()], wavs)
    minutes = sum(r["duration"] for r, _ in some.items) / 60
    p = training(some, tell=lambda x: print("  " + x, flush=True))
    save(m, p, out)
    print(f"{len(some.items)} lessons, {minutes:.1f} min, taught in {(time.time() - began) / 60:.1f} min with at most {mx.get_peak_memory() / 1e9:.2f} GB", flush=True)


def cost(lessons, wavs, model, way):
    rows = [json.loads(x) for x in Path(lessons).read_text(encoding="utf-8").splitlines()]
    began, clock = time.time(), []
    m = Model(model, teach.device())
    if way == "thin":
        some = Lessons(Pupil(m), rows, wavs)
        seconds, ready = sum(r["duration"] for r, _ in some.items), time.time() - began
        clock.append(time.time())
        training(some, passes=3, tell=lambda x: clock.append(time.time()))
        whole = f"{PASSES} passes"
        reckon = lambda each: 21 * PASSES * each
    else:
        # The lessons are held against themselves here: other people's clips cost the same as these.
        pupil = teach.Pupil(m, m.blocks)
        some = pupil.lessons(rows, Path(wavs))
        held = pupil.public([Path(wavs) / r["audio"] for r in rows])
        seconds, ready = sum(r["duration"] for r, _ in some), time.time() - began
        clock.append(time.time())
        teach.PASSES, keep = 3, teach.PASSES
        teach.training(pupil, some, held, 1, lambda x: clock.append(time.time()))
        whole = f"{keep} passes, {len(teach.SEEDS)} trainings, as much of other people"
        reckon = lambda each: 21 * keep * len(teach.SEEDS) * each
    each = [(b - a) / seconds * 60 for a, b in zip(clock, clock[1:])]
    print(f"{way}: {len(rows)} clips, {seconds:.0f} s; ready after {ready:.1f} s; a minute of lessons {', '.join(f'{x:.2f}' for x in each)} s a pass; "
          f"at most {mx.get_peak_memory() / 1e9:.2f} GB; 21 minutes with {whole}: {reckon(min(each)) / 60:.1f} min", flush=True)


def reference(lessons, wavs, model, out):
    r = min((json.loads(x) for x in Path(lessons).read_text(encoding="utf-8").splitlines()), key=lambda r: r["duration"])
    pupil, key = Pupil(Model(model)), mx.random.key(5)
    some = Lessons(pupil, [r], wavs)
    p = pupil.start(1)
    p = like(p, [x if k % 2 == 0 else mx.random.normal(x.shape, key=mx.random.key(k)) * 1e-3 for k, x in enumerate(leaves(p))])
    row, ids = some.items[0]
    says = {"numbers": join(p), "key": key}
    for at, speed in enumerate(SPEEDS):
        picture = np.pad(some.pictures[r["id"]][at], ((0, 1), (0, 0)))
        price, slope = pupil.slope(p, [(pupil.model.enter(picture, len(picture) - 1), row["words"], ids, [])], key)
        says |= {f"picture.{at}": mx.array(picture.astype("f4")), f"price.{at}": mx.array(float(price)), f"slope.{at}": join(slope)}
    mx.save_safetensors(out, says, {"clip": r["audio"], "text": r["text"]})


def same(lessons, wavs, model):
    r = min((json.loads(x) for x in Path(lessons).read_text(encoding="utf-8").splitlines()), key=lambda r: r["duration"])
    found = []
    for where, dtype in ((mx.cpu, mx.float32), (mx.gpu, mx.float16)):
        with mx.stream(where):
            mx.set_default_device(where)
            some = Lessons(Pupil(Model(model, dtype)), [r], wavs)
            pupil, (row, ids) = some.pupil, some.items[0]
            p, key = pupil.start(1), mx.random.key(5)
            p = like(p, [x if k % 2 == 0 else mx.random.normal(x.shape, key=mx.random.key(k)) * 1e-3 for k, x in enumerate(leaves(p))])
            loss, g = pupil.slope(p, [some.clip(row, ids)], key)
            found.append((loss, np.concatenate([np.array(x).ravel() for x in leaves(g)])))
    (a, x), (b, y) = found
    print(f"loss {a:.4f} and {b:.4f}; the slopes are {np.linalg.norm(x - y) / np.linalg.norm(x):.4f} of their length apart", flush=True)


if __name__ == "__main__":
    what, *rest = sys.argv[1:] or [""]
    if what == "cost" and len(rest) == 4:
        cost(*rest)
    elif what == "cost":            # each in a program of its own, so that its memory is its own
        for way in ("today", "thin"):
            subprocess.run([sys.executable, __file__, what, *rest, way], check=True)
    elif what == "reference":
        reference(*rest)
    elif what == "teach":
        teach_all(*rest)
    elif what == "same":
        same(*rest)
    else:
        raise SystemExit(__doc__)
