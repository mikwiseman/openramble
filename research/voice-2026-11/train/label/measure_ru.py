#!/usr/bin/env python3
"""How clean the Russian labels are: the label rule measured on test sets with human references.

    uv run --quiet --with jiwer==4.0.0 python label/measure_ru.py --labels-root DIR --inputs inputs.json \
        [--out label/results/rule-ru.json] [--suites ruls golos_farfield golos_crowd sova_devices]

DIR/<suite>/labels.jsonl, check.jsonl, ultra.jsonl and english.jsonl are label_ru.py's outputs for each set
and inputs.json holds the references (~/.openramble/voice/boards/ru/inputs.json). For each set it reports the
share of clips merge_ru's rule keeps (--check e2e or whisper, as merge_ru.py), how many kept
labels are in the written form, the word errors of the kept labels against the references,
and the word errors of the plain variant on the dropped clips, with the scorecard's own normalization and
WER (score.py's, hence jiwer 4.0.0). It also counts the kept labels that hold an English word in Latin
letters, and scores the kept labels a second time with those words left out on both sides
(wer_kept_labels_numbers_read_without_english): the references of these sets spell such words in
Cyrillic letters ("ютуб"), so the scorecard counts a correct "YouTube" as an error. Where most references carry punctuation, it also scores
the kept labels' punctuation and capitals with the scorecard's measure.
"""
from __future__ import annotations

import argparse
import importlib.util
import json
import re
from pathlib import Path

from merge_ru import keys, label, sounds_alike

HERE = Path(__file__).resolve().parent
SUITES = ["ruls", "golos_farfield", "golos_crowd", "sova_devices"]


