"""Shared-encoder multi-head adapters and GGUF tensor schema matching `engine/include/ore_heads.h`.

Implements three lightweight heads attached to the FastConformer 80 ms encoder stream `[T, d_model]`:
  1. **Semantic EOU Head (`eou.*`)**: predicts `p_end_of_turn` vs `p_thinking_pause` from trailing
     encoder representations fused with explicit trailing pause duration features.
  2. **Affect-Inline Head (`affect.*`, strict `<= 18 MB` budget)**: predicts continuous
     `valence` in `[-1, 1]`, `arousal` in `[0, 1]`, and 5-way acoustic burst probabilities
     (`none`, `[laughter]`, `[sigh]`, `[hesitation]`, `[emphasis]`).
  3. **Multi-Talker Overlap Diarization Head (`diar.*`, Sortformer/DiCoW-style)**: predicts a
     `[T, 4]` frame-level speaker activity probability matrix supporting 2–4 simultaneous talkers.

Tensor names and metadata keys mirror `engine/src/ore_model.c` (`vad.*`, `enc.layers.{l}.spk_*`,
`openramble.*`). All forward passes run deterministically in pure NumPy.
"""
from __future__ import annotations

import math
from dataclasses import dataclass
from typing import Any

import numpy as np

MIB = 1024 * 1024
AFFECT_HEAD_MAX_BYTES = 18 * MIB
AFFECT_BURST_LABELS: tuple[str, ...] = (
    "none",
    "[laughter]",
    "[sigh]",
    "[hesitation]",
    "[emphasis]",
)
MAX_OVERLAP_SPEAKERS = 4


def _mm(a: np.ndarray, b: np.ndarray) -> np.ndarray:
    """2D matrix multiply via einsum (avoids Apple Accelerate AMX spurious FP-flag warnings)."""
    return np.einsum("ik,kj->ij", a, b)


def _mv(v: np.ndarray, m: np.ndarray) -> np.ndarray:
    return np.einsum("k,kj->j", v, m)


def _sigmoid(x: np.ndarray) -> np.ndarray:
    x_clip = np.clip(x, -40.0, 40.0)
    return 1.0 / (1.0 + np.exp(-x_clip))


def _silu(x: np.ndarray) -> np.ndarray:
    return x * _sigmoid(x)


def _softmax(x: np.ndarray, axis: int = -1) -> np.ndarray:
    shifted = x - np.max(x, axis=axis, keepdims=True)
    ex = np.exp(shifted)
    return ex / np.sum(ex, axis=axis, keepdims=True)


def _layer_norm(x: np.ndarray, weight: np.ndarray, bias: np.ndarray, eps: float = 1e-5) -> np.ndarray:
    mean = np.mean(x, axis=-1, keepdims=True)
    var = np.var(x, axis=-1, keepdims=True)
    return (x - mean) / np.sqrt(var + eps) * weight + bias


def _conv1d_same(x: np.ndarray, weight: np.ndarray, bias: np.ndarray) -> np.ndarray:
    """1D convolution on `[T, C_in]` with kernel `[K, C_in, C_out]` and `bias [C_out]` -> `[T, C_out]`."""
    t_len, _ = x.shape
    k, _, c_out = weight.shape
    pad = k // 2
    padded = np.pad(x, ((pad, pad), (0, 0)), mode="constant")
    out = np.zeros((t_len, c_out), dtype=np.float32)
    for tap in range(k):
        out += _mm(padded[tap : tap + t_len], weight[tap])
    return out + bias


@dataclass(frozen=True)
class TensorSpec:
    """GGUF tensor specification aligned with `engine/include/ore_heads.h` and `ore_model.c`."""

    name: str
    shape: tuple[int, ...]
    dtype: str  # "F32", "F16", "Q8_0"

    @property
    def num_elements(self) -> int:
        n = 1
        for dim in self.shape:
            n *= dim
        return n

    @property
    def nbytes(self) -> int:
        if self.dtype == "F32":
            return self.num_elements * 4
        if self.dtype == "F16":
            return self.num_elements * 2
        if self.dtype == "Q8_0":
            last = self.shape[-1]
            rows = self.num_elements // max(last, 1)
            return rows * math.ceil(last / 32) * 34
        raise ValueError(f"unsupported GGUF dtype: {self.dtype}")


