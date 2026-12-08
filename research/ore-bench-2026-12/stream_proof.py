#!/usr/bin/env python3
"""Measure Step 4 live pause-segmented key-up latency vs whole-take on real multi-sentence takes.

Mirrors `ramble_core::segmenter::SpeechSegmenter` default parameters exactly:
  minimum_pause = 700 ms, minimum_segment = 15 s, minimum_submission = 2 s,
  relax_after = 30 s, relaxed_pause = 350 ms, speech_peak = 0.02, 20 ms frames.
"""
from __future__ import annotations

import argparse
import json
import subprocess
import sys
import wave
from pathlib import Path

import numpy as np


def read_wav(path: Path) -> np.ndarray:
    with wave.open(str(path), "rb") as wf:
        raw = wf.readframes(wf.getnframes())
    return np.frombuffer(raw, dtype="<i2").astype(np.float32) / 32768.0


def write_wav(path: Path, samples: np.ndarray, sr: int = 16000) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    pcm16 = np.clip(np.rint(samples * 32767.0), -32768, 32767).astype("<i2")
    with wave.open(str(path), "wb") as wf:
        wf.setnchannels(1)
        wf.setsampwidth(2)
        wf.setframerate(sr)
        wf.writeframes(pcm16.tobytes())


def segment_take(pcm: np.ndarray, sr: int = 16000) -> tuple[list[tuple[int, int]], tuple[int, int]]:
    """Exact port of SpeechSegmenter::observe + tail_start_after_segments."""
    min_pause = int(0.700 * sr)
    min_seg = int(15.0 * sr)
    min_sub = int(2.0 * sr)
    relax_after = int(30.0 * sr)
    relaxed_pause = int(0.350 * sr)
    speech_peak = 0.02
    frame = int(0.020 * sr)  # 20 ms = 320 samples

    pending = 0
    quiet = None
    heard = False
    seg_start = 0
    cuts: list[tuple[int, int]] = []

    n = len(pcm)
    pos = 0
    while pos < n:
        end = min(pos + frame, n)
        chunk = pcm[pos:end]
        count = end - pos
        peak = float(np.max(np.abs(chunk))) if count > 0 else 0.0
        pending += count
        if peak >= speech_peak:
            heard = True
            quiet = None
        elif heard:
            quiet = (quiet or 0) + count
            req = relaxed_pause if pending >= relax_after else min_pause
            if pending >= min_seg and quiet >= req:
                cut_rel = pending - quiet // 2
                if cut_rel >= min_sub:
                    cut_abs = seg_start + cut_rel
                    cuts.append((seg_start, cut_abs))
                    seg_start = cut_abs
                    pending -= cut_rel
                    quiet = None
                    heard = False
        pos = end

    # tail_start_after_segments: if tail < 2s, merge back with last segment
    if cuts and (n - cuts[-1][1]) < min_sub:
        tail_start = cuts[-1][0]
        committed = cuts[:-1]
    else:
        tail_start = cuts[-1][1] if cuts else 0
        committed = cuts
    return committed, (tail_start, n)


