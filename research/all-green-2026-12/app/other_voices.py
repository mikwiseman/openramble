"""Paired, private offline evaluation. Only aggregate counts go to stdout."""
import argparse
import bisect
from collections import Counter
import csv
import json
import math
import os
from pathlib import Path
import re
import subprocess
import tempfile
import unicodedata

import numpy as np

from recordings import LENGTHS, LEVELS, RATE, digest, prepare

HERE = Path(__file__).resolve().parent
MODES = ("off", "whole", "phrase")


def tokens(text):
    return re.findall(r"[^\W_]+", unicodedata.normalize("NFKC", text).casefold())


def validate(expected, rows):
    if not expected or len(set(expected)) != len(expected) or [r["id"] for r in rows] != expected:
        raise ValueError("missing, duplicate or reordered take")
    for row in rows:
        words = row["words"]
        text = tokens(row["text"])
        if not text or tokens(" ".join(w["text"] for w in words)) != text:
            raise ValueError(f"{row['id']}: empty decode or speech not covered by timed words")
        if any(not (0 <= w["start"] <= w["end"] < math.inf) for w in words):
            raise ValueError("bad word timing")


def matches(a, b):
    """Longest common subsequence. A replacement counts as a missing reference word."""
    prior = [0] * (len(b) + 1)
    for x in a:
        row = [0]
        for j, y in enumerate(b):
            row.append(prior[j] + 1 if x == y else max(row[-1], prior[j + 1]))
        prior = row
    return prior[-1]


def assign(turns, words):
    # Only the scorer sees the true joins. Charge words in an inserted silence
    # to the nearer turn. Never extend the exposure denominator with that silence.
    cuts = [(x["end"] + y["start"]) / 2 for x, y in zip(turns, turns[1:])]
    return [bisect.bisect_right(cuts, (w["start"] + w["end"]) / 2) for w in words]


def measure(turns, words, kept, owner):
    if kept != sorted(set(kept)) or any(not 0 <= i < len(words) for i in kept):
        raise ValueError("invalid word subset")
    locations = assign(turns, words)
    by_turn = [[] for _ in turns]
    for i in kept:
        by_turn[locations[i]].extend(tokens(words[i]["text"]))
    sides = []
    other, seconds, reference = 0, 0.0, 0
    for part, hyp in zip(turns, by_turn):
        if part["voice"] == owner:
            ref = tokens(part["reference"])
            if not ref:
                raise ValueError("missing owner reference")
            sides.append(len(ref) - matches(ref, hyp))
            reference += len(ref)
        else:
            other += len(hyp)
            seconds += part["end"] - part["start"]
    return dict(reference=reference, lost=sum(sides), sides=sides, other=other,
                seconds=seconds, leak=int(other > 0), clean=not any(sides) and not other)


def leak_reasons(turns, row, owner):
    """Attribute surviving B words to the actual keep reason, without reclassifying audio."""
    causes = Counter()
    locations = assign(turns, row["words"])
    for i in row["kept"][owner]:
        if turns[locations[i]]["voice"] == owner:
            continue
        word = row["words"][i]
        reason = "ambiguousTiming"
        for (start, end), verdict in zip(row["sections"], row["phrase"][owner]):
            if start / RATE <= word["start"] < word["end"] <= end / RATE and verdict["keep"]:
                reason = verdict["reason"]
                break
        causes[reason] += len(tokens(word["text"]))
    return causes


def separated(turns, words, selections):
    """Require every timed word of each speaking person and no extras."""
    owners = {part["voice"] for part in turns}
    if len(owners) != 2 or not owners.issubset(selections):
        return False
    positions = assign(turns, words)
    if {p for p, w in zip(positions, words) if tokens(w["text"])} != set(range(len(turns))):
        return False
    outputs = set()
    for profile in owners:
        kept = selections[profile]
        expected = [i for i, part in enumerate(positions) if turns[part]["voice"] == profile]
        if kept != expected:
            return False
        outputs.add(tuple(tokens(" ".join(words[i]["text"] for i in kept))))
    return len(outputs) == 2 and () not in outputs


def switched(turns, words, selections):
    """The stricter three-profile check also requires silence for an absent person."""
    absent = set(selections) - {turn["voice"] for turn in turns}
    return (len(absent) == 1 and not selections[next(iter(absent))]
            and separated(turns, words, selections))


