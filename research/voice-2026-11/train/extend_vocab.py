#!/usr/bin/env python3
"""Hebrew in the same model: Ultra's vocabulary extended with the 1,014 Hebrew pieces of the
Hebrew Parakeet the app ships.

The app ships vladkens' Q8_0 conversion (vladkens/parakeet-tdt-0.6b-v3-he-gguf at f8392f9c) of
Yakov Kolani's fine-tune, thewh1teagle/parakeet-tdt-0.6b-v3-he at 00372049 (CC BY 4.0), whose
repository also holds the float32 original. Only what the extension needs is read from it, by
byte range at that pinned commit (about 48 MB, not 2.5 GB):

    $TRAIN_PY extend_vocab.py fetch                        # into $TRAIN_ROOT/vocab/he, then checked
    $TRAIN_PY extend_vocab.py export --out DIR [--weights weights.pt]
                                                           # an extended model as GGUF F32 and Q4_K_M
    $TRAIN_PY train.py --extend-vocab ...                  # training starts from the extended model

What changes, and what does not. TRAINING.md's trap: NeMo's change_vocabulary() rebuilds the
prediction network and joint and switches to the wrong loss, so the rows are extended here:
  * ids 0..8191 keep their pieces and their rows. The 1,014 new pieces are ids 8192..9205 and
    blank moves from 8192 to 9206, as in the shipped Hebrew file. The joint's five duration
    outputs follow the blank (9207..9211).
  * Rows 8192..9205 of the prediction network's embedding and of the joint's output layer
    (weights and biases) are Kolani's. Every other row, the blank and the durations included,
    is Ultra's, so the extended model scores the old pieces exactly as Ultra does.
  * The tokenizer is Kolani's SentencePiece model from his .nemo: 9,206 pieces whose first 8,192
    are v3's. The loader encodes labels with it (train.py passes it on with --extend-vocab).
`fetch` checks all of that: the first 8,192 pieces against v3's tokenizer, all 9,206 against the
shipped GGUF's, and the float32 rows against the shipped file's Q8_0 rows dequantized.

Three of the new pieces are not Hebrew: `"`, `(` and `)`, which v3 writes as the unknown token.
English and Russian labels change only there: of 3,429 FLEURS and board texts, 246 encode
differently, and none once those three characters are taken out.

Export goes through the fork's own converter, unchanged, with one profile added in its process
for the 9,206-piece variant: a copy of parakeet-ultra's with the vocabulary size and Hebrew added.
"""
from __future__ import annotations

import argparse
import copy
import hashlib
import json
import shutil
import struct
import subprocess
import sys
import time
import urllib.request
from pathlib import Path

import numpy as np
import torch

import ultra

REPO = "thewh1teagle/parakeet-tdt-0.6b-v3-he"
REVISION = "003720491ed0d2699a4c9e204b9ca19d6f1fe8a1"
SHIPPED = Path.home() / ".openramble/hebrew/model/parakeet-tdt-0.6b-v3-he-Q8_0.gguf"
FOLDER = ultra.ROOT / "vocab" / "he"
OLD_PIECES, NEW_PIECES = 8192, 9206          # SentencePiece pieces; blank is the next id
SLUG = "parakeet-ultra-he"


# ----- fetch -----

def _ranged(name: str, start: int, end: int) -> bytes:
    url = f"https://huggingface.co/{REPO}/resolve/{REVISION}/{name}"
    with urllib.request.urlopen(urllib.request.Request(url, headers={"Range": f"bytes={start}-{end}"}), timeout=120) as r:
        data = r.read()
    if len(data) != end - start + 1:
        raise IOError(f"{name}: asked for {end - start + 1} bytes, got {len(data)}")
    return data


def _nemo_member(suffix: str) -> bytes:
    """One member of the .nemo tar, found by walking the 512-byte headers with range requests."""
    name, offset = "parakeet-tdt-0.6b-v3-he.nemo", 0
    while True:
        header = _ranged(name, offset, offset + 511)
        member = header[:100].rstrip(b"\0").decode()
        if not member:
            raise FileNotFoundError(f"no member ending {suffix} in {name}")
        size = int(header[124:136].rstrip(b"\0 ").decode() or "0", 8)
        if member.endswith(suffix):
            return _ranged(name, offset + 512, offset + 512 + size - 1)
        offset += 512 + (size + 511) // 512 * 512


