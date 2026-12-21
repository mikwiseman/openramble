"""ctypes wrapper over libore (built from engine/ with Metal) for the near-far evaluation.

Only what the evaluation needs: one recognition of a whole clip with word times (greedy,
beam 1, as OreAdapter does on the Mac), and speaker embeddings from the WeSpeaker engine.
Never prints dictated text.
"""
from __future__ import annotations

import ctypes as C
import os

import numpy as np

LIB = os.environ.get("ORE_LIB", "build-nearfar/libore.dylib")  # cmake -S engine -B build-nearfar -DORE_METAL=ON -DORE_BUILD_SHARED=ON
MODEL = os.environ.get("ORE_MODEL", os.path.expanduser("~/.openramble/reviews/device54-20261220/q8.gguf"))
SPEAKER = os.environ.get(
    "ORE_SPEAKER_BIN",
    os.path.expanduser(
        "~/Library/Application Support/OpenRamble/Models/speaker-diarization-coreml/"
        "7eab74f3463c736418d0eb10296261ae581146c9/speaker-diarization/wespeaker_v2.mlmodelc/weights/weight.bin"
    ),
)


class Word(C.Structure):
    _fields_ = [("text", C.c_char_p), ("t0_ms", C.c_int64), ("t1_ms", C.c_int64)]


_lib = None


def lib():
    global _lib
    if _lib is None:
        L = C.CDLL(LIB)
        L.ore_model_open.restype = C.c_void_p
        L.ore_model_open.argtypes = [C.c_char_p, C.POINTER(C.c_char_p)]
        L.ore_session_open.restype = C.c_void_p
        L.ore_session_open.argtypes = [C.c_void_p, C.c_int]
        L.ore_session_set_beam_width.argtypes = [C.c_void_p, C.c_int]
        L.ore_run.restype = C.c_int
        L.ore_run.argtypes = [C.c_void_p, C.POINTER(C.c_float), C.c_int]
        L.ore_text.restype = C.c_char_p
        L.ore_text.argtypes = [C.c_void_p]
        L.ore_word_count.restype = C.c_int
        L.ore_word_count.argtypes = [C.c_void_p]
        L.ore_word_at.restype = C.c_int
        L.ore_word_at.argtypes = [C.c_void_p, C.c_int, C.POINTER(Word)]
        L.ore_speaker_open.restype = C.c_void_p
        L.ore_speaker_open.argtypes = [C.c_char_p, C.c_int, C.POINTER(C.c_char_p)]
        L.ore_speaker_embed.restype = C.c_int
        L.ore_speaker_embed.argtypes = [C.c_void_p, C.POINTER(C.c_float), C.c_int, C.c_int, C.POINTER(C.c_float)]
        _lib = L
    return _lib


class Recognizer:
    def __init__(self, model: str = MODEL, threads: int = 4, beam: int = 1):
        L = lib()
        err = C.c_char_p()
        self.model = L.ore_model_open(model.encode(), C.byref(err))
        if not self.model:
            raise RuntimeError(f"model: {err.value}")
        self.session = L.ore_session_open(self.model, threads)
        L.ore_session_set_beam_width(self.session, beam)

    def run(self, pcm: np.ndarray):
        """-> (text, [(word, t0_s, t1_s)])"""
        L = lib()
        x = np.ascontiguousarray(pcm, dtype=np.float32)
        if len(x) < 1600:
            return "", []
        st = L.ore_run(self.session, x.ctypes.data_as(C.POINTER(C.c_float)), len(x))
        if st != 0:
            raise RuntimeError(f"ore_run {st}")
        text = (L.ore_text(self.session) or b"").decode("utf-8", "replace")
        words = []
        w = Word()
        for i in range(L.ore_word_count(self.session)):
            if L.ore_word_at(self.session, i, C.byref(w)):
                words.append(((w.text or b"").decode("utf-8", "replace"), w.t0_ms / 1000.0, w.t1_ms / 1000.0))
        return text, words


class Speaker:
    DIM = 256
    MIN = 3200

    def __init__(self, path: str = SPEAKER, threads: int = 4):
        L = lib()
        err = C.c_char_p()
        self.spk = L.ore_speaker_open(path.encode(), threads, C.byref(err))
        if not self.spk:
            raise RuntimeError(f"speaker: {err.value}")

    def embed(self, pcm: np.ndarray):
        x = np.ascontiguousarray(pcm, dtype=np.float32)
        if len(x) < self.MIN:
            return None
        out = np.zeros(self.DIM, dtype=np.float32)
        st = lib().ore_speaker_embed(self.spk, x.ctypes.data_as(C.POINTER(C.c_float)), len(x), 0,
                                     out.ctypes.data_as(C.POINTER(C.c_float)))
        return out if st == 0 else None
