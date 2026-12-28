import json
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

import blind


def said(text, begin=0.0):
    return [(w, begin + i / 2) for i, w in enumerate(text.split())]


class Blind(unittest.TestCase):
    def differ(self, a, b):
        a, b = said(a), said(b)
        return [(" ".join(w for w, _ in a[i:j]), " ".join(w for w, _ in b[k:m])) for i, j, k, m in blind.places(a, b)]

    def test_marks_capitals_um_and_parted_words_are_no_difference(self):
        self.assertEqual(self.differ("Well, um, I set it up. Ёлка", "well I set it up, uh, елка"), [])
        self.assertEqual(self.differ("we can not go", "we cannot go"), [])

    def test_words_that_differ_are_one_place_when_they_stand_close(self):
        self.assertEqual(self.differ("the cat sat on a mat today", "the bat sat on the mat today"), [("cat sat on a", "bat sat on the")])
        self.assertEqual(self.differ("one cat two three four five six dog", "one bat two three four five six fog"), [("cat", "bat"), ("dog", "fog")])

    def test_a_word_that_only_one_has(self):
        self.assertEqual(self.differ("I really like it", "I like it"), [("really", "")])
        self.assertEqual(self.differ("I like", "I like it"), [("", "it")])
        self.assertEqual(self.differ("", "hello there"), [("", "hello there")])

    def test_words_and_times_of_a_line_of_the_engine(self):
        v = ["<|en|>", "▁he", "llo", ",", "▁you"]
        self.assertEqual(blind.spoken("a.wav\tHello, you\t0@0 1@80 2@160 3@240 4@400 \t1 1 1 1 1 ", v), [("hello,", .08), ("you", .4)])
        self.assertEqual(blind.spoken("a.wav\t\t\t", v), [])

    def test_two_of_a_dictation_and_twenty_in_all_in_the_order_of_time(self):
        a, b = said("x1 a b c x2 d e f x3"), said("y1 a b c y2 d e f y3")
        got = blind.choose([(n, f"{n}.wav", a, b) for n in range(15)])
        self.assertEqual([g[0] for g in got], [n for n in range(10) for _ in "ab"])
        self.assertEqual(got[1][2:4], (("x1 a b c", "x2", "d e f x3"), ("y1 a b c", "y2", "d e f y3")))
        self.assertEqual(got[0][4:], (0, 2.5))
        self.assertEqual(got[1][4:], (0, None))

    def test_the_count_knows_which_text_stood_first(self):
        with tempfile.TemporaryDirectory() as d:
            places = [{"first": f} for f in ("other", "standard", "other", "standard", "other")]
            Path(d, "places.json").write_text(json.dumps({"places": places}))
            Path(d, "answers.json").write_text(json.dumps({"0": "first", "1": "second", "2": "second", "3": "same"}))
            self.assertEqual(blind.count(d), {"standard": 1, "other": 2, "same": 1, "left": 1, "chance": 1})

    def test_the_page_opens_from_a_folder_with_only_its_two_files(self):
        with tempfile.TemporaryDirectory() as d:
            for name in ("blind.py", "blind.html"):
                shutil.copy(Path(blind.__file__).parent / name, d)
            r = subprocess.run([sys.executable, "-B", str(Path(d, "blind.py"))], capture_output=True, text=True, cwd="/")
            self.assertIn("blind.py open", r.stderr)


if __name__ == "__main__":
    unittest.main()
