"""The scoring with a pretend engine: which candidate passes, what stops one, and that a person's own takes are read once."""
import contextlib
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
        self.texts, self.n = {}, 0
        os.environ.update(TEXTS=str(self.d / "texts"), PLAIN=str(self.d / "m"))
        sets = {"known": [self.clip("mozilla", lang, i) for lang in ("en", "ru") for i in range(12)], "cafe": [self.clip("cafe", lang, i) for lang in ("en", "ru") for i in range(12)],
                "lock": [self.clip(g, "en", i, owner="o") for g in ("strangers", "cafe") for i in range(12)]}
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
        teach.save("judged/ru.json", {"name": "teacher R", "texts": {}})
        teach.save("judged/ru-2.json", {"name": "judge R", "texts": judged["ru"]})
        teach.save("people.json", [{"code": "P1", "name": "Owner", "owner": True, "own_yes": "2026-12-22"}])
        teach.save("config.json", {"history": str(self.d), "folder": str(self.d), "old_lists": str(self.d),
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
        text = " ".join(f"{word}{j}" for j in range(20)) + (f" {SECRET}" if lang == "en" else "") if group != "strangers" else ""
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

    def touched(self):
        return (teach.HOME / "own-scored.jsonl").exists()

    def test_a_good_candidate_passes_and_is_read_once(self):
        code, out = self.check()
        self.assertEqual((code, out.count("PASS"), out.count("FAIL")), (0, 10, 0), out)
        self.assertIn("100.0% fewer wrong words", out)
        self.assertIn("judges judge E and judge R", out)
        self.assertIn("(24 takes, 24 sittings", out)
        self.assertTrue(out.splitlines()[-1].startswith("Good enough: 100% fewer"))
        book = check.rows(teach.HOME / "own-scored.jsonl")
        self.assertEqual([(r["takes"], r["strength"]) for r in book], [(24, 1.0)])
        with self.assertRaisesRegex(teach.machine.Stop, "allowed once"):
            self.check()
        with self.assertRaisesRegex(teach.machine.Stop, "allowed once"):      # nor at another strength
            self.check("0.5")

    def test_public_stops_before_the_own_takes(self):
        code, out = self.check("0.5", "--public")
        self.assertEqual((code, out.count("PASS"), self.touched()), (0, 6, False), out)
        self.assertIn("own takes were not touched", out)
        self.assertIn("at strength 1", out)
        asked = (self.d / "texts.asked").read_text().count("\n")
        self.check("1", "--public")         # the reading at strength 1 of the known clips was kept
        self.assertEqual((self.d / "texts.asked").read_text().count("\n") - asked, sum(len(self.sets[n]) for n in ("cafe", "lock")) + 3 * len(self.sets["known"]))

    def test_one_failed_public_rule_leaves_the_own_takes_alone(self):
        every = lambda group: lambda r: r["group"] == group
        cases = {"cafe": (every("cafe"), lambda t: t.replace("3 ", "three ")), "public speech": (every("mozilla"), lambda t: t.replace("3 ", "three ")),
                 "strangers with Voice Lock": (every("strangers"), lambda t: "I am not the owner"), "no runaway": (lambda r: r["id"] == "mozillaen0", lambda t: "so " * 12 + t)}
        clean = json.loads(json.dumps(self.texts))
        for name, (pick, change) in cases.items():
            self.texts = {int(i): dict(t) for i, t in clean.items()}
            self.said(pick, change)
            for f in (teach.HOME / "candidates/A").glob("read-*/*"):
                f.unlink()
            code, out = self.check()
            self.assertEqual(code, 1)
            self.assertIn(f"FAIL {name}:", out)
            self.assertIn("own takes were not touched", out)
            self.assertFalse(self.touched())

    def test_what_counts_as_a_runaway(self):
        w = lambda n: " ".join(f"w{i}" for i in range(n))
        self.assertTrue(check.runs_away(w(40), w(5), w(13)))
        self.assertTrue(check.runs_away("so " * 25, w(10), w(13)))
        self.assertFalse(check.runs_away(w(30), w(10), w(12)))              # one clip heard a little too much
        self.assertFalse(check.runs_away("no no no no " + w(40), w(43), w(44)))     # said four times
        self.assertFalse(check.runs_away(w(18), "", w(18)))                 # 5.1 wrote nothing at all

    def test_new_numbers_or_new_clips_are_read_anew(self):
        self.said(lambda r: r["group"] == "cafe", lambda t: t.replace("3 ", "three "))
        read = lambda: (self.d / "texts.asked").read_text().count("\n")
        self.check()
        first = read()
        self.check()
        self.assertEqual(read(), first, "nothing changed, nothing is read again")
        (teach.HOME / "candidates/A/s2.f16").write_bytes((teach.HOME / "candidates/A/s1.f16").read_bytes())
        self.check()
        clips = len(sum(self.sets.values(), []))
        self.assertEqual(read() - first, clips + 3 * len(self.sets["known"]), "the candidate, not 5.1")
        self.write("sets/cafe/clips.jsonl", self.sets["cafe"][1:])
        self.check()
        self.assertEqual(read() - first, clips + 3 * len(self.sets["known"]) + 2 * (len(self.sets["cafe"]) - 1))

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
        self.assertTrue(out.splitlines()[-1].startswith("Not good enough: "))
        self.assertTrue(self.touched())

    def test_no_judge_but_the_teacher_no_number(self):
        (teach.HOME / "judged/ru-2.json").unlink()
        with self.assertRaisesRegex(teach.machine.Stop, "no independent ru texts"):
            self.check()
        self.assertFalse(self.touched())


if __name__ == "__main__":
    unittest.main()
