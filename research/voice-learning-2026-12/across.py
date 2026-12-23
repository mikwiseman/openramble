"""On the rented machine: which way of teaching gets more of the teacher's right words across?   across.py DIR SCRIPTS

A worker. It takes the jobs of DIR/jobs one by one, <name>.json, and leaves <name>.done or <name>.failed; a file DIR/jobs/stop ends it. Several may run at once.
A job is {"who": person, "name": of the version, "way": {what differs from WAY}, "seeds": [1], "read": ["test", "pool", "switch", "lock", "harm"]}.
"cross": other person reads the test with a version that DIR/numbers has already; "keep": true puts the numbers there.

DIR/<person>/test.jsonl and pool.jsonl as in teachers.py, the lessons' texts in DIR/<person>/by-<teacher>.jsonl, DIR/<person>/way.json {"teacher": name, "second": name},
sound in DIR/sound/<person>/<id>.flac. DIR/lock as in measure.py. SCRIPTS as in ../daily-teach/server/learn.py.

Every version is put into the model's own weights, rounded to the 8 bits of the app's file, before anything is read; 5.1 is rounded the same way before it teaches or reads.
Texts go to DIR/out, for look.py and score.py. Prints counts, seconds and memory, never words.
"""
import json
import math
import os
import random
import sys
import time
import traceback
from pathlib import Path

import learn
import rules
import score

WAY = {"fold": 32,          # a scale and a shift of what enters the last so many blocks, 0: not taught
       "sized": False,      # a shift counts in the size of its block
       "low": 0,            # the rank of a small matrix beside every matrix of a block, 0: none
       "low_blocks": 32,    # in the last so many blocks
       "head": False,       # the prediction network and the joint network, whole
       "rate": .001, "low_rate": .001, "head_rate": .0001, "passes": 3,
       "hold": 3,           # the encoder's output stays near the base model's on public clips, squared distance
       "kl": 0,             # the joint network's chances stay near the base model's there, along what the base model writes
       "quiet": 1,
       "text": "teacher",   # teacher, second, agreed, human, or own
       "hard": 0,           # so many more passes over the pieces where the teacher hears other words than 5.1
       "others": 0,         # the lessons of so many other people of the same language beside one's own
       "mask": 0,           # so many more bands and moments of a lesson are hidden each time it is heard
       "drop": 0}           # share of what enters the small matrices that is left out each time
BLOCKS, D, STEPS = 32, 1024, 5          # five durations at the end of the joint network's answer
MATRICES = ("self_attn.linear_q", "self_attn.linear_k", "self_attn.linear_v", "self_attn.linear_out", "self_attn.linear_pos", "feed_forward1.linear1", "feed_forward1.linear2",
            "conv.pointwise_conv1", "conv.pointwise_conv2", "feed_forward2.linear1", "feed_forward2.linear2")
OTHERS = {w: ring[k + 1:] + ring[:k] for ring in (["E1", "E2", "E3", "E4", "E5"], ["R1", "R2", "R3", "R4", "M1", "M2"]) for k, w in enumerate(ring)}
OTHERS["ME"] = ["E1", "R1", "E2", "R2"]         # who dictates in both languages
FEW = 800                               # clips with Voice Lock on while choosing: all with strangers alone and as many of the owner


def say(*a):
    print(time.strftime("%H:%M:%S", time.gmtime()), *a, flush=True)


def eight(w):
    """The values a matrix has after it was written in the file's 8 bits (Q8_0): 32 values of a row share one scale, a half float."""
    x = w.squeeze(-1) if w.dim() == 3 else w
    g = x.float().reshape(-1, 32)
    size = g.abs().amax(1, keepdim=True) / 127
    q = g / size.where(size > 0, size.new_ones(()))
    q = q.sign() * (q.abs() + .5).floor()
    return (q * size.half().float()).reshape(w.shape).to(w.dtype)


