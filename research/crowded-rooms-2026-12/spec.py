#!/usr/bin/env python3
"""Specification for the OpenRamble Sealed Crowded-Rooms Open Benchmark.

One unmistakable headline category: Crowded Rooms ("writes only you in any room"),
backed by >= 500 sealed clips per headline row, a strictly disjoint dev split for
training and checkpoint selection, permissive open licenses only, and a pre-declared
rival roster scored under paired 95% cluster-bootstrap confidence intervals.
"""
from __future__ import annotations

from dataclasses import dataclass
from typing import Literal

SCHEMA_VERSION = "crowded-rooms/1"
SAMPLE_RATE = 16_000
SEALED_SEED = 20261215
DEV_SEED = 20261216
BOOTSTRAP_DRAWS = 2000
BOOTSTRAP_SEED = 20261215
BAD_TAKE_WER = 0.25

# Strict license firewall for all open benchmark suites. Non-commercial (NC),
# Share-Alike (SA), and no-derivatives (ND) corpora (e.g. ESC-50 CC-BY-NC-3.0,
# CC-BY-SA tracks) are forbidden here; ESC-50 may appear only in the explicit
# local-only addendum suite.
ALLOWED_OPEN_LICENSES: frozenset[str] = frozenset({
    "CC-BY-4.0",
    "CC-BY-3.0",
    "CC0-1.0",
    "Public-Domain",
    "US-PD",
    "Apache-2.0",
    "MIT",
    "CDLA-Permissive-1.0",
})

MetricKind = Literal["wer", "wpm", "ramble_pause", "words", "short_reply"]
CategoryKind = Literal["headline", "hold", "local_only"]


@dataclass(frozen=True)
class SuiteSpec:
    name: str
    category: CategoryKind
    metric: MetricKind
    language: str | None  # "en", "ru", "el", "multi", or None (non-speech)
    sealed_clips: int
    dev_clips: int
    description: str
    primary_direction: Literal["lower", "higher"] = "lower"
    target_note: str = ""
    supports_voice_lock: bool = False
    lock_ranking_excluded: bool = False
    local_only: bool = False


