import contextlib
import importlib.util
import io
import os
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

SCRIPT = Path(__file__).resolve().parents[1] / "ci/mac-tests.py"
sys.path.insert(0, str(SCRIPT.parent))
spec = importlib.util.spec_from_file_location("mac_tests", SCRIPT)
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)

SWIFT = """#!/bin/sh
case "$*" in
  "build --show-bin-path") echo "$PWD/products" ;;
  "test list --skip-build") cat listed ;;
  "test --skip-build --disable-xctest") echo "Test run with 2 tests in 1 suite passed" ;;
  *) exit 9 ;;
esac
"""
XCRUN = """#!/bin/sh
case "$1" in --find) echo "$TOOLS/xctest" ;; *) echo /platform ;; esac
"""
XCODEBUILD = """#!/usr/bin/env python3
import json, os, sys
from pathlib import Path
if "-showBuildSettings" in sys.argv:
    print(f"    BUILD_DIR = /elsewhere\\n    BUILT_PRODUCTS_DIR = {os.getcwd()}/products")
else:
    names = [{"identifier": one.replace(".", "/") + "()"} for one in Path("listed").read_text().split()]
    out = sys.argv[sys.argv.index("-test-enumeration-output-path") + 1]
    Path(out).write_text(json.dumps({"errors": [], "values": [{"disabledTests": [], "enabledTests": names}]}))
"""
# Runs what -XCTest names. A test's name says how it ends, `Once` only the first time.
XCTEST = """#!/usr/bin/env python3
import os, sys
from pathlib import Path
assert os.environ["TMPDIR"] != "/tmp/" and not os.listdir(os.environ["TMPDIR"])
assert os.environ["DYLD_FRAMEWORK_PATH"].startswith("/platform/Developer/Library/Frameworks:")
Path("started").open("a").write(sys.argv[2] + "\\n")
listed = Path("listed").read_text().split()
for one in sys.argv[2].split(","):
    for test in [test for test in listed if test == one or test.startswith(one + "/")]:
        name = test.replace("/", " ")
        print(f"Test Case '-[{name}]' started.", flush=True)
        seen = Path(name.replace(" ", "-"))
        if "Crash" in test:
            os._exit(5)
        red = "Red" in test or "Once" in test and not seen.exists()
        seen.touch()
        print(f"Test Case '-[{name}]' {'failed' if red else 'skipped' if 'Skip' in test else 'passed'} (0.001 seconds).")
"""


