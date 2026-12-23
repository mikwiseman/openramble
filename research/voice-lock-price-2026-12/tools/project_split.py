#!/usr/bin/env python3
"""The project's own development split as a clip list for read.py.  project_split.py SPLIT_DIR OUT_DIR
Only the kinds of clip that Voice Lock's price and its floors are about, and Russian and English in one take."""
import json, sys
from pathlib import Path
S, O = Path(sys.argv[1]).resolve(), Path(sys.argv[2]); O.mkdir(parents=True, exist_ok=True)
KINDS = [f"{k}-{l}" for k in ("H-Quiet", "CR-TalkOver", "CR-Bystander", "CR-Cafe", "CR-Pause", "CR-Ramble-Pause") for l in ("RU", "EN")] + ["H-Switch-EN-RU"]
M = json.loads((S / "manifest.json").read_text())["suites"]; n = 0
with open(O / "clips.jsonl", "w") as f:
    for k in KINDS:
        for r in M[k]:
            who = r.get("owner_speaker") or r["speaker"]
            v = next(p for p in (r.get("owner_enrollment_relpath"), r.get("enrollment_relpath"), f"enrollments/{who}.wav") if p and (S / p).is_file())
            pause = [r["pause_start_s"], r["pause_end_s"]] if "pause_start_s" in r else None
            f.write(json.dumps(dict(id=r["id"], suite=k, path=str(S / r["relpath"]), owner=Path(v).stem, voice=str(S / v), seconds=r["seconds"], ref=r["reference"], source=r.get("source"),
                    strangers=[b["speaker"] for b in r.get("background", [])], said=" ".join(b["text"] for b in r.get("background", [])), pause=pause), ensure_ascii=False) + "\n"); n += 1
print(n, "clips")
