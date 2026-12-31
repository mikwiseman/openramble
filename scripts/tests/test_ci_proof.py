import importlib.util
import os
import re
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("proof", ROOT / "scripts/ci/proof.py")
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)

TREE = [
    ("Packages/DictationCore/Package.swift", "100644 blob aaa"),
    ("Packages/LocalASR/Package.swift", "100644 blob aab"),
    ("apps/ios/project.yml", "100644 blob bbb"),
    ("apps/macos/project.yml", "100644 blob bbc"),
    ("engine/ore.c", "100644 blob bbd"),
    ("apps/android/build.gradle.kts", "100644 blob ccc"),
    ("research/README.md", "100644 blob ddd"),
    (".github/workflows/ci.yml", "100644 blob eee"),
    (".github/workflows/some-probe.yml", "100644 blob ggg"),
    ("scripts/ci/xcode-version", "100644 blob fff"),
]


def changed(path):
    return [(other, "100644 blob 000" if other == path else text) for other, text in TREE]


class Names(unittest.TestCase):
    def moves(self, job, path):
        self.assertIn(path, dict(TREE))
        return module.name(job, TREE) != module.name(job, changed(path))

    def test_the_same_files_have_the_same_name_in_any_order(self):
        self.assertEqual(module.name("packages", TREE), module.name("packages", TREE[::-1]))

    def test_code_settings_and_compiler_are_all_part_of_it(self):
        for job in module.KNOWN:
            for path in (".github/workflows/ci.yml", "scripts/ci/xcode-version"):
                self.assertTrue(self.moves(job, path), f"{job} forgets {path}")
        for job in module.JOBS:
            self.assertTrue(self.moves(job, "Packages/DictationCore/Package.swift"), job)

    def test_an_intel_mac_and_a_lesson_are_asked_again_only_for_what_they_use(self):
        for job, moved in (("intel", True), ("lesson-helper", False)):
            self.assertEqual(self.moves(job, "Packages/LocalASR/Package.swift"), moved)
            self.assertTrue(self.moves(job, "engine/ore.c"))
            for path in ("Packages/DictationCore/Package.swift", "apps/macos/project.yml"):
                self.assertFalse(self.moves(job, path), f"{job}: {path}")

    def test_what_a_job_does_not_read_does_not_repeat_it(self):
        for job in module.KNOWN:
            self.assertFalse(self.moves(job, "research/README.md"), job)
            self.assertFalse(self.moves(job, ".github/workflows/some-probe.yml"), job)
        self.assertFalse(self.moves("packages", "apps/android/build.gradle.kts"))
        self.assertFalse(self.moves("intel", "apps/ios/project.yml"))
        self.assertTrue(self.moves("iphone", "apps/ios/project.yml"))
        self.assertTrue(self.moves("mac-core", "apps/android/build.gradle.kts"))

    def test_a_new_name_and_a_missing_file_count(self):
        self.assertNotEqual(module.name("packages", TREE), module.name("packages", TREE[1:]))
        renamed = [("Packages/DictationCore/Other.swift", TREE[0][1])] + TREE[1:]
        self.assertNotEqual(module.name("packages", TREE), module.name("packages", renamed))

    def test_two_jobs_never_share_a_proof(self):
        self.assertEqual(len({module.name(job, TREE) for job in module.KNOWN}), len(module.KNOWN))


class WhatCounts(unittest.TestCase):
    RUN = {"path": module.WORKFLOW, "head_repository": {"full_name": module.REPOSITORY}}

    def test_only_our_own_ci_on_our_own_branch(self):
        fresh = {"expired": False}
        self.assertTrue(module.counts(fresh, self.RUN))
        self.assertTrue(module.counts(fresh, self.RUN | {"path": module.WORKFLOW + "@refs/heads/main"}))
        self.assertFalse(module.counts({"expired": True}, self.RUN))
        self.assertFalse(module.counts(fresh, self.RUN | {"path": ".github/workflows/other.yml"}))
        self.assertFalse(module.counts(fresh, self.RUN | {"head_repository": {"full_name": "someone/openramble"}}))
        self.assertFalse(module.counts(fresh, self.RUN | {"head_repository": None}))


