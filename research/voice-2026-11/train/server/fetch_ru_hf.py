#!/usr/bin/env python3
"""Fetch HuggingFace train-only splits of bond005/rulibrispeech and bond005/sova_rudevices,
export audio + manifests, and restore punctuation/capitalization on sova_rudevices via
batched CUDA GigaAM-v4 e2e (keeping only clips matching the human words within max_wer)."""
from __future__ import annotations

import argparse
import io
import json
import os
import re
import sys
import time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

import soundfile as sf


def clean_ru_text(text: str) -> str:
    """Keep only characters Ultra's vocabulary can encode (avoid <unk> on ё/—/;/«»)."""
    text = text.replace("ё", "е").replace("Ё", "Е")
    text = text.replace("…", "...").replace(";", ",")
    text = re.sub(r"\s*[—–]\s*", " - ", text)
    text = re.sub(r'[«»"“”„()\[\]*]', "", text)
    text = re.sub(r"\s+([.,?!:])", r"\1", text)
    text = re.sub(r"\s+", " ", text).strip()
    return text


def norm_words(text: str) -> list[str]:
    text = text.lower().replace("ё", "е")
    text = re.sub(r"[^\w\s]", " ", text)
    return [w for w in text.split() if w]


def word_ed(a: list[str], b: list[str]) -> int:
    dp = list(range(len(b) + 1))
    for i, x in enumerate(a, 1):
        prev, dp[0] = dp[0], i
        for j, y in enumerate(b, 1):
            cur = dp[j]
            dp[j] = prev if x == y else 1 + min(prev, dp[j], dp[j - 1])
            prev = cur
    return dp[-1]


def export_dataset(repo: str, source: str, license_name: str, audio_root: Path, out_jsonl: Path, workers: int) -> None:
    if out_jsonl.exists() and out_jsonl.stat().st_size > 10000:
        n = sum(1 for l in out_jsonl.open() if l.strip())
        print(f"{source}: already exists ({n} rows at {out_jsonl})", flush=True)
        return

    import pyarrow.parquet as pq
    from huggingface_hub import snapshot_download

    t0 = time.perf_counter()
    snap = Path(
        snapshot_download(
            repo,
            repo_type="dataset",
            allow_patterns=["data/train-*.parquet"],
            max_workers=8,
        )
    )
    parquets = sorted((snap / "data").glob("train-*.parquet"))
    assert parquets, f"no train parquets found in {snap}"
    print(f"{source}: downloaded {len(parquets)} train parquets in {time.perf_counter() - t0:.1f}s", flush=True)

    audio_root.mkdir(parents=True, exist_ok=True)
    out_jsonl.parent.mkdir(parents=True, exist_ok=True)

    def process_parquet(pq_idx: int, pq_path: Path) -> list[dict]:
        tbl = pq.read_table(pq_path)
        tcol = next((c for c in ("transcription", "text", "sentence") if c in tbl.column_names), None)
        assert tcol is not None, f"no text column in {tbl.column_names}"
        audios = tbl["audio"].to_pylist()
        texts = tbl[tcol].to_pylist()
        sub = audio_root / f"shard_{pq_idx:03d}"
        sub.mkdir(parents=True, exist_ok=True)
        rows = []
        for idx, (aud, txt) in enumerate(zip(audios, texts)):
            txt = clean_ru_text((txt or "").strip())
            if not txt or not aud or not aud.get("bytes"):
                continue
            raw = aud["bytes"]
            try:
                info = sf.info(io.BytesIO(raw))
                dur = float(info.duration)
            except Exception:
                continue
            if dur < 0.3 or dur > 35.0:
                continue
            orig_name = aud.get("path") or f"{idx}.wav"
            ext = Path(orig_name).suffix.lower()
            if ext not in (".wav", ".flac", ".ogg", ".mp3"):
                ext = ".wav"
            cid = f"{source}-{pq_idx:03d}-{idx:06d}"
            dst = sub / f"{cid}{ext}"
            if not dst.exists():
                dst.write_bytes(raw)
            rows.append({
                "id": cid,
                "audio": str(dst),
                "offset": 0.0,
                "duration": round(dur, 3),
                "text": txt,
                "language": "ru",
                "source": source,
                "license": license_name,
                "use": "train",
            })
        return rows

    t1 = time.perf_counter()
    all_rows = []
    with ThreadPoolExecutor(max_workers=workers) as ex:
        futs = [ex.submit(process_parquet, i, p) for i, p in enumerate(parquets)]
        for f in futs:
            all_rows.extend(f.result())

    tmp = out_jsonl.with_suffix(".jsonl.tmp")
    with tmp.open("w") as fh:
        for r in all_rows:
            fh.write(json.dumps(r, ensure_ascii=False) + "\n")
    os.replace(tmp, out_jsonl)
    hrs = sum(r["duration"] for r in all_rows) / 3600.0
    print(f"{source}: wrote {len(all_rows)} rows ({hrs:.1f} h) in {time.perf_counter() - t1:.1f}s -> {out_jsonl}", flush=True)


