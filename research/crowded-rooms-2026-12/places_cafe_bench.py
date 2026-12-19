#!/usr/bin/env python3
"""Private 30-minute real-cafe recording and evaluation harness for OpenRamble.

Six-block real-cafe protocol (~30 minutes total):
  1. enroll       (3 takes)  Close-mic Voice Profile enrollment clips
  2. solo_cafe    (12 takes) EN + RU natural dictation with ambient cafe chatter
  3. code_switch  (6 takes)  EN<->RU startup/engineering mixed-script dictation
  4. talk_over    (6 takes)  EN + RU dictation while a nearby person talks over you
  5. loud_music   (6 takes)  EN + RU dictation under vocal cafe music
  6. cafe_pause   (6 takes)  Silent owner in a live cafe (measures pause WPM)

Usage:
    python3 places_cafe_bench.py prompts [--out FILE]
    python3 places_cafe_bench.py record --place blue-bottle [--block solo_cafe] [--dry-run WAV...]
    python3 places_cafe_bench.py score --dir ~/.openramble/voice/boards/places/blue-bottle \\
        --model /path/to/openramble-voice-v5.2-Q8_0.gguf \\
        --ore-cli /path/to/ore-cli \\
        --speaker-weights /path/to/weight.bin \\
        --enroll /path/to/enroll.wav \\
        --profile both \\
        --out /tmp/cafe_aggregate.json

Privacy contract:
  - Recordings and private per-take outputs stay strictly under `<place_dir>`
    (default `~/.openramble/voice/boards/places/<place>`).
  - Nothing here opens the network or uploads anything.
  - Neither stdout nor `--out` ever contains reference sentences, recognized
    transcripts, or raw audio — only aggregate numeric metrics and SHA-256
    prefixes of the model/enrollment artifacts.
"""
from __future__ import annotations

import argparse
import datetime
import hashlib
import json
import os
import re
import shutil
import statistics
import subprocess
import sys
import time
import unicodedata
import wave
from pathlib import Path
from typing import Any

DEFAULT_ROOT = Path.home() / ".openramble" / "voice" / "boards" / "places"
BAD_TAKE_WER = 0.25
WORD_RE = re.compile(r"[^\W_]+")
ANNOTATION_RE = re.compile(r"\[[^\]]+\]")

BLOCKS: tuple[str, ...] = (
    "enroll",
    "solo_cafe",
    "code_switch",
    "talk_over",
    "loud_music",
    "cafe_pause",
)

