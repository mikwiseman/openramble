#!/usr/bin/env python3
"""check: is a person's trained model good enough? Read with the app's own engine on this Mac. Counts only, never words.

    check.py CANDIDATE STRENGTH [--choose | --public]

CANDIDATE is the name of a folder in candidates/ with the three trainings s1.f16 s2.f16 s3.f16 (see fold.py), candidate.json {"person", "teachers"}, and
known.jsonl: what the training code itself wrote for the clips of sets/known with the average of the three at strength 1. A strength is only a
factor, so the engine is compared with the training at strength 1 whatever strength is checked. The strength to use is the largest one that
passes the public rules; the person's own takes never choose it.

The cafe and the Voice Lock clips are divided by sentence into two fixed halves. The first half chooses: versions and strengths are read there
(--choose stops after it). Only what passes there is read on the second half, which has the last word (--public stops after it). There the cafe with
Voice Lock on is the larger test of sets/lock-large (lock_cafe.py), read whole. The verdict is
"good enough", or "good enough with Voice Lock off" when the only rules it fails are those with the lock on: then the app would have to open the
original model file while the lock is on. verdict.json keeps it, with the commit of the engine that read everything (the file ENGINE.commit).

The public rules come first. Only a candidate that passes them all is read on the person's own test-only takes, and each candidate only once:
own-scored.jsonl keeps every time. The limits stand here, in RULES, and were set before any candidate was read.
"""
import contextlib
import fcntl
import hashlib
import json
import os
import random
import shutil
import signal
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
         "empty": 0.5,      # at most so many of 100 clips more in which the owner speaks and nothing is written, with Voice Lock on, in the larger cafe test
         "engine": 0.5}     # at most so many words of 100 more between the engine and the training code than there are for 5.1 itself
THREE = ("s1", "s2", "s3")
LOCKED = ("cafe with Voice Lock", "owner heard with Voice Lock", "strangers with Voice Lock", "no runaway with Voice Lock")


def rows(path):
    return [json.loads(x) for x in Path(path).read_text(encoding="utf-8").splitlines()]


def read(k, model, clips):
    """What the engine writes for these clips with this model file, in their order."""
    with tempfile.TemporaryDirectory(dir=teach.HOME / "tmp-check") as d:
        lst = Path(d) / "clips"
        lst.write_text("".join(r["path"] + (f"\t{r['owner']}" if r.get("owner") else "") + "\n" for r in clips), encoding="utf-8")
        run = [os.path.expanduser(a) for a in (*k.get("first", []), k["engine"], "dump", model, lst, "4")]
        p = subprocess.Popen(run, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True, start_new_session=True,
                             env={**os.environ, "ORE_WHOLE": "1", "ORE_SPEAKER_WEIGHTS": os.path.expanduser(k["lock"])})
        out = None
        try:
            while out is None:
                why = os.environ.get("TEACH_CALM") and teach.calm()      # the nightly check gives way at once, also while it waits for its turn
                if why:
                    raise machine.Stop(why)
                with contextlib.suppress(subprocess.TimeoutExpired):
                    out, _ = p.communicate(timeout=20)
        finally:
            with contextlib.suppress(ProcessLookupError, PermissionError):
                os.killpg(p.pid, signal.SIGKILL)
            p.wait()
    names = [Path(c["path"]).name for c in clips]
    lines = [x for x in (x.split("\t") for x in out.splitlines()) if x[0] in set(names)]
    if p.returncode or [x[0] for x in lines] != names or any(x[1:] in (["FAILED"], ["UNREADABLE"]) for x in lines):
        raise machine.Stop("the engine did not read every clip")
    return [x[1] if len(x) > 1 else "" for x in lines]


def digest(*paths):
    h = hashlib.sha256()
    for p in paths:
        with open(p, "rb") as f:
            for part in iter(lambda: f.read(1 << 20), b""):
                h.update(part)
    return h.hexdigest()[:12]


