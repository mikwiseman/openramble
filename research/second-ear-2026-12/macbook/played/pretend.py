# /// script
# requires-python = ">=3.11"
# dependencies = ["numpy", "scipy"]
# ///
"""Makes what the app would hear of the first person, without anybody's voice: the tone at its place, hiss that swells like syllables in place of the
words, and a noise that repeats itself every ten seconds. For a walk with THREE_PRETEND_SOUND. It says that the app and session.py work, nothing about words.

  uv run pretend.py plan.json OUT.wav
"""
import json, sys

import numpy as np
from scipy.io import wavfile
from scipy.signal import chirp

SR = 48_000


def main():
    P, rng = json.load(open(sys.argv[1])), np.random.default_rng(1224)
    out, begin, person = np.zeros(round((P["setup"] + P["block"]) * SR)), P["setup"], P["blocks"][0]

    def add(at, sound):
        i = round(at * SR)
        out[i : i + len(sound)] += sound

    def words(seconds):
        n = round(seconds * SR)
        swell = np.interp(np.arange(n) / SR, np.arange(0, seconds + 0.2, 0.1), rng.uniform(0, 1, len(np.arange(0, seconds + 0.2, 0.1))) ** 2)
        return rng.normal(0, 0.1, n) * swell

    t = np.arange(SR // 2) / SR
    add(begin + P["mark"], 0.2 * chirp(t, 700, 0.5, 4500, method="logarithmic") * np.hanning(len(t)) ** 0.25)
    add(5, words(50))  # while the loudness is set
    add(begin + P["sample"], words(person["sample"]))
    for k, sentence in enumerate(person["sentences"]):
        twice = words(sentence["seconds"])
        for again in (0, 1): add(begin + P["firstSlot"] + (2 * k + again) * P["slot"] + P["speech"], twice)
    noise = np.resize(rng.normal(0, 0.02, round(P["slot"] * SR)), len(out))
    noise[: 5 * SR] = 0
    noise[round((begin - 3) * SR) : round((begin + P["noiseOn"]) * SR)] = 0  # quiet around the tone and the voice sample
    noise[round((begin + P["block"] - 3) * SR) :] = 0
    wavfile.write(sys.argv[2], SR, (out + noise).astype(np.float32))


if __name__ == "__main__":
    main()
