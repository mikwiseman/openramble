#!/usr/bin/env python3
"""Puts a private Ramble beside the installed one, to try something on one's own Mac.

    ./scripts/private-copy.py OpenRamble.app "Ramble Lips" [--lips lips.gguf] [--into /Applications]

The copy has a name, permissions, settings and a folder of its own, and it never
updates itself. The installed Ramble is only read, never changed: the first time
its models are cloned, which takes no room on the disk, and its settings and the
voice that Voice Lock knows are copied. History and recordings stay where they are.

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
    run("ditto", source, app)
    file = app / "Contents/Info.plist"
    file.write_bytes(plistlib.dumps(info_of_copy(plistlib.loads(file.read_bytes()), name)))
    sign(source, app)
    return app


def sign(source, app):
    """Only the outside changed, what is inside keeps the signature it has."""
    words = subprocess.run(["codesign", "-dvv", str(source)], capture_output=True, text=True).stderr
    who = next((line[len("Authority="):] for line in words.splitlines() if line.startswith("Authority=")), None)
    script = "\n".join([
        "set -euo pipefail", "cd " + shell(ROOT), "source scripts/lib/release-keychain.sh", f"DEVELOPER_ID={shell(who or '')}",
        '[[ -z "$DEVELOPER_ID" ]] || load_release_keychain',
        "codesign --force ${CODESIGN_KEYCHAIN_ARGS[@]+\"${CODESIGN_KEYCHAIN_ARGS[@]}\"} "
        + ("--options runtime --timestamp " if who else "") + '--sign "${DEVELOPER_ID:--}" '
        + f"--identifier {IDENTIFIER} --entitlements apps/macos/OpenRamble/OpenRamble.entitlements {shell(app)}",
        f"codesign --verify --strict {shell(app)}",
    ])
    subprocess.run(["bash", "-c", script], check=True)


def shell(word):
    return "'" + str(word).replace("'", "'\\''") + "'"


def copy_data(name, support=SUPPORT):
    old, new = support / "OpenRamble", support / name / "OpenRamble"
    if new.exists():
        return False
    new.mkdir(parents=True)
    if (old / "Models").exists():
        run("cp", "-cRp", old / "Models", new / "Models")
    for file in VOICE:
        if (old / file).exists():
            shutil.copy2(old / file, new / file)
    settings = plistlib.loads(run("defaults", "export", INSTALLED, "-").stdout)
    run("defaults", "import", IDENTIFIER, "-", input=plistlib.dumps(settings_of_copy(settings, (new / VOICE[0]).exists())))
    return True


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("app", type=pathlib.Path)
    parser.add_argument("name")
    parser.add_argument("--lips", type=pathlib.Path, help="the lip reader, which stays on this Mac")
    parser.add_argument("--into", type=pathlib.Path, default=pathlib.Path("/Applications"))
    given = parser.parse_args()
    if "/" in given.name or given.name.startswith(".") or given.name in ("OpenRamble", "Ramble"):
        sys.exit("The copy needs a name of its own.")
    app = copy_app(given.app.resolve(), given.name, given.into)
    print("Its data is new, copied from the installed Ramble." if copy_data(given.name) else "Its own data stays.")
    if given.lips:
        folder = SUPPORT / given.name / "OpenRamble/Models/LipReader"
        folder.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(given.lips, folder / "unfinished")
        os.replace(folder / "unfinished", folder / "lips.gguf")
    print(app)


if __name__ == "__main__":
    main()
