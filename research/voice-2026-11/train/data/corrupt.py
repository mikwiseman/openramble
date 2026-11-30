"""Corruptions applied while loading: room echo, a second quieter voice, noise, a narrow band,
clipping and a level change, in that order (the order of a room, a microphone and a gain).

Every random choice is made by `plan()` in the loader's main process from its seeded
generator and written into a recipe; `apply()` only carries the recipe out. So a batch is
the same whichever worker builds it, and a run that resumes builds the same batches.
Synthetic noise and rooms are drawn from a seed stored in the recipe.

Levels and signal-to-noise ratios are whole-clip RMS, as in boards/noise_conditions.py.
Noise and a second voice are set relative to the speech after room echo.

    recipe = plan(rng, Settings(), noise_files=[], rir_files=[], voice={"audio": ..., "offset": ..., "duration": ...})
    noisy, report = apply(clean, recipe)
"""
from __future__ import annotations

from dataclasses import dataclass, fields
from pathlib import Path

import numpy as np
from scipy.signal import butter, fftconvolve, sosfilt

from .audio import RATE, gain_for, read_clip, rms

AUDIO_SUFFIXES = {".wav", ".flac", ".ogg", ".mp3"}


@dataclass
class Settings:
    """Probability of each corruption, and the range its strength is drawn from (uniformly)."""
    room: float = 0.3
    room_rt60: tuple = (0.2, 1.0)         # seconds for the echo to fall 60 dB (simulated rooms)
    room_drr: tuple = (-5.0, 10.0)        # direct sound over the echo, dB (simulated rooms)
    voice: float = 0.15
    voice_snr: tuple = (5.0, 20.0)        # the speech over a second voice, dB
    noise: float = 0.5
    noise_snr: tuple = (0.0, 30.0)        # the speech over the noise, dB
    band: float = 0.15
    band_low: tuple = (200.0, 500.0)      # Hz
    band_high: tuple = (2800.0, 4000.0)   # Hz
    clip: float = 0.05
    clip_fraction: tuple = (0.001, 0.03)  # share of samples driven past full scale
    level: float = 0.8
    level_db: tuple = (-50.0, -15.0)      # RMS dBFS of the result, never louder than full scale allows
    noise_dir: str | None = None          # real noise (MUSAN on the server); synthetic noise without it
    rir_dir: str | None = None            # real room responses (OpenSLR 26/28); simulated rooms without it

    @classmethod
    def from_dict(cls, values: dict | None) -> "Settings":
        values = dict(values or {})
        known = {f.name for f in fields(cls)}
        unknown = set(values) - known
        if unknown:
            raise ValueError(f"unknown corruption settings: {sorted(unknown)}")
        for name, value in values.items():
            if isinstance(value, list):
                values[name] = tuple(value)
        return cls(**values)

    def off(self) -> "Settings":
        return Settings(room=0, voice=0, noise=0, band=0, clip=0, level=0)


def audio_files(folder: str | None) -> list[str]:
    if not folder:
        return []
    files = sorted(str(p) for p in Path(folder).rglob("*") if p.suffix.lower() in AUDIO_SUFFIXES)
    if not files:
        raise FileNotFoundError(f"no audio files in {folder}")
    return files


def plan(rng: np.random.Generator, settings: Settings, noise_files: list[str], rir_files: list[str],
         voice: dict | None) -> dict:
    """The corruptions for one clip. `voice` is another clip (audio, offset, duration) that a
    second voice may be taken from; None leaves the second voice out."""
    def draw(bounds):
        return float(rng.uniform(*bounds))

    def seed():
        return int(rng.integers(2**62))

    recipe = {}
    if rng.random() < settings.room:
        recipe["room"] = ({"file": rir_files[int(rng.integers(len(rir_files)))]} if rir_files
                          else {"rt60": draw(settings.room_rt60), "drr": draw(settings.room_drr), "seed": seed()})
    if voice is not None and rng.random() < settings.voice:
        recipe["voice"] = {"audio": voice["audio"], "offset": voice["offset"], "duration": voice["duration"],
                           "start": float(rng.random()), "snr": draw(settings.voice_snr)}
    if rng.random() < settings.noise:
        recipe["noise"] = ({"file": noise_files[int(rng.integers(len(noise_files)))], "start": float(rng.random())}
                           if noise_files else {"kind": ("white", "pink", "brown")[int(rng.integers(3))], "seed": seed()})
        recipe["noise"]["snr"] = draw(settings.noise_snr)
    if rng.random() < settings.band:
        recipe["band"] = {"low": draw(settings.band_low), "high": draw(settings.band_high)}
    if rng.random() < settings.clip:
        recipe["clip"] = {"fraction": draw(settings.clip_fraction)}
    if rng.random() < settings.level:
        recipe["level"] = {"db": draw(settings.level_db)}
    return recipe


