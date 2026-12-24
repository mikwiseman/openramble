# /// script
# requires-python = ">=3.11"
# dependencies = ["numpy", "scipy", "onnxruntime", "jiwer", "whisper-normalizer"]
# ///
"""Counts the wrong words of one session of the test app. RULE.md says what decides; it was written first.

  uv run count.py SESSION_FOLDER --engine libore.dylib --model voice.gguf --speaker weight.bin --net wesep.onnx

Runs on the Mac the sentences were read on. Texts go into SESSION_FOLDER/texts.json and stay there; only counts are printed.
"""
import argparse, ctypes as C, json, os, re, sys, time
from math import gcd
from pathlib import Path

import numpy as np
from scipy.io import wavfile
from scipy.signal import istft, resample_poly, stft

SR, N, H = 16_000, 2048, 512

# ---- sound ----


def read(path):
    """[channels, samples] at 16 kHz."""
    rate, x = wavfile.read(path)
    x = np.atleast_2d(x.T).astype(np.float64)
    g = gcd(rate, SR)
    return resample_poly(x, SR // g, rate // g, axis=1).astype(np.float32)


def rms(x):
    return float(np.sqrt(np.mean(np.square(x)) + 1e-20))


def level(x, to=0.05):
    y = x * (to / rms(x))
    top = np.max(np.abs(y))
    return (y / top * 0.99 if top > 0.99 else y).astype(np.float32)


def spectrum(x):
    return stft(x, window="hann", nperseg=N, noverlap=N - H, boundary="zeros", padded=True)[2]


def sound(X, length):
    y = istft(X, window="hann", nperseg=N, noverlap=N - H)[1]
    return np.pad(y, (0, max(0, length - len(y))))[:length].astype(np.float32)


def turned(M):
    return np.conj(np.swapaxes(M, -1, -2))


def covariance(Z, w):
    return (Z * w[:, None]) @ turned(Z) / (w.sum(1)[:, None, None] + 1e-9)


def directions(Z, M, rounds=15):
    """Who is where: two sources told apart by direction alone (complex angular central Gaussians), started from the marks M [2, pitch, time]."""
    F, K, T = Z.shape
    U = Z / (np.linalg.norm(Z, axis=1, keepdims=True) + 1e-12)
    G = np.clip(M, 1e-3, 1)
    G = G / G.sum(0)
    q = [np.ones((F, T))] * 2
    for _ in range(rounds):
        scores = []
        for k in range(2):
            B = K * ((U * (G[k] / q[k])[:, None]) @ turned(U)) / G[k].sum(1)[:, None, None] + 1e-6 * np.eye(K)
            q[k] = np.maximum(np.sum(np.real(U.conj() * (np.linalg.inv(B) @ U)), 1), 1e-9)
            share = 0.5 * G[k].mean(0)[None] + 0.5 * G[k].mean(1)[:, None]
            scores.append(np.log(share + 1e-9) - np.real(np.linalg.slogdet(B)[1])[:, None] - K * np.log(q[k]))
        A = np.array(scores)
        G = np.exp(A - A.max(0))
        G /= G.sum(0)
    return G


def joined(sounds, marks):
    """Adds the microphones so that the room cancels and the owner stays. marks: the owner's share in each moment and pitch."""
    Z = np.stack([spectrum(x) for x in sounds], 1)
    G = directions(Z, np.stack([marks, 1 - marks]))
    owner, room = covariance(Z, G[0] * marks), covariance(Z, G[1] * (1 - marks))
    K = Z.shape[1]
    size = np.real(np.trace(room, axis1=1, axis2=2))[:, None, None] / K
    P = np.linalg.solve(room + 1e-3 * size * np.eye(K) + 1e-14 * np.eye(K), owner)
    W = P[:, :, 0] / (np.real(np.trace(P, axis1=1, axis2=2))[:, None] + 1e-12)
    return sound(np.einsum("fc,fct->ft", W.conj(), Z), sounds.shape[1])


class Net:
    """The network that knows the owner's voice (WeSep). For tests only: its weights have no confirmed licence."""

    def __init__(self, path, voice):
        import onnxruntime
        self.session, self.voice = onnxruntime.InferenceSession(path, providers=["CPUExecutionProvider"]), voice[None, : 10 * SR]

    def __call__(self, x):
        y = self.session.run(None, {"mixture": level(x)[None], "reference": self.voice})[0][0]
        return y * (rms(x) / rms(level(x)))


def net_marks(x, cleaned):
    X, O = spectrum(x), spectrum(cleaned)
    P = np.abs(O) ** 2
    return P / (P + np.abs(X - O) ** 2 + 1e-12)


def lock_marks(rows, frames, pitches):
    """The owner's share told by Voice Lock alone, one number for 80 ms: no network from outside."""
    short, long, _, voiced = rows.T
    like = np.maximum(short, long)
    share = np.where(voiced > 0, 1 / (1 + np.exp(-(like - 0.35) / 0.08)), 0.02)
    at = np.arange(frames) * H / 1280 - 0.5
    return np.tile(np.interp(at, np.arange(len(share)), share), (pitches, 1))


# ---- Ramble's own engine ----


class Ear:
    def __init__(self, library, model, speaker, threads=4):
        self.L = L = C.CDLL(library)
        self.fp = fp = C.POINTER(C.c_float)
        for name, result, arguments in (
            ("ore_model_open", C.c_void_p, [C.c_char_p, C.POINTER(C.c_char_p)]),
            ("ore_session_open", C.c_void_p, [C.c_void_p, C.c_int]),
            ("ore_session_set_beam_width", None, [C.c_void_p, C.c_int]),
            ("ore_session_set_speaker_cond", C.c_int, [C.c_void_p, fp, fp, C.c_int]),
            ("ore_run", C.c_int, [C.c_void_p, fp, C.c_int]),
            ("ore_text", C.c_char_p, [C.c_void_p]),
            ("ore_speaker_open", C.c_void_p, [C.c_char_p, C.c_int, C.POINTER(C.c_char_p)]),
            ("ore_speaker_embed", C.c_int, [C.c_void_p, fp, C.c_int, C.c_int, fp]),
            ("ore_speaker_build_fddt", C.c_int, [C.c_void_p, fp, C.c_int, fp, fp, C.c_int, C.POINTER(C.c_int)]),
        ):
            f = getattr(L, name)
            f.restype, f.argtypes = result, arguments
        why = C.c_char_p()
        opened = L.ore_model_open(os.fsencode(model), C.byref(why))
        if not opened: sys.exit(f"The model does not open: {why.value}")
        self.session = L.ore_session_open(opened, threads)
        L.ore_session_set_beam_width(self.session, 1)
        self.speaker = L.ore_speaker_open(os.fsencode(speaker), threads, C.byref(why))
        if not self.speaker: sys.exit(f"The voice print does not open: {why.value}")

    def at(self, x): return x.ctypes.data_as(self.fp)

    def voice(self, x):
        x, out = np.ascontiguousarray(x, np.float32), np.zeros(256, np.float32)
        assert self.L.ore_speaker_embed(self.speaker, self.at(x), len(x), 0, self.at(out)) == 0
        return out

    def rows(self, x, owner):
        x, n, most = np.ascontiguousarray(x, np.float32), C.c_int(), len(x) // 1280 + 8
        out = np.zeros((most, 4), np.float32)
        assert self.L.ore_speaker_build_fddt(self.speaker, self.at(x), len(x), self.at(owner), self.at(out), most, C.byref(n)) == 0
        return out[: n.value].copy()

    def text(self, x, owner=None):
        x = np.ascontiguousarray(x, np.float32)
        if owner is None:
            self.L.ore_session_set_speaker_cond(self.session, None, None, 0)
        else:
            rows = self.rows(x, owner)
            assert self.L.ore_session_set_speaker_cond(self.session, self.at(owner), self.at(rows), len(rows)) == 0
        assert self.L.ore_run(self.session, self.at(x), len(x)) == 0
        return (self.L.ore_text(self.session) or b"").decode("utf-8", "replace")


# ---- counting ----


def words(text, language, english=[]):
    if language == "en":
        if not english:
            from whisper_normalizer.english import EnglishTextNormalizer
            english.append(EnglishTextNormalizer())
        return english[0](text)
    return re.sub(r"\s+", " ", re.sub(r"[^\w\s]", " ", text.lower().replace("ё", "е"))).strip()


def wrong(reference, text, language):
    import jiwer
    a, b = words(reference, language), words(text, language)
    if not b: return len(a.split()), len(a.split())
    o = jiwer.process_words(a, b)
    return o.substitutions + o.deletions + o.insertions, len(a.split())


def checked(new, base):
    """METHOD.md's stricter check: the new text counts only if the owner is at least as clear in the new sound, and if Voice Lock heard anybody at all."""
    return new if base["text"].strip() and new["text"].strip() and new["like"] >= base["like"] else base


WAYS = {
    "today": "today's sound",
    "today+net": "today's sound, owner's-voice network, with the check",
    "one": "one of the three microphones alone",
    "three": "three microphones joined with the network's marks, with the check",
    "three+lock": "three microphones joined with Voice Lock's marks, no network, with the check",
    "apple": "Apple's own voice processing",
}


def heard(ear, net, owner, today, three, apple=None):
    """Every way's text for one sentence. today, three: [channels, samples] or None."""
    def say(x):
        x = level(x)
        return {"text": ear.text(x, owner), "like": float(ear.voice(x) @ owner)}
    out = {}
    if today is not None:
        out["today"] = say(today[0])
        if net: out["today+net"] = checked(say(net(today[0])), out["today"])
    if three is not None:
        out["one"] = say(three[0])
        X = spectrum(three[0])
        out["three+lock"] = checked(say(joined(three, lock_marks(ear.rows(level(three[0]), owner), X.shape[1], X.shape[0]))), out["one"])
        if net: out["three"] = checked(say(joined(three, net_marks(three[0], net(three[0])))), out["one"])
    if apple is not None: out["apple"] = say(apple[0])
    return out


def loudness(x, speech):
    """dB between 200 and 4000 Hz, where words live: of the speech in a take (its louder moments), or of all of it."""
    X = np.abs(spectrum(x)[int(200 * N / SR) : int(4000 * N / SR)]) ** 2
    e = X.sum(0)
    if speech: e = e[e > np.percentile(e, 95) / 30]
    return 10 * np.log10(e.mean() + 1e-20)


def louder(x, room, gain, seed):
    """The same take with more of its own room: the room recorded alone by the same microphones, looped, from a random place."""
    if x is None or room is None: return x
    room = room - room.mean(1, keepdims=True)
    start = int(np.random.default_rng(seed).integers(room.shape[1]))
    fade = SR // 10
    ramp = np.linspace(0, 1, fade)
    loop = room[:, fade:].copy()
    loop[:, -fade:] = loop[:, -fade:] * np.sqrt(1 - ramp) + room[:, :fade] * np.sqrt(ramp)
    long = np.tile(loop, (1, x.shape[1] // loop.shape[1] + 2))[:, start : start + x.shape[1]]
    return (x + long * 10 ** (gain / 20)).astype(np.float32)


def main():
    p = argparse.ArgumentParser()
    p.add_argument("session", type=Path)
    for name in ("engine", "model", "speaker", "net"): p.add_argument("--" + name, required=name != "net")
    p.add_argument("--under", type=float, help="add the session's own room, this many dB under the voice, the same for both ways")
    p.add_argument("--times", type=int, default=1, help="with --under: how many different pieces of the room for each sentence")
    a = p.parse_args()
    S = json.loads((a.session / "session.json").read_text())
    ear = Ear(a.engine, a.model, a.speaker)
    sample = level(read(a.session / S["sample"])[0])
    owner, net = ear.voice(sample[: 20 * SR]), Net(a.net, sample) if a.net else None
    by, started = {}, time.time()
    for r in S["rows"]:
        if r.get("kind", "aloud") == "aloud": by.setdefault(r["id"], {})[r["way"]] = r
    if S.get("version", 1) > 1: WAYS["apple"] = "Apple's path with its cleaning off, heard at the same moment as the three"
    more, rooms, gains = a.under is not None, {}, {}
    if more:
        for w in ("today", "three"):
            rooms[w] = read(a.session / f"room-{w}.wav")
            voice = np.median([loudness(read(a.session / two[w]["file"])[0], True) for two in by.values() if w in two])
            gains[w] = voice - a.under - loudness(rooms[w][0], False)
        print("room made louder by", ", ".join(f"{w} {g:+.1f} dB" for w, g in gains.items()))
    rows = []
    for i, two in sorted(by.items()):
        if len(two) < 2: continue
        r, sounds = two["today"], {w: read(a.session / two[w]["file"]) for w in ("today", "three")}
        apple = read(a.session / two["three"]["apple"]) if two["three"].get("apple") and not more else None
        for turn in range(a.times if more else 1):
            texts = heard(ear, net, owner, *(louder(sounds[w], rooms.get(w), gains.get(w), [int(i), turn]) for w in ("today", "three")), apple)
            rows.append({"id": i, "language": r["language"], "ways": {w: {**t, "wrong": wrong(r["text"], t["text"], r["language"])} for w, t in texts.items()}})
    (a.session / (f"texts-under-{a.under:g}.json" if more else "texts.json")).write_text(json.dumps(rows, ensure_ascii=False, indent=1))
    print(f"voice {S['speechLevel']:.1f} dB, room {S['noiseLevel']:.1f} dB, {len(by)} sentences, {time.time() - started:.0f} s")
    rng = np.random.default_rng(0)
    for language in (None, "en", "ru"):
        some = [r for r in rows if language in (None, r["language"])]
        if not some: continue
        total = sum(r["ways"]["today"]["wrong"][1] for r in some)
        print(f"\n{language or 'both languages'}: {total} words")
        names = sorted({r["id"] for r in some})
        count = lambda way: np.array([sum(r["ways"][way]["wrong"][0] for r in some if r["id"] == i) for i in names])
        base = count("today")
        for way, name in WAYS.items():
            if way not in some[0]["ways"]: continue
            errors = count(way)
            span = ""
            if way != "today":
                span = f"  better in {(errors < base).sum()}, worse in {(errors > base).sum()}"
                draws = rng.integers(0, len(names), (4000, len(names)))
                before, after = base[draws].sum(1), errors[draws].sum(1)
                change = 100 * (after[before > 0] / before[before > 0] - 1)
                if base.sum(): span = f"  {100 * (errors.sum() / base.sum() - 1):+.0f}% ({np.percentile(change, 2.5):+.0f} to {np.percentile(change, 97.5):+.0f}),{span[1:]}"
            print(f"  {100 * errors.sum() / total:5.1f} wrong of 100 ({errors.sum()} words)  {name}{span}")


if __name__ == "__main__":
    main()
