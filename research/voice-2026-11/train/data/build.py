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


def row(id, audio, text, language, source, license, use, duration=None, offset=0.0) -> dict:
    return {"id": id, "audio": str(audio), "offset": offset,
            "duration": round(duration if duration is not None else seconds_of(str(audio)), 6),
            "text": " ".join(text.split()), "language": language, "source": source, "license": license, "use": use}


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
    """The test parts of the Russian board's four public sets. Test only, whatever their license."""
    licenses = {"ruls": LICENSE["ruls"], "golos_crowd": LICENSE["golos"], "golos_farfield": LICENSE["golos"],
                "sova_devices": LICENSE["sova"]}
    out = {}
    for key, clips in json.loads(RU_BOARD.read_text()).items():
        source = "ru-board-" + key.replace("_", "-")
        out[source] = [row(c["id"], c["path"], c["reference"], "ru", source, licenses[key], "test") for c in clips]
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
    """UNTESTED. OpenSLR 12 unpacked: <root>/LibriSpeech/<split>/<speaker>/<chapter>/<speaker>-<chapter>.trans.txt
    (lines 'ID TEXT') with <ID>.flac beside it. With --pc-manifest (LibriSpeech-PC, OpenSLR 145: NeMo JSON
    lines with audio_filepath, duration, text) its punctuated, cased text replaces the upper-case text and
    the clips it dropped are left out; without it the text is lower-cased. dev-* and test-* are test only."""
    punctuated = None
    if pc_manifest:
        with open(pc_manifest, encoding="utf-8") as handle:
            punctuated = {Path(r["audio_filepath"]).stem: r["text"] for r in map(json.loads, handle)}
    use = "test" if split.startswith(("dev", "test")) else "train"
    source = "librispeech" + ("" if use == "train" else "-test")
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
            rows.append(row(f"ls-{utterance}", transcript.parent / f"{utterance}.flac", text, "en", source,
                            LICENSE["librispeech"], use))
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


def sova(root: Path, name: str) -> dict[str, list[dict]]:
    """UNTESTED. SOVA RuDevices or RuAudiobooksDevices as unpacked from SOVA's archive: every <id>.wav
    has its transcript in <id>.txt beside it (one line, lower case, no punctuation)."""
    rows = []
    for wav in sorted(root.rglob("*.wav")):
        text_file = wav.with_suffix(".txt")
        if text_file.exists():
            rows.append(row(f"{name}-{wav.stem}", wav, text_file.read_text(encoding="utf-8").strip(), "ru", name,
                            LICENSE["sova"], "train"))
    return {name: rows}


def parquet_clips(parquet: Path, columns: list[str], path_of):
    """The records of a Hugging Face parquet file with the audio inside (an 'audio' column of {bytes, path}).
    The loader reads files, so each clip's bytes are written once, unchanged, to path_of(record, index,
    suffix); a clip already written is not written again. Yields (record without the audio, path)."""
    import pyarrow.parquet as pq

    index = 0
    for batch in pq.ParquetFile(parquet).iter_batches(columns=["audio", *columns], batch_size=256):
        for record in batch.to_pylist():
            audio = record.pop("audio")
            suffix = Path(audio.get("path") or "x.wav").suffix or ".wav"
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


def ivrit(parquets: list[Path], name: str, export_dir: Path, text_column: str | None, use: str) -> dict[str, list[dict]]:
    """ivrit.ai sets on Hugging Face are parquet files with the audio inside: an 'audio' column of
    {bytes, path}. Each clip is written to export_dir/<name>/<file>-<row>.<ext>. Whisper-training forms
    put timestamps like <|0.00|> in the text; they are removed. The eval-* sets are test only (--use test).
    The text column is found in each file (sentence, text or transcript, in that order) unless
    --text-column names it. Tested on the real eval-d1 and eval-whatsapp files (column text)."""
    rows = []
    for parquet in parquets:
        column = text_column or text_column_of(parquet)
        clips = parquet_clips(parquet, [column], lambda r, i, s: export_dir / name / f"{parquet.stem}-{i:07d}{s}")
        for index, (record, path) in enumerate(clips):
            text = re.sub(r"<\|[^|]*\|>", " ", record[column] or "")
            rows.append(row(f"{name}-{parquet.stem}-{index}", path, text, "he", name, LICENSE["ivrit"], use))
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


