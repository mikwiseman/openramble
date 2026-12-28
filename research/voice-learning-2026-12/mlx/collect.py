#!/usr/bin/env python3
"""Sorts free recordings into people/lessons and people/tests, <language><person>-<n>.wav, 16 kHz, 3 to 12 seconds. company.md says how to get them.

    collect.py    in a folder with dl/ beside it

Half of the people are for lessons, the other half for tests. Of an archive only the beginning is there; what is cut off at its end is left out.
"""
import collections
import concurrent.futures as cf
import random
import re
import subprocess
import tarfile
import wave
from pathlib import Path

SOURCES = {"en": ("dl/dev-clean.tar.gz", r"dev-clean/(\d+)/.*\.flac$"), "ru": ("dl/ruls.part", r"audio/(\d+)/.*\.wav$")} | {
    short: (f"dl/{name}.part", r"audio/(\d+)/.*\.opus$") for short, name in {"pl": "polish", "es": "spanish", "de": "german", "fr": "french"}.items()}
PEOPLE = {"en": 20, "ru": 20}       # of every other language 10
CLIPS = 8                           # of one person


def read(language):
    path, what = SOURCES[language]
    got = collections.defaultdict(list)
    try:
        with tarfile.open(path, "r|gz") as archive:
            for member in archive:
                person = re.search(what, member.name)
                if person and member.isfile() and len(got[person[1]]) < 40:
                    got[person[1]].append(archive.extractfile(member).read())
    except (EOFError, tarfile.ReadError, OSError):
        pass                        # the end of the part
    return language, got


def samples(data):
    turned = subprocess.run(["ffmpeg", "-v", "error", "-i", "-", "-ac", "1", "-ar", "16000", "-f", "s16le", "-"], input=data, capture_output=True)
    return turned.stdout


def main():
    rng, out = random.Random(1), Path("people")
    for half in ("lessons", "tests"):
        (out / half).mkdir(parents=True, exist_ok=True)
    with cf.ThreadPoolExecutor(3) as pool:
        for language, got in pool.map(read, SOURCES):
            people = [p for p, clips in sorted(got.items()) if len(clips) >= 4]
            rng.shuffle(people)
            people = people[:PEOPLE.get(language, 10)]
            for i, person in enumerate(people):
                n = 0
                for data in got[person]:
                    sound = samples(data)
                    if len(sound) > 12 * 32000:
                        sound = sound[:10 * 32000]      # may cut a word: nobody's text is learned here, the model only has to write what it wrote before
                    if len(sound) < 3 * 32000:
                        continue
                    with wave.open(str(out / ("lessons", "tests")[i % 2] / f"{language}{person}-{n}.wav"), "wb") as w:
                        w.setparams((1, 2, 16000, 0, "NONE", None))
                        w.writeframes(sound)
                    n += 1
                    if n == CLIPS:
                        break
            print(language, len(people), "people", flush=True)


if __name__ == "__main__":
    main()
