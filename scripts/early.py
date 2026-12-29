#!/usr/bin/env python3
"""An early version for the Mac: from a finished change to the people who want it, in minutes.

    early.py                    build, check and publish the commit that is checked out here
    early.py --try              everything but publishing; the next call without it publishes that image
    early.py --from-nothing     first forget what was compiled for the versions before
    early.py --rest-elsewhere   another Mac runs the tests that come afterwards
    early.py back early-153.1   put an older version out again, or v0.72.0
    early.py take-out 153.2     stop offering one

It runs on the Mac that holds the signing keys. The commit has to be on GitHub, on any
branch of ours, and is built in a folder of its own, always the same: what was compiled
there for the last version stays, so a new one costs what has changed, and the folder it
was asked from is free again at once.

Several small versions are tested side by side if each commit has a branch of its own:

    git push origin COMMIT:refs/heads/early/NAME

GitHub then runs only what is waited for here, and no push stops the test of another. The
branch is deleted when its version is out; the version's tag holds the commit from then on.

Three things are asked before anybody gets it, because nothing else can repair them
afterwards:

- the tests of dictation, which run beside the build: no words get lost;
- the finished, signed app dictates a sentence with the network shut, and opens in an
  empty home of its own;
- the version people have now accepts it as its update.

All other tests run after it is out. If one is red, the version leaves the feed again.
That does not help those who have it already, so `back` signs the last good program once
more under a higher number. It compiles nothing.
"""

from __future__ import annotations

import argparse
import fcntl
import hashlib
import json
import os
import plistlib
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import urllib.request
import xml.etree.ElementTree as ET
from contextlib import contextmanager, suppress
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
REPOSITORY = "mikwiseman/openramble"
FEED = "https://mikwiseman.github.io/openramble/appcast.xml"
DOWNLOADS = f"https://github.com/{REPOSITORY}/releases/download"
SPARKLE = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"
IMAGE = ROOT / "artifacts/dmg"
ARCHIVE = ROOT / "artifacts/build/OpenRamble.xcarchive"
SIGN_UPDATE = ROOT / "artifacts/early/packages/artifacts/sparkle/Sparkle/bin/sign_update"
LSREGISTER = ("/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework"
              "/Support/lsregister")
HOME = Path.home() / ".openramble/early"
FOLDER = HOME / "folder"
# What --try made: its symbols, and which image it was.
TRIED = HOME / "tried"
# Two weights that git ignores; scripts/ci/proof.py has their names.
NOT_PUBLIC = "Packages/LocalASR/Sources/LocalASR/Resources"
# An experiment of early versions: with this file in it, the app reads another model for
# Russian, with transcribe.cpp. A normal version has only the stub (Packages/CohereEar).
READS_WITH_TRANSCRIBE = "Packages/LocalASR/Sources/LocalASR/TheWhisperEar.swift"
WITH_TRANSCRIBE = ("Packages/CohereEar/Package@swift-6.swift", "Packages/CohereEar/CohereEar.xcframework")
SETTINGS = {
    "SPARKLE_KEY_PATH": str(Path.home() / ".openramble/sparkle-key"),
    "DEVELOPER_ID": "Developer ID Application: WaiWai, LLC (R4A779QVVY)",
    "WAI_MODELS_ROOT": str(Path.home() / ".openramble/release-models"),
}


class Stop(Exception):
    """What a person has to know, in one sentence."""


# --- Numbers -----------------------------------------------------------------


def next_number(normal: list[str], early: list[str], project: str) -> str:
    """The number of the next early version.

    153.2 is the second one after 153. It has to be higher than everything that is out,
    also than one that was taken out again, and lower than the next normal version,
    whose number the project holds already once somebody raised it.
    """
    used = [tuple(map(int, number.split("."))) for number in early]
    base = max([int(number) for number in normal] + [first for first, _ in used] + [int(project) - 1])
    return f"{base}.{max((second for first, second in used if first == base), default=0) + 1}"


