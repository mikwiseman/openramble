"""`run.py combined` (money part 3) and `run.py final` (the start of money part 4).

combined: the trials that passed, read from $TRAIN_ROOT/server/trials/<trial>.json (or named with
--passed), each adding its own thing:

    T1  the mix of its best version that passed: its corruptions, and its items without a speaker.
        The best is the one with the fewest bad takes on the crowd test's nine conditions where
        the speaker talks; a tie goes to fewer words written on the two where the speaker says nothing
    T2  the GigaAM-labelled Russian and the human Russian sets
    T3  --extend-vocab, --head-lr-mult 10 and 500 warm-up steps, with the Hebrew sources
    T4  joined items, share 0.1
    T5  cut items, share 0.1: Ultra's word times on a seeded 12% of every source's rows, whose
        rows the loader then cuts at 0.1 / 0.12, so a tenth of the items are cut

The data is everything labelled and kept: every label output under $TRAIN_ROOT/labels
(train.flac.jsonl, the clips fetch.py prune kept, or train.jsonl where a batch is not pruned),
merged by source with each clip once; Russian labels only with T2 and Hebrew only with T3. Then
LibriSpeech, and the replay: FLEURS train in 25 languages and YODAS-Granary with Granary's own
labels for the 21 languages besides English and Russian, and for English or Russian too when no
teacher labels for it are in. There is no builder for Granary-v2's labels of English read
speech, so LibriSpeech keeps its own transcripts. Every source is drawn in proportion to its
hours, for 1.5 passes. Before training, 50 clips of every language are held out of the mix;
`final` tunes on them, and they are not a leaderboard test set.

Checkpoints fall at tenths of a pass, and each one is measured on the union of the five trials'
sets (the Hebrew ones only with T3). The run stops at the checkpoint closest to one pass and
judges TRAINING.md's rule, "We stop if the first pass is not better than Ultra": pooled FLEURS
English and Russian, the Russian board pooled and the noise sets pooled, against Ultra. It goes
on only if it is better on average (mean relative change below 0) and worse on none by more than
its tolerance (0.1 points); otherwise it stops with a message. A run at reduced scale records
the verdict and goes on, so the chain can be tested.

final: average.py over the combined run's last 5 checkpoints, its blend with the starting model
swept over alpha 0.3 to 0.7 on the held-out clips, the chosen blend written as an engine file and
as weights (blend.py), and measured on every set against Ultra and against each trial's rule.
"""
from __future__ import annotations

import json
import random
import shutil
import time
import zlib
from pathlib import Path
from types import SimpleNamespace

import run

TRIALS = ("T1", "T2", "T3", "T4", "T5")


def suffix(scale: float) -> str:
    return "" if scale == 1 else f"-x{scale:g}"


def crowd_standing(result: dict) -> tuple[float, float]:
    """How a version did on the crowd test, lower is better: (the share of bad takes over the conditions
    where the speaker talks, the words written a minute over those where the speaker says nothing)."""
    bad = clips = words = minutes = 0.0
    for entry in result.get("scores", {}).get("trained", {}).values():
        for row in (entry.get("crowd") or {}).values():
            if "bad" in row:
                bad, clips = bad + row["bad"], clips + row["clips"]
            else:
                words, minutes = words + row["words"], minutes + row["minutes"]
    return (bad / clips if clips else float("inf"), words / minutes if minutes else float("inf"))


