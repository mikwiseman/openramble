"""Global language packs, direct Speech-to-Translation (`<|ast:en|>`), Studio 2B, and Tiny TTS contracts.

Covers four frontier expansion specs:
  1. `m-lang-packs`: Modular vocabulary extension utility appending Greek v2 (excluding `yodas2_el`),
     Hebrew v2, CJK, Arabic, and Hinglish without shifting base 25-EU IDs `0..8191`.
  2. `m-ast-translate`: Direct Speech-to-Translation task-token prompt & dataset formatter using
     `<|ast:en|>` (and `<|ast:{lang}|>` / `<|asr|>`).
  3. `m-studio-2b`: Optional desktop accuracy-tier ~2B FastConformer distillation spec.
  4. `m-tiny-tts`: Tiny `<25 MB` local TTS companion interface contract & offline reference synth
     for brief confirmations (Claude Code voice loop, CarPlay, Walk Mode).
"""
from __future__ import annotations

import math
from dataclasses import asdict, dataclass, field
from typing import Any, Protocol, runtime_checkable

import numpy as np

try:
    from .distill_nano import MIB, QuantFormat, quantized_matrix_bytes
except ImportError:
    from distill_nano import MIB, QuantFormat, quantized_matrix_bytes

# Base Parakeet Ultra 25-EU SentencePiece vocabulary size (IDs 0..8191 are immutable!)
BASE_EU25_VOCAB_SIZE = 8192
TDT_NUM_DURATIONS = 5
TINY_TTS_MAX_DISK_MB = 25.0
TINY_TTS_MAX_TTFA_MS = 60.0

BANNED_PACK_DATASETS: frozenset[str] = frozenset({"yodas2_el"})

ALLOWED_AST_LANGUAGES: frozenset[str] = frozenset(
    {"en", "ru", "he", "el", "es", "fr", "de", "it", "pt", "zh", "ja", "ko", "ar", "hi"}
)


# ---------------------------------------------------------------------------
# 1. Modular Language-Pack Vocabulary Extension (`m-lang-packs`)
# ---------------------------------------------------------------------------

@dataclass(frozen=True)
class LanguagePackSpec:
    """Specification for one additive SentencePiece vocabulary pack."""

    pack_id: str
    languages: tuple[str, ...]
    pieces: tuple[str, ...]
    source_datasets: tuple[str, ...]
    licence: str = "CC-BY-4.0"
    scripts: tuple[str, ...] = ()


def default_language_packs() -> dict[str, LanguagePackSpec]:
    """Canonical starter manifests for Greek v2, Hebrew v2, CJK, Arabic, and Hinglish packs."""
    return {
        "greek_v2": LanguagePackSpec(
            pack_id="greek_v2",
            languages=("el",),
            pieces=("▁και", "▁το", "▁να", "▁είναι", "▁από", "α", "ε", "η", "ι", "ο", "υ", "ω"),
            source_datasets=("fleurs_el_train", "commonvoice_el_clean", "mozilla_el_curated"),
            scripts=("GREEK",),
        ),
        "hebrew_v2": LanguagePackSpec(
            pack_id="hebrew_v2",
            languages=("he",),
            pieces=("▁את", "▁של", "▁על", "▁לא", "▁זה", "א", "ב", "ג", "ד", "ה", "ו", "ש"),
            source_datasets=("ivrit_ai_curated", "fleurs_he_train"),
            scripts=("HEBREW",),
        ),
        "cjk": LanguagePackSpec(
            pack_id="cjk",
            languages=("zh", "ja", "ko"),
            pieces=("▁的", "▁是", "▁在", "▁の", "▁は", "▁に", "▁이", "▁가", "▁을", "中", "日", "한"),
            source_datasets=("aishell_cc", "reazonspeech_clean", "zeroth_ko"),
            scripts=("CJK", "HANGUL"),
        ),
        "arabic": LanguagePackSpec(
            pack_id="arabic",
            languages=("ar",),
            pieces=("▁في", "▁من", "▁على", "▁إلى", "▁أن", "ا", "ل", "م", "ن", "ر", "ي", "ت"),
            source_datasets=("fleurs_ar_train", "commonvoice_ar_clean"),
            scripts=("ARABIC",),
        ),
        "hinglish": LanguagePackSpec(
            pack_id="hinglish",
            languages=("hi", "hi-en"),
            pieces=("▁है", "▁के", "▁में", "▁को", "▁नहीं", "▁यार", "▁ठीक", "अ", "क", "त", "न", "र"),
            source_datasets=("shrutilipi_hi_clean", "hinglish_codeswitch_curated"),
            scripts=("DEVANAGARI", "LATIN"),
        ),
    }