def project_value(name: str, text: str) -> str:
    found = re.search(rf'^ *{name}: *"?([^"\n]*)"? *$', text, re.M)
    if not found:
        raise Stop(f"apps/macos/project.yml does not say {name}.")
    return found[1]


def entries(feed: str) -> list[dict[str, str | None]]:
    return [
        {
            "build": item.findtext(f"{SPARKLE}version"),
            "version": item.findtext(f"{SPARKLE}shortVersionString"),
            "channel": item.findtext(f"{SPARKLE}channel"),
            "url": item.find("enclosure").get("url"),
        }
        for item in ET.fromstring(feed).iter("item")
    ]


# --- Running things ----------------------------------------------------------


def said(*command: str, **options) -> str:
    done = subprocess.run(command, capture_output=True, text=True, cwd=options.pop("cwd", ROOT), **options)
    if done.returncode:
        raise Stop(f"{' '.join(command[:3])}: {(done.stderr or done.stdout).strip()[-600:]}")
    return done.stdout.strip()


class Steps:
    """Runs programs side by side, keeps what they say and how long they took."""

    def __init__(self, logs: Path):
        self.logs = logs
        self.running: dict[str, tuple[subprocess.Popen, float]] = {}
        self.waiting: list[tuple[Path, str, tuple[str, ...]]] = []
        self.took: list[tuple[str, float]] = []
        logs.mkdir(parents=True, exist_ok=True)

    def start(self, name: str, *command: str, **environment: str) -> None:
        print(f"→ {name}", flush=True)
        with (self.logs / f"{name.replace(' ', '-')}.log").open("w") as log:
            program = subprocess.Popen(
                command, cwd=ROOT, stdout=log, stderr=subprocess.STDOUT, start_new_session=True,
                env={**os.environ, **SETTINGS, **environment})
        self.running[name] = (program, time.monotonic())

    def start_after(self, file: Path, name: str, *command: str) -> None:
        """As soon as this file is there, which one of the others makes."""
        self.waiting.append((file, name, command))

    def finish(self) -> None:
        """Waits for all. The first that is red ends the others."""
        while self.running or self.waiting:
            for one in [one for one in self.waiting if one[0].exists()]:
                self.waiting.remove(one)
                self.start(one[1], *one[2])
            if not self.running:
                raise Stop(f"{self.waiting[0][1]}: nothing made {self.waiting[0][0]}.")
            for name, (program, begun) in list(self.running.items()):
                code = program.poll()
                if code is None:
                    continue
                del self.running[name]
                self.took.append((name, time.monotonic() - begun))
                if code:
                    self.stop()
                    log = self.logs / f"{name.replace(' ', '-')}.log"
                    tail = "\n".join(log.read_text(errors="replace").splitlines()[-25:])
                    raise Stop(f"{name}: not green (code {code}).\n{tail}\nAll of it: {log}")
                print(f"  {name}: {self.took[-1][1]:.0f} s", flush=True)
            time.sleep(0.2)

    def stop(self) -> None:
        for program, _ in self.running.values():
            # The whole group: a build script leaves its compiler behind otherwise.
            try:
                os.killpg(program.pid, signal.SIGTERM)
            except (ProcessLookupError, PermissionError):  # Ended by itself; macOS says the second.
                pass
            program.wait()
        self.running.clear()
        self.waiting.clear()

    @contextmanager
    def timed(self, name: str):
        print(f"→ {name}", flush=True)
        begun = time.monotonic()
        yield
        self.took.append((name, time.monotonic() - begun))
        print(f"  {name}: {self.took[-1][1]:.0f} s", flush=True)


def hdiutil(*words: str) -> None:
    """macOS says "Resource busy" for some moments after a program in the image has ended."""
    for pause in (1, 2, 4, 8, None):
        try:
            said("hdiutil", *words)
            return
        except Stop:
            if pause is None:
                raise
            time.sleep(pause)


