#!/usr/bin/env python3
"""How many hours of YouTube audio each label rule keeps, and how good the kept labels look.

    $TRAIN_PY label/study/yield_study.py words  --lang ru|en --dir DIR    manifest for data.word_times
    $TRAIN_PY label/study/yield_study.py ultra  --lang ru|en --dir DIR    the shipped Ultra on every clip
    $TRAIN_PY label/study/yield_study.py report --lang ru|en --dir DIR [--times FILE] [--pause 0.4]

DIR is a folder label_ru.py (Russian) or label_en.py (English) wrote. There are no human
references for YODAS, so two guides stand in for the label error: the two teachers'
disagreement on the kept clips (word errors of one against the other), and Ultra's word
errors against the kept labels, which is what training can still teach it.

Words are compared as each language's rule compares them: Russian in merge_ru's units
(numbers read into digits, signs equal to their words, `match` as equality), English in the
scorecard's normalized words.

The rules, applied to the same clips:

  base      Russian: e2e's units equal RNNT's (merge_ru's default). English: the check model
            within 5% of Qwen3-ASR's words (label_en.py).
  scaled    the allowed differing words grow with the clip: at most 5% of its words (for English
            this is the base rule; for Russian it lets a 40-word clip differ in two words).
  edge      one free differing word per clip on top of 5%, so a word cut at either end of a
            YouTube segment does not drop the whole clip.
  pieces    each clip cut at pauses of at least --pause seconds between the label's words (word
            times from Ultra's own decoding, data/word_times.py); a piece is kept when the base
            rule holds on its words, and its audio runs from the middle of the pause before it
            to the middle of the pause after it.
  granary   Granary-v2's acceptance: WER <= 0.01, or WER at most 0.01 above the group's average
            WER (the group being this language's clips here).

Writes results/yield-<lang>.json and prints the table.

    uv run --with jiwer==4.0.0 python label/study/yield_study.py calibrate --lang ru|en

applies the same rules (all but `pieces`, which needs word times) to the teacher bake-off's
transcripts of test sets with human references (../../teachers/), so each guide can be read
against a real label error: Russian board, Russian FLEURS and the Russian noise sets; English
FLEURS and its noise sets. Writes results/yield-calibration-<lang>.json.
"""
from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
LABEL = HERE.parent
sys.path.insert(0, str(LABEL))

import teachers  # noqa: E402

BUCKETS = ((0, 5, "under 5 s"), (5, 15, "5 to 15 s"), (15, 1e9, "15 to 40 s"))
ULTRA = Path.home() / ".openramble/voice/train/shipped-link/parakeet-ultra-Q4_K_M.gguf"


def rows_of(folder: Path) -> list[dict]:
    return list(teachers.read_rows(folder / "labels.jsonl", repair=False).values())


# ---------------------------------------------------------------------------
# Units and alignment, per language.

def units_ru(text: str) -> tuple[list[str], list[tuple[int, int]]]:
    """merge_ru's units of a text, with the token range of each."""
    from merge_ru import parse

    _, _, units = parse(text)
    return [key for key, _, _ in units], [(first, last) for _, first, last in units]


def words_ru(text: str) -> list[str]:
    from merge_ru import parse

    return [word for word, _, _ in parse(text)[1]]


def norm_en(text: str) -> list[str]:
    from label_en import norm

    return norm(text).split()


def equal_ru(a: str, b: str) -> bool:
    from merge_ru import match

    return match(a, b)


def align(reference: list[str], hypothesis: list[str], equal) -> list[tuple[int, int]]:
    """Edit operations as (reference index the cost falls on, cost); an insertion falls on the
    reference word before it (or the first). Their total is the edit distance."""
    n, m = len(reference), len(hypothesis)
    d = [[0] * (m + 1) for _ in range(n + 1)]
    for i in range(n + 1):
        d[i][0] = i
    for j in range(m + 1):
        d[0][j] = j
    for i in range(1, n + 1):
        for j in range(1, m + 1):
            d[i][j] = min(d[i - 1][j] + 1, d[i][j - 1] + 1, d[i - 1][j - 1] + (not equal(reference[i - 1], hypothesis[j - 1])))
    ops, i, j = [], n, m
    while i > 0 or j > 0:
        if i > 0 and j > 0 and d[i][j] == d[i - 1][j - 1] + (not equal(reference[i - 1], hypothesis[j - 1])):
            ops.append((i - 1, int(not equal(reference[i - 1], hypothesis[j - 1]))))
            i, j = i - 1, j - 1
        elif i > 0 and d[i][j] == d[i - 1][j] + 1:
            ops.append((i - 1, 1))
            i -= 1
        else:
            ops.append((max(i - 1, 0), 1))
            j -= 1
    return ops


