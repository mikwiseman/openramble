"""Python ctypes bindings for OpenRamble's libore (MIT License).

Zero external dependencies (Python standard library only).
Exposes OreModel, OreSession, OrePreRoll, OreStream, OreTrie, ore_version,
backend_caps, and DSP utilities against the compiled libore shared library.
"""
from __future__ import annotations

import ctypes
import dataclasses
import os
import platform
from pathlib import Path
from typing import Iterable, Sequence

# ---- Status & enum constants ------------------------------------------------

ORE_OK = 0
ORE_ERR_INVALID = 1
ORE_ERR_MEMORY = 2
ORE_ERR_ABORTED = 3

ORE_VOCAB_TIER_CONTEXT = 0
ORE_VOCAB_TIER_USER = 1
ORE_VOCAB_TIER_PRIORITY = 2

ORE_DECODER_UNKNOWN = 0
ORE_DECODER_TDT = 1
ORE_DECODER_RNNT = 2
ORE_DECODER_AED = 3


class OreError(RuntimeError):
    """Raised when a libore C call fails."""


# ---- C struct mirrors -------------------------------------------------------


class _COreWord(ctypes.Structure):
    _fields_ = [
        ("text", ctypes.c_char_p),
        ("t0_ms", ctypes.c_int64),
        ("t1_ms", ctypes.c_int64),
    ]


class _COreToken(ctypes.Structure):
    _fields_ = [
        ("id", ctypes.c_int32),
        ("confidence", ctypes.c_float),
        ("t0_ms", ctypes.c_int64),
        ("t1_ms", ctypes.c_int64),
        ("text", ctypes.c_char_p),
    ]


class _COreTimings(ctypes.Structure):
    _fields_ = [
        ("mel_ms", ctypes.c_double),
        ("encode_ms", ctypes.c_double),
        ("decode_ms", ctypes.c_double),
    ]


class _COreVocabEntry(ctypes.Structure):
    _fields_ = [
        ("term", ctypes.c_char_p),
        ("tier", ctypes.c_int),
        ("weight", ctypes.c_float),
    ]


class _COreTrieStep(ctypes.Structure):
    _fields_ = [
        ("next_state", ctypes.c_int),
        ("delta", ctypes.c_float),
        ("depth", ctypes.c_int),
        ("is_end", ctypes.c_int),
        ("tier", ctypes.c_int),
    ]


class _COreStreamConfig(ctypes.Structure):
    _fields_ = [
        ("sample_rate", ctypes.c_int),
        ("step_ms", ctypes.c_int),
        ("fast_step_ms", ctypes.c_int),
        ("flush_pad_ms", ctypes.c_int),
        ("max_window_ms", ctypes.c_int),
        ("agreement_passes", ctypes.c_int),
        ("enable_preroll", ctypes.c_int),
    ]


class _COreStreamSnapshot(ctypes.Structure):
    _fields_ = [
        ("committed", ctypes.c_char_p),
        ("tentative", ctypes.c_char_p),
        ("full_text", ctypes.c_char_p),
        ("n_committed_words", ctypes.c_int),
        ("n_tentative_words", ctypes.c_int),
        ("is_final", ctypes.c_int),
        ("used_fast_pass", ctypes.c_int),
        ("audio_ms", ctypes.c_double),
        ("last_latency_ms", ctypes.c_double),
    ]


class _COreAcousticBurst(ctypes.Structure):
    _fields_ = [
        ("kind", ctypes.c_int),
        ("tag", ctypes.c_char_p),
        ("confidence", ctypes.c_float),
        ("t0_ms", ctypes.c_int64),
        ("t1_ms", ctypes.c_int64),
    ]


class _COrePassResult(ctypes.Structure):
    _fields_ = [
        ("text", ctypes.c_char_p),
        ("n_words", ctypes.c_int),
        ("words", ctypes.POINTER(_COreWord)),
        ("vad_probs", ctypes.POINTER(ctypes.c_float)),
        ("n_vad_frames", ctypes.c_int),
        ("vad_threshold", ctypes.c_float),
        ("has_voice_lock", ctypes.c_int),
        ("voice_lock_score", ctypes.c_float),
        ("speaker_embedding", ctypes.POINTER(ctypes.c_float)),
        ("speaker_dim", ctypes.c_int),
        ("eot_prob", ctypes.c_float),
        ("pause_kind", ctypes.c_int),
        ("trailing_silence_ms", ctypes.c_int64),
        ("affect_valence", ctypes.c_float),
        ("affect_arousal", ctypes.c_float),
        ("n_bursts", ctypes.c_int),
        ("bursts", _COreAcousticBurst * 16),
        ("model_heads", ctypes.c_uint32),
        ("active_heads", ctypes.c_uint32),
    ]


