import unittest

from test_judge import CLIPS


class TimingTests(unittest.TestCase):
    def test_paired_median_repeats_speakers_and_uses_matching_clips(self):
        from timing import evaluate
        captures = [dict(id=r["id"], audio_sha256=r["audio_sha256"], candidate=30+i,
                         release=20+i) for i, r in enumerate(CLIPS)]
        result = evaluate(CLIPS, list(reversed(captures)))
        self.assertEqual(result["groups"], 4)
        self.assertEqual(result["p50_ms"], 33.5)
        self.assertEqual(result["paired"]["margin"], [10, 10])
        self.assertEqual(result["paired"]["status"], "behind")
        for bad in [captures[:-1], captures+captures,
                    [dict(captures[0], candidate=0)]+captures[1:],
                    [dict(captures[0], audio_sha256="wrong")]+captures[1:],
                    [dict(captures[0], release=float("nan"))]+captures[1:]]:
            with self.assertRaises(ValueError):
                evaluate(CLIPS, bad)

    def test_invalid_engine_measurement_is_never_zero(self):
        from timing import parse_time
        text = "ore fixture, cpu, threads 1, load 50 ms\nseconds | wall min | median | mel | encode | decode | chars\n"
        self.assertEqual(parse_time(text+"1.5 | 12 | 13.2 | 2 | 8 | 3 | 30\n"), 13.2)
        for value in ["", "1.5 | 12 | nan | 2 | 8 | 3 | 30", "1.5 | 12 | 0 | 2 | 8 | 3 | 30"]:
            with self.assertRaises(ValueError):
                parse_time(text+value)
