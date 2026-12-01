#!/usr/bin/env python3
"""Send the public test sets from this Mac to the rented server, with manifests that point at the server.

    python3 server/send_sets.py ubuntu@HOST [--dry-run] [--remote-home /home/ubuntu]

What goes, and nothing else:

  FLEURS English and Russian       the scorecard's fleurs (200 clips) and fleurs_full (1,422) suites, in a
                                   scorecard-inputs.json that holds no other suite
  the Russian board's four sets    boards/ru/inputs.json and its 2,400 clips
  the noise conditions             boards/noise/inputs.json and its 1,600 clips
  the crowd test                   boards/crowd/inputs.json and its 2,200 clips: the 200 frozen FLEURS clips with other
                                   FLEURS clips as far talkers, eleven conditions (boards/crowd_conditions.py)
  the crowd gate                   boards/crowd-gate/inputs.json: the same eleven conditions on the 1,029 FLEURS clips
                                   whose sentences are not among the frozen 200. The crowd trial's rule is judged on it
  Google's recorded questions      boards/svq/inputs.json, only its eight lists that end in _gate: the clips no rival was
                                   measured on. The 1,500-clip samples are the test sets and stay on this Mac
  Hebrew FLEURS                    hebrew/fleurs/refs.json and its 108 clips
  the trials' sets                 train/trials/sets/ (trials/sets.py): the step-9 joined clips (step9, step9_levels,
                                   the pilot's own clips in train/out/step9), the cut FLEURS clips (cut) and the
                                   Russian takes and hour in pieces (pieces20, pieces130), all made from public FLEURS,
                                   the clips without speech (nospeech), which are made noise and silence, and the list
                                   of FLEURS clips whose sentences are not among the frozen 200 (fleurs_gate)
  recorded sounds with no speech   boards/nospeech/inputs.json, when the boards agent has built it
  our engine's text                train/out/step4/asr-bench-roundtrip-f32.jsonl: what our engine wrote on the 200 frozen
                                   FLEURS clips with the full-precision file, for eval.sh --same (ids and public text only)

Every audio file must lie under one of ALLOWED, or the script stops before anything is sent.
The scorecard's private English clips (its langbug suite), ~/Library/Application Support/OpenRamble
and ~/.openramble/lang-bug never leave this Mac: our rule is that private recordings stay here.

Each set keeps its place under the home folder, so env.sh, data.build and eval.sh find it on the
server as they do here. The rewritten manifests are staged in ~/.openramble/voice/server-sets/;
then rsync sends the audio files and the manifests. Sending again sends only what changed.
--dry-run stages the manifests and prints what would go; it sends nothing.
"""
from __future__ import annotations

import argparse
import json
import shutil
import subprocess
import sys
from pathlib import Path

HOME = Path.home()
VOICE = HOME / ".openramble/voice"
ALLOWED = (".openramble/voice/scorecard-root/corpus/en_us/", ".openramble/voice/scorecard-root/corpus/ru_ru/",
           ".openramble/voice/boards/ru/", ".openramble/voice/boards/noise/", ".openramble/hebrew/fleurs/clips/")
ALLOWED += (".openramble/voice/boards/crowd/",)           # the crowd test, all public FLEURS (boards/crowd_conditions.py)
ALLOWED += (".openramble/voice/boards/crowd-gate/",)      # the crowd gate, all public FLEURS (boards/crowd_conditions.py)
ALLOWED += (".openramble/voice/boards/svq/audio/",)       # Google's Simple Voice Questions, public (boards/svq.py)
ALLOWED += (".openramble/voice/train/out/step9/clips/", ".openramble/voice/train/out/step9/clips-levels/",
            ".openramble/voice/train/trials/sets/")      # the trials' sets, all public FLEURS (trials/sets.py)
ALLOWED += (".openramble/voice/boards/nospeech/",)        # recorded sounds with no speech (the boards agent's set), public sources
TRIAL_SETS = ("step9", "step9_levels", "cut", "pieces20", "pieces130", "nospeech", "fleurs_gate")
ENGINE_TEXT = ".openramble/voice/train/out/step4/asr-bench-roundtrip-f32.jsonl"   # for eval.sh --same
NEVER = ("Library/Application Support/OpenRamble", ".openramble/lang-bug")
STAGE = VOICE / "server-sets"


