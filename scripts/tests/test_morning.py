"""scripts/ci/morning.py: which tests a red log names, and how the list reads."""

import importlib.util
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("morning", ROOT / "scripts/ci/morning.py")
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)

AT = "2026-12-29T02:51:07.1234567Z "


def log(*lines):
    return "\ufeff" + "\n".join(AT + line for line in lines)


class Logs(unittest.TestCase):
    def test_every_kind_of_test_is_found(self):
        for line, name in {
            "Test Case '-[OpenRambleTests.CafeTests testAWordStays]' failed (0.1 seconds).": "CafeTests/testAWordStays",
            "  failed: CafeTests.testAWordStays": "CafeTests/testAWordStays",
            "test plan::tests::cuts_in_a_pause ... FAILED": "plan::tests::cuts_in_a_pause",
            "FAIL: test_one (scripts.tests.test_early.TheWay)": "test_one/scripts.tests.test_early.TheWay",
            "\x1b[31m✘ Test aGameEnds() failed after 0.1 seconds with 1 issue.": "aGameEnds",
            "LiveSegmentStreamTest > aPhraseStays FAILED": "LiveSegmentStreamTest/aPhraseStays",
            "\t  7 - test_lips (Failed)": "test_lips",
            "✖ the list scrolls (12.5ms)": "the list scrolls",
        }.items():
            self.assertEqual(module.tests_in(log("before", line, "after")), [name], line)

    def test_what_was_green_alone_is_not_red(self):
        once = "Test Case '-[OpenRambleTests.CafeTests testAWordStays]' failed (0.1 seconds)."
        again = "Test Case '-[OpenRambleTests.CafeTests testAnotherOne]' failed (0.1 seconds)."
        self.assertEqual(module.tests_in(log(once, again, "  red again: OpenRambleTests.CafeTests/testAnotherOne")),
                         ["OpenRambleTests.CafeTests/testAnotherOne"])

    def test_a_job_that_did_not_compile_says_why(self):
        said = module.errors_in(log(
            "/Users/runner/work/openramble/openramble/Packages/A/B.swift:3:4: error: no such thing",
            "/Users/runner/work/openramble/openramble/Packages/A/B.swift:3:4: error: no such thing",
            "Failed to read a library: Error Domain=NSCocoaErrorDomain", "##[error]Process completed with exit code 1."))
        self.assertEqual(said, ["Packages/A/B.swift:3:4: error: no such thing"])


class TheList(unittest.TestCase):
    def job(self, name, conclusion, **more):
        return {"id": name, "name": name, "conclusion": conclusion, "status": "completed", "html_url": f"https://x/{name}",
                "runner_name": "Mac", "steps": [{"name": "Build", "conclusion": conclusion}], **more}

    def test_it_names_the_test_and_its_last_change(self):
        logs = {"Mac": log("Test Case '-[A.CafeTests testX]' failed (0.1 seconds)."), "Web": log("##[error]no browser")}
        said = module.listed([
            self.job("Android", "success"), self.job("Mac", "failure"), self.job("Web", "failure"),
            self.job("iPhone", "cancelled", runner_name=None), self.job("Red this morning", None, status="in_progress"),
        ], logs.get, lambda test: "A word stays (#12)")
        self.assertEqual(said, "\n".join([
            "1 red tests, 1 other red jobs, 1 without a machine.", "",
            "- [Mac](https://x/Mac)", "  - `CafeTests/testX`, last changed by “A word stays (#12)”",
            "- [Web](https://x/Web), Build", "  - `no browser`",
            "- [iPhone](https://x/iPhone): no machine was free"]))

    def test_nothing_is_red(self):
        self.assertEqual(module.listed([self.job("Mac", "success"), self.job("Web", "skipped")], None), "Nothing is red.")



if __name__ == "__main__":
    unittest.main()
