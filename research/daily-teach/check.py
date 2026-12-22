#!/usr/bin/env python3
"""check: is a person's trained model good enough? Read with the app's own engine on this Mac. Counts only, never words.

    check.py CANDIDATE STRENGTH

CANDIDATE is the name of a folder in candidates/ with the three trainings s1.f16 s2.f16 s3.f16 (see fold.py), candidate.json {"person", "teachers"}, and
known-STRENGTH.jsonl: what the training code itself wrote for the clips of sets/known with the average of the three at this strength.

The public rules come first. Only a candidate that passes them all is read on the person's own test-only takes, and each candidate only once:
own-scored.jsonl keeps every time. The limits stand here, in RULES, and were set before any candidate was read.
"""
import contextlib
import hashlib
import json
import os
import random
import subprocess
import sys
import tempfile
import time
from pathlib import Path

import fold
import machine
import rules
import teach

RULES = {"helps": 8.0,      # at least so many percent fewer wrong words on the person's own takes, clear of zero
         "harm": 0.3,       # at most so many more wrong words of 100 on public clips, in the cafe, with Voice Lock on, and in each language
                            # of the person's own takes (one language alone is a small test: "none at all" would fail harmless models by chance)
         "strangers": 0.5,  # at most so many more words a minute from other people while Voice Lock is on
         "engine": 0.5}     # at most so many words of 100 more between the engine and the training code than there are for 5.1 itself
THREE = ("s1", "s2", "s3")


def rows(path):
    return [json.loads(x) for x in Path(path).read_text(encoding="utf-8").splitlines()]


def read(k, model, clips):
    """What the engine writes for these clips with this model file: {id: text}."""
    with tempfile.TemporaryDirectory(dir=teach.HOME / "tmp") as d:
        lst = Path(d) / "clips"
        lst.write_text("".join(r["path"] + (f"\t{r['owner']}" if r.get("owner") else "") + "\n" for r in clips), encoding="utf-8")
        run = [os.path.expanduser(a) for a in (*k.get("first", []), k["engine"], "dump", model, lst, "4")]
        r = subprocess.run(run, capture_output=True, text=True, env={**os.environ, "ORE_WHOLE": "1", "ORE_SPEAKER_WEIGHTS": os.path.expanduser(k["lock"])})
    names = {Path(c["path"]).name for c in clips}
    lines = [x.split("\t") for x in r.stdout.splitlines()]
    lines = [x for x in lines if x[0] in names]
    if r.returncode or [x[0] for x in lines] != [Path(c["path"]).name for c in clips] or any(x[1:] in (["FAILED"], ["UNREADABLE"]) for x in lines):
        raise machine.Stop("the engine did not read every clip")
    return {c["id"]: x[1] if len(x) > 1 else "" for c, x in zip(clips, lines)}


def digest(*paths):
    h = hashlib.sha256()
    for p in paths:
        with open(p, "rb") as f:
            for part in iter(lambda: f.read(1 << 20), b""):
                h.update(part)
    return h.hexdigest()[:12]


def kept(path, make):
    """Texts that were written before are not written again."""
    if not path.exists():
        teach.save(path.relative_to(teach.HOME), "".join(json.dumps({"id": i, "text": t}, ensure_ascii=False) + "\n" for i, t in make().items()))
    return {r["id"]: r["text"] for r in rows(path) if "id" in r}


@contextlib.contextmanager
def folded(k, folder, which, strength):
    with tempfile.TemporaryDirectory(dir=teach.HOME / "tmp") as d:
        fold.fold(os.path.expanduser(k["model"]), f"{d}/model.gguf", strength, [folder / f"{s}.f16" for s in which])
        yield f"{d}/model.gguf"


def cells(clips, plain, new):
    """For each person, sentence or sitting: wrong words of 5.1, wrong words of the candidate, words."""
    out = {}
    for r in clips:
        (a, n), (b, _) = rules.wrong(plain[r["id"]], r["text"]), rules.wrong(new[r["id"]], r["text"])
        out.setdefault(r["who"], []).append((a, b, n))
    return [[sum(x) for x in zip(*v)] for v in out.values()]


