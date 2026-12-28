#!/usr/bin/env python3
"""DictationCore's tests on Linux, where no Mac is needed and nothing waits in line.

    scripts/test-on-linux.py              all of them (three minutes, then a minute and a half)
    scripts/test-on-linux.py Lips|Whisper only the classes or tests that fit

Needs Swift 6.2 or newer. 2,709 of the package's 2,740 tests run here, the whole
way of a take among them, so most mistakes show before a Mac has to be found. It
doesn't replace the Mac: drawing, sound capture and what Apple's own frameworks do
are left out, and the job "Package tests" still runs everything.

The package is copied to .build-linux with the few changes below. A change that no
longer fits stops with the name of the file.
"""

from __future__ import annotations

import os
import queue
import re
import shutil
import subprocess
import sys
import threading
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
PACKAGE = ROOT / "Packages/DictationCore"
# In a place like the repository's own, so tests find the files of other parts.
COPY = ROOT / ".build-linux/Packages/DictationCore"
LINUX = ROOT / "scripts/linux"
# One test may take this long. The slowest takes 20 seconds.
LIMIT = 90

LEFT_OUT = {
    # They draw.
    "Sources": {"Line", "Poster", "ReedMotion", "ReedPainter", "Reeds"},
    "Tests": {
        "LineTests", "PosterTests", "ReedLayerTests", "ReedMotionTests", "ReedPainterTests", "ReedsTests",
        "ShapedLineTests",
        # Apple's words for a length of time.
        "RambleNumbersTests",
    },
}

CHANGES = {
    "FreeSpace": [
        (".volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey", ".volumeAvailableCapacityKey"),
        ("values?.volumeAvailableCapacityForImportantUsage,", "values?.volumeAvailableCapacity.map(Int64.init),"),
    ],
    "PendingDeletion": [
        ("number = facts.st_ino", "number = UInt64(facts.st_ino)"),
        ("facts.st_birthtimespec.", "facts.st_ctim."),
        ("facts.st_mtimespec.", "facts.st_mtim."),
        ("bytes = facts.st_size", "bytes = Int64(facts.st_size)"),
    ],
    "RambleStatsStore": [(
        """Measurement(value: value, unit: unit).formatted(
            .measurement(width: .abbreviated, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength(0...digits)))
                .locale(locale)
        )""",
        '"\\(value) \\(unit) \\(digits)"',
    )],
}

# What cannot be green here, and why. Everything else has to be.
KNOWN = {
    "Linux has no mark for \"not into the backup\"": [
        "PrivateFilePermissionsTests.testHardenPrivateDirectoryEnforces0700And0600WithoutCreatingAbsentDir",
        "PrivateFilePermissionsTests.testVoiceCleanerOwnerStoreWrites0600ExcludedAndTightensExistingFile",
        "PrivateFilePermissionsTests.testVoiceLockProfileStoreWrites0600ExcludedAndTightensExistingFile",
        "VoiceCleanerControllerTests.testOwnerStoreSavesValidVectorExcludesFromBackupAndClears",
        "VoiceLockTests.testProfileStorePersistsAndClearsWithOneClick",
    ],
    "Linux has no day of birth for a file, and no Trash": [
        "PrivacyStoresAndDeletionTests.testAFileThatIsAnotherOneByNowStopsTheWholeDeletion",
        "PrivacyStoresAndDeletionTests.testAMarkKnowsAFileThatWasWrittenToReplacedOrMadeAgain",
        "PrivacyStoresAndDeletionTests.testOnlyTheNamedButtonIsFinished",
        "PrivacyStoresAndDeletionTests.testWhatCouldNotBeDeletedIsNotedAsThisVeryFileAndGoesAtTheNextStart",
    ],
    "Foundation on Linux crashes on words that depend on a number": [
        "LocalizationResourceTests.testWordsAreCountedInTheLanguage",
    ],
}
if os.geteuid() == 0:
    KNOWN["root may delete what a folder forbids"] = [
        "RecordingRecoveryStoreTests.testCrossDirectoryManifestFiltersDestinationWhenLaunchUnlinkFails",
    ]
# They run only when somebody names them.
ONLY_BY_NAME = {"Fuzz100k"}


