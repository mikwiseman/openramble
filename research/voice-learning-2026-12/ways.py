"""On the Mac: the ways of across.py side by side.   ways.py DIR LOCK.jsonl PEOPLE [NAMES]   (with commas)   Counts only, never words.

DIR/<person>/ and DIR/out as across.py has them, LOCK.jsonl the list of clips with Voice Lock on. A line for each way, then the rule of README.md for one that is better than "today".
Wrong words and their change against 5.1, for all and for each language; learned: of the places where the teacher was right and 5.1 wrong; lost: right words made wrong for 100 that 5.1 had right;
another word, left out, too many: the wrong words apart, because a teacher that leaves out "um" and what was said twice teaches that first;
lessons: change in what differs from the teacher's text on the lessons' own recordings; surprise: change in the loss of people's text; lock: strangers' words more than 5.1 and the owner's clips
newly empty; switch: change in wrong words on clips that go from one language to another; runs: clips where a text runs away.
"""
import json
import sys
from collections import Counter
from pathlib import Path

import look
import score
from teachers import rows


def texts(p):
    return {r["id"]: r["text"] for r in rows(p)} if p.exists() else None


def learned(test, plain, new, by):
    """(could, did, right before, lost)"""
    c = Counter()
    for parts in zip(*(look.talks(test, x) for x in (plain, new, by))):
        human, a, b, t = look.joined([parts[0][1]] + [p[0] for p in parts])
        (was, _), (now, _), (his, _) = (look.beside(x, human) for x in (a, b, t))
        c.update(could=sum(j not in his for j in was), did=sum(j not in his and j not in now for j in was), right=len(human) - len(was), lost=sum(j in now for j in range(len(human)) if j not in was))
    return c


def apart(test, said):
    """(another word, a word left out, a word too many) against what people wrote."""
    c = Counter()
    for a, b in look.talks(test, said):
        human, new = look.joined([b, a])
        instead, extra = look.beside(new, human)
        c.update(other=sum(x is not None for x in instead.values()), out=sum(x is None for x in instead.values()), many=len(extra))
    return c["other"], c["out"], c["many"]


def runs(rs, said):
    return sum(len(score.words(said[r["id"]])) > max(60, 3 * len(score.words(r["human"], True))) for r in rs) if len({r.get("talk", r["id"]) for r in rs}) > 1 else sum(
        len(score.words(said[r["id"]])) > max(60, 6 * r["duration"]) for r in rs)          # a talk has its text in one piece: more than 6 words a second is no speech


def lock(clips, said):
    s = [c for c in clips if c["group"] == "strangers" and c["id"] in said]
    o = [c for c in clips if c["group"] != "strangers" and c["id"] in said]
    return sum(len(score.words(said[c["id"]])) for c in s), sum(not said[c["id"]].strip() for c in o), len(o)


def way(d, clips, name, people, sets={}):
    out, base = d / "out", {}
    if not sets:
        sets["switch"] = rows(out / "switch.jsonl") if (out / "switch.jsonl").exists() else []
    costs = {(r["who"], r["name"]): r for r in rows(out / "cost.jsonl")}
    c, each, sur = Counter(), {}, []
    first = people[0]
    for w in people:
        test = rows(d / w / "test.jsonl")
        new, plain = (texts(out / f"{w}-{x}.jsonl") for x in (f"taught-{name}", "plain"))
        if new is None or plain is None:
            continue
        (a, n), (b, _) = score.count(d, w, "plain"), score.count(d, w, f"taught-{name}")
        teacher = json.loads((d / w / "way.json").read_text())["teacher"]
        each[w] = 100 * (b / a - 1)
        c.update({"a": a, "b": b, "n": n, "a" + w[0].replace("M", "R"): a, "b" + w[0].replace("M", "R"): b, "runs": runs(test, new) - runs(test, plain)})
        if (by := texts(out / f"{w}-by-{teacher}.jsonl")):
            c.update(learned(test, plain, new, by))
        for t, s in ((0, plain), (1, new)):
            c.update({f"{k}{t}{w[0].replace('M', 'R')}": x for k, x in zip("otm", apart(test, s))})
        p0, p1, text = texts(out / f"{w}-pool-plain.jsonl"), texts(out / f"{w}-pool-taught-{name}.jsonl"), texts(d / w / f"by-{teacher}.jsonl")
        if p1:
            rs = [{"id": i} for i in text if i in p1]
            (x, m), (y, _) = look.apart(rs, p0, text), look.apart(rs, p1, text)
            c.update(x=x, y=y, m=m)
        s0, s1 = (costs.get((w, k), {}).get("surprise") for k in ("plain", name))
        if s0 and s1:
            sur.append(s1 / s0)
        for k in ("lock", "lock-all"):
            l0, l1 = texts(out / f"{k}-{first}-plain.jsonl") or texts(out / f"{k}-E1-plain.jsonl"), texts(out / f"{k}-{w}-taught-{name}.jsonl")
            if l0 and l1:
                (s0, e0, _), (s1, e1, o) = lock(clips, l0), lock(clips, l1)
                c.update(locks=1, strangers=s1 - s0, empty=e1 - e0, strangers0=s0, empty0=e0, owner=o)
                break
        w0, w1 = texts(out / f"switch-{first}-plain.jsonl") or texts(out / "switch-E1-plain.jsonl"), texts(out / f"switch-{w}-taught-{name}.jsonl")
        if w0 and w1:
            c.update(sw0=sum(score.wrong(w0[r["id"]], r["human"])[0] for r in sets["switch"]), sw1=sum(score.wrong(w1[r["id"]], r["human"])[0] for r in sets["switch"]), swruns=runs(sets["switch"], w1))
        k = costs.get((w, name), {})
        c.update(seconds=k.get("seconds", 0), k=1)
        c["gb"], c["numbers"] = max(c["gb"], k.get("gigabytes", 0)), k.get("numbers", 0)
    return c, each, sur


