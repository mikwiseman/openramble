"""On the Mac: counts wrong words of public speakers.   score.py DIR, score.py DIR --lock CLIPS.jsonl for the clips
with Voice Lock on, score.py DIR --rare COMMON VERSION... for names and rare words, score.py DIR --two VERSION... with a third model as witness

DIR/<person>/test.jsonl has the texts people wrote ("human"), DIR/out/<person>-<version>.jsonl what each version wrote. Prints counts, never words.
Um and uh, capitals and marks do not count, nor words somebody broke off. A number counts as one thing, however it is written, because the teachers
write digits and people write words, and letters said one by one are one word. Everything is counted the same way for every version.
"""
import json
import random
import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "daily-teach"))
import rules  # noqa: E402

SAME = {"okay": "ok", "gonna": "going to", "wanna": "want to", "gotta": "got to", "kinda": "kind of", "sorta": "sort of", "cuz": "because", "cause": "because",
        "alright": "all right", "yep": "yeah", "щас": "сейчас", "че": "что", "чо": "что", "ну": "", "нуу": ""}
SOUNDS = rules.FILLERS | {"ah", "eh", "huh", "mmm", "umm", "uhhuh", "mmhmm", "а", "аа"}
ENGLISH = set("zero one two three four five six seven eight nine ten eleven twelve thirteen fourteen fifteen sixteen seventeen eighteen nineteen twenty thirty forty fifty "
              "sixty seventy eighty ninety hundred thousand million first second third fourth fifth sixth seventh eighth ninth tenth".split())
RUSSIAN = re.compile(r"^(нол|нул|перв|втор|трет|четыр|четверт|пят|шест|сем|восем|восьм|девят|десят|сорок|девяност|тысяч|миллион|миллиард|двадцат|тридцат|две|два|дву|три|тре|сто$|ста$|сот)"
                     r"(ь|и|ью|ю|я|е|а|у|ы|ой|ый|ий|ого|его|ому|ему|ым|им|ых|их|ом|ем|ая|ую|ое|ей|ов|ам|ами|ах|х|м|мя|надцат[ьи]|надцатью|ст[аи]|сот|сти|десят|десяти|"
                     r"надцат\w{1,3}|десят\w{1,3})?$")
SEEDS, DRAWS = (1, 2, 3), 10000


LETTERS = re.compile(r"(?<![\w'])(?:[a-z][ .-]+)+[a-z](?='s\b|(?![\w']))")          # "p. c. a", "P C A"
COUNTS = ("letters as one word", "each letter a word", "without abbreviations")     # the first is the count, the second was, the third is a check


def runs(text):
    """The abbreviations of a text that are written letter by letter."""
    found = (re.sub("[ .-]", "", m[0]) for m in LETTERS.finditer(text.lower().replace("_", " ")))
    return {x for x in found if not set(x) <= set("ai")}


def words(text, human=False, how=COUNTS[0], short=()):
    text = re.sub(r"(?<!\S)[\w']+-(?=[\s.,?!]|$)", " ", text) if human else text        # "wh-"
    text = re.sub(r"\b(uh|mm)[- ]?(huh|hmm)\b", " ", text.lower().replace("o_k", "ok").replace("_", " "))
    text = re.sub(r"(?<=\d)[.,:](?=\d)|(?<=\d)(st|nd|rd|th|s|-?(й|я|е|го|му|м|х|ти|и))\b", "", text)
    if how != COUNTS[1]:
        text = LETTERS.sub(lambda m: m[0] if set(m[0]) <= set("ai .-") else re.sub("[ .-]", "", m[0]), text)
    out = []
    for w in rules.words(text):
        if how == COUNTS[2] and (w in short or re.sub("'?s$", "", w) in short):
            continue
        for x in SAME.get(w.strip("'"), w).split():
            x = "#" if x.isdigit() or x in ENGLISH or RUSSIAN.match(x) else x
            if x not in SOUNDS:
                out.append(x)
    out = ["#" if x in ("o", "oh") and "#" in out[max(0, k - 1):k + 2] else x for k, x in enumerate(out)]        # two oh eight
    return [x for k, x in enumerate(out) if x != "#" or k == 0 or out[k - 1] != "#"]


def wrong(text, human, how=COUNTS[0], short=()):
    return rules.wrong(" ".join(words(text, False, how, short)).replace("#", "0"), " ".join(words(human, True, how, short)).replace("#", "0"))


def rows(p):
    return [json.loads(x) for x in Path(p).read_text(encoding="utf-8").splitlines()]


def count(d, who, version, how=COUNTS[0]):
    """(wrong, words) of one person. A talk that was cut in pieces only for reading is counted as one text."""
    said = {r["id"].removesuffix("-t"): r["text"] for r in rows(d / "out" / f"{who}-{version}.jsonl")}        # -t: with noise
    talks, short = {}, set()
    for r in rows(d / who / "test.jsonl"):
        t = talks.setdefault(r.get("talk", r["id"]), ([], []))
        t[0].append(said[r["id"]]), t[1].append(r["human"])
    if how == COUNTS[2]:        # abbreviations of the person's text and of every version, so that all versions lose the same words
        short = set().union(*(runs(r["human"]) for r in rows(d / who / "test.jsonl")), *(runs(r["text"]) for f in (d / "out").glob(f"{who}-*.jsonl") for r in rows(f)))
    return tuple(map(sum, zip(*(wrong(" ".join(a), " ".join(b), how, short) for a, b in talks.values()))))


