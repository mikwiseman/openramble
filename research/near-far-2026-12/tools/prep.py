"""Manifests for the near-far evaluation.

  python prep.py realt   -> data/near-far/realt_{dev,eval1,eval2}.jsonl  (English, whole talk)
  python prep.py svq     -> data/near-far/svq_{dev,sealed}.jsonl + WAVs     (English and Russian)

REAL-T: one row per unique mixture. The reference is every speaker's segments in the mixture,
ordered by start time (the whole talk), plus each speaker's own words for the friend check.
Group (for drawing margins) = the recording session; EVAL2's three devices of one meeting share it.

SVQ: Antigravity's sealed split is speaker-level: sha256("svq:<lang>:<speaker_id>")[:4] % 100 >= 30
is sealed, < 30 is dev (data/stage_v5_data.py on wolf-dev). The exact 500 sealed clips sit on an
unreachable disk, so the exam here is a fresh stratified draw of sealed speakers' clips (seed
20261215); today's engine runs on the same clips, so comparisons are paired.
"""
from __future__ import annotations

import csv
import hashlib
import io
import json
import os
import random
import sys
from pathlib import Path

import numpy as np
import soundfile as sf

DATA = Path.home() / ".openramble/data"
OUT = DATA / "near-far"
REALT = DATA / "real-t"
SVQ = DATA / "svq/2.0.0"


def realt() -> None:
    OUT.mkdir(parents=True, exist_ok=True)
    plan = {
        "dev": ("REAL-T-dev", "DEV", ("AMI", "CHiME6", "DipCo")),
        "eval1": ("REAL-T-eval1", "EVAL1", ("AMI", "CHiME6", "DipCo")),
        "eval2": ("REAL-T-eval2", "EVAL2", ("unseen_EN",)),
    }
    scene = {}
    sc = REALT / "REAL-T-eval2/EVAL2/scene_channel.csv"
    if sc.exists():
        for r in csv.DictReader(open(sc)):
            scene[r["mixture_utterance"]] = (r["mixture_scene"], r["mix_channel"])
    for split, (root, sub, sources) in plan.items():
        rows = []
        for src in sources:
            recs = json.load(open(REALT / root / sub / "json" / src / "overlap_records.json"))
            for session, items in recs.items():
                for r in items:
                    oi = r["overlap_info"]
                    t0, t1 = float(oi["overlap_start_time"]), float(oi["overlap_end_time"])
                    name = f"{session}_mixture_{t0:.2f}_{t1:.2f}"
                    wav = REALT / root / "mixtures" / f"{name}.wav"
                    if not wav.exists():
                        continue
                    segs = sorted(({"speaker": s["speaker"], "t0": round(float(s["start_time"]) - t0, 3),
                                    "t1": round(float(s["end_time"]) - t0, 3), "text": s["transcript"]}
                                   for s in r["overlap_segments"]), key=lambda s: (s["t0"], s["t1"]))
                    group = session
                    if split == "eval2":
                        group = session.rsplit("-", 1)[0]  # meeting, any device
                    row = {"id": name, "wav": str(wav), "source": src, "group": group,
                           "speakers": oi["transcript"], "segments": segs,
                           "reference": " ".join(s["text"] for s in segs), "lang": "en"}
                    if name in scene:
                        row["scene"], row["channel"] = scene[name]
                    rows.append(row)
        seen, uniq = set(), []
        for row in rows:
            if row["id"] not in seen:
                seen.add(row["id"]); uniq.append(row)
        with open(OUT / f"realt_{split}.jsonl", "w") as f:
            for row in uniq:
                f.write(json.dumps(row, ensure_ascii=False) + "\n")
        print(split, len(uniq), "mixtures", len({r["group"] for r in uniq}), "sessions",
              round(sum(sf.info(r["wav"]).duration for r in uniq) / 60, 1), "min")


def bucket(lang: str, speaker: str) -> int:
    return int.from_bytes(hashlib.sha256(f"svq:{lang}:{speaker}".encode()).digest()[:4], "big") % 100


def svq(dev_per_condition: int = 400, sealed_per_language: int = 500, clean_dev: int = 200) -> None:
    import pyarrow.parquet as pq

    locales = {"en": ("en_au", "en_gb", "en_in", "en_ph", "en_us"), "ru": ("ru_ru",)}
    noisy = ("background_speech", "media_noise", "traffic_noise")
    for lang, locs in locales.items():
        pools = {"dev": {}, "sealed": {}}
        for cond in noisy + ("clean",):
            for loc in locs:
                p = SVQ / f"utts_{loc}_{cond}.parquet"
                if not p.exists():
                    continue
                t = pq.read_table(p, columns=["utt_id", "speaker_id", "environment", "transcript_truth", "text", "locale"])
                for r in t.to_pylist():
                    side = "dev" if bucket(lang, r["speaker_id"]) < 30 else "sealed"
                    pools[side].setdefault(cond, []).append(r | {"_file": str(p)})
        chosen = {"dev": [], "sealed": []}
        rng = random.Random(f"near-far-dev-{lang}")
        for cond in noisy:
            pool = sorted(pools["dev"].get(cond, []), key=lambda r: r["utt_id"])
            chosen["dev"] += rng.sample(pool, min(dev_per_condition, len(pool)))
        pool = sorted(pools["dev"].get("clean", []), key=lambda r: r["utt_id"])
        chosen["dev"] += rng.sample(pool, min(clean_dev, len(pool)))
        # The exam: sealed speakers, the three noisy conditions, as even as the pools allow.
        rng = random.Random(f"20261215:RR-SVQ-{lang.upper()}")
        per = sealed_per_language // len(noisy)
        for k, cond in enumerate(noisy):
            pool = sorted(pools["sealed"].get(cond, []), key=lambda r: r["utt_id"])
            n = per + (1 if k < sealed_per_language - per * len(noisy) else 0)
            chosen["sealed"] += rng.sample(pool, min(n, len(pool)))
        for side, rows in chosen.items():
            want = {}
            for r in rows:
                want.setdefault(r["_file"], set()).add(r["utt_id"])
            folder = OUT / "svq" / side / lang
            folder.mkdir(parents=True, exist_ok=True)
            for path, ids in want.items():
                pf = pq.ParquetFile(path)
                for b in pf.iter_batches(batch_size=256, columns=["utt_id", "waveform"]):
                    for uid, wf in zip(b.column("utt_id").to_pylist(), b.column("waveform").to_pylist()):
                        if uid in ids:
                            dst = folder / f"{uid}.wav"
                            if not dst.exists():
                                x, sr = sf.read(io.BytesIO(wf["bytes"]), dtype="float32")
                                if x.ndim > 1:
                                    x = x.mean(1)
                                assert sr == 16000, sr
                                sf.write(dst, x, 16000, subtype="PCM_16")
            with open(OUT / f"svq_{side}_{lang}.jsonl", "w") as f:
                for r in rows:
                    ref = r["transcript_truth"] or r["text"]
                    f.write(json.dumps({"id": r["utt_id"], "wav": str(folder / f"{r['utt_id']}.wav"),
                                        "group": r["speaker_id"], "condition": r["environment"],
                                        "locale": r["locale"], "lang": lang, "reference": ref},
                                       ensure_ascii=False) + "\n")
            print(lang, side, len(rows), "clips", len({r["speaker_id"] for r in rows}), "speakers",
                  {c: sum(r["environment"] == c for r in rows) for c in noisy + ("clean",)})


if __name__ == "__main__":
    {"realt": realt, "svq": svq}[sys.argv[1]]()
