# /// script
# requires-python = ">=3.11,<3.14"
# dependencies = ["numpy", "scipy", "opencv-python-headless", "mediapipe", "torch", "safetensors", "sentencepiece", "einops", "rapidfuzz", "python_speech_features"]
# ///
"""What the camera adds to one session of the test app "Three Microphones".

  uv run session.py SESSION_FOLDER --model voice.gguf --speaker weight.bin [--home ~/.openramble/camera] [--under 3]

Runs on the Mac the sentences were read on and opens no connection. Texts go into SESSION_FOLDER/camera-texts.json and stay there;
only counts are printed. --films looks at the films and the delay and stops there, for a first check while somebody still reads.
"""
import argparse
import importlib.util
import json
import sys
import time
import types
import zlib
from pathlib import Path

import numpy as np

SR, FPS = 16_000, 25
p = argparse.ArgumentParser()
p.add_argument("session", type=Path)
p.add_argument("--home", type=Path, default=Path.home() / ".openramble/camera")
p.add_argument("--model", type=Path)
p.add_argument("--speaker", type=Path)
p.add_argument("--films", action="store_true")
p.add_argument("--under", type=float)
p.add_argument("--threads", type=int, default=4)
a = p.parse_args()
sys.path[:0] = [str(Path(__file__).parent), str(a.home / "speechless/Engine")]
import torch

torch.set_num_threads(a.threads)
import face
import mouth
import words as W


def other(path):
    """count.py of the microphones' test, for the way it reads, joins and levels sound. The packages only its counting needs may be missing."""
    for name in ("onnxruntime", "jiwer", "whisper_normalizer"): sys.modules.setdefault(name, types.ModuleType(name))
    spec = importlib.util.spec_from_file_location("microphones", path)
    m = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(m)
    return m


def share(errors, total): return f"{100 * errors / max(total, 1):5.1f} wrong of 100 ({errors} of {total})"


