#!/usr/bin/env python3
"""One of TRAINING.md's five trials as one command: build its data mix, train, measure, and write
pass or fail against the plan's own rule.

    $TRAIN_PY trials/run.py T1|T2|T3|T4|T5|all [--dry-run] [--hours-scale X]

The trials are data, in trials.json. T1 is the crowd trial and has versions T1a, T1b and T1c:
`T1` runs the three, `all` runs them first, and each can be named alone. A fourth version, T1d,
runs with them only when T1c fails its check on only_babble4. For each, in order:

  1. The mix: $M/trials/<name>/, links to the manifests of every source it names (found by the
     `source` of their rows anywhere under $M) and a loader.json whose shares are rows, worked
     out from the plan's shares of hours and each source's mean clip length.
  2. The checks, all before anything is spent: every source exists, holds no test row and has
     the hours the mix draws (within its max_passes); every flag the commands use is in
     train.py; every measured set exists or can be built; the noise folders exist; the disk holds
     T3's checkpoints. Every problem is listed, and nothing runs while one remains.
     T2 first labels its Russian with GigaAM-v3 (label/label_ru.py, label/merge_ru.py), and T5 first
     adds Ultra's word times to its rows (data.word_times), each step timed and priced.
  3. train.py, with the steps from the trained hours (hours x 3600 / batch seconds; the batch
     seconds from part 1's probe.json, else 300). A run folder with checkpoints resumes; a
     finished one is measured again without training.
  4. server/eval.sh on the saved weights, and for T3 on every checkpoint (each checkpoint's
     weights.pt is linked as it appears, since train.py keeps only the two newest).
  5. Ultra, once, on every set part 1 did not measure ($TRAIN_ROOT/server/eval/ultra/).
  6. $TRAIN_ROOT/server/trials/<name>.json: every number, each check of the rule, and the verdict
     (pass, fail, or incomplete when a number is missing). report.py prints them all.

--hours-scale X trains X times the hours (labels and word times too). Below 1, with no NVIDIA
card, the chain runs on this Mac's processor: the top encoder blocks only, 12 s batches, three
checkpoints, six clips per language of each measured set, and stand-ins (FLEURS, the
YODAS-Granary sample) for sources that are not on disk. Its numbers test the mechanics and say
nothing about accuracy, and its result says so.
"""
from __future__ import annotations

import argparse
import copy
import glob
import json
import math
import os
import random
import shutil
import subprocess
import sys
import threading
import time
import zlib
from pathlib import Path

HERE = Path(__file__).resolve().parent
CODE = HERE.parent
TRAIN_ROOT = Path(os.environ.get("TRAIN_ROOT", Path.home() / ".openramble/voice/train"))
M = TRAIN_ROOT / "manifests"
EVAL = TRAIN_ROOT / "server" / "eval"
RESULTS = TRAIN_ROOT / "server" / "trials"
TRAIN_PY = os.environ.get("TRAIN_PY") or sys.executable
WHISPER_PY = TRAIN_ROOT / "whisper-env" / "bin" / "python"   # setup.sh --labels: faster-whisper for label_he.py
VARS = {"TRAIN_ROOT": TRAIN_ROOT, "M": M, "DATA_ROOT": Path(os.environ.get("DATA_ROOT", TRAIN_ROOT / "data")),
        "SCORECARD_INPUTS": Path(os.environ.get("SCORECARD_INPUTS", Path.home() / ".openramble/voice/scorecard-root/scorecard-inputs.json")),
        "HOME": Path.home(), "BOARDS": CODE.parent / "boards"}
SPECIAL = ("hebrew", "kept", "edges", "pieces", "crowd")
CHECKPOINT_GB = 2.6        # one checkpoint's weights.pt: the trainable values in float32 (encoder, prediction network, joint)
RELEASE_WINDOW = Path.home() / ".openramble" / "release-window"   # only on the Mac: boards/run_crowd.sh waits for it too


def expand(value):
    if isinstance(value, str):
        for key in sorted(VARS, key=len, reverse=True):
            value = value.replace("$" + key, str(VARS[key]))
        return value
    if isinstance(value, list):
        return [expand(v) for v in value]
    if isinstance(value, dict):
        return {k: expand(v) for k, v in value.items()}
    return value


# ----- arithmetic (pure) -----

def group_parts(group: dict, catalog: dict) -> list[list[str]]:
    """The parts a group's share is split equally between, each split by hours inside: one part per
    language for a dict, one per source with "split": "equal", else one part of every source."""
    sources = catalog[group["sources"]] if isinstance(group["sources"], str) else group["sources"]
    if isinstance(sources, dict):
        return [list(names) for names in sources.values()]
    return [[name] for name in sources] if group.get("split") == "equal" else [list(sources)]


def group_sources(group: dict, catalog: dict) -> list[str]:
    return [name for part in group_parts(group, catalog) for name in part]


def hour_shares(mix: list[dict], catalog: dict, hours: dict) -> dict:
    """Each source's share of the trained hours. A group's share is split equally between its parts,
    and inside a part by the hours each source holds (its natural mix); a source without hours gets
    nothing. A source in two groups gets both parts."""
    shares: dict[str, float] = {}
    for group in mix:
        parts = group_parts(group, catalog)
        for part in parts:
            weights = {n: float(hours.get(n) or 0.0) for n in part}
            total = sum(weights.values())
            for name in part:
                share = weights[name] / total if total else 1.0 / len(part)
                shares[name] = shares.get(name, 0.0) + group["share"] / len(parts) * share
    return shares


def language_of(name: str, catalog: dict) -> str | None:
    if name in catalog.get("languages", {}):
        return catalog["languages"][name]
    for prefix in ("yodas-granary-", "fleurs-train-"):
        if name.startswith(prefix):
            return name[len(prefix):]
    return None


def measured_yield(path: Path, rule: str, default: float) -> tuple[float, str]:
    """The share of labelled hours a teacher's rule keeps, from the labelling agent's yield file."""
    if not path.exists():
        return default, f"default {default}: no yield file"
    share = json.loads(path.read_text())["rules"][rule]["kept_share_of_hours"]
    return share, f"{path.name}, rule {rule}"


def row_shares(shares: dict, mean_seconds: dict) -> dict:
    """The loader interleaves rows by share, so a share of hours is a share of rows divided by the
    seconds a drawn row brings."""
    rows = {n: s / mean_seconds[n] for n, s in shares.items() if s > 0}
    total = sum(rows.values())
    return {n: r / total for n, r in rows.items()}


def steps_for(hours: float, scale: float, batch_seconds: float) -> int:
    return max(1, round(hours * scale * 3600 / batch_seconds))


def options(command: list[str]) -> list[tuple[str, list[str]]]:
    items: list[tuple[str, list[str]]] = []
    for token in command:
        if token.startswith("--"):
            items.append((token, []))
        elif items:
            items[-1][1].append(token)
    return items


def merged(common: list[str], extra: list[str]) -> list[str]:
    """common with every flag extra also gives replaced in place, then extra's other flags."""
    replace = dict(options(extra))
    out, seen = [], set()
    for flag, values in options(common):
        out += [flag] + replace.get(flag, values)
        seen.add(flag)
    for flag, values in options(extra):
        if flag not in seen:
            out += [flag] + values
    return out


def flags_of(command: list[str]) -> set[str]:
    return {token for token in command if token.startswith("--")}


# ----- the rule (pure) -----

def rate(score: dict | None, language: str):
    entry = (score or {}).get(language)
    if not entry or not entry.get("reference_words"):
        return None
    return entry["errors"], entry["reference_words"]


def pooled(scores: dict, sets: list[str], languages: list[str]):
    errors = words = 0
    for name in sets:
        for language in languages:
            found = rate(scores.get(name), language)
            if found is None:
                return None
            errors, words = errors + found[0], words + found[1]
    return errors / words if words else None


