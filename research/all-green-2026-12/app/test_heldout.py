"""Small fixtures for the deferred clean-enrollment replay. No microphone or model."""
import json
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import numpy as np

import heldout
from recordings import groups
from heldout import add_crowd, check_host


class FreshTests(unittest.TestCase):
    def test_collect_all_arms_before_enrollment_aware_scoring(self):
        events = []

        def replay(folder, binary, *, run):
            events.append(("replay", folder.name))

        def score(command, *, check, stdout):
            self.assertTrue(check)
            self.assertEqual(stdout, subprocess.PIPE)
            self.assertEqual(command[-1], "--enrollment-aware")
            events.append((command[1].name, command[2].name))
            return subprocess.CompletedProcess(command, 0, stdout=b"{}\n")

        with tempfile.TemporaryDirectory() as tmp, patch.object(heldout, "guard"), \
                patch.object(subprocess, "run", side_effect=score):
            root = Path(tmp)
            arms = ["quiet", "clean", "noisy"]
            for name in arms:
                (root / name).mkdir()
            heldout.collect_and_score(root, Path("unused"), replay)
            self.assertEqual(events, [("replay", name) for name in arms] +
                             [("margin.cjs", name) for name in arms] + [("paired.cjs", root.name)])
            self.assertEqual((root / "paired.json").read_bytes(), b"{}\n")

    def test_no_partial_output_or_replacement_on_failure(self):
        with tempfile.TemporaryDirectory() as tmp, patch.object(heldout, "guard"):
            root = Path(tmp)
            dest = root / "audit.json"
            failure = subprocess.CalledProcessError(1, ["node"])
            with patch.object(subprocess, "run", side_effect=failure):
                with self.assertRaises(subprocess.CalledProcessError):
                    heldout.score(root, "margin.cjs", dest)
                self.assertFalse(dest.exists())
            dest.write_bytes(b"existing")
            with patch.object(subprocess, "run", return_value=subprocess.CompletedProcess([], 0, b"{}")):
                with self.assertRaises(FileExistsError):
                    heldout.score(root, "margin.cjs", dest)
            self.assertEqual(dest.read_bytes(), b"existing")

    def test_require_two_owner_prompts_and_exclude_old_people(self):
        manifest = {}
        for lang in ["en", "ru"]:
            rows = []
            for i in range(18):
                # The fifth English speaker has only one short utterance.
                for j, seconds in enumerate([8, 4] if i == 4 else [8, 4, 5]):
                    rows.append(dict(language=lang, condition="clean", seconds=seconds,
                                     id=f"{i}-{j}", speaker=f"{lang}{i:02}"))
            manifest[lang + "_clean_test"] = rows
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "inputs.json").write_text(json.dumps(manifest))
            selected = list(groups(root, condition="clean", exclude={"ru00"}))
            names = [clips[0]["speaker"] for g in selected for clips in g]
            self.assertEqual(len(set(names)), 18)
            self.assertNotIn("ru00", names)
            self.assertNotIn("en04", [g[0][0]["speaker"] for g in selected])
            with self.assertRaises(ValueError):
                list(groups(root, condition="clean", exclude=set(names)))

    def test_same_level_and_continuous_across_a_pause(self):
        clean = np.array([0.25, 0, 0, -0.25], dtype=np.float32)
        mixed = add_crowd(clean, np.array([0.5, -0.5], dtype=np.float32))
        self.assertTrue(np.all(mixed[1:3]))
        ratio = np.linalg.norm(mixed - clean) / np.linalg.norm(clean)
        self.assertAlmostEqual(20 * np.log10(ratio), -12, places=4)
        self.assertTrue(np.all(clean[1:3] == 0))

    def test_resource_guard(self):
        check_host([15, 14, 14], False, 19)
        for args in [([16, 1, 1], False, 19), ([1]*3, True, 19), ([1]*3, False, 0)]:
            with self.assertRaises(SystemExit):
                check_host(*args)
