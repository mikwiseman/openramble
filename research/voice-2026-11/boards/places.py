#!/usr/bin/env python3
"""Layer 3 of the crowd test: the same prompts read aloud in real places, scored with the shipped model.

    cd research/voice-2026-11/train && source env.sh
    python3 ../boards/places.py prompts
    python3 ../boards/places.py record --place cafe [--count 30] [--language en] [--device default]
    uv run --quiet --with jiwer==4.0.0 python ../boards/places.py score [--out FILE]

prompts   writes 50 English and 50 Russian prompts to ~/.openramble/voice/boards/places/prompts.json.
          They are FLEURS test sentences outside the 200 frozen clips, 8 to 20 words long, with no
          digits, symbols or words in another alphabet, so there is one way to read each aloud.
          The choice is seeded.
record    shows one prompt at a time, English and Russian in turn, and records the default
          microphone at 16 kHz mono through ffmpeg's avfoundation input. Enter starts, Enter stops,
          r and Enter records the prompt again, s skips it, q quits. Each take is saved as
          <place>/<prompt id>.wav with <prompt id>.json beside it (the reference and when it was
          recorded). Every place starts from the same first prompt, so places can be compared on
          the same sentences. Prompts that already have a take in this place are passed over, so a
          place can be recorded in several sittings.
          --dry-run WAV... takes these files in place of the microphone, in order, one per take.
score     runs the shipped model (asr-bench, as run_crowd.sh does) on every place and prints word
          errors and bad takes (more than 25% of the words wrong) per place and language.

The recordings are private. They stay under ~/.openramble, nothing here uploads anything, and
nothing prints what was recognized: record prints only the prompt, and score prints only numbers.
The model's text is kept beside the takes in <place>/out/shipped.jsonl.
"""
from __future__ import annotations

import argparse
import datetime
import json
import os
import random
import shutil
import subprocess
import sys
import time
import unicodedata
import wave
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = Path.home() / ".openramble/voice/boards/places"
SOURCE = Path.home() / ".openramble/voice/scorecard-root/scorecard-inputs.json"
PROMPTS = ROOT / "prompts.json"
SEED = 20261130
PER_LANGUAGE = 50
WORDS = (8, 20)
RELEASE_WINDOW = Path.home() / ".openramble/release-window"


def readable(text: str, language: str) -> bool:
    """One way to read it aloud: 8 to 20 words, and every letter in the language's own alphabet
    (so no digits, no symbols such as % or №, and no Latin abbreviations in a Russian sentence)."""
    alphabet = {"en": "LATIN", "ru": "CYRILLIC"}[language]
    plain = all(unicodedata.name(ch, "").startswith(alphabet) if ch.isalpha() else ch in " .,;:!?'\"()-–—«»’“”"
                for ch in text)
    return WORDS[0] <= len(text.split()) <= WORDS[1] and plain


def prompts() -> dict:
    inputs = json.loads(SOURCE.read_text())
    frozen_ids = {clip["id"] for clip in inputs["fleurs"]}
    frozen_texts = {clip["reference"] for clip in inputs["fleurs"]}
    out = {"seed": SEED, "source": "FLEURS test sentences outside the 200 frozen clips (CC BY 4.0)"}
    for language in ("en", "ru"):
        by_text: dict[str, dict] = {}
        for clip in inputs["fleurs_full"]:        # one clip per sentence: the first in the file's order
            text = clip["reference"]
            if (clip["language"] == language and clip["id"] not in frozen_ids and text not in frozen_texts
                    and readable(text, language)):
                by_text.setdefault(text, clip)
        chosen = random.Random(f"{SEED}-{language}").sample(sorted(by_text), PER_LANGUAGE)
        out[language] = [{"id": f"{language}-{index + 1:02d}", "language": language, "reference": text,
                          "fleurs_id": by_text[text]["id"]} for index, text in enumerate(chosen)]
    ROOT.mkdir(parents=True, exist_ok=True)
    PROMPTS.write_text(json.dumps(out, ensure_ascii=False, indent=1) + "\n")
    return out


def in_turn(listed: dict, language: str | None) -> list[dict]:
    """en-01, ru-01, en-02, ru-02, ...: any beginning holds both languages."""
    if language:
        return list(listed[language])
    return [prompt for pair in zip(listed["en"], listed["ru"]) for prompt in pair]


