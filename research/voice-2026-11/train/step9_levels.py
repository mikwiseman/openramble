#!/usr/bin/env python3
"""Step 9, the loudness test: the same 40 mixed clips with both utterances at one level.

In the frozen FLEURS set the English recordings are on average 16 dB quieter than the
Russian ones, and the whole-clip pass drops English mostly where it is the quieter of
the two. Here every utterance is scaled to the same level (-30 dBFS RMS, never above
full scale) before the two are joined with 0.5 s of digital silence. Conditions a, c
and d as in step9_mixed.py.

    $TRAIN_PY step9_levels.py
    $TRAIN_PY engine_run.py asr-bench --model-dir $TRAIN_ROOT/shipped-link \
        --manifest $TRAIN_ROOT/out/step9/levels-manifest.json --out $TRAIN_ROOT/out/step9/asr-bench-levels.jsonl
    uv run --quiet --with jiwer==4.0.0 python step9_score.py --rows $TRAIN_ROOT/out/step9/levels.jsonl \
        --engine $TRAIN_ROOT/out/step9/asr-bench-levels.jsonl --out results/step9_levels.json
"""
from __future__ import annotations

import json
import time

import numpy as np
import soundfile as sf
import torch

import ultra
from step9_mixed import FRAME_SAMPLES, encode_wave, join, pick_pairs

TARGET_DBFS = -30.0


def at_level(pcm: np.ndarray) -> np.ndarray:
    wave = pcm.astype(np.float64) / 32768.0
    rms = np.sqrt(np.mean(wave ** 2)) + 1e-12
    gain = min(10.0 ** (TARGET_DBFS / 20.0) / rms, 0.99 / (np.abs(wave).max() + 1e-12))
    return np.clip(np.round(wave * gain * 32768.0), -32768, 32767).astype(np.int16)


def main() -> int:
    ultra.setup_torch()
    ultra.quiet_nemo()
    model, _ = ultra.load_ultra()
    clips = {c["id"]: c for c in ultra.scorecard_inputs("fleurs")}
    pairs = pick_pairs(list(clips.values()))
    out = ultra.ROOT / "out" / "step9"
    (out / "clips-levels").mkdir(parents=True, exist_ok=True)
    text = lambda tokens: ultra.text_of(model, tokens)
    decode = lambda frames, **kw: ultra.greedy_tdt(model, frames, "global", **kw)
    rows, manifest = [], []
    started = time.perf_counter()
    with torch.no_grad():
        for pair in pairs:
            first, second = (at_level(sf.read(clips[pair[k]]["path"], dtype="int16")[0]) for k in ("first", "second"))
            wave = join(first, second, 0.5)
            name = f"{pair['pair']}-level"
            path = out / "clips-levels" / f"{name}.wav"
            sf.write(str(path), wave, ultra.SAMPLE_RATE, subtype="PCM_16")
            manifest.append({"id": name, "language": "mixed", "path": str(path)})
            frames = encode_wave(model, ultra.load_wav(path), "cpu")
            split = int(round((len(first) + int(round(0.5 * ultra.SAMPLE_RATE)) // 2) / FRAME_SAMPLES))
            conditions = {}
            tokens, times, _ = decode(frames, with_times=True)
            conditions["a"] = {"first": text([k for k, t in zip(tokens, times) if t < split]),
                               "second": text([k for k, t in zip(tokens, times) if t >= split]), "whole": text(tokens)}
            tokens, times, before = decode(frames, reset_at=split, with_times=True)
            conditions["c"] = {"first": text(tokens[:before]), "second": text(tokens[before:])}
            alone = [encode_wave(model, p.astype(np.float32) / 32768.0, "cpu") for p in (first, second)]
            conditions["d"] = {"first": text(decode(alone[0])), "second": text(decode(alone[1]))}
            rows.append({"id": name, **pair, "silence_seconds": 0.5, "conditions": conditions})
    (out / "levels.jsonl").write_text("".join(json.dumps(r, ensure_ascii=False) + "\n" for r in rows))
    (out / "levels-manifest.json").write_text(json.dumps(manifest, indent=1) + "\n")
    print(f"{len(rows)} rows in {out / 'levels.jsonl'}, {time.perf_counter() - started:.0f} s")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
