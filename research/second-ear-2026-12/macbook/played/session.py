# /// script
# requires-python = ">=3.11"
# dependencies = ["numpy", "scipy", "onnxruntime", "jiwer", "whisper-normalizer"]
# ///
"""Turns what the app recorded while two phones played into a session that count.py reads.

  uv run session.py RECORDED_FOLDER plan.json NEW_FOLDER [FIRST]

FIRST is the number of the first person the app heard, 1 if left out. If it missed the first tone, every text belongs to the wrong person, and count.py
shows nearly every word as wrong in every way: then it was 2.
The tone before each person tells when their words come. Cuts the same stretch out of both ways, and leaves out what isn't fair: a sentence whose
two recordings don't hold the same sound at the same place, or in which the noise was off once.
"""
import json, sys
from pathlib import Path

import numpy as np
from scipy.io import wavfile
from scipy.signal import correlate

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
from count import SR, loudness, read

BEFORE, AFTER = 0.8, 0.3  # seconds kept around the words: changing to the three microphones takes up to 1.2 s, and count.py reads 0.8 s as the room


def shifted(a, b):
    """How much later b's sound comes than a's, in seconds, and how far that place stands over all others."""
    c = np.abs(correlate(np.diff(b), np.diff(a), mode="full", method="fft"))  # the treble tells the place best
    return (int(c.argmax()) - (len(a) - 2)) / SR, float(c.max() / np.median(c))


def main():
    recorded, plan, out = (Path(p).resolve() for p in sys.argv[1:4])
    skipped = int(sys.argv[4]) - 1 if len(sys.argv) > 4 else 0
    P, pieces = json.loads(plan.read_text()), json.loads((recorded / "pieces.json").read_text())["pieces"]
    out.mkdir(parents=True, mode=0o700)
    rows, moved = [], []
    # The tones come every P["block"] seconds. If a phone or the Mac paused, they don't, and nobody knows whose words come after that.
    begins = {p["block"]: p["blockStart"] for p in pieces}
    first = min(begins)
    paused = [b for b, begin in begins.items() if abs(begin - begins[first] - (b - first) * P["block"]) > 2]
    if paused:
        print(f"a phone or the Mac paused before person {min(paused) + skipped + 1}: left out from there on")
        pieces = [p for p in pieces if p["block"] < min(paused)]
    for block in sorted({p["block"] for p in pieces}):
        if block + skipped >= len(P["blocks"]): break
        mine, person, name = [p for p in pieces if p["block"] == block], P["blocks"][block + skipped], f"{block + skipped + 1:02d}-sample.wav"

        def cut(piece, at, long):
            """A stretch of a recording, by its time in the person's block."""
            y = read(recorded / piece["file"])
            i = round((piece["blockStart"] + at - piece["start"]) * SR)
            j = i + round(long * SR)
            return y[:, i:j] if i >= 0 and j <= y.shape[1] else None

        sample = next((p for p in mine if p.get("slot") is None), None)
        if sample: sample = cut(sample, P["sample"] - 0.2, person["sample"] + 0.4)
        if sample is None:
            print(f"person {block + skipped + 1}: the voice sample is missing or cut off, left out")
            continue
        wavfile.write(out / name, SR, sample[0])
        for k, sentence in enumerate(person["sentences"]):
            two = {p["way"]: p for p in mine if p.get("slot") is not None and p["slot"] // 2 == k}
            if len(two) < 2: continue
            takes = {w: cut(p, P["firstSlot"] + p["slot"] * P["slot"] + P["speech"] - BEFORE, BEFORE + sentence["seconds"] + AFTER) for w, p in two.items()}
            if any(y is None for y in takes.values()):
                print(sentence["id"], "left out, cut off")
                continue
            late, clear = shifted(takes["today"][0], takes["three"][0])
            if abs(late) > 0.05 or clear < 20:
                print(f"{sentence['id']} left out, the two sounds aren't the same ({1000 * late:+.0f} ms, {clear:.0f})")
                continue
            moved.append(1000 * late)
            for way, y in takes.items():
                file = f"{sentence['id']}-{way}.wav"
                wavfile.write(out / file, SR, y.T.squeeze())
                rows.append({"id": sentence["id"], "who": person["who"], "sample": name, "kind": "aloud", "language": person["language"], "text": sentence["text"], "way": way,
                             "round": two[way]["slot"] % 2 + 1, "file": file, "bypassed": True, "noise": person["noise"], "room": float(loudness(y[0, : int(0.8 * SR)], False))})
    if not rows: sys.exit("nothing to count")
    # The noise counts as on when the room before the words is at most 10 dB under what is usual for that way and that loudness.
    usual = {w: np.median([r["room"] - r["noise"] for r in rows if r["way"] == w]) for w in ("today", "three")}
    quiet = {r["id"] for r in rows if r["room"] - r["noise"] < usual[r["way"]] - 10}
    if quiet: print("the noise was off:", ", ".join(sorted(quiet)))
    rows = sorted((r for r in rows if r["id"] not in quiet), key=lambda r: (r["id"], r["round"]))
    (out / "session.json").write_text(json.dumps({"version": 3, "sample": rows[0]["sample"], "rows": rows}, ensure_ascii=False, indent=1))
    print(f"{len(rows) // 2} sentences of {len({r['who'] for r in rows})} people; the three hear the same sound {np.median(moved):+.0f} ms from today's ({min(moved):+.0f} to {max(moved):+.0f})")


if __name__ == "__main__":
    main()
