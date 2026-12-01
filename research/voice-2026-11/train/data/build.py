#!/usr/bin/env python3
"""Manifest builders, one per set. Each writes <out>/<name>.jsonl (or <out>/<name>/part-*.jsonl
for large sets); see manifest.py for the row format and data-licenses.md for the licenses.

On this Mac, tested:
    $TRAIN_PY -m data.build fleurs --use train --out DIR      FLEURS en and ru of the scorecard, without the
                                                                200 scoreboard clips' sentences
    $TRAIN_PY -m data.build fleurs-he --use test --out DIR    Hebrew FLEURS in ~/.openramble/hebrew/fleurs
    $TRAIN_PY -m data.build ru-boards --out DIR               the Russian board's four test sets, always use=test
    $TRAIN_PY -m data.build yodas-granary --parquet F... --export-dir DIR [--labels L] --out DIR
                                                              real asr_only/ and ast/ files
    $TRAIN_PY -m data.build ivrit --parquet F... --name N --export-dir DIR --use test --out DIR
                                                              real eval-d1 and eval-whatsapp files
    $TRAIN_PY -m data.build icsi --root $DATA_ROOT/icsi --out DIR      the one real meeting on disk
    $TRAIN_PY -m data.build fleurs-train --root $DATA_ROOT/fleurs/data --out DIR
                                                              real Bulgarian files laid out as a train split

Untested, no data on disk (written against the documented layouts, checked only on small
fake folders in tests/test_build.py; look at the real folder before trusting them):
    commonvoice, librispeech, voxpopuli, yodas, sova, ami, peoples-speech, ruls, knesset

FLEURS here is FLEURS's test split, and the scoreboard measures FLEURS, so --use has no
default: train only for the mechanics on this Mac, test everywhere else.
"""
from __future__ import annotations

import argparse
import csv
import json
import os
import re
import sys
from pathlib import Path

from .audio import seconds_of
from .manifest import write_source

UNTESTED = "untested, no data on disk"
LICENSE = {"fleurs": "CC-BY-4.0", "ruls": "public-domain-us", "golos": "golos-sber-share-alike",
           "sova": "CC-BY-4.0", "commonvoice": "CC0-1.0+mdc-terms", "librispeech": "CC-BY-4.0",
           "voxpopuli": "CC0-1.0", "yodas": "CC-BY-3.0", "ivrit": "ivrit.ai-license"}
SCORECARD = Path(os.environ.get("SCORECARD_INPUTS", Path.home() / ".openramble/voice/scorecard-root/scorecard-inputs.json"))
RU_BOARD = Path.home() / ".openramble/voice/boards/ru/inputs.json"
HEBREW_FLEURS = Path.home() / ".openramble/hebrew/fleurs"


def row(id, audio, text, language, source, license, use, duration=None, offset=0.0, speaker=None, recording=None) -> dict:
    """One manifest row. `speaker` and `recording` are written when the set gives them, each with the
    set's name in front ("librivox:295", "ami:TS3006b"): leak.py compares them between training and
    evaluation sets."""
    out = {"id": id, "audio": str(audio), "offset": offset,
           "duration": round(duration if duration is not None else seconds_of(str(audio)), 6),
           "text": " ".join(text.split()), "language": language, "source": source, "license": license, "use": use}
    if speaker:
        out["speaker"] = speaker
    if recording:
        out["recording"] = recording
    return out


def tsv(path: Path) -> list[dict]:
    with open(path, encoding="utf-8", newline="") as handle:
        return list(csv.DictReader(handle, delimiter="\t", quoting=csv.QUOTE_NONE))


def labels_from(path: Path | None) -> dict | None:
    """Teacher labels, one JSON line per clip with at least "id" and "text"."""
    if path is None:
        return None
    with open(path, encoding="utf-8") as handle:
        return {r["id"]: r["text"] for r in map(json.loads, handle) if r.get("text") is not None}


# ----- on this Mac -----

def fleurs(use: str) -> dict[str, list[dict]]:
    """scorecard-inputs.json 'fleurs_full' (1,422 clips of FLEURS's en_us and ru_ru test split) without
    every recording of the 200 scoreboard clips' sentences, so train.py's check clips stay unheard."""
    data = json.loads(SCORECARD.read_text())
    frozen = {c["reference_sha256"] for c in data["fleurs"]}
    out: dict[str, list[dict]] = {}
    for clip in data["fleurs_full"]:
        if clip["reference_sha256"] in frozen:
            continue
        source = f"fleurs-{clip['language']}"
        out.setdefault(source, []).append(row(clip["id"], clip["path"], clip["reference"], clip["language"],
                                              source, LICENSE["fleurs"], use))
    return out


def fleurs_he(use: str, folder: Path = HEBREW_FLEURS) -> dict[str, list[dict]]:
    """clips/<sentence id>.wav and refs.json (file name -> raw transcription). The raw transcriptions
    keep FLEURS's TSV quoting ("...ארה""ב..."), which is undone here."""
    rows = []
    for name, raw in sorted(json.loads((folder / "refs.json").read_text()).items()):
        text = raw.strip()
        if len(text) >= 2 and text[0] == text[-1] == '"':
            text = text[1:-1].replace('""', '"')
        rows.append(row(f"fleurs-he-{Path(name).stem}", folder / "clips" / name, text, "he", "fleurs-he",
                        LICENSE["fleurs"], use))
    return {"fleurs-he": rows}


