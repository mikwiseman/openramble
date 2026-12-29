"""The sentence of a whispered English take where the camera saw the person: three or four sentences, two judges, one is chosen.

The sentences are Voice 5.1's with Voice Lock (lock), the English model's (eng), the lips' (lips) and, where there is one, what the
English model hears while it follows the person's voice (own). The lips and the
English model give the logarithm of the chance of each word and of the end. Swift's LipTeam.swift does the same.

    python3 rule.py < takes.jsonl      one take a line, one sentence out for each

A take is {"lock": text, "eng": text, "lips": text, "own": text, "near": 0.31, "said": {text: [[by the lips], [by the English model]]}}.
`near` is how much the voice is the person's, the middle one of the take's 80 ms steps. Needs rapidfuzz.
"""
import json
import math
import os
import sys

from rapidfuzz.distance import Levenshtein

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '../camera-2026-12/macbook'))
from lips import spoken  # noqa: E402

# what the lips' opinion weighs, what it costs to be far from what was heard, to be longer, and to be far from `own`
THREE, FOUR = (.2, 1.25, 1., 0.), (.75, 1.25, 4., 2.)
# with four sentences: how far two are apart that have nothing to do with each other, and by how much the lips have to be better than the ears
ELSE, CLEARLY = .5, .25


def words(text):
    return [q for w in text.split() for q in spoken(w)]


def letters(text):
    return ''.join(words(text))


def repetition(text):
    """how many of its pairs of words a sentence has said before"""
    w = words(text)
    return 0. if len(w) < 2 else 1 - len(set(zip(w, w[1:]))) / (len(w) - 1)


def heard(r):
    """whose sentence it is where the lips have no say"""
    lock, eng, own = (words(r.get(k, '')) for k in ('lock', 'eng', 'own'))
    if not own:
        return r['lock']
    if 4 * Levenshtein.distance(own, eng) <= len(own):
        return r['eng']
    return r['own'] if 2 * len(r['own'].split()) >= len(r['lock'].split()) else r['lock']


def decide(r):
    fourth = 'own' in r
    look, audio, length, follow = FOUR if fourth else THREE
    far = Levenshtein.normalized_distance
    texts = {letters(t): t for t in (r['lips'], r['lock'], r.get('own', ''), r['eng']) if letters(t)}   # the English model writes nicest
    lock, eng, own, lips = (letters(r.get(k, '')) for k in ('lock', 'eng', 'own', 'lips'))
    if not texts:
        return ''
    cost = lambda t, who: -sum(v) / len(v) if t in texts and (v := r['said'][texts[t]][who]) else 7.
    seen = {t: cost(t, 0) for t in (lock, eng, own, lips)}
    best = seen[lips]
    circles = max(0., repetition(r['lips']) - max(repetition(r.get(k, '')) for k in ('lock', 'eng', 'own')))
    doubt = .5 + best + 3 * circles
    low, high = sorted((len(lock or lips), len(lips)))
    excess = lambda t: math.log((len(t) + 4) / (min(max(len(t), low), high) + 4)) ** 2
    evidence = lambda t: 1.4 - (seen[t] - best) / doubt + 2 * (.55 - far(t, lock)) + 2 * (.55 - far(t, lips))
    voice = 0. if fourth else (r['near'] - .27) * 10
    trust = lambda z: 1 / (1 + math.exp(min(50, -(z + voice))))
    in_eng, in_lock = trust(evidence(eng) - length * excess(eng)), trust(evidence(lock))
    in_own = trust(evidence(own) - length * excess(own) + .5) if fourth else 0.

    def price(t):
        return ((look * seen[t] + .5 * far(t, lips)) / doubt + (.05 + max(in_eng, in_own)) * cost(t, 1)
                + audio * (1.3 * in_lock * far(t, lock) + .5 * in_eng * far(t, eng) + follow * in_own * far(t, own)) + length * excess(t))
    table = [t for t in (eng, own, lock, lips) if t]
    if not fourth:
        return texts[min(table, key=price)]
    theirs, ears = [t for t in (lock, own) if t], [t for t in (lock, own, eng) if t]
    if theirs and all(far(eng, t) > ELSE for t in theirs):
        table = [t for t in table if t != eng]
    if ears and circles > 0 and repetition(r['lips']) >= .5 and all(far(lips, t) > ELSE for t in ears):
        table = [t for t in table if t != lips]
    ours = letters(heard(r))
    return texts[min(table, key=lambda t: price(t) - (CLEARLY if t == ours else 0))]


if __name__ == '__main__':
    for line in sys.stdin:
        print(decide(json.loads(line)))
