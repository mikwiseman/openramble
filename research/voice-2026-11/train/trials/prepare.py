"""`run.py prepare <T1..T6|part2|combined>`: the glue between downloading and training.

For the trials named (part2 is all six), prepare works out the hours each source's mix draws
(its share of the trained hours, with the lock's hours standing in for what is on disk, times
trials.json's margin; a source the trial labels first draws the hours its labelling needs), and
runs `fetch/fetch.py get <source> --hours H` for exactly those sources, or the whole source
where the lock gives no hours per file or trials.json says `whole`. It always adds the test sets,
the models, MUSAN and RIRS_NOISES, and a trial's `also` sources whole (for T1 the AMI meetings,
whose far microphone gives the crowd mix its far talkers). Then it runs `data.build` for every source into $M/<source>
(the sources still to be labelled into $TRAIN_ROOT/unlabelled/<source>), with the paths
fetch/README.md gives under $DATA_ROOT.

`combined` covers every source the combined run trains as it is, and the replay, whole. The
sources the teachers label come from the labelling batches (fetch/README.md, "Pruning a labelled
batch"), whose outputs combined reads.

It is idempotent and resumable: fetch.py skips what it has (its done.jsonl), and a build step is
skipped when its inputs are the ones it last built from. --dry-run prints every command and the
GB each download would add, from the lock, and runs nothing. --max-gb G skips any download that
would take the run's new downloads over G GB, and says so. Common Voice is downloaded by hand:
when its archive is absent, prepare says so and moves on, and the trials' mixes give its share
to the other human Russian sets.
"""
from __future__ import annotations

import glob
import json
import math
import os
import subprocess
import sys
from pathlib import Path

import run

LOCK = run.CODE / "fetch" / "lock.json"
DATA_ROOT = run.VARS["DATA_ROOT"]
HF_HOME = Path(os.environ.get("HF_HOME", run.TRAIN_ROOT / "hf"))


# ----- the lock and what is on disk (fetch.py's own rules, read from its files) -----

def lock_sources() -> dict:
    return json.loads(LOCK.read_text())["sources"]


def done_paths() -> set[str]:
    path = DATA_ROOT / ".fetch" / "done.jsonl"
    return {r["path"] for r in run.read_rows(path) if r.get("path")} if path.exists() else set()


def local(path: str) -> Path:
    """fetch.py's local(): ~/ under the home folder, $HF_HOME/ under HF_HOME, the rest under $DATA_ROOT."""
    if path.startswith("~/"):
        return Path.home() / path[2:]
    if path.startswith("$HF_HOME/"):
        return HF_HOME / path[len("$HF_HOME/"):]
    return DATA_ROOT / path


def first_hours(files: list[dict], hours: float) -> list[dict]:
    """fetch.py's first_hours(): the lock's first files up to `hours` (at least one file with hours)."""
    out, total = [], 0.0
    for f in files:
        if f.get("hours", 0) > 0 and total >= hours:
            break
        out.append(f)
        total += f.get("hours", 0)
    return out


def has_hours(lock: dict, name: str) -> bool:
    return any(f.get("hours") for f in lock[name]["files"])


def download(lock: dict, name: str, hours: float | None, done: set[str]) -> tuple[int, float]:
    """(bytes still to download, hours selected) for `get name [--hours hours]`."""
    files = lock[name]["files"]
    if hours is not None:
        files = first_hours(files, hours)
    need = sum(f.get("size", 0) for f in files if f["path"] not in done and not local(f["path"]).exists())
    return need, sum(f.get("hours") or 0 for f in files)


# ----- what each source is fetched and built from -----

def entry_for(source: str, config: dict) -> tuple[dict, dict] | None:
    """trials.json prepare.sources' entry for a source, with {lang}, {folder} and {source} filled in."""
    prepare = config["prepare"]
    for key, entry in prepare["sources"].items():
        fields = {"source": source}
        if "{lang}" in key:
            prefix = key.split("{lang}")[0]
            if not source.startswith(prefix):
                continue
            fields["lang"] = source[len(prefix):]
            fields["folder"] = prepare["fleurs_folders"].get(fields["lang"], "")
        elif key != source:
            continue
        text = json.dumps(entry)
        for field, value in fields.items():
            text = text.replace("{" + field + "}", value)
        return json.loads(text), fields
    return None


