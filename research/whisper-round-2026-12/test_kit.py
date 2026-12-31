"""python3 -B -m unittest test_kit   (needs numpy, no app and no real recording)"""
import contextlib
import io
import json
import shutil
import tempfile
import threading
import unittest
import urllib.error
import urllib.request
import wave
from pathlib import Path

import numpy as np

import count
import prepare
import rehearse
import second
import serve
from words import GROUP, mistakes, read_accepted, said, words

KIT = Path(__file__).resolve().parent
LISTED = [said(form) for form in read_accepted(KIT / "accepted.txt").values()]
FIXED = "Ramble's version: 0.80.0 . Date: 4 January 2027. FIXED"
APPS = list(serve.APPS)


class Words(unittest.TestCase):
    def test_what_a_word_is(self):
        self.assertEqual(words("Don’t PRESS e-mail, 7:30 or €240!"), ["don't", "press", "e", "mail", "7", "30", "or", "€", "240"])
        self.assertEqual(mistakes("one two three", "one too three four"), (2, (("two", "too"), ("", "four"))))
        self.assertEqual((mistakes("one two three", "")[0], mistakes("", "hello there")[0]), (3, 2))
        self.assertEqual(mistakes("at {seven thirty|7:30} sharp", "At 7:30 sharp.")[0], 0)
        self.assertEqual(mistakes("at {seven thirty|7:30} sharp", "at 7:13 sharp")[0], 1)
        self.assertEqual(mistakes("it was {240 euros|€240}", "it was $240")[0], 1)

    def test_every_form_of_the_list_is_right_and_another_number_is_not(self):
        forms = read_accepted(KIT / "accepted.txt")
        self.assertEqual(len(forms), 40)
        for form in forms.values():
            for piece in form.split("{")[1:]:
                choices = piece.split("}")[0]
                for other in choices.split("|"):
                    typed = form.replace("{" + choices + "}", other, 1)
                    self.assertEqual(mistakes(form, said(typed))[0], 0, typed)
        table = next(form for form in forms.values() if "Morgan" in form)
        self.assertEqual(mistakes(table, "The table is booked for 8 people at 7:30 under Morgan")[0], 2)


class Kit(unittest.TestCase):
    """A copy of the kit whose rule is fixed, and a shelf as voices.py leaves it."""

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.folder = Path(tmp.name)
        self.addCleanup(setattr, prepare, "HERE", prepare.HERE)
        prepare.HERE = self.folder / "kit"
        prepare.HERE.mkdir()
        shutil.copy(KIT / "accepted.txt", prepare.HERE)
        (prepare.HERE / "RULE.md").write_text(f"What counts.\n\n{FIXED}\n")
        self.version = "0.80.0"
        self.shelf, self.round, self.g = self.folder / "shelf", self.folder / "round", np.random.default_rng(1)

    def arrive(self, number, day=1, change=lambda takes: takes, name="", **about):
        """Somebody's recordings, as voices.py put them."""
        key, n = f"{number:03d}", number % 4
        texts = ["The kettle is on.", "Now I whisper."] + LISTED[10 * n:10 * n + 10] + [""]
        takes = change([rehearse.take_of(self.g, at, "abcd"[n], texts) for at in range(13)])
        when = f"2027-01-{day:02d}T10:00:00Z"
        for kind, body in (("people", {"person": "x", "since": when, "all": [], **about}), ("signed", [{"signed": {"name": name or f"Person {number}"}}])):
            (self.shelf / kind).mkdir(parents=True, exist_ok=True)
            (self.shelf / kind / f"{key}.json").write_text(json.dumps(body))
        home = self.shelf / "recordings" / key
        home.mkdir(parents=True, exist_ok=True)
        for take in takes:
            (home / f"{take['id']}.json").write_text(json.dumps(dict(take, person=key, received=when)))
            (home / f"{take['id']}.wav").write_bytes(rehearse.sound_of(self.g, take))
        return takes

    def prepare(self, **more):
        return prepare.prepare(self.shelf, self.round, **more)

    def fails(self, part, call, *given, **more):
        with self.assertRaises(SystemExit) as stopped:
            call(*given, **more)
        self.assertIn(part, str(stopped.exception))