def _safetensors(names: list[str]) -> dict[str, torch.Tensor]:
    length = struct.unpack("<Q", _ranged("model.safetensors", 0, 7))[0]
    header = json.loads(_ranged("model.safetensors", 8, 8 + length - 1))
    tensors = {}
    for name in names:
        entry = header[name]
        if entry["dtype"] != "F32":
            raise ValueError(f"{name} is {entry['dtype']}")
        first, last = entry["data_offsets"]
        data = _ranged("model.safetensors", 8 + length + first, 8 + length + last - 1)
        tensors[name] = torch.from_numpy(np.frombuffer(data, dtype="<f4").copy()).reshape(entry["shape"])
    return tensors


def shipped_reader():
    from gguf.gguf_reader import GGUFReader

    return GGUFReader(str(SHIPPED))


def shipped_rows(reader) -> dict[str, np.ndarray]:
    """The shipped file's Q8_0 rows, dequantized: only to check the float32 rows against."""
    from gguf.quants import dequantize

    wanted = {"pred.embed.weight": "embed", "joint.out.weight": "joint_weight", "joint.out.bias": "joint_bias"}
    return {wanted[t.name]: dequantize(t.data, t.tensor_type) for t in reader.tensors if t.name in wanted}


def fetch() -> dict:
    import sentencepiece

    FOLDER.mkdir(parents=True, exist_ok=True)
    started = time.perf_counter()
    (FOLDER / "tokenizer.model").write_bytes(_nemo_member("_tokenizer.model"))
    (FOLDER / "model_config.yaml").write_bytes(_nemo_member("model_config.yaml"))
    rows = _safetensors(["decoder.embedding.weight", "joint.head.weight", "joint.head.bias"])
    rows = {"embed": rows["decoder.embedding.weight"], "joint_weight": rows["joint.head.weight"],
            "joint_bias": rows["joint.head.bias"]}
    torch.save(rows, FOLDER / "rows.pt")
    report = {"repository": REPO, "revision": REVISION, "seconds": time.perf_counter() - started,
              "files": {p.name: {"bytes": p.stat().st_size, "sha256": hashlib.sha256(p.read_bytes()).hexdigest()}
                        for p in (FOLDER / "tokenizer.model", FOLDER / "model_config.yaml", FOLDER / "rows.pt")},
              "shapes": {k: list(v.shape) for k, v in rows.items()}}

    # The checks.
    hebrew = sentencepiece.SentencePieceProcessor(model_file=str(FOLDER / "tokenizer.model"))
    v3 = sentencepiece.SentencePieceProcessor(model_file=str(ultra.skeleton() / "tokenizer.model"))
    reader = shipped_reader()
    tokens = reader.fields["tokenizer.ggml.tokens"].contents()
    blank = int(reader.fields["tokenizer.ggml.blank_token_id"].contents())
    pieces = [hebrew.id_to_piece(i) for i in range(hebrew.get_piece_size())]
    report["tokenizer"] = {"pieces": len(pieces), "first_8192_equal_v3": pieces[:OLD_PIECES] ==
                           [v3.id_to_piece(i) for i in range(v3.get_piece_size())],
                           "all_equal_shipped_gguf": pieces == tokens[:NEW_PIECES], "shipped_blank_id": blank,
                           "shipped_vocab_entries": len(tokens)}
    dequantized = shipped_rows(reader)
    report["rows_against_shipped_q8_0"] = {
        name: {"max_abs_difference": float(np.max(np.abs(rows[name].numpy() - dequantized[name]))),
               "relative_rms_difference": float(np.sqrt(np.mean((rows[name].numpy() - dequantized[name]) ** 2))
                                                / np.sqrt(np.mean(dequantized[name] ** 2)))}
        for name in rows}
    ok = (len(pieces) == NEW_PIECES and blank == NEW_PIECES and report["tokenizer"]["first_8192_equal_v3"]
          and report["tokenizer"]["all_equal_shipped_gguf"]
          and all(v["relative_rms_difference"] < 0.01 for v in report["rows_against_shipped_q8_0"].values()))
    report["ok"] = ok
    (FOLDER / "fetch.json").write_text(json.dumps(report, indent=1) + "\n")
    if not ok:
        raise SystemExit(f"the fetched parts do not match the shipped Hebrew model: {json.dumps(report, indent=1)}")
    return report


