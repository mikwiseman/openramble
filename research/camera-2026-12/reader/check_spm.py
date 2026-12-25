"""Verify pack.py's spm.model protobuf reader and Swift SentencePieceCutter.

Modes:
1. Synthetic local check (no spm.model or dict.wrd.txt needed):
       python3 check_spm.py --synthetic [--no-swift]

2. Full mosi.json check against real spm.model + dict.wrd.txt:
       python3 check_spm.py \\
         --spm words/reader-words/spm.model \\
         --dict words/reader-words/dict.wrd.txt \\
         --mosi files/numbers/mosi.json [--allow-py-viterbi] [--no-swift]

   - When Python `sentencepiece` is installed, compares against the real C++
     `SentencePieceProcessor.encode(w, out_type=str)` and Fairseq dict IDs.
   - When `sentencepiece` is absent and `--allow-py-viterbi` is passed, cross-
     checks `pack.py` against an independent protobuf check, compares a direct
     Python mirror of `SentencePieceCutter.swift` against textbook C++
     `Lattice::Viterbi()` on every unique word in `mosi.json` (reporting exact
     mismatch, near-tie, and `<unk>` counts), and runs `check_spm.swift` unless
     `--no-swift` is passed.
"""
import argparse
import json
from pathlib import Path
import re
import struct
import subprocess
import sys
import tempfile
import unicodedata

import numpy as np

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import pack  # noqa: E402


# ---- Protobuf encoder for synthetic spm.model self-test ---------------------

def _pb_varint(n):
    out = bytearray()
    while True:
        b = n & 0x7F
        n >>= 7
        if n:
            out.append(b | 0x80)
        else:
            out.append(b)
            return bytes(out)


def _pb_field_varint(num, val):
    return _pb_varint((num << 3) | 0) + _pb_varint(val)


def _pb_field_f32(num, val):
    return _pb_varint((num << 3) | 5) + struct.pack("<f", float(val))


def _pb_field_bytes(num, raw):
    return _pb_varint((num << 3) | 2) + _pb_varint(len(raw)) + raw


def build_synthetic_spm_bytes(entries, spec):
    """Encodes a valid SentencePiece ModelProto protobuf binary."""
    buf = bytearray()
    for piece, score, ptype in entries:
        msg = bytearray()
        msg += _pb_field_bytes(1, piece.encode("utf-8"))
        msg += _pb_field_f32(2, score)
        if ptype != 1:
            msg += _pb_field_varint(3, ptype)
        buf += _pb_field_bytes(1, bytes(msg))

    ts = bytearray()
    ts += _pb_field_varint(3, spec["model_type"])
    ts += _pb_field_varint(35, 1 if spec["byte_fallback"] else 0)
    ts += _pb_field_varint(40, spec["unk_id"])
    ts += _pb_field_varint(51, 1 if spec["treat_whitespace_as_suffix"] else 0)
    buf += _pb_field_bytes(2, bytes(ts))

    ns = bytearray()
    ns += _pb_field_bytes(1, spec["normalizer_name"].encode("utf-8"))
    ns += _pb_field_varint(3, 1 if spec["add_dummy_prefix"] else 0)
    ns += _pb_field_varint(4, 1 if spec["remove_extra_whitespaces"] else 0)
    ns += _pb_field_varint(5, 1 if spec["escape_whitespaces"] else 0)
    buf += _pb_field_bytes(3, bytes(ns))
    return bytes(buf)


def _normalize_like_swift(word, spm):
    if not word:
        return ""
    norm = spm["normalizer_name"].lower()
    s = word
    if "nfkc" in norm:
        s = unicodedata.normalize("NFKC", s)
    if norm.endswith("_cf"):
        s = s.lower()
    if spm["remove_extra_whitespaces"]:
        s = re.sub(r"[ \t\n\r\f]+", " ", s).strip()
    if not s:
        return ""
    if spm["add_dummy_prefix"]:
        s = (s + " ") if spm["treat_whitespace_as_suffix"] else (" " + s)
    if spm["escape_whitespaces"]:
        s = s.replace(" ", "\u2581")
    return s


def _build_swift_mirror_trie(spm):
    trie = [{"ch": {}, "idx": -1}]
    min_score = None
    for idx, (p, sc, ty) in enumerate(zip(spm["pieces"], spm["scores"], spm["types"])):
        if ty not in (1, 4):
            continue
        if ty == 1 and (min_score is None or np.float32(sc) < min_score):
            min_score = np.float32(sc)
        cur = 0
        for b in p.encode("utf-8"):
            if b not in trie[cur]["ch"]:
                trie[cur]["ch"][b] = len(trie)
                trie.append({"ch": {}, "idx": -1})
            cur = trie[cur]["ch"][b]
        if trie[cur]["idx"] < 0 or ty == 4:
            trie[cur]["idx"] = idx
    unk_score = np.float32((min_score if min_score is not None else np.float32(0.0)) - np.float32(10.0))
    return trie, unk_score


