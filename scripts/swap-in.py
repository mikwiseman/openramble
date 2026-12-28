#!/usr/bin/env python3
"""Puts a private build in the place of the installed Ramble, with one way back.

    ./scripts/swap-in.py prepare OpenRamble.app FOLDER [--version 0.73.0] [--build 154.0.1]
    ./scripts/swap-in.py try FOLDER/OpenRamble.app [--old /Applications/OpenRamble.app]
    ./scripts/swap-in.py in FOLDER/OpenRamble.app [--lips lips.gguf]
    ./scripts/swap-in.py back [--with-old-data]

`prepare` gives the build its number and signs it again. The number decides which updates
Ramble offers: every one that stands above it, and none below.

`try` goes in and back once in a made-up home, with made-up data and settings, and then in
once more with a made-up program that ends at once, after which the old one has to be open
again. It asks macOS for everything that `in` and `back` need, and touches nothing of the
person's.

`in` quits Ramble and keeps the installed program, its data and its settings in
~/.openramble/before-lips. When that copy is whole, the new program goes in and opens. It
works on with the same history, voice, models and settings. The lip switch is off at first.
If the new program doesn't stay open, the old one comes back by itself.

`back` puts the old program back and takes the lip reader out. The switches that the lips
turned on are as before. What was dictated in between stays. Only --with-old-data also
brings back the data as it was, and then the newer data is kept beside it.

The model that learned the voice (Models/Personal) stays where it is. It is never copied.
"""
import argparse
import importlib.util
import os
import pathlib
import plistlib
import shutil
import subprocess
import sys
import tempfile
import time

HERE = pathlib.Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location("private_copy", HERE / "private-copy.py")
private = importlib.util.module_from_spec(spec)
spec.loader.exec_module(private)
run, INSTALLED, NEVER = private.run, private.INSTALLED, private.NEVER

DATA = private.SUPPORT / "OpenRamble"
KEPT = pathlib.Path.home() / ".openramble/before-lips"
READER = "Models/LipReader"
# What `prepare` writes into the program, so that `in` knows it again.
MARK = "RamblePutInBySwapIn"
LIPS_SWITCH = "lipReadingEnabled"
# The lip switch turns the others on (AppState+LipReading, switchOnWhatTheLipsNeed).
OF_THE_LIPS = [LIPS_SWITCH, "knowsYourMouth", "checksWordsTwice", "triesNewThingsEarly", "experimentChoices"]


def info_of(app):
    return plistlib.loads((app / "Contents/Info.plist").read_bytes())


def team_of(app):
    words = subprocess.run(["codesign", "-dvv", str(app)], capture_output=True, text=True).stderr
    return next((line for line in words.splitlines() if line.startswith("TeamIdentifier=")), None)


def clone(old, new):
    run("cp", "-cRp", old, new)


def prepare(source, folder, version, build):
    folder.mkdir(parents=True, exist_ok=True)
    app = folder / "OpenRamble.app"
    if app.exists():
        shutil.rmtree(app)
    run("ditto", source, app)
    file = app / "Contents/Info.plist"
    file.write_bytes(plistlib.dumps(info_of(app) | {
        MARK: True, "CFBundleShortVersionString": version, "CFBundleVersion": build}))
    private.sign(source, app, INSTALLED)
    print(app)