def ru_boards() -> dict[str, list[dict]]:
    """The test parts of the Russian board's four public sets: the 600 clips of each that the board is
    measured on, and the second 600 of each that boards/fetch_ru.py lists as <set>_gate. Test only,
    whatever their license."""
    licenses = {"ruls": LICENSE["ruls"], "golos_crowd": LICENSE["golos"], "golos_farfield": LICENSE["golos"],
                "sova_devices": LICENSE["sova"],
                # Open STT's validation parts, which boards/fetch_ru.py adds: non-commercial, so test only
                "openstt_youtube": "Open STT (CC BY-NC), test only", "openstt_calls": "Open STT (CC BY-NC), test only"}
    out = {}
    for key, clips in json.loads(RU_BOARD.read_text()).items():
        source = "ru-board-" + key.replace("_", "-")
        license = licenses[key.removesuffix("_gate")]
        out[source] = [row(c["id"], c["path"], c["reference"], "ru", source, license, "test") for c in clips]
    return out


# ----- untested, no data on disk -----

def commonvoice(root: Path, part: str, language: str) -> dict[str, list[dict]]:
    """UNTESTED. Common Voice Scripted Speech 27 from the Mozilla Data Collective, one locale folder as
    the archive unpacks: clips/*.mp3, validated.tsv, dev.tsv, test.tsv, clip_durations.tsv (clip,
    duration[ms]). part 'train' is validated.tsv without every clip of dev.tsv and test.tsv;
    part 'test' is test.tsv. The text is the sentence the speaker read."""
    durations = {r["clip"]: float(r["duration[ms]"]) / 1000.0 for r in tsv(root / "clip_durations.tsv")}
    held_out = {r["path"] for name in ("dev.tsv", "test.tsv") for r in tsv(root / name)}
    chosen = tsv(root / "validated.tsv") if part == "train" else tsv(root / "test.tsv")
    source = f"commonvoice-{language}" + ("" if part == "train" else "-test")
    rows = [row(f"cv-{language}-{Path(r['path']).stem}", root / "clips" / r["path"], r["sentence"], language, source,
                LICENSE["commonvoice"], "train" if part == "train" else "test", durations.get(r["path"]))
            for r in chosen if part == "test" or r["path"] not in held_out]
    return {source: rows}


def librispeech(root: Path, split: str, pc_manifest: Path | None) -> dict[str, list[dict]]:
    """OpenSLR 12 unpacked: <root>/LibriSpeech/<split>/<speaker>/<chapter>/<speaker>-<chapter>.trans.txt
    (lines 'ID TEXT') with <ID>.flac beside it. With --pc-manifest (LibriSpeech-PC, OpenSLR 145: NeMo JSON
    lines with audio_filepath, duration, text) its punctuated, cased text replaces the upper-case text and
    the clips it dropped are left out; without it the text is lower-cased. dev-* and test-* are test
    only, each under its own name: librispeech-dev-other is a gate set of the English trial. The reader
    is a LibriVox reader, as in Russian LibriSpeech. Run on the real dev-other on 1 December 2026; the
    train splits were never on this Mac."""
    punctuated = None
    if pc_manifest:
        with open(pc_manifest, encoding="utf-8") as handle:
            punctuated = {Path(r["audio_filepath"]).stem: r["text"] for r in map(json.loads, handle)}
    use = "test" if split.startswith(("dev", "test")) else "train"
    source = "librispeech" if use == "train" else f"librispeech-{split}"
    rows = []
    for transcript in sorted((root / "LibriSpeech" / split).glob("*/*/*.trans.txt")):
        for line in transcript.read_text(encoding="utf-8").splitlines():
            utterance, _, text = line.partition(" ")
            if punctuated is not None:
                if utterance not in punctuated:
                    continue
                text = punctuated[utterance]
            else:
                text = text.lower()
            reader, chapter = utterance.split("-")[:2]
            rows.append(row(f"ls-{utterance}", transcript.parent / f"{utterance}.flac", text, "en", source,
                            LICENSE["librispeech"], use, speaker=f"librivox:{reader}",
                            recording=f"librispeech:{reader}-{chapter}"))
    return {source: rows}


def voxpopuli(root: Path, language: str, split: str) -> dict[str, list[dict]]:
    """UNTESTED. facebookresearch/voxpopuli after `python -m voxpopuli.get_asr_data --root ROOT --lang LANG`:
    ROOT/transcribed_data/<lang>/asr_<split>.tsv (id, raw_text, normalized_text, speaker_id, split, gender,
    is_gold_transcript, accent) and the segments somewhere below that folder as <id>.ogg (by year in the
    script's output). raw_text keeps case and punctuation. dev and test are test only."""
    folder = root / "transcribed_data" / language
    audio = {p.stem: p for p in folder.rglob("*.ogg")}
    use = "train" if split == "train" else "test"
    source = f"voxpopuli-{language}" + ("" if use == "train" else "-test")
    rows = [row(f"vp-{r['id']}", audio[r["id"]], r["raw_text"] or r["normalized_text"], language, source,
                LICENSE["voxpopuli"], use) for r in tsv(folder / f"asr_{split}.tsv") if r["id"] in audio]
    return {source: rows}


def yodas(root: Path, language: str, labels: Path | None) -> dict[str, list[dict]]:
    """UNTESTED. One espnet/yodas shard folder (e.g. data/ru000) with its audio tar files unpacked:
    audio/**/<utterance id>.wav (or .flac), text/*.json (utterance id -> caption, or a list of such
    objects), duration/*.txt (lines 'utterance-id seconds'). YODAS captions are the uploaders', so for
    training pass --labels (teacher labels, JSON lines with id and text): only labelled clips are kept."""
    captions: dict[str, str] = {}
    for path in sorted((root / "text").glob("*.json")):
        loaded = json.loads(path.read_text(encoding="utf-8"))
        for entry in loaded if isinstance(loaded, list) else [loaded]:
            captions.update(entry)
    durations = {}
    for path in sorted((root / "duration").glob("*.txt")):
        for line in path.read_text().splitlines():
            if line.strip():
                key, value = line.split()[:2]
                durations[key] = float(value)
    teacher = labels_from(labels)
    source = f"yodas-{language}"
    rows = []
    for path in sorted(p for p in (root / "audio").rglob("*") if p.suffix in (".wav", ".flac")):
        text = teacher.get(path.stem) if teacher is not None else captions.get(path.stem)
        if text is not None:
            rows.append(row(f"yodas-{path.stem}", path, text, language, source, LICENSE["yodas"], "train",
                            durations.get(path.stem)))
    return {source: rows}


