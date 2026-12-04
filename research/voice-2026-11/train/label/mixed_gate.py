#!/usr/bin/env python3
"""ru-mixed-gate: a gate set for Russian speech with English words in it.

No public set has such speech with labels written by people. This gate is made from Russian
YouTube clips (YODAS-Granary, CC BY 3.0), and its references come from models agreeing, not
from people: a clip is in the gate when GigaAM's e2e variant, Parakeet Ultra and Whisper
large-v3-turbo, three models of different families, all wrote the same English word in Latin
letters. The gate does not say that every word of a clip is right. It says which English words
are in the clip, and the measure is the share of those words a model writes in Latin letters.
Ultra is one of the three, so the model we ship scores 100% by construction: the gate shows
whether training loses English words, not how many more could be won.

    $TRAIN_PY label/mixed_gate.py candidates --parquet F... --export-dir DIR/audio --out DIR/clips.jsonl
    $TRAIN_PY label/label_ru.py --manifest DIR/clips.jsonl --out DIR/labels --check whisper
    $TRAIN_PY label/mixed_gate.py build --labels DIR/labels... [--clips 500]
    $TRAIN_PY label/mixed_gate.py score --texts OUT/ru-mixed-gate.jsonl

  candidates  reads YODAS-Granary Russian parquet files (the pinned ones of fetch/lock.json) and
              keeps the clips whose Granary label has a word of two Latin letters or more, about one
              clip in twenty. Only those clips' audio is written, so a 500 MB file leaves 30 MB.
              With --from-hub the files are read from Hugging Face piece by piece and never stored.
  build       reads what label_ru.py --check whisper wrote for the candidates and keeps a clip
              when the three models share an English word of two letters or more and none of them
              wrote a web address. It writes
                $TRAIN_ROOT/trials/sets/ru-mixed-gate.json   the gate, a JSON list in the form
                    server/recognize.py reads: id, path, language, reference, and english (the agreed
                    words, as they are spelled), video, seconds, reference_from. The reference is the
                    label merge_ru.py gives the clip, or Whisper's text where that rule drops it.
                $TRAIN_ROOT/trials/sets/ru-mixed-gate/       the clips' audio, 16 kHz WAV
                data/held_out/ru-mixed-gate-videos.txt        every video a gate clip comes from
                label/gates/ru-mixed-gate.clips.jsonl         id, video, file and english of each
                    clip, so the gate can be cut again from the pinned files
              data/build.py's yodas-granary builder leaves out every clip of the videos in the
              held-out list, so no training manifest holds the gate or its neighbours.
  score       reads a model's texts for the gate (recognize.py's <set>.jsonl: id and text) and
              prints the share of the English words kept in Latin letters, and the share of clips
              that kept all of theirs.
"""
from __future__ import annotations

import argparse
import json
import os
import re
import shutil
import sys
from collections import Counter
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))

import merge_ru  # noqa: E402
import teachers  # noqa: E402

TRAIN_ROOT = Path(os.environ.get("TRAIN_ROOT", Path.home() / ".openramble/voice/train"))
SETS = TRAIN_ROOT / "trials" / "sets"
HELD_OUT = HERE.parent / "data" / "held_out" / "ru-mixed-gate-videos.txt"
CLIPS = HERE / "gates" / "ru-mixed-gate.clips.jsonl"
LATIN_WORD = re.compile(r"[A-Za-z]{2,}")


def english_of(text: str | None) -> dict[str, list[str]]:
    """The English words of a text, two letters or more: key -> how it is written, in order."""
    return {key: spellings for key, spellings in merge_ru.latin_words(text).items() if len(key) > 1}


def shared_words(e2e: str, ultra: str, whisper: str) -> list[str]:
    """The English words all three models wrote, each as often as the model that wrote it least,
    spelled as Whisper spelled it, in Whisper's order."""
    found = [english_of(text) for text in (e2e, ultra, whisper)]
    if any(merge_ru.WEB_ADDRESS.search(text or "") for text in (e2e, ultra, whisper)):
        return []
    out = []
    for key, spellings in found[2].items():
        if key in found[0] and key in found[1]:
            out += spellings[: min(len(words[key]) for words in found)]
    return out


