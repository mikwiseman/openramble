"""OpenRamble Nano (<45 MB) student architecture, memory budget calculator, and offline KD.

Targets iOS Keyboard Extension (<50 MB RAM ceiling) and Watch (<45 MB disk GGUF).
Quantization byte accounting mirrors OpenRamble's engine (`engine/src/ore_base.h` and
`engine/src/ore_model.c`):
  - Q4_K: 144 bytes per 256 weights (4.5 bits/weight)
  - Q8_0: 34 bytes per 32 weights (8.5 bits/weight)
  - F16:  2 bytes per weight
  - F32:  4 bytes per weight

Knowledge distillation combines:
  1. Encoder representation alignment (MSE + cosine similarity via learned linear bridge),
  2. TDT token-logit KL divergence (temperature-scaled),
  3. TDT duration-logit KL divergence (temperature-scaled),
  4. Hard-target TDT cross-entropy.

The distillation step runs natively on pure NumPy with exact analytical gradients (zero
external dependency requirement), plus an optional PyTorch mirror when `torch` is present.
"""
from __future__ import annotations

import math
from dataclasses import asdict, dataclass
from typing import Any, Literal

import numpy as np

# Exact ggml/ORE block constants from engine/src/ore_base.h
Q4K_BLOCK = 256
Q4K_BYTES = 144
Q80_BLOCK = 32
Q80_BYTES = 34
F16_BYTES = 2
F32_BYTES = 4

MIB = 1024 * 1024

QuantFormat = Literal["q4_k", "q8_0", "f16", "f32"]

# Hard product ceilings for m-nano-45mb
NANO_MAX_DISK_MB = 45.0
NANO_IOS_KEYBOARD_RAM_CEILING_MB = 50.0


@dataclass(frozen=True)
class NanoFastConformerSpec:
    """FastConformer TDT student specification (~38M parameters by default)."""

    name: str = "openramble-nano-tdt-38m"
    n_layers: int = 12
    d_model: int = 256
    d_ff: int = 1024
    n_heads: int = 4
    conv_kernel: int = 9
    subsampling_factor: int = 8
    subsampling_channels: int = 128  # proportional to d_model=256 (Ultra 1024 uses 256)
    n_mels: int = 128
    sample_rate: int = 16000
    hop_length: int = 160  # 10 ms mel frame -> 80 ms encoder frame after 8x subsampling
    pred_hidden: int = 640
    pred_layers: int = 2
    joint_hidden: int = 640
    vocab_size: int = 8192  # Base 25-EU pieces; blank_id == vocab_size
    n_durations: int = 5  # TDT durations [0, 1, 2, 3, 4]
    vad_hidden: int = 128
    vad_kernel: int = 5
    encoder_quant: QuantFormat = "q4_k"
    decoder_quant: QuantFormat = "q8_0"
    gguf_metadata_bytes: int = 384 * 1024  # GGUF header + 8,192 vocab strings + alignment

    def validate(self) -> None:
        if self.n_layers < 1 or self.n_layers > 64:
            raise ValueError(f"n_layers out of ORE range [1, 64]: {self.n_layers}")
        if self.d_model < 16 or self.d_model % 16 != 0:
            raise ValueError(f"d_model must be a multiple of 16: {self.d_model}")
        if self.n_heads < 1 or self.d_model % self.n_heads != 0:
            raise ValueError(f"d_model ({self.d_model}) must be divisible by n_heads ({self.n_heads})")
        if self.conv_kernel < 1 or self.conv_kernel % 2 == 0:
            raise ValueError(f"conv_kernel must be positive odd: {self.conv_kernel}")
        if self.subsampling_factor != 8:
            raise ValueError(f"ORE requires subsampling_factor == 8, got {self.subsampling_factor}")
        if self.n_mels % 8 != 0:
            raise ValueError(f"n_mels must be divisible by 8: {self.n_mels}")
        if self.encoder_quant not in ("q4_k", "q8_0", "f16", "f32"):
            raise ValueError(f"unsupported encoder_quant: {self.encoder_quant}")
        if self.decoder_quant not in ("q4_k", "q8_0", "f16", "f32"):
            raise ValueError(f"unsupported decoder_quant: {self.decoder_quant}")

    @property
    def frame_ms(self) -> float:
        return (self.hop_length * self.subsampling_factor) / self.sample_rate * 1000.0

    @property
    def pred_vocab(self) -> int:
        return self.vocab_size + 1  # pieces + blank

    @property
    def joint_out_dim(self) -> int:
        return self.pred_vocab + self.n_durations


