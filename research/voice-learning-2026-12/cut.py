"""On the rented machine: recordings of public speakers become pieces, and the teachers' texts become lessons. Prints counts, never words.

cut.py pieces DIR    DIR/plan.json {person: {"learn": [recording], "test": [recording]}}, oldest first, DIR/yo/<recording>.wav, DIR/captions.json {recording:
                     [[start, end, text]]}. Writes <person>/wav, pieces.jsonl (to teach) and test.jsonl. A held-back talk is read in pieces and judged as
                     one text, so the first piece of a "talk" carries the "human" text of all. FLAC of people cut elsewhere becomes WAV.
cut.py ask DIR       pieces.jsonl and wav/ of everybody together, as ../daily-teach/server/small.py wants them.
cut.py lessons DIR   texts.jsonl of the teachers becomes <person>/learn.jsonl, by the rules of ../daily-teach.
"""
import json
import sys
from collections import Counter
from pathlib import Path

import rules

LEARN, TEST = 46 * 60, 20 * 60


def rows(p):
    return [json.loads(x) for x in Path(p).read_text(encoding="utf-8").splitlines()]


def put(p, rs):
    Path(p).write_text("".join(json.dumps(r, ensure_ascii=False) + "\n" for r in rs), encoding="utf-8")


def loudness(x, hop=160):
    import numpy as np
    n = len(x) // hop
    return (10 * np.log10((x[:n * hop].reshape(n, hop) ** 2).mean(1) + 1e-10)).tolist()


def stretch(captions, pauses, end, most):
    """(end, text) of the first `most` seconds of a talk: it ends in the pause nearest to the edge of a caption."""
    caps = sorted((float(a), float(b), t) for a, b, t in captions if t.strip())
    stop = next((b for _, b, _ in caps if b >= most), None)
    if stop is None:
        return end, " ".join(t for _, _, t in caps)
    return min((c for c, _ in pauses), key=lambda c: abs(c - stop)), " ".join(t for _, b, t in caps if b <= stop)


def whole(end, db, least=8, most=20):
    """(start, end) of pieces that leave nothing out: each ends in the quietest tenth of a second in reach, pause or no pause."""
    import numpy as np
    soft, out, s = np.convolve(db, np.ones(10) / 10, "same"), [], 0.0
    while end - s > most:
        a = int((s + least) * 100)
        out.append((s, (a + int(np.argmin(soft[a:int((s + most) * 100)]))) / 100))
        s = out[-1][1]
    return out + [(s, end)]


def pieces(d):
    import soundfile as sf
    plan = json.loads((d / "plan.json").read_text()) if (d / "plan.json").exists() else {}
    captions = json.loads((d / "captions.json").read_text(encoding="utf-8")) if plan else {}
    for who, p in plan.items():
        (d / who / "wav").mkdir(parents=True, exist_ok=True)
        n = 0
        for part, name, most in (("test", "test", TEST), ("learn", "pieces", LEARN)):
            out, total = [], 0
            for rec in p[part]:
                if total >= most - 60:
                    break
                x, rate = sf.read(d / "yo" / f"{rec}.wav", dtype="float32")
                assert rate == 16000 and x.ndim == 1
                db, end, human = loudness(x), len(x) / rate, None
                if part == "test":
                    end, human = stretch(captions[rec], rules.pauses(db, least=.15), end, most - total)
                    db = db[:int(end * 100)]
                for a, b in whole(end, db) if part == "test" else rules.pieces(end, db):
                    if part == "learn" and total >= most:
                        break
                    n += 1
                    i = f"{who}-{n:04d}"
                    sf.write(d / who / "wav" / f"{i}.wav", x[int(a * rate):int(b * rate)], rate, subtype="PCM_16")
                    out.append({"id": i, "audio": f"wav/{i}.wav", "duration": round(b - a, 3), **({"talk": f"{who}-{rec}", "human": human} if part == "test" else {})})
                    total, human = total + b - a, ""
            put(d / who / f"{name}.jsonl", out)
            print(who, name, len(out), "pieces", round(total / 60, 1), "min", flush=True)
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
