#!/usr/bin/env python3
"""Builds spelling.bin, how often people type a word in Russian texts.

    scripts/build_spelling.py counts.tsv \\
        Packages/LocalASR/Sources/LocalASR/Resources/spelling.bin
    scripts/build_spelling.py Packages/LocalASR/Sources/LocalASR/Resources/spelling.bin

The engine asks it whether people type "диджитал" or "digital", see "the usual
spelling" in engine/src/ore_decoder.c. The input is one word a line, in small
letters with "е" for "ё", with tabs between its fields: the word, its count in
technical questions, its count in ordinary web pages, 1 when it is mostly
written with large letters, 1 when it is in the English word list. The first
line has "#" for the word and the number of all words of each source. Where the
counts come from is in research/spelling-2026-12/README.md.

A word is worth the plain average of its two rates per billion words plus BASE,
in doublings above BASE. The file is 'ORS1', the number of words and where each
bucket begins and the last one ends (four bytes each, little-endian), then
three bytes a word: 16 bits of its hash and its worth in sixths of a doubling,
with the top bit for large letters.

The app's own dictionary repairs what the model mishears: "фичер флэк" becomes
"feature flag". The engine must not turn that into "фичер Fleck" before. So these
phrases are in the table too, with "-" between their words and worth KEPT, more
than any word. The second form, for when that dictionary has changed, only
brings them up to date.
"""

import math
import re
import struct
import sys

from build_ru_words import fnv1a

CORE = "Packages/DictationCore/Sources/DictationCore"
RUSSIAN_WORDS = f"{CORE}/Resources/ru-words.bloom"
DICTIONARY = f"{CORE}/StarterDictionary.swift"
# Its lists of mishearings, which it takes only in the form they are written in.
MISHEARINGS = ("literal", "postprocessingOnly")
BASE = 60
STEP = 6
BUCKETS = 1 << 14
# A word of a word list is worth this much, however rare it is in the counts.
ENGLISH, RUSSIAN = 1.0, 2.0
# Rarer words are left out: the engine takes them for words that nobody types.
RAREST_LATIN, RAREST_RUSSIAN = 0.5, 1.0
KEPT = 127


def russian_words(path):
    with open(path, "rb") as file:
        data = file.read()
    probes, size = struct.unpack("<BI", data[4:9])

    def known(word):
        value = fnv1a(word)
        low, high = value & 0xFFFFFFFF, (value >> 32) | 1
        places = ((low + probe * high) % size for probe in range(probes))
        return all(data[9 + (place >> 3)] >> (place & 7) & 1 for place in places)

    return known


def place(word):
    value = fnv1a(word)
    value ^= value >> 32
    return (value >> 16) % BUCKETS, value & 0xFFFF


def keep_mishearings(buckets):
    """Those with a word that nobody types. The others are words that people do
    type ("коммит"), and there the usual spelling is what the dictionary wants."""
    for bucket in buckets:
        for rest in [rest for rest, steps in bucket.items() if steps & 127 == KEPT]:
            del bucket[rest]
    with open(DICTIONARY, encoding="utf-8") as file:
        code = re.sub(r"\\u\{([0-9A-Fa-f]+)\}", lambda found: chr(int(found[1], 16)), file.read())
    kept = {}
    for name in MISHEARINGS:
        body = re.search(rf"static let {name}: .*?= \[\n(.*?)\n    \]\n", code, re.DOTALL)[1]
        for heard in re.findall(r'^\s*\("([^"]+)", "[^"]+"\),$', body, re.MULTILINE):
            words = re.findall(r"[0-9a-zа-я]+", heard.lower().replace("ё", "е"))
            russian = [word for word in words if re.search("[а-я]", word)]
            if any(place(word)[1] not in buckets[place(word)[0]] for word in russian):
                assert len(words) <= 3, "ORE_SPELLING_PHRASE in the engine"
                kept[place("-".join(words))] = heard
    for (bucket, rest), heard in kept.items():
        assert rest not in buckets[bucket], f"{heard} has the hash of a word"
        buckets[bucket][rest] = KEPT
    print(f"{len(kept)} mishearings kept: {', '.join(sorted(kept.values()))}")


def read_table(path):
    with open(path, "rb") as file:
        data = file.read()
    count, *starts = struct.unpack_from(f"<{BUCKETS + 2}I", data, 4)
    head = 4 + 4 * (BUCKETS + 2)
    assert data[:4] == b"ORS1" and len(data) == head + 3 * count
    return [
        dict(struct.unpack_from("<HB", data, head + 3 * at) for at in range(start, end))
        for start, end in zip(starts, starts[1:])
    ]


def write_table(path, buckets):
    starts = [0]
    for bucket in buckets:
        starts.append(starts[-1] + len(bucket))
    with open(path, "wb") as out:
        out.write(b"ORS1" + struct.pack(f"<{BUCKETS + 2}I", starts[-1], *starts))
        for bucket in buckets:
            for rest in sorted(bucket):
                out.write(struct.pack("<HB", rest, bucket[rest]))
        print(f"{starts[-1]} words, {out.tell()} bytes")


def count_words(source):
    russian = russian_words(RUSSIAN_WORDS)
    buckets = [{} for _ in range(BUCKETS)]
    with open(source, encoding="utf-8") as lines:
        _, *totals = next(lines).split("\t")[:3]
        totals = [int(total) for total in totals]
        for line in lines:
            word, *numbers = line.rstrip("\n").split("\t")
            *counts, large, english = (int(number) for number in numbers)
            rate = sum(count / total * 1e9 for count, total in zip(counts, totals)) / 2
            worth = math.log2(rate / BASE + 1)
            if re.match("[a-z]", word):
                worth = max(worth, ENGLISH if english else 0)
                rarest = RAREST_LATIN
            else:
                worth = max(worth, RUSSIAN if russian(word) else 0)
                rarest = RAREST_RUSSIAN
            if worth < rarest:
                continue
            number, rest = place(word)
            bucket = buckets[number]
            steps = min(KEPT - 1, max(1, round(worth * STEP)))
            # Two words with one hash: the more usual one counts.
            if steps > bucket.get(rest, 0) & 127:
                bucket[rest] = steps | large << 7
    return buckets


if __name__ == "__main__":
    if len(sys.argv) not in (2, 3):
        sys.exit(__doc__)
    table = count_words(sys.argv[1]) if len(sys.argv) == 3 else read_table(sys.argv[1])
    keep_mishearings(table)
    write_table(sys.argv[-1], table)
