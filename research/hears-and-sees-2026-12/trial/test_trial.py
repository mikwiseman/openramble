"""python3 -m unittest test_trial     The trial without a Mac, without Ramble and without the model."""
import random, tempfile, unittest
from pathlib import Path
from unittest import mock

import trial


class FakeRamble:
    def __init__(self, result="asked-no-say", knows=True):
        self.result, self.knows, self.log = result, knows, None

    def about(self, when, patience=0):
        return {"result": self.result, "face": "99%", "opened": "0.5s", "asked": "a-sentence", "ms": 150}

    def knows_the_mouth(self): return self.knows
    def obstacles(self, models): return []


class TrialTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.here, self.models = Path(folder.name) / "kit", Path(folder.name) / "Models"
        self.here.mkdir()
        (self.models / "LipReader").mkdir(parents=True)
        (self.models / "LipReader/lips.gguf").write_text("reader")
        source = self.here / trial.NAME
        source.write_text("layers")
        for name, value in (("HERE", self.here), ("SUM", trial.hashlib.sha256(b"layers").hexdigest())):
            patch = mock.patch.object(trial, name, value)
            patch.start()
            self.addCleanup(patch.stop)
        self.model = trial.Model(source, self.models)
        self.place = self.models / "LipReader/sees.ormouth"

    def whole(self, answer, ramble=None):
        one = trial.Trial(self.model, ramble or FakeRamble(), self.models, random.Random(3))
        one.step("go", {}), one.step("go", {})
        seen = []
        while one.stage == "whisper":
            sentence, way = one.plan[one.at]
            seen.append(self.place.exists() == way)
            one.step("text", {"at": one.at, "text": answer(sentence, way), "waited": 900})
        return one, seen

    def test_words_are_counted_as_people_count_them(self):
        self.assertEqual(trial.wrong("Please send it.", "please send it"), (0, 0))
        self.assertEqual(trial.wrong("We are late.", "We’re late"), (0, 0))
        self.assertEqual(trial.wrong("Please send it today.", "please bend it"), (2, 0))
        self.assertEqual(trial.wrong("Please send it.", "please send it to the whole team"), (4, 4))
        self.assertEqual(trial.wrong("Please send it.", ""), (3, 0))

    def test_every_sentence_comes_once_each_way_and_both_halves_are_even(self):
        for seed in range(200):
            order = trial.plan(random.Random(seed))
            half = len(trial.SENTENCES)
            self.assertEqual(len(set(order)), 2 * half)
            self.assertEqual({s for s, _ in order[:half]}, set(trial.SENTENCES))
            self.assertEqual(sum(way for _, way in order[:half]), half // 2)
            self.assertNotEqual(order[half - 1][0], order[half][0])

    def test_the_file_is_there_exactly_when_it_should_be_and_gone_afterwards(self):
        one, seen = self.whole(lambda sentence, way: sentence)
        self.assertEqual((len(seen), all(seen)), (24, True))
        self.assertFalse(self.place.exists())
        self.assertEqual(one.step("look", {})["result"]["verdict"], "no-difference")
        one.step("out", {})
        self.assertEqual(sorted(p.name for p in self.here.iterdir()), [trial.NAME, "results"])
        self.assertEqual([p.name for p in (self.models / "LipReader").iterdir()], ["lips.gguf"])

    def test_keep_it_leaves_it_there(self):
        one, _ = self.whole(lambda sentence, way: sentence)
        one.step("keep", {})
        self.model.take_out()
        self.assertTrue(self.place.exists())

    def test_the_verdict_follows_the_count(self):
        half = lambda sentence: " ".join(sentence.split()[: len(sentence.split()) // 2])
        for answer, verdict in ((lambda s, way: s if way else half(s), "helps"), (lambda s, way: half(s) if way else s, "harms")):
            one, _ = self.whole(answer)
            self.assertEqual(one.view()["result"]["verdict"], verdict)
            one.step("out", {})
        ramble = FakeRamble()
        ramble.about = lambda *_, **__: {"result": "had-a-say", "face": None, "opened": None, "asked": None, "ms": 0}
        one, _ = self.whole(lambda s, way: s if way else half(s), ramble)
        self.assertEqual(one.view()["result"]["verdict"], "too-few")

    def test_a_take_aloud_is_asked_for_once_more_and_then_counted(self):
        ramble = FakeRamble("spoken-aloud")
        one = trial.Trial(self.model, ramble, self.models, random.Random(3))
        one.step("go", {}), one.step("go", {})
        self.assertIn("aloud", one.step("text", {"at": 0, "text": "x"})["hint"])
        self.assertEqual((one.at, one.takes), (0, []))
        one.step("text", {"at": 0, "text": "x"})
        self.assertEqual((one.at, len(one.takes)), (1, 1))

    def test_a_mouth_that_is_not_known_is_shown_in_the_quiet_first(self):
        ramble = FakeRamble(knows=False)
        one = trial.Trial(self.model, ramble, self.models)
        self.assertEqual(one.step("go", {})["stage"], "quiet")
        ramble.knows = True
        self.assertEqual(one.step("text", {"at": 0, "text": "x"})["stage"], "noise")

    def test_a_file_that_somebody_else_laid_there_is_left_alone(self):
        self.place.write_text("theirs")
        one = trial.Trial(self.model, FakeRamble(), self.models)
        self.assertTrue(one.step("go", {})["obstacles"])
        self.model.take_out()
        self.assertEqual(self.place.read_text(), "theirs")

    def test_what_a_broken_trial_left_is_taken_out(self):
        self.model.begin()
        self.model.show(True)
        trial.Model(self.here / trial.NAME, self.models).take_out()
        self.assertFalse(self.place.exists())

    def test_a_setting_brings_another_model_and_another_language(self):
        kept = {name: getattr(trial, name) for name in trial.SETTING.values()}
        self.addCleanup(lambda: vars(trial).update(kept))
        said = [f"Ещё одно предложение номер {n}." for n in "один два три четыре пять шесть".split()]
        setting = self.here / "setting.json"
        setting.write_text(trial.json.dumps({"place": "LipReader/ru.bin", "line": "seen-ru", "talk": "a Russian talk", "sentences": said}))
        trial.use(setting)
        self.model = trial.Model(self.here / trial.NAME, self.models)
        self.place = self.models / "LipReader/ru.bin"
        one = trial.Trial(self.model, FakeRamble(), self.models)
        self.assertEqual(one.step("go", {})["talk"], "a Russian talk")
        one, seen = self.whole(lambda sentence, way: sentence.replace("ё", "е"))
        self.assertEqual((len(seen), all(seen), one.view()["result"]["with"]["wrong"]), (12, True, 0))
        ramble = trial.Ramble(listens=False)
        ramble.hear("x lips seen-ru ms=90 result=a-sentence")
        ramble.hear("x lips camera=open face=97% opened=0.6s result=had-a-say")
        self.assertEqual((ramble.about(0)["asked"], ramble.about(0)["ms"]), ("a-sentence", 90))

    def test_a_voice_is_not_asked_to_whisper(self):
        self.addCleanup(setattr, trial, "ALOUD", False)
        trial.ALOUD = True
        one = trial.Trial(self.model, FakeRamble("spoken-aloud", knows=False), self.models)
        self.assertEqual(one.step("go", {})["stage"], "noise")
        self.assertTrue(one.step("go", {})["aloud"])
        self.assertIsNone(one.step("text", {"at": 0, "text": "x"})["hint"])
        self.assertEqual((one.at, len(one.takes)), (1, 1))

    def test_a_voice_is_repeated_for_the_face_alone(self):
        self.addCleanup(setattr, trial, "ALOUD", False)
        trial.ALOUD = True
        # These results come only with the model's file, so they must decide nothing.
        for result in trial.REPEATS:
            self.assertIsNone(trial.repeat({"result": result, "face": "80%"}))
            self.assertEqual(trial.repeat({"result": result, "face": "12%"}), trial.REPEATS["no-face"])
        for face in (None, "no", "unknown", "50%"):
            self.assertIsNone(trial.repeat({"result": "no-face", "face": face}))

    def test_a_folder_that_only_the_trial_needed_goes_with_it(self):
        with mock.patch.object(trial, "PLACE", "LipReader/of-a-trial/lips.bin"):
            model = trial.Model(self.here / trial.NAME, self.models)
        for ends_inside in (True, False):
            model.begin(), model.show(True)
            self.assertTrue(model.place.exists())
            model.show(ends_inside)
            model.take_out()
            self.assertEqual([p.name for p in (self.models / "LipReader").iterdir()], ["lips.gguf"])
        self.assertTrue((self.here / trial.NAME).exists())

    def test_a_setting_with_a_mistake_is_refused(self):
        for given in ({"sentence": []}, {"sentences": ["one", "two", "three", "four", "five", "six", "seven"]}, {"sentences": ["one"] * 8}):
            setting = self.here / "setting.json"
            setting.write_text(trial.json.dumps(given))
            with self.assertRaises(SystemExit):
                trial.use(setting)

    def test_the_lines_of_the_log_are_read(self):
        ramble = trial.Ramble(listens=False)
        ramble.hear("2026-12-31 01:00:00 Df OpenRamble[1:2] [is.waiwai.dictation:engine] lips seen-while-hearing ms=150 result=a-sentence")
        ramble.hear("2026-12-31 01:00:00 Df OpenRamble[1:2] [is.waiwai.dictation:x] lips camera=open face=97% pictures=30/s opened=0.6s result=had-a-say")
        self.assertEqual(ramble.about(0), {"result": "had-a-say", "face": "97%", "opened": "0.6s", "asked": "a-sentence", "ms": 150})


if __name__ == "__main__":
    unittest.main()
