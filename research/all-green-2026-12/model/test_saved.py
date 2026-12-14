"""Small regressions that keep development comparisons honest."""
import unittest
from saved import audit, strict, transcripts, error_counts, medoid, greek_by_file


class TestSaved(unittest.TestCase):
    def test_strict_greek(self):
        self.assertEqual(strict("Καλόσ, σ, ἅσ! ΣΟΣ"), ["καλός", "σ", "ἅς", "σος"])
        self.assertNotEqual(strict("λόγο"), strict("λόγος"))
        self.assertNotEqual(strict("λόγος"), strict("λογος"))

    def test_map_by_filename(self):
        rows = [{"id": "p", "path": "test/99.wav"}, {"id": "q", "path": "test/42.wav"}]
        items = [{"id": "old-42", "text": "a"}, {"id": "old-99", "text": "b"}]
        self.assertEqual(greek_by_file(rows, items), {"p": "b", "q": "a"})
        with self.assertRaises(ValueError):
            greek_by_file(rows, items[:1])

    def test_missing_data_is_not_silence(self):
        one = {"id": "a", "text": ""}
        self.assertEqual(transcripts([one]), {"a": ""})
        for rows in ([one, one], [{"id": "a", "text": "FAILED"}], [{"id": "a"}]):
            with self.assertRaises(ValueError):
                transcripts(rows)
        with self.assertRaises(ValueError):
            audit([{"id": "a", "seconds": 2}], {"v3": {"a": ""}, "blend": {"b": ""}}, "silent")

    def test_decode_errors_cannot_win_with_a_blank(self):
        for failure in ({"error": "broken"}, {"failed": True}, {"decoded_seconds": 0}):
            with self.assertRaises(ValueError):
                transcripts([{"id": "a", "text": "", **failure}])

    def test_failed_decodes_cannot_be_scored_even_with_text(self):
        for failure in ({"status": "failed"}, {"status": "incomplete"}, {"missing": True},
                        {"returncode": 1}, {"exit_code": -9}, {"text": " FAILED "}):
            with self.subTest(failure=failure), self.assertRaises(ValueError):
                transcripts([{"id": "a", "text": "ok", **failure}])
        for status in ("ok", "success"):
            result = transcripts([{"id": "a", "text": "", "status": status, "returncode": 0,
                                   "exit_code": 0, "decoded_seconds": 0.125}])
            self.assertEqual(result, {"a": ""})

    def test_invalid_duration_is_not_a_valid_decode(self):
        for seconds in (float("nan"), float("inf"), -1, True, None, "1"):
            with self.subTest(seconds=seconds), self.assertRaises(ValueError):
                transcripts([{"id": "a", "text": "", "decoded_seconds": seconds}])

    def test_blind_vote_breaks_ties_in_favour_of_release(self):
        self.assertEqual(medoid([["x"], ["y"]]), 0)
        self.assertEqual(medoid([["x"], ["y"], ["y"]]), 1)

    def test_reference_is_only_for_scoring(self):
        rows = [{"id": "a", "reference": "red green", "speaker": "one"},
                {"id": "b", "reference": "red", "speaker": "one"}]
        result = audit(rows, {"v3": {"a": "red", "b": "red"},
                              "blend": {"a": "red green", "b": "green"}}, "wer")
        self.assertEqual(result["groups"], 1)
        self.assertEqual(result["oracle"]["count"], 0)
        self.assertEqual(result["medoid"]["count"], 1)
        self.assertEqual(result["v3"]["count"], 1)
        self.assertEqual(result["v3_errors"]["deleted"]["count"], 1)

    def test_classify_conservatively(self):
        counts = error_counts(["λόγος", "two"], ["λόγο", "two", "word"])
        self.assertEqual(counts["sigma_dropped"], 1)
        self.assertEqual(counts["replaced"], 1)
        self.assertEqual(counts["inserted"], 1)
        self.assertEqual(counts["deleted"], 0)

    def test_excess_errors_use_the_same_take(self):
        rows = [{"id": "noise-x", "source_id": "x", "reference": "red green", "background": [{"text": "child"}]}]
        report = audit(rows, {"v3": {"noise-x": "red child"}}, "wer", quiet={"x": "red green"})
        self.assertEqual(report["noise_delta"]["replaced"]["delta"], 50)
        self.assertEqual(report["v3_errors"]["background_matches"]["count"], 1)
        self.assertEqual(report["v3_errors"]["quiet_matches"]["count"], 0)

    def test_duration_weighted(self):
        rows = [{"id": "a", "seconds": 1}, {"id": "b", "seconds": 59}]
        self.assertEqual(audit(rows, {"v3": {"a": "", "b": "one two"}}, "silent")["v3"]["value"], 2)
        for seconds in (0, float("nan"), float("inf")):
            with self.subTest(seconds=seconds), self.assertRaises(ValueError):
                audit([{"id": "a", "seconds": seconds}], {"v3": {"a": ""}}, "silent")

    def test_silent_single_groups_the_audible_voice(self):
        rows = [{"id": clip, "sentence": clip, "reference": "", "seconds": 1,
                 "background": [{"text": "same words"}]} for clip in ("a", "b")]
        result = audit(rows, {"v3": {"a": "", "b": "one"}}, "silent")
        self.assertEqual(result["groups"], 1)
        self.assertEqual(result["v3"]["ci"], [30, 30])
