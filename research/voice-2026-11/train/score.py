#!/usr/bin/env python3
"""Score transcripts the way every number in this project is scored.

The normalization and the WER code are the scorecard's own
(scripts/scorecard/scorecard.py: norm, wer_counts), imported, not copied.
jiwer must be 4.0.0, which NeMo's environment cannot hold, so run this with uv:

    uv run --quiet --with jiwer==4.0.0 python score.py wer   <name>=<file.jsonl[:field]> ...
    uv run --quiet --with jiwer==4.0.0 python score.py same  <name>=<file[:field]> <name>=<file[:field]>

A file is a JSON-lines file with `id` (or `fixture`) and a text field (`text` by
default), or the special name `shipped`, which is the stored result of the shipped
model: research/scorecard/results/runtime-main-ultra-q4km.observations.jsonl.gz.
"""
from __future__ import annotations

import argparse
import gzip
import importlib.util
import json
import os
import sys
from pathlib import Path

REPO = Path(__file__).resolve().parents[3]
SHIPPED = REPO / "research/scorecard/results/runtime-main-ultra-q4km.observations.jsonl.gz"


def scorecard():
    spec = importlib.util.spec_from_file_location("openramble_scorecard", REPO / "scripts/scorecard/scorecard.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    from importlib.metadata import version

    if version("jiwer") != "4.0.0":
        sys.exit(f"jiwer {version('jiwer')} found, the scorecard's numbers need 4.0.0 (run through uv, see the top of this file)")
    return module


def clips(suite: str) -> dict:
    path = Path(os.environ.get("SCORECARD_INPUTS",
                               Path.home() / ".openramble/voice/scorecard-root/scorecard-inputs.json"))
    return {clip["id"]: clip for clip in json.loads(path.read_text())[suite]}


def load(spec: str, suite: str) -> tuple[str, dict]:
    name, _, source = spec.partition("=")
    source = source or name
    if source == "shipped":
        stored = "fleurs-full" if suite == "fleurs_full" else suite
        rows = [json.loads(line) for line in gzip.open(SHIPPED, "rt")]
        return name, {r["fixture"]: r.get("text", "") for r in rows if r.get("suite") == stored}
    path, _, field = source.partition(":")
    rows = [json.loads(line) for line in Path(path).expanduser().read_text().splitlines() if line.strip()]
    return name, {r.get("id") or r.get("fixture"): r.get(field or "text", "") for r in rows}


def wer_table(card, specs, suite):
    by_id = clips(suite)
    out = {}
    for spec in specs:
        name, texts = load(spec, suite)
        entry = {"clips": len(texts)}
        for language in ("en", "ru"):
            pairs = [(by_id[k]["reference"], t) for k, t in texts.items() if k in by_id and by_id[k]["language"] == language]
            entry[language] = card.wer_counts(pairs)
        words = sum(entry[x]["reference_words"] for x in ("en", "ru") if entry[x])
        errors = sum(entry[x]["wer"] * entry[x]["reference_words"] for x in ("en", "ru") if entry[x])
        entry["pooled_wer"] = errors / words if words else None
        out[name] = entry
    return out


def same(card, spec_a, spec_b, suite, show=0):
    by_id = clips(suite)
    name_a, a = load(spec_a, suite)
    name_b, b = load(spec_b, suite)
    shared = sorted(a.keys() & b.keys())
    out = {"a": name_a, "b": name_b, "compared": len(shared)}
    differing = []
    for language in ("en", "ru"):
        keys = [k for k in shared if k in by_id and by_id[k]["language"] == language]
        normalized = sum(card.norm(a[k]) == card.norm(b[k]) for k in keys)
        out[language] = {"compared": len(keys), "normalized_identical": normalized,
                         "exact_identical": sum(a[k] == b[k] for k in keys)}
        differing += [k for k in keys if card.norm(a[k]) != card.norm(b[k])]
    out["normalized_identical"] = sum(out[x]["normalized_identical"] for x in ("en", "ru"))
    out["exact_identical"] = sum(out[x]["exact_identical"] for x in ("en", "ru"))
    out["differing"] = differing
    if show:
        out["examples"] = [{"id": k, name_a: a[k], name_b: b[k]} for k in differing[:show]]
    return out


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("command", choices=["wer", "same"])
    parser.add_argument("specs", nargs="+")
    parser.add_argument("--suite", default="fleurs")
    parser.add_argument("--show", type=int, default=0, help="same: print this many differing pairs")
    parser.add_argument("--out", type=Path, default=None)
    args = parser.parse_args()
    card = scorecard()
    if args.command == "wer":
        result = wer_table(card, args.specs, args.suite)
        for name, entry in result.items():
            parts = [f"{language} {entry[language]['wer'] * 100:.2f}% ({entry[language]['n']} clips)"
                     for language in ("en", "ru") if entry[language]]
            print(f"{name:34s} " + "  ".join(parts))
    else:
        if len(args.specs) != 2:
            parser.error("same takes exactly two files")
        result = same(card, args.specs[0], args.specs[1], args.suite, args.show)
        print(f"{result['a']} vs {result['b']}: identical after normalization {result['normalized_identical']}/"
              f"{result['compared']} (en {result['en']['normalized_identical']}/{result['en']['compared']}, "
              f"ru {result['ru']['normalized_identical']}/{result['ru']['compared']}), "
              f"identical character for character {result['exact_identical']}/{result['compared']}")
        for example in result.get("examples", []):
            print(json.dumps(example, ensure_ascii=False, indent=1))
    if args.out:
        args.out.parent.mkdir(parents=True, exist_ok=True)
        args.out.write_text(json.dumps(result, ensure_ascii=False, indent=1) + "\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
