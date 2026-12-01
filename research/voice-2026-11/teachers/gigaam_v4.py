#!/usr/bin/env python3
"""Run Sber's GigaAM-v4 RNN-T (MIT, Nov 2026) on our teacher, Russian, English, and crowd boards.

Writes BOTH heads in one pass:
    ~/.openramble/voice/teachers/out/gigaam-v4-rnnt-e2e/<set>.jsonl
    ~/.openramble/voice/teachers/out/gigaam-v4-rnnt-raw/<set>.jsonl
so tally.py and crowd_score.py score them directly beside Ultra, FluidVoice Pro/Mini, and GigaAM-v3.

    ~/.openramble/voice/teachers/gigaam-env/bin/python teachers/gigaam_v4.py --sets en_fleurs,ru_fleurs,ruls,golos_farfield,golos_crowd,sova_devices,pink5_en,pink5_ru,voice5_en,voice5_ru,crowd_en,crowd_ru
"""
from __future__ import annotations

import argparse
import json
import os
import sys
import time
from pathlib import Path

import soundfile as sf
import torch
from transformers import AutoModel

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
from common import OUT, SETS, SETS_OF, clips, duration  # noqa: E402

SAMPLE_RATE = 16000
MAX_SHORT_SEC = 24.5


def load_wav_16k(path: str) -> torch.Tensor:
    pcm, sr = sf.read(path, dtype="float32", always_2d=False)
    if pcm.ndim > 1:
        pcm = pcm.mean(axis=1)
    if sr != SAMPLE_RATE:
        import torchaudio
        t = torch.from_numpy(pcm).unsqueeze(0)
        pcm = torchaudio.functional.resample(t, sr, SAMPLE_RATE).squeeze(0).numpy()
    return torch.from_numpy(pcm).float()


def load_model(device: str):
    tok_path = Path.home() / ".cache/huggingface/token"
    if tok_path.exists() and not os.environ.get("HF_TOKEN"):
        os.environ["HF_TOKEN"] = tok_path.read_text().strip()
    os.environ.setdefault("HF_HUB_DISABLE_PROGRESS_BARS", "1")
    model = AutoModel.from_pretrained(
        "ai-sage/GigaAM-v4",
        revision="rnnt",
        trust_remote_code=True,
        device=device,
        fp16_encoder=False,
    ).eval()
    return model


@torch.inference_mode()
def transcribe_paths(model, paths: list[str], device: str, batch_seconds: float = 180.0) -> tuple[list[str], list[str]]:
    """Return (e2e_texts, raw_texts) using batched forward/_decode for <=24.5s clips and longform for longer ones."""
    n = len(paths)
    e2e_out = [""] * n
    raw_out = [""] * n
    durs = [duration(p) for p in paths]

    short_idx = sorted([i for i in range(n) if durs[i] <= MAX_SHORT_SEC], key=lambda i: durs[i])
    long_idx = [i for i in range(n) if durs[i] > MAX_SHORT_SEC]

    # Build duration-budgeted batches for short clips
    batches: list[list[int]] = []
    cur: list[int] = []
    for idx in short_idx:
        if cur and (len(cur) + 1) * durs[idx] > batch_seconds:
            batches.append(cur)
            cur = []
        cur.append(idx)
    if cur:
        batches.append(cur)

    inner = model.model
    dev = torch.device(device)
    for b in batches:
        waves = [load_wav_16k(paths[i]) for i in b]
        lens = torch.tensor([w.shape[0] for w in waves], dtype=torch.long)
        max_len = int(lens.max().item())
        padded = torch.zeros(len(waves), max_len, dtype=torch.float32)
        for row, w in enumerate(waves):
            padded[row, : w.shape[0]] = w
        encoded, encoded_lens = inner.forward(padded.to(dev), lens.to(dev), language=None)
        decoded = inner._decode(encoded, encoded_lens, lens.to(dev), False)
        for row, idx in enumerate(b):
            e2e_out[idx] = decoded["e2e"][row][0].strip()
            raw_out[idx] = decoded["raw"][row][0].strip()
        if dev.type == "mps":
            torch.mps.empty_cache()

    for idx in long_idx:
        res = model.transcribe_longform(paths[idx])
        e2e_out[idx] = " ".join(s.text.strip() for s in res["e2e"].segments if s.text.strip())
        raw_out[idx] = " ".join(s.text.strip() for s in res["raw"].segments if s.text.strip())

    return e2e_out, raw_out


