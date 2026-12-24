# /// script
# requires-python = ">=3.11"
# dependencies = ["numpy", "scipy", "onnxruntime", "jiwer", "whisper-normalizer"]
# ///
"""A session in which the noise was off for some sentences, and the extra round in which they were read again, as one session to count.

  uv run join.py SESSION_FOLDER EXTRA_ROUND_FOLDER NEW_FOLDER

NEW_FOLDER gets only links and its own session.json: the pairs of the first session that count (count.py's rule about the noise), all pairs of the extra round,
and the voice sample, the silences and the takes in quiet of the first. Both sessions stay as they are.
"""
import json, os, sys
from pathlib import Path

import count


def main():
    one, two, out = (Path(p).resolve() for p in sys.argv[1:4])
    first, extra = (json.loads((d / "session.json").read_text()) for d in (one, two))
    by = {}
    for r in first["rows"]:
        if r["kind"] == "aloud": by.setdefault(r["id"], {})[r["way"]] = r
    good = count.without_quiet(one, {i: pair for i, pair in by.items() if len(pair) == 2})
    rows = [(one, r) for r in first["rows"] if r["kind"] != "aloud" or r["id"] in good] + [(two, r) for r in extra["rows"] if r["kind"] == "aloud"]
    names = [(r["id"], r["way"]) for _, r in rows if r["kind"] == "aloud"]
    if len(names) != len(set(names)): sys.exit("a sentence counts in both")
    out.mkdir(parents=True, mode=0o700)
    os.symlink(one / first["sample"], out / first["sample"])
    for folder, r in rows:
        for kind in ("file", "apple", "film"):
            if r.get(kind): os.symlink(folder / r[kind], out / r[kind])
    first["rows"], first["joined"] = [r for _, r in rows], [one.name, two.name]
    (out / "session.json").write_text(json.dumps(first, ensure_ascii=False, indent=1))
    print(f"{len(good)} pairs of the first session, {len(names) // 2 - len(good)} of the extra round")


if __name__ == "__main__":
    main()
