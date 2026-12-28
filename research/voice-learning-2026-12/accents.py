"""People with strong accents, from open recordings (EdAcc, CC BY-SA 4.0), for "Does a lesson bring more to those whom Ramble hears badly?" in README.md.

    accents.py fetch DIR [PERSON...]            pip install pyarrow soundfile soxr numpy; one file of 300 to 800 MB at a time, about 100 MB a person stay
    accents.py job DIR PERSON TOOLS OUT         the job for ramble-lessons on standard output; TOOLS is JSON with model, modelSum, teacher, company, voices
    accents.py count DIR VERSION [PERSON...]    wrong words of DIR/out/PERSON-test-VERSION.tsv (what `ore-cli dump MODEL DIR/PERSON/test.txt` prints) beside plain

DIR/PERSON has the pieces as WAV files, lesson.jsonl and test.jsonl with people's text, lesson.txt and test.txt with the paths. It never prints a word somebody said.
"""
import collections
import io
import json
import re
import sys
import urllib.request
import wave
from pathlib import Path

SOURCE = "https://huggingface.co/datasets/edinburghcstr/edacc/resolve/main/data/"
NAMES = [f"test-{i:05d}-of-00010-{x}.parquet" for i, x in enumerate(
    "f0aceb1ca4406ff1 856b016d9d438ff3 2b021baedb4deb8a 4de275e704375a02 806407c9bc68112a 9c97c4c4c8d01f82 cc4648d0f66f65a4 ea5ed4464ecff3c9 d1aa19b51ad423da 648ce5002d124496".split())]
NAMES += [f"validation-{i:05d}-of-00006-{x}.parquet" for i, x in enumerate(
    "17ec18f4d1c3d587 6f3978e4f6163671 5a1d86079a8c9228 b26008b096562d41 8cad96ca1a653334 976f2f011d30d486".split())]
# Everybody with at least 26 minutes of clips without another voice, a foreign word or a signal tone.
PEOPLE = "A29A A29B A30B A31A A35A A35B A36A A36B A37A A40A A46A A57B".split()
OTHER = re.compile("<(FOREIGN|OVERLAP|NO-SPEECH|DTMF|RING)>")
RATE, TESTED, JOINED = 16000, 9 * 60, 12


def save(path, sound):
    with wave.open(str(path), "wb") as w:
        w.setnchannels(1), w.setsampwidth(2), w.setframerate(RATE), w.writeframes(sound.tobytes())