def agreed(own, one, two):
    """5.1's own text; a word is changed, left out or put in only where both teachers do the same against it. Gives the text and how many words changed."""
    def key(t):
        return [score.words(w, False)[:1] for w in t]
    mine = own.split()
    at = [(i, k[0]) for i, k in enumerate(key(mine)) if k]
    base = [k for _, k in at]

    def edits(text):
        words = [(w, k[0]) for w, k in zip(text.split(), key(text.split())) if k]
        pairs, out, i, j = score.same([k for _, k in words], base)[::-1] + [(len(words), len(base))], {}, 0, 0
        for x, y in pairs:
            new, old = words[i:x], range(j, y)
            for n, o in enumerate(old):
                out["at", o] = new[n] if n < len(new) else None
            if len(new) > len(old):
                out["before", y] = tuple(new[len(old):])
            i, j = x + 1, y + 1
        return out
    a, b = edits(one), edits(two)
    same = {k: v for k, v in a.items() if k in b and (v is None) == (b[k] is None)
            and (v is None or ([w for _, w in v] == [w for _, w in b[k]] if k[0] == "before" else v[1] == b[k][1])) and "#" not in str(v and (v if k[0] == "before" else v[1]))}
    bare = lambda w: w.strip(".,?!:;\"«»()…-–—")
    out, place, changed = [], {i: n for n, (i, _) in enumerate(at)}, 0
    for i, w in enumerate(mine):
        n = place.get(i)
        if n is not None:
            for x, _ in same.get(("before", n), ()):
                out.append(bare(x))
                changed += 1
            if ("at", n) in same:
                changed += 1
                new = same["at", n]
                if new is None:
                    if w[-1] in ".?!" and out and out[-1][-1] not in ".,?!":
                        out[-1] += w[-1]
                    continue
                core, start = bare(new[0]), bare(w)
                core = core[:1].upper() + core[1:] if start[:1].isupper() and len(start) > 1 else core
                w = w.replace(start, core, 1) if start else core
        out.append(w)
    for x, _ in same.get(("before", len(base)), ()):
        out.append(bare(x))
        changed += 1
    return " ".join(out), changed


def decode(model, e, long, trace=False):
    """Greedy, as the app's engine goes (engine/src/ore_decoder.c): a frame that never ends takes ten pieces and not all that a clip may have, so a text that turns in circles
    stays short. ultra.greedy_tdt_batch of the training code has no such end and wrote up to 1,300 words for a clip of 14 seconds."""
    import torch
    import ultra
    dec, joint, n, blank = model.decoder, model.joint, e.shape[0], model.decoder.blank_idx
    durations, long = torch.tensor(ultra.DURATIONS, device=e.device), long.to(e.device).long()
    with torch.no_grad():
        f = joint.enc(e)
        g, st = dec.predict(None, None, add_sos=False, batch_size=1)
        p, h, k = joint.pred(g)[:, 0].expand(n, -1).clone(), st[0].expand(-1, n, -1).clone(), st[1].expand(-1, n, -1).clone()
        t, still, left, wrote, steps = torch.zeros_like(long), torch.zeros_like(long), ultra.MAX_SYMBOLS * long, [[] for _ in range(n)], []
        while bool((on := (t < long) & (left > 0)).any()):
            a = on.nonzero().squeeze(1)
            if trace:
                steps += [(b, x, len(wrote[b])) for b, x in zip(a.tolist(), t[a].tolist())]
            z = joint.joint_net((f[a, t[a]] + p[a])[:, None, None])[:, 0, 0]
            w, s = z[:, :-STEPS].argmax(-1), durations[z[:, -STEPS:].argmax(-1)]
            none = w == blank
            go = (s != 0) | none | (still[a] + 1 >= ultra.MAX_SYMBOLS)
            t[a] += torch.where(go, s.clamp(min=1), 0)
            still[a] = torch.where(go, 0, still[a] + 1)
            left[a] -= 1
            if bool((~none).any()):
                b, w = a[~none], w[~none]
                for x, y in zip(b.tolist(), w.tolist()):
                    wrote[x].append(y)
                g, new = dec.predict(w[:, None], (h[:, b].contiguous(), k[:, b].contiguous()), add_sos=False, batch_size=len(b))
                p[b], h[:, b], k[:, b] = joint.pred(g)[:, 0], new[0], new[1]
    return (wrote, steps) if trace else wrote


