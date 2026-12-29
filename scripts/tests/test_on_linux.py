"""What scripts/test-on-linux.py decides by itself: whether two recordings of the text steps are the same."""

import importlib.util
import tempfile
import unittest
from pathlib import Path
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("test_on_linux", ROOT / "scripts/test-on-linux.py")
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)

# Stands in for the Swift program: writes what the file beside it says.
WRITES = """#!/bin/sh
cp "$(dirname "$0")/said.json" "$2"
"""


class Fixtures(unittest.TestCase):
    def test_only_the_last_digit_may_differ(self):
        self.assertTrue(module.same({"a": [28.132449320931066, 1]}, {"a": [28.132449320931073, 1]}))
        self.assertTrue(module.same([0.0, 1], [0, 1.0]))
        for one, other in (([28.13244], [28.13245]), ({"a": 1}, {"a": 1, "b": 2}), ([1, 2], [1]), ("5", 5), (True, 1), ([1], [None])):
            self.assertFalse(module.same(one, other), (one, other))
            self.assertFalse(module.same(other, one), (other, one))

    def changed(self, now: str, keep: bool) -> tuple[list, str]:
        with tempfile.TemporaryDirectory() as folder:
            place = Path(folder)
            text, built = place / "core/conformance/fixtures/text", place / "copy/.build/debug"
            text.mkdir(parents=True), built.mkdir(parents=True)
            (place / "core/conformance/corpus-text.json").write_text("[]")
            (text / "pipeline.json").write_text('["ten"]')
            (built / "GenerateFixtures").write_text(WRITES)
            (built / "GenerateFixtures").chmod(0o755)
            (built / "said.json").write_text(now)
            with mock.patch.object(module, "ROOT", place), mock.patch.object(module, "COPY", place / "copy"):
                return module.fixtures(keep), (text / "pipeline.json").read_text()

    def test_what_changed_is_named_and_written_only_when_asked(self):
        self.assertEqual(self.changed('["ten"]\n', keep=True), ([], '["ten"]'))
        self.assertEqual(self.changed('["10"]', keep=False), (["fixtures/text/pipeline.json"], '["ten"]'))
        self.assertEqual(self.changed('["10"]', keep=True), (["fixtures/text/pipeline.json"], '["10"]'))


if __name__ == "__main__":
    unittest.main()
