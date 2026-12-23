"""Every rule of the daily teaching, one by one. No sound, no files, no network."""
import unittest
from datetime import date

import rules as R

TODAY = date(2027, 1, 10)
OWNER = {"code": "P1", "owner": True, "own_yes": "2026-12-22"}
SIGNED = {"code": "P2", "agreement_signed": "2027-01-02", "abroad_notice_filed": "2027-01-05"}
NOBODY = {"code": "P3", "agreement_signed": "", "abroad_notice_filed": ""}
PEOPLE = {p["code"]: p for p in (OWNER, SIGNED, NOBODY)}
SOLO, NOT_SOLO = "solo", ("other voice", "maybe others", "short", "little speech", "not checked", "check failed", "", None, "Solo", "solo?")


class MayLeaveTheMac(unittest.TestCase):
    def test_only_a_clear_solo_verdict_may_leave(self):
        self.assertEqual(R.may_leave(SOLO, OWNER, TODAY), (True, ""))
        for verdict in NOT_SOLO:
            ok, why = R.may_leave(verdict, OWNER, TODAY)
            self.assertFalse(ok, verdict)
            self.assertTrue(why)

    def test_the_same_for_teaching_and_test_takes(self):
        for lst in ("teach", "test"):
            for verdict in NOT_SOLO:
                takes = {"a": {"person": "P1", "list": lst, "verdict": verdict}}
                self.assertEqual(R.to_send(takes, PEOPLE, set(), TODAY), [], (lst, verdict))

    def test_test_takes_are_never_sent_for_teaching_even_when_solo(self):
        takes = {"a": {"person": "P1", "list": "test", "verdict": SOLO}, "b": {"person": "P1", "list": "teach", "verdict": SOLO}}
        self.assertEqual(R.to_send(takes, PEOPLE, set(), TODAY), ["b"])

    def test_a_take_named_by_the_old_test_list_is_never_sent_whatever_the_state_says(self):
        takes = {"b": {"person": "P1", "list": "teach", "verdict": SOLO}}
        self.assertEqual(R.to_send(takes, PEOPLE, {"b"}, TODAY), [])

    def test_no_permission_no_leaving(self):
        self.assertFalse(R.may_leave(SOLO, NOBODY, TODAY)[0])
        self.assertFalse(R.may_leave(SOLO, None, TODAY)[0])
        self.assertTrue(R.may_leave(SOLO, SIGNED, TODAY)[0])

    def test_taught_and_dropped_takes_are_not_sent_again(self):
        t = {"person": "P1", "list": "teach", "verdict": SOLO}
        self.assertEqual(R.to_send({"a": dict(t, lesson="2027-01-01"), "b": dict(t, dropped="empty"), "c": t}, PEOPLE, set(), TODAY), ["c"])

    def test_a_take_whose_text_is_written_elsewhere_is_not_sent(self):
        t = {"person": "P1", "list": "teach", "verdict": SOLO, "elsewhere": True}
        self.assertEqual(R.to_send({"a": dict(t, elsewhere=False), "b": t}, PEOPLE, set(), TODAY), ["a"])


class Permission(unittest.TestCase):
    def test_both_dates_are_needed(self):
        self.assertEqual(R.missing(SIGNED, TODAY), [])
        self.assertEqual(len(R.missing(NOBODY, TODAY)), 2)
        self.assertEqual(len(R.missing(dict(SIGNED, abroad_notice_filed=""), TODAY)), 1)
        self.assertEqual(len(R.missing(dict(SIGNED, agreement_signed=""), TODAY)), 1)

    def test_only_a_real_date_that_has_come_counts(self):
        for bad in ("yes", "soon", "2027-13-40", "2027-02-01", True, 1, None):
            self.assertEqual(len(R.missing(dict(SIGNED, agreement_signed=bad), TODAY)), 1, bad)

    def test_the_owner_needs_the_day_of_the_own_yes(self):
        self.assertEqual(R.missing(OWNER, TODAY), [])
        self.assertTrue(R.missing(dict(OWNER, own_yes=""), TODAY))

    def test_owner_word_alone_is_not_enough_for_someone_else(self):
        self.assertTrue(R.missing({"code": "P9", "own_yes": "2026-12-22"}, TODAY))


