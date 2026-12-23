"""On the rented machine: recordings of public speakers become pieces, and the teachers' texts become lessons. Prints counts, never words.

cut.py pieces DIR    DIR/plan.json {person: {"learn": [recording], "test": [recording]}}, oldest first, DIR/yo/<recording>.wav, DIR/captions.json {recording:
                     [[start, end, text]]} and DIR/known.json {recording: [[start, end]]}, stretches the model may have learned from. Writes <person>/wav,
                     pieces.jsonl (to teach) and test.jsonl (with the people's text as "human"), and turns FLAC of people cut elsewhere into WAV.
cut.py ask DIR       pieces.jsonl and wav/ of everybody together, as ../daily-teach/server/small.py wants them.
cut.py lessons DIR   texts.jsonl of the teachers becomes <person>/learn.jsonl, by the rules of ../daily-teach.
"""
import json
import sys
from collections import Counter
from pathlib import Path

import rules

LEARN, TEST, PIECE = 46 * 60, 20 * 60, 20.0


def rows(p):
    return [json.loads(x) for x in Path(p).read_text(encoding="utf-8").splitlines()]


def put(p, rs):
    Path(p).write_text("".join(json.dumps(r, ensure_ascii=False) + "\n" for r in rs), encoding="utf-8")


def loudness(x, hop=160):
    import numpy as np
    n = len(x) // hop
    return (10 * np.log10((x[:n * hop].reshape(n, hop) ** 2).mean(1) + 1e-10)).tolist()


def spoken(captions, pauses, end):
    """Neighbouring captions become pieces of 2 to 20 seconds. A piece begins and ends in a pause of the sound near the edge of a caption; where there is
    none within 0.6 seconds, the captions stay together, and if that grows too long they are left out."""
    def near(t):
        c = min((c for c, _ in pauses), key=lambda c: abs(c - t), default=None)
        return c if c is not None and abs(c - t) <= .6 else None
    caps = sorted((float(a), float(b), t) for a, b, t in captions if t.strip())
    out, begin, text = [], None, []
    for k, (a, b, t) in enumerate(caps):
        if begin is None:
            begin, text = near(a) if a > .6 else 0.0, []
            if begin is None:
                continue
        text.append(t)
        after = caps[k + 1][0] if k + 1 < len(caps) else end
        stop = near(b if after - b > .6 else (b + after) / 2)
        if stop is None or stop <= begin:
            if b - begin > PIECE:
                begin = None
            continue
        ahead = caps[k + 1][1] - begin if k + 1 < len(caps) else 99
        if after - b > 1.5 or ahead > PIECE or stop - begin > 12:
            if 2 <= stop - begin <= PIECE:
                out.append((round(begin, 2), round(stop, 2), " ".join(text)))
            begin = None
    return out


def pieces(d):
    import soundfile as sf
    plan = json.loads((d / "plan.json").read_text()) if (d / "plan.json").exists() else {}
    captions, known = (json.loads((d / f"{n}.json").read_text()) if plan else {} for n in ("captions", "known"))
    for who, p in plan.items():
        (d / who / "wav").mkdir(parents=True, exist_ok=True)
        n = 0
        for part, name, most in (("test", "test", TEST), ("learn", "pieces", LEARN)):
            out, total, left = [], 0, 0
            for rec in p[part] if part == "test" else reversed(p[part]):        # the newest lessons, as at home
                x, rate = sf.read(d / "yo" / f"{rec}.wav", dtype="float32")
                assert rate == 16000 and x.ndim == 1
                db = loudness(x)
                cuts = spoken(captions[rec], rules.pauses(db, least=.15), len(x) / rate) if part == "test" else [(a, b, "") for a, b in rules.pieces(len(x) / rate, db)]
                for a, b, text in cuts if part == "test" else reversed(cuts):
                    if total >= most:
                        break
                    if part == "test" and any(min(b, d1) - max(a, c1) > 0 for c1, d1 in known.get(rec, [])):
                        left += 1
                        continue
                    n += 1
                    i = f"{who}-{n:04d}"
                    sf.write(d / who / "wav" / f"{i}.wav", x[int(a * rate):int(b * rate)], rate, subtype="PCM_16")
                    out.append({"id": i, "audio": f"wav/{i}.wav", "duration": round(b - a, 3), **({"human": text} if part == "test" else {})})
                    total += b - a
            put(d / who / f"{name}.jsonl", out if part == "test" else out[::-1])
            print(who, name, len(out), "pieces", round(total / 60, 1), "min; left out as known", left, flush=True)
    for f in d.glob("*/wav/*.flac"):
        x, rate = sf.read(f, dtype="int16")
        sf.write(f.with_suffix(".wav"), x, rate, subtype="PCM_16")
        f.unlink()


def everybody(d):
    return sorted(p.parent.name for p in d.glob("*/pieces.jsonl"))


def ask(d, weights):
    """The teachers write the lessons, and the held-back pieces too: that says whether the people's text fits the sound."""
    (d / "wav").mkdir(exist_ok=True)
    out, lang = [], {}
    for who in everybody(d):
        for r in rows(d / who / "pieces.jsonl") + rows(d / who / "test.jsonl"):
            (d / "wav" / f"{r['id']}.wav").symlink_to(d / who / r["audio"])
            out.append({"id": r["id"], "seconds": r["duration"]})
            lang[r["id"]] = "en" if who.startswith("E") else "ru"
    put(d / "pieces.jsonl", out)
    (d / "small.json").write_text(json.dumps({**json.loads(Path(weights).read_text()), "lang": lang}))
    print(len(out), "pieces", round(sum(r["seconds"] for r in out) / 60), "min")


def lessons(d):
    texts = {r["id"]: r for r in rows(d / "texts.jsonl") if "id" in r}
    for who in everybody(d):
        out, why = [], Counter()
        for r in rows(d / who / "pieces.jsonl"):
            t = (texts.get(r["id"]) or {}).get("spoken") or ""
            reason = rules.drop_reason(t, r["duration"])
            why[reason or "taught"] += 1
            if not reason:
                out.append({"id": r["id"], "audio": r["audio"], "duration": r["duration"], "text": rules.to_alphabet(t)})
        put(d / who / "learn.jsonl", out)
        put(d / "out" / f"{who}-teacher.jsonl", [{"id": r["id"], "text": (texts.get(r["id"]) or {}).get("spoken") or ""} for r in rows(d / who / "test.jsonl")])
        print(who, dict(why), round(sum(r["duration"] for r in out) / 60, 1), "min")


if __name__ == "__main__":
    what, d = sys.argv[1], Path(sys.argv[2]).resolve()
    (d / "out").mkdir(exist_ok=True)
    {"pieces": pieces, "lessons": lessons}[what](d) if what != "ask" else ask(d, sys.argv[3])
