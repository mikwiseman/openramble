"""On the rented machine: teaches the base model one person's lessons three times.   learn.py DIR SCRIPTS

DIR/learn.jsonl {"id", "audio", "duration", "text"} and DIR/wav. SCRIPTS: the folder of the training code, only read; beside it lie full-e/ (its Lab, and public
clips drawn for training: cafe, music, distant rooms, the owner and strangers with Voice Lock on).
DIR/out/s1.f16 s2.f16 s3.f16: the three trainings, 65,536 numbers each (see fold.py). DIR/out/known.jsonl: what the model writes with their average for the
public clips of SCRIPTS/harm.jsonl, so that the Mac can compare its engine with this code. Prints counts, or the kind and the place of a fault. Never words.

Beside every batch of lessons goes a batch of public clips, on which the encoder's output is held to what the base model gives (HOLD). The numbers sit where the
folded file has them, before the layers of Voice Lock, so what is learned with the lock on is what the app does.
"""
import json
import os
import random
import sys
import traceback
from collections import Counter
from pathlib import Path

RATE, PASSES, SEEDS = .001, 3, (1, 2, 3)        # the gentle setting the training code's own tests of 22 December 2026 ended with
HOLD = 3                                        # chosen on 23 December 2026 among 0, 1, 3, 10, 30 and 300, see README.md
QUIET = 1                                       # among 0, 1, 3 and 10


def rows(path):
    return [json.loads(x) for x in Path(path).read_text(encoding="utf-8").splitlines()]


def pairs(d, form):
    """The lessons in the form of our training lists. A text that cannot be right for its sound teaches nothing."""
    out, why = [], Counter()
    for r in rows(d / "learn.jsonl"):
        text, reason = form(r["text"], r["duration"])
        why[reason] += 1
        if text:
            out.append(({"id": r["id"], "audio_path": str(d / r["audio"]), "offset": 0.0, "duration": r["duration"]}, text))
    return out, why


def batches(items, rng, seconds=60.0, cells=70000):
    """Lessons of like length together, in a new order every pass."""
    out, now = [], []
    for it in sorted(items, key=lambda it: it[0]["duration"] * rng.uniform(.8, 1.25)):
        n, longest, words = len(now) + 1, max(r["duration"] for r, _ in (*now, it)), max(len(i) for _, i in (*now, it)) + 1
        if now and (n * longest > seconds or n * longest * 12.5 * words > cells):
            out, now = [*out, now], []
        now.append(it)
    out.append(now)
    rng.shuffle(out)
    return out


