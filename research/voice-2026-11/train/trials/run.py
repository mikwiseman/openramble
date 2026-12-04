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
  6. $TRAIN_ROOT/server/trials/<name>.json: every number, each check of the rule with its margin, and
     the verdict. A check draws its clips again 2,000 times (intervals.py) and reads the range of the
     draws against its limit, as EVAL.md says: pass when the whole range is on the good side, fail
     when the whole range is on the other side, "not shown" when the limit lies inside it. A trial
     passes when every check passes, fails when any check fails, is incomplete when a number is
     missing, and is otherwise not shown. report.py prints them all.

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

import intervals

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
TRIALS = ["T1", "T2", "T2h", "T3", "T4", "T5", "T6"]     # T2h is T2's second arm: it is run and reported, and the combined run never takes it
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

def label_specs(trial: dict) -> list[dict]:
    """The sources a trial labels before it trains: `label` is one spec, or a list of them."""
    specs = trial.get("label") or []
    return [specs] if isinstance(specs, dict) else list(specs)


def group_parts(group: dict, catalog: dict) -> list[list[str]]:
    """The parts a group's share is split equally between, each split by hours inside: one part per
    language for a dict, one per source with "split": "equal", else one part of every source."""
    sources = catalog[group["sources"]] if isinstance(group["sources"], str) else group["sources"]
    if isinstance(sources, dict):
        return [list(names) for names in sources.values()]
    return [[name] for name in sources] if group.get("split") == "equal" else [list(sources)]


def group_sources(group: dict, catalog: dict) -> list[str]:
    return [name for part in group_parts(group, catalog) for name in part]


def capped(equal: float, limits: list[float | None]) -> list[float]:
    """A share split equally between parts, none over its limit: what a part cannot take goes to the others,
    equally, until every part is at its limit or has its equal part of what is left."""
    out, open_parts, left = [0.0] * len(limits), set(range(len(limits))), equal * len(limits)
    while open_parts:
        each_part = left / len(open_parts)
        over = {i for i in open_parts if limits[i] is not None and limits[i] < each_part - 1e-12}
        if not over:
            for i in open_parts:
                out[i] = each_part
            break
        for i in over:
            out[i] = limits[i]
            left -= limits[i]
        open_parts -= over
    return out


def hour_shares(mix: list[dict], catalog: dict, hours: dict, trained_hours: float | None = None) -> dict:
    """Each source's share of the trained hours. A group's share is split equally between its parts,
    and inside a part by the hours each source holds (its natural mix); a source without hours gets
    nothing. A source in two groups gets both parts. A group with `cap_passes` (the replay: a part is
    a language) gives no part more than that many passes over the hours the part holds, when
    `trained_hours` says how long the run is; what a small language cannot take goes to the others,
    and when every language is at its cap the rest of the mix takes what is left."""
    shares: dict[str, float] = {}
    for group in mix:
        parts = group_parts(group, catalog)
        held = [sum(float(hours.get(n) or 0.0) for n in part) for part in parts]
        cap = group.get("cap_passes")
        limits = [cap * h / trained_hours if cap and trained_hours and h else None for h in held]
        for part, part_share in zip(parts, capped(group["share"] / len(parts), limits)):
            weights = {n: float(hours.get(n) or 0.0) for n in part}
            total = sum(weights.values())
            for name in part:
                share = weights[name] / total if total else 1.0 / len(part)
                shares[name] = shares.get(name, 0.0) + part_share * share
    whole, asked = sum(shares.values()), sum(group["share"] for group in mix)
    return {name: value * asked / whole for name, value in shares.items()} if whole else shares     # what the caps left over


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
# EVAL.md, "How a rule reads a margin". Every check takes its numbers from the counts of each clip, which
# measure.py writes as a set's `each`. It draws the set again 2,000 times with a fixed seed
# (intervals.spread) and reads the range that holds 95% of the draws against its limit. What is drawn is
# a group: every clip of one speaker where the set names its speakers, else every reading of one sentence,
# else the clip alone (intervals.group_key; notes/evaluation-practice.md, section 1). Clips of one speaker
# fail together, so drawing clips would give a margin that is too narrow.

#
# A gain passes when the whole margin is on the good side of zero, or of the gain its rule names. A guard is
# the standard "not worse than" test: its rule names the loss we refuse, a number chosen for the product. It
# passes when the worse end of the margin is inside that loss, fails when the better end is beyond it, and is
# "not shown" in between. So a guard's set must be large enough that a model which changed nothing passes
# almost always: half the margin's width at most half the refused loss (trials/gate_margins.py computes it).
# A rule has one gain that decides (two for the crowd trial), sized so that its gate set can show it. A check
# marked `watch` is read and printed the same way and is in no rule: its set cannot show what it asks (Google's
# recordings have a handful of speakers; four voices 5 dB under need a gain the gate cannot see). What "not
# shown" leads to is written before the run, in trials.json's not_shown, and printed with every result.

DRAWS = 2000
GUARD = ("languages", "silence", "alphabet")         # the checks of the guard every stage carries (trials.json nothing_worse)


def read(low: float, high: float, limit: float, good: str = "below", strict: bool = False) -> str:
    """pass when the whole margin is on the good side of the limit, fail when the whole margin is on the other
    side, and "not shown" when the limit lies inside the margin. strict: a number at the limit is not on the good side."""
    if good == "above":
        low, high, limit = -high, -low, -limit
    if high < limit - 1e-9 or (not strict and high <= limit + 1e-9):
        return "pass"
    if low > limit + 1e-9 or (strict and low >= limit - 1e-9):
        return "fail"
    return "not shown"


def each(entry: dict | None, *columns: str, table: str | None = None) -> dict | None:
    """{language: {clip: (its group, the named counts)}} from the per-clip rows of a set: of the kind `table` names
    (measure.py's kind, such as english for the leaderboard's normalizer), else of the first kind that has every
    column. A table without groups (none named, or a result written before them) draws each clip alone."""
    for kind, rows in ((entry or {}).get("each") or {}).items():
        if (table is None or kind == table) and all(column in rows["columns"] for column in columns):
            at = [1 + rows["columns"].index(column) for column in columns]
            groups = rows.get("groups") or {}
            return {language: {row[0]: (key, tuple(row[i] for i in at))
                               for row, key in zip(clips, groups.get(language) or [f"c:{row[0]}" for row in clips])}
                    for language, clips in rows["rows"].items()}
    return None


class Strata(list):
    """What a check draws again: one list of groups per language, each group the counts of its clips added up
    over every set the check names. `clips` is how many clips they hold, and `by` what a group is."""
    clips = 0
    by = "clips"


def gather(models: list[dict], sets, languages: list[str] | None, *columns: str, table: str | None = None) -> Strata | None:
    """The clips every one of `models` wrote in the named sets, as groups per language: a group's counts are the
    first model's, then the next's. `sets` is a list of names, or {name: its languages}; with no languages named,
    every language of each set. None when a set, or a named language of it, is missing from a model."""
    sets = sets if isinstance(sets, dict) else {name: languages for name in sets}
    found: dict[str, dict[str, tuple]] = {}
    out = Strata()
    for name, wanted in sets.items():
        tables = [each(scores.get(name), *columns, table=table) for scores in models]
        if not all(tables):
            return None
        for language in wanted or sorted(tables[0]):
            shared = [clip for clip in tables[0].get(language, {}) if all(clip in table.get(language, {}) for table in tables[1:])]
            if not shared:
                return None
            groups = found.setdefault(language, {})
            for clip in shared:
                key = tables[0][language][clip][0]
                counts = sum((table[language][clip][1] for table in tables), ())
                groups[key] = tuple(a + b for a, b in zip(groups[key], counts)) if key in groups else counts
            out.clips += len(shared)
    order = languages or sorted(found)
    out.extend(list(found[language].values()) for language in order if language in found)
    out.by = intervals.kind_of([key for groups in found.values() for key in groups]) if found else "clips"
    return out if out else None