@dataclass(frozen=True)
class ExtendedVocabLayout:
    """Validated vocabulary layout preserving base 25-EU IDs `0..8191` untouched."""

    base_size: int
    total_pieces: int
    blank_id: int
    duration_ids: tuple[int, ...]
    pack_ranges: dict[str, tuple[int, int]]  # pack_id -> (start_id, end_id_exclusive)
    id_to_piece: tuple[str, ...]
    pred_embed_rows: int
    joint_out_rows: int


def build_base_eu25_vocab(size: int = BASE_EU25_VOCAB_SIZE) -> list[str]:
    """Deterministic base 25-EU vocabulary placeholder preserving exact `0..8191` indexing."""
    return [f"<base_{i}>" for i in range(size)]


def extend_vocabulary_with_packs(
    base_vocab: list[str],
    packs: list[LanguagePackSpec],
    *,
    expected_base_size: int = BASE_EU25_VOCAB_SIZE,
    n_durations: int = TDT_NUM_DURATIONS,
) -> ExtendedVocabLayout:
    """Append modular language packs without modifying any base 25-EU piece ID in `0..8191`."""
    if len(base_vocab) != expected_base_size:
        raise ValueError(
            f"base_vocab length must be {expected_base_size} to preserve 25-EU IDs, got {len(base_vocab)}"
        )

    combined = list(base_vocab)
    seen = set(base_vocab)
    pack_ranges: dict[str, tuple[int, int]] = {}
    seen_pack_ids: set[str] = set()

    for pack in packs:
        if pack.pack_id in seen_pack_ids:
            raise ValueError(f"duplicate language pack: {pack.pack_id}")
        seen_pack_ids.add(pack.pack_id)

        for ds in pack.source_datasets:
            norm_ds = ds.strip().lower().replace("-", "_")
            for banned in BANNED_PACK_DATASETS:
                if banned in norm_ds:
                    raise ValueError(
                        f"language pack '{pack.pack_id}' references banned dataset '{ds}'"
                    )

        if not pack.pieces:
            raise ValueError(f"language pack '{pack.pack_id}' has empty piece list")

        start_id = len(combined)
        for piece in pack.pieces:
            if piece in seen:
                raise ValueError(
                    f"language pack '{pack.pack_id}' piece '{piece}' collides with existing ID "
                    "(base 0..8191 and earlier pack IDs are immutable)"
                )
            seen.add(piece)
            combined.append(piece)
        pack_ranges[pack.pack_id] = (start_id, len(combined))

    total_pieces = len(combined)
    blank_id = total_pieces
    duration_ids = tuple(range(blank_id + 1, blank_id + 1 + n_durations))

    # Strict post-condition: base IDs 0..8191 bit-for-bit identical
    if combined[:expected_base_size] != base_vocab:
        raise AssertionError("base 25-EU vocabulary IDs were mutated")

    return ExtendedVocabLayout(
        base_size=expected_base_size,
        total_pieces=total_pieces,
        blank_id=blank_id,
        duration_ids=duration_ids,
        pack_ranges=pack_ranges,
        id_to_piece=tuple(combined),
        pred_embed_rows=total_pieces + 1,
        joint_out_rows=total_pieces + 1 + n_durations,
    )


def build_weight_row_transfer_plan(
    layout: ExtendedVocabLayout,
    old_vocab_size: int = BASE_EU25_VOCAB_SIZE,
    n_durations: int = TDT_NUM_DURATIONS,
) -> dict[str, Any]:
    """Produce exact row-transfer indices matching `extend_vocab.py` (keeps Ultra blank & durations)."""
    return {
        "copy_base_piece_rows": (0, old_vocab_size),
        "new_pack_ranges": dict(layout.pack_ranges),
        "copy_blank_row": {"from": old_vocab_size, "to": layout.blank_id},
        "copy_duration_rows": {
            "from": (old_vocab_size + 1, old_vocab_size + 1 + n_durations),
            "to": (layout.blank_id + 1, layout.blank_id + 1 + n_durations),
        },
        "pred_embed_new_rows": layout.pred_embed_rows,
        "joint_out_new_rows": layout.joint_out_rows,
    }


# ---------------------------------------------------------------------------
# 2. Direct Speech-to-Translation (`m-ast-translate`, `<|ast:en|>`)
# ---------------------------------------------------------------------------

ASR_TASK_TOKEN = "<|asr|>"


def ast_task_token(target_lang: str) -> str:
    code = target_lang.strip().lower()
    if code not in ALLOWED_AST_LANGUAGES:
        raise ValueError(f"unsupported AST target language '{target_lang}'")
    return f"<|ast:{code}|>"


@dataclass(frozen=True)
class AstSample:
    """One direct speech-to-translation training or evaluation item."""

    audio_id: str
    source_lang: str
    target_lang: str
    source_transcript: str
    target_translation: str
    duration_s: float


