#!/usr/bin/env python3
"""FluidVoice's Fluid Speech Pro in PyTorch, decoded greedily the way train/ultra.py decodes Ultra.

The file is FluidVoice-Labs/fluid-speech-pro `model.safetensors` (Transformers layout).
Its 723 tensors have the names and shapes of parakeet-tdt-0.6b-v3. FluidVoice's card
says of it: "The Transformers weights leave out the model's one small extra block and
decode greedily." So there is no extra block to write: the file loads into the v3
architecture through the same name mapping train/ultra.py uses for Ultra (the fork's
`_hf_to_nemo_key`). Nothing from FluidVoice is run, only its weights are read.

Decoding is ultra.greedy_tdt with the engine's settings (kestrel masks, one global
symbol budget). FluidVoice's leaderboard figures used beam search with 4 beams.

    source ../train/env.sh
    $TRAIN_PY fluid_pro.py --check            # load report and 40 FLEURS clips per language
    $TRAIN_PY fluid_pro.py --sets en,ru [--device mps]

Writes ~/.openramble/voice/teachers/out/fluid-speech-pro/<set>.jsonl and runs.json,
the same files run.py writes, so tally.py scores it like every other model.
"""
from __future__ import annotations

import argparse
import json
import sys
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent / "train"))  # ultra.py and its fetch.py come first
sys.path.append(str(HERE))

import torch  # noqa: E402

import ultra  # noqa: E402
from common import OUT, SETS, SETS_OF, TEACHERS, clips, duration, free_gb  # noqa: E402

WEIGHTS = TEACHERS / "fluid-speech-pro" / "model.safetensors"
NAME = "fluid-speech-pro"


def load(device: str):
    from safetensors.torch import load_file

    model = ultra.build_model()
    to_nemo = ultra.converter()._hf_to_nemo_key
    raw = load_file(str(WEIGHTS), device="cpu")
    state = {to_nemo(name): tensor.float() if tensor.is_floating_point() else tensor for name, tensor in raw.items()}
    result = model.load_state_dict(state, strict=False)
    expected = model.state_dict()
    report = {"file_tensors": len(raw), "loaded": len(set(expected) & set(state)),
              "missing": sorted(result.missing_keys), "unexpected": sorted(result.unexpected_keys),
              "shape_mismatches": sorted(k for k in set(expected) & set(state)
                                         if tuple(expected[k].shape) != tuple(state[k].shape))}
    model.eval()
    model.preprocessor.to("cpu")
    model.encoder.to(device)
    model.decoder.to(device)
    model.joint.to(device)
    return model, report


@torch.no_grad()
def recognize(model, paths: list[str], device: str, batch: int = 8) -> list[str]:
    order = sorted(range(len(paths)), key=lambda i: duration(paths[i]))
    texts = [""] * len(paths)
    for start in range(0, len(order), batch):
        chunk = order[start:start + batch]
        waves = [ultra.load_wav(paths[i]) for i in chunk]
        feats, feat_len = ultra.features(model, waves, device=device)
        encoded, encoded_len = ultra.encode(model, feats, feat_len, masking="kestrel")
        for row, i in enumerate(chunk):
            tokens = ultra.greedy_tdt(model, encoded[row, : int(encoded_len[row])], budget="global")
            texts[i] = ultra.text_of(model, tokens)
    return texts


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--sets", default="en,ru")
    parser.add_argument("--device", default="mps" if torch.backends.mps.is_available() else "cpu")
    parser.add_argument("--check", action="store_true", help="load report and 40 FLEURS clips per language")
    args = parser.parse_args()
    ultra.setup_torch()
    ultra.quiet_nemo()
    print(f"free memory {free_gb():.1f} GB, device {args.device}", flush=True)
    started = time.perf_counter()
    model, report = load(args.device)
    load_seconds = time.perf_counter() - started
    print(json.dumps(report, indent=1), flush=True)
    out_dir = OUT / (NAME + ("-check" if args.check else ""))
    out_dir.mkdir(parents=True, exist_ok=True)
    runs_file = out_dir / "runs.json"
    runs = json.loads(runs_file.read_text()) if runs_file.exists() else {}
    runs["_model"] = {"path": str(WEIGHTS), "bytes": WEIGHTS.stat().st_size, "load_report": report,
                      "load_seconds": load_seconds, "decoder": "ultra.greedy_tdt, kestrel masks, global budget"}
    names = ["en_fleurs", "ru_fleurs"] if args.check else [n for part in args.sets.split(",")
                                                          for n in SETS_OF.get(part, [part])]
    for set_name in names:
        if set_name in runs and not args.check:
            print(f"{set_name}: done before, skipped", flush=True)
            continue
        rows = clips(set_name)[:40] if args.check else clips(set_name)
        began = time.perf_counter()
        texts = recognize(model, [r["path"] for r in rows], args.device)
        if args.device == "mps":
            torch.mps.synchronize()
        seconds = time.perf_counter() - began
        with (out_dir / f"{set_name}.jsonl").open("w") as sink:
            for row, text in zip(rows, texts):
                sink.write(json.dumps({"id": row["id"], "language": SETS[set_name][2], "text": text},
                                      ensure_ascii=False) + "\n")
        audio = sum(duration(r["path"]) for r in rows)
        runs[set_name] = {"set": set_name, "clips": len(rows), "answered": len(rows), "backend": args.device,
                          "hint": False, "wall_seconds": seconds, "compute_seconds": seconds,
                          "audio_seconds": audio, "seconds_per_audio_hour": seconds / audio * 3600,
                          "peak_rss_bytes": ultra.peak_rss_bytes(), "mps_bytes": ultra.mps_bytes(),
                          "device": args.device, "decoder": "greedy"}
        runs_file.write_text(json.dumps(runs, indent=1) + "\n")
        print(f"{NAME} {set_name}: {len(rows)} clips, {seconds / audio * 3600:.0f} s per audio hour", flush=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
