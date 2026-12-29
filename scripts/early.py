#!/usr/bin/env python3
"""An early version for the Mac: from a finished change to the people who want it, in minutes.

    early.py                    build, check and publish the commit that is checked out here
    early.py --try              everything but publishing; the next call without it publishes that image
    early.py --after-round      build and check, wait for the word about the round of tests, then publish
    early.py here               put the finished image that waits onto this Mac already
    early.py word green         say it for the commit that is checked out here, or `word red`, where gh is signed in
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
Only building needs this Mac for itself. A finished image waits beside the next one's build.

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
import importlib.util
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
from typing import NamedTuple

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
APPLICATIONS = Path("/Applications")
# Finished images that are not out yet, each with its symbols in a folder named after its number.
TRIED = "tried"
# How another machine says what came of its round of tests: a status of the commit at GitHub,
# which only somebody who may push can set.
ROUND = "round"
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


def fetch(*what: str, cwd: Path | None = None) -> None:
    """Another version may be fetching the same branch at this moment, and git allows only one."""
    for pause in (1, 3, None):
        try:
            said("git", "fetch", "--quiet", "origin", *what, cwd=cwd or ROOT)
            return
        except Stop:
            if pause is None:
                raise
            time.sleep(pause)


def change_feed(message: str, **environment: str) -> None:
    """Commits a change of the feed to main, and does it again if somebody was faster."""
    with tempfile.TemporaryDirectory() as folder:
        place = Path(folder) / "feed"
        fetch("main")
        said("git", "worktree", "add", "--quiet", "--detach", str(place), "origin/main")
        try:
            for _ in range(5):
                # Main's own script: the folder this began in may hold the next version already.
                said(sys.executable, str(place / "scripts/update-appcast.py"), cwd=place,
                     env={**os.environ, "APPCAST": "docs/appcast.xml", **environment})
                said("git", "commit", "--quiet", "-m", message, "docs/appcast.xml", cwd=place)
                pushed = subprocess.run(["git", "push", "--quiet", "origin", "HEAD:main"],
                                        cwd=place, capture_output=True, text=True)
                if pushed.returncode == 0:
                    return
                fetch("main", cwd=place)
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


# --- The round of tests on another machine -----------------------------------


def say_word(word: str, sha: str) -> None:
    state = {"green": "success", "red": "failure"}.get(word)
    if not state:
        raise Stop("The word is green or red.")
    sha = said("git", "rev-parse", "--verify", f"{sha}^{{commit}}")
    said("gh", "api", "-X", "POST", f"repos/{REPOSITORY}/statuses/{sha}", "-f", f"state={state}",
         "-f", f"context={ROUND}", "-f", f"description=Our own Mac says {word}")
    print(f"{sha[:8]}: the round is {word}.")


def word_about(sha: str) -> str:
    """The newest word: success, failure, or nothing yet."""
    told = json.loads(said("gh", "api", f"repos/{REPOSITORY}/commits/{sha}/statuses?per_page=100"))
    return next((one["state"] for one in told if one["context"] == ROUND), "")


def wait_for_round(sha: str, minutes: float = 60, pause: float = 5) -> None:
    deadline = time.monotonic() + minutes * 60
    while time.monotonic() < deadline:
        word = ""
        with suppress(Stop, ValueError):  # A moment without network.
            word = word_about(sha)
        if word == "success":
            return
        if word:
            raise Stop("The round of tests is red, so nothing goes out. If that word was wrong, say `word green` and"
                       " start this again: the image is kept.")
        time.sleep(pause)
    raise Stop(f"Nobody said in {minutes:.0f} minutes what came of the round of tests. The image is kept for a day:"
               " start this again when it is green.")


# --- The way -----------------------------------------------------------------


def ready() -> tuple[str, str]:
    """The commit, and the feed as it is. Everything that would stop the way later stops it here."""
    if said("git", "status", "--porcelain"):
        raise Stop("There are changes that are not committed. An early version is made of a commit.")
    fetch()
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


def one_at_a_time(what: str = "lock", otherwise: str = "Another early version is being made here. This one begins when it is done.") -> None:
    """Waits for another early version on this Mac. The lock lasts as long as this process, also
    through execv, or until `next_one`."""
    HOME.mkdir(parents=True, exist_ok=True)
    lock = os.open(HOME / what, os.O_RDWR | os.O_CREAT)
    os.set_inheritable(lock, True)
    try:
        fcntl.lockf(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError:
        print(otherwise, flush=True)
        fcntl.lockf(lock, fcntl.LOCK_EX)


def next_one(what: str = "lock") -> None:
    with (HOME / what).open("a") as lock:
        fcntl.lockf(lock, fcntl.LOCK_UN)


def lay_out(sha: str, from_nothing: bool) -> None:
    """Puts the commit into the folder of early versions. git writes only the files that differ, so
    whatever was compiled from the others stays good."""
    kept = subprocess.run(["git", "-C", str(FOLDER), "rev-parse", "--show-toplevel"], capture_output=True, text=True)
    if from_nothing or kept.returncode or Path(kept.stdout.strip()).resolve() != FOLDER.resolve():
        shutil.rmtree(FOLDER, ignore_errors=True)
        # By force, because git still knows the folder that is gone. Never `git worktree prune`:
        # it forgets every other missing worktree too, and with it commits that no branch holds.
        said("git", "worktree", "add", "--quiet", "--force", "--detach", str(FOLDER), sha)
    fetch(cwd=FOLDER)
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


def number_for(feed: str, project: str, waiting: list[str] = []) -> str:
    out = entries(feed)
    tags = re.findall(r"refs/tags/early-([0-9]+\.[0-9]+)$", said("git", "ls-remote", "--tags", "origin", "early-*"), re.M)
    return next_number([e["build"] for e in out if not e["channel"]],
                       tags + [e["build"] for e in out if e["channel"]] + waiting, project)


def parts(number: str) -> tuple[int, ...]:
    return tuple(map(int, number.split(".")))


def still_good(number: str, following: str) -> bool:
    """Whether an image with this number inside may still go out, when the next one would be `following`."""
    mine, next_one = parts(number), parts(following)
    return mine[0] == next_one[0] and mine >= next_one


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


def check_finished(steps: Steps, image: Path, feed: str, signature: str = "") -> str:
    with steps.timed("people's version accepts it"):
        signature = signature or signed(image)
        with app_in(version_people_have(feed)) as old, app_in(image) as new:
            accepts(old, new, image, signature)
    forget(ARCHIVE / "Products/Applications/OpenRamble.app")
    forget(ROOT / "artifacts/early/derived/Build/Products/Release/OpenRamble.app")
    return signature


def fingerprint(file: Path) -> str:
    return hashlib.sha256(file.read_bytes()).hexdigest()


class Made(NamedTuple):
    """A finished image. All that is asked before a version goes out was green for it."""
    number: str
    commit: str
    image: Path
    symbols: Path
    signature: str
    sha256: str


def kept() -> list[Made]:
    found = []
    for note in (HOME / TRIED).glob("*/made.json"):
        with suppress(OSError, ValueError, TypeError):
            made = Made(**json.loads(note.read_text()))
            made = made._replace(image=Path(made.image), symbols=Path(made.symbols))
            if made.symbols.exists() and fingerprint(made.image) == made.sha256:
                found.append(made)
    return found


def keep(number: str, sha: str, image: Path, symbols: Path, signature: str) -> Made:
    """Away from the folder it was built in, where the next one is built meanwhile."""
    forget_old_ones()
    place = HOME / TRIED / number
    shutil.rmtree(place, ignore_errors=True)
    place.mkdir(parents=True)
    made = Made(number, sha, Path(shutil.copy(image, place)), Path(shutil.copy(symbols, place)), signature,
                fingerprint(image))
    (place / "made.json").write_text(json.dumps(made._asdict(), default=str))
    return made


def finished_before(sha: str, following: str) -> Made | None:
    """The newest image of this commit that may still go out."""
    return max((made for made in kept() if made.commit == sha and still_good(made.number, following)),
               key=lambda made: parts(made.number), default=None)


def swap_in():
    """The program that changes the installed Ramble in one step. Only `here` needs it."""
    spec = importlib.util.spec_from_file_location("swap_in", ROOT / "scripts/swap-in.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def here(number: str = "") -> None:
    """The person at this Mac tries a version first: before its round of tests is through, and before
    others are offered it. Its number stays, so the feed doesn't offer them the same one again."""
    waiting = [made for made in kept() if number in ("", made.number)]
    if not waiting:
        raise Stop("No such image waits here. `early.py --try` or `--after-round` makes one.")
    made = max(waiting, key=lambda one: parts(one.number))
    swap = swap_in()
    mac = swap.Mac(APPLICATIONS, swap.INSTALLED, opens=True)
    installed = swap.info_of(mac.app)["CFBundleVersion"]
    if parts(installed) >= parts(made.number):
        raise Stop(f"This Mac has {installed} already, and {made.number} is not newer.")
    if any((swap.DATA / "Recordings/.incomplete").glob("*")):
        raise Stop("Ramble is recording. Quitting it would ask a question on the screen. Try again afterwards.")
    before = HOME / "before-here/OpenRamble.app"
    shutil.rmtree(before.parent, ignore_errors=True)
    before.parent.mkdir(parents=True)
    swap.clone(mac.app, before)
    with app_in(made.image) as new:
        was_open = mac.running()
        if was_open:
            mac.quit()
        try:
            mac.put(new)
        except swap.Refused as trouble:
            if was_open:
                mac.stays_open()
            raise Stop(f"{trouble} The old one is still there.") from None
    if was_open and not mac.stays_open():
        mac.put(before)
        raise Stop(f"{made.number} does not stay open on this Mac. {installed} is back"
                   f"{' and open.' if mac.stays_open() else ', but does not stay open either.'}")
    print(f"This Mac has {made.number} now, from {made.commit[:8]}. Before it was {installed}, which lies in {before}.")