def kept_share(english: list[str], text: str) -> int:
    """How many of the gate's English words a text has in Latin letters, each counted as often as it is there."""
    have = Counter(key for key, spellings in merge_ru.latin_words(text).items() for _ in spellings)
    want = Counter(word.lower() for word in english)
    return sum(min(count, have[key]) for key, count in want.items())


def remote(path: str):
    """A pinned YODAS-Granary file opened on Hugging Face at the builder's revision, read piece by
    piece: `path` is its place under $DATA_ROOT, yodas-granary/data/<shard>/<folder>/<n>.parquet."""
    from huggingface_hub import HfFileSystem

    sys.path.insert(0, str(HERE.parent))
    from data.build import YODAS_GRANARY_REVISION

    name = path.split("yodas-granary/", 1)[1]
    return HfFileSystem().open(f"datasets/espnet/yodas-granary@{YODAS_GRANARY_REVISION}/{name}", "rb", block_size=1 << 23)


def candidates(parquets: list[Path], export_dir: Path, out: Path, from_hub: bool = False) -> int:
    """With `from_hub` nothing but the candidates' audio touches the disk: the labels of a file are read
    first, and then the audio of the row groups that hold a candidate."""
    import pyarrow.parquet as pq

    rows = []
    for parquet in parquets:
        relative = "/".join(parquet.parts[-5:])               # yodas-granary/data/<shard>/<folder>/<n>.parquet
        columns = ["utt_id", "audio", "duration", "lang", "text", "original_audio_id", "original_audio_offset"]
        file = pq.ParquetFile(remote(relative) if from_hub else parquet)
        for group in range(file.num_row_groups):
            if not any(LATIN_WORD.search(text or "") for text in file.read_row_group(group, columns=["text"]).column("text").to_pylist()):
                continue
            for record in file.read_row_group(group, columns=columns).to_pylist():
                if not LATIN_WORD.search(record["text"] or ""):
                    continue
                path = export_dir / f"{record['utt_id']}.wav"
                if not path.exists():
                    path.parent.mkdir(parents=True, exist_ok=True)
                    path.write_bytes(record["audio"]["bytes"])
                rows.append({"id": record["utt_id"], "audio": str(path), "offset": 0.0, "duration": record["duration"],
                             "text": record["text"], "language": record["lang"].strip("<>"), "source": "ru-mixed-gate",
                             "license": "CC-BY-3.0", "use": "test", "original_audio_id": record["original_audio_id"],
                             "original_audio_offset": record["original_audio_offset"], "file": relative})
    seen, unique = set(), []
    for row in rows:                                          # asr_only/ and ast/ hold the same clips
        if row["id"] not in seen:
            seen.add(row["id"])
            unique.append(row)
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text("".join(json.dumps(row, ensure_ascii=False) + "\n" for row in unique), encoding="utf-8")
    return len(unique)