def judge(rule: dict, ultra: dict, trained: dict, checkpoints: list | None = None, reference: float | None = None) -> dict:
    """One check of a trial's rule. pass is True, False, or None when a number is missing."""
    kind = rule["check"]
    out = {"check": kind, "what": rule["what"], "pass": None}
    if kind == "delta":
        languages = rule.get("languages") or [rule["language"]]       # several languages are pooled
        u, t = pooled(ultra, [rule["set"]], languages), pooled(trained, [rule["set"]], languages)
        out["limit"] = f"trained <= Ultra + {rule['max_points']} points"
        if u is not None and t is not None:
            out.update(ultra=u, trained=t, difference_points=(t - u) * 100, **{"pass": (t - u) * 100 <= rule["max_points"] + 1e-9})
    elif kind == "pooled_ratio":
        u, t = pooled(ultra, rule["sets"], rule["languages"]), pooled(trained, rule["sets"], rule["languages"])
        strict = rule.get("strict") and rule["max_ratio"] == 1.0
        out["limit"] = "trained < Ultra" if strict else f"trained <= {rule['max_ratio']} x Ultra"
        if u is not None and t is not None:
            out.update(ultra=u, trained=t, ratio=t / u if u else None,
                       **{"pass": t < u if strict else t <= rule["max_ratio"] * u + 1e-12})
    elif kind == "crowd_limits":
        # the crowd test, a voice in the speaker's pauses: in every language the share of takes with over a quarter
        # of the words wrong, and the other person's words written per 100 of the speaker's, stay under fixed limits
        def measured(scores):
            rows = (scores.get(rule["set"]) or {}).get("crowd") or {}
            return {language: {"bad_takes": row["bad_takes"], "intruded": row["intruded"]} for language, row in sorted(rows.items())} or None
        u, t = measured(ultra), measured(trained)
        out["limit"] = (f"every language at most {rule['max_bad_takes'] * 100:g}% bad takes and "
                        f"{rule['max_intruded']:g} of the other person's words per 100")
        out["ultra"] = u
        if t and all(language in t for language in rule["languages"]):
            out.update(trained=t, **{"pass": all(row["bad_takes"] <= rule["max_bad_takes"] + 1e-12
                                                 and row["intruded"] <= rule["max_intruded"] + 1e-12 for row in t.values())})
    elif kind == "words_per_minute":
        # the crowd test: words written while only other people talk, in every language
        def rates(scores):
            rows = (scores.get(rule["set"]) or {}).get("crowd") or {}
            return {language: row["words_per_minute"] for language, row in sorted(rows.items())} or None
        u, t = rates(ultra), rates(trained)
        out["limit"] = f"every language under {rule['below']:g} words a minute"
        out["ultra"] = u
        if t:
            out.update(trained=t, **{"pass": all(value < rule["below"] for value in t.values())})
    elif kind == "below_reference":
        # word errors under fixed numbers measured for other models: reference is ({language: number}, where from)
        numbers, source = reference or ({}, None)
        mine = {language: rate(trained.get(rule["set"]), language) for language in numbers}
        ours = {language: rate(ultra.get(rule["set"]), language) for language in numbers}
        out["limit"] = "every language below " + ", ".join(f"{language} {number * 100:.2f}%" for language, number in numbers.items()) + f" ({source})"
        out["ultra"] = {language: found[0] / found[1] for language, found in ours.items() if found} or None
        out["reference"] = numbers
        if numbers and all(mine.values()):
            mine = {language: found[0] / found[1] for language, found in mine.items()}
            out.update(trained=mine, **{"pass": all(mine[language] < numbers[language] for language in numbers)})
    elif kind == "kept":
        def shares(scores):
            kept = (scores.get(rule["set"]) or {}).get("kept")
            return {lang: c["found"] / c["total"] for lang, c in sorted(kept.items()) if c["total"]} if kept else None
        u, t = shares(ultra), shares(trained)
        out["limit"] = f"every language >= {rule['min_kept']} of its words kept"
        out["ultra"] = u
        if t:
            out.update(trained=t, **{"pass": all(v >= rule["min_kept"] for v in t.values())})
    elif kind == "edges":
        u, t = (ultra.get(rule["set"]) or {}).get("edges"), (trained.get(rule["set"]) or {}).get("edges")
        out["limit"] = f"words lost at the cut ends <= {rule['max_ratio']} x Ultra's"
        if u and t:
            out.update(ultra=u["lost"], trained=t["lost"], **{"pass": t["lost"] <= rule["max_ratio"] * u["lost"] + 1e-9})
    elif kind == "pieces":
        def penalty(scores):
            short, long = rate(scores.get(rule["short"]), rule["language"]), rate(scores.get(rule["long"]), rule["language"])
            return (short[0] / short[1] - long[0] / long[1]) * 100 if short and long else None
        u, t = penalty(ultra), penalty(trained)
        out["limit"] = f"trained penalty <= {rule['max_points']} points"
        out["ultra"] = u
        if t is not None:
            out.update(trained=t, **{"pass": t <= rule["max_points"] + 1e-9})
    elif kind == "punctuation":
        def marks(scores):
            found = ((scores.get(rule["set"]) or {}).get("punctuation") or {}).get(rule["language"])
            return {k: found.get(k) for k in ("punctuation_f1", "capitals_f1")} if found else None
        u, t = marks(ultra), marks(trained)
        out["limit"] = "punctuation F1 and capitals F1 each >= Ultra's"
        if u and t and None not in (u.get("punctuation_f1"), u.get("capitals_f1"), t.get("punctuation_f1"), t.get("capitals_f1")):
            out.update(ultra=u, trained=t, **{"pass": t["punctuation_f1"] >= u["punctuation_f1"] - 1e-12
                                                       and t["capitals_f1"] >= u["capitals_f1"] - 1e-12})
    elif kind == "falling":
        points = []
        for step, scores in checkpoints or []:
            value = pooled(scores, [s for s in rule["sets"] if s in scores], ["he"]) if any(s in scores for s in rule["sets"]) else None
            if value is not None:
                points.append((step, value))
        out["limit"] = "least-squares slope over the checkpoints below 0, and the last checkpoint below the first"
        out["trained"] = [{"step": s, "wer": v} for s, v in points]
        if len(points) >= 2:
            mean_x = sum(s for s, _ in points) / len(points)
            mean_y = sum(v for _, v in points) / len(points)
            slope = sum((s - mean_x) * (v - mean_y) for s, v in points) / sum((s - mean_x) ** 2 for s, _ in points)
            out.update(slope_per_1000_steps=slope * 1000, **{"pass": slope < 0 and points[-1][1] < points[0][1]})
    elif kind == "hebrew_reference":
        t = rate(trained.get(rule["set"]), "he")
        out["limit"] = f"trained <= {rule['max_ratio']} x the separate Hebrew Parakeet ({reference})"
        u = rate(ultra.get(rule["set"]), "he")
        out["ultra"] = u[0] / u[1] if u else None
        if t and reference:
            out.update(trained=t[0] / t[1], reference=reference, **{"pass": t[0] / t[1] <= rule["max_ratio"] * reference + 1e-12})
    elif kind == "gate":
        out["limit"] = ("better than Ultra on average (mean relative change below 0), and no group worse than "
                        "Ultra by more than its tolerance in points")
        rows = []
        for group in rule["groups"]:
            u, t = pooled(ultra, group["sets"], group["languages"]), pooled(trained, group["sets"], group["languages"])
            if u is None or t is None:
                return out
            rows.append({"what": group["what"], "ultra": u, "trained": t, "difference_points": (t - u) * 100,
                         "relative_change": t / u - 1 if u else 0.0, "max_points": group["max_points"]})
        mean = sum(r["relative_change"] for r in rows) / len(rows)
        worse = [r["what"] for r in rows if r["difference_points"] > r["max_points"] + 1e-9]
        out.update(groups=rows, mean_relative_change=mean, worse_than_tolerance=worse, ultra=None, trained=mean,
                   **{"pass": mean < 0 and not worse})
    else:
        raise ValueError(f"unknown check {kind}")
    return out


