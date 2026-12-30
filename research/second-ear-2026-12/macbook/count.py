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
    "same": "Apple's path with its cleaning off, heard at the same moment as the three",
}
# Which way is held against which. The first is what every way has to beat; the others say if the simpler way is enough.
AGAINST = [("three+lock", "one"), ("three+lock", "apple"), ("one", "apple"), ("one", "same")]


def heard(ear, net, owner, today, three, apple=None, bypassed=False):
    """Every way's text for one sentence. today, three: [channels, samples] or None. bypassed: Apple's cleaning was off."""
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
    if apple is not None: out["same" if bypassed else "apple"] = say(apple[0])
    return out


def loudness(x, speech):
    """dB between 200 and 4000 Hz, where words live: of the speech in a take (its louder moments), or of all of it."""
    X = np.abs(spectrum(x)[int(200 * N / SR) : int(4000 * N / SR)]) ** 2
    e = X.sum(0)
    if speech: e = e[e > np.percentile(e, 95) / 30]
    return 10 * np.log10(e.mean() + 1e-20)


def over(x):
    """How far the voice stands over the room, in dB. The first 0.8 seconds of a take are the room alone."""
    return loudness(x, True) - loudness(x[: int(0.8 * SR)], False)


def without_quiet(session, by):
    """Leaves out the sentences in which the noise was off in one of the two readings: the room before the first word lies more than 10 dB under
    the room heard alone that way. Says which."""
    room = {w: loudness(read(session / f"room-{w}.wav")[0], False) for w in ("today", "three")}
    under = {i: {w: room[w] - loudness(read(session / r["file"])[0][: int(0.8 * SR)], False) for w, r in two.items()} for i, two in by.items()}
    out = {i: u for i, u in under.items() if max(u.values()) > 10}
    print(f"noise on in both readings: {len(by) - len(out)} of {len(by)} sentences" + "".join(f"; {i} left out ({', '.join(f'{w} {-v:+.0f} dB' for w, v in u.items())})" for i, u in out.items()))
    return {i: two for i, two in by.items() if i not in out}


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
    p.add_argument("--hearings", type=int, default=1, help="hear every take so many times, each time 10 ms later: one hearing is partly luck")
    a = p.parse_args()
    S = json.loads((a.session / "session.json").read_text())
    ear = Ear(a.engine, a.model, a.speaker)
    # In a session played from phones every person has their own voice sample.
    samples = {f: level(read(a.session / f)[0]) for f in {r.get("sample", S["sample"]) for r in S["rows"]}}
    voices = {f: (ear.voice(x[: 20 * SR]), Net(a.net, x) if a.net else None) for f, x in samples.items()}
    by, started = {}, time.time()
    for r in S["rows"]:
        if r.get("kind", "aloud") == "aloud": by.setdefault(r["id"], {})[r["way"]] = r
    by = {i: two for i, two in by.items() if len(two) == 2}
    if S.get("version", 1) == 2: by = without_quiet(a.session, by)
    # Each sentence was read twice, and people read the second time quieter and faster. Which way came first is part of the result.
    first = {i: min(two, key=lambda w: S["rows"].index(two[w])) for i, two in by.items()}
    takes = {w: [read(a.session / two[w]["file"])[0] for two in by.values()] for w in ("today", "three")}
    stood = {w: float(np.median([over(x) for x in takes[w]])) for w in takes}
    print("voice over room", ", ".join(f"{w} {v:.1f} dB" for w, v in stood.items()))
    voice = {w: float(np.median([loudness(x, True) for x in takes[w]])) for w in takes}
    # Version 1 heard the room alone once, version 2 before and after the reading.
    rooms = {w: [read(f) for f in (a.session / f"room-{w}.wav", a.session / f"room2-{w}.wav") if f.exists()] for w in takes}
    aim = dict.fromkeys(takes, None)
    if a.under is not None: aim = {w: voice[w] - a.under for w in takes}
    gains = {w: [aim[w] - loudness(x[0], False) for x in rooms[w]] if aim[w] is not None else [] for w in takes}
    more = any(gains.values())
    if more: print("room added", "; ".join(f"{w} {', '.join(f'{g:+.1f}' for g in gains[w]) or 'none'} dB" for w in takes))
    rows = []
    for i, two in sorted(by.items()):
        r, sounds = two["today"], {w: read(a.session / two[w]["file"]) for w in takes}
        owner, net = voices[r.get("sample", S["sample"])]
        apple = read(a.session / two["three"]["apple"]) if two["three"].get("apple") and not more else None
        for turn in range(a.times if more else a.hearings):
            cut = 0 if more else turn * SR // 100
            now = {w: louder(sounds[w], rooms[w][turn % len(rooms[w])], gains[w][turn % len(rooms[w])], [int(i), turn]) if gains[w] else sounds[w] for w in takes}
            texts = heard(ear, net, owner, now["today"][:, cut:], now["three"][:, cut:], None if apple is None else apple[:, cut:], two["three"].get("bypassed", False))
            rows.append({"id": i, "who": r.get("who", i), "language": r["language"], "ways": {w: {**t, "wrong": wrong(r["text"], t["text"], r["language"])} for w, t in texts.items()}})
    name = f"texts-under-{a.under:g}.json" if a.under is not None else "texts.json"
    (a.session / name).write_text(json.dumps(rows, ensure_ascii=False, indent=1))
    print(f"{len(by)} sentences, {time.time() - started:.0f} s")
    for language in (None, "en", "ru"):
        some = [r for r in rows if language in (None, r["language"])]
        if not some: continue
        print(f"\n{language or 'both languages'}")
        for way, name in WAYS.items():
            if way == "today": print(f"  {share(some, way)}  {name}")
            elif any(way in r["ways"] for r in some): print(f"  {share(some, way)}  {name}: {against(some, way, 'today')}")
        for way, base in AGAINST:
            if not any({way, base} <= r["ways"].keys() for r in some): continue
            print(f"      {way} against {base}: {against(some, way, base)}")
        for way in WAYS:
            if way == "today" or not any(way in r["ways"] for r in some): continue
            halves = [[r for r in some if first[r["id"]] == w and way in r["ways"]] for w in ("today", "three")]
            print(f"      {way}, by order: " + "; ".join(f"{name} read first: {against(h, way, 'today')}" for name, h in zip(("today's sound", "the three"), halves) if h))


