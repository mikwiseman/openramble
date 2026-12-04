#!/usr/bin/env python3
"""Is each guard's gate set large enough for the loss the guard refuses?

    cd train && uv run --quiet --with jiwer==4.0.0 python trials/gate_margins.py [--out trials/gate_margins.json]

A guard names the loss we refuse. It passes when the worse end of the margin of the gap to Ultra is inside
that loss. So a model that changed nothing passes only if the margin is narrow enough: EVAL.md asks for half
the margin's width to be at most half the refused loss. This measures it on this Mac for the guards whose
sets have two transcripts here, from the same model stored twice, so the gap between the two is noise:

  clean English, clean Russian,     FLEURS outside the frozen 200 clips (trials/sets.py fleurs_gate), from
  the two pooled, and Russian       Ultra's 4-bit and 5-bit files in research/scorecard/results. As a second,
  punctuation and capitals          wider pair: Ultra against Parakeet v3, a model of the same family that differs
                                    on many more clips, with its own gap taken out.

For each it prints the gap, the range that holds 95% of it when the set is drawn again 2,000 times, half
that range's width, the refused loss from trials.json, whether the set is large enough, and the share of
runs of an unchanged model that would pass: the draws moved so that their middle is zero, each read as the
rule reads it. What is drawn is a sentence, with every reading of it (intervals.group_key). The guards
whose sets have no second transcript on this Mac are listed as not measured; part 1 measures them on the
card (report.py --margins final-x0.01). Two test sets are measured only to show the size of the problem:
quiet speech on 200 clips, and Google's recordings by speaker.
"""
from __future__ import annotations

import argparse
import gzip
import json
import math
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))

import intervals  # noqa: E402
import measure  # noqa: E402
import run  # noqa: E402

REPO = HERE.parents[3]
STORED = REPO / "research/scorecard/results"
BOARDS = Path.home() / ".openramble/voice/boards"
SCORECARD = Path.home() / ".openramble/voice/scorecard-root/scorecard-inputs.json"
PAIRS = {"the same weights in 4 bits and in 5 bits": ("parakeet-ultra-q4km", "parakeet-ultra-q5km"),
         "Ultra and Parakeet v3, a model that differs on many more clips, with its own gap taken out": ("parakeet-ultra-q4km", "v3-joint-f16")}


def lines(path: Path) -> dict:
    return {(r.get("id") or r.get("fixture")): r.get("text", "") for r in map(json.loads, path.read_text().splitlines()) if r}


def stored(name: str) -> dict:
    return {r["fixture"]: r.get("text", "") for r in map(json.loads, gzip.open(STORED / f"{name}.observations.jsonl.gz", "rt"))
            if r.get("suite") == "fleurs-full"}


def read(strata, statistic, loss: float | None, good: str = "below") -> dict:
    """The gap with its margin, and how a guard that refuses `loss` would read an unchanged model on this set."""
    value, margin = intervals.spread(strata, statistic, run.DRAWS)
    half = (margin[1] - margin[0]) / 2
    out = {"clips": strata.clips, "groups": sum(len(rows) for rows in strata), "by": strata.by, "gap": round(value, 3),
           "margin": [round(x, 3) for x in margin], "half_width": round(half, 3)}
    if loss is not None:
        centred = [v - value for v in intervals.drawn(strata, statistic, run.DRAWS)]         # an unchanged model: no true gap
        passes = sum((v + half <= loss) if good == "below" else (v - half >= -loss) for v in centred) / len(centred)
        out.update(refused_loss=loss, large_enough=half <= loss / 2 + 1e-9, unchanged_runs_that_pass=round(passes, 3),
                   needs_times_the_clips=round((half / (loss / 2)) ** 2, 2))
    return out