def verdict(checks: list[dict]) -> str:
    if any(c["pass"] is False for c in checks):
        return "fail"
    return "incomplete" if any(c["pass"] is None for c in checks) else "pass"


def reference_numbers(rule: dict) -> tuple[dict, str]:
    """The fixed numbers a below_reference check compares with: for each language the lowest word error
    rate of the rule's models on the rule's set in its file (boards/results/crowd.json), or, while that
    file is not written, the rule's own constants, whose source it names."""
    path = Path(expand(rule["file"]))
    if not path.exists():
        return dict(rule["otherwise"]), f"{rule['otherwise_from']}; {path.name} is not written yet"
    board = json.loads(path.read_text())
    numbers = {}
    for language in rule["languages"]:
        found = [((board.get(model) or {}).get(rule["set"]) or {}).get(language, {}).get("wer") for model in rule["models"]]
        found = [value for value in found if value is not None]
        if found:
            numbers[language] = min(found)
    return numbers, f"the lower of {' and '.join(rule['models'])} in {path.name}"


# ----- versions of a trial -----

def versions_of(config: dict, key: str) -> list[str]:
    """The runs a trial stands for: its versions, or itself."""
    return list(config["trials"].get(key, {}).get("versions", {})) or [key]


def trial_of(config: dict, key: str) -> dict:
    """A trial's definition. A version (T1b) is its trial with the version's own keys laid over it,
    or over the version it names as `base`."""
    if key in config["trials"]:
        return config["trials"][key]
    for name, trial in config["trials"].items():
        version = trial.get("versions", {}).get(key)
        if version is not None:
            start = trial_of(config, version["base"]) if "base" in version else {k: v for k, v in trial.items() if k != "versions"}
            return {**deep_update(start, {k: v for k, v in version.items() if k != "base"}), "version_of": name}
    raise KeyError(key)


def wanted(config: dict, key: str, scale: float) -> tuple[bool, str]:
    """Whether a version that runs only on a condition (`only_if`) is due, and why. It is due when the
    version it names has a result in which a check on the named set failed."""
    condition = trial_of(config, key).get("only_if")
    if not condition:
        return True, ""
    other = trial_of(config, condition["version"])["name"] + ("" if scale == 1 else f"-x{scale:g}")
    path = RESULTS / f"{other}.json"
    if not path.exists():
        return False, f"{condition['version']} has no result yet ({path.name})"
    checks = json.loads(path.read_text()).get("rule", [])
    failed = [check["what"] for rule, check in zip(trial_of(config, condition["version"])["rule"], checks)
              if condition["fails"] in ([rule.get("set")] + rule.get("sets", [])) and check["pass"] is False]
    if failed:
        return True, f"{condition['version']} failed: {'; '.join(failed)}"
    return False, f"{condition['version']} did not fail its check on {condition['fails']}"


# ----- manifests -----

def read_rows(path: Path):
    with open(path, encoding="utf-8") as handle:
        for line in handle:
            if line.strip():
                yield json.loads(line)


def first_row(path: Path) -> dict | None:
    return next(iter(read_rows(path)), None)


def discover() -> dict[str, list[Path]]:
    """Every training manifest under $M by its source, $M/trials and test files left out."""
    found: dict[str, list[Path]] = {}
    for path in sorted(M.rglob("*.jsonl")) if M.exists() else []:
        if path.relative_to(M).parts[0] == "trials" or path.name.endswith(".tmp"):
            continue
        row = first_row(path)
        if row and row.get("use") == "train":
            found.setdefault(row["source"], []).append(path)
    return found


def stats(files: list[Path], max_seconds: float) -> dict:
    rows = usable = test = 0
    seconds = long_seconds = 0.0
    for path in files:
        for row in read_rows(path):
            rows += 1
            test += row.get("use") != "train"
            if row["duration"] <= max_seconds:
                usable += 1
                seconds += row["duration"]
            else:
                long_seconds += row["duration"]
    # The loader draws rows by share and then drops those over max_seconds, so a drawn row brings
    # seconds_per_row of training audio on average, the dropped ones counted as zero.
    return {"rows": rows, "hours": seconds / 3600, "mean_seconds": seconds / usable if usable else None,
            "seconds_per_row": seconds / rows if usable else None, "hours_over_max_seconds": long_seconds / 3600, "test_rows": test}


def sample(files: list[Path], hours: float, seed: str, max_seconds: float, rename: str | None = None,
           flip_use: bool = False) -> list[dict]:
    """Rows of `files` the loader can use (max_seconds or shorter), in a fixed random order, until
    `hours` (all of them when they hold fewer)."""
    rows = [row for path in files for row in read_rows(path) if row["duration"] <= max_seconds]
    random.Random(zlib.crc32(seed.encode())).shuffle(rows)
    out, total = [], 0.0
    for row in rows:
        if total >= hours * 3600:
            break
        row = dict(row)
        if rename:
            row["standin_for"], row["source"] = rename, rename
        if flip_use and row.get("use") != "train":
            row["standin_was_use"], row["use"] = row["use"], "train"
        out.append(row)
        total += row["duration"]
    return out


def write_rows(path: Path, rows: list[dict]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    temporary = path.with_name(path.name + ".tmp")
    temporary.write_text("".join(json.dumps(r, ensure_ascii=False) + "\n" for r in rows), encoding="utf-8")
    os.replace(temporary, path)


# ----- the plan -----

def deep_update(base: dict, extra: dict) -> dict:
    out = copy.deepcopy(base)
    for key, value in extra.items():
        out[key] = deep_update(out[key], value) if isinstance(value, dict) and isinstance(out.get(key), dict) else value
    return out


def has_nvidia() -> bool:
    try:
        return subprocess.run(["nvidia-smi", "-L"], capture_output=True, timeout=30).returncode == 0
    except (OSError, subprocess.TimeoutExpired):
        return False


def train_help() -> set[str]:
    """train.py's options; empty when --help fails."""
    done = subprocess.run([TRAIN_PY, str(CODE / "train.py"), "--help"], capture_output=True, text=True, cwd=CODE)
    return {token.strip(",[]") for token in done.stdout.split() if token.startswith("--")} if done.returncode == 0 else set()


def set_spec(spec: str) -> tuple[Path, str | None]:
    path, key = spec, None
    if not Path(spec).exists() and ":" in spec:
        path, key = spec.rsplit(":", 1)
    return Path(path), key


def set_rows(spec: str) -> list[dict]:
    path, key = set_spec(spec)
    text = path.read_text()
    if key:
        return json.loads(text)[key]
    return json.loads(text) if text.lstrip().startswith("[") else [json.loads(line) for line in text.splitlines() if line.strip()]


def subset(name: str, spec: str, per_language: int) -> str:
    """A small copy of a set for a run on the processor: the first clips of each language, or the
    shortest file of a set of pieces."""
    rows = set_rows(spec)
    if rows and "file" in rows[0]:
        lengths = {}
        for row in rows:
            lengths[row["file"]] = lengths.get(row["file"], 0) + row.get("duration_seconds", 0)
        keep = min(lengths, key=lengths.get)
        picked = [r for r in rows if r["file"] == keep]
    else:
        counts: dict[str, int] = {}
        picked = []
        for row in rows:
            language = str(row.get("language"))
            if counts.get(language, 0) < per_language:
                counts[language] = counts.get(language, 0) + 1
                picked.append(row)
    path = TRAIN_ROOT / "trials" / "subsets" / f"{name}.json"
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(picked, ensure_ascii=False, indent=1) + "\n")
    return str(path)


