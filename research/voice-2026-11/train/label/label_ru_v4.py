#!/usr/bin/env python3
"""Fast batched CUDA Russian teacher labeling using GigaAM-v4 (raw+e2e in one pass),
vectorized PyTorch Parakeet Ultra, and parallel CUDA Whisper turbo (for Latin English disagreements).

Writes the exact files label/merge_ru.py reads:
    OUT/labels.jsonl     {...row, "plain": gigaam_v4_raw, "e2e": gigaam_v4_e2e}
    OUT/ultra.jsonl      {"id", "text"}
    OUT/english.jsonl    {"id", "text"}  (only ~5% clips where e2e and Ultra disagree on Latin words)

Usage:
    ~/.openramble/voice/train/gigaam-env/bin/python label/label_ru_v4.py gigaam --manifest M --out DIR
    $TRAIN_PY label/label_ru_v4.py ultra --out DIR
    $TRAIN_PY label/label_ru_v4.py english --out DIR --workers 12
"""
from __future__ import annotations

import argparse
import json
import os
import sys
import time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

HERE = Path(__file__).resolve().parent
TRAIN_DIR = HERE.parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(TRAIN_DIR))

MAX_GIGAAM_SEC = 24.5


def read_done_ids(path: Path) -> set[str]:
    if not path.exists():
        return set()
    ids = set()
    for line in path.read_text().splitlines():
        if not line.strip():
            continue
        try:
            ids.add(json.loads(line)["id"])
        except Exception:
            continue
    return ids


def append_jsonl(path: Path, rows: list[dict]) -> None:
    if not rows:
        return
    with path.open("a", encoding="utf-8") as f:
        for r in rows:
            f.write(json.dumps(r, ensure_ascii=False) + "\n")
        f.flush()


def make_batches(rows: list[dict], budget: float) -> list[list[dict]]:
    ordered = sorted(rows, key=lambda r: float(r["duration"]))
    out, cur = [], []
    for r in ordered:
        d = float(r["duration"])
        if cur and (len(cur) + 1) * d > budget:
            out.append(cur)
            cur = []
        cur.append(r)
    if cur:
        out.append(cur)
    return out