class Mac:
    """Where the programs and the settings are, which `try` has in a folder of its own."""

    def __init__(self, applications, settings, opens):
        self.app = applications / "OpenRamble.app"
        self.settings_name = settings
        self.opens = opens

    def running(self):
        found = subprocess.run(["pgrep", "-f", f"{self.app}/Contents/MacOS/OpenRamble"], capture_output=True, text=True)
        return found.stdout.split() if found.returncode == 0 else []

    def quit(self):
        """As the person would. It finishes what it is doing, and if it stays open, nothing happens."""
        for number in self.running():
            run("swift", "-e", f"import AppKit; _ = NSRunningApplication(processIdentifier: {number})?.terminate(); "
                "RunLoop.main.run(until: Date(timeIntervalSinceNow: 1))")
        for _ in range(20):
            if not self.running():
                return
            time.sleep(1)
        sys.exit("Ramble is still open. Quit it in its menu, then run this again. Nothing was changed.")

    def stays_open(self):
        if not self.opens:
            return True
        # In the background: nobody's work loses the front. For a program that ends at once
        # `open` itself may already say that it failed.
        subprocess.run(["open", "-g", str(self.app)], capture_output=True)
        for _ in range(10):
            time.sleep(1)
        return bool(self.running())

    def settings(self):
        return plistlib.loads(run("defaults", "export", self.settings_name, "-").stdout)

    def write_settings(self, wanted):
        """All of them at once, so that none is lost whether `import` adds or replaces."""
        run("defaults", "import", self.settings_name, "-", input=plistlib.dumps(wanted))
        for key in set(self.settings()) - set(wanted):
            run("defaults", "delete", self.settings_name, key)
        if self.settings() != wanted:
            sys.exit("macOS didn't take the settings as they were given.")

    def put(self, app):
        """The program changes in one step: there is never none, and never half of one."""
        new, old = (self.app.with_name(name) for name in (".OpenRamble.new", ".OpenRamble.old"))
        try:
            for rest in (new, old):
                shutil.rmtree(rest, ignore_errors=True)
            run("ditto", app, new)
            run("codesign", "--verify", "--strict", new)
            os.replace(self.app, old)
            try:
                os.replace(new, self.app)
            except OSError:
                os.replace(old, self.app)
                raise
        except (OSError, subprocess.CalledProcessError) as error:
            shutil.rmtree(new, ignore_errors=True)
            raise Refused(f"macOS didn't let the program be changed ({error}). If it asks, allow it in System Settings, "
                          "Privacy & Security, App Management, for the program that runs this.") from error
        shutil.rmtree(old, ignore_errors=True)


class Refused(Exception):
    pass


def without_personal(folder):
    """Everything in the data folder, one by one, but the model that learned the voice."""
    for item in sorted(folder.iterdir()):
        if item.name != "Models":
            yield pathlib.Path(item.name)
    for item in sorted((folder / "Models").glob("*")):
        if item.name != NEVER:
            yield pathlib.Path("Models") / item.name


def sizes(folder, names):
    found = {}
    for name in names:
        whole = folder / name
        for file in [whole] if whole.is_file() else whole.rglob("*"):
            if file.is_file() and not file.is_symlink():
                found[str(file.relative_to(folder))] = file.stat().st_size
    return found


def keep(mac):
    """The way back. It has its name only when it is whole."""
    unfinished = KEPT.with_name("before-lips.unfinished")
    shutil.rmtree(unfinished, ignore_errors=True)
    (unfinished / "OpenRamble/Models").mkdir(parents=True)
    unfinished.chmod(0o700)
    clone(mac.app, unfinished / "OpenRamble.app")
    names = list(without_personal(DATA))
    for name in names:
        clone(DATA / name, unfinished / "OpenRamble" / name)
    (unfinished / "settings.plist").write_bytes(plistlib.dumps(mac.settings()))
    run("codesign", "--verify", "--strict", unfinished / "OpenRamble.app")
    if sizes(DATA, names) != sizes(unfinished / "OpenRamble", names):
        sys.exit("The copy of the data isn't whole, so nothing was changed.")
    put_aside(KEPT)
    os.replace(unfinished, KEPT)


def put_aside(folder):
    if folder.exists():
        os.replace(folder, folder.with_name(f"{folder.name}-{time.time_ns()}"))


def missing_since(mac):
    """What was there before and isn't now: history, recordings, voice, models and settings."""
    kept, counts = KEPT / "OpenRamble", ("History", "Recordings", "Models", *private.VOICE)
    files = [name for name in without_personal(kept) if name.parts[0] in counts]
    gone = {name.split("/")[0] for name in set(sizes(kept, files)) - set(sizes(DATA, files))}
    return sorted(gone | set(plistlib.loads((KEPT / "settings.plist").read_bytes())) - set(mac.settings()))