class Plan(unittest.TestCase):
    def plan(self, wanted, proven=lambda proof: False, event="push", attempt="1"):
        with mock.patch.object(module, "tree", return_value=TREE), \
             mock.patch.object(module, "proven", side_effect=proven), \
             mock.patch.dict(os.environ, {"GITHUB_EVENT_NAME": event, "GITHUB_RUN_ATTEMPT": attempt}):
            return module.plan(wanted)

    def test_a_proof_saves_the_run(self):
        packages = module.name("packages", TREE)
        self.assertEqual(
            self.plan({"packages": True, "mac-app": True, "iphone": False}, lambda proof: proof == packages),
            {"packages": False, "mac-app": True, "iphone": False},
        )

    def test_the_night_and_a_repeat_by_hand_run_everything(self):
        for circumstance in ({"event": "schedule"}, {"attempt": "2"}):
            self.assertEqual(self.plan({"packages": True}, lambda proof: True, **circumstance), {"packages": True})

    def test_not_knowing_means_testing(self):
        def silent(proof):
            raise RuntimeError("GitHub did not answer")
        self.assertEqual(self.plan({"packages": True}, silent), {"packages": True})


class Release(unittest.TestCase):
    def missing(self, proven, jobs, second_recognizer=False, words=()):
        def ask(path):
            if "/statuses" in path:
                return [{"context": context, "state": state} for context, state in words]
            if "/jobs" in path:
                return {"jobs": [{"name": title, "conclusion": end} for title, end in jobs.items()]}
            ours = {"head_repository": {"full_name": module.REPOSITORY}}
            return {"workflow_runs": [{"id": 1, "path": module.WORKFLOW, **ours}, {"id": 2, "path": "other.yml", **ours}]}
        with mock.patch.object(module, "tree", return_value=TREE), \
             mock.patch.object(module, "proven", side_effect=proven), \
             mock.patch.object(module, "ask", side_effect=ask), \
             mock.patch.object(module.os.path, "exists", return_value=second_recognizer):
            return module.missing("abc")

    GREEN = {title: "success" for title in module.RELEASE_RESULTS}

    def test_what_github_still_works_on_is_worth_waiting_for(self):
        def running(status, **jobs):
            named = {title.replace("_", " "): {"status": now} for title, now in jobs.items()}
            with mock.patch.object(module, "runs_of", return_value=[({"status": status}, named)]):
                return module.running("abc")
        everything = [*module.RELEASE_PROOFS.values(), *module.RELEASE_RESULTS.values()]
        done = {title.replace(" ", "_"): "completed" for title in [*module.RELEASE_PROOFS, *module.RELEASE_RESULTS]}
        self.assertEqual(running("in_progress"), everything)
        self.assertEqual(running("in_progress", **done), [])
        self.assertEqual(running("in_progress", **done | {"Intel_Mac": "queued"}), ["intel"])
        self.assertEqual(running("completed", **done | {"Intel_Mac": "completed"}), [])
        with mock.patch.object(module, "runs_of", return_value=[]):
            self.assertEqual(module.running("abc"), [])

    def test_the_word_of_our_own_mac_counts_for_the_core_alone(self):
        def lacks(*words):
            return self.missing(lambda proof: False, self.GREEN, words=words)
        everything = list(module.RELEASE_PROOFS.values())
        self.assertEqual(lacks(), everything)
        self.assertEqual(lacks(("Pages", "success")), everything)
        self.assertEqual(lacks(("round", "success")), [job for job in everything if job != "core"])
        # GitHub gives the newest first.
        self.assertEqual(lacks(("round", "failure"), ("round", "success")), everything)

    def test_the_state_of_one_job_on_any_branch(self):
        def state(proven, status="in_progress", owner=module.REPOSITORY, **job):
            def ask(path):
                if "/jobs" in path:
                    return {"jobs": [{"name": "Dictation on Linux", **job}] if job else []}
                self.assertNotIn("branch=", path)
                return {"workflow_runs": [{"id": 1, "path": module.WORKFLOW, "status": status,
                                           "head_repository": {"full_name": owner}}]}
            with mock.patch.object(module, "tree", return_value=TREE), \
                 mock.patch.object(module, "proven", return_value=proven), \
                 mock.patch.object(module, "ask", side_effect=ask):
                return module.state("dictation", "abc")
        self.assertEqual(state(True), "green")
        self.assertEqual(state(False), "running")
        self.assertEqual(state(False, **{"status": "in_progress"}), "running")
        # Red, or left out by a label. Then it has to run somewhere else.
        self.assertEqual(state(False, **{"conclusion": "skipped", "status": "completed"}), "no")
        self.assertEqual(state(False, status="completed"), "no")
        # A stranger's run of the same commit says nothing.
        self.assertEqual(state(False, owner="somebody/openramble"), "no")

    def test_with_transcribe_cpp_another_app_is_built_than_at_github(self):
        with mock.patch.object(module, "tree", return_value=[]), mock.patch.object(module, "proven", return_value=True), \
             mock.patch.object(module, "said_green", return_value=False), \
             mock.patch.object(module, "runs_of", return_value=[]), mock.patch.object(module.os.path, "exists", return_value=True):
            self.assertEqual([module.state(job, "abc") for job in ("dictation", "lesson-helper", "core", "intel")],
                             ["green", "green", "no", "no"])

    def test_nothing_is_missing_when_all_is_proven(self):
        self.assertEqual(self.missing(lambda proof: True, self.GREEN), [])

    def test_what_is_not_proven_is_named(self):
        intel = module.name("intel", TREE)
        self.assertEqual(self.missing(lambda proof: proof != intel, self.GREEN), ["intel"])
        self.assertEqual(
            self.missing(lambda proof: True, self.GREEN | {"Network surface": "failure"}), ["network-surface"])

    def test_another_app_than_the_tested_one_has_no_proof(self):
        self.assertEqual(
            self.missing(lambda proof: True, self.GREEN, second_recognizer=True), ["core", "intel"])


