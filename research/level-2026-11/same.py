#!/usr/bin/env python3
"""How many transcripts two runs share, character for character.

    python3 same.py <a.jsonl> <b.jsonl> [--show N]

Both files are JSON lines with `id` (or `fixture`) and `text`, as engine_run.py
writes them.
"""
from __future__ import annotations

import argparse
import json
from pathlib import Path


def load(path: Path) -> dict[str, str]:
    rows = [json.loads(line) for line in path.read_text().splitlines() if line.strip()]
    return {row.get("id") or row.get("fixture"): row.get("text", "") for row in rows}


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("a", type=Path)
    parser.add_argument("b", type=Path)
    parser.add_argument("--show", type=int, default=0)
    args = parser.parse_args()
    a, b = load(args.a), load(args.b)
    shared = sorted(a.keys() & b.keys())
    differing = [key for key in shared if a[key] != b[key]]
    print(f"{len(shared) - len(differing)} of {len(shared)} identical, {len(differing)} differ")
    for key in differing[: args.show]:
        print(json.dumps({"id": key, "a": a[key], "b": b[key]}, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
