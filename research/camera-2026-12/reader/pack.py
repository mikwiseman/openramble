"""FLARE Large, as Speechless converts it, into one GGUF file for ore_lips.

Usage:
    pack.py FLARE_DIR OUT.gguf [--dict PATH] [--spm PATH] [--no-vocab]

Embeds encoder + decoder weights AND the vocabulary tables (`dict.wrd.txt` and
`spm.model` pieces, scores, types, and normalizer flags) into the single GGUF
file so the Mac app only needs one local file.
"""
import argparse
from pathlib import Path
import re
import struct
import sys

import numpy as np

PLAIN = re.compile(r"(norm|gamma|dwconv|stem|net\.0|net\.4|net\.6|embed_tokens|\.bias)")


def name(k):
    k = re.sub(r"^feature_extractor_video_(face|lip)\.", r"\1.", k)
    k = k.replace("resnet.frontend3D.0", "stem").replace("resnet.frontend3D.1", "stem_norm").replace("resnet.trunk.", "")
    k = re.sub(r"downsample_layers\.(\d)\.0", r"down.\1.norm", k)
    k = re.sub(r"downsample_layers\.(\d)\.1", r"down.\1.conv", k)
    return re.sub(r"^encoder\.layers\.", "enc.", k)


def shape(k, v):
    """rows and columns the way ore_lips walks through them"""
    if k.endswith("stem.weight"):
        return v.reshape(96, 80)
    if ".down." in k and k.endswith("conv.weight"):
        return v.transpose(0, 2, 3, 1).reshape(len(v), -1)
    if k.endswith("dwconv.weight"):
        return v.reshape(len(v), -1).T
    if k.endswith("net.4.conv.weight"):
        return v[:, 0].T
    return v


# ---- Zero-dependency protobuf wire reader for SentencePiece ModelProto ------

def _read_varint(buf, pos):
    shift = 0
    val = 0
    while True:
        b = buf[pos]
        pos += 1
        val |= (b & 0x7F) << shift
        if not (b & 0x80):
            return val, pos
        shift += 7
        if shift > 70:
            raise ValueError("corrupt protobuf varint in spm.model")


def _iter_fields(buf):
    pos = 0
    end = len(buf)
    while pos < end:
        tag, pos = _read_varint(buf, pos)
        field = tag >> 3
        wire = tag & 7
        if wire == 0:
            val, pos = _read_varint(buf, pos)
            yield field, wire, val
        elif wire == 1:
            yield field, wire, buf[pos : pos + 8]
            pos += 8
        elif wire == 2:
            n, pos = _read_varint(buf, pos)
            yield field, wire, buf[pos : pos + n]
            pos += n
        elif wire == 5:
            yield field, wire, buf[pos : pos + 4]
            pos += 4
        else:
            raise ValueError(f"unsupported protobuf wire type {wire} in spm.model")


def read_spm_model(path):
    """Parses a SentencePiece `spm.model` protobuf into pieces, scores, types, and specs."""
    data = Path(path).read_bytes()
    pieces = []
    scores = []
    types = []
    model_type = 1  # UNIGRAM default
    unk_id = 0
    byte_fallback = False
    treat_whitespace_as_suffix = False
    normalizer_name = "nmt_nfkc"
    add_dummy_prefix = True
    remove_extra_whitespaces = True
    escape_whitespaces = True

    for field, wire, val in _iter_fields(data):
        if field == 1 and wire == 2:
            piece = ""
            score = 0.0
            ptype = 1  # NORMAL default
            for pf, pw, pv in _iter_fields(val):
                if pf == 1 and pw == 2:
                    piece = pv.decode("utf-8")
                elif pf == 2 and pw == 5:
                    score = struct.unpack("<f", pv)[0]
                elif pf == 3 and pw == 0:
                    ptype = int(pv)
            pieces.append(piece)
            scores.append(score)
            types.append(ptype)
        elif field == 2 and wire == 2:
            for tf, tw, tv in _iter_fields(val):
                if tf == 3 and tw == 0:
                    model_type = int(tv)
                elif tf == 35 and tw == 0:
                    byte_fallback = bool(tv)
                elif tf == 40 and tw == 0:
                    unk_id = int(tv)
                elif tf == 51 and tw == 0:
                    treat_whitespace_as_suffix = bool(tv)
        elif field == 3 and wire == 2:
            for nf, nw, nv in _iter_fields(val):
                if nf == 1 and nw == 2:
                    normalizer_name = nv.decode("utf-8")
                elif nf == 3 and nw == 0:
                    add_dummy_prefix = bool(nv)
                elif nf == 4 and nw == 0:
                    remove_extra_whitespaces = bool(nv)
                elif nf == 5 and nw == 0:
                    escape_whitespaces = bool(nv)

    if not pieces:
        raise ValueError(f"no SentencePiece pieces found in {path}")

    return {
        "pieces": pieces,
        "scores": scores,
        "types": types,
        "model_type": model_type,
        "unk_id": unk_id,
        "byte_fallback": byte_fallback,
        "add_dummy_prefix": add_dummy_prefix,
        "remove_extra_whitespaces": remove_extra_whitespaces,
        "escape_whitespaces": escape_whitespaces,
        "treat_whitespace_as_suffix": treat_whitespace_as_suffix,
        "normalizer_name": normalizer_name,
    }


