"""An independent text from a Whisper model, on this Mac.   whisper.py LANGUAGE MODEL_FOLDER LIST

LANGUAGE is "en" or "ru". LIST names one 16 kHz mono WAV of at most 20 seconds a line. Prints {"n": number of the line, "text": ...} for each.
Needs a Python with torch and transformers; the model lies in MODEL_FOLDER as published (model.safetensors, the configs and the tokenizer), for example
TheStageAI/thewhisper-large-v3-turbo. Downloads nothing.
"""
import json
import os
import sys
import wave
from array import array

os.environ.update(HF_HUB_OFFLINE="1", TRANSFORMERS_OFFLINE="1", HF_HUB_DISABLE_TELEMETRY="1")

import torch  # noqa: E402
from transformers import AutoProcessor, WhisperForConditionalGeneration  # noqa: E402

language, folder, names = sys.argv[1:4]
torch.set_num_threads(int(os.environ.get("THREADS", "4")))
device = "mps" if torch.backends.mps.is_available() else "cpu"
kind = torch.float16 if device == "mps" else torch.float32
processor = AutoProcessor.from_pretrained(folder)
model = WhisperForConditionalGeneration.from_pretrained(folder, torch_dtype=kind).to(device).eval()
with open(names, encoding="utf-8") as f:
    paths = f.read().splitlines()
for n, path in enumerate(paths):
    with wave.open(path) as w:
        x = array("h", w.readframes(w.getnframes()))
    heard = processor([s / 32768 for s in x], sampling_rate=16000, return_tensors="pt", return_attention_mask=True)
    with torch.inference_mode():
        said = model.generate(heard.input_features.to(device, kind), attention_mask=heard.attention_mask.to(device), language=language, task="transcribe",
                              num_beams=1, do_sample=False)
    print(json.dumps({"n": n, "text": processor.batch_decode(said, skip_special_tokens=True)[0].strip()}, ensure_ascii=False), flush=True)
