#!/usr/bin/env python3
"""Part 3's labelling loop: download, build, label, merge and prune one batch at a time, so the
server never holds more than one unlabelled batch.

    $TRAIN_PY label/batches.py ru --hours 8000 --batch-hours 1000 --keep-hours 4000 --backend cuda --batch-size 16
    $TRAIN_PY label/batches.py en --hours 4700 --keep-hours 2500 --backend cuda --batch-size 16
    $TRAIN_PY label/batches.py he --hours 5650 --backend cuda
    $TRAIN_PY label/batches.py ru --hours 8000 --dry-run        # the plan: batches, GB, expected GPU-hours

For each source of the language, in order, and each batch of --batch-hours:

  1. get      fetch/fetch.py get <source> --hours <cumulative>; files pruned before count as done
  2. build    data.build for this batch's new files only, into <batch>/clips.jsonl
  3. label    the language's labeller with its chosen rule: label_ru.py, label_en.py, label_he.py all
  4. merge    merge_ru.py (5% rule); label_en.py and label_he.py apply their rules in step 3
  5. prune    fetch/fetch.py prune <source> --labelled <batch>/clips.jsonl --keep <labels>/train.jsonl:
              the kept clips become FLAC under $DATA_ROOT/kept/<source>/, the rest is deleted
  6. append   the kept FLAC manifest is copied to $M/<language>-kept/<source>-batch-NNNN.jsonl

    ru  yodas-granary-ru                 GigaAM-v3 RNNT words in e2e's written form, e2e within 5%
    en  yodas-granary-en, peoples-speech two of Qwen3-ASR, TheStage's Whisper and Cohere Transcribe within 5%
        ami, icsi                        human transcripts, not relabelled
    he  ivrit-knesset-plenums            ivrit.ai's Whisper words, the Hebrew Parakeet within 0.20 CER

Every batch keeps its plan and its finished steps in <work>/<language>/<source>/batch-NNNN/
state.json, so a killed run starts again at the first unfinished step, and a step run twice
does the same thing again (the labellers skip labelled clips, prune skips FLAC it wrote, append
overwrites one file per batch). A batch's files are fixed when it is planned: the lock's first
files up to its cumulative hours, minus the earlier batches' files. After each batch it prints
the running kept hours and the label speed. It stops when the kept hours reach --keep-hours,
when --hours are labelled, or when the sources' pinned files run out.

Only YODAS-Granary has run through this loop (the Mac test below). The People's Speech, AMI and
Knesset builders are checked only on small fake folders, and ICSI's on one real meeting
(train/README.md, 'Data'), so their first batch on the server is their first real one. Only
rows marked use=train are labelled and kept; AMI's and ICSI's test meetings stay on disk. A
Knesset batch is built from a folder of links to its own sessions. Hebrew needs the Python of
setup.sh's whisper-env ($TRAIN_ROOT/whisper-env/bin/python) for its labeller.

Tested on this Mac on 26 November with two batches of yodas-granary-ru (0.40 and 4.06 hours,
507 MB), killed in the middle of the second batch's labelling, then run again: it went on at
the label step, kept 2.84 of 4.46 hours as FLAC, deleted the downloads and exports, and a third
run did nothing:

    T=$TRAIN_ROOT/batches-test
    $TRAIN_PY label/batches.py ru --hours 0.6 --batch-hours 0.3 --data-root $T/data --work $T/work \
        --manifests $T/manifests --export-dir $T/audio [--dry-run]

--data-root, --work, --manifests and --export-dir move everything (the Mac test uses them):
by default $DATA_ROOT (or $TRAIN_ROOT/data), $TRAIN_ROOT/labels/batches, $TRAIN_ROOT/manifests
and $TRAIN_ROOT/audio.
"""
from __future__ import annotations

import argparse
import importlib.util
import json
import os
import shutil
import subprocess
import sys
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
TRAIN = HERE.parent
TRAIN_ROOT = Path(os.environ.get("TRAIN_ROOT", Path.home() / ".openramble/voice/train"))
COST = TRAIN.parent / "teachers/results/cost.json"
STEPS = ("get", "build", "label", "merge", "prune", "append")