class _COreBackendCaps(ctypes.Structure):
    _fields_ = [
        ("available_mask", ctypes.c_uint32),
        ("compiled_mask", ctypes.c_uint32),
        ("active_backend", ctypes.c_uint32),
        ("supported_decoders", ctypes.c_uint32),
        ("cpu_kernels", ctypes.c_char_p),
        ("has_neon", ctypes.c_int),
        ("has_avx2", ctypes.c_int),
        ("has_avx512", ctypes.c_int),
        ("has_metal", ctypes.c_int),
        ("has_ane_hook", ctypes.c_int),
        ("has_vulkan", ctypes.c_int),
        ("has_cuda", ctypes.c_int),
        ("cpu_cores", ctypes.c_int),
    ]


class _COreWhisperState(ctypes.Structure):
    _fields_ = [
        ("target_rms", ctypes.c_float),
        ("max_gain", ctypes.c_float),
        ("noise_floor", ctypes.c_float),
        ("knee", ctypes.c_float),
        ("env_rms", ctypes.c_float),
        ("current_gain", ctypes.c_float),
        ("sample_rate", ctypes.c_int),
    ]


class _COreCleanerState(ctypes.Structure):
    _fields_ = [
        ("b0", ctypes.c_float),
        ("b1", ctypes.c_float),
        ("b2", ctypes.c_float),
        ("a1", ctypes.c_float),
        ("a2", ctypes.c_float),
        ("z1", ctypes.c_float),
        ("z2", ctypes.c_float),
        ("sample_rate", ctypes.c_int),
        ("env_rms", ctypes.c_float),
        ("click_ratio", ctypes.c_float),
        ("click_floor", ctypes.c_float),
        ("max_click_ms", ctypes.c_int),
    ]


# ---- Pythonic dataclasses ---------------------------------------------------


@dataclasses.dataclass(frozen=True)
class Word:
    text: str
    t0_ms: int
    t1_ms: int


@dataclasses.dataclass(frozen=True)
class TrieStep:
    next_state: int
    delta: float
    depth: int
    is_end: bool
    tier: int


@dataclasses.dataclass(frozen=True)
class StreamSnapshot:
    committed: str
    tentative: str
    full_text: str
    n_committed_words: int
    n_tentative_words: int
    is_final: bool
    used_fast_pass: bool
    audio_ms: float
    last_latency_ms: float


@dataclasses.dataclass(frozen=True)
class AcousticBurst:
    kind: int
    tag: str
    confidence: float
    t0_ms: int
    t1_ms: int


@dataclasses.dataclass(frozen=True)
class PassResult:
    text: str
    words: list[Word]
    vad_probs: list[float]
    vad_threshold: float
    has_voice_lock: bool
    voice_lock_score: float
    speaker_embedding: list[float] | None
    eot_prob: float
    pause_kind: str
    trailing_silence_ms: int
    affect_valence: float
    affect_arousal: float
    bursts: list[AcousticBurst]
    model_heads: int
    active_heads: int


@dataclasses.dataclass(frozen=True)
class BackendCaps:
    available_mask: int
    compiled_mask: int
    active_backend: str
    supported_decoders: int
    cpu_kernels: str
    has_neon: bool
    has_avx2: bool
    has_avx512: bool
    has_metal: bool
    has_ane_hook: bool
    has_vulkan: bool
    has_cuda: bool
    cpu_cores: int


# ---- Library loader & prototypes -------------------------------------------

_CACHED_LIB: ctypes.CDLL | None = None


def _default_lib_names() -> list[str]:
    sysname = platform.system()
    if sysname == "Darwin":
        return ["libore.dylib"]
    if sysname == "Windows":
        return ["ore.dll", "libore.dll"]
    return ["libore.so"]