# ----- the pieces -----

def synthetic_noise(kind: str, samples: int, seed: int) -> np.ndarray:
    white = np.random.default_rng(seed).standard_normal(samples)
    if kind == "white":
        return white.astype(np.float32)
    spectrum = np.fft.rfft(white)
    frequency = np.fft.rfftfreq(samples, 1.0 / RATE)
    frequency[0] = frequency[1] if samples > 1 else 1.0
    spectrum /= np.sqrt(frequency) if kind == "pink" else frequency      # pink 1/f, brown 1/f^2 in power
    return np.fft.irfft(spectrum, samples).astype(np.float32)


def looped(wave: np.ndarray, samples: int, start_fraction: float) -> np.ndarray:
    """`samples` samples of `wave` from a point `start_fraction` into it, repeated when short."""
    if len(wave) == 0:
        return np.zeros(samples, dtype=np.float32)
    return np.resize(np.roll(wave, -int(start_fraction * len(wave))), samples).astype(np.float32)


def simulated_room(rt60: float, drr_db: float, seed: int) -> np.ndarray:
    """Direct sound of 1 at time 0, then a tail of noise falling 60 dB in rt60 seconds whose
    energy is drr_db below the direct sound's."""
    length = max(2, int(rt60 * RATE))
    tail = np.random.default_rng(seed).standard_normal(length - 1) * 10.0 ** (-3.0 * np.arange(1, length) / length)
    tail *= np.sqrt(10.0 ** (-drr_db / 10.0) / np.sum(tail ** 2))
    return np.concatenate([[1.0], tail]).astype(np.float32)


def file_room(path: str) -> np.ndarray:
    """A measured or simulated response from a file, starting at its direct sound (its peak),
    so echo does not shift the speech in time."""
    response = read_clip(path)
    peak = int(np.argmax(np.abs(response)))
    response = response[peak:]
    return (response / response[0]).astype(np.float32)


def scaled_under(speech: np.ndarray, other: np.ndarray, snr_db: float) -> np.ndarray:
    """`other` scaled so the speech is snr_db above it (whole-clip RMS)."""
    return (other * (rms(speech) / (rms(other) + 1e-10) / 10.0 ** (snr_db / 20.0))).astype(np.float32)


def apply(clean: np.ndarray, recipe: dict) -> tuple[np.ndarray, dict]:
    """Carry out a recipe. Returns the corrupted clip and what was measured on the way."""
    x = clean.astype(np.float32, copy=True)
    report = {}
    silent = rms(x) < 1e-6
    if "room" in recipe:
        room = recipe["room"]
        response = file_room(room["file"]) if "file" in room else simulated_room(room["rt60"], room["drr"], room["seed"])
        x = fftconvolve(x, response)[: len(x)].astype(np.float32)
    speech = x
    if "voice" in recipe and not silent:
        voice = recipe["voice"]
        other = read_clip(voice["audio"], voice["offset"], int(round(voice["duration"] * RATE)))
        other = scaled_under(speech, looped(other, len(x), voice["start"]), voice["snr"])
        x = x + other
        report["voice_snr"] = 20.0 * np.log10(rms(speech) / (rms(other) + 1e-10))
    if "noise" in recipe and not silent:
        noise = recipe["noise"]
        source = (looped(read_clip(noise["file"]), len(x), noise["start"]) if "file" in noise
                  else synthetic_noise(noise["kind"], len(x), noise["seed"]))
        added = scaled_under(speech, source, noise["snr"])
        x = x + added
        report["noise_snr"] = 20.0 * np.log10(rms(speech) / (rms(added) + 1e-10))
    if "band" in recipe:
        band = recipe["band"]
        sos = butter(4, [band["low"], band["high"]], btype="bandpass", fs=RATE, output="sos")
        x = sosfilt(sos, x).astype(np.float32)
    if "clip" in recipe and not silent:
        threshold = float(np.quantile(np.abs(x), 1.0 - recipe["clip"]["fraction"]))
        if threshold > 0:
            x = np.clip(x / threshold, -1.0, 1.0).astype(np.float32)
            report["clipped_share"] = float(np.mean(np.abs(x) >= 1.0))
    if "level" in recipe and not silent:
        gain = gain_for(x, recipe["level"]["db"])
        peak = float(np.max(np.abs(x)))
        report["peak_limited"] = peak * gain > 1.0
        x = (x * min(gain, 1.0 / peak)).astype(np.float32)
    peak = float(np.max(np.abs(x))) if len(x) else 0.0
    if peak > 1.0:                       # a microphone cannot deliver more than full scale
        x = (x / peak).astype(np.float32)
        report["scaled_to_full_scale"] = True
    return x, report