def available_hours(source: str, entry: dict, fields: dict, lock: dict, sharing: int) -> float:
    """What the source holds before it is downloaded, from the lock: a FLEURS language's own files,
    otherwise its fetch source's hours shared by the trial sources built from it."""
    name = entry["fetch"][0]
    if name not in lock:
        return 0.0
    files = lock[name]["files"]
    if name == "fleurs-train":
        files = [f for f in files if f"/{fields['folder']}/" in f["path"]]
        return sum(f.get("hours") or 0 for f in files)
    return sum(f.get("hours") or 0 for f in files) / max(sharing, 1)


def needs(config: dict, keys: list[str], scale: float, lock: dict) -> dict[str, float | None]:
    """{source: hours to have on disk}, the largest any of the trials needs; None for the whole source."""
    catalog, margin = config["sources"], config["prepare"]["margin"]
    out: dict[str, float | None] = {}
    for key in keys:
        trial = config["trials"][key]
        names = sorted({n for g in trial["mix"] for n in run.group_sources(g, catalog)})
        fetched_by = {}
        for name in names:
            found = entry_for(name, config)
            if found:
                fetched_by.setdefault(found[0]["fetch"][0], []).append(name)
        hours = {}
        for name in names:
            found = entry_for(name, config)
            if found:
                entry, fields = found
                hours[name] = available_hours(name, entry, fields, lock, len(fetched_by[entry["fetch"][0]]))
        shares = run.hour_shares(trial["mix"], catalog, hours)
        for name in names:
            want = shares.get(name, 0.0) * trial["hours"] * scale * margin
            for label in run.label_specs(trial):
                if label["source"] == name:
                    share, _ = run.measured_yield(run.CODE / config["labelling"]["yield_files"][label["teacher"]],
                                                  config["labelling"]["rule"], config["labelling"]["default"])
                    want = max(want, label["kept_hours"] / share * scale * margin)
            if name in out and out[name] is None:
                continue
            out[name] = max(out.get(name) or 0.0, want)
        for name in trial.get("also", []):       # whole sources beside the mix: T1's far talkers
            out[name] = None
    return out


def combined_sources(config: dict) -> dict[str, None]:
    """Every source the combined run trains as it is, whole: the six trials' human sets and replay, and
    FLEURS train in the 23 languages besides English and Russian. The sources the teachers label arrive batch by batch through the labelling
    loop and fetch.py prune (fetch/README.md), which keeps the disk at 2 TB, so they are left out here."""
    names = {n for t in config["trials"].values() for g in t["mix"] for n in run.group_sources(g, config["sources"])}
    names |= {f"fleurs-train-{lang}" for lang in config["combined"]["replay_fleurs"]}
    return dict.fromkeys(sorted(names - set(config["prepare"]["to_label"])))


# ----- running -----

def fetch_plan(config: dict, wanted: dict[str, float | None], lock: dict) -> list[dict]:
    """One `get` per fetch source: the always list first, then the sources, each with its hours."""
    hours_of: dict[str, float | None] = {}
    manual: set[str] = set()
    for source, hours in wanted.items():
        found = entry_for(source, config)
        if not found:
            continue
        entry, _ = found
        for index, name in enumerate(entry["fetch"]):
            if entry.get("manual"):
                manual.add(name)
            by_hours = index == 0 and not entry.get("whole") and hours is not None and name in lock and has_hours(lock, name)
            if not by_hours or (name in hours_of and hours_of[name] is None):
                hours_of[name] = None
            else:
                hours_of[name] = (hours_of.get(name) or 0.0) + hours
    done = done_paths()
    steps = []
    for name in config["prepare"]["always"] + sorted(n for n in hours_of if n not in config["prepare"]["always"]):
        hours = hours_of.get(name)
        if name not in lock:
            steps.append({"fetch": name, "missing_from_lock": True})
            continue
        need, selected = download(lock, name, hours, done)
        steps.append({"fetch": name, "hours": hours, "bytes": need, "selected_hours": selected, "manual": name in manual})
    return steps


def build_steps(config: dict, sources: list[str]) -> list[dict]:
    out = []
    for source in sources:
        found = entry_for(source, config)
        if not found:
            continue
        entry, _ = found
        target = Path(run.expand(entry.get("out", "$M/{source}").replace("{source}", source)))
        for index, step in enumerate(entry["build"]):
            out.append({"source": source, "index": index, "out": target, "needs": run.expand(step["needs"]) if step.get("needs") else None,
                        "args": run.expand(step["args"])})
    return out