def score_one(trial, row, profiles):
    owner = trial["owner"]
    turns, words = trial["turns"], row["words"]
    if len(set(profiles)) != len(profiles) or profiles[0] != owner:
        raise ValueError("invalid or duplicate profile")
    if trial["kind"] == "switch" and (len(profiles) != 3 or
                                      [t["voice"] for t in turns] != [owner, profiles[1], owner]):
        raise ValueError("switch requires two speakers and an absent profile")
    if any(set(row[key]) != set(profiles) for key in ("whole", "phrase", "kept", "enrolled", "phraseMS")):
        raise ValueError("profile coverage mismatch")
    if any(v["reason"] == "similarityUnavailable"
           for key in profiles for v in [row["whole"][key], *row["phrase"][key]]):
        raise ValueError("missing speaker score")
    if any(len(row["phrase"][name]) != len(row["sections"]) for name in profiles):
        raise ValueError("missing phrase score")
    if not row["sections"] or any(
        not math.isfinite(v) or v < 0 for v in row["phraseMS"].values()
    ):
        raise ValueError("invalid phrase evidence")
    all_words = list(range(len(words)))
    selections = dict(off={p: all_words for p in profiles},
                      whole={p: all_words if row["whole"][p]["keep"] else [] for p in profiles},
                      phrase=row["kept"])
    details, messages = {}, {}
    for mode, keys in selections.items():
        messages[mode] = {p: row["text"] if indexes == all_words else
                          " ".join(words[i]["text"] for i in indexes) for p, indexes in keys.items()}
        metrics = measure(turns, words, keys[owner], owner)
        metrics["extra"] = metrics["lost"] - details.get("off", metrics)["lost"]
        metrics["ms"] = {"off": 0.0, "whole": row["whole"][owner]["ms"],
                         "phrase": row["phraseMS"][owner]}[mode]
        if trial["kind"] == "switch":
            left, right = (tokens(messages[mode][p]) for p in profiles[:2])
            metrics["distinct"] = int(bool(left and right and left != right))
            metrics["pair"] = int(separated(turns, words, keys))
            metrics["switch"] = int(switched(turns, words, keys))
            metrics["exact"] = int(metrics["pair"] and all(
                tokens(messages[mode][p]) == tokens(" ".join(
                    turn["reference"] for turn in turns if turn["voice"] == p))
                for p in profiles[:2]))
            metrics["absent"] = int(bool(keys[profiles[2]]))
            metrics["by_profile"] = {p: measure(turns, words, keys[p], p) for p in profiles}
            metrics["second_lost"] = metrics["by_profile"][profiles[1]]["lost"]
            metrics["second_reference"] = metrics["by_profile"][profiles[1]]["reference"]
            metrics["second_other"] = metrics["by_profile"][profiles[1]]["other"]
            metrics["second_seconds"] = metrics["by_profile"][profiles[1]]["seconds"]
        details[mode] = metrics
    details["phrase"]["causes"] = leak_reasons(turns, row, owner)
    return dict(id=row["id"], group=trial["group"], kind=trial["kind"], length=trial["seconds"],
                db=trial["db"], language=trial["languages"][owner], modes=details, messages=messages)


def interval(values):
    return [round(float(x), 4) for x in np.percentile(values, [2.5, 97.5], method="inverted_cdf")]


def event_rate(events, n):
    """Wilson 95% interval for one trial per independent group, including 0 or n successes."""
    z = 1.959963984540054
    p = events / n
    center = (p + z * z / (2 * n)) / (1 + z * z / n)
    radius = z * math.sqrt(p * (1 - p) / n + z * z / (4 * n * n)) / (1 + z * z / n)
    return dict(value=round(100 * p, 4), ci95=[round(100 * max(0, center - radius), 4),
                                             round(100 * min(1, center + radius), 4)])