def kept(k, model, sets, files):
    """{set: {id: text}}. A set that was read before is not read again; the others are read in one go, because every call waits for its turn."""
    todo = [n for n in sets if not files[n].exists()]
    if todo:
        said = iter(read(k, model, [r for n in todo for r in sets[n]]))
        for n in todo:
            teach.save(files[n].relative_to(teach.HOME), "".join(json.dumps({"id": r["id"], "text": next(said)}, ensure_ascii=False) + "\n" for r in sets[n]))
    return {n: {r["id"]: r["text"] for r in rows(files[n])} for n in sets}


@contextlib.contextmanager
def folded(k, folder, which, strength):
    with tempfile.TemporaryDirectory(dir=teach.HOME / "tmp-check") as d:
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


def half(r):
    """0: this clip helps to choose. 1: it has the last word. All clips of a sentence are on one side."""
    return int(hashlib.sha256((r["text"] or r["id"]).encode()).hexdigest(), 16) % 2


def public(k, folder, strength, table, last=False):
    """The public rules, on the half that chooses or on the one with the last word. The clips of known/ are not divided and belong to the first."""
    here, crowd = {n: teach.HOME / "sets" / n for n in ("known", "cafe", "lock", *(["lock-large"] if last else []))}, "lock-large" if last else "lock"
    whole, tools = {n: [r for r in rows(p / "clips.jsonl") if n != "lock-large" or r["group"] == "cafe"] for n, p in here.items()}, digest(*(os.path.expanduser(k[x]) for x in ("engine", "model", "lock")))
    code = {n: f"{tools}-{digest(p / 'clips.jsonl')}" for n, p in here.items()}          # new numbers, clips, engine or model are read anew
    base = kept(k, k["model"], whole, {n: p / f"plain-{code[n]}.jsonl" for n, p in here.items()})
    numbers = digest(*(folder / f"{s}.f16" for s in THREE))
    sets = {**({} if last else {"known": whole["known"]}), **{n: [r for r in whole[n] if half(r) == last] for n in ("cafe", "lock")}}
    if last:        # the small cafe with the lock on only chooses; with 154 clips it could not have the last word
        sets.update({"lock": [r for r in sets["lock"] if r["group"] == "strangers"], crowd: whole[crowd]})

    def writes(which, strength, names):
        out = folder / f"read-{numbers}-{strength}"
        with folded(k, folder, which, strength) as m:
            return kept(k, m, {n: sets[n] for n in names}, {n: out / f"{'-'.join(which)}-{n}{'' if n == 'known' else '-last' if last else '-first'}-{code[n]}.jsonl" for n in names})
    new = writes(THREE, strength, list(sets))
    away = lambda n, new: sum(runs_away(new[r["id"]], base[n][r["id"]], r["text"]) for r in sets[n] if r["group"] != "strangers")
    for name, n, group in (("public speech", "known", "mozilla"), ("cafe", "cafe", "cafe"), ("cafe with Voice Lock", crowd, "cafe")):
        clips = [r for r in sets.get(n, []) if r["group"] == group]
        if clips:
            d, lo, hi = spread(cells(clips, base[n], new[n]), more)
            each = ", ".join(f"{lang} {more(cells([r for r in clips if r['lang'] == lang], base[n], new[n])):+.2f}" for lang in ("en", "ru"))
            table.add(name, d <= RULES["harm"], f"{d:+.2f} wrong words of 100 [{lo:+.2f}, {hi:+.2f}], {each} ({len(clips)} clips)")
    a, b = (sum(not rules.words(t[crowd][r["id"]]) for r in clips) for t in (base, new))
    text = f"{b} of these {len(clips)} clips are left empty though the owner speaks, {a} with 5.1"
    if last:
        table.add("owner heard with Voice Lock", 100 * (b - a) / len(clips) <= RULES["empty"], text)
    else:
        print(f"     with Voice Lock {text}")           # told, not judged: too few clips
    clips = [r for r in sets["lock"] if r["group"] == "strangers"]
    a, b = (60 * sum(len(rules.words(t["lock"][r["id"]])) for r in clips) / sum(r["seconds"] for r in clips) for t in (base, new))
    table.add("strangers with Voice Lock", b <= a + RULES["strangers"], f"{b:.1f} words a minute, {a:.1f} with 5.1 ({len(clips)} clips)")
    bad, text = away(crowd, new[crowd]), "clips repeat themselves or have far more words than were said"
    table.add("no runaway with Voice Lock", not bad, f"{bad} {text}")
    bad, alone = sum(away(n, new[n]) for n in sets if "lock" not in n), ""
    if not last:
        apart = lambda mine, theirs: 100 * sum(rules.wrong(mine[i], theirs[i])[0] for i in theirs) / max(1, sum(rules.wrong("", theirs[i])[1] for i in theirs))
        theirs = lambda f: {r["id"]: r["text"] for r in rows(f)}
        a = apart(base["known"], theirs(here["known"] / "training.jsonl"))
        if (folder / "known.jsonl").exists():
            b = apart(writes(THREE, 1.0, ["known"])["known"], theirs(folder / "known.jsonl"))
            table.add("the engine writes what the training wrote", b <= a + RULES["engine"], f"{b:.2f} of 100 words differ at strength 1, {a:.2f} do for 5.1 itself")
        else:
            table.add("the engine writes what the training wrote", False, "the training wrote no known.jsonl")
        alone = ". The three trainings were not read one by one"
        if not bad and set(table.failed()) <= set(LOCKED):          # only a candidate that is still in the race is worth three more readings
            alone = ", the three trainings one by one included"
            bad = sum(away("known", writes([s], strength, ["known"])["known"]) for s in THREE)
    table.add("no runaway", not bad, f"{bad} {text}{alone}")