HELD_OUT = {"sova-rudevices": Path(__file__).resolve().parent / "held_out" / "ru-board-sova-devices.txt"}


def held_out_keys(path: Path) -> set[str]:
    """A list of clips that never train: one audio.content_key per line, and # lines that say where
    the list comes from."""
    with open(path, encoding="utf-8") as handle:
        return {line.strip() for line in handle if line.strip() and not line.startswith("#")}


def sova(root: Path, name: str, held_out: Path | None = None) -> dict[str, list[dict]]:
    """SOVA RuDevices or RuAudiobooksDevices as unpacked from SOVA's archive: <root>/<n>/<n>/<uuid>.wav
    with its transcript in <uuid>.txt beside it (one line, lower case, no punctuation), 16 kHz 16-bit.

    SOVA has no test split of its own. The Russian board's sova_devices set is bond005/sova_rudevices'
    test split, 5,799 rows cut from this same RuDevices archive, and it names no files. So every
    RuDevices clip is read and left out when its samples are in held_out/ru-board-sova-devices.txt, the
    content keys of that whole test split (leak.py keys wrote it). RuDevices is not built without the list.

    Run on the first 400 MB of the real RuDevices.tar on 1 December 2026: 3,375 clips, 11 of them in
    the board's test split sample for sample. RuAudiobooksDevices was never on this Mac."""
    held_out = held_out or HELD_OUT.get(name)
    keys = held_out_keys(held_out) if held_out else set()
    if keys:
        from .audio import content_key, read_clip
    rows, left_out = [], 0
    for wav in sorted(root.rglob("*.wav")):
        text_file = wav.with_suffix(".txt")
        if not text_file.exists():
            continue
        if keys and content_key(read_clip(str(wav))) in keys:
            left_out += 1
            continue
        rows.append(row(f"{name}-{wav.stem}", wav, text_file.read_text(encoding="utf-8").strip(), "ru", name,
                        LICENSE["sova"], "train"))
    if keys:
        print(f"{name}: {left_out} clips left out, the Russian board's test split holds them", file=sys.stderr)
    return {name: rows}


SUFFIXES = (".wav", ".flac", ".mp3", ".ogg", ".opus", ".m4a")


def suffix_of(audio: dict) -> str:
    """The extension a clip's bytes are written under: its path's own, or, when the path has none
    (crowd-recital names a clip by its entry id), what the first bytes say the format is."""
    suffix = Path(audio.get("path") or "").suffix.lower()
    if suffix in SUFFIXES:
        return suffix
    head = bytes(audio["bytes"][:4])
    if head == b"RIFF":
        return ".wav"
    if head == b"fLaC":
        return ".flac"
    if head == b"OggS":
        return ".ogg"
    if head[:3] == b"ID3" or (len(head) > 1 and head[0] == 0xFF and head[1] & 0xE0 == 0xE0):
        return ".mp3"
    return ".wav"


def parquet_clips(parquet: Path, columns: list[str], path_of):
    """The records of a Hugging Face parquet file with the audio inside (an 'audio' column of {bytes, path}).
    The loader reads files, so each clip's bytes are written once, unchanged, to path_of(record, index,
    suffix); a clip already written is not written again. Yields (record without the audio, path)."""
    import pyarrow.parquet as pq

    index = 0
    for batch in pq.ParquetFile(parquet).iter_batches(columns=["audio", *columns], batch_size=256):
        for record in batch.to_pylist():
            audio = record.pop("audio")
            suffix = suffix_of(audio)
            path = path_of(record, index, suffix)
            if not path.exists():
                path.parent.mkdir(parents=True, exist_ok=True)
                partial = path.with_name(path.name + ".part")
                partial.write_bytes(audio["bytes"])
                os.replace(partial, path)
            yield record, path
            index += 1


TEXT_COLUMNS = ("sentence", "text", "transcript")   # crowd-transcribe-v5: sentence; the eval sets: text


def text_column_of(parquet: Path) -> str:
    import pyarrow.parquet as pq

    names = pq.ParquetFile(parquet).schema_arrow.names
    found = next((c for c in TEXT_COLUMNS if c in names), None)
    if found is None:
        raise ValueError(f"{parquet}: no text column among {TEXT_COLUMNS} in {names}")
    return found


def whisper_segments(transcript: str) -> tuple[str, float | None]:
    """A text in Whisper's training form, "<|0.14|> words<|2.38|><|2.76|> words<|4.36|><|5.30|>", as
    (the words, where to cut). Every segment has a start and an end. A last start without an end is
    a segment that runs past the clip: its words are not in the text, so the clip is cut at the end
    of the last finished segment. None when every segment finished, or the text has no timestamps."""
    times = [float(t) for t in re.findall(r"<\|(\d+(?:\.\d+)?)\|>", transcript)]
    text = " ".join(re.sub(r"<\|[^|]*\|>", " ", transcript).split())
    if len(times) % 2 == 0:
        return text, None
    return text, times[-2] if len(times) > 1 else 0.0