def summarize(rows):
    groups = sorted({r["group"] for r in rows})
    slots = [groups.index(r["group"]) for r in rows]
    rng = np.random.default_rng(20261213)
    draws = rng.integers(len(groups), size=(2000, len(groups)))

    def totals(field, mode):
        return np.bincount(slots, weights=[r["modes"][mode][field] for r in rows])

    def ratio(top, bottom, scale=1):
        if not bottom.sum():
            return None
        values = top[draws].sum(axis=1) * scale / bottom[draws].sum(axis=1)
        return dict(value=round(float(top.sum() * scale / bottom.sum()), 4),
                    ci95=interval(values) if len(groups) > 1 else None)

    result = dict(takes=len(rows), groups=len(groups))
    count = np.bincount(slots)
    reference = totals("reference", "off")
    seconds = totals("seconds", "off")
    result.update(owner_words=int(reference.sum()), other_seconds=round(float(seconds.sum()), 4))
    for mode in MODES:
        lost = totals("lost", mode)
        other = totals("other", mode)
        leaks = totals("leak", mode)
        result[mode] = dict(lost=int(lost.sum()), other=int(other.sum()), leaks=int(leaks.sum()),
                            lost_pct=ratio(lost, reference, 100),
                            added_loss_pp=ratio(lost - totals("lost", "off"), reference, 100),
                            wpm=ratio(other, seconds, 60), leak_pct=ratio(leaks, count, 100),
                            wpm_vs_whole=ratio(other - totals("other", "whole"), seconds, 60),
                            mean_check_ms=ratio(totals("ms", mode), count))
        if len(rows) == len(groups):
            result[mode]["leak_pct"] = event_rate(int(leaks.sum()), len(rows))
        if not leaks.sum() and seconds.sum():
            # A zero bootstrap never rules out rare leakage on the next independent group.
            result[mode]["zero_event_group_upper95_pct"] = round(100 * (1 - 0.05 ** (1 / len(groups))), 3)
        if rows[0]["kind"] == "switch":
            result[mode]["second_lost_pct"] = ratio(totals("second_lost", mode),
                                                    totals("second_reference", mode), 100)
            result[mode]["second_wpm"] = ratio(totals("second_other", mode),
                                               totals("second_seconds", mode), 60)
            for key in ("distinct", "pair", "switch", "exact", "absent"):
                events = totals(key, mode)
                result[mode][key] = int(events.sum())
                result[mode][key + "_pct"] = event_rate(int(events.sum()), len(rows))
    causes = Counter()
    for row in rows:
        causes.update(row["modes"]["phrase"].get("causes", {}))
    result["phrase"]["causes"] = dict(causes)
    return result


def export_counts(path, report):
    """The shareable table deliberately includes no identifiers or recognized words."""
    metrics = ["lost_pct", "added_loss_pp", "wpm", "wpm_vs_whole", "leak_pct", "mean_check_ms"]
    conditions = [(k, v) for k, v in report.items() if isinstance(v, dict) and "takes" in v]
    for aspect in ("length", "db", "language", "by_language_pair"):
        conditions.extend((aspect + "_" + k, v) for k, v in report.get(aspect, {}).items())
    with path.open("w", newline="") as stream:
        writer = csv.writer(stream, lineterminator="\n")
        writer.writerow(["condition", "takes", "groups", "mode", "reference_words", "other_seconds",
                         "owner_lost", "other_words", "leaky_takes"]
                        + [k + suffix for k in metrics for suffix in ("", "_lo95", "_hi95")]
                        + ["group_upper95_if_no_leak_pct"])
        for condition, r in conditions:
            for mode in MODES:
                m = r[mode]
                values = []
                for key in metrics:
                    metric = m[key]
                    values.extend([metric["value"], *(metric["ci95"] or ["", ""])]
                                  if metric else ["", "", ""])
                writer.writerow([condition, r["takes"], r["groups"], mode, r["owner_words"],
                                 r["other_seconds"], m["lost"], m["other"], m["leaks"], *values,
                                 m.get("zero_event_group_upper95_pct", "")])


def score(root):
    plan = json.loads((root / "plan.json").read_bytes())
    truth = json.loads((root / "truth.json").read_bytes())
    hashes = json.loads((root / "hashes.json").read_bytes())
    data = list(map(json.loads, (root / "observations.jsonl").read_text().splitlines()))
    ids = [r["id"] for r in plan["takes"]]
    if set(ids) != set(truth) or set(hashes) != set(ids).union(*plan["enroll"].values()):
        raise ValueError("unmatched plan, audio or truth")
    validate(ids, data)
    if {hashes[k] for k in ids} & {hashes[k] for clips in plan["enroll"].values() for k in clips}:
        raise ValueError("enrollment audio leaked into evaluation")
    for key, expected in hashes.items():
        if digest((root / (key + ".f32")).read_bytes()) != expected:
            raise ValueError("PCM changed")
    if set(plan["enroll"]) != {p for x in plan["takes"] for p in x["profiles"]}:
        raise ValueError("unused enrollment or missing profile")
    speakers = {k: v for t in truth.values() for k, v in t["speakers"].items()}
    if (set(speakers) != set(plan["enroll"]) or len(set(speakers.values())) != len(speakers)
            or any(t["speakers"].items() - speakers.items() for t in truth.values())):
        raise ValueError("speaker reuse between groups")
    switch_groups = [t["group"] for t in truth.values() if t["kind"] == "switch"]
    if len(set(switch_groups)) != len(speakers) // 3 or len(set(switch_groups)) != len(switch_groups):
        raise ValueError("missing switch case")
    rows = [score_one(truth[r["id"]], r, p["profiles"]) for r, p in zip(data, plan["takes"])]
    enrolled = {k: v for r in data for k, v in r["enrolled"].items()}
    if any(r["enrolled"].items() - enrolled.items() for r in data):
        raise ValueError("profile changed during replay")
    report = dict(takes=len(rows), profiles=len(plan["enroll"]),
                  ready=sum(v >= 12 for v in enrolled.values()),
                  pcm_hash=digest((root / "hashes.json").read_bytes()),
                  truth_hash=digest((root / "truth.json").read_bytes()))
    for kind in sorted({r["kind"] for r in rows}):
        report[kind] = summarize([r for r in rows if r["kind"] == kind])
    pauses = [r for r in rows if r["kind"] == "pause"]
    if pauses:
        for field, values in (("length", LENGTHS), ("db", LEVELS), ("language", ("en", "ru"))):
            report[field] = {str(v): summarize([r for r in pauses if r[field] == v]) for v in values}
        report["by_language_pair"] = {}
        for pair in ("en-en", "en-ru", "ru-en", "ru-ru"):
            subset = [r for r in pauses if "-".join(
                truth[r["id"]]["languages"][turn["voice"]]
                for turn in truth[r["id"]]["turns"][:2]) == pair]
            report["by_language_pair"][pair] = summarize(subset)
    (root / "messages.jsonl").write_text("".join(json.dumps(r, ensure_ascii=False) + "\n" for r in rows))
    (root / "summary.json").write_text(json.dumps(report, indent=2, allow_nan=False) + "\n")
    export_counts(root / "results.csv", report)
    return report