MOVES = [-8, -5, -3, -2, -1, 0, 1, 2, 3, 5, 8]
def follows(opening, x):
    """How well the opening of the lips goes with the loudness of the speech when the sound is moved by each of the MOVES."""
    n = min(len(opening), len(x) * FPS // SR)
    X = np.abs(np.fft.rfft(x[: n * 640].reshape(n, 640) * np.hanning(640), axis=1))[:, 12:120]
    loud, good = np.log10((X ** 2).sum(1) + 1e-9), np.isfinite(opening[:n])
    if good.sum() < 20: return None
    o = np.interp(np.arange(n), np.flatnonzero(good), opening[:n][good])
    return [np.corrcoef(o[max(0, k) : n - max(0, -k)], loud[max(0, -k) : n - max(0, k)])[0, 1] for k in MOVES]


S = json.loads((a.session / "session.json").read_text())
M = other(a.home / "count.py")
rows = [r for r in S["rows"] if r.get("film") and (a.session / r["film"]).exists()]
if not rows: sys.exit("No films in this session.")
sounds = {id(r): M.read(a.session / r["file"]) for r in rows}
matcher = face.Matcher(a.home, mouth.REPO)

print(f"{len(rows)} films")
slides, opens, gaps, wide = [], [], [], []
for r in rows:
    x = sounds[id(r)]
    F, gap = face.pictures(a.session / r["film"], r["pictures"], r["start"], x.shape[1] / SR)
    L = face.track(F, a.home)
    V = face.box(F, L)
    r["seen"] = np.array([l is not None for l in L])
    r["match"] = matcher(M.level(x[0]), V) if V is not None else np.zeros(0)
    r["cuts"] = face.cuts(F, L) if r["language"] == "en" and r["kind"] in ("aloud", "whispered", "lips", "silent") else None
    r["pictured"] = len(r["pictures"]) / max(r["pictures"][-1] - r["pictures"][0], 1e-6)
    gaps.append(gap)
    wide += [np.ptp(l[:, 0]) * 1.5 for l in L if l is not None]
    if r["kind"] == "aloud" and r["match"].size and len(slides) < 8: slides.append(matcher.slid(M.level(x[0]), V, MOVES).mean(1))
    if r["kind"] == "aloud" and (c := follows(face.opening(L), x[0])): opens.append(c)
    m = mouth.visible(r["match"], r["seen"])
    r["fits"] = m is not None and np.nanmax(m) > 0
print(f"pictures a second: {np.median([r['pictured'] for r in rows]):.0f} (fewest {min(r['pictured'] for r in rows):.0f}), longest gap {1000 * max(gaps):.0f} ms, face {np.median(wide):.0f} points wide in 720")
for kind in dict.fromkeys(r["kind"] for r in rows):
    some = [r for r in rows if r["kind"] == kind]
    print(f"  {kind:10} {len(some):3} films, a face in {100 * np.mean(np.concatenate([r['seen'] for r in some])):.0f}% of the pictures, mouth and sound together in {sum(r['fits'] for r in some)}")
if slides:
    curve = np.mean(slides, 0)
    best = 40 * MOVES[int(np.argmax(curve))]
    print(f"mouth and sound fit best with the sound moved by {best} ms ({len(slides)} films; a flat row means that the matcher doesn't mind): " + ", ".join(f"{40 * k}: {c:.1f}" for k, c in zip(MOVES, curve)))
if opens:
    curve = np.nanmean(opens, 0)
    print(f"the lips' opening goes with the loudness best with the sound moved by {40 * MOVES[int(np.argmax(curve))]} ms ({len(opens)} films; open recordings, 47 people: -40): " + ", ".join(f"{40 * k}: {c:.2f}" for k, c in zip(MOVES, curve)))
if a.films: sys.exit()

# ---- words ----
from engine import Engine
from join import together, trusted
from lips import Lips

began = time.time()
R, L = Engine(a.home, a.model, a.speaker, a.threads), Lips(a.home)
sample = M.level(M.read(a.session / S["sample"])[0])
owner = R.voice(sample[: 20 * SR])
out = []


def hear(x, lock=True):
    x = M.level(x)
    text, said, told, near = R.read(x, owner if lock else None)
    return dict(text=text, said=said, told=told, near=near, like=float(R.voice(x) @ owner))


def versions(x, way, quiet):
    """What Ramble's ear makes of one take. With three microphones: one of them alone, and all three joined with Voice Lock's marks,
    which count only if the owner is at least as clear in them."""
    if quiet: return {"ear": hear(x[0], lock=False), "ear, Voice Lock on": hear(x[0])}
    if way == "today": return {"today": hear(x[0])}
    one = hear(x[0])
    X = M.spectrum(x[0])
    three = hear(M.joined(x, M.lock_marks(one["near"], X.shape[1], X.shape[0])))
    return {"one": one, "three": three if one["text"].strip() and three["text"].strip() and three["like"] >= one["like"] else one}


rooms, gains = {}, {}
if a.under is not None:
    for way in ("today", "three"):
        rooms[way] = M.read(a.session / f"room-{way}.wav")
        voice = np.median([M.loudness(sounds[id(r)][0], True) for r in rows if r["kind"] == "aloud" and r["way"] == way])
        gains[way] = voice - a.under - M.loudness(rooms[way][0], False)

english = {kind: [r for r in rows if r["kind"] == kind and r["cuts"] is not None] for kind in ("aloud", "whispered")}
for n, r in enumerate(rows):
    x, quiet = sounds[id(r)], r["kind"] in ("whispered", "lips")
    if a.under is not None and not quiet: x = M.louder(x, rooms[r["way"]], gains[r["way"]], [zlib.crc32(r["id"].encode()), 0])
    row = dict(id=r["id"], kind=r["kind"], way=r["way"], round=r.get("round", 1), language=r["language"], ref=r["text"], seconds=x.shape[1] / SR, texts={})
    said = versions(x, r["way"], quiet)
    best = said["three" if "three" in said else next(iter(said))]
    for name, h in said.items():
        row["texts"][name] = h["text"]
        if not quiet: row["texts"][f"{name} + mouth"] = mouth.gate(h["text"], h["said"], h["near"], r["match"], r["seen"])
    if r["cuts"] is not None:
        L.look(*r["cuts"])
        row["texts"]["lips alone"] = (L.sentences() or [""])[0]
        for name, h in said.items():
            row["texts"][f"{name} + lips"] = together(R, h["told"], L)
            if quiet or r["kind"] == "silent": row["texts"][f"{name} + lips, or lips"] = trusted(h["text"], row["texts"][f"{name} + lips"], row["texts"]["lips alone"])
        same = english.get(r["kind"], [])
        if r in same and (strange := next((q for q in same[same.index(r) + 1 :] + same if q["id"] != r["id"]), None)):
            L.look(*strange["cuts"])  # the control: the lips of another sentence
            row["texts"][f"{next(n for n, h in said.items() if h is best)} + wrong lips"] = together(R, best["told"], L)
    out.append(row)
    (a.session / "camera-texts.json").write_text(json.dumps(out, ensure_ascii=False, indent=1))

print(f"\nwords, {time.time() - began:.0f} s" + (f", the room added {a.under:g} dB under the voice" if a.under is not None else ""))


def table(some):
    total = sum(len(W.words(r["ref"])) for r in some)
    for name in some[0]["texts"]:
        blank = sum(not W.words(r["texts"][name]) for r in some)
        print(f"  {name:20} {share(sum(W.wrong(r['ref'], r['texts'][name]) for r in some), total)}" + (f", {blank} empty" if blank else ""))


groups = {}
for r in out:
    if r["kind"] != "silent": groups.setdefault((r["kind"], r["language"], r["way"]), []).append(r)
for (kind, language, way), some in groups.items():
    print(f"{kind}, {language}, {'today' if way == 'today' else 'three microphones'}: {len(some)} takes")
    table(some)
    rounds = sorted({r["round"] for r in some})
    if kind == "aloud" and len(rounds) > 1:  # people read a sentence quieter and worse the second time
        for n in rounds:
            print(f" read {'first' if n == 1 else 'second'}:")
            table([r for r in some if r["round"] == n])
for way in ("today", "three"):
    some = [r for r in out if r["kind"] == "silent" and r["way"] == way]
    if some:
        minutes = sum(r["seconds"] for r in some) / 60
        print(f"silent, {way}: words a minute: " + ", ".join(f"{name} {sum(len(W.words(r['texts'][name])) for r in some) / minutes:.0f}" for name in some[0]["texts"]))