# Built-in self-contained 39-take 30-minute real-cafe deck (zero external files needed).
CAFE_PROMPTS: list[dict[str, Any]] = [
    # Block 1: Voice Profile enrollment (~2 min)
    {
        "id": "enroll-01",
        "block": "enroll",
        "language": "en",
        "is_pause": False,
        "reference": "Please check the release checklist before we ship the update this afternoon.",
    },
    {
        "id": "enroll-02",
        "block": "enroll",
        "language": "ru",
        "is_pause": False,
        "reference": "Проверь, пожалуйста, список задач перед тем, как мы выкатим обновление сегодня вечером.",
    },
    {
        "id": "enroll-03",
        "block": "enroll",
        "language": "en",
        "is_pause": False,
        "reference": "We should keep the desktop app fast, quiet, and completely offline on every laptop.",
    },
    # Block 2: Solo cafe dictation (6 EN + 6 RU, ~7 min)
    {
        "id": "solo-en-01",
        "block": "solo_cafe",
        "language": "en",
        "is_pause": False,
        "reference": "Send me the updated timeline once the design team finishes reviewing the landing page.",
    },
    {
        "id": "solo-ru-01",
        "block": "solo_cafe",
        "language": "ru",
        "is_pause": False,
        "reference": "Пришли мне обновлённый план, когда команда дизайна закончит проверку главной страницы.",
    },
    {
        "id": "solo-en-02",
        "block": "solo_cafe",
        "language": "en",
        "is_pause": False,
        "reference": "Can we move tomorrow's call to four thirty so everyone from Europe can join on time?",
    },
    {
        "id": "solo-ru-02",
        "block": "solo_cafe",
        "language": "ru",
        "is_pause": False,
        "reference": "Давай перенесём завтрашний созвон на половину пятого, чтобы все успели подключиться вовремя.",
    },
    {
        "id": "solo-en-03",
        "block": "solo_cafe",
        "language": "en",
        "is_pause": False,
        "reference": "The battery lasted through two long flights without needing a charger at the gate.",
    },
    {
        "id": "solo-ru-03",
        "block": "solo_cafe",
        "language": "ru",
        "is_pause": False,
        "reference": "Батарея выдержала два длинных перелёта без подзарядки прямо до самой посадки.",
    },
    {
        "id": "solo-en-04",
        "block": "solo_cafe",
        "language": "en",
        "is_pause": False,
        "reference": "Please book a quiet table near the window for three people at seven o'clock.",
    },
    {
        "id": "solo-ru-04",
        "block": "solo_cafe",
        "language": "ru",
        "is_pause": False,
        "reference": "Забронируй, пожалуйста, спокойный столик у окна на троих в семь часов вечера.",
    },
    {
        "id": "solo-en-05",
        "block": "solo_cafe",
        "language": "en",
        "is_pause": False,
        "reference": "I read the whole contract last night and left four short comments in the margin.",
    },
    {
        "id": "solo-ru-05",
        "block": "solo_cafe",
        "language": "ru",
        "is_pause": False,
        "reference": "Я прочитал весь договор вчера вечером и оставил четыре коротких комментария на полях.",
    },
    {
        "id": "solo-en-06",
        "block": "solo_cafe",
        "language": "en",
        "is_pause": False,
        "reference": "Let's simplify the onboarding screen and remove every button that nobody clicks.",
    },
    {
        "id": "solo-ru-06",
        "block": "solo_cafe",
        "language": "ru",
        "is_pause": False,
        "reference": "Давай упростим экран первого запуска и уберём все лишние кнопки, на которые никто не нажимает.",
    },
    # Block 3: EN<->RU IT/startup code-switching (6 takes, ~5 min)
    {
        "id": "switch-01",
        "block": "code_switch",
        "language": "mixed",
        "is_pause": False,
        "reference": "Открой pull request в GitHub и проверь логи Kubernetes перед релизом.",
    },
    {
        "id": "switch-02",
        "block": "code_switch",
        "language": "mixed",
        "is_pause": False,
        "reference": "Нам нужно обновить миграцию в PostgreSQL и пересобрать TypeScript фронтенд.",
    },
    {
        "id": "switch-03",
        "block": "code_switch",
        "language": "mixed",
        "is_pause": False,
        "reference": "Запусти бенчмарк в PyTorch и скинь latency таблицу в Slack до шести вечера.",
    },
    {
        "id": "switch-04",
        "block": "code_switch",
        "language": "mixed",
        "is_pause": False,
        "reference": "Сделай hotfix ветку, прогони cargo test и проверь API endpoint на staging.",
    },
    {
        "id": "switch-05",
        "block": "code_switch",
        "language": "mixed",
        "is_pause": False,
        "reference": "Проверь Sentry алерты после deploy, чтобы убедиться, что память не течёт.",
    },
    {
        "id": "switch-06",
        "block": "code_switch",
        "language": "mixed",
        "is_pause": False,
        "reference": "We pushed the Rust core refactor and tested it against the Swift fixtures on macOS.",
    },
    # Block 4: Talk-over (3 EN + 3 RU while companion speaks nearby, ~6 min)
    {
        "id": "talkover-en-01",
        "block": "talk_over",
        "language": "en",
        "is_pause": False,
        "reference": "Confirm the invoice amount with finance before sending the wire transfer tomorrow morning.",
    },
    {
        "id": "talkover-ru-01",
        "block": "talk_over",
        "language": "ru",
        "is_pause": False,
        "reference": "Подтверди сумму счёта с бухгалтерией перед тем, как отправлять перевод завтра утром.",
    },
    {
        "id": "talkover-en-02",
        "block": "talk_over",
        "language": "en",
        "is_pause": False,
        "reference": "Our flight leaves from terminal two, so we should leave the hotel before eight.",
    },
    {
        "id": "talkover-ru-02",
        "block": "talk_over",
        "language": "ru",
        "is_pause": False,
        "reference": "Наш рейс вылетает из второго терминала, поэтому лучше выехать из отеля до восьми.",
    },
    {
        "id": "talkover-en-03",
        "block": "talk_over",
        "language": "en",
        "is_pause": False,
        "reference": "Write down the three main takeaways from today's customer interview while they are fresh.",
    },
    {
        "id": "talkover-ru-03",
        "block": "talk_over",
        "language": "ru",
        "is_pause": False,
        "reference": "Запиши три главных вывода после сегодняшнего интервью с клиентом, пока всё свежо в памяти.",
    },
    # Block 5: Loud vocal music (3 EN + 3 RU, ~5 min)
    {
        "id": "music-en-01",
        "block": "loud_music",
        "language": "en",
        "is_pause": False,
        "reference": "The café speakers are really loud today, but the dictation still needs to catch every word.",
    },
    {
        "id": "music-ru-01",
        "block": "loud_music",
        "language": "ru",
        "is_pause": False,
        "reference": "Музыка в кофейне сегодня играет очень громко, но диктовка всё равно должна ловить каждое слово.",
    },
    {
        "id": "music-en-02",
        "block": "loud_music",
        "language": "en",
        "is_pause": False,
        "reference": "Remind me to pick up fresh coffee beans and almond milk on the way home.",
    },
    {
        "id": "music-ru-02",
        "block": "loud_music",
        "language": "ru",
        "is_pause": False,
        "reference": "Напомни мне купить свежие кофейные зёрна и миндальное молоко по дороге домой.",
    },
    {
        "id": "music-en-03",
        "block": "loud_music",
        "language": "en",
        "is_pause": False,
        "reference": "Measure both latency and accuracy before deciding whether the smaller model is ready.",
    },
    {
        "id": "music-ru-03",
        "block": "loud_music",
        "language": "ru",
        "is_pause": False,
        "reference": "Измерь и задержку, и точность, прежде чем решать, готова ли компактная модель к релизу.",
    },
    # Block 6: Cafe pause (6 silent-owner takes, 15-20 s each, ~5 min)
    {
        "id": "pause-01",
        "block": "cafe_pause",
        "language": "none",
        "is_pause": True,
        "reference": "",
        "instruction": "Stay silent for 15-20 seconds while ambient cafe voices/music play.",
    },
    {
        "id": "pause-02",
        "block": "cafe_pause",
        "language": "none",
        "is_pause": True,
        "reference": "",
        "instruction": "Stay silent for 15-20 seconds while a nearby table talks.",
    },
    {
        "id": "pause-03",
        "block": "cafe_pause",
        "language": "none",
        "is_pause": True,
        "reference": "",
        "instruction": "Stay silent for 15-20 seconds while espresso machine or dishes sound.",
    },
    {
        "id": "pause-04",
        "block": "cafe_pause",
        "language": "none",
        "is_pause": True,
        "reference": "",
        "instruction": "Stay silent for 15-20 seconds during loud vocal music.",
    },
    {
        "id": "pause-05",
        "block": "cafe_pause",
        "language": "none",
        "is_pause": True,
        "reference": "",
        "instruction": "Stay silent for 15-20 seconds while a companion speaks next to you.",
    },
    {
        "id": "pause-06",
        "block": "cafe_pause",
        "language": "none",
        "is_pause": True,
        "reference": "",
        "instruction": "Stay silent for 15-20 seconds of general cafe room tone.",
    },
]


