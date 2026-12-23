"""The scoring with a pretend engine: which candidate passes, what stops one, and that a person's own takes are read once."""
import contextlib
import hashlib
import io
import json
import os
import struct
import tempfile
import unittest
import unittest.mock
import wave
from pathlib import Path

import check
import rules
import teach
import test_fold

SECRET = "zanzibar"
# It writes the "plain" text of a clip for the untouched model file and the "new" one for any other; a sound's first sample is its number.
ENGINE = '''#!/usr/bin/python3
import json, os, struct, sys, wave
t = json.load(open(os.environ["TEXTS"])); same = open(sys.argv[2], "rb").read() == open(os.environ["PLAIN"], "rb").read()
open(os.environ["TEXTS"] + ".asked", "a").write(open(sys.argv[3]).read())
print("something else")
for x in open(sys.argv[3]).read().splitlines():
    p = x.split("\\t")[0]; n = str(struct.unpack("h", wave.open(p).readframes(1))[0]); print(os.path.basename(p), t[n]["plain" if same else "new"], "1@2", sep="\\t")
'''


class Check(unittest.TestCase):
    def setUp(self):
        t = tempfile.TemporaryDirectory()
        self.addCleanup(t.cleanup)
        self.d = Path(t.name)
        old = teach.HOME, dict(os.environ)
        self.addCleanup(lambda: (setattr(teach, "HOME", old[0]), os.environ.clear(), os.environ.update(old[1])))
        teach.HOME = self.d / "home"
        test_fold.model(self.d / "m")
        (self.d / "engine").write_text(ENGINE)
        (self.d / "engine").chmod(0o755)
        (self.d / "engine.commit").write_text("abc123\n")
        self.texts, self.n = {}, 0
        os.environ.update(TEXTS=str(self.d / "texts"), PLAIN=str(self.d / "m"))
        sets = {"known": [self.clip("mozilla", lang, i) for lang in ("en", "ru") for i in range(12)], "cafe": [self.clip("cafe", lang, i) for lang in ("en", "ru") for i in range(12)],
                **{f"lock-{n}": [dict(r, id=n + r["id"]) for r in (self.clip(g, ("en", "ru")[i % 2], i, owner="o") for g in ("strangers", "cafe") for i in range(12))] for n in ("large", "fresh")}}
        self.sets = sets
        for n, rs in sets.items():
            self.write(f"sets/{n}/clips.jsonl", rs)
        self.write("sets/known/training.jsonl", [{"id": r["id"], "text": r["text"]} for r in sets["known"]])
        takes, judged = {}, {"en": {}, "ru": {}}
        for i in range(24):
            lang, at = ("en", "ru")[i % 2], rules.TEST_FROM + 5000 * i
            r = self.clip("own", lang, i, wrong=2)
            takes[f"T{i}"] = {"from": "folder", "file": "", "date": at, "seconds": 3, "person": "P1", "verdict": "solo", "list": "test", "side": lang}
            (teach.HOME / "sound").mkdir(exist_ok=True)
            Path(r["path"]).rename(teach.HOME / "sound" / f"T{i}.wav")
            judged[lang][f"T{i}"] = r["text"]
        teach.save("state.json", {"takes": takes})
        teach.save("judged/en.json", {"name": "judge E", "texts": judged["en"]})
        teach.save("judged/en-2.json", {"name": "judge F", "texts": dict(list(judged["en"].items())[:3])})
        teach.save("judged/ru.json", {"name": "teacher R", "texts": {}})
        teach.save("judged/ru-2.json", {"name": "judge R", "texts": judged["ru"]})
        teach.save("people.json", [{"code": "P1", "name": "Owner", "owner": True, "own_yes": "2026-12-22"}])
        teach.save("config.json", {"history": str(self.d), "folder": str(self.d), "old_lists": str(self.d), "models": str(self.d / "Models"),
                                   "check": {"first": ["/usr/bin/nice"], "engine": str(self.d / "engine"), "model": str(self.d / "m"), "lock": str(self.d / "m")}})
        teach.save("candidates/A/candidate.json", {"person": "P1", "teachers": ["somebody/Teacher-R", "teacher E"]})
        count = 2 * test_fold.D * test_fold.BLOCKS
        for i in (1, 2, 3):
            (teach.HOME / f"candidates/A/s{i}.f16").write_bytes(struct.pack(f"<{count}e", *[.01 * i] * count))
        self.write("candidates/A/known.jsonl", [{"id": r["id"], "text": r["text"]} for r in sets["known"]])

    def clip(self, group, lang, i, owner=None, wrong=0):
        self.n += 1
        p = teach.HOME / "wav" / f"{self.n}.wav"
        p.parent.mkdir(parents=True, exist_ok=True)
        with wave.open(str(p), "w") as w:
            w.setparams((1, 2, 16000, 0, "NONE", ""))
            w.writeframes(struct.pack("h", self.n) * 48000)
        word = {"en": "word", "ru": "слово"}[lang]
        text = " ".join(f"{word}{j}" for j in range(19)) + f" {chr(97 + i) * 3}" + (f" {SECRET}" if lang == "en" else "") if group != "strangers" else ""
        self.texts[self.n] = {"plain": text.replace(f"{word}1 ", "x ").replace(f"{word}2 ", "y ") if wrong else text, "new": text}
        return {"id": f"{group}{lang}{i}", "path": str(p), "lang": lang, "text": text, "who": f"{lang}{i // 2}", "group": group, "seconds": 3, **({"owner": owner} if owner else {})}

    def write(self, name, rs):
        teach.save(name, "".join(json.dumps(r) + "\n" for r in rs))

    def said(self, pick, change):
        """The candidate writes something else for the clips of one group."""
        for r in (r for rs in self.sets.values() for r in rs if pick(r)):
            t = self.texts[int(Path(r["path"]).stem)]
            t["new"] = change(t["new"])

    def check(self, strength="1", *more):
        (self.d / "texts").write_text(json.dumps(self.texts))
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            code = check.main("A", strength, *more)
        self.assertNotIn(SECRET, out.getvalue())
        self.assertEqual(list((teach.HOME / "tmp-check").iterdir()), [])
        return code, out.getvalue()

    def verdict(self):
        return teach.load("candidates/A/verdict.json", {})

    def touched(self):
        return (teach.HOME / "own-scored.jsonl").exists()

    def test_a_good_candidate_passes_and_is_read_once(self):
        code, out = self.check()
        self.assertEqual((code, out.count("PASS"), out.count("FAIL")), (0, 18, 0), out)
        self.assertIn("100.0% fewer wrong words", out)
        self.assertIn("judges judge E and judge R", out)
        self.assertIn("(24 takes, 24 sittings", out)
        self.assertIn("by judge F: 100.0% [100.0, 100.0] (3 takes)", out)
        self.assertEqual(out.splitlines()[-1], "Good enough, read as far as the person's own takes")
        self.assertEqual(self.verdict(), {"strength": 1.0, "failed": [], "lock off only": [], "read": "the person's own takes", "engine": "abc123",
                                          "model": hashlib.sha256((self.d / "m").read_bytes()).hexdigest(), "done": True})
        book = check.rows(teach.HOME / "own-scored.jsonl")
        self.assertEqual([(r["takes"], r["strength"]) for r in book], [(24, 1.0)])
        with self.assertRaisesRegex(teach.machine.Stop, "allowed once"):
            self.check()
        with self.assertRaisesRegex(teach.machine.Stop, "allowed once"):      # nor at another strength
            self.check("0.5")

    def test_texts_of_apples_recognizer_judge_nothing(self):
        teach.save("judged/en.json", {**teach.load("judged/en.json", {}), "name": "Apple"})
        code, out = self.check()
        self.assertIn("judges judge F and judge R", out)
        self.assertNotIn("Apple", out)

    def test_a_list_without_own_takes_reads_nothing_and_costs_no_reading(self):
        state = teach.load("state.json", {})
        teach.save("state.json", {**state, "takes": {}})
        with self.assertRaisesRegex(teach.machine.Stop, "nothing was read"):
            self.check()
        self.assertFalse(self.touched())
        teach.save("state.json", state)
        code = check.digest(*(teach.HOME / "candidates/A" / f"{s}.f16" for s in check.THREE))
        teach.save("own-scored.jsonl", json.dumps({"candidate": code, "takes": 0}) + "\n")      # what an older check wrote down
        self.assertEqual(self.check()[0], 0)
        with self.assertRaisesRegex(teach.machine.Stop, "allowed once"):
            self.check()

    def test_the_first_half_chooses_and_the_second_has_the_last_word(self):
        asked = lambda: (self.d / "texts.asked").read_text().count("\n")
        code, out = self.check("0.5", "--choose")
        self.assertEqual((code, out.count("PASS"), self.touched(), self.verdict()["done"]), (0, 8, False, False), out)
        self.assertIn("at strength 1", out)
        first, last = ([r for r in self.sets["cafe"] if check.half(r) == n] for n in (0, 1))
        known, large, fresh, before = *(len(self.sets[n]) for n in ("known", "lock-large", "lock-fresh")), asked()
        # 5.1 on everything but the last set, then the average at 0.5 and at 1, and the three
        self.assertEqual(before, known + len(self.sets["cafe"]) + large + len(first) + large + 5 * known)
        code, out = self.check("0.5", "--public")
        self.assertEqual((code, out.count("PASS"), self.touched(), self.verdict()["done"]), (0, 14, False, True), out)
        self.assertEqual(asked() - before, len(last) + 2 * fresh, "new are the other half and the last set, there also for 5.1")

    def test_people_of_their_own_have_the_last_word_with_the_lock_on(self):
        self.said(lambda r: r["id"].startswith("freshcafe"), lambda t: "")
        code, out = self.check("1", "--choose")
        self.assertEqual((code, self.verdict()["lock off only"]), (0, []), out)
        code, out = self.check("1", "--public")
        self.assertEqual((code, self.verdict()["lock off only"]), (0, ["cafe with Voice Lock", "owner heard with Voice Lock"]), out)
        self.assertIn("FAIL owner heard with Voice Lock: 12 of these 12 clips are left empty though the owner speaks, 0 with 5.1", out)

    def test_an_owner_the_lock_silences_is_seen_before_the_last_word(self):
        self.said(lambda r: r["id"] == "largecafeen0", lambda t: "")
        self.assertIn("FAIL owner heard with Voice Lock: 1 of these 12", self.check("1", "--choose")[1])
        self.assertIn("owner heard with Voice Lock", self.verdict()["lock off only"])

    def test_a_sentence_is_on_one_side_only(self):
        self.assertEqual(check.half({"id": "a", "text": "x y"}), check.half({"id": "b", "text": "x y"}))
        self.assertEqual({check.half(r) for r in self.sets["cafe"]}, {0, 1})

    def test_one_failed_public_rule_leaves_the_own_takes_alone(self):
        every = lambda group, last=False: lambda r: r["group"] == group and check.half(r) == last
        three = lambda t: t.replace("3 ", "three ")
        cases = {"cafe": (every("cafe"), three), "public speech": (lambda r: r["group"] == "mozilla", three), "no runaway": (lambda r: r["id"] == "mozillaen0", lambda t: "so " * 12 + t),
                 "cafe, on the second half": (every("cafe", True), three)}
        clean = json.loads(json.dumps(self.texts))
        for name, (pick, change) in cases.items():
            self.texts = {int(i): dict(t) for i, t in clean.items()}
            self.said(pick, change)
            for f in (teach.HOME / "candidates/A").glob("read-*/*"):
                f.unlink()
            code, out = self.check()
            self.assertEqual(code, 1)
            self.assertIn(f"FAIL {name.split(',')[0]}:", out)
            self.assertEqual("last word" in out, "second" in name)
            self.assertEqual(self.verdict()["done"], "second" in name, "the last word is final, nothing may be chosen there")
            self.assertFalse(self.touched())

    def test_good_with_the_lock_off_only(self):
        self.said(lambda r: r["group"] == "strangers", lambda t: "I am not the owner")
        code, out = self.check("1", "--public")
        self.assertEqual(code, 0)
        self.assertIn("FAIL strangers with Voice Lock:", out)
        self.assertEqual(out.splitlines()[-1], "Good enough with Voice Lock off, read as far as the half with the last word: strangers with Voice Lock")
        self.assertEqual((self.verdict()["lock off only"], self.verdict()["failed"]), (["strangers with Voice Lock"], []))

    def test_what_counts_as_a_runaway(self):
        w = lambda n: " ".join(f"w{i}" for i in range(n))
        self.assertTrue(check.runs_away(w(40), w(5), w(13)))
        self.assertTrue(check.runs_away("so " * 25, w(10), w(13)))
        self.assertFalse(check.runs_away(w(30), w(10), w(12)))              # one clip heard a little too much
        self.assertFalse(check.runs_away("no no no no " + w(40), w(43), w(44)))     # said four times
        self.assertFalse(check.runs_away(w(18), "", w(18)))                 # 5.1 wrote nothing at all

    def test_new_numbers_or_new_clips_are_read_anew(self):
        self.said(lambda r: r["group"] == "cafe", lambda t: t.replace("3 ", "three "))         # not good enough: read as far as the first half
        first_half = lambda: sum(check.half(r) == 0 for r in check.rows(teach.HOME / "sets/cafe/clips.jsonl")) + len(self.sets["lock-large"]) + len(self.sets["known"])
        read = lambda: (self.d / "texts.asked").read_text().count("\n")
        self.check()
        first = read()
        self.check()
        self.assertEqual(read(), first, "nothing changed, nothing is read again")
        (teach.HOME / "candidates/A/s2.f16").write_bytes((teach.HOME / "candidates/A/s1.f16").read_bytes())
        self.check()
        self.assertEqual(read() - first, first_half(), "the candidate, not 5.1")
        self.write("sets/cafe/clips.jsonl", self.sets["cafe"][1:])
        first = read()
        self.check()
        self.assertEqual(read() - first, len(self.sets["cafe"]) - 1 + sum(check.half(r) == 0 for r in self.sets["cafe"][1:]))

    def test_without_the_trainings_own_texts_it_does_not_pass(self):
        (teach.HOME / "candidates/A/known.jsonl").unlink()
        code, out = self.check()
        self.assertIn("FAIL the engine writes what the training wrote", out)

    def test_a_full_disk_stops_it_before_anything_is_read(self):
        with unittest.mock.patch.object(teach.shutil, "disk_usage", return_value=unittest.mock.Mock(free=4.9e9)):
            with self.assertRaisesRegex(teach.machine.Stop, "only 4.9 GB are free on this Mac, 5 are needed"):
                self.check()
        self.assertFalse((self.d / "texts.asked").exists())

    def test_an_engine_that_fails_stops_it(self):
        (self.d / "engine").write_text("#!/bin/sh\nexit 3\n")
        with self.assertRaisesRegex(teach.machine.Stop, "did not read every clip"):
            self.check()

    def test_a_language_that_gets_worse_fails(self):
        for i in range(24):         # Russian: three words wrong instead of two
            t = self.texts[self.n - 23 + i]
            if "слово" in t["new"]:
                t["new"] = t["new"].replace("слово1 ", "x ").replace("слово2 ", "y ").replace("слово3 ", "z ")
        code, out = self.check()
        self.assertIn("FAIL neither language worse: en -9.52, ru +5.00 wrong words of 100", out)
        self.assertTrue(out.splitlines()[-1].startswith("Not good enough, read as far as the person's own takes: "))
        self.assertTrue(self.touched())

    def test_no_judge_but_the_teacher_no_number(self):
        (teach.HOME / "judged/ru-2.json").unlink()
        with self.assertRaisesRegex(teach.machine.Stop, "no independent ru texts"):
            self.check()
        self.assertFalse(self.touched())


if __name__ == "__main__":
    unittest.main()
