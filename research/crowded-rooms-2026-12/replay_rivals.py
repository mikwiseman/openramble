#!/usr/bin/env python3
"""Audio-SHA-256-verified GPU and native-engine replay runner for Crowded-Rooms.

Scores every pre-declared open model on the exact same sealed WAVs, supporting
multi-GPU sharding (--shard-index / --num-shards), safe resume (--resume), and
shard merging (--merge-shards).

Supported models / backends:
  - whisper:    openai/whisper-large-v3, openai/whisper-large-v3-turbo,
                TheStageAI/thewhisper-large-v3-turbo
  - parakeet:   nvidia/parakeet-tdt-0.6b-v3, moondream/parakeet-ultra
  - qwen3_asr:  Qwen/Qwen3-ASR-1.7B
  - cohere:     CohereLabs/cohere-transcribe
  - ore_cli:    openramble-voice-v3, openramble-voice-v4, or any GGUF candidate

Usage (single GPU or sharded across 8x H100):
    CUDA_VISIBLE_DEVICES=0 python3 replay_rivals.py \\
      --root /mnt/data/crowded-rooms/sealed \\
      --model openai/whisper-large-v3-turbo \\
      --device cuda --batch 16 \\
      --shard-index 0 --num-shards 8 \\
      --out /mnt/data/evals/whisper-turbo.shard0.jsonl

    python3 replay_rivals.py --merge-shards /mnt/data/evals/whisper-turbo.shard*.jsonl \\
      --out /mnt/data/evals/whisper-turbo.jsonl
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import subprocess
import sys
import tempfile
import time
import wave
from pathlib import Path

HERE = Path(__file__).resolve().parent
if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))

from spec import SAMPLE_RATE, SUITE_BY_NAME  # noqa: E402


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def detect_backend(model_id: str, ore_cli: Path | None) -> str:
    low = model_id.lower()
    if ore_cli is not None or low.endswith(".gguf") or "openramble-voice" in low:
        return "ore_cli"
    if "whisper" in low:
        return "whisper"
    if "parakeet" in low:
        return "parakeet"
    if "qwen3-asr" in low or "qwen-asr" in low:
        return "qwen3_asr"
    if "cohere" in low:
        return "cohere"
    raise ValueError(f"Cannot infer backend for {model_id!r}; pass --backend explicitly")


def load_manifest_clips(root: Path, suites: list[str] | None = None) -> list[dict]:
    pub = root / "manifest.public.json"
    man_path = pub if pub.exists() else root / "manifest.json"
    if not man_path.exists():
        raise FileNotFoundError(f"Neither manifest.public.json nor manifest.json found under {root}")
    manifest = json.loads(man_path.read_text(encoding="utf-8"))
    out: list[dict] = []
    wanted = set(suites) if suites else None
    for sname in sorted(manifest["suites"]):
        if wanted is not None and sname not in wanted:
            continue
        for row in manifest["suites"][sname]:
            out.append({**row, "suite": sname})
    return out


def select_shard(clips: list[dict], shard_index: int, num_shards: int) -> list[dict]:
    """Deterministic round-robin sharding so long and short suites balance across GPUs."""
    if num_shards < 1 or not (0 <= shard_index < num_shards):
        raise ValueError(f"Invalid shard {shard_index}/{num_shards}")
    return [c for i, c in enumerate(clips) if i % num_shards == shard_index]


def load_completed_ids(out_path: Path) -> dict[str, str]:
    """Return {clip_id: audio_sha256} for already-completed rows when resuming."""
    done: dict[str, str] = {}
    if not out_path.exists():
        return done
    for line in out_path.read_text(encoding="utf-8").splitlines():
        if not line.strip():
            continue
        obj = json.loads(line)
        if obj.get("id") and obj.get("audio_sha256") and obj.get("status") in ("ok", "success"):
            done[obj["id"]] = obj["audio_sha256"]
    return done


def verify_clip_audio(root: Path, clip: dict) -> Path:
    wav_path = root / clip["relpath"]
    if wav_path.is_symlink() or not wav_path.is_file():
        raise FileNotFoundError(f"Missing audio file {wav_path}")
    actual = sha256_file(wav_path)
    if actual != clip["audio_sha256"]:
        raise ValueError(
            f"Audio SHA-256 mismatch for {clip['id']}: expected {clip['audio_sha256'][:12]}, got {actual[:12]}"
        )
    return wav_path


def _read_pcm16_float32(path: Path):
    import numpy as np

    with wave.open(str(path), "rb") as w:
        sr = w.getframerate()
        if sr != SAMPLE_RATE or w.getnchannels() != 1 or w.getsampwidth() != 2:
            raise ValueError(f"{path}: expected 16 kHz mono PCM-16 WAV")
        raw = w.readframes(w.getnframes())
    return np.frombuffer(raw, dtype="<i2").astype(np.float32) / 32768.0


def build_ore_cli_command(ore_cli: Path, model_path: Path, list_path: Path, threads: int) -> list[str]:
    return [str(ore_cli.resolve()), "dump", str(model_path.resolve()), str(list_path.resolve()), str(threads)]


def parse_ore_dump_line(line: str) -> tuple[str, str]:
    parts = line.split("\t")
    if len(parts) < 2 or parts[1] in ("FAILED", "UNREADABLE"):
        raise RuntimeError(f"Invalid ore-cli dump line: {line!r}")
    return parts[0], parts[1]


def run_ore_cli(
    *,
    root: Path,
    clips: list[dict],
    ore_cli: Path,
    model_path: Path,
    threads: int,
    beam: int,
    provenance: dict,
    out_file,
) -> int:
    """Batch-decode clips via shipping native `ore-cli dump` with exact SHA-256 verification."""
    env = os.environ.copy()
    env["ORE_WHOLE"] = "1"
    env["ORE_BEAM"] = str(beam)
    verified_paths: list[Path] = []
    by_name: dict[str, dict] = {}
    for clip in clips:
        p = verify_clip_audio(root, clip)
        if p.name in by_name:
            raise ValueError(f"Duplicate audio basename {p.name} inside batch")
        by_name[p.name] = clip
        verified_paths.append(p)

    t0 = time.monotonic()
    with tempfile.TemporaryDirectory() as td:
        lst = Path(td) / "clips.list"
        lst.write_text("\n".join(str(p) for p in verified_paths) + "\n", encoding="utf-8")
        cmd = build_ore_cli_command(ore_cli, model_path, lst, threads)
        proc = subprocess.run(cmd, env=env, capture_output=True, text=True, check=True)
    elapsed = max(time.monotonic() - t0, 1e-6)
    per_clip_s = round(elapsed / max(len(clips), 1), 6)

    emitted = 0
    for line in proc.stdout.splitlines():
        if not line.strip():
            continue
        fname, text = parse_ore_dump_line(line)
        clip = by_name[fname]
        rec = {
            "id": clip["id"],
            "suite": clip["suite"],
            "audio_sha256": clip["audio_sha256"],
            "text": text,
            "status": "ok",
            "exit_code": 0,
            "decoded_seconds": per_clip_s,
            **provenance,
        }
        out_file.write(json.dumps(rec, ensure_ascii=False) + "\n")
        out_file.flush()
        emitted += 1
    if emitted != len(clips):
        raise RuntimeError(f"ore-cli emitted {emitted} rows for {len(clips)} clips")
    return emitted


def run_hf_whisper_or_cohere(
    *,
    root: Path,
    clips: list[dict],
    model_ref: str,
    backend: str,
    device: str,
    batch_size: int,
    offline: bool,
    provenance: dict,
    out_file,
) -> int:
    import torch
    from transformers import AutoModelForSpeechSeq2Seq, AutoProcessor

    dtype = torch.bfloat16 if device == "cuda" else torch.float32
    opts = dict(local_files_only=offline, trust_remote_code=False)
    processor = AutoProcessor.from_pretrained(model_ref, **opts)
    model = AutoModelForSpeechSeq2Seq.from_pretrained(model_ref, dtype=dtype, **opts).eval().to(device)

    emitted = 0
    # Group by language hint so every batch has uniform generation kwargs.
    # Monolingual speech suites pass language hint; multi-language/non-speech suites auto-detect.
    grouped: dict[str | None, list[dict]] = {}
    for c in clips:
        lang = c.get("language")
        hint = lang if lang in ("en", "ru", "el", "es", "de", "fr") else None
        grouped.setdefault(hint, []).append(c)

    with torch.inference_mode():
        for lang_hint, bucket in grouped.items():
            for i in range(0, len(bucket), batch_size):
                part = bucket[i: i + batch_size]
                wavs = [_read_pcm16_float32(verify_clip_audio(root, c)) for c in part]
                t0 = time.monotonic()
                inputs = processor(
                    wavs,
                    sampling_rate=SAMPLE_RATE,
                    return_tensors="pt",
                    return_attention_mask=True,
                    padding="max_length" if backend == "whisper" else True,
                )
                inputs = inputs.to(device=device, dtype=dtype)
                gen_kwargs: dict = dict(do_sample=False, num_beams=1)
                if backend == "whisper":
                    gen_kwargs["task"] = "transcribe"
                    if lang_hint is not None:
                        gen_kwargs["language"] = lang_hint
                elif backend == "cohere" and lang_hint is not None:
                    gen_kwargs["language"] = lang_hint
                out_ids = model.generate(**inputs, **gen_kwargs)
                texts = processor.batch_decode(out_ids, skip_special_tokens=True)
                dt = max(time.monotonic() - t0, 1e-6) / len(part)
                for c, text in zip(part, texts, strict=True):
                    rec = {
                        "id": c["id"],
                        "suite": c["suite"],
                        "audio_sha256": c["audio_sha256"],
                        "text": text.strip(),
                        "status": "ok",
                        "exit_code": 0,
                        "decoded_seconds": round(dt, 6),
                        "language_hint": lang_hint,
                        **provenance,
                    }
                    out_file.write(json.dumps(rec, ensure_ascii=False) + "\n")
                    emitted += 1
                out_file.flush()
    return emitted


def run_parakeet(
    *,
    root: Path,
    clips: list[dict],
    model_ref: str,
    device: str,
    batch_size: int,
    offline: bool,
    provenance: dict,
    out_file,
) -> int:
    """Run Parakeet TDT (nvidia/parakeet-tdt-0.6b-v3 or moondream/parakeet-ultra) via NeMo or Transformers."""
    import torch

    # Prefer Transformers AutoModelForTDT when weights are HF safetensors; else NeMo ASRModel.
    use_nemo = str(model_ref).endswith(".nemo")
    if not use_nemo:
        try:
            from transformers import AutoModelForTDT, AutoProcessor

            dtype = torch.bfloat16 if device == "cuda" else torch.float32
            opts = dict(local_files_only=offline, trust_remote_code=False)
            processor = AutoProcessor.from_pretrained(model_ref, **opts)
            model = AutoModelForTDT.from_pretrained(model_ref, dtype=dtype, **opts).eval().to(device)
            emitted = 0
            with torch.inference_mode():
                for i in range(0, len(clips), batch_size):
                    part = clips[i: i + batch_size]
                    wavs = [_read_pcm16_float32(verify_clip_audio(root, c)) for c in part]
                    t0 = time.monotonic()
                    inputs = processor(wavs, sampling_rate=SAMPLE_RATE, return_tensors="pt", return_attention_mask=True)
                    inputs = inputs.to(device=device, dtype=dtype)
                    pred = model.generate(**inputs)
                    texts = processor.batch_decode(pred, skip_special_tokens=True)
                    dt = max(time.monotonic() - t0, 1e-6) / len(part)
                    for c, text in zip(part, texts, strict=True):
                        rec = {
                            "id": c["id"],
                            "suite": c["suite"],
                            "audio_sha256": c["audio_sha256"],
                            "text": text.strip(),
                            "status": "ok",
                            "exit_code": 0,
                            "decoded_seconds": round(dt, 6),
                            **provenance,
                        }
                        out_file.write(json.dumps(rec, ensure_ascii=False) + "\n")
                        emitted += 1
                    out_file.flush()
            return emitted
        except Exception:
            use_nemo = True

    import nemo.collections.asr as nemo_asr

    asr = (
        nemo_asr.models.ASRModel.restore_from(model_ref, map_location=device)
        if Path(model_ref).is_file()
        else nemo_asr.models.ASRModel.from_pretrained(model_ref, map_location=device)
    ).eval()
    emitted = 0
    for i in range(0, len(clips), batch_size):
        part = clips[i: i + batch_size]
        paths = [str(verify_clip_audio(root, c)) for c in part]
        t0 = time.monotonic()
        hyps = asr.transcribe(paths, batch_size=len(paths), verbose=False)
        dt = max(time.monotonic() - t0, 1e-6) / len(part)
        for c, hyp in zip(part, hyps, strict=True):
            text = hyp.text if hasattr(hyp, "text") else str(hyp)
            rec = {
                "id": c["id"],
                "suite": c["suite"],
                "audio_sha256": c["audio_sha256"],
                "text": text.strip(),
                "status": "ok",
                "exit_code": 0,
                "decoded_seconds": round(dt, 6),
                **provenance,
            }
            out_file.write(json.dumps(rec, ensure_ascii=False) + "\n")
            emitted += 1
        out_file.flush()
    return emitted


def run_qwen3_asr(
    *,
    root: Path,
    clips: list[dict],
    model_ref: str,
    device: str,
    batch_size: int,
    provenance: dict,
    out_file,
) -> int:
    import torch
    from qwen_asr import Qwen3ASRModel

    dtype = torch.bfloat16 if device == "cuda" else torch.float32
    model = Qwen3ASRModel.from_pretrained(model_ref, dtype=dtype, device_map=device)
    emitted = 0
    for i in range(0, len(clips), batch_size):
        part = clips[i: i + batch_size]
        paths = [str(verify_clip_audio(root, c)) for c in part]
        t0 = time.monotonic()
        results = model.transcribe(audio=paths, language=None)
        dt = max(time.monotonic() - t0, 1e-6) / len(part)
        for c, res in zip(part, results, strict=True):
            text = res.text if hasattr(res, "text") else str(res)
            rec = {
                "id": c["id"],
                "suite": c["suite"],
                "audio_sha256": c["audio_sha256"],
                "text": text.strip(),
                "status": "ok",
                "exit_code": 0,
                "decoded_seconds": round(dt, 6),
                **provenance,
            }
            out_file.write(json.dumps(rec, ensure_ascii=False) + "\n")
            emitted += 1
        out_file.flush()
    return emitted


def merge_shards(shard_paths: list[Path], out_path: Path) -> int:
    """Merge sharded JSONL outputs into one deterministic, deduplicated JSONL file."""
    merged: dict[str, dict] = {}
    for sp in shard_paths:
        for lineno, line in enumerate(sp.read_text(encoding="utf-8").splitlines(), 1):
            if not line.strip():
                continue
            obj = json.loads(line)
            cid = obj.get("id")
            if not cid:
                raise ValueError(f"{sp}:{lineno}: missing 'id'")
            if cid in merged:
                if merged[cid]["audio_sha256"] != obj.get("audio_sha256"):
                    raise ValueError(f"Conflicting audio_sha256 for duplicate clip {cid}")
                continue
            merged[cid] = obj
    out_path.parent.mkdir(parents=True, exist_ok=True)
    with out_path.open("w", encoding="utf-8") as f:
        for cid in sorted(merged):
            f.write(json.dumps(merged[cid], ensure_ascii=False) + "\n")
    return len(merged)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, help="Benchmark split directory (contains manifest.public.json)")
    parser.add_argument("--model", type=str, help="HF model ID or local weights / GGUF path")
    parser.add_argument("--model-name", type=str, help="Canonical rival name recorded in provenance")
    parser.add_argument("--backend", choices=("auto", "whisper", "parakeet", "qwen3_asr", "cohere", "ore_cli"),
                        default="auto")
    parser.add_argument("--ore-cli", type=Path, help="Path to native ore-cli binary (for ore_cli backend)")
    parser.add_argument("--device", choices=("cuda", "cpu"), default="cuda")
    parser.add_argument("--batch", type=int, default=8)
    parser.add_argument("--threads", type=int, default=4, help="CPU threads for ore-cli")
    parser.add_argument("--beam", type=int, default=1, help="Beam width for ore-cli")
    parser.add_argument("--suites", nargs="+", help="Optional subset of suites to replay")
    parser.add_argument("--shard-index", type=int, default=0)
    parser.add_argument("--num-shards", type=int, default=1)
    parser.add_argument("--offline", action="store_true", help="Force local_files_only=True")
    parser.add_argument("--resume", action="store_true", help="Skip clip IDs already completed in --out")
    parser.add_argument("--limit", type=int, help="Optional smoke limit (never use for leaderboard runs)")
    parser.add_argument("--merge-shards", type=Path, nargs="+", help="Merge shard JSONLs into --out and exit")
    parser.add_argument("--out", type=Path, required=True, help="Output JSONL path")
    args = parser.parse_args(argv)

    if args.merge_shards:
        n = merge_shards(args.merge_shards, args.out)
        print(json.dumps({"status": "merged", "clips": n, "out": str(args.out)}))
        return 0

    if not args.root or not args.model:
        parser.error("--root and --model are required unless --merge-shards is used")

    if args.offline:
        os.environ.update(HF_HUB_OFFLINE="1", HF_HUB_DISABLE_TELEMETRY="1")

    backend = detect_backend(args.model, args.ore_cli) if args.backend == "auto" else args.backend
    all_clips = load_manifest_clips(args.root, suites=args.suites)
    shard_clips = select_shard(all_clips, args.shard_index, args.num_shards)
    if args.limit is not None:
        shard_clips = shard_clips[: args.limit]

    completed = load_completed_ids(args.out) if args.resume else {}
    pending = [c for c in shard_clips if completed.get(c["id"]) != c["audio_sha256"]]

    provenance = {
        "model": args.model_name or args.model,
        "model_ref": args.model,
        "backend": backend,
        "device": "cpu" if backend == "ore_cli" else args.device,
        "lock": "off",
        "runner_sha256": sha256_file(Path(__file__)),
    }
    args.out.parent.mkdir(parents=True, exist_ok=True)
    mode = "a" if args.resume else "w"
    with args.out.open(mode, encoding="utf-8") as out_f:
        if not pending:
            emitted = 0
        elif backend == "ore_cli":
            if not args.ore_cli:
                parser.error("--ore-cli is required for ore_cli backend")
            emitted = run_ore_cli(
                root=args.root,
                clips=pending,
                ore_cli=args.ore_cli,
                model_path=Path(args.model),
                threads=args.threads,
                beam=args.beam,
                provenance=provenance,
                out_file=out_f,
            )
        elif backend in ("whisper", "cohere"):
            emitted = run_hf_whisper_or_cohere(
                root=args.root,
                clips=pending,
                model_ref=args.model,
                backend=backend,
                device=args.device,
                batch_size=args.batch,
                offline=args.offline,
                provenance=provenance,
                out_file=out_f,
            )
        elif backend == "parakeet":
            emitted = run_parakeet(
                root=args.root,
                clips=pending,
                model_ref=args.model,
                device=args.device,
                batch_size=args.batch,
                offline=args.offline,
                provenance=provenance,
                out_file=out_f,
            )
        elif backend == "qwen3_asr":
            emitted = run_qwen3_asr(
                root=args.root,
                clips=pending,
                model_ref=args.model,
                device=args.device,
                batch_size=args.batch,
                provenance=provenance,
                out_file=out_f,
            )
        else:
            raise ValueError(f"Unsupported backend {backend!r}")

    print(json.dumps({
        "status": "ok",
        "backend": backend,
        "shard": f"{args.shard_index}/{args.num_shards}",
        "skipped_resumed": len(shard_clips) - len(pending),
        "emitted": emitted,
        "out": str(args.out),
    }))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
