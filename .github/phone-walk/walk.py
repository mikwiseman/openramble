#!/usr/bin/env python3
"""Walks a phone from today's voice file to the new one, as its owner would.

  walk.py OLD.apk NEW.apk CLIPS OUT

Every step is a tap on what the screen says. What the phone holds and what it
wrote is read from the test build's own files.
"""
import json
import os
import re
import subprocess
import sys
import time
import xml.etree.ElementTree as ET

APP = "is.waiwai.dictation.dev"
OLD, NEW, CLIPS, OUT = sys.argv[1:]
os.makedirs(OUT, exist_ok=True)
shots = 0


def adb(*args, check=True, raw=False):
    done = subprocess.run(["adb", *args], capture_output=True, timeout=300)
    if check and done.returncode:
        raise SystemExit(f"adb {' '.join(args)}: {done.stderr.decode()} {done.stdout.decode()[-500:]}")
    return done.stdout if raw else done.stdout.decode(errors="replace")


def own(command):
    return adb("shell", f"run-as {APP} sh -c '{command}'", check=False)


def picture(name):
    global shots
    shots += 1
    with open(f"{OUT}/{shots:02d}-{name}.png", "wb") as f:
        f.write(adb("exec-out", "screencap", "-p", raw=True))


def screen():
    for _ in range(8):
        adb("shell", "rm -f /sdcard/ui.xml; uiautomator dump /sdcard/ui.xml", check=False)
        page = adb("shell", "cat /sdcard/ui.xml", check=False)
        if page.startswith("<?xml"):
            return ET.fromstring(page)
        time.sleep(1)
    raise SystemExit("the screen can't be read")


def said(page):
    return [t for n in page.iter("node") for t in (n.get("text"), n.get("content-desc")) if t]


def find(wanted, seconds=30, scroll=False):
    end = time.time() + seconds
    while True:
        page = screen()
        for node in page.iter("node"):
            for text in (node.get("text"), node.get("content-desc")):
                if text and re.fullmatch(wanted, text):
                    return text, [int(v) for v in re.findall(r"\d+", node.get("bounds"))]
        if time.time() > end:
            picture("not-found")
            raise SystemExit(f"nothing says {wanted!r}. The screen says: {said(page)}")
        if scroll:
            adb("shell", "input swipe 500 1500 500 900 300")
        time.sleep(1)


def tap(wanted, **how):
    text, (left, top, right, bottom) = find(wanted, **how)
    adb("shell", f"input tap {(left + right) // 2} {(top + bottom) // 2}")
    print(f"  tapped: {text}")


def voices():
    lines = own("cd files/models && find . -type f -size +100000k").split()
    return sorted(line.split("/")[1] for line in lines if line.startswith("./") and line.endswith(".gguf"))


def wait_for_voices(expected, seconds):
    end = time.time() + seconds
    while voices() != expected:
        if time.time() > end:
            picture("voices")
            raise SystemExit(f"the phone holds {voices()}, not {expected}. The screen says: {said(screen())}")
        time.sleep(3)


def takes():
    text = own("cat files/takes/takes.json")
    found = json.loads(text) if text.strip().startswith(("[", "{")) else []
    return found if isinstance(found, list) else found.get("takes", [])


def words(text):
    return re.findall(r"\w+", text.lower().replace("ё", "е"))


def wrong(truth, heard):
    row = list(range(len(heard) + 1))
    for i, a in enumerate(truth, 1):
        last, row[0] = row[0], i
        for j, b in enumerate(heard, 1):
            last, row[j] = row[j], min(row[j] + 1, row[j - 1] + 1, last + (a != b))
    return row[-1]


def write(clips, name):
    """Opens each recording with the app and reads what it wrote."""
    result = {}
    for clip, truth in clips:
        known = {t["id"] for t in takes()}
        began = time.time()
        adb("shell", f"am start -W -a android.intent.action.VIEW -t audio/wav "
                     f"-d file:///data/data/{APP}/files/{clip} -n {APP}/com.waiwai.openramble.MainActivity")
        while True:
            new = [t for t in takes() if t["id"] not in known]
            if new and (new[0].get("text") or new[0].get("failure")):
                break
            if time.time() - began > 180:
                picture("no-words")
                raise SystemExit(f"no words for {clip}: {new}. The screen says: {said(screen())}")
            time.sleep(1)
        assert not new[0].get("failure"), new[0]
        result[clip] = new[0]["text"]
        print(f"  {name}, {clip[:5]}: {wrong(words(truth), words(result[clip]))} of {len(words(truth))} words wrong, "
              f"{time.time() - began:.0f} s: {result[clip]}")
    picture(f"history-{name}")
    return result