def _configure_prototypes(lib: ctypes.CDLL) -> ctypes.CDLL:
    c_void_p = ctypes.c_void_p
    c_char_p = ctypes.c_char_p
    c_int = ctypes.c_int
    c_float = ctypes.c_float
    c_uint32 = ctypes.c_uint32
    f_ptr = ctypes.POINTER(c_float)

    # Core version & capabilities
    lib.ore_version.argtypes = []
    lib.ore_version.restype = c_char_p
    lib.ore_processor_kernels.argtypes = []
    lib.ore_processor_kernels.restype = c_char_p

    # Model
    lib.ore_model_open.argtypes = [c_char_p, ctypes.POINTER(c_char_p)]
    lib.ore_model_open.restype = c_void_p
    lib.ore_model_close.argtypes = [c_void_p]
    lib.ore_model_close.restype = None
    lib.ore_model_has_vad.argtypes = [c_void_p]
    lib.ore_model_has_vad.restype = c_int
    lib.ore_model_has_speaker_cond.argtypes = [c_void_p]
    lib.ore_model_has_speaker_cond.restype = c_int
    lib.ore_model_heads_mask.argtypes = [c_void_p]
    lib.ore_model_heads_mask.restype = c_uint32
    lib.ore_model_decoder_arch.argtypes = [c_void_p]
    lib.ore_model_decoder_arch.restype = c_int
    lib.ore_decoder_arch_name.argtypes = [c_int]
    lib.ore_decoder_arch_name.restype = c_char_p

    # Session
    lib.ore_session_open.argtypes = [c_void_p, c_int]
    lib.ore_session_open.restype = c_void_p
    lib.ore_session_close.argtypes = [c_void_p]
    lib.ore_session_close.restype = None
    lib.ore_session_set_vocabulary.argtypes = [c_void_p, ctypes.POINTER(c_char_p), c_int]
    lib.ore_session_set_vocabulary.restype = c_int
    lib.ore_session_set_vocabulary_weighted.argtypes = [c_void_p, ctypes.POINTER(_COreVocabEntry), c_int]
    lib.ore_session_set_vocabulary_weighted.restype = c_int
    lib.ore_session_set_beam_width.argtypes = [c_void_p, c_int]
    lib.ore_session_set_beam_width.restype = None
    lib.ore_session_kernels.argtypes = [c_void_p]
    lib.ore_session_kernels.restype = c_char_p
    lib.ore_run.argtypes = [c_void_p, f_ptr, c_int]
    lib.ore_run.restype = c_int
    lib.ore_text.argtypes = [c_void_p]
    lib.ore_text.restype = c_char_p
    lib.ore_word_count.argtypes = [c_void_p]
    lib.ore_word_count.restype = c_int
    lib.ore_word_at.argtypes = [c_void_p, c_int, ctypes.POINTER(_COreWord)]
    lib.ore_word_at.restype = c_int
    lib.ore_last_timings.argtypes = [c_void_p, ctypes.POINTER(_COreTimings)]
    lib.ore_last_timings.restype = None

    # Single-pass multi-head & backend probe
    lib.ore_run_pass.argtypes = [c_void_p, f_ptr, c_int, ctypes.POINTER(_COrePassResult)]
    lib.ore_run_pass.restype = c_int
    lib.ore_pause_kind_name.argtypes = [c_int]
    lib.ore_pause_kind_name.restype = c_char_p
    lib.ore_backend_probe.argtypes = [ctypes.POINTER(_COreBackendCaps)]
    lib.ore_backend_probe.restype = None
    lib.ore_backend_flag_name.argtypes = [c_uint32]
    lib.ore_backend_flag_name.restype = c_char_p

    # DSP front end
    lib.ore_preroll_open.argtypes = [c_int, c_int]
    lib.ore_preroll_open.restype = c_void_p
    lib.ore_preroll_close.argtypes = [c_void_p]
    lib.ore_preroll_close.restype = None
    lib.ore_preroll_reset.argtypes = [c_void_p]
    lib.ore_preroll_reset.restype = None
    lib.ore_preroll_push.argtypes = [c_void_p, f_ptr, c_int]
    lib.ore_preroll_push.restype = None
    lib.ore_preroll_capacity.argtypes = [c_void_p]
    lib.ore_preroll_capacity.restype = c_int
    lib.ore_preroll_available.argtypes = [c_void_p]
    lib.ore_preroll_available.restype = c_int
    lib.ore_preroll_snapshot.argtypes = [c_void_p, f_ptr, c_int]
    lib.ore_preroll_snapshot.restype = c_int
    lib.ore_preroll_drain.argtypes = [c_void_p, f_ptr, c_int]
    lib.ore_preroll_drain.restype = c_int
    lib.ore_dsp_whisper_init.argtypes = [ctypes.POINTER(_COreWhisperState), c_int]
    lib.ore_dsp_whisper_init.restype = None
    lib.ore_dsp_whisper_lift.argtypes = [ctypes.POINTER(_COreWhisperState), f_ptr, c_int]
    lib.ore_dsp_whisper_lift.restype = c_float
    lib.ore_dsp_cleaner_init.argtypes = [ctypes.POINTER(_COreCleanerState), c_int, c_float]
    lib.ore_dsp_cleaner_init.restype = None
    lib.ore_dsp_clean_frame.argtypes = [ctypes.POINTER(_COreCleanerState), f_ptr, c_int]
    lib.ore_dsp_clean_frame.restype = c_int

    # Trie
    lib.ore_trie_create.argtypes = [c_int]
    lib.ore_trie_create.restype = c_void_p
    lib.ore_trie_destroy.argtypes = [c_void_p]
    lib.ore_trie_destroy.restype = None
    lib.ore_trie_clear.argtypes = [c_void_p]
    lib.ore_trie_clear.restype = None
    lib.ore_trie_insert.argtypes = [c_void_p, ctypes.POINTER(c_int), c_int, c_float, c_float, c_int]
    lib.ore_trie_insert.restype = c_int
    lib.ore_trie_finalize.argtypes = [c_void_p]
    lib.ore_trie_finalize.restype = c_int
    lib.ore_trie_next.argtypes = [c_void_p, c_int, c_int, ctypes.POINTER(_COreTrieStep)]
    lib.ore_trie_next.restype = c_int
    lib.ore_trie_apply.argtypes = [c_void_p, c_int, f_ptr, c_int, c_int]
    lib.ore_trie_apply.restype = None
    lib.ore_trie_node_count.argtypes = [c_void_p]
    lib.ore_trie_node_count.restype = c_int
    lib.ore_trie_term_count.argtypes = [c_void_p]
    lib.ore_trie_term_count.restype = c_int

    # Stream
    lib.ore_stream_config_default.argtypes = [ctypes.POINTER(_COreStreamConfig)]
    lib.ore_stream_config_default.restype = None
    lib.ore_stream_open.argtypes = [c_void_p, ctypes.POINTER(_COreStreamConfig)]
    lib.ore_stream_open.restype = c_void_p
    lib.ore_stream_set_fast_session.argtypes = [c_void_p, c_void_p]
    lib.ore_stream_set_fast_session.restype = c_int
    lib.ore_stream_feed.argtypes = [c_void_p, f_ptr, c_int]
    lib.ore_stream_feed.restype = c_int
    lib.ore_stream_peek.argtypes = [c_void_p, ctypes.POINTER(_COreStreamSnapshot)]
    lib.ore_stream_peek.restype = c_int
    lib.ore_stream_flush.argtypes = [c_void_p, ctypes.POINTER(_COreStreamSnapshot)]
    lib.ore_stream_flush.restype = c_int
    lib.ore_stream_reset.argtypes = [c_void_p]
    lib.ore_stream_reset.restype = c_int
    lib.ore_stream_close.argtypes = [c_void_p]
    lib.ore_stream_close.restype = None
    return lib


