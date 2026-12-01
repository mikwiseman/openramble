#!/usr/bin/env python3
"""How far a measure moves by chance: an interval for a score, and for the gap between two models.

    uv run --quiet --with jiwer==4.0.0 python trials/intervals.py CLIPS[:KEY] A.jsonl [B.jsonl] [--language en] [--draws 2000] [--by-clip]

CLIPS is the set (a JSON list, or the list under KEY of a scorecard-style file) with each clip's
id, language and reference. A and B are transcripts of the same clips (id, text).

It draws the set again with replacement, 2,000 times with a fixed seed, and scores each draw
with the scorecard's own normalization. So the interval says how much the score depends on what
happens to be in the set. What is drawn is a group and not a clip (Bisani and Ney, 2004;
notes/evaluation-practice.md): every clip of one speaker where the set names its speakers, else
every reading of one sentence, else the clip alone. A set may name the group itself (`group`: a
meeting, a call, a recording). Clips of one speaker fail together, so drawing clips gives a
margin that is too narrow: 2.5 to 6.6 times on Google's recorded questions, which have 30 English
and 12 Russian speakers, and 1.3 times on FLEURS, where a sentence is read by up to three people.
Every margin is printed with the number of groups behind it. --by-clip draws clips, to compare.
It prints, per language:

    word errors of A with its 95% interval, and the share of bad takes (over a quarter of the
    words wrong) with its interval;
    with B: the same for B, and B minus A on the same draws. A gap whose interval holds zero is
    not shown by this set.

run.py imports spread() for every check of a rule, so a verdict can say "not shown" (EVAL.md).
"""
from __future__ import annotations

import argparse
import json
import random
import sys
import zlib
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))

BAD_TAKE = 0.25
SEED = 20261201


def per_clip(card, pairs: list[tuple[str, str]]) -> list[tuple[int, int]]:
    """(errors, reference words) of every clip, with the scorecard's norm and counting."""
    out = []
    for reference, text in pairs:
        counts = card.wer_counts([(reference, text)])
        errors = counts["substitutions"] + counts["deletions"] + counts["insertions"]
        out.append((errors, counts["reference_words"]))
    return out


KINDS = {"g": "groups", "p": "speakers", "m": "recordings", "s": "sentences", "c": "clips"}


def group_key(clip: dict, by: str | None = None) -> str:
    """What is drawn again with this clip: its speaker, else its recording (a meeting, a call, a sitting), else its
    sentence (every reading of one reference), else the clip alone. `by` names another field of the set's clips to
    draw by (trials.json `draw_by`: the file a recorded sound was cut from). The first letter says which."""
    if by and clip.get(by) not in (None, ""):
        return f"g:{clip[by]}"
    for field, tag in (("speaker", "p"), ("recording", "m"), ("session", "m")):
        if clip.get(field) not in (None, ""):
            return f"{tag}:{clip[field]}"
    text = " ".join((clip.get("reference") or clip.get("text") or "").lower().split())
    return f"s:{zlib.crc32(text.encode()):08x}" if text else f"c:{clip.get('id')}"


def kind_of(keys) -> str:
    """What the groups of these keys are, in a word: speakers, sentences, clips, or groups when they are mixed."""
    letters = {key[0] for key in keys}
    return KINDS.get(letters.pop(), "groups") if len(letters) == 1 else "groups"


def grouped(rows: list[tuple], keys: list[str] | None) -> list[tuple]:
    """The counts of every group: the clips with one key added up, in the order the groups first appear.
    Every measure here is one sum over another, so drawing a group is drawing the sum of its clips."""
    if keys is None:
        return list(rows)
    sums: dict[str, tuple] = {}
    for key, row in zip(keys, rows):
        sums[key] = tuple(a + b for a, b in zip(sums[key], row)) if key in sums else tuple(row)
    return list(sums.values())


def rate(rows: list[tuple[int, int]]) -> float:
    words = sum(w for _, w in rows)
    return sum(e for e, _ in rows) / words if words else 0.0


def bad(rows: list[tuple[int, int]]) -> float:
    scored = [(e, w) for e, w in rows if w]
    return sum(e / w > BAD_TAKE for e, w in scored) / len(scored) if scored else 0.0


def interval(values: list[float]) -> tuple[float, float]:
    values = sorted(values)
    return values[int(0.025 * (len(values) - 1))], values[int(0.975 * (len(values) - 1))]