class Weights(unittest.TestCase):
    """Two files that are not public: another app is built with them, and none for people without."""

    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.addCleanup(os.chdir, os.getcwd())
        os.chdir(folder.name)
        self.path, (_, self.reader) = next(iter(module.WEIGHTS.items()))
        os.makedirs(os.path.dirname(self.path))

    def test_only_code_that_reads_them_wants_them(self):
        self.assertEqual(module.not_here(), [])
        Path(self.reader).touch()
        self.assertEqual(module.not_here(), [self.path])
        self.assertEqual(module.main(["weights"]), 1)

    def test_another_file_of_that_name_is_not_it(self):
        Path(self.reader).touch()
        Path(self.path).write_bytes(b"the one before")
        self.assertEqual(module.not_here(), [self.path])
        right = (module.checksum(self.path), self.reader)
        with mock.patch.dict(module.WEIGHTS, {self.path: right}):
            self.assertEqual(module.not_here(), [])
            self.assertEqual(module.main(["weights"]), 0)

    def test_what_ci_tested_without_them_is_another_app(self):
        with mock.patch.object(module, "proven", return_value=True), mock.patch.object(module, "tree", return_value=TREE), \
             mock.patch.object(module, "runs_of", return_value=[]), mock.patch.object(module, "said_green", return_value=False):
            self.assertEqual(module.state("core", "abc"), "green")
            Path(self.path).write_bytes(b"weights")
            self.assertEqual(module.state("core", "abc"), "no")
            self.assertEqual(module.state("dictation", "abc"), "green")
            # The right one changes nothing: a release runs the tests that read it.
            right = (module.checksum(self.path), self.reader)
            with mock.patch.dict(module.WEIGHTS, {self.path: right}):
                self.assertEqual(module.state("core", "abc"), "green")

    def test_a_normal_version_leaves_out_what_only_early_ones_have(self):
        early_only, = module.EARLY_ONLY
        reader = module.WEIGHTS[early_only][1]
        Path(reader).touch()
        self.assertEqual(module.not_here(normal=True), [])
        self.assertEqual(module.not_here(), [early_only])
        Path(early_only).write_bytes(b"whose whisper")
        right = {early_only: (module.checksum(early_only), reader)}
        with mock.patch.dict(module.WEIGHTS, right):
            self.assertEqual(module.main(["weights"]), 0)
            self.assertEqual(module.main(["weights", "normal"]), 1)
            self.assertFalse(module.same_app())

    def test_the_tests_that_read_them_are_run_at_every_release(self):
        readers = [path for folder in ("Packages", "apps/macos") for path in (ROOT / folder).rglob("*Tests/**/*.swift")
                   if ".build" not in path.parts and "OreKeeper.bundledModelURL" in path.read_text(errors="ignore")]
        self.assertTrue(readers)
        for path in readers:
            self.assertIn("Packages/LocalASR/Tests", str(path))
            self.assertIn(f"\n{path.stem}\n", (ROOT / "scripts/ci/core-tests.txt").read_text())
        self.assertIn("./scripts/check.sh voice", (ROOT / "scripts/release.sh").read_text())

    def test_git_never_takes_them(self):
        ignored = (ROOT / ".gitignore").read_text().splitlines()
        for path in module.WEIGHTS:
            self.assertIn(path, ignored)


