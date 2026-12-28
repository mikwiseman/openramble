"""The sentence of a whispered English take: three sentences on the table, three judges, one is chosen.

The sentences are Voice 5.1's with Voice Lock (lock), its own without the Lock (open) and the English
model's (eng). Each judge gives the logarithm of a sentence's chance. Swift's SentenceTeam.swift does the same.

    python3 rule.py < takes.jsonl      one take a line, one sentence out for each

A take is {"lock": text, "eng": text, "open": text, "near": 0.31, "said": {text: [locked, open, [word, ..., end]]}}.
`near` is how much the voice is the person's, the middle one of the take's 80 ms steps. A chance that nobody
can tell is null. Needs rapidfuzz.
"""
import json
import os
import sys

from rapidfuzz.distance import LCSseq
from rapidfuzz.fuzz import ratio

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '../camera-2026-12/macbook'))
from lips import spoken  # noqa: E402

SETTING = (1., .25, 65)   # the English model's weight, the worth of a word, letters that have to agree (of 100)


def words(text):
    return tuple(q for w in text.split() for q in spoken(w))


def sim(a, b):
    return ratio(''.join(a), ''.join(b)) if a and b else 0


def decide(r, setting=SETTING):
    english, worth, cutoff = setting
    near = r['near']
    lock, eng, opened = words(r['lock']), words(r['eng']), words(r['open'])
    if not lock and near < .15:
        return ''
    if lock and lock == eng:
        return r['eng']
    rows = {t: (t, *judged) for t, judged in r['said'].items()}
    index = {}
    for t in (r['lock'], r['eng'], r['open']):
        if t in rows and words(t):
            index.setdefault(words(t), rows[t])
    locked = lambda w: index[w][1] if w in index else None
    unlocked = lambda w: index[w][2] if w in index else None
    likely = lambda w: index[w][3] if w in index else []

    n = len(lock)
    alike, indirect = sim(lock, eng), sim(opened, eng) + 10 if near >= .2 else 0
    own = locked(lock)
    # The Lock's chance of the English sentence is asked only where it can matter.
    other = locked(eng) if not lock or alike >= cutoff or indirect >= cutoff else None
    cost = -own / n if n and own is not None else float('inf')
    credible, strong, sure = cost < 1.5, cost < 1., cost < .5

    # The English one left out single words of a sentence the Lock is sure of.
    if (strong and n > len(eng) and ratio(lock, eng) > 90 and LCSseq.similarity(lock, eng) == len(eng)
            and (other is None or other < own)):
        return r['lock']
    if not lock and near >= .3 and other is not None and eng:
        return r['eng']

    rejected = strong and (other is None or other < own - max(10, .7 * n))
    veto = rejected and sure and len(eng) + 2 < n
    if not veto and other is None:
        veto = bool(lock) and near < .3 and ratio(lock, eng) < 35
    elif not veto and own is not None:
        veto = near < .25 and other < own - n - 2
        if not veto and strong and other < own - 1:
            veto = sum(likely(lock)) >= sum(likely(eng)) - 1
    if eng and not veto and alike >= cutoff + (30 if rejected else 0):
        return r['eng']
    if (not lock and near >= .2 and other is None and len(opened) >= 3 and sim(opened, eng) < 90
            and None not in (locked(opened), unlocked(opened))):
        return r['open']

    # Nobody agrees: the Lock's sentence against the open ear's.
    trust = min(1., max(0., (sim(lock, opened) - 50) / 30))
    if not lock:
        trust = float(near < .3)
        if near < .3:
            english, worth = .6 * english, 0.
    elif strong:
        trust *= .25
    best, text = float('-inf'), ''
    for w in dict.fromkeys((lock, opened)):
        size = len(w)
        if not w or locked(w) is None or near < .25 and size > n + 2 or sure and size + 2 < n:
            continue
        value = locked(w) + worth * size
        if credible and w == lock:
            value += 2
        if strong and n == len(opened):
            value -= 1.5 * abs(size - n)
        # A colleague can go on after the owner has stopped.
        if not credible and 4 <= size < len(eng) and eng[:size - 1] == w[:-1]:
            value += 2 * size
        if trust and unlocked(w) is not None:
            value += trust * max(-4., min(4., (unlocked(w) - locked(w)) / 2))
        if likely(w):
            value += english * max(-5, size + sum(max(-6, x) for x in likely(w)))
        if value > best:
            best, text = value, index[w][0]
    return text


if __name__ == '__main__':
    for line in sys.stdin:
        print(decide(json.loads(line)))