def forget(app: Path) -> None:
    """macOS remembers every app it saw, with the image it lay in. At the next login it can open that
    image by itself and start the old app instead of the installed one."""
    with suppress(OSError):  # No such program outside macOS.
        subprocess.run([LSREGISTER, "-u", str(app.resolve())], capture_output=True)


@contextmanager
def app_in(image: Path):
    """The app inside a DMG."""
    # Not a TemporaryDirectory: that deletes what is in it, and an image may still be.
    folder = tempfile.mkdtemp()
    try:
        hdiutil("attach", str(image), "-nobrowse", "-readonly", "-mountpoint", folder)
        try:
            yield Path(folder) / "OpenRamble.app"
        finally:
            forget(Path(folder) / "OpenRamble.app")
            try:
                hdiutil("detach", folder)
            except Stop as trouble:  # Nobody writes into it, and no version should wait for that.
                print(f"  {image.name} stays open in {folder}: {trouble}", flush=True)
    finally:
        with suppress(OSError):
            os.rmdir(folder)


# --- The three questions -----------------------------------------------------


def test_dictation(steps: Steps, sha: str) -> None:
    """GitHub's Linux machines had the time since the push, and this Mac has some once it has compiled."""
    shutil.rmtree(ARCHIVE, ignore_errors=True)
    steps.start("dictation tests", sys.executable, "-u", "scripts/ci/dictation.py", sha,
                str(ARCHIVE / "Products/Applications/OpenRamble.app"))


VERIFY = """
import CryptoKit
import Foundation
let words = CommandLine.arguments
let key = try Curve25519.Signing.PublicKey(rawRepresentation: Data(base64Encoded: words[1])!)
let image = try Data(contentsOf: URL(fileURLWithPath: words[3]), options: .alwaysMapped)
exit(key.isValidSignature(Data(base64Encoded: words[2])!, for: image) ? 0 : 1)
"""


def accepts(old: Path, new: Path, image: Path, signature: str) -> None:
    """What Sparkle asks inside the version that people have, asked with that version's own answers."""
    before = plistlib.loads((old / "Contents/Info.plist").read_bytes())
    after = plistlib.loads((new / "Contents/Info.plist").read_bytes())
    for key in ("CFBundleIdentifier", "SUFeedURL", "SUPublicEDKey"):
        if before[key] != after[key]:
            raise Stop(f"{key} changed from {before[key]} to {after[key]}: people would never get another update.")
    if [int(n) for n in after["CFBundleVersion"].split(".")] <= [int(n) for n in before["CFBundleVersion"].split(".")]:
        raise Stop(f"Build {after['CFBundleVersion']} is not newer than {before['CFBundleVersion']}.")
    if subprocess.run(["swift", "-", before["SUPublicEDKey"], signature, str(image)], input=VERIFY, text=True).returncode:
        raise Stop("The version that people have does not accept the signature of this update.")
    # The same signer and the same identity. On it hangs the permission to type, too.
    asked = subprocess.run(["codesign", "-d", "-r-", str(old)], capture_output=True, text=True).stdout
    requirement = re.search(r"^(?:# )?designated => (.+)$", asked, re.M)
    if not requirement:
        raise Stop("The version that people have does not say whom it trusts.")
    said("codesign", "--verify", "--strict", f"-R={requirement[1]}", str(new))


def version_people_have(feed: str) -> Path:
    normal = next(entry for entry in entries(feed) if not entry["channel"])
    image = HOME / f"OpenRamble-{normal['build']}.dmg"
    if not image.exists():
        HOME.mkdir(parents=True, exist_ok=True)
        with urllib.request.urlopen(normal["url"], timeout=120) as answer, tempfile.NamedTemporaryFile(
                dir=HOME, delete=False) as part:
            shutil.copyfileobj(answer, part)
        Path(part.name).rename(image)
    return image


# --- Publishing --------------------------------------------------------------


