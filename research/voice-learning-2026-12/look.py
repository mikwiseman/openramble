"""What did a lesson teach?   Counts only, never words. DIR as in teachers.py.

look.py lessons DIR NAMES PEOPLE...   does a taught version know its own lessons? Wrong words against the text that its teacher wrote for them, on the lessons' own
                                      recordings (DIR/out/<person>-pool-plain.jsonl is 5.1, <person>-pool-taught-NAME.jsonl the version), beside the same on held-back speech
look.py kinds DIR NAMES PEOPLE...     which kinds of words the taught versions changed on held-back speech, right or wrong by the human text, and whether the new
                                      words are the teacher's way of writing. A word written as two or with a hyphen is one here, for every version

NAMES with commas. A version may have learned from another name's texts: "sized=small" is the version "sized", taught by the texts of "small".
"""
import re
import sys
from collections import Counter
from pathlib import Path

import score
from teachers import rows

KINDS = ("number", "Latin or Russian letters", "little word", "name", "ending", "nearly the same", "another word")
LITTLE = set("и а но да нет не ни же ли бы то это этот эта эти как так что чтобы кто где там тут вот вы мы он она оно они ты я мне меня вас нас вам нам его ее их им ей ему мой моя мои свой "
             "в во на с со к ко у о об от до по за из изо для при про без под над или если уже еще был была было были есть будет все всё весь вся тоже также очень просто вообще ну".split())


def talks(rs, said, human=None):
    """[(words written, words of the other text)], a talk that was cut only for reading in one piece."""
    out = {}
    for r in rs:
        t = out.setdefault(r.get("talk", r["id"]), ([], []))
        t[0].append(said[r["id"]]), t[1].append(r["human"] if human is None else human[r["id"]])
    return [(" ".join(a), " ".join(b)) for a, b in out.values()]


def texts(p):
    return {r["id"]: r["text"] for r in rows(p)}


def apart(rs, a, b):
    """(words that differ, words of b)"""
    return tuple(map(sum, zip(*(score.wrong(x, y) for x, y in talks(rs, a, b)))))


def share(n, of):
    return f"{100 * n / of:.1f}" if of else "-"


def lessons(d, names, *people):
    d = Path(d)
    for name in names.split(","):
        name, _, teacher = name.partition("=")
        teacher = teacher or name
        got, held = Counter(), Counter()
        for who in people:
            files = [d / "out" / f"{who}-{x}.jsonl" for x in ("pool-plain", f"pool-taught-{name}", "plain", f"taught-{name}", f"by-{teacher}")]
            if not all(f.exists() for f in files[:4]):
                continue
            wrote = texts(d / who / f"by-{teacher}.jsonl")
            rs = [{"id": i} for i in wrote]
            (a, n), (b, _) = (apart(rs, texts(f), wrote) for f in files[:2])
            test = rows(d / who / "test.jsonl")
            (e, m), (f, _) = (score.count(d, who, x) for x in ("plain", f"taught-{name}"))
            line = f"{name} {who}: its lessons {share(a, n)} to {share(b, n)} wrong of 100 ({a} to {b} of {n}, {100 * (b / a - 1):+.0f}%); new speech by people {share(e, m)} to {share(f, m)} ({e} to {f}, {100 * (f / e - 1):+.0f}%)"
            got.update(a=a, b=b, n=n), held.update(e=e, f=f, m=m)
            if files[4].exists():
                t = texts(files[4])
                (g, k), (h, _) = (apart(test, texts(x), t) for x in files[2:4])
                line += f", by its teacher {share(g, k)} to {share(h, k)} ({g} to {h}, {100 * (h / g - 1):+.0f}%)"
                held.update(g=g, h=h, k=k)
            print(line)
        if got:
            print(f"{name}, together: its lessons {share(got['a'], got['n'])} to {share(got['b'], got['n'])} ({100 * (got['b'] / got['a'] - 1):+.0f}%); new speech by people "
                  f"{share(held['e'], held['m'])} to {share(held['f'], held['m'])} ({100 * (held['f'] / held['e'] - 1):+.0f}%)"
                  + (f", by its teacher {share(held['g'], held['k'])} to {share(held['h'], held['k'])} ({100 * (held['h'] / held['g'] - 1):+.0f}%)" if held["g"] else ""), flush=True)


def joined(texts_):
    """Word lists in which two words are one when any of the texts writes them as one: "кое-что", "кое что" and "коечто"."""
    lists = [score.words(t, k == 0) for k, t in enumerate(texts_)]
    whole = {w for l in lists for w in l if len(w) > 3}
    out = []
    for l in lists:
        new = []
        for w in l:
            if new and w != "#" and new[-1] != "#" and new[-1] + w in whole:
                new[-1] += w
            else:
                new.append(w)
        out.append(new)
    return out