class SecondVoice(unittest.TestCase):
    def test_unknown_second_voice_waits(self):
        self.assertIn("not known", R.why_waits(None, PEOPLE, TODAY))
        self.assertIn("not known", R.why_waits(["P1"], PEOPLE, TODAY))
        self.assertIn("not known", R.why_waits(["P1", "P7"], PEOPLE, TODAY))

    def test_every_person_heard_must_have_both(self):
        self.assertEqual(R.why_waits(["P1", "P2"], PEOPLE, TODAY), "")
        self.assertTrue(R.why_waits(["P1", "P3"], PEOPLE, TODAY))
        self.assertTrue(R.why_waits(["P1", "P2", "P3"], PEOPLE, TODAY))

    def test_a_second_voice_never_goes_with_the_solo_takes_even_with_all_papers(self):
        takes = {"a": {"person": "P1", "list": "teach", "verdict": "other voice", "heard": ["P1", "P2"]},
                 "b": {"person": "", "list": "together", "verdict": SOLO, "heard": ["P1", "P2"]}}
        self.assertEqual(R.to_send(takes, PEOPLE, set(), TODAY), [])

    def test_a_part_goes_only_when_everyone_in_the_whole_recording_has_every_paper(self):
        part = lambda *heard: {"a": {"person": "P1", "list": "teach", "verdict": SOLO, "of": "t", "heard": list(heard)}}
        self.assertEqual(R.to_send(part("P1", "P2"), PEOPLE, set(), TODAY), ["a"])
        for heard in (("P1", "P3"), ("P1", "P2", "P3"), ("P1", "P2", R.STRANGER), ("P1", R.STRANGER), ("P1",), ()):
            self.assertEqual(R.to_send(part(*heard), PEOPLE, set(), TODAY), [], heard)
        self.assertEqual(R.to_send({"a": {"person": "P1", "list": "teach", "verdict": SOLO, "of": "t"}}, PEOPLE, set(), TODAY), [])

    def test_which_takes_count_as_a_second_voice(self):
        self.assertTrue(R.second_voice({"list": "teach", "verdict": "other voice"}))
        self.assertTrue(R.second_voice({"list": "test", "verdict": "maybe others"}))
        self.assertTrue(R.second_voice({"list": "together", "verdict": "not checked"}))
        self.assertFalse(R.second_voice({"list": "teach", "verdict": "short"}))
        self.assertFalse(R.second_voice({"list": "teach", "verdict": "solo"}))


class VoiceVerdict(unittest.TestCase):
    def test_the_solo_rule(self):
        # whole, voiced steps, share of low steps, longest low run, 5th percentile, share of loud low steps
        for line, verdict in (("0.9 100 0.01 0.2 0.5 0.0", "solo"), ("0.9 10 0.0 0.0 0.5 0.0", "little speech"),
                              ("0.54 100 0.0 0.0 0.5 0.0", "other voice"), ("0.9 100 0.0 1.2 0.5 0.0", "maybe others"),
                              ("0.9 100 0.09 0.2 0.5 0.0", "maybe others"), ("0.9 100 0.0 0.2 0.5 0.06", "maybe others"), ("skip", "short")):
            self.assertEqual(R.verdict(line.split()), verdict, line)

    def test_whose_voice_a_part_is(self):
        solo, far, near, little = ("0.9 100 0 0 0.5 0", "0.1 100 1 9 0 1", "0.5 100 0.5 3 0 0.5", "0.9 9 0 0 0.5 0")
        for a, b, who in ((solo, far, "P1"), (far, solo, "P2"), (solo, near, "P1"), (solo, solo, ""), (far, far, R.STRANGER), (far, near, ""), (near, near, ""),
                          (solo, little, ""), (little, little, ""), (solo, "skip", ""), (far, "nan 100 0 0 0 0", "")):
            self.assertEqual(R.whose({"P1": a.split(), "P2": b.split()}), who, (a, b))
        self.assertEqual(R.whose({"P1": solo.split(), "P2": None}), "")
        self.assertEqual(R.whose({}), "")

    def test_numbers_that_make_no_sense_are_not_a_yes(self):
        for line in ("", "0.9", "nan 100 0 0 0 0", "0.9 100 nan 0 0 0", "a b c d e f", "0.9 100 0 0 0", "0.9 100 0 0 0 0 0"):
            self.assertEqual(R.verdict(line.split()), "check failed", line)

    def test_output_is_read_by_index_and_a_missing_line_is_not_checked(self):
        out = "0 3.0 0.9 100 0.01 0.2 0.5 0.0\n2 0.5 skip\n"
        self.assertEqual(R.verdicts(out, 4), ["solo", "not checked", "short", "not checked"])


