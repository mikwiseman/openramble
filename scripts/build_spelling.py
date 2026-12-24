#!/usr/bin/env python3
"""Builds spelling.bin, how often people type a word in Russian texts.

    scripts/build_spelling.py counts.tsv \\
        Packages/LocalASR/Sources/LocalASR/Resources/spelling.bin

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
"""

import math
import re
import struct
import sys

from build_ru_words import fnv1a

RUSSIAN_WORDS = "Packages/DictationCore/Sources/DictationCore/Resources/ru-words.bloom"
BASE = 60
STEP = 6
BUCKETS = 1 << 14
# A word of a word list is worth this much, however rare it is in the counts.
ENGLISH, RUSSIAN = 1.0, 2.0
# Rarer words are left out: the engine takes them for words that nobody types.
RAREST_LATIN, RAREST_RUSSIAN = 0.5, 1.0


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


def main(source, target):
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
            value = fnv1a(word)
            value ^= value >> 32
            bucket, rest = buckets[(value >> 16) % BUCKETS], value & 0xFFFF
            steps = min(127, max(1, round(worth * STEP)))
            # Two words with one hash: the more usual one counts.
            if steps > bucket.get(rest, 0) & 127:
                bucket[rest] = steps | large << 7
    starts = [0]
    for bucket in buckets:
        starts.append(starts[-1] + len(bucket))
    with open(target, "wb") as out:
        out.write(b"ORS1" + struct.pack(f"<{BUCKETS + 2}I", starts[-1], *starts))
        for bucket in buckets:
            for rest in sorted(bucket):
                out.write(struct.pack("<HB", rest, bucket[rest]))
        print(f"{starts[-1]} words, {out.tell()} bytes")


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    main(sys.argv[1], sys.argv[2])
