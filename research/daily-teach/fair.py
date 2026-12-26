#!/usr/bin/env python3
"""fair: the person judges up to four ways of writing down their own dictations, without knowing which is which. All of it stays on this Mac.

    fair.py take FOLDER                   cuts the dictations that taught nobody into clips: the newest first, then the test-only ones. FOLDER/clips.list names them
    (pair.sh FOLDER/clips.list ALONE.tsv, then the same with the taught model file: TAUGHT.tsv. That is another program, see README.md)
    fair.py read FOLDER ALONE.tsv TAUGHT.tsv    takes over the four texts of every clip: alone, helper, lessons, both
    fair.py judged FOLDER                 wrong words of the four beside the texts of an independent model, where there are any. Numbers only
    fair.py places FOLDER [NUMBER]        draws the places the person hears (40), and prints how often the ways differ
    fair.py open FOLDER [--quiet]         the page, for this Mac only; the answers go to FOLDER/answers.json
    fair.py count FOLDER                  who was right how often. Numbers only
    fair.py kinds FOLDER                  whether the ways differ by other words or only by words left out. Numbers only

The rule, written before anything was read, stands in README.md beside this file ("Four ways, one pair of ears"). Terminal output never holds words. FOLDER holds
sound and text, is readable for its owner alone and is deleted after the count.
"""
import difflib
import json
import math
import os
import random
import re
import secrets
import subprocess
import sys
import tempfile
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

import blind

WAYS = ("alone", "lessons", "helper", "both")
PAIRS = (("lessons", "alone"), ("both", "helper"), ("helper", "alone"), ("both", "alone"))
MOST, EACH, ROUND, SEED = 40, 2, 3, "24 December 2026"     # places, places of one dictation, words told around a place, the draw
LESSONS = .7                                                # share of places where a lesson changed something; in the rest only the helper did
MINUTES, PORT = 180, 47824                                  # of sound that is read at most


def plain(word):
    """A word as the page shows it: the ways write marks and capitals differently, and that would tell them apart."""
    return re.sub(r"^[^\w#$€£₽]+|[^\w%°+€₽]+$", "", word).lower().replace("ё", "е")


def places(texts):
    """Where the ways differ in words. `texts` is {way: [word, ...]}, the first way leads. Gives [(from, to in the words of the first way, {way: the words there})]."""
    keyed = {n: [(i, k) for i, w in enumerate(ws) for k in [blind.key(w)] if k and not blind.UM.match(k)] for n, ws in texts.items()}
    lead, *others = texts
    base = keyed[lead]
    steps = {n: difflib.SequenceMatcher(None, [k for _, k in base], [k for _, k in keyed[n]], autojunk=False).get_opcodes() for n in others}
    spans = []
    for i, j in sorted((i, j) for s in steps.values() for kind, i, j, _, _ in s if kind != "equal"):
        if spans and i - spans[-1][1] < blind.APART:
            spans[-1][1] = max(spans[-1][1], j)
        else:
            spans.append([i, j])

    def there(n, at, last):
        """Where a border between two words of the first way lies in another one."""
        found = [(m if at == j else k + at - i) if last else (k if at == i else m if at == j else k + at - i) for _, i, j, k, m in steps[n] if i <= at <= j]
        return (max if last else min)(found) if found else 0

    def back(ks, i, j, n):
        return (ks[i][0] if i < len(ks) else n, ks[j - 1][0] + 1 if j > i else ks[i][0] if i < len(ks) else n)

    out = []
    for i, j in spans:
        said = {lead: (i, j), **{n: (there(n, i, False), there(n, j, True)) for n in others}}
        letters = {n: "".join(k for _, k in keyed[n][a:b]) for n, (a, b) in said.items()}
        if len(set(letters.values())) > 1:
            cut = {n: back(keyed[n], a, b, len(texts[n])) for n, (a, b) in said.items()}
            out.append((*cut[lead], {n: [w for w in texts[n][a:b] if not blind.UM.match(blind.key(w))] for n, (a, b) in cut.items()}))
    return out


def same(words):
    return "".join(map(blind.key, words))


def differ(place, a, b):
    return a in place and b in place and same(place[a]) != same(place[b])