class Prepare(Kit):
    def test_the_first_microphone_as_loud_as_macos_and_the_room_that_was_measured(self):
        def phone(takes):
            for at, under in ((6, 14.0), (7, 4.0), (9, 5.0), (10, -4.1)):
                takes[at]["noise"]["under"] = under
            takes[8]["trouble"] = "unseen"
            return takes
        takes = self.arrive(1, change=phone)
        self.arrive(2)
        made = self.prepare()
        mine = [take for take in made["takes"] if take["person"] == "001"]
        self.assertEqual([take["kind"] for take in mine], ["practice"] + ["whisper"] * 10 + ["silent"])
        self.assertEqual([take["room"] for take in mine[1:11]], ["quiet"] * 4 + ["outside", "softer", "softer", "softer", "outside", "as loud"])
        self.assertEqual([take["trouble"] for take in mine if take["trouble"]], ["unseen"])
        self.assertEqual(sum(take["kind"] == "practice" for take in made["takes"]), 1)
        self.assertEqual((made["faults"], made["rehearsal"], made["first"]), ([], False, "2027-01-01T10:00:00Z"))
        with wave.open(str(self.round / mine[1]["sound"])) as file:
            self.assertEqual((file.getframerate(), file.getnchannels(), file.getnframes()), (48000, 1, 14400))
            heard = np.frombuffer(file.readframes(14400), "<i2") / 32767
        with wave.open(str(self.shelf / f"recordings/001/{takes[2]['id']}.wav")) as file:
            bytes_ = file.readframes(14400)
        raw = np.array([int.from_bytes(bytes_[at:at + 3], "little", signed=True) for at in range(0, len(bytes_), 9)]) / 2**23
        np.testing.assert_allclose(heard, prepare.raised(raw), atol=2e-5)
        np.testing.assert_allclose(prepare.raised(np.array([0.01, -0.02, 0.04, 1])), [0.28, -0.56, 0.7 + 0.3 * np.tanh(1.4), 1], atol=1e-6)

    def test_who_counts_is_decided_without_hearing_anybody(self):
        for number in range(1, 26):
            self.arrive(number)
        self.arrive(26, change=lambda takes: takes[:-1])
        self.arrive(27, change=lambda takes: [dict(take, channels=1) if take["at"] == 5 else take for take in takes])
        self.arrive(28, name="PERSON 3")
        self.arrive(29, left="2027-01-02T10:00:00Z")
        self.arrive(30, **{"try": True})
        self.arrive(31, name="Somebody else")
        self.arrive(32, day=30)
        self.arrive(34, change=lambda takes: [dict(take, noise=dict(take["noise"], under=15)) if take["at"] > 8 else take for take in takes])
        (self.shelf / "left-out.txt").write_text("004 works on Ramble\n")
        made = self.prepare()
        why = {one["person"]: one["why"] for one in made["people"] if one["why"]}
        self.assertEqual(why, {"004": "works on Ramble", "026": "not complete, 12 of 13 takes", "027": "has a take that isn't from three microphones",
                               "028": "has the name of somebody who is counted already", "029": "took the consent back", "030": "is a try",
                               "032": "came more than 28 days after the first file", "034": "only 3 sentences beside the two voices as loud as they should be"})
        self.arrive(33)
        shutil.rmtree(self.round)
        self.assertEqual([one["person"] for one in self.prepare()["people"] if one["why"] == "came after the first 25"], ["033"])
        # Nobody hears the same ten sentences twice in a row.
        sets = {one["person"]: one["set"] for one in made["people"]}
        row = list(dict.fromkeys(take["person"] for take in made["takes"]))
        self.assertTrue(all(sets[one] != sets[two] for one, two in zip(row[:20], row[1:])))

    def test_the_rule_has_to_be_fixed_and_a_rehearsal_is_none(self):
        self.arrive(1)
        self.arrive(2, **{"try": True})
        made = self.prepare(rehearsal=True)
        self.assertEqual({one["person"]: one["why"] for one in made["people"]}, {"001": "is no try", "002": ""})
        self.assertIn("never to be counted", prepare.tell(made))
        shutil.copy(KIT / "RULE.md", prepare.HERE)
        if "Not fixed yet" in (KIT / "RULE.md").read_text():
            self.fails("RULE.md isn't fixed yet", prepare.prepare, self.shelf, self.folder / "other")


