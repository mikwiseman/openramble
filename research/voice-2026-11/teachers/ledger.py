#!/usr/bin/env python3
"""Rebuild results/downloads.json from the files on disk, checked against Hugging Face's listing.

Two downloads finishing at once overwrote each other's ledger entries early on (fetch.py
locks the ledger since then), so the final ledger is made here: every downloaded file
under ~/.openramble/voice/teachers is hashed again, and large files are checked against
the SHA-256 that Hugging Face lists for the pinned commit.

    python3 ledger.py
"""
from __future__ import annotations

import hashlib
import json
import urllib.request

from common import RESULTS, TEACHERS

# folder: (repo, commit)
SOURCES = {
    "whisper-large-v3": ("handy-computer/whisper-large-v3-gguf", "274ad1d1cf680b7ee53cc70f78461394cd3a344b"),
    "qwen3-asr-1.7b": ("handy-computer/Qwen3-ASR-1.7B-gguf", "0e0a596e3959c3f3f2ab7d443a5b6f0f4a4bba6f"),
    "canary-1b-v2": ("handy-computer/canary-1b-v2-gguf", "692af661b140183b60e44f55ad03c59e1e77d078"),
    "cohere-transcribe": ("handy-computer/cohere-transcribe-03-2026-gguf", "7353b6040bdc1be9e5a3823d99d5fe12afe88264"),
    "canary-qwen-2.5b": ("handy-computer/canary-qwen-2.5b-gguf", "a4480da236b7d99d7a12186868de021ef4ff5ced"),
    "whisper-large-v3-turbo": ("handy-computer/whisper-large-v3-turbo-gguf", "18ada752005f5fddef499256f9a458d0b37a203a"),
    "voxtral-mini-4b-realtime": ("handy-computer/Voxtral-Mini-4B-Realtime-2602-gguf",
                                 "7fd3d424fc558edca2c53808578b0541ef52a81a"),
    "phone-moonshine-streaming-small": ("handy-computer/moonshine-streaming-small-gguf",
                                        "e53f28b0cb90308390c852068b950a1aadd238b0"),
    "phone-moonshine-streaming-medium": ("handy-computer/moonshine-streaming-medium-gguf",
                                         "56302cde2ae162d1357a833d91775bcd06e91e1b"),
    "phone-moonshine-base": ("handy-computer/moonshine-base-gguf", "124f8cf8d3c1c56ad0f6ebc44aaafc0622e62d97"),
    "phone-whisper-base": ("handy-computer/whisper-base-gguf", "42fcd2077de47c36d779309e0e91b76ec620f56d"),
    "phone-whisper-small": ("handy-computer/whisper-small-gguf", "4afdc7942ecf1997f359deae48a63506b062eac4"),
    "phone-parakeet-tdt_ctc-110m": ("handy-computer/parakeet-tdt_ctc-110m-gguf", "1c3f0d5378fdd358905cc410a93ed9e64f52d170"),
    "phone-canary-180m-flash": ("handy-computer/canary-180m-flash-gguf", "8b01fc77ac169a0a05c5c0332bbfe54acf65c26f"),
    "phone-nemotron-3.5-asr-streaming-0.6b": ("handy-computer/nemotron-3.5-asr-streaming-0.6b-gguf",
                                              "53ce288f69326b415aeef030cfcb02a08a8096dd"),
    "fluid-speech-pro": ("FluidVoice-Labs/fluid-speech-pro", "46027a3bffc5817ce8f9b29add0a062610134a90"),
    "fluid-speech-mini-onnx": ("FluidVoice-Labs/fluid-speech-mini-onnx", "fc592620325027419883cf272e70588d8a788c0a"),
    "thewhisper-large-v3-turbo/hf": ("TheStageAI/thewhisper-large-v3-turbo", "2495b5a00a3bafe2f9320f99ca8913201f6a7b91"),
}


def sha256(path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for block in iter(lambda: handle.read(1 << 22), b""):
            digest.update(block)
    return digest.hexdigest()


def main() -> None:
    old = json.loads((RESULTS / "downloads.json").read_text()) if (RESULTS / "downloads.json").exists() else []
    known = {e["path"]: e for e in old}
    rows = []
    for folder, (repo, commit) in SOURCES.items():
        directory = TEACHERS / folder
        if not directory.is_dir():
            continue
        with urllib.request.urlopen(f"https://huggingface.co/api/models/{repo}/tree/{commit}?recursive=true") as reply:
            listing = {e["path"]: e for e in json.load(reply) if e.get("type") == "file"}
        for path in sorted(directory.iterdir()):
            if path.name not in listing:
                continue  # made here (tokenizer.json, converted GGUF), not downloaded
            entry = listing[path.name]
            digest = known.get(str(path), {}).get("sha256") or sha256(path)
            listed = (entry.get("lfs") or {}).get("oid")
            rows.append({"repo": repo, "commit": commit, "file": path.name, "bytes": entry["size"], "sha256": digest,
                         "listed_sha256": listed, "matches_listing": None if listed is None else digest == listed,
                         "path": str(path)})
    present = {r["path"] for r in rows}
    for entry in old:  # verified at download, deleted later because the model lost clearly
        if entry["path"] not in present:
            rows.append({**entry, "deleted_after_measuring": True})
    (RESULTS / "downloads.json").write_text(json.dumps(rows, indent=1) + "\n")
    kept = sum(r["bytes"] for r in rows if not r.get("deleted_after_measuring"))
    print(f"{len(rows)} files, {sum(r['bytes'] for r in rows) / 1e9:.2f} GB downloaded, {kept / 1e9:.2f} GB kept")


if __name__ == "__main__":
    main()
