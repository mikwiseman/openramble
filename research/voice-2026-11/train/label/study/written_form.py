#!/usr/bin/env python3
"""Every kept Russian label in written form: what the change in merge_ru.py does, before and after.

Before: a clip whose two GigaAM variants differed in a word (within 5% of RNNT's units) kept
RNNT's plain words, lower case without punctuation. After: RNNT's words in e2e's written form
over an alignment, or Ultra's where e2e has no punctuation or is too far, or the clip is
dropped (merge_ru.label).

    uv run --quiet --with jiwer==4.0.0 python label/study/written_form.py

  * Test sets with human references (the teacher bake-off's transcripts: GigaAM's two
    variants and Ultra, Q4_K_M on the CPU): the four board sets and Russian FLEURS. Kept share,
    word errors of the kept labels as the scorecard counts them and with every number read
    into digits (measure_ru.numbers_read), and, where the references carry punctuation (RuLS
    and FLEURS), the scorecard's punctuation F1 and capitals F1 of the kept labels.
  * The YouTube study clips (~/.openramble/voice/train/labels/yodas-study/ru, with Ultra's text
    of every clip in ultra.jsonl): kept hours, and the share of kept labels that end with
    sentence punctuation and start with a capital.
  * The English study clips (…/yodas-study/en, label_en.py's train.jsonl): the share of kept
    labels with no punctuation at all, or no capital letter.

Writes results/written-form.json.
"""
from __future__ import annotations

import importlib.util
import json
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
LABEL = HERE.parent
sys.path.insert(0, str(LABEL))

from measure_ru import numbers_read  # noqa: E402
from merge_ru import check_wer, label, merge  # noqa: E402

VOICE = Path.home() / ".openramble/voice"
OUT = VOICE / "teachers/out"
INPUTS = VOICE / "train/labels/ru-rule-from-bakeoff/inputs.json"
STUDY = VOICE / "train/labels/yodas-study"
SETS = ["ruls", "golos_farfield", "golos_crowd", "sova_devices", "ru_fleurs"]
PUNCTUATED = {"ruls", "ru_fleurs"}
MAX = 0.05


