"""Ramble's own engine from Python: the reading of a clip, and its predictor and joint one step at a time."""
import ctypes as C
import sys
from pathlib import Path

import numpy as np

P, I = C.c_void_p, C.c_int
at = lambda a: a.ctypes.data_as(P)


class Engine:
    def __init__(self, home, model, speaker, threads=4):
        self.L = L = C.CDLL(str(Path(home) / ("libear.dylib" if sys.platform == "darwin" else "libear.so")))
        for name, result, arguments in (
            ("ore_model_open", P, [C.c_char_p, P]),
            ("ear_open", P, [P, C.c_char_p, I, I]),
            ("ear_voice", I, [P, P, I, P]),
            ("ear_near", I, [P, P, I, P, P, I, P, P]),
            ("ear_read", I, [P, P, I, P, P, I, P, I, C.c_char_p, I, C.c_char_p, I, P]),
            ("ear_text", I, [P, P, I, C.c_char_p, I]),
            ("ear_starts", I, [P, I]),
            ("ear_pred_sizes", I, [P, P]),
            ("ear_pred", I, [P, P, I, P, P]),
            ("ear_out", I, [P, P, P]),
            ("ear_bias", I, [P, P]),
        ):
            f = getattr(L, name)
            f.restype, f.argtypes = result, arguments
        self.model = L.ore_model_open(str(model).encode(), None)
        if not self.model: sys.exit("The model does not open.")
        self.ear = L.ear_open(self.model, str(speaker).encode(), threads, 1)
        if not self.ear: sys.exit("The voice print does not open.")
        sizes = np.zeros(32, "i4")
        L.ear_pred_sizes(self.ear, at(sizes))
        self.hidden, self.layers, self.joint_size, self.outputs, self.tokens, self.blank, n = map(int, sizes[:7])
        self.durations = sizes[7 : 7 + n].tolist()
        # the joint's last layer as plain numbers, so that many guesses can be asked at once
        self.weights, self.bias, eye = np.zeros((self.joint_size, self.outputs), "f4"), np.zeros(self.outputs, "f4"), np.eye(self.joint_size, dtype="f4")
        for i in range(self.joint_size): L.ear_out(self.ear, at(eye[i]), at(self.weights[i]))
        L.ear_bias(self.ear, at(self.bias))
        self.pieces, self.said = {}, {}

    # ---- a whole clip ----

    def voice(self, x):
        x, out = np.ascontiguousarray(x, "f4"), np.zeros(256, "f4")
        assert self.L.ear_voice(self.ear, at(x), len(x), at(out)) == 0
        return out

    def read(self, x, owner=None):
        """Text, words with their times in ms, what the encoder told the joint [T, 640], and how near each 80 ms is to the owner."""
        x, most = np.ascontiguousarray(x, "f4"), len(x) // 1280 + 16
        rows, told, ms = np.zeros((most, 4), "f4"), np.zeros((most, self.joint_size), "f4"), np.zeros(1)
        if owner is not None:
            n = self.L.ear_near(self.ear, at(x), len(x), at(owner), at(rows), most, at(np.zeros(1, "f4")), at(ms))
            assert n >= 0
            rows = rows[:n].copy()
        text, words = C.create_string_buffer(65536), C.create_string_buffer(262144)
        n = self.L.ear_read(self.ear, at(x), len(x), at(owner) if owner is not None else None, at(rows) if owner is not None else None,
                            len(rows) if owner is not None else 0, at(told), most, text, 65536, words, 262144, at(ms))
        assert n >= 0, n
        lines = (l.split(" ", 2) for l in words.value.decode("utf-8", "replace").splitlines())
        return text.value.decode("utf-8", "replace"), [(int(a), int(b), c) for a, b, c in lines], told[:n].copy(), rows

    # ---- one step at a time ----

    def text(self, ids):
        a, out = np.array(ids, "i4"), C.create_string_buffer(16384)
        self.L.ear_text(self.model, at(a), len(a), out, 16384)
        return out.value.decode("utf-8", "replace")

    def piece(self, k):
        if k not in self.pieces: self.pieces[k] = self.text([k]), bool(self.L.ear_starts(self.model, k))
        return self.pieces[k]

    def after(self, state, last):
        """The predictor after one more token. state None and last -1: the beginning."""
        shape = (2 * self.layers, self.hidden)
        new, told = np.zeros(shape, "f4"), np.zeros(self.joint_size, "f4")
        state = np.zeros(shape, "f4") if state is None else state
        self.L.ear_pred(self.ear, at(state), last, at(new), at(told))
        return new, told

    def joint(self, frame, told):
        """Log chances of the tokens and of the durations, for one moment and several guesses."""
        y = np.maximum(frame[None] + told, 0) @ self.weights + self.bias
        soft = lambda z: (z := z - z.max(1, keepdims=True)) - np.log(np.exp(z).sum(1, keepdims=True))
        return soft(y[:, : self.tokens]), soft(y[:, self.tokens :])