def change_feed(message: str, **environment: str) -> None:
    """Commits a change of the feed to main, and does it again if somebody was faster."""
    with tempfile.TemporaryDirectory() as folder:
        place = Path(folder) / "feed"
        said("git", "fetch", "--quiet", "origin", "main")
        said("git", "worktree", "add", "--quiet", "--detach", str(place), "origin/main")
        try:
            for _ in range(5):
                said(sys.executable, str(ROOT / "scripts/update-appcast.py"), cwd=place,
                     env={**os.environ, "APPCAST": "docs/appcast.xml", **environment})
                said("git", "commit", "--quiet", "-m", message, "docs/appcast.xml", cwd=place)
                pushed = subprocess.run(["git", "push", "--quiet", "origin", "HEAD:main"],
                                        cwd=place, capture_output=True, text=True)
                if pushed.returncode == 0:
                    return
                said("git", "fetch", "--quiet", "origin", "main", cwd=place)
                said("git", "reset", "--quiet", "--hard", "origin/main", cwd=place)
            raise Stop(f"The feed was not published: {pushed.stderr.strip()[-400:]}")
        finally:
            said("git", "worktree", "remove", "--force", str(place))


def live_feed() -> str:
    with urllib.request.urlopen(f"{FEED}?{time.time():.0f}", timeout=30) as answer:
        return answer.read().decode()


def wait_until(number: str, offered: bool, seconds: float = 300) -> None:
    deadline = time.monotonic() + seconds
    while time.monotonic() < deadline:
        try:
            found = [entry for entry in entries(live_feed()) if entry["build"] == number]
            if offered and found:
                urllib.request.urlopen(urllib.request.Request(found[0]["url"], method="HEAD"), timeout=30).close()
                return
            if not offered and not found:
                return
        except OSError:
            pass
        time.sleep(5)
    raise Stop(f"After {seconds / 60:.0f} minutes the feed still {'lacks' if offered else 'offers'} {number}. "
               "Look at the Pages of the repository.")


def publish(number: str, version: str, image: Path, signature: str, notes: str, sha: str, more: list[Path]) -> None:
    tag = f"early-{number}"
    with tempfile.NamedTemporaryFile("w", suffix=".md") as text:
        text.write(notes)
        text.flush()
        # The image before the feed that points at it. A pre-release, so that
        # "the latest release" stays the normal version.
        said("gh", "release", "create", tag, str(image), *map(str, more), "--repo", REPOSITORY, "--target", sha,
             "--prerelease", "--title", f"{version} early {number}", "--notes-file", text.name)
        change_feed(
            f"early version: {version} ({number})", NOTES_PATH=text.name, VERSION=version, BUILD=number,
            MIN_OS="14.0", FEED_URL=FEED, DMG_URL=f"{DOWNLOADS}/{tag}/{image.name}", LENGTH=str(image.stat().st_size),
            SIGNATURE=signature, APP_NAME="OpenRamble", KEEP_ITEMS="1", CHANNEL="early", HARDWARE="arm64")
    wait_until(number, offered=True)


def add_symbols(number: str, symbols: Path) -> None:
    for again in (1, 2, 3):
        try:
            said("gh", "release", "upload", f"early-{number}", str(symbols), "--clobber", "--repo", REPOSITORY)
            return
        except Stop as trouble:
            if again == 3:
                HOME.mkdir(parents=True, exist_ok=True)
                kept = shutil.copy(symbols, HOME / symbols.name)
                print(f"{number} is out, but its symbols are not at GitHub: {trouble}\nThey are here: {kept}", flush=True)


def take_out(number: str) -> None:
    change_feed(f"early version {number} is no longer offered", TAKE_OUT=number)
    wait_until(number, offered=False)


THE_REST = "packages", "mac-core", "mac-app"


def test_the_rest(number: str, sha: str) -> None:
    """Everything else, once it is out. Red takes it out again."""
    print("→ It is out. The rest of the tests run now", flush=True)
    try:
        left = [part for part in THE_REST
                if said("python3", "scripts/ci/proof.py", "state", part, sha) != "green"]
        if left and subprocess.run(["./scripts/check.sh", *left], cwd=ROOT, env={**os.environ, **SETTINGS}).returncode:
            raise Stop("a test is red")
    except Stop as trouble:
        take_out(number)
        raise Stop(f"{number} is no longer offered: {trouble}.\nThose who have it get the last good one with:"
                   "\n  ./scripts/early.py back early-NUMBER   or   back vVERSION") from None


