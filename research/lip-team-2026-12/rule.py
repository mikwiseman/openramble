"""The sentence of a whispered English take where the camera saw the person: three sentences, two judges, one is chosen.

The sentences are Voice 5.1's with Voice Lock (lock), the English model's (eng) and the lips' (lips). The lips and the
English model give the logarithm of the chance of each word and of the end. Swift's LipTeam.swift does the same.

    python3 rule.py < takes.jsonl      one take a line, one sentence out for each

A take is {"lock": text, "eng": text, "lips": text, "near": 0.31, "said": {text: [[by the lips], [by the English model]]}}.
`near` is how much the voice is the person's, the middle one of the take's 80 ms steps. Needs rapidfuzz.
"""
import json
import math
import os
import sys

from rapidfuzz.distance import Levenshtein

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '../camera-2026-12/macbook'))
from lips import spoken  # noqa: E402

SETTING = (.2, 1.25, 1.)   # what the lips' opinion weighs, what it costs to be far from what was heard, and to be longer


def words(text):
    return [q for w in text.split() for q in spoken(w)]


def letters(text):
    return ''.join(words(text))


def repetition(text):
    """how many of its pairs of words a sentence has said before"""
    w = words(text)
    return 0. if len(w) < 2 else 1 - len(set(zip(w, w[1:]))) / (len(w) - 1)


def decide(r, setting=SETTING):
    look, audio, length = setting
    far = Levenshtein.normalized_distance
    texts = {letters(t): t for t in (r['lips'], r['lock'], r['eng']) if letters(t)}   # the English model writes nicest
    lock, eng, lips = (letters(r[k]) for k in ('lock', 'eng', 'lips'))
    if not texts:
        return ''
    cost = lambda t, who: -sum(v) / len(v) if t in texts and (v := r['said'][texts[t]][who]) else 7.
    seen = {t: cost(t, 0) for t in (lock, eng, lips)}
    best = seen[lips]
    circles = max(0., repetition(r['lips']) - max(repetition(r['lock']), repetition(r['eng'])))
    doubt = .5 + best + 3 * circles
    low, high = sorted((len(lock or lips), len(lips)))
    excess = lambda t: math.log((len(t) + 4) / (min(max(len(t), low), high) + 4)) ** 2
    evidence = lambda t: 1.4 - (seen[t] - best) / doubt + 2 * (.55 - far(t, lock)) + 2 * (.55 - far(t, lips))
    trust = lambda z: 1 / (1 + math.exp(min(50, -(z + (r['near'] - .27) * 10))))
    in_eng, in_lock = trust(evidence(eng) - length * excess(eng)), trust(evidence(lock))

    def price(t):
        return ((look * seen[t] + .5 * far(t, lips)) / doubt + (.05 + in_eng) * cost(t, 1)
                + audio * (1.3 * in_lock * far(t, lock) + .5 * in_eng * far(t, eng)) + length * excess(t))
    return texts[min((t for t in (eng, lock, lips) if t), key=price)]


if __name__ == '__main__':
    for line in sys.stdin:
        print(decide(json.loads(line)))
