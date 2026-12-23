#!/usr/bin/env python3
"""cafe: a large public café test, made on this Mac. Only a test: nothing here may ever teach a model.

    cafe.py CROWD.json CROWD_FOLDER CAFETERIA.wav RESTAURANT.wav OUT_FOLDER

- The speaker and the people behind: 1,029 clips of the FLEURS test (CC BY 4.0), each with four other people of the FLEURS validation part,
  farther away and 5 dB quieter (research/voice-2026-11/boards/crowd_conditions.py --gate, condition babble4_5).
- The café: two recordings of DEMAND (zenodo.org/records/1227121, CC BY 4.0 in its data field, CC BY-SA 3.0 in its text), a cafeteria and a
  restaurant at lunchtime. Our training scripts refuse DEMAND by name, so no model of ours has heard it. Channel 1 of each:
  https://zenodo.org/records/1227121/files/PCAFETER_16k.zip (107 MB, md5 99927d148128254141a9417d051510bb) and
  https://zenodo.org/records/1227121/files/PRESTO_16k.zip (111 MB, md5 b98d2e6854eeebb397f29a8ad7457092). Delete them when the clips are made.
Every clip is made twice: with the cafeteria 11 dB under the speaker, like our small café test, and with the restaurant 5 dB under.
"""
import json
import math
import os
import random
import sys
import wave
from array import array
from concurrent.futures import ProcessPoolExecutor
from operator import mul
from pathlib import Path

CROWD = 10 ** -.5           # the people behind have this share of the speaker's power
PLACES = (("cafeteria", 11), ("restaurant", 5))


def sound(path):
    with wave.open(str(path)) as w:
        if (w.getnchannels(), w.getsampwidth(), w.getframerate()) != (1, 2, 16000):
            raise SystemExit("a sound is not 16 kHz mono")
        return array("h", w.readframes(w.getnframes()))


def power(x):
    return sum(map(mul, x, x)) / len(x)


def mix(x, noise, under):
    """The clip with the noise so many dB under its speaker, a little quieter as a whole if it would be too loud for the file."""
    k = math.sqrt(power(x) / (1 + CROWD) / power(noise) * 10 ** (-under / 10))
    y = [a + k * b for a, b in zip(x, noise)]
    top = max(1, max(map(abs, y)) / 32000)
    return array("h", (int(v / top) for v in y))


def make(job):
    row, src, noise, name, under, to = job
    x, bed = sound(src), sound(noise)
    at = random.Random(row["id"] + name).randrange(len(bed) - len(x))
    with wave.open(str(to / f"{row['id']}.wav"), "w") as w:
        w.setparams((1, 2, 16000, 0, "NONE", ""))
        w.writeframes(mix(x, bed[at:at + len(x)], under).tobytes())
    return row


def main(crowd, folder, cafeteria, restaurant, to):
    to = Path(to)
    (to / "wav").mkdir(parents=True, exist_ok=True)
    jobs = []
    for (name, under), noise in zip(PLACES, (cafeteria, restaurant)):
        for r in json.loads(Path(crowd).read_text(encoding="utf-8")):
            i = f"{name}-{r['id']}"
            jobs.append(({"id": i, "path": str((to / "wav" / f"{i}.wav").resolve()), "lang": r["language"], "text": r["reference"], "who": r["sentence"],
                          "group": "cafe", "seconds": r["seconds"]}, Path(folder) / r["path"], noise, name, under, to / "wav"))
    with ProcessPoolExecutor(max(1, os.cpu_count() // 2)) as pool:
        rows = list(pool.map(make, jobs, chunksize=16))
    (to / "clips.jsonl").write_text("".join(json.dumps(r, ensure_ascii=False) + "\n" for r in rows), encoding="utf-8")
    print(len(rows), "clips,", round(sum(r["seconds"] for r in rows) / 60), "minutes")


if __name__ == "__main__":
    if len(sys.argv) != 6:
        raise SystemExit(__doc__)
    main(*sys.argv[1:])
