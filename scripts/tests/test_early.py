"""The feed with two channels, and the numbers of early versions."""
import importlib.util
import io
import json
import os
import plistlib
import re
import subprocess
import sys
import tempfile
import time
import unittest
from contextlib import contextmanager, nullcontext
from unittest import mock
import xml.etree.ElementTree as ET
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("early", ROOT / "scripts/early.py")
early = importlib.util.module_from_spec(spec)
spec.loader.exec_module(early)
SPARKLE = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"


class Feed(unittest.TestCase):
    def setUp(self):
        self.folder = tempfile.TemporaryDirectory()
        self.addCleanup(self.folder.cleanup)
        self.feed = Path(self.folder.name) / "appcast.xml"
        self.notes = Path(self.folder.name) / "notes.md"
        self.notes.write_text("- It whispers\n")

    def run_script(self, **environment):
        return subprocess.run(
            [sys.executable, str(ROOT / "scripts/update-appcast.py")], capture_output=True, text=True,
            env={"PATH": os.environ["PATH"], "APPCAST": str(self.feed), **environment})

    def publish(self, build, version="0.72.0", **environment):
        return self.run_script(**{
            "NOTES_PATH": str(self.notes), "VERSION": version, "BUILD": build, "MIN_OS": "14.0",
            "FEED_URL": "https://example.org/appcast.xml", "DMG_URL": f"https://example.org/{build}.dmg",
            "LENGTH": "1", "SIGNATURE": "s", "APP_NAME": "OpenRamble", "KEEP_ITEMS": "1", **environment})

    def early(self, build):
        return self.publish(build, "0.73.0", CHANNEL="early", HARDWARE="arm64")

    def entries(self):
        return [(item.findtext(f"{SPARKLE}version"), item.findtext(f"{SPARKLE}channel"))
                for item in ET.parse(self.feed).getroot().find("channel").findall("item")]

    def test_an_early_version_leaves_the_normal_one_first(self):
        self.assertEqual(self.publish("153").returncode, 0)
        self.assertEqual(self.early("153.1").returncode, 0)
        self.assertEqual(self.early("153.2").returncode, 0)
        self.assertEqual(self.entries(), [("153", None), ("153.2", "early"), ("153.1", "early")])
        early = ET.parse(self.feed).getroot().find("channel").findall("item")[1]
        self.assertEqual(early.findtext(f"{SPARKLE}hardwareRequirements"), "arm64")
        self.assertEqual(early.findtext(f"{SPARKLE}shortVersionString"), "0.73.0")
        self.assertIn("It whispers", early.findtext("description"))

    def test_bold_words_are_bold_and_nothing_else_is_markup(self):
        self.notes.write_text("- **New.** a & <b>\n\nIt keeps **your voice**, 2 ** 3.\n")
        self.publish("153")
        item = ET.parse(self.feed).getroot().find("channel").find("item")
        self.assertEqual(
            item.findtext("description"),
            "<ul><li><strong>New.</strong> a &amp; &lt;b&gt;</li></ul>"
            "<p>It keeps <strong>your voice</strong>, 2 ** 3.</p>")

    def test_a_normal_version_ends_the_early_ones_before_it(self):
        self.publish("153")
        self.early("153.1")
        self.assertEqual(self.publish("154", "0.73.0").returncode, 0)
        self.assertEqual(self.entries(), [("154", None)])

    def test_a_number_that_is_not_higher_is_refused(self):
        self.publish("153")
        self.early("153.10")
        for build in ("153.9", "152.99"):
            self.assertNotEqual(self.early(build).returncode, 0, build)
        # Nobody with an early version would be offered this one.
        self.assertNotEqual(self.publish("153", "0.72.1").returncode, 0)
        self.assertEqual(self.entries(), [("153", None), ("153.10", "early")])

    def test_only_an_early_version_has_a_dot(self):
        self.publish("153")
        self.assertNotEqual(self.early("154").returncode, 0)
        self.assertNotEqual(self.publish("153.1").returncode, 0)
        self.assertNotEqual(self.early("153.1.2").returncode, 0)

    def test_three_early_versions_stay(self):
        self.publish("153")
        for number in range(1, 6):
            self.early(f"153.{number}")
        self.assertEqual([build for build, _ in self.entries()], ["153", "153.5", "153.4", "153.3"])

    def test_an_early_version_is_taken_out_and_a_normal_one_is_not(self):
        self.publish("153")
        self.early("153.1")
        self.early("153.2")
        self.assertEqual(self.run_script(TAKE_OUT="153.2").returncode, 0)
        self.assertEqual(self.entries(), [("153", None), ("153.1", "early")])
        self.assertNotEqual(self.run_script(TAKE_OUT="153.2").returncode, 0)
        self.assertNotEqual(self.run_script(TAKE_OUT="153").returncode, 0)

    def test_the_real_feed_can_take_one(self):
        self.feed.write_bytes((ROOT / "docs/appcast.xml").read_bytes())
        before = self.entries()
        newest = ET.parse(self.feed).getroot().find("channel").find("item").findtext(f"{SPARKLE}shortVersionString")
        # It may hold early ones already: 153.1 was the first.
        normal = [item for item in before if item[1] is None]
        others = [item for item in before if item[1] is not None]
        build = early.next_number([number for number, _ in normal], [number for number, _ in others], "0")
        self.assertEqual(self.early(build).returncode, 0)
        self.assertEqual(self.entries(), [*normal, (build, "early"), *others][:len(normal) + 3])
        # What ship.sh reads at the end of a normal release: still the normal version.
        first = subprocess.run(["bash", "-c", f"grep -oE '<title>[0-9]+\\.[0-9]+\\.[0-9]+</title>' {self.feed} | head -1"],
                               capture_output=True, text=True).stdout
        self.assertEqual(first.strip(), f"<title>{newest}</title>")


