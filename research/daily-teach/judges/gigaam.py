"""An independent text from GigaAM, on this Mac, on the processor.   gigaam.py MODEL_FOLDER LIST

LIST names one 16 kHz mono WAV of at most 20 seconds a line. Prints {"n": number of the line, "text": ...} for each. Needs torch and
transformers; the model lies in MODEL_FOLDER as published (config.json, model.safetensors, modeling_gigaam.py). Downloads nothing.
"""
import json
import os
import sys
import tempfile
import wave

folder, listed = sys.argv[1:3]
cache = tempfile.TemporaryDirectory()
os.environ.update(HF_HUB_OFFLINE="1", TRANSFORMERS_OFFLINE="1", HF_HUB_DISABLE_TELEMETRY="1", HF_MODULES_CACHE=cache.name)

import numpy  # noqa: E402
import torch  # noqa: E402
import transformers.dynamic_module_utils as modules  # noqa: E402
import transformers.modeling_utils as models  # noqa: E402
from transformers import AutoModel  # noqa: E402

torch.set_num_threads(int(os.environ.get("THREADS", "4")))
# The model's own code was written for transformers 4.
modules.check_imports = lambda f: []
models.PreTrainedModel.get_init_context = classmethod(lambda cls, *a, **k: [])
models.PreTrainedModel.all_tied_weights_keys = {}
model = AutoModel.from_pretrained(folder, trust_remote_code=True).eval().float().model
with torch.inference_mode():
    for n, path in enumerate(open(listed, encoding="utf-8").read().splitlines()):
        with wave.open(path) as w:
            x = torch.from_numpy(numpy.frombuffer(w.readframes(w.getnframes()), "<i2").astype("float32") / 32768)[None]
        long = torch.tensor([x.shape[1]])
        got = model._decode(*model.forward(x, long, language=None), long, False)
        print(json.dumps({"n": n, "text": got["e2e"][0][0].strip()}, ensure_ascii=False), flush=True)
