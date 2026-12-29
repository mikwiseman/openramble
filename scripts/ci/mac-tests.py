#!/usr/bin/env python3
"""The Swift tests on a Mac, side by side.

    mac-tests.py DictationCore LocalASR VoiceLessons    of these packages
    mac-tests.py app                                    of the Mac app
    mac-tests.py --core DictationCore LocalASR app      only what core-tests.txt names

They have to be built already: `swift build --build-tests` for a package,
`xcodebuild build-for-testing` for the app. Apple's tools run them one after the
other, which took ten minutes for each of the two, nearly all of it waiting.

Some tests hold a promise about time, and a Mac with other work to do breaks it
for them. So up to five red ones get one more try, alone, and are named either
way. Red twice is red. So is a test that never ended.
"""

from __future__ import annotations

import json
import os
import re
import subprocess
import sys
import tempfile
import time
from pathlib import Path

import side_by_side

ROOT = Path(__file__).resolve().parents[2]
# One test may take this long. The slowest takes half a minute.
LIMIT = 300
# Half the processors: these tests measure time, and somebody may be working here.
WORKERS = max(2, (os.cpu_count() or 2) // 2)
# Every class of it loads the real voice, so one follows the other.
IN_ONE = {"DictationEndToEndTests"}
XCODEBUILD = ("xcodebuild", "-project", "OpenRamble.xcodeproj", "-scheme", "OpenRamble",
              "-destination", "platform=macOS,arch=arm64")


def said(*command: str, cwd: Path) -> str:
    ran = subprocess.run(command, cwd=cwd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    if ran.returncode:
        raise SystemExit(f"{' '.join(command)}:\n{ran.stdout}{ran.stderr}")
    return ran.stdout.strip()


class Suite:
    """Built tests: their folder, the products beside them, and what they are, by module and class."""

    def __init__(self, name: str, folder: Path, products: Path, modules: dict[str, dict[str, list[str]]]):
        self.name, self.folder = name, folder
        self.modules = {
            module: {one: tests for one, tests in classes.items() if one not in side_by_side.ONLY_BY_NAME}
            for module, classes in modules.items()
        }
        self.bundles = {bundle.stem: bundle for bundle in products.glob("*.xctest")}
        # XCTest's own program, told what Apple's tools tell it: where the frameworks and our libraries lie.
        # `env` does the telling, because the system takes these two names away from Python.
        platform = Path(said("xcrun", "--sdk", "macosx", "--show-sdk-platform-path", cwd=folder)) / "Developer"
        own = f"{products / 'PackageFrameworks'}:{products}"
        self.program = [
            "/usr/bin/env", f"DYLD_FRAMEWORK_PATH={platform / 'Library/Frameworks'}:{own}",
            f"DYLD_LIBRARY_PATH={platform / 'usr/lib'}:{own}", said("xcrun", "--find", "xctest", cwd=folder),
        ]

    def group(self, module: str, names: list[str], tests: list[str]) -> side_by_side.Group:
        """`names` are classes or single tests, `tests` all that they hold."""
        # Older Swift makes one bundle of all the package's modules.
        bundle = self.bundles.get(module) or next(iter(self.bundles.values()))
        chosen = ",".join(f"{module}.{name}" for name in names)
        return side_by_side.Group(module, tests, [*self.program, "-XCTest", chosen, str(bundle)], self.folder)

    def groups(self) -> list[side_by_side.Group]:
        groups = []
        for module, classes in self.modules.items():
            for part in [list(classes)] if classes and module in IN_ONE else [[one] for one in classes]:
                tests = [test for one in part for test in classes[one]]
                if part[0] in side_by_side.ONE_BY_ONE:
                    groups += [self.group(module, [test], [test]) for test in tests]
                else:
                    groups.append(self.group(module, part, tests))
        return groups

    def tests(self) -> list[tuple[str, str]]:
        return [(module, test) for module, classes in self.modules.items() for tests in classes.values() for test in tests]

    def only(self, names: set[str]) -> None:
        self.modules = {module: {one: tests for one, tests in classes.items() if one in names}
                        for module, classes in self.modules.items()}

    def others(self) -> bool:
        """Runs the tests that XCTest's program doesn't know."""
        return True


class Package(Suite):
    def __init__(self, name: str):
        folder = ROOT / "Packages" / name
        products = Path(said("swift", "build", "--show-bin-path", cwd=folder))
        super().__init__(name, folder, products, side_by_side.listed(said("swift", "test", "list", "--skip-build", cwd=folder)))

    def others(self) -> bool:
        # Those written with Swift Testing.
        ran = subprocess.run(
            ["swift", "test", "--skip-build", "--disable-xctest"], cwd=self.folder,
            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors="replace",
        )
        print(ran.stdout, flush=True)
        return ran.returncode == 0


class App(Suite):
    def __init__(self):
        folder = ROOT / "apps/macos"
        settings = said(*XCODEBUILD, "-showBuildSettings", cwd=folder)
        products = Path(re.search(r"^ *BUILT_PRODUCTS_DIR = (.+)$", settings, re.M)[1])
        with tempfile.TemporaryDirectory() as place:
            listed = Path(place) / "tests.json"
            said(*XCODEBUILD, "test-without-building", "-enumerate-tests", "-test-enumeration-style", "flat",
                 "-test-enumeration-format", "json", "-test-enumeration-output-path", str(listed), cwd=folder)
            names = re.findall(r'"(\w+)/(\w+)/(\w+)(?:\(\))?"', json.dumps(json.loads(listed.read_text())))
        super().__init__("The app", folder, products, side_by_side.listed("\n".join("{}.{}/{}".format(*one) for one in names)))


def main(names: list[str]) -> int:
    core = names[:1] == ["--core"]
    names = names[core:]
    if not names or names[0].startswith("-"):
        print(__doc__)
        return 2
    begun = time.monotonic()
    suites = [App() if name == "app" else Package(name) for name in names]
    long: list[tuple[float, str]] = []

    def ended(group: side_by_side.Group, output: str, seconds: float) -> None:
        print(output, flush=True)
        long.append((seconds, f"{group.module}.{group.tests[0].split('/')[0]}"))

    if core:
        for suite in suites:
            suite.only(side_by_side.core())
    red_suites = [suite.name for suite in suites if not core and not suite.others()]
    groups = [group for suite in suites for group in suite.groups()]
    results = side_by_side.run(groups, WORKERS, LIMIT, ended)

    def alone(name: str) -> side_by_side.Group:
        module, test = name.split(".", 1)
        return next(suite for suite in suites if module in suite.modules).group(module, [test], [test])

    side_by_side.once_more(results, alone, LIMIT, ended)

    print("\nLongest: " + ", ".join(f"{name} {seconds:.0f} s" for seconds, name in sorted(long, reverse=True)[:5]))
    for suite in suites:
        ends = [results[f"{module}.{test}"] for module, test in suite.tests()]
        failed = len(ends) - ends.count("passed") - ends.count("skipped")
        if failed or not ends and suite.name == "The app":
            red_suites.append(suite.name)
        print(f"{suite.name}: Executed {len(ends)} tests, with {ends.count('skipped')} tests skipped and {failed} failures")
    print(f"Side by side in {time.monotonic() - begun:.0f} s")
    if red_suites:
        print("error: red: " + ", ".join(sorted(set(red_suites))))
    return 1 if red_suites else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
