#!/usr/bin/env python3
"""Makes the public clips that teach.py holds the encoder on: other people, plain and with Voice Lock on.

    crowd.py OUT MINUTES VOICES SPEAKER [--noise DIR] [--seed N]

VOICES      WAV files of people who speak alone, PERSON-*.wav, two or more a person; as WAV files of teach.py
SPEAKER     weight.bin of the model that knows voices, which the app has in wespeaker_v2.mlmodelc/weights
--noise     WAV files of places without speech that can be understood; half of all clips then get one of them, 5 to 20 dB under the voices
OUT         WAV files, and beside each clip with the lock on an .npz of the same name: voice (256 numbers, from another recording of the person the lock listens
            to), curve (4 numbers for every 80 ms) and empty (whether that person says nothing, so that nothing may be written)

Voice and curve come from the engine itself, which a C compiler makes into a library first; teach.py needs neither. So a pack can be made once for everybody.
"""
import argparse
import ctypes
import os
import random
import subprocess
import tempfile
import wave
from collections import Counter, defaultdict
from pathlib import Path

import numpy as np

from model import sound

ENGINE = Path(__file__).resolve().parents[3] / "engine"
SHARES = {"plain": 5, "owner": 2, "over": 2, "strangers": 1}      # of 10 clips: lock off; the owner alone, the owner over one or two others, others alone


class Ear:
    """ore_speaker.h: whose voice it is, and how much every 80 ms sound like it."""

    def __init__(self, weights, engine=ENGINE):
        with tempfile.TemporaryDirectory() as d:
            made = f"{d}/libore"
            subprocess.run(["cc", "-std=gnu11", "-O2", "-w", "-shared", "-fPIC", "-DORE_NO_METAL", f"-I{engine}/include", "-o", made, *map(str, sorted(engine.glob("src/*.c"))),
                            "-lm", "-lpthread"], check=True)
            self.ore = ctypes.CDLL(made)
        self.ore.ore_speaker_open.restype = ctypes.c_void_p
        why = ctypes.c_char_p()
        self.it = ctypes.c_void_p(self.ore.ore_speaker_open(os.fsencode(weights), 0, ctypes.byref(why)))
        if not self.it:
            raise SystemExit(f"{weights}: {(why.value or b'').decode()}")

    def voice(self, pcm):
        out, pcm = np.zeros(256, "f4"), np.ascontiguousarray(pcm, "f4")
        if self.ore.ore_speaker_embed(self.it, floats(pcm), len(pcm), 0, floats(out)):
            raise SystemExit("no voice can be read from this recording")
        return out / np.linalg.norm(out)

    def curve(self, pcm, voice):
        pcm, n = np.ascontiguousarray(pcm, "f4"), ctypes.c_int()
        out = np.zeros((len(pcm) // 1280 + 16, 4), "f4")
        if self.ore.ore_speaker_build_fddt(self.it, floats(pcm), len(pcm), floats(voice), floats(out), len(out), ctypes.byref(n)):
            raise SystemExit("this clip cannot be compared with a voice")
        return out[:n.value]


def floats(x):
    return x.ctypes.data_as(ctypes.POINTER(ctypes.c_float))


def loud(x):
    return float(np.sqrt((x ** 2).mean())) + 1e-9


def under(x, y, db, rng):
    """y from a place chosen by chance, as long as x and db quieter."""
    y = np.roll(np.resize(y, max(len(x), len(y))), -rng.randrange(len(y)))[:len(x)]
    return y * loud(x) / loud(y) * 10 ** (-db / 20)


def clips(people, places, seconds, rng):
    """(kind, sound, another recording of the owner, or None with the lock off) until there is enough. people: {name: [sounds]}"""
    made, kinds = 0, []
    while made < seconds:
        kinds = kinds or rng.sample(list(SHARES), sum(SHARES.values()), counts=SHARES.values())
        kind = kinds.pop()
        owner, *others = rng.sample(sorted(people), rng.randint(2, 3))
        x, known = rng.sample(people[owner], 2)
        others = [rng.choice(people[o]) for o in others]
        if kind == "strangers":
            x = others.pop()
        if kind in ("over", "strangers"):
            x = sum((under(x, o, rng.uniform(3, 15), rng) for o in others), x)
        if places and rng.random() < .5:
            x = x + under(x, rng.choice(places), rng.uniform(5, 20), rng)
        yield kind, x * min(1, .99 / np.abs(x).max()), None if kind == "plain" else known
        made += len(x) / 16000


def main():
    a = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    a.add_argument("out", type=Path)
    a.add_argument("minutes", type=float)
    a.add_argument("voices", type=Path)
    a.add_argument("speaker", type=Path)
    a.add_argument("--noise", type=Path)
    a.add_argument("--seed", type=int, default=1)
    a = a.parse_args()
    people, ear, count = defaultdict(list), Ear(a.speaker), Counter()
    for f in sorted(a.voices.glob("*.wav")):
        if len(x := sound(f)) <= 30 * 16000:
            people[f.name.split("-")[0]].append(x)
    people = {k: v for k, v in people.items() if len(v) > 1}
    if len(people) < 3:
        raise SystemExit("at least three people with two recordings each are needed")
    places = [sound(f) for f in sorted(a.noise.glob("*.wav"))] if a.noise else []
    a.out.mkdir(parents=True)
    for i, (kind, x, known) in enumerate(clips(people, places, 60 * a.minutes, random.Random(a.seed))):
        x = (x * 32767).round().astype("<i2")
        with wave.open(str(a.out / f"{i:04}-{kind}.wav"), "wb") as w:
            w.setparams((1, 2, 16000, 0, "NONE", None))
            w.writeframes(x.tobytes())
        if known is not None:
            voice = ear.voice(known)
            np.savez(a.out / f"{i:04}-{kind}.npz", voice=voice, curve=ear.curve(x / 32768, voice), empty=kind == "strangers")
        count[kind] += 1
    print(*(f"{n} {kind}" for kind, n in count.items()), sep=", ")


if __name__ == "__main__":
    main()