def fleurs_train(root: Path, languages: list[str] | None = None) -> dict[str, list[dict]]:
    """FLEURS train for replay: <root>/<lang>/train.tsv (no header: id, file name, raw transcription,
    normalized transcription, characters, num_samples, gender) and <root>/<lang>/audio/train/<file name>,
    16 kHz WAV. It reads only those two, never the language folder: the test split lies beside them and
    is the scorecard's. Every sentence of the same language's test.tsv (by FLEURS id or by its text) is
    left out, and test.tsv must be there for that. Source fleurs-train-<language>. Run on this Mac on
    real Bulgarian files laid out as a train split (only the test split is on disk)."""
    out = {}
    for tsv_path in sorted(root.glob("*/train.tsv")):
        folder = tsv_path.parent
        if languages and folder.name not in languages:
            continue
        test_path = folder / "test.tsv"
        if not test_path.exists():
            raise FileNotFoundError(f"{test_path} is missing: without it the test sentences cannot be left out")
        test = [dict(zip(FLEURS_TSV, r)) for r in csv.reader(open(test_path, encoding="utf-8"), delimiter="\t",
                                                             quoting=csv.QUOTE_NONE)]
        test_ids, test_texts = {r["id"] for r in test}, {" ".join(r["raw"].split()).casefold() for r in test}
        language = folder.name.split("_")[0]
        source = f"fleurs-train-{language}"
        rows, left_out, missing = [], 0, 0
        for record in csv.reader(open(tsv_path, encoding="utf-8"), delimiter="\t", quoting=csv.QUOTE_NONE):
            r = dict(zip(FLEURS_TSV, record))
            if r["id"] in test_ids or " ".join(r["raw"].split()).casefold() in test_texts:
                left_out += 1
                continue
            audio = folder / "audio" / "train" / r["file"]
            if not audio.exists():
                missing += 1
                continue
            rows.append(row(f"{source}-{Path(r['file']).stem}", audio, r["raw"], language, source, LICENSE["fleurs"],
                            "train", int(r["num_samples"]) / 16000))
        print(f"{source}: {left_out} rows left out as test sentences, {missing} without audio", file=sys.stderr)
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
    """UNTESTED on real files. edinburghcstr/ami at 46f28f25 (CC BY 4.0): <mic>/<split>-NNNNN-of-NNNNN.parquet for
    the mics ihm (headsets) and sdm (one far microphone), with meeting_id, audio_id, text, audio
    {bytes, path}, begin_time, end_time, microphone_id, speaker_id: one segment with its own audio a
    row. Clips go to export_dir/ami/<mic>/<split>/<audio_id>.<ext>. train trains; validation and test
    are test only (AMI's test is one of the Open ASR Leaderboard's sets). An all upper-case text is
    lower-cased. Sources ami-ihm and ami-sdm, and ami-<mic>-test."""
    out: dict[str, list[dict]] = {}
    for parquet in parquets:
        mic, split = parquet.parent.name, parquet.name.split("-")[0]
        use = "train" if split == "train" else "test"
        source = f"ami-{mic}" + ("" if use == "train" else "-test")
        columns = ["audio_id", "text", "begin_time", "end_time"]
        for record, path in parquet_clips(parquet, columns,
                                          lambda r, i, s: export_dir / "ami" / mic / split / f"{r['audio_id']}{s}"):
            text = record["text"] or ""
            if text.isupper():
                text = text.lower()
            out.setdefault(source, []).append(row(f"ami-{mic}-{record['audio_id']}", path, text, "en", source,
                                                  "CC-BY-4.0", use))
    return out