def spread(cs, value, draws=2000):
    """The value and its 95% interval, drawn over people, sentences or sittings."""
    r = random.Random(1)
    vs = sorted(value(r.choices(cs, k=len(cs))) for _ in range(draws))
    return value(cs), vs[draws // 40], vs[-draws // 40 - 1]


def more(cs):
    return 100 * sum(b - a for a, b, _ in cs) / max(1, sum(n for _, _, n in cs))


def fewer(cs):
    return 100 * (1 - sum(b for _, b, _ in cs) / max(1, sum(a for a, _, _ in cs)))


def runs_away(new, plain, text):
    """Far more words than were said, or some more because it repeats itself. The case this is for: 508 words where 13 were said."""
    a, most = rules.words(new), max(len(rules.words(plain)), len(rules.words(text)))
    return len(a) > 2 * most + 10 or rules.loops(a) and len(a) > 1.2 * most + 3


class Table:
    def __init__(self):
        self.lines = []

    def add(self, name, good, text):
        self.lines.append((name, bool(good), text))
        print("PASS" if good else "FAIL", f"{name}: {text}", flush=True)

    def failed(self):
        return [n for n, good, _ in self.lines if not good]


def public(k, folder, strength, table):
    here = {n: teach.HOME / "sets" / n for n in ("known", "cafe", "lock")}
    sets, model = {n: rows(p / "clips.jsonl") for n, p in here.items()}, digest(os.path.expanduser(k["model"]))
    code = {n: f"{model}-{digest(p / 'clips.jsonl')}" for n, p in here.items()}
    base = {n: kept(p / f"plain-{code[n]}.jsonl", lambda: read(k, k["model"], sets[n])) for n, p in here.items()}
    out = folder / f"read-{digest(*(folder / f'{s}.f16' for s in THREE))}-{strength}"       # new numbers, model or clips are read anew
    with folded(k, folder, THREE, strength) as m:
        new = {n: kept(out / f"{n}-{code[n]}.jsonl", lambda: read(k, m, sets[n])) for n in sets}
    away = sum(runs_away(new[n][r["id"]], base[n][r["id"]], r["text"]) for n in sets for r in sets[n] if r["group"] != "strangers")
    for s in THREE:
        with folded(k, folder, [s], strength) as m:
            one = kept(out / f"known-{code['known']}-{s}.jsonl", lambda: read(k, m, sets["known"]))
        away += sum(runs_away(one[r["id"]], base["known"][r["id"]], r["text"]) for r in sets["known"])
    apart = lambda mine, theirs: 100 * sum(rules.wrong(mine[i], theirs[i])[0] for i in theirs) / max(1, sum(rules.wrong("", theirs[i])[1] for i in theirs))
    f, usual = folder / f"known-{strength}.jsonl", {r["id"]: r["text"] for r in rows(here["known"] / "training.jsonl")}
    a, b = apart(base["known"], usual), apart(new["known"], {r["id"]: r["text"] for r in rows(f)}) if f.exists() else 100
    table.add("the engine writes what the training wrote", b <= a + RULES["engine"], f"{b:.2f} of 100 words differ, {a:.2f} do for 5.1 itself")
    for name, n, group in (("public speech", "known", "mozilla"), ("cafe", "cafe", "cafe"), ("cafe with Voice Lock", "lock", "cafe")):
        clips = [r for r in sets[n] if r["group"] == group]
        d, lo, hi = spread(cells(clips, base[n], new[n]), more)
        each = ", ".join(f"{lang} {more(cells([r for r in clips if r['lang'] == lang], base[n], new[n])):+.2f}" for lang in ("en", "ru"))
        table.add(name, d <= RULES["harm"], f"{d:+.2f} wrong words of 100 [{lo:+.2f}, {hi:+.2f}], {each} ({len(clips)} clips)")
    clips = [r for r in sets["lock"] if r["group"] == "strangers"]
    a, b = (60 * sum(len(rules.words(t["lock"][r["id"]])) for r in clips) / sum(r["seconds"] for r in clips) for t in (base, new))
    table.add("strangers with Voice Lock", b <= a + RULES["strangers"], f"{b:.1f} words a minute, {a:.1f} with 5.1 ({len(clips)} clips)")
    table.add("no runaway", not away, f"{away} clips repeat themselves or have far more words than were said, the three trainings one by one included")


def own_takes(c, state, person, teachers, to):
    """The person's test-only takes with a text of a model that taught none of these lessons, in pieces as the judge heard them."""
    texts, start, clips, takes = {}, rules.sessions(state["takes"]), [], []
    for lang in ("en", "ru"):
        for f in sorted((teach.HOME / "judged").glob(f"{lang}*.json")):
            had = json.loads(f.read_text(encoding="utf-8"))
            if not any(rules.same(had["name"], t) for t in teachers):
                texts[lang] = had
                break
        else:
            raise machine.Stop(f"no independent {lang} texts")
    for k, t in state["takes"].items():
        lang = teach.side(t)
        if t["person"] != person or rules.place(t) != "test" or not rules.words(texts[lang]["texts"].get(k)):
            continue
        x = teach.samples(teach.sound(c, k, t))
        for a, b in rules.pieces(len(x) / 16000, teach.loudness(x) if len(x) > 320000 else []):
            clips.append({"id": len(clips), "take": k, "path": str(to / f"{len(clips)}.wav")})
            teach.write(to / f"{len(clips) - 1}.wav", x[int(a * 16000):int(b * 16000)])
        takes.append({"id": k, "lang": lang, "text": texts[lang]["texts"][k], "who": start[k]})
    return clips, takes, {lang: h["name"] for lang, h in texts.items()}


def own(c, state, k, folder, strength, who, table):
    code = digest(*(folder / f"{s}.f16" for s in THREE))
    book = teach.HOME / "own-scored.jsonl"
    if book.exists() and any(r["candidate"] == code for r in rows(book)):
        raise machine.Stop("this candidate was read on the person's own takes before; that is allowed once")
    with tempfile.TemporaryDirectory(dir=teach.HOME / "tmp") as d:
        clips, takes, judges = own_takes(c, state, who["person"], who["teachers"], Path(d))

        def whole(model):
            got, out = read(k, model, clips), {}
            for r in clips:
                out[r["take"]] = (out.get(r["take"], "") + " " + got[r["id"]]).strip()
            return out
        said = {"plain": whole(k["model"])}
        for name, which in (("average", THREE), *((s, [s]) for s in THREE)):
            with folded(k, folder, which, strength) as m:
                said[name] = whole(m)
    with open(book, "a", encoding="utf-8") as f:
        f.write(json.dumps({"time": time.strftime("%Y-%m-%d %H:%M"), "candidate": code, "strength": strength, "takes": len(takes)}) + "\n")
    cs = {n: cells(takes, said["plain"], said[n]) for n in said}
    d, lo, hi = spread(cs["average"], fewer)
    a, b, n = (sum(x) for x in zip(*cs["average"]))
    table.add("own takes", d >= RULES["helps"] and lo > 0, f"{d:.1f}% fewer wrong words [{lo:.1f}, {hi:.1f}], {100 * a / n:.1f} to {100 * b / n:.1f} of 100 "
              f"({len(takes)} takes, {len(cs['average'])} sittings; judges {judges['en']} and {judges['ru']})")
    each = {lang: more(cells([r for r in takes if r["lang"] == lang], said["plain"], said["average"])) for lang in ("en", "ru")}
    table.add("neither language worse", max(each.values()) <= RULES["harm"], ", ".join(f"{lang} {v:+.2f}" for lang, v in each.items()) + " wrong words of 100")
    three = [fewer(cs[s]) for s in THREE]
    table.add("each training helps", min(three) > 0, ", ".join(f"{v:+.1f}%" for v in three) + " fewer wrong words")
    away = sum(runs_away(said[s][r["id"]], said["plain"][r["id"]], r["text"]) for s in ("average", *THREE) for r in takes)
    table.add("no runaway on own takes", not away, f"{away} takes")
    return d


def main(name, strength):
    os.umask(0o077)
    folder, strength, table = teach.HOME / "candidates" / name, float(strength), Table()
    c, _ = teach.settings()
    (teach.HOME / "tmp").mkdir(parents=True, exist_ok=True)
    who, helps = json.loads((folder / "candidate.json").read_text(encoding="utf-8")), 0
    public(c["check"], folder, strength, table)
    if not table.failed():
        helps = own(c, teach.load("state.json", {"takes": {}}), c["check"], folder, strength, who, table)
    bad = table.failed()
    print("Not good enough: " + ", ".join(bad) + ("" if any(n == "own takes" for n, _, _ in table.lines) else ". The person's own takes were not touched") if bad
          else f"Good enough: {helps:.0f}% fewer wrong words for {who['person']}, and nothing else got worse")
    return 1 if bad else 0


if __name__ == "__main__":
    if len(sys.argv) != 3:
        raise SystemExit(__doc__)
    try:
        sys.exit(main(*sys.argv[1:]))
    except machine.Stop as e:
        sys.exit(f"Stopped: {e}")
