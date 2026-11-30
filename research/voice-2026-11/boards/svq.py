#!/usr/bin/env python3
"""Layer 2 of the crowd test: Google's Simple Voice Questions (SVQ), recorded and public.

People read short questions into their own phones in four conditions: a quiet room (clean),
with a podcast, talk radio or a video playing on a second device (background_speech), with
music or television playing (media_noise), and as a passenger in a moving vehicle
(traffic_noise). English is five locales and 28,004 clips, Russian one locale and 11,912.
CC BY 4.0, test only. train/fetch pins the files (source `svq`).

    cd research/voice-2026-11/train && source env.sh
    $TRAIN_PY fetch/fetch.py get svq
    $TRAIN_PY ../boards/svq.py build [--sample 1500]
    uv run --quiet --with jiwer==4.0.0 --with whisper-normalizer==1.0.1 python ../boards/svq.py score \\
        ultra=~/.openramble/voice/boards/svq/out/ultra ... [--out ../boards/results/svq.json]

build   writes every clip as ~/.openramble/voice/boards/svq/audio/<locale>/<condition>/<id>.wav
        (the bytes in the parquet file, unchanged: 16 kHz, one channel, 16 bits) and inputs.json
        in the scorecard's format. A suite is one language in one condition, such as
        en_background_speech, and every clip also names its condition and locale. The reference
        is the set's `transcript_truth`; `prompt` is the question the person was shown, kept only
        where it differs. --sample N adds suites <language>_<condition>_sample of N clips chosen
        with a fixed seed.
score   takes <name>=<folder of <suite>.jsonl>, each line {"id", "text"}, and gives per suite:
        word errors with the scorecard's normalization, inserted and deleted words apart, and
        bad takes (more than 25% of the words wrong). For English it adds the numbers a vendor
        page can be compared with: the same transcripts scored with Whisper's English
        normalizer, which the Open ASR Leaderboard uses, against either reference, on the
        background-speech clips, on all four conditions, and on each locale.
"""
from __future__ import annotations

import argparse
import io
import json
import os
import random
import sys
import wave
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = Path.home() / ".openramble/voice/boards/svq"
DATA_ROOT = Path(os.environ.get("DATA_ROOT", Path(os.environ.get(
    "TRAIN_ROOT", Path.home() / ".openramble/voice/train")) / "data"))
LOCALES = {"en": ("en_au", "en_gb", "en_in", "en_ph", "en_us"), "ru": ("ru_ru",)}
CONDITIONS = ("clean", "background_speech", "media_noise", "traffic_noise")
SEED = 20261130
BAD_TAKE = 0.25


def build(sample: int) -> None:
    import pyarrow.parquet as pq

    out: dict[str, list[dict]] = {}
    for language, locales in LOCALES.items():
        for condition in CONDITIONS:
            rows = out.setdefault(f"{language}_{condition}", [])
            for locale in locales:
                source = DATA_ROOT / "svq" / "2.0.0" / f"utts_{locale}_{condition}.parquet"
                folder = ROOT / "audio" / locale / condition
                folder.mkdir(parents=True, exist_ok=True)
                columns = ["utt_id", "waveform", "locale", "speaker_id", "environment", "text", "transcript_truth"]
                for batch in pq.ParquetFile(source).iter_batches(batch_size=256, columns=columns):
                    for row in batch.to_pylist():
                        if row["environment"] != condition or row["locale"] != locale:
                            raise SystemExit(f"{source.name}: {row['utt_id']} is {row['locale']} {row['environment']}")
                        audio = row["waveform"]["bytes"]
                        with wave.open(io.BytesIO(audio)) as handle:
                            if (handle.getframerate(), handle.getnchannels(), handle.getsampwidth()) != (16000, 1, 2):
                                raise SystemExit(f"{row['utt_id']}: not 16 kHz, one channel, 16 bits")
                            seconds = handle.getnframes() / 16000
                        path = folder / f"{row['utt_id']}.wav"
                        if not path.exists() or path.stat().st_size != len(audio):
                            path.write_bytes(audio)
                        clip = {"id": row["utt_id"], "language": language, "path": str(path),
                                "reference": row["transcript_truth"], "condition": condition, "locale": locale,
                                "speaker": row["speaker_id"], "seconds": round(seconds, 3)}
                        if row["text"] != row["transcript_truth"]:
                            clip["prompt"] = row["text"]
                        rows.append(clip)
            print(f"{language}_{condition}: {len(rows)} clips, {sum(r['seconds'] for r in rows) / 3600:.2f} hours", flush=True)
    if sample:
        for name in list(out):
            rows = out[name]
            chosen = set(random.Random(f"{SEED}-{name}").sample(range(len(rows)), min(sample, len(rows))))
            out[f"{name}_sample"] = [row for index, row in enumerate(rows) if index in chosen]
    (ROOT / "inputs.json").write_text(json.dumps(out, ensure_ascii=False, indent=1) + "\n")
    print(f"wrote {ROOT / 'inputs.json'}")


def texts_of(path: Path) -> dict[str, str]:
    return {json.loads(line)["id"]: json.loads(line).get("text", "")
            for line in path.read_text().splitlines() if line.strip()}


def counted(normalize, pairs: list[tuple[str, str]]) -> dict | None:
    """Word errors over (reference, hypothesis) pairs under one normalization, pooled over the
    clips. A clip whose reference is empty after normalization is left out, as the leaderboard does."""
    import jiwer

    kept = [(normalize(ref), normalize(hyp)) for ref, hyp in pairs]
    kept = [(ref, hyp) for ref, hyp in kept if ref]
    if not kept:
        return None
    done = jiwer.process_words([ref for ref, _ in kept], [hyp for _, hyp in kept])
    words = done.hits + done.substitutions + done.deletions
    per_clip = [jiwer.wer(ref, hyp or "-") for ref, hyp in kept]
    return {"clips": len(kept), "reference_words": words, "wer": round(done.wer, 4),
            "inserted": round(done.insertions / words, 4), "deleted": round(done.deletions / words, 4),
            "bad_takes": round(sum(w > BAD_TAKE for w in per_clip) / len(kept), 3)}


