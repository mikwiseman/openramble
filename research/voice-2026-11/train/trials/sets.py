#!/usr/bin/env python3
"""The test sets the trials add, built once on this Mac from public FLEURS audio and sent to the
server with server/send_sets.py, so both machines measure the same clips.

    $TRAIN_PY trials/sets.py [step9] [cut] [pieces] [crowd] [nospeech] [fleurs_gate]   (all six when none is named)

Everything lands in $TRAIN_ROOT/trials/sets/: one JSON list per set, in the form recognize.py
reads (id, path, reference, language), plus what measure.py needs, and the audio of each clip.

  step9, step9_levels   T4. The pilot's joined clips in $TRAIN_ROOT/out/step9 (step9_mixed.py: 40
                        pairs of a Russian and an English FLEURS utterance at three silences, 120
                        clips at their recorded levels; step9_levels.py: the 40 at one level). The
                        reference is both utterances in order; `parts` holds each with its language,
                        for step9_score.py's `kept`.
  cut                   T5. The scorecard's 200 frozen FLEURS clips, each cut once by data/compose.py's
                        cut() (at the start, the end or both, at word boundaries from Ultra's own
                        word times, data/word_times.py) with a fixed seed. The reference is the words
                        inside the cut; cut_start and cut_end say which ends were cut.
  pieces20, pieces130   T5. The scorecard's three Russian long takes (33, 72 and 120 s) and its
                        Russian hour, cut by the planner the app and the server ship (apps/cli/src/
                        plan.rs, ported below with the gate off) at a 20 s cap, as the app does, and
                        at a 130 s cap, where every take stays whole. The pieces of a file are
                        recognized one by one and joined in order; the first piece of each file
                        carries the file's reference. These are the inputs of the "20 s pieces"
                        measure in notes/our-research.md (HYPOTHESES.md H16f), all public composites.

  crowd                 T1. The crowd test: the scorecard's 200 frozen FLEURS clips with other people
                        talking, eleven conditions of 200 clips. boards/crowd_conditions.py builds it
                        into ~/.openramble/voice/boards/crowd, in the form recognize.py reads, with each
                        clip's background texts and length, which boards/crowd_score.py's measures need.
                        Here it is built when a condition is missing, and every clip is checked to be
                        on disk. The background talkers are FLEURS clips outside the frozen 200.

  fleurs_gate           Every trial's clean guard. The scorecard's full FLEURS in English and Russian without any
                        reading of a sentence of the 200 frozen clips: 1,029 clips, the ones the crowd gate is
                        made from. A list, and no audio of its own.

  nospeech              Every trial, for the guard "nothing gets worse". 35 clips with no speech, made here
                        with a fixed seed: digital silence, room tone (low noise with mains hum) and pink
                        noise, the last two at -60, -40 and -20 dBFS, each kind and level 5, 10, 20, 30 and
                        40 seconds long. The right text is none, so the measure is words a minute.

Nothing private is read: the scorecard's langbug suite and ~/Library/Application Support/OpenRamble
are never opened.
"""
from __future__ import annotations

import argparse
import json
import math
import os
import sys
import time
from pathlib import Path

import numpy as np
import soundfile as sf

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))

TRAIN_ROOT = Path(os.environ.get("TRAIN_ROOT", Path.home() / ".openramble/voice/train"))
SCORECARD = Path(os.environ.get("SCORECARD_INPUTS", Path.home() / ".openramble/voice/scorecard-root/scorecard-inputs.json"))
OUT = TRAIN_ROOT / "trials" / "sets"
RATE = 16000
CUT_SEED = 20261126

# ----- the planner: apps/cli/src/plan.rs and decode.rs's Envelope, gate off -----

FRAMES_PER_SECOND = 50
FRAME = RATE // FRAMES_PER_SECOND            # 320 samples, 20 ms
SMOOTH = 5                                    # frames on each side when looking for the quietest point
MAX_SHIFT = FRAMES_PER_SECOND * 5 // 2        # 2.5 s
TARGET = 0.8
GAIN, A1, A2 = 0.9726139, -1.9444777, 0.945978   # Butterworth high-pass at 100 Hz, bilinear at 16 kHz


