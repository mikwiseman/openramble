"""Overnight Private On-Device Accent LoRA (`m-personal-lora`).

Trains a compact rank-8 LoRA adapter on Parakeet Ultra's encoder attention projections
(`linear_q`, `linear_k`, `linear_v`, `linear_out`, `linear_pos`) strictly offline on
user-approved local corrected takes (`spoken_audio_features -> user_corrected_text`):
  - Full 24-layer (`d_model=1024`, rank 8) footprint:
      * 1,966,080 trainable params
      * 3.75 MiB (3.93 MB) FP16 export
      * 1.99 MiB (2.09 MB) Q8_0 export
  - Zero network calls, zero telemetry, and exported adapter artifacts contain only
    numeric LoRA weights + SHA-256 digest (never raw transcripts or audio).
  - Automatic rollback guard: newly trained weights are rejected and rolled back to the
    previous known-good adapter if held-out clean WER regresses past tolerance or if
    stray-script characters increase.
"""
from __future__ import annotations

import copy
import hashlib
import math
from dataclasses import asdict, dataclass
from typing import Any, Callable, Literal

import numpy as np

MIB = 1024 * 1024
Q80_BLOCK = 32
Q80_BYTES = 34

DEFAULT_TARGET_PROJECTIONS: tuple[str, ...] = (
    "attn.linear_q",
    "attn.linear_k",
    "attn.linear_v",
    "attn.linear_out",
    "attn.linear_pos",
)


@dataclass(frozen=True)
class PersonalLoraSpec:
    """Architecture & export budget specification for on-device Personal Accent LoRA."""

    n_layers: int = 24
    d_model: int = 1024
    rank: int = 8
    alpha: float = 16.0
    target_projections: tuple[str, ...] = DEFAULT_TARGET_PROJECTIONS
    max_fp16_mb: float = 4.2
    max_q8_mb: float = 2.4

    def validate(self) -> None:
        if self.n_layers < 1:
            raise ValueError(f"n_layers must be >= 1, got {self.n_layers}")
        if self.d_model < 16 or self.d_model % 16 != 0:
            raise ValueError(f"d_model must be a positive multiple of 16, got {self.d_model}")
        if not (1 <= self.rank <= 64):
            raise ValueError(f"rank must be in [1, 64], got {self.rank}")
        if not self.target_projections:
            raise ValueError("target_projections must not be empty")

    @property
    def scaling(self) -> float:
        return self.alpha / float(self.rank)

    @property
    def total_params(self) -> int:
        # Each projection gets A [rank, d_model] + B [d_model, rank]
        per_proj = 2 * self.rank * self.d_model
        return self.n_layers * len(self.target_projections) * per_proj

    @property
    def fp16_bytes(self) -> int:
        return self.total_params * 2

    @property
    def q8_0_bytes(self) -> int:
        # A has `rank` rows of length `d_model`; B has `d_model` rows of length `rank`
        # Export packs each adapter matrix row-wise in Q8_0 (34 B per 32 weights, padded/packed).
        # Because rank=8 is small, ORE stores B transposed as [rank, d_model] so every row is
        # aligned to 32-element Q8_0 blocks (zero padding waste).
        blocks_per_row = math.ceil(self.d_model / Q80_BLOCK)
        per_proj_bytes = 2 * self.rank * blocks_per_row * Q80_BYTES
        return self.n_layers * len(self.target_projections) * per_proj_bytes

    def budget_report(self) -> dict[str, Any]:
        self.validate()
        fp16_mib = self.fp16_bytes / MIB
        q8_mib = self.q8_0_bytes / MIB
        return {
            "n_layers": self.n_layers,
            "d_model": self.d_model,
            "rank": self.rank,
            "n_projections_per_layer": len(self.target_projections),
            "total_params": self.total_params,
            "fp16_bytes": self.fp16_bytes,
            "fp16_mib": round(fp16_mib, 3),
            "q8_0_bytes": self.q8_0_bytes,
            "q8_0_mib": round(q8_mib, 3),
            "within_budget": fp16_mib <= self.max_fp16_mb and q8_mib <= self.max_q8_mb,
        }