class TheWorkflow(unittest.TestCase):
    """proof.py and ci.yml name the same jobs."""

    CI = (ROOT / ".github/workflows/ci.yml").read_text()

    def test_a_release_asks_for_jobs_that_exist(self):
        for title in [*module.TITLES.values(), *module.RELEASE_RESULTS]:
            self.assertRegex(self.CI, rf"(?m)^    name: {re.escape(title)}$")

    def test_every_job_is_planned_and_leaves_its_proof(self):
        planned = set(re.findall(r'(?m)^ +([a-z-]+)="\$[A-Z_]+"', self.CI))
        left = set(re.findall(r"(?m)^          job: ([a-z-]+)$", self.CI))
        left |= set(re.findall(r"'(iphone(?:-and-ipad)?)'", self.CI))
        self.assertEqual(planned, set(module.KNOWN))
        self.assertEqual(left, set(module.KNOWN))

    def step(self, begin, end, **environment):
        """Runs one part of the first job, with stand-ins for git and proof.py, and returns what it wrote."""
        part = self.CI[self.CI.index(begin):self.CI.index(end)]
        with tempfile.TemporaryDirectory() as folder:
            place = Path(folder)
            for name, text in (("python3", 'shift 2; printf "%s\\n" "$@"'), ("git", '[[ -n "$CHANGED" ]] || exit 128; printf "%b" "$CHANGED"')):
                (place / name).write_text(f"#!/bin/bash\n{text}\n")
                (place / name).chmod(0o755)
            ran = subprocess.run(["bash", "-euo", "pipefail", "-c", part], capture_output=True, text=True, timeout=20, env={
                "PATH": f"{place}:{os.environ['PATH']}", "GITHUB_OUTPUT": str(place / "output"), "CHANGED": "", **environment})
            self.assertEqual(ran.returncode, 0, ran.stderr)
            wrote = (place / "output").read_text()
            return {line.split("=")[0] for line in wrote.splitlines() if line.endswith("=true")}, ran.stdout

    def started(self, *changed, event="pull_request", ref="refs/pull/1/merge", no_mac="false", all_tests="false"):
        """What a change starts, proofs left aside: the areas, and the jobs that proof.py is asked about."""
        areas, _ = self.step(
            "          # The areas that changed", "\n\n      - name: What of it is already proven", EVENT_NAME=event, GITHUB_REF=ref,
            CHANGED="".join(f"{path}\\n" for path in changed), BASE_SHA="base", BEFORE="before", ALL_TESTS=all_tests)
        names = ("night", "dictation", "core", "iphone", "intel", "mac_image", "lessons")
        jobs, said = self.step("          # At night all tests of the Mac run", "\n\n  core:\n", EVENT_NAME=event, NO_MAC=no_mac,
                               **{name.upper(): str(name in areas).lower() for name in names})
        return jobs | (areas & {"android", "engine", "rust", "desktop", "web", "cli"}), said

    NIGHT = {"packages", "mac-app", "mac-core", "iphone-and-ipad"}
    LINUX = {"android", "engine", "rust", "desktop", "web", "cli", "dictation", "lesson-helper"}

    def test_a_small_change_starts_little(self):
        for path, jobs in {
            "README.md": set(),
            "docs/guide.md": set(),
            "apps/macos/OpenRamble/UI/Window/Home.swift": {"dictation", "core"},
            "Packages/DictationCore/Sources/DictationCore/TextPipeline.swift": {"dictation", "core"},
            "scripts/ramble-lips.sh": {"dictation"},
            "apps/ios/OpenRamble/App.swift": {"iphone"},
            "apps/android/app/build.gradle.kts": {"android"},
            "apps/desktop/ui/window/list.js": {"desktop", "rust"},
        }.items():
            for event, ref in (("pull_request", "refs/pull/1/merge"), ("push", "refs/heads/main")):
                self.assertEqual(self.started(path, event=event, ref=ref)[0], jobs, (path, event))

    def test_the_recognizer_is_asked_on_an_intel_mac_in_time_for_a_release(self):
        path = "Packages/LocalASR/Sources/LocalASR/OreAdapter.swift"
        self.assertEqual(self.started(path)[0], {"dictation", "core"})
        self.assertEqual(self.started(path, event="push", ref="refs/heads/main")[0], {"dictation", "core", "intel"})

    def test_the_engine_runs_its_own_tests(self):
        self.assertIn("engine", self.started("engine/src/ore_lips.c")[0])
        self.assertIn("./scripts/ci/engine-tests.sh", self.jobs()["engine"])
        # And on a Mac of our own, for the graphics code.
        check = (ROOT / "scripts/check.sh").read_text()
        self.assertRegex(check, r"(?s)run_engine\(\) \{.*\./scripts/ci/engine-tests\.sh.*run_shared_core\(\) \{\n  run_engine\n")

    def test_everything_runs_at_night_and_whenever_the_workflow_changed(self):
        self.assertEqual(self.started(event="schedule")[0], self.NIGHT | self.LINUX | {"intel", "mac-image"})
        for asked in (self.started(".github/workflows/ci.yml"), self.started("README.md", all_tests="true")):
            self.assertEqual(asked[0], self.NIGHT | self.LINUX | {"intel", "mac-image", "core"})
        # Another workflow is no reason.
        self.assertEqual(self.started(".github/workflows/speed.yml")[0], set())

    def test_not_knowing_what_changed_means_testing(self):
        self.assertEqual(self.started(event="push", ref="refs/heads/main")[0], self.LINUX | {"core", "iphone", "intel", "mac-image"})

    def test_a_pull_request_can_leave_the_macs_to_others(self):
        jobs, said = self.started(".github/workflows/ci.yml", no_mac="true")
        # Linux machines are not short.
        self.assertEqual(jobs, self.LINUX)
        self.assertIn("::notice::", said)
        # Only a pull request has labels, and taking this one off has to start the run.
        for label in ("no mac", "all tests"):
            self.assertIn(f"${{{{ github.event_name == 'pull_request' && contains(github.event.pull_request.labels.*.name, '{label}') }}}}", self.CI)
        self.assertRegex(self.CI, r"pull_request:\n(?:    #.*\n)*    types: \[opened, synchronize, reopened, unlabeled\]")

    def test_a_branch_for_an_early_version_runs_only_the_quick_answer(self):
        self.assertEqual(self.started("README.md", event="push", ref="refs/heads/early/lips")[0], {"dictation"})
        # And every job asks for its area, so none runs there by itself.
        free = [re.search("name: (.+)", job)[1] for job in self.jobs().values()
                if not re.search(r"(?m)^    if: (needs\.changes\.outputs\.|.*'schedule')", job)]
        self.assertEqual(free, ["Changed areas", "Network surface", "Scripts and design", "Update feed"])

    def jobs(self):
        return {part.split(":")[0].strip(): part
                for part in re.findall(r"(?ms)^  [a-z-]+:\n    name: .*?(?=^  [a-z-]+:\n    name: |\Z)", self.CI)}

    def test_the_list_in_the_morning_waits_for_every_job(self):
        jobs = self.jobs()
        needs = re.search(r"needs: \[(.+)\]", jobs["morning"])[1].split(", ")
        self.assertEqual(set(needs), set(jobs) - {"changes", "morning"})

    def test_only_a_newer_push_to_a_pull_request_ends_a_run(self):
        self.assertIn('branches: [main, "early/**"]', self.CI)
        self.assertIn("cancel-in-progress: ${{ github.event_name == 'pull_request' }}", self.CI)
        self.assertIn("github.event_name == 'pull_request' && github.ref || github.sha }}", self.CI)

    def test_no_proof_step_runs_after_a_failure(self):
        # A step runs only while everything before it was green, unless it says so.
        for step in re.findall(r"(?ms)^      - uses: \./\.github/actions/proof\n.*?(?=^      - |^  [a-z])", self.CI):
            self.assertNotRegex(step, r"always\(\)|failure\(\)|cancelled\(\)")


