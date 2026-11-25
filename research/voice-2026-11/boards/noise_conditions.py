#!/usr/bin/env python3
"""Build harder copies of the 200 frozen FLEURS clips: noise, a second voice,
room echo and low level.

The scorecard's noise suite holds clips with no speech, which shows invented
words. It does not show how recognition holds up when speech is noisy. This
script makes that test from the frozen 200 clips, so the words and references
stay the same and only the condition changes:

    pink10, pink5, pink0    pink noise at 10, 5 and 0 dB below the speech level
    voice10, voice5         one other clip of the same language mixed in, 10 and
                            5 dB below the speech level
    echo                    a room with a 0.6 s decay, simulated
    quiet30                 the clip 30 dB lower

Everything is generated from a fixed seed. The noise is synthetic, so the
numbers show where the model weakens and are not a claim about real rooms.

    python3 boards/noise_conditions.py
Output: ~/.openramble/voice/boards/noise/{<condition>/*.wav, inputs.json}
"""
from __future__ import annotations

import json
import wave
from pathlib import Path

import numpy as np

SOURCE = Path.home() / ".openramble/voice/scorecard-root/scorecard-inputs.json"
ROOT = Path.home() / ".openramble/voice/boards/noise"
SEED = 20261125
RATE = 16000


def read(path: str) -> np.ndarray:
    with wave.open(path) as w:
        assert w.getframerate() == RATE and w.getnchannels() == 1 and w.getsampwidth() == 2
        return np.frombuffer(w.readframes(w.getnframes()), dtype="<i2").astype(np.float64) / 32768.0


def write(path: Path, samples: np.ndarray) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    clipped = np.clip(samples, -1.0, 32767.0 / 32768.0)
    with wave.open(str(path), "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(RATE)
        w.writeframes(np.round(clipped * 32768.0).astype("<i2").tobytes())


def rms(x: np.ndarray) -> float:
    return float(np.sqrt(np.mean(x * x)) + 1e-12)


def pink(n: int, rng: np.random.Generator) -> np.ndarray:
    spectrum = np.fft.rfft(rng.standard_normal(n))
    frequencies = np.fft.rfftfreq(n, 1.0 / RATE)
    frequencies[0] = frequencies[1]
    return np.fft.irfft(spectrum / np.sqrt(frequencies), n)


def at_level(speech: np.ndarray, other: np.ndarray, db_below: float) -> np.ndarray:
    """speech plus `other`, scaled to sit `db_below` dB under the speech."""
    gain = rms(speech) / rms(other) / (10.0 ** (db_below / 20.0))
    mixed = speech + gain * other
    peak = np.max(np.abs(mixed))
    return mixed / peak * 0.95 if peak > 0.95 else mixed


def room(speech: np.ndarray, rng: np.random.Generator, decay_seconds: float = 0.6) -> np.ndarray:
    length = int(decay_seconds * RATE)
    envelope = 10.0 ** (-3.0 * np.arange(length) / length)  # 60 dB down at the end
    response = rng.standard_normal(length) * envelope * 0.25
    response[0] = 1.0
    wet = np.convolve(speech, response)[: len(speech)]
    return wet / max(1.0, float(np.max(np.abs(wet))) / 0.95)


def main() -> None:
    clips = json.loads(SOURCE.read_text())["fleurs"]
    by_language: dict[str, list[dict]] = {}
    for clip in clips:
        by_language.setdefault(clip["language"], []).append(clip)
    rng = np.random.default_rng(SEED)
    inputs: dict[str, list[dict]] = {}
    for index, clip in enumerate(clips):
        speech = read(clip["path"])
        same = by_language[clip["language"]]
        other_clip = same[(same.index(clip) + 37) % len(same)]
        other = read(other_clip["path"])
        other = np.resize(other, len(speech))
        made = {
            "pink10": at_level(speech, pink(len(speech), rng), 10),
            "pink5": at_level(speech, pink(len(speech), rng), 5),
            "pink0": at_level(speech, pink(len(speech), rng), 0),
            "voice10": at_level(speech, other, 10),
            "voice5": at_level(speech, other, 5),
            "echo": room(speech, rng),
            "quiet30": speech * (10.0 ** (-30.0 / 20.0)),
        }
        for condition, samples in made.items():
            path = ROOT / condition / f"{clip['id']}.wav"
            write(path, samples)
            inputs.setdefault(condition, []).append(
                {"id": f"{condition}-{clip['id']}", "language": clip["language"], "path": str(path),
                 "reference": clip["reference"]})
    (ROOT / "inputs.json").write_text(json.dumps(inputs, ensure_ascii=False, indent=1) + "\n")
    print({condition: len(rows) for condition, rows in inputs.items()})
    print(f"wrote {ROOT / 'inputs.json'}")


if __name__ == "__main__":
    main()
