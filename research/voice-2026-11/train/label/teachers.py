#!/usr/bin/env python3
"""The teacher models, where they come from, and how the labelling scripts run them.

    $TRAIN_PY label/teachers.py fetch [--whisper]    download the pinned teachers (the server, once)
    $TRAIN_PY label/teachers.py check                which teachers are on disk, with their sha256

The three GGUF teachers sit where they sit on the Mac, so the scripts find them on
either machine without being told:

    ~/.openramble/voice/teachers/gigaam-v3-rnnt/        GigaAM-v3, plain: words, lower case, numbers spelled out
    ~/.openramble/voice/teachers/gigaam-v3-e2e-rnnt/    GigaAM-v3 with punctuation, capitals and digits
    ~/.openramble/hebrew/model/                         the Hebrew Parakeet the app ships (Q8_0)

ivrit.ai's Whisper for faster-whisper lands in $HF_HOME like Ultra (env.sh).

Also here, shared by label_ru.py and label_he.py: reading a manifest, the resumable
JSON-lines files, the audio transcribe-cli can read, one batch of clips through the fork's
transcribe-cli, and the training rows the labels become.

Manifests are the project's (data/manifest.py): JSON lines with `audio`, and `offset` and
`duration` when a row is a piece of a longer file. `path` or NeMo's `audio_filepath` also
work, and a JSON list too. A row without `id` takes its audio file's name without the
extension, which is the id data.build's --labels looks teacher labels up by. transcribe-cli
reads whole 16 kHz WAV files only, so any other row (a piece, FLAC, MP3, another rate) is
cut into a temporary 16 kHz WAV with data/audio.py first (numpy, soundfile and scipy, which
the pilot environment and setup.sh's Whisper environment have). The rest is standard library.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import struct
import subprocess
import sys
from pathlib import Path

HOME = Path.home()
TRAIN_ROOT = Path(os.environ.get("TRAIN_ROOT", HOME / ".openramble/voice/train"))
CLI = Path(os.environ.get("TCPP_BUILD", TRAIN_ROOT / "tcpp-build")) / "bin" / "transcribe-cli"
THREADS = os.environ.get("TRAIN_THREADS", "6")

# name: (Hugging Face repository, revision, file, sha256, where it lives)
GGUF = {
    "gigaam-v3-rnnt": ("handy-computer/gigaam-v3-rnnt-gguf", "93cba3cdf21d66ca7a746718c849419c2946d6bb",
                       "gigaam-v3-rnnt-Q8_0.gguf",
                       "130d54450be2922144b265d90d453b781fc2b5adaee52a16954b00f3686201f7",
                       HOME / ".openramble/voice/teachers/gigaam-v3-rnnt"),
    "gigaam-v3-e2e-rnnt": ("handy-computer/gigaam-v3-e2e-rnnt-gguf", "3efd5b39882ceadca5570a8fb9fa1a2c801d6d6d",
                           "gigaam-v3-e2e-rnnt-Q8_0.gguf",
                           "78d63b47723b7f8d78c6113a6ef983b5a86e2a86f6c273e1f5cb6967b1c4467a",
                           HOME / ".openramble/voice/teachers/gigaam-v3-e2e-rnnt"),
    # The app's own Hebrew model: Packages/LocalASR/Sources/LocalASR/Resources/hebrew-model-manifest.json
    "parakeet-he": ("vladkens/parakeet-tdt-0.6b-v3-he-gguf", "f8392f9c582f7e8276270f0c21625cd412653fcd",
                    "parakeet-tdt-0.6b-v3-he-Q8_0.gguf",
                    "25fec5678d09a64676eb360d52908a6c78a8b8a5b80fc9c3396db408585cd1ea",
                    HOME / ".openramble/hebrew/model"),
}
WHISPER = ("ivrit-ai/whisper-large-v3-turbo-ct2", "72ad623a37947395efcc3933132353790e5a12f5")  # Apache-2.0


def gguf_path(name: str) -> Path:
    _, _, filename, _, folder = GGUF[name]
    return folder / filename


def whisper_dir() -> Path:
    """ivrit.ai's Whisper, CTranslate2 format, from the local cache only (teachers.py fetch --whisper puts it there)."""
    from huggingface_hub import snapshot_download

    return Path(snapshot_download(WHISPER[0], revision=WHISPER[1], local_files_only=True))


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for block in iter(lambda: handle.read(1 << 24), b""):
            digest.update(block)
    return digest.hexdigest()


