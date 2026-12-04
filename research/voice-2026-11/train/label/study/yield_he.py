#!/usr/bin/env python3
"""How many hours of Knesset audio the Hebrew label rule keeps, and what it drops.

    $TRAIN_PY label/study/yield_he.py --clips CLIPS.jsonl --labels DIR [--sessions FILE] [--uncovered DIR] [--note TEXT]

CLIPS.jsonl is the manifest data/build.py's knesset builder wrote (or a part of it), and DIR is
where label_he.py all put whisper.jsonl and parakeet.jsonl for those clips. There are no human
transcripts of this audio, so this measures the yield and not the label error
(study/label_quality.py measures that on clips that people transcribed).

The rule keeps a clip when the Hebrew Parakeet's text is within 0.20 character error rate of
ivrit.ai's Whisper's text (label_he.py agree). The same is given at 0.10 and 0.30.

  --sessions   a JSON object, one entry per session: date, alignment_quality, audio_seconds,
               segment_seconds (the set's own manifest.csv: segments_count times
               avg_segment_duration), clips and clip_seconds (the builder's clips of the whole
               session). With it the report gives the share of each session's audio that became
               clips, and the kept hours per hour of audio.
  --pinned     two numbers from the set's manifest.csv for the sessions fetch/lock.json pins: their
               hours of audio and their hours inside aligned segments. With them and --sessions
               the report estimates the kept hours of the whole download.
  --uncovered  a folder with clips.jsonl and labels/ for windows cut from the audio that no
               aligned segment covers. With it the report says how much of that audio the rule
               would keep.

Writes results/yield-he.json in the form of yield-ru.json and yield-en.json, and prints it.
No text of any clip is written.
"""
from __future__ import annotations

import argparse
import json
import re
import sys
from collections import Counter
from pathlib import Path

HERE = Path(__file__).resolve().parent
LABEL = HERE.parent
sys.path.insert(0, str(LABEL))

import teachers  # noqa: E402
from label_he import cer, normalize  # noqa: E402

BUCKETS = ((0, 5, "under 5 s"), (5, 15, "5 to 15 s"), (15, 1e9, "15 to 40 s"))
LIMITS = {"base": 0.20, "cer_0.10": 0.10, "cer_0.30": 0.30}


def bucket(seconds: float) -> str:
    return next(name for low, high, name in BUCKETS if low <= seconds < high)


def read(clips_file: Path, labels: Path) -> list[dict]:
    """Every clip with both models' texts and their character error rate (None for an empty label)."""
    whisper = teachers.read_rows(labels / "whisper.jsonl", repair=False)
    parakeet = teachers.read_rows(labels / "parakeet.jsonl", repair=False)
    out = []
    for clip in teachers.read_manifest(clips_file):
        first, second = whisper.get(clip["id"]), parakeet.get(clip["id"])
        if first is None or second is None:
            continue
        failed = bool(first.get("error") or second.get("error"))
        text, other = first.get("text", ""), second.get("text", "")
        rate = None if failed or not normalize(text) else cer(text, other)
        out.append({"id": clip["id"], "seconds": float(clip["duration"]), "whisper": text, "parakeet": other, "cer": rate,
                    "failed": failed})
    return out


def rule(clips: list[dict], limit: float) -> dict:
    total = sum(c["seconds"] for c in clips)
    by_length = {name: sum(c["seconds"] for c in clips if bucket(c["seconds"]) == name) for _, _, name in BUCKETS}
    kept = [c for c in clips if c["cer"] is not None and c["cer"] <= limit]
    letters = sum(len(normalize(c["whisper"])) for c in kept)
    return {"kept_hours": sum(c["seconds"] for c in kept) / 3600, "kept_share_of_hours": sum(c["seconds"] for c in kept) / total,
            "kept_share_by_length": {name: (sum(c["seconds"] for c in kept if bucket(c["seconds"]) == name) / seconds
                                            if seconds else None) for name, seconds in by_length.items()},
            "pieces": len(kept), "kept_share_of_clips": len(kept) / len(clips),
            "teacher_disagreement_on_kept": sum(c["cer"] * len(normalize(c["whisper"])) for c in kept) / letters if letters else None}


