"""Declarative Voice v6 unified training recipe, validator, physics augmentation, and batch sampler.

Encodes every lesson from the December 21, 2026 model audit directly as executable invariants:
  1. Hard exclusion of `yodas2_el` (corrupted Greek labels that leaked Greek glyphs into English)
     and default exclusion of `golos` (licence hold); MIT-licensed GigaAM is permitted as an
     optional Russian teacher.
  2. Mandatory balanced EN + RU real-room café sampling ratio (fixes the 0-RU-café sampler bug).
  3. Near-field physics augmentation: 1–4 kHz far-field roll-off, room RIR decay/DRR contrast,
     and paired clean->noisy knowledge-distillation weight (`m-nfo-kd`).
  4. Whisper acoustic calibration: -20 to -35 dB gain augmentation with digital-floor guard,
     plus pre-recognition gain normalization helper (`m-whisper`).
  5. Bilingual mid-sentence code-switching slice preserving Latin tech terms inside Cyrillic
     and EU utterances (`m-code-switch`).
  6. Target-Speaker FiLM (256-d, rank 64) + 80 ms FDDT (4-d) curriculum matching `ore_model.c`,
     with mandatory high lock-off empty/silence reward weight (`>= 6.0`, preventing the Voice 5.1
     regression where dropping weight to 0.5 produced 2,203 stray Russian insertions vs 212).
"""
from __future__ import annotations

import math
import re
from dataclasses import asdict, dataclass, field
from typing import Any

import numpy as np

# Datasets unconditionally banned due to verified label corruption
CORRUPTED_DATASETS: frozenset[str] = frozenset({"yodas2_el"})

# Datasets blocked by default pending legal/licence clearance
LICENCE_HELD_DATASETS: frozenset[str] = frozenset({"golos", "golos_crowd", "golos_farfield"})

# Permitted Russian teacher choices (MIT or human-cleared)
ALLOWED_RUSSIAN_TEACHERS: frozenset[str] = frozenset(
    {"gigaam-v3-rnnt", "gigaam-v3-e2e-rnnt", "human-only"}
)

MIN_LOCK_OFF_EMPTY_WEIGHT: float = 6.0
MIN_REAL_CAFE_SHARE_PER_LANG: float = 0.04
MAX_CAFE_LANG_IMBALANCE_RATIO: float = 2.0
MIN_CODE_SWITCH_SHARE: float = 0.05

_LATIN_WORD_RE = re.compile(r"[A-Za-z][A-Za-z0-9._+-]*")
_CYRILLIC_WORD_RE = re.compile(r"[А-Яа-яЁё]+")


class RecipeValidationError(ValueError):
    """Raised when a Voice v6 recipe violates a data, physics, or Voice Lock invariant."""


@dataclass(frozen=True)
class SourceSpec:
    """One manifest source in the unified Voice v6 training mix."""

    name: str
    language: str
    share: float
    domain: str  # "clean", "real_cafe", "code_switch", "crowd_empty", "replay_eu", "hebrew"
    licence: str = "CC-BY-4.0"
    teacher: str | None = None


@dataclass(frozen=True)
class NearFieldPhysicsConfig:
    """Near-field vs far-field acoustic physics & clean->noisy KD settings."""

    far_rolloff_hz_low: float = 1000.0
    far_rolloff_hz_high: float = 4000.0
    far_rolloff_db: float = 10.0  # attenuation across 1–4 kHz band for distant talkers
    near_drr_db: tuple[float, float] = (2.0, 14.0)
    far_drr_db: tuple[float, float] = (-28.0, -6.0)
    room_rt60_s: tuple[float, float] = (0.20, 0.95)
    nfo_kd_loss_weight: float = 0.35  # clean-teacher -> noisy-student logit/encoder KD weight
    apply_prob: float = 0.65


@dataclass(frozen=True)
class WhisperCalibrationConfig:
    """Whisper (-20 to -35 dB) augmentation and pre-recognition gain normalization config."""

    apply_prob: float = 0.12
    gain_db_range: tuple[float, float] = (-35.0, -20.0)
    min_rms_dbfs: float = -58.0  # floor check prevents underflow into digital zero
    pre_rec_target_dbfs: float = -22.0
    pre_rec_max_gain_db: float = 28.0
    pre_rec_silence_floor_dbfs: float = -60.0


