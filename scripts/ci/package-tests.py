#!/usr/bin/env python3
"""The tests of the Swift packages on a Mac, side by side.

    package-tests.py DictationCore LocalASR VoiceLessons

They have to be built already: `swift build --build-tests`. `swift test` runs
them one after the other and needs over nine minutes, nearly all of it waiting.

Some tests hold a promise about time, and a Mac with other work to do breaks it
for them. So up to five red ones get one more try, alone, and are named either
way. Red twice is red. So is a test that never ended.
"""

from __future__ import annotations

import os
import subprocess
import sys
import time
from pathlib import Path

import side_by_side

PACKAGES = Path(__file__).resolve().parents[2] / "Packages"
# One test may take this long. The slowest takes half a minute.
LIMIT = 300
SECOND_TRIES = 5
# Half the processors: these tests measure time, and somebody may be working here.
WORKERS = max(2, (os.cpu_count() or 2) // 2)
# Every class of it loads the real voice, so one follows the other.
IN_ONE = {"DictationEndToEndTests"}


def said(*command: str, cwd: Path | None = None) -> str:
    ran = subprocess.run(command, cwd=cwd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    if ran.returncode:
        raise SystemExit(f"{' '.join(command)}:\n{ran.stdout}{ran.stderr}")
    return ran.stdout.strip()


def program(products: Path) -> list[str]:
    """XCTest's own program, told what `swift test` tells it: where the frameworks and the package's libraries lie.
    `env` does the telling, because the system takes these two names away from Python."""
    platform = Path(said("xcrun", "--sdk", "macosx", "--show-sdk-platform-path")) / "Developer"
    own = f"{products / 'PackageFrameworks'}:{products}"
    return [
        "/usr/bin/env", f"DYLD_FRAMEWORK_PATH={platform / 'Library/Frameworks'}:{own}",
        f"DYLD_LIBRARY_PATH={platform / 'usr/lib'}:{own}", said("xcrun", "--find", "xctest"),
    ]


class Package:
    def __init__(self, name: str):
        self.name, self.folder = name, PACKAGES / name
        products = Path(said("swift", "build", "--show-bin-path", cwd=self.folder))
        self.program = program(products)
        self.bundles = {bundle.stem: bundle for bundle in products.glob("*.xctest")}
        self.modules = side_by_side.listed(said("swift", "test", "list", "--skip-build", cwd=self.folder))

    def group(self, module: str, names: list[str], tests: list[str]) -> side_by_side.Group:
        """`names` are classes or single tests, `tests` all that they hold."""
        # Older Swift makes one bundle of all the package's modules.
        bundle = self.bundles.get(module) or next(iter(self.bundles.values()))
        chosen = ",".join(f"{module}.{name}" for name in names)
        return side_by_side.Group(module, tests, [*self.program, "-XCTest", chosen, str(bundle)], self.folder)

    def groups(self) -> list[side_by_side.Group]:
        groups = []
        for module, classes in self.modules.items():
            for part in [list(classes)] if module in IN_ONE else [[one] for one in classes]:
                groups.append(self.group(module, part, [test for one in part for test in classes[one]]))
        return groups

    def tests(self) -> list[tuple[str, str]]:
        return [(module, test) for module, classes in self.modules.items() for tests in classes.values() for test in tests]

    def newer(self) -> bool:
        """The tests written with Swift Testing have a runner of their own."""
        ran = subprocess.run(
            ["swift", "test", "--skip-build", "--disable-xctest"], cwd=self.folder,
            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors="replace",
        )
        print(ran.stdout, flush=True)
        return ran.returncode == 0


def main(names: list[str]) -> int:
    if not names or names[0].startswith("-"):
        print(__doc__)
        return 2
    begun = time.monotonic()
    packages = [Package(name) for name in names]
    long: list[tuple[float, str]] = []

    def ended(group: side_by_side.Group, output: str, seconds: float) -> None:
        print(output, flush=True)
        long.append((seconds, f"{group.module}.{group.tests[0].split('/')[0]}"))

    red_packages = [package.name for package in packages if not package.newer()]
    groups = [group for package in packages for group in package.groups()]
    results = side_by_side.run(groups, WORKERS, LIMIT, ended)

    red = sorted(test for test, end in results.items() if end not in ("passed", "skipped"))
    for test in red:
        print(f"  red at first: {test} ({results[test]})")
    if red and len(red) <= SECOND_TRIES and all(results[test] == "failed" for test in red):
        again = [package.group(module, [test], [test])
                 for package in packages for module, test in package.tests() if f"{module}.{test}" in red]
        results.update(side_by_side.run(again, 1, LIMIT, ended))
        red = [test for test in red if results[test] not in ("passed", "skipped")]
        print("  red again: " + ", ".join(red) if red else "  green alone, one more try")

    print("\nLongest: " + ", ".join(f"{name} {seconds:.0f} s" for seconds, name in sorted(long, reverse=True)[:5]))
    for package in packages:
        ends = [results[f"{module}.{test}"] for module, test in package.tests()]
        failed = len(ends) - ends.count("passed") - ends.count("skipped")
        if failed:
            red_packages.append(package.name)
        print(f"{package.name}: Executed {len(ends)} tests, with {ends.count('skipped')} tests skipped and {failed} failures")
    print(f"Side by side in {time.monotonic() - begun:.0f} s")
    if red_packages:
        print("error: red: " + ", ".join(sorted(set(red_packages))))
    return 1 if red_packages else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