def quantized_matrix_bytes(rows: int, cols: int, fmt: QuantFormat) -> int:
    """Exact GGUF payload size for a `[rows, cols]` weight matrix under ORE's block formats."""
    if rows <= 0 or cols <= 0:
        return 0
    if fmt == "f32":
        return rows * cols * F32_BYTES
    if fmt == "f16":
        return rows * cols * F16_BYTES
    if fmt == "q8_0":
        blocks_per_row = math.ceil(cols / Q80_BLOCK)
        return rows * blocks_per_row * Q80_BYTES
    if fmt == "q4_k":
        blocks_per_row = math.ceil(cols / Q4K_BLOCK)
        return rows * blocks_per_row * Q4K_BYTES
    raise ValueError(f"unknown quantization format: {fmt}")


def _subsampler_stats(spec: NanoFastConformerSpec) -> tuple[int, int]:
    """(param_count, gguf_bytes) for enc.pre_encode matching ore_model.c."""
    c = spec.subsampling_channels
    d = spec.d_model
    f_out = spec.n_mels // spec.subsampling_factor

    # Depthwise/pointwise conv weights & biases stay F32 in ore_model.c
    conv_params = (
        (3 * 3 * 1 * c + c)  # conv.0
        + (3 * 3 * 1 * c + c)  # conv.2 (depthwise)
        + (1 * 1 * c * c + c)  # conv.3 (pointwise)
        + (3 * 3 * 1 * c + c)  # conv.5 (depthwise)
        + (1 * 1 * c * c + c)  # conv.6 (pointwise)
    )
    out_w_params = d * (c * f_out)
    out_b_params = d

    total_params = conv_params + out_w_params + out_b_params
    total_bytes = (
        (conv_params + out_b_params) * F32_BYTES
        + quantized_matrix_bytes(d, c * f_out, spec.encoder_quant)
    )
    return total_params, total_bytes


def _conformer_block_stats(spec: NanoFastConformerSpec) -> tuple[int, int]:
    """(param_count, gguf_bytes) for one FastConformer block matching ore_model.c."""
    d = spec.d_model
    ff = spec.d_ff
    k = spec.conv_kernel

    # Quantized 2D linear / 1x1 conv matrices
    mat_specs = [
        (ff, d),      # ff1.linear1
        (d, ff),      # ff1.linear2
        (d, d),       # attn.linear_q
        (d, d),       # attn.linear_k
        (d, d),       # attn.linear_v
        (d, d),       # attn.linear_out
        (d, d),       # attn.linear_pos
        (2 * d, d),   # conv.pointwise1
        (d, d),       # conv.pointwise2
        (ff, d),      # ff2.linear1
        (d, ff),      # ff2.linear2
    ]
    mat_params = sum(r * c for r, c in mat_specs)
    mat_bytes = sum(quantized_matrix_bytes(r, c, spec.encoder_quant) for r, c in mat_specs)

    # F32 norms, pos biases, depthwise conv, batch norm
    f32_params = (
        5 * (2 * d)  # norm_ff1, norm_attn, norm_conv, norm_ff2, norm_out (weight + bias)
        + 2 * d      # attn.pos_bias_u, attn.pos_bias_v
        + k * d      # conv.depthwise.weight
        + 4 * d      # conv.bn.{weight, bias, running_mean, running_var}
    )
    return mat_params + f32_params, mat_bytes + f32_params * F32_BYTES


