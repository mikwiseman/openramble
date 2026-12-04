#!/usr/bin/env python3
"""Label Hebrew clips with ivrit.ai's Whisper, checked against the Hebrew Parakeet the app ships.

    $WHISPER_PY label/label_he.py whisper  --manifest clips.jsonl --out DIR [--workers 4]   the teacher, GPU
    $TRAIN_PY   label/label_he.py parakeet --manifest clips.jsonl --out DIR [--backend auto] the second opinion
    $TRAIN_PY   label/label_he.py agree    --manifest clips.jsonl --out DIR [--teacher FILE] [--max-cer 0.20]
    $WHISPER_PY label/label_he.py all      --manifest clips.jsonl --out DIR                  the three in order

The manifest is the project's (data/manifest.py: `audio`, and `offset` and `duration` for a
piece of a file), or any JSON list or JSON lines of clips with `path`; teachers.py says how
rows without an id are named. $WHISPER_PY is the Python of the environment setup.sh --labels
makes ($TRAIN_ROOT/whisper-env/bin/python): faster-whisper, CUDA's libraries, rapidfuzz,
soundfile and scipy. `all` needs it; `parakeet` and `agree` also run in the pilot's.

  whisper   ivrit-ai/whisper-large-v3-turbo-ct2 at a pinned revision (teachers.py), through
            faster-whisper on the card, float16, Hebrew forced, beam 5, no timestamps, nothing
            carried from one clip to the next. --workers clips run at once (faster-whisper's
            num_workers). Writes DIR/whisper.jsonl.
  parakeet  parakeet-tdt-0.6b-v3-he-Q8_0.gguf through the fork's transcribe-cli, --chunk clips
            per process. Writes DIR/parakeet.jsonl.
  agree     keeps a clip when Parakeet's text differs from Whisper's by at most --max-cer in
            character error rate (edits over the characters of Whisper's text, both normalized:
            no niqqud, no punctuation, quotes inside a word removed, lower case, single
            spaces). 0.20 is the rule dm15's Hebrew Parakeet used. The label is Whisper's text
            as written. Writes DIR/train.jsonl (rows of the project's manifest, as merge_ru.py
            writes them, with the clip's cer), DIR/dropped.jsonl, DIR/summary.json.
            --teacher reads Whisper's texts from another file of {id, text} lines.

whisper and parakeet skip clips already in their files, so a stopped run starts again where
it was, and DIR/summary.json keeps one entry per run of each; agree is recomputed in full
each time (it takes seconds). Every row of a teacher's file is {"id", "text"}, plus "error"
when that clip failed.
"""
from __future__ import annotations

import argparse
import importlib.util
import json
import os
import re
import shutil
import sys
import time
import unicodedata
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

import teachers


def cuda_libraries_on_path() -> None:
    """faster-whisper's CTranslate2 finds cuBLAS and cuDNN through LD_LIBRARY_PATH, which only
    counts when a process starts: put the pip packages' folders on it and start again."""
    folders = []
    for name in ("nvidia.cublas", "nvidia.cudnn"):
        try:
            spec = importlib.util.find_spec(name)
        except ModuleNotFoundError:   # no pip CUDA libraries here: the system's must do
            continue
        if spec and spec.submodule_search_locations:
            folders += [str(Path(location) / "lib") for location in spec.submodule_search_locations]
    current = [part for part in os.environ.get("LD_LIBRARY_PATH", "").split(":") if part]
    if folders and not all(folder in current for folder in folders):
        os.environ["LD_LIBRARY_PATH"] = ":".join(folders + current)
        os.execv(sys.executable, [sys.executable, *sys.argv])


def clip_wave(clip: dict, decode):
    """The clip's own samples at 16 kHz, mono. Only its piece of the file is read (data/audio.py
    seeks to it), because a Knesset clip is 30 seconds of a recording that runs for hours. A file
    soundfile cannot read is decoded whole with `decode` (faster-whisper's decode_audio) and cut."""
    import soundfile

    sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
    from data.audio import read_clip

    offset = float(clip.get("offset") or 0.0)
    samples = int(round(float(clip["duration"]) * 16000)) if clip.get("duration") else None
    try:
        return read_clip(clip["path"], offset, samples)
    except soundfile.LibsndfileError:
        wave = decode(clip["path"])
        start = int(round(offset * 16000))
        return wave[start: start + samples if samples is not None else None]