def build(folders: list[Path], limit: int, sets: Path = SETS, held_out: Path = HELD_OUT, clips_file: Path = CLIPS) -> dict:
    """The gate from label folders. When more clips qualify than `limit`, the clips are taken video
    by video in turn, so no one video fills the gate."""
    found, seen, heard = [], set(), 0
    for folder in folders:
        rows = teachers.read_rows(folder / "labels.jsonl", repair=False)
        whisper = teachers.read_rows(folder / "check.jsonl", repair=False)
        ultra = teachers.read_rows(folder / "ultra.jsonl", repair=False)
        for clip_id, row in rows.items():
            texts = [row.get("e2e"), (ultra.get(clip_id) or {}).get("text"), (whisper.get(clip_id) or {}).get("text")]
            if clip_id in seen or not all(texts) or row.get("e2e_error"):
                continue
            seen.add(clip_id)
            heard += 1
            english = shared_words(*texts)
            if not english:
                continue
            text, _, _ = merge_ru.label(row["plain"], texts[0], texts[0], 0.05, texts[1], texts[2])
            found.append({"row": row, "english": english, "reference": text or texts[2],
                          "reference_from": "the label rule" if text else "whisper-large-v3-turbo"})
    by_video: dict[str, list[dict]] = {}
    for item in found:
        by_video.setdefault(item["row"]["original_audio_id"], []).append(item)
    chosen = []
    while len(chosen) < limit and any(by_video.values()):
        for video in sorted(by_video):
            if by_video[video] and len(chosen) < limit:
                chosen.append(by_video[video].pop(0))
    audio = sets / "ru-mixed-gate"
    audio.mkdir(parents=True, exist_ok=True)
    gate, listed = [], []
    for item in sorted(chosen, key=lambda item: item["row"]["id"]):
        row = item["row"]
        target = audio / f"{row['id']}.wav"
        if not target.exists():
            shutil.copyfile(row["path"], target)
        gate.append({"id": row["id"], "path": str(target), "language": "ru", "reference": item["reference"],
                     "english": item["english"], "video": row["original_audio_id"], "seconds": row["duration"],
                     "reference_from": item["reference_from"]})
        listed.append({"id": row["id"], "video": row["original_audio_id"], "file": row.get("file"), "english": item["english"]})
    (sets / "ru-mixed-gate.json").write_text(json.dumps(gate, ensure_ascii=False, indent=1) + "\n", encoding="utf-8")
    videos = sorted({clip["video"] for clip in gate})
    held_out.parent.mkdir(parents=True, exist_ok=True)
    held_out.write_text("# The YouTube videos (YODAS original_audio_id) that ru-mixed-gate's clips come from.\n"
                        "# Written by label/mixed_gate.py build. No clip of these videos trains.\n"
                        + "".join(video + "\n" for video in videos), encoding="utf-8")
    clips_file.parent.mkdir(parents=True, exist_ok=True)
    clips_file.write_text("".join(json.dumps(clip, ensure_ascii=False) + "\n" for clip in listed), encoding="utf-8")
    words = [word for clip in gate for word in clip["english"]]
    return {"clips_heard_by_all_three": heard, "clips_with_a_shared_english_word": len(found), "gate_clips": len(gate),
            "videos": len(videos), "english_words": len(words), "different_words": len({word.lower() for word in words}),
            "hours": sum(clip["seconds"] for clip in gate) / 3600,
            "reference_from": dict(Counter(clip["reference_from"] for clip in gate)),
            "most_common": Counter(word.lower() for word in words).most_common(15)}


def score(gate: list[dict], texts: dict[str, str]) -> dict:
    words = kept = whole = heard = 0
    for clip in gate:
        if clip["id"] not in texts:
            continue
        heard += 1
        got = kept_share(clip["english"], texts[clip["id"]])
        words += len(clip["english"])
        kept += got
        whole += got == len(clip["english"])
    return {"clips": heard, "clips_missing": len(gate) - heard, "english_words": words, "kept_in_latin_letters": kept,
            "share_kept": kept / words if words else None, "clips_that_kept_all": whole / heard if heard else None}


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(dest="command", required=True)
    c = commands.add_parser("candidates")
    c.add_argument("--parquet", type=Path, nargs="+", required=True)
    c.add_argument("--export-dir", type=Path, required=True)
    c.add_argument("--out", type=Path, required=True)
    c.add_argument("--from-hub", action="store_true",
                   help="read the files from Hugging Face piece by piece (their paths under $DATA_ROOT name them)")
    b = commands.add_parser("build")
    b.add_argument("--labels", type=Path, nargs="+", required=True, help="folders label_ru.py --check whisper wrote")
    b.add_argument("--clips", type=int, default=500)
    s = commands.add_parser("score")
    s.add_argument("--gate", type=Path, default=SETS / "ru-mixed-gate.json")
    s.add_argument("--texts", type=Path, required=True, help="JSON lines with id and text")
    args = parser.parse_args()
    if args.command == "candidates":
        print(f"{candidates(args.parquet, args.export_dir, args.out, args.from_hub)} candidate clips -> {args.out}")
    elif args.command == "build":
        print(json.dumps(build(args.labels, args.clips), ensure_ascii=False, indent=1))
    else:
        texts = {row["id"]: row.get("text", "") for row in map(json.loads, filter(str.strip, args.texts.read_text().splitlines()))}
        print(json.dumps(score(json.loads(args.gate.read_text()), texts), indent=1))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