def _decoder_joint_stats(spec: NanoFastConformerSpec) -> tuple[int, int]:
    """(param_count, gguf_bytes) for TDT prediction & joint networks matching ore_model.c."""
    h = spec.pred_hidden
    jh = spec.joint_hidden
    d = spec.d_model
    pv = spec.pred_vocab
    jn = spec.joint_out_dim

    mat_specs = [
        (pv, h),               # pred.embed.weight
        (jh, d),               # joint.enc.weight
        (jh, h),               # joint.pred.weight
        (jn, jh),              # joint.out.weight
    ]
    for _ in range(spec.pred_layers):
        mat_specs.append((4 * h, h))  # pred.lstm.{l}.Wx
        mat_specs.append((4 * h, h))  # pred.lstm.{l}.Wh

    mat_params = sum(r * c for r, c in mat_specs)
    mat_bytes = sum(quantized_matrix_bytes(r, c, spec.decoder_quant) for r, c in mat_specs)

    f32_bias_params = (
        spec.pred_layers * (4 * h)  # pred.lstm.{l}.bias
        + jh                        # joint.enc.bias
        + jh                        # joint.pred.bias
        + jn                        # joint.out.bias
    )
    return mat_params + f32_bias_params, mat_bytes + f32_bias_params * F32_BYTES


def _vad_head_stats(spec: NanoFastConformerSpec) -> tuple[int, int]:
    """(param_count, gguf_bytes) for built-in neural VAD head (kept F32 in ore_model.c)."""
    vh = spec.vad_hidden
    vk = spec.vad_kernel
    d = spec.d_model
    params = (vh * d + vh) + (vh * vh * vk + vh) + (vh + 1)
    return params, params * F32_BYTES