def draw(found, sides, most=MOST):
    """The places the person hears, in the order they come: by lot from those where lessons changed a word, half of them Russian and half English, then from
    those where only the helper did. Where one kind has too few, the others fill up. `found` is [(dictation, place, ...)], `sides` the language of each dictation."""
    lot, kinds = random.Random(SEED), ([], [], [])
    for f in found:
        kinds[(0 if sides[f[0]] == "ru" else 1) if differ(f[1], "lessons", "alone") or differ(f[1], "both", "helper") else 2].append(f)
    for kind in kinds:
        lot.shuffle(kind)
    half = round(most * LESSONS / 2)
    out, had, rest = [], {}, []
    for kind, room in zip(kinds, (half, half, most - 2 * half)):
        for f in kind:
            if room and had.get(f[0], 0) < EACH:
                had[f[0]], room = had.get(f[0], 0) + 1, room - 1
                out.append(f)
            else:
                rest.append(f)
    for f in rest:
        if len(out) < most and had.get(f[0], 0) < EACH:
            had[f[0]] = had.get(f[0], 0) + 1
            out.append(f)
    lot.shuffle(out)
    return out


def chance(a, b):
    n = a + b
    return min(1, 2 * sum(math.comb(n, i) for i in range(max(a, b), n + 1)) / 2 ** n) if n else 1


def count(folder):
    """How often each way had the words the person chose, and the pairs one by one. A way that wrote the same words as the chosen one is right too."""
    folder = Path(folder).expanduser()
    data, answers = json.loads((folder / "places.json").read_text(encoding="utf-8"))["places"], json.loads((folder / "answers.json").read_text())
    right, pairs = {n: 0 for n in WAYS}, {side: {f"{a} against {b}": [0, 0, 0] for a, b in PAIRS} for side in ("all", *sorted({p["side"] for p in data}))}
    for i, say in answers.items():
        p = data[int(i)]
        chosen = set() if say == "none" else set(p["texts"][say]["ways"])
        for n in WAYS:
            right[n] += n in chosen
        for a, b in PAIRS:
            if not any({a, b} <= set(t["ways"]) for t in p["texts"]):
                for side in ("all", p["side"]):
                    pairs[side][f"{a} against {b}"][0 if a in chosen else 1 if b in chosen else 2] += 1
    return {"right": right, "heard": len(answers), "none": sum(x == "none" for x in answers.values()), "left": len(data) - len(answers),
            "pairs": {side: {n: {"better": a, "worse": b, "neither": c, "chance": round(chance(a, b), 3)} for n, (a, b, c) in x.items()} for side, x in pairs.items()}}


def once(words):
    """The words without what was said twice in a row, one word or two: "I I think I think so" is "I think so"."""
    out = []
    for w in words:
        out.append(w)
        for n in (1, 2):
            if len(out) >= 2 * n and out[-n:] == out[-2 * n:-n]:
                del out[-n:]
    return out


def inside(few, many):
    """Whether `few` is `many` with words left out."""
    rest = iter(many)
    return all(w in rest for w in few)


def kind(a, b, before="", after=""):
    """What parts two texts of one place: "twice", only words that were said twice in a row; "fewer" or "more", a leaves out or adds words and has no other one; "other"."""
    whole = [list(filter(None, map(blind.key, f"{before} {t} {after}".split()))) for t in (a, b)]
    if once(whole[0]) == once(whole[1]):
        return "twice"
    return "fewer" if inside(*whole) else "more" if inside(whole[1], whole[0]) else "other"


def kinds(folder):
    """What parts the ways, over all places and over the drawn ones, and how the person answered each kind. Numbers only."""
    folder = Path(folder).expanduser()
    texts, answers = json.loads((folder / "read.json").read_text(encoding="utf-8")), folder / "answers.json"
    data, said = json.loads((folder / "places.json").read_text(encoding="utf-8"))["places"], json.loads(answers.read_text()) if answers.exists() else {}
    for a, b in PAIRS[:3]:
        every, drawn = {}, {}
        for name in texts[a]:
            ws = {n: texts[n][name].split() for n in WAYS}
            for i, j, p in places(ws):
                if differ(p, a, b):
                    k = kind(" ".join(p[a]), " ".join(p[b]), " ".join(ws[WAYS[0]][max(0, i - ROUND):i]), " ".join(ws[WAYS[0]][j:j + ROUND]))
                    every[k] = every.get(k, 0) + 1
        for i, p in enumerate(data):
            t = {n: (x["text"], k) for k, x in enumerate(p["texts"]) for n in x["ways"]}
            if t[a][1] != t[b][1]:
                row = drawn.setdefault(kind(t[a][0], t[b][0], p["before"], p["after"]), [0, 0, 0, 0])
                row[0] += 1
                if str(i) in said:
                    row[1 if said[str(i)] == t[a][1] else 2 if said[str(i)] == t[b][1] else 3] += 1
        print(f"{a} beside {b}: all places {every}; drawn, then better, worse, neither: {drawn}")