def change(pairs):
    """Percent more wrong words, over [(before, after)]."""
    return 100 * (sum(b for _, b in pairs) / sum(a for a, _ in pairs) - 1)


def spread(pairs, seed=20261223):
    """95 of 100 draws of people lie between these two."""
    rng = random.Random(seed)
    got = sorted(change([rng.choice(pairs) for _ in pairs]) for _ in range(DRAWS))
    return got[int(.025 * DRAWS)], got[int(.975 * DRAWS)]


def verdict(pairs):
    """The rule of README.md, written before anything was read."""
    each = [change([p]) for p in pairs]
    all_, better, worst = change(pairs) <= -8, sum(x < 0 for x in each) >= .7 * len(each), max(each) <= 2
    return "useful" if all_ and better and worst else "not useful by the rule: " + ", ".join(t for ok, t in (
        (all_, "less than 8% fewer"), (better, "too few people better"), (worst, "somebody more than 2% worse")) if not ok)


def show(d, people, versions, base="plain", how=COUNTS[0]):
    plain = {w: count(d, w, base, how) for w in people if (d / "out" / f"{w}-{base}.jsonl").exists()}
    print(f"{base}, {how}:", ", ".join(f"{w} {100 * a / n:.1f} of 100 ({a} of {n})" for w, (a, n) in plain.items()))
    for v in versions:
        have = [w for w in plain if (d / "out" / f"{w}-{v}.jsonl").exists()]
        pairs = [(plain[w][0], count(d, w, v, how)[0]) for w in have]
        low, high = spread(pairs)
        print(f"  {v}: {change(pairs):+.1f}% [{low:+.1f}, {high:+.1f}], {sum(b < a for a, b in pairs)} of {len(pairs)} better; "
              + ", ".join(f"{w} {change([p]):+.1f}" for w, p in zip(have, pairs)) + f"; {verdict(pairs)}")


def newest(d, who, minutes):
    """The lessons of about so many minutes, as measure.py takes them."""
    out, s = [], 0
    for r in reversed(rows(d / who / "human.jsonl")):
        if s >= minutes * 60:
            break
        s += r["duration"]
        out.append(r["human"] if "human" in r else r["text"])
    return out


def special(d, common):
    """{person: names and rare words of the held-back text}. COMMON has <lang>.txt, "word count", the most frequent first; 5,000 of them are common.
    A name has a capital inside a sentence and is written small nowhere in the texts of the nine."""
    people = sorted(p.parent.name for p in d.glob("*/human.jsonl"))
    texts = {w: [r["human"] for r in rows(d / w / "test.jsonl")] for w in people}
    small, out = {}, {}
    for w in people:
        for t in texts[w] + newest(d, w, 999):
            small.setdefault(w[0], set()).update(x for token in t.split() if not re.search("[A-ZА-ЯЁ]", token) for x in words(token, True))
    for w in people:
        lines = (Path(common) / ("en.txt" if w[0] == "E" else "ru.txt")).read_text(encoding="utf-8").splitlines()[:5000]
        often = {x for l in lines for x in words(l.split()[0])}
        names = set()
        for t in texts[w]:
            tokens = t.split()
            for before, token in zip(tokens, tokens[1:]):
                if not re.search(r"[.?!]['\"»)]*$", before) and re.match(r"['\"«(]*[A-ZА-ЯЁ]", token):
                    names |= {x for x in words(token, True) if len(x) > 1 and x != "ok" and not x.startswith("i'")}
        names -= small[w[0]]
        out[w] = names, {x for t in texts[w] for x in words(t, True) if x.split("'")[0] not in often and x != "#" and len(x) > 1} - names
    return out


def missed(d, who, version, group):
    """(wrong or missing, said, written where it was not said) for the words of a group."""
    said = {r["id"]: r["text"] for r in rows(d / "out" / f"{who}-{version}.jsonl")}
    talks, out = {}, [0, 0, 0]
    for r in rows(d / who / "test.jsonl"):
        t = talks.setdefault(r.get("talk", r["id"]), ([], []))
        t[0].append(said[r["id"]]), t[1].append(r["human"])
    for a, b in talks.values():
        a, b = words(" ".join(a)), words(" ".join(b), True)
        hits = [0] * len(b)
        kept = [0] * len(a)
        for i, j in same(a, b):
            kept[i] = hits[j] = 1
        out[0] += sum(x in group and not h for x, h in zip(b, hits))
        out[1] += sum(x in group for x in b)
        out[2] += sum(x in group and not k for x, k in zip(a, kept))
    return tuple(out)