def fetch(whisper: bool) -> dict:
    from huggingface_hub import hf_hub_download, snapshot_download

    done = {}
    for name, (repo, revision, filename, expected, folder) in GGUF.items():
        target = folder / filename
        if not target.exists():
            folder.mkdir(parents=True, exist_ok=True)
            hf_hub_download(repo, filename, revision=revision, local_dir=folder)
        actual = sha256(target)
        if actual != expected:
            sys.exit(f"{target}: sha256 {actual}, expected {expected}; delete it and fetch again")
        done[name] = str(target)
    if whisper:
        done["whisper"] = snapshot_download(WHISPER[0], revision=WHISPER[1])
    return done


def check() -> dict:
    found = {}
    for name in GGUF:
        path = gguf_path(name)
        found[name] = {"path": str(path), "present": path.exists(),
                       "sha256_ok": path.exists() and sha256(path) == GGUF[name][3]}
    try:
        found["whisper"] = {"path": str(whisper_dir()), "present": True}
    except Exception as error:  # not fetched, or huggingface_hub missing in this Python
        found["whisper"] = {"present": False, "why": f"{type(error).__name__}: {str(error)[:200]}"}
    found["transcribe-cli"] = {"path": str(CLI), "present": CLI.exists()}
    return found


# ---------------------------------------------------------------------------
# Manifests and resumable outputs.

def read_manifest(path: Path, limit: int = 0) -> list[dict]:
    """Clips from JSON lines or a JSON list. Each clip comes back with `path` (its audio file)
    and `id`; every other field rides along into the outputs."""
    text = Path(path).read_text()
    rows = json.loads(text) if text.lstrip().startswith("[") else [json.loads(line) for line in text.splitlines() if line.strip()]
    clips, seen = [], set()
    for row in rows:
        audio = row.get("audio") or row.get("path") or row.get("audio_filepath")
        if not audio:
            raise ValueError(f"{path}: a clip without `audio`: {json.dumps(row, ensure_ascii=False)[:200]}")
        clip = {**row, "path": str(audio), "id": str(row.get("id") or Path(audio).stem)}
        if clip["id"] in seen:
            raise ValueError(f"{path}: the id {clip['id']} appears twice")
        seen.add(clip["id"])
        clips.append(clip)
    return clips[:limit] if limit else clips


def read_rows(path: Path, repair: bool = True) -> dict[str, dict]:
    """Rows already written, by id. A line cut off by a crash is dropped, and (with repair)
    the file is rewritten without it, so appending goes on cleanly."""
    if not path.exists():
        return {}
    text = path.read_text()
    rows, good = {}, []
    for line in text.splitlines():
        if not line.strip():
            continue
        try:
            row = json.loads(line)
        except ValueError:
            continue
        rows[row["id"]] = row
        good.append(line)
    if repair and (len(good) != len([line for line in text.splitlines() if line.strip()]) or (text and not text.endswith("\n"))):
        path.write_text("".join(line + "\n" for line in good))
    return rows


def append_rows(path: Path, rows: list[dict]) -> None:
    if rows:
        with path.open("a") as sink:
            sink.write("".join(json.dumps(row, ensure_ascii=False) + "\n" for row in rows))
            sink.flush()


def wav_header(path: str) -> tuple[int, float] | None:
    """(sample rate, seconds) from a WAV file's header (any sample format), or None if it is not one."""
    try:
        with open(path, "rb") as handle:
            head = handle.read(12)
            if head[:4] != b"RIFF" or head[8:12] != b"WAVE":
                return None
            rate = channels = bits = None
            while True:
                chunk = handle.read(8)
                if len(chunk) < 8:
                    return None
                name, size = chunk[:4], struct.unpack("<I", chunk[4:])[0]
                if name == b"fmt ":
                    fmt = handle.read(size)
                    channels, rate = struct.unpack("<HI", fmt[2:8])
                    bits = struct.unpack("<H", fmt[14:16])[0]
                    handle.seek(size % 2, 1)
                elif name == b"data":
                    return (rate, size / (rate * channels * bits / 8)) if rate and channels and bits else None
                else:
                    handle.seek(size + size % 2, 1)
    except OSError:
        return None