def ivrit(parquets: list[Path], name: str, export_dir: Path, text_column: str | None, use: str) -> dict[str, list[dict]]:
    """ivrit.ai sets on Hugging Face are parquet files with the audio inside: an 'audio' column of
    {bytes, path}. Each clip is written to export_dir/<name>/<file>-<row>.<ext>. The eval-* sets are
    test only (--use test). The text column is found in each file (sentence, text or transcript, in
    that order) unless --text-column names it.

    crowd-recital-whisper-training is in Whisper's training form: 30 second pieces of MP3 with
    timestamps in the text (column transcript). The timestamps are removed. A piece whose last
    segment starts and does not end is cut at the end of its last finished segment, and left out when
    no segment finished: in the real file that is half of the pieces, with 1.1 seconds of unwritten
    speech at the median and up to 13 (whisper_segments). A row with metadata.entry_id keeps it as its
    recording.

    Tested on the real eval-d1 and eval-whatsapp files (column text) and, on 1 December 2026, on
    crowd-recital-whisper-training's train-00000-of-00006.parquet (1,094 pieces, 7.49 hours)."""
    import pyarrow.parquet as pq

    rows, cut, empty = [], 0, 0
    for parquet in parquets:
        column = text_column or text_column_of(parquet)
        columns = [column] + (["metadata"] if "metadata" in pq.ParquetFile(parquet).schema_arrow.names else [])
        clips = parquet_clips(parquet, columns, lambda r, i, s: export_dir / name / f"{parquet.stem}-{i:07d}{s}")
        for index, (record, path) in enumerate(clips):
            text, end = whisper_segments(record[column] or "")
            if end is not None and (not text or end <= 0):
                empty += 1
                continue
            cut += end is not None
            entry = (record.get("metadata") or {}).get("entry_id")
            rows.append(row(f"{name}-{parquet.stem}-{index}", path, text, "he", name, LICENSE["ivrit"], use, duration=end,
                            recording=f"ivrit:{entry}" if entry else None))
    if cut or empty:
        print(f"{name}: {cut} clips cut at their last finished segment, {empty} left out with no finished segment",
              file=sys.stderr)
    return {name: rows}


YODAS_GRANARY_REVISION = "969944574ea3f37890beaf67ea651e160cfaf043"


def yodas_granary(parquets: list[Path], export_dir: Path, labels: Path | None) -> dict[str, list[dict]]:
    """espnet/yodas-granary at revision 969944574ea3, CC BY 3.0: data/<shard>/asr_only/NNNNNNNN.parquet for the
    shards ru000, ru001, ru100-ru106, en000-en007, en100-en129, with columns utt_id, audio {bytes, path}
    (16 kHz WAV), duration, lang ("<ru>"), task, text (Granary's own label), translation_en,
    original_audio_id, original_audio_offset.

    Each clip is written to export_dir/yodas-granary/<shard>/<file number>/<utt_id>.wav, both taken from
    utt_id ("ru000_00000000_<video>_..."), so where the parquet lies does not matter. The row keeps
    original_audio_id and original_audio_offset, so whole videos can be held out. The source is
    yodas-granary-<language>, so the loader's shares can set Russian and English apart. With --labels
    (teacher labels, JSON lines with "id" = utt_id and "text") only labelled clips are kept, with the
    teacher's text. One output file per shard: yodas-granary-<shard>.jsonl.

    Both folders of a shard, asr_only/ and ast/ (most non-English hours: Russian 1,733 h and 18,458 h),
    have these columns and the transcript in `text`; ast/ adds an English translation, unused here.
    Rows of both folders get the same language and source, and a clip id met twice is kept once.

    Tested on real files: ru000/asr_only/00000000.parquet (393 clips, 0.40 h; every duration equals
    its WAV header) and ru001/ast/00000172.parquet (1,125 clips, 2.38 h) (tests/test_build.py)."""
    teacher = labels_from(labels)
    out: dict[str, list[dict]] = {}
    seen: set[str] = set()
    columns = ["utt_id", "duration", "lang", "text", "original_audio_id", "original_audio_offset"]
    for parquet in parquets:
        def path_of(record, index, suffix):
            shard, number = record["utt_id"].split("_")[:2]
            return export_dir / "yodas-granary" / shard / number / f"{record['utt_id']}{suffix}"

        for record, path in parquet_clips(parquet, columns, path_of):
            text = teacher.get(record["utt_id"]) if teacher is not None else record["text"]
            if text is None or record["utt_id"] in seen:
                continue
            seen.add(record["utt_id"])
            language = record["lang"].strip("<>")
            shard = record["utt_id"].split("_")[0]
            entry = row(record["utt_id"], path, text, language, f"yodas-granary-{language}", LICENSE["yodas"], "train",
                        record["duration"])
            entry["original_audio_id"] = record["original_audio_id"]
            entry["original_audio_offset"] = record["original_audio_offset"]
            key = f"yodas-granary-{shard}" + ("" if shard.startswith(language) else f"-{language}")
            out.setdefault(key, []).append(entry)
    return out


FLEURS_TSV = ["id", "file", "raw", "normalized", "characters", "num_samples", "gender"]


def fleurs_rows(path: Path) -> list[dict]:
    with open(path, encoding="utf-8", newline="") as handle:
        return [dict(zip(FLEURS_TSV, r)) for r in csv.reader(handle, delimiter="\t", quoting=csv.QUOTE_NONE)]


def fleurs_train(root: Path, languages: list[str] | None = None) -> dict[str, list[dict]]:
    """FLEURS train for replay: <root>/<lang>/train.tsv (no header: id, file name, raw transcription,
    normalized transcription, characters, num_samples, gender) and <root>/<lang>/audio/train/<file name>,
    16 kHz WAV. It reads only those two, never the language folder: the test and validation splits lie
    beside them. Test is the scorecard's and validation is a gate set (fleurs_dev), so every sentence
    of the same language's test.tsv or dev.tsv (by FLEURS id or by its text) is left out, and both
    files must be there for that. Source fleurs-train-<language>. Run on this Mac on real Bulgarian
    files laid out as a train split (only the test split is on disk)."""
    out = {}
    for tsv_path in sorted(root.glob("*/train.tsv")):
        folder = tsv_path.parent
        if languages and folder.name not in languages:
            continue
        held = []
        for name in ("test.tsv", "dev.tsv"):
            if not (folder / name).exists():
                raise FileNotFoundError(f"{folder / name} is missing: without it its sentences cannot be left out "
                                        "(fetch.py get fleurs fleurs-dev)")
            held += fleurs_rows(folder / name)
        held_ids, held_texts = {r["id"] for r in held}, {" ".join(r["raw"].split()).casefold() for r in held}
        language = folder.name.split("_")[0]
        source = f"fleurs-train-{language}"
        rows, left_out, missing = [], 0, 0
        for r in fleurs_rows(tsv_path):
            if r["id"] in held_ids or " ".join(r["raw"].split()).casefold() in held_texts:
                left_out += 1
                continue
            audio = folder / "audio" / "train" / r["file"]
            if not audio.exists():
                missing += 1
                continue
            rows.append(row(f"{source}-{Path(r['file']).stem}", audio, r["raw"], language, source, LICENSE["fleurs"],
                            "train", int(r["num_samples"]) / 16000))
        print(f"{source}: {left_out} rows left out as test or validation sentences, {missing} without audio", file=sys.stderr)
        out[source] = rows
    return out