def forget_old_ones() -> None:
    """After a day nobody publishes an image any more. Not sooner: it may be on its way right now."""
    for place in (HOME / TRIED).glob("*"):
        if time.time() - place.stat().st_mtime > 24 * 3600:
            shutil.rmtree(place) if place.is_dir() else place.unlink()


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


def waits_already() -> bool:
    """Whether the commit that is checked out here has a finished image, so that nothing has to be built."""
    sha = said("git", "rev-parse", "HEAD")
    if not any(made.commit == sha for made in kept()):
        return False
    project = (ROOT / "apps/macos/project.yml").read_text()
    return bool(finished_before(sha, number_for(ready()[1], project_value("CURRENT_PROJECT_VERSION", project))))


def forward(trying: bool, say: str, rest_elsewhere: bool = False, after_round: bool = False) -> None:
    sha, feed = ready()
    project = (ROOT / "apps/macos/project.yml").read_text()
    version, build = project_value("MARKETING_VERSION", project), project_value("CURRENT_PROJECT_VERSION", project)
    written = ROOT / f"docs/release-notes/{version}.md"
    if not written.exists():
        raise Stop(f"Nobody could read what is new: write docs/release-notes/{version}.md.")
    notes = (f"{say.strip()}\n\n" if say else "") + written.read_text()
    made = None if trying else finished_before(sha, number_for(feed, build))
    # A finished one that isn't out yet keeps its number, so two of them can wait side by side.
    number = made.number if made else number_for(feed, build, [one.number for one in kept()])
    print(f"→ {version}, early version {number}, from {sha[:8]}")

    steps = Steps(HOME / f"logs/{number}")
    begun = time.monotonic()
    if made:
        print("→ Nothing is built again: this is the image that --try made")
        check_finished(steps, made.image, feed, made.signature)
    else:
        with tempfile.TemporaryDirectory() as folder:
            image, symbols = make(steps, number, sha, version, folder)
            made = keep(number, sha, image, symbols, check_finished(steps, image, feed))
    if trying:
        report(steps, number, sha, time.monotonic() - begun, True)
        return
    if rest_elsewhere:  # Otherwise the folder is still needed, for the tests that come afterwards.
        next_one()
    if after_round:
        with steps.timed("the round of tests"):
            wait_for_round(sha)
    one_at_a_time("publishing", "Another early version goes out right now. This one follows.")
    try:
        fetch("main")
        if not still_good(number, number_for(said("git", "show", "origin/main:docs/appcast.xml"), build)):
            raise Stop(f"Something newer than {number} is out by now. If this one should still come, start it again:"
                       " it needs a higher number.")
        with steps.timed("publishing"):
            publish(number, version, made.image, made.signature, notes, sha, [])
    finally:
        next_one("publishing")
    report(steps, number, sha, time.monotonic() - begun, False)
    # Three times as large as the image, and nobody who updates waits for them.
    add_symbols(number, made.symbols)
    shutil.rmtree(made.image.parent, ignore_errors=True)
    branches_are_done(number, sha)
    if rest_elsewhere:
        print("→ It is out. The rest of the tests is for another Mac:"
              f"\n  ./scripts/check.sh {' '.join(THE_REST)}   on {sha}"
              "\nIf one is red there, it leaves the feed with:"
              f"\n  ./scripts/early.py take-out {number}")
    else:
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