@dataclass(frozen=True)
class TargetSpeakerCurriculumStage:
    """One stage in the FiLM (256-d) + 80 ms FDDT (4-d) Target-Speaker curriculum."""

    name: str
    step_fraction: float
    film_enabled: bool
    fddt_enabled: bool
    lock_on_prob: float
    empty_stranger_prob: float
    lock_off_empty_weight: float


@dataclass(frozen=True)
class UnifiedV6Recipe:
    """Complete declarative Voice v6 training recipe."""

    name: str = "openramble-voice-v6-unified"
    base_checkpoint: str = "parakeet-ultra-v3-extended"
    russian_teacher: str = "gigaam-v3-rnnt"
    russian_teacher_licence: str = "MIT"
    allow_licensed_golos: bool = False
    film_dim: int = 256
    film_rank: int = 64
    fddt_dim: int = 4
    fddt_step_ms: int = 80
    lock_off_empty_weight: float = 8.0
    physics: NearFieldPhysicsConfig = field(default_factory=NearFieldPhysicsConfig)
    whisper: WhisperCalibrationConfig = field(default_factory=WhisperCalibrationConfig)
    sources: tuple[SourceSpec, ...] = (
        SourceSpec("granary_en_hq", "en", 0.22, "clean", "CC-BY-4.0", "qwen3-asr-1.7b"),
        SourceSpec("ru_curated_speech", "ru", 0.18, "clean", "CC-BY-4.0", "gigaam-v3-rnnt"),
        SourceSpec("en_real_room_cafe", "en", 0.08, "real_cafe", "CC-BY-4.0", "qwen3-asr-1.7b"),
        SourceSpec("ru_real_room_cafe", "ru", 0.08, "real_cafe", "CC-BY-4.0", "gigaam-v3-rnnt"),
        SourceSpec("code_switch_ru_en", "ru-en", 0.10, "code_switch", "CC-BY-4.0", "qwen3-asr-1.7b"),
        SourceSpec("crowd_stranger_empty", "multi", 0.12, "crowd_empty", "CC-BY-4.0", None),
        SourceSpec("eu23_replay", "eu23", 0.14, "replay_eu", "CC-BY-4.0", "granary-v2"),
        SourceSpec("hebrew_v2_curated", "he", 0.08, "hebrew", "CC-BY-4.0", "ivrit-whisper-turbo"),
    )
    curriculum: tuple[TargetSpeakerCurriculumStage, ...] = (
        TargetSpeakerCurriculumStage(
            name="stage1_nfo_kd_warmup",
            step_fraction=0.25,
            film_enabled=False,
            fddt_enabled=False,
            lock_on_prob=0.0,
            empty_stranger_prob=0.10,
            lock_off_empty_weight=8.0,
        ),
        TargetSpeakerCurriculumStage(
            name="stage2_film_fddt_joint",
            step_fraction=0.50,
            film_enabled=True,
            fddt_enabled=True,
            lock_on_prob=0.50,
            empty_stranger_prob=0.15,
            lock_off_empty_weight=8.0,
        ),
        TargetSpeakerCurriculumStage(
            name="stage3_hard_crowd_whisper_polish",
            step_fraction=0.25,
            film_enabled=True,
            fddt_enabled=True,
            lock_on_prob=0.60,
            empty_stranger_prob=0.20,
            lock_off_empty_weight=9.0,
        ),
    )

    def to_dict(self) -> dict[str, Any]:
        return asdict(self)


def _normalize_dataset_id(name: str) -> str:
    return re.sub(r"[\s\-]+", "_", name.strip().lower())


