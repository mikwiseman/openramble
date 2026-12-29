#!/usr/bin/env python3
"""What is already tested, so that no Mac tests it a second time.

A job that was green leaves a proof: a name made of the job and a checksum of
every file the job could depend on. The workflow file and the pinned Xcode are
files too, so another setting or another compiler is another name. A merge that
changes nothing about what the pull request tested finds its proof, and so does
the release of that commit.

At GitHub a proof is a tiny artifact. Only runs of ci.yml on this repository's
own branches count: a fork can call an artifact whatever it likes. The nightly
run asks nobody and runs everything. On a Mac it is an empty file under
~/.openramble/tested, and its name also holds what that Mac brings along. It is
made of the files as they lie there, committed or not, so what was green before
a commit is still green after it.

    proof.py name JOB                    the artifact's name, for uploading it
    proof.py plan JOB=true JOB=false ... which jobs still have to run (CI)
    proof.py missing SHA                 what a release of this commit still lacks
    proof.py running SHA                 what of it GitHub hasn't finished yet
    proof.py state JOB SHA               green, running or no, on any branch of ours
    proof.py here JOB                    the file that says JOB was green on this Mac
    proof.py weights                     which unpublished files are missing; 1 if any
    proof.py weights normal              the same for a version for everybody, which has fewer of them
"""

from __future__ import annotations

import hashlib
import json
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

REPOSITORY = os.environ.get("GITHUB_REPOSITORY") or "mikwiseman/openramble"
WORKFLOW = ".github/workflows/ci.yml"

# What no job on a Mac reads. Everything that isn't named here counts, because a
# forgotten file costs a run and a wrongly named one costs a test: the Mac's
# tests read the guide, the iPhone's texts and the browser's sounds.
NEVER_READ = (
    "research/",
    "docs/appcast.xml",
    "docs/release-notes/",
    ".github/ISSUE_TEMPLATE/",
)
JOBS = {
    # scripts/check.sh core: all that a version of the Mac app waits for.
    "core": ("apps/android/",),
    # On Linux, scripts/test-on-linux.py.
    "dictation": ("apps/android/",),
    "packages": ("apps/android/",),
    "mac-app": ("apps/android/",),
    "mac-image": ("apps/android/",),
    "iphone": ("apps/android/",),
    "iphone-and-ipad": ("apps/android/",),
    # The design's tests look into every app, Android's too.
    "mac-core": (),
}
# These depend on little, and nothing else repeats them before a release. At night
# they run for everything, so what this forgets is a day old at most.
READ_ONLY = {
    # Does the recognizer hear on an Intel Mac?
    "intel": ("Packages/LocalASR/", "Packages/CohereEar/", "engine/"),
    "lesson-helper": ("Packages/LessonHelper/", "Packages/VoiceLessons/", "engine/"),
}
EVERY_JOB_READS = (WORKFLOW, "scripts/ci/xcode-version")
KNOWN = (*JOBS, *READ_ONLY)

# What a Mac release needs, by the name of the job in ci.yml. The first kind is
# proven by checksum. The second runs on every commit within a minute, so its
# result on this very commit is asked for. Windows and Linux say nothing about
# the image that is signed here, and all other tests run at night. The image
# itself is not in the list: release.sh builds, signs, opens and checks the real one.
RELEASE_PROOFS = {
    "Core on a Mac": "core",
    "Intel Mac": "intel",
    "Lesson helper": "lesson-helper",
}
TITLES = {**{job: title for title, job in RELEASE_PROOFS.items()}, "dictation": "Dictation on Linux"}
RELEASE_RESULTS = {"Network surface": "network-surface"}

# How a Mac of our own says that a commit is green: a status of the commit with this
# name. Only somebody who may push can set one; `scripts/early.py word green` does.
WORD = "round"

# Left by scripts/build-cohere-ear.sh and not committed. With it another app is
# built than the one CI tested.
SECOND_RECOGNIZER = "Packages/CohereEar/Package@swift-6.swift"
WITHOUT_IT = ("dictation", "lesson-helper", "mac-core")

# Read by the Mac app and not public, so git ignores them: the file, its SHA-256,
# and the code that reads it. Without them everything builds and is green, because
# the app does without and their tests are skipped. CI never has them. Its proofs hold
# beside the right files nevertheless: the only tests that read them are in LocalASR, and
# scripts/release.sh runs those at every release.
RESOURCES = "Packages/LocalASR/Sources/LocalASR/Resources/"
WEIGHTS = {
    RESOURCES + "aim-at-me.bin": (
        "e551266f4c6722474fb0357ea27dafaf67d5281b47e0879900a6d271fe12ceab",
        "Packages/LocalASR/Sources/LocalASR/OreKeeper.swift"),
    RESOURCES + "whisper-owner.bin": (
        "4bc65461551b1496c1cc81d68a56ed895b91bf88934f0cd7f4842c07ca616557",
        "Packages/LocalASR/Sources/LocalASR/OreWhisperOwner.swift"),
}


