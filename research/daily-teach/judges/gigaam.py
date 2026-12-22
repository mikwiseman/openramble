"""An independent text from GigaAM, on this Mac, on the processor.   gigaam.py MODEL_FOLDER LIST

LIST names one 16 kHz mono WAV of at most 20 seconds a line. Prints {"n": number of the line, "text": ...} for each. Needs a Python with torch,
torchaudio, transformers, sentencepiece, soundfile and omegaconf; the model lies in MODEL_FOLDER as published. Downloads nothing.
"""
import json
import os
import sys
import tempfile
import wave
from array import array
from pathlib import Path

cache = tempfile.TemporaryDirectory()
os.environ.update(HF_HUB_OFFLINE="1", TRANSFORMERS_OFFLINE="1", HF_HUB_DISABLE_TELEMETRY="1", HF_MODULES_CACHE=cache.name)
sys.path[:0] = [str(Path(__file__).resolve().parent.parent / p) for p in ("server", "")]

import torch  # noqa: E402

import small  # noqa: E402

torch.set_num_threads(int(os.environ.get("THREADS", "4")))
model = small.GigaAM(sys.argv[1], "cpu")
for n, path in enumerate(open(sys.argv[2], encoding="utf-8").read().splitlines()):
    with wave.open(path) as w:
        x = array("h", w.readframes(w.getnframes()))
    print(json.dumps({"n": n, "text": model.hear([x], "")[0]["spoken"]}, ensure_ascii=False), flush=True)