def validate_recipe(recipe: UnifiedV6Recipe) -> dict[str, Any]:
    """Validate every Voice v6 safety, data hygiene, physics, and Voice Lock invariant.

    Raises `RecipeValidationError` with all violations concatenated when invalid.
    """
    errors: list[str] = []

    if not recipe.sources:
        errors.append("sources list must not be empty")

    # 1. Dataset blocklist checks (yodas2_el always banned; golos banned unless explicitly cleared)
    total_share = 0.0
    en_cafe_share = 0.0
    ru_cafe_share = 0.0
    code_switch_share = 0.0
    empty_share = 0.0
    seen_names: set[str] = set()

    for src in recipe.sources:
        norm = _normalize_dataset_id(src.name)
        if norm in seen_names:
            errors.append(f"duplicate source name: {src.name}")
        seen_names.add(norm)

        if src.share <= 0.0:
            errors.append(f"source '{src.name}' share must be > 0, got {src.share}")
        total_share += src.share

        for banned in CORRUPTED_DATASETS:
            if banned in norm:
                errors.append(
                    f"source '{src.name}' matches corrupted dataset '{banned}' "
                    "(caused stray Greek letters in accented English; unconditionally excluded)"
                )
        if not recipe.allow_licensed_golos:
            for held in LICENCE_HELD_DATASETS:
                if norm == held or norm.startswith("golos"):
                    errors.append(
                        f"source '{src.name}' is excluded by default pending licence sign-off ('golos')"
                    )
                    break

        if src.domain == "real_cafe":
            if src.language == "en":
                en_cafe_share += src.share
            elif src.language == "ru":
                ru_cafe_share += src.share
        elif src.domain == "code_switch":
            code_switch_share += src.share
        elif src.domain == "crowd_empty":
            empty_share += src.share

    if abs(total_share - 1.0) > 1e-4:
        errors.append(f"source shares must sum to 1.0, got {total_share:.6f}")

    # 2. Russian teacher licence guard (GigaAM MIT allowed)
    if recipe.russian_teacher not in ALLOWED_RUSSIAN_TEACHERS:
        errors.append(f"unsupported russian_teacher '{recipe.russian_teacher}'")
    if recipe.russian_teacher.startswith("gigaam") and recipe.russian_teacher_licence != "MIT":
        errors.append(f"GigaAM teacher requires licence 'MIT', got '{recipe.russian_teacher_licence}'")

    # 3. Mandatory EN + RU real-room café sampling ratio (fixes 0-RU-café sampler bug)
    if en_cafe_share < MIN_REAL_CAFE_SHARE_PER_LANG:
        errors.append(
            f"English real_cafe share {en_cafe_share:.4f} < minimum {MIN_REAL_CAFE_SHARE_PER_LANG:.4f}"
        )
    if ru_cafe_share < MIN_REAL_CAFE_SHARE_PER_LANG:
        errors.append(
            f"Russian real_cafe share {ru_cafe_share:.4f} < minimum {MIN_REAL_CAFE_SHARE_PER_LANG:.4f} "
            "(regression guard for 0-RU-café sampler bug)"
        )
    if en_cafe_share > 0 and ru_cafe_share > 0:
        ratio = max(en_cafe_share / ru_cafe_share, ru_cafe_share / en_cafe_share)
        if ratio > MAX_CAFE_LANG_IMBALANCE_RATIO:
            errors.append(
                f"EN/RU real_cafe ratio {ratio:.2f}x exceeds max imbalance {MAX_CAFE_LANG_IMBALANCE_RATIO:.2f}x"
            )

    # 4. Bilingual code-switching slice
    if code_switch_share < MIN_CODE_SWITCH_SHARE:
        errors.append(
            f"code_switch share {code_switch_share:.4f} < minimum {MIN_CODE_SWITCH_SHARE:.4f}"
        )
    if empty_share <= 0.0:
        errors.append("crowd_empty share must be > 0 to train Voice Lock silence/stranger rejection")

    # 5. Near-field physics & NFO-KD checks
    p = recipe.physics
    if not (500.0 <= p.far_rolloff_hz_low < p.far_rolloff_hz_high <= 6000.0):
        errors.append(
            f"invalid far-field roll-off band ({p.far_rolloff_hz_low}, {p.far_rolloff_hz_high}) Hz"
        )
    if p.far_rolloff_db < 3.0:
        errors.append(f"far_rolloff_db must be >= 3.0 dB, got {p.far_rolloff_db}")
    if p.nfo_kd_loss_weight <= 0.0:
        errors.append(f"nfo_kd_loss_weight must be > 0, got {p.nfo_kd_loss_weight}")
    if p.near_drr_db[0] <= p.far_drr_db[1]:
        errors.append("near-field DRR lower bound must exceed far-field DRR upper bound")

    # 6. Whisper calibration checks (-20 to -35 dB + floor guard)
    w = recipe.whisper
    if w.apply_prob <= 0.0:
        errors.append("whisper apply_prob must be > 0")
    low_db, high_db = w.gain_db_range
    if not (-40.0 <= low_db <= -30.0 and -25.0 <= high_db <= -15.0 and low_db < high_db):
        errors.append(f"whisper gain_db_range {w.gain_db_range} must cover quiet -20..-35 dB range")
    if w.min_rms_dbfs < -70.0 or w.min_rms_dbfs > -45.0:
        errors.append(f"whisper min_rms_dbfs out of safe floor range [-70, -45]: {w.min_rms_dbfs}")

    # 7. Target-Speaker FiLM/FDDT geometry & lock-off empty reward weight (>= 6.0)
    if recipe.film_dim != 256:
        errors.append(f"ORE requires film_dim == 256 (WeSpeaker), got {recipe.film_dim}")
    if not (1 <= recipe.film_rank <= 1024):
        errors.append(f"film_rank out of ORE range [1, 1024]: {recipe.film_rank}")
    if recipe.fddt_dim != 4 or recipe.fddt_step_ms != 80:
        errors.append(
            f"ORE requires fddt_dim == 4 at 80 ms step, got dim={recipe.fddt_dim}, step={recipe.fddt_step_ms}"
        )
    if recipe.lock_off_empty_weight < MIN_LOCK_OFF_EMPTY_WEIGHT:
        errors.append(
            f"lock_off_empty_weight {recipe.lock_off_empty_weight} < {MIN_LOCK_OFF_EMPTY_WEIGHT} "
            "(Voice 5.1 dropped this to 0.5 and inserted 2,203 stray Russian words)"
        )

    if not recipe.curriculum:
        errors.append("curriculum must define at least one stage")
    else:
        frac_sum = sum(st.step_fraction for st in recipe.curriculum)
        if abs(frac_sum - 1.0) > 1e-4:
            errors.append(f"curriculum step_fractions must sum to 1.0, got {frac_sum:.4f}")
        for st in recipe.curriculum:
            if st.lock_off_empty_weight < MIN_LOCK_OFF_EMPTY_WEIGHT:
                errors.append(
                    f"curriculum stage '{st.name}' lock_off_empty_weight "
                    f"{st.lock_off_empty_weight} < {MIN_LOCK_OFF_EMPTY_WEIGHT}"
                )
        if not any(st.film_enabled and st.fddt_enabled for st in recipe.curriculum):
            errors.append("curriculum must include at least one stage with both FiLM and FDDT enabled")

    if errors:
        raise RecipeValidationError("Unified v6 recipe validation failed:\n- " + "\n- ".join(errors))

    return {
        "valid": True,
        "en_real_cafe_share": round(en_cafe_share, 4),
        "ru_real_cafe_share": round(ru_cafe_share, 4),
        "code_switch_share": round(code_switch_share, 4),
        "crowd_empty_share": round(empty_share, 4),
        "lock_off_empty_weight": recipe.lock_off_empty_weight,
        "russian_teacher": recipe.russian_teacher,
        "n_sources": len(recipe.sources),
        "n_curriculum_stages": len(recipe.curriculum),
    }