class Numbers:
    """What is taught in one training, with the hooks that let the model use it before it is put into the weights."""

    def __init__(self, c, way, seed, sizes=None):
        torch, model = c.torch, c.lab.model
        self.torch, self.model, self.hooks, self.groups = torch, model, [], []
        dev = c.lab.dev
        at = [("encoder.pre_encode.out", model.encoder.pre_encode.out)] + [(f"encoder.layers.{i}.norm_out", l.norm_out) for i, l in enumerate(model.encoder.layers[:-1])]
        assert len(at) == BLOCKS
        self.fold, self.low, self.head, self.drop = {}, {}, {}, way["drop"]
        for n, (name, m) in enumerate(at[BLOCKS - way["fold"]:]):
            self.fold[name] = (m, torch.zeros(2, D, device=dev, requires_grad=True), sizes[name] if way["sized"] else 1.0)
        if way["low"]:
            g = torch.Generator().manual_seed(seed)
            for i in range(BLOCKS - way["low_blocks"], BLOCKS):
                for n in MATRICES:
                    m = model.encoder.layers[i].get_submodule(n)
                    to, frm = m.weight.shape[:2]
                    a = ((torch.rand(way["low"], frm, generator=g) * 2 - 1) / math.sqrt(frm)).to(dev).requires_grad_(True)
                    self.low[f"encoder.layers.{i}.{n}.weight"] = (m, a, torch.zeros(to, way["low"], device=dev, requires_grad=True))
        if way["head"]:
            self.head = {n: p for n, p in model.named_parameters() if n.startswith(("decoder.", "joint."))}
            self.was = {n: p.detach().clone() for n, p in self.head.items()}
        for ps, rate in (([p for _, p, _ in self.fold.values()], way["rate"]), ([x for _, a, b in self.low.values() for x in (a, b)], way["low_rate"]), (list(self.head.values()), way["head_rate"])):
            if ps:
                self.groups.append({"params": ps, "lr": rate, "full": rate})

    def count(self):
        return sum(p.numel() for g in self.groups for p in g["params"])

    def attach(self):
        F, drop = self.torch.nn.functional, self.drop

        def fold(p, size):
            return lambda m, inp, out: out.float() * (1 + p[0]) + p[1] * size

        def low(a, b):
            def h(m, inp, out):
                x = inp[0].transpose(1, 2) if m.weight.dim() == 3 else inp[0]
                y = F.linear(F.linear(F.dropout(x, drop) if drop else x, a), b)
                return out + (y.transpose(1, 2) if m.weight.dim() == 3 else y).to(out.dtype)
            return h
        self.hooks = [m.register_forward_hook(fold(p, s)) for m, p, s in self.fold.values()] + [m.register_forward_hook(low(a, b)) for m, a, b in self.low.values()]
        for p in self.head.values():
            p.requires_grad_(True)
        return self

    def detach(self):
        """Takes everything out of the model and gives it as {"fold": {name: (scale, shift)}, "low": {name: (b, a)}, "head": {name: change}}."""
        for h in self.hooks:
            h.remove()
        out = {"fold": {n: self.torch.stack([p[0], p[1] * s]).detach().half().cpu() for n, (_, p, s) in self.fold.items()},
               "low": {n: (b.detach().half().cpu(), a.detach().half().cpu()) for n, (_, a, b) in self.low.items()},
               "head": {n: (p.detach() - self.was[n]).half().cpu() for n, p in self.head.items()}}
        with self.torch.no_grad():
            for n, p in self.head.items():
                p.copy_(self.was[n]).requires_grad_(False)
                p.grad = None
        return out