def write(path: Path, text: bytes) -> None:
    """Only what differs, so the next build compiles only what changed."""
    if path.exists() and path.read_bytes() == text:
        return
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(text)


def for_linux(name: str, text: str) -> str:
    text = re.sub(r"\bDarwin\b(?=\.|$)", "DarwinStub", text, flags=re.MULTILINE)
    if name == "DictationController":
        # On a Mac Foundation brings it along.
        text = text.replace("import Foundation\n", "import DarwinStub; import Foundation\n", 1)
    if name == "EmptyTakeTests":
        text = text.replace("import AVFoundation\n", "\n", 1)
    for old, new in CHANGES.get(name, []):
        if old not in text:
            raise SystemExit(f"{name}.swift no longer has what scripts/test-on-linux.py changes there: {old}")
        text = text.replace(old, new)
    return text


def lay() -> None:
    wanted: dict[Path, bytes] = {
        COPY / "Package.swift": (LINUX / "Package.swift").read_bytes(),
        COPY / "Sources/CoreGraphics/CoreGraphics.swift": (LINUX / "CoreGraphics.swift").read_bytes(),
        COPY / "Sources/DarwinStub/DarwinStub.swift": (LINUX / "DarwinStub.swift").read_bytes(),
        COPY / "Tests/DictationCoreTests/Audio.swift": (LINUX / "Audio.swift").read_bytes(),
    }
    for kind, folder in (("Sources", "Sources/DictationCore"), ("Tests", "Tests/DictationCoreTests")):
        for path in (PACKAGE / folder).rglob("*"):
            if not path.is_file() or path.name == ".DS_Store":
                continue
            to = COPY / path.relative_to(PACKAGE)
            if path.suffix != ".swift":
                wanted[to] = path.read_bytes()
            elif path.stem not in LEFT_OUT[kind]:
                wanted[to] = for_linux(path.stem, path.read_text()).encode()
    # The numbers of a day stand beside the picture of the year.
    day = re.search(r"(?ms)^public struct YearDay.*?^}\n", (PACKAGE / "Sources/DictationCore/Poster.swift").read_text())
    wanted[COPY / "Sources/DictationCore/YearDay.swift"] = f"import Foundation\n\n{day.group()}".encode()

    for path, text in wanted.items():
        write(path, text)
    for folder in ("Sources", "Tests"):
        for path in (COPY / folder).rglob("*"):
            if path.is_file() and path not in wanted:
                path.unlink()
    for place, beside in ((ROOT, COPY.parents[1]), (ROOT / "Packages", COPY.parent)):
        for path in place.iterdir():
            link = beside / path.name
            if path.name not in ("Packages", "DictationCore", ".build-linux", ".git") and not link.is_symlink():
                link.symlink_to(path)


def run(command: list[str], **options) -> subprocess.CompletedProcess:
    return subprocess.run(command, cwd=COPY, capture_output=True, text=True, errors="replace", **options)


def build() -> None:
    # Without debug information: it takes four times the memory and twice the time.
    built = run(["swift", "build", "--build-tests", "-Xswiftc", "-gnone"])
    if built.returncode != 0:
        said = re.sub(r"\x1b\[[0-9;]*m", "", built.stdout + built.stderr).replace(f"{COPY}/", "Packages/DictationCore/")
        errors = list(dict.fromkeys(line for line in said.splitlines() if re.search(r"\.swift:\d+:\d+: error:", line)))
        print("\n".join(errors[:40]) or said[-4000:])
        raise SystemExit("DictationCore does not compile on Linux.")


def listed() -> dict[str, list[str]]:
    classes: dict[str, list[str]] = {}
    for line in run(["swift", "test", "list", "--skip-build"]).stdout.splitlines():
        found = re.fullmatch(r"DictationCoreTests\.(\w+)/(\w+)", line.strip())
        if found:
            classes.setdefault(found[1], []).append(f"{found[1]}.{found[2]}")
    if not classes:
        raise SystemExit("swift test list names no tests.")
    return classes