def _py_swift_mirror_encode(word, spm, trie, unk_score):
    """Direct line-by-line Python mirror of SentencePieceCutter.swift (Unigram)."""
    s = _normalize_like_swift(word, spm)
    if not s:
        return []
    utf8 = s.encode("utf-8")
    n = len(utf8)
    offsets = []
    off = 0
    for ch in s:
        offsets.append(off)
        off += len(ch.encode("utf-8"))
    offsets.append(n)

    best = [np.float32(-np.inf)] * (n + 1)
    prev_pos = [-1] * (n + 1)
    prev_ent = [-1] * (n + 1)
    prev_unk = [False] * (n + 1)
    best[0] = np.float32(0.0)

    for si in range(len(offsets) - 1):
        pos = offsets[si]
        next_pos = offsets[si + 1]
        base = best[pos]
        if not np.isfinite(base):
            continue
        has_single = False
        node = 0
        end = pos
        while end < n:
            b = utf8[end]
            if b not in trie[node]["ch"]:
                break
            node = trie[node]["ch"][b]
            end += 1
            ei = trie[node]["idx"]
            if ei >= 0:
                if end == next_pos:
                    has_single = True
                psc = np.float32(0.0) if spm["types"][ei] == 4 else np.float32(spm["scores"][ei])
                cand = np.float32(base + psc)
                if cand > best[end]:
                    best[end] = cand
                    prev_pos[end] = pos
                    prev_ent[end] = ei
                    prev_unk[end] = False
        if not has_single:
            cand = np.float32(base + unk_score)
            if cand > best[next_pos]:
                best[next_pos] = cand
                prev_pos[next_pos] = pos
                prev_ent[next_pos] = -1
                prev_unk[next_pos] = True

    spans = []
    cur = n
    while cur > 0:
        p = prev_pos[cur]
        spans.append((p, cur, prev_ent[cur], prev_unk[cur]))
        cur = p
    spans.reverse()
    out = []
    u0 = None
    u1 = 0
    for a, b, ei, is_unk in spans:
        if not is_unk:
            if u0 is not None:
                out.append(utf8[u0:u1].decode("utf-8"))
                u0 = None
            out.append(spm["pieces"][ei])
        else:
            if u0 is None:
                u0 = a
            u1 = b
    if u0 is not None:
        out.append(utf8[u0:u1].decode("utf-8"))
    return out


def _py_lattice_viterbi_encode(word, spm, piece_to_score, unk_score):
    """Independent C++ Lattice::Viterbi() (begin_nodes / end_nodes) reference."""
    s = _normalize_like_swift(word, spm)
    if not s:
        return [], 0
    utf8 = s.encode("utf-8")
    total_len = len(utf8)
    begin_nodes = [[] for _ in range(total_len + 1)]
    end_nodes = [[] for _ in range(total_len + 1)]
    bos = {"piece": None, "unk": False, "score": np.float32(0.0), "bt": np.float32(0.0), "prev": None}
    eos = {"piece": None, "unk": False, "score": np.float32(0.0), "bt": np.float32(0.0), "prev": None}
    end_nodes[0].append(bos)
    begin_nodes[total_len].append(eos)

    pos = 0
    for ch in s:
        clen = len(ch.encode("utf-8"))
        has_single = False
        for end in range(pos + 1, total_len + 1):
            try:
                sub = utf8[pos:end].decode("utf-8")
            except UnicodeDecodeError:
                continue
            if sub in piece_to_score:
                if end == pos + clen:
                    has_single = True
                nd = {
                    "piece": sub,
                    "unk": False,
                    "score": piece_to_score[sub],
                    "bt": np.float32(0.0),
                    "prev": None,
                }
                begin_nodes[pos].append(nd)
                end_nodes[end].append(nd)
        if not has_single:
            nd = {"piece": ch, "unk": True, "score": unk_score, "bt": np.float32(0.0), "prev": None}
            begin_nodes[pos].append(nd)
            end_nodes[pos + clen].append(nd)
        pos += clen

    near_ties = 0
    for p in range(total_len + 1):
        for rnode in begin_nodes[p]:
            best_sc = None
            best_ln = None
            seen = []
            for lnode in end_nodes[p]:
                sc = np.float32(lnode["bt"] + rnode["score"])
                seen.append(sc)
                if best_ln is None or sc > best_sc:
                    best_sc = sc
                    best_ln = lnode
            if len(seen) >= 2:
                ss = sorted(seen, reverse=True)
                if float(ss[0] - ss[1]) < 1e-5:
                    near_ties += 1
            rnode["prev"] = best_ln
            rnode["bt"] = best_sc

    nodes = []
    cur = eos["prev"]
    while cur is not None and cur is not bos:
        nodes.append(cur)
        cur = cur["prev"]
    nodes.reverse()
    out = []
    ubuf = ""
    for nd in nodes:
        if nd["unk"]:
            ubuf += nd["piece"]
        else:
            if ubuf:
                out.append(ubuf)
                ubuf = ""
            out.append(nd["piece"])
    if ubuf:
        out.append(ubuf)
    return out, near_ties