def share(rows, way):
    """Wrong words of a way, over the sentences it has."""
    counts = np.array([r["ways"][way]["wrong"] for r in rows if way in r["ways"]]).sum(0)
    return f"{100 * counts[0] / counts[1]:5.1f} wrong of 100 ({counts[0]} of {counts[1]} words)"


def against(rows, way, base):
    """One way held against another, only over the sentences both have, with the range that chance leaves: sentences drawn again, or people, if there are several."""
    rows = [r for r in rows if {way, base} <= r["ways"].keys()]
    names = sorted({r["id"] for r in rows})
    before, after = (np.array([sum(r["ways"][w]["wrong"][0] for r in rows if r["id"] == i) for i in names]) for w in (base, way))
    text = f"{after.sum()} against {before.sum()} in {len(names)} sentences"
    if before.sum():
        who = [next(r.get("who", i) for r in rows if r["id"] == i) for i in names]
        groups = np.array([[name == w for name in who] for w in sorted(set(who))], int)
        draws = np.random.default_rng(0).integers(0, len(groups), (4000, len(groups)))
        b, c = (groups @ before)[draws].sum(1), (groups @ after)[draws].sum(1)
        change = 100 * (c[b > 0] / b[b > 0] - 1)
        text += f", {100 * (after.sum() / before.sum() - 1):+.0f}% ({np.percentile(change, 2.5):+.0f} to {np.percentile(change, 97.5):+.0f})"
    return f"{text}, better in {(after < before).sum()}, worse in {(after > before).sum()}"


if __name__ == "__main__":
    main()
