#!/usr/bin/env python3
"""A hard check that nothing we train on is a gate or test clip.

    $TRAIN_PY -m data.leak check --train MANIFEST... [--eval SET...] [--out report.json] [--workers 4] [--no-audio]
    $TRAIN_PY -m data.leak keys SET... --out data/held_out/NAME.txt

`check` reads the training manifests (every row marked use=train) and the evaluation sets, and
exits 1 when a training row is an evaluation clip:

  same name       the two share a name: a row's id, its audio file's name, the long number at the end
                  of either (FLEURS and SVQ name a recording by one), or an AMI segment's meeting,
                  speaker and times, which is the same on every microphone. The audio then decides:
                  the same samples, or samples that follow each other (a correlation over 0.5, so a
                  quieter or noisier copy counts), make it a leak. Different audio clears it. When one
                  of the two cannot be read, it stays a leak.
  same audio      the two have the same samples under different names (audio.content_key of every
                  training clip and every evaluation clip). This is how the Russian board's SOVA
                  clips are found: that set names no files.
  same recording  the two are pieces of one recording: rows carry `recording` where the set has one
                  (an AMI meeting, a LibriSpeech chapter, a YouTube video, a Knesset session).

It also lists the speakers that are on both sides, where the sets give speakers. That is a
report and not a failure: LibriSpeech and Russian LibriSpeech share LibriVox readers by design.

An evaluation SET is a manifest (a .jsonl file or a folder of them; its use=test rows), a file in
the scorecard's input form (one list of clips per key, or one list), or a parquet file or folder
with the audio inside (the Open ASR Leaderboard's sets). Without --eval it takes all of these that
exist: the scorecard inputs, ~/.openramble/voice/boards/*/inputs.json, the gate and test
manifests in $TRAIN_ROOT/manifests/{gates,test}, and $DATA_ROOT/leaderboard.

Private recordings are never opened: the scorecard's langbug suite, any clip marked private,
and any path under ~/Library/Application Support/OpenRamble or ~/.openramble/lang-bug.

`keys` writes the content key of every clip of the given sets, one per line. data/build.py's sova
builder leaves out the clips of held_out/ru-board-sova-devices.txt, which is `keys` of the board's
whole SOVA test split (~/.openramble/voice/boards/ru/sova_devices/parquet).
"""
from __future__ import annotations

import argparse
import io
import json
import os
import re
import sys
from collections import Counter, defaultdict
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path

import numpy as np

from .audio import RATE, content_key, read_clip
from .manifest import manifest_files

HOME = Path.home()
TRAIN_ROOT = Path(os.environ.get("TRAIN_ROOT", HOME / ".openramble/voice/train"))
DATA_ROOT = Path(os.environ.get("DATA_ROOT", TRAIN_ROOT / "data"))
SCORECARD = Path(os.environ.get("SCORECARD_INPUTS", HOME / ".openramble/voice/scorecard-root/scorecard-inputs.json"))
PRIVATE = (HOME / "Library/Application Support/OpenRamble", HOME / ".openramble/lang-bug")
PRIVATE_KEYS = ("langbug",)
EXAMPLES = 20           # how many of each finding the report lists
SAME = 0.5              # two clips with one name are the same recording when their samples correlate above this
AMI_SEGMENT = re.compile(r"AMI_([A-Za-z0-9]+)_[A-Za-z0-9]+_([A-Za-z0-9]+)_(\d+)_(\d+)$")
LONG_NUMBER = re.compile(r"(\d{10,})$")


def private(path) -> bool:
    if not path:
        return False
    resolved = Path(path).expanduser().resolve()
    return any(resolved.is_relative_to(root.resolve()) for root in PRIVATE)


def names_of(*values) -> set[str]:
    """Every name a clip goes by: each value, the long number at its end, and an AMI segment's
    meeting, speaker and times."""
    out = set()
    for value in values:
        if not value:
            continue
        value = str(value)
        out.add(value)
        number = LONG_NUMBER.search(value)
        if number:
            out.add("number:" + number.group(1))
        segment = AMI_SEGMENT.search(value)
        if segment:
            out.add("ami:" + "/".join(segment.groups()))
    return out


def from_id(set_name: str, clip_id: str) -> tuple[str | None, str | None]:
    """(speaker, recording) that a leaderboard clip's id states, in the builders' words."""
    segment = AMI_SEGMENT.search(clip_id)
    if segment:
        return f"ami:{segment.group(2)}", f"ami:{segment.group(1)}"
    if "librispeech" in set_name and re.fullmatch(r"\d+-\d+-\d+", clip_id):
        reader, chapter = clip_id.split("-")[:2]
        return f"librivox:{reader}", f"librispeech:{reader}-{chapter}"
    sitting = re.match(r"(\d{8}-\d{4}-PLENARY(?:-\d+)?)-[a-z]{2}_", clip_id)
    if sitting:
        return None, f"voxpopuli:{sitting.group(1)}"
    return None, None