def load_wav_safe(path: str):
    import numpy as np
    import soundfile as sf

    try:
        pcm, sr = sf.read(path, dtype="float32", always_2d=False)
        if pcm.ndim > 1:
            pcm = pcm.mean(axis=1)
        if sr != 16000 and len(pcm):
            from math import gcd
            from scipy.signal import resample_poly

            g = gcd(16000, sr)
            pcm = resample_poly(pcm, 16000 // g, sr // g).astype(np.float32)
        return pcm
    except Exception:
        return np.zeros(1600, dtype=np.float32)


def run_gigaam(args) -> int:
    import numpy as np
    import torch
    from transformers import AutoModel

    tok = Path.home() / ".cache/huggingface/token"
    if tok.exists() and not os.environ.get("HF_TOKEN"):
        os.environ["HF_TOKEN"] = tok.read_text().strip()
    os.environ.setdefault("HF_HUB_DISABLE_PROGRESS_BARS", "1")

    args.out.mkdir(parents=True, exist_ok=True)
    out_path = args.out / "labels.jsonl"
    done = read_done_ids(out_path)

    all_rows = [json.loads(l) for l in args.manifest.read_text().splitlines() if l.strip()]
    eligible = [r for r in all_rows if float(r["duration"]) <= MAX_GIGAAM_SEC]
    pending = [r for r in eligible if r["id"] not in done]
    tot_h = sum(float(r["duration"]) for r in pending) / 3600.0
    print(f"gigaam-v4: {len(pending)}/{len(eligible)} pending clips (<=24.5s, {tot_h:.1f} h; {len(all_rows)-len(eligible)} >24.5s skipped)", flush=True)
    if not pending:
        return 0

    t0 = time.perf_counter()
    model = AutoModel.from_pretrained("ai-sage/GigaAM-v4", revision="rnnt", trust_remote_code=True,
                                      device="cuda", fp16_encoder=True).eval()
    print(f"loaded ai-sage/GigaAM-v4 on CUDA in {time.perf_counter()-t0:.1f}s", flush=True)

    inner = model.model
    batches = make_batches(pending, args.batch_seconds)
    buf, done_clips, done_sec = [], 0, 0.0
    t_start = time.perf_counter()

    with ThreadPoolExecutor(max_workers=8) as io_pool, torch.inference_mode():
        # Prefetch next batch WAVs while GPU processes current batch
        fut = io_pool.submit(lambda b: [load_wav_safe(r["audio"]) for r in b], batches[0])
        for bi, batch in enumerate(batches):
            waves_np = fut.result()
            if bi + 1 < len(batches):
                fut = io_pool.submit(lambda b: [load_wav_safe(r["audio"]) for r in b], batches[bi + 1])

            lens = torch.tensor([max(1, len(w)) for w in waves_np], dtype=torch.long)
            padded = torch.zeros(len(waves_np), int(lens.max()), dtype=torch.float32)
            for i, w in enumerate(waves_np):
                if len(w):
                    padded[i, : len(w)] = torch.from_numpy(w)
            enc, enc_lens = inner.forward(padded.cuda(non_blocking=True), lens.cuda(non_blocking=True), language=None)
            dec = inner._decode(enc, enc_lens, lens.cuda(non_blocking=True), False)

            for i, r in enumerate(batch):
                raw = dec["raw"][i][0].strip()
                e2e = dec["e2e"][i][0].strip()
                buf.append({**r, "path": r["audio"], "plain": raw, "e2e": e2e})
                done_sec += float(r["duration"])
            done_clips += len(batch)

            if len(buf) >= 4000 or bi + 1 == len(batches):
                append_jsonl(out_path, buf)
                buf.clear()
                dt = time.perf_counter() - t_start
                rate = (done_sec / 3600.0) / (dt / 3600.0)
                rem = (tot_h - done_sec / 3600.0) / max(rate, 1e-3) * 60.0
                print(f"gigaam-v4: {done_clips}/{len(pending)} clips ({done_sec/3600:.1f}/{tot_h:.1f} h) "
                      f"at {rate:.0f} h/hr, ETA {rem:.1f} min", flush=True)
    return 0


def run_ultra(args) -> int:
    import torch
    import ultra

    labels_path = args.out / "labels.jsonl"
    out_path = args.out / "ultra.jsonl"
    done = read_done_ids(out_path)

    rows = [json.loads(l) for l in labels_path.read_text().splitlines() if l.strip()]
    pending = [r for r in rows if r["id"] not in done and (r.get("plain") or "").strip()]
    tot_h = sum(float(r["duration"]) for r in pending) / 3600.0
    print(f"ultra: {len(pending)}/{len(rows)} pending clips ({tot_h:.1f} h)", flush=True)
    if not pending:
        return 0

    ultra.setup_torch()
    ultra.quiet_nemo()
    device = torch.device("cuda")
    t0 = time.perf_counter()
    model, _ = ultra.load_ultra()
    model.eval()
    model.encoder.to(device)
    model.decoder.to(device)
    model.joint.to(device)
    print(f"loaded Parakeet Ultra on CUDA in {time.perf_counter()-t0:.1f}s", flush=True)

    batches = make_batches(pending, args.batch_seconds)
    buf, done_clips, done_sec = [], 0, 0.0
    t_start = time.perf_counter()

    with ThreadPoolExecutor(max_workers=8) as io_pool, torch.inference_mode():
        fut = io_pool.submit(lambda b: [load_wav_safe(r["audio"]) for r in b], batches[0])
        for bi, batch in enumerate(batches):
            waves = fut.result()
            if bi + 1 < len(batches):
                fut = io_pool.submit(lambda b: [load_wav_safe(r["audio"]) for r in b], batches[bi + 1])

            feats, feat_len = ultra.features(model, waves, device)
            with torch.amp.autocast("cuda", dtype=torch.bfloat16):
                encoded, encoded_len = ultra.encode(model, feats, feat_len, masking="kestrel")
            token_lists = ultra.greedy_tdt_batch(model, encoded.float(), encoded_len, "global")
            for r, toks in zip(batch, token_lists):
                buf.append({"id": r["id"], "text": ultra.text_of(model, toks)})
                done_sec += float(r["duration"])
            done_clips += len(batch)

            if len(buf) >= 4000 or bi + 1 == len(batches):
                append_jsonl(out_path, buf)
                buf.clear()
                dt = time.perf_counter() - t_start
                rate = (done_sec / 3600.0) / (dt / 3600.0)
                rem = (tot_h - done_sec / 3600.0) / max(rate, 1e-3) * 60.0
                print(f"ultra: {done_clips}/{len(pending)} clips ({done_sec/3600:.1f}/{tot_h:.1f} h) "
                      f"at {rate:.0f} h/hr, ETA {rem:.1f} min", flush=True)
    return 0


def run_english(args) -> int:
    import subprocess
    import label_ru
    import teachers

    labels_path = args.out / "labels.jsonl"
    ultra_path = args.out / "ultra.jsonl"
    out_path = args.out / "english.jsonl"

    rows = [json.loads(l) for l in labels_path.read_text().splitlines() if l.strip()]
    ultra_by_id = {r["id"]: r.get("text", "") for r in teachers.read_rows(ultra_path, repair=True).values()}
    done = read_done_ids(out_path)
    need = [r for r in rows if r["id"] not in done and label_ru.needs_third(r, ultra_by_id.get(r["id"]))]
    tot_h = sum(float(r["duration"]) for r in need) / 3600.0
    print(f"english (Whisper turbo): {len(need)}/{len(rows)} clips need 3rd opinion ({tot_h:.1f} h)", flush=True)
    if not need:
        return 0

    model = teachers.gguf_path("whisper-large-v3-turbo")
    cli = str(teachers.CLI)
    nw = max(1, min(args.workers, len(need)))
    shards = [need[i::nw] for i in range(nw)]

    def run_shard(idx: int, shard: list[dict]) -> list[dict]:
        lst = args.out / f".whisper_{idx}.list"
        lst.write_text("\n".join(r["audio"] for r in shard) + "\n")
        cmd = [cli, "-m", str(model), "--batch", str(lst), "--batch-jsonl", "--quiet",
               "--backend", "cuda", "--threads", "2", "--timestamps", "none",
               "--language", "ru", "--batch-size", "0"]
        proc = subprocess.run(cmd, capture_output=True, text=True, encoding="utf-8", errors="replace", check=True)
        by_path = {}
        for line in proc.stdout.splitlines():
            if not line.strip().startswith("{"):
                continue
            try:
                obj = json.loads(line)
                by_path[obj["file"]] = obj
            except Exception:
                continue
        out = []
        for r in shard:
            rep = by_path.get(r["audio"], {})
            out.append({"id": r["id"], "text": rep.get("text", ""),
                        **({"error": rep["error"]} if rep.get("error") else {})})
        lst.unlink(missing_ok=True)
        return out

    t0 = time.perf_counter()
    with ThreadPoolExecutor(max_workers=nw) as ex:
        futs = [ex.submit(run_shard, i, sh) for i, sh in enumerate(shards)]
        all_out = [row for f in futs for row in f.result()]
    append_jsonl(out_path, all_out)
    dt = time.perf_counter() - t0
    print(f"english (Whisper turbo): {len(all_out)} clips ({tot_h:.1f} h) in {dt:.1f}s ({tot_h/(dt/3600):.0f} h/hr)", flush=True)
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="stage", required=True)
    p1 = sub.add_parser("gigaam")
    p1.add_argument("--manifest", type=Path, required=True)
    p1.add_argument("--out", type=Path, required=True)
    p1.add_argument("--batch-seconds", type=float, default=900.0)
    p2 = sub.add_parser("ultra")
    p2.add_argument("--out", type=Path, required=True)
    p2.add_argument("--batch-seconds", type=float, default=600.0)
    p3 = sub.add_parser("english")
    p3.add_argument("--out", type=Path, required=True)
    p3.add_argument("--workers", type=int, default=10)
    args = parser.parse_args()
    if args.stage == "gigaam":
        return run_gigaam(args)
    if args.stage == "ultra":
        return run_ultra(args)
    return run_english(args)


if __name__ == "__main__":
    raise SystemExit(main())