def same(a, b):
    """Pairs of places of words that agree, on the way with the fewest wrong words."""
    table = [list(range(len(b) + 1))]
    for i, x in enumerate(a, 1):
        last, row = table[-1], [i]
        for j, y in enumerate(b, 1):
            row.append(min(row[-1] + 1, last[j] + 1, last[j - 1] + (x != y)))
        table.append(row)
    i, j, out = len(a), len(b), []
    while i and j:
        if a[i - 1] == b[j - 1] and table[i][j] == table[i - 1][j - 1]:
            i, j = i - 1, j - 1
            out.append((i, j))
        elif table[i][j] == table[i - 1][j - 1] + 1:
            i, j = i - 1, j - 1
        elif table[i][j] == table[i - 1][j] + 1:
            i -= 1
        else:
            j -= 1
    return out


def two(d, who, version, third="stage"):
    """Wrong words that a third model, which taught nobody here, does not write either: extra ones it lacks too, missing ones it has. People leave out words in
    captions, so a word that two models hear apart from each other was most likely said."""
    said = {v: {r["id"]: r["text"] for r in rows(d / "out" / f"{who}-{v}.jsonl")} for v in (version, third)}
    talks, out = {}, 0
    for r in rows(d / who / "test.jsonl"):
        talks.setdefault(r.get("talk", r["id"]), []).append(r)
    for rs in talks.values():
        a, c = (words(" ".join(said[v][r["id"]] for r in rs)) for v in (version, third))
        b = words(" ".join(r["human"] for r in rs), True)
        right, heard, has = same(a, b), {i for i, _ in same(a, c)}, {j for _, j in same(c, b)}
        ok, got = {i for i, _ in right}, {j for _, j in right}
        out += sum(i not in ok and i not in heard for i in range(len(a))) + sum(j not in got and j in has for j in range(len(b)))
    return out


def rare(d, common, *versions):
    """Names and rare words apart: all of them, and those that stood in the lessons of a version (40, 10 or 5 minutes)."""
    groups = special(d, common)
    learned = {(w, m): {x for t in newest(d, w, m) for x in words(t, True)} for w in groups for m in (40, 10, 5)}
    for lang in "ER":
        ws = [w for w in groups if w[0] == lang]
        size = lambda pick: f"{sum(len(pick(w)) for w in ws)} different, said {sum(sum(x in pick(w) for r in rows(d / w / 'test.jsonl') for x in words(r['human'], True)) for w in ws)} times"
        print({"E": "English", "R": "Russian"}[lang], "names:", size(lambda w: groups[w][0]) + "; rare:", size(lambda w: groups[w][1]))
        for m in (40, 10, 5):
            print(f"  in {m} minutes of lessons:", size(lambda w: (groups[w][0] | groups[w][1]) & learned[w, m]))
    for v in versions:
        for m in (999, 40, 10, 5):
            each = {w: missed(d, w, v, (groups[w][0] | groups[w][1]) & (learned[w, m] if m < 999 else groups[w][0] | groups[w][1])) for w in groups}
            a, b, c = map(sum, zip(*each.values()))
            print(f"{v}, {'all' if m == 999 else f'in the {m} minutes'}: {a} of {b} wrong or missing, {c} written without being said;", " ".join(f"{w} {x[0]}/{x[1]}" for w, x in each.items()))


def lock(d, clips):
    for f in sorted((d / "out").glob("lock-*.jsonl")):
        said = {r["id"]: r["text"] for r in rows(f)}
        strangers = [c for c in clips if c["group"] == "strangers" and c["id"] in said]
        owner = [c for c in clips if c["group"] != "strangers" and c["id"] in said]
        print(f"{f.stem}: strangers' words {sum(len(words(said[c['id']])) for c in strangers)} in {sum(bool(words(said[c['id']])) for c in strangers)} of {len(strangers)} clips; "
              f"owner's clips empty {sum(not said[c['id']].strip() for c in owner)} of {len(owner)}")


def main(d, *more):
    d = Path(d)
    if "--lock" in more:
        return lock(d, rows(more[-1]))
    if "--two" in more:
        people = sorted(p.parent.name for p in d.glob("*/test.jsonl"))
        first = [two(d, w, "plain") for w in people]
        for v in more[1:]:
            pairs = [(a, two(d, w, v)) for w, a in zip(people, first)]
            print(f"{v}, wrong for two: {change(pairs):+.1f}% [{spread(pairs)[0]:+.1f}, {spread(pairs)[1]:+.1f}], {sum(b < a for a, b in pairs)} of {len(pairs)} better;",
                  ", ".join(f"{w} {a} to {b}" for w, (a, b) in zip(people, pairs)))
        return None
    if "--rare" in more:
        return rare(d, *more[1:])
    people = sorted(p.parent.name for p in d.glob("*/test.jsonl"))
    versions = sorted({f.stem.split("-", 1)[1] for f in (d / "out").glob("*-*.jsonl") if not f.stem.startswith("lock")})
    show(d, people, [v for v in versions if not v.startswith("noisy") and v != "plain"])
    show(d, people, [v for v in versions if v.startswith("noisy") and v != "noisy-plain"], "noisy-plain")
    for how in COUNTS[1:]:
        show(d, people, ["all-40"], how=how)


if __name__ == "__main__":
    main(*sys.argv[1:])
