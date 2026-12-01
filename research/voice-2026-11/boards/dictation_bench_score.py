#!/usr/bin/env python3
"""Score judged drafts of the Dictation Bench's 151 public clips, with the board's own counting.

    ~/.openramble/voice/boards/dictation-bench/amend-env/bin/python boards/dictation_bench_score.py [--out FILE] [--root FOLDER]

Reads, in ~/.openramble/voice/boards/dictation-bench:
    inputs.json              the clips: id, intended text, spoken text, domain
    drafts-prose.json        our drafts (boards/dictation_bench.sh)
    judge/out-*.json         the judge's answers: {"id", "same": true} or {"id", "same": false, "fixed"}
--root names another folder for the drafts and the judge's answers, such as a run of boards/gate.sh.
The clips are always read from the folder above.

The counting is Voice Arena's `amend-va` 0.2.1 (Apache-2.0): a draft needs no edit when the
normalized draft equals the normalized fixed text, and the share of characters to change is the
character edits over the characters of the fixed texts. The judge here is Claude Opus 5.5 through
our own subagents with the tool's prompt, one judge and not the board's five, on audio files and
not through the microphone path. So the figure guides our work and is not the board's score.
"""
from __future__ import annotations

import argparse
import collections
import json
from pathlib import Path

from amend.metric import char_edits

ROOT = Path.home() / ".openramble/voice/boards/dictation-bench"


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--drafts", default="drafts-prose.json")
    parser.add_argument("--judge", default="judge")
    parser.add_argument("--out", type=Path)
    parser.add_argument("--root", type=Path, default=ROOT)
    args = parser.parse_args()
    clips = {r["id"]: r for r in json.loads((ROOT / "inputs.json").read_text())["dictation_bench"]}
    drafts = {f["name"]: f["text"] for f in json.loads((args.root / args.drafts).read_text())}
    judged = {}
    for path in sorted((args.root / args.judge).glob("out-*.json")):
        for row in json.loads(path.read_text()):
            judged[row["id"]] = row
    missing = sorted(set(clips) - set(judged))
    by_domain = collections.defaultdict(lambda: [0, 0, 0, 0])  # clips, no edit, edits, characters
    rows = []
    for clip_id, row in judged.items():
        draft = drafts[clip_id]
        fixed = draft if row.get("same") else row["fixed"]
        edits, chars = char_edits(draft, fixed)
        domain = clips[clip_id]["domain"]
        for key in (domain, "all"):
            entry = by_domain[key]
            entry[0] += 1
            entry[1] += edits == 0
            entry[2] += edits
            entry[3] += chars
        rows.append({"id": clip_id, "domain": domain, "edits": edits, "characters": chars})
    result = {"judged": len(judged), "missing": missing, "by_domain": {
        k: {"clips": v[0], "no_edit": round(v[1] / v[0], 4), "characters_to_change": round(v[2] / v[3], 4) if v[3] else None}
        for k, v in sorted(by_domain.items())}, "clips": rows}
    if args.out:
        args.out.write_text(json.dumps(result, ensure_ascii=False, indent=1) + "\n")
    print(f"judged {len(judged)} of {len(clips)}" + (f", missing {len(missing)}" if missing else ""))
    for domain, v in result["by_domain"].items():
        print(f"  {domain:20s} clips {v['clips']:3d}  no edit {100 * v['no_edit']:5.1f}%  characters to change {100 * (v['characters_to_change'] or 0):5.2f}%")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
