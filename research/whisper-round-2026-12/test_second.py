"""Tests for second.py, reckoned by hand: python3 -B -m unittest test_second"""
import contextlib
import hashlib
import io
import json
import shutil
import tempfile
import unittest
from pathlib import Path

import second

TABLE = "The table is booked for seven people at half past eight, under Morgan."  # 13 words
SHOP = "Give me three names for a small shop that repairs bicycles."  # 11 words
MADE = dict(version="0.80.0", commit="c" * 40, build="161")


def fixed_kit(folder):
    """The rule and the list as they are once the rule is fixed."""
    folder.mkdir()
    shutil.copy(second.HERE / "accepted.txt", folder)
    above = b"What counts.\n\n"
    whole = hashlib.sha256(above + (folder / "accepted.txt").read_bytes()).hexdigest()
    last = f"Ramble's version: 0.80.0 . Commit: {'c' * 40} . Date: 4 January 2027 . Sum: {whole} . FIXED\n"
    (folder / "RULE.md").write_bytes(above + last.encode())
    return folder


def small_round(folder):
    """Two people who count and one who doesn't, with five answers of each kind."""
    def take(name, person, kind, room, said, trouble=""):
        return dict(take=name, person=person, kind=kind, room=room, said=said, trouble=trouble)

    def played(*lines):
        return [dict(take=t, status=status, text=text) for t, status, text in lines]

    def reader(row, *texts):
        return [dict(MADE, row=row, take=t, text=x, waited=w) for t, x, w in texts]

    sums = {n: hashlib.sha256((second.HERE / n).read_bytes()).hexdigest()
            for n in ("RULE.md", "accepted.txt")}
    book = {
        "rehearsal": False, "rule": sums["RULE.md"], "accepted": sums["accepted.txt"],
        "people": [dict(person="001", why=""), dict(person="002", why=""),
                   dict(person="003", why="no silent half minute")],
        "takes": [take("t1", "001", "practice", "", "Read aloud."),
                  take("t4", "002", "whisper", "softer", SHOP, "unseen"),
                  take("t3", "001", "silent", "", ""),
                  take("t2", "001", "whisper", "as loud", TABLE),
                  take("t5", "003", "whisper", "as loud", TABLE)]}
    right_table = "The table's booked for 7 people at 8:30, under Morgan."
    files = {
        "wispr-flow": played(("t2", "played", ""), ("t2", "ok", "The stable"),
                             ("t2", "ok", right_table), ("t2", "broken", ""),
                             ("t3", "ok", "Thank you."), ("t4", "ok", "once upon " * 15)),
        "typeless": played(("t2", "ok", right_table), ("", "out", "")),
        "superwhisper": played(("t2", "empty", ""), ("t3", "empty", ""),
                               ("t4", "ok", "Give me 3 names for a shop that repairs bicycles, OK?")),
        "apple-dictation": played(("t2", "ok", TABLE.replace("table", "stable")),
                                  ("t3", "empty", ""), ("t4", "ok", SHOP)),
        "ramble": reader("ramble", ("t2", "", TABLE), ("t3", "", "you"), ("t4", SHOP, ""))
        + reader("ramble-new", ("t2", TABLE, ""), ("t3", "", ""),
                 ("t4", "Give me 3 names for a small store that repairs bicycles", ""))}
    (folder / "answers").mkdir()
    (folder / "takes.json").write_text(json.dumps(book))
    (folder / "accepted-more.txt").write_text(
        "# by the judge\nGive me {three|3} names for a small {shop|store|#1 shop} that repairs bicycles.\n")
    for name, lines in files.items():
        (folder / "answers" / f"{name}.jsonl").write_text("".join(json.dumps(x) + "\n" for x in lines))