def expand(spec: str) -> list[str]:
    names: list[str] = []
    for part in spec.split(","):
        names += SETS_OF.get(part, [part])
    unknown = [x for x in names if x not in SETS]
    if unknown:
        raise SystemExit(f"unknown sets: {unknown}")
    return names


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--sets", default="en_fleurs,ru_fleurs,ruls,golos_farfield,golos_crowd,sova_devices,pink5_en,pink5_ru,voice5_en,voice5_ru,crowd_en,crowd_ru")
    parser.add_argument("--device", default="mps" if torch.backends.mps.is_available() else "cpu")
    parser.add_argument("--batch-seconds", type=float, default=180.0)
    parser.add_argument("--force", action="store_true")
    parser.add_argument("--check-batch", action="store_true", help="verify batched output matches single-clip transcribe on 10 clips")
    args = parser.parse_args()

    t0 = time.perf_counter()
    model = load_model(args.device)
    load_s = time.perf_counter() - t0
    print(f"Loaded GigaAM-v4 RNN-T on {args.device} in {load_s:.1f}s", flush=True)

    if args.check_batch:
        sample = clips("ru_fleurs")[:5] + clips("en_fleurs")[:5]
        paths = [r["path"] for r in sample]
        be2e, braw = transcribe_paths(model, paths, args.device, args.batch_seconds)
        same_e2e = same_raw = 0
        for r, e, rw in zip(sample, be2e, braw):
            single = model.transcribe(r["path"])
            same_e2e += e == single["e2e"].text.strip()
            same_raw += rw == single["raw"].text.strip()
        print(f"Batch parity check: e2e {same_e2e}/{len(sample)}, raw {same_raw}/{len(sample)}", flush=True)
        if same_e2e < len(sample) or same_raw < len(sample):
            return 2
        return 0

    out_e2e = OUT / "gigaam-v4-rnnt-e2e"
    out_raw = OUT / "gigaam-v4-rnnt-raw"
    out_e2e.mkdir(parents=True, exist_ok=True)
    out_raw.mkdir(parents=True, exist_ok=True)
    runs_e2e_file = out_e2e / "runs.json"
    runs_raw_file = out_raw / "runs.json"
    runs_e2e = json.loads(runs_e2e_file.read_text()) if runs_e2e_file.exists() else {}
    runs_raw = json.loads(runs_raw_file.read_text()) if runs_raw_file.exists() else {}

    for set_name in expand(args.sets):
        if set_name in runs_e2e and (out_e2e / f"{set_name}.jsonl").exists() and not args.force:
            print(f"gigaam-v4 {set_name}: done before, skipped", flush=True)
            continue
        rows = clips(set_name)
        lang = SETS[set_name][2]
        t1 = time.perf_counter()
        e2e_texts, raw_texts = transcribe_paths(model, [r["path"] for r in rows], args.device, args.batch_seconds)
        if args.device == "mps":
            torch.mps.synchronize()
        sec = time.perf_counter() - t1
        audio = sum(duration(r["path"]) for r in rows)
        with (out_e2e / f"{set_name}.jsonl").open("w") as f1, (out_raw / f"{set_name}.jsonl").open("w") as f2:
            for r, t_e2e, t_raw in zip(rows, e2e_texts, raw_texts):
                f1.write(json.dumps({"id": r["id"], "language": lang, "text": t_e2e}, ensure_ascii=False) + "\n")
                f2.write(json.dumps({"id": r["id"], "language": lang, "text": t_raw}, ensure_ascii=False) + "\n")
        rec = {
            "set": set_name, "clips": len(rows), "answered": len(rows), "backend": args.device,
            "wall_seconds": sec, "compute_seconds": sec, "audio_seconds": audio,
            "seconds_per_audio_hour": sec / audio * 3600 if audio else 0.0,
        }
        runs_e2e[set_name] = rec
        runs_raw[set_name] = rec
        runs_e2e_file.write_text(json.dumps(runs_e2e, indent=1) + "\n")
        runs_raw_file.write_text(json.dumps(runs_raw, indent=1) + "\n")
        print(f"gigaam-v4 {set_name}: {len(rows)} clips in {sec:.1f}s ({rec['seconds_per_audio_hour']:.0f} s/audio-h)", flush=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
