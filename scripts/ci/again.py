#!/usr/bin/env python3
"""Start the jobs again that GitHub dropped, though nothing was wrong with them.

GitHub ends a job that waited too long for a machine. It then says "cancelled",
though nobody cancelled it, and the whole run says "failure". Between 24 and 28
December 2026 that happened to 96 of 225 jobs on its Apple silicon Macs, and each
time somebody had to notice. again.yml calls this after every run of CI that
didn't succeed:

    again.py RUN_ID

Now and then a machine also hangs while it fetches the repository, until the job's
time is up. On 28 December that ended a whole run before its first test.

A job that ran and was red is a finding, and stays one: then nothing is started
again. Neither is a run whose branch has moved on.
"""

from __future__ import annotations

import json
import os
import subprocess
import sys

REPOSITORY = os.environ.get("GITHUB_REPOSITORY") or "mikwiseman/openramble"
# Waiting for a machine takes up to an hour or two each time. After five times
# somebody should look.
TRIES = 6
FINE = ("success", "skipped", "neutral")


def was_dropped(job: dict) -> bool:
    """No machine ever took it, or the machine never got the repository."""
    if job["conclusion"] != "cancelled":
        return False
    steps = job.get("steps") or []
    if not steps:
        return not job.get("runner_name")
    ended = next((step["name"] for step in steps if step["conclusion"] == "cancelled"), "")
    return ended.startswith("Run actions/checkout@")


def verdict(run: dict, jobs: list[dict], head: str | None) -> str | None:
    """Why the run is left alone, or nothing when it should start again."""
    if run["conclusion"] in FINE:
        return "it is green"
    if (run.get("head_repository") or {}).get("full_name") != REPOSITORY:
        return "it comes from a fork"
    if run["head_sha"] != head:
        return "its branch has moved on"
    red = [job["name"] for job in jobs if job["conclusion"] not in FINE and not was_dropped(job)]
    if red:
        return "a machine ran these and they weren't green: " + ", ".join(red)
    if not any(was_dropped(job) for job in jobs):
        return "no job of it was dropped"
    if run["run_attempt"] >= TRIES:
        return f"it was started {run['run_attempt']} times already"
    return None


def ask(*arguments: str) -> dict:
    answer = subprocess.run(["gh", "api", *arguments], check=True, capture_output=True, text=True)
    return json.loads(answer.stdout) if answer.stdout.strip() else {}


def main(run_id: str) -> int:
    run = ask(f"repos/{REPOSITORY}/actions/runs/{run_id}")
    jobs = ask(f"repos/{REPOSITORY}/actions/runs/{run_id}/jobs?per_page=100")["jobs"]
    try:
        head = ask(f"repos/{REPOSITORY}/git/ref/heads/{run['head_branch']}")["object"]["sha"]
    except subprocess.CalledProcessError:
        head = None  # the branch is gone
    reason = verdict(run, jobs, head)
    if reason:
        print(f"Left alone: {reason}.")
        return 0
    print("Starting again: " + ", ".join(job["name"] for job in jobs if was_dropped(job)))
    ask("-X", "POST", f"repos/{REPOSITORY}/actions/runs/{run_id}/rerun-failed-jobs")
    return 0


if __name__ == "__main__":
    if len(sys.argv) != 2 or not sys.argv[1].isdigit():
        print(__doc__, file=sys.stderr)
        sys.exit(2)
    sys.exit(main(sys.argv[1]))