class Plan:
    """Everything one trial will do, worked out before anything runs."""

    def __init__(self, config: dict, key: str, scale: float, dry: bool, help_flags: set[str], nvidia: bool,
                 trial: dict | None = None):
        self.config, self.key, self.scale, self.dry = config, key, scale, dry
        self.trial = trial or trial_of(config, key)
        self.scaled = scale < 1
        self.device = "cuda" if nvidia else "cpu"
        self.name = self.trial["name"] + ("" if scale == 1 else f"-x{scale:g}")
        self.run_dir = TRAIN_ROOT / "out" / "train" / f"trial-{self.name}"
        self.mix_dir = M / "trials" / self.name
        self.problems: list[str] = []
        self.notes: list[str] = []
        self.standins: dict[str, str] = {}
        common = config["common"]
        if not nvidia and not self.scaled:
            self.problems.append("no NVIDIA card (nvidia-smi): a full-scale trial needs one. On this Mac pass --hours-scale 0.0005.")
        self.cpu = not nvidia and self.scaled
        catalog = config["sources"]

        # the batch and the steps
        probe = Path(expand(common["probe"]))
        verdict_ = json.loads(probe.read_text()).get("verdict") if probe.exists() else None
        self.batch_seconds = (config["scaled"]["batch_seconds"] if self.cpu else
                              (verdict_ or {}).get("best_batch_seconds") or common["batch_seconds_default"])
        self.batch_from = "scaled run on the processor" if self.cpu else (f"{probe} verdict" if verdict_ else "default, no probe.json verdict")
        self.steps = steps_for(self.trial["hours"], scale, self.batch_seconds)

        # the loader
        loader = deep_update(common["loader"], self.trial.get("loader", {}))
        if self.cpu:
            loader = deep_update(loader, config["scaled"]["loader"])
        loader = expand(loader)
        for key_ in ("noise_dir", "rir_dir", "voice_dir"):
            folder = loader.get("corrupt", {}).get(key_)
            if folder and not (Path(folder).is_dir() and any(Path(folder).rglob("*.wav"))):
                if self.scaled:
                    self.notes.append(f"{key_} {folder} is not here: " + ("the mix's own clips are the talkers" if key_ == "voice_dir"
                                                                      else "synthetic noise and rooms stand in"))
                    loader["corrupt"][key_] = None
                else:
                    self.problems.append(f"loader {key_}: no audio in {folder} (fetch/fetch.py get musan rirs-noises)")
        far = loader.get("corrupt", {}).get("voice_manifest")
        if far and not glob.glob(far):      # one file, or a folder of parts: data.build ami writes either as ami-sdm*
            standin = Path(expand(config["scaled"]["far_pool"]))
            if self.scaled:
                loader["corrupt"]["voice_manifest"] = str(standin) if standin.exists() else None
                self.notes.append(f"voice_manifest {far} is not here: " + (f"{standin.name} stands in as the far pool" if standin.exists()
                                                                          else "the mix's own clips are the talkers"))
            else:
                self.problems.append(f"loader voice_manifest: {far} is missing (run.py prepare T1 fetches and builds the AMI far microphone)")
        self.loader = loader
        self.max_seconds = max_seconds = min(loader["max_seconds"], self.batch_seconds)

        # the sources
        found = discover()
        names = sorted({n for g in self.trial["mix"] for n in group_sources(g, catalog)})
        self.files: dict[str, list[Path]] = {}
        self.label = None
        if "label" in self.trial:
            spec, labelling = self.trial["label"], config["labelling"]
            share, where = measured_yield(CODE / labelling["yield_files"][spec["teacher"]], labelling["rule"], labelling["default"])
            self.label = {"teacher": spec["teacher"], "source": spec["source"], "kept_hours": spec["kept_hours"] * scale,
                          "hours": spec["kept_hours"] / share * scale, "yield": share, "yield_from": where, "seed": spec.get("seed", 0),
                          "folder": TRAIN_ROOT / "labels" / f"{self.name}-{spec['teacher']}",
                          "from": Path(expand(spec["from"])) if spec.get("from") else None}
            if spec["teacher"] == "he" and not WHISPER_PY.exists() and not self.scaled:
                self.problems.append(f"{WHISPER_PY} is missing: Hebrew labelling needs `bash server/setup.sh --labels`")
        optional = set(catalog.get("optional", []))
        for name in names:
            files = found.get(name, [])
            if not files and self.label and name == self.label["source"] and self.label["from"] and self.label["from"].is_dir():
                files = sorted(self.label["from"].rglob("*.jsonl"))       # unlabelled rows, outside $M
            files = self.trial.get("files", {}).get(name, files)
            roots = {f.relative_to(M).parts[0] for f in files if f.is_relative_to(M)}
            if len(roots) > 1 and self.scaled:
                size = {root: sum(f.stat().st_size for f in files if f.relative_to(M).parts[0] == root) for root in roots}
                keep = max(size, key=size.get)
                self.notes.append(f"source {name} is in {', '.join(sorted(roots))}: this scaled run takes {keep}")
                files = [f for f in files if f.relative_to(M).parts[0] == keep]
            elif len(roots) > 1:
                self.problems.append(f"source {name} is in more than one folder of $M ({', '.join(sorted(roots))}): keep one")
                continue
            if not files and name in optional and not self.scaled:
                self.notes.append(f"source {name} is not here (it is downloaded by hand: fetch/fetch.py manual), so the "
                                  "other sources of its group take its share")
                continue
            if not files and self.scaled:
                language = language_of(name, catalog) or "other"
                pool = config["scaled"]["standins"].get(language) or config["scaled"]["standins"]["other"]
                pool = [Path(p) for p in expand(pool) if Path(expand(p)).exists()]
                if pool:
                    self.standins[name] = ", ".join(p.name for p in pool)
                    files = pool
            if not files:
                self.problems.append(f"source {name}: no manifest under {M} has rows with this source")
            self.files[name] = files
        self.stats = {n: stats(f, max_seconds) for n, f in self.files.items() if f}
        for name, entry in self.stats.items():
            if entry["test_rows"] and name not in self.standins:
                self.problems.append(f"source {name}: {entry['test_rows']} rows are marked use=test; the loader refuses them")
        hours = {n: e["hours"] for n, e in self.stats.items()}
        if self.label:
            # before labelling runs, the plan reckons with the kept hours it labels for
            hours[self.label["source"]] = self.label["kept_hours"] / scale
        self.hour_shares = hour_shares(self.trial["mix"], catalog, hours)
        self.trained_hours = {n: s * self.trial["hours"] * scale for n, s in self.hour_shares.items()}
        limits = {}
        for group in self.trial["mix"]:
            for name in group_sources(group, catalog):
                limit = group.get("max_passes", 1.0)
                limits[name] = None if limit is None or limits.get(name, 0) is None else max(limits.get(name, 0), limit)
        self.passes = {}
        for name, trained in self.trained_hours.items():
            available = (self.label["kept_hours"] if self.label and name == self.label["source"] else (self.stats.get(name) or {}).get("hours"))
            self.passes[name] = trained / available if available else None
            if available and limits.get(name) is not None and self.passes[name] > limits[name] + 1e-9:
                message = (f"source {name}: the mix draws {trained:.2f} h from {available:.2f} h, "
                           f"{self.passes[name]:.2f} passes, over its limit of {limits[name]}")
                (self.notes if self.scaled else self.problems).append(message)

        # the commands
        train = merged(common["train"], self.trial["train"])
        if self.cpu:
            train = merged(train, config["scaled"]["train"])
            if "distill" in train:
                train = merged(train, ["--freeze-encoder-below", str(config["scaled"]["distill_freeze_encoder_below"])])
            if self.trial.get("passes"):       # the combined run carries every addition at once: one block keeps it under 8 GB
                train = merged(train, ["--freeze-encoder-below", str(config["scaled"]["combined_freeze_encoder_below"])])
            warmup = int(dict(options(train))["--warmup-steps"][0])
            full_steps = steps_for(self.trial["hours"], 1.0, common["batch_seconds_default"])
            train = merged(train, ["--warmup-steps", str(max(1, round(warmup * self.steps / full_steps)))])
            self.checkpoint_every = max(1, math.ceil(self.steps / config["scaled"]["checkpoints"]))
        else:
            train = merged(train, common["gpu_train"])
            self.checkpoint_every = common["checkpoint_every"]
        self.gate_step = None
        if self.trial.get("passes"):
            # the combined run: checkpoints at even shares of a pass, and the part 3 gate at the one closest to one pass
            per_pass = self.steps / self.trial["passes"]
            self.checkpoint_every = max(1, round(per_pass / self.trial["checkpoints_per_pass"]))
            self.gate_step = max(self.checkpoint_every, round(per_pass / self.checkpoint_every) * self.checkpoint_every)
        train += ["--data-manifest", str(self.mix_dir), "--steps", str(self.steps), "--batch-seconds", f"{self.batch_seconds:g}",
                  "--checkpoint-every", str(self.checkpoint_every), "--name", self.run_dir.name]
        self.train_args = train
        if not help_flags:
            self.problems.append("train.py --help failed: run it to see why")
        for flag in sorted(flags_of(train) - help_flags if help_flags else ()):
            self.problems.append(f"train.py has no {flag}: pull the train.py that adds it (trials.json uses it)")

        # the measured sets
        self.eval_args = list(self.trial.get("eval", []))
        if "--extend-vocab" in self.eval_args and "--extend-vocab" not in eval_help():
            self.problems.append("server/eval.sh has no --extend-vocab")
        self.sets: dict[str, str] = {}
        wanted = list(dict.fromkeys(self.trial["measure"] + self.trial.get("every_checkpoint", [])))
        for name in wanted:
            entry = config["sets"][name]
            spec = expand(entry["spec"])
            path, _ = set_spec(spec)
            source = Path(expand(entry["pieces_of"])) if entry.get("pieces_of") else None
            if not path.exists() and entry.get("build") and not dry and not (source and source.exists()):
                build, unmatched = [], False
                for token in expand(entry["build"]):
                    matches = sorted(glob.glob(token)) if "*" in token else [token]
                    unmatched |= not matches
                    build += matches
                if not unmatched:
                    print(f"building {name}: {' '.join(build)}", flush=True)
                    subprocess.run([TRAIN_PY, *build], cwd=CODE)
            if not path.exists() and source and source.exists() and not dry:
                import sets as builder

                print(f"cutting {source.name} into 20 s pieces for {name}", flush=True)
                builder.pieces_of_manifest(name, source)
            if not path.exists():
                message = f"set {name}: {path} is missing" + (f" ({entry['made_by']})" if entry.get("made_by") else
                                                                   f" (built by: $TRAIN_PY {' '.join(entry['build'])})" if entry.get("build") else "")
                (self.notes if self.scaled else self.problems).append(message)
                continue
            self.sets[name] = spec
        if self.cpu and not dry:
            per = config["scaled"]["eval_clips_per_language"]
            self.sets = {n: subset(n, s, per) for n, s in self.sets.items()}
        self.ultra_name = "ultra-subset" if self.cpu else "ultra"

        # T3's checkpoints on disk
        if self.trial.get("every_checkpoint") and not self.cpu:
            needed = math.ceil(self.steps / self.checkpoint_every) * CHECKPOINT_GB + 20
            free = shutil.disk_usage(TRAIN_ROOT if TRAIN_ROOT.exists() else Path.home()).free / 1e9
            if free < needed:
                self.problems.append(f"disk: {self.steps // self.checkpoint_every} checkpoints of about {CHECKPOINT_GB} GB "
                                     f"and two resume states need about {needed:.0f} GB under {TRAIN_ROOT}; {free:.0f} GB are free")

    def describe(self) -> dict:
        return {"trial": self.key, "name": self.name, "device": self.device, "hours": self.trial["hours"], "hours_scale": self.scale,
                "trained_hours": self.trial["hours"] * self.scale, "batch_seconds": self.batch_seconds, "batch_from": self.batch_from,
                "steps": self.steps, "checkpoint_every": self.checkpoint_every, "mix_dir": str(self.mix_dir), "run_dir": str(self.run_dir),
                "sources": {n: {"hour_share": round(self.hour_shares.get(n, 0), 5), "trained_hours": round(self.trained_hours.get(n, 0), 4),
                                "hours_on_disk": round((self.stats.get(n) or {}).get("hours", 0), 4),
                                "passes": None if self.passes.get(n) is None else round(self.passes[n], 3),
                                "mean_seconds": (self.stats.get(n) or {}).get("mean_seconds"),
                                "standin": self.standins.get(n),
                                "files": len(self.files.get(n, []))} for n in sorted(self.files)},
                "label": None if not self.label else {k: str(v) for k, v in self.label.items()},
                "word_times": bool(self.trial.get("word_times")),
                "train": [TRAIN_PY, "train.py", *self.train_args], "sets": self.sets,
                "every_checkpoint": self.trial.get("every_checkpoint", []), "problems": self.problems, "notes": self.notes}