# ---------------------------------------------------------------------------------------------
# Reading the two sides. A clip is a small dict: set, id, names, seconds, speaker, recording, and
# where its audio is: `audio` (a file), `offset` and `duration`, or `parquet` and `row`.

def manifest_clip(set_name: str, row: dict) -> dict:
    audio = row.get("audio") or row.get("path")
    whole = not float(row.get("offset") or 0.0)
    return {"set": set_name, "id": str(row["id"]), "names": names_of(row["id"], Path(audio).stem if audio and whole else None),
            "seconds": row.get("duration"), "speaker": row.get("speaker"), "recording": row.get("recording"),
            "audio": audio, "offset": float(row.get("offset") or 0.0), "duration": row.get("duration")}


def inputs_clips(path: Path, key: str | None = None) -> dict[str, list[dict]]:
    """Clips of a file in the scorecard's input form, by set. Private suites and clips are left out."""
    data = json.loads(Path(path).read_text(encoding="utf-8"))
    lists = {path.stem: data} if isinstance(data, list) else data
    board = path.parent.name if path.name == "inputs.json" else path.stem
    out: dict[str, list[dict]] = {}
    for name, clips in lists.items():
        if key and name != key:
            continue
        if name in PRIVATE_KEYS or not isinstance(clips, list) or not clips or not isinstance(clips[0], dict):
            continue
        kept = []
        for clip in clips:
            audio = clip.get("path") or clip.get("audio")
            if clip.get("private") or private(audio) or not clip.get("id"):
                continue
            seconds = clip.get("seconds") or clip.get("duration_seconds") or clip.get("duration")
            speaker = clip.get("speaker")
            kept.append({"set": f"{board}:{name}", "id": str(clip["id"]),
                         "names": names_of(clip["id"], Path(audio).stem if audio else None,
                                           Path(clip["source_filename"]).stem if clip.get("source_filename") else None),
                         "seconds": float(seconds) if seconds else None, "speaker": f"{board}:{speaker}" if speaker else None,
                         "recording": clip.get("recording"), "audio": audio, "offset": 0.0, "duration": None})
        if kept:
            out[f"{board}:{name}"] = kept
    return out


def parquet_clips(path: Path, root: Path | None = None) -> list[dict]:
    """Clips of a test set stored as parquet with the audio inside: the id column, a speaker column
    when there is one, and what the id itself states. The audio is read later, row by row."""
    import pyarrow.parquet as pq

    file = pq.ParquetFile(path)
    names = file.schema_arrow.names
    id_column = next((c for c in ("id", "audio_id", "utt_id", "uuid") if c in names), None)
    extra = [c for c in ("speaker_id", "audio_length_s", "dataset") if c in names]
    set_name = "/".join(path.relative_to(root).parts[:-1]) if root and path.is_relative_to(root) else path.parent.name
    table = file.read(columns=[c for c in [id_column, *extra] if c]).to_pylist() if id_column or extra else []
    out = []
    for index in range(file.metadata.num_rows):
        record = table[index] if table else {}
        clip_id = str(record.get(id_column) if id_column else f"{path.stem}-{index}")
        speaker, recording = from_id(set_name, clip_id)
        if record.get("speaker_id") not in (None, "", "None"):
            speaker = f"{set_name}:{record['speaker_id']}"
        out.append({"set": set_name, "id": clip_id, "names": names_of(clip_id, Path(clip_id).stem),
                    "seconds": record.get("audio_length_s"), "speaker": speaker, "recording": recording,
                    "parquet": str(path), "row": index})
    return out


