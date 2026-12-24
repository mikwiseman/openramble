#!/usr/bin/env python3
"""fold: one person's trained numbers go into a copy of the app's model file. No other file is needed, and the engine stays as it is.

    fold.py MODEL.gguf OUT.gguf STRENGTH NUMBERS.f16...

A training learns, for each block of the encoder, a scale s and a shift t for the 1,024 values that enter it: x * (1 + s) + t. The layer in front
of a block ends in a weight and a bias, so the same can be written as weight * (1 + s) and bias * (1 + s) + t. That is exact while Voice Lock is
off; with the lock on, its layers sit in between, so there the file has to be measured (see check.py).

NUMBERS.f16: half floats, for each block the scales and then the shifts; several files (one a training) are averaged.
STRENGTH: 0 to 1, a factor on all numbers. 0 gives the model back bit for bit. On a Mac OUT shares its unchanged parts with MODEL on the disk.
"""
import math
import os
import struct
import subprocess
import sys
from array import array

F32, Q8, Q4 = 0, 8, 12       # Q4 is ggml's Q4_K, the weights of the phones' file
# How the first matrix is packed: values a group, bytes a group, and where in it stand the half floats that scale the whole group.
PACKED = {Q8: (32, 34, (0,)), Q4: (256, 144, (0, 2))}
KINDS = {0: "B", 1: "b", 2: "H", 3: "h", 4: "I", 5: "i", 6: "f", 7: "?", 10: "Q", 11: "q", 12: "d"}


def table(path):
    """Where every tensor lies: {name: (sizes, type, place in the file)}, and the settings of the model."""
    with open(path, "rb") as f:
        read = lambda s: struct.unpack("<" + s, f.read(struct.calcsize("<" + s)))
        text = lambda: f.read(read("Q")[0]).decode("utf-8", "replace")

        def value(t):
            if t == 8:
                return text()
            if t == 9:
                kind, n = read("IQ")
                return [value(kind) for _ in range(n)]
            return read(KINDS[t])[0]
        if f.read(4) != b"GGUF":
            raise SystemExit("this is not a model file")
        _, tensors, n = read("IQQ")
        settings = {text(): value(read("I")[0]) for _ in range(n)}
        out = {}
        for _ in range(tensors):
            name = text()
            sizes = read(f"{read('I')[0]}Q")
            out[name] = (sizes, *read("IQ"))
        step = settings.get("general.alignment", 32)
        start = (f.tell() + step - 1) // step * step
    return {k: (sizes, kind, start + at) for k, (sizes, kind, at) in out.items()}, settings


def numbers(paths, count, strength, d):
    """The average of the trainings times the strength: d scales, d shifts, and so on."""
    each = []
    for p in paths:
        with open(p, "rb") as f:
            data = f.read()
        if len(data) != 2 * count:
            raise SystemExit(f"{count} numbers are needed, a file has {len(data) // 2}")
        each.append(struct.unpack(f"<{count}e", data))
    out = [strength * sum(v) / len(v) for v in zip(*each)]
    if not all(math.isfinite(x) and abs(x) < (100 if i // d % 2 else 1) for i, x in enumerate(out)):      # the values a shift moves can be in the hundreds
        raise SystemExit("these numbers are too large to be right")
    return out


def fold(model, to, strength, paths):
    if not 0 <= strength <= 1:
        raise SystemExit("the strength is 0 to 1")
    t, settings = table(model)
    if settings.get("stt.parakeet.encoder.xscaling"):
        raise SystemExit("this model scales its input; the shift of the first block would be wrong")
    blocks = sum(k.startswith("enc.blocks.") and k.endswith(".norm_out.weight") for k in t)
    places = ["enc.pre_encode.out", *(f"enc.blocks.{i}.norm_out" for i in range(blocks - 1))]
    d = t["enc.pre_encode.out.bias"][0][0]
    n = numbers(paths, 2 * blocks * d, strength, d)
    os.umask(0o077)         # one person's model is for their eyes only
    subprocess.run(["/bin/cp", *(["-c"] if sys.platform == "darwin" else []), model, to], check=True)
    if strength == 0:
        return
    with open(to, "r+b") as f:
        def change(name, kind, size, new):
            _, has, at = t[name]
            if has != kind:
                raise SystemExit(f"{name} has another form than expected")
            f.seek(at)
            old = f.read(size)
            f.seek(at)
            f.write(new(old))
        floats = lambda b: array("f", b)
        for i, name in enumerate(places):
            s, shift = n[2 * i * d:(2 * i + 1) * d], n[(2 * i + 1) * d:(2 * i + 2) * d]
            if i:
                change(name + ".weight", F32, 4 * d, lambda b: array("f", (w * (1 + a) for w, a in zip(floats(b), s))).tobytes())
            else:       # packed weights: a row of groups for each value, and each group has scales of its own (half floats)
                kind = t[name + ".weight"][1]
                if kind not in PACKED:
                    raise SystemExit(f"{name}.weight has another form than expected")
                values, size, scales = PACKED[kind]
                groups = t[name + ".weight"][0][0] // values

                def rows(b):
                    b = bytearray(b)
                    for g in range(groups * d):
                        for at in scales:
                            struct.pack_into("<e", b, size * g + at, struct.unpack_from("<e", b, size * g + at)[0] * (1 + s[g // groups]))
                    return b
                change(name + ".weight", kind, size * groups * d, rows)
            change(name + ".bias", F32, 4 * d, lambda b: array("f", (w * (1 + a) + c for w, a, c in zip(floats(b), s, shift))).tobytes())


if __name__ == "__main__":
    if len(sys.argv) < 5:
        raise SystemExit(__doc__)
    fold(sys.argv[1], sys.argv[2], float(sys.argv[3]), sys.argv[4:])
