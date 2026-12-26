# /// script
# requires-python = ">=3.11"
# dependencies = ["numpy", "scipy", "soundfile", "pyarrow", "jiwer", "whisper-normalizer"]
# ///
"""Makes the two sounds of the test in which nobody reads: voices.wav for the phone in front of the Mac, noise.wav for the one across the room, and plan.json.

  uv run make.py OUT --english test-clean.parquet --russian ruls-test.parquet --others ruls-train.parquet \
      --engine libore.dylib --model voice.gguf --speaker weight.bin

English: LibriSpeech test-clean (CC BY 4.0). Russian: Russian LibriSpeech (public domain). Every sentence is played twice, and the noise repeats itself
every ten seconds, so both ways of listening hear the very same sound, whenever the two phones were started.
"""
import argparse, collections, io, json, re, sys
from pathlib import Path

import numpy as np
import pyarrow.parquet as pq
import soundfile as sf
from scipy.signal import chirp, resample_poly

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
from count import Ear, level, wrong

SR, OUT_RATE = 16_000, 48_000
SETUP = 63.0  # seconds before the first person
SLOT, SLOTS = 10.0, 8  # four sentences, each twice
MARK, SAMPLE, SAMPLE_MOST = 1.0, 4.0, 15.0
NOISE_ON, FIRST_SLOT, NOISE_OFF, BLOCK = 22.0, 27.0, 112.0, 115.0
SPEECH, SPEECH_LEAST, SPEECH_MOST = 2.0, 4.5, 7.2  # where the words begin in a slot, and how long they last
NOISE_STEPS = (0, 3, -3)  # dB, from person to person
NOISE_FOR = {"en": 2, "ru": -2}  # Voice 5.1 hears Russian worse in noise, and both languages should have mistakes to win back
PEOPLE = 6  # of each language


def rms(x):
    return float(np.sqrt(np.mean(np.square(x)) + 1e-20))


def spoken(x):
    """Loudness of the louder moments, so that pauses don't count."""
    e = np.array([rms(x[i : i + 800]) for i in range(0, len(x) - 800, 800)])
    return float(np.sqrt(np.mean(e[e > e.max() / 6] ** 2)))


def mark():
    """What the app listens for at the start of every person."""
    t = np.arange(int(0.5 * SR)) / SR
    return (chirp(t, 700, 0.5, 4500, method="logarithmic") * np.hanning(len(t)) ** 0.25).astype(np.float32)


def clip(row):
    x, rate = sf.read(io.BytesIO(row["audio"]["bytes"]), dtype="float32")
    assert rate == SR
    return x


def english(path):
    by = collections.defaultdict(list)
    for r in pq.read_table(path).to_pylist(): by["en-" + str(r["speaker_id"])].append((r["text"].capitalize(), r))
    return by


def russian(path):
    by = collections.defaultdict(list)
    for r in pq.read_table(path).to_pylist(): by["ru-" + r["audio_filepath"].split("/")[-3]].append((r["text_no_preprocessing"].strip(), r))
    return by


def person(ear, name, rows, rng):
    """A voice sample, and four sentences that Voice 5.1 writes without a mistake in quiet: what goes wrong later is the noise."""
    rows = [rows[i] for i in rng.permutation(len(rows))]
    sample, used = np.zeros(0, np.float32), 0
    while len(sample) < 12.5 * SR and used < len(rows):
        x = clip(rows[used][1])
        used += 1
        if len(sample) + len(x) <= SAMPLE_MOST * SR: sample = np.concatenate([sample, x / spoken(x) * 0.1])
    owner, good = ear.voice(level(sample)), []
    for text, row in rows[used:]:
        x = clip(row)
        if not SPEECH_LEAST <= len(x) / SR <= SPEECH_MOST or re.search(r"\d", text): continue
        if ear.voice(level(x)) @ owner < 0.5 or wrong(text, ear.text(level(x), owner), name[:2])[0]: continue
        good.append((text, x / spoken(x) * 0.1))
        if len(good) == SLOTS // 2: break
    return sample, good