def eval_sets(specs: list[str] | None) -> dict[str, list[dict]]:
    """Every evaluation clip, by set. Without specs: every set this machine has."""
    if specs is None:
        specs = [str(SCORECARD)] if SCORECARD.exists() else []
        specs += sorted(str(p) for p in (HOME / ".openramble/voice/boards").glob("*/inputs.json"))
        specs += [str(p) for p in (TRAIN_ROOT / "manifests" / "gates", TRAIN_ROOT / "manifests" / "test",
                                   DATA_ROOT / "leaderboard") if p.exists()]
    out: dict[str, list[dict]] = defaultdict(list)
    for spec in specs:
        key = None
        if not Path(spec).expanduser().exists() and ":" in spec:
            spec, key = spec.rsplit(":", 1)
        path = Path(spec).expanduser()
        if not path.exists():
            raise FileNotFoundError(f"no evaluation set at {spec}")
        parquets = sorted(path.rglob("*.parquet")) if path.is_dir() else [path] if path.suffix == ".parquet" else []
        if parquets:
            for parquet in parquets:
                for clip in parquet_clips(parquet, path if path.is_dir() else None):
                    out[clip["set"]].append(clip)
        elif path.is_dir() or path.suffix == ".jsonl":
            for file in manifest_files(path):
                with open(file, encoding="utf-8") as handle:
                    for row in map(json.loads, filter(str.strip, handle)):
                        if row.get("use") == "test" and not private(row.get("audio")):
                            out[row.get("source") or file.stem].append(manifest_clip(row.get("source") or file.stem, row))
        else:
            for name, clips in inputs_clips(path, key).items():
                out[name].extend(clips)
    return dict(out)


# ---------------------------------------------------------------------------------------------
# Audio.