@dataclass(frozen=True)
class CorrectedTake:
    """One local user-approved dictation correction pair (`spoken_audio -> corrected_text`)."""

    take_id: str
    audio_features: np.ndarray  # [T, d_model] local encoder input/features
    target_features: np.ndarray  # [T, d_model] corrected alignment target representation
    raw_transcript: str
    user_corrected_text: str
    user_approved: bool = True


@dataclass(frozen=True)
class RollbackGuardConfig:
    """Automatic rollback thresholds protecting held-out clean speech quality."""

    max_clean_wer_regression: float = 0.002  # +0.2 percentage points absolute ceiling
    max_stray_script_increase: int = 0
    min_loss_improvement: float = 0.0


@dataclass(frozen=True)
class AdapterExportArtifact:
    """Serialized private on-device LoRA weights (contains NO transcripts or audio)."""

    format: Literal["fp16", "q8_0"]
    spec: PersonalLoraSpec
    payload_bytes: bytes
    sha256: str
    tensor_names: tuple[str, ...]

    @property
    def size_bytes(self) -> int:
        return len(self.payload_bytes)

    @property
    def size_mib(self) -> float:
        return self.size_bytes / MIB


@dataclass(frozen=True)
class OvernightRunResult:
    status: Literal["COMMITTED", "ROLLED_BACK"]
    n_takes_used: int
    initial_loss: float
    final_loss: float
    baseline_clean_wer: float
    candidate_clean_wer: float
    baseline_stray_scripts: int
    candidate_stray_scripts: int
    rollback_reason: str | None
    artifact: AdapterExportArtifact | None


def _mm(a: np.ndarray, b: np.ndarray) -> np.ndarray:
    """2D matrix multiply via einsum (avoids Apple Accelerate AMX spurious FP-flag warnings)."""
    return np.einsum("ik,kj->ij", a, b)


def quantize_q8_0_matrix(mat: np.ndarray) -> tuple[bytes, np.ndarray]:
    """Quantize a 2D float32 matrix row-wise to ggml/ORE Q8_0 (34 B per 32 values) + dequantized check."""
    x = np.asarray(mat, dtype=np.float32)
    if x.ndim != 2:
        raise ValueError(f"expected 2D matrix, got shape {x.shape}")
    rows, cols = x.shape
    n_blocks = math.ceil(cols / Q80_BLOCK)
    padded_cols = n_blocks * Q80_BLOCK
    if padded_cols != cols:
        x_pad = np.pad(x, ((0, 0), (0, padded_cols - cols)), mode="constant")
    else:
        x_pad = x

    blocks = x_pad.reshape(rows * n_blocks, Q80_BLOCK)
    max_abs = np.max(np.abs(blocks), axis=1, keepdims=True)
    scales = np.where(max_abs > 0.0, max_abs / 127.0, 0.0).astype(np.float16)
    scales_f32 = scales.astype(np.float32)
    inv_scales = np.where(scales_f32 > 0.0, 1.0 / scales_f32, 0.0)
    q = np.clip(np.rint(blocks * inv_scales), -127, 127).astype(np.int8)

    # Pack each block as [f16 scale (2 bytes) | 32 x int8 (32 bytes)] = 34 bytes
    chunks = []
    for i in range(blocks.shape[0]):
        chunks.append(scales[i].tobytes())
        chunks.append(q[i].tobytes())
    packed = b"".join(chunks)

    dequant = (q.astype(np.float32) * scales_f32).reshape(rows, padded_cols)[:, :cols]
    return packed, dequant


