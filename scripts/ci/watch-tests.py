#!/usr/bin/env python3
"""Run a test command and name the test that hangs.

    watch-tests.py SECONDS COMMAND...

`swift test` waits for ever when a test does, and the job's own limit then ends
everything without a word about which one it was. This passes the output on as it
comes. When one test has run for SECONDS, it says so, shows where on a Mac the
test program stands, and ends it with code 124.
"""

from __future__ import annotations

import os
import re
import shutil
import signal
import subprocess
import sys
import threading
import time

# XCTest on a Mac writes -[Tests.Class test], elsewhere Class.test.
STARTED = re.compile(r"Test Case '(?:-\[)?(.+?)\]?' started")
ENDED = re.compile(r"Test Case '(?:-\[)?(.+?)\]?' (?:passed|failed|skipped)")


def children(pid: int) -> list[int]:
    listed = subprocess.run(["pgrep", "-P", str(pid)], capture_output=True, text=True).stdout
    found = []
    for child in map(int, listed.split()):
        found += [child, *children(child)]
    return found


def watch(limit: float, command: list[str], out=sys.stdout) -> int:
    program = subprocess.Popen(
        command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
        text=True, errors="replace", bufsize=1, start_new_session=True,
    )
    running: dict[str, float] = {}
    hung: list[str] = []
    over = threading.Event()

    def look() -> None:
        while not over.wait(min(1.0, limit / 4)):
            late = [test for test, since in list(running.items()) if time.monotonic() - since > limit]
            if not late:
                continue
            hung.extend(late)
            out.write(f"\nerror: this test has been running for {limit:g} seconds and is ended: {', '.join(late)}\n")
            if shutil.which("sample"):
                for pid in children(program.pid)[-1:]:
                    shown = subprocess.run(["sample", str(pid), "2"], capture_output=True, text=True).stdout
                    out.write(shown[:20_000])
            out.flush()
            os.killpg(program.pid, signal.SIGKILL)
            return

    watcher = threading.Thread(target=look, daemon=True)
    watcher.start()
    for line in program.stdout:
        out.write(line)
        out.flush()
        if ended := ENDED.search(line):
            running.pop(ended[1], None)
        elif started := STARTED.search(line):
            running[started[1]] = time.monotonic()
    code = program.wait()
    over.set()
    watcher.join()
    return 124 if hung else code


if __name__ == "__main__":
    if len(sys.argv) < 3:
        print(__doc__, file=sys.stderr)
        sys.exit(2)
    sys.exit(watch(float(sys.argv[1]), sys.argv[2:]))
