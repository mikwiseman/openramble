"""The loss against every way written out one by one, against finite differences, and against the repository's PyTorch loss if there is a torch."""
import sys
import unittest
from pathlib import Path

import mlx.core as mx
import numpy as np

import loss

try:
    import torch
except ImportError:
    torch = None


class Tiny:
    """A joint network with 6 pieces (and blank) and the durations 0 to 4."""
    blank, durations = 6, [0, 1, 2, 3, 4]

    def __init__(self, r, d=8):
        self.out, self.enc = (mx.array(r.normal(size=s).astype("f4")) for s in ((d, 12), (d, d)))

    def heard(self, enc):
        return enc @ self.enc

    def joint(self, heard, past, cells=None):
        y = mx.maximum(heard + past, 0) @ self.out
        return y[..., :7], y[..., 7:]


def ways(blank, piece, far, t=0, u=0):
    """The chance of everything that can follow cell (t, u), each way added by itself."""
    frames, rows, most = far.shape
    if t >= frames:
        return 0
    out = sum(np.exp(blank[t, u] + far[t, u, d]) * (u == rows - 1 if t + d == frames else ways(blank, piece, far, t + d, u))
              for d in range(1, most) if t + d <= frames)
    if u < rows - 1:
        out += sum(np.exp(piece[t, u] + far[t, u, d]) * ways(blank, piece, far, t + d, u + 1) for d in range(most))
    return out


class Loss(unittest.TestCase):
    def setUp(self):
        self.r = np.random.default_rng(1)

    def random(self, frames, pieces):
        blank, piece = (self.r.uniform(-4, 0, (frames, pieces + 1)) for _ in range(2))
        far = self.r.normal(size=(frames, pieces + 1, 5))
        return blank, piece, far - np.logaddexp.reduce(far, axis=-1, keepdims=True)

    def test_the_sum_over_all_ways(self):
        for frames in range(1, 7):
            for pieces in range(4):
                x = self.random(frames, pieces)
                self.assertAlmostEqual(loss.walk(*x)[0], np.log(ways(*x)), places=9)

    def test_use_is_the_slope_of_the_sum(self):
        x = self.random(6, 3)
        use = loss.walk(*x)[1:]
        self.assertAlmostEqual(use[1].sum(), 3, places=9)       # every way writes each piece once
        for k in range(3):
            for at in np.ndindex(x[k].shape):
                up, down = ([y.copy() for y in x] for _ in range(2))
                up[k][at] += 1e-5
                down[k][at] -= 1e-5
                self.assertAlmostEqual(use[k][at], (loss.walk(*up)[0] - loss.walk(*down)[0]) / 2e-5, places=6)

    def clip(self, frames, pieces):
        new = lambda *s: mx.array(self.r.normal(size=s).astype("f4"))
        return Tiny(self.r), new(frames, 8), new(pieces + 1, 8), [int(i) for i in self.r.integers(0, 6, pieces)]

    def test_the_gradient_reaches_the_encoder(self):
        """Along random directions, against the same loss in double precision."""
        m, enc, past, ids = self.clip(20, 7)
        slope = np.array(mx.grad(lambda e: loss.tdt(m, e, past, ids)[0])(enc), "f8")
        e, p, out, way = (np.array(x, "f8") for x in (enc, past, m.out, m.enc))

        def exact(e):
            y = np.maximum((e @ way)[:, None] + p, 0) @ out
            logs = [x - np.logaddexp.reduce(x, axis=-1, keepdims=True) for x in (y[..., :7], y[..., 7:])]
            piece = np.pad(np.stack([logs[0][:, u, i] for u, i in enumerate(ids)], 1), ((0, 0), (0, 1)), constant_values=loss.NEVER)
            return -loss.walk(logs[0][..., 6] - loss.SIGMA, piece - loss.SIGMA, logs[1])[0]
        self.assertAlmostEqual(loss.tdt(m, enc, past, ids)[1], exact(e), places=4)
        for _ in range(9):
            to = self.r.normal(size=e.shape)
            self.assertAlmostEqual((slope * to).sum(), (exact(e + 1e-6 * to) - exact(e - 1e-6 * to)) / 2e-6, delta=1e-3)

    def test_cells_nobody_passes_can_be_left_out(self):
        m, enc, past, ids = self.clip(20, 7)
        _, all_, passed = loss.tdt(m, 4 * enc, past, ids)
        _, some, _ = loss.tdt(m, 4 * enc, past, ids, passed > 1e-6)
        self.assertLess((passed > 1e-6).sum(), passed.size)
        self.assertAlmostEqual(all_, some, places=3)

    def test_no_words_at_all(self):
        m, enc, past, ids = self.clip(9, 0)
        blank, piece, far = loss.tables(m, m.heard(enc), past, ids)
        self.assertAlmostEqual(loss.tdt(m, enc, past, ids)[1], -np.log(ways(blank, piece, far)), places=9)

    @unittest.skipUnless(torch, "no torch")
    def test_as_the_loss_our_models_are_trained_with(self):
        sys.path.append(str(Path(__file__).resolve().parents[2] / "voice-2026-11/train"))
        from tdt_loss import tdt_loss
        for frames, pieces in ((20, 7), (5, 9), (40, 1)):
            m, enc, past, ids = self.clip(frames, pieces)
            slope = mx.grad(lambda e: loss.tdt(m, e, past, ids)[0])(enc)
            e, p, out, way = (torch.tensor(np.array(x)) for x in (enc, past, m.out, m.enc))
            e.requires_grad_()
            scores = torch.relu((e @ way)[:, None] + p[None]) @ out
            theirs = tdt_loss(scores[None], torch.tensor([ids]), torch.tensor([frames]), torch.tensor([pieces]), blank=6, durations=m.durations, sigma=loss.SIGMA)
            theirs.sum().backward()
            self.assertAlmostEqual(loss.tdt(m, enc, past, ids)[1], theirs.item(), places=4)
            np.testing.assert_allclose(np.array(slope), e.grad.numpy(), atol=2e-5)


if __name__ == "__main__":
    unittest.main()
