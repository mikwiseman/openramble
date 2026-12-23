"""On the rented machine: teaches public speakers and reads what they said on other days.   measure.py DIR SCRIPTS WHAT...

DIR/<person>/learn.jsonl {"id", "audio", "duration", "text"}, the newest piece last, with texts of our teachers, and DIR/<person>/test.jsonl
{"id", "audio", "duration"}. SCRIPTS as in ../daily-teach/server/learn.py, whose code does the teaching. WHAT is one or more of
  help    all 32 blocks, 40 minutes, three seeds and their average: today's recipe
  little  the same with one seed on 10 and 20 minutes; the last 8 and the last 4 blocks on 40; a scale and a shift of the encoder's output on 40
  long    the last of these with 30 passes too
  own:4   the last 4 blocks (or own:32) with other texts for the same 40 minutes: the teacher's again, 5.1's own, 5.1's own where it is sure, and
          5.1's own with cafe noise added to the lesson. Test in quiet and with the noise of another cafe
  human   lessons with the text people wrote, 40, 10 and 5 minutes of <person>/human.jsonl, and the same lessons with the teacher's text (same.jsonl)
  worst   5 minutes with the text people wrote, the pieces where 5.1 is wrong most
  stage   20 minutes as in "little", with the texts of stage.py
  lock    the versions of "help" on DIR/lock/dev.jsonl, clips with Voice Lock on
Texts go to DIR/out, numbers of the trainings too. Prints counts, seconds and memory, never words.
"""
import json
import random
import sys
import time
import types
from pathlib import Path

import learn

QUIET, D, BLOCKS = 1, 1024, 32          # QUIET as chosen on 23 December 2026, see ../daily-teach/README.md
SECONDS = {}


def say(*a):
    print(time.strftime("%H:%M:%S", time.gmtime()), *a, flush=True)


def newest(pieces, minutes):
    """The last pieces of about so many minutes, in their order."""
    out, s = [], 0
    for p in reversed(pieces):
        if s >= minutes * 60:
            break
        s += p[0]["duration"]
        out.insert(0, p)
    return out