class PersonalLoraAdapter:
    """Rank-8 LoRA adapter over encoder attention projections with pure-NumPy local training."""

    def __init__(self, spec: PersonalLoraSpec | None = None, *, seed: int = 7) -> None:
        self.spec = spec or PersonalLoraSpec()
        self.spec.validate()
        rng = np.random.default_rng(seed)

        # Stored per tensor as:
        #   A: [rank, d_model] (Kaiming-like init)
        #   B_t: [rank, d_model] (zero-initialized so delta W = B_t^T @ A == 0 at init!)
        self.weights: dict[str, tuple[np.ndarray, np.ndarray]] = {}
        std = 1.0 / math.sqrt(self.spec.d_model)
        for layer in range(self.spec.n_layers):
            for proj in self.spec.target_projections:
                key = f"enc.blocks.{layer}.{proj}"
                a = (rng.standard_normal((self.spec.rank, self.spec.d_model)) * std).astype(np.float32)
                b_t = np.zeros((self.spec.rank, self.spec.d_model), dtype=np.float32)
                self.weights[key] = (a, b_t)

    def clone_state(self) -> dict[str, tuple[np.ndarray, np.ndarray]]:
        return {k: (a.copy(), b.copy()) for k, (a, b) in self.weights.items()}

    def restore_state(self, state: dict[str, tuple[np.ndarray, np.ndarray]]) -> None:
        self.weights = {k: (a.copy(), b.copy()) for k, (a, b) in state.items()}

    def apply_layer_delta(self, key: str, x: np.ndarray) -> np.ndarray:
        """Compute `scaling * (x @ A^T) @ B_t` for `[T, d_model]` input."""
        a, b_t = self.weights[key]
        return (self.spec.scaling * _mm(_mm(x, a.T), b_t)).astype(np.float32)

    def forward_residual(self, x: np.ndarray) -> np.ndarray:
        """Apply summed attention LoRA residual across all configured layers/projections."""
        h = np.asarray(x, dtype=np.float32)
        delta = np.zeros_like(h)
        for key in self.weights:
            delta += self.apply_layer_delta(key, h)
        return h + delta

    def train_step(
        self,
        takes: list[CorrectedTake],
        *,
        lr: float = 0.02,
    ) -> float:
        """Run one strictly-local SGD step over user-approved corrected takes."""
        if not takes:
            raise ValueError("takes must not be empty")
        for t in takes:
            if not t.user_approved:
                raise PermissionError(
                    f"take '{t.take_id}' is not user-approved; Personal LoRA trains only on approved local takes"
                )
            if not t.user_corrected_text.strip():
                raise ValueError(f"take '{t.take_id}' has empty user_corrected_text")
            if t.audio_features.ndim != 2 or t.audio_features.shape[1] != self.spec.d_model:
                raise ValueError(
                    f"take '{t.take_id}' audio_features shape {t.audio_features.shape} "
                    f"does not match d_model={self.spec.d_model}"
                )
            if t.target_features.shape != t.audio_features.shape:
                raise ValueError(f"take '{t.take_id}' target_features shape mismatch")

        scale = self.spec.scaling
        total_loss = 0.0
        n_takes = len(takes)

        grad_a: dict[str, np.ndarray] = {k: np.zeros_like(v[0]) for k, v in self.weights.items()}
        grad_b: dict[str, np.ndarray] = {k: np.zeros_like(v[1]) for k, v in self.weights.items()}

        for take in takes:
            x = np.asarray(take.audio_features, dtype=np.float32)
            y = np.asarray(take.target_features, dtype=np.float32)
            pred = self.forward_residual(x)
            diff = pred - y
            total_loss += float(np.mean(diff * diff))
            d_out = (2.0 / diff.size) * diff / n_takes  # [T, d_model]

            for key, (a, b_t) in self.weights.items():
                # delta = scale * (x @ a.T) @ b_t
                h = _mm(x, a.T)  # [T, rank]
                grad_b[key] += scale * _mm(h.T, d_out)
                d_h = scale * _mm(d_out, b_t.T)  # [T, rank]
                grad_a[key] += _mm(d_h.T, x)

        for key, (a, b_t) in self.weights.items():
            a -= lr * grad_a[key].astype(np.float32)
            b_t -= lr * grad_b[key].astype(np.float32)

        return total_loss / n_takes

    def export(self, fmt: Literal["fp16", "q8_0"] = "q8_0") -> AdapterExportArtifact:
        """Serialize LoRA matrices into compact FP16 or Q8_0 payload with SHA-256 digest."""
        if fmt not in ("fp16", "q8_0"):
            raise ValueError(f"unsupported export format: {fmt}")
        chunks: list[bytes] = []
        tensor_names: list[str] = []
        for key in sorted(self.weights):
            a, b_t = self.weights[key]
            for suffix, mat in ((".lora_a", a), (".lora_b", b_t)):
                tensor_names.append(key + suffix)
                if fmt == "fp16":
                    chunks.append(mat.astype(np.float16).tobytes())
                else:
                    packed, _ = quantize_q8_0_matrix(mat)
                    chunks.append(packed)
        payload = b"".join(chunks)
        digest = hashlib.sha256(payload).hexdigest()
        return AdapterExportArtifact(
            format=fmt,
            spec=self.spec,
            payload_bytes=payload,
            sha256=digest,
            tensor_names=tuple(tensor_names),
        )


