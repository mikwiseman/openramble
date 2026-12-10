#!/usr/bin/env python3
"""Measure live pause-segmented and Bet 5 speculative key-up latency vs whole-take.

Mirrors `ramble_core::segmenter::SpeechSegmenter` default parameters exactly:
  minimum_pause = 700 ms, minimum_segment = 15 s, minimum_submission = 2 s,
  relax_after = 30 s, relaxed_pause = 350 ms, speech_peak = 0.02,
  speculative_pause = 350 ms, speculative_trailing_pad = 400 ms, 20 ms frames.
"""
from __future__ import annotations

import argparse
import json
import re
import subprocess
import sys
import unicodedata
import wave
from pathlib import Path

import numpy as np

WORD_RE = re.compile(r"[^\W_]+")


def norm_words(text: str) -> list[str]:
    cleaned = " ".join(WORD_RE.findall(unicodedata.normalize("NFC", text).lower().replace("ё", "е")))
    return cleaned.split() if cleaned else []


def count_deleted_runs(ref: str, hyp: str, min_run: int = 3) -> int:
    """Count words lost in contiguous deletion runs of length >= min_run (matches board.py)."""
    r = norm_words(ref)
    h = norm_words(hyp)
    if not r:
        return 0
    # Myers / DP LCS alignment to match contiguous deletion runs without extra deps.
    n, m = len(r), len(h)
    dp = [[0] * (m + 1) for _ in range(n + 1)]
    for i in range(n - 1, -1, -1):
        ri = r[i]
        row = dp[i]
        nxt = dp[i + 1]
        for j in range(m - 1, -1, -1):
            if ri == h[j]:
                row[j] = nxt[j + 1] + 1
            else:
                a = nxt[j]
                b = row[j + 1]
                row[j] = a if a >= b else b
    matched_ref = [False] * n
    i = j = 0
    while i < n and j < m:
        if r[i] == h[j]:
            matched_ref[i] = True
            i += 1
            j += 1
        elif dp[i + 1][j] >= dp[i][j + 1]:
            i += 1
        else:
            j += 1
    lost = 0
    run = 0
    for ok in matched_ref:
        if not ok:
            run += 1
        else:
            if run >= min_run:
                lost += run
            run = 0
    if run >= min_run:
        lost += run
    return lost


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


