#!/usr/bin/env python3
"""Step 2: load Ultra into a NeMo model with the parakeet-tdt-0.6b-v3 architecture.

Prints and stores exactly what PyTorch reports as missing and unexpected, how the
tensors split by module, how far Ultra moved from NVIDIA's weights, and whether the
speech head rides along through export untouched.

    $TRAIN_PY step2_load.py
"""
from __future__ import annotations

import collections
import json
import sys
from pathlib import Path

import torch

import ultra


def group_of(name: str) -> str:
    if name.startswith("encoder.pre_encode."):
        return "encoder.pre_encode (subsampler)"
    if name.startswith("encoder.layers."):
        return "encoder.layers (24 conformer blocks)"
    if name.startswith("encoder."):
        return "encoder (other)"
    if name.startswith("decoder."):
        return "decoder (prediction network)"
    if name.startswith("joint."):
        return "joint"
    if name.startswith("vad_head."):
        return "vad_head"
    if name.startswith("preprocessor."):
        return "preprocessor (buffers)"
    return name.split(".")[0]


def main() -> int:
    ultra.setup_torch()
    ultra.quiet_nemo()
    import nemo
    from importlib.metadata import distribution

    model, report = ultra.load_ultra()
    print(f"NeMo model tensors: {report['nemo_tensors']}, Ultra tensors: {report['ultra_tensors']}, "
          f"matched by name: {report['loaded']}")
    print(f"missing keys ({len(report['missing'])}): in the NeMo model, absent from Ultra's file")
    for key in report["missing"]:
        print("   ", key)
    print(f"unexpected keys ({len(report['unexpected'])}): in Ultra's file, absent from the NeMo model")
    for key in report["unexpected"]:
        print("   ", key)
    print(f"shape mismatches: {report['shape_mismatches']}")

    state = model.state_dict()
    groups = collections.OrderedDict()
    for name, tensor in state.items():
        entry = groups.setdefault(group_of(name), {"tensors": 0, "values": 0, "trainable_values": 0})
        entry["tensors"] += 1
        entry["values"] += tensor.numel()
    for name, parameter in model.named_parameters():
        if parameter.requires_grad:
            groups[group_of(name)]["trainable_values"] += parameter.numel()
    print("\nwhere the weights are:")
    for name, entry in groups.items():
        print(f"   {name:40s} tensors {entry['tensors']:4d}  values {entry['values']:>12,d}  "
              f"trainable {entry['trainable_values']:>12,d}")

    # How far is Ultra from the model it was post-trained from?
    base = ultra.v3_state_dict()
    base_only = sorted(set(base) - set(state))
    model_only = sorted(set(state) - set(base))
    drift = collections.OrderedDict()
    identical = []
    for name, tensor in state.items():
        if name not in base or not tensor.is_floating_point():
            continue
        other = base[name].to(torch.float32)
        delta = (tensor - other).double()
        entry = drift.setdefault(group_of(name), {"delta_sq": 0.0, "base_sq": 0.0, "max_abs": 0.0, "tensors": 0})
        entry["delta_sq"] += float((delta * delta).sum())
        entry["base_sq"] += float((other.double() ** 2).sum())
        entry["max_abs"] = max(entry["max_abs"], float(delta.abs().max()))
        entry["tensors"] += 1
        if torch.equal(tensor, other):
            identical.append(name)
    print("\nUltra against nvidia/parakeet-tdt-0.6b-v3 (relative size of the change, per module):")
    for name, entry in drift.items():
        entry["relative_l2"] = (entry["delta_sq"] / entry["base_sq"]) ** 0.5 if entry["base_sq"] else None
        print(f"   {name:40s} |Ultra - v3| / |v3| = {entry['relative_l2']:.4f}   largest single change {entry['max_abs']:.4f}")
    kinds = collections.Counter(name.split(".")[-1] if "batch_norm" in name else name for name in identical)
    print(f"   tensors bit-identical to v3: {len(identical)}: {dict(kinds)}")
    print(f"   in v3 only: {base_only}; in this model only: {model_only}")
    v3_strict = ultra.build_model().load_state_dict(base, strict=True)
    print(f"   v3's own checkpoint loads into the same skeleton strictly: {v3_strict}")

    # The speech head: frozen, part of state_dict, and its six tensors are the file's own.
    source, _, _ = ultra.ultra_state_dict()
    head_same = all(torch.equal(state[k], source[k]) for k in source if k.startswith("vad_head."))
    head_trainable = any(p.requires_grad for p in model.vad_head.parameters())
    print(f"\nspeech head: {sum(p.numel() for p in model.vad_head.parameters()):,d} values, "
          f"kernel {model.vad_head.ctx.kernel_size[0]}, hidden {model.vad_head.proj.out_channels}, "
          f"equal to the file: {head_same}, trainable: {head_trainable}")

    out = {
        "python": sys.version.split()[0],
        "torch": torch.__version__,
        "nemo": nemo.__version__,
        "nemo_commit": json.loads(distribution("nemo-toolkit").read_text("direct_url.json"))["vcs_info"]["commit_id"],
        "ultra_revision": ultra.fetch.ULTRA_REVISION,
        "v3_revision": ultra.fetch.V3_REVISION,
        "report": report,
        "groups": groups,
        "drift_from_v3": drift,
        "tensors_identical_to_v3": identical,
        "v3_strict_load": str(v3_strict),
        "vad_head": {"equal_to_file": head_same, "trainable": head_trainable,
                     "values": sum(p.numel() for p in model.vad_head.parameters())},
    }
    path = Path(__file__).resolve().parent / "results" / "step2_load.json"
    path.parent.mkdir(exist_ok=True)
    path.write_text(json.dumps(out, indent=2) + "\n")
    print(f"\nwrote {path}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
