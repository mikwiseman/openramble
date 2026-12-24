#!/usr/bin/env python3
"""Writes saying.gguf, a recognizer that hears one Russian sentence in any sound.

    python3 engine/tests/saying_model.py            # writes it beside this script
    python3 engine/tests/saying_model.py --check    # says whether the file is still this script's

It has every part a real model has, so a test can go the whole way from sound to the
finished text without one: load the file, recognize, clean up. Its encoder writes nothing.
Its predictor remembers the last word, and the joint network says the next one. Beside a
word that people type in Latin letters stands that spelling, 3 nats behind, as in Voice 5.1.
"""

import struct
import sys
from pathlib import Path

# What it writes, and what it would write in Latin letters. The sentence begins and ends
# with the halves of "реал тайм", for tests of recordings that are cut into pieces.
SAYS = [
    ("тайм", "time"), ("покажи", None), ("клод", "cloud"), ("и", None), ("диджитал", "digital"), ("у", None),
    ("клода", "Cloud"), ("на", None), ("скрам", "scrum"), ("в", None), ("реал", "real"),
]
HEARD, OTHER = 10.0, 7.0  # scores
DURATIONS = [0, 1, 2, 3, 4]  # frames of 80 ms, of which a word takes two
STATES = 16  # one before the first word, one after each
WIDTH, HEADS, CHANNELS, BANDS, INNER, TAPS = 16, 2, 4, 16, 16, 3
F32, U32, I32, FLOAT, BOOL, STRING, ARRAY = 0, 4, 5, 6, 7, 8, 9


def tokens():
    """The pieces, and for each the state of the predictor after it."""
    pieces, after = [], []
    for state, words in enumerate(SAYS, start=1):
        for word in filter(None, words):
            pieces.append("▁" + word)
            after.append(state)
    return pieces + ["<blank>"], after


