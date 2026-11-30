"""Reading clips and measuring their level. Everything is float32, mono, 16 kHz.

Level is the RMS of the whole clip in dB relative to full scale (dBFS), the measure the
pilot's step 9 and boards/noise_conditions.py use. Audio is never rounded to 16 bits
here: the pilot found that rounding a quiet clip costs words a live microphone does not lose.
"""
from __future__ import annotations

from math import gcd

import numpy as np
import soundfile as sf
from scipy.signal import resample_poly

RATE = 16000


def read_clip(path: str, offset: float = 0.0, samples: int | None = None) -> np.ndarray:
    """`samples` samples at 16 kHz starting `offset` seconds into the file (the whole file
    when None), padded with zeros if the file ends early."""
    with sf.SoundFile(path) as handle:
        rate = handle.samplerate
        start = int(round(offset * rate))
        if start:
            handle.seek(start)
        frames = -1 if samples is None else int(np.ceil(samples * rate / RATE)) + 1
        pcm = handle.read(frames, dtype="float32", always_2d=True)
    wave = pcm.mean(axis=1) if pcm.shape[1] > 1 else pcm[:, 0]
    if rate != RATE:
        common = gcd(RATE, rate)
        wave = resample_poly(wave, RATE // common, rate // common).astype(np.float32)
    if samples is not None:
        wave = wave[:samples] if len(wave) >= samples else np.pad(wave, (0, samples - len(wave)))
    return np.ascontiguousarray(wave, dtype=np.float32)


def seconds_of(path: str) -> float:
    info = sf.info(path)
    return info.frames / info.samplerate


def rms(wave: np.ndarray) -> float:
    return float(np.sqrt(np.mean(np.square(wave, dtype=np.float64)))) if len(wave) else 0.0


def level_db(wave: np.ndarray) -> float:
    return 20.0 * np.log10(rms(wave) + 1e-10)


def gain_for(wave: np.ndarray, target_db: float) -> float:
    return 10.0 ** (target_db / 20.0) / (rms(wave) + 1e-10)
