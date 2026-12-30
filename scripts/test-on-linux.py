#!/usr/bin/env python3
"""The tests of DictationCore and LocalASR on Linux, where no Mac is needed and nothing waits in line.

    scripts/test-on-linux.py              all of them (four minutes, then two)
    scripts/test-on-linux.py Lips|Whisper only the classes or tests that fit
    scripts/test-on-linux.py --fixtures   write anew what the Rust side has to repeat
    scripts/test-on-linux.py --compile    only compile both as a version does, and test nothing

Needs Swift 6.2 or newer. Nearly all of their tests run here, the whole way of a take
and the list of models among them, so most mistakes show before a Mac has to be found.
Drawing, sound files, the camera and what Apple's own frameworks do are left out: the
core on a Mac (`scripts/check.sh core`) and the night run those.

A version is compiled with optimizing, and that refuses lines which a test build takes. So does
an older Swift: the Intel Mac in CI has 6.1.2, which takes `--compile` too.

It also asks if the text steps still write what core/conformance/fixtures holds, which
the Rust side repeats.

The packages are copied to .build-linux with the few changes below. A change that no
longer fits stops with the name of the file. What Apple brings along has a small
stand-in in scripts/linux.
"""

from __future__ import annotations

import json
import math
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts/ci"))
import side_by_side  # noqa: E402

# Laid out like the repository, so tests find the files of other parts.
COPY = ROOT / ".build-linux"
# Its Package.swift, and stand-ins for what Apple's frameworks bring along.
LINUX = ROOT / "scripts/linux"
PACKAGES = ("DictationCore", "LocalASR")
# One test may take this long. The slowest takes 20 seconds.
LIMIT = 90

LEFT_OUT = {
    "DictationCore": {
        # They draw.
        "Line", "Poster", "ReedMotion", "ReedPainter", "Reeds",
        "LineTests", "PosterTests", "ReedLayerTests", "ReedMotionTests", "ReedPainterTests", "ReedsTests",
        "ShapedLineTests",
        # Apple's words for a length of time.
        "RambleNumbersTests",
    },
    "LocalASR": {
        # They read sound and films with Apple's frameworks, or look for a face.
        "AudioFileReader", "CameraCheck", "LocalAudioAsset", "OreMouthFinder", "SoundPacking",
        "AudioFileReaderTests", "CameraCheckTests", "OreAdapterEncoderHintsTests",
        "OreCameraOffsetTrackerTests", "OreThreeMicJoinerTests", "SoundPackingTests",
    },
}

CHANGES = {
    "DictationPriority": [(
        "flock(l_start: 0, l_len: 1, l_pid: 0, l_type: Int16(type), l_whence: Int16(SEEK_SET))",
        "flock(l_type: Int16(type), l_whence: Int16(SEEK_SET), l_start: 0, l_len: 1, l_pid: 0)",
    )],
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
    "SecondEarModel": [("byteCount = info.st_size", "byteCount = Int64(info.st_size)"), ("st_ctimespec", "st_ctim")],
}