def estimate_runtime_ram_bytes(
    spec: NanoFastConformerSpec,
    duration_s: float,
    disk_bytes: int,
    *,
    n_threads: int = 2,
    pre_tile_frames: int = 8,
) -> dict[str, int]:
    """Compute exact ORE activation, attention/KV, and peak RAM budgets for a clip duration.

    Models OpenRamble's real single-segment CPU execution in `engine/src/ore_encoder.c`,
    `engine/src/ore_model.c`, and `apps/ios/Keyboard/InPlaceDictation.swift` (2 CPU threads):
      - `mel_and_subsampler_bytes`: log-mel frames + per-thread tiled `job_pre` buffers
        (`pre_tile_frames` output frames per thread, matching `ore_encoder.c:job_pre`) + flattened
        `[T_enc, sub_ch * n_mels / 8]` output tensor
      - `encoder_activation_bytes`: residual ping-pong buffers + FFN intermediate + GLU conv + Q8_K acts
      - `attention_kv_bytes`: Q, K, V, Pos projections + `[n_heads, T, T]` relative attention scores
      - `decoder_scratch_bytes`: LSTM hidden/cell state, joint encoder proj, output logits
      - `fixed_runtime_bytes`: unpacked F32 bn/dw_t/lstm_b/joint.enc + vocab index + thread scratch
        (plus expanded F32 decoder weights if `decoder_quant != "q8_0"`, per `ore_model.c:load_dec_mat`)
      - `dirty_working_bytes`: sum of all heap/anonymous RAM
      - `peak_total_rss_bytes`: `dirty_working_bytes + disk_bytes` (worst-case zero-eviction RSS)
    """
    if duration_s <= 0:
        raise ValueError(f"duration_s must be positive, got {duration_s}")
    t_mel = int(math.ceil(duration_s * spec.sample_rate / spec.hop_length)) + 1
    t_enc = max(1, int(math.ceil(t_mel / spec.subsampling_factor)))
    d = spec.d_model
    ff = spec.d_ff
    c = spec.subsampling_channels
    h = spec.pred_hidden
    jh = spec.joint_hidden

    mel_bytes = t_mel * spec.n_mels * F32_BYTES
    # Exact tiled `job_pre` working buffers from engine/src/ore_encoder.c (lines 476-489):
    # Each thread processes `n3 <= pre_tile_frames` output frames at a time.
    f1, f2, f3 = spec.n_mels // 2, spec.n_mels // 4, spec.n_mels // 8
    n3 = min(t_enc, pre_tile_frames)
    n2 = 2 * n3 + 2
    n1 = 2 * n2 + 2
    p1, p2, p3 = n1 * f1, n2 * f2, n3 * f3
    per_thread_pre_floats = (
        p1 * 9          # patch
        + p1 * c        # A1
        + 2 * p2 * c    # B2, A2
        + 2 * p3 * c    # B3, A3
        + max(p1 * 9, p2 * c)  # xp pack buffer
    )
    tiled_pre_bytes = n_threads * per_thread_pre_floats * F32_BYTES
    flat_out_bytes = t_enc * c * f3 * F32_BYTES
    mel_and_subsampler_bytes = mel_bytes + tiled_pre_bytes + flat_out_bytes

    # Encoder activations: 2 ping-pong `[T, d]` + FFN `[T, d_ff]` + conv GLU `[T, 2*d]` + Q8_K acts
    q8k_act_bytes = t_enc * max(d, ff) + t_enc * math.ceil(max(d, ff) / Q4K_BLOCK) * 8
    encoder_activation_bytes = (
        2 * t_enc * d * F32_BYTES
        + t_enc * ff * F32_BYTES
        + t_enc * (2 * d) * F32_BYTES
        + q8k_act_bytes
    )

    # Attention Q/K/V/Pos + relative position encodings + `[n_heads, T, T]` score matrix
    attention_kv_bytes = (
        4 * t_enc * d * F32_BYTES
        + (2 * t_enc - 1) * d * F32_BYTES
        + spec.n_heads * t_enc * t_enc * F32_BYTES
    )

    # Decoder & joint scratch: `[T, jh]` enc projection + LSTM states + logit vector
    decoder_scratch_bytes = (
        t_enc * jh * F32_BYTES
        + spec.pred_layers * 2 * h * F32_BYTES
        + spec.joint_out_dim * F32_BYTES * 2
    )

    # Fixed unpacked runtime tables in ore_model.c:
    # folded BN scale/bias, transposed depthwise taps, expanded joint.enc, lstm biases, vocab pointers.
    # Note: ore_model.c keeps Q8_0 decoder matrices zero-copy mmap'd, whereas non-Q8_0 matrices are
    # expanded into FP32 heap RAM!
    expanded_dec_bytes = 0
    if spec.decoder_quant != "q8_0":
        pv, jn = spec.pred_vocab, spec.joint_out_dim
        dec_mat_elems = pv * h + jh * h + jn * jh + spec.pred_layers * 2 * (4 * h * h)
        expanded_dec_bytes = dec_mat_elems * F32_BYTES

    fixed_runtime_bytes = (
        spec.n_layers * (2 * d + spec.conv_kernel * d) * F32_BYTES
        + 2 * 9 * c * F32_BYTES  # c2_t, c5_t
        + jh * d * F32_BYTES     # m->enc_w expanded F32
        + spec.pred_layers * 4 * h * F32_BYTES
        + spec.pred_vocab * 24   # ore_vocab pointer/score/script arrays
        + 256 * 1024             # 2-thread worker scratch
        + expanded_dec_bytes
    )

    dirty_working_bytes = (
        mel_and_subsampler_bytes
        + encoder_activation_bytes
        + attention_kv_bytes
        + decoder_scratch_bytes
        + fixed_runtime_bytes
    )
    peak_total_rss_bytes = dirty_working_bytes + disk_bytes

    return {
        "duration_s": int(round(duration_s)),
        "encoder_frames": t_enc,
        "mel_and_subsampler_bytes": mel_and_subsampler_bytes,
        "encoder_activation_bytes": encoder_activation_bytes,
        "attention_kv_bytes": attention_kv_bytes,
        "decoder_scratch_bytes": decoder_scratch_bytes,
        "fixed_runtime_bytes": fixed_runtime_bytes,
        "dirty_working_bytes": dirty_working_bytes,
        "peak_total_rss_bytes": peak_total_rss_bytes,
    }


@dataclass(frozen=True)
class NanoBudgetReport:
    spec: NanoFastConformerSpec
    total_params: int
    component_params: dict[str, int]
    component_bytes: dict[str, int]
    disk_bytes: int
    disk_mb: float
    ram_by_duration: dict[int, dict[str, Any]]
    max_disk_mb: float
    max_ram_mb: float
    passes_disk_budget: bool
    passes_ram_budget: bool
    passes_all: bool
    reasons: tuple[str, ...]

    def to_dict(self) -> dict[str, Any]:
        return asdict(self)