def eval_help() -> str:
    return (CODE / "server" / "eval.sh").read_text()


# ----- running -----

def run_logged(command: list[str], log: Path, cwd: Path = CODE, env: dict | None = None, stop_when=None) -> int:
    """Run a command, its output to the screen and to `log`. stop_when(), checked every 2 s, ends it early."""
    log.parent.mkdir(parents=True, exist_ok=True)
    while RELEASE_WINDOW.exists():      # a release is being built on this Mac, and its timing gate needs a quiet machine
        print(f"{time.strftime('%H:%M:%S')} {RELEASE_WINDOW} exists: waiting before the next command", flush=True)
        time.sleep(60)
    print("$ " + " ".join(str(c) for c in command), flush=True)
    with open(log, "a", encoding="utf-8") as sink:
        sink.write(f"\n$ {' '.join(str(c) for c in command)}\n")
        env = {**(env or os.environ), "PYTHONUNBUFFERED": "1"}
        process = subprocess.Popen([str(c) for c in command], cwd=cwd, env=env, stdout=subprocess.PIPE,
                                   stderr=subprocess.STDOUT, text=True, bufsize=1)
        if stop_when is not None:
            def watch():
                while process.poll() is None:
                    if stop_when():
                        process.terminate()
                        return
                    time.sleep(2)

            threading.Thread(target=watch, daemon=True).start()
        for line in process.stdout:
            sys.stdout.write(line)
            sys.stdout.flush()
            sink.write(line)
            sink.flush()
        return process.wait()


class Timer:
    def __init__(self, ledger: dict, key: str):
        self.ledger, self.key = ledger, key

    def __enter__(self):
        self.started = time.time()
        return self

    def __exit__(self, *exc):
        self.ledger[self.key] = self.ledger.get(self.key, 0.0) + time.time() - self.started


def label_step(plan: Plan, record: dict, log: Path) -> None:
    """T2 and T3: teacher labels for the hours the measured yield says will keep plan.label["kept_hours"],
    then the label rule. Russian: GigaAM-v3 twice (label_ru.py) and merge_ru.py's default rule.
    Hebrew: ivrit.ai's Whisper checked by the Hebrew Parakeet (label_he.py all)."""
    label = plan.label
    folder: Path = label["folder"]
    source = label["source"]
    record["label"] = {"teacher": label["teacher"], "yield": label["yield"], "yield_from": label["yield_from"],
                       "kept_hours_wanted": label["kept_hours"], "hours_to_label": label["hours"]}
    if plan.scaled and source in plan.standins:
        record["label"]["skipped"] = "the source is a stand-in on this Mac: its rows train with their own text"
        print(f"labelling skipped: {source} is a stand-in here", flush=True)
        return
    clips = folder / "clips.jsonl"
    have = sum(r["duration"] for r in read_rows(clips)) / 3600 if clips.exists() else 0.0
    if have < label["hours"] * 0.98:
        # the same seed gives the same order, so a larger sample keeps every clip labelled before
        write_rows(clips, sample(plan.files[source], label["hours"], f"label-{label['seed']}", plan.max_seconds))
    rows = list(read_rows(clips))
    record["label"].update(folder=str(folder), clips=len(rows), audio_hours=sum(r["duration"] for r in rows) / 3600)
    gpu = plan.device == "cuda"
    if label["teacher"] == "ru":
        backend = ["--backend", "cuda", "--batch-size", "16"] if gpu else ["--backend", "cpu"]
        commands = [[TRAIN_PY, CODE / "label" / "label_ru.py", "--manifest", clips, "--out", folder, *backend],
                    [TRAIN_PY, CODE / "label" / "merge_ru.py", "--dir", folder]]
    else:
        commands = [[WHISPER_PY, CODE / "label" / "label_he.py", "all", "--manifest", clips, "--out", folder,
                     "--backend", "cuda" if gpu else "cpu"]]
    for command in commands:
        if run_logged(command, log) != 0:
            raise RuntimeError(f"{Path(str(command[1])).name} failed: see {log}")
    kept = list(read_rows(folder / "train.jsonl"))
    kept_hours = sum(r["duration"] for r in kept) / 3600
    passes = plan.trained_hours[source] / kept_hours if kept_hours else math.inf
    record["label"].update(kept_clips=len(kept), kept_hours=kept_hours, kept_share=kept_hours / max(record["label"]["audio_hours"], 1e-9),
                           passes=passes)
    limit = max(g.get("max_passes", 1.0) or math.inf for g in plan.trial["mix"]
                if source in group_sources(g, plan.config["sources"]))
    if passes > limit and not plan.scaled:
        raise RuntimeError(f"the label rule kept {kept_hours:.1f} h, and the mix would draw {passes:.2f} passes from them, "
                           f"over its limit of {limit}: raise kept_hours in trials.json, or wait for a newer yield file")
    plan.files[source] = [folder / "train.jsonl"]
    plan.stats[source] = stats(plan.files[source], plan.max_seconds)


