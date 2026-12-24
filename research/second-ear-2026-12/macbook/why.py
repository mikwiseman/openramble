# /// script
# requires-python = ">=3.11"
# dependencies = ["numpy", "scipy", "onnxruntime", "jiwer", "whisper-normalizer"]
# ///
"""Why does today's sound hear worse than one plain microphone? Looks at one session of the test app, octave by octave.

  uv run why.py SESSION_FOLDER                                   only measures: how far the voice stands over the room at each pitch, each way
  uv run why.py SESSION_FOLDER --engine ... --model ... --speaker ... --under 6 --times 4
  uv run why.py SESSION_FOLDER --engine ... --model ... --speaker ... --even --times 4

The second form adds the session's own room again, but the same for every way: at each pitch equally far under the voice of that very take. What is left between
the ways is then not their share of noise. Room that is in a take already can't be taken away, so a small --under does not make the ways alike.
The third form adds only what is missing: at each pitch the better placed way gets as much more room as brings its middle voice as close to it as the other way's.
Both also try the cheap repair, today's sound turned by an equalizer to the colour of a plain microphone.
Texts stay in SESSION_FOLDER; only counts are printed.
"""
import argparse, json
from pathlib import Path

import numpy as np

import count
from count import H, N, SR, spectrum, sound

EDGES = np.array([125, 250, 500, 1000, 2000, 4000, 8000])
NAMES = ["125", "250", "500", "1k", "2k", "4k-8k"]
WORDS = slice(1, 5)  # 250 to 4000 Hz, where the loudness of voice and room is set
PITCH = np.arange(N // 2 + 1) * SR / N


def octaves(X):
    """Mean power of each octave in each moment, [octave, time]."""
    P = np.abs(X) ** 2
    return np.stack([P[(PITCH >= a) & (PITCH < b)].sum(0) for a, b in zip(EDGES, EDGES[1:])])


def db(x): return 10 * np.log10(x + 1e-20)


def turned(x, gains):
    """The sound with other loudness at each pitch: gains in dB for each octave, smooth between them."""
    at = np.interp(np.log2(np.maximum(PITCH, 1)), np.log2(EDGES[:-1] * 2**0.5), gains)
    return np.stack([sound(spectrum(c) * 10 ** (at[:, None] / 20), len(c)) for c in np.atleast_2d(x)])


def voice(x):
    """Power of the voice at each octave: the louder moments of the take."""
    P = octaves(spectrum(x))
    e = P[WORDS].sum(0)
    return P[:, e > np.percentile(e, 95) / 30].mean(1)


def main():
    p = argparse.ArgumentParser()
    p.add_argument("session", type=Path)
    for name in ("engine", "model", "speaker"): p.add_argument("--" + name)
    p.add_argument("--under", type=float)
    p.add_argument("--even", action="store_true")
    p.add_argument("--times", type=int, default=3)
    a = p.parse_args()
    S = json.loads((a.session / "session.json").read_text())
    # The room alone before the first word: version 1 of the app waited 0.4 s, version 2 waits 0.9 s.
    lead = int((0.4 if S.get("version", 1) == 1 else 0.8) * SR)
    by = {}
    for r in S["rows"]:
        if r.get("kind", "aloud") == "aloud": by.setdefault(r["id"], {})[r["way"]] = r
    by = {i: two for i, two in sorted(by.items()) if len(two) == 2}
    if S.get("version", 1) > 1: by = count.without_quiet(a.session, by)
    takes = {(i, w): count.read(a.session / two[w]["file"]) for i, two in by.items() for w in ("today", "three")}
    heard = {"today": {i: takes[i, "today"][0] for i in by}, "one": {i: takes[i, "three"][0] for i in by}}
    for i, two in by.items():
        if two["three"].get("apple"):
            heard.setdefault("same" if two["three"].get("bypassed") else "apple", {})[i] = count.read(a.session / two["three"]["apple"])[0]

    V = {w: {i: voice(x) for i, x in some.items()} for w, some in heard.items()}
    # The room under the takes, over all their first moments, so that no single piece of a song decides.
    R = {w: np.mean([octaves(spectrum(x[:lead])).mean(1) for x in some.values()], 0) for w, some in heard.items()}
    files = {w: [count.read(f) for f in (a.session / f"room-{w}.wav", a.session / f"room2-{w}.wav") if f.exists()] for w in ("today", "three")}

    print(f"{'dB in each octave':52}" + "".join(f"{n:>8}" for n in NAMES) + "   250-4k")
    line = lambda name, x, whole: print(f"{name:52}" + "".join(f"{v:8.1f}" for v in x) + f"{whole:9.1f}")
    for w in heard:
        v, r = np.array(list(V[w].values())), R[w]
        clean = lambda voice, room: db(np.maximum(voice - room, voice * 0.1)) - db(room)
        line(f"voice over room, {w} ({len(v)} takes)", np.median(clean(v, r), 0), np.median(clean(v[:, WORDS].sum(1), r[WORDS].sum())))
    for w, k in (("today", "today"), ("one", "three")):
        for n, x in enumerate(files[k], 1):
            r = octaves(spectrum(x[0])).mean(1)
            v = np.median(np.array(list(V[w].values())), 0)
            line(f"the same against the room alone, recording {n}, {w}", db(v) - db(r), db(v[WORDS].sum()) - db(r[WORDS].sum()))
    for w in heard:
        v = np.median(db(np.array(list(V[w].values()))), 0)
        line(f"colour of the voice, {w} (against 500-1000 Hz)", v - v[2], 0)
    for w, k in (("today", "today"), ("one", "three")):
        for n in (1, 2):
            some = [db(V[w][i][WORDS].sum()) for i, two in by.items() if two[k]["round"] == n]
            if some: print(f"voice, {w}, reading {n}: {np.median(some):.1f} dB in {len(some)} takes")
    if a.under is None and not a.even: return
    if a.under is not None and a.even: p.error("--even or --under, not both")

    ear = count.Ear(a.engine, a.model, a.speaker)
    owner = ear.voice(count.level(count.read(a.session / S["sample"])[0])[: 20 * SR])
    # The voice alone: V holds the room too, and more of it in the way that hears worse.
    C = {w: {i: np.maximum(V[w][i] - R[w], V[w][i] * 0.1) for i in V[w]} for w in ("today", "one")}
    reached, meant = {"today": [], "one": []}, {"today": [], "one": []}
    # One shape of room for every way: the middle of what the two ways heard, so many dB under the voice of the take.
    usual = {w: np.median(db(np.array(list(C[w].values()))), 0) for w in ("today", "one")}
    own = {w: usual[w] - db(R[w]) for w in usual}
    shape = np.mean([own[w] for w in own], 0)
    # The same distance at each pitch for every take of every way. Set by one middle voice, not by each voice: today's has more
    # of its strength at 250 Hz, and a distance set by the sum would put its room 2 dB higher at every pitch.
    middle = 10 ** (np.mean([np.median(db(np.array(list(C[w].values()))), 0) - db(np.median([c[WORDS].sum() for c in C[w].values()])) for w in ("today", "one")], 0) / 10)
    alike = middle / 10 ** (shape / 10)
    distance = np.minimum(own["today"], own["one"]) if a.even else shape + db(alike[WORDS].sum()) - db(middle[WORDS].sum()) + a.under
    colour = np.median(db(np.array(list(V["one"].values()))), 0) - np.median(db(np.array(list(V["today"].values()))), 0)
    colour -= colour[2]

    def noisy(i, way, turn):
        w = "one" if way == "three" else "today"
        x, v = takes[i, way], C[w][i]
        target = (10 ** (usual[w] / 10) if a.even else v) / 10 ** (distance / 10)
        missing = np.maximum(target - R[w], target * 1e-3)
        room = files[way][turn % len(files[way])]
        plain = db(octaves(spectrum(room[0])).mean(1))
        gains = db(missing) - plain
        # Gains are smooth between octaves, so an octave gets a little of its neighbours. Measure and correct, where the added room counts at all.
        for _ in range(6):
            off = db(missing) - db(octaves(spectrum(turned(room[:1], gains)[0])).mean(1))
            gains = gains + np.where(missing > R[w] / 30, off, 0)
        added = turned(room, gains)
        reached[w].append(db(v) - db(R[w] + octaves(spectrum(added[0])).mean(1)))
        meant[w].append(db(v) - db(R[w] + missing))
        return count.louder(x, added, 0, [int(i), turn])

    rows = []
    for i, two in by.items():
        r = two["today"]
        for turn in range(a.times):
            today, three = noisy(i, "today", turn), noisy(i, "three", turn)
            texts = count.heard(ear, None, owner, today, three)
            texts["today+eq"] = {"text": ear.text(count.level(turned(today, colour)[0]), owner)}
            rows.append({"id": i, "language": r["language"], "ways": {w: {**t, "wrong": count.wrong(r["text"], t["text"], r["language"])} for w, t in texts.items()}})
    (a.session / f"texts-why-{'even' if a.even else f'under-{a.under:g}'}.json").write_text(json.dumps(rows, ensure_ascii=False, indent=1))
    print("\nthe same room for every way, " + ("as near as in the worse placed way" if a.even else f"{a.under:g} dB under the voice at 250 to 4000 Hz") + f", {a.times} pieces")
    print(f"{'dB in each octave':52}" + "".join(f"{n:>8}" for n in NAMES))
    for w in reached: line(f"meant, {w}", np.median(meant[w], 0), 0)
    for w in reached: line(f"voice alone over all the room after adding, {w}", np.median(reached[w], 0), 0)
    names = {**count.WAYS, "today+eq": "today's sound in the colour of a plain microphone"}
    for language in (None, "en", "ru"):
        some = [r for r in rows if language in (None, r["language"])]
        if not some: continue
        print(f"\n{language or 'both languages'}\n  {count.share(some, 'today')}  {names['today']}")
        for way in ("today+eq", "one", "three+lock"): print(f"  {count.share(some, way)}  {names[way]}: {count.against(some, way, 'today')}")
        print(f"      three+lock against one: {count.against(some, 'three+lock', 'one')}")
    # People read the second time quieter and faster, so which way came first is part of the result.
    print()
    for n, order in ((1, "first"), (2, "second")):
        some = [r for r in rows if by[r["id"]]["today"]["round"] == n]
        if not some: continue
        print(f"today's sound read {order}: {count.share(some, 'today')}")
        for way, base in (("today+eq", "today"), ("one", "today"), ("three+lock", "today"), ("three+lock", "one")):
            print(f"  {way} against {base}: {count.against(some, way, base)}")


if __name__ == "__main__":
    main()