def replay(root, binary, *, run=subprocess.run):
    models = Path.home() / "Library/Application Support/OpenRamble/Models"
    asr = models / "openramble-voice-v3-gguf/08b5323757a4626772606265d04564639a031084/openramble-voice-v3-gguf"
    speaker = models / "speaker-diarization-coreml/7eab74f3463c736418d0eb10296261ae581146c9/speaker-diarization"
    if not asr.is_dir() or not (speaker / "wespeaker_v2.mlmodelc").is_dir():
        raise SystemExit("Installations of Voice v3 and the optional speaker model are required.")
    if not binary:
        build = root / "build"
        os.environ["CLANG_MODULE_CACHE_PATH"] = str(build / "clang")
        os.environ["SWIFTPM_MODULECACHE_OVERRIDE"] = str(build / "clang")
        subprocess.run(["swift", "build", "--package-path", HERE, "--scratch-path", build,
                        "--disable-keychain", "--disable-sandbox", "--cache-path", build / "cache",
                        "--config-path", build / "config", "--security-path", build / "security",
                        "-c", "release", "-debug-info-format", "none", "-j", "1",
                        "-Xswiftc", "-num-threads", "-Xswiftc", "1"], check=True)
        binary = build / "release/OtherVoices"
    run([binary, root, asr, speaker], check=True)


def main():
    os.umask(0o077)
    for key in ("VECLIB_MAXIMUM_THREADS", "OMP_NUM_THREADS", "OPENBLAS_NUM_THREADS"):
        os.environ[key] = "1"
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("suite", choices=["switch", "screen", "full", "score"])
    parser.add_argument("--board", type=Path,
                        default=Path.home() / ".openramble/all-green/judge/local/voice/boards/svq")
    parser.add_argument("--run", type=Path, help="new private directory, or existing run for score")
    parser.add_argument("--binary", type=Path, help="reuse a local release build of OtherVoices")
    args = parser.parse_args()
    root = args.run
    if args.suite == "score" and not root:
        parser.error("score requires --run")
    if not root:
        root = Path(tempfile.mkdtemp(prefix="other-voices-")) / "run"
    root = root.resolve()
    if root.is_relative_to(HERE.parents[2]):
        parser.error("keep recordings and transcripts outside the checkout")
    if args.suite != "score":
        if (Path.home() / ".openramble/release-window").exists():
            raise SystemExit("Release window is active.")
        print(f"Saving private evidence in {root}", flush=True)
        print(f"Prepared {prepare(args.board, root, args.suite)} takes", flush=True)
        replay(root, args.binary)
    if root.stat().st_mode & 0o077:
        raise SystemExit("Evidence directory must be private.")
    report = score(root)
    print(f"{report['takes']} takes, {report['ready']}/{report['profiles']} profiles ready")
    for mode in MODES:
        s = report["switch"][mode]
        print(f"{mode}: {s['distinct']} distinct pairs, {s['pair']} correctly separated pairs,"
              f" {s['exact']} exact reference pairs, {s['absent']} absent-profile leaks,"
              f" {s['switch']}/{report['switch']['takes']} strict switches")
    print(f"Results in {root / 'summary.json'}")


if __name__ == "__main__":
    main()