def word_times_step(plan: Plan, record: dict, log: Path) -> None:
    """T5: each source cut down to the hours the mix draws from it, then Ultra's word times on those rows."""
    folder = TRAIN_ROOT / "trials" / "word-times"
    # data.word_times also writes train/results/data_word_times_<folder name>.json: the trial's name
    source_dir, timed_dir = folder / f"{plan.name}-in", folder / plan.name
    share = plan.trial["word_times"] if plan.trial["word_times"] is not True else None
    rest_dir = folder / f"{plan.name}-rest"
    todo = []
    for name, files in plan.files.items():
        target = timed_dir / f"{name}.jsonl"
        if target.exists():
            continue
        standin = name in plan.standins
        if share is None:
            # a trial: the rows its mix draws, all of them timed
            rows = sample(files, plan.trained_hours[name] * 1.05, f"word-times-{name}", plan.max_seconds,
                          rename=name if standin else None, flip_use=standin)
        else:
            # the combined run: every row the mix draws trains (at full scale all of them), and a seeded share
            # of them is timed for cutting
            drawn = plan.trained_hours[name] / plan.trial.get("passes", 1.0) * 1.05 if plan.scaled else math.inf
            pool = sample(files, drawn, f"word-times-{name}", plan.max_seconds, rename=name if standin else None, flip_use=standin)
            count = max(1, round(len(pool) * share))
            rows = pool[:count]
            if pool[count:]:
                write_rows(rest_dir / f"{name}.jsonl", pool[count:])
        write_rows(source_dir / f"{name}.jsonl", rows)
        todo.append(name)
    if todo:
        if run_logged([TRAIN_PY, "-m", "data.word_times", source_dir, timed_dir, "--device", plan.device], log) != 0:
            raise RuntimeError(f"data.word_times failed: see {log}")
        shutil.rmtree(source_dir, ignore_errors=True)
    rows = {n: list(read_rows(timed_dir / f"{n}.jsonl")) for n in plan.files}
    record["word_times"] = {"sources": len(rows), "clips": sum(len(r) for r in rows.values()),
                            "audio_hours": sum(x["duration"] for r in rows.values() for x in r) / 3600,
                            "words_with_time": sum(t is not None for r in rows.values() for x in r for t in x.get("word_times") or [])}
    for name in plan.files:
        rest = rest_dir / f"{name}.jsonl"
        plan.files[name] = [timed_dir / f"{name}.jsonl"] + ([rest] if share is not None and rest.exists() else [])
    plan.timed = True


def build_mix(plan: Plan) -> dict:
    """$M/trials/<name>/: the sources' files (links, or written rows for stand-ins) and loader.json."""
    if plan.mix_dir.exists():
        shutil.rmtree(plan.mix_dir)
    max_seconds = min(plan.loader["max_seconds"], plan.batch_seconds)
    exclude = getattr(plan, "exclude", {})
    for name, files in plan.files.items():
        timed = getattr(plan, "timed", False)
        if name in plan.standins and not timed:
            rows = sample(files, max(plan.trained_hours[name] * 1.5, 0.02), f"standin-{name}", max_seconds, rename=name, flip_use=True)
            write_rows(plan.mix_dir / name / f"{name}.jsonl", [r for r in rows if r["id"] not in exclude.get(name, ())])
        elif name in exclude or len({f.parent for f in files}) > 1 and name in plan.trial.get("files", {}):
            # held-out clips left out, and the label outputs of several folders merged with each clip once
            seen, rows = set(exclude.get(name, ())), []
            for path in files:
                for row in read_rows(path):
                    if row["id"] not in seen:
                        seen.add(row["id"])
                        rows.append(row)
            write_rows(plan.mix_dir / name / f"{name}.jsonl", rows)
        else:
            for index, path in enumerate(files):
                link = plan.mix_dir / name / f"{index:05d}-{path.name}"
                link.parent.mkdir(parents=True, exist_ok=True)
                link.symlink_to(path.resolve())
        plan.stats[name] = stats(sorted((plan.mix_dir / name).iterdir()), max_seconds)
        if not plan.stats[name]["mean_seconds"]:
            raise RuntimeError(f"source {name}: no clip of {max_seconds:g} s or less, so the loader could not draw from it")
    means = {n: e["seconds_per_row"] for n, e in plan.stats.items()}
    loader = dict(plan.loader)
    loader["shares"] = {n: round(s, 8) for n, s in row_shares({n: plan.hour_shares[n] for n in means}, means).items()}
    (plan.mix_dir / "loader.json").write_text(json.dumps(loader, indent=1) + "\n")
    return loader


EVAL_SH = CODE / "server" / "eval.sh"


def measure_ultra(plan, log: Path) -> list[str]:
    """Ultra on every set it has not been measured on (part 1 measured most). Ultra writes no Hebrew,
    and no rule compares the Hebrew sets with it."""
    ultra_dir = EVAL / plan.ultra_name
    unmeasured = [n for n in plan.sets if not (ultra_dir / f"{n}.json").exists() and not plan.config["sets"][n].get("hebrew")]
    if unmeasured:
        device = ["--device", "cpu"] if plan.cpu else []
        if run_logged(["bash", EVAL_SH, "--name", plan.ultra_name, *device, *[plan.sets[n] for n in unmeasured]], log) != 0:
            raise RuntimeError(f"eval.sh on Ultra failed: see {log}")
    specials(plan, ultra_dir, [n for n in plan.sets if not plan.config["sets"][n].get("hebrew")], log)
    return unmeasured


def measure_weights(plan, weights: Path, name: str, names: list[str], log: Path, every: bool = False) -> None:
    """eval.sh on one weights file, for the sets not yet measured on it (or older than it)."""
    folder = EVAL / name
    stale = [n for n in names if not (folder / f"{n}.json").exists()
             or (not every and (folder / f"{n}.json").stat().st_mtime < weights.stat().st_mtime)]
    if stale:
        device = ["--device", "cpu"] if plan.cpu else []
        command = ["bash", EVAL_SH, "--weights", weights, "--name", name, *device, *plan.eval_args, *[plan.sets[n] for n in stale]]
        if run_logged(command, log) != 0:
            raise RuntimeError(f"eval.sh on {weights} failed: see {log}")
    specials(plan, folder, names, log)


