#!/usr/bin/env python3
"""Replay the OreAdapterTests chirp on native v3 Q4 and Q8, offline."""

import argparse
import hashlib
import math
import os
from pathlib import Path
import struct
import subprocess
import tempfile
import wave


def chirp():
    samples = [0] * 32_000
    for i in range(6_800):
        t = i / 6_800
        phase = i * (2 * math.pi * 240 / 16_000) * (1 + 0.4 * t)
        envelope = math.sin(math.pi * t)
        samples[2_400 + i] = int(14_000 * math.sin(phase) * envelope * envelope)
    pcm = struct.pack("<32000h", *samples)
    if hashlib.sha256(pcm).hexdigest() != "6199c91ad01672ed395bf8a7f91b330d1cc94123205a3b766b6913e39cfd99b0":
        raise ValueError("chirp differs from the original regression fixture")
    return pcm


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("cli", type=Path)
    parser.add_argument("q4", type=Path)
    parser.add_argument("q8", type=Path)
    args = parser.parse_args()
    if args.q4.samefile(args.q8):
        parser.error("supply two distinct v3 model files")
    with tempfile.TemporaryDirectory() as directory:
        audio = Path(directory) / "chirp.wav"
        with wave.open(str(audio), "wb") as wav:
            wav.setparams((1, 2, 16_000, 0, "NONE", "not compressed"))
            wav.writeframes(chirp())
        paths = audio.with_suffix(".list")
        paths.write_text(f"{audio}\n", encoding="utf-8")
        failed = False
        for label, model in (("Q4", args.q4), ("Q8", args.q8)):
            result = subprocess.run(
                [args.cli.resolve(), "dump", model, paths, "1"],
                env={"PATH": os.defpath, "ORE_WHOLE": "1", "ORE_BEAM": "1"},
                capture_output=True, check=True, text=True, timeout=120,
            )
            rows = result.stdout.splitlines()
            fields = rows[0].split("\t") if len(rows) == 1 else []
            if len(fields) != 4 or fields[0] != audio.name or fields[1] in ("FAILED", "UNREADABLE"):
                raise RuntimeError(f"{label} did not return a valid decode")
            if fields[1]:
                failed = True
                print(f"{label} FAIL — a chirp generated text")
            else:
                print(f"{label} PASS — no text")
    return int(failed)


if __name__ == "__main__":
    raise SystemExit(main())
