#!/usr/bin/env python3
"""What the Russian label rule does with English words, on a folder label_ru.py wrote.

    $TRAIN_PY label/study/english_words.py --dir DIR [--before OLD/merge_ru.py] [--out results/english-words-ru.json]

DIR holds labels.jsonl, ultra.jsonl and english.jsonl. For the rule in label/merge_ru.py, and for
an earlier copy of that file when --before names one, it counts:

  - the clips kept, and their hours;
  - of the clips where the e2e variant wrote a word in Latin letters, the share kept, and the same
    for the clips where Ultra wrote one;
  - the kept labels that hold a word in Latin letters, and how many such words;
  - the kept clips where Ultra wrote a word in Latin letters and the label holds none. Training on
    those teaches the model to lose a word it writes today.

A word in Latin letters here is any run of Latin letters except GigaAM's "No", which stands for №.
"""
from __future__ import annotations

import argparse
import importlib.util
import json
import re
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
LABEL = HERE.parent
sys.path.insert(0, str(LABEL))

import teachers  # noqa: E402

LATIN = re.compile(r"[A-Za-z]+")


def latin(text: str | None) -> list[str]:
    return [word for word in LATIN.findall(text or "") if word.lower() != "no"]


def rule(path: Path):
    spec = importlib.util.spec_from_file_location(f"merge_ru_{abs(hash(str(path)))}", path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def measure(merge, rows: list[dict], ultras: dict, thirds: dict, max_diff: float) -> dict:
    takes_third = "english" in merge.label.__code__.co_varnames
    kept, reasons = {}, {}
    for row in rows:
        if row.get("plain_error") or row.get("e2e_error"):
            reasons["error"] = reasons.get("error", 0) + 1
            continue
        extra = (thirds.get(row["id"]),) if takes_third else ()
        text, _, reason = merge.label(row["plain"], row["e2e"], row["e2e"], max_diff, ultras.get(row["id"]), *extra)
        if text is None:
            reason = "words differ" if reason == "check differs" else reason
            reasons[reason] = reasons.get(reason, 0) + 1
        else:
            kept[row["id"]] = text
    hours = lambda chosen: sum(row.get("duration") or 0.0 for row in chosen) / 3600  # noqa: E731
    e2e_latin = [row for row in rows if latin(row.get("e2e"))]
    ultra_latin = [row for row in rows if latin(ultras.get(row["id"]))]
    with_latin = [text for text in kept.values() if latin(text)]
    return {"clips": len(rows), "kept": len(kept), "kept_share": len(kept) / len(rows),
            "kept_hours": hours([row for row in rows if row["id"] in kept]), "all_hours": hours(rows),
            "clips_where_e2e_wrote_a_latin_word": len(e2e_latin),
            "of_them_kept": sum(row["id"] in kept for row in e2e_latin),
            "of_them_kept_share": sum(row["id"] in kept for row in e2e_latin) / max(1, len(e2e_latin)),
            "clips_where_ultra_wrote_a_latin_word": len(ultra_latin),
            "of_those_kept": sum(row["id"] in kept for row in ultra_latin),
            "of_those_kept_share": sum(row["id"] in kept for row in ultra_latin) / max(1, len(ultra_latin)),
            "kept_labels_with_a_latin_word": len(with_latin),
            "latin_words_in_kept_labels": sum(len(latin(text)) for text in with_latin),
            "kept_where_ultra_wrote_a_latin_word_and_the_label_has_none":
                sum(row["id"] in kept and not latin(kept[row["id"]]) for row in ultra_latin),
            "dropped": reasons}


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--dir", type=Path, required=True)
    parser.add_argument("--before", type=Path, help="an earlier copy of merge_ru.py to compare with")
    parser.add_argument("--max-diff", type=float, default=0.05)
    parser.add_argument("--out", type=Path, default=LABEL / "results" / "english-words-ru.json")
    args = parser.parse_args()
    rows = list(teachers.read_rows(args.dir / "labels.jsonl", repair=False).values())
    texts = lambda name: {key: row.get("text") for key, row in teachers.read_rows(args.dir / name, repair=False).items()  # noqa: E731
                          if not row.get("error")}
    ultras, thirds = texts("ultra.jsonl"), texts("english.jsonl")
    result = {"what": "merge_ru.py's rule on the YouTube study clips, counted by label/study/english_words.py",
              "third_model_heard": len(thirds)}
    if args.before:
        result["before"] = measure(rule(args.before), rows, ultras, thirds, args.max_diff)
    result["after"] = measure(rule(LABEL / "merge_ru.py"), rows, ultras, thirds, args.max_diff)
    args.out.write_text(json.dumps(result, ensure_ascii=False, indent=1) + "\n")
    for name in ("before", "after"):
        if name in result:
            r = result[name]
            print(f"{name:6s} kept {r['kept']}/{r['clips']} ({r['kept_share']:.1%}), {r['kept_hours']:.2f} h; clips with a Latin "
                  f"word of e2e kept {r['of_them_kept']}/{r['clips_where_e2e_wrote_a_latin_word']} ({r['of_them_kept_share']:.1%}), "
                  f"of Ultra {r['of_those_kept']}/{r['clips_where_ultra_wrote_a_latin_word']} ({r['of_those_kept_share']:.1%}); "
                  f"labels with a Latin word {r['kept_labels_with_a_latin_word']}; Ultra's Latin word lost in "
                  f"{r['kept_where_ultra_wrote_a_latin_word_and_the_label_has_none']} kept clips; dropped {r['dropped']}")
    print(f"wrote {args.out}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
