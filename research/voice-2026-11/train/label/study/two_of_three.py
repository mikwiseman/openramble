#!/usr/bin/env python3
"""Which third model the English label rule should take, measured on clips that people transcribed.

    python3 label/study/two_of_three.py        (standard library and the scorecard's norm; no model runs)

label_en.py keeps a clip when two of three models agree (label_en.pick). The first two are
Qwen3-ASR 1.7B and TheStage's Whisper. This script tries each candidate for the third on the
teacher bake-off's transcripts (../../teachers/, in ~/.openramble/voice/teachers/out): the 647
English FLEURS test clips, and 100 of them under pink noise and 100 with a second voice 5 dB
under the speaker. For every candidate it gives the share of clips kept, the word errors of the
kept labels against the human references, how far Ultra is from those references on the kept
clips (what training can still teach), and the same for the clips the third model adds to the
old rule of the pair. Words are compared as everywhere in this project, with the scorecard's norm.

Writes results/rule-en.json and prints the table.
"""
from __future__ import annotations

import json
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
LABEL = HERE.parent
sys.path.insert(0, str(LABEL))
sys.path.insert(0, str(LABEL.parent.parent / "teachers"))

from common import OUT, clips  # noqa: E402
from label_en import norm, pick, word_errors  # noqa: E402

SETS = ("en_fleurs", "pink5_en", "voice5_en")
THIRDS = ("cohere-transcribe", "canary-1b-v2", "canary-qwen-2.5b", "whisper-large-v3", "whisper-large-v3-turbo",
          "fluid-speech-pro", "voxtral-mini-4b-realtime", "ultra-q4km-cpu")
MAX_WER = 0.05


def texts(model: str, name: str) -> dict[str, str]:
    path = OUT / model / f"{name}.jsonl"
    return {r["id"]: r.get("text", "") for r in map(json.loads, path.read_text().splitlines())} if path.exists() else {}


def errors(pairs: list[tuple[str, str]]) -> float | None:
    """Pooled word error rate of (reference, text) pairs."""
    words = sum(len(norm(reference).split()) for reference, _ in pairs)
    return sum(word_errors(norm(reference).split(), norm(text).split()) for reference, text in pairs) / words if words else None


def measure(rows: list[dict], third: str | None) -> dict:
    kept = []
    for row in rows:
        writer, agreed, _ = pick(row["qwen"], row["check"], row["thirds"].get(third) if third else None, MAX_WER)
        if writer:
            kept.append({**row, "writer": writer, "agreed": agreed, "label": row[writer]})
    pair = {row["id"] for row in rows if pick(row["qwen"], row["check"], None, MAX_WER)[0]}
    added = [row for row in kept if row["id"] not in pair]

    def part(items: list[dict]) -> dict:
        return {"clips": len(items), "label_errors": errors([(r["reference"], r["label"]) for r in items]),
                "ultra_errors": errors([(r["reference"], r["ultra"]) for r in items]),
                "clips_where_ultra_differs_from_the_label": sum(norm(r["ultra"]) != norm(r["label"]) for r in items)}

    out = {"kept_share": len(kept) / len(rows), **part(kept), "added_to_the_pair_rule": part(added),
           "added_written_by_the_check_model": part([r for r in added if r["writer"] == "check"]), "by_set": {}}
    for name in SETS:
        of_set = [r for r in rows if r["set"] == name]
        out["by_set"][name] = {"kept_share": sum(r["set"] == name for r in kept) / len(of_set),
                               **part([r for r in kept if r["set"] == name])}
    return out


def main() -> int:
    rows = []
    for name in SETS:
        qwen, check, ultra = texts("qwen3-asr-1.7b", name), texts("thewhisper-large-v3-turbo", name), texts("ultra-q4km-cpu", name)
        thirds = {model: texts(model, name) for model in THIRDS}
        for clip in clips(name):
            key = clip["id"]
            rows.append({"id": f"{name}/{key}", "set": name, "reference": clip["reference"], "qwen": qwen[key], "check": check[key],
                         "ultra": ultra[key], "thirds": {m: t[key] for m, t in thirds.items() if key in t}})
    result = {"what": "label_en.pick at 5% on the teacher bake-off's English transcripts: 647 FLEURS test clips, 100 under pink "
                      "noise, 100 with a second voice. Label errors are against the human references.",
              "clips": len(rows), "all_ultra_errors": errors([(r["reference"], r["ultra"]) for r in rows]),
              "pair_rule": measure(rows, None), "third": {}}
    for model in THIRDS:
        if all(model in row["thirds"] for row in rows):
            result["third"][model] = measure(rows, model)
            result["third"][model]["alone"] = errors([(r["reference"], r["thirds"][model]) for r in rows])
    (LABEL / "results" / "rule-en.json").write_text(json.dumps(result, indent=1) + "\n")
    pct = lambda value: "    -" if value is None else f"{value * 100:5.2f}"  # noqa: E731
    print(f"{len(rows)} clips; Ultra on all {pct(result['all_ultra_errors'])}%")
    print(f"{'third model':28} {'kept':>6} {'labels':>7} {'Ultra':>6} | {'added':>5} {'labels':>7} {'Ultra':>6} | "
          f"{'by check':>8} {'labels':>7} | second voice: kept, labels")
    for name, m in [("none (the pair rule)", result["pair_rule"]), *result["third"].items()]:
        added, by_check, voice = m["added_to_the_pair_rule"], m["added_written_by_the_check_model"], m["by_set"]["voice5_en"]
        print(f"{name:28} {m['kept_share'] * 100:5.1f}% {pct(m['label_errors'])}% {pct(m['ultra_errors'])}% | {added['clips']:5d} "
              f"{pct(added['label_errors'])}% {pct(added['ultra_errors'])}% | {by_check['clips']:8d} {pct(by_check['label_errors'])}% | "
              f"{voice['kept_share'] * 100:4.0f}%, {pct(voice['label_errors'])}%")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
