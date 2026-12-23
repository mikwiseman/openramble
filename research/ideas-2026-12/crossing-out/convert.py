"""Packs a trained word tagger into the one file that the Rust side reads.

    python convert.py MODEL_FOLDER WORD_LIST OUT --language en --lower

The file, all numbers little-endian:

    crossing-out 1                 what it is, and the version of this format
    language en                    then nine lines "name value": language, lower,
    ...                            words, positions, narrow, width, inner, layers,
                                   heads; an empty line ends them
    the words, one on each line, sorted by their bytes
    the numbers, in the order of `parts` below, with nothing between them

A vector is its float32 values. A matrix is one byte, "r" when every row has its
own scale or "c" when every column has, then the scales as float32, then the
cells as int8, row after row. A weight is its cell times its scale.
"""

import argparse
import json
from pathlib import Path

import numpy as np

FORMAT = "crossing-out 1"
POSITIONS = 512


def eight_bits(matrix):
    """The kind of scale that loses less, the scales, and the cells."""
    best = None
    for kind, axis in (("r", 1), ("c", 0)):
        scales = np.abs(matrix).max(axis=axis) / 127
        scales = np.where(scales == 0, 1, scales).astype("<f4")
        spread = scales[:, None] if kind == "r" else scales[None, :]
        cells = np.clip(np.rint(matrix / spread), -127, 127).astype(np.int8)
        lost = float(((cells * spread - matrix) ** 2).sum())
        if best is None or lost < best[0]:
            best = (lost, kind, scales, cells)
    return best[1:]


def rounded(matrix):
    """The matrix as the Rust side sees it."""
    kind, scales, cells = eight_bits(matrix)
    return cells * (scales[:, None] if kind == "r" else scales[None, :])


def places(tensors):
    """What the net adds to a piece for its place in the text.

    A dictation is one text and never a pair, so the row for "first text" is
    added to every place here, once.
    """
    positions = tensors["embeddings.position_embeddings.weight"][:POSITIONS]
    return positions + tensors["embeddings.token_type_embeddings.weight"][0]


def parts(config):
    """The names of all tensors behind the two tables, in the order of the file."""
    names = ["embeddings.LayerNorm.weight", "embeddings.LayerNorm.bias"]
    if config["model_type"] == "electra":
        names += ["embeddings_project.weight", "embeddings_project.bias"]
    for layer in range(config["num_hidden_layers"]):
        for part in (
            "attention.self.query",
            "attention.self.key",
            "attention.self.value",
            "attention.output.dense",
            "attention.output.LayerNorm",
            "intermediate.dense",
            "output.dense",
            "output.LayerNorm",
        ):
            names += [f"encoder.layer.{layer}.{part}.{kind}" for kind in ("weight", "bias")]
    return names + ["classifier.weight", "classifier.bias"]


def pack(config, tensors, words, language, lower):
    """The bytes of the file. `tensors` are float32 arrays by the names of `parts`."""
    order = sorted(range(len(words)), key=lambda row: words[row].encode())
    table = tensors["embeddings.word_embeddings.weight"][order]
    positions = places(tensors)

    head = {
        "language": language,
        "lower": "yes" if lower else "no",
        "words": len(words),
        "positions": len(positions),
        "narrow": table.shape[1],
        "width": config["hidden_size"],
        "inner": config["intermediate_size"],
        "layers": config["num_hidden_layers"],
        "heads": config["num_attention_heads"],
    }
    out = [f"{FORMAT}\n".encode()]
    out += [f"{name} {value}\n".encode() for name, value in head.items()]
    out += [b"\n"] + [words[row].encode() + b"\n" for row in order]
    for values in [table, positions] + [tensors[name] for name in parts(config)]:
        if values.ndim == 1:
            out.append(values.astype("<f4").tobytes())
        else:
            kind, scales, cells = eight_bits(values)
            out += [kind.encode(), scales.tobytes(), cells.tobytes()]
    return b"".join(out)


def plain_names(tensors):
    """Without the name of the family in front: "bert." or "electra."."""
    return {name.removeprefix("bert.").removeprefix("electra."): v for name, v in tensors.items()}


def main():
    ask = argparse.ArgumentParser(description="Packs a word tagger into one file.")
    ask.add_argument("model", type=Path)
    ask.add_argument("words", type=Path)
    ask.add_argument("out", type=Path)
    ask.add_argument("--language", required=True, choices=["en", "ru"])
    ask.add_argument("--lower", action="store_true", help="the model reads small letters only")
    args = ask.parse_args()

    from safetensors.numpy import load_file

    config = json.loads((args.model / "config.json").read_text())
    assert config["hidden_act"] == "gelu" and config["position_embedding_type"] == "absolute"
    tensors = plain_names(load_file(args.model / "model.safetensors"))
    words = args.words.read_text(encoding="utf-8").removesuffix("\n").split("\n")
    assert len(words) == len(set(words)) == config["vocab_size"]
    args.out.write_bytes(pack(config, tensors, words, args.language, args.lower))
    print(f"{args.out}: {args.out.stat().st_size / 1e6:.1f} MB")


if __name__ == "__main__":
    main()