def load_library(path: str | Path | None = None) -> ctypes.CDLL:
    """Loads libore shared library from an explicit path, ORE_LIBRARY_PATH, or default build dirs."""
    global _CACHED_LIB
    if path is not None:
        return _configure_prototypes(ctypes.CDLL(str(path)))
    if _CACHED_LIB is not None:
        return _CACHED_LIB

    candidates: list[Path] = []
    env_path = os.environ.get("ORE_LIBRARY_PATH")
    if env_path:
        candidates.append(Path(env_path))

    repo_root = Path(__file__).resolve().parents[2]
    for name in _default_lib_names():
        candidates.extend(
            [
                repo_root / "build-ore" / name,
                repo_root / "engine" / "build" / name,
                Path(name),
            ]
        )

    for cand in candidates:
        if cand.is_file():
            _CACHED_LIB = _configure_prototypes(ctypes.CDLL(str(cand)))
            return _CACHED_LIB

    # Last attempt: dynamic linker search path
    for name in _default_lib_names():
        try:
            _CACHED_LIB = _configure_prototypes(ctypes.CDLL(name))
            return _CACHED_LIB
        except OSError:
            pass
    raise OreError("Could not locate libore shared library; set ORE_LIBRARY_PATH or build with -DORE_BUILD_SHARED=ON")


