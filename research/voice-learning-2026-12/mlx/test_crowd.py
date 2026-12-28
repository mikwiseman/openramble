"""Which voices are in a clip, by giving every person a tone of their own."""
import random
import unittest
from collections import Counter

import numpy as np

import crowd


def tone(hz, seconds=2):
    return .1 * np.sin(2 * np.pi * hz * np.arange(16000 * seconds) / 16000).astype("f4")


class Clips(unittest.TestCase):
    people = {name: [tone(hz), tone(hz + 5, 3)] for name, hz in (("a", 300), ("b", 500), ("c", 700), ("d", 900))}

    def heard(self, x):
        """{person: loudness}, for everybody who can be heard at all."""
        x = np.abs(np.fft.rfft(x * np.hanning(len(x)))) / len(x)
        hz = np.arange(len(x)) * 8000 / (len(x) - 1)
        loud = {n: x[abs(hz - 2.5 - t).argmin() - 40:abs(hz - 2.5 - t).argmin() + 40].max() for n, t in zip("abcd", (300, 500, 700, 900))}
        return {n: v for n, v in loud.items() if v > 1e-4}

    def test_each_kind_holds_the_voices_it_should(self):
        kinds = Counter()
        for kind, x, known in crowd.clips(self.people, [], 600, random.Random(1)):
            kinds[kind] += 1
            who = self.heard(x)
            owner = None if known is None else max(self.heard(known), key=self.heard(known).get)
            self.assertLess(np.abs(x).max(), 1)
            if kind == "plain":
                self.assertIsNone(known)
                self.assertEqual(len(who), 1)
            elif kind == "owner":
                self.assertEqual(set(who), {owner})
            elif kind == "over":
                self.assertEqual(max(who, key=who.get), owner)
                self.assertIn(len(who), (2, 3))
            else:
                self.assertNotIn(owner, who)
                self.assertIn(len(who), (1, 2))
        whole = sum(kinds.values())
        for kind, share in crowd.SHARES.items():
            self.assertAlmostEqual(kinds[kind] / whole, share / 10, delta=.02)

    def test_the_same_seed_gives_the_same_clips(self):
        one, two, other = ([(k, float(x.sum())) for k, x, _ in crowd.clips(self.people, [tone(2000)], 60, random.Random(s))] for s in (1, 1, 2))
        self.assertEqual(one, two)
        self.assertNotEqual(one, other)

    def test_a_noise_lies_as_far_under_the_voice_as_asked(self):
        x = tone(300)
        self.assertAlmostEqual(crowd.loud(crowd.under(x, tone(2000, 1), 10, random.Random(1))), crowd.loud(x) * 10 ** -.5, places=4)


if __name__ == "__main__":
    unittest.main()
