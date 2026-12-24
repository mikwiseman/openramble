#!/usr/bin/env python3
"""Builds en-search-words.bloom, the list of ordinary English words.

    scripts/build_en_search_words.py Packages/DictationCore/Sources/DictationCore/Resources/en-search-words.bloom WORDS...

The search asks it, and `ru-words.bloom` beside it, whether a word is an
ordinary one: a name that was written down wrong is mostly in no dictionary,
and an ordinary word is mostly itself. WORDS are the lists of SCOWL's two
smallest sizes (`english-words`, `american-words` and `british-words`, each
`.10` and `.20`), one word a line; see "Data bundled with the applications" in
THIRD_PARTY_LICENSES.md.

The file has the shape of `ru-words.bloom`: 'RUW1', the number of probes (one
byte), the number of bits (four, little-endian), then the bits. English words
go in as they are, without stems.
"""

import struct
import sys

from build_ru_words import BITS_PER_STEM, PROBES, SHORTEST_WORD, fnv1a


def main(target, sources):
    known = set()
    for source in sources:
        with open(source, encoding="latin-1") as lines:
            words = (line.strip() for line in lines)
            known.update(w for w in words if w.isascii() and w.isalpha() and len(w) >= SHORTEST_WORD)
    known = {word.lower() for word in known}
    size = (len(known) * BITS_PER_STEM + 7) // 8 * 8
    bits = bytearray(size // 8)
    for word in known:
        value = fnv1a(word)
        low, high = value & 0xFFFFFFFF, (value >> 32) | 1
        for probe in range(PROBES):
            place = (low + probe * high) % size
            bits[place >> 3] |= 1 << (place & 7)
    with open(target, "wb") as out:
        out.write(b"RUW1" + struct.pack("<BI", PROBES, size) + bytes(bits))
    print(f"{len(known)} words, {len(bits)} bytes")


if __name__ == "__main__":
    if len(sys.argv) < 3:
        sys.exit(__doc__)
    main(sys.argv[1], sys.argv[2:])
