"""The folding on a made-up model file: what a block hears must be x * (1 + s) + t, and strength 0 must change nothing."""
import random
import struct
import tempfile
import unittest
from array import array
from pathlib import Path

import fold

D, BLOCKS, IN = 8, 3, 256


def model(path, xscaling=False, kind=8):
    r, text = random.Random(1), lambda s: struct.pack("<Q", len(s)) + s.encode()
    f32 = lambda n: array("f", (r.uniform(-1, 1) for _ in range(n))).tobytes()
    q8 = b"".join(struct.pack("<e32b", r.uniform(.001, .01), *(r.randrange(-127, 128) for _ in range(32))) for _ in range(D * IN // 32))
    q4 = b"".join(struct.pack("<2e140B", r.uniform(.0001, .001), r.uniform(.0001, .001), *(r.randrange(256) for _ in range(140))) for _ in range(D * IN // 256))
    t = [("enc.pre_encode.out.weight", (IN, D), kind, {8: q8, 12: q4}[kind]), ("enc.pre_encode.out.bias", (D,), 0, f32(D))]
    for i in range(BLOCKS):
        t += [(f"enc.blocks.{i}.norm_out.weight", (D,), 0, f32(D)), (f"enc.blocks.{i}.other", (5,), 0, f32(5)), (f"enc.blocks.{i}.norm_out.bias", (D,), 0, f32(D))]
    head, body = b"GGUF" + struct.pack("<IQQ", 3, len(t), 2) + text("some.words") + struct.pack("<IIQ", 9, 8, 2) + text("a") + text("bc"), b""
    head += text("stt.parakeet.encoder.xscaling") + struct.pack("<I?", 7, xscaling)
    for name, sizes, kind, data in t:
        head += text(name) + struct.pack(f"<I{len(sizes)}QIQ", len(sizes), *sizes, kind, len(body))
        body += data + b"\0" * (-len(data) % 32)
    path.write_bytes(head + b"\0" * (-len(head) % 32) + body)


def tensor(path, name):
    sizes, kind, at = fold.table(path)[0][name]
    b = path.read_bytes()[at:]
    if kind == 0:
        return list(struct.unpack(f"<{sizes[0]}f", b[:4 * sizes[0]]))
    if kind == 12:
        return [q4_k(b[144 * j:144 * (j + 1)]) for j in range(D)]
    blocks = [struct.unpack_from("<e32b", b, 34 * i) for i in range(D * IN // 32)]
    return [[x[0] * q for x in blocks[j * IN // 32:(j + 1) * IN // 32] for q in x[1:]] for j in range(D)]


def q4_k(b):
    """256 values of ggml's Q4_K, as engine/src/ore_model.c reads them: two half floats, 8 scales and 8 offsets of 6 bits, 4 bits a value."""
    d, least = struct.unpack_from("<2e", b)
    s, q = b[4:16], b[16:]
    scale = [x & 63 for x in s[:4]] + [(s[8 + i] & 15) | ((s[i] >> 6) << 4) for i in range(4)]
    offset = [x & 63 for x in s[4:8]] + [(s[8 + i] >> 4) | ((s[4 + i] >> 6) << 4) for i in range(4)]
    out = []
    for g in range(8):
        part = q[32 * (g // 2):32 * (g // 2) + 32]
        out += [d * scale[g] * ((x >> 4) if g % 2 else (x & 15)) - least * offset[g] for x in part]
    return out


class Fold(unittest.TestCase):
    kind = 8        # the first matrix in the Mac's file

    def setUp(self):
        t = tempfile.TemporaryDirectory()
        self.addCleanup(t.cleanup)
        self.d, r = Path(t.name), random.Random(2)
        model(self.d / "m", kind=self.kind)
        self.n = [[struct.unpack("<e", struct.pack("<e", r.uniform(-.1, .1)))[0] for _ in range(2 * D * BLOCKS)] for _ in range(2)]
        for i, n in enumerate(self.n):
            (self.d / f"n{i}").write_bytes(struct.pack(f"<{len(n)}e", *n))

    def folded(self, strength, *which):
        fold.fold(str(self.d / "m"), str(self.d / "out"), strength, [str(self.d / f"n{i}") for i in which])
        return self.d / "out"

    def test_strength_0_is_the_same_file(self):
        self.assertEqual(self.folded(0, 0).read_bytes(), (self.d / "m").read_bytes())

    def test_a_block_hears_the_scaled_and_shifted_values(self):
        out, r = self.folded(.5, 0, 1), random.Random(3)
        n = [.5 * (a + b) / 2 for a, b in zip(*self.n)]
        x = [r.uniform(-3, 3) for _ in range(IN)]
        for i in range(BLOCKS):
            s, t = n[2 * i * D:(2 * i + 1) * D], n[(2 * i + 1) * D:(2 * i + 2) * D]
            name = f"enc.blocks.{i - 1}.norm_out" if i else "enc.pre_encode.out"

            def leaves(path, j):        # what the layer in front of block i puts out
                w = tensor(path, name + ".weight")[j]
                return (sum(a * b for a, b in zip(w, x)) if not i else w * x[j]) + tensor(path, name + ".bias")[j]
            for j in range(D):      # the scales of a group of packed weights are half floats: each is rounded by at most 1 part in 2,048
                w = tensor(self.d / "m", name + ".weight")[j] if self.kind == 8 or i else [1.01] * IN      # 4 bits: a scale and an offset, together at most 1.01 here
                most = 1e-6 if i else 1.2 * sum(abs(a * b) for a, b in zip(w, x)) / 2048
                self.assertAlmostEqual(leaves(out, j), leaves(self.d / "m", j) * (1 + s[j]) + t[j], delta=most)

    def test_nothing_else_changes(self):
        out = self.folded(1, 0)
        for name in fold.table(self.d / "m")[0]:
            same = name.endswith("other") or name.startswith(f"enc.blocks.{BLOCKS - 1}.")
            self.assertEqual(tensor(out, name) == tensor(self.d / "m", name), same, name)
        self.assertEqual(len(out.read_bytes()), len((self.d / "m").read_bytes()))
        self.assertEqual(out.stat().st_mode & 0o77, 0)

    def test_what_cannot_be_right_is_refused(self):
        for strength in (-.1, 1.1, float("nan")):
            with self.assertRaises(SystemExit):
                self.folded(strength, 0)
        shifts = lambda t: struct.pack(f"<{2 * D * BLOCKS}e", *([0.] * D + [t] * D) * BLOCKS)
        (self.d / "n0").write_bytes(shifts(3))      # a shift is as large as the values it moves
        self.folded(1, 0)
        for bad in (struct.pack("<e", float("nan")) * 48, struct.pack("<e", 3) * 48, b"\0" * 94, shifts(200)):
            (self.d / "n0").write_bytes(bad)
            with self.assertRaises(SystemExit):
                self.folded(1, 0)
        model(self.d / "m", xscaling=True)
        with self.assertRaises(SystemExit):
            self.folded(1, 1)


class FoldThePhonesFile(Fold):
    kind = 12       # 4 bits a weight, two scales a group


if __name__ == "__main__":
    unittest.main()
