import importlib.util
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / "ci/again.py"
spec = importlib.util.spec_from_file_location("again", SCRIPT)
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)


def job(name, conclusion, machine="GitHub Actions 7", steps=3):
    return {"name": name, "conclusion": conclusion, "runner_name": machine, "steps": [{}] * steps}


GREEN = job("Android app", "success")
DROPPED = job("iPhone app", "cancelled", machine="", steps=0)


class Again(unittest.TestCase):
    def verdict(self, *jobs, head="abc", **run):
        whole = {
            "conclusion": "failure", "head_sha": "abc", "run_attempt": 1,
            "head_repository": {"full_name": module.REPOSITORY},
        }
        return module.verdict(whole | run, list(jobs), head)

    def test_a_dropped_job_starts_again(self):
        self.assertIsNone(self.verdict(GREEN, DROPPED, job("Web", "skipped")))
        self.assertIsNone(self.verdict(GREEN, DROPPED, conclusion="cancelled"))

    def test_a_red_job_is_a_finding(self):
        self.assertIn("Package tests", self.verdict(DROPPED, job("Package tests", "failure")))

    def test_a_job_that_its_time_limit_ended_is_a_finding(self):
        self.assertIn("Package tests", self.verdict(DROPPED, job("Package tests", "cancelled")))

    def test_nobody_brings_back_what_a_newer_push_replaced(self):
        self.assertIn("moved on", self.verdict(GREEN, DROPPED, head="def", conclusion="cancelled"))
        self.assertIn("moved on", self.verdict(GREEN, DROPPED, head=None))

    def test_a_fork_starts_nothing(self):
        self.assertIn("fork", self.verdict(DROPPED, head_repository={"full_name": "someone/openramble"}))
        self.assertIn("fork", self.verdict(DROPPED, head_repository=None))

    def test_it_ends(self):
        self.assertIsNone(self.verdict(DROPPED, run_attempt=module.TRIES - 1))
        self.assertIn("6 times", self.verdict(DROPPED, run_attempt=module.TRIES))


if __name__ == "__main__":
    unittest.main()
