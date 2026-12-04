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

    python3 boards/crowd_conditions.py --gate
The crowd gate: the same eleven conditions on the clips of the full FLEURS test whose sentence
is not among the frozen 200, which are 459 English and 570 Russian clips. The 200 clips above
are the test. They are measured next to every rival and carry the final claim. The gate decides
the trials, so a trial's limits are never tuned on the clips that report (EVAL.md, rule 4). No
sentence is in both: the 193 clips where another person reads a test sentence are left out.
FLEURS names no speaker, so the same person may still read in both. Every row carries its
`sentence`, the text the speaker read, and the margins are drawn by sentence. Its background
talkers come from the FLEURS validation split of the same two languages, 394 English and 356
Russian clips, which is in neither set and is never trained on (FLEURS train is). The split is
fetched at a pinned revision and its archives are checked by hash. The seed is a different one,
and the rooms are made the same way.
Output: ~/.openramble/voice/boards/crowd-gate/{<condition>/*.wav, inputs.json, pool/}
"""
from __future__ import annotations

import csv
import hashlib
import json
import shutil
import subprocess
import sys
import tarfile
from pathlib import Path

import numpy as np

from noise_conditions import RATE, read, rms, write

SOURCE = Path.home() / ".openramble/voice/scorecard-root/scorecard-inputs.json"
ROOT = Path.home() / ".openramble/voice/boards/crowd"
SEED = 20261130
OTHER = {"en": "ru", "ru": "en"}
GATE_ROOT = Path.home() / ".openramble/voice/boards/crowd-gate"
GATE_SEED = 20261201
FLEURS = "https://huggingface.co/datasets/google/fleurs/resolve/70bb2e84b976b7e960aa89f1c648e09c59f894dd/data"
VALIDATION = {  # locale: SHA-256 of audio/dev.tar.gz at that revision
    "en_us": "2658fda72f199e12676ecac9415094667a4e14e149b146e568ea00b2a2f0954c",
    "ru_ru": "4dc533cd0f312f749bd6d0fe968f3183288d938e07ed97dc141d9f10570457f9",
}
KEEP_FREE = 25e9  # bytes that must stay free on the disk after the gate is written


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


def validation_pool(avoid: set[str]) -> dict[str, list[dict]]:
    """The FLEURS validation clips of both languages as 16 kHz WAV files, fetched once."""
    pool: dict[str, list[dict]] = {}
    for locale, expected in VALIDATION.items():
        folder = GATE_ROOT / "pool" / locale
        folder.mkdir(parents=True, exist_ok=True)
        for name, remote in (("dev.tsv", "dev.tsv"), ("dev.tar.gz", "audio/dev.tar.gz")):
            if not (folder / name).exists():
                subprocess.run(["curl", "--fail", "--location", "--silent", "--show-error", "--retry", "3",
                                f"{FLEURS}/{locale}/{remote}", "-o", str(folder / name) + ".part"], check=True)
                (folder / (name + ".part")).rename(folder / name)
        source, target = folder / "source", folder / "pcm16"
        if not source.exists():
            if hashlib.sha256((folder / "dev.tar.gz").read_bytes()).hexdigest() != expected:
                raise SystemExit(f"{folder / 'dev.tar.gz'} is not the pinned file")
            source.mkdir()
            with tarfile.open(folder / "dev.tar.gz", "r|gz") as tar:
                for entry in tar:
                    if entry.isfile() and entry.name.endswith(".wav"):
                        with tar.extractfile(entry) as data:
                            (source / Path(entry.name).name).write_bytes(data.read())
        target.mkdir(exist_ok=True)
        rows = []
        for row in csv.reader((folder / "dev.tsv").open(), delimiter="\t", quoting=csv.QUOTE_NONE):
            wav = target / row[1]
            if not wav.exists():
                subprocess.run(["afconvert", "-f", "WAVE", "-d", "LEI16", "-r", "16000", "-c", "1",
                                str(source / row[1]), str(wav)], check=True, capture_output=True)
            if row[2] not in avoid:
                rows.append({"id": f"dev-{locale}-{row[0]}-{row[1][:-4]}", "language": locale[:2],
                             "path": str(wav), "reference": row[2]})
        pool[locale[:2]] = rows
    return pool


def build(speakers: list[dict], pool: dict[str, list[dict]], root: Path, seed: int, late_only: bool = False) -> None:
    """Every condition for `speakers`, with background talkers drawn from `pool`, under `root`."""
    rng = np.random.default_rng(seed)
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
        path = root / condition / f"{clip['id']}.wav"
        write(path, samples)
        out.setdefault(condition, []).append(
            {"id": f"{condition}-{clip['id']}", "language": clip["language"], "path": str(path),
             "reference": reference, "background": background, "seconds": len(samples) / RATE,
             "sentence": clip["reference"]})

    if late_only:
        out.update(json.loads((root / "inputs.json").read_text()))
        for name in ("after15", "after10", "before15"):
            out.pop(name, None)
    for count, clip in enumerate([] if late_only else speakers):
        if count and count % 200 == 0:
            print(f"{count} of {len(speakers)} clips", flush=True)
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
    late = np.random.default_rng(seed + 1)
    for clip in speakers:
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

    root.mkdir(parents=True, exist_ok=True)
    (root / "inputs.json").write_text(json.dumps(out, ensure_ascii=False, indent=1) + "\n")
    print({condition: len(rows) for condition, rows in out.items()})
    print(f"wrote {root / 'inputs.json'}")


def main() -> None:
    inputs = json.loads(SOURCE.read_text())
    frozen = inputs["fleurs"]
    frozen_texts = {clip["reference"] for clip in frozen}
    if "--gate" in sys.argv:
        speakers = [clip for clip in inputs["fleurs_full"] if clip["reference"] not in frozen_texts]
        # Eleven files per clip at 32,000 bytes a second, and 14.5 s more over the three with a late talker.
        needed = sum(11 * clip["duration_seconds"] + 14.5 for clip in speakers) * 2 * RATE
        free = shutil.disk_usage(Path.home()).free
        if free - needed < KEEP_FREE:
            raise SystemExit(f"{free / 1e9:.0f} GB free and the gate needs {needed / 1e9:.1f} GB: "
                             f"under {KEEP_FREE / 1e9:.0f} GB would remain, so nothing was built")
        pool = validation_pool({clip["reference"] for clip in inputs["fleurs_full"]})
        print(f"{len(speakers)} clips, {needed / 1e9:.1f} GB, background pool "
              f"{ {language: len(rows) for language, rows in pool.items()} }", flush=True)
        build(speakers, pool, GATE_ROOT, GATE_SEED)
        return
    frozen_ids = {clip["id"] for clip in frozen}
    pool: dict[str, list[dict]] = {"en": [], "ru": []}
    for clip in inputs["fleurs_full"]:
        if clip["id"] not in frozen_ids and clip["reference"] not in frozen_texts:
            pool[clip["language"]].append(clip)
    build(frozen, pool, ROOT, SEED, late_only="--late-only" in sys.argv)


if __name__ == "__main__":
    main()
