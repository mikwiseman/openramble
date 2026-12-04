#!/usr/bin/env python3
"""Download chosen YODAS-Granary files exactly as fetch/lock.json pins them, sha256 checked,
to where fetch.py puts them ($DATA_ROOT/yodas-granary/...). For the kept-hours study only.

    $TRAIN_PY label/study/get_yodas.py <lock path> ...
"""
import hashlib
import json
import os
import subprocess
import sys
from pathlib import Path

TRAIN = Path(__file__).resolve().parents[2]
DATA_ROOT = Path(os.environ.get("DATA_ROOT", Path(os.environ.get("TRAIN_ROOT", Path.home() / ".openramble/voice/train")) / "data"))
lock = json.loads((TRAIN / "fetch/lock.json").read_text())["sources"]
entries = {f["path"]: f for name in ("yodas-granary-ru", "yodas-granary-en") for f in lock[name]["files"]}
for path in sys.argv[1:]:
    f = entries[path]
    target = DATA_ROOT / path
    if target.exists() and target.stat().st_size == f["size"]:
        print(f"{path}: here")
        continue
    kind, repo, revision, inner = f["hf"]
    target.parent.mkdir(parents=True, exist_ok=True)
    url = f"https://huggingface.co/{'datasets/' if kind == 'dataset' else ''}{repo}/resolve/{revision}/{inner}"
    subprocess.run(["curl", "-sSL", "--fail", "-o", str(target), url], check=True)
    digest = hashlib.sha256(target.read_bytes()).hexdigest()
    if digest != f["sha256"]:
        target.unlink()
        sys.exit(f"{path}: sha256 {digest}, the lock says {f['sha256']}")
    print(f"{path}: {f['size'] / 1e6:.0f} MB, {f['hours']} h, sha256 ok", flush=True)
