#!/usr/bin/env python3
"""Compare two GGUF files: every metadata key and every tensor (type, shape, bytes).

    $TRAIN_PY gguf_diff.py <a.gguf> <b.gguf> [--out result.json]
"""
from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path

import numpy as np
from gguf.gguf_reader import GGUFReader


def field_value(field):
    """A comparable Python value for one metadata field."""
    try:
        value = field.contents()
    except Exception:
        value = [np.asarray(part).tolist() for part in field.parts[-1:]]
    if isinstance(value, list) and len(value) > 64:
        digest = hashlib.sha256(json.dumps(value, ensure_ascii=False).encode()).hexdigest()
        return {"list_of": len(value), "sha256": digest}
    return value


def describe(path: Path) -> dict:
    reader = GGUFReader(str(path))
    fields = {name: field_value(field) for name, field in reader.fields.items() if not name.startswith("GGUF.")}
    tensors = {}
    for tensor in reader.tensors:
        tensors[tensor.name] = {
            "type": tensor.tensor_type.name,
            "shape": [int(x) for x in tensor.shape],
            "bytes": int(tensor.n_bytes),
            "sha256": hashlib.sha256(np.ascontiguousarray(tensor.data).tobytes()).hexdigest(),
        }
    return {"path": str(path), "file_bytes": path.stat().st_size, "fields": fields, "tensors": tensors}


def compare(a: dict, b: dict) -> dict:
    fa, fb = a["fields"], b["fields"]
    ta, tb = a["tensors"], b["tensors"]
    shared = sorted(ta.keys() & tb.keys())
    return {
        "a": a["path"], "b": b["path"], "file_bytes": [a["file_bytes"], b["file_bytes"]],
        "fields": {"a": len(fa), "b": len(fb), "only_in_a": sorted(fa.keys() - fb.keys()),
                   "only_in_b": sorted(fb.keys() - fa.keys()),
                   "different": {k: [fa[k], fb[k]] for k in sorted(fa.keys() & fb.keys()) if fa[k] != fb[k]}},
        "tensors": {"a": len(ta), "b": len(tb), "only_in_a": sorted(ta.keys() - tb.keys()),
                    "only_in_b": sorted(tb.keys() - ta.keys()),
                    "type_or_shape_differs": [k for k in shared if (ta[k]["type"], ta[k]["shape"]) != (tb[k]["type"], tb[k]["shape"])],
                    "bytes_differ": [k for k in shared if ta[k]["sha256"] != tb[k]["sha256"]],
                    "identical": sum(ta[k] == tb[k] for k in shared),
                    "types_a": {t: sum(v["type"] == t for v in ta.values()) for t in sorted({v["type"] for v in ta.values()})}},
    }


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("a", type=Path)
    parser.add_argument("b", type=Path)
    parser.add_argument("--out", type=Path, default=None)
    args = parser.parse_args()
    result = compare(describe(args.a), describe(args.b))
    print(json.dumps(result, ensure_ascii=False, indent=1))
    if args.out:
        args.out.parent.mkdir(parents=True, exist_ok=True)
        args.out.write_text(json.dumps(result, ensure_ascii=False, indent=1) + "\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