def comparison(card, whisper_english, english: dict, sample: list | None = None) -> dict:
    """English word errors the way a vendor page may have counted them: either normalization,
    either reference, and the background-speech clips, each of their locales, or all four
    conditions. A condition measured on a sample counts with the weight of its whole size.
    `sample` is the model's text on the background-speech sample, the clips every model has."""
    import jiwer

    def errors(normalize, pairs) -> tuple[float, float]:
        kept = [(normalize(ref), normalize(hyp)) for ref, hyp in pairs]
        kept = [(ref, hyp) for ref, hyp in kept if ref]
        done = jiwer.process_words([ref for ref, _ in kept], [hyp for _, hyp in kept])
        return done.substitutions + done.deletions + done.insertions, done.hits + done.substitutions + done.deletions

    groups = {"background_speech": lambda r: r["condition"] == "background_speech"}
    if len(english) == len(CONDITIONS):
        groups["all_four_conditions"] = lambda r: True
    groups.update({f"background_speech_{locale}": (lambda r, locale=locale: r["condition"] == "background_speech"
                                                   and r["locale"] == locale) for locale in LOCALES["en"]})
    normalizers = {"scorecard": card.norm, **({"whisper_english": whisper_english} if whisper_english else {})}
    out: dict = {}
    measured = {group: english for group in groups}
    if sample:
        groups["background_speech_sample"] = lambda r: True
        measured["background_speech_sample"] = {"background_speech": (sample, 1.0)}
    for group, belongs in groups.items():
        for label, normalize in normalizers.items():
            for reference in ("transcript_truth", "prompt"):
                wrong = words = clips = 0.0
                for condition, (rows, weight) in measured[group].items():
                    pairs = [(r["reference"] if reference == "transcript_truth" else r.get("prompt", r["reference"]), text)
                             for r, text in rows if belongs(r)]
                    if pairs:
                        e, w = errors(normalize, pairs)
                        wrong, words, clips = wrong + weight * e, words + weight * w, clips + len(pairs)
                if words:
                    out.setdefault(group, {})[f"{label}, {reference}"] = {"clips_measured": int(clips),
                                                                         "wer": round(wrong / words, 4)}
    return out


def score(specs: list[str], out: Path | None) -> int:
    sys.path.insert(0, str(HERE.parent / "train"))
    from score import scorecard

    card = scorecard()
    try:
        from whisper_normalizer.english import EnglishTextNormalizer
        whisper_english = EnglishTextNormalizer()
    except ImportError:
        whisper_english = None
        print("whisper-normalizer is not installed, so the leaderboard's normalization is left out", file=sys.stderr)
    inputs = json.loads((ROOT / "inputs.json").read_text())
    result: dict = {}
    for spec in specs:
        name, _, folder = spec.partition("=")
        folder = Path(folder).expanduser()
        entry: dict = {}
        english: dict[str, tuple[list, float]] = {}   # condition: (its clips with their text, clips each stands for)
        sample = None
        for suite, rows in inputs.items():
            if not (folder / f"{suite}.jsonl").exists():
                continue
            texts = texts_of(folder / f"{suite}.jsonl")
            clips = [r for r in rows if r["id"] in texts]
            row = counted(card.norm, [(r["reference"], texts[r["id"]]) for r in clips])
            if row:
                row["of_clips"] = len(inputs[suite.removesuffix("_sample")])
                entry[suite] = row
            if suite == "en_background_speech_sample":
                sample = [(r, texts[r["id"]]) for r in clips]
            condition = suite.removeprefix("en_").removesuffix("_sample")
            if suite.startswith("en_") and clips and (not suite.endswith("_sample") or condition not in english):
                english[condition] = ([(r, texts[r["id"]]) for r in clips], len(inputs[f"en_{condition}"]) / len(clips))
        if english:
            entry["english_for_comparison"] = comparison(card, whisper_english, english, sample)
        result[name] = entry
    if out:
        out.write_text(json.dumps(result, ensure_ascii=False, indent=1) + "\n")
    for name, entry in result.items():
        print(f"== {name}")
        for suite, row in entry.items():
            if suite == "english_for_comparison":
                for group, variants in row.items():
                    measured = next(iter(variants.values()))["clips_measured"]
                    print(f"  {group} ({measured} clips): " + "; ".join(f"{k} {v['wer'] * 100:.2f}%" for k, v in variants.items()))
            else:
                print(f"  {suite:28s} {row['clips']:>6} of {row['of_clips']:<6} wer {row['wer'] * 100:6.2f}%  "
                      f"inserted {row['inserted'] * 100:5.2f}%  deleted {row['deleted'] * 100:5.2f}%  "
                      f"bad takes {row['bad_takes'] * 100:5.1f}%")
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(dest="command", required=True)
    b = commands.add_parser("build", help="unpack the clips and write inputs.json")
    b.add_argument("--sample", type=int, default=0, help="also write <suite>_sample with this many clips each")
    s = commands.add_parser("score", help="word errors per model, language and condition")
    s.add_argument("models", nargs="+", help="<name>=<folder of <suite>.jsonl files>")
    s.add_argument("--out", type=Path)
    args = parser.parse_args()
    if args.command == "build":
        build(args.sample)
        return 0
    return score(args.models, args.out)


if __name__ == "__main__":
    raise SystemExit(main())
