#!/usr/bin/env python3
"""Recognize test sets with Ultra, or with trained weights, in PyTorch. eval.sh runs it.

    $TRAIN_PY server/recognize.py --out-dir DIR [--weights weights.pt] [--device cuda]
                                  [--batch-seconds 300] [--limit N] [--dry-run] SET...

A SET is FILE, a JSON list or JSON lines of clips with id, language, path (or audio) and
reference (or text; a set of sounds with no speech gives none, and its reference is empty), or FILE:KEY, the list under KEY of a file in the scorecard's input format
(one list per set), such as ~/.openramble/voice/boards/ru/inputs.json:ruls. The set is named
KEY, or FILE's name, or NAME when it is given as NAME=FILE or NAME=FILE:KEY, which two files
with the same keys need (the crowd test and the crowd gate). The model is loaded once for all
the sets. A row of the project's manifest (data/manifest.py: audio, offset, duration) is read
through data/audio.py, from its offset, for its duration, at any sample rate.

The way step 3 of the pilot proved equal to the engine on 200 of 200 clips: the encoder with
kestrel's subsampler masks on --device, clips of similar length padded together up to
--batch-seconds of audio (a padded batch gives each clip's own output), and greedy TDT
decoding with kestrel's global symbol budget on the CPU. Full precision throughout, with
TF32 off, so the words are the engine's for the full-precision file.

For each set, in DIR: <set>.jsonl ({"id", "language", "text"} per clip), <set>.summary.json,
and <set>.clips.json, the clips under the set's name in the scorecard's input format, which
is what score.py reads.
"""
from __future__ import annotations

import argparse
import json
import sys
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))


def read_set(spec: str, limit: int) -> tuple[str, list[dict]]:
    """(the set's name, its clips) from FILE, FILE:KEY, or either after NAME=."""
    name = None
    if "=" in spec and not Path(spec).exists():
        name, spec = spec.split("=", 1)
    path, key = spec, None
    if not Path(spec).exists() and ":" in spec:
        path, key = spec.rsplit(":", 1)
    text = Path(path).expanduser().read_text()
    if key:
        clips = json.loads(text)[key]
    elif text.lstrip().startswith("["):
        clips = json.loads(text)
    else:
        clips = [json.loads(line) for line in text.splitlines() if line.strip()]
    silent = 0
    for clip in clips:
        clip.setdefault("path", clip.get("audio") or clip.get("audio_filepath"))
        if clip.get("reference") is None and clip.get("text") is None:
            clip["reference"], silent = "", silent + 1          # a recorded sound with no speech has no words to write
        clip.setdefault("reference", clip.get("text"))
        clip.setdefault("language", "none")
        if not clip.get("id") or not clip.get("path"):
            raise ValueError(f"{spec}: every clip needs id and path: {json.dumps(clip, ensure_ascii=False)[:200]}")
    if silent and silent != len(clips):
        raise ValueError(f"{spec}: {silent} of {len(clips)} clips have no reference; a set has one for every clip or for none")
    return name or key or Path(path).stem, clips[:limit] if limit else clips


def load(clip: dict):
    """A clip's samples at 16 kHz: a manifest row from its offset for its duration, any other clip whole."""
    import ultra

    if "offset" in clip and clip.get("duration"):
        from data.audio import read_clip

        return read_clip(str(clip["path"]), float(clip["offset"]), int(round(float(clip["duration"]) * 16000)))
    return ultra.load_wav(clip["path"])