class Clip:
    """One clip: its label units, the other teacher's errors per label unit, Ultra's errors."""

    def __init__(self, row: dict, lang: str, ultra: str | None, times: list | None):
        self.id, self.duration = row["id"], float(row["duration"] or 0.0)
        if lang == "ru":
            from merge_ru import merge

            self.units, self.spans = units_ru(row["plain"])
            other = units_ru(row["e2e"])[0]
            equal = equal_ru
            self.written = merge(row["plain"], row["e2e"])[0] is not None
            self.ultra_units = units_ru(ultra)[0] if ultra is not None else None
        else:
            self.units = norm_en(row["qwen"])
            self.spans = [(k, k) for k in range(len(self.units))]
            other = norm_en(row["check"])
            equal = str.__eq__
            self.written = True
            self.ultra_units = norm_en(ultra) if ultra is not None else None
        self.error = bool(row.get("plain_error") or row.get("e2e_error") or row.get("qwen_error") or row.get("check_error"))
        self.cost = [0] * len(self.units)                 # the other teacher's edits, per label unit
        for index, cost in (align(self.units, other, equal) if self.units else []):
            if cost and self.units:
                self.cost[min(index, len(self.units) - 1)] += cost
        self.extra = 0 if self.units else len(other)       # an empty label against a non-empty other
        self.ultra_cost = [0] * len(self.units)
        if self.ultra_units is not None and self.units:
            for index, cost in align(self.units, self.ultra_units, equal):
                self.ultra_cost[min(index, len(self.units) - 1)] += cost
        self.times = times                                 # per label token: [start, end] or None

    def rate(self, first: int = 0, last: int | None = None) -> float:
        last = len(self.units) - 1 if last is None else last
        words = last - first + 1
        return sum(self.cost[first: last + 1]) / words if words > 0 else 1.0

    def pieces(self, pause: float) -> list[tuple[int, int, float, float]]:
        """(first unit, last unit, start s, end s): the clip cut at pauses between timed tokens."""
        whole = [(0, len(self.units) - 1, 0.0, self.duration)]
        if not self.times or not self.units:
            return whole
        cuts = []                                          # (after unit k, cut time)
        for k in range(len(self.units) - 1):
            end = self.times[self.spans[k][1]] if self.spans[k][1] < len(self.times) else None
            start = self.times[self.spans[k + 1][0]] if self.spans[k + 1][0] < len(self.times) else None
            if end and start and start[0] - end[1] >= pause:
                cuts.append((k, (end[1] + start[0]) / 2))
        out, first, begin = [], 0, 0.0
        for k, at in cuts:
            out.append((first, k, begin, at))
            first, begin = k + 1, at
        out.append((first, len(self.units) - 1, begin, self.duration))
        return out


def keep_base(clip: Clip, lang: str, first: int = 0, last: int | None = None, free: int = 0,
              scaled: bool = False) -> bool:
    """Russian base: every unit equal. Otherwise: at most `free` + 5% of the words differ."""
    if clip.error or not clip.units:
        return False
    last = len(clip.units) - 1 if last is None else last
    errors = sum(clip.cost[first: last + 1])
    words = last - first + 1
    if lang == "ru" and not free and not scaled:
        return errors == 0
    return errors <= free + 0.05 * words + 1e-9


def label_text(clip_row: dict, lang: str, exact: bool) -> str:
    """The training text a kept clip gets: Russian, the written form when e2e's units equal RNNT's,
    else RNNT's words; English, Qwen3-ASR's text."""
    if lang == "en":
        return clip_row["qwen"]
    from merge_ru import merge

    written = merge(clip_row["plain"], clip_row["e2e"])[0] if exact else None
    return written or " ".join(clip_row["plain"].split())