class Microphone:
    """One ffmpeg process per take. It is told to stop with `q`, so the WAV header is complete."""

    INPUT = ["-f", "avfoundation", "-i", ":{device}"]     # audio only: nothing before the colon

    def __init__(self, device: str):
        self.device = device
        self.process: subprocess.Popen | None = None

    def start(self, path: Path) -> None:
        self.process = subprocess.Popen(
            ["ffmpeg", "-hide_banner", "-loglevel", "info", "-nostats", "-y",
             *(part.format(device=self.device) for part in self.INPUT),
             "-ac", "1", "-ar", "16000", "-c:a", "pcm_s16le", str(path)],
            stdin=subprocess.PIPE, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True)
        for line in self.process.stderr:          # the microphone is open once ffmpeg names its output
            if line.startswith("Output #0") or "Press [q]" in line:
                return
        raise SystemExit("ffmpeg could not open the microphone. Allow the terminal to use it in System "
                         "Settings, Privacy & Security, Microphone, or pass --device (list them with "
                         "`ffmpeg -f avfoundation -list_devices true -i \"\"`).")

    def stop(self) -> None:
        self.process.communicate("q", timeout=30)
        self.process = None


def default_microphone() -> str:
    """The name of the system's default input (System Settings, Sound, Input)."""
    try:
        listed = json.loads(subprocess.run(["system_profiler", "SPAudioDataType", "-json"], capture_output=True,
                                           text=True, timeout=30).stdout)
        return next(item["_name"] for group in listed["SPAudioDataType"] for item in group.get("_items", [])
                    if item.get("coreaudio_default_audio_input_device") == "spaudio_yes")
    except (OSError, ValueError, KeyError, StopIteration, subprocess.TimeoutExpired):
        return "the system's default input"


class Files:
    """--dry-run: existing recordings stand in for the microphone, one per take, in order."""

    def __init__(self, paths: list[Path]):
        self.left = list(paths)
        self.target: Path | None = None

    def start(self, path: Path) -> None:
        if not self.left:
            raise SystemExit("--dry-run has no more files")
        self.target = path

    def stop(self) -> None:
        subprocess.run(["ffmpeg", "-hide_banner", "-loglevel", "error", "-y", "-i", str(self.left.pop(0)),
                        "-ac", "1", "-ar", "16000", "-c:a", "pcm_s16le", str(self.target)], check=True)


def seconds_of(path: Path) -> float:
    with wave.open(str(path)) as handle:
        return handle.getnframes() / handle.getframerate()


def ask(text: str) -> str:
    try:
        return input(text).strip().lower()
    except EOFError:
        return "q"


def record(place: str, language: str | None, count: int, device: str, dry_run: list[Path] | None) -> None:
    if not PROMPTS.exists():
        prompts()
    if not dry_run and not shutil.which("ffmpeg"):
        raise SystemExit("record needs ffmpeg (it is at /opt/homebrew/bin/ffmpeg on this Mac)")
    folder = ROOT / place
    folder.mkdir(parents=True, exist_ok=True)
    source = Files(dry_run) if dry_run else Microphone(device)
    heard = "files (--dry-run)" if dry_run else default_microphone() if device == "default" else device
    todo = [p for p in in_turn(json.loads(PROMPTS.read_text()), language) if not (folder / f"{p['id']}.json").exists()]
    todo = todo[:count] if count else todo
    print(f"{place}: recording from {heard}. {len(todo)} prompts to read. Enter starts and stops a take, "
          f"r records it again, s skips, q quits.\n")
    saved = set()
    for number, prompt in enumerate(todo, 1):
        take, note = folder / f"{prompt['id']}.wav", folder / f"{prompt['id']}.json"
        answer = "r"
        while answer == "r":
            print(f"[{number}/{len(todo)}] {prompt['language']}\n\n    {prompt['reference']}\n")
            answer = ask("Enter to record, s to skip, q to quit > ")
            if answer in ("s", "q"):
                break
            part = take.with_name(take.stem + ".part.wav")      # a take is only kept once it is complete
            source.start(part)
            ask("  recording. Read the line, then press Enter > ")
            source.stop()
            length = seconds_of(part)
            part.replace(take)
            note.write_text(json.dumps({**prompt, "place": place, "microphone": heard, "seconds": round(length, 2),
                                        "recorded_at": datetime.datetime.now().astimezone().isoformat(timespec="seconds")},
                                       ensure_ascii=False, indent=1) + "\n")
            saved.add(prompt["id"])
            answer = ask(f"  saved, {length:.1f} s. Enter for the next, r to record it again, q to quit > ")
            print()
        if answer == "q":
            break
    print(f"{place}: {len(saved)} takes recorded now, {len(list(folder.glob('*.json')))} in all, in {folder}")