def rows(path):
    return [x.rstrip("\n").split("\t") for x in Path(path).read_text(encoding="utf-8").splitlines()]


def take(folder):
    import rules
    import teach
    os.umask(0o077)
    folder = Path(folder).expanduser()
    if (folder / "clips.tsv").exists():
        raise SystemExit("there are clips already, nothing was changed")
    (folder / "clips").mkdir(parents=True, exist_ok=True)
    c, people = teach.settings()
    state = teach.load("state.json", {})["takes"]
    owner = next(k for k, p in people.items() if p.get("owner"))
    last = max((t["date"] for t in state.values() if t.get("lesson")), default=0) + 1200          # a session ends after 20 minutes
    mine = sorted(((n, t) for n, t in state.items() if t["person"] == owner and not t.get("lesson") and rules.place(t) in ("waiting", "test")), key=lambda x: -x[1]["date"])
    new = [(n, t) for n, t in mine if t["date"] > last]
    held = [(n, t) for n, t in mine if t["date"] <= last and rules.place(t) == "test"]
    index, seconds, number = [], 0, {"new": 0, "held": 0}
    for kind, takes in (("new", new), ("held", held)):
        for n, t in takes:
            if seconds >= MINUTES * 60:
                break
            x = teach.samples(teach.sound(c, n, t))
            seconds, number[kind] = seconds + len(x) / 16000, number[kind] + 1
            for a, b in rules.pieces(len(x) / 16000, teach.loudness(x) if len(x) > 320000 else []):
                index.append((f"{len(index):05d}.wav", n, kind))
                teach.write(folder / "clips" / index[-1][0], x[int(a * 16000):int(b * 16000)])
    (folder / "clips.tsv").write_text("".join("\t".join(r) + "\n" for r in index), encoding="utf-8")
    (folder / "clips.list").write_text("".join(f"{folder / 'clips' / r[0]}\n" for r in index), encoding="utf-8")
    print(f"{number['new']} new dictations, {number['held']} test-only ones, {seconds / 60:.1f} min, {len(index)} clips")


def read(folder, alone, taught):
    folder, out = Path(folder).expanduser(), {}
    names = [r[0] for r in rows(folder / "clips.tsv")]
    for path, plain_, helped in ((alone, "alone", "helper"), (taught, "lessons", "both")):
        got = {Path(r[0]).name: (r + ["", ""])[1:3] for r in rows(Path(path).expanduser())}
        if set(got) != set(names):
            raise SystemExit("not every clip was read, nothing was changed")
        out[plain_], out[helped] = ({n: got[n][i] for n in names} for i in (0, 1))
        print(f"{plain_}: {sum(len(t.split()) for t in out[plain_].values())} words, {sum(not t.split() for t in out[plain_].values())} empty; "
              f"the helper changed {sum(out[plain_][n] != out[helped][n] for n in names)} of {len(names)} clips")
    keep(folder / "read.json", {n: out[n] for n in WAYS})


def keep(path, data):
    os.umask(0o077)
    path.write_text(json.dumps(data, ensure_ascii=False), encoding="utf-8")


def judged(folder):
    """The old way of counting, with all four ways: wrong words beside the text of a model that taught nobody."""
    import rules
    import teach
    folder = Path(folder).expanduser()
    read_, whole = json.loads((folder / "read.json").read_text(encoding="utf-8")), {}
    for name, n, _ in rows(folder / "clips.tsv"):
        for way in read_:
            whole.setdefault(n, {}).setdefault(way, []).append(read_[way][name])
    for f in sorted((teach.HOME / "judged").glob("*.json")):
        had = json.loads(f.read_text(encoding="utf-8"))
        takes = [n for n in whole if rules.words(had["texts"].get(n))]
        if takes and not rules.barred(had["name"]):
            wrong = {way: [rules.wrong(" ".join(whole[n][way]), had["texts"][n]) for n in takes] for way in read_}
            print(f"{f.stem}, judge {had['name']}: {len(takes)} takes, {sum(x[1] for x in wrong[WAYS[0]])} words; wrong " + ", ".join(f"{way} {sum(x[0] for x in w)}" for way, w in wrong.items()))