# --- The way -----------------------------------------------------------------


def ready() -> tuple[str, str]:
    """The commit, and the feed as it is. Everything that would stop the way later stops it here."""
    if said("git", "status", "--porcelain"):
        raise Stop("There are changes that are not committed. An early version is made of a commit.")
    said("git", "fetch", "--quiet", "origin")
    sha = said("git", "rev-parse", "HEAD")
    if not said("git", "branch", "--remotes", "--contains", sha):
        raise Stop("This commit is not on GitHub. Push it first: the program is public, and so is its source."
                   "\n  git push origin HEAD:refs/heads/early/NAME   also tests it there, beside all others")
    check_keys()
    if (ROOT / READS_WITH_TRANSCRIBE).exists() and not shutil.which("cmake"):
        raise Stop("This version compiles transcribe.cpp, and cmake is not installed (brew install cmake).")
    lacks = subprocess.run([sys.executable, "scripts/ci/proof.py", "weights"], capture_output=True, text=True, cwd=ROOT)
    if lacks.returncode:
        raise Stop("These files are not public and not here, or not the ones this code was made with:\n"
                   f"{lacks.stdout or lacks.stderr}".rstrip())
    return sha, said("git", "show", "origin/main:docs/appcast.xml")


def one_at_a_time() -> None:
    """Waits for another early version on this Mac. The lock lasts as long as this process, also through execv."""
    HOME.mkdir(parents=True, exist_ok=True)
    lock = os.open(HOME / "lock", os.O_RDWR | os.O_CREAT)
    os.set_inheritable(lock, True)
    try:
        fcntl.lockf(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError:
        print("Another early version is being made here. This one begins when it is done.", flush=True)
        fcntl.lockf(lock, fcntl.LOCK_EX)


def lay_out(sha: str, from_nothing: bool) -> None:
    """Puts the commit into the folder of early versions. git writes only the files that differ, so
    whatever was compiled from the others stays good."""
    kept = subprocess.run(["git", "-C", str(FOLDER), "rev-parse", "--show-toplevel"], capture_output=True, text=True)
    if from_nothing or kept.returncode or Path(kept.stdout.strip()).resolve() != FOLDER.resolve():
        shutil.rmtree(FOLDER, ignore_errors=True)
        # By force, because git still knows the folder that is gone. Never `git worktree prune`:
        # it forgets every other missing worktree too, and with it commits that no branch holds.
        said("git", "worktree", "add", "--quiet", "--force", "--detach", str(FOLDER), sha)
    said("git", "fetch", "--quiet", "origin", cwd=FOLDER)
    said("git", "checkout", "--quiet", "--force", "--detach", sha, cwd=FOLDER)
    said("git", "clean", "-qfd", cwd=FOLDER)
    # What git ignores is not from this commit: the weights are taken from where it was asked,
    # and the other recognizer goes if this version doesn't read with it.
    here, there = ROOT / NOT_PUBLIC, FOLDER / NOT_PUBLIC
    names = said("git", "ls-files", "--others", "--ignored", "--exclude-standard", "--", "*.bin", cwd=here) if here.is_dir() else ""
    if there.is_dir():
        for old in said("git", "ls-files", "--others", "--ignored", "--exclude-standard", "--", "*.bin", cwd=there).splitlines():
            if old not in names.splitlines():
                (there / old).unlink()
    for name in names.splitlines():
        if not (there / name).exists() or (there / name).read_bytes() != (here / name).read_bytes():
            shutil.copy2(here / name, there / name)
    if not (FOLDER / READS_WITH_TRANSCRIBE).exists():
        for left in WITH_TRANSCRIBE:
            shutil.rmtree(FOLDER / left) if (FOLDER / left).is_dir() else (FOLDER / left).unlink(missing_ok=True)


def go_on_in_the_folder(words: list[str], from_nothing: bool) -> None:
    """In a fresh checkout everything is compiled, for ten minutes. In this one, what has changed."""
    if ROOT.resolve() == FOLDER.resolve():
        return
    sha, _ = ready()
    lay_out(sha, from_nothing)
    print(f"→ In {FOLDER}, where the last one was made", flush=True)
    os.chdir(FOLDER)
    os.execv(sys.executable, [sys.executable, str(FOLDER / "scripts/early.py"),
                              *(word for word in words if word != "--from-nothing")])


def check_keys() -> None:
    for name in SETTINGS:
        SETTINGS[name] = os.environ.get(name) or SETTINGS[name]
    if not Path(SETTINGS["SPARKLE_KEY_PATH"]).is_file():
        raise Stop(f"No update key at {SETTINGS['SPARKLE_KEY_PATH']}. It is permanent: find it, never make a new one.")
    if next(Path(SETTINGS["WAI_MODELS_ROOT"]).rglob("*.gguf"), None) is None:
        raise Stop(f"No model under {SETTINGS['WAI_MODELS_ROOT']}: the finished app could not dictate.")
    said("gh", "auth", "status")


def number_for(feed: str, project: str) -> str:
    out = entries(feed)
    tags = re.findall(r"refs/tags/early-([0-9]+\.[0-9]+)$", said("git", "ls-remote", "--tags", "origin", "early-*"), re.M)
    return next_number([e["build"] for e in out if not e["channel"]],
                       tags + [e["build"] for e in out if e["channel"]], project)


def signed(image: Path) -> str:
    key = SETTINGS["SPARKLE_KEY_PATH"]
    tool = str(SIGN_UPDATE if SIGN_UPDATE.exists() else shutil.which("sign_update") or SIGN_UPDATE)
    return said(tool, "-p", "--ed-key-file", key, str(image))


def packed(steps: Steps, version: str) -> Path:
    """Where the image will be. Once it is packed, nothing changes in its app any more: that is opened
    while Apple still looks at the image."""
    image = IMAGE / f"OpenRamble-{version}.dmg"
    image.unlink(missing_ok=True)
    steps.start_after(image, "opens in an empty home", "./scripts/open-in-an-empty-home.sh",
                      str(ARCHIVE / "Products/Applications/OpenRamble.app"))
    return image


def check_finished(steps: Steps, image: Path, feed: str) -> str:
    with steps.timed("people's version accepts it"):
        signature = signed(image)
        with app_in(version_people_have(feed)) as old, app_in(image) as new:
            accepts(old, new, image, signature)
    forget(ARCHIVE / "Products/Applications/OpenRamble.app")
    forget(ROOT / "artifacts/early/derived/Build/Products/Release/OpenRamble.app")
    return signature


def fingerprint(file: Path) -> str:
    return hashlib.sha256(file.read_bytes()).hexdigest()


def keep_tried(number: str, sha: str, image: Path, symbols: Path) -> None:
    shutil.rmtree(TRIED, ignore_errors=True)
    TRIED.mkdir(parents=True)
    kept = shutil.copy(symbols, TRIED)
    (TRIED / "made.json").write_text(json.dumps({
        "build": number, "commit": sha, "image": str(image), "sha256": fingerprint(image), "symbols": str(kept)}))


def tried_before(number: str, sha: str) -> tuple[Path, Path] | None:
    """The image that --try made of this commit under this number, and its symbols. All that is asked
    before a version goes out was green for it, so it goes out as it is."""
    try:
        made = json.loads((TRIED / "made.json").read_text())
        image, symbols = Path(made["image"]), Path(made["symbols"])
        same = (made["build"], made["commit"], made["sha256"]) == (number, sha, fingerprint(image))
    except (OSError, ValueError, KeyError):
        return None
    return (image, symbols) if same and symbols.exists() else None


def make(steps: Steps, number: str, sha: str, version: str, folder: str) -> tuple[Path, Path]:
    """The signed image and its symbols, with the tests of dictation and the first start beside them."""
    parts, more = ["build-ffi.sh", "build-dmg.sh"], {}
    if (ROOT / READS_WITH_TRANSCRIBE).exists():
        parts, more = ["build-ffi.sh", "build-cohere-ear.sh", "build-dmg.sh"], {"WITH_TRANSCRIBE_CPP": "1"}
    try:
        steps.start("surfaces", "bash", "-c", "./scripts/check-network-surface.sh && ./scripts/check-diagnostics-surface.sh")
        test_dictation(steps, sha)
        image = packed(steps, version)
        steps.start_after(image, "its symbols", sys.executable, "scripts/archive-release-symbols.py",
                          str(ARCHIVE), folder, "--commit", sha)
        steps.start("the signed image", "bash", "-c", " && ".join(f"./scripts/{part}" for part in parts),
                    FFI_PLATFORMS="macos", APPLE_SILICON_ONLY="1", BUILD_NUMBER_OVERRIDE=number,
                    REQUIRE_NOTARIZATION="1", **more)
        steps.finish()
    finally:
        steps.stop()
    if said("git", "rev-parse", "HEAD") != sha or said("git", "status", "--porcelain"):
        raise Stop("The files changed while it was built. Start again.")
    return image, next(Path(folder).glob("*.zip"))


def branches_are_done(number: str, sha: str) -> None:
    """A branch early/... held the commit while GitHub tested it. Now the version's tag does."""
    def at_github(what: str) -> list[list[str]]:
        return [line.split("\t") for line in said("git", "ls-remote", "origin", what).splitlines()]
    with suppress(Stop):
        if [sha, f"refs/tags/early-{number}"] not in at_github(f"refs/tags/early-{number}"):
            return
        for held, branch in at_github("refs/heads/early/*"):
            if held == sha:  # And only if nobody has pushed something else to it since.
                said("git", "push", "--quiet", f"--force-with-lease={branch}:{sha}", "origin", f":{branch}")


def forward(trying: bool, say: str, rest_elsewhere: bool = False) -> None:
    sha, feed = ready()
    project = (ROOT / "apps/macos/project.yml").read_text()
    version = project_value("MARKETING_VERSION", project)
    number = number_for(feed, project_value("CURRENT_PROJECT_VERSION", project))
    written = ROOT / f"docs/release-notes/{version}.md"
    if not written.exists():
        raise Stop(f"Nobody could read what is new: write docs/release-notes/{version}.md.")
    notes = (f"{say.strip()}\n\n" if say else "") + written.read_text()
    print(f"→ {version}, early version {number}, from {sha[:8]}")

    steps = Steps(HOME / f"logs/{number}")
    begun = time.monotonic()
    # The symbols are kept with the pre-release only. A copy here would refuse the second try after
    # a failed one: the same number, and a program that was signed a minute later.
    with tempfile.TemporaryDirectory() as folder:
        ready_made = None if trying else tried_before(number, sha)
        if ready_made:
            print("→ Nothing is built again: this is the image that --try made")
        image, symbols = ready_made or make(steps, number, sha, version, folder)
        signature = check_finished(steps, image, feed)
        if trying:
            keep_tried(number, sha, image, symbols)
        else:
            with steps.timed("publishing"):
                publish(number, version, image, signature, notes, sha, [])
        report(steps, number, sha, time.monotonic() - begun, trying)
        # Three times as large as the image, and nobody who updates waits for them.
        if not trying:
            add_symbols(number, symbols)
            branches_are_done(number, sha)
    if rest_elsewhere and not trying:
        print("→ It is out. The rest of the tests is for another Mac:"
              f"\n  ./scripts/check.sh {' '.join(THE_REST)}   on {sha}"
              "\nIf one is red there, it leaves the feed with:"
              f"\n  ./scripts/early.py take-out {number}")
    elif not trying:
        test_the_rest(number, sha)
        print("Everything else is green too.")


def back(tag: str) -> None:
    """The program of an older version, under a new number."""
    said("git", "fetch", "--quiet", "origin")
    check_keys()
    feed = said("git", "show", "origin/main:docs/appcast.xml")
    number = number_for(feed, project_value("CURRENT_PROJECT_VERSION", (ROOT / "apps/macos/project.yml").read_text()))
    steps = Steps(HOME / f"logs/{number}")
    begun = time.monotonic()
    with tempfile.TemporaryDirectory() as folder:
        # With the notices that 0.72 and the first early version had beside the program. Later
        # ones have them inside.
        said("gh", "release", "download", tag, "--repo", REPOSITORY, "--pattern", "OpenRamble-*.dmg",
             "--pattern", "LICENSES-*.txt", "--dir", folder)
        with app_in(next(Path(folder).glob("*.dmg"))) as old:
            version = plistlib.loads((old / "Contents/Info.plist").read_bytes())["CFBundleShortVersionString"]
            print(f"→ {tag} comes out again as early version {number}")
            image = packed(steps, version)
            steps.start("the signed image", "./scripts/build-dmg.sh", FROM_APP=str(old), APPLE_SILICON_ONLY="1",
                        BUILD_NUMBER_OVERRIDE=number, REQUIRE_NOTARIZATION="1")
            steps.finish()
        signature = check_finished(steps, image, feed)
        said("git", "fetch", "--quiet", "origin", "tag", tag)
        sha = said("git", "rev-list", "-n", "1", tag)
        notes = f"This is {tag.replace('early-', 'early version ')} again. The one after it had a fault.\n"
        notices = list(Path(folder).glob("LICENSES-*.txt"))
        for one in notices:
            notes += f"\nLicences of further libraries in the app: [{one.name}]({DOWNLOADS}/early-{number}/{one.name}).\n"
        with steps.timed("publishing"):
            publish(number, version, image, signature, notes, sha, notices)
    report(steps, number, sha, time.monotonic() - begun, False)


def report(steps: Steps, number: str, sha: str, seconds: float, trying: bool) -> None:
    HOME.mkdir(parents=True, exist_ok=True)
    with (HOME / "times.jsonl").open("a") as log:
        log.write(json.dumps({"build": number, "commit": sha, "at": time.strftime("%FT%TZ", time.gmtime()),
                              "seconds": round(seconds), "tried_only": trying,
                              "steps": {name: round(took) for name, took in steps.took}}) + "\n")
    print(f"\n{'Ready, and not published' if trying else 'Out'}: early version {number}, "
          f"{seconds / 60:.1f} minutes after the start.")


def as_a_guest() -> None:
    """Somebody may be working on this Mac."""
    # Their dictation goes first, also while every processor compiles. Alone, this costs nothing.
    os.nice(20)
    # A Mac that falls asleep in the middle stops the upload to Apple.
    if shutil.which("caffeinate"):
        subprocess.Popen(["caffeinate", "-ims", "-w", str(os.getpid())])


def main(words: list[str]) -> int:
    if words[:1] == ["back"] and len(words) == 2:
        back(words[1])
    elif words[:1] == ["take-out"] and len(words) == 2:
        take_out(words[1])
        print(f"{words[1]} is no longer offered.")
    else:
        parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
        parser.add_argument("--try", dest="trying", action="store_true", help="build and check, publish nothing")
        parser.add_argument("--from-nothing", action="store_true", help="compile everything again")
        parser.add_argument("--rest-elsewhere", action="store_true", help="leave the tests that come afterwards to another Mac")
        parser.add_argument("--say", default="", help="what is new in this one, before the notes of the version")
        asked = parser.parse_args(words)
        one_at_a_time()
        go_on_in_the_folder(words, asked.from_nothing)
        forward(asked.trying, asked.say, asked.rest_elsewhere)
    return 0


if __name__ == "__main__":
    try:
        as_a_guest()
        sys.exit(main(sys.argv[1:]))
    except Stop as trouble:
        print(f"\n{trouble}", file=sys.stderr)
        sys.exit(1)