def calibrate(lang: str) -> dict:
    import importlib.util

    spec = importlib.util.spec_from_file_location("pilot_score", LABEL.parent / "score.py")
    score = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(score)
    card = score.scorecard()
    from measure_ru import numbers_read

    voice = Path.home() / ".openramble/voice"
    out_dir = voice / "teachers/out"
    sets = {"ru": {"board": ["ruls", "golos_farfield", "golos_crowd", "sova_devices"], "fleurs": ["ru_fleurs"],
                   "noise": ["pink5_ru", "voice5_ru"]},
            "en": {"fleurs": ["en_fleurs"], "noise": ["pink5_en", "voice5_en"]}}[lang]
    names = {"ru": ("gigaam-v3-rnnt", "gigaam-v3-e2e-rnnt"), "en": ("qwen3-asr-1.7b", "thewhisper-large-v3-turbo")}[lang]
    fields = {"ru": ("plain", "e2e"), "en": ("qwen", "check")}[lang]
    sys.path.insert(0, str(LABEL.parent.parent / "teachers"))
    from common import clips as test_clips, duration

    def texts(model, name):
        return {r["id"]: r["text"] for r in map(json.loads, (out_dir / model / f"{name}.jsonl").read_text().splitlines())}

    prepare = numbers_read if lang == "ru" else (lambda text: text)
    result = {}
    for group, names_of_sets in sets.items():
        rows, refs, ultra = [], {}, {}
        for name in names_of_sets:
            a, b, u = texts(names[0], name), texts(names[1], name), texts("ultra-q4km-cpu", name)
            for clip in test_clips(name):
                rows.append({"id": clip["id"], "duration": duration(clip["path"]), fields[0]: a[clip["id"]],
                             fields[1]: b[clip["id"]]})
                refs[clip["id"]], ultra[clip["id"]] = clip["reference"], u[clip["id"]]
        clips = [Clip(row, lang, ultra[row["id"]], None) for row in rows]
        by_id = {row["id"]: row for row in rows}
        rates = [c.rate() for c in clips if c.units]
        mean = sum(rates) / len(rates)
        rules = {"base": lambda c: keep_base(c, lang), "scaled": lambda c: keep_base(c, lang, scaled=True),
                 "edge": lambda c: keep_base(c, lang, free=1),
                 "granary_0.01": lambda c: bool(c.units) and c.rate() <= 0.01 + 1e-9,
                 "granary_mean+0.01": lambda c: bool(c.units) and c.rate() - mean <= 0.01 + 1e-9}
        total = sum(c.duration for c in clips)
        entry = {"clips": len(clips), "hours": total / 3600, "mean_teacher_wer": mean,
                 "all_first_teacher_wer": card.wer_counts([(prepare(refs[c.id]), prepare(by_id[c.id][fields[0]]))
                                                           for c in clips])["wer"]}
        for rule, keep in rules.items():
            kept = [c for c in clips if keep(c)]
            labels = [(prepare(refs[c.id]), prepare(label_text(by_id[c.id], lang, c.rate() == 0))) for c in kept]
            entry[rule] = {"kept_share_of_hours": sum(c.duration for c in kept) / total,
                           "label_wer": card.wer_counts(labels)["wer"] if labels else None,
                           "teacher_disagreement_on_kept": (sum(sum(c.cost) for c in kept) / sum(len(c.units) for c in kept))
                           if kept else None,
                           "ultra_vs_label_on_kept": (sum(sum(c.ultra_cost) for c in kept) / sum(len(c.units) for c in kept))
                           if kept else None,
                           "ultra_vs_reference_on_kept": card.wer_counts([(prepare(refs[c.id]), prepare(ultra[c.id]))
                                                                          for c in kept])["wer"] if kept else None}
        result[group] = entry
        print(f"{lang} {group}: {len(clips)} clips, {total / 3600:.2f} h, first teacher {entry['all_first_teacher_wer'] * 100:.2f}%")
        for rule in rules:
            r = entry[rule]
            print(f"  {rule:18s} kept {r['kept_share_of_hours'] * 100:5.1f}% of hours, label errors "
                  f"{(r['label_wer'] or 0) * 100:5.2f}%, teachers differ {(r['teacher_disagreement_on_kept'] or 0) * 100:5.2f}%, "
                  f"Ultra vs label {(r['ultra_vs_label_on_kept'] or 0) * 100:5.2f}%, "
                  f"Ultra vs reference {(r['ultra_vs_reference_on_kept'] or 0) * 100:5.2f}%")
    return result