def heard(words, files):
    """When each word of the first way starts, by the engine's own marks: {clip: [seconds]}. The text may differ a little from the reading that made the marks."""
    import fold
    import teach
    k = teach.settings()[0]["check"]
    with tempfile.TemporaryDirectory() as d:
        lines = blind.dump(k, os.path.expanduser(k["model"]), files, Path(d))
    vocabulary = fold.table(os.path.expanduser(k["model"]))[1]["tokenizer.ggml.tokens"]
    return {f.name: along(words[f.name], blind.spoken(x, vocabulary)) for f, x in zip(files, lines)}


def along(words, marks):
    """The start of every word, from marks for nearly the same words; a word without one gets the time of the last word before it that has one."""
    at = [None] * len(words)
    for i, k, n in difflib.SequenceMatcher(None, [blind.key(w) for w in words], [blind.key(w) for w, _ in marks], autojunk=False).get_matching_blocks():
        for j in range(n):
            at[i + j] = marks[k + j][1]
    for i, t in enumerate(at):
        at[i] = t if t is not None else at[i - 1] if i else 0
    return at


def choose(folder, most=MOST):
    import rules
    import teach
    folder = Path(folder).expanduser()
    if (folder / "answers.json").exists():
        raise SystemExit("there are answers already, nothing was changed")
    os.umask(0o077)
    texts, clips = json.loads((folder / "read.json").read_text(encoding="utf-8")), rows(folder / "clips.tsv")
    text, found, words = {n: {c: t.split() for c, t in x.items()} for n, x in texts.items()}, [], {}
    sides = {}
    for name, one, _ in clips:
        sides.setdefault(one, []).append(texts[WAYS[0]][name])
    sides = {one: rules.side(" ".join(t)) for one, t in sides.items()}
    for name, one, _ in clips:
        words[sides[one]] = words.get(sides[one], 0) + len(text[WAYS[0]][name])
        found += [(one, p[2], p[0], p[1], name) for p in places({n: text[n][name] for n in WAYS})]
    for side in sorted(words):
        print(f"{side}: {sum(x == side for x in sides.values())} dictations, {words[side]} words; places that differ: "
              + ", ".join(f"{a}/{b} {sum(differ(f[1], a, b) for f in found if sides[f[0]] == side)}" for a, b in PAIRS))
    drawn = draw(found, sides, most)
    when = heard(text[WAYS[0]], [folder / "clips" / n for n in sorted({f[4] for f in drawn})])
    (folder / "sound").mkdir(exist_ok=True)
    out = []
    for i, (one, place, a, b, name) in enumerate(drawn):
        ws, at = text[WAYS[0]][name], when[name]
        first, last = max(0, a - ROUND), min(len(ws), b + ROUND)
        x = teach.samples(folder / "clips" / name)
        teach.write(folder / "sound" / f"{i}.wav", x[max(0, int((at[first] - .4) * 16000)) if first else 0:int((at[last] + .4) * 16000) if last < len(at) else None])
        groups = {}
        for n in WAYS:
            groups.setdefault(same(place[n]), []).append(n)
        said = [{"ways": ns, "text": tell(place[ns[0]])} for ns in groups.values()]
        secrets.SystemRandom().shuffle(said)
        out.append({"side": sides[one], "before": tell(ws[first:a]), "after": tell(ws[b:last]), "texts": said})
    keep(folder / "places.json", {"places": out})
    print(f"{len(found)} places differ, {len(out)} drawn from {len({f[0] for f in drawn})} dictations: "
          + ", ".join(f"{side} {sum(o['side'] == side for o in out)}" for side in sorted(words)))


def tell(words):
    return " ".join(filter(None, map(plain, words)))