# ---------------------------------------------------------------------------
# 1. Semantic End-of-Utterance (EOU) Head (`m-semantic-eou`)
# ---------------------------------------------------------------------------

@dataclass(frozen=True)
class SemanticEouConfig:
    d_model: int = 1024
    hidden: int = 128
    kernel: int = 5
    pause_dim: int = 4  # [pause_s, log1p(pause_s), pause_gt_0.5s, trailing_energy_drop]
    eou_threshold: float = 0.65
    dtype: str = "F16"


@dataclass(frozen=True)
class SemanticEouPrediction:
    p_end_of_turn: float
    p_thinking_pause: float
    is_end_of_turn: bool
    trailing_pause_s: float


class SemanticEouHead:
    """Predicts `p_end_of_turn` vs `p_thinking_pause` from encoder frames + pause duration."""

    def __init__(self, config: SemanticEouConfig | None = None, *, seed: int = 11) -> None:
        self.config = config or SemanticEouConfig()
        c = self.config
        if c.kernel < 1 or c.kernel % 2 == 0:
            raise ValueError(f"EOU context kernel must be positive odd: {c.kernel}")
        rng = np.random.default_rng(seed)
        self.proj_w = (rng.standard_normal((c.d_model, c.hidden)) / math.sqrt(c.d_model)).astype(np.float32)
        self.proj_b = np.zeros(c.hidden, dtype=np.float32)
        self.ctx_w = (rng.standard_normal((c.kernel, c.hidden, c.hidden)) / math.sqrt(c.hidden * c.kernel)).astype(
            np.float32
        )
        self.ctx_b = np.zeros(c.hidden, dtype=np.float32)
        self.pause_w = (rng.standard_normal((c.pause_dim, c.hidden)) / math.sqrt(c.pause_dim)).astype(np.float32)
        self.pause_b = np.zeros(c.hidden, dtype=np.float32)
        self.out_w = (rng.standard_normal((c.hidden, 2)) / math.sqrt(c.hidden)).astype(np.float32)
        self.out_b = np.zeros(2, dtype=np.float32)

    def gguf_schema(self) -> tuple[dict[str, Any], list[TensorSpec]]:
        c = self.config
        meta = {
            "openramble.heads.eou.enabled": True,
            "openramble.heads.eou.hidden": c.hidden,
            "openramble.heads.eou.context_kernel": c.kernel,
            "openramble.heads.eou.pause_dim": c.pause_dim,
            "openramble.heads.eou.threshold": c.eou_threshold,
            "openramble.heads.eou.activation": "silu",
        }
        tensors = [
            TensorSpec("eou.proj.weight", (c.d_model, c.hidden), c.dtype),
            TensorSpec("eou.proj.bias", (c.hidden,), "F32"),
            TensorSpec("eou.ctx.weight", (c.kernel, c.hidden, c.hidden), c.dtype),
            TensorSpec("eou.ctx.bias", (c.hidden,), "F32"),
            TensorSpec("eou.pause_proj.weight", (c.pause_dim, c.hidden), "F32"),
            TensorSpec("eou.pause_proj.bias", (c.hidden,), "F32"),
            TensorSpec("eou.out.weight", (c.hidden, 2), "F32"),
            TensorSpec("eou.out.bias", (2,), "F32"),
        ]
        return meta, tensors

    def forward(
        self,
        enc_frames: np.ndarray,
        trailing_pause_s: float,
        *,
        trailing_energy_drop: float = 0.0,
    ) -> SemanticEouPrediction:
        x = np.asarray(enc_frames, dtype=np.float32)
        if x.ndim != 2 or x.shape[1] != self.config.d_model:
            raise ValueError(f"expected enc_frames [T, {self.config.d_model}], got {x.shape}")
        if trailing_pause_s < 0.0:
            raise ValueError(f"trailing_pause_s must be >= 0, got {trailing_pause_s}")

        h = _silu(_mm(x, self.proj_w) + self.proj_b)
        h = _silu(_conv1d_same(h, self.ctx_w, self.ctx_b))
        # Recency-weighted pooling emphasizes the utterance boundary frames
        tail = h[-min(8, h.shape[0]) :]
        pooled = np.mean(tail, axis=0)

        pause_vec = np.array(
            [
                min(trailing_pause_s, 5.0),
                math.log1p(trailing_pause_s),
                1.0 if trailing_pause_s >= 0.5 else 0.0,
                float(np.clip(trailing_energy_drop, -1.0, 1.0)),
            ],
            dtype=np.float32,
        )
        fused = _silu(pooled + _mv(pause_vec, self.pause_w) + self.pause_b)
        logits = _mv(fused, self.out_w) + self.out_b
        probs = _softmax(logits, axis=-1)
        p_eou = float(probs[0])
        p_think = float(probs[1])
        return SemanticEouPrediction(
            p_end_of_turn=p_eou,
            p_thinking_pause=p_think,
            is_end_of_turn=p_eou >= self.config.eou_threshold,
            trailing_pause_s=trailing_pause_s,
        )