def calculate_nano_budget(
    spec: NanoFastConformerSpec | None = None,
    *,
    durations_s: tuple[float, ...] = (10.0, 20.0, 30.0),
    max_disk_mb: float = NANO_MAX_DISK_MB,
    max_ram_mb: float = NANO_IOS_KEYBOARD_RAM_CEILING_MB,
) -> NanoBudgetReport:
    """Compute exact parameter, GGUF disk, and 10s/20s/30s iOS keyboard RAM budgets."""
    spec = spec or NanoFastConformerSpec()
    spec.validate()

    sub_p, sub_b = _subsampler_stats(spec)
    blk_p, blk_b = _conformer_block_stats(spec)
    enc_p, enc_b = spec.n_layers * blk_p, spec.n_layers * blk_b
    dec_p, dec_b = _decoder_joint_stats(spec)
    vad_p, vad_b = _vad_head_stats(spec)

    total_params = sub_p + enc_p + dec_p + vad_p
    disk_bytes = sub_b + enc_b + dec_b + vad_b + spec.gguf_metadata_bytes
    disk_mb = disk_bytes / MIB

    ram_by_duration: dict[int, dict[str, Any]] = {}
    reasons: list[str] = []
    passes_disk = disk_mb < max_disk_mb
    if not passes_disk:
        reasons.append(f"disk {disk_mb:.2f} MiB >= {max_disk_mb:.2f} MiB ceiling")

    passes_ram = True
    for dur in durations_s:
        ram = estimate_runtime_ram_bytes(spec, dur, disk_bytes)
        dirty_mb = ram["dirty_working_bytes"] / MIB
        peak_mb = ram["peak_total_rss_bytes"] / MIB
        ram["dirty_working_mb"] = round(dirty_mb, 3)
        ram["peak_total_rss_mb"] = round(peak_mb, 3)
        ram_by_duration[int(round(dur))] = ram
        if peak_mb >= max_ram_mb:
            passes_ram = False
            reasons.append(
                f"peak RSS at {int(round(dur))}s is {peak_mb:.2f} MiB >= {max_ram_mb:.2f} MiB iOS keyboard ceiling"
            )

    return NanoBudgetReport(
        spec=spec,
        total_params=total_params,
        component_params={
            "subsampler": sub_p,
            "conformer_blocks": enc_p,
            "decoder_and_joint": dec_p,
            "vad_head": vad_p,
        },
        component_bytes={
            "subsampler": sub_b,
            "conformer_blocks": enc_b,
            "decoder_and_joint": dec_b,
            "vad_head": vad_b,
            "gguf_metadata": spec.gguf_metadata_bytes,
        },
        disk_bytes=disk_bytes,
        disk_mb=round(disk_mb, 3),
        ram_by_duration=ram_by_duration,
        max_disk_mb=max_disk_mb,
        max_ram_mb=max_ram_mb,
        passes_disk_budget=passes_disk,
        passes_ram_budget=passes_ram,
        passes_all=passes_disk and passes_ram,
        reasons=tuple(reasons),
    )


# ---------------------------------------------------------------------------
# Offline Knowledge Distillation (pure NumPy core + optional PyTorch adapter)
# ---------------------------------------------------------------------------

def _mm(a: np.ndarray, b: np.ndarray) -> np.ndarray:
    """2D matrix multiply via einsum (avoids Apple Accelerate AMX spurious FP-flag warnings)."""
    return np.einsum("ik,kj->ij", a, b)


def _softmax(x: np.ndarray, axis: int = -1) -> np.ndarray:
    shifted = x - np.max(x, axis=axis, keepdims=True)
    ex = np.exp(shifted)
    return ex / np.sum(ex, axis=axis, keepdims=True)


def _log_softmax(x: np.ndarray, axis: int = -1) -> np.ndarray:
    shifted = x - np.max(x, axis=axis, keepdims=True)
    return shifted - np.log(np.sum(np.exp(shifted), axis=axis, keepdims=True))


@dataclass(frozen=True)
class DistillationLossWeights:
    """Loss weights for student encoder alignment + TDT joint logit KD."""

    encoder_mse: float = 1.0
    token_kl: float = 1.0
    duration_kl: float = 0.5
    hard_ce: float = 0.5
    temperature: float = 2.0


@dataclass
class DistillationStepResult:
    total_loss: float
    encoder_mse_loss: float
    token_kl_loss: float
    duration_kl_loss: float
    hard_ce_loss: float
    encoder_cosine_sim: float
    backend: str