class Voiceprint(unittest.TestCase):
    ME, OTHER = [1.0, 0.0], [0.0, 1.0]

    def test_needs_three_takes_and_a_minute(self):
        self.assertIsNone(R.voiceprint([]))
        self.assertIsNone(R.voiceprint([(50, self.ME)] * 2))
        self.assertIsNone(R.voiceprint([(5, self.ME)] * 3))
        self.assertEqual(R.voiceprint([(30, self.ME)] * 3), self.ME)

    def test_a_stray_take_of_someone_else_is_left_out(self):
        self.assertEqual(R.voiceprint([(30, self.ME)] * 5 + [(30, self.OTHER)]), self.ME)

    def test_two_people_in_equal_parts_give_no_voice(self):
        self.assertIsNone(R.voiceprint([(30, self.ME)] * 4 + [(30, self.OTHER)] * 3))


class Place(unittest.TestCase):
    def test_every_take_is_counted_once(self):
        for want, take in (("waiting", {"list": "teach", "verdict": "solo"}), ("test", {"list": "test", "verdict": "solo"}),
                           ("taught", {"list": "teach", "verdict": "solo", "lesson": "x"}), ("dropped", {"list": "teach", "verdict": "solo", "dropped": "empty"}),
                           ("second voice", {"list": "test", "verdict": "other voice"}), ("second voice", {"list": "together", "verdict": None}),
                           ("too short", {"list": "test", "verdict": "short"}), ("not checked", {"list": "teach", "verdict": "check failed"}),
                           ("not checked", {"list": "teach"}), ("left out", {"list": "left out", "verdict": "solo"}),
                           ("elsewhere", {"list": "teach", "verdict": "solo", "elsewhere": True}), ("taught", {"list": "teach", "verdict": "solo", "elsewhere": True, "lesson": "x"}),
                           ("test", {"list": "test", "verdict": "solo", "elsewhere": True})):
            self.assertEqual(R.place(take), want, take)


class Lists(unittest.TestCase):
    A, B = R.TEST_FROM, R.TEST_UNTIL

    def take(self, at, sec=10, person="P1"):
        return {"person": person, "date": at, "seconds": sec}

    def test_a_pause_of_twenty_minutes_starts_a_new_session(self):
        t = {"a": self.take(0), "b": self.take(1210), "c": self.take(2421)}
        self.assertEqual(R.sessions(t), {"a": 0, "b": 0, "c": 2421})

    def test_people_have_sessions_of_their_own(self):
        t = {"a": self.take(0), "b": self.take(5, person="P2")}
        self.assertEqual(R.sessions(t), {"a": 0, "b": 5})

    def test_the_evening_of_22_december_is_test_only_with_the_session_that_goes_past_midnight(self):
        t = {"a": self.take(self.A), "b": self.take(self.B - 5), "c": self.take(self.B + 60), "old": self.take(self.A - 5000)}
        got = R.assign(t, {})
        self.assertEqual([got[k] for k in "abc"], ["test"] * 3)
        self.assertEqual(got["old"], "left out")

    def test_old_lists_stay(self):
        t = {"x": self.take(self.A - 100), "y": self.take(self.A - 50), "z": self.take(self.A + 50)}
        self.assertEqual(R.assign(t, {"x": "teach", "y": "test"}), {"x": "teach", "y": "test", "z": "test"})

    def test_one_session_in_five_is_test_only_and_stays_together(self):
        t = {}
        for s in range(2000):
            for k in range(2):
                t[s, k] = self.take(self.B + 10 + s * 5000 + k * 60)
        got = R.assign(t, {})
        self.assertTrue(all(got[s, 0] == got[s, 1] for s in range(2000)))
        self.assertAlmostEqual(sum(got[s, 0] == "test" for s in range(2000)) / 2000, .2, delta=.03)
        self.assertEqual(got, R.assign(dict(reversed(list(t.items()))), {}))

    def test_a_list_once_given_holds_when_the_first_take_of_a_session_goes_away(self):
        base = next(b for b in range(self.B + 10, self.B + 10**6, 5000) if R.chosen_for_test("P1", b) and not R.chosen_for_test("P1", b + 60))
        first = R.assign({"a": self.take(base), "b": self.take(base + 60)}, {})
        self.assertEqual(first["b"], "test")
        later = R.assign({"b": self.take(base + 60), "c": self.take(base + 120)}, {"b": "test"})
        self.assertEqual(later, {"b": "test", "c": "test"})