def alone(scores: dict, sets, languages: list[str] | None, *columns: str, table: str | None = None) -> Strata | None:
    return gather([scores], sets, languages, *columns, table=table)


def paired(ultra: dict, trained: dict, sets, languages: list[str] | None, *columns: str, table: str | None = None) -> Strata | None:
    """Two models on the same clips: Ultra's counts, then the trained model's."""
    return gather([ultra, trained], sets, languages, *columns, table=table)


def sums_of(strata: list[list[tuple]]) -> list[tuple]:
    return [tuple(sum(column) for column in zip(*rows)) for rows in strata]


def total(sums: list[tuple]) -> list[float]:
    return [sum(column) for column in zip(*sums)]


def share(part: float, whole: float, scale: float = 1.0) -> float | None:
    return scale * part / whole if whole else None


def gap_points(sums: list[tuple]) -> float | None:
    """Word errors of the trained model minus Ultra's, in points, over every list pooled."""
    ultra_errors, ultra_words, errors, words = total(sums)
    return (errors / words - ultra_errors / ultra_words) * 100 if words and ultra_words else None


def f1(hit: float, extra: float, missed: float) -> float | None:
    return 2 * hit / (2 * hit + extra + missed) if hit + extra + missed else None


def part(what: str, strata: list[list[tuple]], statistic, limit: float, unit: str, good: str = "below",
         strict: bool = False, fails_only: bool = False) -> dict:
    """One number of a check, with its margin and how the margin reads against the limit. fails_only: the number
    counts for its check only when it fails (one language beside all of them pooled)."""
    value, margin = intervals.spread(strata, statistic, DRAWS)
    out = {"what": what, "value": value, "margin": None, "limit": limit, "unit": unit, "good": good, "verdict": "incomplete",
           "groups": sum(len(rows) for rows in strata), "by": getattr(strata, "by", "clips"), "clips": getattr(strata, "clips", None)}
    if fails_only:
        out["fails_only"] = True
    if value is not None and margin is not None:
        out.update(margin=list(margin), verdict=read(margin[0], margin[1], limit, good, strict))
    return out


def missing(what: str, limit: float, unit: str, fails_only: bool = False) -> dict:
    """A number that was not measured."""
    return {"what": what, "value": None, "margin": None, "limit": limit, "unit": unit, "good": "below", "verdict": "incomplete",
            **({"fails_only": True} if fails_only else {})}


def settle(out: dict, parts: list[dict], verdict: str | None = None) -> dict:
    """The check's verdict from its parts: fail when one fails; else incomplete when a number is missing; else
    not shown when one is not shown; else pass. A number marked fails_only counts when it fails."""
    found = [p["verdict"] for p in parts if not p.get("fails_only") or p["verdict"] == "fail"]
    if verdict is None:
        verdict = ("fail" if "fail" in found else "incomplete" if "incomplete" in found or not parts
                   else "not shown" if "not shown" in found else "pass")
    out.update(parts=parts, verdict=verdict, **{"pass": {"pass": True, "fail": False}.get(verdict)})
    return out