def differing(a: dict, b: dict, name: str, languages: list[str]) -> int:
    first, second = (run.each(scores[name], "errors", "words") for scores in (a, b))
    return sum(first[language][clip][1] != second[language][clip][1] for language in languages for clip in first[language] if clip in second[language])


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--out", type=Path, default=HERE / "gate_margins.json")
    args = parser.parse_args()
    config = json.loads((HERE / "trials.json").read_text())
    clean = {c["languages"][0]: c for c in config["trials"]["T2"]["rule"] + config["trials"]["T6"]["rule"] if c["check"] == "delta" and "fleurs_gate" in c.get("sets", [])}
    marks = next(c for c in config["trials"]["T2"]["rule"] if c["check"] == "punctuation")
    pooled = config["combined"]["gate"][0]
    inputs = json.loads(SCORECARD.read_text())
    sentences = {c["reference"] for c in inputs["fleurs"]}                   # sets.fleurs_gate_clips, which needs numpy to import
    clips = [c for c in inputs["fleurs_full"] if c["reference"] not in sentences]
    out: dict = {"draws": run.DRAWS, "seed": intervals.SEED, "set": f"fleurs_gate, {len(clips)} clips", "guards": {}, "wider_pair": {}, "not_measured": [], "for_scale": {}}

    def show(name: str, entry: dict, unit: str = "points") -> None:
        loss = f"   refuses {entry['refused_loss']:g}: {'large enough' if entry['large_enough'] else 'TOO SMALL, needs ' + str(entry['needs_times_the_clips']) + ' times the clips'}, an unchanged model passes {entry['unchanged_runs_that_pass'] * 100:.0f}% of runs" if "refused_loss" in entry else ""
        print(f"{name:44s} {entry['clips']:5d} clips in {entry['groups']:4d} {entry['by']:9s} {entry['gap']:+.2f} [{entry['margin'][0]:+.2f}, {entry['margin'][1]:+.2f}] {unit}, half {entry['half_width']:.2f}{loss}", flush=True)

    for pair, (first, second) in PAIRS.items():
        target = out["guards"] if first.endswith("q4km") and second.endswith("q5km") else out["wider_pair"]
        print(f"\n{pair}", flush=True)
        a, b = ({"fleurs_gate": measure.words(clips, stored(model))} for model in (first, second))
        for language, name in (("en", "clean English"), ("ru", "clean Russian")):
            strata = run.paired(a, b, ["fleurs_gate"], [language], "errors", "words")
            target[name] = {"pair": pair, "clips_that_differ": differing(a, b, "fleurs_gate", [language]),
                            **read(strata, run.gap_points, clean[language]["max_points"])}
            show(name, target[name])
        strata = run.paired(a, b, ["fleurs_gate"], ["en", "ru"], "errors", "words")
        target["clean English and Russian pooled"] = {"pair": pair, "clips_that_differ": differing(a, b, "fleurs_gate", ["en", "ru"]),
                                                      **read(strata, run.gap_points, pooled["max_points"])}
        show("clean English and Russian pooled", target["clean English and Russian pooled"])
        russian = [c for c in clips if c["language"] == "ru"]
        a, b = ({"fleurs_gate": measure.punctuation(russian, stored(model))} for model in (first, second))
        strata = run.paired(a, b, ["fleurs_gate"], ["ru"], "p_tp", "p_fp", "p_fn", "c_tp", "c_fp", "c_fn")
        found = {}
        for label, at in (("punctuation", 0), ("capitals", 3)):
            def fall(sums, at=at):
                s = run.total(sums)
                return (run.f1(*s[6 + at:9 + at]) - run.f1(*s[at:at + 3])) * 100
            found[label] = read(strata, fall, marks["max_drop_points"], good="above")
            show(f"Russian {label} F1", found[label])
        worse = max(found.values(), key=lambda entry: entry["half_width"])            # the rule passes only when both do
        target["Russian punctuation and capitals"] = {"pair": pair, **worse, "punctuation": found["punctuation"], "capitals": found["capitals"]}

    for name, why in (("clean speech with FLEURS validation added", "fleurs-dev-en and fleurs-dev-ru are built on the server; they add about 390 and 360 clips to each language"),
                      ("recorded speech in quiet (watched)", "the gate part of Google's recordings has one transcript here, and 15 English and 6 Russian speakers"),
                      ("words kept on joined clips, the guard of T1", "step9 has one transcript here"),
                      ("bad takes with a voice in the pauses, the guard of T4", "the crowd gate is still being built"),
                      ("English words kept in Latin letters, the guard of T2", "ru-mixed-gate comes from the data agent"),
                      ("read English, LibriSpeech dev-other, the guard of T6", "the set is built on the server"),
                      ("the 23 other languages pooled", "the sets are built on the server"),
                      ("words a minute where nobody speaks", "the recorded sounds come from the boards agent"),
                      ("clips in the wrong alphabet", "the gate sets have one transcript here"),
                      ("the Russian gate sets pooled, and the crowd gate pooled, of the part 3 rule", "no second transcript here")):
        out["not_measured"].append({"guard": name, "why": why})

    print("\ntest sets, only to show the size of the problem (no rule reads them)", flush=True)
    second = Path.home() / ".openramble/voice/train/trials/margins/ultra-f32/quiet30.jsonl"
    if second.exists():
        quiet = json.loads((BOARDS / "noise/inputs.json").read_text())["quiet30"]
        a, b = {"q": measure.words(quiet, lines(BOARDS / "noise/out/ultra-quiet30.jsonl"))}, {"q": measure.words(quiet, lines(second))}
        out["for_scale"]["quiet speech, 200 clips, 4 bits against full precision"] = read(run.paired(a, b, ["q"], ["en", "ru"], "errors", "words"), run.gap_points, None)
        show("quiet speech 30 dB down, 200 clips", out["for_scale"]["quiet speech, 200 clips, 4 bits against full precision"])
    files = [BOARDS / "svq/out" / model / "en_background_speech_sample.jsonl" for model in ("ultra", "ultra-f32-torch")]
    if all(f.exists() for f in files):
        sample = json.loads((BOARDS / "svq/inputs.json").read_text())["en_background_speech_sample"]
        a, b = ({"s": measure.words(sample, lines(f))} for f in files)
        out["for_scale"]["Google's recordings with people behind, English sample, 4 bits against full precision"] = read(
            run.paired(a, b, ["s"], ["en"], "errors", "words"), run.gap_points, None)
        show("Google's recordings, English sample", out["for_scale"]["Google's recordings with people behind, English sample, 4 bits against full precision"])
    # Model 1's deciding gain: bad takes with a far voice before or after the speaker, three conditions and two languages
    # pooled. The gate has one transcript of these conditions so far, so the size of the gain it can show is taken from
    # the 200-clip test, where Ultra and a rival both have transcripts, and brought to the gate's number of sentences.
    pauses, crowd = ["after15", "after10", "before15"], BOARDS / "crowd"
    files = {model: [crowd / "out" / model / f"{name}.jsonl" for name in pauses] for model in ("ultra", "fluid-speech-pro")}
    if all(f.exists() for group in files.values() for f in group):
        inputs = json.loads((crowd / "inputs.json").read_text())
        a, b = ({name: measure.crowd(inputs[name], lines(f), name) for name, f in zip(pauses, files[model])} for model in files)
        strata = run.paired(a, b, pauses, ["en", "ru"], "bad", "clip")

        def fewer(sums):
            first_bad, first_clips, bad, clips = run.total(sums)
            return 100.0 * (bad / clips - first_bad / first_clips)
        found = read(strata, fewer, None)
        gate = json.loads((BOARDS / "crowd-gate/inputs.json").read_text()) if (BOARDS / "crowd-gate/inputs.json").exists() else {}
        sentences = len({c["reference"] for name in pauses for c in gate.get(name, [])})
        if sentences:
            found["gate_sentences"] = sentences
            found["gate_half_width"] = round(found["half_width"] * (found["groups"] / sentences) ** 0.5, 2)
        out["for_scale"]["model 1's deciding gain, on the 200-clip test: Fluid Speech Pro's bad takes minus Ultra's, points of takes"] = found
        show("bad takes, three conditions, 200-clip test", found, "points of takes")
        if sentences:
            print(f"{'':44s} on the gate's {sentences} sentences the half-width is about {found['gate_half_width']:.1f} points of takes: "
                  "a gain must be larger than that to be shown", flush=True)
    args.out.write_text(json.dumps(out, indent=1, ensure_ascii=False) + "\n")
    print(f"-> {args.out}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
