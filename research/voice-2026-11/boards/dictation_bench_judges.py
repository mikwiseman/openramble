#!/usr/bin/env python3
"""How much the dictation board's score depends on the judge: the same drafts judged several times.

    ~/.openramble/voice/boards/dictation-bench/amend-env/bin/python boards/dictation_bench_judges.py ROUND [ROUND ...] [--drafts FILE] [--out FILE]

A ROUND is a folder in ~/.openramble/voice/boards/dictation-bench that holds out-*.json for the
same drafts (judge, judge-r2, judge-r3). Every round is a fresh panel of judges that never saw
another round's answers. It prints:

    each round's share of drafts that need no edit (the board's own counting, as
    dictation_bench_score.py does it);
    how many drafts every round agrees on, and how many flip;
    the share by majority, which is the score three judges give together;
    the margin of that share over the clips (drawn again 2,000 times with a fixed seed).

A gap between two builds that is smaller than the spread between rounds, or inside the margin
over clips, is not shown by this board.
"""
from __future__ import annotations

import argparse
import json
import random
from pathlib import Path

from amend.metric import char_edits

ROOT = Path.home() / ".openramble/voice/boards/dictation-bench"


def round_of(folder: str, drafts: dict) -> dict:
    """id -> True when the judge left the draft as it is, by the board's own counting."""
    out = {}
    for path in sorted((ROOT / folder).glob("out-*.json")):
        for row in json.loads(path.read_text()):
            draft = drafts[row["id"]]
            fixed = draft if row.get("same") else row["fixed"]
            out[row["id"]] = char_edits(draft, fixed)[0] == 0
    return out


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("rounds", nargs="+")
    parser.add_argument("--drafts", default="drafts-prose.json")
    parser.add_argument("--out", type=Path)
    args = parser.parse_args()
    drafts = {f["name"]: f["text"] for f in json.loads((ROOT / args.drafts).read_text())}
    rounds = {name: round_of(name, drafts) for name in args.rounds}
    ids = sorted(set.intersection(*(set(r) for r in rounds.values())))
    missing = {name: len(drafts) - len(r) for name, r in rounds.items() if len(r) != len(drafts)}
    shares = {name: sum(r[i] for i in ids) / len(ids) for name, r in rounds.items()}
    votes = {i: sum(r[i] for r in rounds.values()) for i in ids}
    agreed = sum(v in (0, len(rounds)) for v in votes.values())
    majority = {i: v * 2 > len(rounds) for i, v in votes.items()}
    share = sum(majority.values()) / len(ids)
    rng = random.Random(20261201)
    draws = sorted(sum(majority[ids[rng.randrange(len(ids))]] for _ in ids) / len(ids) for _ in range(2000))
    result = {"clips": len(ids), "rounds": shares, "spread": max(shares.values()) - min(shares.values()),
              "all_rounds_agree": agreed, "flip": len(ids) - agreed, "majority": share,
              "majority_margin": [draws[int(0.025 * 1999)], draws[int(0.975 * 1999)]], "missing": missing,
              "flipped_ids": sorted(i for i, v in votes.items() if v not in (0, len(rounds)))}
    if args.out:
        args.out.write_text(json.dumps(result, indent=1) + "\n")
    print(f"{len(ids)} drafts, {len(rounds)} rounds" + (f", missing answers {missing}" if missing else ""))
    for name, value in shares.items():
        print(f"  {name:12s} no edit {value * 100:5.1f}%")
    print(f"  spread between rounds {result['spread'] * 100:.1f} points; all rounds agree on {agreed}, and {len(ids) - agreed} drafts flip")
    print(f"  by majority {share * 100:.1f}%, margin over clips {draws[int(0.025 * 1999)] * 100:.1f}% to {draws[int(0.975 * 1999)] * 100:.1f}%")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
