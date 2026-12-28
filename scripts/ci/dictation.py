#!/usr/bin/env python3
"""Are the tests of dictation green for this commit? GitHub answers or this Mac, whoever is first.

    dictation.py SHA APP

GitHub's Linux machines need four and a half minutes from the push, and longer when they
have to stop an older round first. This Mac needs one and a half. It begins when APP lies
there: until then the compiler has all its processors, and tests that measure time would be
red beside it. After that it only waits for Apple's check of the image.

When GitHub has no answer, the Mac's own counts. When the Mac says red, GitHub's does.
"""

from __future__ import annotations

import os
import signal
import subprocess
import sys
import time
from pathlib import Path

HERE = ("bash", "-c", "swift build --package-path Packages/DictationCore --build-tests && "
        "./scripts/ci/mac-tests.py DictationCore")


def at_github(sha: str) -> str:
    asked = subprocess.run([sys.executable, "scripts/ci/proof.py", "state", "dictation", sha],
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
            there = at_github(sha)
            if there == "green":
                print("green at GitHub")
                return 0
            if here is None and (there == "no" or app.exists()):
                print(f"GitHub: {there}. The Mac begins.", flush=True)
                here = subprocess.Popen(HERE, start_new_session=True)
            if here and (code := here.poll()) is not None and (code == 0 or there == "no"):
                print("green on this Mac" if code == 0 else "red on this Mac, and GitHub doesn't say green")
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
    sys.exit(first_answer(sys.argv[1], Path(sys.argv[2]), float(os.environ.get("DICTATION_PAUSE", "5"))))