class Words(unittest.TestCase):
    def test_drop_reasons(self):
        self.assertEqual(R.drop_reason("", 3), "empty")
        self.assertEqual(R.drop_reason(" ... ", 3), "empty")
        self.assertEqual(R.drop_reason("one two three four five six seven", 1), "too fast")
        self.assertEqual(R.drop_reason("one two three four five six", 1), "")
        self.assertEqual(R.drop_reason("and so on and so on and so on and so on", 20), "repeats itself")
        self.assertEqual(R.drop_reason("no, no, no, that is it", 5), "")
        self.assertEqual(R.drop_reason("Привет, this is a test, ёлка", 5), "")
        for foreign in ("καλημέρα σου", "добрий вечір", "guten Tag, schöner Tag", "你好 hello"):
            self.assertEqual(R.drop_reason(foreign, 9), "another alphabet", foreign)

    def test_letters_the_pupil_does_not_have(self):
        self.assertEqual(R.to_alphabet("Ещё «раз» — it’s “so”; да… (вот)"), "Еще раз it's so, да. вот")
        self.assertEqual(R.to_alphabet("well-known, yes"), "well-known, yes")

    def test_language_comes_from_the_letters(self):
        self.assertEqual(R.language("Привет, это Ramble"), "ru")
        self.assertEqual(R.language("Hello, это works fine"), "en")
        self.assertEqual(R.language("123"), "?")
        self.assertEqual(R.language(None), "?")

    def test_the_word_list_may_only_respell_names(self):
        terms = ["OpenRamble", "Nebius"]
        self.assertEqual(R.with_names("we use open ramble now", "we use OpenRamble now", terms), "we use OpenRamble now")
        self.assertEqual(R.with_names("we use it now", "we use it now Nebius", terms), "we use it now")
        self.assertEqual(R.with_names("we use it now", "we used it now", terms), "we use it now")
        self.assertEqual(R.with_names("one two three four five six", "Nebius six", terms), "one two three four five six")
        self.assertEqual(R.with_names("same words", "", terms), "same words")
        self.assertEqual(R.with_names("", "Nebius", terms), "")

    def test_the_clean_text_may_only_leave_words_out(self):
        self.assertTrue(R.only_leaves_out("so um I I want tea", "So I want tea."))
        self.assertFalse(R.only_leaves_out("so um I want tea", "So I would like tea."))
        self.assertFalse(R.only_leaves_out("so um I want tea", ""))

    def test_word_list_holds_names_and_no_addresses_or_long_texts(self):
        items = [{"written": w} for w in ("OpenRamble", "OpenRamble", "me@example.com", "https://example.com", "+7 900 000 00 00", "a\nb",
                                          "a whole prepared answer that is put in", "Voice Lock", "", "  ")] + [{"spoken": "x"}]
        self.assertEqual(R.terms(items), ["OpenRamble", "Voice Lock"])


class Cutting(unittest.TestCase):
    def test_short_takes_stay_whole(self):
        self.assertEqual(R.cuts(19.9, []), [(0, 19.9)])

    def test_cut_in_the_longest_pause_in_reach(self):
        self.assertEqual(R.cuts(30, [(5, .3), (12, .9), (18, .4), (25, 2)]), [(0, 12), (12, 30)])

    def test_a_part_is_cut_in_its_longest_pause(self):
        self.assertEqual(R.halves(0, 10, [(1, 3), (4, .3), (6, .5), (9, 2)]), [(0, 6), (6, 10)])
        self.assertEqual(R.halves(0, 10, [(1, 3), (9, 2)]), [])
        self.assertEqual(R.halves(0, 3, [(1.5, 1)]), [])

    def test_a_stretch_with_no_pause_is_left_out(self):
        self.assertEqual(R.cuts(60, [(35, .5), (45, .5)]), [(35, 45), (45, 60)])
        self.assertEqual(R.cuts(60, []), [])

    def test_pauses_are_found_in_loudness(self):
        loud = [-20.0] * 100 + [-70.0] * 40 + [-20.0] * 100
        self.assertEqual([(round(c, 2), round(n, 2)) for c, n in R.pauses(loud)], [(1.2, .4)])
        self.assertEqual(R.pauses([]), [])
        self.assertEqual(R.pauses([-20.0] * 500), [])


    def test_shorter_pauses_are_used_where_they_save_speech(self):
        def speech(gap):
            return ([-20.0] * 1500 + [-70.0] * gap) * 4
        self.assertEqual(len(R.pieces(61.6, speech(40))), 4)
        self.assertEqual(len(R.pieces(60.8, speech(20))), 4)
        self.assertEqual(R.pieces(60.4, speech(10)), [])


