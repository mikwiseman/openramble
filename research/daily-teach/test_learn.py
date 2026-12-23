"""learn.Class with a tiny model in place of the real one. Needs torch, which this Mac's own Python and the tests on GitHub do not have: there it is skipped."""
import contextlib
import random
import sys
import types
import unittest
from pathlib import Path

try:
    import torch
except ImportError:
    torch = None
sys.path.insert(0, str(Path(__file__).resolve().parent / "server"))
import learn


@unittest.skipUnless(torch, "no torch")
class Holding(unittest.TestCase):
    def setUp(self):
        torch.manual_seed(1)
        first, last = torch.nn.Linear(4, 4), torch.nn.Linear(4, 4)
        self.numbers = numbers = {"scale": torch.zeros(4, requires_grad=True), "shift": torch.zeros(4, requires_grad=True)}

        class Small:                                    # as in full-e/small.py: numbers on what enters the last layer
            p = numbers

            def __init__(self, model, form):
                assert form == "fold"
                with torch.no_grad():
                    [v.zero_() for v in self.p.values()]

            def attach(self):
                self.hook = first.register_forward_hook(lambda m, i, o: o * (1 + self.p["scale"]) + self.p["shift"])
                return self

            def detach(self):
                self.hook.remove()

        def encode(x, n, owner_emb=None, fddt=None, has_owner=None):
            y = first(x.transpose(1, 2))
            return last(torch.tanh(y + (0 if owner_emb is None else owner_emb[:, None] * has_owner[:, None, None]))), n
        c = self.c = learn.Class.__new__(learn.Class)
        c.torch, c.small = torch, types.SimpleNamespace(Small=Small)
        quiet = types.SimpleNamespace(row_normalized_empty_label_loss=lambda model, e, long, rows, weights: sum(((e[k] ** 2).mean() for k in rows), e.sum() * 0))     # silence is 0 here
        lab = types.SimpleNamespace(model=None, T=quiet, wrapper=types.SimpleNamespace(encode=encode), amp=contextlib.nullcontext,
                                    on=lambda o: (o["x"], o["n"], o["b"], None), load=lambda name, limit: [self.clip(i) for i in range(limit)])
        bench = types.SimpleNamespace(first="same", fingerprint=lambda: "same", amp=contextlib.nullcontext, ids=lambda t: [1] * len(t.split()),
                                      batch=lambda rs, rng: (torch.ones(len(rs), 4, 5), torch.full((len(rs),), 5)),
                                      loss=lambda model, e, el, t, long: (((e - 3) ** 2).mean(),), write=lambda clips: {r["id"]: float(encode(torch.ones(1, 4, 5), None)[0].sum()) for r in clips})
        c.lab, c.bench = lab, bench
        self.lessons = [({"id": str(i), "duration": 5.0 + i % 20}, "a b c") for i in range(150)]
        self.addCleanup(setattr, learn, "RATE", learn.RATE)
        learn.RATE = .02

    def clip(self, i):
        r = torch.Generator().manual_seed(i)
        return {"x": torch.randn(3, 4, 7, generator=r), "n": torch.tensor([7, 5, 6]), "b": {"is_empty": [False, False, True], "owner_emb": torch.randn(3, 4, generator=r), "fddt": None, "has_owner": torch.tensor([True, False, True])}}

    def test_public_clips_hold_the_model_where_it_was(self):
        public = self.c.public(1)
        self.assertEqual(len(public), 4)
        self.assertLess(float(self.c.away(*public[0])[0]), 1e-6)

        def moved(hold, quiet=0, n=0):
            numbers = self.c.teach(self.lessons, public, 1, hold, quiet)
            with torch.no_grad():
                [v.copy_(x) for v, x in zip(self.numbers.values(), numbers)]
            add = self.c.small.Small
            hook = add.attach(types.SimpleNamespace(p=self.numbers))
            with torch.no_grad():
                far = sum(float(self.c.away(*p)[n]) for p in public)
            hook.hook.remove()
            return far
        free, held = moved(0), moved(300)
        self.assertGreater(free, .01)
        self.assertLess(held, free / 3)
        self.assertLess(moved(1, 100, 1), moved(1, 0, 1), "strangers stay silent")

    def test_what_lies_behind_a_clips_end_does_not_count(self):
        (o, was, long), = self.c.public(1)[:1]
        was[1, 5:] = 100
        self.assertLess(float(self.c.away(o, was, long)[0]), 1e-6)

    def test_a_training_is_the_same_twice_and_the_average_is_worn(self):
        public = self.c.public(1)
        a, b, other = (self.c.teach(self.lessons, public, s) for s in (1, 1, 2))
        self.assertTrue(all(torch.equal(x, y) for x, y in zip(a, b)))
        plain = self.c.bench.write([{"id": "x"}])["x"]
        self.assertNotEqual(self.c.writes([{"id": "x"}], [a, other])["x"], plain)
        self.assertEqual(self.c.bench.write([{"id": "x"}])["x"], plain, "taken off again")
        self.assertEqual(len(learn.plain(a)), 2 * 4 * 2)


class Batches(unittest.TestCase):
    def test_every_lesson_once_and_none_too_long(self):
        items = [({"duration": 1.0 + i % 30}, [1] * (i % 40)) for i in range(200)]
        got = learn.batches(items, random.Random(1))
        self.assertEqual(sorted(map(id, items)), sorted(id(x) for g in got for x in g))
        self.assertLessEqual(max(len(g) * max(r["duration"] for r, _ in g) for g in got), 60)


if __name__ == "__main__":
    unittest.main()
