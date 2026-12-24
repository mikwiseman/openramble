"""Counting: the scorecard's own way of comparing words, and paired intervals over people."""
import json, re, unicodedata, collections
from pathlib import Path
import numpy as np
from rapidfuzz.distance import Levenshtein as Lv
W = re.compile(r"[^\W_]+")
def norm(t): return W.findall(unicodedata.normalize("NFC", t or "").lower().replace("ё", "е"))
ROWS = ["H-Quiet-RU", "H-Quiet-EN", "CR-TalkOver-RU", "CR-TalkOver-EN", "CR-Cafe-RU", "CR-Cafe-EN", "CR-Ramble-Pause-RU", "CR-Ramble-Pause-EN", "X-LoudMusic-RU", "X-LoudMusic-EN"]
ALONE = ["CR-Bystander-RU", "CR-Bystander-EN", "CR-Pause-RU", "CR-Pause-EN"]
class Clip: pass
def load(d, most=None):
    out = []
    for l in open(Path(d) / "clips.jsonl"):
        r = json.loads(l); p = Path(d) / "ear" / f"{r['id']}.npz"
        if not p.exists(): continue
        z = np.load(p); c = Clip(); c.__dict__.update(r); c.say = json.loads(str(z["say"])); c.ref = norm(r["ref"])
        c.on, c.off = z["on"].astype("f4"), z["off"].astype("f4"); c.near, c.speech = z["near"], z["speech"]; out.append(c)
    return out
def wrong(c, text): return Lv.distance(c.ref, norm(text))
def table(clips, forms):
    """forms: name -> list of texts, clip by clip. Wrong words of 100, and empties; for clips without the owner words a minute and takes with words."""
    by = collections.defaultdict(list)
    for i, c in enumerate(clips): by[c.suite].append(i)
    print(f"{'':30}" + "".join(f"{k.replace('CR-','').replace('H-','').replace('X-','').replace('Ramble-',''):>14}" for k in ROWS + ALONE if k in by))
    for n, t in forms.items():
        a = f"{n[:29]:30}"
        for k in ROWS + ALONE:
            if k not in by: continue
            I = by[k]
            if k in ROWS: a += f"{100*sum(wrong(clips[i], t[i]) for i in I)/sum(len(clips[i].ref) for i in I):9.2f} ({sum(not norm(t[i]) for i in I):2})"
            else: a += f"{sum(len(norm(t[i])) for i in I)/sum(clips[i].seconds for i in I)*60:8.1f} ({sum(bool(norm(t[i])) for i in I):3})"
        print(a)
def gain(clips, a, b, suites, seed=7, draws=2000):
    """b minus a: wrong words of 100 (or words a minute), with the paired 95% interval over owners"""
    I = [i for i, c in enumerate(clips) if c.suite in suites]; who = sorted({clips[i].owner for i in I}); at = {w: k for k, w in enumerate(who)}; ix = [at[clips[i].owner] for i in I]
    alone = all(s in ALONE for s in suites)
    n = np.bincount(ix, [clips[i].seconds / 60 if alone else len(clips[i].ref) / 100 for i in I], len(who))
    e = np.bincount(ix, [(len(norm(b[i])) - len(norm(a[i]))) if alone else wrong(clips[i], b[i]) - wrong(clips[i], a[i]) for i in I], len(who))
    M = np.random.default_rng(seed).multinomial(len(who), [1 / len(who)] * len(who), draws); q = np.percentile((M @ e) / (M @ n), [2.5, 97.5])
    return e.sum() / n.sum(), q[0], q[1]
