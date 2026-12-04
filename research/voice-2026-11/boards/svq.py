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
    python3 ../boards/svq.py split [--size 2000]
    uv run --quiet --with jiwer==4.0.0 --with numpy --with whisper-normalizer==1.0.1 python ../boards/svq.py score \\
        ultra=~/.openramble/voice/boards/svq/out/ultra ... [--out ../boards/results/svq.json]

build   writes every clip as ~/.openramble/voice/boards/svq/audio/<locale>/<condition>/<id>.wav
        (the bytes in the parquet file, unchanged: 16 kHz, one channel, 16 bits) and inputs.json
        in the scorecard's format. A suite is one language in one condition, such as
        en_background_speech, and every clip also names its condition and locale. The reference
        is the set's `transcript_truth`; `prompt` is the question the person was shown, kept only
        where it differs. --sample N adds suites <language>_<condition>_sample of N clips chosen
        with a fixed seed.
split   adds suites <language>_<condition>_test and <language>_<condition>_gate to inputs.json
        and changes nothing else in it. The split is by speaker: no person speaks in both a test
        suite and a gate suite, in any condition or language. Each condition has its own people,
        30 in English (33 in traffic, six per locale) and 12 in Russian, and each locale's people
        go half to each side by a fixed seed. A test suite is the part of the condition's sample
        that the test speakers said, about 750 clips, so every rival's transcripts of the sample
        cover it, and it carries the final claim. A gate suite decides the trials (EVAL.md, rule
        4). It holds clips of the gate speakers whose question is not in the test suite, at most
        --size of them, chosen by the same seed. The samples themselves stay in the file as they
        were. A margin on these suites is drawn by speaker, so with 15 or 6 speakers on a side it
        is wide, and more clips do not narrow it (notes/evaluation-practice.md, section 1).
score   takes <name>=<folder of <suite>.jsonl>, each line {"id", "text"}, and gives per suite:
        word errors with the scorecard's normalization, inserted and deleted words apart, and
        bad takes (more than 25% of the words wrong). For English it adds the numbers a vendor
        page can be compared with: the same transcripts scored with Whisper's English
        normalizer, which the Open ASR Leaderboard uses, against either reference, on the
        background-speech clips, on all four conditions, and on each locale. Every number has
        its margin (boards/margins.py), drawn by speaker, next to the count of speakers. Every
        model after the first has its gap to the first on the clips both have, with "shown"
        false when the gap is inside the noise. Gate and test suites are scored like any other
        and are left out of the English comparison, which stays on the samples.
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
GATE_SEED = 20261201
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


