#!/usr/bin/env python3
"""One list of what a run of CI found red, for the thread that changed it last.

    morning.py RUN_ID      as Markdown; the nightly run shows it on its own page

Everything but the core runs at night, on the newest commit of main, and stops no
version. So nobody meets a red test by accident any more: it has to be read here. A
name stands beside the last change of the file it is in, which is often the reason
and never the proof.
"""

from __future__ import annotations

import json
import os
import re
import subprocess
import sys
from collections import Counter
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
REPOSITORY = os.environ.get("GITHUB_REPOSITORY") or "mikwiseman/openramble"
FINE = ("success", "skipped", "neutral", None)
SHOWN = 40

STAMP = re.compile(r"(?m)^\ufeff?\d{4}-\d\d-\d\dT[\d:.]+Z ")
COLOUR = re.compile(r"\x1b\[[0-9;]*m")
# How each kind of test says that it is red. The first that finds something in a job counts, so the
# tests that were red twice go before those that were red once and green alone.
SWIFT = r"(?:-\[)?(?:\w+\.)?(\w+Tests)[ ./](test\w+)\]?"
SAYS = (
    re.compile(r"(?m)^ +(?:failed|never ended|crashed at the end): " + SWIFT + "$"),
    re.compile(r"(?m)^ +red at first: " + SWIFT + r" \((?:never ended|crashed at the end)\)$"),
    re.compile(r"(?m)^Test Case '" + SWIFT + "' failed"),
    re.compile(r"(?m)^test ([\w:]+)()(?: - should panic)? \.\.\. FAILED$"),
    re.compile(r"(?m)^(?:FAIL|ERROR): (\w+) \(([\w.]+)\)$"),
    re.compile(r"(?m)^✘ Test \"?(.+?)\"?()(?:\(\))? (?:failed|recorded)"),
    re.compile(r"(?m)^\s+\d+ - (\w+)() \((?:Failed|Timeout|SEGFAULT|Subprocess aborted|Not Run)\)$"),
    re.compile(r"(?m)^✖ (.+?)() \(\d[\d.]*ms\)$"),
    re.compile(r"(?m)^(\w+(?:\.\w+)*) > (\w+)(?:\(\))? FAILED$"),
)
AGAIN = re.compile(r"(?m)^ +red again: (.+)$")


def tests_in(log: str) -> list[str]:
    log = COLOUR.sub("", STAMP.sub("", log.replace("\r\n", "\n")))
    if again := AGAIN.findall(log):
        return sorted({one.strip() for line in again for one in line.split(", ")})
    for says in SAYS:
        if found := says.findall(log):
            return sorted({"/".join(filter(None, one)) for one in found})
    return []


def errors_in(log: str) -> list[str]:
    log = COLOUR.sub("", STAMP.sub("", log.replace("\r\n", "\n")))
    said = []
    for line in log.splitlines():
        if re.search(r"(?:^|: )error(?:\[\w+\])?:|##\[error\]", line) and "Process completed" not in line:
            line = re.sub(r"\S*/openramble/openramble/", "", line).replace("##[error]", "")
            said.append(line.strip())
    return list(dict.fromkeys(said))[:3]


def last_change(test: str) -> str:
    """The last commit of the file with this test, by what git knows here."""
    def git(*words: str) -> str:
        return subprocess.run(["git", *words], cwd=ROOT, capture_output=True, text=True).stdout.strip()
    name = re.split(r"::|/", test)[-1]
    files = git("grep", "-lwF", name, "--", "*.swift", "*.rs", "*.py", "*.kt", "*.mjs", "*.c").splitlines()
    return git("log", "-1", "--format=%s", "--", files[0]) if files else ""


def ask(path: str, text: bool = False):
    answer = subprocess.run(["gh", "api", path], capture_output=True, text=True, errors="replace")
    if answer.returncode:
        if text:
            return ""
        raise SystemExit(f"GitHub did not answer {path}: {answer.stderr.strip()}")
    return answer.stdout if text else json.loads(answer.stdout)


def listed(jobs: list[dict], log_of, changed_by=last_change) -> str:
    red = [job for job in jobs if job["conclusion"] not in FINE and job["status"] == "completed"]
    if not red:
        return "Nothing is red."
    lines, count = [], Counter()
    for job in red:
        title = f"[{job['name']}]({job['html_url']})"
        if job["conclusion"] == "cancelled" and not job.get("runner_name"):
            count["without a machine"] += 1
            lines.append(f"- {title}: no machine was free")
            continue
        log = log_of(job["id"])
        tests = tests_in(log)
        count["red tests"] += len(tests)
        if not tests:
            count["other red jobs"] += 1
            step = next((step["name"] for step in job.get("steps") or [] if step["conclusion"] not in FINE), "")
            lines.append(f"- {title}, {step or job['conclusion']}" + "".join(f"\n  - `{line[:200]}`" for line in errors_in(log)))
            continue
        lines.append(f"- {title}")
        for test in tests[:SHOWN]:
            change = changed_by(test)
            lines.append(f"  - `{test}`" + (f", last changed by “{change}”" if change else ""))
        if len(tests) > SHOWN:
            lines.append(f"  - and {len(tests) - SHOWN} more")
    return "\n".join([", ".join(f"{number} {what}" for what, number in count.items() if number) + ".", "", *lines])


def main(arguments: list[str]) -> int:
    if len(arguments) != 1 or not arguments[0].isdigit():
        print(__doc__, file=sys.stderr)
        return 2
    run = f"repos/{REPOSITORY}/actions/runs/{arguments[0]}"
    jobs, page = [], 1
    while more := ask(f"{run}/jobs?per_page=100&page={page}")["jobs"]:
        jobs, page = jobs + more, page + 1
    print(listed(jobs, lambda job: ask(f"repos/{REPOSITORY}/actions/jobs/{job}/logs", text=True)))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