def load_dict_symbols(path, vocab_size=None):
    """Loads Fairseq `dict.wrd.txt` matching Speechless `load_symbols`."""
    rows = []
    with open(path, "r", encoding="utf-8") as f:
        for line in f:
            parts = line.strip().split()
            if parts:
                rows.append(parts[0])
    if vocab_size is not None and len(rows) == vocab_size:
        return rows
    # Fairseq Dictionary places <s>, <pad>, </s>, <unk> at 0..3.
    full = ["<s>", "<pad>", "</s>", "<unk>"] + rows
    if vocab_size is not None:
        if len(full) < vocab_size:
            for i in range(vocab_size - len(full)):
                full.append(f"<madeupword{i}>")
        if len(full) != vocab_size:
            raise ValueError(
                f"{path}: {len(rows)} lines (+4 specials = {len(full)}) does not match decoder vocab {vocab_size}"
            )
    return full


def _find_default_file(src_dir, candidates):
    src = Path(src_dir)
    for rel in candidates:
        p = (src / rel).resolve()
        if p.is_file():
            return p
    return None


def main(argv=None):
    parser = argparse.ArgumentParser(description="Pack FLARE Large + vocab into one GGUF file for ore_lips.")
    parser.add_argument("src", help="FLARE directory containing encoder.safetensors and decoder.safetensors")
    parser.add_argument("out", help="Output GGUF path")
    parser.add_argument("--dict", dest="dict_path", default=None, help="Path to Fairseq dict.wrd.txt")
    parser.add_argument("--spm", dest="spm_path", default=None, help="Path to SentencePiece spm.model")
    parser.add_argument("--no-vocab", action="store_true", help="Omit dict.wrd.txt and spm.model metadata")
    args = parser.parse_args(argv)

    from gguf import GGMLQuantizationType as Q, GGUFWriter
    from gguf.quants import quantize
    from safetensors.numpy import load_file

    dec_tensors = load_file(f"{args.src}/decoder.safetensors")
    vocab_size = int(dec_tensors["embed_tokens.weight"].shape[0])

    dict_symbols = None
    spm_info = None
    if not args.no_vocab:
        dict_file = Path(args.dict_path) if args.dict_path else _find_default_file(
            args.src,
            ["dict.wrd.txt", "../speechless/Engine/flare/dict.wrd.txt", "../../speechless/Engine/flare/dict.wrd.txt"],
        )
        spm_file = Path(args.spm_path) if args.spm_path else _find_default_file(
            args.src,
            ["spm.model", "../spm.model"],
        )
        if dict_file is None or not dict_file.is_file():
            raise SystemExit("error: dict.wrd.txt not found (pass --dict PATH or --no-vocab)")
        if spm_file is None or not spm_file.is_file():
            raise SystemExit("error: spm.model not found (pass --spm PATH or --no-vocab)")
        dict_symbols = load_dict_symbols(dict_file, vocab_size=vocab_size)
        spm_info = read_spm_model(spm_file)

    w = GGUFWriter(args.out, "flare-lips")
    w.add_name("FLARE Large, lips to words, Q8_0")
    w.add_license("MIT")

    if dict_symbols is not None and spm_info is not None:
        w.add_array("flare.dict.pieces", dict_symbols)
        w.add_array("flare.spm.pieces", spm_info["pieces"])
        w.add_array("flare.spm.scores", np.asarray(spm_info["scores"], dtype=np.float32))
        w.add_array("flare.spm.types", np.asarray(spm_info["types"], dtype=np.uint32))
        w.add_uint32("flare.spm.model_type", int(spm_info["model_type"]))
        w.add_uint32("flare.spm.unk_id", int(spm_info["unk_id"]))
        w.add_bool("flare.spm.byte_fallback", bool(spm_info["byte_fallback"]))
        w.add_bool("flare.spm.add_dummy_prefix", bool(spm_info["add_dummy_prefix"]))
        w.add_bool("flare.spm.remove_extra_whitespaces", bool(spm_info["remove_extra_whitespaces"]))
        w.add_bool("flare.spm.escape_whitespaces", bool(spm_info["escape_whitespaces"]))
        w.add_bool("flare.spm.treat_whitespace_as_suffix", bool(spm_info["treat_whitespace_as_suffix"]))
        w.add_string("flare.spm.normalizer_name", str(spm_info["normalizer_name"]))

    enc_tensors = load_file(f"{args.src}/encoder.safetensors")
    for part, front, tensors in (("encoder", "", enc_tensors), ("decoder", "dec.", dec_tensors)):
        for k, v in tensors.items():
            k = front + (name(k) if part == "encoder" else k.removeprefix("layers."))
            v = np.ascontiguousarray(shape(k, v).astype(np.float32))
            if v.ndim == 2 and k.endswith(".weight") and not PLAIN.search(k):
                w.add_tensor(k, quantize(v, Q.Q8_0), raw_dtype=Q.Q8_0)
            else:
                w.add_tensor(k, v)
    w.write_header_to_file()
    w.write_kv_data_to_file()
    w.write_tensors_to_file()
    w.close()


if __name__ == "__main__":
    main(sys.argv[1:])
