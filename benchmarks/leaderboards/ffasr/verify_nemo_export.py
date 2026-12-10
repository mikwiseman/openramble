#!/usr/bin/env python3
"""Verify a .nemo archive (or HF safetensors folder) for Treble FFASR submission.

Checks that a Parakeet TDT 0.6B v3 fine-tune exported as `.nemo` will load cleanly
in stock NeMo (`EncDecRNNTBPEModel.restore_from` with strict=True) on FFASR's L4
runner without a custom evaluator:
  1. Required tar members exist (model_config.yaml, model_weights.ckpt, tokenizer).
  2. No unexpected `vad_head.*` keys remain in model_weights.ckpt.
  3. Optional comparison against a reference `parakeet-tdt-0.6b-v3.nemo` verifies
     exact key set and tensor shape parity.
  4. Optional NaN/Inf scan across all floating-point tensors.
  5. Optional live NeMo restore and transcript parity check against `ore-cli`.

Usage:
    python3 benchmarks/leaderboards/ffasr/verify_nemo_export.py --nemo model.nemo
    python3 benchmarks/leaderboards/ffasr/verify_nemo_export.py --safetensors-dir /path/to/hf-folder
"""
from __future__ import annotations

import argparse
import io
import json
import subprocess
import sys
import tarfile
from pathlib import Path

REQUIRED_MEMBER_SUFFIXES = (
    "model_config.yaml",
    "model_weights.ckpt",
    "tokenizer.model",
    "vocab.txt",
)

FORBIDDEN_KEY_PREFIXES = ("vad_head.", "vad.")


def inspect_tar_members(nemo_path: Path) -> tuple[list[str], list[str]]:
    errors: list[str] = []
    with tarfile.open(nemo_path, "r:*") as tf:
        names = [m.name for m in tf.getmembers() if m.isfile()]
    for suffix in REQUIRED_MEMBER_SUFFIXES:
        if not any(n.endswith(suffix) for n in names):
            errors.append(f"Missing required archive member ending with {suffix!r}.")
    return names, errors


def load_ckpt_from_nemo(nemo_path: Path) -> dict:
    try:
        import torch
    except ImportError as exc:
        raise SystemExit(
            "PyTorch is required to inspect model_weights.ckpt inside a .nemo archive. "
            "Run inside the training venv or pass --structure-only."
        ) from exc

    with tarfile.open(nemo_path, "r:*") as tf:
        member = next((m for m in tf.getmembers() if m.name.endswith("model_weights.ckpt")), None)
        if member is None:
            raise SystemExit(f"No model_weights.ckpt found inside {nemo_path}")
        raw = tf.extractfile(member).read()
    return torch.load(io.BytesIO(raw), map_location="cpu", weights_only=True)


def verify_state_dict(
    state: dict,
    ref_state: dict | None,
    check_finite: bool,
) -> tuple[dict, list[str]]:
    import torch

    errors: list[str] = []
    forbidden = sorted(k for k in state if k.startswith(FORBIDDEN_KEY_PREFIXES))
    if forbidden:
        errors.append(
            f"Found {len(forbidden)} forbidden keys that break stock NeMo strict loading "
            f"(first 5: {forbidden[:5]}). Strip vad_head.* before packing .nemo."
        )

    dtypes: dict[str, int] = {}
    non_finite: list[str] = []
    total_params = 0
    for k, v in state.items():
        if not isinstance(v, torch.Tensor):
            continue
        dtypes[str(v.dtype)] = dtypes.get(str(v.dtype), 0) + 1
        total_params += v.numel()
        if check_finite and v.is_floating_point():
            if not bool(torch.isfinite(v).all()):
                non_finite.append(k)
    if non_finite:
        errors.append(f"Non-finite (NaN/Inf) values in {len(non_finite)} tensors: {non_finite[:5]}")

    diff_summary: dict = {}
    if ref_state is not None:
        ref_keys = set(ref_state)
        cand_keys = set(state)
        missing = sorted(ref_keys - cand_keys)
        extra = sorted(cand_keys - ref_keys)
        shape_mismatch = sorted(
            k for k in (ref_keys & cand_keys)
            if isinstance(state[k], torch.Tensor)
            and isinstance(ref_state[k], torch.Tensor)
            and tuple(state[k].shape) != tuple(ref_state[k].shape)
        )
        if missing:
            errors.append(f"Missing {len(missing)} reference NeMo keys (first 5: {missing[:5]}).")
        if extra:
            errors.append(f"Unexpected {len(extra)} extra keys not in reference NeMo (first 5: {extra[:5]}).")
        if shape_mismatch:
            errors.append(f"Shape mismatch on {len(shape_mismatch)} tensors (first 5: {shape_mismatch[:5]}).")
        diff_summary = {
            "reference_tensors": len(ref_keys),
            "missing": len(missing),
            "extra": len(extra),
            "shape_mismatch": len(shape_mismatch),
        }

    report = {
        "tensors": len(state),
        "total_params": total_params,
        "dtypes": dtypes,
        "forbidden_keys": forbidden,
        "non_finite_tensors": non_finite,
        "reference_diff": diff_summary,
    }
    return report, errors