def specials(plan, folder: Path, names: list[str], log: Path) -> None:
    """measure.py's scores for the sets score.py does not score."""
    config = plan.config
    items = [f"{config['sets'][n]['measure']}:{n}" for n in names if config["sets"][n].get("measure") in SPECIAL]
    if any(r["check"] == "punctuation" for r in plan.trial["rule"]) and "fleurs_full" in names:
        items.append("punctuation:fleurs_full")
    if items:
        command = ["uv", "run", "--quiet", "--with", "jiwer==4.0.0", "python", HERE / "measure.py", folder, *items]
        if run_logged(command, log) != 0:
            raise RuntimeError(f"measure.py failed on {folder}: see {log}")


def measure(plan, record: dict, log: Path) -> None:
    """Ultra where it is not measured, the trained weights, and every linked checkpoint."""
    record["ultra_measured_now"] = measure_ultra(plan, log)
    measure_weights(plan, plan.run_dir / "weights.pt", plan.name, [n for n in plan.trial["measure"] if n in plan.sets], log)
    every = [n for n in plan.trial.get("every_checkpoint", []) if n in plan.sets]
    for path in sorted((plan.run_dir / "trial-checkpoints").glob("step-*.pt")) if every else []:
        measure_weights(plan, path, f"{plan.name}-{path.stem}", every, log, every=True)
        path.unlink()                                  # measured: its 2.5 GB are given back
    record["checkpoints_measured"] = sorted({p.name for p in EVAL.glob(f"{plan.name}-step-*") if p.is_dir()})


def train_with_gate(plan, command: list, log: Path, record: dict) -> int:
    """The combined run: train to the checkpoint closest to one pass, stop, measure it and judge TRAINING.md's
    rule against Ultra, then go on from that checkpoint, or stop for good with the reason."""
    gate_file = plan.run_dir / "gate.json"
    if not gate_file.exists():
        state = plan.run_dir / "checkpoints" / f"step-{plan.gate_step:06d}" / "state.pt"
        if not state.exists():
            status = train_with_checkpoints(plan, command, log, stop_when=state.exists)
            if not state.exists():
                return status or 1
            print(f"\npaused at the checkpoint closest to one pass (step {plan.gate_step}): judging the part 3 rule", flush=True)
        link_checkpoints(plan)
        measure_ultra(plan, log)
        name = f"{plan.name}-step-{plan.gate_step:06d}"
        every = [n for n in plan.trial["every_checkpoint"] if n in plan.sets]
        link = plan.run_dir / "trial-checkpoints" / f"step-{plan.gate_step:06d}.pt"
        measure_weights(plan, link if link.exists() else state.with_name("weights.pt"), name, every, log, every=True)
        rule = next(r for r in plan.trial["rule"] if r["check"] == "gate")
        check = judge(rule, scores_of(EVAL / plan.ultra_name, list(plan.sets)), scores_of(EVAL / name, every))
        gate_file.write_text(json.dumps({"step": plan.gate_step, "check": check}, indent=1, default=str) + "\n")
    gate = json.loads(gate_file.read_text())
    record["gate"] = gate
    check = gate["check"]
    groups = "; ".join(f"{g['what']} {g['ultra'] * 100:.2f}% -> {g['trained'] * 100:.2f}%" for g in check.get("groups", []))
    if not check["pass"]:
        message = (f"the first pass is not better than Ultra (step {gate['step']}): {groups}; mean relative change "
                   f"{(check.get('mean_relative_change') or 0) * 100:+.1f}%"
                   + (f", worse than its tolerance on {', '.join(check['worse_than_tolerance'])}" if check.get("worse_than_tolerance") else "")
                   + ". TRAINING.md: \"We stop if the first pass is not better than Ultra.\"")
        if not plan.scaled:
            gate["stopped"] = True
            raise RuntimeError(message)
        print(f"part 3 rule: {message} At reduced scale the run goes on, so the chain is tested.", flush=True)
        gate["note"] = "mechanics only: a run at full scale would stop here"
    else:
        print(f"part 3 rule passed at step {gate['step']}: {groups}", flush=True)
    if (plan.run_dir / "summary.json").exists():
        return 0
    resume = command if "--resume" in command else command + ["--resume", str(plan.run_dir)]
    return train_with_checkpoints(plan, resume, log)


def scores_of(folder: Path, names: list[str]) -> dict:
    """{set: {"en": {wer, reference_words, errors}, "ru": ..., plus measure.py's entries}}."""
    out = {}
    for name in names:
        entry = {}
        scored = folder / f"{name}.json"
        if scored.exists():
            for model in json.loads(scored.read_text()).values():
                for language in ("en", "ru"):
                    counts = model.get(language)
                    if counts:
                        entry[language] = {"wer": counts["wer"], "reference_words": counts["reference_words"],
                                           "errors": counts["substitutions"] + counts["deletions"] + counts["insertions"]}
        for extra in sorted(folder.glob(f"{name}.*.measure.json")):
            entry.update(json.loads(extra.read_text()))
        if entry:
            out[name] = entry
    return out


def run_trial(config: dict, key: str, scale: float, dry: bool, help_flags: set[str], nvidia: bool,
              trial: dict | None = None, prepare_mix=None) -> str:
    """One trial, or the combined run when `trial` is its definition. prepare_mix(plan), when given,
    runs just before the mix is built and returns {source: ids} to leave out of it."""
    started = time.time()
    plan = Plan(config, key, scale, dry, help_flags, nvidia, trial=trial)
    described = plan.describe()
    print(json.dumps(described, indent=1, default=str), flush=True)
    if plan.problems:
        print(f"\n{plan.name}: not started, {len(plan.problems)} problems:\n  " + "\n  ".join(plan.problems), flush=True)
        return "not started"
    if dry:
        print(f"\n{plan.name}: dry run, nothing written. Measured after training with server/eval.sh"
              f"{' ' + ' '.join(plan.eval_args) if plan.eval_args else ''}: {', '.join(plan.sets)}", flush=True)
        return "dry run"

    RESULTS.mkdir(parents=True, exist_ok=True)
    log = RESULTS / f"{plan.name}.log"
    seconds: dict[str, float] = {}
    record = {"trial": key, "version_of": plan.trial.get("version_of"), "name": plan.name, "what": plan.trial["what"], "mechanics_only": plan.scaled,
              "hours_scale": scale, "device": plan.device, "standins": plan.standins, "notes": plan.notes, "log": str(log)}
    if trial is not None:
        record["definition"] = trial
        record["passed_trials"] = trial.get("passed_trials")
    try:
        if plan.label:
            with Timer(seconds, "label"):
                label_step(plan, record, log)
        if plan.trial.get("word_times"):
            with Timer(seconds, "word_times"):
                word_times_step(plan, record, log)
        if prepare_mix:
            plan.exclude = prepare_mix(plan)
            record["held_out"] = {s: len(ids) for s, ids in plan.exclude.items()}
        loader = build_mix(plan)
        record["data"] = {"mix_dir": str(plan.mix_dir), "loader": loader,
                          "sources": plan.describe()["sources"]}
        summary_path = plan.run_dir / "summary.json"
        done = summary_path.exists() and (plan.run_dir / "weights.pt").exists()
        if done and json.loads(summary_path.read_text()).get("steps") != plan.steps:
            raise RuntimeError(f"{plan.run_dir} holds a finished run of another length: move it away to train again")
        train = [TRAIN_PY, "train.py", *plan.train_args]
        if not done and sorted(plan.run_dir.glob("checkpoints/step-*/state.pt")):
            train += ["--resume", str(plan.run_dir)]
        record["train"] = {"command": " ".join(str(c) for c in train), "steps": plan.steps, "batch_seconds": plan.batch_seconds,
                           "batch_from": plan.batch_from, "checkpoint_every": plan.checkpoint_every, "gate_step": plan.gate_step}
        if not done:
            with Timer(seconds, "train"):
                status = (train_with_gate(plan, train, log, record) if plan.gate_step
                          else train_with_checkpoints(plan, train, log))
            if status != 0:
                raise RuntimeError(f"train.py exited {status}: see {log}")
        link_checkpoints(plan)
        summary = json.loads(summary_path.read_text())
        record["train"]["summary"] = {k: summary.get(k) for k in ("speed", "peak_memory_bytes", "loss_before", "loss_after",
                                                                   "train_loss_first_5", "train_loss_last_5", "weights_moved",
                                                                   "trainable_values", "data_stream", "stopped_early_low_memory",
                                                                   "stopped_early_swapping", "resumed_from")}
        with Timer(seconds, "measure"):
            measure(plan, record, log)
    except RuntimeError as error:
        record["error"] = str(error)
        print(f"\n{plan.name}: stopped: {error}", flush=True)
    return finish(config, plan, record, seconds, started)


