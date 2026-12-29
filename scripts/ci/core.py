#!/usr/bin/env python3
"""Is the core green for this commit? Another Mac answers or this one, whoever is first.

    core.py SHA APP

The other Mac is one at GitHub, or our own, whose word is a status of the commit
(`early.py word green`). This one begins when APP lies there: until then the compiler has
all its processors, and tests that measure time would be red beside it. After that it only
waits for Apple's check of the image, which takes about as long as the core.

When nobody else has an answer, this Mac's own counts. When this Mac says red, theirs does.
"""

from __future__ import annotations

import os
import signal
import subprocess
import sys
import time
from pathlib import Path

HERE = ("./scripts/check.sh", "core")


def elsewhere(sha: str) -> str:
    asked = subprocess.run([sys.executable, "scripts/ci/proof.py", "state", "core", sha],
                           stdout=subprocess.PIPE, text=True)
    return asked.stdout.strip() if asked.returncode == 0 else "no"


def stop(program: subprocess.Popen | None) -> None:
    if program and program.poll() is None:
        try:
            os.killpg(program.pid, signal.SIGTERM)
        except (ProcessLookupError, PermissionError):  # Ended by itself; macOS says the second.
            pass
        program.wait()


def first_answer(sha: str, app: Path, pause: float) -> int:
    here = None
    try:
        while True:
            there = elsewhere(sha)
            if there == "green":
                print("green on another Mac")
                return 0
            if here is None and app.exists():
                print(f"Elsewhere: {there}. This Mac begins.", flush=True)
                here = subprocess.Popen(HERE, start_new_session=True)
            if here and (code := here.poll()) is not None and (code == 0 or there == "no"):
                print("green on this Mac" if code == 0 else "red on this Mac, and no other one says green")
                return 1 if code else 0
            time.sleep(pause)
    finally:
        stop(here)


if __name__ == "__main__":
    if len(sys.argv) != 3:
        print(__doc__, file=sys.stderr)
        sys.exit(2)
    # So that what it started ends with it.
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(1))
    sys.exit(first_answer(sys.argv[1], Path(sys.argv[2]), float(os.environ.get("CORE_PAUSE", "5"))))