def judge(rule: dict, ultra: dict, trained: dict, checkpoints: list | None = None, reference=None) -> dict:
    """One check of a trial's rule: its numbers, each with a margin, and the verdict: pass, fail, not shown,
    or incomplete when a number is missing. `pass` is True, False, or None for the last two."""
    kind = rule["check"]
    out = {"check": kind, "kind": rule.get("kind"), "what": rule["what"], "pass": None, "verdict": "incomplete", "parts": []}
    if rule.get("watch"):
        out["watch"] = True                                  # reported, and in no rule
    if rule.get("decides"):
        out["decides"] = True                                # the gain the model is judged by
    if kind == "delta":
        languages = rule.get("languages") or ([rule["language"]] if "language" in rule else None)    # several languages, and several sets, are pooled
        strata = paired(ultra, trained, rule.get("sets") or [rule["set"]], languages, "errors", "words", table=rule.get("table"))
        out["limit"] = f"trained <= Ultra + {rule['max_points']:g} points, the loss we refuse"
        if strata:
            ultra_errors, ultra_words, errors, words = total(sums_of(strata))
            out.update(ultra=ultra_errors / ultra_words, trained=errors / words, difference_points=gap_points(sums_of(strata)))
            settle(out, [part("trained minus Ultra", strata, gap_points, rule["max_points"], "points")])
    elif kind == "gap":
        # The share top/bottom of the trained model minus Ultra's, on the same clips: a gain when the rule asks for it to
        # be shown on the good side of its limit (zero, or the gain it names), a guard when the limit is the loss we refuse.
        # With per_language, each language is a number of its own.
        scale, unit, good = rule.get("scale", 100.0), rule.get("unit", "points"), rule.get("good", "below")
        limit, strict = rule.get("limit", 0.0), rule.get("strict", rule.get("kind") == "gain")
        side = "under" if good == "below" else "over"
        out["limit"] = (f"{rule['top']} per {rule['bottom']}: trained {side} Ultra" + (f" by {abs(limit):g} {unit} or more" if strict and limit else "")
                        if rule.get("kind") == "gain" else
                        f"{rule['top']} per {rule['bottom']}: trained not {'over' if good == 'below' else 'under'} Ultra by more than {abs(limit):g} {unit}, the loss we refuse")

        def more(sums):
            ultra_top, ultra_bottom, top, bottom = total(sums)
            return scale * (top / bottom - ultra_top / ultra_bottom) if bottom and ultra_bottom else None
        whole = paired(ultra, trained, rule["sets"], rule.get("languages"), rule["top"], rule["bottom"], table=rule.get("table"))
        if whole:
            names = (rule.get("languages") or sorted({language for name in rule["sets"]
                                                       for language in each(ultra.get(name), rule["top"], rule["bottom"], table=rule.get("table")) or {}})
                     ) if rule.get("per_language") else [None]
            found = {language: paired(ultra, trained, rule["sets"], [language] if language else rule.get("languages"),
                                      rule["top"], rule["bottom"], table=rule.get("table")) for language in names}
            if all(found.values()):
                sums = {language: total(sums_of(strata)) for language, strata in found.items()}
                shares = [{language or "all": scale * s[at] / s[at + 1] for language, s in sums.items()} for at in (0, 2)]
                out.update(ultra=shares[0] if rule.get("per_language") else shares[0]["all"], trained=shares[1] if rule.get("per_language") else shares[1]["all"])
                settle(out, [part(f"{language + ' ' if language else ''}trained minus Ultra", strata, more, limit, unit, good=good, strict=strict)
                             for language, strata in found.items()])
    elif kind == "pooled_ratio":
        strata = paired(ultra, trained, rule["sets"], rule["languages"], "errors", "words", table=rule.get("table"))
        strict = bool(rule.get("strict")) and rule["max_ratio"] == 1.0
        out["limit"] = "trained < Ultra" if strict else f"trained <= {rule['max_ratio']} x Ultra"

        def ratio(sums):
            ultra_errors, ultra_words, errors, words = total(sums)
            return (errors / words) / (ultra_errors / ultra_words) if ultra_errors and ultra_words and words else None
        if strata:
            ultra_errors, ultra_words, errors, words = total(sums_of(strata))
            out.update(ultra=ultra_errors / ultra_words, trained=errors / words, ratio=ratio(sums_of(strata)))
            settle(out, [part("trained over Ultra", strata, ratio, rule["max_ratio"], "x", strict=strict)])
    elif kind == "crowd_limits":
        # a voice in the speaker's pauses: in every language, and on every named set, the share of takes with over a
        # quarter of the words wrong, and the other person's words written per 100 of the speaker's, are shown under
        # limits measured for a rival. This is the goal's own number: a trial carries it as a target.
        limits = reference or {"max_bad_takes": rule["max_bad_takes"], "max_intruded": rule["max_intruded"], "from": "trials.json"}
        columns, names = ("bad", "clip", "background_words", "words"), rule.get("sets") or [rule["set"]]

        def measured(scores):
            found = {(name, language): alone(scores, [name], [language], *columns) for name in names
                     for language in sorted(each(scores.get(name), *columns) or {})}
            sums = {key: total(sums_of(strata)) for key, strata in found.items() if strata}
            return {(language if len(names) == 1 else f"{name} {language}"): {"bad_takes": s[0] / s[1], "intruded": share(s[2], s[3], 100.0)}
                    for (name, language), s in sums.items()} or None
        out["limit"] = (f"every language at most {limits['max_bad_takes'] * 100:g}% bad takes and {limits['max_intruded']:g} "
                        f"of the other person's words per 100 ({limits['from']})")
        out["ultra"] = measured(ultra)
        mine = {(name, language): alone(trained, [name], [language], *columns) for name in names for language in rule["languages"]}
        if all(mine.values()):
            out["trained"] = measured(trained)
            parts = []
            for (name, language), strata in mine.items():
                label = language if len(names) == 1 else f"{name} {language}"
                parts.append(part(f"{label} bad takes", strata, lambda s: share(s[0][0], s[0][1], 100.0), limits["max_bad_takes"] * 100, "%"))
                parts.append(part(f"{label} other person's words per 100", strata, lambda s: share(s[0][2], s[0][3], 100.0),
                                  limits["max_intruded"], "per 100"))
            settle(out, parts)
    elif kind == "words_per_minute":
        # words written while only other people talk, in every language
        def by_language(scores, *columns):
            return {language: alone(scores, [rule["set"]], [language], *columns) for language in sorted(each(scores.get(rule["set"]), *columns) or {})}

        def rates(scores):
            return {language: share(*total(sums_of(strata)), 60.0) for language, strata in by_language(scores, "written", "seconds").items()} or None
        out["limit"] = f"every language under {rule['below']:g} words a minute"
        out["ultra"] = rates(ultra)
        mine = by_language(trained, "written", "seconds")
        if mine:
            out["trained"] = rates(trained)
            settle(out, [part(f"{language} words a minute", strata, lambda s: share(s[0][0], s[0][1], 60.0),
                              rule["below"], "a minute", strict=True) for language, strata in mine.items()])
    elif kind == "below_reference":
        # word errors under fixed numbers measured for other models: reference is ({language: number}, where from)
        numbers, source = reference or ({}, None)

        def by_language(scores):
            return {language: alone(scores, [rule["set"]], [language], "errors", "words") for language in numbers}

        def rates(scores):
            return {language: share(*total(sums_of(strata))) for language, strata in by_language(scores).items() if strata}
        out["limit"] = "every language below " + ", ".join(f"{language} {number * 100:.2f}%" for language, number in numbers.items()) + f" ({source})"
        out["ultra"] = rates(ultra) or None
        out["reference"] = numbers
        mine = by_language(trained)
        if numbers and all(mine.values()):
            out["trained"] = rates(trained)
            settle(out, [part(f"{language} word errors", mine[language], lambda s: share(s[0][0], s[0][1], 100.0),
                              numbers[language] * 100, "%", strict=True) for language in numbers])
    elif kind == "kept":
        def by_language(scores):
            return {language: alone(scores, [rule["set"]], [language], "found", "total") for language in sorted(each(scores.get(rule["set"]), "found", "total") or {})}

        def shares(scores):
            return {language: share(*total(sums_of(strata))) for language, strata in by_language(scores).items()} or None
        out["limit"] = f"every language >= {rule['min_kept']} of its words kept"
        out["ultra"] = shares(ultra)
        mine = by_language(trained)
        if mine:
            out["trained"] = shares(trained)
            settle(out, [part(f"{language} words kept", strata, lambda s: share(s[0][0], s[0][1], 100.0),
                              rule["min_kept"] * 100, "%", good="above") for language, strata in mine.items()])
    elif kind == "edges":
        strata = paired(ultra, trained, [rule["set"]], None, "lost")
        out["limit"] = f"words lost at the cut ends <= {rule['max_ratio']} x Ultra's"
        if strata:
            lost_by_ultra, lost = total(sums_of(strata))
            out.update(ultra=lost_by_ultra, trained=lost)
            settle(out, [part("trained over Ultra", strata, lambda s: share(total(s)[1], total(s)[0]), rule["max_ratio"], "x")])
    elif kind == "pieces":
        # a clip here is a file: its pieces joined. The short pieces and the long ones are of the same files.
        def files(scores):
            short, long = (each(scores.get(rule[key]), "errors", "words") or {} for key in ("short", "long"))
            rows = Strata([[short[rule["language"]][name][1] + long[rule["language"]][name][1] for name in short.get(rule["language"], {})
                            if name in long.get(rule["language"], {})]])
            rows.clips, rows.by = len(rows[0]), "files"
            return rows if rows[0] else None

        def penalty(sums):
            short_errors, short_words, long_errors, long_words = total(sums)
            return (short_errors / short_words - long_errors / long_words) * 100 if short_words and long_words else None
        theirs, mine = files(ultra), files(trained)
        out["limit"] = f"trained penalty <= {rule['max_points']} points"
        out["ultra"] = penalty(sums_of(theirs)) if theirs else None
        if mine:
            out["trained"] = penalty(sums_of(mine))
            settle(out, [part(f"penalty over {len(mine[0])} files", mine, penalty, rule["max_points"], "points")])
    elif kind == "punctuation":
        drop = rule.get("max_drop_points", 0.0)
        strata = paired(ultra, trained, rule.get("sets") or [rule["set"]], [rule["language"]], "p_tp", "p_fp", "p_fn", "c_tp", "c_fp", "c_fn")
        out["limit"] = f"punctuation F1 and capitals F1 each at most {drop:g} points under Ultra's, the loss we refuse"

        def fall(at):
            def gap(sums):
                s = total(sums)
                before, after = f1(*s[at:at + 3]), f1(*s[6 + at:9 + at])
                return (after - before) * 100 if before is not None and after is not None else None
            return gap
        if strata:
            s = total(sums_of(strata))
            out.update(ultra={"punctuation_f1": f1(*s[0:3]), "capitals_f1": f1(*s[3:6])},
                       trained={"punctuation_f1": f1(*s[6:9]), "capitals_f1": f1(*s[9:12])})
            settle(out, [part("punctuation F1, trained minus Ultra", strata, fall(0), -drop, "points", good="above"),
                         part("capitals F1, trained minus Ultra", strata, fall(3), -drop, "points", good="above")])
    elif kind == "falling":
        # the clips every checkpoint wrote, with each checkpoint's counts side by side, so one draw moves the whole curve
        steps = [step for step, _ in checkpoints or []]
        names = [name for name in rule["sets"] if checkpoints and all(name in scores for _, scores in checkpoints)]
        strata = gather([scores for _, scores in checkpoints or []], names, ["he"], "errors", "words") if names else None

        def curve(sums):
            s = total(sums)
            return [s[2 * i] / s[2 * i + 1] for i in range(len(steps))] if all(s[1::2]) else None

        def slope(sums):
            rates = curve(sums)
            if rates is None:
                return None
            mean_x, mean_y = sum(steps) / len(steps), sum(rates) / len(rates)
            return sum((x - mean_x) * (y - mean_y) for x, y in zip(steps, rates)) / sum((x - mean_x) ** 2 for x in steps) * 1000 * 100

        def end(sums):
            rates = curve(sums)
            return (rates[-1] - rates[0]) * 100 if rates else None
        out["limit"] = "least-squares slope over the checkpoints below 0, and the last checkpoint below the first"
        if strata:
            out["trained"] = [{"step": step, "wer": value} for step, value in zip(steps, curve(sums_of(strata)) or [])]
        if len(steps) >= 2 and strata and out["trained"]:
            out["slope_per_1000_steps"] = slope(sums_of(strata)) / 100
            settle(out, [part("slope per 1,000 steps", strata, slope, 0.0, "points", strict=True),
                         part("last checkpoint minus the first", strata, end, 0.0, "points", strict=True)])
    elif kind == "hebrew_reference":
        strata = alone(trained, [rule["set"]], ["he"], "errors", "words")
        theirs = alone(ultra, [rule["set"]], ["he"], "errors", "words")
        out["limit"] = f"trained <= {rule['max_ratio']} x the separate Hebrew Parakeet ({reference})"
        out["ultra"] = share(*sums_of(theirs)[0]) if theirs else None
        if strata and reference:
            out.update(trained=share(*sums_of(strata)[0]), reference=reference)
            settle(out, [part("trained over the Hebrew model", strata, lambda s: share(s[0][0], s[0][1], 1 / reference), rule["max_ratio"], "x")])
    elif kind == "gate":
        out["limit"] = ("shown better than Ultra on average (the whole margin of the mean relative change below 0), and no group "
                        "shown worse than Ultra by more than its tolerance in points")
        strata, spans, own = Strata(), [], []
        for group in rule["groups"]:
            rows = paired(ultra, trained, group["sets"], group["languages"], "errors", "words")
            if not rows:
                return out
            spans.append((len(strata), len(strata) + len(rows)))
            own.append(rows)
            strata += rows
            strata.clips += rows.clips
        strata.by = own[0].by if len({rows.by for rows in own}) == 1 else "groups"

        def mean(sums):
            changes = []
            for first, last in spans:
                ultra_errors, ultra_words, errors, words = total(sums[first:last])
                if not ultra_errors or not words:
                    return None
                changes.append((errors / words) / (ultra_errors / ultra_words) - 1)
            return sum(changes) / len(changes) * 100
        parts = [part("mean relative change", strata, mean, 0.0, "%", strict=True)]
        rows = []
        for group, mine in zip(rule["groups"], own):
            ultra_errors, ultra_words, errors, words = total(sums_of(mine))
            guard = part(group["what"], mine, gap_points, group["max_points"], "points")
            parts.append(guard)
            rows.append({"what": group["what"], "ultra": ultra_errors / ultra_words, "trained": errors / words,
                         "difference_points": guard["value"], "relative_change": (errors / words) / (ultra_errors / ultra_words) - 1 if ultra_errors else 0.0,
                         "max_points": group["max_points"], "margin": guard["margin"], "verdict": guard["verdict"]})
        worse = [r["what"] for r in rows if r["verdict"] == "fail"]
        change = parts[0]["value"] / 100 if parts[0]["value"] is not None else None
        out.update(groups=rows, mean_relative_change=change, worse_than_tolerance=worse, ultra=None, trained=change)
        # EVAL.md, stage 3: shown better than the starting model, and no guard shown worse
        settle(out, parts, "fail" if worse or parts[0]["verdict"] == "fail" else parts[0]["verdict"])
    elif kind == "languages":
        # nothing gets worse: the other languages pooled must hold, and each language alone is watched for a shown loss.
        # A language may have several sets (FLEURS validation, and a set from another source); each is a number.
        out["limit"] = (f"all of them pooled: trained <= Ultra + {rule['max_points']:g} points; each language alone is not shown "
                        f"worse by more than {rule['max_points_each']:g} points")
        sets = {language: [names] if isinstance(names, str) else list(names) for language, names in rule["sets"].items()}
        here = {language: [name for name in names if name in ultra and name in trained] for language, names in sets.items()}
        pooled = paired(ultra, trained, [name for names in here.values() for name in names], None, "errors", "words")
        parts = [part("all languages pooled", pooled, gap_points, rule["max_points"], "points") if pooled and all(here.values())
                 else missing("all languages pooled", rule["max_points"], "points")]
        for language, names in sets.items():
            for name in names:
                strata = paired(ultra, trained, [name], None, "errors", "words")
                label = language if len(names) == 1 else f"{language}, {name}"
                parts.append(part(label, strata, gap_points, rule["max_points_each"], "points", fails_only=True) if strata
                             else missing(label, rule["max_points_each"], "points", fails_only=True))
        settle(out, parts)
        out["trained"] = {"shown worse": [p["what"] for p in parts if p["verdict"] == "fail"],
                          "not measured": [p["what"] for p in parts[1:] if p["verdict"] == "incomplete"]}
    elif kind == "silence":
        # nothing gets worse: the words written where nobody speaks to the microphone, set by set
        out["limit"] = f"no set over Ultra by more than {rule['max_more']:g} words a minute, the loss we refuse"

        def more(sums):
            ultra_words, ultra_seconds, written, seconds = total(sums)
            return 60.0 * (written / seconds - ultra_words / ultra_seconds) if seconds and ultra_seconds else None
        parts, rates = [], {"ultra": {}, "trained": {}}
        for name in rule["sets"]:
            strata = paired(ultra, trained, [name], None, "written", "seconds")
            if not strata:
                parts.append(missing(name, rule["max_more"], "a minute"))
                continue
            ultra_words, ultra_seconds, written, seconds = total(sums_of(strata))
            rates["ultra"][name], rates["trained"][name] = 60.0 * ultra_words / ultra_seconds, 60.0 * written / seconds
            parts.append(part(name, strata, more, rule["max_more"], "a minute"))
        out.update(rates)
        settle(out, parts)
    elif kind == "alphabet":
        # nothing gets worse: the share of English and Russian clips written mostly in the other alphabet
        strata = paired(ultra, trained, rule["sets"], None, "wrong_script", "clip")
        out["limit"] = f"trained not over Ultra by more than {rule['max_points']:g} points of the clips, the loss we refuse"

        def more(sums):
            ultra_wrong, ultra_clips, wrong, clips = total(sums)
            return 100.0 * (wrong / clips - ultra_wrong / ultra_clips) if clips and ultra_clips else None
        if strata:
            ultra_wrong, ultra_clips, wrong, clips = total(sums_of(strata))
            out.update(ultra=ultra_wrong / ultra_clips, trained=wrong / clips)
            settle(out, [part("clips in the wrong alphabet, trained minus Ultra", strata, more, rule["max_points"], "points")])
    else:
        raise ValueError(f"unknown check {kind}")
    return out


