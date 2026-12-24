"""The engine from Python (read.c)."""
import ctypes as C, os, wave
import numpy as np
P, F, I, D = C.c_void_p, C.c_float, C.c_int, C.c_double
fp = lambda a: a.ctypes.data_as(P)
HOME = os.environ.get("LOCK_HOME", "/home/user/vl")
lib = C.CDLL(f"{HOME}/bin/libear.so")
for n, r, a in (("ore_model_open", P, [C.c_char_p, P]), ("ear_open", P, [P, C.c_char_p, I, I]), ("ear_voice", I, [P, P, I, P]), ("ear_near", I, [P, P, I, P, P, I, P, P]),
                ("ear_read", I, [P, P, I, P, P, I, P, I, C.c_char_p, I, C.c_char_p, I, P]), ("ear_speech", I, [P, P, I, P, I]),
                ("ear_steer", I, [P, P, P, I, P, P, I, P, P, P, I]), ("ear_text", I, [P, P, I, C.c_char_p, I]), ("ear_starts", I, [P, I]), ("ear_global", I, [P])):
    f = getattr(lib, n); f.restype = r; f.argtypes = a
def model(path):
    m = lib.ore_model_open(path.encode(), None); assert m and lib.ear_global(m) and lib.ear_joint(m) == 640; return m
def sound(path):
    with wave.open(str(path)) as w: return np.frombuffer(w.readframes(w.getnframes()), "<i2").astype("f4") / 32768
class Ear:
    def __init__(s, m, threads=1, beam=1):
        s.m = m; s.e = lib.ear_open(m, f"{HOME}/models/weight.bin".encode(), threads, beam); assert s.e; s.voices = {}
    def voice(s, path):
        if path not in s.voices:
            x = sound(path); v = np.zeros(256, "f4"); assert lib.ear_voice(s.e, fp(x), len(x), fp(v)) == 0; s.voices[path] = v
        return s.voices[path]
    def near(s, x, v):
        f = np.zeros((len(x) // 1280 + 16, 4), "f4"); w = np.zeros(1, "f4"); ms = np.zeros(1)
        n = lib.ear_near(s.e, fp(x), len(x), fp(v), fp(f), len(f), fp(w), fp(ms)); assert n >= 0; return f[:n].copy(), float(w[0]), float(ms[0])
    def read(s, x, v=None, f=None):
        most = len(x) // 1280 + 16; p = np.zeros((most, 640), "f4"); t = C.create_string_buffer(65536); w = C.create_string_buffer(262144); ms = np.zeros(1)
        n = lib.ear_read(s.e, fp(x), len(x), fp(v) if v is not None else None, fp(f) if f is not None else None, len(f) if f is not None else 0, fp(p), most, t, 65536, w, 262144, fp(ms))
        assert n >= 0, n
        return t.value.decode("utf-8", "replace"), [(int(a), int(b), c) for a, b, c in (l.split(" ", 2) for l in w.value.decode("utf-8", "replace").splitlines())], p[:n].copy(), float(ms[0])
    def speech(s, x):
        p = np.zeros(len(x) // 1280 + 16, "f4"); n = lib.ear_speech(s.e, fp(x), len(x), fp(p), len(p)); return p[:max(n, 0)].copy()
    def steer(s, on, off, w, how=0, bias=None):
        T = len(on); w = np.ascontiguousarray(np.broadcast_to(np.asarray(w, "f4"), (T,))); i = np.zeros(4096, "i4"); a = i.copy(); q = np.zeros(4096, "f4")
        n = lib.ear_steer(s.e, fp(on), fp(off), T, fp(w), fp(bias) if bias is not None else None, how, fp(i), fp(a), fp(q), 4096); assert n >= 0
        b = C.create_string_buffer(65536); lib.ear_text(s.m, fp(i), n, b, 65536); return b.value.decode("utf-8", "replace").strip(), i[:n].copy(), a[:n].copy(), q[:n].copy()
