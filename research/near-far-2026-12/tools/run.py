"""Run today's engine and near-far variants over a manifest, with caching.

  python run.py MANIFEST.jsonl OUTDIR VARIANT [VARIANT ...]

VARIANT is `today` or a spec like `mask-t10`, `gate-t12`, `words-t10`, `mask-t10-v0.5`
(v = grouping by voice with that cosine), `mask-t10-r25` (reference phrase >= 25 frames),
`mask-t10-tap` (also recognize what was left out). Results: OUTDIR/<variant>.jsonl with
{"id", "text", "left": n phrases left out, "left_text"?}. Texts go to files only.
"""
from __future__ import annotations

import hashlib
import json
import os
import re
import sys
from pathlib import Path

import numpy as np
import soundfile as sf

sys.path.insert(0, str(Path(__file__).resolve().parent))
import nearfar as NF  # noqa: E402
import ore  # noqa: E402


def parse(spec: str) -> dict:
    if spec == "today":
        return {"mode": "today"}
    parts = spec.split("-")
    v = {"mode": parts[0], "thr": None, "tau": None, "ref": 0, "tap": False, "gap": 15}
    for p in parts[1:]:
        if p.startswith("t"):
            v["thr"] = float(p[1:])
        elif p.startswith("v"):
            v["tau"] = float(p[1:])
        elif p.startswith("r"):
            v["ref"] = int(p[1:])
        elif p.startswith("g"):
            v["gap"] = int(p[1:])
        elif p == "tap":
            v["tap"] = True
    return v


def main() -> None:
    manifest, outdir, specs = sys.argv[1], Path(sys.argv[2]), sys.argv[3:]
    outdir.mkdir(parents=True, exist_ok=True)
    rows = [json.loads(l) for l in open(manifest)]
    rec = ore.Recognizer()
    spk = None
    cache_path = outdir / "_masked_cache.jsonl"
    cache = {}
    if cache_path.exists():
        for l in open(cache_path):
            d = json.loads(l)
            cache[d["key"]] = d
    cache_f = open(cache_path, "a")

    def recognize(key: str, pcm: np.ndarray):
        if key in cache:
            return cache[key]["text"], cache[key]["words"]
        text, words = rec.run(pcm)
        d = {"key": key, "text": text, "words": words}
        cache[key] = d
        cache_f.write(json.dumps(d, ensure_ascii=False) + "\n")
        cache_f.flush()
        return text, words

    emb_cache = {}

    def embedder(cid):
        def f(pcm):
            k = (cid, len(pcm), float(pcm[:64].sum()), float(pcm[-64:].sum()))
            if k not in emb_cache:
                emb_cache[k] = spk.embed(pcm)
            return emb_cache[k]
        return f

    outs = {s: open(outdir / f"{s}.jsonl", "w") for s in specs}
    for n, row in enumerate(rows):
        x, sr = sf.read(row["wav"], dtype="float32")
        if x.ndim > 1:
            x = x.mean(1)
        assert sr == 16000
        today_text, today_words = recognize(f"{row['id']}|today", x)
        for s in specs:
            v = parse(s)
            if v["mode"] == "today":
                outs[s].write(json.dumps({"id": row["id"], "text": today_text, "left": 0}, ensure_ascii=False) + "\n")
                continue
            seg, lev, _ = NF.phrases(x, gap_frames=v["gap"])
            left = NF.decide(seg, lev, v["thr"], min_ref_frames=v["ref"])
            if v["tau"] is not None and any(left):
                if spk is None:
                    spk = ore.Speaker()
                left = NF.regroup(x, seg, left, embedder(row["id"]), tau=v["tau"])
            out = {"id": row["id"], "left": int(sum(left)),
                   "left_s": round(sum((b - a + 1) for (a, b), l in zip(seg, left) if l) * 0.02, 2)}
            if not any(left):
                out["text"] = today_text
                if v["tap"]:
                    out["left_text"] = ""
            elif v["mode"] == "words":
                kept, gone = NF.filter_words(today_words, seg, left)
                out["text"] = " ".join(w[0] for w in kept)
                out["left_text"] = " ".join(w[0] for w in gone)
            else:
                if v["mode"] == "mask":
                    y = NF.apply_mask(x, NF.ranges(seg, left))
                else:
                    y = NF.gate_outside(x, seg, left)
                key = f"{row['id']}|{v['mode']}|" + hashlib.sha1(np.packbits(np.abs(y - x) > 0).tobytes()).hexdigest()[:16]
                out["text"], _ = recognize(key, y)
                if v["tap"]:
                    keep = [not l for l in left]
                    z = NF.apply_mask(x, NF.ranges(seg, keep))
                    k2 = f"{row['id']}|tap|" + hashlib.sha1(np.packbits(np.abs(z - x) > 0).tobytes()).hexdigest()[:16]
                    out["left_text"], _ = recognize(k2, z)
            outs[s].write(json.dumps(out, ensure_ascii=False) + "\n")
        if (n + 1) % 200 == 0:
            print(f"{n + 1}/{len(rows)}", file=sys.stderr, flush=True)
    for f in outs.values():
        f.close()


if __name__ == "__main__":
    main()