class Across:
    def __init__(self, d, scripts):
        self.d, self.c = d, learn.Class(d, scripts)
        self.torch, self.lab, self.bench = self.c.torch, self.c.lab, self.c.bench
        self.bench.ultra.greedy_tdt_batch = lambda model, e, long, budget: decode(model, e, long)          # everything is read as the app reads
        (d / "out").mkdir(exist_ok=True), (d / "numbers").mkdir(exist_ok=True)
        model = self.lab.model
        state = dict(model.named_parameters())
        inside = ("prediction.embed.weight", "weight_ih_l0", "weight_hh_l0", "weight_ih_l1", "weight_hh_l1", "joint.enc.weight", "joint.pred.weight")
        self.rounded = {n for n in state if n == "encoder.pre_encode.out.weight" or (n.startswith("encoder.layers.") and n.endswith(tuple(m + ".weight" for m in MATRICES)))
                        or n.endswith(inside) or (n.startswith("joint.joint_net") and n.endswith("weight"))}
        self.check(state)
        with self.torch.no_grad():
            for n in self.rounded:
                state[n].copy_(eight(state[n]))
        self.state, self.bench.first = state, self.bench.fingerprint()
        self.people, self.public_, self.sizes, self.sets = {}, {}, {}, {}
        say(len(self.rounded), "matrices rounded to 8 bits")

    def check(self, state):
        """Two matrices of the app's own file, sent along: the rounding here must give the same values."""
        import numpy as np
        for f in sorted((self.d / "file").glob("*.f32")):
            n, w = f.stem, state[f.stem]
            theirs = self.torch.from_numpy(np.fromfile(f, "<f4").copy()).view(w.shape).to(w.device)
            off = (eight(w) - theirs).abs().max() / theirs.abs().max()
            say("rounding against the file:", n.split(".")[0], f"largest difference {float(off):.6f} of the largest value")
            assert off < .02

    # ---- a person ----

    def person(self, who):
        if who not in self.people:
            d, sound = self.d / who, self.d / "sound" / who
            clip = lambda r: {**r, "audio_path": str(sound / f"{r['id']}.flac"), "offset": 0.0}
            pool, test = ([clip(r) for r in learn.rows(d / f"{f}.jsonl")] for f in ("pool", "test"))
            p = {"pool": pool, "test": test, **json.loads((d / "way.json").read_text())}
            p["texts"] = {n: {r["id"]: r["text"] for r in learn.rows(d / f"by-{n}.jsonl")} for n in {p["teacher"], p["second"], "human"} if (d / f"by-{n}.jsonl").exists()}
            self.people[who] = p
            own = self.d / f"out/{who}-pool-plain.jsonl"
            if not own.exists():
                self.keep(f"{who}-pool-plain", self.bench.write(pool))
                self.keep(f"{who}-plain", self.bench.write(test))
            p["own"] = {r["id"]: r["text"] for r in learn.rows(own)}
        return self.people[who]

    def lessons(self, who, way):
        p, out, changed = self.person(who), [], 0
        for r in p["pool"]:
            i, mine = r["id"], rules.to_alphabet(p["own"][r["id"]])
            if way["text"] == "agreed":
                text, n = agreed(mine, p["texts"][p["teacher"]].get(i, ""), p["texts"][p["second"]].get(i, ""))
                changed += n
            else:
                text = {"teacher": lambda: p["texts"][p["teacher"]], "second": lambda: p["texts"][p["second"]], "human": lambda: p["texts"]["human"], "own": lambda: {i: mine}}[way["text"]]().get(i, "")
            if text := self.c.form(text, r["duration"])[0]:
                out.append((r, text))
        if changed:
            say(who, "agreed changes", changed, "words of", sum(len(score.words(t)) for t in p["own"].values()))
        return out

    def public(self, minutes):
        """Public clips with what 5.1 hears in them, and along what it writes there its chances."""
        n = max(4, round(minutes * 60 / 97))
        if n not in self.public_:
            self.public_[n] = [(o, was, long, path, self.chances(was.to(self.lab.dev).float(), path).half())
                               for o, was, long in self.c.public(minutes) for path in [self.path(was.to(self.lab.dev).float(), long.to(self.lab.dev))]]
        return self.public_[n]

    def path(self, e, long):
        """What 5.1 writes for a batch, step by step: (clip, frame, how many pieces are written before), and the pieces."""
        torch = self.torch
        wrote, steps = decode(self.lab.model, e, long, True)
        most = max(1, *map(len, wrote))
        pieces = torch.tensor([x + [0] * (most - len(x)) for x in wrote], device=e.device)
        return torch.tensor(steps, device=e.device).T, pieces, torch.tensor([len(x) for x in wrote], device=e.device)

    def chances(self, e, path, grad=False):
        """Log chances at every step of the path: of all pieces, then of the five durations."""
        torch, m, ((b, t, u), pieces, many) = self.torch, self.lab.model, path
        with torch.set_grad_enabled(grad), torch.backends.cudnn.flags(enabled=False):
            g, _, _ = m.decoder(targets=pieces, target_length=many)
            z = m.joint.joint_net(m.joint.enc(e[b, t]) + m.joint.pred(g.transpose(1, 2)[b, u])).float()
            return torch.cat([z[:, :-STEPS].log_softmax(-1), z[:, -STEPS:].log_softmax(-1)], -1)

    def size(self, who, lessons):
        """The root of the mean square of what enters each block, over the lessons."""
        torch, got, hooks, m = self.torch, {}, [], self.lab.model
        if who not in self.sizes:
            at = [("encoder.pre_encode.out", m.encoder.pre_encode.out)] + [(f"encoder.layers.{i}.norm_out", l.norm_out) for i, l in enumerate(m.encoder.layers[:-1])]
            long = [0]

            def look(n):
                def h(_, inp, out):
                    real = torch.arange(out.shape[1], device=out.device)[None] < long[0][:, None]
                    a, b = got.get(n, (0, 0))
                    got[n] = a + float((out.float() ** 2).mean(-1)[real].sum()), b + int(real.sum())
                return h
            hooks = [x.register_forward_hook(look(n)) for n, x in at]
            for now in learn.batches([(r, [0]) for r, _ in lessons], random.Random(0)):
                x, n = self.bench.batch([r for r, _ in now])
                long[0] = torch.div(n + 7, 8, rounding_mode="floor")
                with torch.no_grad(), self.bench.amp():
                    self.lab.wrapper.encode(x, n)
            [h.remove() for h in hooks]
            self.sizes[who] = {n: math.sqrt(a / b) for n, (a, b) in got.items()}
        return self.sizes[who]

    # ---- one training ----

    def teach(self, who, way, seed):
        torch, b, lab, rng = self.torch, self.bench, self.lab, random.Random(seed)
        lessons = own = self.lessons(who, way)
        for other in OTHERS.get(who, [])[:way["others"]]:
            lessons = lessons + self.lessons(other, way)
        items = [(r, i) for r, t in lessons if (i := b.ids(t))]
        p = self.person(who)
        hard = [it for it in items if score.words(p["own"][it[0]["id"]]) != score.words(p["texts"][p["teacher"]].get(it[0]["id"], ""))] if way["hard"] else []
        public = self.public(sum(r["duration"] for r, _ in own) / 60)
        sizes = self.size(who, own) if way["sized"] else None
        torch.cuda.synchronize(), torch.cuda.empty_cache(), torch.cuda.reset_peak_memory_stats()
        before, begin = torch.cuda.memory_allocated(), time.time()
        add = Numbers(self.c, way, seed, sizes).attach()
        opt, step, deck, last, still = torch.optim.AdamW(add.groups, weight_decay=0.0), 0, [], [], not (add.fold or add.low)
        try:
            for turn in range(way["passes"] + way["hard"]):
                for now in learn.batches(items if turn < way["passes"] else hard, rng):
                    x, n = b.batch([r for r, _ in now], rng)
                    self.hide(x, n, way["mask"], rng)
                    long = torch.tensor([len(i) for _, i in now], device=x.device)
                    t = torch.nn.utils.rnn.pad_sequence([torch.tensor(i, device=x.device) for _, i in now], batch_first=True)
                    for g in opt.param_groups:
                        g["lr"] = g["full"] * min(1.0, (step + 1) / 10)
                    opt.zero_grad(set_to_none=True)
                    with torch.backends.cudnn.flags(enabled=not add.head):
                        with b.amp(), torch.set_grad_enabled(not still):
                            e, el = lab.wrapper.encode(x, n)
                        with b.amp():
                            loss = b.loss(lab.model, e, el, t, long)[0]
                        loss.backward()
                    last = [*last[-29:], float(loss.detach())]
                    deck = deck or rng.sample(public, len(public))
                    self.hold(way, *deck.pop(), still).backward()
                    for g in add.groups:
                        torch.nn.utils.clip_grad_norm_(g["params"], 1.0)
                    opt.step()
                    step += 1
        finally:
            out = add.detach()
        torch.cuda.synchronize()
        cost = {"seconds": round(time.time() - begin, 1), "gigabytes": round((torch.cuda.max_memory_allocated() - before) / 2 ** 30, 1), "steps": step, "numbers": add.count(),
                "minutes": round(sum(r["duration"] for r, _ in lessons) / 60, 1), "loss": round(sum(last) / len(last), 4), "hard": len(hard)}
        assert b.fingerprint() == b.first, "the model changed"
        return out, cost

    @staticmethod
    def hide(x, n, times, rng):
        """More of the masks that run_people.Bench.batch lays over a lesson."""
        for i, long in enumerate(n.tolist()):
            for _ in range(times):
                w = rng.randrange(0, 21)
                a = rng.randrange(0, x.shape[1] - w)
                x[i, a:a + w] = 0
                w = rng.randrange(0, max(1, long // 15))
                a = rng.randrange(0, max(1, long - w))
                x[i, :, a:a + w] = 0

    def hold(self, way, o, was, long, path, chances, still):
        """What it costs to move on a batch of public clips."""
        torch, lab, was, long = self.torch, self.lab, was.to(self.lab.dev).float(), long.to(self.lab.dev)
        e, total = was, 0
        if not still:
            e, _ = self.c.heard(o)
            if way["hold"]:
                real = (torch.arange(e.shape[1], device=e.device)[None] < long[:, None])[..., None]
                total = total + way["hold"] * (((e - was) ** 2) * real).sum() / ((was ** 2) * real).sum()
        if way["kl"]:
            new, old = self.chances(e, path, True), chances.float()
            total = total + way["kl"] * (old.exp() * (old - new)).sum() / len(old)
        if way["quiet"]:
            none = [k for k, (empty, lock) in enumerate(zip(o["b"]["is_empty"], o["b"]["has_owner"].tolist())) if empty and lock]
            with lab.amp(), torch.backends.cudnn.flags(enabled=not way["head"]):
                total = total + way["quiet"] * lab.T.row_normalized_empty_label_loss(lab.model, e, long, none, [1.0] * len(none))
        return total

    # ---- reading ----

    def putting(self, many):
        """The average of these trainings goes into the weights as the app's file would have them. Gives the way back."""
        torch, was = self.torch, {}

        def change(name, f):
            w = self.state[name]
            was.setdefault(name, w.detach().clone())
            w.copy_(f(w.double()).to(w.dtype))
        mean = lambda kind, name: sum(x[kind][name].double() for x in many).to(self.lab.dev) / len(many)
        with torch.no_grad():
            for n in many[0]["fold"]:
                s, t = mean("fold", n)
                change(n + ".weight", lambda w: w * ((1 + s)[:, None] if w.dim() == 2 else 1 + s))
                change(n + ".bias", lambda w: w * (1 + s) + t)
            for n in many[0]["low"]:
                more = sum(x["low"][n][0].to(self.lab.dev).double() @ x["low"][n][1].to(self.lab.dev).double() for x in many) / len(many)
                change(n, lambda w: w + more.view(w.shape))
            for n in many[0]["head"]:
                change(n, lambda w: w + mean("head", n))
            for n in was:
                if n in self.rounded and n != "encoder.pre_encode.out.weight":          # there fold.py changes the scales of the 8 bits and not the values
                    self.state[n].copy_(eight(self.state[n]))

        def back():
            with torch.no_grad():
                for n, w in was.items():
                    self.state[n].copy_(w)
            assert self.bench.fingerprint() == self.bench.first, "the model is not what it was"
        return back

    def surprise(self, clips):
        """The loss a piece of text of what people wrote, over the clips that have a text of their own: finer than counting wrong words."""
        torch, b, talks, whole, size = self.torch, self.bench, {}, 0, 0
        for r in clips:
            talks.setdefault(r.get("talk", r["id"]), []).append(r)
        items = [(r[0], i) for r in talks.values() if len(r) == 1 and (t := self.c.form(r[0]["human"].replace("_", " "), r[0]["duration"])[0]) and (i := b.ids(t))]
        for now in learn.batches(items, random.Random(0)) if items else ():
            x, n = b.batch([r for r, _ in now])
            long = torch.tensor([len(i) for _, i in now], device=x.device)
            t = torch.nn.utils.rnn.pad_sequence([torch.tensor(i, device=x.device) for _, i in now], batch_first=True)
            with torch.no_grad(), b.amp():
                e, el = self.lab.wrapper.encode(x, n)
                whole += float(b.loss(self.lab.model, e, el, t, long)[1].sum())
            size += int(long.sum())
        return round(whole / size, 4) if size else None

    def set(self, name):
        """Public clips: "switch" from English to Russian and back, "harm" the public talk and cafe clips of learn.py, "lock" and "lock-all" with Voice Lock on."""
        if name not in self.sets:
            if name == "switch":
                m = Path("/mnt/v5rw/voice6/exam/home/.openramble/voice6/dev/in")
                rs = json.loads((m / "manifest.json").read_text())["suites"]["H-Switch-EN-RU"]
                self.sets[name] = [{"id": r["id"], "audio_path": str(m / r["relpath"]), "offset": 0.0, "duration": r["seconds"], "human": r.get("reference") or r["sentence"]} for r in rs]
                (self.d / "out/switch.jsonl").write_text("".join(json.dumps({"id": r["id"], "duration": r["duration"], "human": r["human"]}, ensure_ascii=False) + "\n" for r in self.sets[name]), encoding="utf-8")
            elif name == "harm":
                self.sets[name] = learn.rows(Path(self.d / "scripts").resolve() / "harm.jsonl")
            else:
                rs = learn.rows(self.d / "lock/dev.jsonl")
                if name == "lock":
                    owner = [r for r in rs if r["group"] != "strangers"]
                    strangers = [r for r in rs if r["group"] == "strangers"]
                    rs = strangers + random.Random(1).sample(owner, FEW - len(strangers))
                self.sets[name] = self.locked(rs)
        return self.sets[name]

    def locked(self, rs):
        """As measure.py reads them."""
        import soundfile as sf
        lab, torch, out, cache = self.lab, self.torch, [], {}
        rs = sorted(rs, key=lambda r: r["seconds"])
        for k in range(0, len(rs), 15):
            now, ss = rs[k:k + 15], []
            for r in now:
                x, _ = sf.read(self.d / "lock" / r["audio"], dtype="float32")
                text = "" if r["group"] == "strangers" else "x"
                ss.append(lab.T.ChampionSample(audio=x, clean_audio=None, text=text, tokens=[1] if text else [], owner_emb=None, has_owner=True, category="dev", is_empty=not text,
                                               enroll_wav=str(self.d / "lock" / r["owner"])))
            b = lab.T.collate_champion_samples(ss, speaker_encoder=lab.spk, device=lab.dev, owner_emb_noise_std=0.0, pos_low_sim_aug_prob=0.0, rng=lab.np.random.default_rng(1), enroll_emb_cache=cache)
            with torch.no_grad():
                x, n = lab.model.preprocessor(input_signal=b["audio"], length=b["audio_lens"])
            keep = {k2: (v.cpu() if torch.is_tensor(v) else v) for k2, v in b.items() if k2 not in ("audio", "clean_audio", "audio_lens")}
            out.append(({"x": x.half().cpu(), "n": n.cpu(), "c": None, "b": keep}, [r["id"] for r in now]))
        return out

    def read(self, who, tag, what):
        """Everything that is read with the model as it is now. tag: "plain" or "taught-NAME", as look.py wants the names."""
        out = {}
        for w in what:
            if w in ("test", "pool"):
                self.keep(f"{who}-{tag}" if w == "test" else f"{who}-pool-{tag}", self.bench.write(self.person(who)[w]))
                if w == "test":
                    out["surprise"] = self.surprise(self.person(who)["test"])
            elif w in ("switch", "harm"):
                self.keep(f"{w}-{who}-{tag}", self.bench.write(self.set(w)))
            else:
                self.keep(f"{w}-{who}-{tag}", {i: t for o, ids in self.set(w) for i, t in zip(ids, self.lab.write(o))})
        return out

    def keep(self, name, said):
        f = self.d / "out" / f"{name}.jsonl"
        f.with_suffix(".part").write_text("".join(json.dumps({"id": i, "text": t}, ensure_ascii=False) + "\n" for i, t in said.items()), encoding="utf-8")
        f.with_suffix(".part").replace(f)

    def job(self, j):
        torch, who, name = self.torch, j["who"], j["name"]
        read = j.get("read", ["test", "pool", "switch", "lock"])
        row = {"who": who, "name": name}
        if name == "plain":
            row |= self.read(who, "plain", read)
        else:
            if "cross" in j:
                many = torch.load(self.d / "numbers" / f"{j['cross']}.pt")
            else:
                way = {**WAY, **j.get("way", {})}
                assert set(way) == set(WAY), "an unknown setting"
                got = [self.teach(who, way, s) for s in j.get("seeds", [1])]
                many = [g[0] for g in got]
                row |= {"way": j.get("way", {}), "seeds": j.get("seeds", [1]), **got[0][1], "all_seconds": round(sum(g[1]["seconds"] for g in got), 1)}
                if j.get("keep"):
                    torch.save(many, self.d / "numbers" / f"{who}-{name}.pt")
            back = self.putting(many)
            row |= self.read(who, f"taught-{name}", read)
            back()
        torch.cuda.empty_cache()
        with open(self.d / "out/cost.jsonl", "a", encoding="utf-8") as f:
            f.write(json.dumps(row) + "\n")
        return row


def main(d, scripts):
    d, scripts = Path(d), Path(scripts)
    if not (d / "scripts").exists():
        (d / "scripts").symlink_to(scripts)
    a = Across(d, scripts)
    say("loaded,", round(a.torch.cuda.memory_allocated() / 2 ** 30, 1), "GB of models on the card")
    while not (d / "jobs/stop").exists():
        j = next(iter(sorted((d / "jobs").glob("*.json"))), None)
        if j is None:
            time.sleep(2)
            continue
        mine = j.with_suffix(f".run{os.getpid()}")
        try:
            j.rename(mine)
        except FileNotFoundError:           # another worker was faster
            continue
        t = time.time()
        try:
            row = a.job(json.loads(mine.read_text()))
            mine.rename(j.with_suffix(".done"))
            say(j.stem, {k: v for k, v in row.items() if k not in ("who", "name", "way")}, f"{time.time() - t:.0f} s in all")
        except Exception as e:              # its text could hold a word, so only its kind and place are shown
            at = [f"{Path(x.filename).name}:{x.lineno}" for x in traceback.extract_tb(e.__traceback__)][-4:]
            mine.rename(j.with_suffix(".failed"))
            say(j.stem, "a fault:", type(e).__name__, *at, str(e)[:160] if isinstance(e, (AssertionError, RuntimeError)) else "")
            a.torch.cuda.empty_cache()
            if a.bench.fingerprint() != a.bench.first:
                raise SystemExit("the model is not what it was")


if __name__ == "__main__":
    main(*sys.argv[1:])