def dropped(clips: list[dict], limit: float) -> dict:
    """What the dropped clips look like, in counts. A clip can be in several lines."""
    out = Counter()
    gone = [c for c in clips if c["cer"] is None or c["cer"] > limit]
    for c in gone:
        first, second = normalize(c["whisper"]), normalize(c["parakeet"])
        if c["failed"]:
            out["a model failed on the clip"] += 1
            continue
        if not first:
            out["the teacher wrote nothing"] += 1
            continue
        out["the check model wrote nothing"] += not second
        out["a close miss, 0.20 to 0.30"] += c["cer"] <= 0.30
        out["far apart, over 0.50"] += c["cer"] > 0.50
        out["the teacher wrote over 1.5 times the check model's letters"] += bool(second) and len(first) > 1.5 * len(second)
        out["the check model wrote over 1.5 times the teacher's letters"] += len(second) > 1.5 * len(first)
        out["the teacher wrote a digit"] += bool(re.search(r"\d", c["whisper"]))
        out["the teacher wrote Latin letters"] += bool(re.search(r"[A-Za-z]", c["whisper"]))
        out["under 3 seconds"] += c["seconds"] < 3
        out["15 seconds or more"] += c["seconds"] >= 15
    seconds = sorted(c["seconds"] for c in gone)
    return {"clips": len(gone), "hours": sum(seconds) / 3600, "median_seconds": seconds[len(seconds) // 2] if seconds else None,
            "of_them": dict(sorted(out.items(), key=lambda item: -item[1]))}


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--clips", type=Path, required=True)
    parser.add_argument("--labels", type=Path, required=True)
    parser.add_argument("--sessions", type=Path)
    parser.add_argument("--uncovered", type=Path)
    parser.add_argument("--pinned", type=float, nargs=2, metavar=("AUDIO_HOURS", "SEGMENT_HOURS"))
    parser.add_argument("--note", default="")
    args = parser.parse_args()

    clips = read(args.clips, args.labels)
    total = sum(c["seconds"] for c in clips)
    rates = sorted(c["cer"] for c in clips if c["cer"] is not None)
    result = {"what": args.note, "clips": len(clips), "hours": total / 3600,
              "mean_teacher_cer": sum(rates) / len(rates) if rates else None,
              "median_teacher_cer": rates[len(rates) // 2] if rates else None,
              "hours_by_length": {name: sum(c["seconds"] for c in clips if bucket(c["seconds"]) == name) / 3600 for _, _, name in BUCKETS},
              "rules": {name: rule(clips, limit) for name, limit in LIMITS.items()},
              "dropped_by_the_rule": dropped(clips, LIMITS["base"])}
    summary = args.labels / "summary.json"
    if summary.exists():
        runs = json.loads(summary.read_text())
        result["speed"] = {step: {"times_real_time": sum(r["audio_hours"] for r in runs[step]) * 3600 / sum(r["wall_seconds"] for r in runs[step]),
                                  "clips": sum(r["clips"] for r in runs[step])} for step in ("whisper", "parakeet") if runs.get(step)}
    if args.sessions:
        sessions = {}
        for name, s in json.loads(args.sessions.read_text()).items():
            own = [c for c in clips if c["id"].split("-")[1] == name]
            kept = [c for c in own if c["cer"] is not None and c["cer"] <= LIMITS["base"]]
            share = s["clip_seconds"] / s["audio_seconds"]
            kept_share = sum(c["seconds"] for c in kept) / sum(c["seconds"] for c in own) if own else None
            sessions[name] = {"date": s["date"], "alignment_quality": s["alignment_quality"], "audio_minutes": s["audio_seconds"] / 60,
                              "share_of_audio_in_clips": share, "labelled_clips": len(own),
                              "labelled_minutes": sum(c["seconds"] for c in own) / 60, "kept_share_of_labelled_hours": kept_share,
                              "kept_hours_per_hour_of_audio": share * kept_share if kept_share is not None else None}
        result["sessions"] = sessions
        audio = sum(s["audio_seconds"] for s in json.loads(args.sessions.read_text()).values())
        in_clips = sum(s["clip_seconds"] for s in json.loads(args.sessions.read_text()).values())
        in_segments = sum(s.get("segment_seconds", 0.0) for s in json.loads(args.sessions.read_text()).values())
        result["all_sessions"] = {"audio_hours": audio / 3600, "share_of_audio_in_clips": in_clips / audio,
                                  "share_of_audio_in_aligned_segments": in_segments / audio,
                                  "clip_hours_per_segment_hour": in_clips / in_segments if in_segments else None}
        if args.pinned and in_segments:
            clip_hours = args.pinned[1] * in_clips / in_segments
            kept_hours = clip_hours * result["rules"]["base"]["kept_share_of_hours"]
            result["estimate_for_the_pinned_sessions"] = {
                "audio_hours": args.pinned[0], "hours_inside_aligned_segments": args.pinned[1], "clip_hours": clip_hours,
                "kept_hours": kept_hours, "kept_hours_per_hour_of_audio": kept_hours / args.pinned[0],
                "how": "segment hours from the set's manifest.csv, times the clip hours per segment hour of the sessions "
                       "measured here, times the kept share of the labelled hours"}
    if args.uncovered:
        windows = read(args.uncovered / "clips.jsonl", args.uncovered / "labels")
        seconds = sum(c["seconds"] for c in windows)
        result["audio_outside_aligned_segments"] = {
            "what": "the audio of the three short sessions that no aligned segment covers, cut into windows of at most 30 "
                    "seconds wherever they fall, and labelled the same way",
            "windows": len(windows), "hours": seconds / 3600, "rules": {name: rule(windows, limit) for name, limit in LIMITS.items()},
            "dropped_by_the_rule": dropped(windows, LIMITS["base"])}
    path = LABEL / "results" / "yield-he.json"
    path.write_text(json.dumps(result, ensure_ascii=False, indent=1) + "\n")
    print(json.dumps(result, ensure_ascii=False, indent=1))
    print(f"wrote {path}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