# ---------------------------------------------------------------------------
# Near-Field Physics & Whisper Calibration Signal Processing (pure NumPy)
# ---------------------------------------------------------------------------

def rms_dbfs(audio: np.ndarray, eps: float = 1e-9) -> float:
    x = np.asarray(audio, dtype=np.float64)
    if x.size == 0:
        return -180.0
    rms = float(np.sqrt(np.mean(x * x)))
    return 20.0 * math.log10(max(rms, eps))


def apply_farfield_rolloff_and_rir(
    far_audio: np.ndarray,
    *,
    sample_rate: int = 16000,
    rolloff_hz_low: float = 1000.0,
    rolloff_hz_high: float = 4000.0,
    rolloff_db: float = 10.0,
    rt60_s: float = 0.55,
    drr_db: float = -14.0,
    seed: int = 0,
) -> np.ndarray:
    """Apply 1–4 kHz far-field spectral roll-off and synthetic room impulse response (pure NumPy)."""
    x = np.asarray(far_audio, dtype=np.float64)
    if x.size == 0:
        return x.astype(np.float32)

    # 1. Frequency-domain smooth high-frequency roll-off across [rolloff_hz_low, rolloff_hz_high]
    n = x.size
    spec = np.fft.rfft(x)
    freqs = np.fft.rfftfreq(n, d=1.0 / sample_rate)
    ramp = np.clip((freqs - rolloff_hz_low) / max(rolloff_hz_high - rolloff_hz_low, 1.0), 0.0, 1.0)
    atten_db = -rolloff_db * ramp
    spec *= 10.0 ** (atten_db / 20.0)
    shaped = np.fft.irfft(spec, n=n)

    # 2. Synthetic exponential-decay RIR with controlled direct-to-reverberant ratio (DRR)
    rng = np.random.default_rng(seed)
    rir_len = max(32, min(int(rt60_s * sample_rate * 0.5), n))
    t = np.arange(rir_len, dtype=np.float64) / sample_rate
    decay = np.exp(-6.907755 * t / max(rt60_s, 0.05))
    tail = rng.standard_normal(rir_len) * decay
    tail[0] = 0.0
    tail_norm = float(np.sqrt(np.sum(tail * tail))) + 1e-9
    direct_gain = 10.0 ** (drr_db / 20.0)
    rir = tail / tail_norm
    rir[0] = direct_gain
    rir /= float(np.sqrt(np.sum(rir * rir))) + 1e-9

    # Fast FFT convolution trimmed to input length
    conv_len = 1 << (n + rir_len - 1).bit_length()
    out = np.fft.irfft(np.fft.rfft(shaped, conv_len) * np.fft.rfft(rir, conv_len), conv_len)[:n]
    return np.clip(out, -1.0, 1.0).astype(np.float32)