class Money(unittest.TestCase):
    LIM = {"run": 2.0, "month": 30.0}

    def test_a_run_waits_for_half_an_hour(self):
        self.assertEqual(R.MIN_MINUTES, 30)

    def test_limits(self):
        day = date(2027, 1, 10)
        self.assertEqual(R.may_spend([], day, .6, self.LIM), "")
        self.assertIn("run", R.may_spend([], day, 2.01, self.LIM))
        self.assertIn("month", R.may_spend([{"day": "2027-01-02", "cost": 29.5, "minutes": 9}], day, .6, self.LIM))
        self.assertEqual(R.may_spend([{"day": "2026-12-30", "cost": 29.5, "minutes": 9}], day, .6, self.LIM), "")
        self.assertIn("month", R.may_spend([{"day": "2027-01-02", "cost": 27, "minutes": 9}], day, .6, self.LIM, 4))
        self.assertIn("day", R.may_spend([{"day": "2027-01-10", "cost": .2, "minutes": 9}], day, .6, self.LIM))

    def test_a_machine_that_never_came_does_not_use_up_the_day(self):
        self.assertEqual(R.may_spend([{"day": "2027-01-10", "cost": 0, "minutes": 0}], date(2027, 1, 10), .6, self.LIM), "")

    def test_no_price_no_run(self):
        for price in (None, 0, -1, float("nan")):
            self.assertTrue(R.may_spend([], date(2027, 1, 10), price, self.LIM), price)