# name: (data.build builder, how it is labelled); "human" keeps the source's own transcripts.
SOURCES = {
    "ru": [("yodas-granary-ru", "yodas-granary", "ru")],
    "en": [("yodas-granary-en", "yodas-granary", "en"), ("peoples-speech", "peoples-speech", "en"),
           ("ami", "ami", "human"), ("icsi", "icsi", "human")],
    "he": [("ivrit-knesset-plenums", "knesset", "he")],
}
# How a builder is told which files: the batch's new parquet files, a folder of links to the
# batch's session folders, or the whole source folder (ICSI, one batch of 72 hours).
BUILD_INPUT = {"yodas-granary": "parquet", "peoples-speech": "parquet", "ami": "parquet",
               "knesset": "sessions", "icsi": "root"}
# Kept share of the hours, measured on YODAS-Granary (results/written-form.json, yield-en.json); None: not measured.
KEPT_SHARE = {"ru": 0.575, "en": 0.528, "he": None, "human": 1.0}


def say(*parts) -> None:
    print(time.strftime("%H:%M:%S"), *parts, flush=True)


def gpu_speed(how: str) -> float:
    """Times real time on one H100 for a labeller, from cost.json: its teachers run one after the other."""
    cost = json.loads(COST.read_text())
    teachers = {"ru": ["gigaam-v3-rnnt", "gigaam-v3-e2e-rnnt"], "en": ["qwen3-asr-1.7b", "thewhisper-large-v3-turbo", "cohere-transcribe",
                       "fluid-speech-pro"],     # the last stands for Ultra, the same network: label_en.py runs it for ultra_wer
                "he": ["whisper-large-v3-turbo", "hebrew-parakeet"]}.get(how)
    if not teachers:
        return float("inf")
    return 1 / sum(1 / cost[name]["h100_times_real_time"] for name in teachers)