def evaluate(clips: list[Clip], lang: str, pause: float) -> dict:
    total = sum(c.duration for c in clips)
    rates = [c.rate() for c in clips if c.units and not c.error]
    mean = sum(rates) / len(rates) if rates else 0.0
    rules = {
        "base": lambda c: [(0, len(c.units) - 1, 0.0, c.duration)] if keep_base(c, lang) else [],
        "scaled": lambda c: [(0, len(c.units) - 1, 0.0, c.duration)] if keep_base(c, lang, scaled=True) else [],
        "edge": lambda c: [(0, len(c.units) - 1, 0.0, c.duration)] if keep_base(c, lang, free=1) else [],
        "pieces": lambda c: [p for p in c.pieces(pause) if keep_base(c, lang, p[0], p[1])] if not c.error else [],
        "granary_0.01": lambda c: [(0, len(c.units) - 1, 0.0, c.duration)]
        if c.units and not c.error and c.rate() <= 0.01 + 1e-9 else [],
        "granary_mean+0.01": lambda c: [(0, len(c.units) - 1, 0.0, c.duration)]
        if c.units and not c.error and c.rate() - mean <= 0.01 + 1e-9 else [],
    }
    out = {"clips": len(clips), "hours": total / 3600, "mean_teacher_wer": mean, "pause_seconds": pause,
           "hours_by_length": {}, "rules": {}}
    for low, high, name in BUCKETS:
        out["hours_by_length"][name] = sum(c.duration for c in clips if low <= c.duration < high) / 3600
    for rule, pick in rules.items():
        kept = 0.0
        by = {name: 0.0 for _, _, name in BUCKETS}
        words = disagree = ultra_words = ultra_errors = 0
        pieces = 0
        for c in clips:
            for first, last, start, end in pick(c):
                span = max(0.0, end - start)
                kept += span
                bucket = next(name for low, high, name in BUCKETS if low <= c.duration < high)
                by[bucket] += span
                pieces += 1
                words += last - first + 1
                disagree += sum(c.cost[first: last + 1])
                if c.ultra_units is not None:
                    ultra_words += last - first + 1
                    ultra_errors += sum(c.ultra_cost[first: last + 1])
        out["rules"][rule] = {
            "kept_hours": kept / 3600, "kept_share_of_hours": kept / total if total else None,
            "kept_share_by_length": {name: (by[name] / (out["hours_by_length"][name] * 3600)
                                            if out["hours_by_length"][name] else None) for _, _, name in BUCKETS},
            "pieces": pieces, "teacher_disagreement_on_kept": disagree / words if words else None,
            "ultra_vs_label_on_kept": ultra_errors / ultra_words if ultra_words else None}
    return out


def two_of_three(rows: list[dict], ultra: dict, third: dict, max_wer: float = 0.05) -> dict:
    """English only: label_en.py's rule, two of three models, on a folder that also holds third.jsonl.
    Given beside the old rule of the pair on the same clips, with how much of what Ultra gets wrong
    lies in the kept clips. Qwen3-ASR's text stands in for the truth where Ultra's words are counted."""
    from label_en import norm, pick, word_errors

    words = lambda text: norm(text or "").split()  # noqa: E731
    total = sum(float(row["duration"] or 0.0) for row in rows)
    differing = {row["id"]: word_errors(words(row["qwen"]), words(ultra.get(row["id"], ""))) for row in rows}
    out = {}
    for name, with_third in (("pair", False), ("two_of_three", True)):
        kept, by, writers = [], {bucket: 0.0 for _, _, bucket in BUCKETS}, {"qwen": 0, "check": 0}
        label_words = disagree = ultra_errors = differ = 0
        for row in rows:
            other = third.get(row["id"], {}).get("text") if with_third else None
            texts = {"qwen": "" if row.get("qwen_error") else row["qwen"], "check": "" if row.get("check_error") else row["check"]}
            writer, _, rate = pick(texts["qwen"], texts["check"], other, max_wer)
            if not writer:
                continue
            label, seconds = words(texts[writer]), float(row["duration"] or 0.0)
            kept.append(row)
            writers[writer] += 1
            by[next(bucket for low, high, bucket in BUCKETS if low <= seconds < high)] += seconds
            label_words += len(label)
            disagree += rate * len(label)
            errors = word_errors(label, words(ultra.get(row["id"], "")))
            ultra_errors += errors
            differ += errors > 0
        seconds = sum(float(row["duration"] or 0.0) for row in kept)
        hours_by_length = {bucket: sum(float(r["duration"] or 0.0) for r in rows if low <= float(r["duration"] or 0.0) < high)
                           for low, high, bucket in BUCKETS}
        out[name] = {"kept_hours": seconds / 3600, "kept_share_of_hours": seconds / total if total else None,
                     "kept_share_by_length": {bucket: by[bucket] / hours_by_length[bucket] if hours_by_length[bucket] else None
                                              for _, _, bucket in BUCKETS},
                     "pieces": len(kept), "kept_share_of_clips": len(kept) / len(rows), "written_by": writers,
                     "teacher_disagreement_on_kept": disagree / label_words if label_words else None,
                     "ultra_vs_label_on_kept": ultra_errors / label_words if label_words else None,
                     "share_of_kept_clips_where_ultra_differs": differ / len(kept) if kept else None,
                     "share_of_ultras_differing_words_in_kept_clips": (sum(differing[row["id"]] for row in kept)
                                                                       / max(1, sum(differing.values())))}
    return out