class Count(Kit):
    def read(self, made, texts=lambda row, take: take["said"], rows=(*APPS, "ramble", "ramble-new")):
        """Every row reads every take. `texts` says what it writes."""
        (self.round / "answers").mkdir(exist_ok=True)
        for row in rows:
            with open(self.round / "answers" / f"{'ramble' if row.startswith('ramble') else row}.jsonl", "a") as out:
                for take in made["takes"]:
                    if take["kind"] != "practice":
                        text = texts(row, take)
                        line = {"person": take["person"], "take": take["take"], "row": row, "text": text, "waited": "", "version": self.version} if row.startswith("ramble") else \
                            {"app": row, "version": "1", "setup": "as installed", "take": take["take"], "text": text, "status": "ok" if text else "empty", "why": "", "late": False, "heard_db": 0.1}
                        out.write(json.dumps(line) + "\n")

    def judged(self, more=""):
        (self.round / "accepted-more.txt").write_text(more)

    def test_a_whole_round_by_hand(self):
        for number in range(1, 17):
            self.arrive(number, change=lambda takes: [dict(take, trouble="voice") if take["at"] == 7 else take for take in takes])
        made = self.prepare()

        def texts(row, take):
            if take["kind"] == "silent":
                return "two words" if row == "typeless" else ""
            first = {"ramble": 1, "ramble-new": 2, "wispr-flow": 4, "typeless": 5}.get(row, 6)
            wrong = first if take["at"] in (6, 7, 9) else 0
            if row == "typeless" and wrong:
                return "a whole story " * 100
            return " ".join(["zz"] * wrong + take["said"].split()[wrong:])
        self.read(made, texts)
        self.judged()
        text = count.count_once(self.round)
        spoken = sum(len(words(take["said"])) for take in made["takes"] if take["at"] >= 6 and take["kind"] == "whisper")
        self.assertIn(f"THIS DECIDES: 96 sentences of 16 people, {spoken} words", text)
        self.assertRegex(text, rf"\n  Ramble  +{4800 / spoken:.1f} wrong of 100")
        self.assertIn("The best other app is Wispr Flow. Beside Ramble it has 4.00 times as many (4.00 to 4.00).", text)
        self.assertIn("STEP 1: “Whispering beside people who talk: at most a third of the mistakes of the best other dictation app we tried.”", text)
        # A story of 300 words has missed the sentence, not more.
        missed = sum(len(words(take["said"])) for take in made["takes"] if take["at"] in (6, 7, 9))
        self.assertRegex(text, rf"\n  Typeless  +{100 * missed / spoken:.1f} wrong of 100")
        self.assertIn("With every added word counted: 4.00 times", text)
        self.assertIn("With Ramble 16 people had fewer mistakes than with Wispr Flow, 0 as many, 0 more.", text)
        self.assertIn("nothing taught and no camera: 2.00 times", text)
        self.assertIn("Without the 16 sentences that the recorder found wrong: 4.00 times", text)
        self.assertRegex(text, r"Typeless +32 words, in 16 of them")
        rows = (self.round / "counts.tsv").read_text().splitlines()
        self.assertEqual((len(rows), rows[0]), (1 + 6 * 16 * 11, "row\tperson\ttake\troom\ttrouble\twords\tmistakes"))
        # The same again is the same, and anything else is refused.
        self.assertEqual(count.count_once(self.round), text)
        self.read(made, lambda row, take: "", rows=["typeless"])
        self.fails("counted already", count.count_once, self.round)

    def test_both_programs_count_the_same(self):
        """On the real sentences with everything that an app can do to them."""
        self.addCleanup(setattr, second, "HERE", second.HERE)
        second.HERE = prepare.HERE
        for number in range(1, 17):
            self.arrive(number, change=lambda takes: takes[:-1] if number == 3 else takes)
        made, forms = self.prepare(), {tuple(words(said(form))): form for form in read_accepted(KIT / "accepted.txt").values()}
        pick = lambda many: many[self.g.integers(len(many))]

        def texts(row, take):
            right = GROUP.sub(lambda group: pick(group[1].split("|")), forms.get(tuple(words(take["said"])), "")).split()
            lost = [word for word in right if self.g.random() > 0.1]
            return " ".join(pick([right, right, lost, lost[::-1], [*lost, "e-mail", "’tis", "7:30"], ["..."], [], ["story"] * 90]))
        self.read(made, texts)
        lines = [json.loads(line) for line in (self.round / "answers/typeless.jsonl").read_text().splitlines()]
        with open(self.round / "answers/typeless.jsonl", "a") as out:   # some come once more, and the last one counts
            for line in lines[:9]:
                out.writelines(json.dumps(dict(line, status=status, text=text)) + "\n" for status, text in (("played", ""), ("ok", "Tell me"), ("broken", "no")))
        with open(self.round / "answers/superwhisper.jsonl", "w") as out:
            out.write(json.dumps({"status": "out", "why": "no contract", "take": ""}) + "\n")
        self.judged("Which of these {ideas|I does} would you drop first, and why.\n")
        count.count_once(self.round)
        with contextlib.redirect_stdout(io.StringIO()):
            second.main(self.round)
        first, other = ((self.round / name).read_text() for name in ("counts.tsv", "second.tsv"))
        self.assertEqual(first, other)
        self.assertEqual(len(first.splitlines()), 1 + 5 * 15 * 11)

    def test_nothing_is_opened_too_early_or_after_a_change(self):
        for number in (1, 2):
            self.arrive(number)
        made = self.prepare()
        self.read(made, rows=APPS[:3])
        with open(self.round / "answers/apple-dictation.jsonl", "w") as out:   # it only ever broke
            out.writelines(json.dumps({"status": "broken", "take": take["take"], "text": "half", "heard_db": 0, "version": "1", "setup": ""}) + "\n" for take in made["takes"])
        for opens in (count.count_once, count.differences):
            self.fails("NOTHING IS OPENED YET:\nApple Dictation: 22 takes not heard yet\nRamble: 22 takes not read yet", opens, self.round)
        with open(self.round / "answers/apple-dictation.jsonl", "w") as out:
            out.write(json.dumps({"status": "out", "why": "storing can't be switched off", "take": ""}) + "\n")
        self.read(made, lambda row, take: take["said"].replace("already", "yet").replace("I am", "Im"), rows=("ramble", "ramble-new"))
        self.fails("First the judge", count.count_once, self.round)
        lines = (self.round / "answers/ramble.jsonl").read_text()
        (self.round / "answers/ramble.jsonl").write_text(lines.replace("0.80.0", "0.81.0"))
        self.fails("RULE.md names Ramble 0.80.0, and it was read with 0.81.0", count.count_once, self.round)
        (self.round / "answers/ramble.jsonl").write_text(lines)
        blind = count.differences(self.round)
        self.assertIn("[i'm > im]", blind)
        self.assertFalse([name for name in (*count.NAMES, *count.NAMES.values()) if name.lower() in blind.lower()])
        # The judge may add, and take nothing away.
        sentence = next(form for form in read_accepted(KIT / "accepted.txt").values() if "proud" in form)
        self.judged(sentence.replace("{I am|I'm}", "{I am|Im}"))
        self.fails("may only add", count.count_once, self.round)
        self.judged(sentence.replace("proud", "prouder"))
        self.fails("a sentence that nobody read", count.count_once, self.round)
        self.judged(sentence.replace("{I am|I'm}", "{I am|I'm|Im}"))
        text = count.count_once(self.round)
        self.assertIn("2 people: a direction and no sentence", text)
        self.assertIn("Apple Dictation was left out: storing can't be switched off. It heard nothing.", text)
        self.assertNotIn("“", text)
        (prepare.HERE / "RULE.md").write_text("Something else.\n" + FIXED)
        self.fails("RULE.md was changed", count.count_once, self.round)

    def test_somebody_takes_the_consent_back_before_the_count(self):
        for number in (1, 2):
            self.arrive(number)
        made = self.prepare()
        self.read(made)
        with contextlib.redirect_stdout(io.StringIO()):
            prepare.forget("001", self.round)
        self.assertFalse(list(self.round.glob("sounds/001*")))
        self.assertTrue(all('"001"' not in path.read_text() for path in self.round.glob("answers/*.jsonl")))
        self.judged()
        self.assertIn("Person 001 isn't counted: took the consent back.", count.count_once(self.round))

    def test_the_steps_and_the_best_other_app_in_every_draw(self):
        self.assertEqual([count.step(low) for low in (3, 2.99, 2, 1.99, 1.01, 1, 0.5)], [1, 2, 2, 3, 3, 4, 4])
        ours, one = np.full(20, 5.0), np.tile([10.0, 30.0], 10)
        fixed, both = count.proof(ours, one[None]), count.proof(ours, np.array([one, one[::-1]]))
        self.assertEqual((fixed[0], both[0]), (4, 4))
        self.assertLess(both[2], fixed[2])           # whichever is better in a draw is the one to beat
        self.assertLessEqual(both[2], 4)
        many = np.random.default_rng(2).normal(20, 5, 400)
        apart = 2.326 * many.std() / 20 / 5
        np.testing.assert_allclose(count.proof(np.full(400, 5.0), many[None]), [many.mean() / 5, many.mean() / 5 - apart, many.mean() / 5 + apart], atol=0.006)
        self.assertEqual(count.proof(np.zeros(20), one[None])[1], np.inf)
        self.assertEqual(count.proof(np.zeros(20), np.zeros((1, 20)))[1], 1)