def draws(count: int, clips: int, seed: int = SEED):
    rng = random.Random(seed)
    for _ in range(count):
        yield [rng.randrange(clips) for _ in range(clips)]


def counted(rows: list[tuple[int, int]]) -> list[tuple]:
    """(errors, words, one for a bad take, one for a clip that has words) of every clip."""
    return [(e, w, int(bool(w) and e / w > BAD_TAKE), int(bool(w))) for e, w in rows]


def one(rows: list[tuple[int, int]], count: int = 2000, keys: list[str] | None = None) -> dict:
    """A score with its interval: word errors and bad takes. `keys` names each clip's group; without them clips are drawn."""
    groups = grouped(counted(rows), keys)
    wer = spread([groups], lambda s: s[0][0] / s[0][1] if s[0][1] else None, count)
    takes = spread([groups], lambda s: s[0][2] / s[0][3] if s[0][3] else None, count)
    return {"clips": len(rows), "groups": len(groups), "by": kind_of(keys) if keys else "clips", "words": sum(w for _, w in rows),
            "wer": rate(rows), "wer_interval": wer[1], "bad_takes": bad(rows), "bad_takes_interval": takes[1]}


def gap(a: list[tuple[int, int]], b: list[tuple[int, int]], count: int = 2000, keys: list[str] | None = None) -> dict:
    """B minus A on the same clips, drawn together, so what the two share cancels."""
    groups = grouped([x + y for x, y in zip(counted(a), counted(b))], keys)
    wer = spread([groups], lambda s: s[0][4] / s[0][5] - s[0][0] / s[0][1] if s[0][1] and s[0][5] else None, count)
    takes = spread([groups], lambda s: s[0][6] / s[0][7] - s[0][2] / s[0][3] if s[0][3] and s[0][7] else None, count)
    low, high = wer[1]
    return {"groups": len(groups), "by": kind_of(keys) if keys else "clips",
            "wer_gap": rate(b) - rate(a), "wer_gap_interval": (low, high), "shown": not (low <= 0.0 <= high),
            "bad_takes_gap": bad(b) - bad(a), "bad_takes_gap_interval": takes[1],
            "relative": (rate(b) - rate(a)) / rate(a) if rate(a) else None}


def drawn(strata: list[list[tuple]], statistic, count: int = 2000, seed: int = SEED) -> list[float]:
    """The measure on every draw. `strata` are lists of groups, each group a tuple of counts (grouped()). A list
    is one language, and it is drawn again on its own, with its own seeded stream (the first list's is draws()'s
    own). `statistic` takes the column sums of every list, in order, and gives a number, or None when a draw has
    nothing to divide by; such draws are left out."""
    columns = [list(zip(*rows)) for rows in strata]
    values = []
    for picks in zip(*[draws(count, len(rows), seed + index) for index, rows in enumerate(strata)]):
        value = statistic([tuple(sum(map(column.__getitem__, pick)) for column in group) for group, pick in zip(columns, picks)])
        if value is not None:
            values.append(value)
    return values


def spread(strata: list[list[tuple]], statistic, count: int = 2000, seed: int = SEED) -> tuple[float | None, tuple[float, float] | None]:
    """A measure and the range that holds 95% of it when the set is drawn again: what a rule reads."""
    value = statistic([tuple(sum(column) for column in zip(*rows)) for rows in strata])
    if value is None or not all(strata):
        return value, None
    values = drawn(strata, statistic, count, seed)
    return value, interval(values) if values else None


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
    parser.add_argument("--by-clip", action="store_true", help="draw clips, not groups: the narrower margin, to compare")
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
        keys = None if args.by_clip else [group_key(c) for c in rows]
        first = per_clip(card, [(c["reference"], a[c["id"]]) for c in rows])
        entry = {"a": one(first, args.draws, keys)}
        if b is not None:
            second = per_clip(card, [(c["reference"], b[c["id"]]) for c in rows])
            entry["b"] = one(second, args.draws, keys)
            entry["gap"] = gap(first, second, args.draws, keys)
        out[language] = entry
        if args.json:
            continue
        s = entry["a"]
        print(f"{language}: {s['clips']} clips in {s['groups']} {s['by']}, {s['words']} words" + (", and clips are drawn" if args.by_clip else ""))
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