def finish(config: dict, plan, record: dict, seconds: dict, started: float) -> str:
    """Judge the rule on what was measured, and write the result."""
    names = list(plan.sets)
    ultra = scores_of(EVAL / plan.ultra_name, names)
    trained = scores_of(EVAL / plan.name, names)
    checkpoints = []
    for folder in sorted(EVAL.glob(f"{plan.name}-step-*")):
        checkpoints.append((int(folder.name.rsplit("-", 1)[1]), scores_of(folder, plan.trial.get("every_checkpoint", []))))
    hebrew = config["hebrew_parakeet"]
    reference = hebrew.get("fleurs_he_wer_label_he") or hebrew["fleurs_he_wer_scorecard"]
    at_gate = dict(checkpoints).get(plan.gate_step) if getattr(plan, "gate_step", None) else None
    checks = [judge(rule, ultra, at_gate if rule["check"] == "gate" and at_gate is not None else trained, checkpoints,
                    reference_numbers(rule) if rule["check"] == "below_reference" else reference)
              for rule in plan.trial["rule"]]
    if "gate" in record and record["gate"].get("stopped"):
        record["verdict"] = "stopped by the part 3 rule"
    else:
        record["verdict"] = "error" if "error" in record else verdict(checks)
    record.update(rule=checks, scores={"ultra": ultra, "trained": trained,
                                       "checkpoints": [{"step": s, "sets": c} for s, c in checkpoints]},
                  seconds={k: round(v, 1) for k, v in seconds.items()}, wall_seconds=round(time.time() - started, 1))
    if plan.device == "cuda":
        price = config["common"]["price_usd_per_hour"]
        record["gpu_hours"] = {k: round(v / 3600, 3) for k, v in seconds.items()}
        record["usd"] = {k: round(v / 3600 * price, 2) for k, v in seconds.items()}
        if "word_times" in seconds:
            print(f"word times cost {seconds['word_times'] / 3600:.2f} GPU-hours, {seconds['word_times'] / 3600 * price:.2f} USD", flush=True)
    write_result(record, plan.name)
    for check in checks:
        print(f"  {'pass' if check['pass'] else 'FAIL' if check['pass'] is False else '  - '}  {check['what']}: "
              f"Ultra {fmt(check.get('ultra'))}, trained {fmt(check.get('trained'))}; {check['limit']}", flush=True)
    return record["verdict"]


def write_result(record: dict, name: str) -> str:
    record.setdefault("verdict", "error")
    out = RESULTS / f"{name}.json"
    RESULTS.mkdir(parents=True, exist_ok=True)
    out.write_text(json.dumps(record, indent=1, ensure_ascii=False, default=str) + "\n")
    print(f"\n{name}: {record['verdict'].upper()}" + (" (mechanics only)" if record.get("mechanics_only") else "") + f"  -> {out}", flush=True)
    return record["verdict"]


def fmt(value) -> str:
    if value is None:
        return "-"
    if isinstance(value, float):
        return f"{value:.4g}"
    if isinstance(value, dict):
        return "{" + ", ".join(f"{k} {fmt(v)}" for k, v in value.items()) + "}"
    if isinstance(value, list):
        return " ".join(f"{p['step']}:{p['wer']:.3f}" for p in value) if value and isinstance(value[0], dict) else str(value)
    return str(value)


def link_checkpoints(plan: Plan) -> list[Path]:
    """Each complete checkpoint's weights.pt, linked into trial-checkpoints/ before train.py deletes it."""
    if not plan.trial.get("every_checkpoint"):
        return []
    target = plan.run_dir / "trial-checkpoints"
    linked = []
    for state in sorted(plan.run_dir.glob("checkpoints/step-*/state.pt")):
        weights = state.with_name("weights.pt")
        link = target / f"{state.parent.name}.pt"
        if weights.exists() and not link.exists() and not (EVAL / f"{plan.name}-{state.parent.name}").exists():
            target.mkdir(parents=True, exist_ok=True)
            try:
                os.link(weights, link)
            except OSError:
                shutil.copy2(weights, link)
            linked.append(link)
    return linked


def train_with_checkpoints(plan: Plan, command: list, log: Path, stop_when=None) -> int:
    stop = threading.Event()

    def watch():
        while not stop.wait(15):
            link_checkpoints(plan)

    watcher = threading.Thread(target=watch, daemon=True)
    watcher.start()
    try:
        return run_logged(command, log, stop_when=stop_when)
    finally:
        stop.set()
        watcher.join()


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("command", choices=["T1", "T1a", "T1b", "T1c", "T1d", "T2", "T3", "T4", "T5", "all", "prepare", "combined", "final"],
                        help="T1 runs its versions T1a, T1b and T1c, and T1d when T1c fails its check on only_babble4")
    parser.add_argument("target", nargs="?", choices=["T1", "T2", "T3", "T4", "T5", "part2", "combined"],
                        help="prepare: the trial, part2 (all five) or combined")
    parser.add_argument("--dry-run", action="store_true", help="check and print the plan and its commands; write nothing")
    parser.add_argument("--hours-scale", type=float, default=1.0, help="train this share of the plan's hours (0.0005 on this Mac)")
    parser.add_argument("--max-gb", type=float, default=None, help="prepare: skip downloads that would pass this many new GB")
    parser.add_argument("--passed", default=None, help="combined: the trials to count as passed, such as T1b,T3; T1 alone takes "
                                                       "its best version that passed (default: their results)")
    args = parser.parse_args()
    if not 0 < args.hours_scale <= 1:
        parser.error("--hours-scale is above 0 and at most 1")
    if (args.command == "prepare") != (args.target is not None):
        parser.error("prepare takes a target (T1 to T5, part2 or combined), and only prepare does")
    config = json.loads((HERE / "trials.json").read_text())
    os.environ["PATH"] = f"{Path.home() / '.local/bin'}:{os.environ.get('PATH', '')}"   # uv, as eval.sh adds it
    if args.command == "prepare":
        import prepare

        return prepare.prepare(config, args.target, args.hours_scale, args.dry_run, args.max_gb)
    help_flags = train_help()
    nvidia = has_nvidia()
    if args.command in ("combined", "final"):
        import combined

        outcome = (combined.run_combined(config, args.hours_scale, args.dry_run, help_flags, nvidia, args.passed)
                   if args.command == "combined" else combined.run_final(config, args.hours_scale, args.dry_run, nvidia))
        return 0 if outcome in ("pass", "fail", "dry run", "stopped by the part 3 rule") else 2
    keys = [version for key in (["T1", "T2", "T3", "T4", "T5"] if args.command == "all" else [args.command])
            for version in versions_of(config, key)]
    outcomes = {}
    for key in keys:
        # a version with a condition runs with its trial only when the condition holds; named alone, it always runs
        due, why = (True, "") if key == args.command else wanted(config, key, args.hours_scale)
        if why:
            print(f"\n{key}: {'due' if due else 'not needed'}, {why}", flush=True)
        if due or args.dry_run:
            outcomes[key] = run_trial(config, key, args.hours_scale, args.dry_run, help_flags, nvidia)
        else:
            outcomes[key] = "not needed"
    if len(keys) > 1:
        print("\n" + "\n".join(f"{k}: {v}" for k, v in outcomes.items()))
    return 0 if all(v in ("pass", "fail", "dry run", "not needed") for v in outcomes.values()) else 2


if __name__ == "__main__":
    raise SystemExit(main())