def own_takes(c, state, person, teachers, to):
    """The person's test-only takes with a text of a model that taught none of these lessons, in pieces as the judge heard them."""
    texts, start, clips, takes = {}, rules.sessions(state["takes"]), [], []
    for lang in ("en", "ru"):
        had = [json.loads(f.read_text(encoding="utf-8")) for f in sorted((teach.HOME / "judged").glob(f"{lang}*.json"), key=lambda f: f.stem)]
        texts[lang] = [h for h in had if not any(rules.same(h["name"], t) for t in teachers)]
        if not texts[lang]:
            raise machine.Stop(f"no independent {lang} texts")
    for k, t in state["takes"].items():
        lang = teach.side(t)
        if t["person"] != person or rules.place(t) != "test" or not rules.words(texts[lang][0]["texts"].get(k)):
            continue
        x = teach.samples(teach.sound(c, k, t))
        for a, b in rules.pieces(len(x) / 16000, teach.loudness(x) if len(x) > 320000 else []):
            clips.append({"id": len(clips), "take": k, "path": str(to / f"{len(clips)}.wav")})
            teach.write(to / f"{len(clips) - 1}.wav", x[int(a * 16000):int(b * 16000)])
        takes.append({"id": k, "lang": lang, "text": texts[lang][0]["texts"][k], "who": start[k]})
    return clips, takes, texts