def passed_trials(config: dict, scale: float, override: str | None) -> tuple[list[str], dict]:
    """The trials that passed, from their results; --passed T1b,T3 names them instead. A trial with
    versions passes when one of them does, and is listed as its best version that passed (T1b, not T1);
    --passed T1 takes that version too."""
    verdicts, best = {}, {}
    for key in TRIALS:
        standing = {}
        for version in run.versions_of(config, key):
            path = run.RESULTS / f"{run.trial_of(config, version)['name']}{suffix(scale)}.json"
            result = json.loads(path.read_text()) if path.exists() else {}
            verdicts[version] = result.get("verdict", "not run")
            if verdicts[version] == "pass":
                standing[version] = crowd_standing(result)
        if standing:
            best[key] = min(standing, key=standing.get)        # the first of equals
    if override is None:
        return [best[key] for key in TRIALS if key in best], verdicts
    named = override.split(",")
    passed = []
    for key in TRIALS:
        versions = run.versions_of(config, key)
        chosen = [version for version in versions if version in named]
        if len(chosen) > 1:
            raise SystemExit(f"--passed names {' and '.join(chosen)}: the combined run takes one version's mix")
        if not chosen and key in named and versions != [key]:
            if key not in best:
                raise SystemExit(f"--passed {key}: no version of it has passed, so name one of {', '.join(versions)}")
            chosen = [best[key]]
        passed += chosen
    return passed, verdicts


def label_outputs(scale: float) -> tuple[dict[str, list[Path]], dict[str, str], list[str]]:
    """{source: label manifests}, {source: language}, notes. A label folder's pruned train.flac.jsonl
    is preferred to its train.jsonl. Rows that are not training manifests (a labels-only file) are left out."""
    files: dict[str, list[Path]] = {}
    languages: dict[str, str] = {}
    notes = []
    root = run.TRAIN_ROOT / "labels"
    for path in sorted(root.rglob("train.jsonl")) if root.exists() else []:
        folder = path.parent
        scaled_folder = "-x0." in folder.name
        if scaled_folder != (scale < 1):
            continue
        manifest = folder / "train.flac.jsonl" if (folder / "train.flac.jsonl").exists() else path
        row = run.first_row(manifest)
        if not row or not all(row.get(k) for k in ("audio", "source", "language")) or row.get("use") != "train":
            notes.append(f"{manifest.relative_to(root)} is not a training manifest (no audio, source or use=train): left out")
            continue
        files.setdefault(row["source"], []).append(manifest)
        languages[row["source"]] = row["language"]
    return files, languages, notes


def assemble(config: dict, passed: list[str], labelled: dict[str, list[Path]], labelled_language: dict[str, str],
             scaled: bool) -> dict:
    """The combined run as a trial definition for run.Plan."""
    catalog, c = config["sources"], config["combined"]
    if scaled:
        c = {**c, **config["scaled"]["combined"]}
    names, files, notes = [], {}, []
    for source, manifests in labelled.items():
        language = labelled_language[source]
        if language == "ru" and "T2" not in passed:
            notes.append(f"{source}: Russian teacher labels, left out because T2 did not pass")
            continue
        if language == "he" and "T3" not in passed:
            notes.append(f"{source}: Hebrew labels, left out because T3 did not pass")
            continue
        names.append(source)
        files[source] = manifests
    in_labels = {labelled_language[s] for s in names}
    names.append("librispeech")
    if "T2" in passed:
        names += list(catalog["russian_human"])
    if "T3" in passed:
        names += list(catalog["hebrew_crowd"])
    names += [f"fleurs-train-{lang}" for lang in c["replay_fleurs"]]
    names += sorted({n for part in catalog["replay_others"].values() for n in part if n.startswith("yodas-granary-")})
    for language in ("en", "ru"):
        if language not in in_labels:
            names.append(f"yodas-granary-{language}")      # Granary's own labels as replay
            notes.append(f"yodas-granary-{language}: no teacher labels for it are in, so Granary's own labels replay it")
    names = list(dict.fromkeys(names))
    train = ["--mode", "full", "--keep-checkpoints", str(c["keep_checkpoints"])]
    loader: dict = {}
    crowd = next((key for key in passed if key in run.versions_of(config, "T1")), None)
    if crowd:
        # the version's mix: its corruptions and, for T1c, its share of items without a speaker
        loader.update({k: v for k, v in run.trial_of(config, crowd)["loader"].items() if k in ("corrupt", "empty")})
    if "T3" in passed:
        train += ["--extend-vocab", "--head-lr-mult", "10", "--warmup-steps", "500"]
    if "T4" in passed:
        loader["joined"] = c["joined"]
    if "T5" in passed:
        loader["cut"] = min(c["cut"] / c["timed_share"], 1.0 - loader.get("joined", 0.0))
    union = list(dict.fromkeys(n for key in TRIALS for n in config["trials"][key]["measure"]))
    if "T3" not in passed:
        union = [n for n in union if not config["sets"][n].get("hebrew")]
    return {"name": c["name"], "what": "money part 3: the trials that passed, combined", "hours": None,
            "passes": c["passes"], "checkpoints_per_pass": c["checkpoints_per_pass"], "heldout_per_language": c["heldout_per_language"],
            "train": train, "eval": ["--extend-vocab"] if "T3" in passed else [], "loader": loader,
            "word_times": c["timed_share"] if "T5" in passed else False,
            "mix": [{"group": "everything kept, in proportion to its hours", "share": 1.0, "sources": names,
                     "max_passes": c["passes"]}],
            "files": files, "measure": union, "every_checkpoint": union,
            "rule": [{"check": "gate", "what": "part 3 rule: the first pass better than Ultra", "groups": c["gate"]}],
            "passed_trials": passed, "notes": notes}


