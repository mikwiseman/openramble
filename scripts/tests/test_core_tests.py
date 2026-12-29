"""scripts/ci/core-tests.txt: what holds a version back. A renamed class would leave it in silence."""

import re
import sys
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts/ci"))
import side_by_side  # noqa: E402

LIST = (ROOT / "scripts/ci/core-tests.txt").read_text()


def tests() -> dict[str, str]:
    """Every file of tests that a Mac runs for the app, with its text."""
    return {str(path.relative_to(ROOT)): path.read_text(errors="ignore")
            for folder in ("Packages/DictationCore/Tests", "Packages/LocalASR/Tests", "apps/macos/OpenRambleTests")
            for path in (ROOT / folder).rglob("*.swift")}


class CoreTests(unittest.TestCase):
    def test_every_class_it_names_exists(self):
        classes = set(re.findall(r"\bclass (\w+)\s*:", "\n".join(tests().values())))
        self.assertEqual(sorted(side_by_side.core() - classes), [], "renamed or gone: say so in scripts/ci/core-tests.txt")

    def test_every_group_says_what_it_protects(self):
        groups = re.findall(r"(?ms)^\[(.+?)\]\n(.*?)(?=^\[|\Z)", LIST)
        self.assertGreaterEqual(len(groups), 7)
        for name, group in groups:
            self.assertTrue(group.startswith("# "), name)
            lines = [line for line in group.splitlines() if line and not line.startswith("#")]
            self.assertEqual(lines, sorted(set(lines)), name)

    def test_nothing_that_only_draws_holds_a_version_back(self):
        self.assertFalse(side_by_side.core() & side_by_side.ONE_BY_ONE)

    def test_what_needs_the_real_voice_or_an_unpublished_file_is_run_before_a_version(self):
        readers = {path: text for path, text in tests().items()
                   if "OreKeeper.bundledModelURL" in text or "/DictationEndToEndTests/" in path or '"WAI_MODELS_ROOT"' in text}
        self.assertGreater(len(readers), 5)
        for path, text in readers.items():
            # Only what `check.sh voice` builds.
            self.assertIn("Packages/LocalASR/Tests", path)
            self.assertLessEqual(set(re.findall(r"\bclass (\w+Tests)\s*:", text)), side_by_side.core(), path)


if __name__ == "__main__":
    unittest.main()
