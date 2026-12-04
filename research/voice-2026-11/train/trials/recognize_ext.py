#!/usr/bin/env python3
"""server/recognize.py for weights trained with train.py --extend-vocab (T3): the same recognition,
on Ultra with the Hebrew Parakeet's 1,014 pieces appended (extend_vocab.extend) before the trained
weights are loaded. Without that, the trained embedding and joint rows (9,207 and 9,212) do not fit
Ultra's (8,193 and 8,198), and the tokenizer could not write Hebrew. eval.sh --extend-vocab runs it.

Audio is read by data/audio.py's read_clip, which brings any rate to 16 kHz: ivrit.ai's test sets
are MP3 at 44.1 kHz, which ultra.load_wav refuses. A 16 kHz file gives the same samples either way.

    $TRAIN_PY trials/recognize_ext.py <recognize.py's arguments>
"""
from __future__ import annotations

import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent / "server"))
sys.path.insert(0, str(HERE.parent))

import extend_vocab  # noqa: E402
import recognize  # noqa: E402
import ultra  # noqa: E402

_load_ultra = ultra.load_ultra


def load_extended(*args, **kwargs):
    model, rest = _load_ultra(*args, **kwargs)
    print(f"vocabulary extended: {extend_vocab.extend(model)}", flush=True)
    return model, rest


ultra.load_ultra = load_extended


def load_any_rate(path):
    from data.audio import read_clip

    return read_clip(str(path))


ultra.load_wav = load_any_rate

if __name__ == "__main__":
    raise SystemExit(recognize.main())
