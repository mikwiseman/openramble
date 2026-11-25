#!/usr/bin/env python3
"""Fetch the public Russian test sets of the independent Russian board.

The board (https://huggingface.co/spaces/ESpeech/russian_asr_leaderboard) scores
11 sets. Four of them are public, and bond005's Hugging Face mirrors hold their
test splits as Parquet files: Russian LibriSpeech, Golos Crowd, Golos Farfield
and SOVA RuDevices. Only the test splits are fetched, for measuring, never for
training.

Every clip is written as 16 kHz mono 16-bit WAV with afconvert, as the scorecard
does, and listed in one JSON file in the scorecard's input format, one key per
set, so `train/engine_run.py` and `train/score.py` can read it:

    python3 boards/fetch_ru.py                 # everything
    python3 boards/fetch_ru.py --limit 400     # at most 400 clips per set

Output: ~/.openramble/voice/boards/ru/{<set>/wav/*.wav, inputs.json}
"""
from __future__ import annotations

import argparse
import hashlib
import io
import json
import random
import subprocess
import urllib.request
from pathlib import Path

import pyarrow.parquet as pq

ROOT = Path.home() / ".openramble/voice/boards/ru"
SETS = {
    "ruls": "bond005/rulibrispeech",
    "golos_farfield": "bond005/sberdevices_golos_100h_farfield",
    "golos_crowd": "bond005/sberdevices_golos_10h_crowd",
    "sova_devices": "bond005/sova_rudevices",
}
TEXT_COLUMNS = ("transcription", "text", "sentence", "normalized_text")
SEED = 20261125


def fetch(url: str, path: Path) -> None:
    if path.exists():
        return
    path.parent.mkdir(parents=True, exist_ok=True)
    subprocess.run(["curl", "--fail", "--location", "--silent", "--show-error", "--retry", "3",
                    url, "-o", str(path) + ".part"], check=True)
    Path(str(path) + ".part").rename(path)


def test_files(repo: str) -> list[str]:
    with urllib.request.urlopen(f"https://huggingface.co/api/datasets/{repo}/parquet", timeout=60) as response:
        listing = json.load(response)
    return listing["default"]["test"]


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--limit", type=int, default=0, help="at most this many clips per set, chosen by a fixed seed")
    args = parser.parse_args()
    inputs: dict[str, list[dict]] = {}
    for name, repo in SETS.items():
        folder = ROOT / name
        rows = []
        for index, url in enumerate(test_files(repo)):
            parquet = folder / "parquet" / f"test-{index}.parquet"
            fetch(url, parquet)
            table = pq.read_table(parquet)
            text_column = next(c for c in TEXT_COLUMNS if c in table.column_names)
            audio = table.column("audio").to_pylist()
            texts = table.column(text_column).to_pylist()
            rows += [(a, t) for a, t in zip(audio, texts) if a and a.get("bytes") and t and t.strip()]
        if args.limit and len(rows) > args.limit:
            random.Random(SEED).shuffle(rows)
            rows = rows[: args.limit]
        out = []
        (folder / "src").mkdir(parents=True, exist_ok=True)
        (folder / "wav").mkdir(parents=True, exist_ok=True)
        for audio, text in rows:
            data = audio["bytes"]
            digest = hashlib.sha256(data).hexdigest()[:20]
            suffix = Path(audio.get("path") or "clip.wav").suffix or ".wav"
            source = folder / "src" / f"{digest}{suffix}"
            wav = folder / "wav" / f"{digest}.wav"
            if not wav.exists():
                source.write_bytes(data)
                subprocess.run(["afconvert", "-f", "WAVE", "-d", "LEI16@16000", "-c", "1", str(source), str(wav)],
                               check=True, capture_output=True)
                source.unlink()
            out.append({"id": f"{name}-{digest}", "language": "ru", "path": str(wav), "reference": text.strip()})
        inputs[name] = out
        print(f"{name}: {len(out)} clips from {repo}")
    (ROOT / "inputs.json").write_text(json.dumps(inputs, ensure_ascii=False, indent=1) + "\n")
    print(f"wrote {ROOT / 'inputs.json'}")


if __name__ == "__main__":
    main()
