#!/usr/bin/env python3
"""Fluid Speech Mini from FluidVoice's ONNX files, on the processor, with our own greedy TDT loop.

Nothing of FluidVoice's code runs: not its transcribe.py, not FluidAudio. Only its
four ONNX graphs run in onnxruntime from PyPI, and the decoding loop below is
written from the graphs' inputs and outputs and config.json:

    frontend.onnx  input_features [1, T, 128], attention_mask [1, T] -> hidden_states [1, F, 1024]
    encoder.onnx   hidden_states, length [1]                         -> encoder_out [1, F, 1024]
    decoder.onnx   token [1, 1], h_in, c_in [2, 1, 640]              -> decoder_out [1, 640], h_out, c_out
    joint.onnx     encoder_frame [1, 1024], decoder_out [1, 640]      -> logits [1, 8193 tokens + 5 durations]

The loop is train/ultra.py's greedy_tdt with the engine's single global symbol budget.
The decoder starts from the blank token, whose embedding row is the padding row.
Features come from mini_features.py (NeMo's v3 front end).

    ~/.openramble/voice/teachers/onnx-env/bin/python fluid_mini_onnx.py en_fleurs pink5_en voice5_en
"""
from __future__ import annotations

import json
import os
import resource
import sys
import time

import numpy as np
import onnxruntime as ort

from common import OUT, SETS, TEACHERS, clips, duration

FOLDER = TEACHERS / "fluid-speech-mini-onnx"
NAME = "fluid-speech-mini-onnx"
CONFIG = json.loads((FOLDER / "config.json").read_text())
BLANK = CONFIG["blank_token_id"]
DURATIONS = CONFIG["durations"]
MAX_SYMBOLS = CONFIG["max_symbols_per_step"]
THREADS = int(os.environ.get("TRAIN_THREADS", "6"))


def sessions():
    options = ort.SessionOptions()
    options.intra_op_num_threads = THREADS
    options.inter_op_num_threads = 1
    make = lambda name: ort.InferenceSession(str(FOLDER / name), options, providers=["CPUExecutionProvider"])
    return {name: make(f"{name}.onnx") for name in ("frontend", "encoder", "decoder", "joint")}


def pieces() -> list[str]:
    vocab = json.loads((FOLDER / "tokenizer.json").read_text())["model"]["vocab"]
    out = [""] * (max(vocab.values()) + 1)
    for piece, index in vocab.items():
        out[index] = piece
    return out


def recognize(s, vocab: list[str], features: np.ndarray) -> str:
    T = features.shape[0]
    hidden = s["frontend"].run(None, {"input_features": features[None].astype(np.float32),
                                      "attention_mask": np.ones((1, T), dtype=np.int64)})[0]
    frames = hidden.shape[1]
    encoded = s["encoder"].run(None, {"hidden_states": hidden, "length": np.array([frames], dtype=np.int64)})[0][0]
    h = np.zeros((2, 1, 640), dtype=np.float32)
    c = np.zeros((2, 1, 640), dtype=np.float32)
    last = BLANK
    pending = None
    tokens: list[int] = []
    t, remaining = 0, MAX_SYMBOLS * frames
    while t < frames and remaining > 0:
        if pending is None:
            out, h_next, c_next = s["decoder"].run(None, {"token": np.array([[last]], dtype=np.int64),
                                                          "h_in": h, "c_in": c})
            pending = (out, h_next, c_next)
        logits = s["joint"].run(None, {"encoder_frame": encoded[t:t + 1], "decoder_out": pending[0]})[0][0]
        token = int(logits[: BLANK + 1].argmax())
        skip = DURATIONS[int(logits[BLANK + 1:].argmax())]
        if token != BLANK:
            tokens.append(token)
            last, h, c = token, pending[1], pending[2]
            pending = None
        t += 1 if (token == BLANK and skip == 0) else skip
        remaining -= 1
    special = lambda p: p in ("<unk>", "<pad>") or (p.startswith("<|") and p.endswith("|>"))
    text = "".join(vocab[i] for i in tokens if not special(vocab[i])).replace("▁", " ")
    return " ".join(text.split())


def main() -> int:
    s = sessions()
    vocab = pieces()
    out_dir = OUT / NAME
    runs_file = out_dir / "runs.json"
    runs = json.loads(runs_file.read_text()) if runs_file.exists() else {}
    runs["_model"] = {"path": str(FOLDER), "bytes": sum(p.stat().st_size for p in FOLDER.glob("*.onnx*")),
                      "decoder": "own greedy TDT loop, global budget", "onnxruntime": ort.__version__}
    for set_name in sys.argv[1:]:
        features = np.load(out_dir / "features" / f"{set_name}.npz")
        rows = clips(set_name)
        began = time.perf_counter()
        texts = [recognize(s, vocab, features[row["id"]]) for row in rows]
        seconds = time.perf_counter() - began
        with (out_dir / f"{set_name}.jsonl").open("w") as sink:
            for row, text in zip(rows, texts):
                sink.write(json.dumps({"id": row["id"], "language": SETS[set_name][2], "text": text},
                                      ensure_ascii=False) + "\n")
        audio = sum(duration(r["path"]) for r in rows)
        runs[set_name] = {"set": set_name, "clips": len(rows), "answered": len(rows), "backend": "cpu (onnxruntime)",
                          "hint": False, "wall_seconds": seconds, "compute_seconds": seconds, "audio_seconds": audio,
                          "seconds_per_audio_hour": seconds / audio * 3600,
                          "max_rss_bytes": resource.getrusage(resource.RUSAGE_SELF).ru_maxrss,
                          "device": f"cpu, {THREADS} threads"}
        runs_file.write_text(json.dumps(runs, indent=1) + "\n")
        print(f"{NAME} {set_name}: {len(rows)} clips, {seconds / audio * 3600:.0f} s per audio hour", flush=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
