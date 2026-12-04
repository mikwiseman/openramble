#!/usr/bin/env python3
"""The board of sounds without speech: what a model writes when nobody speaks.

A dictation app hears keyboards, doors, rain, engines and coughs between the words. The right
text for all of them is no text. The scorecard's guard had eleven made clips of silence and
noise, which cannot show a rate under a few percent, and recorded sounds are the harder case
(notes/evaluation-practice.md, section 3). This board has both:

    recorded   ESC-50: 2,000 recordings of five seconds in 50 kinds, 40 of each. Animals, rain
               and wind, a person coughing, laughing or breathing, doors, keyboards, vacuum
               cleaners, sirens, engines, trains. They are cut from 1,524 Freesound recordings,
               and a margin is drawn by those recordings. The set is CC BY-NC, so it is for
               testing only, and no part of it is in our training. Training uses MUSAN's noise
               and FSD50K's crowd clips, which is why neither is used here. ESC-50 has no music.
    made       the scorecard's own eleven clips: silence of 2, 10 and 45 seconds, and white, pink
               and brown noise, mains hum and clicks.

    python3 boards/nospeech.py build
    nice -n 15 python3 boards/gate_run.py --model-dir ~/.openramble/voice/gate/models/shipped \\
        --out ~/.openramble/voice/boards/nospeech/out/ultra \\
        --inputs ~/.openramble/voice/boards/nospeech/inputs.json --suites recorded,made
    cd train && uv run --quiet --with jiwer==4.0.0 --with numpy python ../boards/nospeech.py score \\
        ultra=~/.openramble/voice/boards/nospeech/out/ultra [--out ../boards/results/nospeech.json]

build   fetches ESC-50 at a pinned commit, checks its list of clips by hash, writes every clip as
        16 kHz mono 16-bit WAV, and writes inputs.json with the two suites. The archive is
        deleted afterwards. Each row has the clip's `kind`, its `group` of kinds, and `source`,
        the recording it was cut from.
score   takes <name>=<folder of <suite>.jsonl>. Per suite, and per group of kinds, it gives the
        words written per minute of audio and the share of clips with any word, each with its
        margin. The words are counted as the scorecard counts invented words.

Output: ~/.openramble/voice/boards/nospeech/{esc50/*.wav, inputs.json}
"""
from __future__ import annotations

import argparse
import csv
import hashlib
import io
import json
import subprocess
import sys
import zipfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = Path.home() / ".openramble/voice/boards/nospeech"
SCORECARD = Path.home() / ".openramble/voice/scorecard-root/scorecard-inputs.json"
COMMIT = "33c8ce9eb2cf0b1c2f8bcf322eb349b6be34dbb6"
ARCHIVE = f"https://github.com/karolpiczak/ESC-50/archive/{COMMIT}.zip"
LIST_SHA256 = "ca660da60191a97de289983a05821c9382d852a38a2ba8428980816b68cf6246"   # of meta/esc50.csv at that commit
GROUPS = ("animals", "nature and water", "a person, without words", "indoors", "outdoors")   # ten kinds each, in the set's order


