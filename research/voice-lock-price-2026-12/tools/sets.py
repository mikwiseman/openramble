#!/usr/bin/env python3
"""Set A or B with the project's own builder, other people, other seed.  sets.py POOLS OUT A|B"""
import json, sys
from pathlib import Path
import numpy as np
from scipy.signal import fftconvolve
sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "crowded-rooms-2026-12"))
import build_benchmark as bb

pools, out, name = Path(sys.argv[1]), Path(sys.argv[2]) / sys.argv[3], sys.argv[3]
SIZE = dict(A={"H-Quiet-RU": 400, "H-Quiet-EN": 120, "CR-TalkOver-EN": 140, "CR-TalkOver-RU": 140, "CR-Cafe-EN": 100, "CR-Cafe-RU": 100,
               "CR-Pause-EN": 80, "CR-Pause-RU": 80, "CR-Bystander-EN": 200, "CR-Bystander-RU": 200, "CR-Ramble-Pause-EN": 50, "CR-Ramble-Pause-RU": 50},
            B={"H-Quiet-RU": 700, "H-Quiet-EN": 250, "CR-TalkOver-EN": 200, "CR-TalkOver-RU": 200, "CR-Cafe-EN": 150, "CR-Cafe-RU": 150,
               "CR-Pause-EN": 100, "CR-Pause-RU": 100, "CR-Bystander-EN": 250, "CR-Bystander-RU": 250, "CR-Ramble-Pause-EN": 80, "CR-Ramble-Pause-RU": 80})[name]
MUSIC = dict(A={"X-LoudMusic-RU": ("ru", 100), "X-LoudMusic-EN": ("en", 40)}, B={"X-LoudMusic-RU": ("ru", 160), "X-LoudMusic-EN": ("en", 80)})[name]

def by_fft(audio, rir, rng, *, allow_synthetic_rir=False):      # the builder's own sum, only faster
    k = rir.astype(np.float64); n = float(np.sqrt((k * k).sum())); k = k / n if n > 1e-8 else k
    return fftconvolve(audio.astype(np.float64), k)[: len(audio)].astype(np.float32)
bb.apply_rir = by_fft

b = bb.BenchmarkBuilder(config=json.loads((pools / f"{name}.json").read_text()), split="dev", out_dir=out, exclusions=bb.ExclusionSet(), scale_counts=SIZE)
b.rng = np.random.default_rng(dict(A=2026122301, B=2026122302)[name])
m = b.build_all(list(SIZE))
music = [json.loads(l) for l in open(pools / f"{name}-music.jsonl")]
rows = []
for suite, (lang, count) in MUSIC.items():
    for i, c in enumerate(b._pick_owner_seq(lang, count)):
        x = b._read(c["path"]); t = bb.loop_crop(b._read(music[i % len(music)]["path"]), len(x), b.rng); db = float(b.rng.uniform(0, 5))
        rows.append(b._emit_clip(suite, f"{suite}-{i:04d}", bb.peak_normalize_mix(x, bb.scale_to_snr(x, t, db)),
                                 dict(language=lang, reference=c["text"], speaker=c["speaker"], source=c["source"], license=c["license"], snr_db=db)))
flat = []
for r in [r for rs in m["suites"].values() for r in rs] + rows:
    owner = r.get("owner_speaker") or r["speaker"]; e = m["enrollments"].get(owner)
    if e: flat.append(dict(id=r["id"], suite=r["suite"], path=str(out / r["relpath"]), owner=owner, voice=str(out / e["relpath"]), voice_seconds=e["seconds"], seconds=r["seconds"], ref=r["reference"],
                     source=r.get("source"), strangers=r.get("bystander_speakers", []), said=" ".join(g.get("text") or "" for g in r.get("background", [])), pause=[r["pause_start_s"], r["pause_end_s"]] if "pause_start_s" in r else None))
(out / "clips.jsonl").write_text("".join(json.dumps(r, ensure_ascii=False) + "\n" for r in flat), encoding="utf-8")
n = {}
for r in flat: a = n.setdefault(r["suite"], [0, 0, set()]); a[0] += 1; a[1] += r["seconds"]; a[2].add(r["owner"])
print(name, len(flat), "clips", round(sum(r["seconds"] for r in flat) / 3600, 2), "h"); [print(f"  {k:20} {a[0]:4} clips {a[1]/60:5.1f} min {len(a[2])} owners") for k, a in n.items()]