class Serve(Kit):
    def test_every_play_is_written_down_and_no_other_site_is_answered(self):
        self.arrive(1)
        made = self.prepare()
        web = serve.server(self.round, 0)
        threading.Thread(target=web.serve_forever, daemon=True).start()
        self.addCleanup(web.server_close)
        self.addCleanup(web.shutdown)
        home = f"http://127.0.0.1:{web.server_address[1]}/"

        def ask(path, row=None, **heads):
            body = None if row is None else json.dumps({"app": "typeless", "version": "1", "setup": "s", "take": take, "text": "", "why": "", "late": False, "heard_db": None, **row}).encode()
            try:
                with urllib.request.urlopen(urllib.request.Request(home + path, body, heads)) as reply:
                    return reply.read()
            except urllib.error.HTTPError as error:
                error.close()
                return error.code
        about = json.loads(ask("round"))
        self.assertEqual((len(about["takes"]), [one["app"] for one in about["apps"]]), (12, APPS))
        self.assertNotIn(b"said", ask("round"))
        practice, take = made["takes"][0]["take"], made["takes"][1]["take"]
        for status in ("played", "broken", "played", "played", "ok"):   # the window was closed after the second time
            self.assertEqual(ask("answer", {"status": status}), b"{}")
        mine = next(one for one in json.loads(ask("round"))["apps"] if one["app"] == "typeless")
        self.assertEqual((mine["again"], mine["heard"], mine["version"]), (2, [take], "1"))
        self.assertEqual([ask("answer", row) for row in ({"status": "out"}, {"status": "ok", "take": practice}, {"status": "ok", "app": "x"})], [400] * 3)
        self.assertEqual((ask("round", Origin="https://example.com"), ask("takes.json"), ask("../kit/RULE.md")), (403, 404, 404))
        self.assertTrue(ask(made["takes"][1]["sound"]).startswith(b"RIFF"))
        # An app that is left out hears nothing afterwards.
        self.assertEqual(ask("answer", {"app": "wispr-flow", "status": "out", "take": "", "why": "it stores"}), b"{}")
        self.assertEqual(ask("answer", {"app": "wispr-flow", "status": "played"}), 400)


if __name__ == "__main__":
    unittest.main()
