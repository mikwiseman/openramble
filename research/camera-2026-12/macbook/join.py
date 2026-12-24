"""Ramble and the lips choose together. Both say what they heard; every way through these words is tried, and each word counts by how it sounds and how it looks."""
import collections
import re

import numpy as np
from rapidfuzz.distance import Levenshtein

from lips import spoken

SILENT = re.compile(r"[^\w]|_", re.U)
plain = lambda w: SILENT.sub("", w.lower().replace("ё", "е"))
WEIGHT, BONUS = 0.7, 2.1  # fixed on the choosing half of the open clips, see RULE.md


class Guess:
    """One unfinished sentence: a sound's chance, l the lips' chance, n words, then where it stands."""
    __slots__ = ("a", "l", "n", "state", "last", "told", "ids", "at", "rest", "row", "total")

    def copy(self):
        g = Guess()
        for k in self.__slots__: setattr(g, k, getattr(self, k))
        return g


def first(R):
    g = Guess()
    g.a, g.l, g.n, g.last, g.ids, g.at, g.rest, g.row, g.total = 0.0, 0.0, 0, None, (), 0, "", (), 0.0
    g.state, g.told = R.after(None, -1)
    return g


def put(D, key, g, score):
    old = D.get(key)
    if old is None:
        D[key] = g
    else:
        both = float(np.logaddexp(g.a, old.a))
        keep = g if g.a > old.a else old
        keep.a = both
        D[key] = keep
    score(D[key])


def best(D, beam, margin):
    X = sorted(D.values(), key=lambda g: -g.total)[:beam]
    return [g for g in X if g.total > X[0].total - margin]


def told(R, X):
    for g in X:
        if g.told is None:
            if g.ids not in R.said: R.said[g.ids] = R.after(g.state, g.last)
            g.state, g.told = R.said[g.ids]
    return np.stack([g.told for g in X])


def silence(R, q, d):
    """A step without a word takes at least 80 ms."""
    k = int(np.argmax(d))
    step = R.durations[k]
    if step == 0: k, step = R.durations.index(1), 1
    return float(q[R.blank] + d[k]), step


def steps(d):
    order = np.argsort(-d)[:2]
    return [k for k in order if d[k] > d[order[0]] - 3]


def guesses(R, E, count=8, beam=12, margin=9.0, top=8, drop=9.0):
    """Ramble's own best sentences for one sound. E: what the encoder told the joint."""
    T, R.said = len(E), {}
    if not T: return []
    line, done = [dict() for _ in range(T + 6)], {}
    def score(g): g.total = g.a
    line[0][()] = first(R)
    for t in range(T):
        X, same = best(line[t], beam, margin) if line[t] else [], 0
        line[t] = None
        while X:
            Q, D = R.joint(E[t], told(R, X))
            here = {}
            for g, q, d in zip(X, Q, D):
                s, step = silence(R, q, d)
                h = g.copy()
                h.a += s
                put(line[t + step] if t + step < T else done, h.ids, h, score)
                if same >= 8: continue
                word = q.copy()
                word[R.blank] = -99
                some = np.argpartition(-word, top)[:top]
                limit = max(word[some].max(), q[R.blank]) - drop
                for c in map(int, some):
                    if word[c] < limit: continue
                    for k in steps(d):
                        h = g.copy()
                        h.ids, h.last, h.told = g.ids + (c,), c, None
                        h.a += float(word[c] + d[k])
                        step = R.durations[k]
                        put(here if step == 0 else line[t + step] if t + step < T else done, h.ids, h, score)
            X, same = best(here, beam, margin) if here else [], same + 1
    X = sorted(done.values(), key=lambda g: -g.total)[:count]
    return [s for s in (R.text(g.ids).strip() for g in X) if s]


def places(sentences):
    """All sentences laid over each other: a list of places, each with the words said there. '' means: nothing."""
    S = []
    def off(a, place):
        if a in place: return 0
        return 0.6 + 0.6 * min(1 - Levenshtein.normalized_similarity(a, b) for b in place if b) if any(place) else 1
    for number, sentence in enumerate(sentences):
        w = [x for x in sentence.split() if plain(x)]
        if number == 0:
            S = [{plain(x): x} for x in w]
            continue
        n, m = len(S), len(w)
        D = np.zeros((n + 1, m + 1))
        skip = [0 if "" in s else 1 for s in S]
        D[:, 0], D[0] = np.cumsum([0] + skip), range(m + 1)
        for i in range(1, n + 1):
            for j in range(1, m + 1):
                D[i, j] = min(D[i - 1, j - 1] + off(plain(w[j - 1]), S[i - 1]), D[i - 1, j] + skip[i - 1], D[i, j - 1] + 1)
        i, j, N = n, m, []
        while i or j:
            if i and j and abs(D[i, j] - D[i - 1, j - 1] - off(plain(w[j - 1]), S[i - 1])) < 1e-9:
                s = dict(S[i - 1])
                s.setdefault(plain(w[j - 1]), w[j - 1])
                i, j = i - 1, j - 1
            elif i and abs(D[i, j] - D[i - 1, j] - skip[i - 1]) < 1e-9:
                s = dict(S[i - 1])
                s.setdefault("", "")
                i -= 1
            else:
                s = {plain(w[j - 1]): w[j - 1], "": ""}
                j -= 1
            N.append(s)
        S = N[::-1]
    return S