def punctuate_with_gigaam(in_jsonl: Path, out_jsonl: Path, batch_seconds: float, max_wer: float) -> None:
    if out_jsonl.exists() and out_jsonl.stat().st_size > 10000:
        n = sum(1 for l in out_jsonl.open() if l.strip())
        print(f"punctuate: already exists ({n} rows at {out_jsonl})", flush=True)
        return

    import numpy as np
    import torch
    from transformers import AutoModel

    rows = [json.loads(l) for l in in_jsonl.open() if l.strip()]
    # Filter to <=24.5s for GigaAM-v4 e2e
    rows = [r for r in rows if float(r["duration"]) <= 24.5]
    rows.sort(key=lambda r: float(r["duration"]))
    tot_h = sum(float(r["duration"]) for r in rows) / 3600.0
    print(f"punctuate (GigaAM-v4 e2e): {len(rows)} clips ({tot_h:.1f} h)", flush=True)

    model = AutoModel.from_pretrained(
        "ai-sage/GigaAM-v4", revision="rnnt", trust_remote_code=True,
        device="cuda", fp16_encoder=True,
    ).eval()
    inner = model.model

    batches = []
    cur, cur_max = [], 0.0
    for r in rows:
        d = float(r["duration"])
        nmax = max(cur_max, d)
        if cur and (len(cur) + 1) * nmax > batch_seconds:
            batches.append(cur)
            cur, cur_max = [r], d
        else:
            cur.append(r)
            cur_max = nmax
    if cur:
        batches.append(cur)

    def load_wav(path: str) -> np.ndarray:
        w, sr = sf.read(path, dtype="float32", always_2d=False)
        if w.ndim == 2:
            w = w.mean(axis=1)
        if sr != 16000:
            from scipy.signal import resample_poly
            from math import gcd
            g = gcd(sr, 16000)
            w = resample_poly(w, 16000 // g, sr // g).astype(np.float32)
        return w

    @torch.inference_mode()
    def decode_batch(waves: list[np.ndarray]) -> list[str]:
        lens = torch.tensor([max(1, len(w)) for w in waves], dtype=torch.long)
        mx = int(lens.max())
        x = torch.zeros((len(waves), mx), dtype=torch.float32)
        for i, w in enumerate(waves):
            if len(w):
                x[i, :len(w)] = torch.from_numpy(w)
        enc, enc_lens = inner.forward(x.cuda(non_blocking=True), lens.cuda(non_blocking=True), language=None)
        dec = inner._decode(enc, enc_lens, lens.cuda(non_blocking=True), False)
        return [dec["e2e"][i][0].strip() for i in range(len(waves))]

    kept, dropped = [], 0
    done_sec = 0.0
    t0 = time.perf_counter()
    with ThreadPoolExecutor(max_workers=8) as ex:
        for bi, b in enumerate(batches):
            waves = list(ex.map(load_wav, [r["audio"] for r in b]))
            hyps = decode_batch(waves)
            for r, h in zip(b, hyps):
                h = (h or "").strip()
                done_sec += float(r["duration"])
                rw = norm_words(r["text"])
                hw = norm_words(h)
                if not rw or not hw:
                    dropped += 1
                    continue
                wer = word_ed(rw, hw) / len(rw)
                if wer <= max_wer:
                    cleaned = clean_ru_text(h)
                    if not cleaned:
                        dropped += 1
                        continue
                    nr = dict(r)
                    nr["text"] = cleaned
                    nr["human_text"] = r["text"]
                    nr["gigaam_diff"] = round(wer, 4)
                    kept.append(nr)
                else:
                    dropped += 1
            if (bi + 1) % 20 == 0 or bi + 1 == len(batches):
                dt = time.perf_counter() - t0
                rate = (done_sec / 3600.0) / max(dt / 3600.0, 1e-6)
                print(f"  batch {bi+1}/{len(batches)}: kept={len(kept)} dropped={dropped} at {rate:.0f} h/hr", flush=True)

    tmp = out_jsonl.with_suffix(".jsonl.tmp")
    with tmp.open("w") as fh:
        for r in kept:
            fh.write(json.dumps(r, ensure_ascii=False) + "\n")
    os.replace(tmp, out_jsonl)
    kh = sum(float(r["duration"]) for r in kept) / 3600.0
    print(f"punctuate done: kept {len(kept)}/{len(rows)} ({kh:.1f} h, {len(kept)/max(len(rows),1)*100:.1f}%) -> {out_jsonl}", flush=True)


def main() -> int:
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest="cmd", required=True)
    p1 = sub.add_parser("fetch")
    p1.add_argument("--train-root", type=Path, required=True)
    p1.add_argument("--workers", type=int, default=12)
    p1.add_argument("--include-golos", action="store_true")
    p2 = sub.add_parser("punctuate")
    p2.add_argument("--in-jsonl", type=Path, required=True)
    p2.add_argument("--out-jsonl", type=Path, required=True)
    p2.add_argument("--batch-seconds", type=float, default=900.0)
    p2.add_argument("--max-wer", type=float, default=0.10)
    args = ap.parse_args()
    if args.cmd == "fetch":
        export_dataset(
            "bond005/rulibrispeech", "hf-ruls", "public-domain",
            args.train_root / "audio/hf-ruls",
            args.train_root / "manifests/hf-ruls/train.jsonl",
            args.workers,
        )
        export_dataset(
            "bond005/sova_rudevices", "hf-sova", "CC-BY-4.0",
            args.train_root / "audio/hf-sova",
            args.train_root / "manifests/hf-sova/raw.jsonl",
            args.workers,
        )
        if args.include_golos:
            export_dataset(
                "bond005/sberdevices_golos_100h_farfield", "hf-golos-farfield", "Golos-License",
                args.train_root / "audio/hf-golos-farfield",
                args.train_root / "manifests/hf-golos-farfield/raw.jsonl",
                args.workers,
            )
            export_dataset(
                "bond005/sberdevices_golos_10h_crowd", "hf-golos-crowd", "Golos-License",
                args.train_root / "audio/hf-golos-crowd",
                args.train_root / "manifests/hf-golos-crowd/raw.jsonl",
                args.workers,
            )
    else:
        punctuate_with_gigaam(args.in_jsonl, args.out_jsonl, args.batch_seconds, args.max_wer)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