def inputs_of(args: list[str]) -> list[str] | None:
    """The files a build step's globs match; None when one glob matches nothing."""
    files = []
    for token in args:
        if any(c in token for c in "*["):
            matches = sorted(glob.glob(token))
            if not matches:
                return None
            files += matches
    return files


def build(step: dict, dry: bool, log: Path) -> str:
    waiting = (f"{step['needs']} is not on disk yet" if step["needs"] and not Path(step["needs"]).exists()
               else "nothing is downloaded for its globs yet" if inputs_of(step["args"]) is None else None)
    if waiting:
        if dry:
            print("$ " + " ".join([run.TRAIN_PY, "-m", "data.build", *step["args"], "--out", str(step["out"])]), flush=True)
            return f"runs after its download ({waiting})"
        return f"skipped, {waiting}"
    files = inputs_of(step["args"])
    args = [part for token in step["args"] for part in (sorted(glob.glob(token)) if any(c in token for c in "*[") else [token])]
    command = [run.TRAIN_PY, "-m", "data.build", *args, "--out", str(step["out"])]
    stamp = step["out"] / f".prepared-{step['source']}-{step['index']}.json"
    identity = {"args": step["args"], "inputs": [[f, os.path.getsize(f)] for f in files]}
    if stamp.exists() and json.loads(stamp.read_text()) == identity:
        return "done before, inputs unchanged"
    if dry:
        print("$ " + " ".join(str(c) for c in command[:12]) + (" ..." if len(command) > 12 else ""), flush=True)
        return "would run"
    if run.run_logged(command, log) != 0:
        return f"FAILED: see {log}"
    step["out"].mkdir(parents=True, exist_ok=True)
    stamp.write_text(json.dumps(identity) + "\n")
    return "built"


def prepare(config: dict, target: str, scale: float, dry: bool, max_gb: float | None) -> int:
    lock = lock_sources()
    trials = run.TRIALS
    if target in trials:
        wanted = needs(config, [target], scale, lock)
    elif target == "part2":
        wanted = needs(config, trials, scale, lock)
    else:
        wanted = combined_sources(config)
    steps = fetch_plan(config, wanted, lock)
    log = run.RESULTS / f"prepare-{target}.log"
    run.RESULTS.mkdir(parents=True, exist_ok=True)
    budget = None if max_gb is None else max_gb * 1e9
    spent, failed, skipped = 0, [], []
    print(f"prepare {target}: {len(wanted)} sources, {len(steps)} downloads"
          + (f", at most {max_gb:g} GB of new downloads" if max_gb is not None else ""), flush=True)
    for step in steps:
        name = step["fetch"]
        if step.get("missing_from_lock"):
            print(f"  {name}: not in fetch/lock.json; run fetch/fetch.py plan first", flush=True)
            failed.append(name)
            continue
        command = [run.TRAIN_PY, run.CODE / "fetch" / "fetch.py", "get", name] + (["--hours", f"{step['hours']:.4g}"] if step["hours"] else [])
        what = f"{step['bytes'] / 1e9:.2f} GB to download, {step['selected_hours']:.1f} h selected" if step["selected_hours"] else f"{step['bytes'] / 1e9:.2f} GB to download"
        if step["manual"]:
            here = any(local(f["path"]).exists() for f in lock[name]["files"]) or (DATA_ROOT / name).is_dir()
            if not here:
                print(f"  {name}: downloaded by hand (fetch/fetch.py manual) and not here: skipped, and the mixes "
                      "give its share to the other human Russian sets", flush=True)
                skipped.append(name)
                continue
        if budget is not None and spent + step["bytes"] > budget:
            print(f"  {name}: skipped, {what} would pass the {max_gb:g} GB limit ({spent / 1e9:.2f} GB so far)", flush=True)
            skipped.append(name)
            continue
        print(f"  {name}: {what}", flush=True)
        if dry:
            print("$ " + " ".join(str(c) for c in command), flush=True)
        elif run.run_logged(command, log) != 0:
            failed.append(name)
            continue
        spent += step["bytes"]
    print(f"downloads: {spent / 1e9:.2f} GB" + (" would be" if dry else "") + " fetched"
          + (f"; skipped {', '.join(skipped)}" if skipped else "") + (f"; failed {', '.join(failed)}" if failed else ""), flush=True)
    for step in build_steps(config, list(wanted)):
        outcome = build(step, dry, log)
        print(f"  build {step['source']} [{step['index']}] -> {step['out']}: {outcome}", flush=True)
        if outcome.startswith("FAILED"):
            failed.append(f"build {step['source']}")
    return 0 if not failed else 2