def apply_whisper_augmentation(
    audio: np.ndarray,
    *,
    gain_db: float = -30.0,
    config: WhisperCalibrationConfig | None = None,
) -> tuple[np.ndarray, dict[str, float]]:
    """Attenuate speech into the whisper loudness range while enforcing the digital floor guard."""
    cfg = config or WhisperCalibrationConfig()
    x = np.asarray(audio, dtype=np.float32)
    in_db = rms_dbfs(x)
    lo, hi = cfg.gain_db_range
    clamped_gain_db = float(np.clip(gain_db, lo, hi))
    target_db = max(in_db + clamped_gain_db, cfg.min_rms_dbfs)
    applied_gain_db = target_db - in_db
    scale = 10.0 ** (applied_gain_db / 20.0)
    out = np.clip(x * scale, -1.0, 1.0).astype(np.float32)
    return out, {
        "input_dbfs": round(in_db, 2),
        "requested_gain_db": round(gain_db, 2),
        "applied_gain_db": round(applied_gain_db, 2),
        "output_dbfs": round(rms_dbfs(out), 2),
        "floor_clamped": float(in_db + clamped_gain_db < cfg.min_rms_dbfs),
    }


def normalize_quiet_audio(
    audio: np.ndarray,
    *,
    config: WhisperCalibrationConfig | None = None,
) -> tuple[np.ndarray, float]:
    """Pre-recognition gain normalization for quiet/whisper takes without boosting pure silence.

    Returns `(normalized_audio, applied_gain_db)`.
    """
    cfg = config or WhisperCalibrationConfig()
    x = np.asarray(audio, dtype=np.float32)
    level_db = rms_dbfs(x)
    if level_db < cfg.pre_rec_silence_floor_dbfs:
        return x.copy(), 0.0
    needed_db = cfg.pre_rec_target_dbfs - level_db
    if needed_db <= 0.0:
        return x.copy(), 0.0
    gain_db = min(needed_db, cfg.pre_rec_max_gain_db)
    scale = 10.0 ** (gain_db / 20.0)
    peak = float(np.max(np.abs(x))) if x.size else 0.0
    if peak * scale > 0.98:
        scale = 0.98 / max(peak, 1e-9)
        gain_db = 20.0 * math.log10(max(scale, 1e-9))
    return np.clip(x * scale, -1.0, 1.0).astype(np.float32), round(float(gain_db), 2)


def validate_code_switch_sample(text: str, required_latin_terms: list[str] | None = None) -> bool:
    """Verify a bilingual RU-EN code-switching label preserves Latin terms inside Cyrillic text."""
    has_cyr = bool(_CYRILLIC_WORD_RE.search(text))
    latin_tokens = {m.group(0).lower() for m in _LATIN_WORD_RE.finditer(text)}
    if not (has_cyr and latin_tokens):
        return False
    if required_latin_terms:
        for term in required_latin_terms:
            if term.lower() not in latin_tokens:
                return False
    return True