def fleurs_dev(root: Path, languages: list[str] | None = None) -> dict[str, list[dict]]:
    """FLEURS validation, a gate set: <root>/<lang>/dev.tsv (the columns of train.tsv) and
    <root>/<lang>/audio/dev/<file name>, as fetch.py get fleurs-dev unpacks them. Always test only, one
    source per language, fleurs-dev-<language>: the guard for Parakeet v3's 25 languages, and Hebrew's
    gate set (fleurs-dev-he). A transcription that the TSV wraps in quotes loses them, as in fleurs_he.
    Run on the real Dutch files on 1 December 2026."""
    out = {}
    for tsv_path in sorted(root.glob("*/dev.tsv")):
        folder = tsv_path.parent
        if languages and folder.name not in languages:
            continue
        language = folder.name.split("_")[0]
        source = f"fleurs-dev-{language}"
        rows, missing = [], 0
        for r in fleurs_rows(tsv_path):
            audio = folder / "audio" / "dev" / r["file"]
            if not audio.exists():
                missing += 1
                continue
            text = r["raw"].strip()
            if len(text) >= 2 and text[0] == text[-1] == '"':
                text = text[1:-1].replace('""', '"')
            rows.append(row(f"{source}-{Path(r['file']).stem}", audio, text, language, source, LICENSE["fleurs"], "test",
                            int(r["num_samples"]) / 16000))
        if missing:
            print(f"{source}: {missing} rows without audio", file=sys.stderr)
        out[source] = rows
    return out


def icsi(root: Path) -> dict[str, list[dict]]:
    """ICSI meetings as fetch.py lays them out: <root>/audio/<meeting>.interaction.wav (the headset mix)
    and <root>/annotations/{ICSI/Segments, ICSI/Words, transcripts/preambles.mrt}. Lhotse's own ICSI
    parser reads the words and segments; a row is one speaker's segment over the mix. A segment that
    overlaps another speaker's is left out, because the mix holds both voices and the label only one.
    Lhotse's partition: train trains, dev and test are test only. Run on this Mac on the one real
    meeting on disk (Bdb001)."""
    import tempfile

    from lhotse.recipes.icsi import PARTITIONS, parse_icsi_annotations

    with tempfile.TemporaryDirectory() as folder:
        links = Path(folder)
        (links / "preambles.mrt").symlink_to(root / "annotations" / "transcripts" / "preambles.mrt")
        for name in ("Segments", "Words"):
            (links / name).symlink_to(root / "annotations" / "ICSI" / name)
        annotations, _ = parse_icsi_annotations(links, normalize="none")
    split_of = {meeting: split for split, meetings in PARTITIONS.items() for meeting in meetings}
    by_meeting: dict[str, list] = {}
    for (meeting, speaker, _), segments in annotations.items():
        by_meeting.setdefault(meeting, []).extend(segments)
    out: dict[str, list[dict]] = {}
    for audio in sorted((root / "audio").glob("*.interaction.wav")):
        meeting = audio.name.split(".")[0]
        segments = sorted(by_meeting.get(meeting, []), key=lambda s: s.start_time)
        use = "train" if split_of.get(meeting) == "train" else "test"
        source = "icsi" if use == "train" else "icsi-test"
        overlapped = set()
        for i, segment in enumerate(segments):          # sorted by start: only later segments can begin inside
            for j in range(i + 1, len(segments)):
                other = segments[j]
                if other.start_time >= segment.end_time - 0.1:
                    break
                if other.speaker != segment.speaker and other.end_time > segment.start_time + 0.1:
                    overlapped.update((i, j))
        for index, segment in enumerate(segments):
            if index in overlapped or not segment.text.strip() or segment.end_time <= segment.start_time:
                continue
            out.setdefault(source, []).append(row(f"icsi-{meeting}-{index:05d}", audio, segment.text, "en", source,
                                                  "CC-BY-4.0", use, segment.end_time - segment.start_time,
                                                  offset=segment.start_time))
    return out