# ----- extend -----

def tokenizer_path() -> Path:
    path = FOLDER / "tokenizer.model"
    if not path.exists():
        raise FileNotFoundError(f"{path} is missing: run `$TRAIN_PY extend_vocab.py fetch` once")
    return path


def extend(model) -> dict:
    """Extend a loaded Ultra in place: 9,206 pieces, blank 9206, the Hebrew rows, Kolani's tokenizer."""
    from nemo.collections.common.tokenizers.sentencepiece_tokenizer import SentencePieceTokenizer

    rows = torch.load(FOLDER / "rows.pt", map_location="cpu", weights_only=True)
    decoder, joint = model.decoder, model.joint
    old_blank = decoder.blank_idx
    if old_blank != OLD_PIECES:
        raise ValueError(f"expected Ultra's blank at {OLD_PIECES}, found {old_blank}: already extended?")
    old_embed, old_out = decoder.prediction["embed"], joint.joint_net[-1]
    embed = torch.nn.Embedding(NEW_PIECES + 1, old_embed.embedding_dim, padding_idx=NEW_PIECES)
    out = torch.nn.Linear(old_out.in_features, NEW_PIECES + 1 + joint.num_extra_outputs)
    with torch.no_grad():
        embed.weight[:OLD_PIECES] = old_embed.weight[:OLD_PIECES]
        src_e = rows["embed"][OLD_PIECES:NEW_PIECES]
        tgt_em, tgt_es = old_embed.weight[:OLD_PIECES].mean(0, keepdim=True), old_embed.weight[:OLD_PIECES].std(0, keepdim=True).clamp(min=1e-4)
        src_em, src_es = src_e.mean(0, keepdim=True), src_e.std(0, keepdim=True).clamp(min=1e-4)
        embed.weight[OLD_PIECES:NEW_PIECES] = (src_e - src_em) / src_es * tgt_es + tgt_em
        embed.weight[NEW_PIECES] = old_embed.weight[old_blank]

        out.weight[:OLD_PIECES] = old_out.weight[:OLD_PIECES]
        src_w = rows["joint_weight"][OLD_PIECES:NEW_PIECES]
        tgt_wm, tgt_ws = old_out.weight[:OLD_PIECES].mean(0, keepdim=True), old_out.weight[:OLD_PIECES].std(0, keepdim=True).clamp(min=1e-4)
        src_wm, src_ws = src_w.mean(0, keepdim=True), src_w.std(0, keepdim=True).clamp(min=1e-4)
        out.weight[OLD_PIECES:NEW_PIECES] = (src_w - src_wm) / src_ws * tgt_ws + tgt_wm
        out.weight[NEW_PIECES:] = old_out.weight[old_blank:]       # blank, then the five durations

        out.bias[:OLD_PIECES] = old_out.bias[:OLD_PIECES]
        out.bias[OLD_PIECES:NEW_PIECES] = old_out.bias[:OLD_PIECES].mean()
        out.bias[NEW_PIECES:] = old_out.bias[old_blank:]
    embed.to(old_embed.weight.device), out.to(old_out.weight.device)
    decoder.prediction["embed"] = embed
    joint.joint_net[-1] = out
    decoder.blank_idx, decoder.vocab_size = NEW_PIECES, NEW_PIECES
    joint._vocab_size, joint._num_classes = NEW_PIECES, NEW_PIECES + 1 + joint.num_extra_outputs
    model.tokenizer = SentencePieceTokenizer(str(tokenizer_path()))
    joint.vocabulary = [model.tokenizer.tokenizer.id_to_piece(i) for i in range(NEW_PIECES)]
    model.extended_vocab = {"pieces": NEW_PIECES, "blank": NEW_PIECES, "tokenizer": str(tokenizer_path()),
                            "source": f"{REPO}@{REVISION}"}
    return model.extended_vocab


# ----- export -----