# What cannot be green here, and why. Everything else has to be.
KNOWN = {
    "Linux has no mark for \"not into the backup\"": [
        "LipSumsPrivacyTests.testExistingLipSumsAndCameraOffsetFileAreHardenedOnInit",
        "LipSumsPrivacyTests.testOreLipLearnerCreates0700DirAnd0600BackupExcludedSumFiles",
        "LipSumsPrivacyTests.testPersonalEyesAndCompiledE1CacheAre0600BackupExcludedAndTightenedOnOpen",
        "PersonalModelTests.testAWholeVersionOfThisModelIsReady",
        "PersonalModelTests.testManualModelFoldersAreExcludedFromBackupWhenPresent",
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
KNOWN_NAMES = {one for tests in KNOWN.values() for one in tests}


def write(path: Path, text: bytes) -> None:
    """Only what differs, so the next build compiles only what changed."""
    if path.exists() and path.read_bytes() == text:
        return
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(text)


def for_linux(name: str, text: str, package: str) -> str:
    text = re.sub(r"\bDarwin\b(?=\.|$)", "DarwinStub", text, flags=re.MULTILINE)
    if name == "DictationController":
        # On a Mac Foundation brings it along.
        text = text.replace("import Foundation\n", "import DarwinStub; import Foundation\n", 1)
    if name == "EmptyTakeTests":
        text = text.replace("import AVFoundation\n", "\n", 1)
    if package == "LocalASR" and name != "ProcessDiskReads":
        # What only the Mac has is worth testing here too.
        text = text.replace("#if os(macOS)", "#if os(macOS) || os(Linux)")
    if name == "OreThreeMicJoiner":
        # Its second half reads and writes files with Apple's frameworks.
        slower = re.search(r"(?ms)^    static func decimate3x.*?^    }\n", text)[0]
        text = text.replace("import AVFoundation\n", "").split("/// Standalone multi-channel WAV joiner")[0]
        text += f"enum OreThreeMicJoiner {{\n{slower}}}\n"
    for old, new in CHANGES.get(name, []):
        if old not in text:
            raise SystemExit(f"{name}.swift no longer has what scripts/test-on-linux.py changes there: {old}")
        text = text.replace(old, new)
    return text


def part(text: str, begin: str) -> str:
    """One type from a file that as a whole needs a Mac."""
    return re.search(rf"(?ms)^{re.escape(begin)}.*?^}}\n", text)[0]


def lay(package: str) -> None:
    here, copy = ROOT / "Packages" / package, COPY / "Packages" / package
    if copy.is_symlink():
        copy.unlink()
    wanted: dict[Path, bytes] = {}
    for path in (LINUX / package).iterdir():
        folder = {"Audio": f"Tests/{package}Tests", "Beside": f"Sources/{package}"}
        wanted[copy / folder.get(path.stem, f"Sources/{path.stem}") / path.name] = path.read_bytes()
    for folder in (f"Sources/{package}", f"Tests/{package}Tests"):
        for path in (here / folder).rglob("*"):
            if not path.is_file() or path.name == ".DS_Store":
                continue
            to = copy / path.relative_to(here)
            if path.suffix != ".swift":
                wanted[to] = path.read_bytes()
            elif path.stem not in LEFT_OUT[package]:
                wanted[to] = for_linux(path.stem, path.read_text(), package).encode()
    if package == "DictationCore":
        # The numbers of a day stand beside the picture of the year.
        day = part((here / "Sources/DictationCore/Poster.swift").read_text(), "public struct YearDay")
        wanted[copy / "Sources/DictationCore/YearDay.swift"] = f"import Foundation\n\n{day}".encode()
    if package == "LocalASR":
        camera = (here / "Sources/LocalASR/CameraCheck.swift").read_text()
        same = re.search(r"static let repeatFrameMaxMAE.*", camera)[0]
        wanted[copy / "Sources/LocalASR/CameraCheck.swift"] = f"enum CameraCheck {{ {same} }}\n".encode()

    for path, text in wanted.items():
        write(path, text)
    for folder in ("Sources", "Tests"):
        for path in (copy / folder).rglob("*"):
            if path.is_file() and path not in wanted:
                path.unlink()


def lay_all() -> None:
    for package in PACKAGES:
        lay(package)
    write(COPY / "Package.swift", (LINUX / "Package.swift").read_bytes())
    for place, beside in ((ROOT, COPY), (ROOT / "Packages", COPY / "Packages")):
        for path in place.iterdir():
            link = beside / path.name
            if path.name not in ("Packages", *PACKAGES, COPY.name, ".git", ".build") and not link.is_symlink():
                link.symlink_to(path)


def run(command: list[str], **options) -> subprocess.CompletedProcess:
    return subprocess.run(command, cwd=COPY, capture_output=True, text=True, errors="replace", **options)


def build(*what: str) -> None:
    # Without debug information: it takes four times the memory and twice the time.
    built = run(["swift", "build", *what, "-Xswiftc", "-gnone"])
    if built.returncode != 0:
        said = re.sub(r"\x1b\[[0-9;]*m", "", built.stdout + built.stderr).replace(f"{COPY}/", "")
        errors = list(dict.fromkeys(line for line in said.splitlines() if re.search(r"\.swift:\d+:\d+: error:", line)))
        print("\n".join(errors[:40]) or said[-4000:])
        raise SystemExit("It does not compile on Linux.")


def test(classes: list[tuple[str, str, list[str]]]) -> tuple[dict[str, str], dict[str, str], list[str]]:
    """How every test ended, what each class said, and which are red without being KNOWN."""
    said: dict[str, str] = {}

    def ended(group: side_by_side.Group, output: str, _: float) -> None:
        said[group.tests[0].split("/")[0]] = output.replace(f"{COPY}/", "")

    def group(bundle: str, name: str, tests: list[str]) -> side_by_side.Group:
        built = COPY / ".build/debug"
        program = built / f"{bundle}-test-runner"  # Swift 6.2 and 6.3 put all of them into one.
        if not program.exists():
            program = next(built.glob("*.xctest"))
        package = COPY / "Packages" / bundle.removesuffix("Tests")
        return side_by_side.Group(bundle, tests, [str(program), f"{bundle}.{name}"], package)

    def alone(name: str) -> side_by_side.Group:
        bundle, one = name.split(".", 1)
        return group(bundle, one, [one])

    def short(name: str) -> str:
        """As in KNOWN: Class.test."""
        return name.split(".", 1)[1].replace("/", ".")

    results = side_by_side.run([group(*one) for one in classes], os.cpu_count() or 2, LIMIT, ended)
    known = {one for one in results if short(one) in KNOWN_NAMES}
    red = side_by_side.once_more(results, alone, LIMIT, ended, known)
    return {short(one): end for one, end in results.items()}, said, [short(one) for one in red]


def swift_testing() -> int:
    """The few tests written with the newer library have a runner of their own."""
    ran = run(["swift", "test", "--skip-build", "--disable-xctest"], timeout=300)
    # Each package has its own.
    count = sum(map(int, re.findall(r"Test run with (\d+) tests?.* passed", ran.stdout + ran.stderr)))
    if ran.returncode != 0 or not count:
        print((ran.stdout + ran.stderr)[-4000:])
        raise SystemExit("The tests written with Swift Testing failed.")
    return count


def same(one, other) -> bool:
    """Two values from JSON. Another processor may round the last digit of a number differently."""
    if isinstance(one, float) and isinstance(other, (int, float)):
        return math.isclose(one, other, rel_tol=1e-9)
    if type(one) is not type(other):
        return isinstance(other, float) and same(other, one)
    if isinstance(one, dict):
        return one.keys() == other.keys() and all(same(one[key], other[key]) for key in one)
    if isinstance(one, list):
        return len(one) == len(other) and all(map(same, one, other))
    return one == other


def values(path: Path) -> list:
    if not path.exists():
        return []
    text = path.read_text()
    return [json.loads(line) for line in text.splitlines()] if path.suffix == ".jsonl" else [json.loads(text)]


def fixtures(keep: bool) -> list[str]:
    """Which recordings of core/conformance the text steps would write differently now."""
    ours = ROOT / "core/conformance"
    with tempfile.TemporaryDirectory() as place:
        theirs = Path(place) / "conformance"
        shutil.copytree(ours, theirs, ignore=shutil.ignore_patterns("generator"))
        wrote = run([str(COPY / ".build/debug/GenerateFixtures"), str(theirs / "corpus-text.json"),
                     str(theirs / "fixtures/text/pipeline.json")])
        if wrote.returncode != 0:
            raise SystemExit(f"The fixtures could not be written:\n{(wrote.stdout + wrote.stderr)[-2000:]}")
        changed = []
        for path in sorted((theirs / "fixtures").rglob("*.json*")):
            name = path.relative_to(theirs)
            if not same(values(ours / name), values(path)):
                changed.append(str(name))
                if keep:
                    shutil.copyfile(path, ours / name)
        return changed


def main(arguments: list[str]) -> int:
    if len(arguments) > 1 or arguments[:1] in (["-h"], ["--help"]):
        print(__doc__)
        return 2
    begun = time.monotonic()
    lay_all()
    if arguments == ["--compile"]:
        # In a folder of its own, because each Swift throws away what another one built.
        build("-c", "release", "--target", "LocalASR", "--scratch-path", ".build/as-a-version")
        print(f"Compiled as a version in {time.monotonic() - begun:.0f} s")
        return 0
    build("--build-tests")
    print(f"Built in {time.monotonic() - begun:.0f} s", flush=True)
    if arguments == ["--fixtures"]:
        print("Written anew: " + (", ".join(fixtures(keep=True)) or "nothing, they are as they were"))
        return 0
    pattern = arguments[0] if arguments else ""
    listed = side_by_side.listed(run(["swift", "test", "list", "--skip-build"]).stdout)
    classes = [
        (bundle, name, tests)
        for bundle, all_of_it in listed.items()
        for name, tests in all_of_it.items()
        if (any(re.search(pattern, one.replace("/", ".")) for one in tests) if pattern else name not in side_by_side.ONLY_BY_NAME)
    ]
    if not classes:
        raise SystemExit(f"No test fits {pattern}." if pattern else "swift test list names no tests.")
    begun = time.monotonic()
    results, said, red = test(classes)
    newer = "" if pattern else f" and {swift_testing()} of Swift Testing"
    green = [one for one, end in results.items() if end == "passed"]
    for name in sorted({one.split(".")[0] for one in red}):
        about = [line for line in said[name].splitlines() if "error:" in line or "Fatal error" in line]
        print(f"\n{name}:\n" + "\n".join(about[:30] or said[name].splitlines()[-15:]))
    print(f"\n{len(green)} tests{newer} were green on Linux in {time.monotonic() - begun:.0f} s, {len(red)} were not.")
    for one in red:
        print(f"  {results[one]}: {one}")
    if not pattern:
        better = sorted(one for one in KNOWN_NAMES if results.get(one) == "passed")
        gone = sorted(KNOWN_NAMES - results.keys())
        if better or gone:
            print("KNOWN in scripts/test-on-linux.py needn't name these any more: " + ", ".join(better + gone))
    changed = [] if pattern else fixtures(keep=False)
    if changed:
        print("\nThe text steps write something else than core/conformance/fixtures holds: " + ", ".join(changed)
              + "\nBring the change into core/ too and run scripts/test-on-linux.py --fixtures, or it is a mistake.")
    return 1 if red or changed else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