def segment_take(
    pcm: np.ndarray, sr: int = 16000
) -> tuple[list[tuple[int, int]], tuple[int, int], dict | None]:
    """Exact port of SpeechSegmenter::observe_event + tail_start_after_segments.

    Returns (committed_segments_for_old_stream, old_tail_range, bet5_info) where
    bet5_info describes either:
      - {"kind": "speculative", "committed": [...], "slice": (sa, sb), "headroom_ms": ...}
      - {"kind": "silent_tail", "committed": [...], "headroom_ms": ...} (trailing pause promoted to commit)
      - None (fallback to full tail decode at key-up).
    """
    min_pause = int(0.700 * sr)
    min_seg = int(15.0 * sr)
    min_sub = int(2.0 * sr)
    relax_after = int(30.0 * sr)
    relaxed_pause = int(0.350 * sr)
    spec_pause = int(0.350 * sr)
    spec_pad = int(0.400 * sr)
    speech_peak = 0.02
    frame = int(0.020 * sr)  # 20 ms = 320 samples

    pending = 0
    quiet = None
    heard = False
    seg_start = 0
    spec_end_rel: int | None = None
    spec_trigger_abs: int | None = None
    cuts: list[tuple[int, int]] = []
    cut_triggers: list[int] = []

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
            spec_end_rel = None
            spec_trigger_abs = None
        elif heard:
            quiet = (quiet or 0) + count
            req = relaxed_pause if pending >= relax_after else min_pause
            committed_here = False
            if pending >= min_seg and quiet >= req:
                cut_rel = pending - quiet // 2
                if cut_rel >= min_sub:
                    cut_abs = seg_start + cut_rel
                    cuts.append((seg_start, cut_abs))
                    cut_triggers.append(end)
                    seg_start = cut_abs
                    pending -= cut_rel
                    quiet = quiet - quiet // 2
                    heard = False
                    spec_end_rel = None
                    spec_trigger_abs = None
                    committed_here = True
            if not committed_here and spec_end_rel is None and quiet >= spec_pause:
                last_speech = pending - quiet
                pad = min(quiet, max(spec_pause, spec_pad))
                end_rel = min(pending, last_speech + pad)
                if end_rel >= min_sub:
                    spec_end_rel = end_rel
                    spec_trigger_abs = end
        pos = end

    # Old baseline tail_start_after_segments: unconditionally folds back tail < 2s.
    if cuts and (n - cuts[-1][1]) < min_sub:
        tail_start = cuts[-1][0]
        old_committed = cuts[:-1]
    else:
        tail_start = cuts[-1][1] if cuts else 0
        old_committed = cuts

    # Bet 5: either a verified silent tail after the last committed cut, OR an
    # active speculative end-of-speech snapshot covering the pending tail.
    bet5_info: dict | None = None
    if cuts:
        last_cut_end = cuts[-1][1]
        tail_peak = float(np.max(np.abs(pcm[last_cut_end:]))) if last_cut_end < n else 0.0
        if tail_peak < speech_peak:
            bet5_info = {
                "kind": "silent_tail",
                "committed": cuts,
                "headroom_ms": max(0.0, (n - cut_triggers[-1]) / (sr / 1000.0)),
            }
    if bet5_info is None and spec_end_rel is not None and spec_trigger_abs is not None:
        base = cuts[-1][1] if cuts else 0
        spec_end_abs = base + spec_end_rel
        post_peak = float(np.max(np.abs(pcm[spec_end_abs:]))) if spec_end_abs < n else 0.0
        if spec_end_abs <= n and post_peak < speech_peak:
            bet5_info = {
                "kind": "speculative",
                "committed": cuts,
                "slice": (base, spec_end_abs),
                "headroom_ms": max(0.0, (n - spec_trigger_abs) / (sr / 1000.0)),
            }
    return old_committed, (tail_start, n), bet5_info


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
    ap.add_argument("--post-speech-ms", type=int, default=450,
                    help="Simulated push-to-talk hold silence after speech ends (default: 450 ms)")
    ap.add_argument("--short-takes", action="store_true",
                    help="Also evaluate 10 short/medium takes (3-12 s) where old segmenter did zero early work")
    ap.add_argument("--out", type=Path, required=True)
    args = ap.parse_args()

    meta = json.loads(args.meta.read_text(encoding="utf-8"))
    args.work.mkdir(parents=True, exist_ok=True)
    gap = np.zeros(int(0.85 * 16000), dtype=np.float32)
    post_hold = np.zeros(int(args.post_speech_ms * 16), dtype=np.float32)

    # Compose 10 realistic 22-38 s takes (3 sentences each separated by 0.85 s natural pauses)
    en = [r for r in meta if r["language"] == "en"]
    ru = [r for r in meta if r["language"] == "ru"]
    takes = []
    whole_wavs: list[Path] = []
    tail_wavs: list[Path] = []
    seg_wavs: list[Path] = []
    spec_wavs: list[Path] = []

    def add_take(tid: str, lang: str, parts: list[dict], kind: str) -> None:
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
        if len(post_hold) > 0:
            full = np.concatenate([full, post_hold])
        committed, tail, bet5_info = segment_take(full)
        wpath = args.work / f"{tid}_whole.wav"
        tpath = args.work / f"{tid}_tail.wav"
        write_wav(wpath, full)
        write_wav(tpath, full[tail[0] : tail[1]])
        whole_wavs.append(wpath)
        tail_wavs.append(tpath)
        spaths = []
        for si, (a, b) in enumerate(committed):
            sp = args.work / f"{tid}_seg{si}.wav"
            write_wav(sp, full[a:b])
            spaths.append(sp)
            seg_wavs.append(sp)
        spec_key = None
        bet5_seg_keys = [p.stem for p in spaths]
        spec_headroom_ms = 0.0
        bet5_kind = "fallback"
        if bet5_info is not None:
            bet5_kind = bet5_info["kind"]
            spec_headroom_ms = bet5_info["headroom_ms"]
            bet5_spaths = []
            for si, (a, b) in enumerate(bet5_info["committed"]):
                sp = args.work / f"{tid}_b5seg{si}.wav"
                write_wav(sp, full[a:b])
                bet5_spaths.append(sp)
                seg_wavs.append(sp)
            bet5_seg_keys = [p.stem for p in bet5_spaths]
            if bet5_kind == "speculative":
                sa, sb = bet5_info["slice"]
                spec_path = args.work / f"{tid}_spec.wav"
                write_wav(spec_path, full[sa:sb])
                spec_wavs.append(spec_path)
                spec_key = spec_path.stem
        takes.append(
            {
                "id": tid,
                "kind": kind,
                "lang": lang,
                "whole_s": round(len(full) / 16000.0, 2),
                "tail_s": round((tail[1] - tail[0]) / 16000.0, 2),
                "committed_segs": len(committed),
                "ref": " ".join(refs),
                "whole_key": wpath.stem,
                "tail_key": tpath.stem,
                "seg_keys": [p.stem for p in spaths],
                "bet5_kind": bet5_kind,
                "bet5_seg_keys": bet5_seg_keys,
                "spec_key": spec_key,
                "spec_headroom_ms": round(spec_headroom_ms, 1),
            }
        )

    for idx in range(10):
        pool = en if idx < 5 else ru
        base_i = (idx % 5) * 3
        add_take(f"take_{idx:02d}", "en" if idx < 5 else "ru", pool[base_i : base_i + 3], "long")

    if args.short_takes:
        short_en = [r for r in en if 3.0 <= r["duration_seconds"] <= 12.0][:5]
        short_ru = [r for r in ru if 3.0 <= r["duration_seconds"] <= 12.0][:5]
        for idx, p in enumerate(short_en + short_ru):
            add_take(f"short_{idx:02d}", p["language"], [p], "short")

    whole_rows = {r["id"]: r for r in run_runner(args.runner, args.gguf, whole_wavs, args.work, "whole", args.threads, args.kernels)}
    tail_rows = {r["id"]: r for r in run_runner(args.runner, args.gguf, tail_wavs, args.work, "tail", args.threads, args.kernels)}
    seg_rows = {r["id"]: r for r in run_runner(args.runner, args.gguf, seg_wavs, args.work, "segs", args.threads, args.kernels)} if seg_wavs else {}
    spec_rows = {r["id"]: r for r in run_runner(args.runner, args.gguf, spec_wavs, args.work, "spec", args.threads, args.kernels)} if spec_wavs else {}

    whole_ms = []
    tail_ms = []
    spec_keyup_ms_list = []
    per_take = []
    exact_words = 0
    spec_exact_words = 0
    lost_words_vs_whole = 0
    lost_words_vs_ref = 0
    spec_hits = 0

    for t in takes:
        wr = whole_rows[t["whole_key"]]
        tr = tail_rows[t["tail_key"]]
        seg_prefix = [seg_rows[k]["text"].strip() for k in t["seg_keys"]]
        stream_text = " ".join(seg_prefix + [tr["text"].strip()]).strip()
        w_text = wr["text"].strip()
        same = norm_words(w_text) == norm_words(stream_text)
        if same:
            exact_words += 1

        if t["bet5_kind"] == "speculative" and t["spec_key"] is not None:
            b5_prefix = [seg_rows[k]["text"].strip() for k in t["bet5_seg_keys"]]
            sr_row = spec_rows[t["spec_key"]]
            spec_text = " ".join(b5_prefix + [sr_row["text"].strip()]).strip()
            spec_wait = max(0.0, sr_row["total_ms"] - t["spec_headroom_ms"])
            spec_hits += 1
        elif t["bet5_kind"] == "silent_tail" and t["bet5_seg_keys"]:
            b5_pieces = [seg_rows[k]["text"].strip() for k in t["bet5_seg_keys"]]
            last_seg_ms = seg_rows[t["bet5_seg_keys"][-1]]["total_ms"]
            spec_text = " ".join(b5_pieces).strip()
            spec_wait = max(0.0, last_seg_ms - t["spec_headroom_ms"])
            spec_hits += 1
        else:
            spec_text = stream_text
            spec_wait = tr["total_ms"]

        spec_same = norm_words(w_text) == norm_words(spec_text)
        if spec_same:
            spec_exact_words += 1
        lw_whole = count_deleted_runs(w_text, spec_text, min_run=3)
        lw_ref = count_deleted_runs(t["ref"], spec_text, min_run=3)
        lost_words_vs_whole += lw_whole
        lost_words_vs_ref += lw_ref

        whole_ms.append(wr["total_ms"])
        tail_ms.append(tr["total_ms"])
        spec_keyup_ms_list.append(spec_wait)
        per_take.append(
            {
                "id": t["id"],
                "kind": t["kind"],
                "lang": t["lang"],
                "whole_s": t["whole_s"],
                "tail_s": t["tail_s"],
                "committed_segs": t["committed_segs"],
                "whole_keyup_ms": round(wr["total_ms"], 1),
                "stream_keyup_ms": round(tr["total_ms"], 1),
                "speculative_hit": t["bet5_kind"] != "fallback",
                "bet5_kind": t["bet5_kind"],
                "speculative_headroom_ms": t["spec_headroom_ms"],
                "speculative_keyup_ms": round(spec_wait, 1),
                "speedup_x": round(wr["total_ms"] / max(tr["total_ms"], 0.1), 2),
                "exact_word_match": same,
                "spec_exact_word_match": spec_same,
                "lost_words_vs_whole": lw_whole,
                "lost_words_vs_ref": lw_ref,
                "whole_words": len(norm_words(w_text)),
                "stream_words": len(norm_words(stream_text)),
                "spec_words": len(norm_words(spec_text)),
            }
        )

    summary = {
        "n_takes": len(takes),
        "threads": args.threads,
        "gguf": args.gguf.name,
        "post_speech_ms": args.post_speech_ms,
        "whole_s_median": round(float(np.median([t["whole_s"] for t in takes])), 2),
        "tail_s_median": round(float(np.median([t["tail_s"] for t in takes])), 2),
        "whole_keyup_p50_ms": round(float(np.median(whole_ms)), 1),
        "whole_keyup_p90_ms": round(float(np.percentile(whole_ms, 90)), 1),
        "whole_keyup_p95_ms": round(float(np.percentile(whole_ms, 95)), 1),
        "stream_keyup_p50_ms": round(float(np.median(tail_ms)), 1),
        "stream_keyup_p90_ms": round(float(np.percentile(tail_ms, 90)), 1),
        "stream_keyup_p95_ms": round(float(np.percentile(tail_ms, 95)), 1),
        "speculative_hits": f"{spec_hits}/{len(takes)}",
        "speculative_keyup_p50_ms": round(float(np.median(spec_keyup_ms_list)), 1),
        "speculative_keyup_p90_ms": round(float(np.percentile(spec_keyup_ms_list, 90)), 1),
        "speculative_keyup_p95_ms": round(float(np.percentile(spec_keyup_ms_list, 95)), 1),
        "keyup_speedup_p50_x": round(float(np.median(whole_ms)) / max(float(np.median(tail_ms)), 0.1), 2),
        "exact_word_matches": f"{exact_words}/{len(takes)}",
        "spec_exact_word_matches": f"{spec_exact_words}/{len(takes)}",
        "lost_words_vs_whole": lost_words_vs_whole,
        "lost_words_vs_ref": lost_words_vs_ref,
        "total_whole_words": sum(x["whole_words"] for x in per_take),
        "total_stream_words": sum(x["stream_words"] for x in per_take),
        "total_spec_words": sum(x["spec_words"] for x in per_take),
        "takes": per_take,
    }
    args.out.parent.mkdir(parents=True, exist_ok=True)
    args.out.write_text(json.dumps(summary, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    print(json.dumps({k: v for k, v in summary.items() if k != "takes"}, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
