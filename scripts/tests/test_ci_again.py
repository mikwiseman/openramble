import importlib.util
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / "ci/again.py"
spec = importlib.util.spec_from_file_location("again", SCRIPT)
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)


FETCH = "Run actions/checkout@fbc6f3992d24b796d5a048ff273f7fcc4a7b6c09"


def job(name, conclusion, machine="GitHub Actions 7", steps=("Set up job", FETCH, "Test"), ended="Test"):
    """`ended` is the step at which it stopped."""
    done = [{"name": step, "conclusion": conclusion if step == ended else "success"} for step in steps]
    return {"name": name, "conclusion": conclusion, "runner_name": machine, "steps": done}


GREEN = job("Android app", "success")
DROPPED = job("iPhone app", "cancelled", machine="", steps=())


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

    def test_a_machine_that_never_got_the_repository_is_no_finding(self):
        hung = job("Changed areas", "cancelled", ended=FETCH)
        self.assertIsNone(self.verdict(hung, job("Package tests", "skipped"), conclusion="cancelled"))
        self.assertIn("moved on", self.verdict(hung, head="def", conclusion="cancelled"))
        self.assertIn("Changed areas", self.verdict(job("Changed areas", "failure", ended=FETCH)))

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