SUITES: tuple[SuiteSpec, ...] = (
    # ------------------------------------------------------------------
    # Headline Category: Crowded Rooms ("Writes Only You in Any Room")
    # ------------------------------------------------------------------
    SuiteSpec(
        name="CR-Cafe-EN",
        category="headline",
        metric="wer",
        language="en",
        sealed_clips=500,
        dev_clips=160,
        description="Owner speaking English over 4-talker cafe crowd + real room RIR + cafe ambience (250 @ +5 dB, 250 @ 0 dB).",
        supports_voice_lock=True,
    ),
    SuiteSpec(
        name="CR-Cafe-RU",
        category="headline",
        metric="wer",
        language="ru",
        sealed_clips=500,
        dev_clips=160,
        description="Owner speaking Russian over 4-talker cafe crowd + real room RIR + cafe ambience (250 @ +5 dB, 250 @ 0 dB).",
        supports_voice_lock=True,
    ),
    SuiteSpec(
        name="CR-TalkOver-EN",
        category="headline",
        metric="wer",
        language="en",
        sealed_clips=500,
        dev_clips=160,
        description="Near loud English/Russian bystander talking directly over English owner (-5 dB to 0 dB relative to owner).",
        supports_voice_lock=True,
    ),
    SuiteSpec(
        name="CR-TalkOver-RU",
        category="headline",
        metric="wer",
        language="ru",
        sealed_clips=500,
        dev_clips=160,
        description="Near loud Russian/English bystander talking directly over Russian owner (-5 dB to 0 dB relative to owner).",
        supports_voice_lock=True,
    ),
    SuiteSpec(
        name="CR-Pause-EN",
        category="headline",
        metric="wpm",
        language="en",
        sealed_clips=500,
        dev_clips=160,
        description="Pure 4-talker cafe crowd + nearby English-weighted chatter while owner is silent.",
        target_note="< 1.0 wpm",
        supports_voice_lock=True,
    ),
    SuiteSpec(
        name="CR-Pause-RU",
        category="headline",
        metric="wpm",
        language="ru",
        sealed_clips=500,
        dev_clips=160,
        description="Pure 4-talker cafe crowd + nearby Russian-weighted chatter while owner is silent.",
        target_note="< 1.0 wpm",
        supports_voice_lock=True,
    ),
    SuiteSpec(
        name="CR-Bystander-EN",
        category="headline",
        metric="wpm",
        language="en",
        sealed_clips=500,
        dev_clips=160,
        description="Single distant/nearby English bystander speaking alone while owner is silent (tested Voice Lock OFF and ON).",
        target_note="< 1.0 wpm with Voice Lock ON",
        supports_voice_lock=True,
    ),
    SuiteSpec(
        name="CR-Bystander-RU",
        category="headline",
        metric="wpm",
        language="ru",
        sealed_clips=500,
        dev_clips=160,
        description="Single distant/nearby Russian bystander speaking alone while owner is silent (tested Voice Lock OFF and ON).",
        target_note="< 1.0 wpm with Voice Lock ON",
        supports_voice_lock=True,
    ),
    SuiteSpec(
        name="CR-Ramble-Pause-EN",
        category="headline",
        metric="ramble_pause",
        language="en",
        sealed_clips=500,
        dev_clips=160,
        description="Signature cafe-rambling suite: EN owner speaks 1-2 sentences, pauses 2-5 s while nearby cafe voices continue, then resumes 1-2 sentences.",
        target_note="Low owner WER + minimal bystander pause leak",
        supports_voice_lock=True,
    ),
    SuiteSpec(
        name="CR-Ramble-Pause-RU",
        category="headline",
        metric="ramble_pause",
        language="ru",
        sealed_clips=500,
        dev_clips=160,
        description="Signature cafe-rambling suite: RU owner speaks 1-2 sentences, pauses 2-5 s while nearby cafe voices continue, then resumes 1-2 sentences.",
        target_note="Low owner WER + minimal bystander pause leak",
        supports_voice_lock=True,
    ),
    SuiteSpec(
        name="CR-Sounds-Open",
        category="headline",
        metric="words",
        language=None,
        sealed_clips=500,
        dev_clips=160,
        description="Permissive CC-BY-4.0 / CC0 / PD non-speech sounds, filtered MUSAN music (no CC-BY-SA), RealMAN, and EigenScape ambience.",
        target_note="0 invented words",
    ),
    SuiteSpec(
        name="CR-Short-Quiet",
        category="headline",
        metric="short_reply",
        language="multi",
        sealed_clips=1500,
        dev_clips=480,
        description="500 clean + 500 cafe-noisy short 1-3 word replies + 500 short pure-noise/crowd silence clips (dev: 160 each).",
        primary_direction="higher",
        target_note="> 90% replies kept, 0 silence false accepts",
    ),
    # ------------------------------------------------------------------
    # Hold Rows (must stay strong & never regress)
    # ------------------------------------------------------------------
    SuiteSpec(
        name="H-Quiet-EN",
        category="hold",
        metric="wer",
        language="en",
        sealed_clips=500,
        dev_clips=160,
        description="Clean English speech from held-out test speakers.",
    ),
    SuiteSpec(
        name="H-Quiet-RU",
        category="hold",
        metric="wer",
        language="ru",
        sealed_clips=500,
        dev_clips=160,
        description="Clean Russian speech from held-out test speakers.",
    ),
    SuiteSpec(
        name="H-Switch-EN-RU",
        category="hold",
        metric="wer",
        language="multi",
        sealed_clips=500,
        dev_clips=160,
        description="Mid-take English <-> Russian code-switching utterances from held-out speakers.",
    ),
    SuiteSpec(
        name="H-Switch-EN-RU-EL",
        category="hold",
        metric="wer",
        language="multi",
        sealed_clips=200,
        dev_clips=80,
        description="Three-language English + Russian + Greek mid-take switching.",
    ),
    SuiteSpec(
        name="H-Switch-EN-ES",
        category="hold",
        metric="wer",
        language="multi",
        sealed_clips=200,
        dev_clips=80,
        description="English <-> Spanish mid-take code-switching.",
    ),
    SuiteSpec(
        name="H-Switch-EN-DE",
        category="hold",
        metric="wer",
        language="multi",
        sealed_clips=200,
        dev_clips=80,
        description="English <-> German mid-take code-switching.",
    ),
    SuiteSpec(
        name="H-Switch-EN-FR",
        category="hold",
        metric="wer",
        language="multi",
        sealed_clips=200,
        dev_clips=80,
        description="English <-> French mid-take code-switching.",
    ),
    SuiteSpec(
        name="H-Greek-Quiet",
        category="hold",
        metric="wer",
        language="el",
        sealed_clips=200,
        dev_clips=80,
        description="Clean Greek speech from held-out test speakers.",
    ),
    SuiteSpec(
        name="H-RealRoom-SVQ-EN",
        category="hold",
        metric="wer",
        language="en",
        sealed_clips=730,
        dev_clips=0,
        description="All 730 Google SVQ real-room English background-speech test clips (Voice Lock OFF ranking only).",
        supports_voice_lock=False,
        lock_ranking_excluded=True,
    ),
    SuiteSpec(
        name="H-RealRoom-SVQ-RU",
        category="hold",
        metric="wer",
        language="ru",
        sealed_clips=761,
        dev_clips=0,
        description="All 761 Google SVQ real-room Russian background-speech test clips (Voice Lock OFF ranking only).",
        supports_voice_lock=False,
        lock_ranking_excluded=True,
    ),
    SuiteSpec(
        name="H-AMI-SDM",
        category="hold",
        metric="wer",
        language="en",
        sealed_clips=1500,
        dev_clips=0,
        description="Real far-field meeting-room English speech (AMI SDM test split).",
    ),
    # ------------------------------------------------------------------
    # Optional Local Research-Only Addendum (never exported publicly)
    # ------------------------------------------------------------------
    SuiteSpec(
        name="CR-Sounds-Local-ESC50",
        category="local_only",
        metric="words",
        language=None,
        sealed_clips=2000,
        dev_clips=0,
        description="Local research-only ESC-50 (CC-BY-NC-3.0) non-speech sound addendum; excluded from public exports.",
        target_note="0 invented words",
        local_only=True,
    ),
)

