#!/usr/bin/env python3
"""The 108 FLEURS Hebrew test clips as an inputs file in the scorecard's format.

The clips in ~/.openramble/hebrew/fleurs/clips are 16 kHz 32-bit float WAV. Every
other set is 16-bit PCM, so they are converted once with macOS's afconvert into
~/.openramble/voice/boards/he/wav. References come from refs.json unchanged.

    python3 make_he_inputs.py
"""
import json
import subprocess
from pathlib import Path

from common import INPUTS, VOICE

SOURCE = Path.home() / ".openramble/hebrew/fleurs"
TARGET = VOICE / "boards/he/wav"


def main() -> None:
    refs = json.loads((SOURCE / "refs.json").read_text())
    TARGET.mkdir(parents=True, exist_ok=True)
    rows = []
    for name, reference in sorted(refs.items()):
        out = TARGET / name
        if not out.exists():
            subprocess.run(["afconvert", "-f", "WAVE", "-d", "LEI16@16000", "-c", "1",
                            str(SOURCE / "clips" / name), str(out)], check=True)
        rows.append({"id": "he-" + name.removesuffix(".wav"), "language": "he", "path": str(out),
                     "reference": reference})
    INPUTS["he"].write_text(json.dumps({"he_fleurs": rows}, ensure_ascii=False, indent=1) + "\n")
    print(f"{len(rows)} clips -> {INPUTS['he']}")


if __name__ == "__main__":
    main()