class Measure:
    def __init__(self, d, scripts):
        self.d, self.c = d, learn.Class(d, scripts)
        self.torch, self.whole = self.c.torch, self.c.small.Small
        self.encode = self.c.lab.wrapper.encode
        (d / "out").mkdir(exist_ok=True)

    def last(self, blocks):
        """Only the numbers of the last blocks learn. The blocks before them are heard without remembering how, which saves time and memory."""
        def small(model, form):
            s = self.whole(model, form)
            for n, v in enumerate(s.p.values()):
                v.requires_grad_(n >= BLOCKS - blocks)
            return s
        return types.SimpleNamespace(Small=small)

    def output(self, lessons, public, seed, passes=3, hold=learn.HOLD):
        """A scale and a shift of the encoder's output. The encoder hears every lesson once; public clips were heard before."""
        torch, b, lab, rng = self.torch, self.c.bench, self.c.lab, random.Random(seed)
        items = [(r, i) for r, t in lessons if (i := b.ids(t))]
        heard, order = {}, sorted(items, key=lambda x: x[0]["duration"])
        for k in range(0, len(order), 16):
            now = [r for r, _ in order[k:k + 16]]
            x, n = b.batch(now)
            with torch.no_grad(), b.amp():
                e, el = lab.wrapper.encode(x, n)
            for r, y, long in zip(now, e.float(), el):
                heard[r["id"]] = y[:int(long)]
        p = torch.zeros(2, D, device=lab.dev, requires_grad=True)
        opt, step, deck = torch.optim.AdamW([p], lr=learn.RATE, weight_decay=0.0), 0, []
        for _ in range(passes):
            for now in learn.batches(items, rng):
                es, long = [heard[r["id"]] for r, _ in now], torch.tensor([len(i) for _, i in now], device=lab.dev)
                e, el = torch.nn.utils.rnn.pad_sequence(es, batch_first=True), torch.tensor([len(y) for y in es], device=lab.dev)
                t = torch.nn.utils.rnn.pad_sequence([torch.tensor(i, device=lab.dev) for _, i in now], batch_first=True)
                for g in opt.param_groups:
                    g["lr"] = learn.RATE * min(1.0, (step + 1) / 10)
                opt.zero_grad(set_to_none=True)
                with b.amp():
                    loss = b.loss(lab.model, e * (1 + p[0]) + p[1], el, t, long)[0]
                loss.backward()
                deck = deck or rng.sample(public, len(public))
                o, was, el = deck.pop()
                was, el = was.to(lab.dev).float(), el.to(lab.dev)
                e = was * (1 + p[0]) + p[1]
                real = (torch.arange(e.shape[1], device=lab.dev)[None] < el[:, None])[..., None]
                none = [k for k, (empty, lock) in enumerate(zip(o["b"]["is_empty"], o["b"]["has_owner"].tolist())) if empty and lock]
                with lab.amp():
                    words = lab.T.row_normalized_empty_label_loss(lab.model, e, el, none, [1.0] * len(none))
                (hold * (((e - was) ** 2) * real).sum() / ((was ** 2) * real).sum() + QUIET * words).backward()
                torch.nn.utils.clip_grad_norm_([p], 1.0)
                opt.step()
                step += 1
        return p.detach()

    def version(self, who, name, lessons, seed, kind):
        """One training, with its seconds and the memory at its peak, both beside what the models need."""
        torch, public = self.torch, self.c.public(sum(r["duration"] for r, _ in lessons) / 60)
        torch.cuda.empty_cache(), torch.cuda.reset_peak_memory_stats()
        before, begin = torch.cuda.memory_allocated(), time.time()
        if kind[0] == "output":
            out = self.output(lessons, public, seed, kind[1])
        else:
            self.c.small = self.last(kind[1])
            out = self.c.teach(lessons, public, seed, quiet=QUIET)
        torch.cuda.synchronize()
        row = {"person": who, "version": name, "seed": seed, "minutes": round(sum(r["duration"] for r, _ in lessons) / 60, 1), "seconds": round(time.time() - begin, 1),
               "gigabytes": round((torch.cuda.max_memory_allocated() - before) / 2 ** 30, 1)}
        with open(self.d / "out/cost.jsonl", "a", encoding="utf-8") as f:
            f.write(json.dumps(row) + "\n")
        say(*row.values())
        return out

    def putting(self, many, kind):
        """The model with these numbers inside; gives the way back."""
        lab, torch = self.c.lab, self.torch
        if many is None:
            return lambda: None
        if kind[0] == "output":
            p, encode = many, self.encode

            def bent(*a, **k):
                e, long = encode(*a, **k)
                return e.float() * (1 + p[0]) + p[1], long
            lab.wrapper.encode = bent
            return lambda: setattr(lab.wrapper, "encode", encode)
        add = self.whole(lab.model, "fold")
        with torch.no_grad():
            for v, *xs in zip(add.p.values(), *many):
                v.copy_(sum(x.float().to(v.device) for x in xs) / len(xs))
        add.attach()
        return add.detach

    def read(self, who, name, many, kind, test):
        back = self.putting(many, kind)
        said = self.c.bench.write(test)
        back()
        assert self.c.bench.fingerprint() == self.c.bench.first
        self.keep(f"{who}-{name}", said)

    def keep(self, name, said):
        (self.d / "out" / f"{name}.jsonl").write_text("".join(json.dumps({"id": i, "text": t}, ensure_ascii=False) + "\n" for i, t in said.items()), encoding="utf-8")

    def person(self, who, what):
        d = self.d / who
        lessons, why = learn.pairs(d, self.c.form)
        test = [{**r, "audio_path": str(d / r["audio"]), "offset": 0.0} for r in learn.rows(d / "test.jsonl")]
        say(who, "lessons", dict(why), round(sum(r["duration"] for r, _ in lessons) / 60, 1), "min; test", round(sum(r["duration"] for r in test) / 60, 1), "min")
        self.read(who, "plain", None, None, test)
        whole, kind = newest(lessons, 40), ("blocks", BLOCKS)
        if "help" in what:
            many = [self.version(who, "all-40", whole, s, kind) for s in learn.SEEDS]
            for s, n in zip(learn.SEEDS, many):
                (self.d / "out" / f"{who}-all-40-s{s}.f16").write_bytes(learn.plain(n))
                self.read(who, f"all-40-s{s}", [n], kind, test)
            self.read(who, "all-40", many, kind, test)
        if "little" in what:
            long = [("output-40-long", whole, ("output", 30))] if "long" in what else []
            for name, few, kind in (("all-10", newest(lessons, 10), kind), ("all-20", newest(lessons, 20), kind), ("last8-40", whole, ("blocks", 8)), ("last4-40", whole, ("blocks", 4)),
                                    ("output-40", whole, ("output", 3)), *long):
                n = self.version(who, name, few, 1, kind)
                self.read(who, name, n if kind[0] == "output" else [n], kind, test)
        for w in what:
            if w.startswith("own:"):
                self.own(who, whole, test, ("blocks", int(w[4:])))
        if "human" in what:
            self.human(who, test, ("blocks", BLOCKS))
        if "worst" in what:
            self.worst(who, test, ("blocks", BLOCKS))
        if "stage" in what:
            theirs = {r["id"]: r["text"] for r in learn.rows(d / "stage.jsonl")}
            some = [(r, t) for r, _ in newest(lessons, 20) if (t := self.c.form(theirs.get(r["id"], ""), r["duration"])[0])]
            self.read(who, "stage-20", [self.version(who, "stage-20", some, 1, ("blocks", BLOCKS))], ("blocks", BLOCKS), test)
        self.c.bench.feats.clear()

    def human(self, who, test, kind):
        """The person's own corrections, at their best: every word right. Both texts teach on the same pieces."""
        d, formed = self.d / who, {}
        for name in ("human", "same"):
            formed[name] = {r["id"]: (r, t) for r in learn.rows(d / f"{name}.jsonl") if (t := self.c.form(r["text"], r["duration"])[0])}
        both = [i for i in formed["human"] if i in formed["same"]]
        say(who, len(both), "lessons with both texts")
        for name, minutes in (("human", 40), ("same", 40), ("human", 10), ("same", 10), ("human", 5)):
            some = [({"id": r["id"], "audio_path": str(d / r["audio"]), "offset": 0.0, "duration": r["duration"]}, t) for r, t in (formed[name][i] for i in both)]
            n = [self.version(who, f"{name}-{minutes}", newest(some, minutes), 1, kind)]
            self.read(who, f"{name}-{minutes}", n, kind, test)

    def worst(self, who, test, kind, minutes=5):
        """The pieces a person would correct: most wrong words per second in what 5.1 writes of the newest 40 minutes."""
        import rules
        d, some = self.d / who, []
        for r in learn.rows(d / "human.jsonl"):
            if t := self.c.form(r["text"], r["duration"])[0]:
                some.append(({"id": r["id"], "audio_path": str(d / r["audio"]), "offset": 0.0, "duration": r["duration"]}, t, r["text"]))
        some = newest(some, 40)
        said = self.c.bench.write([r for r, _, _ in some])
        some.sort(key=lambda x: rules.wrong(said[x[0]["id"]], x[2])[0] / x[0]["duration"])             # the worst last, where newest() begins
        pick = [(r, t) for r, t, _ in newest(some, minutes)]
        say(who, len(pick), "pieces picked, 5.1 wrong in", sum(rules.wrong(said[r["id"]], t)[0] for r, _, t in some[-len(pick):]), "of", sum(len(rules.words(t)) for _, _, t in some[-len(pick):]), "words")
        self.read(who, f"worst-{minutes}", [self.version(who, f"worst-{minutes}", pick, 1, kind)], kind, test)

    def noisy(self, clips, cafe, low, high, tag):
        """The same clips with a cafe behind them, so many decibels under the voice."""
        import numpy as np
        import soundfile as sf
        rng, out = random.Random(tag), []
        (self.d / "noisy").mkdir(exist_ok=True)
        for r in clips:
            x, rate = sf.read(r["audio_path"], dtype="float32")
            n = rng.choice(cafe)
            at = rng.uniform(0, max(0, n["duration"] - len(x) / rate - 1))
            y, other = sf.read(n["audio_path"], start=int((n["offset"] + at) * rate), frames=len(x), dtype="float32", always_2d=True)
            assert rate == other == 16000
            y = np.resize(y[:, 0], len(x))
            y *= np.sqrt((x ** 2).mean() / ((y ** 2).mean() + 1e-12)) * 10 ** (-rng.uniform(low, high) / 20)
            z = x + y
            i, p = f"{r['id']}-{tag}", self.d / "noisy" / f"{r['id']}-{tag}.wav"
            sf.write(p, z / max(1, np.abs(z).max()), rate, subtype="PCM_16")
            out.append({**r, "id": i, "audio_path": str(p)})
        return out

    def own(self, who, lessons, test, kind):
        """What is left of the gain when nobody writes the right text."""
        import rules
        noise = Path("/mnt/v5data/manifests/noise")
        one = [r for r in learn.rows(noise / "realman_noise.jsonl") if r["stratum"] == "Cafeteria3"]
        two = [r for r in learn.rows(noise / "chime3_noise.jsonl") if "_CAF.CH1" in r["id"]]
        clips = [r for r, _ in lessons]
        loud, second, tests = self.noisy(clips, one, 5, 15, "l"), self.noisy(clips, one, 10, 10, "s"), self.noisy(test, two, 10, 10, "t")
        said, again = self.c.bench.write(clips), self.c.bench.write(second)
        mine, sure = {}, set()
        for r, s in zip(clips, second):
            text = self.c.form(rules.to_alphabet(said[r["id"]]), r["duration"])[0]
            if text and not rules.drop_reason(said[r["id"]], r["duration"]):
                mine[r["id"]] = text
                off, words = rules.wrong(again[s["id"]], said[r["id"]])
                if words and off <= words / 20:
                    sure.add(r["id"])
        ways = {"teacher": lessons, "own": [(r, mine[r["id"]]) for r in clips if r["id"] in mine], "sure": [(r, mine[r["id"]]) for r in clips if r["id"] in sure],
                "cafe": [(n, mine[r["id"]]) for r, n in zip(clips, loud) if r["id"] in mine]}
        self.read(who, "noisy-plain", None, None, tests)
        for name, some in ways.items():
            n = [self.version(who, f"way-{name}", some, 1, kind)]
            self.read(who, f"way-{name}", n, kind, test)
            self.read(who, f"noisy-{name}", n, kind, tests)
        for f in (self.d / "noisy").glob("*.wav"):
            f.unlink()

    def lock(self, people):
        """Clips with Voice Lock on: the owner in a cafe, and strangers alone."""
        import soundfile as sf
        c, lab, torch, batches, cache = self.c, self.c.lab, self.torch, [], {}
        rs = sorted(learn.rows(self.d / "lock/dev.jsonl"), key=lambda r: r["seconds"])
        for k in range(0, len(rs), 15):
            now, ss = rs[k:k + 15], []
            for r in now:
                x, _ = sf.read(self.d / "lock" / r["audio"], dtype="float32")
                text = "" if r["group"] == "strangers" else "x"
                ss.append(lab.T.ChampionSample(audio=x, clean_audio=None, text=text, tokens=[1] if text else [], owner_emb=None, has_owner=True, category="dev", is_empty=not text,
                                               enroll_wav=str(self.d / "lock" / r["owner"])))
            b = lab.T.collate_champion_samples(ss, speaker_encoder=lab.spk, device=lab.dev, owner_emb_noise_std=0.0, pos_low_sim_aug_prob=0.0, rng=lab.np.random.default_rng(1),
                                               enroll_emb_cache=cache)
            with torch.no_grad():
                x, n = lab.model.preprocessor(input_signal=b["audio"], length=b["audio_lens"])
            keep = {k2: (v.cpu() if torch.is_tensor(v) else v) for k2, v in b.items() if k2 not in ("audio", "clean_audio", "audio_lens")}
            batches.append(({"x": x.half().cpu(), "n": n.cpu(), "c": None, "b": keep}, [r["id"] for r in now]))
        for who in (None, *people):
            back = lambda: None
            if who:
                import numpy as np
                shapes = [v.shape for v in self.whole(lab.model, "fold").p.values()]
                many = []
                for s in learn.SEEDS:
                    a = torch.from_numpy(np.fromfile(self.d / "out" / f"{who}-all-40-s{s}.f16", dtype="<f2").copy())
                    many.append([v.view(*z) for v, z in zip(a.split([z[0] * z[1] for z in shapes]), shapes)])
                back = self.putting(many, ("blocks", BLOCKS))
            self.keep(f"lock-{who or 'plain'}", {i: t for o, ids in batches for i, t in zip(ids, lab.write(o))})
            back()
            say("lock", who or "5.1", "read")


def main(d, scripts, *what):
    d = Path(d)
    people = sorted(p.parent.name for p in d.glob("*/learn.jsonl"))
    m = Measure(d, Path(scripts))
    say("loaded,", round(m.torch.cuda.memory_allocated() / 2 ** 30, 1), "GB of models on the card;", len(people), "people")
    for who in people:
        m.person(who, what)
    if "lock" in what:
        m.lock(people)
    say("done")


if __name__ == "__main__":
    main(*sys.argv[1:])