def run_runner(runner: Path, gguf: Path, wavs: list[Path], work: Path, tag: str, threads: int, kernels: str | None = None) -> list[dict]:
    manifest = work / f"{tag}.manifest.jsonl"
    lines = []
    if wavs:
        lines.append(json.dumps({"id": "__warmup__", "path": str(wavs[0])}))
    for p in wavs:
        lines.append(json.dumps({"id": p.stem, "path": str(p)}))
    manifest.write_text("\n".join(lines) + "\n", encoding="utf-8")
    out_jsonl = work / f"{tag}.jsonl"
    cmd = [str(runner), "--model", str(gguf), "--threads", str(threads)]
    if kernels:
        cmd += ["--kernels", kernels]
    cmd += [str(manifest), str(out_jsonl)]
    subprocess.run(cmd, check=True, capture_output=True, text=True)
    rows = []
    for line in out_jsonl.read_text(encoding="utf-8").splitlines():
        if line.strip():
            obj = json.loads(line)
            if obj.get("id") not in ("__load__", "__warmup__"):
                obj["total_ms"] = obj["wall_seconds"] * 1000.0
                rows.append(obj)
    return rows


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--runner", type=Path, required=True)
    ap.add_argument("--gguf", type=Path, required=True)
    ap.add_argument("--meta", type=Path, required=True)
    ap.add_argument("--wav-dir", type=Path, default=None)
    ap.add_argument("--work", type=Path, default=Path("/tmp/stream-proof"))
    ap.add_argument("--kernels", type=str, default=None)
    ap.add_argument("--threads", type=int, default=4)
    ap.add_argument("--normalize-peak", type=float, default=0.25)
    ap.add_argument("--out", type=Path, required=True)
    args = ap.parse_args()

    meta = json.loads(args.meta.read_text(encoding="utf-8"))
    args.work.mkdir(parents=True, exist_ok=True)
    gap = np.zeros(int(0.85 * 16000), dtype=np.float32)

    # Compose 10 realistic 22-35 s takes (3 sentences each separated by 0.85 s natural pauses)
    en = [r for r in meta if r["language"] == "en"]
    ru = [r for r in meta if r["language"] == "ru"]
    takes = []
    whole_wavs: list[Path] = []
    tail_wavs: list[Path] = []
    seg_wavs: list[Path] = []

    for idx in range(10):
        pool = en if idx < 5 else ru
        base_i = (idx % 5) * 3
        parts = pool[base_i : base_i + 3]
        pcms = []
        refs = []
        for p in parts:
            wp = (args.wav_dir / Path(p["path"]).name) if args.wav_dir else Path(p["path"])
            w = read_wav(wp)
            pk = float(np.max(np.abs(w))) if len(w) else 0.0
            if args.normalize_peak > 0.0 and pk > 1e-6:
                w = w * (args.normalize_peak / pk)
            pcms.append(w)
            pcms.append(gap)
            refs.append(p["reference"])
        full = np.concatenate(pcms[:-1])
        committed, tail = segment_take(full)
        wpath = args.work / f"take_{idx:02d}_whole.wav"
        tpath = args.work / f"take_{idx:02d}_tail.wav"
        write_wav(wpath, full)
        write_wav(tpath, full[tail[0] : tail[1]])
        whole_wavs.append(wpath)
        tail_wavs.append(tpath)
        spaths = []
        for si, (a, b) in enumerate(committed):
            sp = args.work / f"take_{idx:02d}_seg{si}.wav"
            write_wav(sp, full[a:b])
            spaths.append(sp)
            seg_wavs.append(sp)
        takes.append(
            {
                "id": f"take_{idx:02d}",
                "lang": "en" if idx < 5 else "ru",
                "whole_s": round(len(full) / 16000.0, 2),
                "tail_s": round((tail[1] - tail[0]) / 16000.0, 2),
                "committed_segs": len(committed),
                "ref": " ".join(refs),
                "whole_key": wpath.stem,
                "tail_key": tpath.stem,
                "seg_keys": [p.stem for p in spaths],
            }
        )

    whole_rows = {r["id"]: r for r in run_runner(args.runner, args.gguf, whole_wavs, args.work, "whole", args.threads, args.kernels)}
    tail_rows = {r["id"]: r for r in run_runner(args.runner, args.gguf, tail_wavs, args.work, "tail", args.threads, args.kernels)}
    seg_rows = {r["id"]: r for r in run_runner(args.runner, args.gguf, seg_wavs, args.work, "segs", args.threads, args.kernels)} if seg_wavs else {}

    whole_ms = []
    tail_ms = []
    per_take = []
    exact_words = 0
    for t in takes:
        wr = whole_rows[t["whole_key"]]
        tr = tail_rows[t["tail_key"]]
        stream_text = " ".join([seg_rows[k]["text"].strip() for k in t["seg_keys"]] + [tr["text"].strip()]).strip()
        w_text = wr["text"].strip()
        same = w_text.lower().split() == stream_text.lower().split()
        if same:
            exact_words += 1
        whole_ms.append(wr["total_ms"])
        tail_ms.append(tr["total_ms"])
        per_take.append(
            {
                "id": t["id"],
                "lang": t["lang"],
                "whole_s": t["whole_s"],
                "tail_s": t["tail_s"],
                "committed_segs": t["committed_segs"],
                "whole_keyup_ms": round(wr["total_ms"], 1),
                "stream_keyup_ms": round(tr["total_ms"], 1),
                "speedup_x": round(wr["total_ms"] / max(tr["total_ms"], 0.1), 2),
                "exact_word_match": same,
                "whole_words": len(w_text.split()),
                "stream_words": len(stream_text.split()),
            }
        )

    summary = {
        "n_takes": len(takes),
        "threads": args.threads,
        "gguf": args.gguf.name,
        "whole_s_median": round(float(np.median([t["whole_s"] for t in takes])), 2),
        "tail_s_median": round(float(np.median([t["tail_s"] for t in takes])), 2),
        "whole_keyup_p50_ms": round(float(np.median(whole_ms)), 1),
        "whole_keyup_p95_ms": round(float(np.percentile(whole_ms, 95)), 1),
        "stream_keyup_p50_ms": round(float(np.median(tail_ms)), 1),
        "stream_keyup_p95_ms": round(float(np.percentile(tail_ms, 95)), 1),
        "keyup_speedup_p50_x": round(float(np.median(whole_ms)) / max(float(np.median(tail_ms)), 0.1), 2),
        "exact_word_matches": f"{exact_words}/{len(takes)}",
        "total_whole_words": sum(x["whole_words"] for x in per_take),
        "total_stream_words": sum(x["stream_words"] for x in per_take),
        "takes": per_take,
    }
    args.out.parent.mkdir(parents=True, exist_ok=True)
    args.out.write_text(json.dumps(summary, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    print(json.dumps({k: v for k, v in summary.items() if k != "takes"}, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