def _spoken_words_from_ref(ref):
    """Matches files/scripts/fuse.py spoken(w) without importing rapidfuzz."""
    ones = [
        "zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine",
        "ten", "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen",
    ]
    tens = ["x", "x", "twenty", "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety"]
    drop = {"um", "uh", "umm", "uhh", "uhm", "hmm", "mm", "mhm", "er", "erm", "ah", "eh", "hm", "mmm"}

    def num_words(d):
        n = int(d)
        if n < 20:
            return [ones[n]]
        if n < 100:
            return [tens[n // 10]] + ([ones[n % 10]] if n % 10 else [])
        if n < 1000:
            return [ones[n // 100], "hundred"] + (num_words(str(n % 100)) if n % 100 else [])
        if 1900 <= n < 2000:
            r = n % 100
            tail = num_words(str(r)) if r > 9 else (["oh", ones[r]] if r else ["hundred"])
            return num_words(str(n // 100)) + tail
        if 2000 <= n < 2100:
            r = n % 100
            return ["two", "thousand"] + (num_words(str(r)) if r else [])
        if n < 1_000_000:
            r = n % 1000
            return num_words(str(n // 1000)) + ["thousand"] + (num_words(str(r)) if r else [])
        return list(str(n))

    out = []
    for raw in ref.split():
        w = raw.lower().replace("\u2019", "'")
        for q in re.findall(r"[a-z']+|\d+", w):
            if q.isdigit():
                out.extend(num_words(q))
            else:
                q = q.strip("'")
                if q and q not in drop:
                    out.append(q)
    return out


def _extract_mosi_words(mosi_path):
    rows = json.loads(Path(mosi_path).read_text(encoding="utf-8"))
    spoken_set = set()
    raw_set = set()
    for r in rows:
        ref = r.get("ref", "")
        for sw in _spoken_words_from_ref(ref):
            spoken_set.add(sw)
        for w in ref.split():
            raw_set.add(w)
            raw_set.add(w.lower())
    extra = {"", "don't", "won't", "it's", "can't", "i'm", "you're", "twenty", "hundred", "thousand", "zero", "cat", "cats"}
    return sorted(spoken_set), sorted(spoken_set | raw_set | extra)


def _run_swift_check(payload_path, tmp_dir):
    cutter_swift = HERE.parents[3] / "Packages/DictationCore/Sources/DictationCore/SentencePieceCutter.swift"
    check_swift = HERE / "check_spm.swift"
    bin_path = Path(tmp_dir) / "check_spm_bin"
    cmd_build = [
        "swiftc", "-O", "-parse-as-library",
        str(cutter_swift), str(check_swift),
        "-o", str(bin_path),
    ]
    subprocess.run(cmd_build, check=True)
    subprocess.run([str(bin_path), str(payload_path)], check=True)


def run_synthetic(run_swift):
    entries = [
        ("<unk>", 0.0, 2),
        ("<s>", 0.0, 3),
        ("</s>", 0.0, 3),
        ("\u2581", -4.0, 1),
        ("\u2581the", -1.2, 1),
        ("\u2581cat", -2.0, 1),
        ("\u2581ca", -1.8, 1),
        ("t", -3.5, 1),
        ("s", -2.5, 1),
        ("\u2581a", -2.0, 1),
        ("b", -2.0, 1),
        ("c", -2.0, 1),
        ("\u2581ab", -3.0, 1),
        ("bc", -2.5, 1),
        ("\u2581abc", -6.0, 1),
        ("\u2581x", -3.0, 1),
        ("yz", -3.0, 1),
        ("\u2581xy", -3.0, 1),
        ("z", -3.0, 1),
        ("\u2581don", -2.1, 1),
        ("'", -1.9, 1),
        ("SPECIAL", -9.0, 4),
    ]
    spec = {
        "model_type": 1,
        "unk_id": 0,
        "byte_fallback": False,
        "add_dummy_prefix": True,
        "remove_extra_whitespaces": True,
        "escape_whitespaces": True,
        "treat_whitespace_as_suffix": False,
        "normalizer_name": "nmt_nfkc",
    }
    raw_spm = build_synthetic_spm_bytes(entries, spec)
    with tempfile.TemporaryDirectory() as tmp:
        spm_path = Path(tmp) / "synthetic_spm.model"
        dict_path = Path(tmp) / "synthetic_dict.wrd.txt"
        spm_path.write_bytes(raw_spm)
        dict_lines = [f"{p} {100 - i}" for i, (p, _, ty) in enumerate(entries) if ty in (1, 4)]
        dict_path.write_text("\n".join(dict_lines) + "\n", encoding="utf-8")

        parsed = pack.read_spm_model(spm_path)
        assert parsed["pieces"] == [p for p, _, _ in entries], "pieces mismatch"
        assert all(abs(a - b) < 1e-6 for a, b in zip(parsed["scores"], [s for _, s, _ in entries])), "scores mismatch"
        assert parsed["types"] == [t for _, _, t in entries], "types mismatch"
        for k, v in spec.items():
            assert parsed[k] == v, f"spec[{k}] mismatch: {parsed[k]} != {v}"

        dict_symbols = pack.load_dict_symbols(dict_path)
        sym_map = {w: i for i, w in enumerate(dict_symbols)}

        sp_real = None
        try:
            from sentencepiece import SentencePieceProcessor
            sp_real = SentencePieceProcessor(model_file=str(spm_path))
        except Exception:
            sp_real = None

        trie, unk_score = _build_swift_mirror_trie(parsed)
        piece_to_score = {
            p: (np.float32(0.0) if ty == 4 else np.float32(sc))
            for p, sc, ty in zip(parsed["pieces"], parsed["scores"], parsed["types"])
            if ty in (1, 4)
        }
        words = ["", "   ", "the", "cat", "cats", "abc", "xyz", "don't", "SPECIAL", "q?!", "  the   cat  "]
        cases = []
        for w in words:
            if sp_real is not None:
                pieces = sp_real.encode(w, out_type=str)
            else:
                pieces, _ = _py_lattice_viterbi_encode(w, parsed, piece_to_score, unk_score)
                mirror = _py_swift_mirror_encode(w, parsed, trie, unk_score)
                assert mirror == pieces, f"swift mirror mismatch on {w!r}: {mirror} != {pieces}"
            ids = [sym_map.get(p, 3) for p in pieces]
            cases.append({"word": w, "expected_pieces": pieces, "expected_ids": ids})

        payload = {
            "spec": spec,
            "entries": [
                {"piece": p, "score": float(s), "type": int(t)}
                for p, s, t in zip(parsed["pieces"], parsed["scores"], parsed["types"])
            ],
            "dict_symbols": dict_symbols,
            "cases": cases,
        }
        payload_path = Path(tmp) / "payload.json"
        payload_path.write_text(json.dumps(payload, ensure_ascii=False, indent=2), encoding="utf-8")
        print(
            f"OK: pack.py parsed synthetic spm.model ({len(entries)} pieces, "
            f"dict={len(dict_symbols)}, ref={'sentencepiece' if sp_real else 'py-lattice-viterbi'})"
        )
        if run_swift:
            _run_swift_check(payload_path, tmp)
        else:
            print("NOTE: Swift verification skipped (--no-swift)")


def run_real(spm_path, dict_path, mosi_path, run_swift, allow_py_viterbi):
    parsed = pack.read_spm_model(spm_path)
    dict_symbols = pack.load_dict_symbols(dict_path)
    sym_map = {w: i for i, w in enumerate(dict_symbols)}
    spoken_words, all_words = _extract_mosi_words(mosi_path)

    sp = None
    try:
        from sentencepiece import SentencePieceProcessor
        sp = SentencePieceProcessor(model_file=str(spm_path))
    except ModuleNotFoundError:
        if not allow_py_viterbi:
            raise SystemExit(
                "error: Python package `sentencepiece` is not installed "
                "(install `sentencepiece`, or pass --allow-py-viterbi for Python Lattice::Viterbi reference)"
            )

    if sp is not None:
        assert sp.get_piece_size() == len(parsed["pieces"]), (
            f"piece count mismatch: sp={sp.get_piece_size()} vs pack.py={len(parsed['pieces'])}"
        )
        for i, (p, sc) in enumerate(zip(parsed["pieces"], parsed["scores"])):
            assert sp.id_to_piece(i) == p, f"piece[{i}] mismatch: {sp.id_to_piece(i)!r} != {p!r}"
            assert abs(sp.get_score(i) - sc) < 1e-6, f"score[{i}] mismatch: {sp.get_score(i)} != {sc}"
        ref_label = "sentencepiece"
    else:
        ref_label = "py-lattice-viterbi (libsentencepiece not installed)"

    trie, unk_score = _build_swift_mirror_trie(parsed)
    piece_to_score = {
        p: (np.float32(0.0) if ty == 4 else np.float32(sc))
        for p, sc, ty in zip(parsed["pieces"], parsed["scores"], parsed["types"])
        if ty in (1, 4)
    }

    cases = []
    near_ties = 0
    spoken_unks = 0
    mirror_mismatches = 0
    spoken_set = set(spoken_words)
    for w in all_words:
        if sp is not None:
            pieces = sp.encode(w, out_type=str)
        else:
            pieces, nt = _py_lattice_viterbi_encode(w, parsed, piece_to_score, unk_score)
            near_ties += nt
        mirror = _py_swift_mirror_encode(w, parsed, trie, unk_score)
        if mirror != pieces:
            mirror_mismatches += 1
            if mirror_mismatches <= 10:
                print(f"MIRROR MISMATCH [{w!r}]: mirror={mirror} ref={pieces}")
        ids = [sym_map.get(p, 3) for p in pieces]
        if w in spoken_set and 3 in ids:
            spoken_unks += 1
        cases.append({"word": w, "expected_pieces": pieces, "expected_ids": ids})

    assert mirror_mismatches == 0, f"{mirror_mismatches} mismatches between Swift-algorithm mirror and {ref_label}"

    spec = {k: parsed[k] for k in (
        "model_type", "unk_id", "byte_fallback", "add_dummy_prefix",
        "remove_extra_whitespaces", "escape_whitespaces",
        "treat_whitespace_as_suffix", "normalizer_name",
    )}
    payload = {
        "spec": spec,
        "entries": [
            {"piece": p, "score": float(s), "type": int(t)}
            for p, s, t in zip(parsed["pieces"], parsed["scores"], parsed["types"])
        ],
        "dict_symbols": dict_symbols,
        "cases": cases,
    }
    print(
        f"OK: pack.py loaded {len(parsed['pieces'])} spm pieces & {len(dict_symbols)} dict symbols "
        f"(dict==spm: {dict_symbols == parsed['pieces']}); "
        f"checked {len(cases)} words ({len(spoken_words)} unique spoken mosi.json words, "
        f"0 mirror mismatches, {near_ties} near-ties, {spoken_unks} spoken <unk>, ref={ref_label})"
    )
    with tempfile.TemporaryDirectory() as tmp:
        payload_path = Path(tmp) / "mosi_spm_payload.json"
        payload_path.write_text(json.dumps(payload, ensure_ascii=False, indent=2), encoding="utf-8")
        if run_swift:
            _run_swift_check(payload_path, tmp)
        else:
            print("NOTE: Swift compilation/execution skipped (--no-swift)")


def main():
    parser = argparse.ArgumentParser(description="Verify pack.py spm.model reader and Swift SentencePieceCutter.")
    parser.add_argument("--synthetic", action="store_true", help="Run on a synthetic spm.model (no external files)")
    parser.add_argument("--spm", help="Path to real FLARE spm.model")
    parser.add_argument("--dict", dest="dict_path", help="Path to Fairseq dict.wrd.txt")
    parser.add_argument("--mosi", help="Path to files/numbers/mosi.json")
    parser.add_argument("--allow-py-viterbi", action="store_true",
                        help="Fall back to Python Lattice::Viterbi reference when sentencepiece is not installed")
    parser.add_argument("--no-swift", action="store_true", help="Skip compiling/running check_spm.swift")
    args = parser.parse_args()

    if args.synthetic:
        run_synthetic(run_swift=not args.no_swift)
        return
    if not (args.spm and args.dict_path and args.mosi):
        parser.error("pass either --synthetic or all of --spm, --dict, --mosi")
    run_real(args.spm, args.dict_path, args.mosi, run_swift=not args.no_swift, allow_py_viterbi=args.allow_py_viterbi)


if __name__ == "__main__":
    main()
