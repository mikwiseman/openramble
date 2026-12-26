#!/usr/bin/env python3
"""blind: the person themself judges two versions of the speech model, without knowing which is which. All of it stays on this Mac.

    blind.py make FOLDER SINCE OTHER.gguf     from SINCE (2026-12-23) on: reads the person's dictations that were neither lessons nor tests, once with the
                                              app's model and once with OTHER, and keeps places where the two texts differ in words
    blind.py open FOLDER [--quiet]            the page, for this Mac only; the answers go to FOLDER/answers.json. --quiet: does not open the browser
    blind.py count FOLDER                     how often each version was chosen. Numbers only

The rule, written before anything was read: the places come in the order of time, the first 20, at most two from one dictation. A place is words that differ, not
marks, capitals or um; differences with fewer than three equal words between them are one place. Which text stands first is drawn for every place.
Terminal output never holds words. FOLDER holds sound and text, is readable for its owner alone and is deleted after the count.
"""
import difflib
import json
import math
import os
import re
import secrets
import subprocess
import sys
import tempfile
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

MOST, EACH, APART, ROUND = 20, 2, 3, 4          # places, places of one dictation, equal words that part two places, words told around a place
UM = re.compile(r"(?:u+[mh]+|e+r+m*|e+m+|h+m+|э+[мх]*|м+)$")
MARK, PORT = "▁", 47823


def key(word):
    import rules
    return "".join(rules.words(word))


def spoken(line, vocabulary):
    """The words of one line of `ore-cli dump`: [(as written, when it starts, in seconds)]."""
    out = []
    for t in line.split("\t")[2].split():
        n, _, at = t.partition("@")
        piece = vocabulary[int(n)]
        if piece.startswith("<|"):
            continue
        if piece.startswith(MARK) or not out:
            out.append([piece.lstrip(MARK), int(at) / 1000])
        else:
            out[-1][0] += piece
    return [(w, at) for w, at in out if w]


def places(a, b):
    """Where two readings differ in words: [(from, to in a, from, to in b)]."""
    ka, kb = ([(i, key(w)) for i, (w, _) in enumerate(x) if key(w) and not UM.match(key(w))] for x in (a, b))
    out = []
    for kind, i, j, k, m in difflib.SequenceMatcher(None, [w for _, w in ka], [w for _, w in kb], autojunk=False).get_opcodes():
        if kind == "equal":
            continue
        if "".join(w for _, w in ka[i:j]) == "".join(w for _, w in kb[k:m]):
            continue                            # the same letters, parted in another way
        if out and i - out[-1][1] < APART:
            out[-1][1], out[-1][3] = j, m
        else:
            out.append([i, j, k, m])

    def back(ks, i, j, n):                      # from the words that count to all words
        return (ks[i][0] if i < len(ks) else n, ks[j - 1][0] + 1 if j > i else ks[i][0] if i < len(ks) else n)
    return [(*back(ka, i, j, len(a)), *back(kb, k, m, len(b))) for i, j, k, m in out]


def around(x, i, j):
    """A place with the words around it: (before, the place, after) and where these words start and end."""
    a, b = max(0, i - ROUND), min(len(x), j + ROUND)
    say = lambda ws: " ".join(w for w, _ in ws)
    return (say(x[a:i]), say(x[i:j]), say(x[j:b])), x[a][1] if a < len(x) else None, x[b][1] if b < len(x) else None


def choose(read):
    """The first places of dictations read twice: [(dictation, sound, a, b)] in the order of time."""
    out, had = [], {}
    for take, sound, a, b in read:
        for i, j, k, m in places(a, b):
            if len(out) == MOST:
                return out
            if had.get(take, 0) < EACH:
                had[take] = had.get(take, 0) + 1
                (ta, a0, a1), (tb, b0, b1) = around(a, i, j), around(b, k, m)
                starts, ends = [t for t in (a0, b0) if t is not None], [t for t in (a1, b1)]
                out.append((take, sound, ta, tb, min(starts, default=0), None if None in ends else max(ends)))
    return out


def dump(k, model, files, tmp):
    lst = tmp / "clips"
    lst.write_text("".join(f"{f}\n" for f in files), encoding="utf-8")
    run = [os.path.expanduser(a) for a in (*k.get("first", []), k["engine"], "dump", model, lst, "4")]
    out = subprocess.run(run, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True, env={**os.environ, "ORE_WHOLE": "1"}, check=True).stdout
    lines = {x.split("\t")[0]: x for x in out.splitlines() if x.count("\t") >= 3}
    if set(lines) != {f.name for f in files}:
        raise SystemExit("the engine did not read every clip")
    return [lines[f.name] for f in files]