def norm_text(text: str) -> str:
    """Exact OpenRamble scorecard normalization: NFC, lowercase, yo->ye, word tokens."""
    folded = unicodedata.normalize("NFC", text or "").lower().replace("ё", "е")
    return " ".join(WORD_RE.findall(folded))


def invented_word_count(text: str) -> int:
    cleaned = ANNOTATION_RE.sub(" ", text or "")
    return len(norm_text(cleaned).split())


def wer_counts_one(reference: str, hypothesis: str) -> tuple[int, int, int, int, int]:
    """Pure-Python exact word-level Levenshtein alignment -> (errors, ref_n, subs, dels, ins)."""
    ref = norm_text(reference).split()
    hyp = norm_text(hypothesis).split()
    n, m = len(ref), len(hyp)
    if n == 0:
        return (m, 0, 0, 0, m)
    if m == 0:
        return (n, n, 0, n, 0)

    # DP stores (total_cost, subs, dels, ins) for deterministic tie-breaking.
    prev = [(j, 0, 0, j) for j in range(m + 1)]
    for i in range(1, n + 1):
        curr = [(i, 0, i, 0)] + [(0, 0, 0, 0)] * m
        r_tok = ref[i - 1]
        for j in range(1, m + 1):
            if r_tok == hyp[j - 1]:
                curr[j] = prev[j - 1]
            else:
                sub = prev[j - 1]
                dele = prev[j]
                ins = curr[j - 1]
                c_sub = (sub[0] + 1, sub[1] + 1, sub[2], sub[3])
                c_del = (dele[0] + 1, dele[1], dele[2] + 1, dele[3])
                c_ins = (ins[0] + 1, ins[1], ins[2], ins[3] + 1)
                curr[j] = min(c_sub, c_del, c_ins)
        prev = curr
    errs, subs, dels, ins = prev[m]
    return (errs, n, subs, dels, ins)


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as fh:
        while True:
            chunk = fh.read(65536)
            if not chunk:
                break
            h.update(chunk)
    return h.hexdigest()