def run_whisper(clips: list[dict], out: Path, workers: int, chunk: int) -> dict:
    from faster_whisper import WhisperModel, decode_audio

    model_dir = teachers.whisper_dir()
    # WHISPER_DEVICE=cpu measures the teacher on a Mac (int8); the server uses the card in float16.
    device = os.environ.get("WHISPER_DEVICE", "cuda")
    model = WhisperModel(str(model_dir), device=device, compute_type="float16" if device == "cuda" else "int8",
                         num_workers=workers)

    def one(clip: dict) -> dict:
        try:
            segments, info = model.transcribe(clip_wave(clip, decode_audio), language="he", task="transcribe", beam_size=5,
                                              condition_on_previous_text=False, without_timestamps=True,
                                              vad_filter=False)
            segments = list(segments)
            return {"id": clip["id"], "text": " ".join(s.text.strip() for s in segments).strip(),
                    "duration": info.duration,
                    "compression_ratio": max((s.compression_ratio for s in segments), default=None),
                    "avg_logprob": min((s.avg_logprob for s in segments), default=None),
                    "no_speech_prob": max((s.no_speech_prob for s in segments), default=None)}
        except Exception as error:  # one unreadable clip must not stop the run
            return {"id": clip["id"], "text": "", "error": f"{type(error).__name__}: {str(error)[:300]}"}

    sink = out / "whisper.jsonl"
    audio = 0.0
    started = time.perf_counter()
    with ThreadPoolExecutor(workers) as pool:
        for start in range(0, len(clips), chunk):
            rows = list(pool.map(one, clips[start: start + chunk]))
            teachers.append_rows(sink, rows)
            audio += sum(row.get("duration") or 0.0 for row in rows)
            wall = time.perf_counter() - started
            print(f"whisper: {start + len(rows)}/{len(clips)} clips, {audio / wall:.0f}x real time", flush=True)
    wall = time.perf_counter() - started
    return {"model": str(model_dir), "clips": len(clips), "audio_hours": audio / 3600, "wall_seconds": wall,
            "audio_hours_per_hour": audio / wall if wall else None, "workers": workers}


def run_parakeet(clips: list[dict], out: Path, model: Path, backend: str, chunk: int, batch_size: int) -> dict:
    sink = out / "parakeet.jsonl"
    audio = 0.0
    started = time.perf_counter()
    queue = clips
    done = 0
    while queue:
        part, queue = queue[:chunk], queue[chunk:]
        files = teachers.cli_paths(part, out / ".wav")
        replies = teachers.run_cli(model, list(dict.fromkeys(files[c["id"]] for c in part)), out / ".parakeet.list",
                                   backend, batch_size)
        shutil.rmtree(out / ".wav", ignore_errors=True)
        rows, again = [], []
        for clip in part:
            reply = replies.get(files[clip["id"]])
            if reply is None:
                again.append(clip)
                continue
            rows.append({"id": clip["id"], "text": reply.get("text", "")} | ({"error": reply["error"]} if reply.get("error") else {}))
            audio += teachers.seconds_of(clip) or 0.0
        teachers.append_rows(sink, rows)
        done += len(rows)
        queue = again + queue
        wall = time.perf_counter() - started
        print(f"parakeet: {done}/{len(clips)} clips, {audio / wall:.0f}x real time", flush=True)
    wall = time.perf_counter() - started
    return {"model": str(model), "backend": backend, "clips": len(clips), "audio_hours": audio / 3600,
            "wall_seconds": wall, "audio_hours_per_hour": audio / wall if wall else None}


def normalize(text: str) -> str:
    """For comparing two Hebrew texts: no niqqud or cantillation, no quote inside a word
    (צה"ל, צה״ל and צהל are one word), no other punctuation, lower case, single spaces."""
    text = unicodedata.normalize("NFKC", text)
    text = "".join(c for c in text if unicodedata.category(c) != "Mn")
    text = re.sub(r"(?<=\w)[\"'׳״’](?=\w)", "", text)
    text = re.sub(r"[^\w\s]|_", " ", text.lower())
    return " ".join(text.split())


def cer(reference: str, hypothesis: str) -> float:
    """Character error rate of `hypothesis` against `reference`, both normalized."""
    from rapidfuzz.distance import Levenshtein

    reference, hypothesis = normalize(reference), normalize(hypothesis)
    return Levenshtein.distance(reference, hypothesis) / max(1, len(reference))