def main(d, clips, people, names=None):
    d, clips, people = Path(d), rows(clips), people.split(",")
    done = {f.name.split("-taught-", 1)[1][:-6] for w in people for f in (d / "out").glob(f"{w}-taught-*.jsonl")}
    names = names.split(",") if names else sorted(done)
    change = lambda c, a, b: 100 * (c[b] / c[a] - 1) if c[a] else 0.0
    got = {n: way(d, clips, n, people) for n in names if n in done}
    print("way | people | wrong words, change | English | Russian | each | learned | lost of 100 | lessons | surprise | strangers' words (5.1), owner empty (5.1) | switch | runs | seconds, GB, numbers")
    for n, (c, each, sur) in sorted(got.items(), key=lambda x: change(x[1][0], "a", "b")):
        k = max(1, c["locks"])
        print(f"{n} | {len(each)} | {c['a']} to {c['b']} of {c['n']}, {change(c, 'a', 'b'):+.1f}% | {change(c, 'aE', 'bE'):+.1f} | {change(c, 'aR', 'bR'):+.1f} | " + " ".join(f"{w} {x:+.0f}" for w, x in each.items())
              + f" | {c['did']} of {c['could']}, {100 * c['did'] / max(1, c['could']):.0f}% | {100 * c['lost'] / max(1, c['right']):.2f} | {change(c, 'x', 'y'):+.0f}% | "
              + (f"{100 * (sum(sur) / len(sur) - 1):+.1f}%" if sur else "-") + f" | {c['strangers'] / k:+.0f} ({c['strangers0'] / k:.0f}), {c['empty'] / k:+.1f} ({c['empty0'] / k:.0f} of {c['owner'] / k:.0f}) | "
              f"{change(c, 'sw0', 'sw1'):+.1f}% | {c['runs']}+{c['swruns']} | {c['seconds'] / max(1, c['k']):.0f}, {c['gb']}, {c['numbers']:,}")
    print("way | another word, left out, too many: English 5.1, now | Russian 5.1, now")
    for n, (c, _, _) in got.items():
        print(n, *("%d %d %d, %d %d %d" % tuple(c[f"{k}{t}{l}"] for t in (0, 1) for k in "otm") for l in "ER"), sep=" | ")
    if "today" in got:
        for n, (c, each, _) in got.items():
            t = got["today"][0]
            if n == "today" or len(each) < len(got["today"][1]):
                continue
            k, why = max(1, c["locks"]), []
            why += ["less than 3 points better"] if change(c, "a", "b") > change(t, "a", "b") - 3 else []
            why += [f"worse in {l}" for l, x in (("English", "E"), ("Russian", "R")) if change(c, "a" + x, "b" + x) > change(t, "a" + x, "b" + x) + 1]
            why += ["runs away"] if c["runs"] > 0 or c["swruns"] else []
            why += ["strangers"] if c["strangers"] / k > .1 * c["strangers0"] / k + 20 else []
            why += ["owner empty"] if c["empty"] / k > 4 else []
            print(f"{n}:", "BETTER than today" if not why else "not better: " + ", ".join(why))


if __name__ == "__main__":
    main(*sys.argv[1:])
