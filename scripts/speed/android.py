"""Times two builds of the Android app on the phone that is connected, in turns, so that both meet the same machine.

    python3 -I scripts/speed/android.py <folder with the APKs before> <folder with the APKs now> [rounds]

`before` and `now` are what `./gradlew -PopenrambleSpeed assembleSpeed assembleSpeedAndroidTest` builds. It installs
the test build only, with years of made-up History, and never the app that people have. The table, every line behind
it and pictures of the running reeds go into `android-speed`.
"""

import os
import re
import statistics
import subprocess
import sys
import threading
from pathlib import Path

APP = "is.waiwai.dictation.dev"
# SPEED_PARTS="take,stuck" walks through that page only, and says what held the main thread.
ASKED = os.environ.get("SPEED_PARTS", "").split()
PARTS = ASKED or ["cold", "cold", "scroll", "search", "take", "record", "settings", "keyboard"]
SHOWN = ["frames", "median_ms", "p90_ms", "app_median_ms", "app_p90_ms", "app_p99_ms", "longest_main_ms",
         "first_list_ms", "first_words_ms", "keys_ms"]
OUT = Path("android-speed")


def adb(*words: str, **more) -> str:
    return subprocess.run(["adb", *words], check=True, capture_output=True, text=True, timeout=600, **more).stdout


def walk(part: str) -> list[str]:
    said = adb("shell", "am", "instrument", "-w", "-e", "only", part, f"{APP}.test/com.waiwai.openramble.SpeedTest")
    return re.findall(r"SPEED [a-z].*", said)


def picture(name: str) -> None:
    with (OUT / name).open("wb") as file:
        subprocess.run(["adb", "exec-out", "screencap", "-p"], stdout=file, timeout=60, check=False)


def main() -> None:
    folders = {"before": Path(sys.argv[1]), "now": Path(sys.argv[2])}
    rounds = int(sys.argv[3]) if len(sys.argv) > 3 else 3
    OUT.mkdir(exist_ok=True)
    heard: dict[tuple[str, str, str], list[float]] = {}
    failed = []
    with (OUT / "lines.txt").open("w") as lines:
        for turn in range(rounds):
            order = ["before", "now"] if turn % 2 == 0 else ["now", "before"]
            for version in order:
                for package in (APP, f"{APP}.test"):
                    subprocess.run(["adb", "uninstall", package], capture_output=True, check=False)
                for apk in sorted(folders[version].glob("**/*.apk")):
                    adb("install", "-r", "-g", str(apk))
                walk("fill")
                # What Android compiles after an install is compiled for both.
                adb("shell", "cmd", "package", "compile", "-m", "speed", "-f", APP)
                for part in PARTS + (["place"] if version == "now" and turn == 0 and not ASKED else []):
                    for line in walk(part):
                        print(f"{turn} {version:6} {line}", flush=True)
                        lines.write(f"{turn} {version} {line}\n")
                        name = line.split()[1]
                        if name == "failed:":
                            failed.append((version, part))
                        # Every walk begins with a start of the app: only the ones that ask for it count.
                        if name == "cold" and part != "cold":
                            continue
                        for key, value in re.findall(r"(\w+)=([\d.]+)", line):
                            heard.setdefault((name, key, version), []).append(float(value))
                if turn == 0 and "record" in PARTS:
                    # Once more, and not for the clock: taking a picture takes time itself.
                    timers = [threading.Timer(after, picture, [f"record-{version}-{after}.png"]) for after in (8, 11, 14)]
                    for timer in timers:
                        timer.start()
                    walk("record")
                    for timer in timers:
                        timer.join()

    table = ["| | | before | now |", "|---|---|---|---|"]
    for name in dict.fromkeys(name for name, _, _ in heard):
        for key in SHOWN:
            both = [heard.get((name, key, version)) for version in ("before", "now")]
            if all(both):
                cells = (f"{statistics.median(all_):.1f} ({min(all_):.1f} to {max(all_):.1f})" for all_ in both)
                table.append(f"| {name} | {key} | {' | '.join(cells)} |")
    text = "\n".join(table) + "\n"
    (OUT / "table.md").write_text(text)
    print(text)
    if summary := os.environ.get("GITHUB_STEP_SUMMARY"):
        with open(summary, "a") as file:
            file.write(text)
    if failed:
        sys.exit(f"these did not walk to the end: {failed}")


if __name__ == "__main__":
    main()
