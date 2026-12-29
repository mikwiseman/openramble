"""A private build in the installed Ramble's place: what changes, what stays, and the way back."""
import datetime
import hashlib
import json
import os
import plistlib
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
# The Mac's own programs, as far as the script asks them.
PROGRAMS = {
    "ditto": '[[ ! -e "$HOME/broken-ditto" ]] || exit 1; cp -R "$1" "$2"',
    "cp": '[[ ! -f "$HOME/full" || "$2" != */before-lips/OpenRamble/History ]] || exit 1; args=(); for a in "$@"; do [[ "$a" == -cRp ]] && a=-Rp; args+=("$a"); done; exec /bin/cp "${args[@]}"',
    # What is open: a file for each program, by its number, with the path in it.
    "pgrep": 'grep -lsF "${2%/OpenRamble}" "$OPEN"/* | xargs -n 1 basename 2> /dev/null; exit ${PIPESTATUS[0]}',
    "swift": 'n="${2##*processIdentifier: }"; rm "$OPEN/${n%%)*}"',
    "swiftc": 'cp "$3" "$2"',
    "open": """[[ "$1" == -g ]] || exit 1
! grep -qsF "exit(0)" "$2/Contents/MacOS/OpenRamble" || exit 1
echo "$2/Contents/MacOS" > "$OPEN/$RANDOM$RANDOM\"""",
    "sleep": "exit 0",
    "codesign": '[[ "$1" != -dvv ]] || echo "TeamIdentifier=$(grep -s another "$2/Contents/MacOS/OpenRamble")" >&2',
    "defaults": '''case "$2" in /*) file="$2" ;; *) file="$HOME/$2.plist" ;; esac
case "$1" in export) cat "$file" ;; import) cat > "$file" ;; esac''',
}