def page(folder, quiet):
    folder = Path(folder).expanduser()
    data = json.loads((folder / "places.json").read_text(encoding="utf-8"))["places"]
    answers, code, seen, lock = folder / "answers.json", folder / "code", [time.time()], threading.Lock()
    if not code.exists():
        code.touch(0o600)
        code.write_text(secrets.token_urlsafe(9))
    root = "/" + code.read_text().strip() + "/"
    had = lambda: json.loads(answers.read_text()) if answers.exists() else {}
    shown = [{"before": p["before"], "after": p["after"], "texts": [t["text"] for t in p["texts"]]} for p in data]        # what the page gets: never which is which

    class Page(BaseHTTPRequestHandler):
        def log_message(self, *a):
            pass

        def give(self, body, kind="application/json", status=200):
            part = re.fullmatch(r"bytes=(\d+)-(\d*)", self.headers.get("Range", "")) if kind == "audio/wav" else None        # Safari plays no sound without this
            more = ()
            if part and int(part[1]) < len(body):
                first, last = int(part[1]), min(int(part[2] or len(body)), len(body) - 1)
                more, status, body = (("Content-Range", f"bytes {first}-{last}/{len(body)}"),), 206, body[first:last + 1]
            self.send_response(status)
            for h, v in (("Accept-Ranges", "bytes"), *more):
                self.send_header(h, v)
            for h, v in (("Content-Type", kind), ("Content-Length", str(len(body))), ("Cache-Control", "no-store"), ("Referrer-Policy", "no-referrer"),
                         ("Content-Security-Policy", "default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; media-src 'self'; connect-src 'self'")):
                self.send_header(h, v)
            self.end_headers()
            self.wfile.write(body)

        def allowed(self):
            seen[0] = time.time()
            return self.headers.get("Host") == f"127.0.0.1:{PORT}" and self.path.startswith(root)

        def do_GET(self):
            what = self.path[len(root):] if self.allowed() else None
            if what == "":
                return self.give((Path(__file__).parent / "fair.html").read_bytes(), "text/html; charset=utf-8")
            if what == "places":
                return self.give(json.dumps({"places": shown, "answers": had()}, ensure_ascii=False).encode())
            if what == "count" and len(had()) == len(data):
                return self.give(json.dumps(count(folder)).encode())
            if what and re.fullmatch(r"sound/\d+", what) and int(what[6:]) < len(data):
                return self.give((folder / "sound" / f"{what[6:]}.wav").read_bytes(), "audio/wav")
            self.give(b"", "text/plain", 404)

        def do_POST(self):
            ok = self.allowed() and self.path == root + "answer" and self.headers.get("Origin") == f"http://127.0.0.1:{PORT}" and int(self.headers.get("Content-Length", 999)) < 200
            a = json.loads(self.rfile.read(int(self.headers["Content-Length"]))) if ok else {}
            if a.get("place") not in range(len(data)) or a.get("say") != "none" and a.get("say") not in range(len(data[a["place"]]["texts"])):
                return self.give(b"", "text/plain", 400)
            with lock:
                now = {**had(), str(a["place"]): a["say"]}
                new = folder / "answers.new"
                new.write_text(json.dumps(now))
                os.replace(new, answers)
            self.give(b"{}")

    os.umask(0o077)
    address = f"http://127.0.0.1:{PORT}{root}"
    try:
        server = ThreadingHTTPServer(("127.0.0.1", PORT), Page)
    except OSError:             # it runs already
        return quiet or subprocess.run(["/usr/bin/open", address], check=True)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    if not quiet:
        subprocess.run(["/usr/bin/open", address], check=True)
    while time.time() - seen[0] < 2 * 86400:         # two days after the last click it ends by itself
        time.sleep(5)


if __name__ == "__main__":
    what, *a = sys.argv[1:] or [""]
    if what == "take" and len(a) == 1:
        take(*a)
    elif what == "read" and len(a) == 3:
        read(*a)
    elif what == "kinds" and len(a) == 1:
        kinds(*a)
    elif what == "judged" and len(a) == 1:
        judged(*a)
    elif what == "places" and len(a) in (1, 2):
        choose(a[0], *map(int, a[1:]))
    elif what == "open" and a and a[1:] in ([], ["--quiet"]):
        page(a[0], bool(a[1:]))
    elif what == "count" and len(a) == 1:
        print(json.dumps(count(a[0])))
    else:
        raise SystemExit(__doc__)