# ---------------------------------------------------------------------------
# 2. Affect-Inline Head (`m-affect-inline`, +18 MB strict budget)
# ---------------------------------------------------------------------------

@dataclass(frozen=True)
class AffectInlineConfig:
    d_model: int = 1024
    hidden: int = 512
    n_layers: int = 2
    ff_mult: int = 2
    n_burst_classes: int = len(AFFECT_BURST_LABELS)
    dtype: str = "F16"
    max_bytes: int = AFFECT_HEAD_MAX_BYTES


@dataclass(frozen=True)
class AffectInlinePrediction:
    valence: float  # [-1.0, 1.0]
    arousal: float  # [0.0, 1.0]
    frame_burst_probs: np.ndarray  # [T, 5]
    utterance_burst_probs: dict[str, float]
    dominant_burst: str


class AffectInlineHead:
    """Paralinguistic valence/arousal + acoustic burst detector within the +18 MB budget."""

    def __init__(self, config: AffectInlineConfig | None = None, *, seed: int = 23) -> None:
        self.config = config or AffectInlineConfig()
        c = self.config
        if c.n_burst_classes != len(AFFECT_BURST_LABELS):
            raise ValueError(f"n_burst_classes must be {len(AFFECT_BURST_LABELS)}, got {c.n_burst_classes}")
        total_bytes = self.total_gguf_bytes()
        if total_bytes > c.max_bytes:
            raise ValueError(
                f"Affect-Inline head exceeds budget: {total_bytes / MIB:.2f} MiB > {c.max_bytes / MIB:.2f} MiB"
            )

        rng = np.random.default_rng(seed)
        self.proj_w = (rng.standard_normal((c.d_model, c.hidden)) / math.sqrt(c.d_model)).astype(np.float32)
        self.proj_b = np.zeros(c.hidden, dtype=np.float32)
        ff = c.hidden * c.ff_mult
        self.blocks: list[dict[str, np.ndarray]] = []
        for _ in range(c.n_layers):
            self.blocks.append(
                {
                    "norm_w": np.ones(c.hidden, dtype=np.float32),
                    "norm_b": np.zeros(c.hidden, dtype=np.float32),
                    "ff1_w": (rng.standard_normal((c.hidden, ff)) / math.sqrt(c.hidden)).astype(np.float32),
                    "ff1_b": np.zeros(ff, dtype=np.float32),
                    "ff2_w": (rng.standard_normal((ff, c.hidden)) / math.sqrt(ff)).astype(np.float32),
                    "ff2_b": np.zeros(c.hidden, dtype=np.float32),
                }
            )
        self.va_w = (rng.standard_normal((c.hidden, 2)) / math.sqrt(c.hidden)).astype(np.float32)
        self.va_b = np.zeros(2, dtype=np.float32)
        self.burst_w = (rng.standard_normal((c.hidden, c.n_burst_classes)) / math.sqrt(c.hidden)).astype(np.float32)
        self.burst_b = np.zeros(c.n_burst_classes, dtype=np.float32)

    def gguf_schema(self) -> tuple[dict[str, Any], list[TensorSpec]]:
        c = self.config
        ff = c.hidden * c.ff_mult
        meta = {
            "openramble.heads.affect.enabled": True,
            "openramble.heads.affect.hidden": c.hidden,
            "openramble.heads.affect.n_layers": c.n_layers,
            "openramble.heads.affect.burst_labels": list(AFFECT_BURST_LABELS),
            "openramble.heads.affect.max_bytes": c.max_bytes,
        }
        tensors = [
            TensorSpec("affect.proj.weight", (c.d_model, c.hidden), c.dtype),
            TensorSpec("affect.proj.bias", (c.hidden,), "F32"),
        ]
        for i in range(c.n_layers):
            tensors.extend(
                [
                    TensorSpec(f"affect.blocks.{i}.norm.weight", (c.hidden,), "F32"),
                    TensorSpec(f"affect.blocks.{i}.norm.bias", (c.hidden,), "F32"),
                    TensorSpec(f"affect.blocks.{i}.ff1.weight", (c.hidden, ff), c.dtype),
                    TensorSpec(f"affect.blocks.{i}.ff1.bias", (ff,), "F32"),
                    TensorSpec(f"affect.blocks.{i}.ff2.weight", (ff, c.hidden), c.dtype),
                    TensorSpec(f"affect.blocks.{i}.ff2.bias", (c.hidden,), "F32"),
                ]
            )
        tensors.extend(
            [
                TensorSpec("affect.va.weight", (c.hidden, 2), "F32"),
                TensorSpec("affect.va.bias", (2,), "F32"),
                TensorSpec("affect.burst.weight", (c.hidden, c.n_burst_classes), "F32"),
                TensorSpec("affect.burst.bias", (c.n_burst_classes,), "F32"),
            ]
        )
        return meta, tensors

    def total_gguf_bytes(self) -> int:
        _, tensors = self.gguf_schema()
        return sum(t.nbytes for t in tensors)

    def forward(self, enc_frames: np.ndarray) -> AffectInlinePrediction:
        x = np.asarray(enc_frames, dtype=np.float32)
        if x.ndim != 2 or x.shape[1] != self.config.d_model:
            raise ValueError(f"expected enc_frames [T, {self.config.d_model}], got {x.shape}")

        h = _silu(_mm(x, self.proj_w) + self.proj_b)
        for blk in self.blocks:
            n = _layer_norm(h, blk["norm_w"], blk["norm_b"])
            h = h + _mm(_silu(_mm(n, blk["ff1_w"]) + blk["ff1_b"]), blk["ff2_w"]) + blk["ff2_b"]

        pooled = np.mean(h, axis=0)
        va_raw = _mv(pooled, self.va_w) + self.va_b
        valence = float(np.tanh(va_raw[0]))
        arousal = float(_sigmoid(va_raw[1]))

        frame_logits = _mm(h, self.burst_w) + self.burst_b
        frame_probs = _softmax(frame_logits, axis=-1)
        mean_probs = np.mean(frame_probs, axis=0)
        burst_map = {label: float(mean_probs[i]) for i, label in enumerate(AFFECT_BURST_LABELS)}
        dominant = max(burst_map, key=burst_map.get)
        return AffectInlinePrediction(
            valence=valence,
            arousal=arousal,
            frame_burst_probs=frame_probs,
            utterance_burst_probs=burst_map,
            dominant_burst=dominant,
        )


