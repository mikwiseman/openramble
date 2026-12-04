#!/usr/bin/env python3
"""Step 9: which part of the model drops the second language?

Forty clips are built from the 200 frozen FLEURS clips: twenty are a Russian
utterance, digital silence, an English utterance; twenty are the other order. No
source utterance is used twice. Each joined clip is recognized five ways:

    a  whole clip: one encoder pass, one greedy TDT decode
    b  one encoder pass, then the two halves decoded separately, the second from a
       fresh predictor state (frames split at the middle of the silence)
    c  one encoder pass and one decode, with the predictor put back to its fresh
       state at the middle of the silence
    d  each utterance alone: its own encoder pass and decode (the upper bound)
    e  (extra) each utterance through the encoder alone, then ONE decode over both
       outputs laid end to end: the predictor carries its history across

a, b, c share the encoder's view of the whole clip; d and e do not. a and e let the
predictor remember the first language; b, c, d do not. Together they separate the
encoder from the predictor.

    $TRAIN_PY step9_mixed.py                  # builds the clips, runs a to e at 0.5 s, a and c at 1.0 and 0.25 s
    uv run --quiet --with jiwer==4.0.0 python step9_score.py

Decoding is what the shipped file is told to do: kestrel's subsampler masks and
kestrel's global symbol budget (step 3 shows this matches the engine on 200 of 200 clips).
"""
from __future__ import annotations

import argparse
import json
import time
from pathlib import Path

import numpy as np
import soundfile as sf
import torch

import ultra

FRAME_SAMPLES = 1280  # one encoder frame: 8 mel frames of 160 samples, 80 ms
LONGEST_SOURCE = 14.2  # seconds; two of these and one second of silence stay under 30 s


def pick_pairs(clips: list[dict]) -> list[dict]:
    """The first 40 short enough utterances of each language in the frozen order, each used once."""
    by_language = {language: sorted((c for c in clips if c["language"] == language
                                     and c["duration_seconds"] <= LONGEST_SOURCE), key=lambda c: c["rank"])[:40]
                   for language in ("ru", "en")}
    pairs = []
    for i in range(40):
        ru, en = by_language["ru"][i], by_language["en"][i]
        first, second = (ru, en) if i < 20 else (en, ru)
        pairs.append({"pair": f"{'ru_en' if i < 20 else 'en_ru'}-{i:02d}", "order": "ru_first" if i < 20 else "en_first",
                      "first": first["id"], "second": second["id"],
                      "first_language": first["language"], "second_language": second["language"]})
    return pairs


def join(first: np.ndarray, second: np.ndarray, silence_seconds: float) -> np.ndarray:
    gap = np.zeros(int(round(silence_seconds * ultra.SAMPLE_RATE)), dtype=np.int16)
    return np.concatenate([first, gap, second])


def encode_wave(model, wave: np.ndarray, device) -> torch.Tensor:
    feats, feat_len = ultra.features(model, [wave], device)
    encoded, encoded_len = ultra.encode(model, feats, feat_len, masking="kestrel")
    return encoded[0, : int(encoded_len[0])].to("cpu")


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--device", default="cpu", choices=["cpu", "mps"])
    parser.add_argument("--silences", default="0.5,1.0,0.25")
    args = parser.parse_args()
    ultra.setup_torch()
    ultra.quiet_nemo()
    model, _ = ultra.load_ultra()
    device = torch.device(args.device)
    model.encoder.to(device)

    clips = {c["id"]: c for c in ultra.scorecard_inputs("fleurs")}
    pairs = pick_pairs(list(clips.values()))
    out = ultra.ROOT / "out" / "step9"
    (out / "clips").mkdir(parents=True, exist_ok=True)
    silences = [float(x) for x in args.silences.split(",")]
    pcm = {key: sf.read(clips[key]["path"], dtype="int16")[0] for p in pairs for key in (p["first"], p["second"])}
    text = lambda tokens: ultra.text_of(model, tokens)
    decode = lambda frames, **kw: ultra.greedy_tdt(model, frames, "global", **kw)

    started = time.perf_counter()
    rows, manifest = [], []
    with torch.no_grad():
        # d and e: each utterance through the encoder alone.
        alone = {key: encode_wave(model, wave.astype(np.float32) / 32768.0, device) for key, wave in pcm.items()}
        for pair in pairs:
            first, second = pcm[pair["first"]], pcm[pair["second"]]
            for silence in silences:
                wave = join(first, second, silence)
                name = f"{pair['pair']}-s{int(round(silence * 1000)):04d}"
                path = out / "clips" / f"{name}.wav"
                sf.write(str(path), wave, ultra.SAMPLE_RATE, subtype="PCM_16")
                seconds = len(wave) / ultra.SAMPLE_RATE
                assert seconds < 30.0, name
                manifest.append({"id": name, "language": "mixed", "path": str(path), **pair, "silence_seconds": silence,
                                 "duration_seconds": seconds})
                frames = encode_wave(model, ultra.load_wav(path), device)
                middle = len(first) + int(round(silence * ultra.SAMPLE_RATE)) // 2
                split = int(round(middle / FRAME_SAMPLES))
                row = {"id": name, **pair, "silence_seconds": silence, "samples": len(wave),
                       "encoder_frames": int(frames.shape[0]), "split_frame": split, "conditions": {}}
                tokens, times, _ = decode(frames, with_times=True)
                row["conditions"]["a"] = {"first": text([k for k, t in zip(tokens, times) if t < split]),
                                          "second": text([k for k, t in zip(tokens, times) if t >= split]),
                                          "whole": text(tokens)}
                tokens, times, before = decode(frames, reset_at=split, with_times=True)
                row["conditions"]["c"] = {"first": text(tokens[:before]), "second": text(tokens[before:])}
                if silence == silences[0]:
                    row["conditions"]["b"] = {"first": text(decode(frames[:split])), "second": text(decode(frames[split:]))}
                    row["conditions"]["d"] = {"first": text(decode(alone[pair["first"]])),
                                              "second": text(decode(alone[pair["second"]]))}
                    edge = alone[pair["first"]].shape[0]
                    tokens, times, _ = decode(torch.cat([alone[pair["first"]], alone[pair["second"]]]), with_times=True)
                    row["conditions"]["e"] = {"first": text([k for k, t in zip(tokens, times) if t < edge]),
                                              "second": text([k for k, t in zip(tokens, times) if t >= edge])}
                rows.append(row)
            if len(rows) % (10 * len(silences)) == 0:
                print(f"{len(rows) // len(silences)}/{len(pairs)} pairs, {time.perf_counter() - started:.0f} s", flush=True)

    (out / "mixed.jsonl").write_text("".join(json.dumps(r, ensure_ascii=False) + "\n" for r in rows))
    (out / "manifest.json").write_text(json.dumps(manifest, ensure_ascii=False, indent=1) + "\n")
    # Which utterances went into which clip: small, public, kept with the code.
    results = Path(__file__).resolve().parent / "results"
    results.mkdir(exist_ok=True)
    (results / "step9_pairs.json").write_text(json.dumps(pairs, indent=1) + "\n")
    print(f"{len(rows)} rows in {out / 'mixed.jsonl'}, {time.perf_counter() - started:.0f} s")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