def split(size: int) -> None:
    path = ROOT / "inputs.json"
    inputs = json.loads(path.read_text())
    before = {name: json.dumps(rows, ensure_ascii=False) for name, rows in inputs.items()
              if not name.endswith(("_gate", "_test"))}

    def question(row: dict) -> str:
        return " ".join(row.get("prompt", row["reference"]).casefold().split())

    # One side per speaker. Within a locale of a condition the speakers are shuffled by the seed, and
    # each goes to the side that has fewer clips so far. A person who recorded twice keeps the first side.
    side: dict[str, str] = {}
    for language, locales in LOCALES.items():
        for condition in CONDITIONS:
            for locale in locales:
                clips: dict[str, int] = {}
                for row in inputs[f"{language}_{condition}"]:
                    if row["locale"] == locale:
                        clips[row["speaker"]] = clips.get(row["speaker"], 0) + 1
                speakers = sorted(clips)
                random.Random(f"{GATE_SEED}-{language}-{condition}-{locale}").shuffle(speakers)
                total = {"test": 0, "gate": 0}
                for speaker in sorted(speakers, key=lambda name: name not in side):
                    side.setdefault(speaker, "test" if total["test"] <= total["gate"] else "gate")
                    total[side[speaker]] += clips[speaker]
    for language in LOCALES:
        for condition in CONDITIONS:
            name = f"{language}_{condition}"
            test = [row for row in inputs[f"{name}_sample"] if side[row["speaker"]] == "test"]
            asked = {question(row) for row in test}
            rest = [row for row in inputs[name] if side[row["speaker"]] == "gate" and question(row) not in asked]
            chosen = set(random.Random(f"{GATE_SEED}-{name}").sample(range(len(rest)), min(size, len(rest))))
            inputs[f"{name}_test"] = test
            inputs[f"{name}_gate"] = [row for index, row in enumerate(rest) if index in chosen]
            for part in ("test", "gate"):
                rows = inputs[f"{name}_{part}"]
                print(f"{name}_{part}: {len(rows)} clips, {len({row['speaker'] for row in rows})} speakers, "
                      f"{sum(r['seconds'] for r in rows) / 3600:.2f} hours")
    people = {part: {row["speaker"] for name, rows in inputs.items() if name.endswith(f"_{part}") for row in rows}
              for part in ("test", "gate")}
    if people["test"] & people["gate"]:
        raise SystemExit("a speaker would be in both a test and a gate suite, so nothing was written")
    if before != {name: json.dumps(inputs[name], ensure_ascii=False) for name in before}:
        raise SystemExit("a suite that was there before would change, so nothing was written")
    scratch = path.with_suffix(".json.new")
    scratch.write_text(json.dumps(inputs, ensure_ascii=False, indent=1) + "\n")
    scratch.replace(path)
    print(f"{len(people['test'])} test speakers and {len(people['gate'])} gate speakers, none in both")
    print(f"wrote {path}")


def texts_of(path: Path) -> dict[str, str]:
    return {json.loads(line)["id"]: json.loads(line).get("text", "")
            for line in path.read_text().splitlines() if line.strip()}


def each_clip(normalize, rows: list[dict], texts: dict[str, str]) -> dict[str, tuple]:
    """Per clip id: (wrong words, reference words, inserted, deleted, speaker) under one normalization.
    A clip whose reference is empty after normalization is left out, as the leaderboard does."""
    import jiwer

    out = {}
    for row in rows:
        reference, text = normalize(row["reference"]), normalize(texts[row["id"]])
        if reference:
            done = jiwer.process_words(reference, text)
            out[row["id"]] = (done.substitutions + done.deletions + done.insertions,
                              done.hits + done.substitutions + done.deletions, done.insertions, done.deletions,
                              row["speaker"])
    return out


def counted(clips: dict[str, tuple]) -> dict | None:
    """Word errors pooled over the clips of each_clip. Every margin is drawn by speaker."""
    if not clips:
        return None
    wrong, words, inserted, deleted, speakers = (list(column) for column in zip(*clips.values()))
    bad = [w > BAD_TAKE * n for w, n in zip(wrong, words)]
    row = {"clips": len(clips), "speakers": len(set(speakers)), "reference_words": sum(words)}
    for name, top, bottom, digits in (("wer", wrong, words, 4), ("inserted", inserted, words, 4),
                                      ("deleted", deleted, words, 4), ("bad_takes", bad, [1] * len(bad), 3)):
        value, margin = margins.ratio(top, bottom, groups=speakers)
        row[name], row[f"{name}_margin"] = round(value, digits), [round(x, digits) for x in margin]
    return row


