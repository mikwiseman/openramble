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
    python3 boards/fetch_ru.py --limit 600 --gate 600
    python3 boards/fetch_ru.py --limit 600 --unseen

--gate N adds a key <set>_gate to inputs.json for each set: the next N clips of the same
shuffle, so none of them is among the first --limit clips. The first clips are the test, measured
next to the rivals, and the gate clips decide the trials (EVAL.md, rule 4). The test keys are
checked against what the file already holds and are left as they are. It reads the archives
already on disk and downloads nothing when they are there.

--unseen adds two sets that neither our training nor the Russian teacher has seen, and leaves
the other keys as they are. The training parts of Russian LibriSpeech and SOVA RuDevices are in
our Russian trial, and the base model was trained on Golos, so a gain on the four sets above
can be the habits of those sets. Open STT has three validation sets labelled by hand, under
CC BY-NC, so they are for testing only. We train on no part of Open STT, and the teacher's
makers use these sets as tests. The copies are Malecc's on Hugging Face, pinned by revision and
checked by hash, and --limit clips of each test file are chosen by the same seed:

    openstt_youtube   speech from YouTube. Our Russian training audio is also from YouTube
                      (YODAS), and nobody has checked that no video is in both.
    openstt_calls     phone calls. Nothing we train on is a phone call, so this one is surely
                      unseen. The sound is a telephone line, which is far from a dictation.

The clips are short, about two seconds at the median, and the text is in lower case with no marks.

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
UNSEEN = {  # name: (repository, revision, file, SHA-256 of the file)
    "openstt_youtube": ("Malecc/public_youtube700_val", "b5bd03afb6a0f1e2c74a617ca46712ab6b9ce624",
                        "data/test-00000-of-00001.parquet", "47f1006d4ca2754376637857cb83ffe70c8242b59a6729a22462aada5107fd92"),
    "openstt_calls": ("Malecc/asr_calls_2_val", "36f9769d1548bfa9282b615737e5c29e29149198",
                      "data/test-00000-of-00001.parquet", "432356cea64e22dac2cb1ea9a7fdc22a9d5c3a366ea525a71600013258acf865"),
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


def archives(name: str, repo: str) -> list[Path]:
    """The set's test files, fetched when they are not on disk yet."""
    folder = ROOT / name / "parquet"
    found = sorted(folder.glob("test-*.parquet"), key=lambda path: int(path.stem.split("-")[1]))
    if found:
        return found
    for index, url in enumerate(test_files(repo)):
        fetch(url, folder / f"test-{index}.parquet")
    return sorted(folder.glob("test-*.parquet"), key=lambda path: int(path.stem.split("-")[1]))


def test_files(repo: str) -> list[str]:
    with urllib.request.urlopen(f"https://huggingface.co/api/datasets/{repo}/parquet", timeout=60) as response:
        listing = json.load(response)
    return listing["default"]["test"]


def clips_of(files: list[Path]) -> list:
    rows = []
    for parquet in files:
        table = pq.read_table(parquet)
        text_column = next(c for c in TEXT_COLUMNS if c in table.column_names)
        audio = table.column("audio").to_pylist()
        texts = table.column(text_column).to_pylist()
        rows += [(a, t) for a, t in zip(audio, texts) if a and a.get("bytes") and t and t.strip()]
    return rows


def unseen(limit: int) -> None:
    inputs = json.loads((ROOT / "inputs.json").read_text())
    for name, (repo, revision, file, expected) in UNSEEN.items():
        parquet = ROOT / name / "parquet" / "test-0.parquet"
        fetch(f"https://huggingface.co/datasets/{repo}/resolve/{revision}/{file}", parquet)
        if hashlib.sha256(parquet.read_bytes()).hexdigest() != expected:
            raise SystemExit(f"{parquet} is not the pinned file")
        rows = clips_of([parquet])
        if limit and len(rows) > limit:
            random.Random(SEED).shuffle(rows)
            rows = rows[:limit]
        inputs[name] = written(name, rows)
        print(f"{name}: {len(inputs[name])} clips from {repo}")
    (ROOT / "inputs.json").write_text(json.dumps(inputs, ensure_ascii=False, indent=1) + "\n")
    print(f"wrote {ROOT / 'inputs.json'}")


def written(name: str, rows: list) -> list[dict]:
    """Each clip as a 16 kHz WAV file, and its line for inputs.json."""
    folder = ROOT / name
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
    return out


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--limit", type=int, default=0, help="at most this many clips per set, chosen by a fixed seed")
    parser.add_argument("--gate", type=int, default=0, help="also the next clips of the shuffle, as <set>_gate")
    parser.add_argument("--unseen", action="store_true", help="only add the two Open STT sets, see the top of this file")
    args = parser.parse_args()
    if args.unseen:
        unseen(args.limit)
        return
    if args.gate and not args.limit:
        parser.error("--gate needs --limit, the size of the test it must stay out of")
    stored = json.loads((ROOT / "inputs.json").read_text()) if args.gate else {}
    inputs: dict[str, list[dict]] = {}
    for name, repo in SETS.items():
        rows = clips_of(archives(name, repo))
        later = []
        if args.limit and len(rows) > args.limit:
            random.Random(SEED).shuffle(rows)
            rows, later = rows[: args.limit], rows[args.limit:]
        if not args.gate:
            inputs[name] = written(name, rows)
            print(f"{name}: {len(inputs[name])} clips from {repo}")
            continue
        test = [f"{name}-{hashlib.sha256(audio['bytes']).hexdigest()[:20]}" for audio, _ in rows]
        if test != [row["id"] for row in stored[name]]:
            raise SystemExit(f"{name}: the first {args.limit} clips are not the test in inputs.json, so no gate was made")
        taken, chosen = set(test), []
        for audio, text in later:   # a recording that is in the archive twice stays out
            clip = f"{name}-{hashlib.sha256(audio['bytes']).hexdigest()[:20]}"
            if clip not in taken and len(chosen) < args.gate:
                taken.add(clip)
                chosen.append((audio, text))
        inputs[name] = stored[name]
        inputs[f"{name}_gate"] = written(name, chosen)
        said = {row["reference"] for row in stored[name]}
        print(f"{name}_gate: {len(chosen)} clips outside the test's {len(test)}, "
              f"{sum(row['reference'] in said for row in inputs[f'{name}_gate'])} with a text the test also has")
    if args.gate:
        inputs = {**stored, **inputs}
    (ROOT / "inputs.json").write_text(json.dumps(inputs, ensure_ascii=False, indent=1) + "\n")
    print(f"wrote {ROOT / 'inputs.json'}")


if __name__ == "__main__":
    main()