def verdict(checks: list[dict]) -> str:
    """A trial passes when every check of its rule passes and fails when any fails. A missing number leaves it
    incomplete; otherwise a check that is not shown leaves the trial not shown. Watched checks are in no rule."""
    found = [c.get("verdict") or {True: "pass", False: "fail"}.get(c.get("pass"), "incomplete") for c in checks]
    found = [mark for mark, c in zip(found, checks) if not c.get("watch")]                        # a watched check is in no rule
    for mark in ("fail", "incomplete", "not shown"):
        if mark in found:
            return mark
    return "pass"


def sign_test(only_first: int, only_second: int) -> float:
    """The exact two-sided sign test: how often a fair coin gives a split at least this uneven."""
    n, k = only_first + only_second, min(only_first, only_second)
    return min(1.0, 2 * sum(math.comb(n, i) for i in range(k + 1)) / 2 ** n) if n else 1.0


def set_margins(ultra: dict, trained: dict) -> dict:
    """For every set both models were scored on by word errors, per language: Ultra's and the trained model's
    errors, the gap in points, its margin and the groups it was drawn from; and the share of clips with no error
    at all, with its margin, the clips only one of the two got clean, and the exact sign test on those. A clean
    clip is a draft that needs no edit, which is what the dictation line counts. report.py prints them, and sets
    the runs of one mix side by side."""
    out = {}
    for name in ultra:
        for language in sorted(each(ultra.get(name), "errors", "words") or {}):
            strata = paired(ultra, trained, [name], [language], "errors", "words")
            if not strata or not all(total(sums_of(strata))[1::2]):
                continue
            ultra_errors, ultra_words, errors, words = total(sums_of(strata))
            value, margin = intervals.spread(strata, gap_points, DRAWS)
            entry = out.setdefault(name, {})[language] = {
                "clips": strata.clips, "groups": len(strata[0]), "by": strata.by, "ultra": ultra_errors / ultra_words,
                "trained": errors / words, "gap_points": value, "margin": list(margin) if margin else None}
            clean = paired(ultra, trained, [name], [language], "clean", "clip")
            if clean:
                first, second = (each(scores.get(name), "clean", "clip")[language] for scores in (ultra, trained))
                only_ultra = sum(first[clip][1][0] > second[clip][1][0] for clip in first if clip in second)
                only_trained = sum(first[clip][1][0] < second[clip][1][0] for clip in first if clip in second)
                ultra_clean, clips, trained_clean, _ = total(sums_of(clean))
                value, margin = intervals.spread(clean, lambda s: 100.0 * (s[0][2] / s[0][3] - s[0][0] / s[0][1]), DRAWS)
                entry["clean"] = {"ultra": ultra_clean / clips, "trained": trained_clean / clips, "gap_points": value,
                                  "margin": list(margin) if margin else None, "only_ultra": only_ultra, "only_trained": only_trained,
                                  "sign_test": sign_test(only_ultra, only_trained)}
    return out