def batches(clips: list[dict], seconds: list[float], budget: float) -> list[list[int]]:
    """Indices of clips of similar length; each batch's padded audio stays within the budget."""
    out, current = [], []
    for index in sorted(range(len(clips)), key=lambda i: seconds[i]):
        if current and (len(current) + 1) * seconds[index] > budget:
            out.append(current)
            current = []
        current.append(index)
    return out + ([current] if current else [])


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("sets", nargs="+", help="FILE or FILE:KEY")
    parser.add_argument("--out-dir", type=Path, required=True)
    parser.add_argument("--weights", type=Path, default=None, help="a state_dict (train.py --save-weights); default Ultra itself")
    parser.add_argument("--device", default="cuda", choices=["cuda", "cpu", "mps"])
    parser.add_argument("--batch-seconds", type=float, default=300.0, help="padded audio per encoder batch")
    parser.add_argument("--limit", type=int, default=0, help="only the first N clips of each set")
    parser.add_argument("--dry-run", action="store_true", help="read the sets and check their files; load no model, write nothing")
    args = parser.parse_args()

    sets = [read_set(spec, args.limit) for spec in args.sets]
    names = [name for name, _ in sets]
    if len(set(names)) != len(names):
        sys.exit(f"two sets have the same name: {names}")
    plan = {"sets": {name: {"clips": len(clips), "languages": sorted({str(c.get("language")) for c in clips}),
                            "audio_files_missing": sum(not Path(c["path"]).exists() for c in clips)}
                     for name, clips in sets},
            "weights": str(args.weights) if args.weights else "Ultra", "device": args.device, "out_dir": str(args.out_dir)}
    missing = sum(entry["audio_files_missing"] for entry in plan["sets"].values())
    if args.weights and not args.weights.exists():
        sys.exit(f"--weights {args.weights} does not exist")
    if args.dry_run or missing:
        print(json.dumps(plan, indent=1))
        if missing:
            sys.exit(f"{missing} audio files are missing")
        return 0

    import soundfile
    import torch

    import ultra

    ultra.setup_torch()
    ultra.quiet_nemo()
    torch.backends.cuda.matmul.allow_tf32 = False
    torch.backends.cudnn.allow_tf32 = False
    device = torch.device(args.device)
    started = time.perf_counter()
    model, _ = ultra.load_ultra()
    weights = None
    if args.weights:
        state = torch.load(args.weights, map_location="cpu", weights_only=True)
        if isinstance(state, dict) and isinstance(state.get("model"), dict):
            state = state["model"]
        loaded = model.load_state_dict(state, strict=False)
        weights = {"file": str(args.weights), "tensors": len(state), "matched": len(set(state) & set(model.state_dict())),
                   "missing": len(loaded.missing_keys), "unexpected": len(loaded.unexpected_keys)}
        if not weights["matched"]:
            sys.exit(f"no tensor of {args.weights} has a name the model knows")
        del state
    model.eval()
    model.encoder.to(device)
    # On Apple Silicon, MPS host-sync overhead makes batched CPU TDT decode 3.4x faster than MPS (1.4s vs 4.8s / 200 clips).
    decode_device = torch.device("cpu") if device.type == "mps" else device
    model.decoder.to(decode_device)
    model.joint.to(decode_device)
    load_seconds = time.perf_counter() - started
    args.out_dir.mkdir(parents=True, exist_ok=True)

    for name, clips in sets:
        set_started = time.perf_counter()
        seconds = [clip.get("duration_seconds") or clip.get("duration") or soundfile.info(clip["path"]).duration
                   for clip in clips]
        texts: dict[int, str] = {}
        encoder_seconds = decode_seconds = 0.0
        if device.type == "cuda":
            torch.cuda.reset_peak_memory_stats()
        with torch.no_grad():
            for batch in batches(clips, seconds, args.batch_seconds):
                waves = [load(clips[i]) for i in batch]
                feats, feat_len = ultra.features(model, waves, device)
                t0 = time.perf_counter()
                encoded, encoded_len = ultra.encode(model, feats, feat_len, masking="kestrel")
                if device.type == "cuda":
                    torch.cuda.synchronize()
                if decode_device != device:
                    encoded, encoded_len = encoded.to(decode_device), encoded_len.to(decode_device)
                t1 = time.perf_counter()
                token_lists = ultra.greedy_tdt_batch(model, encoded, encoded_len, "global")
                if decode_device.type == "cuda":
                    torch.cuda.synchronize()
                for index, tokens in zip(batch, token_lists):
                    texts[index] = ultra.text_of(model, tokens)
                encoder_seconds += t1 - t0
                decode_seconds += time.perf_counter() - t1
        out = args.out_dir / f"{name}.jsonl"
        out.write_text("".join(json.dumps({"id": clip["id"], "language": clip.get("language"), "text": texts[i]},
                                          ensure_ascii=False) + "\n" for i, clip in enumerate(clips)))
        out.with_suffix(".clips.json").write_text(json.dumps({name: clips}, ensure_ascii=False) + "\n")
        audio, wall = sum(seconds), time.perf_counter() - set_started
        summary = {"set": name, "clips": len(clips), "weights": weights or "Ultra", "device": args.device,
                   "audio_hours": audio / 3600, "model_load_seconds": load_seconds, "wall_seconds": wall,
                   "encoder_seconds": encoder_seconds, "decode_seconds": decode_seconds,
                   "audio_hours_per_hour": audio / wall if wall else None, "torch": torch.__version__,
                   "gpu": torch.cuda.get_device_name(0) if device.type == "cuda" else None,
                   "peak_cuda_bytes": torch.cuda.max_memory_allocated() if device.type == "cuda" else None}
        out.with_suffix(".summary.json").write_text(json.dumps(summary, indent=1) + "\n")
        print(f"{name}: {len(clips)} clips, {audio / 3600:.2f} h in {wall:.0f} s (encoder {encoder_seconds:.0f} s, "
              f"decoding {decode_seconds:.0f} s)", flush=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
