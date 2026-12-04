"""Shared helpers: synthetic speech-like clips and manifests, written under $TRAIN_ROOT/tests-tmp."""
from __future__ import annotations

import os
import shutil
import sys
from pathlib import Path

import numpy as np
import pytest
import soundfile as sf

TRAIN = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(TRAIN))

from data.manifest import write_rows  # noqa: E402

TRAIN_ROOT = Path(os.environ.get("TRAIN_ROOT", Path.home() / ".openramble/voice/train"))
TOKENIZER = TRAIN_ROOT / "v3-skeleton" / "tokenizer.model"
RATE = 16000
WORDS = {
    "en": "the quick brown fox jumps over a lazy dog while seven people watch from the old bridge near town".split(),
    "ru": "мы строим наши дома и делаем одежду из растений большая часть нашей пищи это растения".split(),
    "de": "der schnelle braune fuchs springt über den faulen hund während sieben leute zuschauen".split(),
    "he": "שלום עולם זה משפט בעברית שאין לו מקום באוצר המילים".split(),
}


def speechlike(seconds: float, seed: int) -> np.ndarray:
    """Harmonics of a moving pitch under a syllable-rate envelope, with short pauses."""
    rng = np.random.default_rng(seed)
    t = np.arange(int(round(seconds * RATE))) / RATE
    pitch = rng.uniform(100, 220) * (1 + 0.1 * np.sin(2 * np.pi * 0.7 * t))
    phase = 2 * np.pi * np.cumsum(pitch) / RATE
    voice = sum(np.sin(k * phase) / k for k in range(1, 12))
    envelope = np.clip(np.sin(2 * np.pi * rng.uniform(3, 5) * t), 0, None) ** 2
    envelope *= (np.sin(2 * np.pi * 0.3 * t + rng.uniform(0, 6)) > -0.6)
    wave = voice * envelope
    return (0.3 * wave / (np.max(np.abs(wave)) + 1e-9)).astype(np.float32)


@pytest.fixture
def workdir(request):
    path = TRAIN_ROOT / "tests-tmp" / request.node.name.replace("/", "_")
    shutil.rmtree(path, ignore_errors=True)
    path.mkdir(parents=True)
    yield path
    shutil.rmtree(path, ignore_errors=True)


def write_clip(path: Path, seconds: float, seed: int, rate: int = RATE) -> Path:
    wave = speechlike(seconds, seed)
    if rate != RATE:
        from scipy.signal import resample_poly
        wave = resample_poly(wave, rate, RATE).astype(np.float32)
    sf.write(str(path), wave, rate, subtype="FLOAT")
    return path


def make_source(folder: Path, language: str, count: int, seed: int, use: str = "train", source: str | None = None,
                durations=(1.5, 12.0), word_times: bool = False) -> list[dict]:
    """`count` synthetic clips with texts of about 2.5 words per second, written as one manifest."""
    rng = np.random.default_rng(seed)
    source = source or f"synthetic-{language}"
    (folder / "audio").mkdir(parents=True, exist_ok=True)
    rows = []
    for index in range(count):
        seconds = float(np.round(rng.uniform(*durations), 2))
        path = write_clip(folder / "audio" / f"{source}-{index}.wav", seconds, seed * 1000 + index)
        n = max(1, int(seconds * 2.5))
        words = [WORDS[language][int(i)] for i in rng.integers(len(WORDS[language]), size=n)]
        row = {"id": f"{source}-{index}", "audio": str(path), "offset": 0.0, "duration": seconds,
               "text": " ".join(words), "language": language, "source": source, "license": "test", "use": use}
        if word_times:
            step = seconds / n
            row["word_times"] = [[round(k * step + 0.05, 3), round((k + 1) * step - 0.05, 3)] for k in range(n)]
        rows.append(row)
    write_rows(folder / f"{source}.jsonl", rows)
    return rows


need_tokenizer = pytest.mark.skipif(not TOKENIZER.exists(), reason=f"no tokenizer at {TOKENIZER}")