class NumpyNanoDistiller:
    """Self-contained pure-NumPy knowledge-distillation step for Nano student heads.

    Models:
      - Student encoder output projection (`student_in -> d_student`),
      - Linear alignment bridge (`d_student -> d_teacher`) trained with MSE against teacher frames,
      - TDT joint head (`d_student -> n_tokens + n_durations`) trained with temperature-scaled
        KL divergence against teacher TDT logits plus hard-target cross-entropy.

    Computes exact analytical gradients so offline unit tests verify real optimization
    convergence with zero GPU or PyTorch dependency.
    """

    def __init__(
        self,
        d_input: int,
        d_student: int,
        d_teacher: int,
        n_tokens: int,
        n_durations: int = 5,
        *,
        seed: int = 42,
        weights: DistillationLossWeights | None = None,
    ) -> None:
        self.d_input = d_input
        self.d_student = d_student
        self.d_teacher = d_teacher
        self.n_tokens = n_tokens
        self.n_durations = n_durations
        self.weights = weights or DistillationLossWeights()

        rng = np.random.default_rng(seed)
        self.w_enc = (rng.standard_normal((d_input, d_student)) / math.sqrt(d_input)).astype(np.float32)
        self.b_enc = np.zeros(d_student, dtype=np.float32)
        self.w_align = (rng.standard_normal((d_student, d_teacher)) / math.sqrt(d_student)).astype(np.float32)
        self.w_tok = (rng.standard_normal((d_student, n_tokens)) / math.sqrt(d_student)).astype(np.float32)
        self.b_tok = np.zeros(n_tokens, dtype=np.float32)
        self.w_dur = (rng.standard_normal((d_student, n_durations)) / math.sqrt(d_student)).astype(np.float32)
        self.b_dur = np.zeros(n_durations, dtype=np.float32)

    def forward(self, features: np.ndarray) -> tuple[np.ndarray, np.ndarray, np.ndarray, np.ndarray]:
        """Forward pass on `[N, d_input]` frame features -> (h_student, h_aligned, tok_logits, dur_logits)."""
        x = np.asarray(features, dtype=np.float32)
        h_s = np.tanh(_mm(x, self.w_enc) + self.b_enc)
        h_aligned = _mm(h_s, self.w_align)
        tok_logits = _mm(h_s, self.w_tok) + self.b_tok
        dur_logits = _mm(h_s, self.w_dur) + self.b_dur
        return h_s, h_aligned, tok_logits, dur_logits

    def train_step(
        self,
        features: np.ndarray,
        teacher_hidden: np.ndarray,
        teacher_tok_logits: np.ndarray,
        teacher_dur_logits: np.ndarray,
        target_tokens: np.ndarray,
        *,
        lr: float = 0.05,
    ) -> DistillationStepResult:
        """Run one exact forward + backward SGD distillation update."""
        x = np.asarray(features, dtype=np.float32)
        t_hid = np.asarray(teacher_hidden, dtype=np.float32)
        t_tok = np.asarray(teacher_tok_logits, dtype=np.float32)
        t_dur = np.asarray(teacher_dur_logits, dtype=np.float32)
        y_tok = np.asarray(target_tokens, dtype=np.int64)

        n = x.shape[0]
        if x.ndim != 2 or x.shape[1] != self.d_input:
            raise ValueError(f"expected features [N, {self.d_input}], got {x.shape}")
        if t_hid.shape != (n, self.d_teacher):
            raise ValueError(f"expected teacher_hidden [{n}, {self.d_teacher}], got {t_hid.shape}")
        if t_tok.shape != (n, self.n_tokens):
            raise ValueError(f"expected teacher_tok_logits [{n}, {self.n_tokens}], got {t_tok.shape}")
        if t_dur.shape != (n, self.n_durations):
            raise ValueError(f"expected teacher_dur_logits [{n}, {self.n_durations}], got {t_dur.shape}")
        if y_tok.shape != (n,):
            raise ValueError(f"expected target_tokens [{n}], got {y_tok.shape}")

        w = self.weights
        temp = float(w.temperature)

        # Forward
        pre_h = _mm(x, self.w_enc) + self.b_enc
        h_s = np.tanh(pre_h)
        h_aligned = _mm(h_s, self.w_align)
        s_tok = _mm(h_s, self.w_tok) + self.b_tok
        s_dur = _mm(h_s, self.w_dur) + self.b_dur

        # 1. Encoder MSE alignment loss
        diff_hid = h_aligned - t_hid
        enc_mse = float(np.mean(diff_hid ** 2))
        d_h_aligned = (2.0 / diff_hid.size) * diff_hid * w.encoder_mse

        # Cosine similarity diagnostic
        norm_s = np.linalg.norm(h_aligned, axis=-1) + 1e-8
        norm_t = np.linalg.norm(t_hid, axis=-1) + 1e-8
        cos_sim = float(np.mean(np.sum(h_aligned * t_hid, axis=-1) / (norm_s * norm_t)))

        # 2. TDT token KL divergence: T^2 * KL(p_teacher || p_student)
        p_t_tok = _softmax(t_tok / temp, axis=-1)
        log_p_t_tok = _log_softmax(t_tok / temp, axis=-1)
        p_s_tok_t = _softmax(s_tok / temp, axis=-1)
        log_p_s_tok_t = _log_softmax(s_tok / temp, axis=-1)
        tok_kl = float(np.mean(np.sum(p_t_tok * (log_p_t_tok - log_p_s_tok_t), axis=-1)) * (temp ** 2))
        d_s_tok_kl = ((p_s_tok_t - p_t_tok) * temp / n) * w.token_kl

        # 3. TDT duration KL divergence
        p_t_dur = _softmax(t_dur / temp, axis=-1)
        log_p_t_dur = _log_softmax(t_dur / temp, axis=-1)
        p_s_dur_t = _softmax(s_dur / temp, axis=-1)
        log_p_s_dur_t = _log_softmax(s_dur / temp, axis=-1)
        dur_kl = float(np.mean(np.sum(p_t_dur * (log_p_t_dur - log_p_s_dur_t), axis=-1)) * (temp ** 2))
        d_s_dur = ((p_s_dur_t - p_t_dur) * temp / n) * w.duration_kl

        # 4. Hard-target cross-entropy on token logits
        p_s_tok = _softmax(s_tok, axis=-1)
        log_p_s_tok = _log_softmax(s_tok, axis=-1)
        hard_ce = float(-np.mean(log_p_s_tok[np.arange(n), y_tok]))
        d_s_tok_ce = p_s_tok.copy()
        d_s_tok_ce[np.arange(n), y_tok] -= 1.0
        d_s_tok_ce = (d_s_tok_ce / n) * w.hard_ce

        d_s_tok = d_s_tok_kl + d_s_tok_ce

        # Backprop to weights & student hidden state
        grad_w_align = _mm(h_s.T, d_h_aligned)
        grad_w_tok = _mm(h_s.T, d_s_tok)
        grad_b_tok = np.sum(d_s_tok, axis=0)
        grad_w_dur = _mm(h_s.T, d_s_dur)
        grad_b_dur = np.sum(d_s_dur, axis=0)

        d_h_s = (
            _mm(d_h_aligned, self.w_align.T)
            + _mm(d_s_tok, self.w_tok.T)
            + _mm(d_s_dur, self.w_dur.T)
        )
        d_pre_h = d_h_s * (1.0 - h_s ** 2)
        grad_w_enc = _mm(x.T, d_pre_h)
        grad_b_enc = np.sum(d_pre_h, axis=0)

        # SGD update
        self.w_align -= lr * grad_w_align.astype(np.float32)
        self.w_tok -= lr * grad_w_tok.astype(np.float32)
        self.b_tok -= lr * grad_b_tok.astype(np.float32)
        self.w_dur -= lr * grad_w_dur.astype(np.float32)
        self.b_dur -= lr * grad_b_dur.astype(np.float32)
        self.w_enc -= lr * grad_w_enc.astype(np.float32)
        self.b_enc -= lr * grad_b_enc.astype(np.float32)

        total = (
            w.encoder_mse * enc_mse
            + w.token_kl * tok_kl
            + w.duration_kl * dur_kl
            + w.hard_ce * hard_ce
        )
        return DistillationStepResult(
            total_loss=total,
            encoder_mse_loss=enc_mse,
            token_kl_loss=tok_kl,
            duration_kl_loss=dur_kl,
            hard_ce_loss=hard_ce,
            encoder_cosine_sim=cos_sim,
            backend="numpy",
        )