def scorecard():
    spec = importlib.util.spec_from_file_location("pilot_score", LABEL.parent / "score.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module.scorecard()


def before(plain: str, e2e: str) -> tuple[str | None, str | None]:
    """The rule as it was: within 5%, e2e's form when every unit matched, else RNNT's plain words."""
    if not plain.strip() or check_wer(plain, e2e) > MAX + 1e-9:
        return None, None
    text, _ = merge(plain, e2e)
    if text is not None:
        return text, "written"
    return " ".join(plain.split()).replace("ё", "е").replace("Ё", "Е"), "plain"


def after(plain: str, e2e: str, ultra: str | None) -> tuple[str | None, str | None]:
    text, form, _ = label(plain, e2e, e2e, MAX, ultra)
    return text, form


def texts(model: str, name: str) -> dict[str, str]:
    return {r["id"]: r["text"] for r in map(json.loads, (OUT / model / f"{name}.jsonl").read_text().splitlines())}


def shape(texts_: list[str], weights: list[float]) -> dict:
    """Shares (weighted) of labels that end with . ? or !, start with a capital, carry no mark at all."""
    total = sum(weights) or 1.0

    def share(test) -> float:
        return round(sum(w for t, w in zip(texts_, weights) if test(t.strip())) / total, 4)

    return {"ends_with_sentence_mark": share(lambda t: t[-1:] in (".", "?", "!")),
            "starts_with_capital": share(lambda t: t[:1].isupper()),
            "both": share(lambda t: t[-1:] in (".", "?", "!") and t[:1].isupper()),
            "no_mark_at_all": share(lambda t: not any(c in t for c in ".,?!:;")),
            "no_capital_at_all": share(lambda t: not any(c.isupper() for c in t))}


def test_sets(card) -> dict:
    inputs = json.loads(INPUTS.read_text())
    result = {}
    pooled = {"before": [], "after": []}
    for name in SETS:
        refs = {clip["id"]: clip["reference"] for clip in inputs[name]}
        plain, e2e, ultra = texts("gigaam-v3-rnnt", name), texts("gigaam-v3-e2e-rnnt", name), texts("ultra-q4km-cpu", name)
        entry = {"clips": len(refs)}
        for rule, apply in (("before", lambda k: before(plain[k], e2e[k])), ("after", lambda k: after(plain[k], e2e[k], ultra[k]))):
            kept, forms = [], {}
            for key in refs:
                text, form = apply(key)
                if text is not None:
                    kept.append((refs[key], text))
                    forms[form] = forms.get(form, 0) + 1
            pooled[rule] += kept
            side = {"kept": len(kept), "kept_share": round(len(kept) / len(refs), 4), "forms": forms,
                    "wer": round(card.wer_counts(kept)["wer"] * 100, 2),
                    "wer_numbers_read": round(card.wer_counts([(numbers_read(r), numbers_read(h)) for r, h in kept])["wer"] * 100, 2)}
            if name in PUNCTUATED:
                marks = card.punctuation_and_case(kept)
                side["punctuation_f1"] = round(marks["punctuation"]["micro_f1"] * 100, 2)
                side["capitals_f1"] = round(marks["capitalization"]["f1"] * 100, 2)
            side.update({k: v for k, v in shape([t for _, t in kept], [1.0] * len(kept)).items()
                         if k in ("ends_with_sentence_mark", "starts_with_capital", "no_mark_at_all")})
            entry[rule] = side
        # The same clips scored both ways: the clips both rules keep.
        common = [k for k in refs if before(plain[k], e2e[k])[0] is not None and after(plain[k], e2e[k], ultra[k])[0] is not None]
        if name in PUNCTUATED:
            entry["same_clips"] = {"clips": len(common)}
            for rule, apply in (("before", lambda k: before(plain[k], e2e[k])[0]), ("after", lambda k: after(plain[k], e2e[k], ultra[k])[0])):
                marks = card.punctuation_and_case([(refs[k], apply(k)) for k in common])
                entry["same_clips"][rule] = {"punctuation_f1": round(marks["punctuation"]["micro_f1"] * 100, 2),
                                             "capitals_f1": round(marks["capitalization"]["f1"] * 100, 2)}
        result[name] = entry
        b, a = entry["before"], entry["after"]
        print(f"{name:15s} kept {b['kept']:3d} -> {a['kept']:3d}  WER {b['wer']:5.2f} -> {a['wer']:5.2f} "
              f"(numbers read {b['wer_numbers_read']:5.2f} -> {a['wer_numbers_read']:5.2f})"
              + (f"  punct F1 {b['punctuation_f1']} -> {a['punctuation_f1']}  caps F1 {b['capitals_f1']} -> {a['capitals_f1']}"
                 if name in PUNCTUATED else "") + f"  forms {a['forms']}")
    result["pooled"] = {rule: {"kept": len(kept), "wer": round(card.wer_counts(kept)["wer"] * 100, 2),
                               "wer_numbers_read": round(card.wer_counts([(numbers_read(r), numbers_read(h))
                                                                          for r, h in kept])["wer"] * 100, 2)}
                        for rule, kept in pooled.items()}
    return result


def youtube() -> dict:
    folder = STUDY / "ru"
    rows = [json.loads(line) for line in (folder / "labels.jsonl").read_text().splitlines() if line.strip()]
    ultra = {r["id"]: r.get("text") for r in map(json.loads, (folder / "ultra.jsonl").read_text().splitlines()) if not r.get("error")}
    total = sum(r["duration"] for r in rows)
    out = {"clips": len(rows), "hours": round(total / 3600, 3)}
    for rule, apply in (("before", lambda r: before(r["plain"], r["e2e"])), ("after", lambda r: after(r["plain"], r["e2e"], ultra.get(r["id"])))):
        kept, forms = [], {}
        for r in rows:
            if r.get("plain_error") or r.get("e2e_error"):
                continue
            text, form = apply(r)
            if text is not None:
                kept.append((text, r["duration"]))
                forms.setdefault(form, [0, 0.0])
                forms[form][0] += 1
                forms[form][1] += r["duration"] / 3600
        hours = sum(d for _, d in kept) / 3600
        out[rule] = {"kept_clips": len(kept), "kept_hours": round(hours, 3), "kept_share_of_hours": round(hours * 3600 / total, 4),
                     "forms": {f: {"clips": c, "hours": round(h, 3)} for f, (c, h) in forms.items()},
                     "by_hours": shape([t for t, _ in kept], [d for _, d in kept]),
                     "by_clips": shape([t for t, _ in kept], [1.0] * len(kept))}
        b = out[rule]
        print(f"youtube {rule:6s} kept {b['kept_hours']:.2f} h of {total / 3600:.2f} ({b['kept_share_of_hours']:.1%}), "
              f"forms {b['forms']}, by hours: {b['by_hours']}")
    return out


def english() -> dict:
    rows = [json.loads(line) for line in (STUDY / "en" / "train.jsonl").read_text().splitlines() if line.strip()]
    out = {"kept_clips": len(rows), "kept_hours": round(sum(r["duration"] for r in rows) / 3600, 3),
           "by_hours": shape([r["text"] for r in rows], [r["duration"] for r in rows]),
           "by_clips": shape([r["text"] for r in rows], [1.0] * len(rows))}
    print(f"english kept {out['kept_hours']} h: by hours {out['by_hours']}, by clips {out['by_clips']}")
    return out


def main() -> int:
    card = scorecard()
    result = {"note": __doc__.split("\n\n")[1].replace("\n", " "), "max_diff": MAX,
              "test_sets": test_sets(card), "youtube_ru": youtube(), "youtube_en": english()}
    path = LABEL / "results" / "written-form.json"
    path.write_text(json.dumps(result, ensure_ascii=False, indent=1) + "\n")
    print(f"wrote {path}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