def against(first: dict, other: dict) -> dict | None:
    """The other model minus the first on the clips both have: positive means the other is worse."""
    ids = [i for i in first if i in other]
    if not ids:
        return None
    a, b = [first[i] for i in ids], [other[i] for i in ids]
    words, speakers = [x[1] for x in a], [x[4] for x in a]
    row = {"clips": len(ids), "speakers": len(set(speakers))}
    for name, column in (("wer", 0), ("inserted", 2)):
        found = margins.gap([x[column] for x in a], words, [x[column] for x in b], words, groups=speakers)
        row[f"{name}_gap"], row[f"{name}_gap_margin"] = round(found["gap"], 4), [round(x, 4) for x in found["margin"]]
        row[f"{name}_gap_shown"] = found["shown"]
    found = margins.gap([x[0] > BAD_TAKE * x[1] for x in a], [1] * len(ids),
                        [x[0] > BAD_TAKE * x[1] for x in b], [1] * len(ids), groups=speakers)
    row.update({"bad_takes_gap": round(found["gap"], 3), "bad_takes_gap_margin": [round(x, 3) for x in found["margin"]],
                "bad_takes_gap_shown": found["shown"]})
    return row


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
    global margins
    sys.path.insert(0, str(HERE.parent / "train"))
    sys.path.insert(0, str(HERE))
    from score import scorecard
    import margins

    card = scorecard()
    try:
        from whisper_normalizer.english import EnglishTextNormalizer
        whisper_english = EnglishTextNormalizer()
    except ImportError:
        whisper_english = None
        print("whisper-normalizer is not installed, so the leaderboard's normalization is left out", file=sys.stderr)
    inputs = json.loads((ROOT / "inputs.json").read_text())
    result: dict = {}
    first: dict[str, dict] = {}   # suite: the first model's clips, which every later model is compared with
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
            each = each_clip(card.norm, clips, texts)
            row = counted(each)
            if row:
                row["of_clips"] = len(inputs[suite.removesuffix("_sample").removesuffix("_gate").removesuffix("_test")])
                row["suite_clips"] = len(rows)   # more than `clips` when the model has not run the whole suite
                entry[suite] = row
                if spec == specs[0]:
                    first[suite] = each
                elif suite in first and (gap := against(first[suite], each)):
                    entry.setdefault(f"against_{specs[0].partition('=')[0]}", {})[suite] = gap
            if suite.endswith(("_gate", "_test")):
                continue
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
            if suite.startswith("against_"):
                for name, gap in row.items():
                    print(f"  {suite.replace('_', ' ')}, {name:28s} {gap['wer_gap'] * 100:+6.2f} points "
                          f"[{gap['wer_gap_margin'][0] * 100:+.2f}, {gap['wer_gap_margin'][1] * 100:+.2f}] "
                          f"{'shown' if gap['wer_gap_shown'] else 'inside the noise'}")
            elif suite == "english_for_comparison":
                for group, variants in row.items():
                    measured = next(iter(variants.values()))["clips_measured"]
                    print(f"  {group} ({measured} clips): " + "; ".join(f"{k} {v['wer'] * 100:.2f}%" for k, v in variants.items()))
            else:
                print(f"  {suite:28s} {row['clips']:>6} of {row['of_clips']:<6} {row['speakers']:>3} speakers  wer {row['wer'] * 100:6.2f}% "
                      f"[{row['wer_margin'][0] * 100:.2f}, {row['wer_margin'][1] * 100:.2f}]  "
                      f"inserted {row['inserted'] * 100:5.2f}%  deleted {row['deleted'] * 100:5.2f}%  "
                      f"bad takes {row['bad_takes'] * 100:5.1f}% "
                      f"[{row['bad_takes_margin'][0] * 100:.1f}, {row['bad_takes_margin'][1] * 100:.1f}]")
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(dest="command", required=True)
    b = commands.add_parser("build", help="unpack the clips and write inputs.json")
    b.add_argument("--sample", type=int, default=0, help="also write <suite>_sample with this many clips each")
    g = commands.add_parser("split", help="add <suite>_test and <suite>_gate, with no speaker in both")
    g.add_argument("--size", type=int, default=2000, help="at most this many clips per gate suite")
    s = commands.add_parser("score", help="word errors per model, language and condition")
    s.add_argument("models", nargs="+", help="<name>=<folder of <suite>.jsonl files>")
    s.add_argument("--out", type=Path)
    args = parser.parse_args()
    if args.command == "build":
        build(args.sample)
        return 0
    if args.command == "split":
        split(args.size)
        return 0
    return score(args.models, args.out)


if __name__ == "__main__":
    raise SystemExit(main())
