import math
import unittest
from array import array

import cafe


class Cafe(unittest.TestCase):
    def test_the_noise_lies_so_many_db_under_the_speaker(self):
        x = array("h", (int(3000 * math.sin(i / 5)) for i in range(16000)))
        bed = array("h", (int(9000 * math.sin(i / 3.1)) for i in range(16000)))
        for under in (11, 5):
            y = cafe.mix(x, bed, under)
            noise = array("h", (a - b for a, b in zip(y, x)))
            speaker = cafe.power(x) / (1 + 10 ** -.5)
            self.assertAlmostEqual(10 * math.log10(speaker / cafe.power(noise)), under, delta=.05)

    def test_loud_sound_is_not_cut_off(self):
        loud = array("h", (int(32000 * math.sin(i / 5)) for i in range(16000)))
        y = cafe.mix(loud, loud, 0)
        self.assertLessEqual(max(map(abs, y)), 32000)


if __name__ == "__main__":
    unittest.main()