def envelope(wave: np.ndarray) -> np.ndarray:
    """The RMS of each 20 ms frame above 100 Hz; the last frame may be shorter."""
    from scipy.signal import lfilter

    high = lfilter([GAIN, -2 * GAIN, GAIN], [1.0, A1, A2], wave.astype(np.float64))
    frames = math.ceil(len(high) / FRAME)
    squares = np.square(high)
    sums = np.add.reduceat(squares, np.arange(0, frames * FRAME, FRAME)) if frames else np.zeros(0)
    counts = np.minimum(FRAME, len(high) - np.arange(frames) * FRAME)
    return np.sqrt(sums / counts).astype(np.float32)


def plan_frames(env: np.ndarray, start: int, end: int, cap_s: float) -> list[tuple[int, int]]:
    """plan(envelope, start..end, cap_s, gate=false): pieces of at most cap_s, cut at pauses."""
    start, end = min(start, len(env)), min(end, len(env))
    if start >= end:
        return []
    cap = max(1, int(cap_s * FRAMES_PER_SECOND))
    length = end - start
    if length <= cap:
        return [(start, end)]
    n = math.ceil(length / (TARGET * cap))
    longest_even = -(-length // n)
    reach = min(MAX_SHIFT, max(0, cap - longest_even) // 2)

    def loudness(frame: int) -> float:
        return float(np.sum(env[max(frame - SMOOTH, start) : min(frame + SMOOTH + 1, end)], dtype=np.float32))

    pieces, at_start = [], start
    for k in range(1, n):
        even = start + k * length // n
        low, high = max(even - reach, at_start + 1), min(even + reach, end - 1)
        candidates = range(low, high + 1)
        at = min(candidates, key=lambda a: (loudness(a), abs(a - even), a)) if len(candidates) else even
        pieces.append((at_start, at))
        at_start = at
    pieces.append((at_start, end))
    return pieces


def pieces_in_samples(wave: np.ndarray, cap_s: float) -> list[tuple[int, int]]:
    """pieces_of_spans() for one span covering the whole file."""
    env = envelope(wave)
    out = []
    for a, b in plan_frames(env, 0, len(env), cap_s):
        first, last = a * FRAME, min(b * FRAME, len(wave))
        if first < last:
            out.append((first, last))
    return out


# ----- writing -----

def write_wav(path: Path, wave: np.ndarray) -> None:
    """16-bit PCM: the sources are 16-bit, so a slice read as float and written back is exact."""
    path.parent.mkdir(parents=True, exist_ok=True)
    pcm = np.clip(np.round(wave.astype(np.float64) * 32768.0), -32768, 32767).astype(np.int16)
    sf.write(str(path), pcm, RATE, subtype="PCM_16")


def write_set(name: str, rows: list[dict]) -> Path:
    path = OUT / f"{name}.json"
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(rows, ensure_ascii=False, indent=1) + "\n")
    seconds = sum(r.get("duration_seconds", 0) for r in rows)
    print(f"{name}: {len(rows)} clips, {seconds / 60:.1f} min -> {path}", flush=True)
    return path


def scorecard(suite: str) -> list[dict]:
    if suite == "langbug":
        raise ValueError("the private suite is never read")
    return json.loads(SCORECARD.read_text())[suite]


# ----- step9 -----

def build_step9() -> dict:
    folder = TRAIN_ROOT / "out" / "step9"
    references = {c["id"]: c["reference"] for c in scorecard("fleurs")}

    def row(clip, info):
        parts = [{"language": info[f"{slot}_language"], "id": info[slot], "reference": references[info[slot]]}
                 for slot in ("first", "second")]
        return {"id": clip["id"], "path": clip["path"], "language": "mixed",
                "reference": " ".join(p["reference"] for p in parts), "parts": parts, "order": info["order"],
                "silence_seconds": info["silence_seconds"], "duration_seconds": sf.info(clip["path"]).duration}

    mixed = json.loads((folder / "manifest.json").read_text())
    levels = {r["id"]: r for r in map(json.loads, (folder / "levels.jsonl").read_text().splitlines())}
    write_set("step9", [row(c, c) for c in mixed])
    write_set("step9_levels", [row(c, levels[c["id"]]) for c in json.loads((folder / "levels-manifest.json").read_text())])
    return {"step9": len(mixed), "step9_levels": len(levels)}


# ----- cut -----

def word_timed(rows: list[dict]) -> list[dict]:
    """data/word_times.py's loop, in this process (its command line also writes into train/results)."""
    import torch

    import ultra
    from data.audio import read_clip
    from data.word_times import decoded_words, greedy_timed, reference_times, snap_times

    ultra.setup_torch(0)
    ultra.quiet_nemo()
    model, _ = ultra.load_ultra()
    model.eval()
    for row in rows:
        wave = read_clip(row["audio"], row["offset"], int(round(row["duration"] * RATE)))
        feats, feat_len = ultra.features(model, [wave], "cpu")
        with torch.no_grad():
            encoded, encoded_len = ultra.encode(model, feats, feat_len, masking="kestrel")
        frames = encoded[0, : int(encoded_len[0])]
        tokens, starts, lengths = greedy_timed(model, frames)
        row["word_times"] = snap_times(wave, reference_times(row["text"], decoded_words(model, tokens, starts, lengths)))
    return rows


def build_cut() -> dict:
    from data.compose import cut, render

    started = time.perf_counter()
    timed = OUT / "cut-word-times.jsonl"           # Ultra's word times on the 200 clips, kept so a rerun skips them
    if timed.exists():
        rows = [json.loads(line) for line in timed.read_text().splitlines() if line.strip()]
    else:
        rows = [{"id": c["id"], "audio": c["path"], "offset": 0.0, "duration": float(c["duration_seconds"]),
                 "text": c["reference"], "language": c["language"], "source": f"fleurs-{c['language']}"}
                for c in sorted(scorecard("fleurs"), key=lambda c: c["id"])]
        rows = word_timed(rows)
        timed.write_text("".join(json.dumps(r, ensure_ascii=False) + "\n" for r in rows))
    rng = np.random.default_rng(CUT_SEED)
    out, skipped = [], 0
    for row in rows:
        item = cut(row, rng)
        if item is None:
            skipped += 1
            continue
        first, last = (int(x) for x in item.id.rsplit(":", 1)[1].split("-"))
        path = OUT / "cut" / f"{row['id']}.wav"
        write_wav(path, render(item))
        out.append({"id": f"cut-{row['id']}", "path": str(path), "language": row["language"], "reference": item.text,
                    "source_id": row["id"], "words": [first, last], "words_in_source": len(row["text"].split()),
                    "cut_start": first > 0, "cut_end": last < len(row["text"].split()),
                    "offset_seconds": round(item.parts[0]["offset"], 4), "duration_seconds": item.samples / RATE})
    write_set("cut", out)
    ends = {"start": sum(r["cut_start"] and not r["cut_end"] for r in out), "end": sum(r["cut_end"] and not r["cut_start"] for r in out),
            "both": sum(r["cut_start"] and r["cut_end"] for r in out)}
    return {"clips": len(out), "skipped_no_boundary": skipped, "ends": ends, "seed": CUT_SEED,
            "seconds": round(time.perf_counter() - started, 1)}


# ----- pieces -----

def build_pieces() -> dict:
    files = [c for c in scorecard("generated") if c.get("suite") == "takes" and c["language"] == "ru"]
    files += [c for c in scorecard("hour") if c["id"] == "ru-3540s"]
    report = {}
    for cap in (20, 130):
        rows = []
        for source in files:
            wave, rate = sf.read(source["path"], dtype="float32")
            assert rate == RATE and wave.ndim == 1, source["path"]
            spans = pieces_in_samples(wave, cap)
            for index, (a, b) in enumerate(spans):
                path = OUT / f"pieces{cap}" / f"{source['id']}-{index:03d}.wav"
                write_wav(path, wave[a:b])
                row = {"id": f"{source['id']}-{cap}-{index:03d}", "path": str(path), "language": "piece",
                       "reference": "", "file": source["id"], "file_language": source["language"], "index": index,
                       "pieces": len(spans), "start_seconds": a / RATE, "duration_seconds": (b - a) / RATE}
                if index == 0:
                    row["file_reference"] = source["reference"]
                rows.append(row)
            report.setdefault(source["id"], {})[f"pieces{cap}"] = len(spans)
        write_set(f"pieces{cap}", rows)
    return report


def part_of_recording(recording: str) -> str:
    """Which half a recording falls in, from its name alone: the gate part decides a trial, and the test part is read once."""
    import zlib

    return "gate" if zlib.crc32(recording.encode()) % 2 == 0 else "test"


def pieces_of_manifest(name: str, manifest: Path, cap: float = 20.0, part: str | None = None) -> Path:
    """A manifest of long recordings (ivrit.ai's test sets) cut by the planner at `cap`, as the app cuts
    a file, written as 16 kHz WAV pieces; scored as a pieces set, each recording's pieces joined in order.
    part: only the recordings of that half (part_of_recording), so a set has a gate part and a test part."""
    from data.audio import read_clip

    rows = [json.loads(line) for line in Path(manifest).read_text().splitlines() if line.strip()]
    rows = [row for row in rows if part is None or part_of_recording(row["id"]) == part]
    out = []
    for row in rows:
        wave = read_clip(row["audio"], row.get("offset", 0.0), int(round(row["duration"] * RATE)))
        spans = pieces_in_samples(wave, cap)
        for index, (a, b) in enumerate(spans):
            path = OUT / name / f"{row['id']}-{index:03d}.wav"
            write_wav(path, wave[a:b])
            piece = {"id": f"{row['id']}-{index:03d}", "path": str(path), "language": "piece", "reference": "",
                     "file": row["id"], "file_language": row["language"], "index": index, "pieces": len(spans),
                     "start_seconds": a / RATE, "duration_seconds": (b - a) / RATE}
            if index == 0:
                piece["file_reference"] = row["text"]
            out.append(piece)
    return write_set(name, out)


# ----- crowd -----

CROWD = Path.home() / ".openramble/voice/boards/crowd"
CROWD_CONDITIONS = ("far1_5", "cross5", "babble4_10", "babble4_5", "babble4_0", "babble8_5", "only_far1", "only_babble4",
                    "after15", "after10", "before15")


def build_crowd() -> dict:
    import subprocess

    inputs = CROWD / "inputs.json"
    have = json.loads(inputs.read_text()) if inputs.exists() else {}
    if any(name not in have for name in CROWD_CONDITIONS):
        boards = HERE.parent.parent / "boards"
        subprocess.run([sys.executable, str(boards / "crowd_conditions.py")], cwd=boards, check=True)
        have = json.loads(inputs.read_text())
    missing = [clip["path"] for name in CROWD_CONDITIONS for clip in have[name] if not Path(clip["path"]).exists()]
    if missing:
        raise SystemExit(f"the crowd test lists {len(missing)} clips that are not on disk, the first {missing[0]}: "
                         "run boards/crowd_conditions.py again")
    return {"inputs": str(inputs), "conditions": {name: len(have[name]) for name in CROWD_CONDITIONS},
            "hours": round(sum(clip["seconds"] for name in CROWD_CONDITIONS for clip in have[name]) / 3600, 2)}


# ----- fleurs_gate -----

def fleurs_gate_clips(frozen: list[dict], full: list[dict]) -> list[dict]:
    """Full FLEURS without every reading of a sentence that is among the frozen 200 clips: the clips the crowd gate
    is made from (boards/crowd_conditions.py leaves the same sentences out)."""
    sentences = {c["reference"] for c in frozen}
    return [c for c in full if c["reference"] not in sentences]


def build_fleurs_gate() -> dict:
    rows = fleurs_gate_clips(scorecard("fleurs"), scorecard("fleurs_full"))
    write_set("fleurs_gate", rows)
    return {"clips": len(rows), "languages": {language: sum(c["language"] == language for c in rows) for language in ("en", "ru")}}


# ----- nospeech -----

NOSPEECH_SEED = 20261201
NOSPEECH_SECONDS = (5, 10, 20, 30, 40)
NOSPEECH_LEVELS = (-60, -40, -20)


def quiet_clip(kind: str, dbfs: float | None, seconds: int, rng: np.random.Generator) -> np.ndarray:
    """A clip with nobody speaking. silence: zeros. pink: noise with power falling as 1/f. room: noise falling as 1/f^2
    above 20 Hz, with a 50 Hz hum and two overtones a tenth as strong. pink and room are scaled to `dbfs` RMS."""
    count = seconds * RATE
    if kind == "silence":
        return np.zeros(count, dtype=np.float32)
    spectrum = np.fft.rfft(rng.standard_normal(count))
    frequency = np.fft.rfftfreq(count, 1 / RATE)
    shape = np.zeros_like(frequency)
    shape[frequency >= 20] = frequency[frequency >= 20] ** (-0.5 if kind == "pink" else -1.0)
    wave = np.fft.irfft(spectrum * shape, count)
    if kind == "room":
        time_ = np.arange(count) / RATE
        hum = sum(np.sin(2 * np.pi * 50 * k * time_ + phase) / k for k, phase in zip((1, 2, 3), rng.uniform(0, 2 * np.pi, 3)))
        wave = wave / np.sqrt(np.mean(wave ** 2)) + 0.1 * hum / np.sqrt(np.mean(hum ** 2))
    return (wave / np.sqrt(np.mean(wave ** 2)) * 10 ** (dbfs / 20)).astype(np.float32)


def build_nospeech() -> dict:
    rng = np.random.default_rng(NOSPEECH_SEED)
    rows = []
    for kind, levels in (("silence", (None,)), ("room", NOSPEECH_LEVELS), ("pink", NOSPEECH_LEVELS)):
        for dbfs in levels:
            for seconds in NOSPEECH_SECONDS:
                name = f"nospeech-{kind}" + (f"{dbfs}" if dbfs is not None else "") + f"-{seconds}s"
                path = OUT / "nospeech" / f"{name}.wav"
                write_wav(path, quiet_clip(kind, dbfs, seconds, rng))
                rows.append({"id": name, "path": str(path), "language": "none", "reference": "", "kind": kind, "dbfs": dbfs,
                             "seconds": float(seconds), "duration_seconds": float(seconds)})
    write_set("nospeech", rows)
    return {"clips": len(rows), "minutes": round(sum(r["seconds"] for r in rows) / 60, 2), "seed": NOSPEECH_SEED,
            "kinds": {"silence": len(NOSPEECH_SECONDS), "room": 15, "pink": 15}}


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("which", nargs="*", choices=["step9", "cut", "pieces", "crowd", "nospeech", "fleurs_gate"])
    args = parser.parse_args()
    which = args.which or ["step9", "cut", "pieces", "crowd", "nospeech", "fleurs_gate"]
    record = OUT / "sets-summary.json"
    summary = json.loads(record.read_text()) if record.exists() else {}
    for name in which:
        summary[name] = {"step9": build_step9, "cut": build_cut, "pieces": build_pieces, "crowd": build_crowd,
                         "nospeech": build_nospeech, "fleurs_gate": build_fleurs_gate}[name]()
    record.parent.mkdir(parents=True, exist_ok=True)
    record.write_text(json.dumps(summary, indent=1) + "\n")
    print(json.dumps(summary, indent=1))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