class Second(unittest.TestCase):
    def setUp(self):
        place = tempfile.TemporaryDirectory()
        self.addCleanup(place.cleanup)
        self.folder = Path(place.name) / "round"
        self.folder.mkdir()
        self.addCleanup(setattr, second, "HERE", second.HERE)
        second.HERE = fixed_kit(Path(place.name) / "kit")
        small_round(self.folder)

    def run_it(self):
        screen = io.StringIO()
        with contextlib.redirect_stdout(screen):
            second.main(self.folder)
        return screen.getvalue()

    def test_words(self):
        self.assertEqual(second.words_of("е\u0308лка"), ["ёлка"])
        self.assertEqual(second.words_of("E-mail ‘us’: DON’T I‘m heʼs I`d €5, 20% at 7:30_a.m. rock 'n' roll"),
                         "e mail us don't i'm he's i'd € 5 20 % at 7 30 a m rock n roll".split())

    def test_whole_round(self):
        """The last answer counts, "out", practice and who doesn't count are no line, what
        waits isn't written, the later list replaces, nothing written is every word."""
        screen = self.run_it()
        self.assertEqual((self.folder / "second.tsv").read_text().splitlines(), [
            "row\tperson\ttake\troom\ttrouble\twords\tmistakes",
            "apple-dictation\t001\tt2\tas loud\t\t13\t1",
            "apple-dictation\t001\tt3\tsilent\t\t0\t0",
            "apple-dictation\t002\tt4\tsofter\tunseen\t11\t0",
            "ramble\t001\tt2\tas loud\t\t13\t13",
            "ramble\t001\tt3\tsilent\t\t0\t0",
            "ramble\t002\tt4\tsofter\tunseen\t11\t0",
            "ramble-new\t001\tt2\tas loud\t\t13\t0",
            "ramble-new\t001\tt3\tsilent\t\t0\t0",
            "ramble-new\t002\tt4\tsofter\tunseen\t11\t0",
            "superwhisper\t001\tt2\tas loud\t\t13\t13",
            "superwhisper\t001\tt3\tsilent\t\t0\t0",
            "superwhisper\t002\tt4\tsofter\tunseen\t11\t2",  # "small" missing, "OK" added
            "wispr-flow\t001\tt2\tas loud\t\t13\t0",
            "wispr-flow\t001\tt3\tsilent\t\t0\t2",
            "wispr-flow\t002\tt4\tsofter\tunseen\t11\t30"])
        # The story of 30 words is 11 mistakes in the count and 30 beside it.
        count, beside = screen.split("BESIDE IT")
        self.assertIn("(11 of 24)", count)
        # Apple Dictation has 1 mistake, Ramble 13. The other row of Ramble is no rival.
        self.assertIn("makes 0.077 times", count)
        self.assertIn("(30 of 24)", beside)

    def test_best_app_is_chosen_in_each_draw(self):
        """The draws are AA, AB, BB. The best other app has 0, 4 and 0 mistakes, Ramble
        always 2. With one app for all draws the upper end would be 4."""
        wrong = {"ramble": {"A": 1, "B": 1}, "x": {"A": 0, "B": 4}, "y": {"A": 4, "B": 0}}
        self.assertEqual(second.drawn(["A", "B"], wrong), (0, 2))

    def test_a_draw_without_mistakes(self):
        self.assertEqual([second.times(0, [3, 2]), second.times(0, [0, 2]), second.times(2, [5, 4])],
                         [float("inf"), 1, 2])

    def test_a_hundred_are_left_out_at_each_end(self):
        self.assertEqual(second.middle(range(10_000)), (100, 9_899))

    def test_steps(self):
        said = [second.step(16, low)[:6] for low in (3, 2.99, 2, 1.99, 1.01, 1)]
        self.assertEqual(said, ["step 1", "step 2", "step 2", "step 3", "step 3", "step 4"])
        self.assertTrue(second.step(15, 9).startswith("too few people"))

    def test_refusals(self):
        """Each fault is planted alone, and no table of an earlier run stays."""
        ramble, wispr = (self.folder / "answers" / f"{x}.jsonl" for x in ("ramble", "wispr-flow"))
        takes, once = self.folder / "takes.json", ramble.read_text()
        book = json.loads(takes.read_text())
        faults = [
            (ramble, once + once.splitlines()[0] + "\n", "ramble read the take t2 twice"),
            (wispr, wispr.read_text().replace('"t3"', '"t9"'), "wispr-flow has no answer for the take t3"),
            (takes, json.dumps({**book, "rule": "0"}), "RULE.md is not the one"),
            (takes, json.dumps({**book, "accepted": "0"}), "accepted.txt is not the one"),
            (ramble, once.replace("0.80.0", "0.79.1"), "RULE.md names 0.80.0 of c{12}, and ramble.jsonl says 0.79.1 of c{12}"),
            (ramble, once.replace("161", "162", 1), "Ramble was read with more than one build"),
            (wispr, wispr.read_text() + '{"take": "t2", "status": "played", "text": ""}\n' * 11,
             "wispr-flow was played something once more 11 times, and the rule allows 10")]
        for path, fault, sentence in faults:
            good = path.read_text()
            self.run_it()
            path.write_text(fault)
            with self.subTest(sentence), self.assertRaisesRegex(SystemExit, sentence):
                self.run_it()
            self.assertFalse((self.folder / "second.tsv").exists())
            path.write_text(good)

    def test_the_rule_that_was_changed_after_it_was_fixed(self):
        """Also where the round was made with the changed one."""
        for name in ("RULE.md", "accepted.txt"):
            path, takes = second.HERE / name, self.folder / "takes.json"
            good, book = path.read_bytes(), takes.read_text()
            path.write_bytes(b"# at least 7\n" + good)
            key = "rule" if name == "RULE.md" else "accepted"
            takes.write_text(json.dumps({**json.loads(book), key: hashlib.sha256(path.read_bytes()).hexdigest()}))
            with self.subTest(name), self.assertRaisesRegex(SystemExit, "changed after the rule was fixed"):
                self.run_it()
            path.write_bytes(good)
            takes.write_text(book)


if __name__ == "__main__":
    unittest.main()
