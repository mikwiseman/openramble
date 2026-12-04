#!/usr/bin/env python3
"""Score every model's transcripts with the scorecard's own measures.

Word errors are train/score.py's: the scorecard's `norm` and `wer_counts`
(jiwer 4.0.0), imported through score.py, never copied. score.py's table knows
only English and Russian, so the per-language loop is here and calls the same
`wer_counts` for Hebrew too. Punctuation and capitals use the scorecard's own
`punctuation_and_case`, on the FLEURS sets, whose references are written text.

    uv run --quiet --with jiwer==4.0.0 python tally.py [model ...]

Writes results/<model>.json and prints one line per model and set.
"""
from __future__ import annotations

import importlib.util
import json
import sys

from common import EXPECTED_SCRIPT, HERE, OUT, RESULTS, SETS, clips, read_jsonl, script_of

spec = importlib.util.spec_from_file_location("train_score", HERE.parent / "train" / "score.py")
train_score = importlib.util.module_from_spec(spec)
spec.loader.exec_module(train_score)
card = train_score.scorecard()  # checks jiwer 4.0.0

PUNCTUATED = {"en_fleurs", "ru_fleurs", "he_fleurs"}


def score_set(set_name: str, rows: list[dict]) -> dict:
    refs = {r["id"]: r["reference"] for r in clips(set_name)}
    texts = {r["id"]: r.get("text", "") for r in rows if r["id"] in refs}
    pairs = [(refs[k], texts[k]) for k in refs if k in texts]
    if not pairs:
        return {"clips": len(refs), "scored": 0, "error": "no transcripts"}
    entry = {"clips": len(refs), "scored": len(pairs), **card.wer_counts(pairs)}
    language = SETS[set_name][2]
    empty = wrong = runaway = digits = 0
    with_marks = with_capitals = 0
    for reference, hypothesis in pairs:
        # The scorecard does not normalize numbers: "100%" against "one-hundred percent" is three errors.
        digits += any(c.isdigit() for c in hypothesis) and not any(c.isdigit() for c in reference)
        ref_words, hyp_words = card.norm(reference).split(), card.norm(hypothesis).split()
        empty += bool(ref_words) and not hyp_words
        script = script_of(hypothesis)
        wrong += script is not None and script != EXPECTED_SCRIPT[language]
        runaway += len(hyp_words) > 2 * len(ref_words) + 2
        with_marks += any(c in hypothesis for c in ",.?!")
        with_capitals += any(c.isupper() for c in hypothesis)
    entry.update({"empty": empty, "wrong_script": wrong, "runaway": runaway, "digits_where_reference_spells": digits,
                  "share_with_punctuation": with_marks / len(pairs) if pairs else None,
                  "share_with_capitals": with_capitals / len(pairs) if pairs else None})
    if set_name.startswith("voice"):
        # The second voice is clip (i + 37) mod n of the same list (boards/noise_conditions.py),
        # cut or repeated to the clip's length. Count clips whose text is nearer that voice's words.
        import jiwer
        order = clips(set_name)
        followed = 0
        for i, row in enumerate(order):
            hypothesis = card.norm(texts.get(row["id"], ""))
            if not hypothesis:
                continue
            other = order[(i + 37) % len(order)]["reference"]
            followed += jiwer.wer(card.norm(other), hypothesis) < jiwer.wer(card.norm(row["reference"]), hypothesis)
        entry["followed_other_voice"] = followed
    if set_name in PUNCTUATED:
        # The same scoring on the clips whose reference holds no digit: number formatting
        # (digits against spelled words) cannot count there.
        plain = [(r, h) for r, h in pairs if not any(c.isdigit() for c in r)]
        entry["no_digit_clips"] = len(plain)
        entry["no_digit_wer"] = card.wer_counts(plain)["wer"] if plain else None
        pc = card.punctuation_and_case(pairs)
        entry["punctuation_micro_f1"] = pc["punctuation"]["micro_f1"]
        entry["comma_f1"] = pc["punctuation"]["comma"]["f1"]
        entry["capitalization_f1"] = pc["capitalization"]["f1"]
    return entry


def tally(name: str) -> dict:
    folder = OUT / name
    runs = json.loads((folder / "runs.json").read_text()) if (folder / "runs.json").exists() else {}
    result = {"model": name, "file": runs.get("_model"), "sets": {}}
    for set_name in SETS:
        path = folder / f"{set_name}.jsonl"
        run = runs.get(set_name, {})
        if not path.exists():
            if run:
                result["sets"][set_name] = {"error": run.get("error", "no transcripts")}
            continue
        entry = score_set(set_name, read_jsonl(path))
        for key in ("wall_seconds", "compute_seconds", "audio_seconds", "seconds_per_audio_hour",
                    "max_rss_bytes", "peak_footprint_bytes", "backend", "hint", "extra", "error"):
            if key in run:
                entry[key] = run[key]
        for key in ("peak_rss_bytes", "mps_bytes", "device", "decoder"):  # PyTorch and Swift runners
            if key in run:
                entry[key] = run[key]
        result["sets"][set_name] = entry
    done = [e for e in result["sets"].values() if e.get("compute_seconds") and e.get("audio_seconds")]
    if done:
        result["seconds_per_audio_hour"] = (sum(e["compute_seconds"] for e in done)
                                            / sum(e["audio_seconds"] for e in done) * 3600)
        result["peak_footprint_bytes"] = max(e.get("peak_footprint_bytes") or 0 for e in done) or None
        result["max_rss_bytes"] = max(e.get("max_rss_bytes") or 0 for e in done) or None
    RESULTS.mkdir(parents=True, exist_ok=True)
    (RESULTS / f"{name}.json").write_text(json.dumps(result, ensure_ascii=False, indent=1) + "\n")
    return result


def main() -> int:
    names = sys.argv[1:] or sorted(p.name for p in OUT.iterdir() if p.is_dir())
    for name in names:
        result = tally(name)
        for set_name, e in result["sets"].items():
            if "wer" not in e:
                print(f"{name:34s} {set_name:15s} {e.get('error', '')[:120]}")
                continue
            extra = f" punct {e['punctuation_micro_f1']:.2f}" if e.get("punctuation_micro_f1") is not None else ""
            print(f"{name:34s} {set_name:15s} {e['wer'] * 100:6.2f}%  n={e['scored']:4d} empty={e['empty']} "
                  f"wrong={e['wrong_script']} runaway={e['runaway']}{extra}")
        if result.get("seconds_per_audio_hour"):
            print(f"{name:34s} speed {result['seconds_per_audio_hour']:.0f} s per audio hour")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