def build() -> None:
    ROOT.mkdir(parents=True, exist_ok=True)
    archive = ROOT / "esc50.zip"
    if not archive.exists():
        subprocess.run(["curl", "--fail", "--location", "--silent", "--show-error", "--retry", "3",
                        ARCHIVE, "-o", str(archive) + ".part"], check=True)
        Path(str(archive) + ".part").rename(archive)
    folder, scratch = ROOT / "esc50", ROOT / "esc50-source"
    folder.mkdir(exist_ok=True)
    scratch.mkdir(exist_ok=True)
    recorded = []
    with zipfile.ZipFile(archive) as bundle:
        top = f"ESC-50-{COMMIT}"
        listing = bundle.read(f"{top}/meta/esc50.csv")
        found = hashlib.sha256(listing).hexdigest()
        if found != LIST_SHA256:
            raise SystemExit(f"meta/esc50.csv has SHA-256 {found}, and this script pins {LIST_SHA256}")
        for row in csv.DictReader(io.StringIO(listing.decode())):
            wav = folder / row["filename"]
            if not wav.exists():
                source = scratch / row["filename"]
                source.write_bytes(bundle.read(f"{top}/audio/{row['filename']}"))
                subprocess.run(["afconvert", "-f", "WAVE", "-d", "LEI16@16000", "-c", "1", str(source), str(wav)],
                               check=True, capture_output=True)
                source.unlink()
            recorded.append({"id": f"esc50-{row['filename'][:-4]}", "path": str(wav), "seconds": 5.0,
                             "kind": row["category"], "group": GROUPS[int(row["target"]) // 10], "source": row["src_file"]})
    scratch.rmdir()
    made = [{"id": clip["id"], "path": clip["path"], "seconds": clip["duration_seconds"], "kind": clip["id"],
             "group": "made", "source": clip["id"]}
            for clip in json.loads(SCORECARD.read_text())["generated"] if clip["suite"] == "noise"]
    (ROOT / "inputs.json").write_text(json.dumps({"recorded": recorded, "made": made}, ensure_ascii=False, indent=1) + "\n")
    archive.unlink()
    print(f"recorded: {len(recorded)} clips from {len({r['source'] for r in recorded})} recordings, "
          f"{len({r['kind'] for r in recorded})} kinds. made: {len(made)} clips. wrote {ROOT / 'inputs.json'}")


def score(specs: list[str], out: Path | None) -> int:
    sys.path.insert(0, str(HERE.parent / "train"))
    sys.path.insert(0, str(HERE))
    import margins
    from score import scorecard

    card = scorecard()
    inputs = json.loads((ROOT / "inputs.json").read_text())
    result: dict = {}
    for spec in specs:
        name, _, folder = spec.partition("=")
        entry: dict = {}
        for suite, rows in inputs.items():
            path = Path(folder).expanduser() / f"{suite}.jsonl"
            if not path.exists():
                continue
            texts = {r["id"]: r.get("text", "") for r in map(json.loads, filter(str.strip, path.read_text().splitlines()))}
            clips = [r for r in rows if r["id"] in texts]
            parts = {suite: clips, **({f"{suite}, {group}": [r for r in clips if r["group"] == group] for group in GROUPS}
                                      if suite == "recorded" else {})}
            for label, part in parts.items():
                written = [card.invented_words(texts[r["id"]])[0] for r in part]
                sources = [r["source"] for r in part]
                rate, rate_margin = margins.ratio(written, [r["seconds"] for r in part], 60.0, groups=sources)
                share, share_margin = margins.ratio([w > 0 for w in written], [1] * len(part), groups=sources)
                entry[label] = {"clips": len(part), "recordings": len(set(sources)), "minutes": round(sum(r["seconds"] for r in part) / 60, 1),
                                "words": sum(written), "words_per_minute": round(rate, 2),
                                "words_per_minute_margin": [round(x, 2) for x in rate_margin],
                                "clips_with_words": round(share, 4), "clips_with_words_margin": [round(x, 4) for x in share_margin]}
            worst: dict[str, list] = {}
            for r in clips:
                worst.setdefault(r["kind"], []).append(card.invented_words(texts[r["id"]])[0] > 0)
            if suite == "recorded":
                entry["recorded, by kind, share of clips with words"] = {
                    kind: round(sum(flags) / len(flags), 3) for kind, flags in sorted(worst.items(), key=lambda item: -sum(item[1]))}
        result[name] = entry
    if out:
        out.write_text(json.dumps(result, ensure_ascii=False, indent=1) + "\n")
    for name, entry in result.items():
        print(f"== {name}")
        for label, row in entry.items():
            if "clips" in row:
                print(f"  {label:36s} {row['clips']:5d} clips, {row['recordings']:4d} recordings  "
                      f"words a minute {row['words_per_minute']:6.2f} [{row['words_per_minute_margin'][0]:.2f}, {row['words_per_minute_margin'][1]:.2f}]  "
                      f"clips with words {row['clips_with_words'] * 100:5.1f}% [{row['clips_with_words_margin'][0] * 100:.1f}, {row['clips_with_words_margin'][1] * 100:.1f}]")
            else:
                print(f"  {label}: " + ", ".join(f"{kind} {share * 100:.0f}%" for kind, share in list(row.items())[:12]))
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("build", help="fetch the recorded sounds and write inputs.json")
    s = commands.add_parser("score", help="words a minute and the share of clips with any word")
    s.add_argument("models", nargs="+", help="<name>=<folder of <suite>.jsonl files>")
    s.add_argument("--out", type=Path)
    args = parser.parse_args()
    if args.command == "build":
        build()
        return 0
    return score(args.models, args.out)


if __name__ == "__main__":
    raise SystemExit(main())
