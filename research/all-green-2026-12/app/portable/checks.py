"""Tiny tests. No compiler, model execution, replay or third-party modules."""
import hashlib
import json
from pathlib import Path
import tempfile
import unittest

import prepare


class Checks(unittest.TestCase):
    def test_bad_bytes_even_at_correct_length(self):
        with tempfile.TemporaryDirectory() as root:
            data = Path(root) / "data"
            expected = hashlib.sha256(b"1234").hexdigest()
            data.write_bytes(b"1234")
            self.assertEqual(prepare.checked(data, expected, 4), b"1234")
            data.write_bytes(b"1235")
            with self.assertRaises(ValueError):
                prepare.checked(data, expected, 4)
            with self.assertRaises(ValueError):
                prepare.checked(data, expected, 3)

    def test_unseen_inputs_refused(self):
        with tempfile.TemporaryDirectory() as root:
            (Path(root) / "plan.json").write_text("{}")
            with self.assertRaisesRegex(ValueError, "digest"):
                prepare.pilot(Path(root))

    def test_layout(self):
        layout = list(prepare.blocks())
        self.assertEqual(len(layout), 117)
        self.assertEqual(64 + sum(64 + ((size + 63) // 64) * 64
                                  for _, size in layout), 7243904)
        self.assertEqual(layout[0:3], [(2, 1024), (3, 1310720), (2, 1024)])
        self.assertIn((2, 8192), layout)  # first downsampling projection is dense
        self.assertEqual(layout[-3:], [(3, 589824), (2, 1024), (2, 1024)])

    def test_mixed_section_is_not_an_owner_control(self):
        turns = [("a", 0, 400), ("b", 410, 820)]
        self.assertEqual(prepare.label(turns, [20, 410]), "a")
        self.assertEqual(prepare.label(turns, [401, 710]), "b")
        self.assertIsNone(prepare.label(turns, [130, 500]))
        self.assertIsNone(prepare.label(turns, [400, 410]))

    def test_missing_score_does_not_count_as_rejection(self):
        with self.assertRaises(ValueError):
            prepare.reference({"keep": True, "reason": "similarityUnavailable"})
        with self.assertRaises(ValueError):
            prepare.reference({"keep": False, "whole": 0.1, "best": float("nan")})
        self.assertEqual(prepare.reference({"keep": True, "whole": 0.1, "best": 0.25,
                                            "text": "unused"}), [0.1, 0.25, True])

    def test_tone_control(self):
        seconds, db, ratio = prepare.tone_control()
        self.assertAlmostEqual(seconds, 12.0)
        self.assertGreater(db, -48)
        self.assertGreater(ratio, 4)

    def test_isolated_kit_has_no_raw_metadata_or_transcripts(self):
        with tempfile.TemporaryDirectory(dir="/tmp") as tmp:
            root = Path(tmp)
            dest = root / "kit"
            samples = b"\x00" * 4
            case = dict(query="take-000", enroll=[["g0a-0"]])
            hashes = {}
            for name in ("take-000", "g0a-0"):
                (root / (name + ".f32")).write_bytes(samples)
                hashes[name] = hashlib.sha256(samples).hexdigest()
            prepare.stage(dest, root, b"synthetic", case, hashes)
            self.assertEqual(json.loads((dest / "case.json").read_bytes()), case)
            self.assertEqual(dest.stat().st_mode & 0o777, 0o700)
            for name in prepare.FROZEN:
                self.assertFalse((dest / name).exists())
            for row in (dest / "SHA256SUMS").read_text().splitlines():
                digest, name = row.split("  ")
                prepare.checked(dest / name, digest)
            with self.assertRaises(FileExistsError):
                prepare.stage(dest, root, b"", case, hashes)


if __name__ == "__main__":
    unittest.main()
