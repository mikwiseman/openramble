"""A private Ramble beside the installed one: what it takes along and what it leaves alone."""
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
    "ditto": 'cp -R "$1" "$2"',
    "cp": 'args=(); for a in "$@"; do [[ "$a" == -cRp ]] && a=-Rp; args+=("$a"); done; exec /bin/cp "${args[@]}"',
    "pgrep": "exit ${RUNNING:-1}",
    "codesign": 'echo "$@" >> "$HOME/codesign.txt"',
    "defaults": 'if [[ "$1" == export ]]; then cat "$HOME/$2.plist"; else cat > "$HOME/$2.plist"; fi',
}


class PrivateCopy(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.home = Path(folder.name)
        self.support = self.home / "Library/Application Support"
        for name, words in PROGRAMS.items():
            file = self.home / "bin" / name
            file.parent.mkdir(exist_ok=True)
            file.write_text(f"#!/bin/bash\n{words}\n")
            file.chmod(0o755)
        self.app = self.home / "OpenRamble.app"
        self.write(self.app / "Contents/Info.plist", plistlib.dumps({
            "CFBundleIdentifier": "is.waiwai.dictation", "CFBundleVersion": "154", "SUFeedURL": "https://example.org",
            "SUPublicEDKey": "key", "CFBundleURLTypes": [], "LSUIElement": True}))
        for file in ("Models/voice/a.gguf", "voice-lock-profile.json", "devices.json", "History/index.json"):
            self.write(self.support / "OpenRamble" / file, file.encode())
        self.write(self.home / "is.waiwai.dictation.plist", plistlib.dumps({
            "voiceLockEnabled": False, "checksWordsTwice": False, "recordingShortcut": "x", "lipReadingEnabled": True, "SULastCheckTime": 1,
            "experimentChoices": {"whisperOwner": True, "aimAtMe": False}}))
        self.write(self.home / "lips", b"lips")

    def write(self, file, words):
        file.parent.mkdir(parents=True, exist_ok=True)
        file.write_bytes(words)

    def copy(self, *more, name="Ramble Lips", running="1"):
        return subprocess.run(
            [sys.executable, str(ROOT / "scripts/private-copy.py"), str(self.app), name, "--into", str(self.home / "Apps"), *more],
            capture_output=True, text=True,
            env={"PATH": f"{self.home}/bin:{os.environ['PATH']}", "HOME": str(self.home), "RUNNING": running})

    def everything(self, folder):
        return {str(file.relative_to(folder)): file.read_bytes() for file in folder.rglob("*") if file.is_file()}

    def test_it_has_everything_of_its_own(self):
        (self.home / "Apps").mkdir()
        before = self.everything(self.support / "OpenRamble")
        made = self.copy("--lips", str(self.home / "lips"))
        self.assertEqual(made.returncode, 0, made.stderr)
        self.assertEqual(self.everything(self.support / "OpenRamble"), before)
        self.assertEqual(set(self.everything(self.support / "Ramble Lips/OpenRamble")),
                         {"Models/voice/a.gguf", "Models/LipReader/lips.gguf", "voice-lock-profile.json"})

        info = plistlib.loads((self.home / "Apps/Ramble Lips.app/Contents/Info.plist").read_bytes())
        self.assertEqual(info["CFBundleIdentifier"], "is.waiwai.dictation.private")
        self.assertEqual(info["RambleOwnFolder"], "Ramble Lips")
        self.assertFalse({"SUFeedURL", "SUPublicEDKey", "CFBundleURLTypes"} & set(info))

        settings = plistlib.loads((self.home / "is.waiwai.dictation.private.plist").read_bytes())
        self.assertEqual((settings["hotkey"], settings["recordingShortcut"]), ("rightOption", ""))
        self.assertEqual(settings["experimentChoices"], {"whisperOwner": True, "aimAtMe": True})
        # The lips are asked only beside Voice Lock and the English model.
        self.assertTrue(settings["voiceLockEnabled"] and settings["checksWordsTwice"])
        self.assertFalse(settings["lipReadingEnabled"])
        self.assertNotIn("SULastCheckTime", settings)
        self.assertIn("--sign - --identifier is.waiwai.dictation.private", (self.home / "codesign.txt").read_text())

    def test_a_newer_program_keeps_the_copys_data(self):
        (self.home / "Apps").mkdir()
        self.assertEqual(self.copy().returncode, 0)
        own = self.support / "Ramble Lips/OpenRamble/History/index.json"
        self.write(own, b"own")
        self.write(self.home / "is.waiwai.dictation.private.plist", b"own")
        self.assertEqual(self.copy().returncode, 0)
        self.assertEqual((own.read_bytes(), (self.home / "is.waiwai.dictation.private.plist").read_bytes()), (b"own", b"own"))

    def test_it_never_replaces_another_program_or_an_open_one(self):
        self.write(self.home / "Apps/Other.app/Contents/Info.plist", plistlib.dumps({"CFBundleIdentifier": "org.example"}))
        self.assertIn("another program", self.copy(name="Other").stderr)
        self.assertIn("is open", self.copy(running="0").stderr)
        for name in ("OpenRamble", "Ramble", "../x"):
            self.assertIn("name of its own", self.copy(name=name).stderr)
        self.assertEqual([file.name for file in (self.home / "Apps").iterdir()], ["Other.app"])


if __name__ == "__main__":
    unittest.main()