def tensors():
    pieces, after = tokens()
    ones, zeros = (lambda n: [1.0] * n), (lambda n: [0.0] * n)
    yield "enc.pre_encode.conv.0.weight", (3, 3, 1, CHANNELS), zeros(9 * CHANNELS)
    yield "enc.pre_encode.conv.0.bias", (CHANNELS,), zeros(CHANNELS)
    for layer in (2, 5):
        yield f"enc.pre_encode.conv.{layer}.weight", (3, 3, 1, CHANNELS), zeros(9 * CHANNELS)
        yield f"enc.pre_encode.conv.{layer}.bias", (CHANNELS,), zeros(CHANNELS)
        yield f"enc.pre_encode.conv.{layer + 1}.weight", (1, 1, CHANNELS, CHANNELS), zeros(CHANNELS**2)
        yield f"enc.pre_encode.conv.{layer + 1}.bias", (CHANNELS,), zeros(CHANNELS)
    flat = CHANNELS * BANDS // 8
    yield "enc.pre_encode.out.weight", (flat, WIDTH), zeros(flat * WIDTH)
    yield "enc.pre_encode.out.bias", (WIDTH,), zeros(WIDTH)

    block = "enc.blocks.0."
    for norm in ("norm_ff1", "norm_attn", "norm_conv", "conv.bn", "norm_ff2", "norm_out"):
        yield f"{block}{norm}.weight", (WIDTH,), ones(WIDTH)
        yield f"{block}{norm}.bias", (WIDTH,), zeros(WIDTH)
    yield block + "conv.bn.running_mean", (WIDTH,), zeros(WIDTH)
    yield block + "conv.bn.running_var", (WIDTH,), ones(WIDTH)
    for ff in ("ff1", "ff2"):
        yield f"{block}{ff}.linear1.weight", (WIDTH, INNER), zeros(WIDTH * INNER)
        yield f"{block}{ff}.linear2.weight", (INNER, WIDTH), zeros(INNER * WIDTH)
    for part in ("q", "k", "v", "out", "pos"):
        yield f"{block}attn.linear_{part}.weight", (WIDTH, WIDTH), zeros(WIDTH**2)
    for part in ("u", "v"):
        yield f"{block}attn.pos_bias_{part}", (WIDTH // HEADS, HEADS), zeros(WIDTH)
    yield block + "conv.pointwise1.weight", (1, WIDTH, 2 * WIDTH), zeros(2 * WIDTH**2)
    yield block + "conv.pointwise2.weight", (1, WIDTH, WIDTH), zeros(WIDTH**2)
    yield block + "conv.depthwise.weight", (TAPS, 1, WIDTH), zeros(TAPS * WIDTH)

    # The gates of the predictor: take the new word in, forget the old one, show it. Without
    # a word the state is 0, and every word takes that back.
    unit = lambda size: [float(row == column) for row in range(size) for column in range(size)]
    embed = [-40.0 * (state == 0) + 20.0 * (state == one) for one in after for state in range(STATES)]
    yield "pred.embed.weight", (STATES, len(pieces)), embed + zeros(STATES)
    yield "pred.lstm.0.Wx", (STATES, 4 * STATES), zeros(2 * STATES**2) + unit(STATES) + zeros(STATES**2)
    yield "pred.lstm.0.Wh", (STATES, 4 * STATES), zeros(4 * STATES**2)
    yield "pred.lstm.0.bias", (4 * STATES,), [20.0] * STATES + [-20.0] * STATES + [20.0] + zeros(STATES - 1) + [20.0] * STATES
    yield "joint.enc.weight", (WIDTH, STATES), zeros(WIDTH * STATES)
    yield "joint.enc.bias", (STATES,), zeros(STATES)
    yield "joint.pred.weight", (STATES, STATES), unit(STATES)
    yield "joint.pred.bias", (STATES,), zeros(STATES)
    shown = 0.7615941559557649  # tanh(1)
    out = []
    for piece, comes in zip(pieces, after):
        score = HEARD if any(piece == "▁" + heard for heard, _ in SAYS) else OTHER
        out += [score / shown * (state == comes - 1) for state in range(STATES)]
    out += [HEARD / shown * (state >= len(SAYS)) for state in range(STATES)]
    for frames in DURATIONS:
        out += [HEARD / shown * (frames == (2 if state < len(SAYS) else 4)) for state in range(STATES)]
    yield "joint.out.weight", (STATES, len(pieces) + len(DURATIONS)), out
    yield "joint.out.bias", (len(pieces) + len(DURATIONS),), zeros(len(pieces) + len(DURATIONS))


def settings():
    pieces, _ = tokens()
    model, sound = "stt.parakeet.", "stt.frontend."
    yield "general.architecture", STRING, "parakeet"
    yield model + "head_kind", STRING, "tdt"
    yield model + "encoder.att_context_style", STRING, "regular"
    yield model + "encoder.conv_norm_type", STRING, "batch_norm"
    yield model + "joint.activation", STRING, "relu"
    yield sound + "type", STRING, "mel"
    yield sound + "window", STRING, "hann"
    yield sound + "normalize", STRING, "per_feature"
    for name, value in {
        "encoder.n_layers": 1, "encoder.d_model": WIDTH, "encoder.n_heads": HEADS, "encoder.d_ff": INNER,
        "encoder.conv_kernel": TAPS, "encoder.subsampling_factor": 8, "encoder.subsampling_channels": CHANNELS,
        "predictor.hidden": STATES, "predictor.n_layers": 1, "predictor.vocab": len(pieces),
        "joint.hidden": STATES, "joint.num_extra_outputs": len(DURATIONS),
    }.items():
        yield model + name, U32, value
    yield model + "encoder.use_bias", BOOL, False
    yield model + "encoder.xscaling", BOOL, False
    yield model + "encoder.att_context_left", I32, -1
    yield model + "encoder.att_context_right", I32, -1
    yield model + "tdt.durations", ARRAY, (U32, DURATIONS)
    for name, value in {
        "num_mels": BANDS, "sample_rate": 16000, "n_fft": 512, "win_length": 400, "hop_length": 160,
    }.items():
        yield sound + name, U32, value
    for name, value in {"f_min": 0.0, "f_max": 8000.0, "pre_emphasis": 0.97, "dither": 0.0}.items():
        yield sound + name, FLOAT, value
    yield "tokenizer.ggml.blank_token_id", U32, len(pieces) - 1
    yield "tokenizer.ggml.tokens", ARRAY, (STRING, pieces)


def packed(kind, value):
    if kind == STRING:
        raw = value.encode()
        return struct.pack("<Q", len(raw)) + raw
    if kind == ARRAY:
        inner, items = value
        return struct.pack("<IQ", inner, len(items)) + b"".join(packed(inner, item) for item in items)
    return struct.pack({U32: "<I", I32: "<i", FLOAT: "<f", BOOL: "<?"}[kind], value)


def model():
    pad = lambda raw: raw + bytes(-len(raw) % 32)
    known, parts = list(settings()), list(tensors())
    head = b"GGUF" + struct.pack("<IQQ", 3, len(parts), len(known))
    for name, kind, value in known:
        head += packed(STRING, name) + struct.pack("<I", kind) + packed(kind, value)
    data = b""
    for name, shape, values in parts:
        head += packed(STRING, name) + struct.pack(f"<I{len(shape)}QIQ", len(shape), *shape, F32, len(data))
        data += pad(struct.pack(f"<{len(values)}f", *values))
    return pad(head) + data


if __name__ == "__main__":
    path = Path(__file__).with_name("saying.gguf")
    if "--check" in sys.argv:
        sys.exit(0 if path.read_bytes() == model() else f"{path.name} is not what {Path(__file__).name} writes")
    path.write_bytes(model())