class MacTests(unittest.TestCase):
    def run_tests(self, *listed: str, of: str = "One", in_order: bool = False, core: set = None) -> tuple[int, str, list[str]]:
        with tempfile.TemporaryDirectory() as folder:
            tools, package = Path(folder) / "tools", Path(folder) / ("apps/macos" if of == "app" else "Packages/One")
            tools.mkdir()
            for bundle in {"Tests", *(test.split(".")[0] for test in listed)}:
                (package / f"products/{bundle}.xctest").mkdir(parents=True)
            (package / "listed").write_text("\n".join([*listed, *(["OneTests.Newer/works()"] if of == "One" else [])]) + "\n")
            for name, text in (("swift", SWIFT), ("xcrun", XCRUN), ("xctest", XCTEST), ("xcodebuild", XCODEBUILD)):
                (tools / name).write_text(text)
                (tools / name).chmod(0o755)
            out = io.StringIO()
            around = {"PATH": f"{tools}:{os.environ['PATH']}", "TOOLS": str(tools)}
            with mock.patch.dict(os.environ, around), mock.patch.object(module, "ROOT", Path(folder)), \
                    mock.patch.object(module.side_by_side, "core", return_value=core), contextlib.redirect_stdout(out):
                code = module.main([of] if core is None else ["--core", of])
            started = package / "started"
            names = started.read_text().split() if started.exists() else []
            return code, out.getvalue(), names if in_order else sorted(names)

    def test_every_class_has_a_program_of_its_own_and_every_test_counts(self):
        code, out, started = self.run_tests("OneTests.A/testX", "OneTests.A/testSkip", "OneTests.B/testY")
        self.assertEqual(code, 0, out)
        self.assertEqual(started, ["OneTests.A", "OneTests.B"])
        self.assertIn("One: Executed 3 tests, with 1 tests skipped and 0 failures", out)
        self.assertIn("Test run with 2 tests", out)

    def test_what_runs_only_by_name_stays_out(self):
        code, out, started = self.run_tests("OneTests.A/testX", "OneTests.Fuzz100k/testRed")
        self.assertEqual(code, 0, out)
        self.assertEqual(started, ["OneTests.A"])
        self.assertIn("One: Executed 1 tests, with 0 tests skipped and 0 failures", out)

    def test_the_core_is_nothing_but_the_classes_it_names(self):
        code, out, started = self.run_tests(
            "OneTests.A/testX", "OneTests.B/testRed", "DictationEndToEndTests.C/testRed", core={"A", "Elsewhere"})
        self.assertEqual(code, 0, out)
        self.assertEqual(started, ["OneTests.A"])
        self.assertIn("One: Executed 1 tests, with 0 tests skipped and 0 failures", out)
        self.assertNotIn("Test run with", out)

    def test_an_app_without_its_core_is_red(self):
        code, out, _ = self.run_tests("AppTests.B/testX", of="app", core={"A"})
        self.assertEqual(code, 1, out)

    def test_a_long_class_is_run_test_by_test_and_first(self):
        listed = [f"AppTests.A/test{n}" for n in range(3)] + ["AppTests.WindowPicturesTests/testX", "AppTests.WindowPicturesTests/testY"]
        with mock.patch.object(module, "WORKERS", 1):
            code, out, started = self.run_tests(*listed, of="app", in_order=True)
        self.assertEqual(code, 0, out)
        self.assertEqual(started, ["AppTests.WindowPicturesTests/testX", "AppTests.WindowPicturesTests/testY", "AppTests.A"])
        self.assertIn("The app: Executed 5 tests, with 0 tests skipped and 0 failures", out)

    def test_the_app(self):
        code, out, started = self.run_tests("AppTests.A/testX", "AppTests.B/testSkip", of="app")
        self.assertEqual(code, 0, out)
        self.assertEqual(started, ["AppTests.A", "AppTests.B"])
        self.assertIn("The app: Executed 2 tests, with 1 tests skipped and 0 failures", out)

    def test_an_app_without_tests_is_red(self):
        code, out, _ = self.run_tests(of="app")
        self.assertEqual(code, 1, out)

    def test_classes_with_the_real_voice_follow_each_other(self):
        code, out, started = self.run_tests("DictationEndToEndTests.A/testX", "DictationEndToEndTests.B/testY")
        self.assertEqual(code, 0, out)
        self.assertEqual(started, ["DictationEndToEndTests.A,DictationEndToEndTests.B"])

    def test_a_red_one_gets_one_more_try_alone(self):
        code, out, started = self.run_tests("OneTests.A/testOnce", "OneTests.A/testX")
        self.assertEqual(code, 0, out)
        self.assertEqual(started, ["OneTests.A", "OneTests.A/testOnce"])
        self.assertIn("red at first: OneTests.A/testOnce (failed)", out)

    def test_red_twice_is_red(self):
        code, out, _ = self.run_tests("OneTests.A/testRed", "OneTests.B/testX")
        self.assertEqual(code, 1)
        self.assertIn("red again: OneTests.A/testRed", out)
        self.assertIn("One: Executed 2 tests, with 0 tests skipped and 1 failures", out)

    def test_a_crash_is_red_at_once(self):
        code, out, started = self.run_tests("OneTests.A/testCrash", "OneTests.A/testX", "OneTests.B/testY")
        self.assertEqual(code, 1)
        self.assertEqual(started, ["OneTests.A", "OneTests.B"])
        self.assertIn("red at first: OneTests.A/testX (never ended)", out)

    def test_six_red_ones_are_no_accident(self):
        code, out, started = self.run_tests(*(f"OneTests.A/testOnce{n}" for n in range(6)))
        self.assertEqual(code, 1, out)
        self.assertEqual(started, ["OneTests.A"])


if __name__ == "__main__":
    unittest.main()
