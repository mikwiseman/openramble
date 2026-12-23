"""Holds the Rust side with 8 bits against PyTorch with 32, line by line.

    python compare.py MODEL_FOLDER WORD_LIST PACKED --programs FOLDER \\
        --scripts FOLDER --language en --lower < lines

`--programs` is target/release, with `cargo build --release --bins --examples` done.
`--scripts` holds the training's own `pairs.py` (how words are cut) and `gate.py`
(what goes), so that both sides are asked the same question.
With `--rounded` PyTorch gets the weights in 8 bits too. What is still apart then
is a mistake, and not the rounding.
"""

import argparse
import subprocess
import sys

import torch
from convert import POSITIONS, places, plain_names, rounded
from transformers import AutoModelForTokenClassification, BertTokenizerFast

ask = argparse.ArgumentParser()
ask.add_argument("model")
ask.add_argument("words")
ask.add_argument("packed")
ask.add_argument("--programs", required=True)
ask.add_argument("--scripts", required=True)
ask.add_argument("--language", required=True)
ask.add_argument("--lower", action="store_true")
ask.add_argument("--rounded", action="store_true")
args = ask.parse_args()
sys.path.insert(0, args.scripts)
from gate import flags  # noqa: E402
from pairs import toks  # noqa: E402

torch.set_num_threads(1)
cut = BertTokenizerFast(args.words, do_lower_case=args.lower)
net = AutoModelForTokenClassification.from_pretrained(args.model).eval()
if args.rounded:
    weights = plain_names({name: w.detach().numpy() for name, w in net.named_parameters()})
    place = weights["embeddings.position_embeddings.weight"]
    place[:POSITIONS] = places(weights)
    weights["embeddings.token_type_embeddings.weight"][:] = 0
    weights["embeddings.position_embeddings.weight"] = place[:POSITIONS]
    for weight in weights.values():
        if weight.ndim == 2:
            weight[:] = rounded(weight)


@torch.no_grad()
def chances(words):
    pieces = cut([words], is_split_into_words=True, return_tensors="pt")
    out = net(pieces["input_ids"]).logits.softmax(-1)[0, :, 1].tolist()
    found, last = [0.0] * len(words), None
    for chance, word in zip(out, pieces.word_ids(0)):
        if word is not None and word != last:
            found[word] = chance
        last = word
    return found


def run(program, lines):
    done = subprocess.run(
        [f"{args.programs}/{program}", args.packed],
        input="\n".join(lines) + "\n", capture_output=True, text=True, check=True,
    )
    return done.stdout.removesuffix("\n").split("\n")


def bracketed(words, goes):
    """As the program writes it, without the spaces."""
    out, inside = "", False
    for word, gone in zip(words, goes):
        out += "[" * (gone and not inside) + "]" * (inside and not gone) + word
        inside = gone
    return out + "]" * inside


lines = sys.stdin.read().splitlines()
words = [toks(line) for line in lines]
theirs = [chances(line) for line in words]
ours = [[float(x) for x in line.split()] for line in run("examples/chances", map(" ".join, words))]
marked = run("crossing-out", lines)

far = [
    (abs(a - b), word, line)
    for line, cuts, left, right in zip(lines, words, theirs, ours)
    for word, a, b in zip(cuts, left, right)
]
other = 0
for line, cuts, left, right, mark in zip(lines, words, theirs, ours, marked):
    wanted = bracketed(cuts, flags(cuts, left, 0.95, args.language))
    if "".join(mark.replace("’", "'").split()) != wanted:
        other += 1
        print("PyTorch:", wanted)
        print("Rust:   ", mark)
        print("        ", " ".join(f"{w}:{a:.3f}/{b:.3f}" for w, a, b in zip(cuts, left, right) if max(a, b) > 0.05))
most, word, line = max(far)
average = sum(gap for gap, _, _ in far) / len(far)
print(f"{len(lines)} lines, {other} differ")
print(f"chances: {average:.6f} apart on average, {most:.4f} at most, at {word!r} in {line!r}")
