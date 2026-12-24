#!/usr/bin/env python3
"""Which number tells a take of a stranger alone from a take of the owner?  holds.py SET_DIR [SET_DIR ...]
Only takes with words count: an empty take needs no rule. For every number: how many written strangers it stops when at most 1 in 200 owner takes is lost."""
import sys
from count import *
def numbers(c, crowd=None):
    n = min(len(c.speech), len(c.near)); f = c.near[:n]; v = f[:, 3] > .5; v = v if v.sum() >= 3 else np.ones(n, bool)
    top = lambda x, k: float(np.sort(x)[-k:].mean()); s, l = f[:, 0], f[:, 1]
    r = dict(whole=c.say["whole"], short3=top(s[v], 3), long1=top(l[v], 1), long3=top(l[v], 3), long10=top(l[v], 10), long25=top(l[v], 25), longmid=float(np.median(l[v])), both=(top(l[v], 3) + top(s[v], 3)) / 2)
    p = c.home / "voices" / f"{c.id}.npz"
    if crowd is not None and p.exists():
        z = np.load(p); keep = ~np.isin(crowd["who"], [c.owner, *c.strangers]); V = crowd["v"][keep]; o = z["owner"]
        for k in ("whole", "best"):
            t = z[k]
            if not t.any(): continue
            a, b = np.sort(V @ o)[-60:], np.sort(V @ t)[-60:]; x = float(o @ t)
            r[f"{k}cos"] = x; r[f"{k}t"] = float((x - b.mean()) / b.std()); r[f"{k}z"] = float((x - a.mean()) / a.std()); r[f"{k}s"] = (r[f"{k}t"] + r[f"{k}z"]) / 2
            r[f"{k}rank"] = float(x - np.sort(V @ t)[-1])          # nearer to the owner than to the nearest of the crowd?
    return r
def gather(dirs):
    C, X = [], []
    for d in dirs:
        crowd = dict(np.load(Path(d) / "crowd.npz")) if (Path(d) / "crowd.npz").exists() else None
        for c in load(d): c.home = Path(d); C.append(c); X.append(numbers(c, crowd))
    return C, X
if __name__ == "__main__":
    C, X = gather(sys.argv[1:]); w = [bool(norm(c.say["on"])) for c in C]; have = [i for i in range(len(C)) if w[i]]
    own = [i for i in have if C[i].suite in ROWS]; leak = {l: [i for i in have if C[i].suite in ALONE and C[i].suite.endswith(l)] for l in ("EN", "RU")}
    al = {l: sum(c.suite in ALONE and c.suite.endswith(l) for c in C) for l in ("EN", "RU")}
    print("owner takes with words", len(own), "| written strangers", {l: f"{len(leak[l])} of {al[l]}" for l in leak})
    for k in sorted({k for x in X for k in x}, key=lambda k: list(X[0]).index(k) if k in X[0] else 99):
        o = np.sort([X[i][k] for i in own if k in X[i]]);
        if len(o) < 100: continue
        out = f"{k:10}"
        for part in (200, 100, 50):
            t = o[len(o) // part]; out += f" | loss 1 in {part}: below {t:6.2f} EN {sum(X[i].get(k, 9) < t for i in leak['EN']):2}/{len(leak['EN'])} RU {sum(X[i].get(k, 9) < t for i in leak['RU']):2}/{len(leak['RU'])}"
        print(out)
