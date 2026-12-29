#!/usr/bin/env python3
"""Puts a finished early version onto this Mac before the others are offered it.

    ./scripts/bring.py                  the newest image that early.py finished here
    ./scripts/bring.py 156.2            this one
    ./scripts/bring.py back             the program of before again, with everything dictated since
        [156.2] [--with-old-data]       ... or as it was before that version, data too

It waits, up to 25 minutes, until nobody needs Ramble: three minutes without a dictation, no
recording, no draft that waits, no call, no film of the screen, and no app that listens to the
microphone. Then it keeps the program, its settings and its data in ~/.openramble/before-156.2,
as clones that take no room, quits Ramble as a person would, changes the program in one step
and opens it in the background. If the new one doesn't stay open, the old one is back.

An image from `early.py --after-round` was tested by nobody yet, so this waits for the word
of the other Mac as well.

The number stays the one that the others get, so this Mac isn't offered the same version again.
What is deleted in Ramble later is still in the kept folder, until somebody deletes that.
"""
from __future__ import annotations

import argparse
import datetime
import importlib.util
import json
import re
import subprocess
import sys
import time
from contextlib import suppress
from pathlib import Path


def load(name: str):
    spec = importlib.util.spec_from_file_location(name.replace("-", "_"), Path(__file__).resolve().parent / f"{name}.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


early, swap = load("early"), load("swap-in")
KEPT = Path.home() / ".openramble"
QUIET = 180
# The journal's words (DictationLogFile.swift) for how a dictation goes. In the last three it is over.
GOING = "dictationPreparing", "dictationListening", "dictationTranscribing", "dictationInserting"
OVER = "dictationIdle", "dictationCompleted", "dictationFailed"
OPEN = (("CptHost", "a Zoom call"), ("screencaptureui", "a film of the screen"),
        (r"(Ramble [^/]+|Ten Whispers)\.app/Contents/MacOS/", "an app that records for Ramble"))


def journal() -> list[dict]:
    """What Ramble noted about its work. There are no words of the person in it."""
    noted = []
    for file in sorted((swap.DATA / "SupportLogs").glob("events-*.jsonl"))[-2:]:
        for line in file.read_text().splitlines():
            with suppress(ValueError):
                noted.append(json.loads(line))
    return noted


def in_the_way() -> list[str]:
    """What the person would lose or notice if Ramble quit now."""
    why, now, noted = [], time.time(), journal()
    if noted:
        ago = now - datetime.datetime.fromisoformat(noted[-1]["time"].replace("Z", "+00:00")).timestamp()
        if ago < QUIET:
            why.append(f"Ramble did something {ago:.0f} s ago")
    if next((one["event"] for one in reversed(noted) if one["event"] in GOING + OVER), "") in GOING:
        why.append("a dictation")
    with suppress(FileNotFoundError):
        if re.sub(r"\s", "", (swap.DATA / "crash-recovery-drafts.json").read_text()) not in ("", "[]", "{}", "null"):
            why.append("a draft that waits")
    if any((swap.DATA / "Recordings/.incomplete").glob("*")):
        why.append("a recording")
    for name, what in OPEN:
        if subprocess.run(["pgrep", "-f", f"/{name}"], capture_output=True).returncode == 0:
            why.append(what)
    # macOS keeps the Mac awake for whoever listens, and says so.
    awake = subprocess.run(["pmset", "-g", "assertions"], capture_output=True, text=True).stdout
    if re.search(r"com\.apple\.audio\.\S*(Microphone|Input)\S*\.context", awake):
        why.append("an app that listens to the microphone")
    return why


def wait_for_quiet(minutes: float, pause: float = 5) -> None:
    end, told = time.monotonic() + minutes * 60, False
    while why := in_the_way():
        if time.monotonic() > end:
            raise early.Stop(f"Not quiet in {minutes:.0f} minutes: {', '.join(why)}. Nothing was changed.")
        if not told:
            print(f"→ Waiting: {', '.join(why)}", flush=True)
        told = True
        time.sleep(pause)


def bring(number: str, mac, minutes: float) -> None:
    waiting = [made for made in early.kept() if number in ("", made.number)]
    if not waiting:
        raise early.Stop("No such image waits here. `early.py --try` or `--after-round` makes one.")
    made = max(waiting, key=lambda one: early.parts(one.number))
    old = swap.info_of(mac.app)["CFBundleVersion"]
    if early.parts(old) >= early.parts(made.number):
        raise early.Stop(f"This Mac has {old} already, and {made.number} is not newer.")
    if not made.tested:
        print("→ Waiting until another Mac says that its core is green", flush=True)
        early.wait_for_round(made.commit)
    swap.KEPT = KEPT / f"before-{made.number}"
    with early.app_in(made.image) as new:
        if swap.info_of(new)["CFBundleVersion"] != made.number or swap.team_of(new) is None \
                or swap.team_of(new) != swap.team_of(mac.app):
            raise early.Stop("That isn't the program it should be, or another company signed it. Nothing was changed.")
        wait_for_quiet(minutes)
        swap.keep(mac)
        if why := in_the_way():
            raise early.Stop(f"Not now: {', '.join(why)}. Nothing was changed.")
        was_open = mac.running()
        mac.quit()
        begun = time.monotonic()
        try:
            mac.put(new)
        except swap.Refused as why:
            if was_open:
                mac.stays_open()
            raise early.Stop(f"{why} {old} is in its place.") from None
        closed = time.monotonic() - begun
    if was_open and not mac.stays_open():
        mac.put(swap.KEPT / "OpenRamble.app")
        mac.stays_open()
        raise early.Stop(f"{made.number} doesn't stay open on this Mac, so {old} is back.")
    print(f"✓ This Mac has {made.number}, from {made.commit[:8]}. Before it was {old}. Changed in {closed:.1f} s")
    gone = swap.missing_since(mac)
    print("✓ History, voice, dictionary, models and settings are all there" if not gone
          else f"! Something of before is missing here: {', '.join(gone)}")
    print(f"The way back: ./scripts/bring.py back {made.number}")


def back(number: str, mac, with_old_data: bool, minutes: float) -> None:
    kept = [folder for folder in KEPT.glob(f"before-{number or '*.*'}") if re.fullmatch(r"before-\d+\.\d+", folder.name)]
    if not kept:
        raise early.Stop("Nothing was kept here to go back to.")
    swap.KEPT = max(kept, key=lambda folder: early.parts(folder.name.replace("before-", "")))
    # Switches that the person changed since stay as they are now.
    swap.settings_from = lambda now, before: now
    wait_for_quiet(minutes)
    swap.swap_back(mac, with_old_data)


def main(words: list[str]) -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("what", nargs="*", help="a number, or: back [number]")
    parser.add_argument("--with-old-data", action="store_true")
    parser.add_argument("--minutes", type=float, default=25, help="how long to wait for a quiet moment")
    parser.add_argument("--applications", type=Path, default=Path("/Applications"), help=argparse.SUPPRESS)
    asked = parser.parse_args(words)
    mac = swap.Mac(asked.applications, swap.INSTALLED, opens=True)
    going_back = asked.what[:1] == ["back"]
    number = "".join(asked.what[1:] if going_back else asked.what)
    if number and not re.fullmatch(r"\d+\.\d+", number):
        parser.error("The number of an early version looks like 156.2.")
    if going_back:
        back(number, mac, asked.with_old_data, asked.minutes)
    else:
        bring(number, mac, asked.minutes)


if __name__ == "__main__":
    try:
        main(sys.argv[1:])
    except (early.Stop, swap.Refused) as trouble:
        sys.exit(str(trouble))