def run_overnight_personal_lora(
    adapter: PersonalLoraAdapter,
    takes: list[CorrectedTake],
    *,
    evaluate_held_out: Callable[[PersonalLoraAdapter], tuple[float, int]],
    steps: int = 8,
    lr: float = 0.05,
    export_format: Literal["fp16", "q8_0"] = "q8_0",
    guard: RollbackGuardConfig | None = None,
) -> OvernightRunResult:
    """Run local overnight adaptation with mandatory held-out clean WER rollback guard.

    `evaluate_held_out(adapter)` returns `(clean_wer, stray_script_count)`.
    If candidate clean WER regresses past `guard.max_clean_wer_regression` or stray scripts
    increase past `guard.max_stray_script_increase`, `adapter` is automatically restored to
    its exact pre-run state and `status='ROLLED_BACK'` is returned.
    """
    guard = guard or RollbackGuardConfig()
    if steps < 1:
        raise ValueError(f"steps must be >= 1, got {steps}")

    snapshot = adapter.clone_state()
    baseline_wer, baseline_stray = evaluate_held_out(adapter)

    losses: list[float] = []
    for _ in range(steps):
        losses.append(adapter.train_step(takes, lr=lr))
    initial_loss, final_loss = losses[0], losses[-1]

    candidate_wer, candidate_stray = evaluate_held_out(adapter)

    reasons: list[str] = []
    if candidate_wer > baseline_wer + guard.max_clean_wer_regression:
        reasons.append(
            f"held-out clean WER regressed {baseline_wer:.4f} -> {candidate_wer:.4f} "
            f"(+{candidate_wer - baseline_wer:.4f} > max +{guard.max_clean_wer_regression:.4f})"
        )
    if candidate_stray > baseline_stray + guard.max_stray_script_increase:
        reasons.append(
            f"held-out stray-script count regressed {baseline_stray} -> {candidate_stray}"
        )
    if (initial_loss - final_loss) < guard.min_loss_improvement:
        reasons.append(
            f"training loss did not improve enough ({initial_loss:.5f} -> {final_loss:.5f})"
        )

    if reasons:
        adapter.restore_state(snapshot)
        return OvernightRunResult(
            status="ROLLED_BACK",
            n_takes_used=len(takes),
            initial_loss=initial_loss,
            final_loss=final_loss,
            baseline_clean_wer=baseline_wer,
            candidate_clean_wer=candidate_wer,
            baseline_stray_scripts=baseline_stray,
            candidate_stray_scripts=candidate_stray,
            rollback_reason="; ".join(reasons),
            artifact=None,
        )

    artifact = adapter.export(fmt=export_format)
    return OvernightRunResult(
        status="COMMITTED",
        n_takes_used=len(takes),
        initial_loss=initial_loss,
        final_loss=final_loss,
        baseline_clean_wer=baseline_wer,
        candidate_clean_wer=candidate_wer,
        baseline_stray_scripts=baseline_stray,
        candidate_stray_scripts=candidate_stray,
        rollback_reason=None,
        artifact=artifact,
    )