def crowd_reference(rule: dict) -> dict | None:
    """The limits of a crowd_limits check from the rule's file (boards/results/crowd-gate.json, laid out as
    crowd.json is): the worst of the rule's models over the rule's conditions and languages. None while the
    file is not written, and then the rule's own numbers hold."""
    path = Path(expand(rule["file"])) if rule.get("file") else None
    if not path or not path.exists():
        return None
    board = json.loads(path.read_text())
    rows = [((board.get(model) or {}).get(condition) or {}).get(language) or {} for model in rule["models"]
            for condition in rule["conditions"] for language in rule["languages"]]
    bad, behind = [r["bad_takes"] for r in rows if "bad_takes" in r], [r["intruded"] for r in rows if "intruded" in r]
    if not bad or not behind:
        return None
    return {"max_bad_takes": max(bad), "max_intruded": max(behind),
            "from": f"the worst of {' and '.join(rule['models'])} on {', '.join(rule['conditions'])} in {path.name}"}


def reference_numbers(rule: dict) -> tuple[dict, str]:
    """The fixed numbers a below_reference check compares with: for each language the lowest word error
    rate of the rule's models on the rule's condition (its set, when no condition is named) in its file
    (boards/results/crowd-gate.json), or, while that file is not written, the rule's own constants, whose source it names."""
    path = Path(expand(rule["file"]))
    if not path.exists():
        return dict(rule["otherwise"]), f"{rule['otherwise_from']}; {path.name} is not written yet"
    board = json.loads(path.read_text())
    numbers = {}
    for language in rule["languages"]:
        found = [((board.get(model) or {}).get(rule.get("condition", rule["set"])) or {}).get(language, {}).get("wer") for model in rule["models"]]
        found = [value for value in found if value is not None]
        if found:
            numbers[language] = min(found)
    return numbers, f"the lower of {' and '.join(rule['models'])} in {path.name}"


# ----- the guard every stage carries -----

def rule_sets(rule: dict) -> list[str]:
    """Every set a check reads."""
    sets = rule.get("sets", [])
    if rule.get("check") == "languages":
        sets = [name for names in sets.values() for name in ([names] if isinstance(names, str) else names)]
    return [rule[key] for key in ("set", "short", "long") if key in rule] + list(sets)


def with_guard(config: dict, trial: dict) -> dict:
    """The trial with trials.json's nothing_worse added: its sets measured (at every checkpoint too, in the
    combined run) and its checks at the end of the rule. EVAL.md: nothing gets worse is a gate."""
    guard = config.get("nothing_worse")
    if not guard or trial.get("guarded"):
        return trial
    sets = [name for rule in guard["rule"] for name in rule_sets(rule)]
    out = {**trial, "measure": list(dict.fromkeys(trial["measure"] + sets)), "rule": trial["rule"] + guard["rule"], "guarded": True}
    if trial.get("passes"):
        out["every_checkpoint"] = list(dict.fromkeys(trial["every_checkpoint"] + sets))
    return out


# ----- versions of a trial -----

def versions_of(config: dict, key: str) -> list[str]:
    """The runs a trial stands for: its versions, or itself."""
    return list(config["trials"].get(key, {}).get("versions", {})) or [key]


def trial_of(config: dict, key: str) -> dict:
    """A trial's definition. A version (T1b) is its trial with the version's own keys laid over it,
    or over the version it names as `base`."""
    if key in config["trials"]:
        trial = config["trials"][key]
        if "base" in trial:        # an arm: another trial with this one's own keys laid over it
            return deep_update(trial_of(config, trial["base"]), {k: v for k, v in trial.items() if k != "base"})
        return trial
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


def spec_of(entry: dict) -> str:
    """Where a set is: its `spec`, or, for a set named by its `manifest`, the file of that name under $M or under
    $TRAIN_ROOT/unlabelled (a builder writes <source>.jsonl wherever it is pointed). Until it is built, the place
    under $M/gate where it is looked for."""
    if "spec" in entry:
        return expand(entry["spec"])
    found = sorted(p for p in M.rglob(f"{entry['manifest']}.jsonl") if p.relative_to(M).parts[0] != "trials") if M.exists() else []
    aside = TRAIN_ROOT / "unlabelled"        # prepare builds AMI there, and its validation part lands beside the training part
    found += sorted(aside.rglob(f"{entry['manifest']}.jsonl")) if aside.exists() else []
    return str(found[0] if found else M / "gate" / f"{entry['manifest']}.jsonl")