def pieces(R):
    """The model's word pieces by their letters: those inside a word and those that begin one."""
    if not hasattr(R, "by"):
        R.by = collections.defaultdict(list), collections.defaultdict(list)
        for k in range(R.tokens):
            s, begins = R.piece(k)
            if k != R.blank and "<" not in s: R.by[begins][plain(s)].append(k)
    return R.by


def choose(R, E, L, S, weight=WEIGHT, bonus=BONUS, beam=16, margin=12.0):
    """The best way through the places S. L: the lips, or None. '' when no way fits the sound."""
    T, R.said, K = len(E), {}, len(S)
    if not T or not K: return ""
    inside, begin = pieces(R)
    line, done = [dict() for _ in range(T + 6)], {}
    after = []
    for i in range(K + 1):  # which words can follow, and may the sentence end here
        words, j = [], i
        while j < K:
            words += [(j + 1, k, w) for k, w in S[j].items() if k]
            if "" not in S[j]: break
            j += 1
        after.append((words, j == K))
    def score(g): g.total = g.a + weight * g.l + bonus * g.n
    key = lambda g: (g.ids, g.at, g.rest)
    def enter(g, at, letters, word):
        h = g.copy()
        h.at, h.rest = at, letters
        for x in spoken(word):
            h.n += 1
            if L is not None:
                q, h.row = L.word(h.row, x)
                h.l += q
        score(h)
        return h
    start = first(R)
    line[0][key(start)] = start
    marks = inside.get("", [])
    for t in range(T):
        X, same = best(line[t], beam, margin) if line[t] else [], 0
        line[t] = None
        while X:
            Q, D = R.joint(E[t], told(R, X))
            here = {}
            for g, q, d in zip(X, Q, D):
                s, step = silence(R, q, d)
                h = g.copy()
                h.a += s
                put(line[t + step] if t + step < T else done, key(h), h, score)
                if same >= 8: continue
                go = []
                if g.rest:
                    for n in range(min(len(g.rest), 14) + 1):
                        go += [(c, g, g.rest[n:]) for c in inside.get(g.rest[:n], ()) if n or q[c] > -4]
                else:
                    if marks and q[c := marks[int(np.argmax(q[marks]))]] > -6: go.append((c, g, ""))
                    for at, letters, word in after[g.at][0]:
                        z = [(c, n) for n in range(1, min(len(letters), 14) + 1) for c in begin.get(letters[:n], ()) if q[c] > -16]
                        z += [(c, 0) for c in begin.get("", ()) if q[c] > -6]
                        if z:
                            h = enter(g, at, letters, word)
                            go += [(c, h, letters[n:]) for c, n in z]
                go.sort(key=lambda z: -(q[z[0]] + z[1].total))
                for c, source, rest in go[:10]:
                    for k in steps(d):
                        h = source.copy()
                        h.rest, h.ids, h.last, h.told = rest, g.ids + (c,), c, None
                        h.a += float(q[c] + d[k])
                        step = R.durations[k]
                        put(here if step == 0 else line[t + step] if t + step < T else done, key(h), h, score)
            X, same = best(here, beam, margin) if here else [], same + 1
    X = [g for g in done.values() if not g.rest and after[g.at][1]]
    for g in X:
        if L is not None: g.l += L.end(g.row)
        score(g)
    return R.text(max(X, key=lambda g: g.total).ids).strip() if X else ""


def together(R, E, L):
    """Ramble's text with the lips' help. L has already looked at the film."""
    heard = guesses(R, E)
    return choose(R, E, L, places(heard + L.sentences())) or (heard[0] if heard else "")


def trusted(heard, joined, seen):
    """The lips' own sentence when the ear heard almost nothing of it: joining can only choose words that the ear finds possible."""
    return seen if 3 * len(heard.split()) < len(seen.split()) else joined