def _as_float_array(samples: Sequence[float] | Iterable[float]):
    seq = list(samples) if not isinstance(samples, (list, tuple)) else samples
    arr = (ctypes.c_float * len(seq))(*seq)
    return arr, len(seq)


# ---- Public functions -------------------------------------------------------


def ore_version(lib: ctypes.CDLL | None = None) -> str:
    l = lib or load_library()
    return l.ore_version().decode("utf-8")


def backend_caps(lib: ctypes.CDLL | None = None) -> BackendCaps:
    l = lib or load_library()
    c = _COreBackendCaps()
    l.ore_backend_probe(ctypes.byref(c))
    return BackendCaps(
        available_mask=int(c.available_mask),
        compiled_mask=int(c.compiled_mask),
        active_backend=l.ore_backend_flag_name(c.active_backend).decode("utf-8"),
        supported_decoders=int(c.supported_decoders),
        cpu_kernels=c.cpu_kernels.decode("utf-8") if c.cpu_kernels else "",
        has_neon=bool(c.has_neon),
        has_avx2=bool(c.has_avx2),
        has_avx512=bool(c.has_avx512),
        has_metal=bool(c.has_metal),
        has_ane_hook=bool(c.has_ane_hook),
        has_vulkan=bool(c.has_vulkan),
        has_cuda=bool(c.has_cuda),
        cpu_cores=int(c.cpu_cores),
    )


def whisper_lift(samples: Sequence[float], sample_rate: int = 16000, lib: ctypes.CDLL | None = None) -> tuple[list[float], float]:
    l = lib or load_library()
    arr, n = _as_float_array(samples)
    st = _COreWhisperState()
    l.ore_dsp_whisper_init(ctypes.byref(st), int(sample_rate))
    gain = float(l.ore_dsp_whisper_lift(ctypes.byref(st), arr, n))
    return [float(arr[i]) for i in range(n)], gain


def clean_frame(
    samples: Sequence[float],
    sample_rate: int = 16000,
    cutoff_hz: float = 80.0,
    lib: ctypes.CDLL | None = None,
) -> tuple[list[float], int]:
    l = lib or load_library()
    arr, n = _as_float_array(samples)
    st = _COreCleanerState()
    l.ore_dsp_cleaner_init(ctypes.byref(st), int(sample_rate), float(cutoff_hz))
    clicks = int(l.ore_dsp_clean_frame(ctypes.byref(st), arr, n))
    return [float(arr[i]) for i in range(n)], clicks


# ---- Public classes ---------------------------------------------------------


class OrePreRoll:
    """Lock-free / zero-alloc circular pre-roll ring buffer (default 400 ms @ 16 kHz)."""

    def __init__(self, duration_ms: int = 400, sample_rate: int = 16000, lib: ctypes.CDLL | None = None):
        self._lib = lib or load_library()
        self._ptr = self._lib.ore_preroll_open(int(duration_ms), int(sample_rate))
        if not self._ptr:
            raise OreError("ore_preroll_open failed")

    def push(self, samples: Sequence[float]) -> None:
        arr, n = _as_float_array(samples)
        self._lib.ore_preroll_push(self._ptr, arr, n)

    @property
    def capacity(self) -> int:
        return int(self._lib.ore_preroll_capacity(self._ptr))

    @property
    def available(self) -> int:
        return int(self._lib.ore_preroll_available(self._ptr))

    def snapshot(self, max_samples: int | None = None) -> list[float]:
        cap = self.capacity if max_samples is None else int(max_samples)
        if cap <= 0:
            return []
        buf = (ctypes.c_float * cap)()
        n = int(self._lib.ore_preroll_snapshot(self._ptr, buf, cap))
        return [float(buf[i]) for i in range(n)]

    def drain(self, max_samples: int | None = None) -> list[float]:
        cap = self.capacity if max_samples is None else int(max_samples)
        if cap <= 0:
            return []
        buf = (ctypes.c_float * cap)()
        n = int(self._lib.ore_preroll_drain(self._ptr, buf, cap))
        return [float(buf[i]) for i in range(n)]

    def reset(self) -> None:
        self._lib.ore_preroll_reset(self._ptr)

    def close(self) -> None:
        if getattr(self, "_ptr", None):
            self._lib.ore_preroll_close(self._ptr)
            self._ptr = None

    def __enter__(self) -> "OrePreRoll":
        return self

    def __exit__(self, *_exc) -> None:
        self.close()

    def __del__(self) -> None:
        self.close()