def hold_out(plan: run.Plan, per_language: int, folder: Path) -> dict[str, set[str]]:
    """`per_language` clips of every language, chosen with a fixed seed from the run's sources, written
    to folder/<language>.jsonl (use: test) and left out of the mix: {source: their ids}."""
    by_language: dict[str, list[dict]] = {}
    for name, paths in plan.files.items():
        rows = [{**row, "source": name} for path in paths for row in run.read_rows(path) if row["duration"] <= plan.max_seconds]
        random.Random(zlib.crc32(f"heldout-{name}".encode())).shuffle(rows)
        for row in rows[: len(rows) // 2]:          # a source always keeps at least half its rows
            by_language.setdefault(row["language"], []).append(row)
    if folder.exists():
        shutil.rmtree(folder)
    exclude: dict[str, set[str]] = {}
    for language, rows in sorted(by_language.items()):
        random.Random(zlib.crc32(f"heldout-{language}".encode())).shuffle(rows)
        chosen = rows[:per_language]
        for row in chosen:
            exclude.setdefault(row["source"], set()).add(row["id"])
        run.write_rows(folder / f"{language}.jsonl", [{**row, "use": "test"} for row in chosen])
    return exclude


def run_combined(config: dict, scale: float, dry: bool, help_flags: set[str], nvidia: bool, override: str | None) -> str:
    passed, verdicts = passed_trials(config, scale, override)
    labelled, labelled_language, notes = label_outputs(scale)
    trial = assemble(config, passed, labelled, labelled_language, scale < 1)
    trial["notes"] = notes + trial["notes"]
    print(json.dumps({"trial_verdicts": verdicts, "passed": passed, "override": override,
                      "labelled_sources": {k: [str(p) for p in v] for k, v in labelled.items()}}, indent=1), flush=True)
    # The hours: `passes` over everything the sources hold. A first plan measures them.
    trial["hours"] = 1.0
    sizing = run.Plan(config, "combined", scale, True, help_flags, nvidia, trial=trial)
    kept = sum(e["hours"] for e in sizing.stats.values())
    trial["hours"] = trial["passes"] * kept            # run.Plan trains --hours-scale of it
    trial["kept_hours"] = kept
    print(f"combined: {kept:.2f} h on disk ({len(sizing.stats)} sources); {trial['passes']} passes", flush=True)
    return run.run_trial(config, "combined", scale, dry, help_flags, nvidia, trial=trial,
                         prepare_mix=lambda plan: hold_out(plan, trial["heldout_per_language"], heldout_folder(scale)))


def heldout_folder(scale: float) -> Path:
    return run.TRAIN_ROOT / "trials" / f"heldout{suffix(scale)}"


def run_final(config: dict, scale: float, dry: bool, nvidia: bool) -> str:
    f = {**config["final"], **(config["scaled"]["final"] if scale < 1 else {})}
    name = f"{f['name']}{suffix(scale)}"
    combined_name = f"{config['combined']['name']}{suffix(scale)}"
    run_dir = run.TRAIN_ROOT / "out" / "train" / f"trial-{combined_name}"
    combined = run.RESULTS / f"{combined_name}.json"
    out = run.TRAIN_ROOT / "out" / name
    heldout = sorted(heldout_folder(scale).glob("*.jsonl"))
    weights = sorted(run_dir.glob("checkpoints/step-*/weights.pt"))
    problems = []
    if not combined.exists():
        problems.append(f"{combined} is missing: run `run.py combined` first")
    if len(weights) < f["last"]:
        problems.append(f"{run_dir} has {len(weights)} checkpoints with weights; final averages the last {f['last']}")
    if not heldout:
        problems.append(f"no held-out clips in {heldout_folder(scale)}: `run.py combined` writes them")
    cpu = not nvidia and scale < 1
    if not nvidia and scale == 1:
        problems.append("no NVIDIA card: pass --hours-scale on this Mac")
    commands = [[run.TRAIN_PY, "average.py", "--run", run_dir, "--last", str(f["last"]), "--sweep", *map(str, f["alphas"]),
                 "--test", *heldout, "--limit", str(f["limit"]), "--out", out] + (["--no-quantize"] if cpu else []),
                [run.TRAIN_PY, run.HERE / "blend.py", run_dir, str(f["last"]), out]]
    for command in commands:
        print("$ " + " ".join(str(c) for c in command), flush=True)
    if problems:
        print(f"\n{name}: not started:\n  " + "\n  ".join(problems), flush=True)
        return "not started"
    if dry:
        return "dry run"
    record_combined = json.loads(combined.read_text())
    started, log = time.time(), run.RESULTS / f"{name}.log"
    seconds: dict[str, float] = {}
    record = {"name": name, "what": "money part 4's start: the combined run's last checkpoints averaged, blended and measured",
              "mechanics_only": scale < 1, "hours_scale": scale, "device": "cuda" if nvidia else "cpu", "log": str(log),
              "combined": combined_name, "passed_trials": record_combined.get("passed_trials")}
    try:
        with run.Timer(seconds, "average"):
            for command in commands:
                if run.run_logged(command, log) != 0:
                    raise RuntimeError(f"{Path(str(command[1])).name} failed: see {log}")
        record["average"] = json.loads((out / "average.json").read_text())
        definition = record_combined["definition"]
        passed = record_combined.get("passed_trials") or []
        rules = [r for key in passed for r in run.trial_of(config, key)["rule"] if r["check"] != "falling"] + definition["rule"]
        sets = {}
        for set_name in definition["measure"]:
            spec = run.expand(config["sets"][set_name]["spec"])
            if run.set_spec(spec)[0].exists():
                sets[set_name] = run.subset(set_name, spec, config["scaled"]["eval_clips_per_language"]) if cpu else spec
        # measured as a run is measured, on every set, with the chosen blend's weights.pt in its folder
        plan = SimpleNamespace(config=config, cpu=cpu, sets=sets, ultra_name="ultra-subset" if cpu else "ultra", name=name,
                               trial={"measure": list(sets), "every_checkpoint": [], "rule": rules}, run_dir=out,
                               eval_args=definition.get("eval", []), device=record["device"], gate_step=None)
        with run.Timer(seconds, "measure"):
            run.measure(plan, record, log)
    except RuntimeError as error:
        record["error"] = str(error)
        print(f"\n{name}: stopped: {error}", flush=True)
        return run.write_result(record, name)
    return run.finish(config, plan, record, seconds, started)