def seconds_of(clip: dict) -> float | None:
    """The clip's length: the manifest's, or its WAV header's, or soundfile's."""
    given = clip.get("duration") or clip.get("duration_seconds")
    if given:
        return float(given)
    header = wav_header(clip["path"])
    if header:
        return header[1]
    import soundfile

    return soundfile.info(clip["path"]).duration


def readable_as_is(clip: dict) -> bool:
    """transcribe-cli can read the clip's file directly: a whole 16 kHz WAV file."""
    header = wav_header(clip["path"])
    if not header or header[0] != 16000 or float(clip.get("offset") or 0.0) > 0:
        return False
    return not clip.get("duration") or abs(float(clip["duration"]) - header[1]) < 0.05


def cli_paths(clips: list[dict], folder: Path) -> dict[str, str]:
    """{clip id: a file transcribe-cli reads}: the clip's own file, or a 16 kHz WAV cut into
    `folder` (delete it when done)."""
    out, convert = {}, []
    for clip in clips:
        if readable_as_is(clip):
            out[clip["id"]] = clip["path"]
        else:
            convert.append(clip)
    if convert:
        import soundfile

        sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
        from data.audio import read_clip

        folder.mkdir(parents=True, exist_ok=True)
        for index, clip in enumerate(convert):
            duration = clip.get("duration")
            samples = int(round(float(duration) * 16000)) if duration else None
            target = folder / f"{index:06d}.wav"
            soundfile.write(str(target), read_clip(clip["path"], float(clip.get("offset") or 0.0), samples), 16000,
                            subtype="FLOAT")
            out[clip["id"]] = str(target)
    return out


def training_row(clip: dict, text: str, language: str, teacher: str, **extra) -> dict:
    """A labelled clip as a row of the project's manifest (data/manifest.py). `source`,
    `license` and `use` come from the input row when it has them; without them the file is a
    labels file for data.build's --labels."""
    row = {"id": clip["id"], "audio": clip["path"], "offset": float(clip.get("offset") or 0.0),
           "duration": seconds_of(clip), "text": text, "language": language}
    row.update({key: clip[key] for key in ("source", "license", "use") if key in clip})
    return {**row, "teacher": teacher, **extra}


# ---------------------------------------------------------------------------
# One batch of clips through the fork's transcribe-cli.

def run_cli(model: Path, paths: list[str], listing: Path, backend: str = "auto", batch_size: int = 0) -> dict[str, dict]:
    """Recognize `paths` in one transcribe-cli process. Returns {path: reply}; a reply has `text`
    and, when that file failed, `error`.

    If the process dies part way (a crash on one file), the files it answered are kept, the
    next file in order is answered with an error naming the crash, and the rest are left out
    for the caller to run again. So every call answers at least one file. If the model did
    not even load, it raises."""
    listing.write_text("".join(p + "\n" for p in paths))
    command = [str(CLI), "-m", str(model), "--batch", str(listing), "--batch-jsonl", "--quiet",
               "--backend", backend, "--threads", THREADS, "--timestamps", "none"]
    if batch_size > 1:
        command += ["--batch-size", str(batch_size)]
    done = subprocess.run(command, capture_output=True, text=True)
    listing.unlink(missing_ok=True)
    replies, loaded = {}, False
    for line in done.stdout.splitlines():
        if not line.startswith("{"):
            continue
        try:
            reply = json.loads(line)
        except ValueError:
            continue
        if reply.get("type") == "batch_header":
            loaded = True
        elif "file" in reply:
            replies[reply["file"]] = reply
    missing = [p for p in paths if p not in replies]
    if not loaded:
        raise RuntimeError(f"transcribe-cli did not load {model} (exit {done.returncode}): {done.stderr[-1500:]}")
    if missing and done.returncode == 0:
        raise RuntimeError(f"transcribe-cli answered {len(paths) - len(missing)} of {len(paths)} files and exited 0")
    if missing:
        replies[missing[0]] = {"file": missing[0], "text": "",
                               "error": f"transcribe-cli exited {done.returncode} at this file: {done.stderr[-300:].strip()}"}
    return replies


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("command", choices=["fetch", "check"])
    parser.add_argument("--whisper", action="store_true", help="fetch: also ivrit.ai's Whisper (1.6 GB)")
    args = parser.parse_args()
    result = fetch(args.whisper) if args.command == "fetch" else check()
    print(json.dumps(result, indent=1))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