def test(classes: dict[str, list[str]], only: str | None = None) -> tuple[dict[str, str], dict[str, str]]:
    """Every class in a process of its own: a crash or a hang costs one class."""
    program = COPY / ".build/debug/DictationCoreTests-test-runner"
    if not program.exists():
        program = next((COPY / ".build/debug").glob("*.xctest"))
    waiting: queue.Queue[str] = queue.Queue()
    # The long ones first, so none of them is left for the end.
    for name in sorted(classes, key=lambda name: -len(classes[name])):
        waiting.put(name)
    results: dict[str, str] = {}
    said: dict[str, str] = {}

    def work() -> None:
        while True:
            try:
                name = waiting.get_nowait()
            except queue.Empty:
                return
            ran = run([
                sys.executable, str(ROOT / "scripts/ci/watch-tests.py"), str(LIMIT),
                str(program), f"DictationCoreTests.{only or name}",
            ])
            ended = dict(re.findall(r"Test Case '([\w.]+)' (passed|failed|skipped)", ran.stdout))
            for one in classes[name]:
                results[one] = ended.get(one, "never ended")
            said[name] = (ran.stdout + ran.stderr).replace(f"{COPY}/", "Packages/DictationCore/")

    workers = [threading.Thread(target=work) for _ in range(os.cpu_count() or 2)]
    for worker in workers:
        worker.start()
    for worker in workers:
        worker.join()
    return results, said


def once_more(red: list[str]) -> list[str]:
    """Some tests hold a promise about time, and a busy machine breaks it for them.
    As on the Mac: a red one gets one more try, alone, and is named either way. Red
    twice is red. So is a crash or a hang, and so are more than five at once."""
    again: dict[str, str] = {}
    for one in red:
        again |= test({one.split(".")[0]: [one]}, only=one.replace(".", "/"))[0]
    for one in red:
        print(f"  red at first, one more try alone: {again[one]}: {one}")
    return [one for one in red if again[one] != "passed"]


def swift_testing() -> str:
    """The few tests written with the newer library have a runner of their own."""
    ran = run(["swift", "test", "--skip-build", "--disable-xctest"], timeout=300)
    count = re.search(r"Test run with (\d+) tests?.* passed", ran.stdout + ran.stderr)
    if ran.returncode != 0 or not count:
        print((ran.stdout + ran.stderr)[-4000:])
        raise SystemExit("The tests written with Swift Testing failed.")
    return count[1]


def main(arguments: list[str]) -> int:
    if len(arguments) > 1 or arguments[:1] in (["-h"], ["--help"]):
        print(__doc__)
        return 2
    begun = time.monotonic()
    lay()
    build()
    print(f"Built in {time.monotonic() - begun:.0f} s", flush=True)
    classes = listed()
    pattern = arguments[0] if arguments else ""
    if pattern:
        chosen = {name: [one for one in tests if re.search(pattern, one)] for name, tests in classes.items()}
        classes = {name: classes[name] for name, tests in chosen.items() if tests}
        if not classes:
            raise SystemExit(f"No test fits {pattern}.")
    else:
        classes = {name: tests for name, tests in classes.items() if name not in ONLY_BY_NAME}
    begun = time.monotonic()
    results, said = test(classes)
    newer = "" if pattern else f" and {swift_testing()} of Swift Testing"
    known = {one for tests in KNOWN.values() for one in tests}
    green = [one for one, end in results.items() if end == "passed"]
    red = sorted(one for one, end in results.items() if end not in ("passed", "skipped") and one not in known)
    if 0 < len(red) <= 5 and all(results[one] == "failed" for one in red):
        still = once_more(red)
        green += [one for one in red if one not in still]
        red = still
    for name in sorted({one.split(".")[0] for one in red}):
        about = [line for line in said[name].splitlines() if "error:" in line or "Fatal error" in line]
        print(f"\n{name}:\n" + "\n".join(about[:30] or said[name].splitlines()[-15:]))
    print(f"\n{len(green)} tests{newer} were green on Linux in {time.monotonic() - begun:.0f} s, {len(red)} were not.")
    for one in red:
        print(f"  {results[one]}: {one}")
    if not pattern:
        better = sorted(one for one in known if results.get(one) == "passed")
        gone = sorted(known - results.keys())
        if better or gone:
            print("KNOWN in scripts/test-on-linux.py needn't name these any more: " + ", ".join(better + gone))
    return 1 if red else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