# ---------------------------------------------------------------------------
# 3. Multi-Talker Overlap Diarization Head (`m-overlap-diar`, Sortformer/DiCoW)
# ---------------------------------------------------------------------------

@dataclass(frozen=True)
class OverlapDiarizationConfig:
    d_model: int = 1024
    hidden: int = 256
    n_layers: int = 2
    max_speakers: int = MAX_OVERLAP_SPEAKERS  # 4 simultaneous speakers
    activity_threshold: float = 0.50
    frame_ms: int = 80
    dtype: str = "F16"


@dataclass(frozen=True)
class OverlapSegment:
    start_ms: int
    end_ms: int
    active_speakers: tuple[int, ...]


class OverlapDiarizationHead:
    """Sortformer/DiCoW-style multi-label diarization head producing `[T, 4]` speaker activity."""

    def __init__(self, config: OverlapDiarizationConfig | None = None, *, seed: int = 37) -> None:
        self.config = config or OverlapDiarizationConfig()
        c = self.config
        if not (2 <= c.max_speakers <= MAX_OVERLAP_SPEAKERS):
            raise ValueError(f"max_speakers must be in [2, {MAX_OVERLAP_SPEAKERS}], got {c.max_speakers}")

        rng = np.random.default_rng(seed)
        self.proj_w = (rng.standard_normal((c.d_model, c.hidden)) / math.sqrt(c.d_model)).astype(np.float32)
        self.proj_b = np.zeros(c.hidden, dtype=np.float32)
        self.blocks: list[dict[str, np.ndarray]] = []
        for _ in range(c.n_layers):
            self.blocks.append(
                {
                    "norm_w": np.ones(c.hidden, dtype=np.float32),
                    "norm_b": np.zeros(c.hidden, dtype=np.float32),
                    "q_w": (rng.standard_normal((c.hidden, c.hidden)) / math.sqrt(c.hidden)).astype(np.float32),
                    "k_w": (rng.standard_normal((c.hidden, c.hidden)) / math.sqrt(c.hidden)).astype(np.float32),
                    "v_w": (rng.standard_normal((c.hidden, c.hidden)) / math.sqrt(c.hidden)).astype(np.float32),
                    "o_w": (rng.standard_normal((c.hidden, c.hidden)) / math.sqrt(c.hidden)).astype(np.float32),
                    "ff1_w": (rng.standard_normal((c.hidden, 2 * c.hidden)) / math.sqrt(c.hidden)).astype(np.float32),
                    "ff1_b": np.zeros(2 * c.hidden, dtype=np.float32),
                    "ff2_w": (rng.standard_normal((2 * c.hidden, c.hidden)) / math.sqrt(2 * c.hidden)).astype(
                        np.float32
                    ),
                    "ff2_b": np.zeros(c.hidden, dtype=np.float32),
                }
            )
        self.out_w = (rng.standard_normal((c.hidden, c.max_speakers)) / math.sqrt(c.hidden)).astype(np.float32)
        self.out_b = np.zeros(c.max_speakers, dtype=np.float32)

    def gguf_schema(self) -> tuple[dict[str, Any], list[TensorSpec]]:
        c = self.config
        meta = {
            "openramble.heads.diar.enabled": True,
            "openramble.heads.diar.hidden": c.hidden,
            "openramble.heads.diar.n_layers": c.n_layers,
            "openramble.heads.diar.max_speakers": c.max_speakers,
            "openramble.heads.diar.threshold": c.activity_threshold,
            "openramble.heads.diar.frame_ms": c.frame_ms,
        }
        tensors = [
            TensorSpec("diar.proj.weight", (c.d_model, c.hidden), c.dtype),
            TensorSpec("diar.proj.bias", (c.hidden,), "F32"),
        ]
        for i in range(c.n_layers):
            tensors.extend(
                [
                    TensorSpec(f"diar.blocks.{i}.norm.weight", (c.hidden,), "F32"),
                    TensorSpec(f"diar.blocks.{i}.norm.bias", (c.hidden,), "F32"),
                    TensorSpec(f"diar.blocks.{i}.attn.linear_q.weight", (c.hidden, c.hidden), c.dtype),
                    TensorSpec(f"diar.blocks.{i}.attn.linear_k.weight", (c.hidden, c.hidden), c.dtype),
                    TensorSpec(f"diar.blocks.{i}.attn.linear_v.weight", (c.hidden, c.hidden), c.dtype),
                    TensorSpec(f"diar.blocks.{i}.attn.linear_out.weight", (c.hidden, c.hidden), c.dtype),
                    TensorSpec(f"diar.blocks.{i}.ff1.weight", (c.hidden, 2 * c.hidden), c.dtype),
                    TensorSpec(f"diar.blocks.{i}.ff1.bias", (2 * c.hidden,), "F32"),
                    TensorSpec(f"diar.blocks.{i}.ff2.weight", (2 * c.hidden, c.hidden), c.dtype),
                    TensorSpec(f"diar.blocks.{i}.ff2.bias", (c.hidden,), "F32"),
                ]
            )
        tensors.extend(
            [
                TensorSpec("diar.out.weight", (c.hidden, c.max_speakers), "F32"),
                TensorSpec("diar.out.bias", (c.max_speakers,), "F32"),
            ]
        )
        return meta, tensors

    def forward(self, enc_frames: np.ndarray) -> np.ndarray:
        """Predict independent per-speaker frame activity probabilities `[T, max_speakers]` in `[0, 1]`."""
        x = np.asarray(enc_frames, dtype=np.float32)
        if x.ndim != 2 or x.shape[1] != self.config.d_model:
            raise ValueError(f"expected enc_frames [T, {self.config.d_model}], got {x.shape}")

        h = _silu(_mm(x, self.proj_w) + self.proj_b)
        scale = 1.0 / math.sqrt(self.config.hidden)
        for blk in self.blocks:
            n = _layer_norm(h, blk["norm_w"], blk["norm_b"])
            q = _mm(n, blk["q_w"])
            k = _mm(n, blk["k_w"])
            v = _mm(n, blk["v_w"])
            attn = _softmax(_mm(q, k.T) * scale, axis=-1)
            h = h + _mm(_mm(attn, v), blk["o_w"])
            h = h + _mm(_silu(_mm(h, blk["ff1_w"]) + blk["ff1_b"]), blk["ff2_w"]) + blk["ff2_b"]

        logits = _mm(h, self.out_w) + self.out_b
        return _sigmoid(logits).astype(np.float32)

    @staticmethod
    def extract_overlap_segments(
        activity: np.ndarray,
        *,
        threshold: float = 0.50,
        frame_ms: int = 80,
    ) -> list[OverlapSegment]:
        """Group contiguous frames where >= 2 speakers are simultaneously active."""
        a = np.asarray(activity, dtype=np.float32)
        if a.ndim != 2:
            raise ValueError(f"expected activity [T, S], got {a.shape}")
        segments: list[OverlapSegment] = []
        cur_speakers: tuple[int, ...] = ()
        start_idx = 0

        for t in range(a.shape[0]):
            active = tuple(int(s) for s in np.where(a[t] >= threshold)[0])
            if len(active) < 2:
                active = ()
            if active != cur_speakers:
                if cur_speakers:
                    segments.append(OverlapSegment(start_idx * frame_ms, t * frame_ms, cur_speakers))
                cur_speakers = active
                start_idx = t
        if cur_speakers:
            segments.append(OverlapSegment(start_idx * frame_ms, a.shape[0] * frame_ms, cur_speakers))
        return segments