def standin_spec(config: dict, name: str, spec: str) -> str | None:
    """For a run at reduced scale: another set to measure in place of one that is not on this machine, from
    trials.json's scaled.set_standins (the first prefix the set's name starts with). {key} is the set's own key."""
    for prefix, template in config["scaled"]["set_standins"]["by_prefix"]:
        if name.startswith(prefix):
            standin = expand(template).replace("{key}", set_spec(spec)[1] or "")
            path, key = set_spec(standin)
            return standin if path.exists() and (not key or key in json.loads(path.read_text())) else None
    return None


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
        self.trial = with_guard(config, trial or trial_of(config, key))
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
        self.labels: dict[str, dict] = {}                     # by source: a trial labels one source, or several
        specs, labelling = label_specs(self.trial), config["labelling"]
        for spec in specs:
            share, where = measured_yield(CODE / labelling["yield_files"][spec["teacher"]], labelling["rule"], labelling["default"])
            folder = f"{self.name}-{spec['teacher']}" + (f"-{spec['source']}" if len(specs) > 1 else "")
            self.labels[spec["source"]] = {"teacher": spec["teacher"], "source": spec["source"], "kept_hours": spec["kept_hours"] * scale,
                                           "hours": spec["kept_hours"] / share * scale, "yield": share, "yield_from": where,
                                           "seed": spec.get("seed", 0), "folder": TRAIN_ROOT / "labels" / folder,
                                           "from": Path(expand(spec["from"])) if spec.get("from") else None}
            if spec["teacher"] == "he" and not WHISPER_PY.exists() and not self.scaled:
                self.problems.append(f"{WHISPER_PY} is missing: Hebrew labelling needs `bash server/setup.sh --labels`")
        optional = set(catalog.get("optional", []))
        for name in names:
            files = found.get(name, [])
            unlabelled = (self.labels.get(name) or {}).get("from")
            if not files and unlabelled and unlabelled.is_dir():
                files = sorted(unlabelled.rglob("*.jsonl"))       # unlabelled rows, outside $M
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
        for label in self.labels.values():
            # before labelling runs, the plan reckons with the kept hours it labels for
            hours[label["source"]] = label["kept_hours"] / scale
        self.hour_shares = hour_shares(self.trial["mix"], catalog, hours, self.trial["hours"] * scale)
        self.trained_hours = {n: s * self.trial["hours"] * scale for n, s in self.hour_shares.items()}
        limits = {}
        for group in self.trial["mix"]:
            for name in group_sources(group, catalog):
                limit = group.get("max_passes", 1.0)
                limits[name] = None if limit is None or limits.get(name, 0) is None else max(limits.get(name, 0), limit)
        self.passes = {}
        for name, trained in self.trained_hours.items():
            available = self.labels[name]["kept_hours"] if name in self.labels else (self.stats.get(name) or {}).get("hours")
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
            if self.scaled:
                # mechanics only, on the card, with the card's own settings: the warm-up and the checkpoints shrink
                # with the steps, so a short run still warms up and still writes the checkpoints its rule reads
                warmup = int(dict(options(train))["--warmup-steps"][0])
                train = merged(train, ["--warmup-steps", str(max(1, round(warmup * scale)))])
                self.checkpoint_every = max(1, math.ceil(self.steps / config["scaled"]["checkpoints"]))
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
        for name in sorted({n for rule in self.trial["rule"] for n in rule_sets(rule)} | set(self.trial.get("every_checkpoint", []))):
            if config["sets"].get(name, {}).get("test"):
                self.problems.append(f"set {name} is a test set, and a rule or a checkpoint reads it: test sets are measured once, at `final`")
        self.eval_args = list(self.trial.get("eval", []))
        if "--extend-vocab" in self.eval_args and "--extend-vocab" not in eval_help():
            self.problems.append("server/eval.sh has no --extend-vocab")
        self.sets: dict[str, str] = {}
        wanted = list(dict.fromkeys(self.trial["measure"] + self.trial.get("every_checkpoint", [])))
        for name in wanted:
            entry = config["sets"][name]
            spec = spec_of(entry)
            path, _ = set_spec(spec)
            if not path.exists() and self.scaled:
                standin = standin_spec(config, name, spec)
                if standin:
                    self.notes.append(f"set {name}: {path} is not here, so {set_spec(standin)[0].name} stands in (mechanics only)")
                    spec, path = standin, set_spec(standin)[0]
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
                builder.pieces_of_manifest(name, source, part=entry.get("part"))
            if not path.exists() or (set_spec(spec)[1] and set_spec(spec)[1] not in json.loads(path.read_text())):
                if entry.get("optional"):
                    self.notes.append(f"set {name} is not on this machine and the run goes on without it ({entry.get('made_by', spec)})")
                    continue
                message = f"set {name}: {spec} is missing" + (f" ({entry['made_by']})" if entry.get("made_by") else
                                                                   f" (built by: $TRAIN_PY {' '.join(entry['build'])})" if entry.get("build") else "")
                (self.notes if self.scaled else self.problems).append(message)
                continue
            self.sets[name] = spec
        # A run at reduced scale tests the mechanics, so it measures the first clips of each set: six of each language
        # on this Mac's processor, more on a card. Its Ultra numbers go to their own folder, beside the real ones.
        if self.scaled and not dry:
            per = config["scaled"]["eval_clips_per_language" if self.cpu else "gpu_eval_clips_per_language"]
            self.sets = {n: subset(n, s, per) for n, s in self.sets.items()}
        self.ultra_name = "ultra-subset" if self.scaled else "ultra"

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
                "label": [{k: str(v) for k, v in label.items()} for label in self.labels.values()] or None,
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