def plane(on):
    adb("shell", f"cmd connectivity airplane-mode {'enable' if on else 'disable'}")
    time.sleep(4 if on else 15)
    print(f"  airplane mode: {'on' if on else 'off'}")


def open_app():
    adb("shell", f"am force-stop {APP}")
    adb("shell", f"am start -W -n {APP}/com.waiwai.openramble.MainActivity")
    time.sleep(6)


def first_start(megabytes):
    open_app()
    picture("welcome")
    find(rf"One {megabytes} MB download.*")
    tap("Get started")
    # Given only now: with the microphone allowed, the app begins at its second page.
    for right in ("RECORD_AUDIO", "POST_NOTIFICATIONS"):
        adb("shell", f"pm grant {APP} android.permission.{right}")


def past_first_start():
    """Leaves the pages of the first start. The voice is here by now."""
    for _ in range(6):
        page = said(screen())
        for button in ("Not now", "Done"):
            if button in page:
                tap(button)
                time.sleep(2)
                break
        else:
            return


def main():
    clips = [tuple(line.rstrip("\n").split("\t")) for line in open(f"{CLIPS}/truth.tsv", encoding="utf-8")]
    for scale in ("window_animation_scale", "transition_animation_scale", "animator_duration_scale"):
        adb("shell", f"settings put global {scale} 0")

    print("1. A phone with the app of today and its voice")
    adb("install", "-t", OLD)
    for clip, _ in clips:
        adb("push", f"{CLIPS}/{clip}", f"/data/local/tmp/{clip}")
        adb("shell", f"run-as {APP} mkdir -p files; cat /data/local/tmp/{clip} | run-as {APP} sh -c 'cat > files/{clip}'")
    first_start(497)
    wait_for_voices(["openramble-voice-v5-gguf"], 900)
    time.sleep(8)
    past_first_start()
    picture("home-before")
    before = write(clips, "today's app")

    print("2. The new app over it, with no connection")
    plane(True)
    adb("install", "-r", "-t", NEW)
    open_app()
    picture("home-updated-offline")
    offline = write(clips, "new app, old voice, no connection")
    assert offline == before, "the same voice wrote other words"
    assert voices() == ["openramble-voice-v5-gguf"], voices()

    print("3. Its owner taps Download in Settings")
    plane(False)
    open_app()
    tap("Settings")
    time.sleep(2)
    offer, _ = find(r".*v5\.1.*489 MB.*", scroll=True)
    print(f"  Settings says: {offer}")
    picture("settings-offer")
    tap(r"Download · 489 MB")
    time.sleep(4)
    picture("settings-downloading")
    wait_for_voices(["openramble-voice-v5-1-gguf"], 900)
    time.sleep(3)
    print("  the new voice is here, the old file is gone")
    print(f"  Settings says: {[t for t in said(screen()) if 'v5' in t or 'MB' in t]}")
    picture("settings-after")

    print("4. It writes with the new voice, with no connection")
    plane(True)
    open_app()
    after = write(clips, "new voice")
    print(f"  the same words as before: {after == before}")

    print("5. A phone that never had Ramble")
    plane(False)
    adb("uninstall", APP)
    adb("install", "-t", NEW)
    for clip, _ in clips:
        adb("shell", f"run-as {APP} mkdir -p files; cat /data/local/tmp/{clip} | run-as {APP} sh -c 'cat > files/{clip}'")
    first_start(497)
    wait_for_voices(["openramble-voice-v5-1-gguf"], 900)
    time.sleep(8)
    past_first_start()
    assert write(clips, "first start") == after, "the same voice wrote other words"
    print("All five steps are right.")


if __name__ == "__main__":
    main()
