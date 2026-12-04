#!/usr/bin/env python3
"""Compare two builds on the dictation board by the drafts that only one of them got right.

    python3 boards/dictation_bench_pairs.py <name>=<score file> <name>=<score file> [...] [--out FILE]

A score file is what boards/dictation_bench_score.py writes for one build: every clip with the
count of characters the judge changed. A draft is right when the judge changed nothing.

One score on 151 clips has a margin of about 8 points either way, so two builds that are 3
points apart cannot be told apart by their scores. Judged on the same 151 drafts they can be
compared much more finely (notes/evaluation-practice.md, section 3). Most drafts are right in
both builds or wrong in both, and they say nothing about the difference. The drafts that only
one build got right decide. If the two builds were equally good, each of those drafts would be
as likely to fall to one build as to the other, and McNemar's exact test gives the chance of a
split at least as uneven as the one seen. A chance under 0.05 means the gap is shown.

It prints each build against the first one, and each build against the one before it.
The test counts a draft that a later judge marked differently as a real change. Where a step
judged only the drafts that the build changed, that is what the count means. Where a step judged
all drafts again, some of the count is the judge's own noise (boards/dictation_bench_judges.py).
"""
from __future__ import annotations

import argparse
import json
from math import comb
from pathlib import Path


def right(path: str) -> dict[str, bool]:
    return {row["id"]: row["edits"] == 0 for row in json.loads(Path(path).expanduser().read_text())["clips"]}


def chance(only_a: int, only_b: int) -> float:
    """McNemar's exact test, two sides: the chance of a split this uneven between equal builds."""
    n, k = only_a + only_b, min(only_a, only_b)
    return 1.0 if n == 0 else min(1.0, 2 * sum(comb(n, i) for i in range(k + 1)) / 2 ** n)


def pair(name_a: str, a: dict, name_b: str, b: dict) -> dict:
    ids = sorted(a.keys() & b.keys())
    only_a, only_b = sum(a[i] and not b[i] for i in ids), sum(b[i] and not a[i] for i in ids)
    p = chance(only_a, only_b)
    return {"first": name_a, "second": name_b, "clips": len(ids), "right_in_both": sum(a[i] and b[i] for i in ids),
            "right_in_neither": sum(not a[i] and not b[i] for i in ids), "only_first_right": only_a, "only_second_right": only_b,
            "first_share": sum(a[i] for i in ids) / len(ids), "second_share": sum(b[i] for i in ids) / len(ids),
            "chance_if_equal": p, "shown": p < 0.05}


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("builds", nargs="+", help="<name>=<score file>, the baseline first")
    parser.add_argument("--out", type=Path)
    args = parser.parse_args()
    if len(args.builds) < 2:
        parser.error("two builds or more")
    builds = [(spec.partition("=")[0], right(spec.partition("=")[2])) for spec in args.builds]
    pairs = [pair(*builds[0], *other) for other in builds[1:]]
    pairs += [pair(*builds[i - 1], *builds[i]) for i in range(2, len(builds))]
    for found in pairs:
        print(f"{found['second']} against {found['first']}, {found['clips']} drafts: "
              f"{found['second_share'] * 100:.1f}% against {found['first_share'] * 100:.1f}% need no edit. "
              f"Right in both {found['right_in_both']}, in neither {found['right_in_neither']}, "
              f"only in {found['second']} {found['only_second_right']}, only in {found['first']} {found['only_first_right']}. "
              f"Chance of that split between equal builds {found['chance_if_equal']:.3f}: "
              f"{'shown' if found['shown'] else 'not shown'}.")
    if args.out:
        args.out.write_text(json.dumps(pairs, indent=1) + "\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