def crowd(others, rng):
    """Ten seconds of a cafe that begin where they end: one talker near by, nine further off, a low hum."""
    n, out = int(SLOT * SR), 0
    for k in range(10):
        rows = others[rng.permutation(len(others))[0]]
        x = np.concatenate([clip(rows[i][1]) for i in rng.permutation(len(rows))[:6]])
        x = np.resize(x, 2 * n)[n // 3 : n // 3 + n]
        room = rng.normal(0, 1, int(0.6 * SR)) * 10 ** (-3 * np.arange(int(0.6 * SR)) / (0.6 * SR))
        room = room / np.linalg.norm(room) * (0.4 if k == 0 else 1.5)
        room[0] += 1
        far = np.fft.irfft(np.fft.rfft(x) * np.fft.rfft(room, n), n)  # goes round, so the end runs into the beginning
        out = out + far / rms(far) * (1 if k == 0 else 10 ** (rng.uniform(-9, -3) / 20))
    hum = np.fft.irfft(np.fft.rfft(rng.normal(0, 1, n)) / np.maximum(np.fft.rfftfreq(n, 1 / SR), 80), n)
    out = out + hum / rms(hum) * 0.4
    return (out / rms(out) * 0.1).astype(np.float32)


def main():
    p = argparse.ArgumentParser()
    p.add_argument("out", type=Path)
    for name in ("english", "russian", "others", "engine", "model", "speaker"): p.add_argument("--" + name, required=True)
    a = p.parse_args()
    a.out.mkdir(parents=True, exist_ok=True)
    rng, ear = np.random.default_rng(1224), Ear(a.engine, a.model, a.speaker)
    talkers = {"en": english(a.english), "ru": russian(a.russian)}
    people, spare = [], [rows for rows in russian(a.others).values()]
    for language, by in talkers.items():
        chosen = []
        for name in rng.permutation(sorted(by)):
            if len(chosen) < PEOPLE:
                sample, good = person(ear, name, by[name], rng)
                if len(good) == SLOTS // 2:
                    chosen.append((str(name), language, sample, good))
                    print(name, f"sample {len(sample) / SR:.1f} s,", ", ".join(f"{len(x) / SR:.1f}" for _, x in good))
                    continue
            spare.append(by[name])
        assert len(chosen) == PEOPLE, language
        people.append(chosen)
    people = [q for pair in zip(*people) for q in pair]
    total = int((SETUP + BLOCK * len(people) + 3) * SR)
    voices, noise, blocks = np.zeros(total, np.float32), np.zeros(total, np.float32), []

    def put(track, x, at):
        i = int(round(at * SR))
        track[i : i + len(x)] += x[: len(track) - i]

    def fill(loop, start, end, gain):
        i, j, fade = int(start * SR), int(end * SR), SR // 2
        x = np.resize(loop, j - i) * 10 ** (gain / 20)
        x[:fade] *= np.linspace(0, 1, fade)
        x[-fade:] *= np.linspace(1, 0, fade)
        noise[i:j] += x

    # Setting the loudness: the noise goes on, the voice comes and goes.
    fill(crowd(spare, rng), 0, 57, 0)
    for k, at in enumerate((5, 25, 45)): put(voices, people[k][2][: 10 * SR], at)
    for b, (name, language, sample, good) in enumerate(people):
        start = SETUP + b * BLOCK
        put(voices, mark() * 0.35, start + MARK)
        put(voices, sample, start + SAMPLE)
        gain = NOISE_STEPS[b // 2 % len(NOISE_STEPS)] + NOISE_FOR[language]
        fill(crowd(spare, rng), start + NOISE_ON, start + NOISE_OFF, gain)
        for k in range(SLOTS): put(voices, good[k // 2][1], start + FIRST_SLOT + k * SLOT + SPEECH)
        blocks.append({"who": name, "language": language, "noise": gain, "sample": len(sample) / SR,
                       "sentences": [{"id": f"{b + 1:02d}{'abcd'[k]}", "text": t, "seconds": round(len(x) / SR, 2)} for k, (t, x) in enumerate(good)]})
    for name, x in (("voices", voices), ("noise", noise)):
        x = np.tanh(x * 1.6) / 1.6 * 1.5  # a phone is quiet, so as loud as goes without breaking
        assert np.abs(x).max() < 1, name
        sf.write(a.out / f"{name}.wav", resample_poly(x, OUT_RATE // SR, 1).astype(np.float32), OUT_RATE, subtype="PCM_16")
    sf.write(a.out / "mark.wav", mark(), SR)
    plan = {"setup": SETUP, "block": BLOCK, "mark": MARK, "sample": SAMPLE, "sampleMost": SAMPLE_MOST, "noiseOn": NOISE_ON, "firstSlot": FIRST_SLOT, "slot": SLOT,
            "slots": SLOTS, "speech": SPEECH, "blocks": blocks}
    (a.out / "plan.json").write_text(json.dumps(plan, ensure_ascii=False, indent=1))
    print(f"{total / SR / 60:.1f} minutes, {sum(len(b['sentences']) for b in blocks)} sentences, {len(blocks)} people")


if __name__ == "__main__":
    main()