def verify_safetensors_dir(folder: Path) -> tuple[dict, list[str]]:
    errors: list[str] = []
    required = ("model.safetensors", "config.json", "tokenizer.json")
    for fname in required:
        if not (folder / fname).is_file():
            errors.append(f"Missing {fname} in {folder}")
    if errors:
        return {"folder": str(folder)}, errors

    # Inspect safetensors header purely in Python (works without torch or safetensors installed).
    st_path = folder / "model.safetensors"
    with st_path.open("rb") as fh:
        header_len = int.from_bytes(fh.read(8), "little")
        header = json.loads(fh.read(header_len).decode("utf-8"))
    tensor_keys = [k for k in header if k != "__metadata__"]
    vad_keys = sorted(k for k in tensor_keys if "vad" in k.lower())
    dtypes: dict[str, int] = {}
    for k in tensor_keys:
        dt = header[k].get("dtype", "unknown")
        dtypes[dt] = dtypes.get(dt, 0) + 1
    report = {
        "folder": str(folder),
        "tensors": len(tensor_keys),
        "dtypes": dtypes,
        "vad_keys_to_strip_for_nemo": vad_keys,
        "config_keys": sorted(json.loads((folder / "config.json").read_text(encoding="utf-8"))),
    }
    return report, errors


def run_nemo_parity(nemo_path: Path, wav_path: Path, ore_cli: Path | None, gguf: Path | None) -> tuple[dict, list[str]]:
    errors: list[str] = []
    try:
        from nemo.collections.asr.models import ASRModel
    except ImportError as exc:
        return {}, [f"NeMo is not installed in this Python environment ({exc})."]

    model = ASRModel.restore_from(str(nemo_path), map_location="cpu")
    model.eval()
    hyps = model.transcribe([str(wav_path)])
    first = hyps[0]
    nemo_text = first.text if hasattr(first, "text") else str(first)
    out: dict = {"wav": str(wav_path), "nemo_text": nemo_text}

    if ore_cli is not None and gguf is not None:
        proc = subprocess.run(
            [str(ore_cli), "run", str(gguf), str(wav_path)],
            check=True,
            capture_output=True,
            text=True,
        )
        ore_text = proc.stdout.strip()
        out["ore_text"] = ore_text
        out["exact_match"] = nemo_text.strip() == ore_text
        if not out["exact_match"]:
            errors.append(f"Transcript mismatch: NeMo={nemo_text!r} vs ore-cli={ore_text!r}")
    return out, errors


def parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description=__doc__,
        formatter_class=argparse.RawDescriptionHelpFormatter,
    )
    target = parser.add_mutually_exclusive_group(required=True)
    target.add_argument("--nemo", type=Path, help="Path to exported .nemo archive to verify.")
    target.add_argument(
        "--safetensors-dir",
        type=Path,
        help="Inspect a Hugging Face safetensors folder before converting it to .nemo.",
    )
    parser.add_argument(
        "--reference-nemo",
        type=Path,
        help="Optional reference nvidia/parakeet-tdt-0.6b-v3.nemo for exact key and shape comparison.",
    )
    parser.add_argument(
        "--structure-only",
        action="store_true",
        help="Verify tar member structure only without importing torch.",
    )
    parser.add_argument(
        "--skip-finite-check",
        action="store_true",
        help="Skip scanning every tensor for NaN/Inf values.",
    )
    parser.add_argument("--run-nemo", action="store_true", help="Load the .nemo via NeMo ASRModel.restore_from.")
    parser.add_argument("--wav", type=Path, help="16 kHz mono WAV clip for --run-nemo transcription check.")
    parser.add_argument("--ore-cli", type=Path, help="Optional ore-cli binary for transcript parity check.")
    parser.add_argument("--gguf", type=Path, help="Optional F32 GGUF model for transcript parity check.")
    return parser.parse_args(argv)


def main(argv: list[str] | None = None) -> int:
    args = parse_args(argv)
    all_errors: list[str] = []
    report: dict = {}

    if args.safetensors_dir is not None:
        folder = args.safetensors_dir.expanduser().resolve()
        st_rep, st_err = verify_safetensors_dir(folder)
        report["safetensors"] = st_rep
        all_errors.extend(st_err)
    else:
        nemo_path = args.nemo.expanduser().resolve()
        if not nemo_path.is_file():
            raise SystemExit(f".nemo archive not found: {nemo_path}")
        members, m_err = inspect_tar_members(nemo_path)
        report["archive"] = {"path": str(nemo_path), "bytes": nemo_path.stat().st_size, "members": members}
        all_errors.extend(m_err)

        if not args.structure_only and not m_err:
            state = load_ckpt_from_nemo(nemo_path)
            ref_state = None
            if args.reference_nemo is not None:
                ref_state = load_ckpt_from_nemo(args.reference_nemo.expanduser().resolve())
            sd_rep, sd_err = verify_state_dict(state, ref_state, check_finite=not args.skip_finite_check)
            report["weights"] = sd_rep
            all_errors.extend(sd_err)

        if args.run_nemo:
            if args.wav is None:
                raise SystemExit("--run-nemo requires --wav CLIP.wav")
            p_rep, p_err = run_nemo_parity(
                nemo_path,
                args.wav.expanduser().resolve(),
                args.ore_cli.expanduser().resolve() if args.ore_cli else None,
                args.gguf.expanduser().resolve() if args.gguf else None,
            )
            report["parity"] = p_rep
            all_errors.extend(p_err)

    report["status"] = "pass" if not all_errors else "fail"
    report["errors"] = all_errors
    print(json.dumps(report, ensure_ascii=False, indent=2))
    return 0 if not all_errors else 1


if __name__ == "__main__":
    raise SystemExit(main())
