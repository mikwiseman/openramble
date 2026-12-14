import unittest

from other_voices import MODES, event_rate, measure, score_one, summarize, tokens, validate, switched


class ScoringTests(unittest.TestCase):
    def setUp(self):
        # Shared words on opposite sides must not cancel out.
        self.turns = [
            dict(start=0, end=2, voice="a", reference="One go"),
            dict(start=3, end=4, voice="b", reference="Go"),
            dict(start=5, end=7, voice="a", reference="One go"),
        ]
        self.words = [dict(text=t, start=s, end=s + 0.3)
                      for t, s in zip("One go go one go".split(), (0, 1, 3, 5, 6))]

    def test_owner_losses_leaks_and_denominators(self):
        m = measure(self.turns, self.words, [0, 1, 2, 4], "a")
        self.assertEqual((m["lost"], m["reference"], m["other"], m["seconds"]), (1, 4, 1, 1))
        self.assertEqual(m["sides"], [0, 1])
        self.assertFalse(m["clean"])
        absent = measure(self.turns, self.words, [2], "c")
        self.assertEqual((absent["reference"], absent["other"], absent["seconds"]), (0, 1, 5))
        self.assertFalse(absent["clean"])

    def test_same_take_must_yield_two_complete_different_messages(self):
        selections = dict(a=[0, 1, 3, 4], b=[2], c=[])
        self.assertTrue(switched(self.turns, self.words, selections))
        for bad in (dict(a=[], b=[], c=[]), dict(a=[0, 1], b=[2], c=[]),
                    dict(a=[0, 1, 3, 4], b=[2], c=[2]),
                    dict(a=[0, 1, 2, 3, 4], b=[0, 1, 2, 3, 4], c=[])):
            self.assertFalse(switched(self.turns, self.words, bad))

    def test_missing_duplicate_unaligned_or_empty_decode_cannot_win(self):
        record = dict(id="t", text="one go go one go", words=self.words)
        validate(["t"], [record])
        for rows in ([], [record, record], [dict(record, text="")],
                     [dict(record, words=[])], [dict(record, id="unknown")]):
            with self.assertRaises(ValueError):
                validate(["t"], rows)

    def test_normalization_keeps_numbers_and_both_alphabets(self):
        self.assertEqual(tokens("YES, yes… Ещё 42!"), ["yes", "yes", "ещё", "42"])

    def test_partial_messages_and_absent_profile_are_distinct_failures(self):
        trial = dict(group=0, kind="switch", owner="a", turns=self.turns,
                     languages={"a": "en"}, seconds=None, db=0)
        verdict = dict(keep=True, reason="speakerMatched", ms=2)
        profiles = ["a", "b", "c"]
        row = dict(id="t", words=self.words, text="one go go one go", sections=[[0, 112000]],
                   enrolled={p: 13 for p in profiles}, whole={p: verdict for p in profiles},
                   phrase={p: [verdict] for p in profiles}, phraseMS={p: 2 for p in profiles},
                   kept=dict(a=[0, 1, 3, 4], b=[2], c=[2]))
        s = score_one(trial, row, profiles)["modes"]
        self.assertEqual((s["whole"]["distinct"], s["whole"]["switch"]), (0, 0))
        self.assertEqual((s["phrase"]["pair"], s["phrase"]["switch"]), (1, 0))
        row["kept"]["a"] = [0, 1]
        m = score_one(trial, row, profiles)["modes"]["phrase"]
        self.assertEqual((m["distinct"], m["pair"], m["extra"]), (1, 0, 2))
        del row["whole"]["b"]
        with self.assertRaises(ValueError):
            score_one(trial, row, profiles)

    def test_paired_ratios_are_exposure_weighted_and_zero_is_uncertain(self):
        def case(group, duration, count):
            return dict(group=group, kind="pause", modes={
                mode: dict(reference=10, lost=1, seconds=duration, other=count,
                           leak=int(count != 0), ms=1)
                for mode in MODES})
        result = summarize([case(0, 1, 1), case(0, 2, 1), case(1, 7, 0)])
        self.assertEqual(result["groups"], 2)
        self.assertEqual(result["phrase"]["wpm"]["value"], 12)
        self.assertEqual(result["phrase"]["added_loss_pp"]["ci95"], [0, 0])
        self.assertGreater(event_rate(0, 6)["ci95"][1], 0)