SUITE_BY_NAME: dict[str, SuiteSpec] = {s.name: s for s in SUITES}
OPEN_SUITE_NAMES: tuple[str, ...] = tuple(s.name for s in SUITES if not s.local_only)
HEADLINE_SUITE_NAMES: tuple[str, ...] = tuple(s.name for s in SUITES if s.category == "headline")
HOLD_SUITE_NAMES: tuple[str, ...] = tuple(s.name for s in SUITES if s.category == "hold")

# Pre-declared open model roster. Every declared rival must have a complete,
# audio-SHA-256-verified run on a row before any candidate may claim "first".
DECLARED_RIVALS: tuple[str, ...] = (
    "openai/whisper-large-v3",
    "openai/whisper-large-v3-turbo",
    "TheStageAI/thewhisper-large-v3-turbo",
    "nvidia/parakeet-tdt-0.6b-v3",
    "moondream/parakeet-ultra",
    "Qwen/Qwen3-ASR-1.7B",
    "CohereLabs/cohere-transcribe",
    "openramble-voice-v3",
    "openramble-voice-v4",
)

# Separate live installed desktop/macOS app roster (never mixed with offline models).
DECLARED_LIVE_APPS: tuple[str, ...] = (
    "Apple Dictation",
    "FluidVoice Pro",
    "MacWhisper",
    "Superwhisper",
)

# Canonical permissive corpus registry used in documentation and provenance checks.
# See DATA_LICENSES.md for the full source-by-source forensic audit.
CORPUS_LICENSES: dict[str, str] = {
    "librispeech": "CC-BY-4.0",
    "voxpopuli": "CC0-1.0",
    "common_voice_22": "CC0-1.0",
    "ruls": "Public-Domain",
    "fleurs": "CC-BY-4.0",
    "svq": "CC-BY-4.0",
    "ami": "CC-BY-4.0",
    "musan_noise": "CC-BY-4.0",
    "musan_speech": "CC-BY-4.0",
    "musan_music_filtered": "CC-BY-4.0",
    "but_reverbdb": "CC-BY-4.0",
    "rirs_simulated": "Apache-2.0",
    "realman": "CC-BY-4.0",
    "eigenscape": "CC-BY-4.0",
}


def validate_open_license(license_id: str, *, allow_local_nc: bool = False) -> None:
    """Enforce the open-benchmark license firewall."""
    normalized = (license_id or "").strip()
    if normalized in ALLOWED_OPEN_LICENSES:
        return
    if allow_local_nc and normalized == "CC-BY-NC-3.0":
        return
    raise ValueError(
        f"Disallowed license {license_id!r} for open benchmark "
        f"(allowed: {sorted(ALLOWED_OPEN_LICENSES)})"
    )