def export_combined_heads_gguf_schema(
    eou: SemanticEouHead | None = None,
    affect: AffectInlineHead | None = None,
    diar: OverlapDiarizationHead | None = None,
) -> dict[str, Any]:
    """Export unified GGUF metadata + tensor schema for all three `ore_heads.h` adapters."""
    eou = eou or SemanticEouHead()
    affect = affect or AffectInlineHead()
    diar = diar or OverlapDiarizationHead()

    metadata: dict[str, Any] = {"openramble.heads.schema_version": 1}
    tensors: list[TensorSpec] = []
    for head in (eou, affect, diar):
        m, t = head.gguf_schema()
        metadata.update(m)
        tensors.extend(t)

    names = [t.name for t in tensors]
    if len(names) != len(set(names)):
        raise ValueError("duplicate GGUF tensor names in combined heads schema")

    by_head = {
        "eou_bytes": sum(t.nbytes for t in tensors if t.name.startswith("eou.")),
        "affect_bytes": sum(t.nbytes for t in tensors if t.name.startswith("affect.")),
        "diar_bytes": sum(t.nbytes for t in tensors if t.name.startswith("diar.")),
    }
    if by_head["affect_bytes"] > AFFECT_HEAD_MAX_BYTES:
        raise ValueError("Affect-Inline head exceeds 18 MiB budget")

    return {
        "metadata": metadata,
        "tensors": [
            {"name": t.name, "shape": list(t.shape), "dtype": t.dtype, "bytes": t.nbytes}
            for t in tensors
        ],
        "size_summary": {
            **by_head,
            "affect_mb": round(by_head["affect_bytes"] / MIB, 3),
            "total_bytes": sum(by_head.values()),
            "total_mb": round(sum(by_head.values()) / MIB, 3),
        },
    }