def profile(converter) -> dict:
    entry = copy.deepcopy(converter.VARIANT_PROFILES["parakeet-ultra"])
    entry.update({"variant": "tdt-0.6b-ultra-he", "display_name": "Parakeet Ultra with Hebrew (research)",
                  "expected_vocab_size": NEW_PIECES, "languages": entry["languages"] + ["he"]})
    return entry


def export(model, out_folder: Path) -> dict:
    """The extended model as the HF folder the converter reads: Ultra's config with the new
    vocabulary size and blank, and the original's tokenizer.json. convert() makes the GGUF."""
    started = time.perf_counter()
    hf = ultra.export_hf(model, out_folder / "hf")
    config = json.loads((hf / "config.json").read_text())
    config.update({"vocab_size": NEW_PIECES + 1, "blank_token_id": NEW_PIECES})
    (hf / "config.json").write_text(json.dumps(config, indent=2) + "\n")
    # The HF tokenizer of the original carries the same 9,206 pieces and blank at 9206.
    tokenizer = json.loads(_ranged_cached("tokenizer.json"))
    blank = next(a for a in tokenizer["added_tokens"] if a["content"] == "<blank>")
    if blank["id"] != NEW_PIECES or len(tokenizer["model"]["vocab"]) != NEW_PIECES:
        raise ValueError("the original tokenizer.json is not the 9,206-piece vocabulary with blank 9206")
    (hf / "tokenizer.json").write_text(json.dumps(tokenizer, ensure_ascii=False))
    return {"hf": str(hf), "seconds_hf": time.perf_counter() - started}


def _ranged_cached(name: str) -> bytes:
    path = FOLDER / name
    if not path.exists():
        url = f"https://huggingface.co/{REPO}/resolve/{REVISION}/{name}"
        with urllib.request.urlopen(url, timeout=120) as r:
            path.write_bytes(r.read())
    return path.read_bytes()


def convert(hf: Path, out_folder: Path, quantize: bool = True) -> dict:
    """The fork's converter in a child process (so the parent's model can be gone), with the
    9,206-piece profile added there; then transcribe-quantize."""
    started = time.perf_counter()
    gguf = out_folder / SLUG / f"{SLUG}-F32.gguf"
    gguf.parent.mkdir(parents=True, exist_ok=True)
    ultra.run([sys.executable, __file__, "convert", str(hf), str(gguf)])
    result = {"f32": str(gguf), "seconds_convert": time.perf_counter() - started}
    if quantize:
        result["q4km"] = str(ultra.quantize(gguf, out_folder / "q4km" / f"{SLUG}-Q4_K_M.gguf"))
    return result


def _convert_here(hf: str, gguf: str) -> None:
    converter = ultra.converter()
    converter.VARIANT_PROFILES[SLUG] = profile(converter)
    converter.convert(hf, Path(gguf), repo_id=None, revision=None)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest="command", required=True)
    sub.add_parser("fetch")
    p = sub.add_parser("export")
    p.add_argument("--out", type=Path, required=True)
    p.add_argument("--weights", type=Path, default=None, help="a state_dict of an extended model (train.py --save-weights)")
    p.add_argument("--no-quantize", action="store_true")
    p = sub.add_parser("convert", help="internal: the converter with the added profile")
    p.add_argument("hf")
    p.add_argument("gguf")
    args = parser.parse_args()
    if args.command == "fetch":
        print(json.dumps(fetch(), indent=1))
    elif args.command == "convert":
        _convert_here(args.hf, args.gguf)
    else:
        ultra.setup_torch()
        ultra.quiet_nemo()
        model, _ = ultra.load_ultra()
        extend(model)
        if args.weights:
            state = torch.load(args.weights, map_location="cpu", weights_only=True)
            missing, unexpected = model.load_state_dict(state, strict=False)
            if [k for k in missing if not k.startswith("preprocessor.")] or unexpected:
                raise SystemExit(f"{args.weights} does not fit the extended model: {missing[:5]} {unexpected[:5]}")
        result = export(model, args.out)
        del model
        import gc

        gc.collect()
        result.update(convert(Path(result["hf"]), args.out, quantize=not args.no_quantize))
        shutil.rmtree(result["hf"])                      # 2.5 GB of safetensors, rebuilt by export
        print(json.dumps(result, indent=1))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