class OreTrie:
    """Fast O(1) hash-indexed prefix-trie token biasing structure."""

    def __init__(self, initial_capacity: int = 64, lib: ctypes.CDLL | None = None):
        self._lib = lib or load_library()
        self._ptr = self._lib.ore_trie_create(int(initial_capacity))
        if not self._ptr:
            raise OreError("ore_trie_create failed")

    def insert(
        self,
        tokens: Sequence[int],
        *,
        first_scale: float = 1.0,
        step_scale: float = 1.0,
        tier: int = ORE_VOCAB_TIER_USER,
    ) -> None:
        arr = (ctypes.c_int * len(tokens))(*[int(t) for t in tokens])
        ok = self._lib.ore_trie_insert(self._ptr, arr, len(tokens), float(first_scale), float(step_scale), int(tier))
        if not ok:
            raise OreError("ore_trie_insert failed")

    def finalize(self) -> None:
        if not self._lib.ore_trie_finalize(self._ptr):
            raise OreError("ore_trie_finalize failed")

    def next(self, state: int, token: int) -> TrieStep:
        step = _COreTrieStep()
        self._lib.ore_trie_next(self._ptr, int(state), int(token), ctypes.byref(step))
        return TrieStep(
            next_state=int(step.next_state),
            delta=float(step.delta),
            depth=int(step.depth),
            is_end=bool(step.is_end),
            tier=int(step.tier),
        )

    def apply(self, state: int, logits: Sequence[float], blank_id: int) -> list[float]:
        arr, n = _as_float_array(logits)
        self._lib.ore_trie_apply(self._ptr, int(state), arr, n, int(blank_id))
        return [float(arr[i]) for i in range(n)]

    @property
    def node_count(self) -> int:
        return int(self._lib.ore_trie_node_count(self._ptr))

    @property
    def term_count(self) -> int:
        return int(self._lib.ore_trie_term_count(self._ptr))

    def clear(self) -> None:
        self._lib.ore_trie_clear(self._ptr)

    def close(self) -> None:
        if getattr(self, "_ptr", None):
            self._lib.ore_trie_destroy(self._ptr)
            self._ptr = None

    def __enter__(self) -> "OreTrie":
        return self

    def __exit__(self, *_exc) -> None:
        self.close()

    def __del__(self) -> None:
        self.close()


class OreModel:
    """Memory-mapped GGUF speech recognition model."""

    def __init__(self, path: str | Path, lib: ctypes.CDLL | None = None):
        self._lib = lib or load_library()
        err = ctypes.c_char_p()
        self._ptr = self._lib.ore_model_open(str(path).encode("utf-8"), ctypes.byref(err))
        if not self._ptr:
            msg = err.value.decode("utf-8", "replace") if err.value else "unknown error"
            raise OreError(f"ore_model_open failed: {msg}")

    @property
    def has_vad(self) -> bool:
        return bool(self._lib.ore_model_has_vad(self._ptr))

    @property
    def has_speaker_cond(self) -> bool:
        return bool(self._lib.ore_model_has_speaker_cond(self._ptr))

    @property
    def heads_mask(self) -> int:
        return int(self._lib.ore_model_heads_mask(self._ptr))

    @property
    def decoder_arch(self) -> str:
        arch = self._lib.ore_model_decoder_arch(self._ptr)
        return self._lib.ore_decoder_arch_name(arch).decode("utf-8")

    def close(self) -> None:
        if getattr(self, "_ptr", None):
            self._lib.ore_model_close(self._ptr)
            self._ptr = None

    def __enter__(self) -> "OreModel":
        return self

    def __exit__(self, *_exc) -> None:
        self.close()

    def __del__(self) -> None:
        self.close()


