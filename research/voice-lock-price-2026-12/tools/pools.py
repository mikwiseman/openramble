#!/usr/bin/env python3
"""Open development recordings -> 16 kHz WAVs and two pools of people, A and B, that share nobody.

  pools.py SRC OUT     SRC holds cv_dev.tsv, ru_dev_0/, pq/{lc,lo,ruls}.parquet, RIRS_NOISES/, musan/music/fma/
"""
import csv, hashlib, io, json, subprocess, sys, random, collections
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import numpy as np, pyarrow.parquet as pq, soundfile as sf

src, out = Path(sys.argv[1]), Path(sys.argv[2])
MOST = 10            # clips a person: two for the lock's lesson, up to eight for the tests
rng = random.Random(20261223)
half = lambda who: "AB"[int(hashlib.sha256(f"lock-price {who}".encode()).hexdigest(), 16) % 2]
(out / "wav").mkdir(parents=True, exist_ok=True)

def keep(name, x):
    p = out / "wav" / f"{name}.wav"
    if not p.exists(): sf.write(p, x, 16000, subtype="PCM_16")
    return str(p)

def from_mp3(row):
    p = out / "wav" / (row["path"][:-4] + ".wav")
    if not p.exists():
        subprocess.run(["ffmpeg", "-v", "error", "-nostdin", "-i", str(src / "ru_dev_0" / row["path"]), "-ac", "1", "-ar", "16000",
                        "-c:a", "pcm_s16le", str(p)], check=True)
    return str(p)

pool = collections.defaultdict(list)
# Common Voice 22, Russian, development part (CC0)
by = collections.defaultdict(list)
for r in csv.DictReader(open(src / "cv_dev.tsv", encoding="utf-8"), delimiter="\t", quoting=csv.QUOTE_NONE): by[r["client_id"]].append(r)
rows = []
for who in sorted(by):
    if len(by[who]) >= 4: rows += [(who, r) for r in rng.sample(sorted(by[who], key=lambda r: r["path"]), min(MOST, len(by[who])))]
with ThreadPoolExecutor(4) as ex: paths = list(ex.map(lambda x: from_mp3(x[1]), rows))
for (who, r), p in zip(rows, paths):
    pool["ru", half(who)].append(dict(id=r["path"][:-4], path=p, text=r["sentence"], speaker="cv-" + who[:16], source="cv22-ru-dev", license="CC0-1.0"))
# RuLS dev (public domain in the US) and LibriSpeech dev (CC BY 4.0)
for f, lang, source, lic in (("ruls", "ru", "ruls-dev", "US-PD"), ("lc", "en", "librispeech-dev-clean", "CC-BY-4.0"), ("lo", "en", "librispeech-dev-other", "CC-BY-4.0")):
    t = pq.read_table(src / "pq" / f"{f}.parquet").to_pylist(); by = collections.defaultdict(list)
    for i, r in enumerate(t):
        who = r["audio_filepath"].split("/")[1] if f == "ruls" else str(r["speaker_id"])
        r["name"] = f"ruls-{who}-{i}" if f == "ruls" else r["id"]
        n = r["duration"] if f == "ruls" else sf.info(io.BytesIO(r["audio"]["bytes"])).duration
        if 1.5 <= n <= 20: by[who].append(r)
    for who in sorted(by):
        for r in rng.sample(by[who], min(30 if f != "ruls" else 40, len(by[who]))):
            x, sr = sf.read(io.BytesIO(r["audio"]["bytes"]), dtype="float32"); assert sr == 16000
            pool[lang, half(who)].append(dict(id=r["name"], path=keep(r["name"], x), text=r["text"], speaker=f"{f}-{who}", source=source, license=lic))
# rooms and music, halved by room and by track
rooms = sorted((src / "RIRS_NOISES/simulated_rirs").glob("*/Room*/*.wav"))
for p in rng.sample(rooms, 1200):
    x, sr = sf.read(p, dtype="float32"); room = f"{p.parent.parent.name}-{p.parent.name}"
    pool["rir", half(room)].append(dict(id=p.stem, path=keep("rir-" + p.stem, x if x.ndim == 1 else x[:, 0]), room=room, source="openslr28-simulated", license="Apache-2.0"))
for k, p in enumerate(sorted((src / "musan/music/fma").glob("*.wav"))[:-1]):   # the last one is cut off
    pool["music", "AB"[k % 2]].append(dict(id=p.stem, path=str(p)))
said = set()         # one sentence, one clip: the same words must not stand on both sides
for key in sorted(k for k in pool if k[0] in ("en", "ru")):
    new = []
    for r in pool[key]:
        t = " ".join(r["text"].lower().replace("ё", "е").split()).strip(" .!?")
        if t not in said: said.add(t); new.append(r)
    pool[key] = new
for (kind, s), rows in sorted(pool.items()):
    f = out / f"{s}-{kind}.jsonl"; f.write_text("".join(json.dumps(r, ensure_ascii=False) + "\n" for r in rows), encoding="utf-8")
    print(s, kind, len(rows), "people", len({r.get("speaker") for r in rows}))
for s in "AB":
    (out / f"{s}.json").write_text(json.dumps(dict(speech=dict(en=[str(out / f"{s}-en.jsonl")], ru=[str(out / f"{s}-ru.jsonl")]), rirs=[str(out / f"{s}-rir.jsonl")]), indent=1))
