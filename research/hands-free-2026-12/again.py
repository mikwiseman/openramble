"""How often does a person already say a word again, and how often would a rule
that listens for it be fooled?

    python again.py history.json [PAIRS.txt]

A short dictation (one to four words) within a minute of the one before it, in
the same app, is a candidate. Each is compared with every stretch of the last
text by its letters, Cyrillic written in Latin. Prints counts only. PAIRS.txt,
if named, gets the pairs for a look on the same computer.
"""
import json
import re
import sys

LATIN = dict(zip("абвгдежзийклмнопрстуфхцчшщъыьэюяё",
                 "a b v g d e zh z i i k l m n o p r s t u f h ts ch sh sh  i  e u a e".split(" ")))


def sound(text):
    text = "".join(LATIN.get(c, c) for c in text.lower())
    text = re.sub(r"[^a-z0-9 ]", "", text)
    for a, b in (("ck", "k"), ("ph", "f"), ("c", "k"), ("q", "k"), ("x", "ks"), ("w", "v"), ("y", "i"), ("ee", "i"), ("oo", "u")):
        text = text.replace(a, b)
    return re.sub(r"(.)\1", r"\1", text)


def distance(a, b):
    row = list(range(len(b) + 1))
    for i, x in enumerate(a, 1):
        last, row[0] = row[0], i
        for j, y in enumerate(b, 1):
            last, row[j] = row[j], min(row[j] + 1, row[j - 1] + 1, last + (x != y))
    return row[-1]


def closest(said, text):
    words, best = text.split(), (0.0, "")
    n = len(said.split())
    want = sound(said).replace(" ", "")
    for size in range(max(1, n - 1), n + 2):
        for i in range(len(words) - size + 1):
            part = " ".join(words[i:i + size])
            have = sound(part).replace(" ", "")
            if have and want:
                best = max(best, (1 - distance(want, have) / max(len(want), len(have)), part))
    return best


def main():
    takes = json.load(open(sys.argv[1]))
    takes = takes if isinstance(takes, list) else takes["entries"]
    takes = sorted((t for t in takes if (t.get("text") or "").strip()), key=lambda t: t["date"])
    short = sum(len(t["text"].split()) <= 4 for t in takes)
    pairs = []
    for before, after in zip(takes, takes[1:]):
        gap = after["date"] - before["date"]
        if (len(after["text"].split()) <= 4 and len(before["text"].split()) >= 2
                and gap <= 60 + (after.get("durationSeconds") or 0) and before.get("appName") == after.get("appName")):
            pairs.append((closest(after["text"], before["text"]), before["text"], after["text"], gap))
    print(f"{len(takes)} dictations, {short} of one to four words, {len(pairs)} of these soon after another in the same app")
    for low, high in ((1, 1.01), (.8, 1), (.6, .8), (.5, .6), (0, .5)):
        print(f"  likeness {low:g} to {min(high, 1):g}: {sum(low <= p[0][0] < high for p in pairs)}")
    if len(sys.argv) > 2:
        with open(sys.argv[2], "w") as out:
            for (score, part), before, after, gap in sorted(pairs, reverse=True):
                out.write(f"{score:.2f} {gap:4.0f} s  [{part}] <- [{after}]   IN: {before}\n")


if __name__ == "__main__":
    main()
