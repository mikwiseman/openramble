"""Score near-far variants against today's engine, paired, margins drawn by group.

  python score.py MANIFEST.jsonl OUTDIR VARIANT [VARIANT ...] [--by condition|source|channel|scene] [--json PATH]

Word errors per 100 reference words (substitutions + deletions + insertions), inserted and
deleted apart. For room sets (rows with `speakers`) also: each speaker's kept words (longest
common subsequence of their words in the text), and "friend drops": a speaker with >= 4 words
who keeps under half of what today's engine kept for them (today >= 30% kept).
Margins: 2,000 draws of groups (speaker for SVQ, session for rooms), seed 20261221.
"""
from __future__ import annotations

import json
import re
import sys
from collections import defaultdict
from pathlib import Path

import jiwer
import numpy as np
from whisper_normalizer.english import EnglishTextNormalizer

EN = EnglishTextNormalizer()
DRAWS = 2000


def norm(text: str, lang: str) -> str:
    if lang == "en":
        return EN(text or "")
    t = (text or "").lower().replace("ё", "е")
    t = re.sub(r"[^\w\s]", " ", t)
    return " ".join(t.split())


def lcs(a, b) -> int:
    if not a or not b:
        return 0
    d = [0] * (len(b) + 1)
    for x in a:
        p = 0
        for j, y in enumerate(b, 1):
            p, d[j] = d[j], (p + 1 if x == y else max(d[j], d[j - 1]))
    return d[-1]


def clip_stats(row, text):
    lang = row.get("lang", "en")
    ref, hyp = norm(row["reference"], lang), norm(text, lang)
    if not ref:
        return None
    o = jiwer.process_words(ref, hyp)
    n = o.hits + o.substitutions + o.deletions
    st = {"err": o.substitutions + o.deletions + o.insertions, "n": n, "ins": o.insertions, "del": o.deletions,
          "sub": o.substitutions, "hyp_words": len(hyp.split())}
    if "speakers" in row:
        hw = hyp.split()
        st["spk"] = {}
        for s, t in row["speakers"].items():
            w = norm(t, lang).split()
            if w:
                st["spk"][s] = (lcs(w, hw), len(w))
    return st


def boot(groups, a_top, a_bot, b_top=None, b_bot=None, seed=20261221):
    """Ratio sum(top)/sum(bot) with 95% interval by group; with b, the paired gap b - a."""
    g = sorted(set(groups))
    idx = {k: i for i, k in enumerate(g)}
    G = len(g)
    def agg(v):
        out = np.zeros(G)
        np.add.at(out, [idx[k] for k in groups], v)
        return out
    at, ab = agg(np.array(a_top, float)), agg(np.array(a_bot, float))
    rng = np.random.default_rng(seed)
    picks = rng.integers(0, G, size=(DRAWS, G))
    ra = at[picks].sum(1) / np.maximum(ab[picks].sum(1), 1e-9)
    if b_top is None:
        return at.sum() / max(ab.sum(), 1e-9), np.percentile(ra, [2.5, 97.5])
    bt, bb = agg(np.array(b_top, float)), agg(np.array(b_bot, float))
    rb = bt[picks].sum(1) / np.maximum(bb[picks].sum(1), 1e-9)
    gap = bt.sum() / max(bb.sum(), 1e-9) - at.sum() / max(ab.sum(), 1e-9)
    return gap, np.percentile(rb - ra, [2.5, 97.5])


def load(outdir, variant):
    p = Path(outdir) / f"{variant}.jsonl"
    return {d["id"]: d for d in map(json.loads, open(p))}