def make(folder, since, other):
    import fold
    os.umask(0o077)
    folder = Path(folder).expanduser()
    if (folder / "answers.json").exists():
        raise SystemExit("there are answers already, nothing was changed")
    (folder / "sound").mkdir(parents=True, exist_ok=True)
    import rules            # only here: opening the page needs this file and blind.html, nothing else
    import teach
    c, people = teach.settings()
    state, k = teach.load("state.json", {}), c["check"]
    owner, day = next(k for k, p in people.items() if p.get("owner")), time.mktime(time.strptime(since, "%Y-%m-%d"))
    last = max((t["date"] for t in state["takes"].values() if t.get("lesson")), default=0)
    takes = sorted(((t["date"], n, t) for n, t in state["takes"].items() if t["person"] == owner and rules.place(t) == "waiting" and t["date"] > max(day, last)), key=lambda x: x[0])
    with tempfile.TemporaryDirectory(dir=folder) as d:
        d, files, whose = Path(d), [], []
        for _, n, t in takes:
            x = teach.samples(teach.sound(c, n, t))
            for a, b in rules.pieces(len(x) / 16000, teach.loudness(x) if len(x) > 320000 else []):
                files.append(d / f"{len(files)}.wav")
                whose.append(n)
                teach.write(files[-1], x[int(a * 16000):int(b * 16000)])
        lines = [dump(k, m, files, d) for m in (os.path.expanduser(k["model"]), os.path.expanduser(other))]
        vocabulary = fold.table(os.path.expanduser(k["model"]))[1]["tokenizer.ggml.tokens"]
        read = [(n, f, spoken(a, vocabulary), spoken(b, vocabulary)) for n, f, a, b in zip(whose, files, *lines)]
        found, every = choose(read), sum(len(places(a, b)) for _, _, a, b in read)
        out = []
        for i, (_, f, ta, tb, start, end) in enumerate(found):
            x = teach.samples(f)
            teach.write(folder / "sound" / f"{i}.wav", x[max(0, int((start - .4) * 16000)):None if end is None else int((end + .4) * 16000)])
            out.append({"standard": ta, "other": tb, "first": secrets.choice(["standard", "other"])})
    (folder / "places.json").write_text(json.dumps({"since": since, "places": out}, ensure_ascii=False), encoding="utf-8")
    print(f"{len(takes)} dictations, {sum(t['seconds'] for _, _, t in takes) / 60:.1f} min; {every} places differ, {len(out)} of {MOST} kept, from {len({n for n, *_ in found})} dictations")


def count(folder):
    folder = Path(folder).expanduser()
    p, a = json.loads((folder / "places.json").read_text(encoding="utf-8"))["places"], json.loads((folder / "answers.json").read_text())
    n = {"standard": 0, "other": 0, "same": 0}
    for i, x in a.items():
        first = p[int(i)]["first"]
        n["same" if x == "same" else first if x == "first" else {"standard": "other", "other": "standard"}[first]] += 1
    said, best = n["standard"] + n["other"], max(n["standard"], n["other"])
    chance = min(1, 2 * sum(math.comb(said, i) for i in range(best, said + 1)) / 2 ** said) if said else 1
    return {**n, "left": len(p) - len(a), "chance": round(chance, 3)}


def page(folder, quiet):
    folder = Path(folder).expanduser()
    data = json.loads((folder / "places.json").read_text(encoding="utf-8"))["places"]
    answers, code, seen, lock = folder / "answers.json", folder / "code", [time.time()], threading.Lock()
    if not code.exists():
        code.touch(0o600)
        code.write_text(secrets.token_urlsafe(16))
    root = "/" + code.read_text().strip() + "/"
    had = lambda: json.loads(answers.read_text()) if answers.exists() else {}
    shown = [[p[p["first"]], p["other" if p["first"] == "standard" else "standard"]] for p in data]        # what the page gets: never which is which

    class Page(BaseHTTPRequestHandler):
        def log_message(self, *a):
            pass

        def give(self, body, kind="application/json", status=200):
            self.send_response(status)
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
                return self.give((Path(__file__).parent / "blind.html").read_bytes(), "text/html; charset=utf-8")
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
            if a.get("say") not in ("first", "second", "same") or a.get("place") not in range(len(data)):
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
    while time.time() - seen[0] < 3600:         # an hour after the last click it ends by itself
        time.sleep(5)


if __name__ == "__main__":
    what, *a = sys.argv[1:] or [""]
    if what == "make" and len(a) == 3:
        make(*a)
    elif what == "open" and a and a[1:] in ([], ["--quiet"]):
        page(a[0], bool(a[1:]))
    elif what == "count" and len(a) == 1:
        print(json.dumps(count(a[0])))
    else:
        raise SystemExit(__doc__)