def peoples_speech(parquets: list[Path], export_dir: Path, labels: Path | None) -> dict[str, list[dict]]:
    """UNTESTED on real files. MLCommons/peoples_speech at f10597c5, the clean config: clean/train-NNNNN-of-00804.parquet
    with id, audio {bytes, path}, duration_ms, text (each item CC BY 2.0 to 4.0). Clips go to
    export_dir/peoples-speech/<file>/<id>.<ext>. The text is existing transcripts aligned by machine,
    so --labels (teacher labels by id) replace it and keep only labelled clips. Source peoples-speech."""
    teacher = labels_from(labels)
    rows = []
    for parquet in parquets:
        safe = lambda r: re.sub(r"[^\w.-]", "_", r["id"])  # noqa: E731
        for record, path in parquet_clips(parquet, ["id", "duration_ms", "text"],
                                          lambda r, i, s: export_dir / "peoples-speech" / parquet.stem / f"{safe(r)}{s}"):
            text = teacher.get(record["id"]) if teacher is not None else record["text"]
            if text is not None:
                rows.append(row(f"ps-{safe(record)}", path, text, "en", "peoples-speech", "CC-BY-2.0..4.0", "train",
                                record["duration_ms"] / 1000))
    return {"peoples-speech": rows}


def ruls(root: Path, split: str) -> dict[str, list[dict]]:
    """UNTESTED on real files. Russian LibriSpeech, OpenSLR 96 (public domain in the USA), as fetch.py unpacks
    it: <root>/<split>/manifest.json, JSON lines with audio_filepath (relative to the split's folder),
    duration and text. train trains; dev and test are test only (the Russian board's ruls set is its
    test split). Sources ruls and ruls-test."""
    use = "train" if split == "train" else "test"
    source = "ruls" if use == "train" else "ruls-test"
    folder = root / split
    rows = []
    with open(folder / "manifest.json", encoding="utf-8") as handle:
        for record in map(json.loads, filter(str.strip, handle)):
            audio = Path(record["audio_filepath"])
            audio = audio if audio.is_absolute() else folder / audio
            rows.append(row(f"ruls-{split}-{audio.stem}", audio, record["text"], "ru", source, LICENSE["ruls"], use,
                            record.get("duration")))
    return {source: rows}


def to_wav(source: Path) -> Path:
    """<name>.wav beside a file soundfile cannot read (M4A), 16 kHz mono, made once."""
    import shutil
    import subprocess

    target = source.with_suffix(".wav")
    if target.exists() and target.stat().st_mtime >= source.stat().st_mtime:
        return target
    partial = target.with_name(target.stem + ".part.wav")
    if shutil.which("ffmpeg"):
        command = ["ffmpeg", "-nostdin", "-loglevel", "error", "-y", "-i", str(source), "-ac", "1", "-ar", "16000",
                   "-c:a", "pcm_s16le", str(partial)]
    elif shutil.which("afconvert"):
        command = ["afconvert", "-f", "WAVE", "-d", "LEI16@16000", "-c", "1", str(source), str(partial)]
    else:
        raise RuntimeError("converting M4A needs ffmpeg (sudo apt-get install ffmpeg) or macOS afconvert")
    subprocess.run(command, check=True)
    os.replace(partial, target)
    return target


