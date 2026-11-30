"""Manifests: one JSON line per clip.

    {"id": "fleurs-en-12741024238657315067", "audio": "/abs/clip.wav", "offset": 0.0, "duration": 12.64,
     "text": "Unfortunately, studying traffic flow ...", "language": "en",
     "source": "fleurs-en", "license": "CC-BY-4.0", "use": "train"}

- `audio` is any file soundfile reads (WAV, FLAC, OGG, MP3); `offset` and `duration` pick a
  piece of it, in seconds. Audio at another rate is resampled to 16 kHz when it is read.
- `use` is "train" or "test". The training loader refuses every "test" row: test sets
  (the Russian board, the scoreboard clips, share-alike sets such as Golos) never train.
- `word_times`, optional, is one entry per word of `text` (split on spaces): [start, end] in
  seconds from `offset`, or null where the word has no reliable time. word_times.py adds
  it from the model's own greedy decoding; cut clips need it.

A manifest is one .jsonl file or a folder of them (searched recursively). Every row of one
file has the same `source`, which is what the loader's mixing shares refer to.
"""
from __future__ import annotations

import json
import os
from pathlib import Path
from typing import Iterator

USES = ("train", "test")
FIELDS = {"id": str, "audio": str, "duration": (int, float), "text": str, "language": str,
          "source": str, "license": str, "use": str}


class TestOnlyRefused(ValueError):
    """A row marked "use": "test" reached the training loader."""
    __test__ = False      # not a pytest class


def check_row(row: dict, where: str = "") -> dict:
    for name, kind in FIELDS.items():
        if not isinstance(row.get(name), kind):
            raise ValueError(f"{where}: field '{name}' missing or not {kind}. A manifest row needs "
                             f"{', '.join(FIELDS)}; data/build.py writes them (README.md, 'Data'). Row: {str(row)[:200]}")
    if row["use"] not in USES:
        raise ValueError(f"{where}: use must be one of {USES}, got {row['use']!r}")
    row.setdefault("offset", 0.0)
    if not (row["duration"] > 0 and row["offset"] >= 0):
        raise ValueError(f"{where}: bad offset or duration in {row['id']}")
    times = row.get("word_times")
    if times is not None and len(times) != len(row["text"].split()):
        raise ValueError(f"{where}: {row['id']} has {len(times)} word times for {len(row['text'].split())} words")
    return row


def refuse_test(row: dict, where: str = "") -> dict:
    if row["use"] != "train":
        raise TestOnlyRefused(f"{where}: {row['source']} row {row['id']} is marked use={row['use']!r}. "
                              "Test sets never train; take this file out of the training manifest.")
    return row


def manifest_files(path: Path) -> list[Path]:
    path = Path(path)
    if path.is_file():
        return [path]
    files = sorted(p for p in path.rglob("*.jsonl"))
    if not files:
        raise FileNotFoundError(f"no .jsonl manifest in {path}")
    return files


def read_rows(path: Path) -> Iterator[dict]:
    with open(path, encoding="utf-8") as handle:
        for number, line in enumerate(handle, 1):
            if line.strip():
                yield check_row(json.loads(line), f"{path}:{number}")


def first_row(path: Path) -> dict:
    return next(iter(read_rows(path)))


def write_rows(path: Path, rows) -> int:
    """Write rows as JSON lines, atomically. Returns the number written."""
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    temporary = path.with_suffix(path.suffix + ".tmp")
    count = 0
    with open(temporary, "w", encoding="utf-8") as handle:
        for row in rows:
            handle.write(json.dumps(check_row(row, str(path)), ensure_ascii=False) + "\n")
            count += 1
    os.replace(temporary, path)
    return count


def write_source(folder: Path, name: str, rows: list[dict], shard_rows: int = 50_000) -> list[Path]:
    """<folder>/<name>.jsonl, or <folder>/<name>/part-NNNNN.jsonl when there are more than `shard_rows`
    rows, so the loader can shuffle large sets shard by shard without holding them in memory."""
    folder = Path(folder)
    if len(rows) <= shard_rows:
        path = folder / f"{name}.jsonl"
        write_rows(path, rows)
        return [path]
    paths = []
    for index, start in enumerate(range(0, len(rows), shard_rows)):
        path = folder / name / f"part-{index:05d}.jsonl"
        write_rows(path, rows[start : start + shard_rows])
        paths.append(path)
    return paths