def label_step(plan: Plan, label: dict, record: dict, log: Path) -> None:
    """T2, T3 and T6: teacher labels for the hours the measured yield says will keep label["kept_hours"] of
    one source, then the label rule. Russian: GigaAM-v3 twice (label_ru.py) and merge_ru.py's default rule.
    Hebrew: ivrit.ai's Whisper checked by the Hebrew Parakeet (label_he.py all). English: Qwen3-ASR's words,
    kept when TheStage's thewhisper agrees within 5% (label_en.py, which labels and applies its rule)."""
    folder: Path = label["folder"]
    source = label["source"]
    entry = record.setdefault("labels", {})[source] = {"teacher": label["teacher"], "yield": label["yield"], "yield_from": label["yield_from"],
                                                       "kept_hours_wanted": label["kept_hours"], "hours_to_label": label["hours"]}
    if plan.scaled and source in plan.standins:
        entry["skipped"] = "the source is a stand-in on this machine: its rows train with their own text"
        print(f"labelling skipped: {source} is a stand-in here", flush=True)
        return
    clips = folder / "clips.jsonl"
    have = sum(r["duration"] for r in read_rows(clips)) / 3600 if clips.exists() else 0.0
    if have < label["hours"] * 0.98:
        # the same seed gives the same order, so a larger sample keeps every clip labelled before
        write_rows(clips, sample(plan.files[source], label["hours"], f"label-{label['seed']}", plan.max_seconds))
    rows = list(read_rows(clips))
    entry.update(folder=str(folder), clips=len(rows), audio_hours=sum(r["duration"] for r in rows) / 3600)
    gpu = plan.device == "cuda"
    if label["teacher"] == "ru":
        backend = ["--backend", "cuda", "--batch-size", "16"] if gpu else ["--backend", "cpu"]
        commands = [[TRAIN_PY, CODE / "label" / "label_ru.py", "--manifest", clips, "--out", folder, *backend],
                    [TRAIN_PY, CODE / "label" / "merge_ru.py", "--dir", folder]]
    elif label["teacher"] == "en":
        backend = ["--backend", "cuda", "--batch-size", "16"] if gpu else ["--backend", "cpu"]
        commands = [[TRAIN_PY, CODE / "label" / "label_en.py", "--manifest", clips, "--out", folder, *backend]]
    else:
        commands = [[WHISPER_PY, CODE / "label" / "label_he.py", "all", "--manifest", clips, "--out", folder,
                     "--backend", "cuda" if gpu else "cpu"]]
    started = time.time()
    for command in commands:
        if run_logged(command, log) != 0:
            raise RuntimeError(f"{Path(str(command[1])).name} failed: see {log}")
    entry["seconds"] = round(time.time() - started, 1)
    entry["labelled_hours_per_hour"] = entry["audio_hours"] / max(entry["seconds"], 1e-9) * 3600     # server/label_speed.py reads it
    kept = list(read_rows(folder / "train.jsonl"))
    kept_hours = sum(r["duration"] for r in kept) / 3600
    passes = plan.trained_hours[source] / kept_hours if kept_hours else math.inf
    entry.update(kept_clips=len(kept), kept_hours=kept_hours, kept_share=kept_hours / max(entry["audio_hours"], 1e-9),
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


def copies(row: dict, rule: dict) -> int:
    """How many times a labelled row is written into the mix: once, and once more for every `per` of the field
    (how far Ultra is from the label), up to `max`. A row without the field is written once."""
    value = row.get(rule["field"])
    return 1 if value is None else max(1, min(int(rule["max"]), 1 + int(float(value) / rule["per"] + 1e-9)))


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
        elif name in plan.labels and plan.trial.get("draw_more") and name not in plan.standins:
            # the loader draws every row of a source as often as any other, so a row written twice is drawn twice as often
            rows = [row for path in files for row in read_rows(path) if row["id"] not in exclude.get(name, ())]
            write_rows(plan.mix_dir / name / f"{name}.jsonl", [row for row in rows for _ in range(copies(row, plan.trial["draw_more"]))])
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
        if run_logged(["bash", EVAL_SH, "--name", plan.ultra_name, *device, *[f"{n}={plan.sets[n]}" for n in unmeasured]], log) != 0:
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
        command = ["bash", EVAL_SH, "--weights", weights, "--name", name, *device, *plan.eval_args, *[f"{n}={plan.sets[n]}" for n in stale]]
        if run_logged(command, log) != 0:
            raise RuntimeError(f"eval.sh on {weights} failed: see {log}")
    specials(plan, folder, names, log)


def specials(plan, folder: Path, names: list[str], log: Path) -> None:
    """measure.py on every set: the counts of each clip, which give every check its margin, and the scores
    score.py does not give (a set's `measure` in trials.json; `words` for a set scored by word errors alone)."""
    config = plan.config
    items = [f"{config['sets'][n].get('measure') or 'words'}:{n}" + (f":{config['sets'][n]['draw_by']}" if config["sets"][n].get("draw_by") else "")
             for n in names]
    items += [f"punctuation:{n}" for r in plan.trial["rule"] if r["check"] == "punctuation" for n in rule_sets(r) if n in names]
    if items:
        command = ["uv", "run", "--quiet", "--with", "jiwer==4.0.0", "python", HERE / "measure.py", folder, *dict.fromkeys(items)]
        if run_logged(command, log) != 0:
            raise RuntimeError(f"measure.py failed on {folder}: see {log}")
    english = [n for n in names if config["sets"][n].get("score") == "english"]
    if english and run_logged([TRAIN_PY, HERE / "measure_en.py", folder, *english], log) != 0:
        raise RuntimeError(f"measure_en.py failed on {folder}: see {log}")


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
        ultra, at_gate = scores_of(EVAL / plan.ultra_name, list(plan.sets)), scores_of(EVAL / name, every)
        check = judge(rule, ultra, at_gate)
        guards = [judge(r, ultra, at_gate) for r in plan.trial["rule"] if r["check"] in GUARD]     # nothing gets worse
        gate_file.write_text(json.dumps({"step": plan.gate_step, "check": check, "guards": guards}, indent=1, default=str) + "\n")
    gate = json.loads(gate_file.read_text())
    record["gate"] = gate
    check = gate["check"]
    groups = "; ".join(f"{g['what']} {g['ultra'] * 100:.2f}% -> {g['trained'] * 100:.2f}%" for g in check.get("groups", []))
    worse = [f"{g['what']}: {', '.join(p['what'] for p in g['parts'] if p['verdict'] == 'fail')}" for g in gate.get("guards", []) if g["pass"] is False]
    if check["pass"] and worse:
        message = (f"after one pass (step {gate['step']}) a guard is shown worse than Ultra: {'; '.join(worse)}. EVAL.md: the run goes on "
                   "only when no guard is shown worse.")
        if not plan.scaled:
            gate["stopped"] = True
            raise RuntimeError(message)
        print(f"part 3 rule: {message} At reduced scale the run goes on, so the chain is tested.", flush=True)
        gate["note"] = "mechanics only: a run at full scale would stop here"
    elif not check["pass"]:
        margin = (check.get("parts") or [{}])[0].get("margin")
        message = (f"the first pass is not {'shown ' if check.get('verdict') == 'not shown' else ''}better than Ultra "
                   f"(step {gate['step']}): {groups}; mean relative change {(check.get('mean_relative_change') or 0) * 100:+.1f}%"
                   + (f" [{margin[0]:+.1f}, {margin[1]:+.1f}]" if margin else "")
                   + (f", shown worse than its tolerance on {', '.join(check['worse_than_tolerance'])}" if check.get("worse_than_tolerance") else "")
                   + ". TRAINING.md: \"We stop if the first pass is not better than Ultra.\" EVAL.md: the next stage starts "
                     "only when the model is shown better.")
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


def run_baseline(config: dict, scale: float, dry: bool, nvidia: bool) -> str:
    """Part 1: Ultra, the starting model, on every set of trials.json that is on this machine (the Hebrew sets
    left out, because Ultra writes no Hebrew) and on the Open ASR Leaderboard's test sets, which are the
    manifests named leaderboard-*.jsonl under $M. Only the starting model is ever measured on the leaderboard's
    sets before the final stage. They are scored with the scorecard's norm, so the numbers stand beside ours
    and are not the leaderboard's own. Every trial afterwards finds Ultra measured."""
    from types import SimpleNamespace

    scaled, cpu = scale < 1, not nvidia
    sets, missing = {}, []
    for name, entry in config["sets"].items():
        if entry.get("hebrew"):
            continue
        spec = spec_of(entry)
        path, key = set_spec(spec)
        if path.exists() and (not key or key in json.loads(path.read_text())):
            sets[name] = spec
        elif not entry.get("optional"):          # a set that may be missing is not counted against the baseline
            missing.append(f"{name}: {spec}" + (f" ({entry['made_by']})" if entry.get("made_by") else ""))
    boards = sorted(p for p in M.rglob("leaderboard-*.jsonl") if p.relative_to(M).parts[0] != "trials") if M.exists() else []
    if not boards:
        missing.append(f"the leaderboard's test sets: no leaderboard-*.jsonl under {M} (data.build has no builder for them yet)")
    sets.update({path.stem: str(path) for path in boards})
    print(json.dumps({"sets": sets, "not on this machine": missing, "device": "cuda" if nvidia else "cpu"}, indent=1), flush=True)
    if not nvidia and not scaled:
        print("\nbaseline: no NVIDIA card. On this Mac pass --hours-scale below 1, which measures the first clips of each set.", flush=True)
        return "not started"
    if dry:
        return "dry run"
    if scaled:
        per = config["scaled"]["eval_clips_per_language" if cpu else "gpu_eval_clips_per_language"]
        sets = {name: subset(name, spec, per) for name, spec in sets.items()}
    config = {**config, "sets": {**{path.stem: {} for path in boards}, **config["sets"]}}
    rules = [rule for trial in config["trials"].values() for rule in trial["rule"]]
    plan = SimpleNamespace(config=config, cpu=cpu, sets=sets, ultra_name="ultra-subset" if scaled else "ultra", trial={"rule": rules})
    RESULTS.mkdir(parents=True, exist_ok=True)
    try:
        measured = measure_ultra(plan, RESULTS / "baseline.log")
    except RuntimeError as error:
        print(f"\nbaseline: stopped: {error}", flush=True)
        return "error"
    print(f"\nbaseline: Ultra measured on {len(sets)} sets ({len(measured)} of them now) -> {EVAL / plan.ultra_name}"
          + (f"; {len(missing)} are not on this machine" if missing else ""), flush=True)
    return "incomplete" if missing else "pass"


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
            measured = json.loads(extra.read_text())
            counts = measured.pop("each", None)
            entry.update(measured)
            if counts:
                entry.setdefault("each", {}).update(counts)       # the counts of each clip, by measure.py's kind
        if entry:
            out[name] = entry
    return out


def totals(scores: dict) -> dict:
    """Scores without the counts of each clip, which stay in the eval folders and out of the result file."""
    return {name: {key: value for key, value in entry.items() if key != "each"} for name, entry in scores.items()}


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
    record = {"trial": key, "version_of": plan.trial.get("version_of"), "second_run_of": plan.trial.get("second_run_of"), "name": plan.name, "what": plan.trial["what"], "mechanics_only": plan.scaled,
              "hours_scale": scale, "device": plan.device, "standins": plan.standins, "notes": plan.notes, "log": str(log)}
    if trial is not None:
        record["definition"] = trial
        record["passed_trials"] = trial.get("passed_trials")
    try:
        for label in plan.labels.values():
            with Timer(seconds, "label"):
                label_step(plan, label, record, log)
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
    def judged(rule):
        return judge(rule, ultra, at_gate if rule["check"] == "gate" and at_gate is not None else trained, checkpoints,
                     reference_numbers(rule) if rule["check"] == "below_reference" else
                     crowd_reference(rule) if rule["check"] == "crowd_limits" else reference)
    checks = []
    for rule in plan.trial["rule"]:
        check = judged(rule)
        if rule.get("target"):
            # the goal's own number, asked of the full run and of the file we ship: here it only shows how far the run got
            aim = rule["target"]
            check["target"] = {"note": aim["note"]}
            if "check" in aim:
                reached = judged({"what": rule["what"], **{k: v for k, v in aim.items() if k != "note"}})
                check["target"].update(limit=reached["limit"], verdict=reached["verdict"], parts=reached["parts"])
        checks.append(check)
    if plan.trial.get("passes"):
        # the combined run: nothing gets worse, read at every checkpoint
        guards = [rule for rule in plan.trial["rule"] if rule["check"] in GUARD]
        record["guard_at_checkpoints"] = [{"step": step, "checks": [judge(rule, ultra, scores) for rule in guards]} for step, scores in checkpoints]
    if "gate" in record and record["gate"].get("stopped"):
        record["verdict"] = "stopped by the part 3 rule"
    else:
        record["verdict"] = "error" if "error" in record else verdict(checks)
    record.update(rule=checks, sets=set_margins(ultra, trained),
                  scores={"ultra": totals(ultra), "trained": totals(trained),
                          "checkpoints": [{"step": s, "sets": totals(c)} for s, c in checkpoints]},
                  seconds={k: round(v, 1) for k, v in seconds.items()}, wall_seconds=round(time.time() - started, 1))
    if plan.device == "cuda":
        price = config["common"]["price_usd_per_hour"]
        record["gpu_hours"] = {k: round(v / 3600, 3) for k, v in seconds.items()}
        record["usd"] = {k: round(v / 3600 * price, 2) for k, v in seconds.items()}
        if "word_times" in seconds:
            print(f"word times cost {seconds['word_times'] / 3600:.2f} GPU-hours, {seconds['word_times'] / 3600 * price:.2f} USD", flush=True)
    write_result(record, plan.name)
    record["not_shown_leads_to"] = config.get("not_shown")
    for check in checks:
        if check["verdict"] == "not shown" and not check.get("watch") and config.get("not_shown"):
            check["leads_to"] = config["not_shown"]["gain" if check.get("decides") else "guard" if check.get("kind") == "guard" else "gain"]
    for check in checks:
        print(f"  {MARKS[check['verdict']]:9s}  {check['what']}: Ultra {fmt(check.get('ultra'))}, trained {fmt(check.get('trained'))}; "
              f"{check['limit']}", flush=True)
        for piece in check["parts"]:
            if piece["margin"]:
                print(f"             {piece['what']}: {piece['value']:+.2f} [{piece['margin'][0]:+.2f}, {piece['margin'][1]:+.2f}] {piece['unit']}, "
                      f"limit {piece['limit']:g}: {piece['verdict']}", flush=True)
        if check.get("leads_to"):
            print(f"             not shown: {check['leads_to']}", flush=True)
    return record["verdict"]


MARKS = {"pass": "pass", "fail": "FAIL", "not shown": "not shown", "incomplete": "-"}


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
    parser.add_argument("command", choices=[*TRIALS, "T1a", "T1b", "T1c", "T1d", "T1b2", "all", "prepare", "combined", "final", "baseline"],
                        help="T1 runs its versions T1a, T1b and T1c, T1d when T1c fails its check on gate_only_babble4, and T1b a "
                             "second time (T1b2); baseline measures Ultra on every set a trial reads and on the leaderboard's test sets")
    parser.add_argument("target", nargs="?", choices=[*TRIALS, "part2", "combined"],
                        help="prepare: the trial, part2 (all six) or combined")
    parser.add_argument("--dry-run", action="store_true", help="check and print the plan and its commands; write nothing")
    parser.add_argument("--hours-scale", type=float, default=1.0, help="train this share of the plan's hours (0.0005 on this Mac); 2 is "
                                                                         "the one larger run after a deciding gain was not shown")
    parser.add_argument("--max-gb", type=float, default=None, help="prepare: skip downloads that would pass this many new GB")
    parser.add_argument("--passed", default=None, help="combined: the trials to count as passed, such as T1b,T3; T1 alone takes "
                                                       "its best version that passed (default: their results)")
    parser.add_argument("--trial-data", action="store_true", help="combined: stage 2b, the full recipe on the trials' own data, with "
                                                                   "every passed trial's rule judged again")
    parser.add_argument("--hours", type=float, default=None, help="combined: train this many hours (stage 2b: 1000) and not 1.5 passes")
    args = parser.parse_args()
    if not (0 < args.hours_scale <= 1 or args.hours_scale == 2):
        parser.error("--hours-scale is above 0 and at most 1, or 2: the one larger run after a deciding gain was not shown")
    if (args.command == "prepare") != (args.target is not None):
        parser.error("prepare takes a target (T1 to T6, part2 or combined), and only prepare does")
    config = json.loads((HERE / "trials.json").read_text())
    os.environ["PATH"] = f"{Path.home() / '.local/bin'}:{os.environ.get('PATH', '')}"   # uv, as eval.sh adds it
    if args.command == "prepare":
        import prepare

        return prepare.prepare(config, args.target, args.hours_scale, args.dry_run, args.max_gb)
    nvidia = has_nvidia()
    if args.command == "baseline":
        return 0 if run_baseline(config, args.hours_scale, args.dry_run, nvidia) in ("pass", "dry run") else 2
    help_flags = train_help()
    if args.command in ("combined", "final"):
        import combined

        outcome = (combined.run_combined(config, args.hours_scale, args.dry_run, help_flags, nvidia, args.passed, args.trial_data, args.hours)
                   if args.command == "combined" else combined.run_final(config, args.hours_scale, args.dry_run, nvidia))
        return 0 if outcome in ("pass", "fail", "not shown", "dry run", "stopped by the part 3 rule") else 2
    keys = [version for key in (TRIALS if args.command == "all" else [args.command])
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
    return 0 if all(v in ("pass", "fail", "not shown", "dry run", "not needed") for v in outcomes.values()) else 2


if __name__ == "__main__":
    raise SystemExit(main())
