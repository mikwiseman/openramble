"""On the rented machine: recordings of public speakers become pieces, and the teachers' texts become lessons. Prints counts, never words.

cut.py pieces DIR    DIR/plan.json {person: {"learn": [recording], "test": [recording]}}, oldest first, DIR/yo/<recording>.wav, DIR/captions.json {recording:
                     [[start, end, text]]}. Writes <person>/wav, pieces.jsonl (to teach) and test.jsonl. A held-back talk is read in pieces and judged as
                     one text, so the first piece of a "talk" carries the "human" text of all. FLAC of people cut elsewhere becomes WAV.
cut.py ask DIR       pieces.jsonl and wav/ of everybody together, as ../daily-teach/server/small.py wants them.
cut.py lessons DIR   texts.jsonl of the teachers becomes <person>/learn.jsonl, by the rules of ../daily-teach.
cut.py human DIR     the lessons whose text by people is usable too: <person>/human.jsonl with that text, <person>/same.jsonl the same lessons with the
                     teacher's. The people's text is in pieces.jsonl ("human", null where a word was unclear) or in DIR/lesson-captions.json, like
                     captions.json; captions are divided among the pieces by the teacher's words.
"""
import json
import re
import sys
from collections import Counter
from difflib import SequenceMatcher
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


def edge(pairs, at, most=5):
    """The first caption word behind the edge that lies before the teacher's word `at`, or None when nobody can say. `pairs` are words both have."""
    i, j = max((p for p in pairs if p[0] < at), default=(-1, -1))
    k, m = min((p for p in pairs if p[0] >= at), default=(at + most + 1, 0))
    left, right, between = at - 1 - i, k - at, m - j - 1
    if max(left, right) > most:
        return None
    if between == 0 or left == 0 and between <= right:
        return j + 1
    if right == 0 and between <= left:
        return m
    return j + 1 + left if between == left + right else None


def divided(texts, captions):
    """The words of the captions for every piece, None where an edge is not clear. `texts` are the teacher's, in the order of the talk."""
    tokens = [(t, w) for t in re.sub(r"\[[^\]]*\]|\([^)]*\)", " ", captions).split() for w in rules.words(t) or [""]]
    a, b, starts = [], [w for _, w in tokens], [0]
    for t in texts:
        a += rules.words(t)
        starts.append(len(a))
    pairs = [(x + n, y + n) for x, y, size in SequenceMatcher(None, a, b, autojunk=False).get_matching_blocks() if size > 1 for n in range(size)]
    edges, out = [edge(pairs, at) for at in starts], []
    for i, j in zip(edges, edges[1:]):
        some = [] if i is None or j is None else [t for n, (t, _) in enumerate(tokens[i:j]) if n == 0 or t is not tokens[i + n - 1][0]]
        out.append(" ".join(some) or None)
    return out


def human(d):
    """Lessons with the text people wrote. What cannot be used of it falls out for both texts."""
    said = {r["id"]: r.get("spoken") or "" for r in rows(d / "texts.jsonl") if "id" in r}
    plan = json.loads((d / "plan.json").read_text()) if (d / "plan.json").exists() else {}
    captions = json.loads((d / "lesson-captions.json").read_text(encoding="utf-8")) if plan else {}
    for who in sorted(p.parent.name for p in d.glob("*/learn.jsonl")):
        all_, taught, why = rows(d / who / "pieces.jsonl"), {r["id"]: r for r in rows(d / who / "learn.jsonl")}, Counter()
        if who in plan:
            theirs = divided([(taught.get(r["id"]) or {}).get("text") or said.get(r["id"], "") for r in all_], " ".join(t for rec in plan[who]["learn"] for _, _, t in sorted(captions[rec])))
        else:
            theirs = [r["human"] for r in all_]
        one, other = [], []
        for r, t in zip(all_, theirs):
            if r["id"] not in taught:
                continue
            t = rules.to_alphabet(re.sub(r"(?<!\S)[\w']+-(?=[\s.,?!]|$)", " ", t or ""))             # a word broken off, "wh-"
            off, n = rules.wrong(taught[r["id"]]["text"], t)
            reason = "unclear" if not t else rules.drop_reason(t, r["duration"]) or ("something else" if off > n / 2 else "")
            why[reason or "usable"] += 1
            if not reason:
                one.append({**taught[r["id"]], "text": t})
                other.append(taught[r["id"]])
        put(d / who / "human.jsonl", one)
        put(d / who / "same.jsonl", other)
        off, n = map(sum, zip(*(rules.wrong(o["text"], h["text"]) for h, o in zip(one, other))))
        print(who, dict(why), round(sum(r["duration"] for r in one) / 60, 1), "min; the teacher differs from people in", round(100 * off / n, 1), "of 100 words", flush=True)


if __name__ == "__main__":
    what, d = sys.argv[1], Path(sys.argv[2]).resolve()
    (d / "out").mkdir(exist_ok=True)
    {"pieces": pieces, "lessons": lessons, "human": human}[what](d) if what != "ask" else ask(d, sys.argv[3])