class ReleaseGate(unittest.TestCase):
    """The part of release.sh that decides what runs here, with stand-ins for
    GitHub, for the tests and for the time."""

    SCRIPT = (ROOT / "scripts/release.sh").read_text()

    def gate(self, answers, running="", same_xcode=True, **environment):
        """answers: what proof.py says is missing, each time it is asked; None
        when GitHub is silent."""
        begin = self.SCRIPT.index("# Evidence that this commit was tested")
        part = self.SCRIPT[begin:self.SCRIPT.index("# --- Update signing key")]
        with tempfile.TemporaryDirectory() as folder:
            place = Path(folder)
            (place / "scripts/ci").mkdir(parents=True)
            (place / "bin").mkdir()
            for number, answer in enumerate(answers):
                if answer is not None:
                    (place / f"answer{number}").write_text(answer.replace(" ", "\n") + "\n")
            programs = {
                "scripts/ci/xcode.sh": "exit 0" if same_xcode else "exit 1",
                "scripts/check.sh": 'echo "TESTED $*"',
                "bin/gh": "exit 0",
                "bin/sleep": "exit 0",
                "bin/python3": f"""
                    if [[ $2 == running ]]; then printf '%s\\n' {running}; exit 0; fi
                    asked=$(cat asked 2>/dev/null || echo 0)
                    echo $((asked + 1)) > asked
                    (( asked < {len(answers)} )) || asked={len(answers) - 1}
                    cat "answer$asked" 2>/dev/null
                """,
            }
            for name, text in programs.items():
                (place / name).write_text(f"#!/bin/bash\n{text}\n")
                (place / name).chmod(0o755)
            run = subprocess.run(
                ["bash", "-c", 'set -euo pipefail\nHEAD_SHA=abc\nfail() { echo "STOPPED $1"; exit 1; }\n'
                 + part + '\necho "BUILDING models_tested=$TESTED_MODELS_HERE"'],
                cwd=place, capture_output=True, text=True, timeout=20,
                env={"PATH": f"{place / 'bin'}:{os.environ['PATH']}", **environment})
            self.assertEqual(run.stderr, "")
            return run.stdout

    def test_no_version_without_the_real_voice(self):
        begin = self.SCRIPT.index("# A version has dictated for real")
        part = self.SCRIPT[begin:self.SCRIPT.index("# Evidence that this commit was tested")]
        with tempfile.TemporaryDirectory() as folder:
            def said(**environment):
                return subprocess.run(
                    ["bash", "-c", 'set -euo pipefail\nfail() { echo "STOPPED $1"; exit 1; }\n' + part + "echo GOES ON"],
                    capture_output=True, text=True, timeout=20, env={"PATH": os.environ["PATH"], **environment}).stdout

            self.assertIn("STOPPED The real voice isn't here", said())
            self.assertIn("STOPPED", said(WAI_MODELS_ROOT=folder))
            (Path(folder) / "voice").mkdir()
            (Path(folder) / "voice/saying.gguf").touch()
            self.assertEqual(said(WAI_MODELS_ROOT=folder), "GOES ON\n")

    def test_everything_proven_goes_straight_to_the_build(self):
        said = self.gate([""])
        self.assertNotIn("TESTED", said)
        self.assertIn("BUILDING models_tested=0", said)

    def test_only_what_has_no_proof_runs_here(self):
        said = self.gate(["network-surface"])
        self.assertIn("TESTED network-surface\n", said)
        self.assertIn("BUILDING models_tested=0", said)
        self.assertIn("BUILDING models_tested=1", self.gate(["core network-surface"]))

    def test_another_compiler_or_a_wish_runs_all_of_it_here(self):
        for circumstance in ({"same_xcode": False}, {"VERIFY": "local"}):
            self.assertIn("TESTED network-surface core\n", self.gate([""], **circumstance))

    def test_it_waits_for_the_intel_mac_while_github_is_at_it(self):
        said = self.gate(["intel", "intel", None, "intel", ""], running="intel")
        self.assertEqual(said.count("Waiting for GitHub: intel"), 3)
        self.assertIn("BUILDING", said)

    def test_red_or_never_run_stops_it(self):
        for part in ("intel", "lesson-helper"):
            said = self.gate([f"{part} core"])
            self.assertIn(f"STOPPED Not green at GitHub, and it cannot run here: {part}", said)
            self.assertNotIn("BUILDING", said)
            self.assertNotIn("TESTED", said)

    def test_red_after_waiting_stops_it_too(self):
        said = self.gate(["intel lesson-helper"], running="lesson-helper")
        self.assertIn("STOPPED", said)
        self.assertNotIn("BUILDING", said)

    def test_going_ahead_without_is_said_and_covers_only_what_it_names(self):
        self.assertIn("WITHOUT asking for a proof of: intel", self.gate(["intel"], RELEASE_WITHOUT="intel"))
        self.assertIn("BUILDING", self.gate(["intel"], RELEASE_WITHOUT="intel"))
        self.assertIn("STOPPED", self.gate(["intel lesson-helper"], RELEASE_WITHOUT="intel"))

    def test_a_silent_github_is_no_proof(self):
        self.assertIn("STOPPED GitHub does not say", self.gate([None]))

    def test_asking_ci_alone_runs_nothing_here(self):
        said = self.gate(["core"], VERIFY="ci")
        self.assertIn("STOPPED No proof from CI for abc: core", said)
        self.assertNotIn("TESTED", said)

    def test_no_missing_part_goes_unnoticed(self):
        here = re.search(r"CAN_RUN_HERE=\((.*?)\)", self.SCRIPT).group(1).split()
        there = re.search(r"for part in (intel.*?); do", self.SCRIPT).group(1).split()
        self.assertEqual({*here, *there}, {*module.RELEASE_PROOFS.values(), *module.RELEASE_RESULTS.values()})
        check = (ROOT / "scripts/check.sh").read_text()
        for part in here:
            self.assertRegex(check, rf"(?m)^    {part}\) ")