# Only for whoever tries new things early. Without the file its switch isn't there.
EARLY_ONLY = {RESOURCES + "whisper-owner.bin"}


def not_here(normal: bool = False) -> list[str]:
    """The weights that this code reads and this folder lacks, or has in another version.
    In the folder of a normal version one that is only for early ones is wrong, too."""
    return [path for path, (fingerprint, reader) in WEIGHTS.items()
            if (os.path.exists(path) if normal and path in EARLY_ONLY
                else os.path.exists(reader) and checksum(path) != fingerprint)]


def checksum(path: str) -> str:
    return hashlib.sha256(Path(path).read_bytes()).hexdigest() if os.path.exists(path) else ""


def same_app() -> bool:
    """Whether what is built here is what CI built and tested."""
    return not os.path.exists(SECOND_RECOGNIZER) and all(
        checksum(path) in ("", fingerprint) and not (path in EARLY_ONLY and os.path.exists(path))
        for path, (fingerprint, _) in WEIGHTS.items())


def tree(revision: str = "HEAD") -> list[tuple[str, str]]:
    raw = subprocess.run(
        ["git", "ls-tree", "-r", "-z", "--full-tree", revision],
        check=True, capture_output=True,
    ).stdout.decode()
    files = []
    for entry in filter(None, raw.split("\0")):
        description, path = entry.split("\t", 1)
        files.append((path, description))
    return files


def reads(job: str, path: str) -> bool:
    if job in READ_ONLY:
        return path.startswith(READ_ONLY[job] + EVERY_JOB_READS)
    # A workflow of its own says nothing about the jobs of this one.
    elsewhere = path.startswith(".github/workflows/") and path != WORKFLOW
    return not elsewhere and not path.startswith(NEVER_READ + JOBS[job])


def name(job: str, files: list[tuple[str, str]]) -> str:
    digest = hashlib.sha256()
    for path, description in sorted(files):
        if reads(job, path):
            digest.update(f"{description}\t{path}\0".encode())
    return f"proof-{job}-{digest.hexdigest()[:32]}"


def ask(path: str) -> dict:
    last = ""
    for _ in range(3):
        answer = subprocess.run(["gh", "api", path], capture_output=True, text=True)
        if answer.returncode == 0:
            return json.loads(answer.stdout)
        last = answer.stderr.strip()
    raise RuntimeError(f"GitHub did not answer {path}: {last}")


def counts(artifact: dict, run: dict) -> bool:
    """An artifact is a proof only if our own CI on our own branch left it."""
    return (
        not artifact["expired"]
        and run["path"].split("@")[0] == WORKFLOW
        and (run.get("head_repository") or {}).get("full_name") == REPOSITORY
    )


def proven(proof: str) -> bool:
    listed = ask(f"repos/{REPOSITORY}/actions/artifacts?name={proof}&per_page=20")
    for artifact in listed["artifacts"]:
        if artifact["name"] != proof:
            continue
        run = ask(f"repos/{REPOSITORY}/actions/runs/{artifact['workflow_run']['id']}")
        if counts(artifact, run):
            return True
    return False


def plan(wanted: dict[str, bool]) -> dict[str, bool]:
    files = tree()
    # At night, and when a person presses "Re-run all jobs", nothing is skipped.
    everything = (
        os.environ.get("GITHUB_EVENT_NAME") == "schedule"
        or os.environ.get("GITHUB_RUN_ATTEMPT", "1") != "1"
    )
    run = {}
    for job, touched in wanted.items():
        if everything or not touched:
            run[job] = touched
            continue
        try:
            run[job] = not proven(name(job, files))
        except RuntimeError as trouble:
            # Not knowing means testing.
            print(f"{job}: {trouble}", file=sys.stderr)
            run[job] = True
    return run


def runs_of(sha: str, on: str = "&branch=main") -> list[tuple[dict, dict[str, dict]]]:
    """Every CI run of main for this commit, with its jobs by name."""
    runs = ask(f"repos/{REPOSITORY}/actions/runs?head_sha={sha}{on}&per_page=50")
    found = []
    for run in runs["workflow_runs"]:
        ours = (run.get("head_repository") or {}).get("full_name") == REPOSITORY
        if ours and run["path"].split("@")[0] == WORKFLOW:
            jobs = ask(f"repos/{REPOSITORY}/actions/runs/{run['id']}/jobs?per_page=100")["jobs"]
            found.append((run, {job["name"]: job for job in jobs}))
    return found


