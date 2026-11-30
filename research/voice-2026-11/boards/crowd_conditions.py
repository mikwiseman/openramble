#!/usr/bin/env python3
"""Build the crowd board: the 200 frozen FLEURS clips with other people talking.

The noise board (noise_conditions.py) has pink noise and one other voice. A person
dictating in a cafe or an open office has several people talking farther away, often
in another language, and sometimes holds the key while saying nothing. This script
makes those cases from the frozen 200 clips, so the words and references stay the
same and only the background changes:

    far1_5                  one far talker of the same language, 5 dB under the speaker
    cross5                  one near talker of the other language, 5 dB under
    babble4_10, _5, _0      four far talkers, two of each language, 10, 5 and 0 dB under
    babble8_5               eight far talkers, 5 dB under
    only_far1               the background of far1_5 alone: the speaker says nothing
    only_babble4            the background of babble4_5 alone
    after15, after10        one far talker 15 or 10 dB under, who keeps talking for 5 s after
                            the speaker has finished
    before15                the same talker 15 dB under, who talks for 4 s before the speaker starts

A far talker is another FLEURS clip through a simulated room with a weak direct path.
Background talkers come from the FLEURS clips outside the frozen 200, so no background
sentence is a test sentence. Every row keeps the background's own texts, so the scorer
can count background words that reached the output. Everything is generated from a
fixed seed. The rooms are simulated, so the numbers show where a model weakens and
are not a claim about real rooms.

    python3 boards/crowd_conditions.py [--late-only]
--late-only makes only after15, after10 and before15 and adds them to the inputs file.
Output: ~/.openramble/voice/boards/crowd/{<condition>/*.wav, inputs.json}
"""
from __future__ import annotations

import json
import sys
from pathlib import Path

import numpy as np

from noise_conditions import RATE, read, rms, write

SOURCE = Path.home() / ".openramble/voice/scorecard-root/scorecard-inputs.json"
ROOT = Path.home() / ".openramble/voice/boards/crowd"
SEED = 20261130
OTHER = {"en": "ru", "ru": "en"}


def far(speech: np.ndarray, rng: np.random.Generator) -> np.ndarray:
    """A talker across the room: a 0.4 to 0.8 s decay and a direct path at a third of its near level."""
    length = int(rng.uniform(0.4, 0.8) * RATE)
    envelope = 10.0 ** (-3.0 * np.arange(length) / length)  # 60 dB down at the end
    response = rng.standard_normal(length) * envelope * 0.25
    response[0] = 0.3
    return np.convolve(speech, response)[: len(speech)]


def fitted(clip: np.ndarray, n: int, rng: np.random.Generator) -> np.ndarray:
    """`clip` looped from a random point to n samples, so a talker never starts with the speaker."""
    start = int(rng.integers(0, len(clip)))
    return np.resize(np.roll(clip, -start), n)


def under(speech: np.ndarray, background: np.ndarray, db_below: float) -> np.ndarray:
    """The background scaled to sit `db_below` dB under the speech."""
    return background * (rms(speech) / rms(background) / (10.0 ** (db_below / 20.0)))


def mixed(speech: np.ndarray, background: np.ndarray) -> tuple[np.ndarray, float]:
    """speech plus background, and the factor that kept the sum from clipping."""
    total = speech + background
    peak = float(np.max(np.abs(total)))
    scale = 0.95 / peak if peak > 0.95 else 1.0
    return total * scale, scale


def main() -> None:
    inputs = json.loads(SOURCE.read_text())
    frozen = inputs["fleurs"]
    frozen_ids = {clip["id"] for clip in frozen}
    frozen_texts = {clip["reference"] for clip in frozen}
    pool: dict[str, list[dict]] = {"en": [], "ru": []}
    for clip in inputs["fleurs_full"]:
        if clip["id"] not in frozen_ids and clip["reference"] not in frozen_texts:
            pool[clip["language"]].append(clip)
    rng = np.random.default_rng(SEED)
    out: dict[str, list[dict]] = {}

    def talkers(language_counts: dict[str, int], n: int, distant: bool, rng=rng) -> tuple[np.ndarray, list[dict]]:
        total = np.zeros(n)
        texts = []
        for language, count in language_counts.items():
            for index in rng.choice(len(pool[language]), size=count, replace=False):
                clip = pool[language][int(index)]
                voice = fitted(read(clip["path"]), n, rng)
                voice = far(voice, rng) if distant else voice
                total += voice / rms(voice) * 10.0 ** (rng.uniform(-3.0, 3.0) / 20.0)
                texts.append({"language": clip["language"], "text": clip["reference"]})
        return total, texts

    def add(condition: str, clip: dict, samples: np.ndarray, background: list[dict], reference: str) -> None:
        path = ROOT / condition / f"{clip['id']}.wav"
        write(path, samples)
        out.setdefault(condition, []).append(
            {"id": f"{condition}-{clip['id']}", "language": clip["language"], "path": str(path),
             "reference": reference, "background": background, "seconds": len(samples) / RATE})

    late_only = "--late-only" in sys.argv
    if late_only:
        out.update(json.loads((ROOT / "inputs.json").read_text()))
        for name in ("after15", "after10", "before15"):
            out.pop(name, None)
    for clip in ([] if late_only else frozen):
        speech = read(clip["path"])
        n, language = len(speech), clip["language"]

        one, one_texts = talkers({language: 1}, n, distant=True)
        audio, scale = mixed(speech, under(speech, one, 5))
        add("far1_5", clip, audio, one_texts, clip["reference"])
        add("only_far1", clip, under(speech, one, 5) * scale, one_texts, "")

        near, near_texts = talkers({OTHER[language]: 1}, n, distant=False)
        add("cross5", clip, mixed(speech, under(speech, near, 5))[0], near_texts, clip["reference"])

        four, four_texts = talkers({"en": 2, "ru": 2}, n, distant=True)
        for db in (10, 5, 0):
            audio, scale = mixed(speech, under(speech, four, db))
            add(f"babble4_{db}", clip, audio, four_texts, clip["reference"])
            if db == 5:
                add("only_babble4", clip, under(speech, four, db) * scale, four_texts, "")

        eight, eight_texts = talkers({"en": 4, "ru": 4}, n, distant=True)
        add("babble8_5", clip, mixed(speech, under(speech, eight, 5))[0], eight_texts, clip["reference"])

    # A talker who goes on when the speaker is silent. A generator of its own, so the clips above
    # stay exactly as they were first made.
    late = np.random.default_rng(SEED + 1)
    for clip in frozen:
        speech = read(clip["path"])
        language = clip["language"]
        gap, tail, lead = int(0.5 * RATE), int(5 * RATE), int(4 * RATE)
        after = np.concatenate([speech, np.zeros(gap + tail)])
        other, texts = talkers({language: 1}, len(after), distant=True, rng=late)
        for db in (15, 10):
            add(f"after{db}", clip, mixed(after, under(speech, other, db))[0], texts, clip["reference"])
        before = np.concatenate([np.zeros(lead + gap), speech])
        other, texts = talkers({language: 1}, len(before), distant=True, rng=late)
        add("before15", clip, mixed(before, under(speech, other, 15))[0], texts, clip["reference"])

    ROOT.mkdir(parents=True, exist_ok=True)
    (ROOT / "inputs.json").write_text(json.dumps(out, ensure_ascii=False, indent=1) + "\n")
    print({condition: len(rows) for condition, rows in out.items()})
    print(f"wrote {ROOT / 'inputs.json'}")


if __name__ == "__main__":
    main()