# ---------------------------------------------------------------------------
# Deterministic Stratified Batch Sampler
# ---------------------------------------------------------------------------

class UnifiedBatchSampler:
    """Exact-proportion deterministic sampler guaranteeing balanced EN+RU café & lock-off empty mix."""

    def __init__(self, recipe: UnifiedV6Recipe, *, seed: int = 20261221) -> None:
        validate_recipe(recipe)
        self.recipe = recipe
        self.rng = np.random.default_rng(seed)

    def sample_epoch_plan(self, n_items: int, stage_index: int = 1) -> list[dict[str, Any]]:
        """Generate an exact deterministic sampling schedule of `n_items` training examples."""
        if n_items < len(self.recipe.sources):
            raise ValueError(f"n_items ({n_items}) must be >= number of sources ({len(self.recipe.sources)})")
        stage = self.recipe.curriculum[stage_index]

        # Largest-remainder allocation guarantees every source meets its exact share
        raw = [src.share * n_items for src in self.recipe.sources]
        counts = [int(math.floor(v)) for v in raw]
        remainder = n_items - sum(counts)
        order = sorted(range(len(raw)), key=lambda i: raw[i] - counts[i], reverse=True)
        for idx in order[:remainder]:
            counts[idx] += 1

        plan: list[dict[str, Any]] = []
        for src, count in zip(self.recipe.sources, counts):
            for k in range(count):
                is_empty = src.domain == "crowd_empty"
                lock_on = bool(
                    stage.film_enabled and (self.rng.random() < stage.lock_on_prob)
                )
                apply_whisper = (not is_empty) and bool(
                    self.rng.random() < self.recipe.whisper.apply_prob
                )
                whisper_db = (
                    float(self.rng.uniform(*self.recipe.whisper.gain_db_range))
                    if apply_whisper
                    else 0.0
                )
                apply_nfo = bool(self.rng.random() < self.recipe.physics.apply_prob)
                loss_weight = (
                    stage.lock_off_empty_weight if (is_empty and not lock_on) else 1.0
                )
                plan.append(
                    {
                        "source": src.name,
                        "language": src.language,
                        "domain": src.domain,
                        "sample_index": k,
                        "is_empty_target": is_empty,
                        "film_active": lock_on,
                        "fddt_active": bool(lock_on and stage.fddt_enabled),
                        "apply_nearfield_physics": apply_nfo,
                        "nfo_kd_weight": self.recipe.physics.nfo_kd_loss_weight if apply_nfo else 0.0,
                        "whisper_gain_db": round(whisper_db, 2),
                        "loss_weight": loss_weight,
                        "stage": stage.name,
                    }
                )

        perm = self.rng.permutation(len(plan))
        return [plan[int(i)] for i in perm]


def generate_training_manifest(
    recipe: UnifiedV6Recipe | None = None,
    *,
    n_preview_items: int = 200,
    seed: int = 20261221,
) -> dict[str, Any]:
    """Validate and render a declarative Voice v6 manifest with verified sampler coverage."""
    recipe = recipe or UnifiedV6Recipe()
    summary = validate_recipe(recipe)
    sampler = UnifiedBatchSampler(recipe, seed=seed)
    plan = sampler.sample_epoch_plan(n_preview_items, stage_index=1)
    domain_counts: dict[str, int] = {}
    cafe_by_lang: dict[str, int] = {}
    for row in plan:
        domain_counts[row["domain"]] = domain_counts.get(row["domain"], 0) + 1
        if row["domain"] == "real_cafe":
            cafe_by_lang[row["language"]] = cafe_by_lang.get(row["language"], 0) + 1
    return {
        "recipe": recipe.to_dict(),
        "validation": summary,
        "sampler_preview": {
            "n_items": n_preview_items,
            "domain_counts": domain_counts,
            "real_cafe_by_language": cafe_by_lang,
            "whisper_items": sum(1 for r in plan if r["whisper_gain_db"] < 0.0),
            "lock_off_empty_items": sum(
                1 for r in plan if r["is_empty_target"] and not r["film_active"]
            ),
        },
    }