def knesset(root: Path, labels: Path | None, clip_seconds: float = 30.0) -> dict[str, list[dict]]:
    """UNTESTED on real files (gated, and none on this Mac). ivrit-ai/knesset-plenums at 2f2a77b7: one folder
    per session with audio.m4a, transcript.aligned.json (the protocol aligned to the audio), metadata.json
    and the plain transcripts. soundfile cannot read M4A, so each audio.m4a is converted once to
    audio.wav beside it (16 kHz mono; ffmpeg, or afconvert on a Mac). The aligned segments, read as
    stable-ts writes them ({"segments": [{"start", "end", "text"}, ...]}), are joined into clips of at
    most clip_seconds, starting a new clip at a gap over one second. The protocol is not verbatim, so
    --labels (ivrit.ai's Whisper, by clip id) replace its text and keep only labelled clips.
    Source ivrit-knesset-plenums."""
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
                                clip[-1]["end"] - clip[0]["start"], offset=clip[0]["start"]))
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
    p = add("librispeech", UNTESTED)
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
    p = add("sova", UNTESTED)
    p.add_argument("--root", type=Path, required=True)
    p.add_argument("--name", required=True, choices=["sova-rudevices", "sova-ruaudiobooksdevices"])
    p = add("ivrit", "ivrit.ai parquet sets (tested on the eval sets)")
    p.add_argument("--parquet", type=Path, nargs="+", required=True)
    p.add_argument("--name", required=True)
    p.add_argument("--export-dir", type=Path, required=True)
    p.add_argument("--text-column", default=None, help="default: sentence, text or transcript, whichever the file has")
    p.add_argument("--use", default="train", choices=["train", "test"])
    p = add("yodas-granary", "espnet/yodas-granary parquet files, asr_only/ and ast/ (tested on real files)")
    p.add_argument("--parquet", type=Path, nargs="+", required=True)
    p.add_argument("--export-dir", type=Path, required=True)
    p.add_argument("--labels", type=Path)
    p = add("fleurs-train", "FLEURS train, 25 languages, without the test split's sentences")
    p.add_argument("--root", type=Path, required=True, help="$DATA_ROOT/fleurs/data")
    p.add_argument("--languages", nargs="+", default=None, help="folder names such as bg_bg mt_mt; default all")
    p = add("icsi", "ICSI meetings, the headset mix (tested on one real meeting)")
    p.add_argument("--root", type=Path, required=True, help="$DATA_ROOT/icsi")
    p = add("ami", UNTESTED)
    p.add_argument("--parquet", type=Path, nargs="+", required=True)
    p.add_argument("--export-dir", type=Path, required=True)
    p = add("peoples-speech", UNTESTED)
    p.add_argument("--parquet", type=Path, nargs="+", required=True)
    p.add_argument("--export-dir", type=Path, required=True)
    p.add_argument("--labels", type=Path)
    p = add("ruls", UNTESTED)
    p.add_argument("--root", type=Path, required=True, help="$DATA_ROOT/ruls")
    p.add_argument("--split", default="train", choices=["train", "dev", "test"])
    p = add("knesset", UNTESTED)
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
    else:
        print(f"{args.set}: {UNTESTED}. Check the rows against the real folder.", file=sys.stderr)
        if args.set == "commonvoice":
            built, stem = commonvoice(args.root, args.part, args.language), None
        elif args.set == "librispeech":
            built, stem = librispeech(args.root, args.split, args.pc_manifest), f"librispeech-{args.split}"
        elif args.set == "voxpopuli":
            built, stem = voxpopuli(args.root, args.language, args.split), None
        elif args.set == "yodas":
            built, stem = yodas(args.root, args.language, args.labels), f"yodas-{args.root.name}"
        elif args.set == "sova":
            built, stem = sova(args.root, args.name), None
        elif args.set == "ami":
            built, stem = ami(args.parquet, args.export_dir), None
        elif args.set == "peoples-speech":
            built, stem = peoples_speech(args.parquet, args.export_dir, args.labels), None
        elif args.set == "ruls":
            built, stem = ruls(args.root, args.split), None
        else:
            built, stem = knesset(args.root, args.labels), None
    for source, rows in built.items():
        paths = write_source(args.out, stem or source, rows)
        hours = sum(r["duration"] for r in rows) / 3600
        print(f"{source}: {len(rows)} rows, {hours:.2f} hours, use={rows[0]['use'] if rows else '-'} -> "
              f"{paths[0] if len(paths) == 1 else f'{len(paths)} shards in {paths[0].parent}'}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