def swap_in(mac, app, lips):
    names = [info_of(one).get("CFBundleIdentifier") for one in (app, mac.app) if one.exists()]
    if len(names) < 2 or names[0] != names[1] or not info_of(app).get(MARK):
        sys.exit("This needs an installed Ramble and a program made with `prepare`.")
    if team_of(app) is None or team_of(app) != team_of(mac.app):
        sys.exit("The two aren't signed by the same company, so macOS would take the permissions away. Nothing was changed.")
    mac.quit()
    # A second time only the program is new: the way back leads to what was there first.
    if not (info_of(mac.app).get(MARK) and KEPT.exists()):
        keep(mac)
    print(f"✓ The way back is in {KEPT}")
    if lips:
        folder = DATA / READER
        folder.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(lips, folder / "unfinished")
        os.replace(folder / "unfinished", folder / "lips.gguf")
    settings = mac.settings()
    if settings.get(LIPS_SWITCH):
        mac.write_settings(settings | {LIPS_SWITCH: False})
    try:
        mac.put(app)
    except Refused as why:
        swap_back(mac, False, program=False)
        sys.exit(f"{why} The Ramble from before is in its place.")
    if not mac.stays_open():
        swap_back(mac, False)
        sys.exit("The new Ramble didn't stay open, so the one from before is back.")
    print(f"✓ {mac.app} is the one with lips, {info_of(app)['CFBundleVersion']}")
    gone = missing_since(mac)
    print("✓ History, voice, dictionary, models and settings are all there" if not gone
          else f"! Something of before is missing here: {', '.join(gone)}")


def swap_back(mac, with_old_data, program=True):
    if not (KEPT / "OpenRamble.app").exists():
        sys.exit(f"There is nothing in {KEPT} to go back to.")
    mac.quit()
    if program:
        mac.put(KEPT / "OpenRamble.app")
    before = plistlib.loads((KEPT / "settings.plist").read_bytes())
    mac.write_settings({key: value for key, value in mac.settings().items() if key not in OF_THE_LIPS}
                       | {key: before[key] for key in OF_THE_LIPS if key in before})
    old = KEPT / "OpenRamble"
    if not (old / READER).exists():
        shutil.rmtree(DATA / READER, ignore_errors=True)
    if with_old_data:
        newer = KEPT / "newer-data"
        (newer / "Models").mkdir(parents=True)
        for name in list(without_personal(DATA)):
            shutil.move(DATA / name, newer / name)
        for name in without_personal(old):
            clone(old / name, DATA / name)
    # It stays on this Mac until somebody deletes it. A later `in` makes one of its own.
    put_aside(KEPT)
    if program:
        print(f"✓ The Ramble from before is back, with {'its data from then' if with_old_data else 'everything dictated since'}")
        mac.stays_open()


def rehearse(app, old):
    """`in` and `back`, by this very script, with everything of the person's out of reach."""
    with tempfile.TemporaryDirectory() as made_up:
        home = pathlib.Path(made_up).resolve()
        data, settings = home / "Library/Application Support/OpenRamble", home / "settings.plist"
        for name in ("History/history.json", "voice-lock-profile.json", "Models/voice/voice.gguf", "Models/Personal/voice.gguf"):
            (data / name).parent.mkdir(parents=True, exist_ok=True)
            (data / name).write_text(f"made up {name}")
        (home / "Applications").mkdir()
        run("ditto", old, home / "Applications/OpenRamble.app")
        (home / "lips").write_text("made-up lips")
        settings.write_bytes(plistlib.dumps({"voiceLockEnabled": True, LIPS_SWITCH: True, "hotkey": "rightCommand"}))
        look = lambda: ({name: (data / name).read_text() for name in sizes(data, [""])}, info_of(home / "Applications/OpenRamble.app"),
                        plistlib.loads(run("defaults", "export", settings, "-").stdout))
        again = lambda *what, opens=False: subprocess.run(
            [sys.executable, __file__, "--applications", home / "Applications", "--settings", settings,
             *([] if opens else ["--dont-open"]), *what],
            env=os.environ | {"HOME": str(home)}, check=not opens, capture_output=opens, text=True)
        before = look()
        again("in", app, "--lips", home / "lips")
        files, info, now = look()
        whole = files == before[0] | {f"{READER}/lips.gguf": "made-up lips"} and info == info_of(app) \
            and now == before[2] | {LIPS_SWITCH: False}
        (data / "History/history.json").write_text("dictated since")
        again("back")
        files, info, now = look()
        whole = whole and files == before[0] | {"History/history.json": "dictated since"} and (info, now) == before[1:]
        copied = [file for file in (home / ".openramble").rglob("*") if file.name == NEVER]
        if not whole or copied:
            sys.exit("In a made-up home the way in and back didn't leave everything as it should be. Nothing was installed.")
        print("✓ In and back again in a made-up home: program, data and settings as they were")
        ends_at_once(home, look, again)