class Class:
    """The base model with its pupils' numbers. small.Lab knows the lock, run_people.Bench the lessons."""

    def __init__(self, d, scripts):
        for p in (scripts, scripts.parent / "full-e"):
            sys.path.append(str(p))
        os.environ.update(OUT=str(d), DATA=str(scripts.parent / "full-e/draws"))
        import run_people
        import small
        import voice_addon
        run_people.OUT = d          # it looks there for a file that says stop
        self.small, self.lab, self.form = small, small.Lab(), voice_addon.list_form
        self.bench, self.torch = run_people.Bench(model=self.lab.model, wrapper=self.lab.wrapper), self.lab.torch

    def heard(self, o):
        x, n, b, _ = self.lab.on(o)
        with self.lab.amp():
            e, long = self.lab.wrapper.encode(x, n, owner_emb=b["owner_emb"], fddt=b["fddt"], has_owner=b["has_owner"])
        return e.float(), long

    def public(self, minutes):
        """Public clips, about as many minutes as there are lessons, with what the base model hears in them."""
        out = []
        for o in self.lab.load("lessons", max(4, round(minutes * 60 / 97))):         # a file holds 97 seconds
            with self.torch.no_grad():
                e, long = self.heard(o)
            out.append((o, e.half().cpu(), long))
        return out

    def away(self, o, was, long):
        """How far the encoder's output has moved, as a share of its size, and how likely words are where the right answer is none: strangers with the lock on."""
        e, _ = self.heard(o)
        was = was.to(e.device).float()
        real = (self.torch.arange(e.shape[1], device=e.device)[None] < long.to(e.device)[:, None])[..., None]
        none = [k for k, (empty, lock) in enumerate(zip(o["b"]["is_empty"], o["b"]["has_owner"].tolist())) if empty and lock]
        with self.lab.amp():
            words = self.lab.T.row_normalized_empty_label_loss(self.lab.model, e, long, none, [1.0] * len(none))
        return (((e - was) ** 2) * real).sum() / ((was ** 2) * real).sum(), words

    def teach(self, lessons, public, seed, hold=HOLD, quiet=QUIET):
        """One training. Gives for each block (scale, shift), in the order of fold.py."""
        torch, b, rng = self.torch, self.bench, random.Random(seed)
        items = [(r, i) for r, t in lessons if (i := b.ids(t))]
        add = self.small.Small(self.lab.model, "fold").attach()
        ps, step, deck = list(add.p.values()), 0, []
        opt = torch.optim.AdamW(ps, lr=RATE, weight_decay=0.0)
        try:
            for _ in range(PASSES):
                for now in batches(items, rng):
                    x, n = b.batch([r for r, _ in now], rng)
                    long = torch.tensor([len(i) for _, i in now], device=x.device)
                    t = torch.zeros(len(now), int(long.max()), dtype=torch.long, device=x.device)
                    for k, (_, i) in enumerate(now):
                        t[k, :len(i)] = torch.tensor(i, device=x.device)
                    for g in opt.param_groups:
                        g["lr"] = RATE * min(1.0, (step + 1) / 10)
                    opt.zero_grad(set_to_none=True)
                    with b.amp():
                        e, el = self.lab.wrapper.encode(x, n)
                        loss = b.loss(self.lab.model, e, el, t, long)[0]
                    loss.backward()
                    if hold:
                        deck = deck or rng.sample(public, len(public))
                        far, words = self.away(*deck.pop())
                        (hold * far + quiet * words).backward()
                    torch.nn.utils.clip_grad_norm_(ps, 1.0)
                    opt.step()
                    step += 1
        finally:
            add.detach()
        return [v.detach().half().cpu() for v in ps]

    def writes(self, clips, many):
        """What the model writes for these clips with the average of several trainings. Afterwards the model must be as it was."""
        add = self.small.Small(self.lab.model, "fold")
        with self.torch.no_grad():
            for v, *xs in zip(add.p.values(), *many):
                v.copy_(sum(x.float() for x in xs) / len(xs))
        add.attach()
        said = self.bench.write(clips)
        add.detach()
        if self.bench.fingerprint() != self.bench.first:
            raise RuntimeError
        return said


def plain(numbers):
    return b"".join(v.numpy().astype("<f2").tobytes() for v in numbers)


def main(d, scripts):
    c = Class(d, scripts)
    lessons, why = pairs(d, c.form)
    minutes = sum(r["duration"] for r, _ in lessons) / 60
    public = c.public(minutes)
    many = [c.teach(lessons, public, s) for s in SEEDS]
    for s, numbers in zip(SEEDS, many):
        (d / f"out/s{s}.f16").write_bytes(plain(numbers))
    said = c.writes(rows(scripts / "harm.jsonl"), many)
    (d / "out/known.jsonl").write_text("".join(json.dumps({"id": i, "text": t}, ensure_ascii=False) + "\n" for i, t in said.items()), encoding="utf-8")
    print(f"taught {len(lessons)} pieces of {sum(why.values())}, {minutes:.1f} min")


def start(d, scripts):
    try:
        main(Path(d), Path(scripts))
    except BaseException as e:      # the text of an error could hold a word, so only its kind and place are shown
        at = traceback.extract_tb(e.__traceback__)[-1]
        print(f"a fault: {type(e).__name__} in {Path(at.filename).name}, line {at.lineno}")
        sys.exit(18)


if __name__ == "__main__":
    start(*sys.argv[1:])
