#!/usr/bin/env python3
"""Verify blank-take recovery on real recordings offline.

Checks two invariants that must hold together after simplifying ore.c:
  1. --silent WAV         non-speech bursts or pause-only background babble must
                          transcribe empty (no biased retry / short-clip split).
  2. --multiblock WAV:N   multi-block repeated speech takes (>= 3 s) must still
                          recover at least N words via unbiased VAD-island split.
"""

import argparse
import os
from pathlib import Path
import re
import subprocess
import tempfile

WORD = re.compile(r"[^\W_]+")


def parse_multiblock(spec: str) -> tuple[Path, int]:
    path_str, sep, count_str = spec.rpartition(":")
    if not sep or not path_str:
        raise argparse.ArgumentTypeError(f"expected WAV:MIN_WORDS, got {spec!r}")
    return Path(path_str), int(count_str)


def run_batch(cli: Path, model: Path, clips: list[Path], threads: int) -> dict[str, str]:
    with tempfile.TemporaryDirectory() as directory:
        listing = Path(directory) / "clips.list"
        listing.write_text("\n".join(str(p.resolve()) for p in clips) + "\n", encoding="utf-8")
        result = subprocess.run(
            [cli.resolve(), "dump", model.resolve(), listing, str(threads)],
            env={"PATH": os.defpath, "ORE_WHOLE": "1", "ORE_BEAM": "1"},
            capture_output=True, check=True, text=True, timeout=600,
        )
    outputs: dict[str, str] = {}
    for line in result.stdout.splitlines():
        fields = line.split("\t")
        if len(fields) != 4 or fields[1] in ("FAILED", "UNREADABLE"):
            raise RuntimeError(f"invalid decode line: {line!r}")
        outputs[fields[0]] = fields[1]
    return outputs


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("cli", type=Path)
    parser.add_argument("model", type=Path)
    parser.add_argument("--silent", type=Path, action="append", default=[],
                        help="Real recording that must transcribe empty")
    parser.add_argument("--multiblock", type=parse_multiblock, action="append", default=[],
                        help="Real multi-block recording as WAV:MIN_WORDS")
    parser.add_argument("--threads", type=int, default=4)
    args = parser.parse_args()
    if not args.silent and not args.multiblock:
        parser.error("provide at least one --silent or --multiblock clip")

    clips = list(args.silent) + [p for p, _ in args.multiblock]
    outputs = run_batch(args.cli, args.model, clips, args.threads)

    failed = False
    for path in args.silent:
        text = outputs[path.name].strip()
        words = len(WORD.findall(text))
        if words > 0:
            failed = True
            print(f"FAIL [silent] {path.name}: expected 0 words, got {words} ({text!r})")
        else:
            print(f"PASS [silent] {path.name}: 0 words")

    for path, min_words in args.multiblock:
        text = outputs[path.name].strip()
        words = len(WORD.findall(text))
        if words < min_words:
            failed = True
            print(f"FAIL [multiblock] {path.name}: expected >= {min_words} words, got {words}")
        else:
            print(f"PASS [multiblock] {path.name}: {words} words (>= {min_words})")

    return int(failed)


if __name__ == "__main__":
    raise SystemExit(main())