def ami(parquets: list[Path], export_dir: Path) -> dict[str, list[dict]]:
    """edinburghcstr/ami at 46f28f25 (CC BY 4.0): <mic>/<split>-NNNNN-of-NNNNN.parquet for the mics ihm
    (headsets) and sdm (one far microphone), with meeting_id, audio_id, text, audio {bytes, path},
    begin_time, end_time, microphone_id, speaker_id: one segment with its own audio a row (16 kHz
    32-bit float WAV). Clips go to export_dir/ami/<mic>/<split>/<audio_id>.<ext>. train trains, as
    ami-ihm and ami-sdm. validation and test are test only, each under its own name:
    ami-validation-<mic> is a gate set of the English trial, and ami-test-<mic> holds the meetings of
    the Open ASR Leaderboard's AMI set. The text is all upper case without punctuation, and is
    lower-cased. A row keeps its meeting as the recording, and its speaker.

    Run on the real sdm/train-00021-of-00027.parquet on 1 December 2026: 3,974 segments of 4
    meetings, 2.22 hours, 0.08 to 13.6 seconds each, at a level of -50 dBFS at the median."""
    out: dict[str, list[dict]] = {}
    for parquet in parquets:
        mic, split = parquet.parent.name, parquet.name.split("-")[0]
        use = "train" if split == "train" else "test"
        source = f"ami-{mic}" if use == "train" else f"ami-{split}-{mic}"
        columns = ["audio_id", "text", "begin_time", "end_time", "meeting_id", "speaker_id"]
        for record, path in parquet_clips(parquet, columns,
                                          lambda r, i, s: export_dir / "ami" / mic / split / f"{r['audio_id']}{s}"):
            dur = seconds_of(str(path))
            if dur <= 0:
                continue
            text = record["text"] or ""
            if text.isupper():
                text = text.lower()
            out.setdefault(source, []).append(row(f"ami-{mic}-{record['audio_id']}", path, text, "en", source,
                                                  "CC-BY-4.0", use, duration=dur, speaker=f"ami:{record['speaker_id']}",
                                                  recording=f"ami:{record['meeting_id']}"))
    return out


def peoples_speech(parquets: list[Path], export_dir: Path, labels: Path | None) -> dict[str, list[dict]]:
    """MLCommons/peoples_speech at f10597c5, the clean config: clean/train-NNNNN-of-00804.parquet with id,
    audio {bytes, path}, duration_ms, text (each item CC BY 2.0 to 4.0). An id is the recording, _SLASH_,
    the recording again and a number, ending in .flac; the audio is 16 kHz FLAC. Clips go to
    export_dir/peoples-speech/<file>/<id>. The text is existing transcripts aligned by machine, lower
    case without punctuation, so --labels (teacher labels, by the manifest row's id or the file's own)
    replace it and keep only labelled clips. Source peoples-speech.

    Run on the real clean/train-00690-of-00804.parquet on 1 December 2026: 1,867 clips of 1 to 15
    seconds, 7.51 hours, from government hearings recorded at a level of -48 dBFS at the median."""
    teacher = labels_from(labels)
    rows = []
    for parquet in parquets:
        safe = lambda r: re.sub(r"[^\w.-]", "_", r["id"])  # noqa: E731
        named = lambda r, s: safe(r) if safe(r).lower().endswith(s) else safe(r) + s  # noqa: E731
        for record, path in parquet_clips(parquet, ["id", "duration_ms", "text"],
                                          lambda r, i, s: export_dir / "peoples-speech" / parquet.stem / named(r, s)):
            clip_id = f"ps-{safe(record)}"
            text = record["text"] if teacher is None else teacher.get(clip_id, teacher.get(record["id"]))
            if text is not None:
                recording = record["id"].split("_SLASH_")[0] if "_SLASH_" in record["id"] else None
                rows.append(row(clip_id, path, text, "en", "peoples-speech", "CC-BY-2.0..4.0", "train",
                                record["duration_ms"] / 1000, recording=f"peoples-speech:{recording}" if recording else None))
    return {"peoples-speech": rows}


def ruls(root: Path, split: str) -> dict[str, list[dict]]:
    """Russian LibriSpeech, OpenSLR 96 (public domain in the USA), as fetch.py unpacks it (the archive has
    no top folder): <root>/<split>/manifest.json, JSON lines with audio_filepath (audio/<reader>/<book>/
    <name>.wav, relative to the split's folder), duration, text, text_no_preprocessing and score. train
    trains; dev and test are test only (the Russian board's ruls set is the test split, all 1,352
    clips of it). Sources ruls and ruls-test. The reader is a LibriVox reader, as in LibriSpeech.

    `text` is lower case without punctuation and is what the rows carry. text_no_preprocessing is the
    book's own text, with capitals, punctuation, dialogue dashes and quotes; it is not used.

    Run on the real archive's first 760 MB on 1 December 2026: all three manifests (train 54,472 rows
    and 92.79 hours, dev 1,400, test 1,352), every dev and test clip and 1,672 train clips. No reader,
    book, file name or sentence of train is in dev or test."""
    use = "train" if split == "train" else "test"
    source = "ruls" if use == "train" else "ruls-test"
    folder = root / split
    rows = []
    with open(folder / "manifest.json", encoding="utf-8") as handle:
        for record in map(json.loads, filter(str.strip, handle)):
            audio = Path(record["audio_filepath"])
            parts = audio.parts
            reader, book = (parts[-3], parts[-2]) if len(parts) >= 4 else (None, None)
            audio = audio if audio.is_absolute() else folder / audio
            rows.append(row(f"ruls-{split}-{audio.stem}", audio, record["text"], "ru", source, LICENSE["ruls"], use,
                            record.get("duration"), speaker=f"librivox:{reader}" if reader else None,
                            recording=f"ruls:{reader}/{book}" if reader else None))
    return {source: rows}


def voxpopuli_parquet(parquets: list[Path], export_dir: Path) -> dict[str, list[dict]]:
    """facebook/voxpopuli at 42f01879 (CC0): <language>/<split>-NNNNN-of-NNNNN.parquet with audio_id,
    language, audio {bytes, path}, raw_text, normalized_text, gender, speaker_id, is_gold_transcript,
    accent. Clips go to export_dir/voxpopuli/<language>/<split>/<audio_id>.<ext>. train trains as
    voxpopuli-<language>. validation and test are test only, as voxpopuli-<language>-validation, a gate
    set of the English trial, and voxpopuli-<language>-test, which the Open ASR Leaderboard measures.
    raw_text keeps case and punctuation; where it is empty the normalized text stands in. The
    recording is the sitting, the part of audio_id before the language. Run on the real
    en/validation-00000-of-00001.parquet on 1 December 2026."""
    out: dict[str, list[dict]] = {}
    for parquet in parquets:
        language, split = parquet.parent.name, parquet.name.split("-")[0]
        use = "train" if split == "train" else "test"
        source = f"voxpopuli-{language}" + ("" if use == "train" else f"-{split}")
        columns = ["audio_id", "raw_text", "normalized_text", "speaker_id"]
        for record, path in parquet_clips(parquet, columns, lambda r, i, s: export_dir / "voxpopuli" / language / split
                                          / f"{r['audio_id']}{s}"):
            speaker = record["speaker_id"]
            sitting = re.match(rf"(.+)-{re.escape(language)}_", record["audio_id"])
            out.setdefault(source, []).append(row(
                f"vp-{record['audio_id']}", path, record["raw_text"] or record["normalized_text"] or "", language, source,
                LICENSE["voxpopuli"], use, speaker=f"voxpopuli:{speaker}" if speaker and speaker != "None" else None,
                recording=f"voxpopuli:{sitting.group(1)}" if sitting else None))
    return out