def inside(log: Path) -> dict[str, int]:
    """What the image waited for longest. Its scripts say when each part began."""
    begun = [(name, 60 * int(minutes) + int(seconds)) for name, minutes, seconds in
             re.findall(r"^→ (.+) \((\d+):(\d\d)\)$", log.read_text(errors="replace"), re.M)] if log.exists() else []
    return {name: after - at for (name, at), (_, after) in zip(begun, begun[1:]) if after - at >= 5}


def report(steps: Steps, number: str, sha: str, seconds: float, trying: bool) -> None:
    HOME.mkdir(parents=True, exist_ok=True)
    with (HOME / "times.jsonl").open("a") as log:
        log.write(json.dumps({"build": number, "commit": sha, "at": time.strftime("%FT%TZ", time.gmtime()),
                              "seconds": round(seconds), "tried_only": trying,
                              "steps": {name: round(took) for name, took in steps.took},
                              **({"inside the image": inside(steps.logs / "the-signed-image.log")}
                                 if any(name == "the signed image" for name, _ in steps.took) else {})}) + "\n")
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
    elif words[:1] == ["here"] and len(words) in (1, 2):
        here(*words[1:])
    elif words[:1] == ["word"] and len(words) in (2, 3):
        say_word(words[1], *(words[2:] or ["HEAD"]))
    else:
        parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
        parser.add_argument("--try", dest="trying", action="store_true", help="build and check, publish nothing")
        parser.add_argument("--from-nothing", action="store_true", help="compile everything again")
        parser.add_argument("--rest-elsewhere", action="store_true", help="leave the tests that come afterwards to another Mac")
        parser.add_argument("--after-round", action="store_true",
                            help="publish as soon as `early.py word green` was said for this commit; its tests run elsewhere")
        parser.add_argument("--say", default="", help="what is new in this one, before the notes of the version")
        asked = parser.parse_args(words)
        rest_elsewhere = asked.rest_elsewhere or asked.after_round
        # What is finished needs neither the folder nor the wait for the one that is built there now.
        if asked.trying or asked.from_nothing or not rest_elsewhere or not waits_already():
            one_at_a_time()
            go_on_in_the_folder(words, asked.from_nothing)
        forward(asked.trying, asked.say, rest_elsewhere, asked.after_round)
    return 0


if __name__ == "__main__":
    try:
        as_a_guest()
        sys.exit(main(sys.argv[1:]))
    except Stop as trouble:
        print(f"\n{trouble}", file=sys.stderr)
        sys.exit(1)