class SharedCore(unittest.TestCase):
    """build-ffi.sh skips the build when none of its inputs changed, so the list
    has to hold everything that the Rust sources take in."""

    SCRIPT = (ROOT / "scripts/build-ffi.sh").read_text()

    def test_every_file_the_core_takes_in_is_an_input(self):
        inputs = re.search(r"(?ms)^INPUTS=\(\n(.*?)^\)", self.SCRIPT).group(1).split()
        for entry in inputs:
            self.assertTrue((ROOT / entry).exists(), entry)
        found = 0
        for source in (ROOT / "core").rglob("*.rs"):
            crate = source.relative_to(ROOT / "core").parts[0]
            # The bridge has no part of the browser's or the engine's crate, and
            # tests are no part of it either.
            if "target" in source.parts or crate in ("ramble-web", "ramble-engine", "ramble-audio") \
                    or "tests" in source.parts or source.name == "tests.rs":
                continue
            text = re.sub(r"(?m)^\s*//.*$", "", source.read_text())
            for taken in re.findall(r'include(?:_str|_bytes)?!\(\s*"([^"]+)"', text):
                path = Path(os.path.normpath(source.parent / taken)).relative_to(ROOT)
                self.assertTrue(
                    any(path == Path(entry) or Path(entry) in path.parents for entry in inputs),
                    f"{source.relative_to(ROOT)} takes in {path}, which build-ffi.sh doesn't name")
                found += 1
            # Any other spelling would slip past the line above.
            self.assertEqual(
                len(re.findall(r"include(?:_str|_bytes)?!\(", text)),
                len(re.findall(r'include(?:_str|_bytes)?!\(\s*"', text)),
                f"{source.relative_to(ROOT)} takes in a file in a way this test cannot read")
        self.assertGreater(found, 10)

    def test_the_crates_left_out_above_are_no_part_of_the_bridge(self):
        seen, todo = set(), ["ramble-ffi"]
        while todo:
            crate = todo.pop()
            if crate in seen:
                continue
            seen.add(crate)
            manifest = (ROOT / "core" / crate / "Cargo.toml").read_text()
            own = manifest.split("[dev-dependencies]")[0]
            todo += re.findall(r'(?m)^(ramble-[a-z]+) = .*path', own)
        self.assertIn("ramble-page", seen)
        self.assertFalse(seen & {"ramble-web", "ramble-engine", "ramble-audio"})

    def test_the_bridge_goes_into_the_apps_without_its_generator(self):
        manifest = (ROOT / "core/ramble-ffi/Cargo.toml").read_text()
        self.assertRegex(manifest, r'(?m)^uniffi = \{ version = "[\d.]+", default-features = false \}$')