def wave_of(clip: dict) -> np.ndarray | None:
    """The clip's samples at 16 kHz, or None when its audio is not there or cannot be read."""
    try:
        if clip.get("parquet"):
            import pyarrow.parquet as pq
            import soundfile
            from math import gcd
            from scipy.signal import resample_poly

            file = pq.ParquetFile(clip["parquet"])
            seen = 0
            for group in range(file.num_row_groups):
                rows = file.metadata.row_group(group).num_rows
                if clip["row"] < seen + rows:
                    audio = file.read_row_group(group, columns=["audio"]).column("audio")[clip["row"] - seen].as_py()
                    pcm, rate = soundfile.read(io.BytesIO(audio["bytes"]), dtype="float32", always_2d=True)
                    wave = pcm.mean(axis=1) if pcm.shape[1] > 1 else pcm[:, 0]
                    if rate != RATE:
                        common = gcd(RATE, rate)
                        wave = resample_poly(wave, RATE // common, rate // common).astype(np.float32)
                    return wave
                seen += rows
            return None
        if not clip.get("audio") or private(clip["audio"]) or not Path(clip["audio"]).exists():
            return None
        samples = int(round(float(clip["duration"]) * RATE)) if clip.get("duration") else None
        return read_clip(clip["audio"], clip.get("offset") or 0.0, samples)
    except Exception:           # an unreadable file is reported as not read, never as clean
        return None


def keys_of(clips: list[dict]) -> list[str | None]:
    """The content key of each clip (None where the audio cannot be read). A parquet file is read
    once for all of its clips, in order."""
    out: list[str | None] = [None] * len(clips)
    by_parquet: dict[str, list[int]] = defaultdict(list)
    for index, clip in enumerate(clips):
        if clip.get("parquet"):
            by_parquet[clip["parquet"]].append(index)
        else:
            wave = wave_of(clip)
            out[index] = content_key(wave) if wave is not None and len(wave) else None
    for parquet, indexes in by_parquet.items():
        import pyarrow.parquet as pq
        import soundfile

        wanted = {clips[i]["row"]: i for i in indexes}
        row = 0
        for batch in pq.ParquetFile(parquet).iter_batches(columns=["audio"], batch_size=64):
            for audio in batch.column("audio").to_pylist():
                if row in wanted:
                    try:
                        pcm, rate = soundfile.read(io.BytesIO(audio["bytes"]), dtype="float32", always_2d=True)
                        wave = pcm.mean(axis=1) if pcm.shape[1] > 1 else pcm[:, 0]
                        if rate == RATE:
                            out[wanted[row]] = content_key(wave)
                        else:
                            out[wanted[row]] = content_key(wave_of(clips[wanted[row]]))
                    except Exception:
                        out[wanted[row]] = None
                row += 1
    return out


def all_keys(clips: list[dict], pool, chunk: int = 500) -> list[str | None]:
    """keys_of over a pool of processes (None: in this process), in the clips' order."""
    parts = [clips[i: i + chunk] for i in range(0, len(clips), chunk)]
    if pool is None or len(parts) <= 1:
        return [key for part in parts for key in keys_of(part)]
    return [key for keys in pool.map(keys_of, parts) for key in keys]


def correlation(a: np.ndarray, b: np.ndarray) -> float:
    """How closely two clips of one length follow each other, 0 to 1. Clips whose lengths differ by
    more than 2% are different clips."""
    if not len(a) or not len(b) or abs(len(a) - len(b)) > 0.02 * max(len(a), len(b)):
        return 0.0
    n = min(len(a), len(b))
    a, b = a[:n].astype(np.float64), b[:n].astype(np.float64)
    a, b = a - a.mean(), b - b.mean()
    scale = np.sqrt((a * a).sum() * (b * b).sum())
    return float(abs((a * b).sum()) / scale) if scale > 0 else 0.0


# ---------------------------------------------------------------------------------------------
# The check.

def shown(path) -> str:
    """A path as the report writes it: from the home folder, so a report can be kept in the repository."""
    path = str(path)
    return "~" + path[len(str(HOME)):] if path.startswith(str(HOME)) else path


def brief(clip: dict) -> dict:
    out = {k: clip[k] for k in ("set", "id", "row") if clip.get(k) is not None}
    for key in ("audio", "parquet"):
        if clip.get(key):
            out[key] = shown(clip[key])
    return out


def check(train: list[Path], specs: list[str] | None, workers: int = 4, audio: bool = True) -> dict:
    """Training manifests are read one file at a time, so a full training mix fits in memory."""
    sets = eval_sets(specs)
    eval_clips = [clip for clips in sets.values() for clip in clips]
    pool = ProcessPoolExecutor(workers) if audio and workers > 1 else None
    by_name, by_key = defaultdict(list), defaultdict(list)
    by_recording, by_speaker = defaultdict(set), defaultdict(set)
    not_read = {"evaluation_clips": 0, "training_rows": 0}
    if audio:
        for clip, key in zip(eval_clips, all_keys(eval_clips, pool)):
            clip["key"] = key
            not_read["evaluation_clips"] += key is None
            if key:
                by_key[key].append(clip)
    for clip in eval_clips:
        for name in clip["names"]:
            by_name[name].append(clip)
        if clip.get("recording"):
            by_recording[clip["recording"]].add(clip["set"])
        if clip.get("speaker"):
            by_speaker[clip["speaker"]].add(clip["set"])

    sources, test_rows = Counter(), Counter()
    same_name, same_audio, recordings, speakers = Counter(), Counter(), defaultdict(Counter), defaultdict(Counter)
    examples = {"same_name": [], "same_audio": []}
    cleared = {"same_name_different_audio": 0, "same_name_different_length": 0}
    for path in train:
        for file in manifest_files(Path(path).expanduser()):
            rows = []
            with open(file, encoding="utf-8") as handle:
                for row in map(json.loads, filter(str.strip, handle)):
                    if row.get("use") != "train":
                        test_rows[row.get("source") or file.stem] += 1
                        continue
                    rows.append(manifest_clip(row.get("source") or file.stem, row))
            keys = all_keys(rows, pool) if audio else [None] * len(rows)
            for clip, key in zip(rows, keys):
                sources[clip["set"]] += 1
                not_read["training_rows"] += audio and key is None
                for other in by_key.get(key or "", ()):
                    same_audio[(clip["set"], other["set"])] += 1
                    if len(examples["same_audio"]) < EXAMPLES:
                        examples["same_audio"].append({"train": brief(clip), "evaluation": brief(other)})
                for other_set in by_recording.get(clip.get("recording") or "", ()):
                    recordings[(clip["set"], other_set)][clip["recording"]] += 1
                for other_set in by_speaker.get(clip.get("speaker") or "", ()):
                    speakers[(clip["set"], other_set)][clip["speaker"]] += 1
                seen = set()
                for name in clip["names"]:
                    for other in by_name.get(name, ()):
                        if id(other) in seen:
                            continue
                        seen.add(id(other))
                        a, b = clip.get("seconds"), other.get("seconds")
                        if a and b and abs(float(a) - float(b)) > 0.1 + 0.02 * max(float(a), float(b)):
                            cleared["same_name_different_length"] += 1
                            continue
                        how = "the audio was not compared"
                        if audio and key and key == other.get("key"):
                            how = "the same samples"
                        elif audio:
                            first, second = wave_of(clip), wave_of(other)
                            if first is None or second is None:
                                how = "one of the two could not be read"
                            else:
                                score = correlation(first, second)
                                if score < SAME:
                                    cleared["same_name_different_audio"] += 1
                                    continue
                                how = f"the samples follow each other, correlation {score:.2f}"
                        same_name[(clip["set"], other["set"])] += 1
                        if len(examples["same_name"]) < EXAMPLES:
                            examples["same_name"].append({"train": brief(clip), "evaluation": brief(other), "how": how})
    if pool:
        pool.shutdown()

    same_recording = [{"train": source, "evaluation": other, "recordings": len(found), "training_rows": sum(found.values()),
                       "examples": sorted(found)[:5]} for (source, other), found in sorted(recordings.items())]
    pairs = lambda counter: {f"{a} in {b}": n for (a, b), n in sorted(counter.items())}  # noqa: E731
    return {"train": dict(sources), "train_rows_marked_test": dict(test_rows),
            "evaluation": {name: len(clips) for name, clips in sorted(sets.items())},
            "audio_compared": audio, "not_read": not_read if audio else {},
            "counts": {"same_name": pairs(same_name), "same_audio": pairs(same_audio),
                       "same_recording": {f"{r['train']} in {r['evaluation']}": r["recordings"] for r in same_recording}},
            "leaks": {**examples, "same_recording": same_recording}, "cleared": cleared,
            "speakers_on_both_sides": [{"train": source, "evaluation": other, "speakers": len(found),
                                        "training_rows": sum(found.values()), "examples": sorted(found)[:5]}
                                       for (source, other), found in sorted(speakers.items())],
            "leak": bool(same_name or same_audio or recordings)}


def summary(report: dict) -> str:
    lines = [f"training rows: {sum(report['train'].values()):,} in {len(report['train'])} sources; "
             f"evaluation clips: {sum(report['evaluation'].values()):,} in {len(report['evaluation'])} sets"]
    if report["train_rows_marked_test"]:
        lines.append(f"rows marked test in the training manifests, not counted: {report['train_rows_marked_test']}")
    if report["not_read"]:
        lines.append(f"audio not read: {report['not_read']['training_rows']:,} training rows, "
                     f"{report['not_read']['evaluation_clips']:,} evaluation clips")
    for kind, title in (("same_name", "same name"), ("same_audio", "same audio"), ("same_recording", "same recording")):
        for pair, count in report["counts"][kind].items():
            lines.append(f"LEAK, {title}: {pair}: {count:,}")
    cleared = report["cleared"]
    if any(cleared.values()):
        lines.append(f"same name but another clip: {cleared['same_name_different_audio']:,} by their audio, "
                     f"{cleared['same_name_different_length']:,} by their length")
    for entry in report["speakers_on_both_sides"]:
        lines.append(f"speakers on both sides: {entry['train']} and {entry['evaluation']}: {entry['speakers']:,} "
                     f"({entry['training_rows']:,} training rows), such as {', '.join(entry['examples'][:3])}")
    lines.append("LEAK: training rows are evaluation clips" if report["leak"] else "no training row is an evaluation clip")
    return "\n".join(lines)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(dest="command", required=True)
    c = commands.add_parser("check", help="fail when a training row is an evaluation clip")
    c.add_argument("--train", type=Path, nargs="+", required=True, help="training manifests: .jsonl files or folders")
    c.add_argument("--eval", nargs="+", default=None, help="evaluation sets; default: every set on this machine")
    c.add_argument("--out", type=Path, help="write the full report here as JSON")
    c.add_argument("--workers", type=int, default=4)
    c.add_argument("--no-audio", action="store_true", help="compare names, recordings and speakers only")
    k = commands.add_parser("keys", help="write the content key of every clip of some evaluation sets")
    k.add_argument("sets", nargs="+")
    k.add_argument("--out", type=Path, required=True)
    k.add_argument("--workers", type=int, default=4)
    args = parser.parse_args()
    if args.command == "keys":
        clips = [clip for clips in eval_sets(args.sets).values() for clip in clips]
        with ProcessPoolExecutor(args.workers) as pool:
            keys = all_keys(clips, pool if args.workers > 1 else None)
        missing = sum(key is None for key in keys)
        if missing:
            print(f"{missing} of {len(clips)} clips could not be read", file=sys.stderr)
            return 1
        header = (f"# audio.content_key of the {len(clips)} clips of {', '.join(shown(Path(s).expanduser()) for s in args.sets)}: "
                  f"{len(set(keys))} different clips.\n# Written by data/leak.py keys. Clips with these samples never train.\n")
        args.out.parent.mkdir(parents=True, exist_ok=True)
        args.out.write_text(header + "".join(key + "\n" for key in sorted(set(keys))), encoding="utf-8")
        print(f"{len(set(keys))} keys of {len(clips)} clips -> {args.out}")
        return 0
    report = check(args.train, args.eval, args.workers, not args.no_audio)
    if args.out:
        args.out.parent.mkdir(parents=True, exist_ok=True)
        args.out.write_text(json.dumps(report, ensure_ascii=False, indent=1) + "\n", encoding="utf-8")
    print(summary(report))
    return 1 if report["leak"] else 0


if __name__ == "__main__":
    raise SystemExit(main())