def said_green(sha: str) -> bool:
    """Whether a Mac of our own said that this very commit is green. The newest word counts."""
    told = ask(f"repos/{REPOSITORY}/commits/{sha}/statuses?per_page=100")
    return next((one["state"] for one in told if one["context"] == WORD), "") == "success"


def green(job: str, sha: str, files: list[tuple[str, str]]) -> bool:
    if (job in WITHOUT_IT or same_app()) and proven(name(job, files)):
        return True
    return job == "core" and said_green(sha)


def missing(sha: str) -> list[str]:
    files = tree(sha)
    lacks = [job for job in RELEASE_PROOFS.values() if not green(job, sha, files)]
    runs = runs_of(sha)
    return lacks + [
        job for title, job in RELEASE_RESULTS.items()
        if not any(jobs.get(title, {}).get("conclusion") == "success" for _, jobs in runs)
    ]


def running(sha: str) -> list[str]:
    unfinished = [jobs for run, jobs in runs_of(sha) if run["status"] != "completed"]
    return [
        job for title, job in {**RELEASE_PROOFS, **RELEASE_RESULTS}.items()
        # GitHub lists a job only once the job it waits for is done.
        if any(title not in jobs or jobs[title]["status"] != "completed" for jobs in unfinished)
    ]


def state(job: str, sha: str) -> str:
    if green(job, sha, tree(sha)):
        return "green"
    # A job that waits for another one isn't listed yet.
    unfinished = [jobs for run, jobs in runs_of(sha, on="") if run["status"] != "completed"]
    return "running" if any(jobs.get(TITLES[job], {}).get("status") != "completed" for jobs in unfinished) else "no"


def said(*command: str) -> str:
    return subprocess.run(command, check=True, capture_output=True, text=True).stdout.strip()


def as_they_lie_here() -> str:
    """The tree a commit of everything would have. The index stays as it is."""
    index = Path(said("git", "rev-parse", "--absolute-git-dir")) / "index"
    with tempfile.TemporaryDirectory() as folder:
        copy = Path(folder) / "index"
        if index.exists():
            # With its times, so git doesn't read every file again.
            shutil.copy2(index, copy)
        own = {**os.environ, "GIT_INDEX_FILE": str(copy)}
        subprocess.run(["git", "add", "--all", ":/"], check=True, capture_output=True, env=own)
        return subprocess.run(
            ["git", "write-tree"], check=True, capture_output=True, text=True, env=own,
        ).stdout.strip()


def here(job: str) -> str:
    models = os.environ.get("WAI_MODELS_ROOT")
    brought = "\n".join((
        said("xcodebuild", "-version"),
        said("sw_vers", "-buildVersion"),
        "second recognizer" if os.path.exists(SECOND_RECOGNIZER) else "",
        *(checksum(path) for path in WEIGHTS if os.path.exists(path)),
        # With models the tests dictate for real, without them they are skipped.
        "models" if models and next(Path(models).rglob("*.gguf"), None) else "",
    ))
    settings = hashlib.sha256(brought.encode()).hexdigest()[:12]
    return str(Path.home() / ".openramble/tested" / f"{name(job, tree(as_they_lie_here()))}-{settings}")


def main(arguments: list[str]) -> int:
    command, rest = (arguments[0] if arguments else ""), arguments[1:]
    if command == "name" and len(rest) == 1 and rest[0] in KNOWN:
        print(name(rest[0], tree()))
        return 0
    if command == "plan" and rest:
        wanted = {}
        for pair in rest:
            job, _, value = pair.partition("=")
            if job not in KNOWN or value not in ("true", "false"):
                raise SystemExit(f"Not a job and true or false: {pair}")
            wanted[job] = value == "true"
        for job, runs in plan(wanted).items():
            print(f"{job.replace('-', '_')}={'true' if runs else 'false'}")
        return 0
    if command in ("missing", "running") and len(rest) == 1:
        print("\n".join((missing if command == "missing" else running)(rest[0])))
        return 0
    if command == "state" and len(rest) == 2 and rest[0] in TITLES:
        print(state(*rest))
        return 0
    if command == "here" and len(rest) == 1 and rest[0] in KNOWN:
        print(here(rest[0]))
        return 0
    if command == "weights" and rest in ([], ["normal"]):
        for path in (lacks := not_here(normal=bool(rest))):
            print(path)
        return 1 if lacks else 0
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except RuntimeError as trouble:
        print(trouble, file=sys.stderr)
        sys.exit(1)
