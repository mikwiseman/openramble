#!/usr/bin/env python3
"""Puts a private Ramble beside the installed one, to try something on one's own Mac.

    ./scripts/private-copy.py OpenRamble.app "Ramble Lips" [--lips lips.gguf] [--into /Applications]
        [--app-only | --fresh]

The copy has a name, permissions, settings and a folder of its own, and it never
updates itself. The installed Ramble is only read, never changed: the first time
its models are cloned, which takes no room on the disk, and its settings and the
voice that Voice Lock knows are copied. With --fresh neither of these two comes along:
the copy asks for everything itself. History, recordings and the model that learned
the voice (Models/Personal) always stay where they are.

--app-only makes the program and touches no data. What it made can go in later, as it is.
The `openramble` command and the plugin aren't in the copy: they work on the installed
Ramble's data, whoever starts them.

Both can run at once: the copy listens to another key and has no shortcuts. Run
again with a newer app, it changes the program and keeps the copy's own data.
A build from `build-dmg.sh` goes in, signed or not; the copy is signed the same way.
"""
import argparse
import os
import pathlib
import plistlib
import shutil
import subprocess
import sys

IDENTIFIER, INSTALLED = "is.waiwai.dictation.private", "is.waiwai.dictation"
ROOT = pathlib.Path(__file__).resolve().parent.parent
SUPPORT = pathlib.Path.home() / "Library/Application Support"

# What knows the voice. Not the devices: two programs can't be the same one.
VOICE = ["voice-lock-profile.json", "voice-cleaner-owner.json", "usual-voices.json",
         "three-mic-direction.orr1", "whisper-owner-place.orr1"]
# Learned from the person's own dictations. It is never copied, whoever asks.
NEVER = "Personal"
# Programs in the app that know only the installed Ramble's folder.
OTHERS = ["Contents/MacOS/openramble-cli", "Contents/Resources/openramble"]
SHORTCUTS = ["copyShortcut", "recordingShortcut", "screenRecordingShortcut", "editSelectionShortcut", "momentFlagShortcut"]


def info_of_copy(info, name):
    """Links, files and handovers from the iPhone still go to the installed one."""
    info = {key: value for key, value in info.items() if key not in (
        "CFBundleURLTypes", "CFBundleDocumentTypes", "NSUserActivityTypes", "SUFeedURL", "SUPublicEDKey")}
    return info | {"CFBundleIdentifier": IDENTIFIER, "CFBundleName": name, "CFBundleDisplayName": name,
                   "RambleOwnFolder": name, "SUEnableAutomaticChecks": False}


def settings_of_copy(settings, knows_voice):
    """The person's own, but nothing that both would answer to, and with what the lips need."""
    settings = {key: value for key, value in settings.items()
                if not key.startswith(("SU", "NS")) and key not in ("hardwareTriggerBindings", "modelsOnTheirWay")}
    other = "rightOption" if settings.get("hotkey", "rightCommand") == "rightCommand" else "rightCommand"
    return settings | dict.fromkeys(SHORTCUTS, "") | {
        "hotkey": other, "detectCalls": False, "spotlightIndexingEnabled": False, "lipReadingEnabled": False,
        "triesNewThingsEarly": True, "checksWordsTwice": True,
        "voiceLockEnabled": knows_voice or settings.get("voiceLockEnabled", False),
        "experimentChoices": settings.get("experimentChoices", {}) | {"aimAtMe": True},
    }


def run(*command, **more):
    return subprocess.run([str(word) for word in command], check=True, capture_output=True, **more)


