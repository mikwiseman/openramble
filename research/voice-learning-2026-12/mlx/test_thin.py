"""The slopes of thin.py against finite differences, with a tenth left out by chance as in a lesson.

    MODEL=<model file> CLIP=<WAV file of a few seconds> TEXT=<what is said> python3 -m unittest -v test_thin
"""
import os
import unittest

import mlx.core as mx

import thin
from model import Model, sound


class Thin(unittest.TestCase):
    @unittest.skipUnless("MODEL" in os.environ, "needs the model file")
    def test_slopes(self):
        pupil = thin.Pupil(Model(os.environ["MODEL"]))
        x, ids, key = pupil.model.front(sound(os.environ["CLIP"])), pupil.model.ids(os.environ["TEXT"]), mx.random.key(3)
        words = pupil.words(ids)
        whole = pupil.start(1)
        p = [a if k % 2 == 0 else mx.random.normal(a.shape, key=mx.random.key(k)) * 1e-3 for k, a in enumerate(thin.leaves(whole))]
        _, g = pupil.slope(thin.like(whole, p), x, words, ids, key)
        g = thin.leaves(g)
        long = mx.sqrt(sum((a ** 2).sum() for a in g))
        # Along the slope itself, and along the slope of the joint network alone.
        for name, part in (("all", g), ("joint", [a if k >= len(g) - 6 else mx.zeros_like(a) for k, a in enumerate(g)])):
            size = float(sum((a * b).sum() for a, b in zip(part, g)) / long)
            step = 2e-2 / float(long)
            there, back = (pupil.slope(thin.like(whole, [a + s * step * b for a, b in zip(p, part)]), x, words, ids, key)[0] for s in (1, -1))
            found = (there - back) / (2 * step) / float(long)
            self.assertAlmostEqual(found / size, 1, delta=.03, msg=name)


if __name__ == "__main__":
    unittest.main()