def takes(place: Path) -> list[dict]:
    rows = []
    for note in sorted(place.glob("*.json")):
        row = json.loads(note.read_text())
        if note.with_suffix(".wav").exists():
            rows.append({**row, "path": str(note.with_suffix(".wav"))})
    return rows


def score(out: Path | None) -> int:
    sys.path.insert(0, str(HERE))
    from crowd_score import BAD_TAKE, scorecard

    card = scorecard()
    import jiwer

    train_root = Path(os.environ.get("TRAIN_ROOT", Path.home() / ".openramble/voice/train"))
    places = [p for p in sorted(ROOT.iterdir()) if p.is_dir() and takes(p)] if ROOT.exists() else []
    if not places:
        print(f"no takes under {ROOT}; record some first")
        return 1
    result: dict = {}
    for place in places:
        rows = takes(place)
        folder = place / "out"
        folder.mkdir(exist_ok=True)
        manifest = folder / "manifest.json"
        manifest.write_text(json.dumps([{"id": r["id"], "language": r["language"], "path": r["path"]} for r in rows]))
        while RELEASE_WINDOW.exists():            # a release build needs a quiet machine
            print(f"{time.strftime('%H:%M:%S')} release window open, waiting", flush=True)
            time.sleep(60)
        done = subprocess.run([sys.executable, str(HERE.parent / "train" / "engine_run.py"), "asr-bench",
                               "--model-dir", str(train_root / "shipped-link"), "--manifest", str(manifest),
                               "--out", str(folder / "shipped.jsonl")], stdout=subprocess.DEVNULL)
        if done.returncode != 0:
            print(f"{place.name}: the model run failed")
            return 1
        texts = {json.loads(line)["id"]: json.loads(line).get("text", "")
                 for line in (folder / "shipped.jsonl").read_text().splitlines() if line.strip()}
        for language in ("en", "ru"):
            pairs = [(r["reference"], texts.get(r["id"], "")) for r in rows if r["language"] == language]
            if not pairs:
                continue
            counts = card.wer_counts(pairs)
            per_take = [jiwer.wer(card.norm(ref) or "-", card.norm(hyp) or "-") for ref, hyp in pairs]
            result.setdefault(place.name, {})[language] = {
                "takes": len(pairs), "wer": round(counts["wer"], 4),
                "bad_takes": round(sum(w > BAD_TAKE for w in per_take) / len(pairs), 3),
                "inserted": round(counts["insertion_rate"], 4), "deleted": round(counts["deletion_rate"], 4)}
    print(f"{'place':16} {'language':8} {'takes':>5} {'word errors':>12} {'bad takes':>10} {'inserted':>9} {'deleted':>8}")
    for place, by_language in result.items():
        for language, row in by_language.items():
            print(f"{place:16} {language:8} {row['takes']:>5} {row['wer'] * 100:>11.1f}% {row['bad_takes'] * 100:>9.0f}% "
                  f"{row['inserted'] * 100:>8.1f}% {row['deleted'] * 100:>7.1f}%")
    if out:
        out.write_text(json.dumps(result, ensure_ascii=False, indent=1) + "\n")
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("prompts", help="write the 100 prompts")
    r = commands.add_parser("record", help="read the prompts aloud in one place")
    r.add_argument("--place", required=True, help="a short name: cafe, office, street")
    r.add_argument("--language", choices=["en", "ru"], help="only this language (default: both in turn)")
    r.add_argument("--count", type=int, default=0, help="stop after this many prompts (default: all that are left)")
    r.add_argument("--device", default="default", help="avfoundation audio device, by name or index")
    r.add_argument("--dry-run", nargs="+", type=Path, metavar="WAV", help="use these files in place of the microphone")
    s = commands.add_parser("score", help="word errors and bad takes per place and language")
    s.add_argument("--out", type=Path, help="also write the numbers to this file")
    args = parser.parse_args()
    if args.command == "prompts":
        listed = prompts()
        print(f"wrote {len(listed['en'])} English and {len(listed['ru'])} Russian prompts to {PROMPTS}")
        return 0
    if args.command == "record":
        record(args.place, args.language, args.count, args.device, args.dry_run)
        return 0
    return score(args.out)


if __name__ == "__main__":
    raise SystemExit(main())
