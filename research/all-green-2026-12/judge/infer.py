#!/usr/bin/env python3
"""Offline teacher replay. Read public evaluation clips only. Stream JSONL to stdout."""
from __future__ import annotations

import argparse
import contextlib
import hashlib
import json
import os
import re
import sys
import time
from pathlib import Path

MANIFEST = "918aefc1d68c6d5bfa8df94b974eb7414adbc53d2bcc3786c121c8c6914478b0"
MEASURES = ("N2", "N1", "N3", "N5", "N6", "N6a", "quiet")
REVISIONS = {
    "openai/whisper-large-v3": "06f233fe06e710322aca913c1bc4249a0d71fce1",
    "openai/whisper-large-v3-turbo": "41f01f3fe87f28c78e2fbf8b568835947dd65ed9",
    "TheStageAI/thewhisper-large-v3-turbo": "6990767a4b1c15bd7d3a77ba6953236bc8acdb1d",
    "nvidia/parakeet-tdt-0.6b-v3": "541d1f99c6b0c3cd0b11a95167540bb8edefd82b",
}


def sha(file):
    with file.open("rb") as f:
        return hashlib.file_digest(f, "sha256").hexdigest()


def verify(folder, files):
    if {p.name for p in folder.iterdir()} != set(files):
        raise ValueError("Unexpected or missing file")
    for name, digest in files.items():
        p = folder / name
        if p.is_symlink() or not p.is_file() or sha(p) != digest:
            raise ValueError("Incorrect file or digest")


def validate(rows):
    seen = set()
    for r in rows:
        if (set(r) != {"measure", "id", "language", "audio_sha256", "frames"}
                or r["measure"] not in MEASURES or r["language"] not in ("en", "ru")
                or not re.fullmatch(r"[a-zA-Z0-9._-]+", r["id"])
                or not 0 < r["frames"] <= 480000
                or not re.fullmatch("[0-9a-f]{64}", r["audio_sha256"])
                or (r["measure"], r["id"]) in seen):
            raise ValueError("Invalid public clip or duplicate")
        seen.add((r["measure"], r["id"]))


def answers(rows, texts, provenance):
    if (not isinstance(texts, list) or len(texts) != len(rows)
            or any(not isinstance(t, str) or t.strip() in ("FAILED", "UNREADABLE") for t in texts)):
        raise ValueError("Invalid response batch")
    return [dict(row, **provenance, text=text) for row, text in zip(rows, texts, strict=True)]


def run(args, output):
    root, weights = args.root, args.weights
    if sha(root / "manifest.json") != MANIFEST:
        raise ValueError("Unexpected tests")
    rows = json.loads((root / "manifest.json").read_text())
    validate(rows)
    pin = weights / "_pinned.json"
    frozen = json.loads(pin.read_text())
    repo, revision = frozen["repo"], frozen["revision"]
    if repo not in REVISIONS or REVISIONS[repo] != revision:
        raise ValueError("Unexpected model revision")
    verify(weights, {**frozen["files"], pin.name: sha(pin)})
    selected = [r for m in args.measures for lang in args.languages for r in rows
                if r["measure"] == m and r["language"] == lang]
    if args.limit:
        selected = selected[:args.limit]
    if not selected or len({r["id"] for r in selected}) != len(selected):
        raise ValueError("Empty split or duplicates")
    import numpy as np
    import soundfile as sf
    import torch
    import transformers
    from transformers import AutoModelForSpeechSeq2Seq, AutoModelForTDT, AutoProcessor

    if transformers.__version__ != "5.27.1":
        raise RuntimeError("Pin transformers==5.27.1 for this protocol")
    if args.device == "cuda" and not torch.cuda.is_available():
        raise RuntimeError("Requested CUDA device unavailable")
    torch.set_num_threads(1)
    torch.manual_seed(20261213)
    dtype = torch.bfloat16 if args.device == "cuda" else torch.float32
    tdt = repo.startswith("nvidia/")
    model_type = AutoModelForTDT if tdt else AutoModelForSpeechSeq2Seq
    options = dict(local_files_only=True, trust_remote_code=False)
    processor = AutoProcessor.from_pretrained(str(weights), **options)
    model = model_type.from_pretrained(str(weights), dtype=dtype, use_safetensors=True,
                                      **options).eval().to(args.device)
    provenance = dict(repo=repo, revision=revision, model_files=sha(pin), runner=sha(Path(__file__)),
                      torch_version=torch.__version__, transformers_version=transformers.__version__,
                      dtype=str(dtype), device=args.device, batch=args.batch, language_hint=not tdt)
    print(json.dumps(provenance), file=sys.stderr, flush=True)
    count = 0
    started = time.monotonic()
    with torch.inference_mode():
        for measure in args.measures:
            for lang in args.languages:
                clips = [r for r in selected if r["language"] == lang and r["measure"] == measure]
                for i in range(0, len(clips), args.batch):
                    part = clips[i:i + args.batch]
                    audio = []
                    for r in part:
                        path = root / "audio" / (r["audio_sha256"] + ".wav")
                        if path.is_symlink() or sha(path) != r["audio_sha256"]:
                            raise ValueError("Recording changed")
                        samples, rate = sf.read(path, dtype="float32")
                        if rate != 16000 or samples.shape != (r["frames"],) or not np.isfinite(samples).all():
                            raise ValueError("Invalid waveform")
                        audio.append(samples)
                    kwargs = dict(sampling_rate=16000, return_tensors="pt", return_attention_mask=True)
                    if tdt:
                        inputs = processor(audio, **kwargs)
                        generation = {}
                    else:
                        inputs = processor(audio, padding="max_length", **kwargs)
                        generation = dict(language=lang, task="transcribe", do_sample=False, num_beams=1)
                    inputs.to(model.device, dtype=model.dtype)
                    prediction = model.generate(**inputs, return_dict_in_generate=True, **generation)
                    texts = processor.batch_decode(prediction.sequences, skip_special_tokens=True)
                    for item in answers(part, texts, provenance):
                        print(json.dumps(item, ensure_ascii=False), file=output, flush=True)
                        count += 1
                    print(f"{measure} {lang} {count}/{len(selected)} in {time.monotonic()-started:.1f}s",
                          file=sys.stderr, flush=True)
    if count != len(selected):
        raise ValueError("Incomplete run")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, required=True)
    parser.add_argument("--weights", type=Path, required=True)
    parser.add_argument("--device", choices=["cpu", "cuda"], required=True)
    parser.add_argument("--measures", choices=MEASURES, nargs="+", default=MEASURES)
    parser.add_argument("--languages", choices=["ru", "en"], nargs="+", default=["ru", "en"])
    parser.add_argument("--batch", type=int, default=1)
    parser.add_argument("--limit", type=int)
    args = parser.parse_args()
    if args.batch < 1 or (args.limit is not None and args.limit < 1):
        parser.error("Use positive limits")
    os.environ.update(HF_HUB_OFFLINE="1", HF_HUB_DISABLE_TELEMETRY="1", HF_HUB_DISABLE_PROGRESS_BARS="1",
                      TOKENIZERS_PARALLELISM="false", OMP_NUM_THREADS="1", OPENBLAS_NUM_THREADS="1")
    with contextlib.redirect_stdout(sys.stderr):
        run(args, sys.__stdout__)


if __name__ == "__main__":
    main()