def format_ast_training_example(sample: AstSample, *, include_asr_aux: bool = False) -> dict[str, Any]:
    """Format a paired speech-translation row with explicit `<|ast:{target_lang}|>` task conditioning."""
    src = sample.source_lang.strip().lower()
    tgt = sample.target_lang.strip().lower()
    if src not in ALLOWED_AST_LANGUAGES:
        raise ValueError(f"unsupported source language '{sample.source_lang}'")
    if tgt not in ALLOWED_AST_LANGUAGES:
        raise ValueError(f"unsupported target language '{sample.target_lang}'")
    if not sample.audio_id.strip():
        raise ValueError("audio_id must not be empty")
    if not sample.target_translation.strip():
        raise ValueError("target_translation must not be empty")
    if sample.duration_s <= 0.0:
        raise ValueError(f"duration_s must be > 0, got {sample.duration_s}")

    task_tok = ast_task_token(tgt)
    prompt_prefix = f"{task_tok}<|src:{src}|>"
    record: dict[str, Any] = {
        "audio_id": sample.audio_id,
        "task": "ast",
        "task_token": task_tok,
        "source_lang": src,
        "target_lang": tgt,
        "duration_s": round(sample.duration_s, 3),
        "prompt_prefix": prompt_prefix,
        "target_text": f"{task_tok} {sample.target_translation.strip()}",
        "raw_translation": sample.target_translation.strip(),
    }
    if include_asr_aux:
        record["aux_asr_target"] = f"{ASR_TASK_TOKEN} {sample.source_transcript.strip()}"
    return record


# ---------------------------------------------------------------------------
# 3. Studio 2B Optional Desktop Accuracy-Tier Spec (`m-studio-2b`)
# ---------------------------------------------------------------------------

@dataclass(frozen=True)
class Studio2BDistillConfig:
    """Optional ~2B-parameter desktop accuracy tier distilled from ensemble open-weight teachers."""

    name: str = "openramble-studio-2b-tdt"
    n_layers: int = 26
    d_model: int = 1792
    d_ff: int = 7168
    n_heads: int = 14
    conv_kernel: int = 9
    subsampling_factor: int = 8
    subsampling_channels: int = 256
    pred_hidden: int = 768
    pred_layers: int = 2
    joint_hidden: int = 768
    vocab_size: int = 9206
    n_durations: int = 5
    encoder_quant: QuantFormat = "q4_k"
    decoder_quant: QuantFormat = "q8_0"
    min_host_ram_gb: int = 16
    desktop_only: bool = True
    teachers: tuple[str, ...] = ("qwen3-asr-1.7b", "gigaam-v3-rnnt", "whisper-large-v3-turbo")
    target_en_wer_max: float = 0.045
    target_ru_wer_max: float = 0.048

    def estimate_size(self) -> dict[str, Any]:
        d, ff = self.d_model, self.d_ff
        # Per Conformer block linear params: 2*(2*d*ff) + 5*d*d + 3*d*d = 4*d*ff + 8*d*d
        block_mats = [
            (ff, d), (d, ff), (d, d), (d, d), (d, d), (d, d), (d, d),
            (2 * d, d), (d, d), (ff, d), (d, ff),
        ]
        blk_p = sum(r * c for r, c in block_mats) + (16 + self.conv_kernel) * d
        blk_b = (
            sum(quantized_matrix_bytes(r, c, self.encoder_quant) for r, c in block_mats)
            + (16 + self.conv_kernel) * d * 4
        )
        enc_p = self.n_layers * blk_p
        enc_b = self.n_layers * blk_b

        pv = self.vocab_size + 1
        jn = pv + self.n_durations
        h, jh = self.pred_hidden, self.joint_hidden
        dec_mats = [(pv, h), (jh, d), (jh, h), (jn, jh)] + [(4 * h, h)] * (2 * self.pred_layers)
        dec_p = sum(r * c for r, c in dec_mats)
        dec_b = sum(quantized_matrix_bytes(r, c, self.decoder_quant) for r, c in dec_mats)

        total_p = enc_p + dec_p
        total_b = enc_b + dec_b + 512 * 1024
        return {
            "name": self.name,
            "total_params": total_p,
            "total_params_b": round(total_p / 1e9, 3),
            "disk_bytes": total_b,
            "disk_mib": round(total_b / MIB, 1),
            "desktop_only": self.desktop_only,
            "min_host_ram_gb": self.min_host_ram_gb,
            "teachers": list(self.teachers),
        }


# ---------------------------------------------------------------------------
# 4. Tiny <25 MB Local TTS Companion Contract (`m-tiny-tts`)
# ---------------------------------------------------------------------------

