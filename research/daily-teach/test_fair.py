import json
import tempfile
import unittest
from pathlib import Path

import fair


def differ(**texts):
    return [{n: " ".join(ws) for n, ws in p.items()} for _, _, p in fair.places({n: t.split() for n, t in texts.items()})]


class Fair(unittest.TestCase):
    def test_no_place_where_all_ways_say_the_same(self):
        self.assertEqual(differ(alone="Well, um, I set it up. Ёлка", lessons="well I set it up елка", helper="Well I set it up, uh, елка"), [])
        self.assertEqual(differ(alone="we can not go", lessons="we cannot go"), [])

    def test_every_way_tells_its_words_for_the_same_place(self):
        self.assertEqual(differ(alone="the cat sat on a mat", lessons="the bat sat on a mat", helper="the cat sat on a mat", both="the hat sat on a mat"),
                         [dict(alone="cat", lessons="bat", helper="cat", both="hat")])

    def test_places_of_two_ways_that_stand_close_are_one(self):
        self.assertEqual(differ(alone="a b c d e f g h", lessons="a x c d e f g h", helper="a b c y e f g h"), [dict(alone="b c d", lessons="x c d", helper="b c y")])
        self.assertEqual(differ(alone="a b c d e f g h", lessons="a x c d e f g h", helper="a b c d e y g h"),
                         [dict(alone="b", lessons="x", helper="b"), dict(alone="f", lessons="f", helper="y")])

    def test_words_that_only_one_way_has(self):
        self.assertEqual(differ(alone="I like", lessons="I like it", helper="I like"), [dict(alone="", lessons="it", helper="")])
        self.assertEqual(differ(alone="", lessons="hello there", helper=""), [dict(alone="", lessons="hello there", helper="")])
        self.assertEqual(differ(alone="I like it", lessons="like it", helper="so I like it"), [dict(alone="I", lessons="", helper="so I")])
        self.assertEqual(differ(alone="one two three", lessons="one two three", helper="one really two three", both="one two three"),
                         [dict(alone="", lessons="", helper="really", both="")])

    def test_the_page_never_shows_marks_capitals_or_dots_over_e(self):
        self.assertEqual(fair.tell(["Ещё,", "—", "ДВА!", "rock'n'roll", "5%", "$20."]), "еще два rock'n'roll 5% $20")

    def test_the_draw_is_even_between_languages_and_takes_two_of_a_dictation(self):
        lesson, helper = dict(alone=["a"], lessons=["b"], helper=["a"], both=["b"]), dict(alone=["a"], lessons=["a"], helper=["b"], both=["b"])
        sides = {n: "ru" if n % 2 else "en" for n in range(100)} | {1000 + n: "ru" for n in range(50)}
        found = [(n // 3, lesson, n) for n in range(300)]
        drawn = fair.draw(found + [(1000 + n, helper, n) for n in range(50)], sides)
        by = [("helper" if f[1] is helper else sides[f[0]]) for f in drawn]
        self.assertEqual([by.count(x) for x in ("ru", "en", "helper")], [14, 14, 12])
        self.assertLessEqual(max(sum(f[0] == n for f in drawn) for n in range(100)), 2)
        self.assertEqual(len(fair.draw(found + [(1000, helper, 0)], sides)), 40)
        self.assertEqual(len(fair.draw(found[:6], sides)), 4)

    def test_what_parts_two_texts(self):
        self.assertEqual(fair.kind("", "I", "I", "think so"), "twice")
        self.assertEqual(fair.kind("I think", "I think I think", "", "so"), "twice")
        self.assertEqual(fair.kind("", "really", "I", "think so"), "fewer")
        self.assertEqual(fair.kind("really", "", "I", "think so"), "more")
        self.assertEqual(fair.kind("cat", "bat", "a", "sat"), "other")

    def test_the_count(self):
        with tempfile.TemporaryDirectory() as d:
            two = lambda a, b: {"side": "ru", "texts": [{"ways": a, "text": "x"}, {"ways": b, "text": "y"}]}
            data = [two(["alone", "helper"], ["lessons", "both"]), two(["lessons", "both"], ["alone", "helper"]), two(["alone", "lessons"], ["helper", "both"]),
                    two(["alone"], ["lessons", "helper", "both"]), two(["alone"], ["lessons", "helper", "both"])]
            Path(d, "places.json").write_text(json.dumps({"places": data}))
            Path(d, "answers.json").write_text(json.dumps({"0": 1, "1": 1, "2": 1, "3": "none"}))
            n = fair.count(d)
            self.assertEqual((n["right"], n["heard"], n["none"], n["left"]), (dict(alone=1, lessons=1, helper=2, both=2), 4, 1, 1))
            self.assertEqual(n["pairs"]["all"]["lessons against alone"], dict(better=1, worse=1, neither=1, chance=1))
            self.assertEqual(n["pairs"]["all"]["both against helper"], dict(better=1, worse=1, neither=0, chance=1))
            self.assertEqual(n["pairs"]["ru"]["helper against alone"], dict(better=1, worse=0, neither=1, chance=1))

    def test_times_come_from_nearly_the_same_words(self):
        self.assertEqual(fair.along(["Hi,", "you", "there", "now"], [("hi", .1), ("there", .5), ("now", .9)]), [.1, .1, .5, .9])
        self.assertEqual(fair.along(["so", "hi"], [("hi", .1)]), [0, .1])

    def test_four_texts_from_two_runs(self):
        with tempfile.TemporaryDirectory() as d:
            d = Path(d)
            (d / "clips.tsv").write_text("00000.wav\tk\tnew\n00001.wav\tk\tnew\n")
            (d / "a.tsv").write_text("/x/00000.wav\tone\tONE\t1\t\n/x/00001.wav\t\t\t0\tempty\n")
            (d / "b.tsv").write_text("00000.wav\ttwo\tTWO\t1\t\n00001.wav\tthree\tthree\t0\t\n")
            fair.read(d, d / "a.tsv", d / "b.tsv")
            self.assertEqual(json.loads((d / "read.json").read_text())["both"], {"00000.wav": "TWO", "00001.wav": "three"})
            (d / "b.tsv").write_text("00000.wav\ttwo\tTWO\t1\t\n")
            self.assertRaises(SystemExit, fair.read, d, d / "a.tsv", d / "b.tsv")


if __name__ == "__main__":
    unittest.main()
