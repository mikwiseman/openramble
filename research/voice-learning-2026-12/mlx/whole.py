#!/usr/bin/env python3
"""A whole lesson with thin.py for people whom Ramble understands well already: does it harm them, and does Voice Lock still hold?

    whole.py LIBRISPEECH MODEL.gguf SPEAKER ORE_CLI OUT [PEOPLE]

LIBRISPEECH  the folder dev-clean, its FLAC files next to WAV files of teach.py's kind with the same names
SPEAKER      weight.bin of the model that knows voices
ORE_CLI      engine/tools/ore_cli.c, built: every text here is what the app's own engine writes

The readers with the most minutes are taught, each with all chapters but the last. With the taught file and with the one the app ships are read: the last chapter; two
strangers over each other with the lock on the reader, where nothing may be written; and the reader over a stranger, with the lock on. Counts are printed, never words.
"""
import json
import os
import random
import subprocess
import sys
import tempfile
import wave
from difflib import SequenceMatcher
from pathlib import Path

import numpy as np

from crowd import under
from model import sound

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from score import words  # noqa: E402

CLIPS = 30          # of each kind with the lock on


def read(cli, model, speaker, clips):
    """What the engine writes. clips: [(WAV file, WAV file of whom Voice Lock listens to, or None)]"""
    said = []
    for locked in (False, True):
        some = [c for c in clips if bool(c[1]) == locked]
        if some:
            with tempfile.NamedTemporaryFile("w", suffix=".txt") as f:
                f.write("".join("\t".join(str(x) for x in c if x) + "\n" for c in some)), f.flush()
                out = subprocess.run([cli, "dump", model, f.name, "4", *(["--speaker-weights", speaker] if locked else [])], capture_output=True, text=True, check=True).stdout
            said += [(x.split("\t")[0], x.split("\t")[1]) for x in out.splitlines() if "\t" in x]
    said = dict(said)
    return [said[Path(c).name] for c, _ in clips]


def wrong(text, right):
    a, b = words(right), words(text)
    row = list(range(len(b) + 1))
    for i, x in enumerate(a):
        last, row = row, [i + 1]
        for j, y in enumerate(b):
            row.append(min(last[j + 1] + 1, row[-1] + 1, last[j] + (x != y)))
    return row[-1]


def dressed(right, written):
    """The words of the book with the capitals and marks that Ramble wrote where both agree, because the book has none."""
    bare = lambda w: "".join(c for c in w.lower() if c.isalnum())
    a, b = right.lower().split(), written.split()
    for x, y, n in SequenceMatcher(None, [bare(w) for w in a], [bare(w) for w in b], autojunk=False).get_matching_blocks():
        a[x:x + n] = b[y:y + n]
    return " ".join(a)


def put(path, x):
    with wave.open(str(path), "wb") as w:
        w.setparams((1, 2, 16000, 0, "NONE", None))
        w.writeframes((x * min(1, .99 / np.abs(x).max()) * 32767).round().astype("<i2").tobytes())
    return path


def main(books, model, speaker, cli, out, many=3):
    books, out = Path(books), Path(out)
    out.mkdir(parents=True)
    people = {}
    for f in sorted(books.rglob("*.trans.txt")):
        who, chapter, *_ = f.name.split("-")
        for line in f.read_text().splitlines():
            name, text = line.split(" ", 1)
            clip = f.parent / f"{name}.wav"
            people.setdefault(who, {}).setdefault(chapter.split(".")[0], []).append((clip, text, clip.stat().st_size / 32000))
    minutes = lambda rows: sum(s for _, _, s in rows) / 60
    first = lambda chapters: [r for c in sorted(chapters)[:-1] for r in chapters[c] if r[2] <= 27]
    for who in sorted(people, key=lambda w: -minutes(first(people[w])))[:int(many)]:
        rng, lessons, tests = random.Random(int(who)), first(people[who]), people[who][max(people[who])]
        others = [r for w in people if w != who for chapter in people[w].values() for r in chapter]
        known, mixed = max(lessons, key=lambda r: r[2])[0], out / who
        mixed.mkdir()
        strangers, over = [], []
        for i in range(CLIPS):
            a, b = (sound(rng.choice(others)[0]) for _ in range(2))
            strangers.append((put(mixed / f"strangers-{i}.wav", a + under(a, b, rng.uniform(3, 15), rng)), known))
            clip, text, _ = tests[i % len(tests)]
            x = sound(clip)
            over.append((put(mixed / f"over-{i}.wav", x + under(x, a, rng.uniform(3, 15), rng)), known, text))
        written = read(cli, model, speaker, [(c, None) for c, _, _ in lessons])
        (mixed / "lessons.jsonl").write_text("".join(json.dumps({"id": c.stem, "audio": str(c.relative_to(books)), "duration": s, "text": dressed(t, w)}) + "\n"
                                                     for (c, t, s), w in zip(lessons, written)))
        taught = mixed / "taught.gguf"
        subprocess.run([sys.executable, str(Path(__file__).with_name("thin.py")), "teach", str(mixed / "lessons.jsonl"), str(books), model, str(taught)], check=True)
        print(f"reader {who}: {len(tests)} sentences held back, {sum(len(words(t)) for _, t, _ in tests)} words", flush=True)
        for name, file in (("shipped", model), ("taught", str(taught))):
            own = read(cli, file, speaker, [(c, None) for c, _, _ in tests])
            quiet = read(cli, file, speaker, strangers)
            loud = read(cli, file, speaker, [(c, k) for c, k, _ in over])
            print(f"  {name}: {sum(wrong(w, t) for w, (_, t, _) in zip(own, tests))} wrong words held back; strangers alone, lock on: {sum(len(words(w)) for w in quiet)} words in "
                  f"{sum(bool(words(w)) for w in quiet)} of {CLIPS} clips; over a stranger, lock on: {sum(wrong(w, t) for w, (_, _, t) in zip(loud, over))} wrong of "
                  f"{sum(len(words(t)) for _, _, t in over)}, silenced in {sum(not words(w) for w in loud)} of {CLIPS}", flush=True)
        os.remove(taught)


if __name__ == "__main__":
    if len(sys.argv) < 6:
        raise SystemExit(__doc__)
    main(*sys.argv[1:])
