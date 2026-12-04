#!/usr/bin/env python3
"""Download one model file pinned to a commit, check its SHA-256, and keep the ledger.

    python3 fetch.py <owner/repo> <commit> <file> <folder name>

The file goes to ~/.openramble/voice/teachers/<folder name>/<file>. The SHA-256 is
checked against the hash Hugging Face lists for that commit, and every download
is written to results/downloads.json. The total stays under 25 GB: a file that
would pass it is refused.
"""
from __future__ import annotations

import fcntl
import hashlib
import json
import subprocess
import sys
import urllib.request

from common import RESULTS, TEACHERS

BUDGET = 25e9
LEDGER = RESULTS / "downloads.json"
# Taken out to stay inside 25 GB of traffic after restarts of the queue left duplicate
# downloads of the Qwen3-ASR file running (stopped, about 2 to 3 GB wasted).
REFUSED = {"granite-speech-4.1-2b-Q6_K.gguf": "dropped for the download budget",
           "Voxtral-Mini-4B-Realtime-2602-Q6_K.gguf": "replaced by Q4_K_M for the download budget"}


def listed_sha256(repo: str, commit: str, filename: str) -> tuple[str | None, int]:
    """The SHA-256 Hugging Face lists for a large (LFS) file; small files are listed by git hash only."""
    with urllib.request.urlopen(f"https://huggingface.co/api/models/{repo}/tree/{commit}?recursive=true") as reply:
        entries = json.load(reply)
    entry = next(e for e in entries if e["path"] == filename)
    return (entry.get("lfs") or {}).get("oid"), entry["size"]


def main() -> int:
    repo, commit, filename, folder = sys.argv[1:5]
    if filename in REFUSED:
        sys.exit(f"refused: {filename}, {REFUSED[filename]}")
    ledger = json.loads(LEDGER.read_text()) if LEDGER.exists() else []
    target = TEACHERS / folder / filename
    if any(e["repo"] == repo and e["file"] == filename and e["commit"] == commit for e in ledger) and target.exists():
        print(f"{target} already downloaded")
        return 0
    expected, size = listed_sha256(repo, commit, filename)
    spent = sum(e["bytes"] for e in ledger)
    if spent + size > BUDGET:
        sys.exit(f"refused: {spent / 1e9:.2f} GB spent, {size / 1e9:.2f} GB more passes the 25 GB budget")
    target.parent.mkdir(parents=True, exist_ok=True)
    url = f"https://huggingface.co/{repo}/resolve/{commit}/{filename}"
    subprocess.run(["curl", "-sSL", "--fail", "-o", str(target), url], check=True)
    digest = hashlib.sha256()
    with target.open("rb") as handle:
        for block in iter(lambda: handle.read(1 << 22), b""):
            digest.update(block)
    if expected and digest.hexdigest() != expected:
        target.unlink()
        sys.exit(f"SHA-256 mismatch for {filename}: {digest.hexdigest()} != {expected}")
    expected = digest.hexdigest()
    with open(TEACHERS / "downloads.lock", "w") as lock:  # two downloads may finish at once
        fcntl.flock(lock, fcntl.LOCK_EX)
        ledger = json.loads(LEDGER.read_text()) if LEDGER.exists() else []
        ledger.append({"repo": repo, "commit": commit, "file": filename, "bytes": size, "sha256": expected,
                       "path": str(target)})
        LEDGER.write_text(json.dumps(ledger, indent=1) + "\n")
    print(f"{target}: {size / 1e9:.2f} GB, sha256 {expected}, total {(spent + size) / 1e9:.2f} GB")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
