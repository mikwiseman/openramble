#!/usr/bin/env python3
"""Whispered speech: ten EARS speakers reading the same words in a whisper and normally.

A model that learns to ignore quiet voices behind the speaker may start to drop the speaker's own
quiet words. This board watches for that: deleted words on whispered readings, next to the same
Rainbow Passage read normally by the same people. EARS is CC BY-NC 4.0, so it is test only.
train/fetch pins the files (source `ears-whispered`).

    cd research/voice-2026-11/train && source env.sh
    $TRAIN_PY fetch/fetch.py get ears-whispered
    $TRAIN_PY ../boards/whispered.py build
    SCORECARD_INPUTS=~/.openramble/voice/boards/whispered/inputs.json python3 engine_run.py asr-bench \\
        --model-dir $TRAIN_ROOT/shipped-link --suite whisper --out ~/.openramble/voice/boards/whispered/out/ultra/whisper.jsonl
    (the same for --suite regular)
    uv run --quiet --with jiwer==4.0.0 python ../boards/whispered.py score \\
        ultra=~/.openramble/voice/boards/whispered/out/ultra [--out ../boards/results/whispered.json]

build   converts each 48 kHz file to 16 kHz, one channel, 16 bits under
        ~/.openramble/voice/boards/whispered/audio/<speaker>/ and writes inputs.json in the
        scorecard's format with two suites: `whisper` (8 Rainbow parts and 4 sets of sentences
        per speaker) and `regular` (the same 8 Rainbow parts read normally).
score   word errors with inserted and deleted words apart, bad takes, and the whispered Rainbow
        parts alone, which are the same words as the regular suite.
"""
from __future__ import annotations

import argparse
import json
import os
import re
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = Path.home() / ".openramble/voice/boards/whispered"
DATA_ROOT = Path(os.environ.get("DATA_ROOT", Path(os.environ.get(
    "TRAIN_ROOT", Path.home() / ".openramble/voice/train")) / "data"))


def build() -> None:
    import soundfile

    sys.path.insert(0, str(HERE.parent / "train"))
    from data.audio import read_clip

    transcripts = json.loads((DATA_ROOT / "ears" / "transcripts.json").read_text())
    out: dict[str, list[dict]] = {"whisper": [], "regular": []}
    for source in sorted((DATA_ROOT / "ears").glob("p*/*.wav")):
        style = re.search(r"_(whisper|regular)$", source.stem).group(1)
        speaker = source.parent.name
        wave = read_clip(str(source))
        path = ROOT / "audio" / speaker / source.name
        path.parent.mkdir(parents=True, exist_ok=True)
        soundfile.write(str(path), wave, 16000, subtype="PCM_16")
        out[style].append({"id": f"{speaker}-{source.stem}", "language": "en", "path": str(path),
                           "reference": transcripts[source.stem], "speaker": speaker, "style": style,
                           "passage": source.stem.split("_")[0], "seconds": round(len(wave) / 16000, 2)})
    (ROOT / "inputs.json").write_text(json.dumps(out, ensure_ascii=False, indent=1) + "\n")
    for suite, rows in out.items():
        print(f"{suite}: {len(rows)} clips from {len({r['speaker'] for r in rows})} speakers, "
              f"{sum(r['seconds'] for r in rows) / 60:.1f} minutes")
    print(f"wrote {ROOT / 'inputs.json'}")


def score(specs: list[str], out: Path | None) -> int:
    sys.path.insert(0, str(HERE))
    sys.path.insert(0, str(HERE.parent / "train"))
    from score import scorecard
    from svq import counted, texts_of

    card = scorecard()
    inputs = json.loads((ROOT / "inputs.json").read_text())
    result: dict = {}
    for spec in specs:
        name, _, folder = spec.partition("=")
        folder = Path(folder).expanduser()
        entry = {}
        for suite, rows in inputs.items():
            if not (folder / f"{suite}.jsonl").exists():
                continue
            texts = texts_of(folder / f"{suite}.jsonl")
            groups = {suite: rows}
            if suite == "whisper":
                groups["whisper, Rainbow parts only"] = [r for r in rows if r["passage"] == "rainbow"]
            for label, clips in groups.items():
                row = counted(card.norm, [(r["reference"], texts[r["id"]]) for r in clips if r["id"] in texts])
                if row:
                    row["deleted_words"] = round(row["deleted"] * row["reference_words"])
                    entry[label] = row
        result[name] = entry
    if out:
        out.write_text(json.dumps(result, ensure_ascii=False, indent=1) + "\n")
    for name, entry in result.items():
        print(f"== {name}")
        for label, row in entry.items():
            print(f"  {label:28s} {row['clips']:>4} clips  wer {row['wer'] * 100:6.2f}%  deleted {row['deleted'] * 100:5.2f}% "
                  f"({row['deleted_words']} of {row['reference_words']} words)  inserted {row['inserted'] * 100:5.2f}%  "
                  f"bad takes {row['bad_takes'] * 100:5.1f}%")
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("build", help="convert the clips and write inputs.json")
    s = commands.add_parser("score", help="word errors and deleted words, whispered and regular")
    s.add_argument("models", nargs="+", help="<name>=<folder with whisper.jsonl and regular.jsonl>")
    s.add_argument("--out", type=Path)
    args = parser.parse_args()
    if args.command == "build":
        build()
        return 0
    return score(args.models, args.out)


if __name__ == "__main__":
    raise SystemExit(main())