def run_distillation_step(
    features: np.ndarray,
    teacher_hidden: np.ndarray,
    teacher_tok_logits: np.ndarray,
    teacher_dur_logits: np.ndarray,
    target_tokens: np.ndarray,
    *,
    d_student: int = 256,
    steps: int = 1,
    lr: float = 0.05,
    seed: int = 42,
    prefer_torch: bool = False,
    weights: DistillationLossWeights | None = None,
) -> list[DistillationStepResult]:
    """Run one or more offline Nano KD steps using PyTorch (if requested & installed) or pure NumPy."""
    weights = weights or DistillationLossWeights()
    if prefer_torch:
        try:
            import torch
            import torch.nn.functional as F

            torch.manual_seed(seed)
            x = torch.as_tensor(features, dtype=torch.float32)
            t_hid = torch.as_tensor(teacher_hidden, dtype=torch.float32)
            t_tok = torch.as_tensor(teacher_tok_logits, dtype=torch.float32)
            t_dur = torch.as_tensor(teacher_dur_logits, dtype=torch.float32)
            y_tok = torch.as_tensor(target_tokens, dtype=torch.long)

            d_in, d_t = x.shape[1], t_hid.shape[1]
            n_tok, n_dur = t_tok.shape[1], t_dur.shape[1]

            enc = torch.nn.Linear(d_in, d_student)
            align = torch.nn.Linear(d_student, d_t, bias=False)
            tok_head = torch.nn.Linear(d_student, n_tok)
            dur_head = torch.nn.Linear(d_student, n_dur)
            opt = torch.optim.SGD(
                list(enc.parameters()) + list(align.parameters())
                + list(tok_head.parameters()) + list(dur_head.parameters()),
                lr=lr,
            )

            history: list[DistillationStepResult] = []
            temp = float(weights.temperature)
            for _ in range(steps):
                opt.zero_grad()
                h_s = torch.tanh(enc(x))
                h_al = align(h_s)
                s_tok = tok_head(h_s)
                s_dur = dur_head(h_s)

                enc_mse = F.mse_loss(h_al, t_hid)
                tok_kl = F.kl_div(
                    F.log_softmax(s_tok / temp, dim=-1),
                    F.softmax(t_tok / temp, dim=-1),
                    reduction="batchmean",
                ) * (temp ** 2)
                dur_kl = F.kl_div(
                    F.log_softmax(s_dur / temp, dim=-1),
                    F.softmax(t_dur / temp, dim=-1),
                    reduction="batchmean",
                ) * (temp ** 2)
                hard_ce = F.cross_entropy(s_tok, y_tok)

                total = (
                    weights.encoder_mse * enc_mse
                    + weights.token_kl * tok_kl
                    + weights.duration_kl * dur_kl
                    + weights.hard_ce * hard_ce
                )
                total.backward()
                opt.step()

                with torch.no_grad():
                    cos = float(F.cosine_similarity(h_al, t_hid, dim=-1).mean().item())
                history.append(
                    DistillationStepResult(
                        total_loss=float(total.item()),
                        encoder_mse_loss=float(enc_mse.item()),
                        token_kl_loss=float(tok_kl.item()),
                        duration_kl_loss=float(dur_kl.item()),
                        hard_ce_loss=float(hard_ce.item()),
                        encoder_cosine_sim=cos,
                        backend="torch",
                    )
                )
            return history
        except ImportError:
            pass

    distiller = NumpyNanoDistiller(
        d_input=features.shape[1],
        d_student=d_student,
        d_teacher=teacher_hidden.shape[1],
        n_tokens=teacher_tok_logits.shape[1],
        n_durations=teacher_dur_logits.shape[1],
        seed=seed,
        weights=weights,
    )
    return [
        distiller.train_step(
            features, teacher_hidden, teacher_tok_logits, teacher_dur_logits, target_tokens, lr=lr
        )
        for _ in range(steps)
    ]


if __name__ == "__main__":
    import json

    report = calculate_nano_budget()
    print(json.dumps(report.to_dict(), indent=2))
