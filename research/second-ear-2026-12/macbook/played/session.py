# /// script
# requires-python = ">=3.11"
# dependencies = ["numpy", "scipy", "onnxruntime", "jiwer", "whisper-normalizer"]
# ///
"""Turns what the app recorded while two phones played into a session that count.py reads.

  uv run session.py RECORDED_FOLDER plan.json voices.wav NEW_FOLDER

Finds out by listening which person each block is, cuts the same stretch out of both ways, and leaves out what isn't fair: a sentence whose two
recordings don't hold the same words at the same place, or in which the noise was off once.
"""
import json, sys
from pathlib import Path

import numpy as np
from scipy.io import wavfile
from scipy.signal import correlate

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
from count import SR, loudness, read

BEFORE, AFTER = 1.0, 0.5  # seconds kept around the words


def place(x, sound):
    """Where the sound lies in a recording, in seconds, and how far that place stands over all others."""
    X, S = (np.diff(v) for v in (x, sound))  # the treble tells the place best
    c = np.abs(correlate(X, S, mode="valid" if len(X) >= len(S) else "full", method="fft"))
    return int(c.argmax()) / SR, float(c.max() / np.median(c))


def main():
    recorded, plan, played, out = (Path(p).resolve() for p in sys.argv[1:5])
    P, pieces = json.loads(plan.read_text()), json.loads((recorded / "pieces.json").read_text())["pieces"]
    voices = read(played)[0]
    cut = lambda b, at, long: voices[int((P["setup"] + b * P["block"] + at) * SR) :][: int(long * SR)]
    samples = [cut(b, P["sample"], p["sample"]) for b, p in enumerate(P["blocks"])]
    out.mkdir(parents=True, mode=0o700)
    rows, late = [], []
    for block in sorted({p["block"] for p in pieces}):
        mine = [p for p in pieces if p["block"] == block]
        sample = next(p for p in mine if p["slot"] is None)
        x = read(recorded / sample["file"])[0]
        marks = [place(x, s)[1] for s in samples]
        b = int(np.argmax(marks))
        person = P["blocks"][b]
        if marks[b] < 2 * sorted(marks)[-2]:
            print(f"block {block + 1}: nobody of the plan is heard clearly, left out")
            continue
        at = place(x, samples[b])[0]
        name = f"{b + 1:02d}-sample.wav"
        wavfile.write(out / name, SR, x[max(0, int((at - 0.2) * SR)) : int((at + person["sample"] + 0.2) * SR)])
        for k, sentence in enumerate(person["sentences"]):
            two = {p["way"]: p for p in mine if p["slot"] is not None and p["slot"] // 2 == k}
            if len(two) < 2: continue
            sound = cut(b, P["firstSlot"] + 2 * k * P["slot"] + P["speech"], sentence["seconds"])
            takes, bad = {}, []
            for way, p in two.items():
                y = read(recorded / p["file"])
                words, clear = place(y[0], sound)
                if clear < 8: bad.append(f"{way}: the words aren't clear in the sound ({clear:.0f})")
                i, j = int((words - BEFORE) * SR), int((words + sentence["seconds"] + AFTER) * SR)
                if i < 0 or j > y.shape[1]: bad.append(f"{way}: cut off")
                takes[way] = y[:, max(i, 0) : j]
                if p["start"] is not None:
                    late.append(p["start"] + words - p["blockStart"] - (P["firstSlot"] + p["slot"] * P["slot"] + P["speech"]))
            if bad:
                print(sentence["id"], "left out,", "; ".join(bad))
                continue
            for way, y in takes.items():
                file = f"{sentence['id']}-{way}.wav"
                wavfile.write(out / file, SR, y.T.squeeze())
                rows.append({"id": sentence["id"], "who": person["who"], "sample": name, "kind": "aloud", "language": person["language"], "text": sentence["text"], "way": way,
                             "round": two[way]["slot"] % 2 + 1, "file": file, "bypassed": True, "noise": person["noise"], "room": float(loudness(y[0, : int(0.8 * SR)], False))})
    # The noise counts as on when the room before the words is at most 10 dB under what is usual for that way and that loudness.
    usual = {w: np.median([r["room"] - r["noise"] for r in rows if r["way"] == w]) for w in ("today", "three")}
    quiet = {r["id"] for r in rows if r["room"] - r["noise"] < usual[r["way"]] - 10}
    if quiet: print("the noise was off:", ", ".join(sorted(quiet)))
    rows.sort(key=lambda r: (r["id"], r["round"]))
    session = {"version": 3, "sample": rows[0]["sample"], "rows": [r for r in rows if r["id"] not in quiet]}
    (out / "session.json").write_text(json.dumps(session, ensure_ascii=False, indent=1))
    print(f"{len(session['rows']) // 2} sentences of {len({r['who'] for r in session['rows']})} people")
    if late: print(f"words begin {1000 * np.median(late):+.0f} ms from the plan, at most {1000 * np.max(np.abs(np.array(late) - np.median(late))):.0f} ms apart")


if __name__ == "__main__":
    main()