class OreSession:
    """Thread-local recognition session bound to an OreModel."""

    def __init__(self, model: OreModel, threads: int = 0):
        self._model = model
        self._lib = model._lib
        self._ptr = self._lib.ore_session_open(model._ptr, int(threads))
        if not self._ptr:
            raise OreError("ore_session_open failed")

    def set_vocabulary(self, terms: Sequence[str] | None) -> None:
        if not terms:
            rc = self._lib.ore_session_set_vocabulary(self._ptr, None, 0)
        else:
            encoded = [t.encode("utf-8") for t in terms]
            arr = (ctypes.c_char_p * len(encoded))(*encoded)
            rc = self._lib.ore_session_set_vocabulary(self._ptr, arr, len(encoded))
        if rc != ORE_OK:
            raise OreError(f"ore_session_set_vocabulary failed with code {rc}")

    def set_vocabulary_weighted(self, entries: Sequence[tuple[str, int, float]] | None) -> None:
        if not entries:
            rc = self._lib.ore_session_set_vocabulary_weighted(self._ptr, None, 0)
        else:
            c_entries = (_COreVocabEntry * len(entries))()
            keepalive = []
            for i, (term, tier, weight) in enumerate(entries):
                b = term.encode("utf-8")
                keepalive.append(b)
                c_entries[i].term = b
                c_entries[i].tier = int(tier)
                c_entries[i].weight = float(weight)
            rc = self._lib.ore_session_set_vocabulary_weighted(self._ptr, c_entries, len(entries))
        if rc != ORE_OK:
            raise OreError(f"ore_session_set_vocabulary_weighted failed with code {rc}")

    def set_beam_width(self, width: int) -> None:
        self._lib.ore_session_set_beam_width(self._ptr, int(width))

    @property
    def kernels(self) -> str:
        return self._lib.ore_session_kernels(self._ptr).decode("utf-8")

    def run(self, samples: Sequence[float]) -> str:
        arr, n = _as_float_array(samples)
        rc = self._lib.ore_run(self._ptr, arr, n)
        if rc != ORE_OK:
            raise OreError(f"ore_run failed with code {rc}")
        return self.text

    def run_pass(self, samples: Sequence[float]) -> PassResult:
        arr, n = _as_float_array(samples)
        res = _COrePassResult()
        rc = self._lib.ore_run_pass(self._ptr, arr, n, ctypes.byref(res))
        if rc != ORE_OK:
            raise OreError(f"ore_run_pass failed with code {rc}")
        words = [
            Word(
                text=res.words[i].text.decode("utf-8", "replace") if res.words[i].text else "",
                t0_ms=int(res.words[i].t0_ms),
                t1_ms=int(res.words[i].t1_ms),
            )
            for i in range(res.n_words)
        ]
        vad = [float(res.vad_probs[i]) for i in range(res.n_vad_frames)] if res.vad_probs and res.n_vad_frames > 0 else []
        emb = (
            [float(res.speaker_embedding[i]) for i in range(res.speaker_dim)]
            if res.speaker_embedding and res.speaker_dim > 0
            else None
        )
        bursts = [
            AcousticBurst(
                kind=int(res.bursts[i].kind),
                tag=res.bursts[i].tag.decode("utf-8") if res.bursts[i].tag else "",
                confidence=float(res.bursts[i].confidence),
                t0_ms=int(res.bursts[i].t0_ms),
                t1_ms=int(res.bursts[i].t1_ms),
            )
            for i in range(res.n_bursts)
        ]
        return PassResult(
            text=res.text.decode("utf-8", "replace") if res.text else "",
            words=words,
            vad_probs=vad,
            vad_threshold=float(res.vad_threshold),
            has_voice_lock=bool(res.has_voice_lock),
            voice_lock_score=float(res.voice_lock_score),
            speaker_embedding=emb,
            eot_prob=float(res.eot_prob),
            pause_kind=self._lib.ore_pause_kind_name(res.pause_kind).decode("utf-8"),
            trailing_silence_ms=int(res.trailing_silence_ms),
            affect_valence=float(res.affect_valence),
            affect_arousal=float(res.affect_arousal),
            bursts=bursts,
            model_heads=int(res.model_heads),
            active_heads=int(res.active_heads),
        )

    @property
    def text(self) -> str:
        t = self._lib.ore_text(self._ptr)
        return t.decode("utf-8", "replace") if t else ""

    @property
    def words(self) -> list[Word]:
        n = int(self._lib.ore_word_count(self._ptr))
        out = []
        w = _COreWord()
        for i in range(n):
            if self._lib.ore_word_at(self._ptr, i, ctypes.byref(w)):
                out.append(Word(w.text.decode("utf-8", "replace") if w.text else "", int(w.t0_ms), int(w.t1_ms)))
        return out

    def close(self) -> None:
        if getattr(self, "_ptr", None):
            self._lib.ore_session_close(self._ptr)
            self._ptr = None

    def __enter__(self) -> "OreSession":
        return self

    def __exit__(self, *_exc) -> None:
        self.close()

    def __del__(self) -> None:
        self.close()


