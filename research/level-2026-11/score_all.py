#!/usr/bin/env python3
"""The before-and-after table of this study, from the runs matrix.sh writes.

    uv run --offline --quiet --with jiwer==4.0.0 python score_all.py <run-dir> [<run-dir> ...] [--json out.json]

Every number is scored with the scorecard's own normalization and WER code
(scripts/scorecard/scorecard.py, jiwer 4.0.0). The joined clips are counted
with step 9's own `kept` (research/voice-2026-11/train/step9_score.py): the
share of a language's reference words found in the whole output. The first
run directory is the baseline that transcripts are compared with.
"""
from __future__ import annotations

import argparse
import collections
import gzip
import importlib.util
import json
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[1]
VOICE = Path.home() / ".openramble/voice"
INPUTS = VOICE / "scorecard-root/scorecard-inputs.json"
NOISE = VOICE / "boards/noise/inputs.json"
STEP9 = VOICE / "train/out/step9"
SHIPPED = REPO / "research/scorecard/results/runtime-main-ultra-q4km.observations.jsonl.gz"
CONDITIONS = ["quiet30", "quiet30up", "pink10", "pink5", "pink0", "voice10", "voice5", "echo"]


def scorecard():
    spec = importlib.util.spec_from_file_location("openramble_scorecard", REPO / "scripts/scorecard/scorecard.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    from importlib.metadata import version

    if version("jiwer") != "4.0.0":
        sys.exit("run through uv with jiwer 4.0.0 (see the top of this file)")
    return module


def load(path: Path) -> dict[str, str]:
    if not path.exists():
        return {}
    return {r["id"]: r.get("text", "") for r in map(json.loads, path.read_text().splitlines()) if r}


def kept(card, reference: str, output: str) -> tuple[int, int]:
    """step9_score.kept: reference words found in the output, each output word used once."""
    available = collections.Counter(card.norm(output).split())
    found = 0
    words = card.norm(reference).split()
    for word in words:
        if available[word] > 0:
            available[word] -= 1
            found += 1
    return found, len(words)


def pooled(card, pairs_by_language: dict[str, list]) -> dict:
    out = {}
    words = errors = 0
    for language, pairs in pairs_by_language.items():
        counts = card.wer_counts(pairs) if pairs else None
        out[language] = counts
        if counts:
            words += counts["reference_words"]
            errors += counts["wer"] * counts["reference_words"]
    out["pooled"] = errors / words if words else None
    return out


def score_run(card, run: Path, base: dict[str, dict[str, str]]) -> dict:
    inputs = json.loads(INPUTS.read_text())
    noise = json.loads(NOISE.read_text())
    result = {}
    # Noisy and quiet copies of the 200 frozen clips.
    for condition in CONDITIONS:
        texts = load(run / f"noise-{condition}.jsonl")
        if texts:
            refs = {c["id"]: c for c in noise[condition]}
            result[f"noise-{condition}"] = pooled(card, {
                language: [(refs[k]["reference"], t) for k, t in texts.items() if refs[k]["language"] == language]
                for language in ("en", "ru")})
    # Clean speech, and how many transcripts differ from the baseline run and the stored shipped run.
    shipped_rows = [json.loads(line) for line in gzip.open(SHIPPED, "rt")]
    for suite, stored in (("fleurs", "fleurs"), ("fleurs_full", "fleurs-full")):
        texts = load(run / f"{suite}.jsonl")
        if not texts:
            continue
        refs = {c["id"]: c for c in inputs[suite]}
        entry = pooled(card, {language: [(refs[k]["reference"], t) for k, t in texts.items()
                                         if refs[k]["language"] == language] for language in ("en", "ru")})
        shipped = {r["fixture"]: r.get("text", "") for r in shipped_rows if r.get("suite") == stored}
        entry["differ_from_shipped"] = sum(texts[k] != shipped.get(k) for k in texts)
        entry["differ_from_shipped_normalized"] = sum(card.norm(texts[k]) != card.norm(shipped.get(k, "")) for k in texts)
        baseline = base.get(suite, {})
        entry["differ_from_baseline"] = sorted(k for k in texts if k in baseline and texts[k] != baseline[k])
        result[suite] = entry
    # No speech: every word is invented.
    for name in ("nospeech", "nospeech-30", "nospeech-50"):
        texts = load(run / f"{name}.jsonl")
        if texts:
            words = {k: card.invented_words(t)[0] for k, t in texts.items()}
            result[name] = {"clips": len(words), "clips_with_words": sum(w > 0 for w in words.values()),
                            "words": sum(words.values()), "per_clip": {k: w for k, w in words.items() if w}}
    # Long takes, at their level and 30 dB quieter.
    refs = {c["id"]: c for c in inputs["generated"] if c["suite"] == "takes"}
    for name in ("takes", "takes-quiet30"):
        texts = load(run / f"{name}.jsonl")
        if texts:
            entry = pooled(card, {language: [(refs[k]["reference"], t) for k, t in texts.items()
                                             if refs[k]["language"] == language] for language in ("en", "ru")})
            entry["per_take"] = {k: card.wer_counts([(refs[k]["reference"], t)])["wer"] for k, t in texts.items()}
            result[name] = entry
    # The mixed composites: WER, deleted words, and the share of each script's reference words kept.
    refs = {c["id"]: c for c in inputs["hour"]}
    texts = load(run / "mixed.jsonl")
    for key, text in texts.items():
        counts = card.wer_counts([(refs[key]["reference"], text)])
        reference_words = card.norm(refs[key]["reference"]).split()
        output = collections.Counter(card.norm(text).split())
        share = {}
        for script in ("latin", "cyrillic"):
            words = [w for w in reference_words if (card.script_counts(w)[0] > 0) == (script == "latin")
                     and any(ch.isalpha() for ch in w)]
            available = output.copy()
            found = 0
            for word in words:
                if available[word] > 0:
                    available[word] -= 1
                    found += 1
            share[script] = found / len(words) if words else None
        result[f"mixed/{key}"] = {"wer": counts["wer"], "deletion_rate": counts["deletion_rate"],
                                  "english_kept": share["latin"], "russian_kept": share["cyrillic"]}
    # The joined Russian and English clips of step 9, by pause length, and the same clips at one level.
    fleurs = {c["id"]: c["reference"] for c in inputs["fleurs"]}
    for name, rows_file in (("step9", "mixed.jsonl"), ("step9-levels", "levels.jsonl")):
        texts = load(run / f"{name}.jsonl")
        if not texts:
            continue
        rows = [json.loads(line) for line in (STEP9 / rows_file).read_text().splitlines()]
        table: dict = {}
        for row in rows:
            if row["id"] not in texts:
                continue
            entry = table.setdefault(str(row["silence_seconds"]), {"ru": [0, 0], "en": [0, 0], "clips_losing_half_en": 0})
            for slot in ("first", "second"):
                found, total = kept(card, fleurs[row[slot]], texts[row["id"]])
                language = row[f"{slot}_language"]
                entry[language][0] += found
                entry[language][1] += total
                if language == "en" and found / total < 0.5:
                    entry["clips_losing_half_en"] += 1
        result[name] = {silence: {"en_kept": v["en"][0] / v["en"][1], "ru_kept": v["ru"][0] / v["ru"][1],
                                  "clips_losing_half_en": v["clips_losing_half_en"]} for silence, v in table.items()}
    return result


def percent(value) -> str:
    return "     -" if value is None else f"{value * 100:6.2f}"


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("runs", type=Path, nargs="+")
    parser.add_argument("--json", type=Path, default=None)
    args = parser.parse_args()
    card = scorecard()
    base = {suite: load(args.runs[0] / f"{suite}.jsonl") for suite in ("fleurs", "fleurs_full")}
    scores = {run.name: score_run(card, run, base) for run in args.runs}
    names = list(scores)
    print(f"{'set':34s} " + " ".join(f"{n:>22s}" for n in names))

    def line(label, cell):
        print(f"{label:34s} " + " ".join(f"{cell(scores[n]):>22s}" for n in names))

    for condition in CONDITIONS:
        key = f"noise-{condition}"
        line(f"{key} WER en / ru", lambda s: f"{percent(s[key]['en']['wer'])} {percent(s[key]['ru']['wer'])}" if key in s else "-")
    for suite in ("fleurs", "fleurs_full"):
        line(f"{suite} WER en / ru", lambda s: f"{percent(s[suite]['en']['wer'])} {percent(s[suite]['ru']['wer'])}" if suite in s else "-")
        line(f"{suite} WER pooled", lambda s: percent(s[suite]["pooled"]) if suite in s else "-")
        line(f"{suite} transcripts changed", lambda s: f"{len(s[suite]['differ_from_baseline'])} (shipped {s[suite]['differ_from_shipped']})" if suite in s else "-")
    for name in ("nospeech", "nospeech-30", "nospeech-50"):
        line(f"{name} invented words", lambda s: f"{s[name]['words']} in {s[name]['clips_with_words']}/{s[name]['clips']}" if name in s else "-")
    for name in ("takes", "takes-quiet30"):
        line(f"{name} WER en / ru", lambda s: f"{percent(s[name]['en']['wer'])} {percent(s[name]['ru']['wer'])}" if name in s else "-")
    for key in ("mixed/mixed-60s", "mixed/mixed-600s"):
        line(f"{key} WER / deleted", lambda s: f"{percent(s[key]['wer'])} {percent(s[key]['deletion_rate'])}" if key in s else "-")
        line(f"{key} EN / RU kept", lambda s: f"{percent(s[key]['english_kept'])} {percent(s[key]['russian_kept'])}" if key in s else "-")
    for name in ("step9", "step9-levels"):
        for silence in ("0.25", "0.5", "1.0"):
            line(f"{name} {silence}s EN / RU kept",
                 lambda s: f"{percent(s[name][silence]['en_kept'])} {percent(s[name][silence]['ru_kept'])}"
                 if name in s and silence in s[name] else "-")
    if args.json:
        args.json.write_text(json.dumps(scores, ensure_ascii=False, indent=1) + "\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
