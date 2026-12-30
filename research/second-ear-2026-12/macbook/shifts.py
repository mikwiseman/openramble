# /// script
# requires-python = ">=3.11"
# dependencies = ["numpy", "scipy", "onnxruntime", "jiwer", "whisper-normalizer"]
# ///
"""The same count, but every take is heard several times, each time beginning a few hundredths of a second later. The same sound, begun up to 0.1 s later, gave 21 wrong
words where it had given 15, so one hearing of each take is partly luck. Added after the first count: an extra that decides nothing. No sound is added or changed, and nothing of the voice is cut: 0.9 s of room come before it.

  uv run shifts.py hear SESSION_FOLDER --engine ... --model ... --speaker ... --ms 0,10,20
  uv run shifts.py show SESSION_FOLDER ...

Texts stay in SESSION_FOLDER; only counts are printed.
"""
import argparse, json, sys
from pathlib import Path

import numpy as np

import count
from count import SR


def pairs(session):
    S = json.loads((session / "session.json").read_text())
    by = {}
    for r in S["rows"]:
        if r.get("kind", "aloud") == "aloud": by.setdefault(r["id"], {})[r["way"]] = r
    by = {i: two for i, two in by.items() if len(two) == 2}
    if S.get("version", 1) > 1: by = count.without_quiet(session, by)
    return S, by, {i: min(two, key=lambda w: S["rows"].index(two[w])) for i, two in by.items()}


def main():
    p = argparse.ArgumentParser()
    p.add_argument("what", choices=["hear", "show"])
    p.add_argument("session", type=Path, nargs="+")
    for name in ("engine", "model", "speaker"): p.add_argument("--" + name)
    p.add_argument("--ms", default="0,10,20,30,40,50,60,70")
    a = p.parse_args()
    if a.what == "hear":
        s = a.session[0]
        S, by, _ = pairs(s)
        ear = count.Ear(a.engine, a.model, a.speaker)
        owner = ear.voice(count.level(count.read(s / S["sample"])[0])[: 20 * SR])
        for ms in map(int, a.ms.split(",")):
            rows, cut = [], ms * SR // 1000
            for i, two in sorted(by.items()):
                r = two["today"]
                today, three = (count.read(s / two[w]["file"])[:, cut:] for w in ("today", "three"))
                apple = count.read(s / two["three"]["apple"])[:, cut:] if two["three"].get("apple") else None
                texts = count.heard(ear, None, owner, today, three, apple, two["three"].get("bypassed", False))
                rows.append({"id": i, "language": r["language"], "ways": {w: {**t, "wrong": count.wrong(r["text"], t["text"], r["language"])} for w, t in texts.items()}})
            (s / f"texts-shift-{ms}.json").write_text(json.dumps(rows, ensure_ascii=False, indent=1))
        return
    ways = [w for w in ("today", "one", "three+lock", "apple", "same")]
    everything = []
    for s in a.session:
        _, by, first = pairs(s)
        files = sorted(s.glob("texts-shift-*.json"), key=lambda f: int(f.stem.split("-")[-1]))
        rows = [{**r, "id": f"{s.name} {r['id']}", "first": first[r["id"]]} for f in files for r in json.loads(f.read_text())]
        everything.append((f"{s.name}, {len(files)} hearings of each take", rows))
        print(f"\n{s.name}: wrong words in each single hearing")
        for w in ways:
            one = [sum(r["ways"][w]["wrong"][0] for r in json.loads(f.read_text()) if w in r["ways"]) for f in files]
            if any(w in r["ways"] for r in rows): print(f"  {w:11} {' '.join(f'{n:3}' for n in one)}")
    if len(everything) > 1: everything.append(("all sessions together", [r for _, rows in everything for r in rows]))
    for title, rows in everything:
        print(f"\n=== {title}")
        for name, some in (("both languages", rows), ("en", [r for r in rows if r["language"] == "en"]), ("ru", [r for r in rows if r["language"] == "ru"]),
                           ("today's sound read first", [r for r in rows if r["first"] == "today"]), ("the three read first", [r for r in rows if r["first"] == "three"])):
            print(f"{name}\n  {count.share(some, 'today')}  today")
            for w in ways[1:]:
                if any(w in r["ways"] for r in some): print(f"  {count.share(some, w)}  {w}: {count.against(some, w, 'today')}")
            for w, base in (("three+lock", "one"), ("three+lock", "apple"), ("one", "same")):
                if any({w, base} <= r["ways"].keys() for r in some): print(f"      {w} against {base}: {count.against(some, w, base)}")


if __name__ == "__main__":
    main()
