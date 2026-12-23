"""The model and the pupil against the app's own engine, on real clips. Needs three things and is skipped without them:

    MODEL=<openramble-voice-v5-Q8_0.gguf> ORE=<ore-cli built from engine/> CLIPS=<folder of WAV files, at most 30 seconds each> python3 -m unittest -v
"""
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

import mlx.core as mx
import numpy as np

import model
import teach

sys.path.append(str(Path(__file__).resolve().parents[2] / "daily-teach"))
import fold

FILE, ORE, CLIPS = (os.environ.get(k) for k in ("MODEL", "ORE", "CLIPS"))


def apart(a, b):
    return float(np.linalg.norm(np.array(a) - np.array(b)) / np.linalg.norm(np.array(b)))


def rounded(x, w):
    """A product as the engine computes it: every 32 values of x are rounded to 8 bits, with a scale in half precision."""
    g = x.reshape(*x.shape[:-1], -1, 32)
    d = mx.abs(g).max(-1, keepdims=True) / 127
    return (mx.round(g / mx.where(d > 0, d, 1)) * d.astype(mx.float16).astype(mx.float32)).reshape(x.shape) @ w.T


def engine(file, clips, folder):
    """[(ids, {name: numbers})] of the app's engine."""
    out = []
    for c in clips:
        (folder / "list").write_text(f"{c}\n")
        env = {**os.environ, "ORE_DUMP_DIR": str(folder), "ORE_WHOLE": "1"}
        said = subprocess.run([ORE, "dump", file, folder / "list", "2", "--no-marks"], env=env, check=True, capture_output=True, text=True).stdout
        numbers = {f.stem: np.fromfile(f, "f4").reshape([int(n) for n in f.with_suffix(".shape").read_text().split()]) for f in folder.glob("*.f32")}
        out.append(([int(x.split("@")[0]) for x in said.split("\t")[2].split()], numbers))
    return out


@unittest.skipUnless(FILE and ORE and CLIPS, "no MODEL, ORE and CLIPS")
class Real(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.temp = tempfile.TemporaryDirectory()
        cls.addClassCleanup(cls.temp.cleanup)
        cls.dir, cls.clips = Path(cls.temp.name), sorted(Path(CLIPS).glob("*.wav"))
        cls.truth, cls.m = engine(FILE, cls.clips, cls.dir), model.Model(FILE)
        cls.front = [cls.m.front(model.sound(c)) for c in cls.clips]
        cls.enc = cls.m.through(list(cls.front), range(cls.m.blocks))

    def test_the_text_is_the_engines(self):
        for c, enc, (ids, x) in zip(self.clips, self.enc, self.truth):
            print(f"\n  {len(enc) * .08:4.0f} s, {len(ids)} pieces; encoder's output apart by {apart(enc, x['enc.final']):.4f}", end="")
            self.assertEqual(self.m.write(enc), ids, c.name)
            self.assertLess(apart(enc, x["enc.final"]), .2)

    def test_with_the_engines_rounding_each_step_is_the_engines(self):
        """The engine rounds what meets an 8-bit weight. With that put in, each step, begun from the engine's own numbers, is as near to the engine as to itself
        after a change in the seventh digit of what enters: a value on the edge between two of the 255 steps falls to one side or the other."""
        plain, model.times = model.times, rounded
        self.addCleanup(setattr, model, "times", plain)
        far, nudged = {}, {}
        for c, (_, x) in zip(self.clips[:3], self.truth):
            sound = model.sound(c)
            self.assertLess(np.abs(self.m.mel(sound).T - x["enc.mel.in"]).max(), 1e-5)
            self.assertLess(apart(self.m.front(sound), x["enc.pre_encode.out"]), 1e-4)
            for i in (0, 1, 15, 31):
                w = self.m.block(i)
                w["places"] = w["places"].astype(mx.float16).astype(mx.float32)     # the engine keeps these in half precision
                enters = mx.array(x[f"enc.block.{i - 1}.out"] if i else x["enc.pre_encode.out"])
                ours = model.block(enters, w, self.m.heads)
                far[i] = max(far.get(i, 0), apart(ours, x[f"enc.block.{i}.out"]))
                for k in range(3):
                    nudge = 1 + 1e-7 * mx.random.normal(enters.shape, key=mx.random.key(k))
                    nudged[i] = max(nudged.get(i, 0), apart(model.block(enters * nudge, w, self.m.heads), ours))
        for i in far:
            print(f"\n  block {i}: {far[i]:.1g} from the engine, {nudged[i]:.1g} from itself after a nudge", end="")
            self.assertLess(far[i], 2 * nudged[i])

    def test_a_text_becomes_the_pieces_the_model_writes(self):
        same = 0
        for ids, _ in self.truth:
            self.assertEqual(self.m.text(self.m.ids(self.m.text(ids))), self.m.text(ids))
            same += self.m.ids(self.m.text(ids)) == ids
        self.assertGreaterEqual(same, .8 * len(self.truth))      # now and then the model spells a word with other pieces
        self.assertIsNone(self.m.ids("\u6f22"))

    def test_the_gradient_through_a_block(self):
        k = min(range(len(self.clips)), key=lambda i: len(self.enc[i]))
        pupil, ids = teach.Pupil(self.m, 2), self.truth[k][0]
        r = {"x": pupil.ready([model.sound(self.clips[k])])[0], "past": self.m.past(ids), "near": None}
        _, slope = pupil.said(pupil.zeros(), r, ids)
        pupil.careful = True
        _, again = pupil.said(pupil.zeros(), r, ids)
        for name in slope:
            self.assertLess(apart(again[name], slope[name]), 1e-5)          # with checkpoints it is the same
        dice = np.random.default_rng(0)
        for name in slope:
            way = mx.array(dice.normal(size=slope[name].shape).astype("f4")) * mx.sqrt((slope[name] ** 2).mean()) + slope[name]
            way = way / mx.sqrt((way ** 2).mean())
            f = lambda h: pupil.said({**pupil.zeros(), name: h * way}, r, ids)[0]
            self.assertAlmostEqual((f(1e-3) - f(-1e-3)) / 2e-3 / float((slope[name] * way).sum()), 1, delta=.02)

    def test_the_engine_does_what_the_pupil_does(self):
        """Made-up numbers, written into a copy of the model file: by fold.py for the last blocks, and into the last norm for the encoder's output."""
        dice, out = np.random.default_rng(0), self.dir / "folded.gguf"
        clips = [(self.clips[i], self.front[i]) for i in range(2)]
        for taught in (3, 0):
            pupil = teach.Pupil(self.m, taught)
            size = .05 if taught else .005
            p = {k: mx.array(dice.normal(size=x.shape).astype("f2") * np.float16(size)).astype(mx.float32) for k, x in pupil.zeros().items()}
            (self.dir / "n").write_bytes(teach.plain(pupil, p))
            if taught:
                fold.fold(FILE, str(out), 1, [str(self.dir / "n")])
            else:
                with self.assertRaises(SystemExit):
                    fold.fold(FILE, str(out), 1, [str(self.dir / "n")])
                teach.fold_output(FILE, out, 1, [self.dir / "n"])
            for (clip, front), (ids, x) in zip(clips, engine(str(out), [c for c, _ in clips], self.dir)):
                enc = pupil(p, self.m.through([front], range(pupil.first))[0])
                print(f"\n  {taught} blocks: apart by {apart(enc, x['enc.final']):.4f}", end="")
                self.assertLess(apart(enc, x["enc.final"]), .1)
                self.assertEqual(self.m.write(enc), ids)


if __name__ == "__main__":
    unittest.main()