# ---------------------------------------------------------------------------

def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("step", choices=["words", "ultra", "report", "calibrate"])
    parser.add_argument("--lang", required=True, choices=["ru", "en"])
    parser.add_argument("--dir", type=Path)
    parser.add_argument("--times", type=Path, help="report: data.word_times' output for DIR/words-in.jsonl")
    parser.add_argument("--pause", type=float, default=0.4)
    parser.add_argument("--batch-size", type=int, default=16)
    parser.add_argument("--backend", default="auto", help="ultra: transcribe-cli --backend")
    args = parser.parse_args()
    if args.step == "calibrate":
        result = calibrate(args.lang)
        path = LABEL / "results" / f"yield-calibration-{args.lang}.json"
        path.write_text(json.dumps(result, indent=1) + "\n")
        print(f"wrote {path}")
        return 0
    rows = rows_of(args.dir)

    if args.step == "words":
        # The label's own tokens as the text data.word_times times (it matches them to Ultra's words).
        out = []
        for row in rows:
            tokens = words_ru(row["plain"]) if args.lang == "ru" else norm_en(row["qwen"])
            if tokens:
                out.append({k: row[k] for k in ("id", "audio", "offset", "duration", "language", "source", "license", "use")
                            if k in row} | {"text": " ".join(tokens)})
        (args.dir / "words-in.jsonl").write_text("".join(json.dumps(r, ensure_ascii=False) + "\n" for r in out))
        print(f"{len(out)} rows -> {args.dir / 'words-in.jsonl'}")
        return 0

    if args.step == "ultra":
        done = teachers.read_rows(args.dir / "ultra.jsonl")
        pending = [r for r in rows if r["id"] not in done]
        for start in range(0, len(pending), 2000):
            part = pending[start: start + 2000]
            replies = teachers.run_cli(ULTRA, [r["path"] for r in part], args.dir / ".ultra.list", args.backend,
                                       args.batch_size)
            teachers.append_rows(args.dir / "ultra.jsonl", [{"id": r["id"], "text": replies[r["path"]].get("text", "")}
                                                            for r in part if r["path"] in replies])
            print(f"ultra: {start + len(part)}/{len(pending)}", flush=True)
        return 0

    ultra = {k: v["text"] for k, v in teachers.read_rows(args.dir / "ultra.jsonl", repair=False).items()}
    times = {}
    if args.times:
        for line in args.times.read_text().splitlines():
            if line.strip():
                row = json.loads(line)
                times[row["id"]] = row.get("word_times")
    clips = [Clip(row, args.lang, ultra.get(row["id"]), times.get(row["id"])) for row in rows]
    result = evaluate(clips, args.lang, args.pause)
    result["timed_clips"] = sum(1 for c in clips if c.times)
    if args.lang == "en" and (args.dir / "third.jsonl").exists():      # label_en.py's rule since 1 December 2026
        third = teachers.read_rows(args.dir / "third.jsonl", repair=False)
        result["rules"].update(two_of_three(rows, ultra, third))
    path = LABEL / "results" / f"yield-{args.lang}.json"
    path.write_text(json.dumps(result, indent=1) + "\n")
    print(f"{args.lang}: {result['clips']} clips, {result['hours']:.2f} h; mean teacher WER {result['mean_teacher_wer']:.3f}; "
          "hours by length " + ", ".join(f"{k} {v:.2f}" for k, v in result["hours_by_length"].items()))
    for rule, r in result["rules"].items():
        by = " ".join(f"{(v or 0) * 100:5.1f}%" for v in r["kept_share_by_length"].values())
        print(f"  {rule:18s} kept {r['kept_share_of_hours'] * 100:5.1f}% of hours (by length {by})  "
              f"teachers differ {(r['teacher_disagreement_on_kept'] or 0) * 100:5.2f}%  "
              f"Ultra vs label {(r['ultra_vs_label_on_kept'] or 0) * 100:5.2f}%")
    print(f"wrote {path}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