class OreStream:
    """Incremental zero-flicker streaming session with optional fast preview pass."""

    def __init__(
        self,
        primary: OreSession,
        *,
        fast_session: OreSession | None = None,
        sample_rate: int = 16000,
        step_ms: int = 480,
        fast_step_ms: int = 160,
        flush_pad_ms: int = 320,
        agreement_passes: int = 2,
        enable_preroll: bool = False,
    ):
        self._primary = primary
        self._fast = fast_session
        self._lib = primary._lib
        cfg = _COreStreamConfig()
        self._lib.ore_stream_config_default(ctypes.byref(cfg))
        cfg.sample_rate = int(sample_rate)
        cfg.step_ms = int(step_ms)
        cfg.fast_step_ms = int(fast_step_ms)
        cfg.flush_pad_ms = int(flush_pad_ms)
        cfg.agreement_passes = int(agreement_passes)
        cfg.enable_preroll = 1 if enable_preroll else 0
        self._ptr = self._lib.ore_stream_open(primary._ptr, ctypes.byref(cfg))
        if not self._ptr:
            raise OreError("ore_stream_open failed")
        if fast_session is not None:
            self.set_fast_session(fast_session)

    def set_fast_session(self, fast_session: OreSession | None) -> None:
        self._fast = fast_session
        ptr = fast_session._ptr if fast_session is not None else None
        rc = self._lib.ore_stream_set_fast_session(self._ptr, ptr)
        if rc != ORE_OK:
            raise OreError(f"ore_stream_set_fast_session failed with code {rc}")

    def feed(self, samples: Sequence[float]) -> None:
        arr, n = _as_float_array(samples)
        rc = self._lib.ore_stream_feed(self._ptr, arr, n)
        if rc != ORE_OK:
            raise OreError(f"ore_stream_feed failed with code {rc}")

    @staticmethod
    def _wrap_snap(s: _COreStreamSnapshot) -> StreamSnapshot:
        return StreamSnapshot(
            committed=s.committed.decode("utf-8", "replace") if s.committed else "",
            tentative=s.tentative.decode("utf-8", "replace") if s.tentative else "",
            full_text=s.full_text.decode("utf-8", "replace") if s.full_text else "",
            n_committed_words=int(s.n_committed_words),
            n_tentative_words=int(s.n_tentative_words),
            is_final=bool(s.is_final),
            used_fast_pass=bool(s.used_fast_pass),
            audio_ms=float(s.audio_ms),
            last_latency_ms=float(s.last_latency_ms),
        )

    def peek(self) -> StreamSnapshot:
        snap = _COreStreamSnapshot()
        rc = self._lib.ore_stream_peek(self._ptr, ctypes.byref(snap))
        if rc != ORE_OK:
            raise OreError(f"ore_stream_peek failed with code {rc}")
        return self._wrap_snap(snap)

    def flush(self) -> StreamSnapshot:
        snap = _COreStreamSnapshot()
        rc = self._lib.ore_stream_flush(self._ptr, ctypes.byref(snap))
        if rc != ORE_OK:
            raise OreError(f"ore_stream_flush failed with code {rc}")
        return self._wrap_snap(snap)

    def reset(self) -> None:
        rc = self._lib.ore_stream_reset(self._ptr)
        if rc != ORE_OK:
            raise OreError(f"ore_stream_reset failed with code {rc}")

    def close(self) -> None:
        if getattr(self, "_ptr", None):
            self._lib.ore_stream_close(self._ptr)
            self._ptr = None

    def __enter__(self) -> "OreStream":
        return self

    def __exit__(self, *_exc) -> None:
        self.close()

    def __del__(self) -> None:
        self.close()
