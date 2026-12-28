"""Runs built Swift tests side by side, class by class.

Every group has a program and a temporary folder of its own, so what crashes or
hangs costs its group and nothing else.
"""

from __future__ import annotations

import os
import queue
import re
import shutil
import subprocess
import sys
import tempfile
import threading
import time
from pathlib import Path
from typing import NamedTuple

# A Mac writes -[Tests.Class test], Linux Class.test.
ENDED = re.compile(r"Test Case '(?:-\[(?:\w+\.)?)?(\w+)[ .](\w+)\]?' (passed|failed|skipped)")
LISTED = re.compile(r"(\w+)\.(\w+)/(\w+)")


class Group(NamedTuple):
    module: str
    tests: list[str]  # Class/test
    command: list[str]
    folder: Path


def listed(said: str) -> dict[str, dict[str, list[str]]]:
    """What `swift test list` names: the tests by module and class. Those of Swift Testing end with brackets."""
    modules: dict[str, dict[str, list[str]]] = {}
    for line in said.splitlines():
        if found := LISTED.fullmatch(line.strip()):
            modules.setdefault(found[1], {}).setdefault(found[2], []).append(f"{found[2]}/{found[3]}")
    return modules


def run(groups: list[Group], workers: int, limit: float, ended) -> dict[str, str]:
    """How every test ended, by Module.Class/test. `ended` gets each group with its output, one at a time."""
    waiting: queue.SimpleQueue[Group] = queue.SimpleQueue()
    # The big ones first, so that none of them is left for the end.
    for group in sorted(groups, key=lambda group: -len(group.tests)):
        waiting.put(group)
    results: dict[str, str] = {}
    turn = threading.Lock()

    def work() -> None:
        while True:
            try:
                group = waiting.get_nowait()
            except queue.Empty:
                return
            begun = time.monotonic()
            own = tempfile.mkdtemp()
            ran = subprocess.run(
                [sys.executable, str(Path(__file__).with_name("watch-tests.py")), str(limit), *group.command],
                cwd=group.folder, env={**os.environ, "TMPDIR": own + "/"},
                stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors="replace",
            )
            shutil.rmtree(own, ignore_errors=True)
            ends = {f"{name}/{test}": end for name, test, end in ENDED.findall(ran.stdout)}
            if ran.returncode and set(ends) >= set(group.tests) and "failed" not in ends.values():
                ends = dict.fromkeys(group.tests, "crashed at the end")
            with turn:
                results.update({f"{group.module}.{test}": ends.get(test, "never ended") for test in group.tests})
                ended(group, ran.stdout, time.monotonic() - begun)

    threads = [threading.Thread(target=work) for _ in range(min(workers, len(groups)))]
    for thread in threads:
        thread.start()
    for thread in threads:
        thread.join()
    return results
