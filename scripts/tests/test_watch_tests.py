import importlib.util
import io
import sys
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / "ci/watch-tests.py"
spec = importlib.util.spec_from_file_location("watch_tests", SCRIPT)
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)


def run(limit, *lines, code=0):
    program = "import sys, time\n" + "\n".join(lines) + f"\nsys.exit({code})"
    out = io.StringIO()
    return module.watch(limit, [sys.executable, "-u", "-c", program], out), out.getvalue()


class WatchTests(unittest.TestCase):
    def test_what_ends_in_time_keeps_its_output_and_code(self):
        code, out = run(5, "print(\"Test Case '-[A.B testOne]' started.\")", "print(\"Test Case '-[A.B testOne]' failed (0.1 seconds).\")", code=1)
        self.assertEqual(code, 1)
        self.assertIn("failed (0.1", out)

    def test_the_hanging_one_is_named(self):
        code, out = run(
            0.4,
            "print(\"Test Case 'B.testOne' started at 1\")", "print(\"Test Case 'B.testOne' passed (0.0 seconds)\")",
            "print(\"Test Case 'B.testTwo' started at 2\")", "time.sleep(30)",
        )
        self.assertEqual(code, 124)
        self.assertIn("is ended: B.testTwo\n", out)

    def test_building_for_long_is_no_hanging_test(self):
        code, out = run(0.3, "time.sleep(0.8)", "print(\"Test Case 'B.testOne' started at 1\")", "print(\"Test Case 'B.testOne' passed (0.0 seconds)\")", "time.sleep(0.8)")
        self.assertEqual(code, 0)
        self.assertNotIn("error:", out)


if __name__ == "__main__":
    unittest.main()
