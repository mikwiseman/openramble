#!/usr/bin/env python3
"""Word errors of the graphics path beside the processor's, on public recordings.

  graphics_words.py fetch DIR N          the first N English and N Russian clips of the FLEURS test set
  graphics_words.py score DIR A.tsv ...  wrong words of each `ore-cli dump`, and words that differ from the first
"""
import csv
import io
import os
import re
import sys
import tarfile
import unicodedata
import urllib.request

SOURCE = "https://huggingface.co/datasets/google/fleurs/resolve/main/data"


def fetch(out, count):
    os.makedirs(out, exist_ok=True)
    names, truth = [], []
    for language in ("en_us", "ru_ru"):
        with urllib.request.urlopen(f"{SOURCE}/{language}/test.tsv") as page:
            rows = csv.reader(io.StringIO(page.read().decode()), delimiter="\t", quoting=csv.QUOTE_NONE)
            text = {row[1]: row[2] for row in rows if len(row) > 2}
        taken = 0
        with urllib.request.urlopen(f"{SOURCE}/{language}/audio/test.tar.gz") as page, \
                tarfile.open(fileobj=page, mode="r|gz") as tar:
            for member in tar:
                name = os.path.basename(member.name)
                if not member.isfile() or name not in text:
                    continue
                path = f"{out}/{language}-{name}"
                with open(path, "wb") as f:
                    f.write(tar.extractfile(member).read())
                names.append(path)
                truth.append((os.path.basename(path), text[name]))
                taken += 1
                if taken == count:
                    break
    # The engine's tool reads 16-bit WAV at 16 kHz.
    for path in names:
        to_16_bit(path)
    with open(f"{out}/list.txt", "w") as f:
        f.write("".join(path + "\n" for path in names))
    with open(f"{out}/truth.tsv", "w", encoding="utf-8") as f:
        f.write("".join(f"{name}\t{text}\n" for name, text in truth))


def to_16_bit(path):
    import struct
    data = open(path, "rb").read()
    at, bits, kind, body = 12, 0, 0, b""
    while at + 8 <= len(data):
        tag, size = data[at:at + 4], struct.unpack("<I", data[at + 4:at + 8])[0]
        if tag == b"fmt ":
            kind, _, rate, _, _, bits = struct.unpack("<HHIIHH", data[at + 8:at + 24])
            assert rate == 16000, path
        if tag == b"data":
            body = data[at + 8:at + 8 + size]
        at += 8 + size + (size & 1)
    if bits == 16:
        samples = body
    elif bits == 32 and kind in (3, 0xFFFE):
        values = struct.unpack(f"<{len(body) // 4}f", body)
        samples = struct.pack(f"<{len(values)}h", *(max(-32768, min(32767, round(v * 32768))) for v in values))
    else:
        raise SystemExit(f"{path}: {bits} bits, kind {kind}")
    head = struct.pack("<4sI4s4sIHHIIHH4sI", b"RIFF", 36 + len(samples), b"WAVE", b"fmt ", 16, 1, 1, 16000, 32000, 2,
                       16, b"data", len(samples))
    with open(path, "wb") as f:
        f.write(head + samples)


def words(text):
    return re.findall(r"[^\W_]+", unicodedata.normalize("NFC", text).lower().replace("ё", "е"))


def distance(a, b):
    row = list(range(len(b) + 1))
    for i, x in enumerate(a, 1):
        before, row[0] = row[0], i
        for j, y in enumerate(b, 1):
            before, row[j] = row[j], min(row[j] + 1, row[j - 1] + 1, before + (x != y))
    return row[-1]


def score(folder, files):
    truth = dict(line.rstrip("\n").split("\t") for line in open(f"{folder}/truth.tsv", encoding="utf-8"))
    print("| what ran | clips | wrong words, English | wrong words, Russian | words unlike the first row's |")
    print("|---|---|---|---|---|")
    first = {}
    for path in files:
        model = path.split("-")[0]
        said = {}
        for line in open(path, encoding="utf-8"):
            part = line.rstrip("\n").split("\t")
            said[part[0]] = words(part[1]) if len(part) > 1 else []
        base = first.setdefault(model, said)
        cells = []
        for language in ("en", "ru"):
            names = [name for name in truth if name.startswith(language) and name in said]
            wrong = sum(distance(words(truth[name]), said[name]) for name in names)
            total = sum(len(words(truth[name])) for name in names)
            cells.append(f"{wrong} of {total}")
        unlike = sum(distance(base[name], said[name]) for name in said if name in base)
        print(f"| {path} | {len(said)} | {cells[0]} | {cells[1]} | {unlike} |")


if __name__ == "__main__":
    if len(sys.argv) == 4 and sys.argv[1] == "fetch":
        fetch(sys.argv[2], int(sys.argv[3]))
    elif len(sys.argv) > 3 and sys.argv[1] == "score":
        score(sys.argv[2], sorted(sys.argv[3:], key=lambda p: (p.split("-")[0], "processor" not in p, p)))
    else:
        raise SystemExit(__doc__)
