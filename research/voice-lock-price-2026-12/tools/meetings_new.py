#!/usr/bin/env python3
"""Set D: other people in real meetings with headsets (AMI training part, CC BY 4.0).  meetings_new.py PARQUET_DIR USED_CLIPS.jsonl OUT [PEOPLE]
Alone (H-Quiet-EN), a stranger alone (CR-Bystander-EN), a stranger over the owner (CR-TalkOver-EN), and one short reply of the owner between two pieces of a stranger (CR-Ramble-Pause-EN)."""
import io, json, random, sys
from collections import defaultdict
from pathlib import Path
import numpy as np, pyarrow.parquet as pq, soundfile as sf
src, used, out, most = Path(sys.argv[1]), {json.loads(l)["owner"] for l in open(sys.argv[2])}, Path(sys.argv[3]), int(sys.argv[4]) if len(sys.argv) > 4 else 60
(out / "audio").mkdir(parents=True, exist_ok=True); (out / "enrollments").mkdir(exist_ok=True); rng = random.Random(241223); by, short = defaultdict(list), defaultdict(list)
for p in sorted(src.glob("*.parquet")):
    f = pq.ParquetFile(p)
    for g in range(f.num_row_groups):
        for i, r in enumerate(f.read_row_group(g, columns=["meeting_id", "speaker_id", "begin_time", "end_time", "text"]).to_pylist()):
            n, w = r["end_time"] - r["begin_time"], len(r["text"].split()); x = (r["meeting_id"], r["begin_time"], n, str(p), g, i, r["text"].lower())
            if r["speaker_id"] in used: continue
            if 3 <= n <= 8 and w >= 8: by[r["speaker_id"]].append(x)
            elif .8 <= n <= 2 and 2 <= w <= 6: short[r["speaker_id"]].append(x)
people = sorted(s for s in by if len(by[s]) >= 30 and len(short[s]) >= 6); print(len(people), "people with enough"); people = sorted(rng.sample(people, min(most, len(people)))); [by[s].sort() for s in people]
want = defaultdict(set); clips, voices = [], {}
def use(x): want[x[3], x[4]].add(x[5]); return x[3:6]
def add(suite, s, parts, ref, said, who, kind, snr=None): clips.append(dict(id=f"{suite}-{sum(c['suite'] == suite for c in clips):04d}", suite=suite, owner=s, parts=parts, ref=ref, said=said, strangers=[who] if who else [], kind=kind, snr=snr, source="AMI", pause=None))
for s in people:
    half = len(by[s]) // 2; first, second = by[s][:half], by[s][half:]; part, n = [], 0.
    for x in rng.sample(first, len(first)):
        if n >= 12: break
        part.append(use(x)); n += x[2]
    voices[s] = part, n; own = rng.sample(second, min(16, len(second))) if len(second) >= 16 else rng.choices(second, k=16); others = [p for p in people if p != s]; other = lambda: (lambda p: (p, rng.choice(by[p][len(by[p]) // 2:])))(rng.choice(others))
    for x in own[:8]: add("H-Quiet-EN", s, [use(x)], x[6], None, None, "alone")
    for _ in range(8): p, y = other(); add("CR-Bystander-EN", s, [use(y)], "", y[6], p, "alone")
    for x in own[8:]: p, y = other(); add("CR-TalkOver-EN", s, [use(x), use(y)], x[6], y[6], p, "over", rng.uniform(-5, 0))
    for x in rng.sample(short[s], 6): p, y = other(); add("CR-Ramble-Pause-EN", s, [use(y), use(x)], x[6], y[6], p, "reply")
sound = {}
for (p, g), xs in want.items():
    a = pq.ParquetFile(p).read_row_group(g, columns=["audio"]).column("audio")
    for i in xs: x, r = sf.read(io.BytesIO(a[i].as_py()["bytes"]), dtype="float32"); assert r == 16000; sound[p, g, i] = x
rms = lambda x: float(np.sqrt((x ** 2).mean()) + 1e-9)
with open(out / "clips.jsonl", "w") as f:
    for c in clips:
        x = [sound[tuple(k)] for k in c.pop("parts")]; k = c.pop("kind"); snr = c.pop("snr")
        if k == "over": y = np.resize(x[1], len(x[0])); z = x[0] + y * rms(x[0]) / rms(y) * 10 ** (-snr / 20); z = z * min(1, .95 / np.abs(z).max())
        elif k == "reply": y = x[0]; m = len(y) // 2; gap = np.zeros(3200, "f4"); z = np.concatenate([y[:m], gap, x[1] * min(3, max(1 / 3, rms(y) / rms(x[1]))), gap, y[m:]]); z = z * min(1, .95 / np.abs(z).max())
        else: z = x[0]
        c["path"], c["voice"], c["voice_seconds"], c["seconds"] = str(out / "audio" / f"{c['id']}.wav"), str(out / "enrollments" / f"{c['owner']}.wav"), voices[c["owner"]][1], len(z) / 16000
        sf.write(c["path"], z, 16000); f.write(json.dumps(c) + "\n")
for s, (part, _) in voices.items(): sf.write(out / "enrollments" / f"{s}.wav", np.concatenate([sound[tuple(k)] for k in part]), 16000)
print(len(people), "people", len(clips), "clips")