def to_wav(source: Path) -> Path:
    """<name>.wav beside a file soundfile cannot read (M4A), 16 kHz mono 16-bit, made once. A plain WAV
    holds 4 GB, which is 37.28 hours, and three of the pinned Knesset sessions are longer (38.9, 50.2
    and 57.9 hours): soundfile reads nothing past that point of ffmpeg's plain WAV. With -rf64 auto
    ffmpeg writes the RF64 form when a file needs it, which soundfile reads to the end (checked on a
    38 hour file on 1 December 2026). afconvert has no such form, so a Mac without ffmpeg cannot
    convert those three."""
    import shutil
    import subprocess

    target = source.with_suffix(".wav")
    if target.exists() and target.stat().st_mtime >= source.stat().st_mtime:
        return target
    partial = target.with_name(target.stem + ".part.wav")
    if shutil.which("ffmpeg"):
        command = ["ffmpeg", "-nostdin", "-loglevel", "error", "-y", "-i", str(source), "-ac", "1", "-ar", "16000",
                   "-c:a", "pcm_s16le", "-rf64", "auto", str(partial)]
    elif shutil.which("afconvert"):
        command = ["afconvert", "-f", "WAVE", "-d", "LEI16@16000", "-c", "1", str(source), str(partial)]
    else:
        raise RuntimeError("converting M4A needs ffmpeg (sudo apt-get install ffmpeg) or macOS afconvert")
    subprocess.run(command, check=True)
    os.replace(partial, target)
    return target