def scorecard():
    spec = importlib.util.spec_from_file_location("pilot_score", HERE.parent / "score.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module.scorecard()


NOTE = ("The kept labels write every number both teachers agree on in digits, as the variant with punctuation "
        "wrote it, and the references spell numbers out, so the scorecard counts each such number as errors: "
        "wer_kept_labels rises for that reason alone. wer_kept_labels_numbers_read scores the same pairs with every "
        "number on both sides first read into its digits by merge_ru's number reader; its word count is lower, because "
        "a run of number words counts as one word.")


def numbers_read(text: str) -> str:
    """The text with every number read into its digits, one word per number."""
    return " ".join(key.lstrip("#") for key in keys(text))


def english(text: str) -> list[str]:
    return re.findall(r"[A-Za-z]{2,}", text)


def without_english(reference: str, hypothesis: str) -> tuple[str, str]:
    """The pair with the label's English words taken out, and as many words taken out of the reference:
    the ones that sound like them, or, where none does, nothing. A label without English words is
    scored as it is."""
    words = [word for word in english(hypothesis) if word.lower() != "no"]
    if not words:
        return reference, hypothesis
    kept = reference.split()
    for word in words:
        twin = next((k for k, other in enumerate(kept) if sounds_alike(word.lower(), other.lower().strip(".,?!:;"))), None)
        if twin is not None:
            del kept[twin]
    return " ".join(kept), " ".join(word for word in hypothesis.split() if not re.search("[A-Za-z]{2,}", word))


def rate(entry) -> float | None:
    return None if entry is None else round(entry["wer"] * 100, 2)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--labels-root", type=Path, required=True)
    parser.add_argument("--inputs", type=Path, required=True)
    parser.add_argument("--suites", nargs="+", default=SUITES)
    parser.add_argument("--check", choices=["e2e", "whisper"], default="e2e")
    parser.add_argument("--max-diff", type=float, default=0.05, help="--check e2e, as merge_ru.py")
    parser.add_argument("--max-wer", type=float, default=0.05)
    parser.add_argument("--out", type=Path, default=HERE / "results" / "rule-ru.json")
    args = parser.parse_args()
    card = scorecard()
    inputs = json.loads(args.inputs.read_text())
    result, pooled = {}, {"kept": [], "dropped": [], "all_plain": [], "all_e2e": []}
    for suite in args.suites:
        reference = {clip["id"]: clip["reference"] for clip in inputs[suite]}
        rows = [json.loads(line) for line in (args.labels_root / suite / "labels.jsonl").read_text().splitlines() if line.strip()]
        checks = ({r["id"]: r for r in map(json.loads, (args.labels_root / suite / "check.jsonl").read_text().splitlines())}
                  if args.check == "whisper" else {})
        ultra_path = args.labels_root / suite / "ultra.jsonl"
        ultras = ({r["id"]: r.get("text") for r in map(json.loads, ultra_path.read_text().splitlines()) if not r.get("error")}
                  if ultra_path.exists() else {})
        third_path = args.labels_root / suite / "english.jsonl"
        thirds = ({r["id"]: r.get("text") for r in map(json.loads, third_path.read_text().splitlines()) if not r.get("error")}
                  if third_path.exists() else {})
        kept, dropped, reasons, forms = [], [], {}, {}
        for row in rows:
            check = checks.get(row["id"], {"text": "", "error": "not checked"}) if args.check == "whisper" else {}
            if row.get("plain_error") or row.get("e2e_error") or check.get("error"):
                text, form, reason = None, None, "error"
            elif args.check == "e2e":
                text, form, reason = label(row["plain"], row["e2e"], row["e2e"], args.max_diff, ultras.get(row["id"]),
                                           thirds.get(row["id"]))
            else:
                text, form, reason = label(row["plain"], row["e2e"], check["text"], args.max_wer, ultras.get(row["id"]))
            if text is None:
                reasons[reason] = reasons.get(reason, 0) + 1
                dropped.append((reference[row["id"]], row["plain"]))
            else:
                forms[form] = forms.get(form, 0) + 1
                kept.append((reference[row["id"]], text))
        all_plain = [(reference[row["id"]], row["plain"]) for row in rows]
        all_e2e = [(reference[row["id"]], row["e2e"]) for row in rows]
        punctuated = sum(any(mark in ref for mark in ".,?") for ref in reference.values()) / len(reference)
        entry = {"clips": len(rows), "kept": len(kept), "kept_share": round(len(kept) / len(rows), 4), "dropped": reasons,
                 "forms": forms,
                 "kept_with_digits": sum(any(c.isdigit() for c in label) for _, label in kept),
                 "kept_with_english_words": sum(bool(english(label)) for _, label in kept),
                 "wer_kept_labels": card.wer_counts(kept),
                 "wer_kept_labels_numbers_read": card.wer_counts([(numbers_read(r), numbers_read(h)) for r, h in kept]),
                 "wer_kept_labels_numbers_read_without_english": card.wer_counts(
                     [without_english(numbers_read(r), numbers_read(h)) for r, h in kept]),
                 "wer_dropped_plain": card.wer_counts(dropped),
                 "wer_all_plain": card.wer_counts(all_plain), "wer_all_e2e": card.wer_counts(all_e2e),
                 "references_with_punctuation": round(punctuated, 3)}
        if punctuated >= 0.5:
            entry["punctuation_kept_labels"] = card.punctuation_and_case(kept)
        result[suite] = entry
        pooled["kept"] += kept
        pooled["dropped"] += dropped
        pooled["all_plain"] += all_plain
        pooled["all_e2e"] += all_e2e
        print(f"{suite:15s} kept {len(kept):3d}/{len(rows)} ({len(kept) / len(rows):.1%})  WER kept labels "
              f"{rate(entry['wer_kept_labels'])}% as scored, {rate(entry['wer_kept_labels_numbers_read'])}% numbers read  "
              f"dropped (plain) {rate(entry['wer_dropped_plain'])}%  all plain {rate(entry['wer_all_plain'])}%")
    clips = len(pooled["all_plain"])
    result["pooled"] = {"clips": clips, "kept": len(pooled["kept"]), "kept_share": round(len(pooled["kept"]) / clips, 4),
                        "kept_with_digits": sum(any(c.isdigit() for c in label) for _, label in pooled["kept"]),
                        "kept_with_english_words": sum(bool(english(label)) for _, label in pooled["kept"]),
                        "wer_kept_labels_numbers_read_without_english": card.wer_counts(
                            [without_english(numbers_read(r), numbers_read(h)) for r, h in pooled["kept"]]),
                        "wer_kept_labels": card.wer_counts(pooled["kept"]),
                        "wer_kept_labels_numbers_read": card.wer_counts([(numbers_read(r), numbers_read(h))
                                                                         for r, h in pooled["kept"]]),
                        "wer_dropped_plain": card.wer_counts(pooled["dropped"]),
                        "wer_all_plain": card.wer_counts(pooled["all_plain"]),
                        "wer_all_e2e": card.wer_counts(pooled["all_e2e"])}
    entry = result["pooled"]
    print(f"{'pooled':15s} kept {entry['kept']}/{clips} ({entry['kept_share']:.1%})  WER kept labels "
          f"{rate(entry['wer_kept_labels'])}% as scored, {rate(entry['wer_kept_labels_numbers_read'])}% numbers read  "
          f"dropped (plain) {rate(entry['wer_dropped_plain'])}%  all plain {rate(entry['wer_all_plain'])}%")
    rule = (f"merge_ru.label: e2e within {args.max_diff:.0%} of RNNT's units" if args.check == "e2e"
            else f"merge_ru.label: Whisper large-v3-turbo within {args.max_wer:.0%} of RNNT")
    result = {"note": NOTE, "rule": rule, **result}
    args.out.parent.mkdir(parents=True, exist_ok=True)
    args.out.write_text(json.dumps(result, ensure_ascii=False, indent=1) + "\n")
    print(f"wrote {args.out}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