def seconds_of(path: Path) -> float:
    with wave.open(str(path), "rb") as handle:
        rate = handle.getframerate()
        return (handle.getnframes() / rate) if rate else 0.0


def is_pcm16_mono_16k_wav(path: Path) -> bool:
    try:
        with wave.open(str(path), "rb") as handle:
            return (
                handle.getnchannels() == 1
                and handle.getframerate() == 16000
                and handle.getsampwidth() == 2
            )
    except (OSError, wave.Error):
        return False


def write_prompts(out_path: Path) -> dict[str, Any]:
    payload = {
        "schema": "openramble.places_cafe_bench.prompts.v1",
        "blocks": list(BLOCKS),
        "count": len(CAFE_PROMPTS),
        "prompts": CAFE_PROMPTS,
    }
    out_path.parent.mkdir(parents=True, exist_ok=True)
    out_path.write_text(json.dumps(payload, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    return payload


class MicrophoneRecorder:
    """Capture 16 kHz mono PCM16 WAV from the system microphone via ffmpeg."""

    def __init__(self, device: str):
        self.device = device
        self.process: subprocess.Popen[str] | None = None

    def start(self, path: Path) -> None:
        if sys.platform == "darwin":
            input_args = ["-f", "avfoundation", "-i", f":{self.device}"]
        else:
            input_args = ["-f", "pulse" if self.device == "default" else "alsa", "-i", self.device]
        self.process = subprocess.Popen(
            [
                "ffmpeg",
                "-hide_banner",
                "-loglevel",
                "info",
                "-nostats",
                "-y",
                *input_args,
                "-ac",
                "1",
                "-ar",
                "16000",
                "-c:a",
                "pcm_s16le",
                str(path),
            ],
            stdin=subprocess.PIPE,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.PIPE,
            text=True,
        )
        assert self.process.stderr is not None
        for line in self.process.stderr:
            if line.startswith("Output #0") or "Press [q]" in line:
                return
        raise SystemExit("ffmpeg could not open the microphone; pass --device or verify OS mic permission.")

    def stop(self) -> None:
        if self.process is not None:
            self.process.communicate("q", timeout=30)
            self.process = None


class DryRunRecorder:
    """Use existing WAV/audio files in order instead of the live microphone."""

    def __init__(self, paths: list[Path]):
        self.left = list(paths)
        self.target: Path | None = None

    def start(self, path: Path) -> None:
        if not self.left:
            raise SystemExit("--dry-run has no more input files")
        self.target = path

    def stop(self) -> None:
        assert self.target is not None
        src = self.left.pop(0)
        if is_pcm16_mono_16k_wav(src):
            shutil.copyfile(src, self.target)
        else:
            subprocess.run(
                [
                    "ffmpeg",
                    "-hide_banner",
                    "-loglevel",
                    "error",
                    "-y",
                    "-i",
                    str(src),
                    "-ac",
                    "1",
                    "-ar",
                    "16000",
                    "-c:a",
                    "pcm_s16le",
                    str(self.target),
                ],
                check=True,
            )


def _ask(prompt_text: str) -> str:
    try:
        return input(prompt_text).strip().lower()
    except EOFError:
        return "q"


def cmd_record(args: argparse.Namespace) -> int:
    root = Path(args.root).expanduser()
    prompts_path = root / "prompts.json"
    if not prompts_path.exists():
        write_prompts(prompts_path)
    deck = json.loads(prompts_path.read_text(encoding="utf-8"))["prompts"]

    if args.block:
        deck = [p for p in deck if p["block"] == args.block]
    if args.language:
        deck = [p for p in deck if p["language"] == args.language]

    folder = root / args.place
    folder.mkdir(parents=True, exist_ok=True)
    todo = [p for p in deck if not (folder / f"{p['id']}.json").exists()]
    if args.count:
        todo = todo[: args.count]

    dry_run = [Path(p) for p in args.dry_run] if args.dry_run else None
    if not dry_run and not shutil.which("ffmpeg"):
        raise SystemExit("record needs ffmpeg installed on PATH")
    recorder = DryRunRecorder(dry_run) if dry_run else MicrophoneRecorder(args.device)
    source_label = "files (--dry-run)" if dry_run else args.device

    saved = 0
    if dry_run and args.non_interactive:
        for prompt in todo:
            if not recorder.left:
                break
            take = folder / f"{prompt['id']}.wav"
            note = folder / f"{prompt['id']}.json"
            part = take.with_name(take.stem + ".part.wav")
            recorder.start(part)
            recorder.stop()
            length = seconds_of(part)
            part.replace(take)
            meta = {
                **prompt,
                "place": args.place,
                "microphone": source_label,
                "seconds": round(length, 3),
                "recorded_at": datetime.datetime.now().astimezone().isoformat(timespec="seconds"),
            }
            note.write_text(json.dumps(meta, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
            saved += 1
        print(f"{args.place}: saved {saved} takes into {folder}")
        return 0

    print(
        f"{args.place}: recording from {source_label}. {len(todo)} takes left. "
        "Enter starts/stops, r re-records, s skips, q quits.\n"
    )
    for idx, prompt in enumerate(todo, 1):
        take = folder / f"{prompt['id']}.wav"
        note = folder / f"{prompt['id']}.json"
        answer = "r"
        while answer == "r":
            cue = prompt["instruction"] if prompt.get("is_pause") else prompt["reference"]
            print(f"[{idx}/{len(todo)}] block={prompt['block']} lang={prompt['language']}\n\n    {cue}\n")
            answer = _ask("Enter to record, s to skip, q to quit > ")
            if answer in ("s", "q"):
                break
            part = take.with_name(take.stem + ".part.wav")
            recorder.start(part)
            _ask("  recording... press Enter to stop > ")
            recorder.stop()
            length = seconds_of(part)
            part.replace(take)
            meta = {
                **prompt,
                "place": args.place,
                "microphone": source_label,
                "seconds": round(length, 3),
                "recorded_at": datetime.datetime.now().astimezone().isoformat(timespec="seconds"),
            }
            note.write_text(json.dumps(meta, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
            saved += 1
            answer = _ask(f"  saved ({length:.1f} s). Enter for next, r redo, q quit > ")
            print()
        if answer == "q":
            break
    print(f"{args.place}: {saved} takes recorded now in {folder}")
    return 0


def load_takes(place_dir: Path) -> list[dict[str, Any]]:
    rows: list[dict[str, Any]] = []
    for note in sorted(place_dir.glob("*.json")):
        if note.name == "prompts.json":
            continue
        wav = note.with_suffix(".wav")
        if not wav.exists():
            continue
        row = json.loads(note.read_text(encoding="utf-8"))
        if "id" not in row:
            continue
        row["wav_path"] = str(wav)
        if "seconds" not in row or not row["seconds"]:
            row["seconds"] = round(seconds_of(wav), 3)
        rows.append(row)
    return rows


def build_ore_cli_cmd(
    ore_cli: Path,
    model_path: Path,
    clip_wav: Path,
    threads: int,
    *,
    enroll_wav: Path | None = None,
    speaker_weights: Path | None = None,
) -> list[str]:
    cmd = [str(ore_cli), "run", str(model_path), str(clip_wav), str(threads)]
    if enroll_wav is not None:
        if speaker_weights is None:
            raise ValueError("--profile on/both requires --speaker-weights")
        cmd.extend(["--owner-wav", str(enroll_wav), "--speaker-weights", str(speaker_weights)])
    return cmd


def run_ore_take(
    ore_cli: Path,
    model_path: Path,
    clip_wav: Path,
    threads: int,
    beam: int,
    *,
    enroll_wav: Path | None = None,
    speaker_weights: Path | None = None,
) -> tuple[str, float]:
    cmd = build_ore_cli_cmd(
        ore_cli,
        model_path,
        clip_wav,
        threads,
        enroll_wav=enroll_wav,
        speaker_weights=speaker_weights,
    )
    env = os.environ.copy()
    env["ORE_WHOLE"] = "1"
    env["ORE_BEAM"] = str(beam)
    t0 = time.monotonic()
    proc = subprocess.run(cmd, env=env, capture_output=True, text=True, check=False)
    wall_ms = (time.monotonic() - t0) * 1000.0
    if proc.returncode != 0:
        raise RuntimeError(
            f"ore-cli failed (exit {proc.returncode}) on {clip_wav.name}: {proc.stderr.strip()}"
        )
    return proc.stdout.strip(), wall_ms


def aggregate_speech(records: list[dict[str, Any]]) -> dict[str, Any]:
    if not records:
        return {}
    total_err = 0
    total_ref = 0
    total_sub = 0
    total_del = 0
    total_ins = 0
    blanks = 0
    bad_takes = 0
    total_sec = 0.0
    wall_list: list[float] = []

    for rec in records:
        err, ref_n, sub_n, del_n, ins_n = wer_counts_one(rec["reference"], rec["hypothesis"])
        total_err += err
        total_ref += ref_n
        total_sub += sub_n
        total_del += del_n
        total_ins += ins_n
        hyp_words = len(norm_text(rec["hypothesis"]).split())
        if ref_n > 0 and hyp_words == 0:
            blanks += 1
        take_wer = (err / ref_n) if ref_n > 0 else 0.0
        if take_wer > BAD_TAKE_WER:
            bad_takes += 1
        total_sec += float(rec["seconds"])
        wall_list.append(float(rec["wall_ms"]))

    n = len(records)
    denom = max(total_ref, 1)
    total_wall_s = sum(wall_list) / 1000.0
    return {
        "takes": n,
        "audio_seconds": round(total_sec, 2),
        "ref_words": total_ref,
        "errors": total_err,
        "wer": round(total_err / denom, 4),
        "wer_pct": round((total_err / denom) * 100.0, 2),
        "sub_pct": round((total_sub / denom) * 100.0, 2),
        "del_pct": round((total_del / denom) * 100.0, 2),
        "ins_pct": round((total_ins / denom) * 100.0, 2),
        "blanks": blanks,
        "blank_pct": round((blanks / n) * 100.0, 2),
        "bad_takes": bad_takes,
        "bad_takes_pct": round((bad_takes / n) * 100.0, 2),
        "median_wall_ms": round(statistics.median(wall_list), 2),
        "rtf": round(total_wall_s / max(total_sec, 1e-6), 4),
    }


def aggregate_pause(records: list[dict[str, Any]]) -> dict[str, Any]:
    if not records:
        return {}
    total_sec = sum(float(r["seconds"]) for r in records)
    invented = sum(invented_word_count(r["hypothesis"]) for r in records)
    zero_takes = sum(1 for r in records if invented_word_count(r["hypothesis"]) == 0)
    minutes = total_sec / 60.0
    wall_list = [float(r["wall_ms"]) for r in records]
    return {
        "takes": len(records),
        "audio_seconds": round(total_sec, 2),
        "pause_minutes": round(minutes, 3),
        "invented_words": invented,
        "pause_wpm": round(invented / max(minutes, 1e-6), 2),
        "zero_word_takes": zero_takes,
        "zero_word_pct": round((zero_takes / len(records)) * 100.0, 2),
        "median_wall_ms": round(statistics.median(wall_list), 2),
    }


def summarize_profile(records: list[dict[str, Any]]) -> dict[str, Any]:
    speech = [r for r in records if not r.get("is_pause") and r.get("block") != "enroll"]
    enroll = [r for r in records if r.get("block") == "enroll"]
    pauses = [r for r in records if r.get("is_pause")]

    by_block: dict[str, Any] = {}
    for block in BLOCKS:
        if block == "cafe_pause":
            items = [r for r in pauses if r.get("block") == block]
            if items:
                by_block[block] = aggregate_pause(items)
        else:
            items = [r for r in records if r.get("block") == block and not r.get("is_pause")]
            if items:
                by_block[block] = aggregate_speech(items)

    by_language: dict[str, Any] = {}
    for lang in sorted({r.get("language", "unknown") for r in speech}):
        items = [r for r in speech if r.get("language") == lang]
        if items:
            by_language[lang] = aggregate_speech(items)

    return {
        "speech_overall": aggregate_speech(speech),
        "pause_overall": aggregate_pause(pauses),
        "enroll_control": aggregate_speech(enroll),
        "by_block": by_block,
        "by_language": by_language,
    }


def format_aggregate_table(report: dict[str, Any]) -> str:
    """Format strictly aggregate metrics — zero transcripts or references."""
    lines = [
        f"Real-Cafe Aggregate Report — place={report['place']} "
        f"(model={report['model_name']} sha256:{report['model_sha256_prefix']}, "
        f"beam={report['beam']}, threads={report['threads']})",
        f"{'profile':<8} {'scope':<18} {'takes':>5} {'WER%':>7} {'ins%':>6} {'del%':>6} "
        f"{'blanks':>6} {'bad%':>6} {'pause_wpm':>10}",
        "-" * 82,
    ]
    for profile_name, summary in report["profiles"].items():
        sp = summary.get("speech_overall") or {}
        if sp:
            lines.append(
                f"{profile_name:<8} {'speech_overall':<18} {sp['takes']:>5} "
                f"{sp['wer_pct']:>6.2f}% {sp['ins_pct']:>5.2f}% {sp['del_pct']:>5.2f}% "
                f"{sp['blanks']:>6} {sp['bad_takes_pct']:>5.1f}% {'-':>10}"
            )
        for block_name, metrics in summary.get("by_block", {}).items():
            if block_name == "cafe_pause":
                lines.append(
                    f"{profile_name:<8} {block_name:<18} {metrics['takes']:>5} "
                    f"{'-':>7} {'-':>6} {'-':>6} {'-':>6} {'-':>6} {metrics['pause_wpm']:>10.2f}"
                )
            else:
                lines.append(
                    f"{profile_name:<8} {block_name:<18} {metrics['takes']:>5} "
                    f"{metrics['wer_pct']:>6.2f}% {metrics['ins_pct']:>5.2f}% "
                    f"{metrics['del_pct']:>5.2f}% {metrics['blanks']:>6} "
                    f"{metrics['bad_takes_pct']:>5.1f}% {'-':>10}"
                )
    if "delta_on_minus_off" in report:
        d = report["delta_on_minus_off"]
        lines.append("-" * 82)
        parts = []
        if "speech_wer_pp" in d:
            parts.append(f"speech WER {d['speech_wer_pp']:+.2f} pp")
        if "speech_blanks" in d:
            parts.append(f"blanks {d['speech_blanks']:+d}")
        if "pause_wpm" in d:
            parts.append(f"pause WPM {d['pause_wpm']:+.2f}")
        lines.append("delta (on - off): " + ", ".join(parts))
    return "\n".join(lines) + "\n"


def score_place(
    *,
    place_dir: Path,
    model_path: Path,
    ore_cli: Path,
    profile: str,
    threads: int = 4,
    beam: int = 4,
    enroll_wav: Path | None = None,
    speaker_weights: Path | None = None,
    out_path: Path | None = None,
) -> dict[str, Any]:
    rows = load_takes(place_dir)
    if not rows:
        raise SystemExit(f"no recorded takes found in {place_dir}")
    if not model_path.is_file():
        raise SystemExit(f"model file not found: {model_path}")
    if not ore_cli.is_file():
        raise SystemExit(f"ore-cli binary not found: {ore_cli}")

    profiles_to_run = ["off", "on"] if profile == "both" else [profile]
    resolved_enroll = enroll_wav
    if "on" in profiles_to_run:
        if resolved_enroll is None:
            candidate = place_dir / "enroll-01.wav"
            if candidate.is_file():
                resolved_enroll = candidate
        if resolved_enroll is None or not resolved_enroll.is_file():
            raise SystemExit("profile=on/both requires --enroll WAV (or enroll-01.wav in place dir)")
        if speaker_weights is None or not speaker_weights.is_file():
            raise SystemExit("profile=on/both requires --speaker-weights PATH")

    private_out_dir = place_dir / "out"
    private_out_dir.mkdir(parents=True, exist_ok=True)

    profile_summaries: dict[str, Any] = {}
    for prof in profiles_to_run:
        use_enroll = resolved_enroll if prof == "on" else None
        use_spk = speaker_weights if prof == "on" else None
        scored_records: list[dict[str, Any]] = []
        private_lines: list[str] = []

        for row in rows:
            # Never score the exact enrollment file against itself when evaluating profile=on.
            wav_path = Path(row["wav_path"])
            if prof == "on" and use_enroll is not None and wav_path.resolve() == use_enroll.resolve():
                continue
            hyp, wall_ms = run_ore_take(
                ore_cli,
                model_path,
                wav_path,
                threads,
                beam,
                enroll_wav=use_enroll,
                speaker_weights=use_spk,
            )
            scored_records.append(
                {
                    "id": row["id"],
                    "block": row.get("block", "solo_cafe"),
                    "language": row.get("language", "unknown"),
                    "is_pause": bool(row.get("is_pause", False)),
                    "seconds": float(row.get("seconds", 0.0)),
                    "reference": row.get("reference", ""),
                    "hypothesis": hyp,
                    "wall_ms": wall_ms,
                }
            )
            private_lines.append(
                json.dumps(
                    {
                        "id": row["id"],
                        "block": row.get("block", "solo_cafe"),
                        "profile": prof,
                        "hypothesis": hyp,
                        "wall_ms": round(wall_ms, 2),
                    },
                    ensure_ascii=False,
                )
            )
        (private_out_dir / f"private_{prof}.jsonl").write_text(
            "\n".join(private_lines) + ("\n" if private_lines else ""),
            encoding="utf-8",
        )
        profile_summaries[prof] = summarize_profile(scored_records)

    model_sha = sha256_file(model_path)
    report: dict[str, Any] = {
        "schema": "openramble.places_cafe_bench.report.v1",
        "privacy_notice": "aggregate metrics only; private transcripts and audio are never exported",
        "place": place_dir.name,
        "model_name": model_path.stem,
        "model_sha256_prefix": model_sha[:12],
        "speaker_weights_sha256_prefix": (
            sha256_file(speaker_weights)[:12] if speaker_weights and speaker_weights.is_file() else None
        ),
        "enroll_sha256_prefix": (
            sha256_file(resolved_enroll)[:12] if resolved_enroll and resolved_enroll.is_file() else None
        ),
        "threads": threads,
        "beam": beam,
        "profiles": profile_summaries,
    }

    if "off" in profile_summaries and "on" in profile_summaries:
        delta: dict[str, Any] = {}
        sp_off = profile_summaries["off"].get("speech_overall") or {}
        sp_on = profile_summaries["on"].get("speech_overall") or {}
        if sp_off and sp_on:
            delta["speech_wer_pp"] = round(sp_on["wer_pct"] - sp_off["wer_pct"], 2)
            delta["speech_blanks"] = sp_on["blanks"] - sp_off["blanks"]
        pa_off = profile_summaries["off"].get("pause_overall") or {}
        pa_on = profile_summaries["on"].get("pause_overall") or {}
        if pa_off and pa_on:
            delta["pause_wpm"] = round(pa_on["pause_wpm"] - pa_off["pause_wpm"], 2)
        report["delta_on_minus_off"] = delta

    if out_path is not None:
        out_path.parent.mkdir(parents=True, exist_ok=True)
        out_path.write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    return report


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="Private 30-minute real-cafe recording and evaluation harness for OpenRamble."
    )
    sub = parser.add_subparsers(dest="cmd", required=True)

    p_prompts = sub.add_parser("prompts", help="Write the 6-block 30-minute cafe prompt deck")
    p_prompts.add_argument("--out", default=str(DEFAULT_ROOT / "prompts.json"))

    p_rec = sub.add_parser("record", help="Record takes into a private place directory")
    p_rec.add_argument("--place", required=True, help="Short place name (e.g. blue-bottle)")
    p_rec.add_argument("--root", default=str(DEFAULT_ROOT))
    p_rec.add_argument("--block", choices=BLOCKS, default=None)
    p_rec.add_argument("--language", choices=("en", "ru", "mixed", "none"), default=None)
    p_rec.add_argument("--count", type=int, default=0)
    p_rec.add_argument("--device", default="default")
    p_rec.add_argument("--dry-run", nargs="+", default=None, help="Existing WAV files instead of mic")
    p_rec.add_argument("--non-interactive", action="store_true", help="Batch-save --dry-run takes without prompts")

    p_score = sub.add_parser("score", help="Run ore-cli off/on/both and emit aggregate-only metrics")
    p_score.add_argument("--dir", required=True, help="Recorded place directory")
    p_score.add_argument("--model", required=True, help="Path to .gguf model")
    p_score.add_argument("--ore-cli", required=True, help="Path to native ore-cli binary")
    p_score.add_argument("--speaker-weights", default=None, help="Path to WeSpeaker weight.bin")
    p_score.add_argument("--enroll", default=None, help="Enrollment WAV (defaults to <dir>/enroll-01.wav)")
    p_score.add_argument("--profile", choices=("off", "on", "both"), default="both")
    p_score.add_argument("--threads", type=int, default=4)
    p_score.add_argument("--beam", type=int, default=4)
    p_score.add_argument("--out", default=None, help="Write aggregate-only JSON report here")
    return parser


def main(argv: list[str] | None = None) -> int:
    args = build_parser().parse_args(argv)
    if args.cmd == "prompts":
        out = Path(args.out).expanduser()
        deck = write_prompts(out)
        print(f"wrote {deck['count']} prompts across {len(deck['blocks'])} blocks to {out}")
        return 0
    if args.cmd == "record":
        return cmd_record(args)
    if args.cmd == "score":
        report = score_place(
            place_dir=Path(args.dir).expanduser(),
            model_path=Path(args.model).expanduser(),
            ore_cli=Path(args.ore_cli).expanduser(),
            profile=args.profile,
            threads=args.threads,
            beam=args.beam,
            enroll_wav=Path(args.enroll).expanduser() if args.enroll else None,
            speaker_weights=Path(args.speaker_weights).expanduser() if args.speaker_weights else None,
            out_path=Path(args.out).expanduser() if args.out else None,
        )
        print(format_aggregate_table(report), end="")
        return 0
    return 1


if __name__ == "__main__":
    raise SystemExit(main())