def cuts(sound):
    """Where a long piece is cut for reading: the quietest fifth of a second between 10 and 20 seconds."""
    import numpy as np
    at = [0]
    while len(sound) - at[-1] > 20 * RATE:
        a, b = at[-1] + 10 * RATE, min(at[-1] + 20 * RATE, len(sound) - RATE)
        loud = np.convolve(sound[a:b].astype(np.float32) ** 2, np.ones(RATE // 5) / (RATE // 5), "valid")
        at.append(a + int(loud.argmin()) + RATE // 10)
    return list(zip(at, at[1:] + [len(sound)]))


def fetch(d, people):
    import numpy as np
    import pyarrow.parquet as pq
    import soundfile as sf
    import soxr
    clips = collections.defaultdict(list)
    for name in NAMES:
        part = d / "part.parquet"
        d.mkdir(parents=True, exist_ok=True)
        urllib.request.urlretrieve(SOURCE + name, part)
        table = pq.ParquetFile(part)
        for group in range(table.num_row_groups):
            who = ["A" + x[7:9] + x[-1] for x in table.read_row_group(group, columns=["speaker"]).column(0).to_pylist()]
            if not set(who) & set(people):
                continue
            rows = table.read_row_group(group, columns=["text", "audio"])
            for w, text, audio in zip(who, rows.column("text").to_pylist(), rows.column("audio")):
                if w in people and text.split() and not OTHER.search(text):
                    x, rate = sf.read(io.BytesIO(audio.as_py()["bytes"]), dtype="float32", always_2d=True)
                    x = x.mean(1) if rate == RATE else soxr.resample(x.mean(1), rate, RATE)
                    clips[w].append((text, (np.clip(x, -1, 1) * 32767).astype(np.int16)))
        part.unlink()
    for w, said in clips.items():
        (d / w).mkdir(exist_ok=True)
        first, tested = len(said), 0
        while tested < TESTED * RATE:
            first -= 1
            tested += len(said[first][1])
        for side, those in (("lesson", said[:first]), ("test", said[first:])):
            pieces, rows, paths = [[]], [], []
            for clip in those:
                if sum(len(x) for _, x in pieces[-1]) >= JOINED * RATE:
                    pieces.append([])
                pieces[-1].append(clip)
            for n, piece in enumerate(pieces):
                sound = np.concatenate([np.concatenate([x, np.zeros(RATE * 2 // 5, np.int16)]) for _, x in piece])
                text = re.sub("<[^>]*>", " ", " ".join(t for t, _ in piece))
                save(d / w / f"{side}-{n:03d}.wav", sound)
                for k, (a, b) in enumerate(cuts(sound)):
                    save(d / w / f"{side}-{n:03d}-{k}.wav", sound[a:b])
                    rows.append({"id": f"{side}-{n:03d}-{k}", "talk": f"{side}-{n:03d}", "human": "" if k else text, "seconds": len(sound) / RATE})
                    paths.append(str((d / w / f"{side}-{n:03d}-{k}.wav").resolve()))
            (d / w / f"{side}.jsonl").write_text("".join(json.dumps(r) + "\n" for r in rows))
            (d / w / f"{side}.txt").write_text("".join(p + "\n" for p in paths))


def only_tests(stretch):
    """LessonChooser.onlyTests"""
    m = (1 << 64) - 1
    x = (stretch + 0x9E3779B97F4A7C15) & m
    x = (x ^ x >> 30) * 0xBF58476D1CE4E5B9 & m
    x = (x ^ x >> 27) * 0x94D049BB133111EB & m
    return (x ^ x >> 31) % 5 == 0


def job(d, who, tools, out):
    """The pieces in their order, the last fifth in a stretch of three hours in which the app only tests."""
    pieces = [r for r in map(json.loads, open(d / who / "lesson.jsonl")) if r["id"].endswith("-0")]
    stretch = 160000            # in 2024
    while only_tests(stretch) or not only_tests(stretch + 1):
        stretch += 1
    total, done, takes = sum(p["seconds"] for p in pieces), 0, []
    for n, p in enumerate(pieces):
        done += p["seconds"]
        # Swift counts from 2001.
        date = (stretch + (done > total * .8)) * 3 * 3600 + n - 978307200
        takes.append({"id": p["talk"], "path": str((d / who / f"{p['talk']}.wav").resolve()), "date": date, "seconds": p["seconds"]})
    return json.dumps({**json.loads(Path(tools).read_text()), "takes": takes, "personal": str(Path(out).resolve())})


def count(d, who, version, side="test"):
    import score
    said = dict(x.split("\t")[:2] for x in (d / "out" / f"{who}-{side}-{version}.tsv").read_text().splitlines())
    talks = {}
    for r in map(json.loads, open(d / who / f"{side}.jsonl")):
        ours, theirs = talks.setdefault(r["talk"], ([], []))
        ours.append(said[r["id"] + ".wav"]), theirs.append(r["human"])
    return tuple(map(sum, zip(*(score.wrong(" ".join(a), " ".join(b)) for a, b in talks.values()))))


if __name__ == "__main__":
    what, d, rest = sys.argv[1], Path(sys.argv[2]), sys.argv[3:]
    if what == "fetch":
        fetch(d, rest or PEOPLE)
    elif what == "job":
        print(job(d, *rest))
    elif what == "count":
        for w in rest[1:] or PEOPLE:
            (a, n), (b, _) = count(d, w, "plain"), count(d, w, rest[0])
            print(f"{w}: {n} words, plain {a}, {rest[0]} {b}, {100 * b / a - 100:+.1f}%")