class Numbers(unittest.TestCase):
    def test_higher_than_all_that_is_out_and_lower_than_the_next_normal_one(self):
        # 0.72 is out as 153, and 0.73 is worked on.
        self.assertEqual(early.next_number(["153"], [], "154"), "153.1")
        self.assertEqual(early.next_number(["153"], ["153.1", "153.2"], "154"), "153.3")
        self.assertEqual(early.next_number(["153"], ["153.9", "153.10"], "154"), "153.11")
        # Nobody has raised the number in the project yet.
        self.assertEqual(early.next_number(["153"], [], "153"), "153.1")
        # 0.72 itself, before it is out: 0.71 with 152 is on some Macs already.
        self.assertEqual(early.next_number(["143"], [], "153"), "152.1")
        # A normal version came in between.
        self.assertEqual(early.next_number(["154"], ["153.4"], "155"), "154.1")

    def test_one_that_was_taken_out_keeps_its_number(self):
        self.assertEqual(early.next_number(["153"], ["153.1", "153.2", "153.1"], "154"), "153.3")


class Accepting(unittest.TestCase):
    """What the version that people have asks about an update."""

    REQUIREMENT = 'identifier "is.waiwai.dictation" and anchor apple generic'

    def app(self, folder, build, **changed):
        place = Path(tempfile.mkdtemp(dir=folder)) / "OpenRamble.app"
        (place / "Contents").mkdir(parents=True)
        (place / "Contents/Info.plist").write_bytes(plistlib.dumps({
            "CFBundleIdentifier": "is.waiwai.dictation", "SUFeedURL": early.FEED, "SUPublicEDKey": "key",
            "CFBundleVersion": build, **changed}))
        return place

    def accepts(self, old="153", new="153.1", signature=0, identity=0, **changed):
        def run(command, **_):
            if command[0] == "swift":
                self.assertEqual(command[2:4], ["key", "signature"])
                return subprocess.CompletedProcess(command, signature, "", "")
            if command[1] == "-d":
                return subprocess.CompletedProcess(command, 0, f"# designated => {self.REQUIREMENT}\n", "Executable=x")
            self.assertIn(f"-R={self.REQUIREMENT}", command)
            return subprocess.CompletedProcess(command, identity, "", "does not satisfy")
        with tempfile.TemporaryDirectory() as folder, mock.patch.object(early.subprocess, "run", side_effect=run):
            early.accepts(self.app(folder, old), self.app(folder, new, **changed), Path("image.dmg"), "signature")

    def test_a_good_one(self):
        self.accepts()
        self.accepts(old="153.9", new="153.10")

    def test_what_would_leave_people_without_updates(self):
        for wrong in ({"new": "152.9"}, {"old": "153.1", "new": "153.1"}, {"signature": 1}, {"identity": 1},
                      {"SUPublicEDKey": "other"}, {"SUFeedURL": "https://example.org"},
                      {"CFBundleIdentifier": "is.waiwai.dictation.dev"}):
            with self.assertRaises(early.Stop, msg=str(wrong)):
                self.accepts(**wrong)


class AnImage(unittest.TestCase):
    """macOS holds an image for some moments after a program in it has ended."""

    def opened(self, busy: dict):
        """What was said to hdiutil. It is busy that many times."""
        asked = []

        def said(tool, what, *words):
            asked.append(what)
            if busy.get(what, 0) >= asked.count(what):
                raise early.Stop("hdiutil: Resource busy")
            if what == "attach":
                self.place = Path(words[-1])
                (self.place / "OpenRamble.app").touch()
            else:
                (self.place / "OpenRamble.app").unlink()
        with mock.patch.object(early, "said", said), mock.patch.object(early.time, "sleep"), mock.patch("sys.stdout"):
            with early.app_in(Path("/OpenRamble.dmg")) as app:
                self.assertTrue(app.exists())
        return asked

    def test_macos_forgets_the_app_before_the_image_closes(self):
        # Otherwise it opens the image by itself later, and starts that app instead of the installed one.
        def forget(app):
            self.assertTrue(app.exists())
            self.forgotten = app
        with mock.patch.object(early, "forget", forget):
            self.opened({})
        self.assertEqual(self.forgotten, self.place / "OpenRamble.app")

    def test_a_busy_one_is_asked_again(self):
        self.assertEqual(self.opened({"attach": 1, "detach": 3}), ["attach"] * 2 + ["detach"] * 4)
        self.assertFalse(self.place.exists())

    def test_one_that_stays_open_stops_nothing_and_nothing_in_it_is_deleted(self):
        self.opened({"detach": 9})
        self.assertTrue((self.place / "OpenRamble.app").exists())
        early.shutil.rmtree(self.place)

    def test_one_that_cannot_be_opened_stops_the_way(self):
        with self.assertRaisesRegex(early.Stop, "busy"):
            self.opened({"attach": 9})


class TwoAnswers(unittest.TestCase):
    """GitHub and the Mac, whoever says first that the tests of dictation are green."""

    def ask(self, github, here=0, compiled=True, seconds=0.3):
        """`github` is what it answers, one after the other; the Mac's tests take `seconds`. Returns the code and who ran."""
        with tempfile.TemporaryDirectory() as folder:
            place = Path(folder)
            for name in ("scripts/ci", "bin", "Packages"):
                (place / name).mkdir(parents=True)
            (place / "answers").write_text("\n".join(github))
            (place / "scripts/ci/proof.py").write_text(
                "from pathlib import Path\np = Path('answers')\na = p.read_text().split()\nprint(a[0])\n"
                "p.write_text('\\n'.join(a[1:] or a))\n")
            for name, text in {"bin/swift": "exit 0",
                               "scripts/ci/mac-tests.py": f"echo began >> here; sleep {seconds}; echo ended >> here; exit {here}"}.items():
                (place / name).write_text(f"#!/bin/bash\n{text}\n")
                (place / name).chmod(0o755)
            if compiled:
                (place / "app").mkdir()
            done = subprocess.run(
                [sys.executable, str(ROOT / "scripts/ci/dictation.py"), "abc", "app"], cwd=place, capture_output=True, text=True, timeout=20,
                env={**os.environ, "PATH": f"{place / 'bin'}:{os.environ['PATH']}", "DICTATION_PAUSE": "0.05"})
            ran = (place / "here").read_text().split() if (place / "here").exists() else []
            return done.returncode, ran

    def test_github_was_first(self):
        self.assertEqual(self.ask(["green"]), (0, []))
        # Nothing runs beside the compiler.
        self.assertEqual(self.ask(["running", "running", "green"], compiled=False), (0, []))
        self.assertEqual(self.ask([*["running"] * 6, "green"], seconds=15), (0, ["began"]))

    def test_the_mac_was_first(self):
        self.assertEqual(self.ask(["running"]), (0, ["began", "ended"]))
        self.assertEqual(self.ask(["no"], compiled=False), (0, ["began", "ended"]))

    def test_red_on_the_mac_waits_for_github(self):
        self.assertEqual(self.ask([*["running"] * 20, "green"], here=1), (0, ["began", "ended"]))
        self.assertEqual(self.ask([*["running"] * 20, "no"], here=1), (1, ["began", "ended"]))