@dataclass(frozen=True)
class TinyTtsSpec:
    """Strict budget and privacy contract for the `<25 MB` local confirmation TTS companion."""

    name: str = "openramble-tiny-tts-confirm"
    acoustic_model_bytes: int = 10 * MIB  # ~10 MiB Q8_0 prosody/acoustic predictor
    vocoder_bytes: int = 6 * MIB          # ~6 MiB Q8_0 lightweight neural vocoder
    lexicon_bytes: int = 2 * MIB          # ~2 MiB G2P / phoneme rules
    sample_rate: int = 24000
    target_ttfa_ms: float = 35.0
    max_utterance_s: float = 6.0
    network_required: bool = False
    use_cases: tuple[str, ...] = ("claude_code_loop", "carplay", "walk_mode")

    @property
    def total_disk_bytes(self) -> int:
        return self.acoustic_model_bytes + self.vocoder_bytes + self.lexicon_bytes

    @property
    def total_disk_mb(self) -> float:
        return self.total_disk_bytes / MIB

    def validate(self) -> dict[str, Any]:
        errors: list[str] = []
        if self.network_required:
            errors.append("Tiny TTS companion must be 100% offline (network_required must be False)")
        if self.total_disk_mb >= TINY_TTS_MAX_DISK_MB:
            errors.append(
                f"Tiny TTS disk size {self.total_disk_mb:.2f} MiB >= {TINY_TTS_MAX_DISK_MB:.2f} MiB ceiling"
            )
        if self.target_ttfa_ms > TINY_TTS_MAX_TTFA_MS:
            errors.append(
                f"Tiny TTS TTFA {self.target_ttfa_ms:.1f} ms > {TINY_TTS_MAX_TTFA_MS:.1f} ms ceiling"
            )
        if self.sample_rate not in (16000, 22050, 24000):
            errors.append(f"unexpected sample_rate {self.sample_rate}")
        if self.max_utterance_s <= 0.0 or self.max_utterance_s > 10.0:
            errors.append(f"max_utterance_s must be in (0, 10], got {self.max_utterance_s}")
        if errors:
            raise ValueError("Tiny TTS contract validation failed: " + "; ".join(errors))
        return {
            "valid": True,
            "total_disk_mb": round(self.total_disk_mb, 3),
            "target_ttfa_ms": self.target_ttfa_ms,
            "sample_rate": self.sample_rate,
            "offline_only": not self.network_required,
        }


@dataclass(frozen=True)
class TtsAudioOutput:
    pcm: np.ndarray  # mono float32 in [-1.0, 1.0]
    sample_rate: int
    duration_s: float
    ttfa_ms: float
    language: str


@runtime_checkable
class TinyTtsCompanion(Protocol):
    """Runtime interface contract for local brief-confirmation TTS engines."""

    @property
    def spec(self) -> TinyTtsSpec: ...

    def synthesize(self, text: str, *, language: str = "en", speaking_rate: float = 1.0) -> TtsAudioOutput: ...


class SyntheticTinyTtsReference:
    """Offline deterministic contract verifier implementing `TinyTtsCompanion` for CI/unit tests."""

    def __init__(self, spec: TinyTtsSpec | None = None) -> None:
        self._spec = spec or TinyTtsSpec()
        self._spec.validate()

    @property
    def spec(self) -> TinyTtsSpec:
        return self._spec

    def synthesize(self, text: str, *, language: str = "en", speaking_rate: float = 1.0) -> TtsAudioOutput:
        cleaned = text.strip()
        if not cleaned:
            raise ValueError("TTS confirmation text must not be empty")
        if not (0.5 <= speaking_rate <= 2.0):
            raise ValueError(f"speaking_rate must be in [0.5, 2.0], got {speaking_rate}")

        # Deterministic duration proportional to character length, capped to contract limit
        est_s = min(self._spec.max_utterance_s, max(0.18, len(cleaned) * 0.055 / speaking_rate))
        n_samples = int(round(est_s * self._spec.sample_rate))
        t = np.arange(n_samples, dtype=np.float32) / float(self._spec.sample_rate)
        # Smooth multi-harmonic voice-like envelope in [-0.5, 0.5]
        f0 = 185.0 if language == "en" else 165.0
        env = np.sin(np.pi * np.clip(t / max(est_s, 1e-4), 0.0, 1.0)) ** 0.5
        pcm = (0.35 * env * (0.7 * np.sin(2.0 * np.pi * f0 * t) + 0.3 * np.sin(4.0 * np.pi * f0 * t))).astype(
            np.float32
        )
        return TtsAudioOutput(
            pcm=pcm,
            sample_rate=self._spec.sample_rate,
            duration_s=round(n_samples / float(self._spec.sample_rate), 4),
            ttfa_ms=min(self._spec.target_ttfa_ms, 18.0),
            language=language,
        )