class Run:
    def __init__(self, args):
        self.args = args
        os.environ["DATA_ROOT"] = str(args.data_root)
        spec = importlib.util.spec_from_file_location("fetch_tool", TRAIN / "fetch" / "fetch.py")
        sys.path.insert(0, str(TRAIN / "fetch"))
        self.fetch = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(self.fetch)
        self.lock = json.loads((TRAIN / "fetch" / "lock.json").read_text())
        self.kept_dir = args.manifests / f"{args.language}-kept"

    # -- the plan --------------------------------------------------------------------------

    def batches(self) -> list[dict]:
        """Every batch the run may make, in order, with its files; state.json holds them once planned."""
        out, labelled = [], 0.0
        for name, builder, how in SOURCES[self.args.language]:
            if name not in self.lock["sources"]:
                out.append({"source": name, "blocked": "not pinned in fetch/lock.json"})
                continue
            files = self.lock["sources"][name]["files"]
            total = sum(f.get("hours", 0) for f in files)
            taken, number, cumulative = [], 0, 0.0
            while cumulative < total - 1e-9 and labelled < self.args.hours - 1e-9:
                number += 1
                cumulative = min(total, cumulative + self.args.batch_hours, cumulative + self.args.hours - labelled)
                prefix = self.fetch.first_hours(files, cumulative, name)
                new = [f for f in prefix if f["path"] not in {g["path"] for g in taken}]
                taken = prefix
                hours = sum(f.get("hours", 0) for f in new)
                cumulative = sum(f.get("hours", 0) for f in prefix)
                labelled += hours
                out.append({"source": name, "builder": builder, "how": how, "batch": number,
                            "cumulative_hours": cumulative, "hours": hours,
                            "gb": sum(f["size"] for f in new) / 1e9, "files": [f["path"] for f in new]})
        return out

    def folder(self, batch: dict) -> Path:
        return self.args.work / self.args.language / batch["source"] / f"batch-{batch['batch']:04d}"

    def state(self, batch: dict) -> dict:
        path = self.folder(batch) / "state.json"
        if path.exists():
            return json.loads(path.read_text())
        return {**batch, "steps": {}}

    def save(self, state: dict) -> None:
        path = self.folder(state) / "state.json"
        path.parent.mkdir(parents=True, exist_ok=True)
        temporary = path.with_suffix(".tmp")
        temporary.write_text(json.dumps(state, indent=1) + "\n")
        temporary.replace(path)

    # -- the steps -------------------------------------------------------------------------

    def run(self, command: list, **kwargs) -> None:
        say("$ " + " ".join(str(c) for c in command))
        subprocess.run([str(c) for c in command], check=True, **kwargs)

    def step_get(self, state: dict) -> None:
        # A hair under the batch's cumulative hours, so get takes exactly the planned prefix.
        self.run([sys.executable, TRAIN / "fetch" / "fetch.py", "get", state["source"],
                  "--hours", f"{state['cumulative_hours'] - 1e-4:.6f}"])

    def step_build(self, state: dict) -> None:
        folder = self.folder(state)
        kind = BUILD_INPUT[state["builder"]]
        if kind == "parquet":
            inputs = ["--parquet", *[self.fetch.local(p) for p in state["files"] if p.endswith(".parquet")],
                      "--export-dir", self.args.export_dir]
        elif kind == "sessions":            # links to this batch's sessions only
            links = folder / "sessions"
            shutil.rmtree(links, ignore_errors=True)
            links.mkdir(parents=True)
            sessions = {self.fetch.local(p).parent for p in state["files"] if Path(p).suffix in (".m4a", ".wav", ".flac")}
            for session in sorted(sessions):
                (links / session.name).symlink_to(session, target_is_directory=True)
            inputs = ["--root", links]
        else:
            inputs = ["--root", self.args.data_root / Path(state["files"][0]).parts[0]]
        shutil.rmtree(folder / "manifest", ignore_errors=True)
        self.run([sys.executable, "-m", "data.build", state["builder"], *inputs, "--out", folder / "manifest"], cwd=TRAIN)
        rows = [line for p in sorted((folder / "manifest").rglob("*.jsonl")) for line in p.read_text().splitlines()
                if line.strip() and json.loads(line).get("use") == "train"]      # test meetings are never labelled
        (folder / "clips.jsonl").write_text("".join(line + "\n" for line in rows))

    def step_label(self, state: dict) -> None:
        folder = self.folder(state)
        common = ["--manifest", folder / "clips.jsonl", "--out", folder / "labels", "--backend", self.args.backend]
        if state["how"] == "ru":
            self.run([sys.executable, HERE / "label_ru.py", *common, "--batch-size", self.args.batch_size])
        elif state["how"] == "en":
            self.run([sys.executable, HERE / "label_en.py", *common, "--batch-size", self.args.batch_size])
        elif state["how"] == "he":
            whisper_py = TRAIN_ROOT / "whisper-env" / "bin" / "python"
            self.run([whisper_py, HERE / "label_he.py", "all", *common])
        else:            # human transcripts: every clip is kept as it is
            (folder / "labels").mkdir(parents=True, exist_ok=True)
            shutil.copyfile(folder / "clips.jsonl", folder / "labels" / "train.jsonl")

    def step_merge(self, state: dict) -> None:
        if state["how"] == "ru":
            self.run([sys.executable, HERE / "merge_ru.py", "--dir", self.folder(state) / "labels"])

    def step_prune(self, state: dict) -> None:
        folder = self.folder(state)
        self.run([sys.executable, TRAIN / "fetch" / "fetch.py", "prune", state["source"],
                  "--labelled", folder / "clips.jsonl", "--keep", folder / "labels" / "train.jsonl",
                  "--out", folder / "kept.flac.jsonl"])

    def step_append(self, state: dict) -> None:
        self.kept_dir.mkdir(parents=True, exist_ok=True)
        target = self.kept_dir / f"{state['source']}-batch-{state['batch']:04d}.jsonl"
        temporary = target.with_suffix(".tmp")
        shutil.copyfile(self.folder(state) / "kept.flac.jsonl", temporary)
        temporary.replace(target)

    # -- the loop --------------------------------------------------------------------------

    def kept_hours(self) -> float:
        total = 0.0
        for path in self.kept_dir.glob("*.jsonl") if self.kept_dir.exists() else []:
            total += sum(float(json.loads(line).get("duration") or 0) for line in path.read_text().splitlines()
                         if line.strip())
        return total / 3600

    def speed(self, state: dict) -> str:
        labels = self.folder(state) / "labels"
        for name in ("label-summary.json", "summary.json"):
            path = labels / name
            if path.exists():
                runs = json.loads(path.read_text()).get("runs") or []
                if runs and isinstance(runs, list):
                    speeds = runs[-1].get("audio_hours_per_hour") or {}
                    both = speeds.get("all") or speeds.get("both")
                    return f"{both:.0f}x real time" if both else "speed not recorded"
        return "speed not recorded"

    def go(self) -> int:
        plan = self.batches()
        if self.args.dry_run:
            return self.dry_run(plan)
        for batch in plan:
            if "blocked" in batch:
                say(f"{batch['source']}: {batch['blocked']}")
                continue
            if self.args.keep_hours and self.kept_hours() >= self.args.keep_hours:
                say(f"{self.kept_hours():.2f} kept hours reach --keep-hours {self.args.keep_hours}: stop")
                return 0
            state = self.state(batch)
            if state["files"] != batch["files"]:
                raise SystemExit(f"{self.folder(batch)}: its files differ from the plan (another --batch-hours?); "
                                 "finish it with the same options")
            for step in STEPS:
                if step in state["steps"]:
                    continue
                say(f"{batch['source']} batch {batch['batch']}: {step}")
                getattr(self, f"step_{step}")(state)
                state["steps"][step] = time.strftime("%Y-%m-%dT%H:%M:%S")
                self.save(state)
            say(f"{batch['source']} batch {batch['batch']} done: {batch['hours']:.2f} h labelled, "
                f"{self.kept_hours():.2f} kept hours in all, labels at {self.speed(state)}")
        say(f"the plan is done: {self.kept_hours():.2f} kept hours in {self.kept_dir}")
        return 0

    def dry_run(self, plan: list[dict]) -> int:
        rows, hours, gb, gpu = [], 0.0, 0.0, 0.0
        for batch in plan:
            if "blocked" in batch:
                rows.append({"source": batch["source"], "blocked": batch["blocked"]})
                continue
            speed = gpu_speed(batch["how"])
            state = self.state(batch)
            share = KEPT_SHARE.get(batch["how"])
            rows.append({"source": batch["source"], "batch": batch["batch"], "hours": round(batch["hours"], 2),
                         "cumulative_hours": round(batch["cumulative_hours"], 2), "files": len(batch["files"]),
                         "gb": round(batch["gb"], 2), "gpu_hours": round(batch["hours"] / speed, 2),
                         "expected_kept_hours": round(batch["hours"] * share, 1) if share is not None else None,
                         "done_steps": list(state["steps"])})
            hours += batch["hours"]
            gb += batch["gb"]
            gpu += batch["hours"] / speed
        print(json.dumps({"language": self.args.language, "batches": rows, "hours": round(hours, 1),
                          "gb": round(gb, 1), "gpu_hours": round(gpu, 1),
                          "kept_hours_now": round(self.kept_hours(), 2)}, indent=1))
        return 0


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("language", choices=sorted(SOURCES))
    parser.add_argument("--hours", type=float, required=True, help="hours to label at most, all sources together")
    parser.add_argument("--batch-hours", type=float, default=1000)
    parser.add_argument("--keep-hours", type=float, default=0, help="stop when this many hours are kept")
    parser.add_argument("--backend", default="auto", help="the labellers' transcribe-cli --backend")
    parser.add_argument("--batch-size", type=int, default=16, help="the labellers' transcribe-cli --batch-size")
    parser.add_argument("--data-root", type=Path,
                        default=Path(os.environ.get("DATA_ROOT", TRAIN_ROOT / "data")))
    parser.add_argument("--work", type=Path, default=TRAIN_ROOT / "labels" / "batches")
    parser.add_argument("--manifests", type=Path, default=TRAIN_ROOT / "manifests")
    parser.add_argument("--export-dir", type=Path, default=TRAIN_ROOT / "audio")
    parser.add_argument("--dry-run", action="store_true")
    args = parser.parse_args()
    return Run(args).go()


if __name__ == "__main__":
    raise SystemExit(main())
