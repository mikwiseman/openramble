#!/usr/bin/env python3
"""Download the only two things this pilot may take from Hugging Face.

    moondream/parakeet-ultra      at the revision the fork's converter pins
    nvidia/parakeet-tdt-0.6b-v3   the .nemo archive: NeMo's config, tokenizer and base weights

Both land in $HF_HOME (set by env.sh to ~/.openramble/voice/train/hf). Once they
are there, nothing in the pilot touches the network again.
"""
from __future__ import annotations

import json
import sys
from pathlib import Path

from huggingface_hub import hf_hub_download, snapshot_download

ULTRA_REPO = "moondream/parakeet-ultra"
ULTRA_REVISION = "73175eb7aeb0d82f1e2a6b53b3aabc10a90bcd0b"  # convert-parakeet.py, profile parakeet-ultra
ULTRA_FILES = ["config.json", "model.safetensors", "tokenizer.json", "README.md"]
V3_REPO = "nvidia/parakeet-tdt-0.6b-v3"
V3_REVISION = "541d1f99c6b0c3cd0b11a95167540bb8edefd82b"      # main on 2026-11-25
V3_FILE = "parakeet-tdt-0.6b-v3.nemo"


def _local_first(download):
    try:
        return Path(download(local_files_only=True))
    except Exception:
        return Path(download(local_files_only=False))


def ultra_dir() -> Path:
    path = _local_first(lambda **kw: snapshot_download(
        ULTRA_REPO, revision=ULTRA_REVISION, allow_patterns=ULTRA_FILES, **kw))
    if not all((path / name).exists() for name in ULTRA_FILES):
        path = Path(snapshot_download(ULTRA_REPO, revision=ULTRA_REVISION, allow_patterns=ULTRA_FILES))
    return path


def v3_nemo() -> Path:
    return _local_first(lambda **kw: hf_hub_download(V3_REPO, V3_FILE, revision=V3_REVISION, **kw))


if __name__ == "__main__":
    json.dump({"ultra_dir": str(ultra_dir()), "v3_nemo": str(v3_nemo())}, sys.stdout, indent=2)
    print()
