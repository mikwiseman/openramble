#!/usr/bin/env python3
"""How far a measure moves by chance: an interval for a score, and for the gap between two models.

    uv run --quiet --with jiwer==4.0.0 python trials/intervals.py CLIPS[:KEY] A.jsonl [B.jsonl] [--language en] [--draws 2000]

CLIPS is the set (a JSON list, or the list under KEY of a scorecard-style file) with each clip's
id, language and reference. A and B are transcripts of the same clips (id, text).

It draws the clips again with replacement, 2,000 times with a fixed seed, and scores each draw
with the scorecard's own normalization. So the interval says how much the score depends on which
clips happen to be in the set. It prints, per language:

    word errors of A with its 95% interval, and the share of bad takes (over a quarter of the
    words wrong) with its interval;
    with B: the same for B, and B minus A on the same draws. A gap whose interval holds zero is
    not shown by this set.

`functions` are imported by run.py and report.py, so a rule's verdict can say "inside the noise".
"""
from __future__ import annotations

import argparse
import json
import random
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))

BAD_TAKE = 0.25


def per_clip(card, pairs: list[tuple[str, str]]) -> list[tuple[int, int]]:
    """(errors, reference words) of every clip, with the scorecard's norm and counting."""
    out = []
    for reference, text in pairs:
        counts = card.wer_counts([(reference, text)])
        errors = counts["substitutions"] + counts["deletions"] + counts["insertions"]
        out.append((errors, counts["reference_words"]))
    return out


def rate(rows: list[tuple[int, int]]) -> float:
    words = sum(w for _, w in rows)
    return sum(e for e, _ in rows) / words if words else 0.0


def bad(rows: list[tuple[int, int]]) -> float:
    scored = [(e, w) for e, w in rows if w]
    return sum(e / w > BAD_TAKE for e, w in scored) / len(scored) if scored else 0.0


def interval(values: list[float]) -> tuple[float, float]:
    values = sorted(values)
    return values[int(0.025 * (len(values) - 1))], values[int(0.975 * (len(values) - 1))]


def draws(count: int, clips: int, seed: int = 20261201):
    rng = random.Random(seed)
    for _ in range(count):
        yield [rng.randrange(clips) for _ in range(clips)]


def one(rows: list[tuple[int, int]], count: int = 2000) -> dict:
    """A score with its interval: word errors and bad takes."""
    picks = list(draws(count, len(rows)))
    return {"clips": len(rows), "words": sum(w for _, w in rows),
            "wer": rate(rows), "wer_interval": interval([rate([rows[i] for i in p]) for p in picks]),
            "bad_takes": bad(rows), "bad_takes_interval": interval([bad([rows[i] for i in p]) for p in picks])}


def gap(a: list[tuple[int, int]], b: list[tuple[int, int]], count: int = 2000) -> dict:
    """B minus A on the same clips, drawn together, so what the two share cancels."""
    picks = list(draws(count, len(a)))
    wer = [rate([b[i] for i in p]) - rate([a[i] for i in p]) for p in picks]
    takes = [bad([b[i] for i in p]) - bad([a[i] for i in p]) for p in picks]
    low, high = interval(wer)
    return {"wer_gap": rate(b) - rate(a), "wer_gap_interval": (low, high), "shown": not (low <= 0.0 <= high),
            "bad_takes_gap": bad(b) - bad(a), "bad_takes_gap_interval": interval(takes),
            "relative": (rate(b) - rate(a)) / rate(a) if rate(a) else None}


def read_clips(spec: str) -> list[dict]:
    path, _, key = spec.partition(":")
    text = Path(path).expanduser().read_text()
    data = json.loads(text) if text.lstrip().startswith(("[", "{")) and "\n{" not in text.strip()[:2] else None
    if data is None:
        data = [json.loads(line) for line in text.splitlines() if line.strip()]
    return data[key] if key else data


def read_texts(path: str) -> dict:
    return {(r.get("id") or r.get("fixture")): r.get("text", "")
            for r in map(json.loads, Path(path).expanduser().read_text().splitlines()) if r}


def pct(value: float) -> str:
    return f"{value * 100:.2f}"


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("clips")
    parser.add_argument("a")
    parser.add_argument("b", nargs="?")
    parser.add_argument("--language")
    parser.add_argument("--draws", type=int, default=2000)
    parser.add_argument("--json", action="store_true")
    args = parser.parse_args()
    from score import scorecard

    card = scorecard()
    clips = [c for c in read_clips(args.clips) if (c.get("reference") or "").strip()]
    a, b = read_texts(args.a), read_texts(args.b) if args.b else None
    out = {}
    for language in sorted({c["language"] for c in clips}):
        if args.language and language != args.language:
            continue
        rows = [c for c in clips if c["language"] == language and c["id"] in a and (b is None or c["id"] in b)]
        if not rows:
            continue
        first = per_clip(card, [(c["reference"], a[c["id"]]) for c in rows])
        entry = {"a": one(first, args.draws)}
        if b is not None:
            second = per_clip(card, [(c["reference"], b[c["id"]]) for c in rows])
            entry["b"] = one(second, args.draws)
            entry["gap"] = gap(first, second, args.draws)
        out[language] = entry
        if args.json:
            continue
        s = entry["a"]
        print(f"{language}: {s['clips']} clips, {s['words']} words")
        print(f"  A  word errors {pct(s['wer'])}%  [{pct(s['wer_interval'][0])}, {pct(s['wer_interval'][1])}]"
              f"   bad takes {pct(s['bad_takes'])}%  [{pct(s['bad_takes_interval'][0])}, {pct(s['bad_takes_interval'][1])}]")
        if b is not None:
            s, g = entry["b"], entry["gap"]
            print(f"  B  word errors {pct(s['wer'])}%  [{pct(s['wer_interval'][0])}, {pct(s['wer_interval'][1])}]"
                  f"   bad takes {pct(s['bad_takes'])}%  [{pct(s['bad_takes_interval'][0])}, {pct(s['bad_takes_interval'][1])}]")
            print(f"  B minus A  {g['wer_gap'] * 100:+.2f} points  [{g['wer_gap_interval'][0] * 100:+.2f}, {g['wer_gap_interval'][1] * 100:+.2f}]"
                  f"   {'shown' if g['shown'] else 'inside the noise'}"
                  f"   bad takes {g['bad_takes_gap'] * 100:+.1f}  [{g['bad_takes_gap_interval'][0] * 100:+.1f}, {g['bad_takes_gap_interval'][1] * 100:+.1f}]")
    if args.json:
        print(json.dumps(out, indent=1))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
