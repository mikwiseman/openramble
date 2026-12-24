#!/usr/bin/env python3
"""Quiet Russian from people Voice 5.1 was never chosen on: Speech-MASSIVE ru-RU, validation part.  newpeople.py MASSIVE_DIR POOLS OUT_DIR
For tests only (CC BY-NC-SA 4.0): the clips and texts are never committed or shared.
voice/ holds samples of at least 12 seconds, as the apps ask. one/ holds a single recording a person, as the benchmark's builder takes from people with two clips."""
import io, json, sys
from collections import defaultdict
from pathlib import Path
import numpy as np, pyarrow.parquet as pq, soundfile as sf
from scipy.signal import fftconvolve, resample_poly
src, pools, out = Path(sys.argv[1]), Path(sys.argv[2]), Path(sys.argv[3]); EACH, ALONE = 12, 240; rng = np.random.default_rng(2026122303)
by = defaultdict(list)
for f in sorted(src.glob("v?.parquet")):
    for r in pq.read_table(f, columns=["id", "speaker_id", "utt", "is_validated", "audio"]).to_pylist():
        if r["is_validated"] and r["speaker_id"]: by[r["speaker_id"]].append(r)
def sound(r):
    x, sr = sf.read(io.BytesIO(r["audio"]["bytes"]), dtype="float32"); assert sr == 48000 and x.ndim == 1; return resample_poly(x, 1, 3).astype("f4")
def keep(p, x): p.parent.mkdir(parents=True, exist_ok=True); sf.write(p, x, 16000, subtype="PCM_16"); return str(p)
who = sorted(w for w in by if len(by[w]) >= 20); name = {w: f"ms-{i:02d}" for i, w in enumerate(who)}; rows, spare, said = [], {}, set()
for w in who:
    R = [by[w][i] for i in rng.permutation(len(by[w]))]; parts, n, k = [], 0, 0
    while n < 12 * 16000: x = sound(R[k]); parts += [x, np.zeros(4000, "f4")]; n += len(x); k += 1
    keep(out / "voice" / f"{name[w]}.wav", np.concatenate(parts)); keep(out / "one" / f"{name[w]}.wav", parts[0])
    took = []
    for r in R[k:]:
        if len(took) == EACH: break
        if r["utt"] not in said: said.add(r["utt"]); took.append(r)
    spare[w] = [r for r in R[k:] if r not in took]
    for r in took:
        x = sound(r); i = len(rows); p = keep(out / "audio" / f"H-Quiet-RU-{i:04d}.wav", x)
        rows.append(dict(id=f"H-Quiet-RU-{i:04d}", suite="H-Quiet-RU", path=p, owner=name[w], voice=str(out / "voice" / f"{name[w]}.wav"), voice_seconds=n / 16000, seconds=len(x) / 16000, ref=r["utt"], source="speech-massive", strangers=[], said="", pause=None))
rooms = [json.loads(l)["path"] for l in open(pools / "A-rir.jsonl")]           # one stranger alone, made as the builder makes them
for i in range(ALONE):
    o, s = rng.choice(len(who), 2, replace=False); o, s = who[o], who[s]; r = spare[s][rng.integers(len(spare[s]))]; h, _ = sf.read(rooms[rng.integers(len(rooms))], dtype="float32")
    x = sound(r); y = fftconvolve(x.astype("f8"), h / np.sqrt((h.astype("f8") ** 2).sum()))[: len(x)]; y = np.clip(y * (10 ** (rng.uniform(-24, -14) / 20) / max(np.sqrt((y * y).mean()), 1e-8)), -.95, .95).astype("f4")
    rows.append(dict(id=f"CR-Bystander-RU-{i:04d}", suite="CR-Bystander-RU", path=keep(out / "audio" / f"CR-Bystander-RU-{i:04d}.wav", y), owner=name[o], voice=str(out / "voice" / f"{name[o]}.wav"), voice_seconds=0, seconds=len(y) / 16000, ref="", source="speech-massive", strangers=[name[s]], said=r["utt"], pause=None))
(out / "clips.jsonl").write_text("".join(json.dumps(r, ensure_ascii=False) + "\n" for r in rows)); q = [r for r in rows if r["ref"]]
print(len(who), "people,", len(q), "quiet takes of", round(np.mean([r["seconds"] for r in q]), 1), "s, samples", round(min(r["voice_seconds"] for r in q), 1), "to", round(max(r["voice_seconds"] for r in q), 1), "s,", ALONE, "takes of a stranger alone")