class SwapIn(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.home = Path(folder.name).resolve()
        self.open = self.home / "open"
        self.open.mkdir()
        self.support = self.home / "Library/Application Support"
        self.data = self.support / "OpenRamble"
        self.apps = self.home / "Applications"
        self.kept = self.home / ".openramble/before-lips"
        for name, words in PROGRAMS.items():
            self.write(self.home / "bin" / name, f"#!/bin/bash\n{words}\n".encode()).chmod(0o755)
        # Python reads this first, also in the script that `try` starts: nobody waits here.
        self.write(self.home / "bin/sitecustomize.py", b"import time\ntime.sleep = lambda _: None\n")
        self.program(self.apps / "OpenRamble.app", "153", b"old")
        self.program(self.home / "built/OpenRamble.app", "153", b"new")
        for file in ("Models/voice/a.gguf", "Models/Personal/voice.json", "voice-lock-profile.json", "History/history.json"):
            self.write(self.data / file, file.encode())
        self.settings = {"voiceLockEnabled": True, "checksWordsTwice": False, "dictionary": ["made-up"], "lipReadingEnabled": True}
        self.settings_file = self.home / "is.waiwai.dictation.plist"
        self.write(self.settings_file, plistlib.dumps(self.settings))
        self.write(self.home / "lips", b"lips")
        self.before = self.everything()
        made = self.swap("prepare", self.home / "built/OpenRamble.app", self.home / "ready")
        self.assertEqual(made.returncode, 0, made.stderr)
        self.new = self.home / "ready/OpenRamble.app"

    def write(self, file, words):
        file.parent.mkdir(parents=True, exist_ok=True)
        file.write_bytes(words)
        return file

    def program(self, app, build, words):
        self.write(app / "Contents/Info.plist", plistlib.dumps(
            {"CFBundleIdentifier": "is.waiwai.dictation", "CFBundleVersion": build, "SUFeedURL": "https://example.org"}))
        self.write(app / "Contents/MacOS/OpenRamble", words)

    def swap(self, *what, **more):
        return subprocess.run(
            [sys.executable, ROOT / "scripts/swap-in.py", "--applications", self.apps, *what],
            capture_output=True, text=True, env={"PATH": f"{self.home}/bin:{os.environ['PATH']}", "HOME": str(self.home), "OPEN": str(self.open),
                                                    "PYTHONPATH": str(self.home / "bin")} | more)

    def everything(self):
        return {str(file.relative_to(folder)): file.read_bytes() for folder in (self.apps, self.support)
                for file in folder.rglob("*") if file.is_file()} | {"settings": self.settings_now()}

    def settings_now(self):
        return plistlib.loads(self.settings_file.read_bytes())

    def test_the_build_gets_its_number_and_keeps_the_feed(self):
        info = plistlib.loads((self.new / "Contents/Info.plist").read_bytes())
        self.assertEqual((info["CFBundleVersion"], info["SUFeedURL"]), ("154.0.1", "https://example.org"))
        self.assertEqual(self.everything(), self.before)

    def opened(self):
        return [file.read_text().strip() for file in self.open.iterdir()]

    def test_only_the_program_and_the_lips_are_new(self):
        self.write(self.open / "7", f"{self.apps}/OpenRamble.app/Contents/MacOS".encode())
        made = self.swap("in", self.new, "--lips", self.home / "lips")
        self.assertEqual(made.returncode, 0, made.stderr)
        self.assertIn("are all there", made.stdout)
        self.assertFalse((self.open / "7").exists(), "the old one was asked to end")
        self.assertEqual(self.opened(), [f"{self.apps}/OpenRamble.app/Contents/MacOS"])
        now, reader = self.everything(), "OpenRamble/Models/LipReader/lips.gguf"
        self.assertEqual({name for name in now if now[name] != self.before.get(name)},
                         {"OpenRamble.app/Contents/Info.plist", "OpenRamble.app/Contents/MacOS/OpenRamble",
                          reader, "settings"})
        self.assertEqual(set(self.before) - set(now), set())
        self.assertEqual(now["settings"], self.settings | {"lipReadingEnabled": False}, "the camera waits for the person")
        self.assertEqual(os.stat(self.kept).st_mode & 0o777, 0o700)
        self.assertEqual([file for file in self.kept.rglob("*") if file.name == "Personal"], [], "never copied")

    def test_back_leaves_what_was_dictated_since(self):
        self.assertEqual(self.swap("in", self.new, "--lips", self.home / "lips").returncode, 0)
        # What the person did meanwhile: the lips on, which turned others on, and one more dictation.
        self.write(self.settings_file, plistlib.dumps(self.settings | {
            "lipReadingEnabled": True, "knowsYourMouth": True, "checksWordsTwice": True, "triesNewThingsEarly": True, "words": 9}))
        self.write(self.data / "History/history.json", b"since")
        made = self.swap("back")
        self.assertEqual(made.returncode, 0, made.stderr)
        self.assertEqual(self.everything(), self.before | {
            "OpenRamble/History/history.json": b"since", "settings": self.settings | {"words": 9}})
        self.assertIn("nothing", self.swap("back").stderr)

    def test_back_brings_nothing_back_that_the_person_switched_off_or_forgot(self):
        self.write(self.settings_file, plistlib.dumps(self.settings | {
            "knowsYourMouth": True, "triesNewThingsEarly": True, "experimentChoices": {"aimAtMe": True}}))
        self.assertEqual(self.swap("in", self.new).returncode, 0)
        since = self.settings | {"triesNewThingsEarly": False, "experimentChoices": {"aimAtMe": False, "whisperOwner": True}}
        self.write(self.settings_file, plistlib.dumps(since | {"lipReadingEnabled": False}))
        self.assertEqual(self.swap("back").returncode, 0)
        self.assertEqual(self.settings_now(), since)

    def test_back_takes_only_the_lips_choice_out_of_the_experiments(self):
        self.assertEqual(self.swap("in", self.new).returncode, 0)
        for others in ({}, {"whisperOwner": True}):
            self.write(self.settings_file, plistlib.dumps(self.settings | {
                "triesNewThingsEarly": True, "experimentChoices": {"aimAtMe": True} | others}))
            self.assertEqual(self.swap("back").returncode, 0)
            self.assertEqual(self.settings_now(), self.settings | ({"experimentChoices": others} if others else {}))
            self.assertEqual(self.swap("in", self.new).returncode, 0)

    def test_back_restores_the_reader_that_was_there(self):
        self.write(self.data / "Models/LipReader/lips.gguf", b"an earlier one")
        self.write(self.data / "Models/LipReader/unfinished", b"somebody else's")
        before = self.everything()
        self.write(self.new / "Contents/MacOS/OpenRamble", b"exit(0)")
        self.assertIn("one from before is back", self.swap("in", self.new, "--lips", self.home / "lips").stderr)
        self.assertEqual(self.everything(), before)

    def test_back_leaves_a_reader_that_came_later(self):
        reader = self.data / "Models/LipReader/lips.gguf"
        for lips in ([], ["--lips", self.home / "lips"]):
            self.assertEqual(self.swap("in", self.new, *lips).returncode, 0)
            self.write(reader.with_name("new"), b"put there since")
            os.replace(reader.with_name("new"), reader)
            self.assertEqual(self.swap("back").returncode, 0)
            self.assertEqual(reader.read_bytes(), b"put there since")

    def test_the_data_stays_where_it_is_if_the_old_one_cant_come_back(self):
        self.assertEqual(self.swap("in", self.new, "--lips", self.home / "lips").returncode, 0)
        self.write(self.data / "History/history.json", b"since")
        self.write(self.data / "Recordings/new.wav", b"new")
        now = self.everything()
        for trouble in ("full", "broken-ditto"):
            self.write(self.home / trouble, b"")
            self.assertNotEqual(self.swap("back", "--with-old-data").returncode, 0)
            self.assertEqual(self.everything(), now, trouble)
            (self.home / trouble).unlink()
        self.assertEqual(self.swap("back", "--with-old-data").returncode, 0)
        self.assertEqual(self.everything(), self.before)

    def test_the_disclosed_snapshot_outlives_live_history_and_rollback(self):
        self.write(self.data / "Recordings/song.wav", b"fixture")
        self.write(self.data / "whispers-and-lips.json", b"{}")
        self.assertEqual(self.swap("in", self.new).returncode, 0)
        (self.data / "History/history.json").unlink()
        self.assertEqual(self.swap("back").returncode, 0)
        snapshot, = (self.home / ".openramble").glob("before-lips-*")
        self.assertTrue((snapshot / "OpenRamble/History/history.json").is_file())
        self.assertTrue((snapshot / "OpenRamble/Recordings/song.wav").is_file())
        self.assertTrue((snapshot / "OpenRamble/whispers-and-lips.json").is_file())
        self.assertEqual(plistlib.loads((snapshot / "settings.plist").read_bytes()), self.settings)
        for file in ("README.md", "docs/privacy.md"):
            note = next((line for line in (ROOT / file).read_text().splitlines() if "before-lips" in line), "")
            for term in ("history", "recordings", "settings", "Delete all", "--with-old-data", "Models/Personal"):
                self.assertIn(term, note, file)

    def test_back_with_the_data_from_then_keeps_the_newer_beside_it(self):
        self.assertEqual(self.swap("in", self.new, "--lips", self.home / "lips").returncode, 0)
        self.write(self.data / "History/history.json", b"since")
        made = self.swap("back", "--with-old-data")
        self.assertEqual(made.returncode, 0, made.stderr)
        self.assertEqual(self.everything(), self.before)
        self.assertEqual([file.read_bytes() for file in (self.home / ".openramble").glob("before-lips-*/newer-data/History/*")], [b"since"])

    def test_back_respects_forget_and_later_experiment_choices(self):
        self.write(self.settings_file, plistlib.dumps(self.settings | {
            "knowsYourMouth": True, "experimentChoices": {"aimAtMe": True}}))
        self.assertEqual(self.swap("in", self.new).returncode, 0)
        after_forget = self.settings | {"checksWordsTwice": True, "triesNewThingsEarly": True,
                                       "experimentChoices": {"aimAtMe": False, "whisperOwner": True}}
        self.write(self.settings_file, plistlib.dumps(after_forget | {"lipReadingEnabled": False}))
        self.assertEqual(self.swap("back").returncode, 0)
        self.assertEqual(self.settings_now(), after_forget)

    def test_a_second_build_keeps_the_way_to_the_first_one(self):
        self.assertEqual(self.swap("in", self.new).returncode, 0)
        self.write(self.new / "Contents/MacOS/OpenRamble", b"newer")
        self.assertEqual(self.swap("in", self.new).returncode, 0)
        self.assertEqual((self.kept / "OpenRamble.app/Contents/MacOS/OpenRamble").read_bytes(), b"old")

    def test_a_program_that_ends_at_once_brings_the_old_one_back(self):
        self.write(self.new / "Contents/MacOS/OpenRamble", b"exit(0)")
        made = self.swap("in", self.new, "--lips", self.home / "lips")
        self.assertIn("the one from before is back", made.stderr)
        self.assertEqual(self.everything(), self.before)
        self.assertEqual(self.opened(), [f"{self.apps}/OpenRamble.app/Contents/MacOS"])

    def test_nothing_changes_where_macos_refuses_or_the_company_is_another(self):
        self.write(self.home / "broken-ditto", b"")
        made = self.swap("in", self.new, "--lips", self.home / "lips")
        self.assertIn("App Management", made.stderr)
        self.assertEqual(self.everything(), self.before)
        (self.home / "broken-ditto").unlink()
        self.assertFalse(self.kept.exists(), "an old way back would lead to the wrong place later")
        for app in (self.home / "built/OpenRamble.app", self.home / "nothing"):
            self.assertNotEqual(self.swap("in", app).returncode, 0, "not made with prepare")
        self.write(self.new / "Contents/MacOS/OpenRamble", b"another")
        self.assertIn("same company", self.swap("in", self.new).stderr)
        self.assertEqual(self.everything(), self.before)

    def test_the_trial_touches_nothing_of_the_person(self):
        self.write(self.open / "7", f"{self.apps}/OpenRamble.app/Contents/MacOS".encode())
        made = self.swap("try", self.new, "--old", self.apps / "OpenRamble.app")
        self.assertIn("as they were", made.stdout, made.stderr)
        self.assertIn("brought the old one back", made.stdout, made.stderr)
        self.assertEqual(self.everything(), self.before)
        self.assertEqual([file.name for file in self.open.iterdir()], ["7"], "the Ramble that is open stays open, and nothing else")
        self.assertFalse((self.home / ".openramble").exists())


OF_THE_IMAGE = {
    # What is in the image lies in a folder beside it.
    "hdiutil": '[[ "$1" != attach ]] || cp -R "$HOME/in-the-image/." "${@: -1}"; [[ "$1" != detach ]] || rm -r "$2"/*',
    "pmset": 'cat "$HOME/awake" 2> /dev/null; exit 0',
}


class Bring(unittest.TestCase):
    """scripts/bring.py: a finished early version comes at a quiet moment, and there is a way back."""

    write, program = SwapIn.write, SwapIn.program

    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.home = Path(folder.name).resolve()
        self.apps, self.open = self.home / "Applications", self.home / "open"
        # In the made-up home that HOME names, like everything else here.
        self.support = self.home / "Library/Application Support"
        self.data = self.support / "OpenRamble"
        self.open.mkdir()
        for name, words in {**PROGRAMS, **OF_THE_IMAGE}.items():
            self.write(self.home / "bin" / name, f"#!/bin/bash\n{words}\n".encode()).chmod(0o755)
        self.write(self.home / "bin/sitecustomize.py", b"import time\ntime.sleep = lambda _: None\n")
        self.program(self.apps / "OpenRamble.app", "156.1", b"old")
        self.write(self.home / "is.waiwai.dictation.plist", plistlib.dumps({"voiceLockEnabled": True, "lipReadingEnabled": True}))
        for file in ("History/history.json", "voice-lock-profile.json", "Models/voice/a.gguf", "Models/Personal/voice.json"):
            self.write(self.data / file, file.encode())
        self.write(self.data / "crash-recovery-drafts.json", b"[ ]\n")
        self.noted(("dictationInserting", 700), ("dictationCompleted", 699), ("dictationLips", 698))
        self.write(self.open / "4711", str(self.apps / "OpenRamble.app/Contents/MacOS").encode())
        self.waits("156.2")

    def waits(self, number, words=b"new", tested=True):
        """What early.py leaves of a version that isn't out yet."""
        self.program(self.home / "in-the-image/OpenRamble.app", number, words)
        place = self.home / ".openramble/early/tried" / number
        image = self.write(place / "OpenRamble.dmg", number.encode())
        symbols = self.write(place / "symbols.zip", b"s")
        self.write(place / "made.json", json.dumps({
            "number": number, "commit": "c" * 40, "image": str(image), "symbols": str(symbols), "signature": "s",
            "sha256": hashlib.sha256(number.encode()).hexdigest(), "tested": tested}).encode())

    def noted(self, *events):
        now = datetime.datetime.now(datetime.timezone.utc)
        self.write(self.data / "SupportLogs/events-2026-12-29.jsonl", "".join(json.dumps(
            {"time": (now - datetime.timedelta(seconds=ago)).strftime("%Y-%m-%dT%H:%M:%SZ"), "event": event}) + "\n"
            for event, ago in events).encode())

    def bring(self, *words):
        return subprocess.run(
            [sys.executable, ROOT / "scripts/bring.py", "--applications", self.apps, "--minutes", "0", *words],
            capture_output=True, text=True, env={**os.environ, "PATH": f"{self.home}/bin:{os.environ['PATH']}",
                                                 "HOME": str(self.home), "OPEN": str(self.open), "PYTHONPATH": str(self.home / "bin")})

    def now(self):
        return (self.apps / "OpenRamble.app/Contents/MacOS/OpenRamble").read_bytes(), len(list(self.open.iterdir()))

    def test_it_comes_in_and_goes_back(self):
        done = self.bring()
        self.assertEqual((done.returncode, self.now()), (0, (b"new", 1)), done.stderr)
        self.assertIn("This Mac has 156.2", done.stdout)
        self.assertIn("are all there", done.stdout)
        self.assertFalse(list((self.home / ".openramble").rglob("Personal")))
        self.write(self.data / "History/history.json", b"dictated since")
        done = self.bring("back")
        self.assertEqual((done.returncode, self.now()), (0, (b"old", 1)), done.stderr)
        self.assertEqual((self.data / "History/history.json").read_bytes(), b"dictated since")
        self.assertTrue(plistlib.loads((self.home / "is.waiwai.dictation.plist").read_bytes())["lipReadingEnabled"])

    def test_the_data_of_before_comes_back_if_somebody_asks(self):
        self.assertEqual(self.bring("156.2").returncode, 0)
        self.write(self.data / "History/history.json", b"dictated since")
        done = self.bring("back", "156.2", "--with-old-data")
        self.assertEqual((done.returncode, (self.data / "History/history.json").read_bytes()), (0, b"History/history.json"), done.stderr)

    def test_nothing_happens_while_somebody_needs_ramble(self):
        def dictating(): self.noted(("dictationListening", 600), ("recognitionFallback", 500))
        def just_now(): self.noted(("dictationCompleted", 20))
        def draft(): self.write(self.data / "crash-recovery-drafts.json", b'[{"id": 1}]')
        def recording(): (self.data / "Recordings/.incomplete/one").mkdir(parents=True)
        def call(): self.write(self.open / "1", b"/Applications/zoom.us.app/Contents/Frameworks/CptHost.app")
        def listening(): self.write(self.home / "awake", b"com.apple.audio.BuiltInMicrophoneDevice.context.preventuseridlesleep")
        for step, why in ((dictating, "a dictation"), (just_now, "did something 2"), (draft, "a draft"), (recording, "a recording"),
                          (call, "a Zoom call"), (listening, "listens to the microphone")):
            with self.subTest(why):
                self.setUp()
                step()
                done = self.bring()
                self.assertIn(why, done.stderr)
                self.assertIn("Nothing was changed", done.stderr)
                self.assertEqual((done.returncode, self.now()[0]), (1, b"old"))
                self.assertFalse((self.home / ".openramble/before-156.2").exists())

    def test_one_that_nobody_tested_waits_for_the_word(self):
        self.waits("156.3", tested=False)
        for word, came in (("failure", False), ("success", True)):
            said = json.dumps([{"context": "round", "state": word}])
            self.write(self.home / "bin/gh", f"#!/bin/bash\necho '{said}'\n".encode()).chmod(0o755)
            done = self.bring()
            self.assertEqual((done.returncode == 0, self.now()[0]), (came, b"new" if came else b"old"), done.stderr)

    def test_one_that_does_not_stay_open_is_taken_back(self):
        self.waits("156.3", b"exit(0)")
        done = self.bring()
        self.assertIn("156.1 is back", done.stderr)
        self.assertEqual((done.returncode, self.now()), (1, (b"old", 1)))

    def test_only_a_newer_one_that_waits_here(self):
        self.assertIn("No such image", self.bring("156.9").stderr)
        self.program(self.apps / "OpenRamble.app", "157", b"old")
        self.assertIn("not newer", self.bring().stderr)
        self.assertIn("Nothing was kept", self.bring("back").stderr)
        self.assertEqual(self.now(), (b"old", 1))

    def test_ramble_still_calls_it_that(self):
        """The words by which the journal says that a dictation goes on."""
        journal = (ROOT / "apps/macos/OpenRamble/System/DictationLogFile.swift").read_text()
        for word in ("dictationPreparing", "dictationListening", "dictationTranscribing", "dictationInserting",
                     "dictationIdle", "dictationCompleted", "dictationFailed"):
            self.assertRegex(journal, rf"case [^\n]*\b{word}\b")


if __name__ == "__main__":
    unittest.main()