class TeacherAndJudge(unittest.TestCase):
    BASE = {"server": {"teacher": "maker/Big-1"}}

    def test_one_teacher_on_the_server_for_both_languages_unless_told_otherwise(self):
        for lang in ("ru", "en"):
            self.assertEqual(R.teacher(lang, self.BASE), {"name": "maker/Big-1", "place": "server"})
            self.assertIsNone(R.judge(lang, self.BASE))

    def test_a_language_may_have_a_teacher_of_its_own_on_this_mac(self):
        c = {**self.BASE, "teachers": {"ru": {"name": "Small-2", "place": "mac", "run": ["x"]}}}
        self.assertEqual(R.teacher("ru", c)["name"], "Small-2")
        self.assertEqual(R.teacher("en", c)["name"], "maker/Big-1")

    def test_settings_that_make_no_sense_are_refused(self):
        for t in ({"place": "cloud"}, {"name": "a", "place": "mac"}, {"place": "mac", "run": ["x"]}, {"name": "Other", "place": "server"}):
            with self.assertRaises(ValueError, msg=t):
                R.teacher("ru", {**({} if t.get("run") else self.BASE), "teachers": {"ru": t}})
        with self.assertRaises(ValueError):
            R.judge("ru", {**self.BASE, "judges": {"ru": {"name": "a"}}})

    SMALL = {"server": {"teacher": "maker/Big-1", "small": {"env": "/e", "weights": {"GigaAM-v4": "/g", "cohere-transcribe-2.0": "/c"}}}}

    def test_small_teachers_on_the_server_one_for_each_language(self):
        self.assertEqual(R.teacher("ru", self.SMALL)["name"], "maker/Big-1", "without the line \"teachers\" nothing changes")
        c = {**self.SMALL, "teachers": {"ru": {"name": "GigaAM-v4"}, "en": {"name": "cohere-transcribe-2.0"}}}
        self.assertEqual([R.teacher(lang, c) for lang in ("ru", "en")],
                         [{"name": "GigaAM-v4", "place": "server", "small": True}, {"name": "cohere-transcribe-2.0", "place": "server", "small": True}])
        R.one_run(c)

    def test_small_teachers_that_cannot_work_are_refused(self):
        both = lambda ru, en: {**self.SMALL, "teachers": {"ru": {"name": ru}, "en": {"name": en}}}
        for c in (both("cohere-transcribe-2.0", "cohere-transcribe-2.0"),       # writes no Russian
                  both("GigaAM-v5", "cohere-transcribe-2.0")):                  # no weights are named
            with self.assertRaises(ValueError):
                R.teacher("ru", c)
        with self.assertRaises(ValueError):         # one run starts one kind
            R.one_run({**self.SMALL, "teachers": {"ru": {"name": "GigaAM-v4"}}})
        with self.assertRaises(ValueError):         # nobody here knows how to start it
            R.teacher("en", {"server": {"teacher": "a", "small": {"weights": {"Other": "/o"}}}, "teachers": {"en": {"name": "Other"}}})

    def test_whose_file_of_texts(self):
        for name, stem in (("GigaAM-v4", "gigaam"), ("lab/cohere-transcribe-2.0", "cohere"), ("maker/Big-1", "nemotron")):
            self.assertEqual(R.stem(name), stem)

    def test_a_judge_is_never_the_teacher_of_its_language(self):
        c = {**self.BASE, "teachers": {"ru": {"name": "lab/Small-2", "place": "mac", "run": ["x"]}}, "judges": {k: {"name": "small 2", "run": ["x"]} for k in ("ru", "en")}}
        with self.assertRaises(ValueError):
            R.judge("ru", c)
        self.assertEqual(R.judge("en", c)["name"], "small 2")

    def test_a_small_teacher_is_known_by_its_family_alone(self):
        self.assertTrue(R.same("GigaAM-v4", "gigaam") and R.same("cohere", "lab/cohere-transcribe-2.0"))
        self.assertFalse(R.same("GigaAM-v4", "cohere") or R.same("Whisper large-v3", "Whisper large-v2"))

    def test_of_several_judges_the_first_that_is_not_the_teacher(self):
        two = [{"name": "GigaAM-v4", "run": ["g"]}, {"name": "Whisper", "run": ["a"]}]
        self.assertEqual(R.judge("ru", {**self.SMALL, "judges": {"ru": two}})["name"], "GigaAM-v4")
        small = {**self.SMALL, "teachers": {"ru": {"name": "GigaAM-v4"}, "en": {"name": "cohere-transcribe-2.0"}}}
        self.assertEqual(R.judge("ru", {**small, "judges": {"ru": two}})["name"], "Whisper")
        with self.assertRaisesRegex(ValueError, "Apple"):
            R.judge("ru", {"judges": {"ru": [*two, {"name": "Apple dictation", "run": ["a"]}]}})
        with self.assertRaises(ValueError):
            R.judge("ru", {**small, "judges": {"ru": two[:1]}})

    def test_both_alphabets_and_no_text_go_to_the_russian_side(self):
        for text, side in (("Fine, thank you.", "en"), ("Всё хорошо", "ru"), ("Открой Settings", "ru"), ("open the файл now please", "ru"), ("", "ru"), (None, "ru"), ("12 34", "ru")):
            self.assertEqual(R.side(text), side, text)


class Score(unittest.TestCase):
    def test_wrong_words(self):
        for text, reference, n in (("Well, it works.", "well it works", (0, 3)), ("Ещё раз", "еще раз", (0, 2)), ("Um, it works", "it works", (0, 2)), ("it work", "it works", (1, 2)), ("I don’t", "I don't", (0, 2)),
                                   ("it", "it works", (1, 2)), ("it really works", "it works", (1, 2)), ("", "it works", (2, 2)), ("it works", "", (2, 0)), (None, None, (0, 0))):
            self.assertEqual(R.wrong(text, reference), n, (text, reference))

    def test_never_against_the_teacher_alone(self):
        self.assertEqual(R.score_line(5.0, None, None), "not scored (no independent text yet)")
        self.assertEqual(R.score_line(None, 7.0, "Other"), "7.0 of 100 words differ from Other")
        self.assertEqual(R.score_line(None, None, None), "not scored (no independent text yet)")
        line = R.score_line(5.0, 7.25, "Other")
        self.assertIn("5.0", line)
        self.assertIn("7.2", line)
        self.assertIn("Other", line)


if __name__ == "__main__":
    unittest.main()