def copy_app(source, name, into):
    app = into / f"{name}.app"
    if subprocess.run(["pgrep", "-f", f"{app}/Contents/MacOS/"], capture_output=True).returncode == 0:
        sys.exit(f"{name} is open. Quit it first.")
    if app.exists():
        info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
        if info.get("CFBundleIdentifier") != IDENTIFIER:
            sys.exit(f"{app} is another program.")
        shutil.rmtree(app)
    into.mkdir(parents=True, exist_ok=True)
    run("ditto", source, app)
    file = app / "Contents/Info.plist"
    info = plistlib.loads(file.read_bytes())
    if info.get("CFBundleIdentifier") != IDENTIFIER:
        file.write_bytes(plistlib.dumps(info_of_copy(info, name)))
        for other in OTHERS:
            shutil.rmtree(app / other) if (app / other).is_dir() else (app / other).unlink(missing_ok=True)
        sign(source, app)
    left = [other for other in OTHERS if (app / other).exists()]
    if left:
        sys.exit(f"{app} still holds {', '.join(left)}.")
    return app


def sign(source, app, identifier=IDENTIFIER):
    """Only the outside changed, what is inside keeps the signature it has."""
    words = subprocess.run(["codesign", "-dvv", str(source)], capture_output=True, text=True).stderr
    who = next((line[len("Authority="):] for line in words.splitlines() if line.startswith("Authority=")), None)
    script = "\n".join([
        "set -euo pipefail", "cd " + shell(ROOT), "source scripts/lib/release-keychain.sh", f"DEVELOPER_ID={shell(who or '')}",
        '[[ -z "$DEVELOPER_ID" ]] || load_release_keychain',
        "codesign --force ${CODESIGN_KEYCHAIN_ARGS[@]+\"${CODESIGN_KEYCHAIN_ARGS[@]}\"} "
        + ("--options runtime --timestamp " if who else "") + '--sign "${DEVELOPER_ID:--}" '
        + f"--identifier {identifier} --entitlements apps/macos/OpenRamble/OpenRamble.entitlements {shell(app)}",
        f"codesign --verify --strict {shell(app)}",
    ])
    subprocess.run(["bash", "-c", script], check=True)


def shell(word):
    return "'" + str(word).replace("'", "'\\''") + "'"


def copy_data(name, fresh, support=SUPPORT):
    old, new = support / "OpenRamble", support / name / "OpenRamble"
    if new.exists():
        return False
    # It gets its name at the very end. What was broken off before that begins anew.
    unfinished = new.with_name("OpenRamble.unfinished")
    shutil.rmtree(unfinished, ignore_errors=True)
    (unfinished / "Models").mkdir(parents=True)
    for model in sorted((old / "Models").glob("*")):
        if model.name != NEVER:
            run("cp", "-cRp", model, unfinished / "Models" / model.name)
    settings = plistlib.loads(run("defaults", "export", INSTALLED, "-").stdout)
    if fresh:
        # Only so that the two don't listen to the same key.
        settings = {key: value for key, value in settings.items() if key == "hotkey"}
    for file in [] if fresh else VOICE:
        if (old / file).exists():
            shutil.copy2(old / file, unfinished / file)
    run("defaults", "import", IDENTIFIER, "-", input=plistlib.dumps(settings_of_copy(settings, (unfinished / VOICE[0]).exists())))
    os.replace(unfinished, new)
    return True


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("app", type=pathlib.Path)
    parser.add_argument("name")
    parser.add_argument("--lips", type=pathlib.Path, help="the lip reader, which stays on this Mac")
    parser.add_argument("--into", type=pathlib.Path, default=pathlib.Path("/Applications"))
    how = parser.add_mutually_exclusive_group()
    how.add_argument("--app-only", action="store_true", help="make the program and touch no data")
    how.add_argument("--fresh", action="store_true", help="take neither settings nor the voice along")
    given = parser.parse_args()
    if not given.name.strip() or "/" in given.name or given.name.startswith(".") or given.name in ("OpenRamble", "Ramble"):
        sys.exit("The copy needs a name of its own.")
    app = copy_app(given.app.resolve(), given.name, given.into)
    if given.app_only:
        print(app)
        return
    print("Its data is new." if copy_data(given.name, given.fresh) else "Its own data stays.")
    if given.lips:
        folder = SUPPORT / given.name / "OpenRamble/Models/LipReader"
        folder.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(given.lips, folder / "unfinished")
        os.replace(folder / "unfinished", folder / "lips.gguf")
    print(app)


if __name__ == "__main__":
    main()
