#!/usr/bin/env python3
"""Builds ru-words.bloom, the list of ordinary Russian words.

    scripts/build_ru_words.py words.tsv \
        Packages/DictationCore/Sources/DictationCore/Resources/ru-words.bloom

A taught Latin name may only replace a word Russian does not know, so both
`HeardNames.swift` and `heard_names.rs` ask this file first. The input is one
word and its count a line, tab between, taken from the transcripts of open
Russian speech corpora (see "Data bundled with the applications" in
THIRD_PARTY_LICENSES.md). Words are lower case.

The file is a Bloom filter: 'RUW1', the number of probes (one byte), the number
of bits (four, little-endian), then the bits. A word goes in with its stems, so
a case form the corpora never held is still known.
"""

import struct
import sys

# The same endings, in the same order, as both readers.
ENDINGS = [
    "й", "ь", "ами", "ями", "ой", "ей", "ом", "ем", "ов", "ев", "ам", "ям",
    "ах", "ях", "а", "е", "и", "ы", "у", "ю", "я",
]
SHORTEST_STEM = 4
SHORTEST_WORD = 3
SEEN_AT_LEAST = 2
BITS_PER_STEM = 10
PROBES = 7


def stems(word):
    word = word.replace("ё", "е")
    yield word
    for ending in ENDINGS:
        if word.endswith(ending) and len(word) - len(ending) >= SHORTEST_STEM:
            yield word[: -len(ending)]


def fnv1a(text):
    value = 0xCBF29CE484222325
    for byte in text.encode():
        value = ((value ^ byte) * 0x100000001B3) & 0xFFFFFFFFFFFFFFFF
    return value


def main(source, target):
    known = set()
    with open(source, encoding="utf-8") as lines:
        for line in lines:
            word, count = line.rstrip("\n").split("\t")
            if int(count) >= SEEN_AT_LEAST and len(word) >= SHORTEST_WORD:
                known.update(stems(word))
    size = (len(known) * BITS_PER_STEM + 7) // 8 * 8
    bits = bytearray(size // 8)
    for stem in known:
        value = fnv1a(stem)
        low, high = value & 0xFFFFFFFF, (value >> 32) | 1
        for probe in range(PROBES):
            place = (low + probe * high) % size
            bits[place >> 3] |= 1 << (place & 7)
    with open(target, "wb") as out:
        out.write(b"RUW1" + struct.pack("<BI", PROBES, size) + bytes(bits))
    print(f"{len(known)} stems, {len(bits)} bytes")


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    main(sys.argv[1], sys.argv[2])