class TheWay(unittest.TestCase):
    """The whole command, with a real repository, and with stand-ins for the Mac,
    GitHub and the tests."""

    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.place = Path(folder.name).resolve()
        self.origin, self.root = self.place / "origin.git", self.place / "work"
        self.git("init", "--quiet", "--bare", "--initial-branch=main", str(self.origin), cwd=self.place)
        self.git("clone", "--quiet", str(self.origin), str(self.root), cwd=self.place)
        # git tidies up in the background after a push and a commit, and would still write while the folder goes away.
        self.git("config", "receive.autogc", "false", cwd=self.origin)
        self.git("config", "maintenance.auto", "false")
        for name in ("scripts/update-appcast.py", "scripts/ci/dictation.py"):
            self.write(name, (ROOT / name).read_text())
        self.write("apps/macos/project.yml", '    MARKETING_VERSION: "0.73.0"\n    CURRENT_PROJECT_VERSION: "154"\n')
        self.write("docs/release-notes/0.73.0.md", "- It reads lips\n")
        self.write("docs/appcast.xml", """<rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel>
            <item><title>0.72.0</title><sparkle:version>153</sparkle:version><sparkle:shortVersionString>0.72.0</sparkle:shortVersionString>
            <enclosure url="https://example.org/153.dmg" /></item></channel></rss>""")
        self.write(".gitignore", "artifacts/\n")
        # What the Mac does, each a program that writes down that it ran.
        for name, more in {
            "scripts/build-ffi.sh": "",
            "scripts/build-dmg.sh": 'mkdir -p artifacts/dmg && echo "$BUILD_NUMBER_OVERRIDE" > artifacts/dmg/OpenRamble-0.73.0.dmg',
            "scripts/check-network-surface.sh": "", "scripts/check-diagnostics-surface.sh": "",
            "scripts/check.sh": "", "scripts/open-in-an-empty-home.sh": "",
            "scripts/ci/proof.py": "", "scripts/archive-release-symbols.py": "",
        }.items():
            self.program(self.root / name, more)
        self.program(self.root / "scripts/ci/proof.py", python=True)
        self.program(self.root / "scripts/archive-release-symbols.py", python=True)
        self.write("scripts/archive-release-symbols.py", "import pathlib, sys\npathlib.Path(sys.argv[2], 'symbols.zip').touch()\n"
                   + (self.root / "scripts/archive-release-symbols.py").read_text())
        self.git("add", "--all")
        self.git("commit", "--quiet", "-m", "0.73")
        self.git("push", "--quiet", "origin", "main")
        self.git("checkout", "--quiet", "-b", "feature")
        self.git("push", "--quiet", "origin", "feature")
        for name in ("gh", "swift"):
            self.program(self.place / "bin" / name)

        here = mock.patch.multiple(early, ROOT=self.root, IMAGE=self.root / "artifacts/dmg",
                                   ARCHIVE=self.root / "artifacts/build/OpenRamble.xcarchive", HOME=self.place / "home", FOLDER=self.root,
                                   accepts=mock.DEFAULT, signed=mock.DEFAULT, app_in=self.app_in, check_keys=mock.DEFAULT,
                                   version_people_have=mock.DEFAULT, wait_until=mock.DEFAULT)
        self.stood_in = here.start()
        self.addCleanup(here.stop)
        self.stood_in["signed"].return_value = "signature"
        path = mock.patch.dict(os.environ, {"PATH": f"{self.place / 'bin'}:{os.environ['PATH']}", "RAN": str(self.place / "ran")})
        path.start()
        self.addCleanup(path.stop)

    @staticmethod
    @contextmanager
    def app_in(image):
        yield Path("/OpenRamble.app")

    def git(self, *words, cwd=None):
        return subprocess.run(["git", "-c", "user.name=t", "-c", "user.email=t@example.org", *words],
                              cwd=cwd or self.root, check=True, capture_output=True, text=True).stdout.strip()

    def write(self, name, text):
        (self.root / name).parent.mkdir(parents=True, exist_ok=True)
        (self.root / name).write_text(text)

    def program(self, place, more="", python=False):
        """Notes its name and words, and is red if a file red-NAME lies beside the notes."""
        place.parent.mkdir(parents=True, exist_ok=True)
        if python:
            place.write_text("import os, sys\nname = os.path.basename(__file__)\nran = os.environ['RAN']\n"
                             "open(ran, 'a').write(' '.join([name, *sys.argv[1:]]) + '\\n')\n"
                             "red = os.path.exists(f'{ran}-red-{name}')\n"
                             "asked = sys.argv[1:3]\n"
                             "print('symbols.zip' if asked[0] != 'state' else 'green' if asked[1] == 'dictation' and not red else 'no')\n"
                             "sys.exit(red)\n")
        else:
            place.write_text('#!/bin/bash\necho "$(basename "$0") $*" >> "$RAN"\n'
                             + (more + "\n" if more else "") + '[[ ! -e "$RAN-red-$(basename "$0")" ]]\n')
            place.chmod(0o755)

    def red(self, *names):
        for name in names:
            (self.place / f"ran-red-{name}").touch()

    def ran(self):
        notes = self.place / "ran"
        return notes.read_text().splitlines() if notes.exists() else []

    def offered(self):
        return [(entry["build"], entry["channel"]) for entry in early.entries(self.git("show", "main:docs/appcast.xml", cwd=self.origin))]

    def run_it(self, *words):
        with mock.patch.dict(os.environ, {f"GIT_{who}_{what}": "t@example.org" for who in ("AUTHOR", "COMMITTER") for what in ("NAME", "EMAIL")}), \
             mock.patch("sys.stdout", new_callable=io.StringIO) as self.told:
            return early.main(list(words))

    def test_it_goes_out_and_the_rest_is_tested_afterwards(self):
        self.run_it("--say", "Lips in Russian")
        self.assertEqual(self.offered(), [("153", None), ("153.1", "early")])
        ran = self.ran()
        published = next(i for i, line in enumerate(ran) if line.startswith("gh release create early-153.1"))
        self.assertIn("--prerelease", ran[published])
        self.assertIn(self.git("rev-parse", "feature"), ran[published])
        for before in ("build-dmg.sh", "proof.py state dictation", "open-in-an-empty-home.sh", "check-network-surface.sh"):
            self.assertTrue(any(line.startswith(before) for line in ran[:published]), before)
        self.stood_in["accepts"].assert_called_once()
        # The symbols are for us alone, and larger than the image: nobody waits for them.
        self.assertNotIn("symbols.zip", ran[published])
        self.assertTrue(any(re.match(r"gh release upload early-153.1 \S+/symbols.zip ", line) for line in ran[published:]))
        self.assertEqual(ran[-1], "check.sh packages mac-core mac-app")
        feed = self.git("show", "main:docs/appcast.xml", cwd=self.origin)
        self.assertIn("Lips in Russian", feed)
        self.assertIn("It reads lips", feed)
        self.assertIn(f"{early.DOWNLOADS}/early-153.1/OpenRamble-0.73.0.dmg", feed)
        # The branch itself stays as it was, and main got the feed and nothing of the branch.
        self.assertEqual(self.git("status", "--porcelain"), "")
        self.assertEqual(self.git("worktree", "list").count("\n"), 0)
        times = json.loads((self.place / "home/times.jsonl").read_text())
        self.assertIn("the signed image", times["steps"])

    def test_what_reads_the_other_russian_model_comes_along(self):
        self.write("Packages/LocalASR/Sources/LocalASR/TheWhisperEar.swift", "")
        self.write("scripts/build-dmg.sh", (self.root / "scripts/build-dmg.sh").read_text()
                   + 'echo "with it: ${WITH_TRANSCRIBE_CPP:-0}" >> "$RAN"\n')
        self.program(self.root / "scripts/build-cohere-ear.sh")
        self.git("add", "--all")
        self.git("commit", "--quiet", "-m", "TheWhisper")
        self.git("push", "--quiet", "origin", "feature")
        # It is compiled with cmake, and that is asked before anything is built.
        with self.assertRaisesRegex(early.Stop, "cmake"), mock.patch.object(early.shutil, "which", return_value=None):
            self.run_it()
        self.assertFalse([line for line in self.ran() if line.startswith("build-")])
        self.program(self.place / "bin/cmake")
        self.run_it()
        built = [line.split()[0] for line in self.ran() if line.startswith("build-")]
        self.assertEqual(built, ["build-ffi.sh", "build-cohere-ear.sh", "build-dmg.sh"])
        self.assertIn("with it: 1", self.ran())

    def test_macos_forgets_what_was_built_here(self):
        with mock.patch.object(early, "forget") as forget:
            self.run_it("--try")
        self.assertEqual({call.args[0].relative_to(self.root).parts[1] for call in forget.mock_calls}, {"build", "early"})

    def test_trying_publishes_nothing(self):
        self.run_it("--try")
        self.assertEqual(self.offered(), [("153", None)])
        self.assertFalse([line for line in self.ran() if line.startswith("gh release")])

    def built(self):
        return len([line for line in self.ran() if line.startswith("build-dmg.sh")])

    def test_what_was_tried_goes_out_as_it_is(self):
        self.run_it("--try")
        self.run_it("--rest-elsewhere")
        self.assertEqual(self.built(), 1)
        self.assertEqual(self.offered(), [("153", None), ("153.1", "early")])
        self.assertTrue(any(re.match(r"gh release upload early-153.1 \S+/symbols.zip ", line) for line in self.ran()))
        # The version that people have was asked again: another one may be out by now.
        self.assertEqual(self.stood_in["accepts"].call_count, 2)
        # Nothing of it is left for the next number.
        self.run_it("--rest-elsewhere")
        self.assertEqual(self.built(), 2)

    def test_another_commit_or_another_image_is_built(self):
        self.run_it("--try")
        self.write("new.txt", "x")
        self.git("add", "--all")
        self.git("commit", "--quiet", "-m", "one more")
        self.git("push", "--quiet", "origin", "feature")
        self.run_it("--try")
        self.assertEqual(self.built(), 2)
        # What is built there afterwards doesn't touch the one that waits. A change of that one does.
        (self.root / "artifacts/dmg/OpenRamble-0.73.0.dmg").write_text("another one")
        (self.place / "home/tried/153.2/OpenRamble-0.73.0.dmg").write_text("another one")
        self.run_it("--rest-elsewhere")
        self.assertEqual(self.built(), 3)

    def one_more(self, name):
        self.write(name, "x")
        self.git("add", "--all")
        self.git("commit", "--quiet", "-m", name)
        self.git("push", "--quiet", "origin", "feature")
        return self.git("rev-parse", "HEAD")

    def line_is_free(self):
        return subprocess.run([sys.executable, "-c", "import fcntl, sys\n"
                               "fcntl.lockf(open(sys.argv[1], 'a'), fcntl.LOCK_EX | fcntl.LOCK_NB)",
                               str(self.place / "home/lock")], capture_output=True).returncode == 0

    def test_it_goes_out_by_itself_once_the_round_is_green(self):
        seen = []

        def word(sha):
            # The next version can be built meanwhile, and nothing is out yet.
            seen.append((sha, self.line_is_free(), self.offered()))
            return "success"
        with mock.patch.object(early, "word_about", side_effect=word):
            self.run_it("--after-round")
        self.assertEqual(seen, [(self.git("rev-parse", "HEAD"), True, [("153", None)])])
        self.assertEqual(self.offered(), [("153", None), ("153.1", "early")])
        self.assertFalse([line for line in self.ran() if line.startswith("check.sh")])
        noted = json.loads((self.place / "home/times.jsonl").read_text().splitlines()[-1])
        self.assertIn("the round of tests", noted["steps"])
        self.assertEqual(list((self.place / "home/tried").iterdir()), [])

    def test_a_red_round_publishes_nothing_and_keeps_the_image(self):
        with mock.patch.object(early, "word_about", return_value="failure"), self.assertRaisesRegex(early.Stop, "round of tests is red"):
            self.run_it("--after-round")
        self.assertEqual(self.offered(), [("153", None)])
        with mock.patch.object(early, "word_about", return_value="success"):
            self.run_it("--after-round")
        self.assertEqual((self.built(), self.offered()), (1, [("153", None), ("153.1", "early")]))

    def test_the_word_is_a_status_of_the_commit(self):
        sha = self.git("rev-parse", "HEAD")
        self.program(self.place / "bin/gh", '[[ "$2" != */statuses\\?* ]] || cat "$RAN-word"')
        self.run_it("word", "green")
        self.run_it("word", "red", sha)
        told = [line for line in self.ran() if line.startswith("gh api -X POST")]
        self.assertEqual([re.findall(r"statuses/(\w+) -f state=(\w+) -f context=round", line)[0] for line in told],
                         [(sha, "success"), (sha, "failure")])
        with self.assertRaises(early.Stop):
            self.run_it("word", "maybe")
        # GitHub gives the newest first, and others leave statuses too.
        said = [{"context": "Pages", "state": "failure"}, {"context": "round", "state": "success"},
                {"context": "round", "state": "failure"}]
        for answer, word in ((said, "success"), (said[:1], ""), ([], "")):
            (self.place / "ran-word").write_text(json.dumps(answer))
            self.assertEqual(early.word_about(sha), word)
        (self.place / "ran-word").write_text("no network")
        with self.assertRaisesRegex(early.Stop, "Nobody said"):
            early.wait_for_round(sha, minutes=0.001, pause=0.01)

    def test_a_finished_one_does_not_stand_in_line(self):
        self.run_it("--try")
        with mock.patch.object(early, "one_at_a_time", wraps=early.one_at_a_time) as waits, \
             mock.patch.object(early, "go_on_in_the_folder") as goes_on:
            self.run_it("--rest-elsewhere")
        self.assertEqual([call.args[0] for call in waits.call_args_list], ["publishing"])
        goes_on.assert_not_called()
        self.assertEqual(self.offered(), [("153", None), ("153.1", "early")])

    def test_two_finished_ones_wait_side_by_side(self):
        first = self.git("rev-parse", "HEAD")
        self.run_it("--try")
        self.one_more("two.txt")
        self.run_it("--try")
        second = self.git("rev-parse", "HEAD")
        self.git("checkout", "--quiet", "--detach", first)
        self.run_it("--rest-elsewhere")
        self.git("checkout", "--quiet", "--detach", second)
        self.run_it("--rest-elsewhere")
        self.assertEqual((self.built(), self.offered()), (2, [("153", None), ("153.2", "early"), ("153.1", "early")]))

    def test_one_that_was_overtaken_does_not_go_out(self):
        self.run_it("--try")
        first = self.git("rev-parse", "HEAD")
        self.one_more("two.txt")

        def word(sha):
            # While this one waits, the next is faster.
            if sha == first:
                self.git("checkout", "--quiet", "feature")
                with mock.patch("sys.stdout", new_callable=io.StringIO):
                    early.main(["--rest-elsewhere"])
            return "success"
        self.git("checkout", "--quiet", "--detach", first)
        with mock.patch.object(early, "word_about", side_effect=word), self.assertRaisesRegex(early.Stop, "newer than 153.1"):
            self.run_it("--after-round")
        self.assertEqual(self.offered(), [("153", None), ("153.2", "early")])

    @contextmanager
    def an_installed_ramble(self, build, new=b"new"):
        """The Mac's programs that change the app, as scripts/tests/test_swap_in.py has them."""
        spec = importlib.util.spec_from_file_location("test_swap_in", ROOT / "scripts/tests/test_swap_in.py")
        theirs = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(theirs)
        for name in ("ditto", "cp", "pgrep", "swift", "open", "codesign"):
            self.write(self.place / "bin" / name, f"#!/bin/bash\n{theirs.PROGRAMS[name]}\n")
            (self.place / "bin" / name).chmod(0o755)

        def program(app, number, words):
            for file, inside in (("Info.plist", plistlib.dumps({"CFBundleVersion": number})), ("MacOS/OpenRamble", words)):
                (app / "Contents" / file).parent.mkdir(parents=True, exist_ok=True)
                (app / "Contents" / file).write_bytes(inside)
        apps, image, now = self.place / "Applications", self.place / "image/OpenRamble.app", self.place / "open"
        program(apps / "OpenRamble.app", build, b"old")
        program(image, "153.1", new)
        now.mkdir(exist_ok=True)
        for one in now.iterdir():
            one.unlink()
        (now / "4711").write_text(f"{apps}/OpenRamble.app/Contents/MacOS")
        real = early.swap_in

        def swap_in():
            with mock.patch.object(early, "ROOT", ROOT):
                module = real()
            module.DATA = self.place / "data"
            return module
        with mock.patch.multiple(early, APPLICATIONS=apps, app_in=lambda _: nullcontext(image), swap_in=swap_in), \
             mock.patch.dict(os.environ, {"OPEN": str(now), "HOME": str(self.place)}), mock.patch("time.sleep"):
            yield lambda: ((apps / "OpenRamble.app/Contents/MacOS/OpenRamble").read_bytes(), len(list(now.iterdir())))

    def test_this_mac_has_it_before_the_others(self):
        self.run_it("--try")
        with self.an_installed_ramble("153") as state:
            self.run_it("here")
            self.assertEqual(state(), (b"new", 1))
            self.assertEqual((self.place / "home/before-here/OpenRamble.app/Contents/MacOS/OpenRamble").read_bytes(), b"old")
        self.assertEqual(self.offered(), [("153", None)])
        # And it still goes out to the others, as it is.
        self.run_it("--rest-elsewhere")
        self.assertEqual((self.built(), self.offered()), (1, [("153", None), ("153.1", "early")]))

    def test_what_does_not_belong_onto_this_mac(self):
        with self.assertRaisesRegex(early.Stop, "No such image"):
            self.run_it("here")
        self.run_it("--try")
        with self.an_installed_ramble("154") as state, self.assertRaisesRegex(early.Stop, "not newer"):
            self.run_it("here", "153.1")
        self.assertEqual(state(), (b"old", 1))
        # A program that ends at once, and a recording that nobody wants to be asked about.
        with self.an_installed_ramble("153", new=b"exit(0)") as state:
            with self.assertRaisesRegex(early.Stop, "153 is back and open"):
                self.run_it("here")
            self.assertEqual(state(), (b"old", 1))
            (self.place / "data/Recordings/.incomplete/one").mkdir(parents=True)
            with self.assertRaisesRegex(early.Stop, "is recording"):
                self.run_it("here")
            self.assertEqual(state(), (b"old", 1))

    def test_images_that_nobody_published_go_after_a_day(self):
        self.run_it("--try")
        old = self.place / "home/tried/153.1"
        os.utime(old, (time.time() - 90_000,) * 2)
        (self.place / "home/tried/made.json").write_text("{}")  # As it lay there before.
        os.utime(self.place / "home/tried/made.json", (time.time() - 90_000,) * 2)
        self.one_more("two.txt")
        self.run_it("--try")
        self.assertEqual([place.name for place in (self.place / "home/tried").iterdir()], ["153.2"])

    def test_the_times_say_where_the_image_stood(self):
        log = self.place / "image.log"
        log.write_text("→ Generating a project (0:02)\n→ Compiling (0:04)\nnoise (1:00)\n→ I sign (3:10)\n"
                       "→ Sending for notarization (this takes a few minutes) (3:12)\n→ Notarized (4:42)\n")
        self.assertEqual(early.inside(log), {"Compiling": 186, "Sending for notarization (this takes a few minutes)": 90})
        self.assertEqual(early.inside(self.place / "none.log"), {})

    def test_a_trial_that_was_red_leaves_nothing_to_publish(self):
        self.stood_in["accepts"].side_effect = early.Stop("another signer")
        with self.assertRaises(early.Stop):
            self.run_it("--try")
        self.stood_in["accepts"].side_effect = None
        self.run_it("--rest-elsewhere")
        self.assertEqual(self.built(), 2)

    def test_the_branch_that_was_only_for_its_test_goes(self):
        sha = self.git("rev-parse", "HEAD")
        self.git("push", "--quiet", "origin", "HEAD:refs/heads/early/lips", "main:refs/heads/early/other")
        self.git("commit", "--quiet", "--allow-empty", "-m", "the next one")
        self.git("push", "--quiet", "origin", "HEAD:refs/heads/early/next")
        self.git("checkout", "--quiet", "--detach", sha)
        self.git("commit", "--quiet", "--allow-empty", "-m", "the one")
        self.git("push", "--quiet", "origin", "HEAD:refs/heads/early/one")

        def left():
            return self.git("for-each-ref", "--format=%(refname:lstrip=2)", "refs/heads/early", cwd=self.origin).split()
        # GitHub hasn't made the tag, so nothing else would hold the commit.
        self.run_it("--rest-elsewhere")
        self.assertEqual(left(), ["early/lips", "early/next", "early/one", "early/other"])
        self.program(self.place / "bin/gh", f"[[ $2 != create ]] || git -C {self.origin} tag $3 {self.git('rev-parse', 'HEAD')}")
        self.run_it("--rest-elsewhere")
        self.assertEqual(left(), ["early/lips", "early/next", "early/other"])

    def test_nothing_goes_out_when_one_of_the_three_is_red(self):
        for red in (["proof.py", "swift"], ["build-dmg.sh"], ["open-in-an-empty-home.sh"], ["check-network-surface.sh"]):
            with self.subTest(red=red):
                for old in self.place.glob("ran*"):
                    old.unlink()
                self.red(*red)
                # The dictation tests: not green at GitHub, so they run here, and are red here too.
                with self.assertRaises(early.Stop):
                    self.run_it()
                self.assertEqual(self.offered(), [("153", None)])
                self.assertFalse([line for line in self.ran() if line.startswith("gh release")])

    def test_an_update_that_people_could_not_install_does_not_go_out(self):
        self.stood_in["accepts"].side_effect = early.Stop("another signer")
        with self.assertRaises(early.Stop):
            self.run_it()
        self.assertEqual(self.offered(), [("153", None)])

    def test_a_red_test_afterwards_takes_it_out_again(self):
        self.red("check.sh")
        with self.assertRaisesRegex(early.Stop, "153.1 is no longer offered"):
            self.run_it()
        self.assertEqual(self.offered(), [("153", None)])

    def test_the_rest_can_be_tested_on_another_mac(self):
        self.run_it("--rest-elsewhere")
        self.assertEqual(self.offered(), [("153", None), ("153.1", "early")])
        self.assertFalse([line for line in self.ran() if line.startswith("check.sh")])
        # Whoever tests it there has to know which commit, and what to do when it is red.
        self.assertIn(f"./scripts/check.sh packages mac-core mac-app   on {self.git('rev-parse', 'feature')}", self.told.getvalue())
        self.assertIn("./scripts/early.py take-out 153.1", self.told.getvalue())
        self.assertNotIn("green too", self.told.getvalue())
        # Red there: this takes it back here.
        self.run_it("take-out", "153.1")
        self.assertEqual(self.offered(), [("153", None)])

    def test_a_red_one_ends_the_others_with_all_they_started(self):
        steps = early.Steps(self.place / "logs")
        steps.start("long", "bash", "-c", f"sleep 60 & echo $! > {self.place}/child; wait")
        while not (self.place / "child").exists() or not (self.place / "child").read_text():
            time.sleep(0.02)
        steps.start("red", "false")
        with self.assertRaisesRegex(early.Stop, "red: not green"):
            steps.finish()
        child = (self.place / "child").read_text().strip()
        for _ in range(100):
            left = subprocess.run(["ps", "-o", "stat=", "-p", child], capture_output=True, text=True).stdout.strip()
            if not left or left.startswith("Z"):
                return
            time.sleep(0.02)
        self.fail("the sleep still runs")

    def test_what_needs_a_file_begins_when_it_is_there(self):
        steps, image = early.Steps(self.place / "logs"), self.place / "image"
        steps.start_after(image, "opens", "bash", "-c", f"[[ -e {image} && ! -e {self.place}/checked ]]")
        steps.start("Apple", "bash", "-c", f"sleep 0.3; touch {image}; sleep 1; touch {self.place}/checked")
        with mock.patch("sys.stdout"):
            steps.finish()
        self.assertEqual([name for name, _ in steps.took], ["opens", "Apple"])
        self.assertLess(steps.took[0][1], 1)
        steps.start_after(self.place / "nothing", "opens", "true")
        steps.start("Apple", "true")
        with self.assertRaisesRegex(early.Stop, "nothing made"), mock.patch("sys.stdout"):
            steps.finish()

    def test_a_mac_forbids_to_end_what_has_just_ended(self):
        steps = early.Steps(self.place / "logs")
        steps.start("red", "false")
        steps.start("beside it", "sleep", "0.3")
        with mock.patch.object(early.os, "killpg", side_effect=PermissionError), self.assertRaisesRegex(early.Stop, "red: not green"):
            steps.finish()

    def test_the_last_good_one_comes_back_under_a_higher_number(self):
        self.run_it()
        good = self.git("rev-parse", "feature")
        self.git("tag", "early-153.1", good)
        self.git("push", "--quiet", "origin", "early-153.1")
        # GitHub's download: the program leaves the image where it was asked to.
        (self.place / "bin/gh").write_text(
            '#!/bin/bash\necho "gh $*" >> "$RAN"\n[[ $2 != download ]] || touch "${@: -1}"/{OpenRamble-0.73.0.dmg,LICENSES-more-libraries.txt}\n')
        app = self.place / "old/OpenRamble.app"
        (app / "Contents").mkdir(parents=True)
        (app / "Contents/Info.plist").write_bytes(plistlib.dumps({"CFBundleShortVersionString": "0.73.0"}))

        @contextmanager
        def app_in(image):
            yield app
        with mock.patch.object(early, "app_in", app_in):
            self.run_it("back", "early-153.1")
        self.assertEqual(self.offered(), [("153", None), ("153.2", "early"), ("153.1", "early")])
        self.assertEqual((self.root / "artifacts/dmg/OpenRamble-0.73.0.dmg").read_text(), "153.2\n")
        released = next(line for line in self.ran() if line.startswith("gh release create early-153.2"))
        self.assertIn(good, released)
        self.assertIn("LICENSES-more-libraries.txt", released)
        # Compiled and tested once already.
        self.assertEqual(sum(line.startswith("build-ffi.sh") for line in self.ran()), 1)
        self.assertEqual(sum(line.startswith("check.sh") for line in self.ran()), 1)
        self.assertIn("early version 153.1 again", self.git("show", "main:docs/appcast.xml", cwd=self.origin))

    def test_all_are_made_in_one_folder_that_keeps_what_was_compiled(self):
        folder, weights = self.place / "home/folder", self.root / early.NOT_PUBLIC
        reader = "Packages/LocalASR/Sources/LocalASR/TheWhisperEar.swift"

        def made_there(*words):
            with mock.patch.object(early, "FOLDER", folder), mock.patch.object(early.os, "chdir"), \
                 mock.patch.object(early.os, "execv", side_effect=InterruptedError) as goes_on:
                with self.assertRaises(InterruptedError):
                    self.run_it(*words)
            self.assertEqual(self.git("rev-parse", "HEAD", cwd=folder), self.git("rev-parse", "HEAD"))
            self.assertEqual(self.git("status", "--porcelain", cwd=folder), "")
            return goes_on.call_args.args[1][1:]

        self.write(".gitignore", "artifacts/\n*.bin\n*.xcframework\n")
        self.write(f"{early.NOT_PUBLIC}/list.json", "{}")
        self.write(reader, "")
        self.git("add", "--all")
        self.git("commit", "--quiet", "-m", "one")
        self.git("push", "--quiet", "origin", "feature")
        self.program(self.place / "bin/cmake")
        (weights / "aim-at-me.bin").write_text("1")
        self.assertEqual(made_there("--say", "Lips"), [str(folder / "scripts/early.py"), "--say", "Lips"])
        self.assertEqual((folder / early.NOT_PUBLIC / "aim-at-me.bin").read_text(), "1")

        # What a build leaves there, and when the sources were written.
        compiled, recognizer = folder / "artifacts/early/derived/app.o", folder / early.WITH_TRANSCRIBE[1] / "stamp"
        for left in (compiled, recognizer):
            left.parent.mkdir(parents=True)
            left.write_text("x")
        (folder / "docs/appcast.xml").write_text("half a change of a build that broke off")
        same, changed = folder / "apps/macos/project.yml", folder / "scripts/build-dmg.sh"
        written = [file.stat().st_mtime_ns for file in (same, changed)]
        made_there()
        self.assertTrue(recognizer.exists())
        self.write("scripts/build-dmg.sh", "#!/bin/bash\n")
        self.git("rm", "--quiet", reader)
        self.git("commit", "--quiet", "--all", "-m", "two")
        self.git("push", "--quiet", "origin", "feature")
        (weights / "aim-at-me.bin").unlink()
        (weights / "whisper-owner.bin").write_text("2")
        made_there()
        self.assertTrue(compiled.exists())
        self.assertEqual([file.stat().st_mtime_ns == then for file, then in zip((same, changed), written)], [True, False])
        self.assertEqual([file.name for file in (folder / early.NOT_PUBLIC).glob("*.bin")], ["whisper-owner.bin"])
        self.assertFalse(recognizer.exists())

        # Somebody else's worktree whose folder is gone may be all that holds a commit.
        self.git("worktree", "add", "--quiet", "--detach", str(self.place / "theirs"))
        early.shutil.rmtree(self.place / "theirs")
        self.assertEqual(made_there("--from-nothing", "--try"), [str(folder / "scripts/early.py"), "--try"])
        self.assertFalse(compiled.exists())
        self.assertIn(str(self.place / "theirs"), self.git("worktree", "list"))

    def test_the_second_waits_for_the_first_also_when_that_goes_on_in_the_folder(self):
        load = ("import importlib.util, os, sys, pathlib\n"
                f"spec = importlib.util.spec_from_file_location('early', {str(ROOT / 'scripts/early.py')!r})\n"
                "early = importlib.util.module_from_spec(spec); spec.loader.exec_module(early)\n"
                f"early.HOME = pathlib.Path({str(self.place / 'home')!r})\n"
                "early.one_at_a_time()\nprint('mine', flush=True)\n")
        first = subprocess.Popen([sys.executable, "-c", load + "os.execv('/bin/cat', ['cat'])"],
                                 stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
        self.assertEqual(first.stdout.readline(), "mine\n")
        first.stdin.write("goes on\n")
        first.stdin.flush()
        self.assertEqual(first.stdout.readline(), "goes on\n")
        second = subprocess.Popen([sys.executable, "-c", load], stdout=subprocess.PIPE, text=True)
        self.assertIn("begins when it is done", second.stdout.readline())
        self.assertIsNone(second.poll())
        first.communicate()
        self.assertEqual(second.communicate(timeout=30)[0], "mine\n")

    def test_symbols_that_do_not_go_up_stop_nothing(self):
        symbols = self.place / "symbols.zip"
        symbols.write_text("x")
        self.red("gh")
        with mock.patch("sys.stdout"):
            early.add_symbols("153.1", symbols)
        self.assertEqual((self.place / "home/symbols.zip").read_text(), "x")

    def test_only_a_commit_that_is_on_github(self):
        self.write("new.txt", "x")
        with self.assertRaisesRegex(early.Stop, "not committed"):
            self.run_it()
        self.git("add", "--all")
        self.git("commit", "--quiet", "-m", "mine alone")
        with self.assertRaisesRegex(early.Stop, "not on GitHub"):
            self.run_it()

    def test_somebody_else_pushes_to_main_in_between(self):
        other = self.place / "other"
        self.git("clone", "--quiet", str(self.origin), str(other), cwd=self.place)
        (other / "theirs.txt").write_text("x")
        self.git("add", "--all", cwd=other)
        self.git("commit", "--quiet", "-m", "theirs", cwd=other)
        real, raced = early.said, []

        def said(*command, **options):
            if command[:2] == ("git", "commit") and not raced:
                raced.append(True)
                self.git("push", "--quiet", "origin", "main", cwd=other)
            return real(*command, **options)
        with mock.patch.object(early, "said", side_effect=said):
            self.run_it()
        self.assertEqual(self.offered(), [("153", None), ("153.1", "early")])
        self.assertEqual(self.git("show", "main:theirs.txt", cwd=self.origin), "x")


class Signing(unittest.TestCase):
    """The function of build-dmg.sh that asks Apple's clock."""

    def sealed(self, silent):
        script = (ROOT / "scripts/build-dmg.sh").read_text()
        begin = script.index("  sealed() {\n")
        function = script[begin:script.index("\n  }\n", begin) + 5]
        with tempfile.TemporaryDirectory() as folder:
            place = Path(folder)
            (place / "codesign").write_text(
                f'#!/bin/bash\necho "$*" >> {place}/asked\n[[ $(wc -l < {place}/asked) -gt {silent} ]]\n')
            (place / "sleep").write_text("#!/bin/bash\n")
            for name in ("codesign", "sleep"):
                (place / name).chmod(0o755)
            run = subprocess.run(
                ["bash", "-c", f"set -euo pipefail\nCODESIGN_ARGS=(--force)\nDEVELOPER_ID='Mik (1)'\n{function}"
                 "\nsealed --options runtime 'the app'\necho goes on"],
                capture_output=True, text=True, env={"PATH": f"{place}:{os.environ['PATH']}"})
            return run, (place / "asked").read_text().splitlines()

    def test_a_moment_without_network_is_waited_for(self):
        run, asked = self.sealed(silent=2)
        self.assertIn("goes on", run.stdout)
        self.assertEqual(asked, ["--force --timestamp --sign Mik (1) --options runtime the app"] * 3)

    def test_a_signature_that_never_comes_stops_the_version(self):
        run, asked = self.sealed(silent=99)
        self.assertNotEqual(run.returncode, 0)
        self.assertNotIn("goes on", run.stdout)
        self.assertEqual(len(asked), 5)


if __name__ == "__main__":
    unittest.main()