def under_home(path: str) -> str:
    """The path relative to the home folder, if it may be sent; otherwise stop."""
    relative = str(Path(path).resolve().relative_to(HOME.resolve()))
    if not relative.startswith(ALLOWED) or any(part in relative for part in NEVER):
        sys.exit(f"refusing to send {path}: not under an allowed folder")
    return relative


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("host", help="the server, as ssh reaches it (user@address)")
    parser.add_argument("--remote-home", default=None, help="the server's home folder (asked over ssh when not given)")
    parser.add_argument("--dry-run", action="store_true")
    args = parser.parse_args()
    remote_home = args.remote_home or subprocess.run(["ssh", args.host, 'printf %s "$HOME"'], capture_output=True,
                                                     text=True, check=True).stdout.strip()
    if not remote_home.startswith("/"):
        sys.exit(f"the server's home folder came back as {remote_home!r}")

    files: set[str] = set()
    manifests: dict[str, object] = {}

    def moved(clips: list[dict]) -> list[dict]:
        out = []
        for clip in clips:
            relative = under_home(clip["path"])
            files.add(relative)
            out.append({**clip, "path": f"{remote_home}/{relative}"})
        return out

    scorecard = json.loads((VOICE / "scorecard-root/scorecard-inputs.json").read_text())
    manifests[".openramble/voice/scorecard-root/scorecard-inputs.json"] = {
        suite: moved(scorecard[suite]) for suite in ("fleurs", "fleurs_full")}
    for folder in ("boards/ru", "boards/noise", "boards/crowd", "boards/crowd-gate", "boards/svq", "boards/nospeech"):
        if not (VOICE / folder / "inputs.json").exists():
            print(f"not sent: {VOICE / folder / 'inputs.json'} is missing (the boards scripts build it; the trials measure it)", file=sys.stderr)
            continue
        sets = json.loads((VOICE / folder / "inputs.json").read_text())
        if folder == "boards/nospeech":
            sets = {name: clips for name, clips in sets.items() if name == "recorded"}     # the made clips are the scorecard's own
        if folder == "boards/svq":
            sets = {name: clips for name, clips in sets.items() if name.endswith("_gate")}     # the samples are test sets
            if not sets:
                print(f"not sent: {VOICE / folder / 'inputs.json'} has no list that ends in _gate yet", file=sys.stderr)
                continue
        manifests[f".openramble/voice/{folder}/inputs.json"] = {name: moved(clips) for name, clips in sets.items()}
    hebrew = HOME / ".openramble/hebrew/fleurs"
    references = json.loads((hebrew / "refs.json").read_text())
    for name in references:
        files.add(under_home(str(hebrew / "clips" / name)))
    manifests[".openramble/hebrew/fleurs/refs.json"] = references
    for name in TRIAL_SETS:
        trial_set = VOICE / "train/trials/sets" / f"{name}.json"
        if trial_set.exists():
            manifests[f".openramble/voice/train/trials/sets/{name}.json"] = moved(json.loads(trial_set.read_text()))
        else:
            print(f"not sent: {trial_set} is missing (made by trials/sets.py; T4 and T5 measure it)", file=sys.stderr)

    if STAGE.exists():
        shutil.rmtree(STAGE)
    for relative, content in manifests.items():
        target = STAGE / relative
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(json.dumps(content, ensure_ascii=False, indent=1) + "\n")
    if (HOME / ENGINE_TEXT).exists():
        # ids and texts only: no path, and nothing but public FLEURS
        rows = [json.loads(line) for line in (HOME / ENGINE_TEXT).read_text().splitlines() if line.strip()]
        (STAGE / ENGINE_TEXT).parent.mkdir(parents=True, exist_ok=True)
        (STAGE / ENGINE_TEXT).write_text("".join(json.dumps({"id": r["id"], "text": r.get("text", "")}, ensure_ascii=False) + "\n" for r in rows))
    else:
        print(f"not sent: {HOME / ENGINE_TEXT} is missing, and eval.sh --same needs it", file=sys.stderr)
    listing = STAGE / "files.txt"
    listing.write_text("".join(f"{relative}\n" for relative in sorted(files)))
    size = sum((HOME / relative).stat().st_size for relative in files)
    counts = {relative: {name: len(clips) for name, clips in content.items()} if relative.endswith("inputs.json")
              else len(content) for relative, content in manifests.items()}
    print(json.dumps({"audio_files": len(files), "gigabytes": round(size / 1e9, 2), "remote_home": remote_home,
                      "manifests": counts}, indent=1))

    commands = [["rsync", "-a", f"--files-from={listing}", f"{HOME}/", f"{args.host}:"],
                ["rsync", "-a", "--exclude", "files.txt", f"{STAGE}/", f"{args.host}:"]]
    for command in commands:
        print("$ " + " ".join(command), flush=True)
        if not args.dry_run:
            subprocess.run(command, check=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
