#!/usr/bin/env python3
"""No async function may grow so long that compiling it takes minutes.

The compiler copies an async function whole once for every `await` in it, so the
work grows with lines times awaits. `finalize` of 0.71 had 1,975 lines and 207
awaits: over 13 GB and no end on Linux, six and a half minutes on GitHub's Mac.
The same code cut into functions inside it took 19 seconds and 1 GB. Lines of a
function inside another one count only for the inner one, so cutting is the cure:

    func finish() async {
        func hear() async -> Words? { ... }
        guard let words = await hear() else { return }

Asks nothing of a compiler and looks at every Swift file in under a second.
"""

from __future__ import annotations

import re
import subprocess
import sys
from pathlib import Path
from typing import NamedTuple

# 0.70.3's longest had 81,000 and took 7 seconds. The next longest after the cut
# has 22,000.
LIMIT = 60_000

START = re.compile(
    r"^(?P<indent>[ \t]*)(?:@\w+(?:\([^)]*\))?\s+)*(?:[a-z]+(?:\(\w+\))?\s+)*"
    r"(?:func\s+(?P<name>[^\s(<]+)|(?P<init>init)[?(<])"
)
AWAIT = re.compile(r"\bawait\b")


class Function(NamedTuple):
    line: int
    name: str
    lines: int
    awaits: int

    @property
    def work(self) -> int:
        return self.lines * self.awaits


def functions(text: str) -> list[Function]:
    """Every function of a file, without the lines of those inside it.

    Goes by indentation: a function ends with the brace that stands where it
    began. A declaration without a body ends with the next thing out there.
    """
    found, open_ones = [], []  # an open one: [indent, line, name, lines, awaits]

    def close() -> None:
        _, line, name, lines, awaits = open_ones.pop()
        found.append(Function(line, name, lines, awaits))

    for number, line in enumerate(text.splitlines(), 1):
        code = line.split("//", 1)[0].rstrip()
        indent = len(line) - len(line.lstrip())
        start = START.match(line)
        if start:
            while open_ones and open_ones[-1][0] >= indent:
                close()
            open_ones.append([indent, number, start["name"] or "init", 0, 0])
        if not open_ones:
            continue
        open_ones[-1][3] += 1
        open_ones[-1][4] += len(AWAIT.findall(code))
        if code.lstrip().startswith("}") and not start:
            while open_ones and open_ones[-1][0] >= indent:
                close()
    while open_ones:
        close()
    return found


def main() -> int:
    root = Path(__file__).resolve().parent.parent
    listed = subprocess.run(
        ["git", "ls-files", "-z", "*.swift"], cwd=root, check=True, capture_output=True
    ).stdout.decode()
    longest = (0, "nothing")
    too_long = []
    for path in filter(None, listed.split("\0")):
        file = root / path
        if not file.is_file():
            continue
        for function in functions(file.read_text(errors="replace")):
            where = f"{path}:{function.line} {function.name}: {function.lines} lines, {function.awaits} awaits"
            longest = max(longest, (function.work, where))
            if function.work > LIMIT:
                too_long.append(where)
    for where in too_long:
        print(f"Too long to compile in reasonable time: {where}", file=sys.stderr)
    if too_long:
        print("Move steps of it into functions inside it. See scripts/check-long-functions.py.", file=sys.stderr)
        return 1
    print(f"No async function is too long. The longest: {longest[1]}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