def near(a, b):
    row = list(range(len(b) + 1))
    for i, x in enumerate(a, 1):
        last, row[0] = row[0], i
        for j, y in enumerate(b, 1):
            last, row[j] = row[j], min(row[j] + 1, row[j - 1] + 1, last + (x != y))
    return row[-1]


def kind(word, other, names):
    pair = [w for w in (word, other) if w]
    if "#" in pair:
        return KINDS[0]
    if any(re.search("[a-z]", w) for w in pair):
        return KINDS[1]
    if word in LITTLE or len(word) < 3:
        return KINDS[2]
    if word in names:
        return KINDS[3]
    if other:
        k = next((i for i, (x, y) in enumerate(zip(word, other)) if x != y), min(len(word), len(other)))
        if k >= 3 and max(len(word), len(other)) - k <= 3:
            return KINDS[4]
        if near(word, other) <= max(1, len(word) // 4):
            return KINDS[5]
    return KINDS[6]


def beside(a, b):
    """{place in b: the word of a that stands there instead, or None}, places in a that are extra, for the words that do not agree."""
    pairs, instead, extra = score.same(a, b)[::-1] + [(len(a), len(b))], {}, []
    i = j = 0
    for x, y in pairs:
        for k in range(max(x - i, y - j)):
            if j + k < y:
                instead[j + k] = a[i + k] if i + k < x else None
            else:
                extra.append(i + k)
        i, j = x + 1, y + 1
    return instead, extra


def kinds(d, names, *people):
    d = Path(d)
    lines = {}
    for who in people:
        if not (d / "out" / f"{who}-plain.jsonl").exists():
            continue
        test = rows(d / who / "test.jsonl")
        capital = {w for r in test for before, t in zip(r["human"].split(), r["human"].split()[1:]) if not re.search(r"[.?!]['\"»)]*$", before) and re.match("['\"«(]*[A-ZА-ЯЁ]", t) for w in score.words(t, True)}
        small = {w for r in test for t in r["human"].split() if not re.search("[A-ZА-ЯЁ]", t) for w in score.words(t, True)}
        for name in names.split(","):
            name, _, teacher = name.partition("=")
            f = d / "out" / f"{who}-taught-{name}.jsonl"
            if not f.exists():
                continue
            t = d / "out" / f"{who}-by-{teacher or name}.jsonl"
            all_ = [texts(d / "out" / f"{who}-plain.jsonl"), texts(f), texts(t) if t.exists() else None]
            c = lines.setdefault(name, Counter())
            for parts in zip(*(talks(test, x) for x in all_ if x)):
                human, plain, taught, *by = joined([parts[0][1]] + [p[0] for p in parts])
                (was, more), (now, more2) = beside(plain, human), beside(taught, human)
                c.update(words=len(human), before=len(was) + len(more), after=len(now) + len(more2))
                for j in was.keys() | now.keys():
                    if (j in was) != (j in now):
                        c[("fixed" if j in was else "broken", kind(human[j], (was if j in was else now)[j], capital - small))] += 1
                for j in was:
                    c["has", kind(human[j], was[j], capital - small)] += 1
                for a, extra, n in ((plain, more, -1), (taught, more2, 1)):
                    c["extra"] += n * len(extra)
                if by:
                    right, own, old = ({i for i, _ in score.same(taught, x)} for x in (human, by[0], plain))
                    new = [i for i in range(len(taught)) if i not in old]
                    c.update(new=len(new), both=sum(i in right and i in own for i in new), people=sum(i in right and i not in own for i in new),
                             teacher=sum(i in own and i not in right for i in new), nobody=sum(i not in own and i not in right for i in new))
                    instead, more3 = beside(by[0], human)
                    c["by"] += len(instead) + len(more3)
                    c.update(could=sum(j not in instead for j in was), did=sum(j not in instead and j not in now for j in was),
                             risk=sum(j in instead for j in range(len(human)) if j not in was), harm=sum(j in instead and j in now for j in range(len(human)) if j not in was))
    for name, c in lines.items():
        print(f"{name}: of {c['words']} words 5.1 has {c['before']} wrong ({share(c['before'], c['words'])}), taught {c['after']} ({share(c['after'], c['words'])})"
              + (f", the teacher itself {c['by']} ({share(c['by'], c['words'])})" if c["by"] else "") + f"; extra words {c['extra']:+d}")
        for k in KINDS:
            print(f"  {k}: 5.1 has {c['has', k]} wrong, {c['fixed', k]} put right, {c['broken', k]} made wrong")
        if c["new"]:
            print(f"  {c['new']} new words: {c['both']} right and also the teacher's, {c['people']} right and not the teacher's, {c['teacher']} the teacher's and wrong, {c['nobody']} nobody's")
            print(f"  5.1 is wrong and the teacher right {c['could']} times, the version learned {c['did']} of them; the other way round {c['risk']} times, it took over {c['harm']}", flush=True)


if __name__ == "__main__":
    {"lessons": lessons, "kinds": kinds}[sys.argv[1]](*sys.argv[2:])