def score(rows, outdir, variants, by=None):
    base = load(outdir, "today")
    res = {}
    cuts = [("all", rows)]
    if by:
        keys = sorted({r.get(by) for r in rows})
        cuts += [(f"{by}={k}", [r for r in rows if r.get(by) == k]) for k in keys]
    for v in ["today"] + [x for x in variants if x != "today"]:
        vr = load(outdir, v)
        tap = any("left_text" in d for d in vr.values())
        for cut, rs in cuts:
            A, B, T = [], [], []
            for r in rs:
                if r["id"] not in vr:
                    continue
                a = clip_stats(r, base[r["id"]]["text"])
                b = clip_stats(r, vr[r["id"]]["text"])
                if a is None:
                    continue
                t = None
                if tap:
                    t = clip_stats(r, (vr[r["id"]]["text"] + " " + vr[r["id"]].get("left_text", "")).strip())
                A.append((r, a)); B.append((r, b)); T.append(t)
            groups = [r["group"] for r, _ in A]
            row = {"clips": len(A), "groups": len(set(groups)), "ref_words": sum(a["n"] for _, a in A),
                   "changed": sum(1 for r, _ in A if vr[r["id"]].get("left", 0) > 0)}
            for m in ("err", "ins", "del"):
                val, ci = boot(groups, [b[m] for _, b in B], [b["n"] for _, b in B])
                row[m] = round(100 * val, 2); row[m + "_ci"] = [round(100 * float(c), 2) for c in ci]
                if v != "today":
                    gap, gci = boot(groups, [a[m] for _, a in A], [a["n"] for _, a in A], [b[m] for _, b in B], [b["n"] for _, b in B])
                    row[m + "_gap"] = round(100 * gap, 2); row[m + "_gap_ci"] = [round(100 * float(c), 2) for c in gci]
            if A and "spk" in A[0][1]:
                kept_a = kept_b = tot = drops = spk_n = 0
                for (r, a), (_, b) in zip(A, B):
                    for s, (ka, n) in a["spk"].items():
                        kb = b["spk"][s][0]
                        kept_a += ka; kept_b += kb; tot += n
                        if n >= 4:
                            spk_n += 1
                            if ka >= 0.3 * n and kb < 0.5 * ka:
                                drops += 1
                row["kept_today"] = round(100 * kept_a / max(tot, 1), 2)
                row["kept"] = round(100 * kept_b / max(tot, 1), 2)
                gap, gci = boot(groups, [sum(k for k, _ in a["spk"].values()) for _, a in A], [sum(n for _, n in a["spk"].values()) for _, a in A],
                                [sum(k for k, _ in b["spk"].values()) for _, b in B], [sum(n for _, n in b["spk"].values()) for _, b in B])
                row["kept_gap"] = round(100 * gap, 2); row["kept_gap_ci"] = [round(100 * float(c), 2) for c in gci]
                row["friend_drops"] = drops; row["speaker_turns"] = spk_n
                if tap:
                    kt = sum(sum(k for k, _ in t["spk"].values()) for t in T if t)
                    row["kept_with_tap"] = round(100 * kt / max(tot, 1), 2)
            res[(v, cut)] = row
    return res


def main():
    args = sys.argv[1:]
    by = None
    jpath = None
    if "--by" in args:
        i = args.index("--by"); by = args[i + 1]; del args[i:i + 2]
    if "--json" in args:
        i = args.index("--json"); jpath = args[i + 1]; del args[i:i + 2]
    manifest, outdir, variants = args[0], args[1], args[2:]
    rows = [json.loads(l) for l in open(manifest)]
    res = score(rows, outdir, variants, by)
    for (v, cut), r in res.items():
        s = f"{v:22s} {cut:28s} n={r['clips']:4d} g={r['groups']:3d} chg={r['changed']:4d}  WER {r['err']:6.2f} {r['err_ci']}  ins {r['ins']:5.2f} del {r['del']:5.2f}"
        if "err_gap" in r:
            s += f"  dWER {r['err_gap']:+.2f} {r['err_gap_ci']} dIns {r['ins_gap']:+.2f} dDel {r['del_gap']:+.2f} {r['del_gap_ci']}"
        if "kept" in r:
            s += f"  kept {r['kept_today']:.1f}->{r['kept']:.1f} ({r['kept_gap']:+.2f} {r['kept_gap_ci']}) drops {r['friend_drops']}/{r['speaker_turns']}"
            if "kept_with_tap" in r:
                s += f" tap {r['kept_with_tap']:.1f}"
        print(s)
    if jpath:
        json.dump({f"{v}|{c}": r for (v, c), r in res.items()}, open(jpath, "w"), indent=1)


if __name__ == "__main__":
    main()