def own(c, state, k, folder, strength, who, table):
    code = digest(*(folder / f"{s}.f16" for s in THREE))
    book = teach.HOME / "own-scored.jsonl"
    if book.exists() and any(r["candidate"] == code for r in rows(book)):
        raise machine.Stop("this candidate was read on the person's own takes before; that is allowed once")
    with tempfile.TemporaryDirectory(dir=teach.HOME / "tmp-check") as d:
        clips, takes, judges = own_takes(c, state, who["person"], who["teachers"], Path(d))

        def whole(model):
            got, out = read(k, model, clips), {}
            for r, text in zip(clips, got):
                out[r["take"]] = (out.get(r["take"], "") + " " + text).strip()
            return out
        said = {"plain": whole(k["model"])}
        for name, which in (("average", THREE), *((s, [s]) for s in THREE)):
            with folded(k, folder, which, strength) as m:
                said[name] = whole(m)
    with open(book, "a", encoding="utf-8") as f:
        f.write(json.dumps({"time": time.strftime("%Y-%m-%d %H:%M"), "person": who["person"], "candidate": code, "strength": strength, "takes": len(takes)}) + "\n")
    cs = {n: cells(takes, said["plain"], said[n]) for n in said}
    d, lo, hi = spread(cs["average"], fewer)
    a, b, n = (sum(x) for x in zip(*cs["average"]))
    table.add("own takes", d >= RULES["helps"] and lo > 0, f"{d:.1f}% fewer wrong words [{lo:.1f}, {hi:.1f}], {100 * a / n:.1f} to {100 * b / n:.1f} of 100 "
              f"({len(takes)} takes, {len(cs['average'])} sittings; judges {judges['en'][0]['name']} and {judges['ru'][0]['name']})")
    for n in range(1, max(map(len, judges.values()))):          # told beside the rule, never in its place
        more_texts = {lang: h[n]["texts"] for lang, h in judges.items() if len(h) > n}
        also = [{**r, "text": more_texts[r["lang"]][r["id"]]} for r in takes if rules.words(more_texts.get(r["lang"], {}).get(r["id"]))]
        if also:
            x, y, z = spread(cells(also, said["plain"], said["average"]), fewer)
            print(f"     by {' and '.join(dict.fromkeys(h[n]['name'] for h in judges.values() if len(h) > n))}: {x:.1f}% [{y:.1f}, {z:.1f}] ({len(also)} takes)")
    each = {lang: more(cells([r for r in takes if r["lang"] == lang], said["plain"], said["average"])) for lang in ("en", "ru")}
    table.add("neither language worse", max(each.values()) <= RULES["harm"], ", ".join(f"{lang} {v:+.2f}" for lang, v in each.items()) + " wrong words of 100")
    three = [fewer(cs[s]) for s in THREE]
    table.add("each training helps", min(three) > 0, ", ".join(f"{v:+.1f}%" for v in three) + " fewer wrong words")
    away = sum(runs_away(said[s][r["id"]], said["plain"][r["id"]], r["text"]) for s in ("average", *THREE) for r in takes)
    table.add("no runaway on own takes", not away, f"{away} takes")


def main(name, strength, stop=""):
    os.umask(0o077)
    with open(teach.HOME / "check.lock", "w") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError:
            raise machine.Stop("a check is already running") from None
        teach.room()
        return check(name, strength, stop)


def check(name, strength, stop):
    folder, strength, table = teach.HOME / "candidates" / name, float(strength), Table()
    c, _ = teach.settings()
    k, built = c["check"], Path(os.path.expanduser(c["check"]["engine"]) + ".commit")
    built = built.read_text().strip() if built.exists() else "unknown"
    signal.signal(signal.SIGTERM, lambda *a: sys.exit(143))         # so that a model file is deleted then too
    shutil.rmtree(teach.HOME / "tmp-check", ignore_errors=True)
    (teach.HOME / "tmp-check").mkdir()
    who = json.loads((folder / "candidate.json").read_text(encoding="utf-8"))
    print(f"Strength {strength:g}, engine {built}")
    ok = lambda: set(table.failed()) <= set(LOCKED)
    parts = [("the half that chooses", lambda: public(k, folder, strength, table)), ("the half with the last word", lambda: public(k, folder, strength, table, last=True)),
             ("the person's own takes", lambda: own(c, teach.load("state.json", {"takes": {}}), k, folder, strength, who, table))]
    for n, (part, reads) in enumerate(parts[:{"--choose": 1, "--public": 2}.get(stop, 3)]):
        print(f"On {part}:")
        reads()
        if not ok():
            break
    bad = list(dict.fromkeys(table.failed()))
    # from the second half on a reading is final: nothing may be chosen there
    teach.save(f"candidates/{name}/verdict.json", {"strength": strength, "failed": [] if ok() else bad, "lock off only": bad if ok() else [], "read": part, "engine": built,
                                                   "done": n > 0 or (not ok() and strength <= min(rules.STRENGTHS))})
    word = "Not good enough" if not ok() else "Good enough with Voice Lock off" if bad else "Good enough"
    print(f"{word}, read as far as {part}" + (": " + ", ".join(bad) if bad else ""))
    return 0 if ok() else 1


if __name__ == "__main__":
    if len(sys.argv) not in (3, 4) or sys.argv[3:] not in ([], ["--choose"], ["--public"]):
        raise SystemExit(__doc__)
    try:
        sys.exit(main(*sys.argv[1:]))
    except machine.Stop as e:
        sys.exit(f"Stopped: {e}")
