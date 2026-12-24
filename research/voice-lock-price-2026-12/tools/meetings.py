#!/usr/bin/env python3
"""Set C: real meetings, everybody with a headset (AMI, CC BY 4.0).  meetings.py PARQUET_DIR OUT"""
import io, json, random, sys
from collections import defaultdict
from pathlib import Path
import numpy as np, pyarrow.parquet as pq, soundfile as sf
src, out = Path(sys.argv[1]), Path(sys.argv[2]); (out / "audio").mkdir(parents=True, exist_ok=True); (out / "enrollments").mkdir(exist_ok=True)
rng = random.Random(231223); by = defaultdict(list)
for p in sorted(src.glob("*.parquet")):
    f = pq.ParquetFile(p)
    for g in range(f.num_row_groups):
        for i, r in enumerate(f.read_row_group(g, columns=["meeting_id", "speaker_id", "begin_time", "end_time", "text"]).to_pylist()):
            if 3 <= r["end_time"] - r["begin_time"] <= 8 and len(r["text"].split()) >= 8: by[r["speaker_id"]].append((r["meeting_id"], r["begin_time"], r["end_time"] - r["begin_time"], str(p), g, i, r["text"]))
people = sorted(s for s in by if len(by[s]) >= 50); [by[s].sort() for s in people]; want = defaultdict(list); clips = []; samples = {}
def use(x, name): want[x[3], x[4]].append((x[5], name)); return name
for s in people:
    first, second = by[s][:len(by[s]) // 2], by[s][len(by[s]) // 2:]; part = []; n = 0.
    for x in rng.sample(first, len(first)):
        if n >= 12: break
        part.append(use(x, f"{s}-sample-{len(part)}")); n += x[2]
    samples[s] = part; voice = str(out / "enrollments" / f"{s}.wav")
    def add(suite, owner, xs):
        for x, who in xs:
            i = f"{suite}-{sum(c['suite'] == suite for c in clips):04d}"; use(x, i)
            clips.append(dict(id=i, suite=suite, path=str(out / "audio" / f"{i}.wav"), owner=s, voice=voice, voice_seconds=n, seconds=x[2], ref=x[6].lower() if owner else "", source="AMI", strangers=[] if owner else [who], said=None if owner else x[6].lower(), pause=None))
    add("H-Quiet-EN", True, [(x, s) for x in rng.sample(second, 12)])
    add("CR-Bystander-EN", False, [(rng.choice(by[p][len(by[p]) // 2:]), p) for p in rng.sample([p for p in people if p != s], 10)])
sound = {}
for (p, g), xs in want.items():
    a = pq.ParquetFile(p).read_row_group(g, columns=["audio"]).column("audio")
    for i, name in xs: x, r = sf.read(io.BytesIO(a[i].as_py()["bytes"]), dtype="float32"); assert r == 16000; sound[name] = x
for c in clips: sf.write(c["path"], sound[c["id"]], 16000)
for s, part in samples.items(): sf.write(out / "enrollments" / f"{s}.wav", np.concatenate([sound[n] for n in part]), 16000)
(out / "clips.jsonl").write_text("".join(json.dumps(c, ensure_ascii=False) + "\n" for c in clips)); print(len(people), "people", len(clips), "clips")