def made_up_app(app, program):
    (app / "Contents/MacOS").mkdir(parents=True)
    # A name of its own, so that macOS never takes it for Ramble.
    (app / "Contents/Info.plist").write_bytes(plistlib.dumps({
        "CFBundleIdentifier": "is.waiwai.swap-in-trial", "CFBundleExecutable": "OpenRamble", "CFBundlePackageType": "APPL",
        "CFBundleVersion": app.parent.name, "LSUIElement": True, MARK: True}))
    source = app.parent / "main.swift"
    source.write_text(program)
    run("swiftc", "-o", app / "Contents/MacOS/OpenRamble", source)
    run("codesign", "--force", "--sign", "-", app)


def ends_at_once(home, look, again):
    """The new program ends as soon as it is opened. The old one was open, and has to be again."""
    shutil.rmtree(home / "Applications")
    made_up_app(home / "Applications/OpenRamble.app", "import AppKit\nNSApplication.shared.run()\n")
    made_up_app(home / "new/OpenRamble.app", "import Foundation\nexit(0)\n")
    mac = Mac(home / "Applications", home / "settings.plist", opens=True)
    if not mac.stays_open():
        sys.exit("macOS didn't open a made-up program, so nobody knows what happens if the new Ramble ends at once.")
    try:
        before, first = look(), mac.running()
        said = again("in", home / "new/OpenRamble.app", "--lips", home / "lips", opens=True)
        after, now = look(), mac.running()
    finally:
        mac.quit()
    if said.returncode == 0 or after != before or not now or now == first:
        sys.exit(f"A program that ended at once didn't bring the old one back. Nothing was installed.\n{said.stdout}{said.stderr}")
    print("✓ A made-up program that ended at once brought the old one back, and it is open again")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--applications", type=pathlib.Path, default=pathlib.Path("/Applications"))
    parser.add_argument("--settings", default=INSTALLED, help=argparse.SUPPRESS)
    parser.add_argument("--dont-open", action="store_true")
    what = parser.add_subparsers(dest="what", required=True)
    make = what.add_parser("prepare")
    make.add_argument("app", type=pathlib.Path)
    make.add_argument("folder", type=pathlib.Path)
    make.add_argument("--version", default="0.73.0")
    make.add_argument("--build", default="154.0.1", help="above 0.73 and below everything after it")
    trial = what.add_parser("try")
    trial.add_argument("app", type=pathlib.Path)
    trial.add_argument("--old", type=pathlib.Path, default=pathlib.Path("/Applications/OpenRamble.app"))
    there = what.add_parser("in")
    there.add_argument("app", type=pathlib.Path)
    there.add_argument("--lips", type=pathlib.Path)
    back = what.add_parser("back")
    back.add_argument("--with-old-data", action="store_true")
    given = parser.parse_args()
    mac = Mac(given.applications, given.settings, opens=not given.dont_open)
    if given.what == "prepare":
        prepare(given.app.resolve(), given.folder, given.version, given.build)
    elif given.what == "try":
        rehearse(given.app.resolve(), given.old)
    elif given.what == "in":
        swap_in(mac, given.app.resolve(), given.lips)
    else:
        swap_back(mac, given.with_old_data)


if __name__ == "__main__":
    main()
