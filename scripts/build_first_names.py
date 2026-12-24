#!/usr/bin/env python3
"""Builds first-names.bloom, the first names that everybody knows.

    scripts/build_first_names.py baby-names.csv first.txt \
        Packages/DictationCore/Sources/DictationCore/Resources/first-names.bloom

The model writes "Rachel" and "Эльдар" by itself. In a list of names taken from
a window they help little and do harm: "Ильдар" in the window made "Ильдар" of
a spoken "Эльдар". So `WindowNames.swift` leaves out what stands here.

The first file holds the 1,000 most frequent names of each year in the United
States since 1880 (Social Security Administration), one "year","name",… a line.
The second is `natasha/data/dict/first.txt` of Natasha (MIT), 7,700 first names
in Russian letters, one a line.

A Russian name goes in with its other cases, "ё" as "е". The file has the form
of ru-words.bloom: 'RUW1', the number of probes (one byte), the number of bits
(four, little-endian), then the bits.
"""

import csv
import re
import struct
import sys

BITS_PER_NAME = 10
PROBES = 7
SHORTEST_NAME = 3


def russian_cases(name):
    yield name
    base, last = name[:-1], name[-1]
    if last == "а":
        ends = ["и" if base[-1] in "гкхжчшщ" else "ы", "е", "у", "ей" if base[-1] in "жчшщц" else "ой"]
    elif last == "я":
        ends = ["и", "е", "ю", "ей"]
    elif last == "й":
        ends = ["я", "ю", "ем", "е"]
    elif last == "ь":
        ends = ["я", "ю", "ем", "е", "и"]
    elif last in "еиоуыэю":
        ends = []
    else:
        base, ends = name, ["а", "у", "ем" if last in "жчшщц" else "ом", "е"]
    for end in ends:
        yield base + end


def fnv1a(text):
    value = 0xCBF29CE484222325
    for byte in text.encode():
        value = ((value ^ byte) * 0x100000001B3) & 0xFFFFFFFFFFFFFFFF
    return value


def main(english, russian, target):
    known = set()
    with open(english, encoding="utf-8") as lines:
        for line in csv.reader(lines):
            if len(line) > 1 and len(line[1]) >= SHORTEST_NAME and re.fullmatch("[A-Za-z]+", line[1]):
                known.add(line[1].lower())
    latin = len(known)
    with open(russian, encoding="utf-8") as lines:
        for name in map(str.strip, lines):
            if len(name) >= SHORTEST_NAME and re.fullmatch("[а-яё]+", name):
                known.update(russian_cases(name.replace("ё", "е")))
    size = (len(known) * BITS_PER_NAME + 7) // 8 * 8
    bits = bytearray(size // 8)
    for word in known:
        value = fnv1a(word)
        low, high = value & 0xFFFFFFFF, (value >> 32) | 1
        for probe in range(PROBES):
            place = (low + probe * high) % size
            bits[place >> 3] |= 1 << (place & 7)
    with open(target, "wb") as out:
        out.write(b"RUW1" + struct.pack("<BI", PROBES, size) + bytes(bits))
    print(f"{latin} English names, {len(known) - latin} Russian forms, {len(bits)} bytes")


if __name__ == "__main__":
    if len(sys.argv) != 4:
        sys.exit(__doc__)
    main(*sys.argv[1:])