class OnThisMac(unittest.TestCase):
    def test_models_and_compiler_are_part_of_it(self):
        def on(xcode, models):
            answers = {"xcodebuild": xcode, "sw_vers": "27A1"}
            with mock.patch.object(module, "said", side_effect=lambda *command: answers[command[0]]), \
                 mock.patch.object(module, "as_they_lie_here", return_value="HEAD"), \
                 mock.patch.object(module, "tree", return_value=TREE), \
                 mock.patch.dict(os.environ, {"WAI_MODELS_ROOT": models}):
                return module.here("packages")
        with tempfile.TemporaryDirectory() as empty, tempfile.TemporaryDirectory() as full:
            (Path(full) / "voice.gguf").touch()
            names = {on("27", empty), on("27", full), on("28", empty)}
            self.assertEqual(len(names), 3)
            self.assertEqual(on("27", empty), on("27", empty))

    def test_a_commit_of_what_lies_there_changes_nothing(self):
        def git(*command):
            return subprocess.run(
                ["git", "-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false", *command],
                check=True, capture_output=True, text=True).stdout
        before = os.getcwd()
        with tempfile.TemporaryDirectory() as folder:
            os.chdir(folder)
            try:
                git("init", "-q")
                Path("kept").write_text("1")
                Path(".gitignore").write_text("built\n")
                git("add", "."), git("commit", "-qm", "one")
                clean = module.as_they_lie_here()
                self.assertEqual(clean, git("rev-parse", "HEAD^{tree}").strip())
                Path("built").write_text("not part of it")
                self.assertEqual(module.as_they_lie_here(), clean)

                Path("kept").write_text("2")
                Path("new").write_text("3")
                status = git("status", "--porcelain")
                changed = module.as_they_lie_here()
                self.assertNotEqual(changed, clean)
                self.assertEqual(git("status", "--porcelain"), status)
                git("add", "."), git("commit", "-qm", "two")
                self.assertEqual(module.as_they_lie_here(), changed)
            finally:
                os.chdir(before)


if __name__ == "__main__":
    unittest.main()
