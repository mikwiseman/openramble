"""What Google Play is told about a new version, without asking Google."""
import argparse
import importlib.util
from pathlib import Path
import unittest

SPEC = importlib.util.spec_from_file_location("play_publish", Path(__file__).resolve().parents[1] / "play-publish.py")
play = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(play)


class StagedStartTests(unittest.TestCase):
    def test_a_version_goes_to_everyone_unless_told_otherwise(self):
        release = play.new_release("1.2.0", 7, "Notes", draft=False, fraction=None)
        self.assertEqual(release["status"], "completed")
        self.assertNotIn("userFraction", release)
        self.assertEqual((release["name"], release["versionCodes"]), ("1.2.0 (7)", ["7"]))

    def test_a_part_of_the_people_first(self):
        release = play.new_release("1.2.0", 7, "Notes", draft=False, fraction=0.2)
        self.assertEqual((release["status"], release["userFraction"]), ("inProgress", 0.2))

    def test_a_draft_reaches_nobody(self):
        release = play.new_release("1.2.0", 7, "Notes", draft=True, fraction=0.2)
        self.assertEqual(release["status"], "draft")
        self.assertNotIn("userFraction", release)

    def test_all_and_nobody_are_no_part(self):
        for text in ("0", "1", "20"):
            with self.assertRaises(argparse.ArgumentTypeError):
                play.fraction_of_people(text)

    def test_the_end_of_a_staged_start_keeps_its_name_and_notes(self):
        started = play.new_release("1.2.0", 7, "Notes", draft=False, fraction=0.2)
        before = {"name": "1.1.0 (6)", "versionCodes": ["6"], "status": "completed"}
        self.assertEqual(
            play.for_everyone([started, before]), play.new_release("1.2.0", 7, "Notes", draft=False, fraction=None)
        )

    def test_nothing_goes_to_everyone_without_a_staged_start(self):
        with self.assertRaises(SystemExit):
            play.for_everyone([{"versionCodes": ["6"], "status": "completed"}])


if __name__ == "__main__":
    unittest.main()