def knesset(root: Path, labels: Path | None, clip_seconds: float = 30.0) -> dict[str, list[dict]]:
    """ivrit-ai/knesset-plenums at 2f2a77b7: one folder per session with audio.m4a, transcript.aligned.json
    (the protocol aligned to the audio), metadata.json and the plain transcripts. soundfile cannot
    read M4A, so each audio.m4a is converted once to audio.wav beside it (16 kHz mono; ffmpeg, or
    afconvert on a Mac). The aligned segments, read as stable-ts writes them ({"segments": [{"start",
    "end", "text"}, ...]}), are joined into clips of at most clip_seconds, starting a new clip at a gap
    over one second. The protocol is not verbatim, so --labels (ivrit.ai's Whisper, by clip id)
    replace its text and keep only labelled clips. Source ivrit-knesset-plenums; the session is the
    recording.

    Only audio inside an aligned segment becomes a clip, and where the alignment lost its place the
    segments have no length (start equals end) and are left out. So a session gives less than its
    length: by the set's own manifest, 3,468 of the 5,641 pinned hours lie inside segments.

    Run on five real sessions on 1 December 2026 (5.2 hours of audio from 2011 to 2023): 1,088 clips,
    3.98 hours. The share of a session's audio that became clips was 88%, 81%, 71%, 60% and, for a
    session whose alignment quality is 0, 10%."""
    teacher = labels_from(labels)
    rows = []
    for aligned in sorted(root.glob("*/transcript.aligned.json")):
        session = aligned.parent.name
        audio = aligned.parent / "audio.m4a"
        if not audio.exists():
            continue
        segments = sorted((s for s in json.loads(aligned.read_text(encoding="utf-8"))["segments"]
                           if s["end"] > s["start"] and (s.get("text") or "").strip()), key=lambda s: s["start"])
        clips, current = [], []
        for segment in segments:
            if current and (segment["start"] - current[-1]["end"] > 1.0 or segment["end"] - current[0]["start"] > clip_seconds):
                clips.append(current)
                current = []
            if segment["end"] - segment["start"] <= clip_seconds:
                current.append(segment)
        if current:
            clips.append(current)
        wav = to_wav(audio)
        for index, clip in enumerate(clips):
            clip_id = f"knesset-{session}-{index:05d}"
            text = teacher.get(clip_id) if teacher is not None else " ".join(s["text"] for s in clip)
            if text is not None:
                rows.append(row(clip_id, wav, text, "he", "ivrit-knesset-plenums", LICENSE["ivrit"], "train",
                                clip[-1]["end"] - clip[0]["start"], offset=clip[0]["start"],
                                recording=f"knesset:{session}"))
    return {"ivrit-knesset-plenums": rows}


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sets = parser.add_subparsers(dest="set", required=True)
    add = lambda name, help: sets.add_parser(name, help=help)  # noqa: E731
    p = add("fleurs", "FLEURS en and ru from the scorecard")
    p.add_argument("--use", required=True, choices=["train", "test"])
    p = add("fleurs-he", "Hebrew FLEURS")
    p.add_argument("--use", required=True, choices=["train", "test"])
    add("ru-boards", "the Russian board's four sets (test only)")
    p = add("commonvoice", UNTESTED)
    p.add_argument("--root", type=Path, required=True)
    p.add_argument("--language", required=True)
    p.add_argument("--part", default="train", choices=["train", "test"])
    p = add("librispeech", "LibriSpeech; --split dev-other is the gate set librispeech-dev-other")
    p.add_argument("--root", type=Path, required=True)
    p.add_argument("--split", required=True)
    p.add_argument("--pc-manifest", type=Path)
    p = add("voxpopuli", UNTESTED)
    p.add_argument("--root", type=Path, required=True)
    p.add_argument("--language", required=True)
    p.add_argument("--split", default="train")
    p = add("yodas", UNTESTED)
    p.add_argument("--root", type=Path, required=True)
    p.add_argument("--language", required=True)
    p.add_argument("--labels", type=Path)
    p = add("sova", "SOVA; RuDevices without the Russian board's test clips (tested on the archive's first 400 MB)")
    p.add_argument("--root", type=Path, required=True)
    p.add_argument("--name", required=True, choices=["sova-rudevices", "sova-ruaudiobooksdevices"])
    p = add("ivrit", "ivrit.ai parquet sets (tested on the eval sets and on crowd-recital)")
    p.add_argument("--parquet", type=Path, nargs="+", required=True)
    p.add_argument("--name", required=True)
    p.add_argument("--export-dir", type=Path, required=True)
    p.add_argument("--text-column", default=None, help="default: sentence, text or transcript, whichever the file has")
    p.add_argument("--use", default="train", choices=["train", "test"])
    p = add("yodas-granary", "espnet/yodas-granary parquet files, asr_only/ and ast/ (tested on real files)")
    p.add_argument("--parquet", type=Path, nargs="+", required=True)
    p.add_argument("--export-dir", type=Path, required=True)
    p.add_argument("--labels", type=Path)
    p = add("fleurs-train", "FLEURS train, 25 languages, without the test and validation sentences")
    p.add_argument("--root", type=Path, required=True, help="$DATA_ROOT/fleurs/data")
    p.add_argument("--languages", nargs="+", default=None, help="folder names such as bg_bg mt_mt; default all")
    p = add("fleurs-dev", "FLEURS validation, a gate set per language (test only)")
    p.add_argument("--root", type=Path, required=True, help="$DATA_ROOT/fleurs/data")
    p.add_argument("--languages", nargs="+", default=None, help="folder names such as en_us he_il; default all")
    p = add("voxpopuli-parquet", "facebook/voxpopuli parquet files; validation is a gate set (test only)")
    p.add_argument("--parquet", type=Path, nargs="+", required=True)
    p.add_argument("--export-dir", type=Path, required=True)
    p = add("icsi", "ICSI meetings, the headset mix (tested on one real meeting)")
    p.add_argument("--root", type=Path, required=True, help="$DATA_ROOT/icsi")
    p = add("ami", "AMI meetings; validation is a gate set (tested on a real far-microphone file)")
    p.add_argument("--parquet", type=Path, nargs="+", required=True)
    p.add_argument("--export-dir", type=Path, required=True)
    p = add("peoples-speech", "People's Speech, the clean part (tested on a real file)")
    p.add_argument("--parquet", type=Path, nargs="+", required=True)
    p.add_argument("--export-dir", type=Path, required=True)
    p.add_argument("--labels", type=Path)
    p = add("ruls", "Russian LibriSpeech (tested on the real manifests)")
    p.add_argument("--root", type=Path, required=True, help="$DATA_ROOT/ruls")
    p.add_argument("--split", default="train", choices=["train", "dev", "test"])
    p = add("knesset", "Knesset sessions cut into clips (tested on five real sessions)")
    p.add_argument("--root", type=Path, required=True, help="$DATA_ROOT/ivrit/knesset-plenums")
    p.add_argument("--labels", type=Path)
    for sub in sets.choices.values():
        sub.add_argument("--out", type=Path, required=True)
    args = parser.parse_args()

    if args.set == "fleurs":
        built, stem = fleurs(args.use), None
    elif args.set == "fleurs-he":
        built, stem = fleurs_he(args.use), None
    elif args.set == "ru-boards":
        built, stem = ru_boards(), None
    elif args.set == "yodas-granary":
        built, stem = yodas_granary(args.parquet, args.export_dir, args.labels), None
    elif args.set == "ivrit":
        built, stem = ivrit(args.parquet, args.name, args.export_dir, args.text_column, args.use), None
    elif args.set == "fleurs-train":
        built, stem = fleurs_train(args.root, args.languages), None
    elif args.set == "icsi":
        built, stem = icsi(args.root), None
    elif args.set == "fleurs-dev":
        built, stem = fleurs_dev(args.root, args.languages), None
    elif args.set == "voxpopuli-parquet":
        built, stem = voxpopuli_parquet(args.parquet, args.export_dir), None
    elif args.set == "librispeech":
        built, stem = librispeech(args.root, args.split, args.pc_manifest), f"librispeech-{args.split}"
    elif args.set == "sova":
        built, stem = sova(args.root, args.name), None
    elif args.set == "ami":
        built, stem = ami(args.parquet, args.export_dir), None
    elif args.set == "peoples-speech":
        built, stem = peoples_speech(args.parquet, args.export_dir, args.labels), None
    elif args.set == "ruls":
        built, stem = ruls(args.root, args.split), None
    elif args.set == "knesset":
        built, stem = knesset(args.root, args.labels), None
    else:
        print(f"{args.set}: {UNTESTED}. Check the rows against the real folder.", file=sys.stderr)
        if args.set == "commonvoice":
            built, stem = commonvoice(args.root, args.part, args.language), None
        elif args.set == "voxpopuli":
            built, stem = voxpopuli(args.root, args.language, args.split), None
        else:
            built, stem = yodas(args.root, args.language, args.labels), f"yodas-{args.root.name}"
    for source, rows in built.items():
        paths = write_source(args.out, stem or source, rows)
        hours = sum(r["duration"] for r in rows) / 3600
        print(f"{source}: {len(rows)} rows, {hours:.2f} hours, use={rows[0]['use'] if rows else '-'} -> "
              f"{paths[0] if len(paths) == 1 else f'{len(paths)} shards in {paths[0].parent}'}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