def agree(clips: list[dict], out: Path, teacher_file: Path, max_cer: float) -> dict:
    whisper = teachers.read_rows(teacher_file, repair=False)
    parakeet = teachers.read_rows(out / "parakeet.jsonl", repair=False)
    kept, dropped, reasons, rates = [], [], {}, []
    for clip in clips:
        first, second = whisper.get(clip["id"]), parakeet.get(clip["id"])
        if first is None or second is None:
            reason, rate = "not labelled yet", None
        elif first.get("error") or second.get("error"):
            reason, rate = "error", None
        elif not normalize(first["text"]):
            reason, rate = "empty", None
        else:
            rate = cer(first["text"], second["text"])
            rates.append(rate)
            reason = None if rate <= max_cer else "differ"
        if reason:
            reasons[reason] = reasons.get(reason, 0) + 1
            dropped.append({"id": clip["id"], "path": clip["path"], "reason": reason, "cer": rate,
                            "whisper": (first or {}).get("text"), "parakeet": (second or {}).get("text")})
            continue
        kept.append(teachers.training_row(clip, first["text"].strip(), "he", "ivrit-ai/whisper-large-v3-turbo", cer=rate))
    for name, items in (("train.jsonl", kept), ("dropped.jsonl", dropped)):
        (out / name).write_text("".join(json.dumps(item, ensure_ascii=False) + "\n" for item in items))
    rates.sort()
    return {"clips": len(clips), "compared": len(rates), "kept": len(kept),
            "kept_share_of_compared": len(kept) / len(rates) if rates else None, "max_cer": max_cer,
            "kept_hours": sum(item["duration"] or 0.0 for item in kept) / 3600, "dropped": reasons,
            "cer_median": rates[len(rates) // 2] if rates else None,
            "cer_p90": rates[int(len(rates) * 0.9)] if rates else None, "teacher": str(teacher_file)}


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("step", choices=["whisper", "parakeet", "agree", "all"])
    parser.add_argument("--manifest", type=Path, required=True)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--limit", type=int, default=0, help="only the first N clips of the manifest")
    parser.add_argument("--workers", type=int, default=4, help="whisper: clips at once on the card")
    parser.add_argument("--chunk", type=int, default=2000, help="clips between writes (parakeet: per transcribe-cli process)")
    parser.add_argument("--backend", default="auto", help="parakeet: transcribe-cli --backend")
    parser.add_argument("--batch-size", type=int, default=0, help="parakeet: transcribe-cli --batch-size")
    parser.add_argument("--parakeet-model", type=Path, default=teachers.gguf_path("parakeet-he"))
    parser.add_argument("--teacher", type=Path, default=None, help="agree: Whisper's texts (default DIR/whisper.jsonl)")
    parser.add_argument("--max-cer", type=float, default=0.20)
    parser.add_argument("--dry-run", action="store_true", help="check the inputs and say what would run; write nothing")
    args = parser.parse_args()

    clips = teachers.read_manifest(args.manifest, args.limit)
    steps = ["whisper", "parakeet", "agree"] if args.step == "all" else [args.step]
    plan = {"manifest": str(args.manifest), "clips": len(clips), "steps": steps,
            "audio_files_missing": sum(not Path(c["path"]).exists() for c in clips)}
    for step, name in (("whisper", "whisper.jsonl"), ("parakeet", "parakeet.jsonl")):
        if step in steps:
            done = teachers.read_rows(args.out / name, repair=False)
            plan[f"{step}_to_label"] = sum(c["id"] not in done for c in clips)
    if "parakeet" in steps:
        plan["parakeet_model"] = {"path": str(args.parakeet_model), "present": args.parakeet_model.exists()}
        plan["cli"] = {"path": str(teachers.CLI), "present": teachers.CLI.exists()}
    if "whisper" in steps:
        plan["whisper_python_has_faster_whisper"] = importlib.util.find_spec("faster_whisper") is not None
    if args.dry_run:
        print(json.dumps(plan, indent=1))
        return 0
    if plan["audio_files_missing"]:
        sys.exit(f"{plan['audio_files_missing']} audio files of the manifest are missing")
    if "whisper" in steps:
        cuda_libraries_on_path()      # may start this process again, before anything is written

    args.out.mkdir(parents=True, exist_ok=True)
    summary_path = args.out / "summary.json"
    summary = json.loads(summary_path.read_text()) if summary_path.exists() else {}
    for step in steps:
        if step == "agree":
            summary["agree"] = agree(clips, args.out, args.teacher or args.out / "whisper.jsonl", args.max_cer)
        else:
            done = teachers.read_rows(args.out / f"{step}.jsonl")
            pending = [c for c in clips if c["id"] not in done]
            if step == "whisper":
                result = run_whisper(pending, args.out, args.workers, args.chunk)
            else:
                result = run_parakeet(pending, args.out, args.parakeet_model, args.backend, args.chunk, args.batch_size)
            rows = teachers.read_rows(args.out / f"{step}.jsonl", repair=False)
            summary.setdefault(step, []).append({**result, "skipped_already_labelled": len(clips) - len(pending),
                                                 "rows_total": len(rows),
                                                 "errors_total": sum(bool(r.get("error")) for r in rows.values())})
        summary_path.write_text(json.dumps(summary, ensure_ascii=False, indent=1) + "\n")
    print(json.dumps(summary, ensure_ascii=False, indent=1))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
