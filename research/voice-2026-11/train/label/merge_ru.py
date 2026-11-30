#!/usr/bin/env python3
"""The Russian label rule. A clip is kept when the two GigaAM-v3 variants say the same words,
allowing --max-diff (5%) of RNNT's units to differ. The training label is always written text:
RNNT's words with the e2e variant's punctuation, capitals and digits carried over, unit for
unit when every unit is equal (form "written"), over an alignment of the two texts when some
differ (form "aligned"). Where e2e has no punctuation at all, or (with --check whisper) differs
from RNNT by more than the rule allows, Ultra's text of the clip gives the form the same way
(form "ultra"); where that fails too, the clip is dropped ("no written form"). --max-diff 0 is
the exact rule. With --check whisper, Whisper large-v3-turbo checks RNNT's words instead.

    $TRAIN_PY label/merge_ru.py --dir DIR [--max-diff 0.05] [--check e2e|whisper] [--max-wer 0.05]

reads DIR/labels.jsonl (and DIR/check.jsonl for --check whisper, and DIR/ultra.jsonl when it
is there; label_ru.py writes all three) and writes, every time in full (it takes seconds):

    DIR/train.jsonl          the kept clips with their labels, as rows of the project's manifest
                             (data/manifest.py): id, audio, offset, duration, text, language, and
                             source, license and use when the labelled rows had them; without
                             those it is a labels file for data.build's --labels. Each row also
                             says its `form` ("written", "aligned" or "ultra") and its `diff`, the
                             share of RNNT's units the check model differs in.
    DIR/dropped.jsonl        the other clips, each with its reason and the texts
    DIR/merge-summary.json   counts

Why e2e is the check: measured with this file's own units, which read numbers on both sides
(results/rule-ru-old-vs-whisper-check.json), on the four board sets e2e agreeing with RNNT
keeps 72% of clips at 3.24% errors, and Ultra makes 7.33% errors on them; Whisper agreeing
keeps 56% at 3.14%, with Ultra at 5.54%.

Why 5% and not exact: on 8.3 hours of YODAS-Granary Russian (four shards,
results/yield-ru.json), the exact rule kept 36% of the hours, and only 13% of the hours in
clips of 15 to 40 seconds, where a 50-word clip almost always differs in a word or two. Up to
5% kept 58% of the hours (52% of the long clips), with the teachers differing in 1.2% of the
kept units. On the board sets with references (results/yield-calibration-ru.json) the kept
labels' errors went from 3.24% to 3.34%, and on Russian FLEURS from 1.56% to 2.15%.

Why every label is written text: a clip kept with RNNT's plain words teaches the model to drop
punctuation and capitals, and before the alignment those were 38% of the kept YouTube hours.
Carrying e2e's form over the alignment (results/written-form.json, study/written_form.py)
keeps the same hours (4.80 h of 8.33 before, 4.79 h after: 289 clips aligned, 24 from Ultra,
18 short ones dropped, 27 seconds in all), and the kept labels that end with a sentence mark
went from 58% to 87% of the hours (the rest are YouTube segments cut mid-sentence, which e2e
leaves open), those starting with a capital from 60% to 97%. On the test sets the kept labels'
word errors stay as they were (numbers read: RuLS 2.83%, FLEURS 2.15%), punctuation F1 rose
from 64.4 to 72.6 on RuLS and from 86.0 to 92.0 on FLEURS, capitals F1 from 66.3 to 74.5 and
from 85.9 to 91.6.

RNNT and Whisper are compared with the same units as RNNT and e2e below, so a number
Whisper writes in digits equals the words RNNT spells it with, and a sign or abbreviation
equals the word it stands for. The distance is a word-level edit distance over the units,
with `match` as equality, divided by RNNT's units.

How the words are compared. Each text becomes a list of units:

  * a word, in lower case, with е for ё, as the scorecard compares words;
  * a number: a run of number words and digit strings becomes the digits it says, joined.
    "две тысячи восемнадцатого" says 2018 and "семьсот двадцать четыре шестьсот тридцать"
    says 724 and 630, joined 724630. Joining the digits makes "10 000" equal "десять тысяч",
    "8:57" equal "восемь пятьдесят семь" and "724 634" equal "семьсот двадцать четыре
    шестьсот тридцать четыре", however each variant grouped them, while any digit that
    differs still tells the two apart. Number words are read in every case and as
    ordinals, from a fixed table of whole word forms (no stems, so "стоит" is not 100).

Two units match when they are the same word or number, or when the variant with punctuation
wrote a sign or an abbreviation and the plain variant wrote a word it stands for: % and
процент…, ₽ or руб and рубл…, $ and доллар…, € and евро, ° and градус…, № (GigaAM writes
"No") and номер…, and ч, мин, сек, кг, г, л, мл, км, м, см, мм and the forms of their nouns.
Two words never match by family alone, so "рубля" against "рублей" is a difference. Before
comparing, "20°C" is read as "20°", a case ending after a number ("2004-й", "20%-ной") is
dropped, "5:00" is read as "5", and a currency sign written before a number moves after it.

A convention this does not cover (a decimal said as "целых", "+7" against "плюс семь", "4K"
against "четыре к") counts as a difference; it never lets two different numbers or two
different words pass.

The label (`transfer`). The two lists of units are aligned with the same edit distance; with
the lists equal, unit i of one text is unit i of the other. A number the
variant with punctuation wrote in digits is written as it wrote it ("42 файла", "12 900
рублей", "8:57", "0,5"), as dictation users expect it; between its digits only what Ultra's
vocabulary can write is kept, and a long dash becomes "-". Every other unit is written with
the plain variant's words, in the case of the other variant's first token, followed by the
other variant's punctuation from the gap after it. Only the marks Ultra's vocabulary can
write survive: . , ? ! : (";" becomes "," and "…" becomes "..."); quotes, dashes and
brackets are dropped, a lone "-" between two words joins them as in "сплит-систему", and
ё is written е, which the vocabulary also lacks. Signs stay words: "100 процентов", not
"100%". The test sets' references spell numbers out, so the scorecard counts every number
in digits as an error; measure_ru.py reports the word errors both ways. Where the two differ,
a unit RNNT said in place of another is RNNT's word, in the case of the other variant's token,
with that variant's marks after it; a unit only RNNT said is written in place, in lower case
unless it starts a sentence; a unit only the other variant said is left out, and its marks
join the gap before it, the stronger of the two (a sentence end, a colon, a comma) winning.
The other variant's last marks end the label. A capital the other variant wrote at a sentence
start goes with the sentence start: where the label starts a sentence the other variant did not
(because a word was left out), that word is capitalized, and the other way round it is not.
"""
from __future__ import annotations

import argparse
import json
import math
import re
import unicodedata
from pathlib import Path

import teachers

TOKEN = re.compile(r"[^\W_]+|[%₽$€°№]")
SIGNS = "%₽$€°№"
# What a sign or an abbreviation stands for: written by the variant with punctuation only.
SYMBOLS = {"%": "%", "₽": "₽", "руб": "₽", "$": "$", "€": "€", "°": "°", "№": "№", "no": "№",
           "ч": "час", "мин": "минут", "сек": "секунд", "кг": "килограмм", "г": "грамм", "л": "литр",
           "мл": "миллилитр", "км": "километр", "м": "метр", "см": "сантиметр", "мм": "миллиметр"}
SIGN_PREFIXES = (("процент", "%"), ("рубл", "₽"), ("доллар", "$"), ("градус", "°"), ("номер", "№"))
UNIT_FORMS = {stem + ending: stem
              for stem, endings in [(stem, " а у ом е ы ов ам ами ах") for stem in
                                    ("час", "килограмм", "грамм", "литр", "миллилитр", "километр", "метр", "сантиметр",
                                     "миллиметр")] + [(stem, "а ы е у ой  ам ами ах") for stem in ("минут", "секунд")]
              for ending in endings.split(" ")}
KEEP = ".,?!:"                      # sentence marks in Ultra's vocabulary (it also has - ' / $ % € £)
TRANSLATE = {";": ",", "…": "..."}
SENTENCE_END = ".?!"


def _number_words() -> dict[str, tuple[int, str, bool]]:
    """Every form of the Russian numbers this rule reads: form -> (value, kind, ordinal)."""
    table: dict[str, tuple[int, str, bool]] = {}

    def add(forms: str, value: int, kind: str, ordinal: bool = False) -> None:
        for form in forms.split():
            table[form] = (value, kind, ordinal)

    add("ноль нуль ноля нуля нолю нулю нолем нулем ноле нуле", 0, "zero")
    add("один одна одно одни одного одной одному одним одну одном одними одних", 1, "unit")
    add("два две двух двум двумя", 2, "unit")
    add("три трех трем тремя", 3, "unit")
    add("четыре четырех четырем четырьмя", 4, "unit")
    for value, stem in ((5, "пят"), (6, "шест"), (7, "сем"), (8, "восем"), (9, "девят")):
        add(f"{stem}ь {stem}и {stem}ью", value, "unit")
    add("восьми восьмью", 8, "unit")
    teens = ("десят", "одиннадцат", "двенадцат", "тринадцат", "четырнадцат",
             "пятнадцат", "шестнадцат", "семнадцат", "восемнадцат", "девятнадцат")
    for offset, stem in enumerate(teens):
        add(f"{stem}ь {stem}и {stem}ью", 10 + offset, "teen")
    add("двадцать двадцати двадцатью", 20, "ten")
    add("тридцать тридцати тридцатью", 30, "ten")
    add("сорок сорока", 40, "ten")
    add("пятьдесят пятидесяти пятьюдесятью", 50, "ten")
    add("шестьдесят шестидесяти шестьюдесятью", 60, "ten")
    add("семьдесят семидесяти семьюдесятью", 70, "ten")
    add("восемьдесят восьмидесяти восемьюдесятью восьмьюдесятью", 80, "ten")
    add("девяносто девяноста", 90, "ten")
    add("сто ста", 100, "hundred")
    add("двести двухсот двумстам двумястами двухстах", 200, "hundred")
    add("триста трехсот тремстам тремястами трехстах", 300, "hundred")
    add("четыреста четырехсот четыремстам четырьмястами четырехстах", 400, "hundred")
    for value, nominative, stem, instrumental in ((500, "пятьсот", "пят", "пятью"), (600, "шестьсот", "шест", "шестью"),
                                                  (700, "семьсот", "сем", "семью"), (800, "восемьсот", "восьм", "восемью восьмью"),
                                                  (900, "девятьсот", "девят", "девятью")):
        add(f"{nominative} {stem}исот {stem}истам {stem}истах " + " ".join(f"{i}стами" for i in instrumental.split()),
            value, "hundred")
    add("тысяча тысячи тысяче тысячу тысячей тысячью тысяч тысячам тысячами тысячах тыс", 1000, "mult")
    add("миллион миллиона миллиону миллионом миллионе миллионы миллионов миллионам миллионами миллионах млн",
        10 ** 6, "mult")
    add("миллиард миллиарда миллиарду миллиардом миллиарде миллиарды миллиардов миллиардам миллиардами "
        "миллиардах млрд", 10 ** 9, "mult")

    endings = "ый ой ая ое ые ого ому ым ом ую ых ыми"
    ordinals = {1: "перв", 2: "втор", 4: "четверт", 5: "пят", 6: "шест", 7: "седьм", 8: "восьм", 9: "девят",
                20: "двадцат", 30: "тридцат", 40: "сороков", 50: "пятидесят", 60: "шестидесят", 70: "семидесят",
                80: "восьмидесят", 90: "девяност", 100: "сот", 200: "двухсот", 300: "трехсот", 400: "четырехсот",
                500: "пятисот", 600: "шестисот", 700: "семисот", 800: "восьмисот", 900: "девятисот",
                1000: "тысячн", 2000: "двухтысячн", 10 ** 6: "миллионн"}
    ordinals.update({10 + offset: stem for offset, stem in enumerate(teens)})
    for value, stem in ordinals.items():
        kind = ("unit" if value < 10 else "teen" if value < 20 else "ten" if value < 100
                else "hundred" if value < 1000 else "mult")
        add(" ".join(stem + ending for ending in endings.split()), value, kind, ordinal=True)
    add("третий третья третье третьи третьего третьей третьему третью третьим третьими третьем третьих", 3, "unit",
        ordinal=True)
    return table


NUMBER_WORDS = _number_words()
RANK = {"unit": 1, "teen": 2, "ten": 2, "hundred": 3}   # a number's parts come in falling rank
NEXT = {"unit": 0, "teen": 0, "ten": 1, "hundred": 2}   # the highest rank that may follow


def is_digits(word: str) -> bool:
    return word.isascii() and word.isdigit()


def numbers_of(words: list[str]) -> list[str]:
    """The numbers a run of number words and digit strings says, as digit strings, in order.

    A number's parts fall in rank (hundreds, tens or a teen, units), with a multiplier
    (тысяча, миллион) closing a group; a part that cannot continue the number starts the next
    one, so "семьсот двадцать четыре шестьсот" is 724 and 600. An ordinal ends its number.
    Digit strings stay as written, leading zeros and all, unless a multiplier follows (7 млн)."""
    out: list[str] = []
    state: list | None = None          # [total of closed groups, open group, highest rank allowed next, last multiplier]

    def close() -> None:
        nonlocal state
        if state is not None:
            out.append(str(state[0] + state[1]))
        state = None

    for index, word in enumerate(words):
        if is_digits(word):
            close()
            following = NUMBER_WORDS.get(words[index + 1]) if index + 1 < len(words) else None
            if following and following[1] == "mult" and not word.startswith("0"):
                state = [0, int(word), -1, math.inf]
            else:
                out.append(word)
            continue
        value, kind, ordinal = NUMBER_WORDS[word]
        if kind == "zero":
            close()
            out.append("0")
        elif kind == "mult":
            if state is None or value >= state[3]:
                close()
                state = [0, 0, 3, math.inf]
            state = [state[0] + (state[1] or 1) * value, 0, 3, value]
        else:
            if state is None or RANK[kind] > state[2]:
                close()
                state = [0, 0, 3, math.inf]
            state = [state[0], state[1] + value, NEXT[kind], state[3]]
        if ordinal:
            close()
    close()
    return out


def prepare(text: str) -> str:
    """Spellings of the variant with digits that say nothing more: 20°C is 20°, a case ending
    after a number (2004-й, 33-я, 20%-ной) is dropped, 5:00 is 5, and $600 or €20 is 600 $ or 20 €."""
    text = unicodedata.normalize("NFC", text)
    text = re.sub(r"°\s?[CСcс](?!\w)", "°", text)
    text = re.sub(r"(?<=[\d%])-[а-яёА-ЯЁ]{1,4}(?!\w)", "", text)
    text = re.sub(r"(?<=\d):00(?!\d)", "", text)
    return re.sub(r"([$€₽])\s?(\d+(?:[   ]\d{3})*)", r"\2 \1", text)


def family_of(word: str) -> str | None:
    """What a word, sign or abbreviation measures or counts, if it is one of the few this rule reads."""
    if word in SYMBOLS:
        return SYMBOLS[word]
    if word in UNIT_FORMS:
        return UNIT_FORMS[word]
    if word == "евро":
        return "€"
    for prefix, sign in SIGN_PREFIXES:
        if word.startswith(prefix):
            return sign
    return None


def parse(text: str) -> tuple[str, list[tuple[str, int, int]], list[tuple[str, int, int]]]:
    """(the prepared text, its tokens as (lower-case word, start, end), its units as (key, first token, last token))."""
    text = prepare(text)
    tokens = [(m.group().lower().replace("ё", "е"), m.start(), m.end()) for m in TOKEN.finditer(text)]
    numeric = [is_digits(word) or word in NUMBER_WORDS for word, _, _ in tokens]
    units, i = [], 0
    while i < len(tokens):
        j = i
        if numeric[i]:
            while j + 1 < len(tokens) and numeric[j + 1]:
                j += 1
            units.append(("#" + "".join(numbers_of([word for word, _, _ in tokens[i: j + 1]])), i, j))
        else:
            units.append((tokens[i][0], i, i))
        i = j + 1
    return text, tokens, units


def keys(text: str) -> list[str]:
    """The words and numbers a text says, one per unit."""
    return [key for key, _, _ in parse(text)[2]]


def match(plain_key: str, e2e_key: str) -> bool:
    """The same word or number, or a sign or abbreviation (written only by the variant with
    punctuation) and a word it stands for."""
    if plain_key == e2e_key:
        return True
    return e2e_key in SYMBOLS and family_of(plain_key) == SYMBOLS[e2e_key]


def cased(word: str, model: str, sentence_start: bool) -> str:
    """`word` written in the case of `model`, the other variant's token at the same place."""
    if model[0].isdigit() or model.lower() in SYMBOLS:
        return word[:1].upper() + word[1:] if sentence_start else word
    if len(model) > 1 and model.isupper():
        return word.upper()
    return word[:1].upper() + word[1:] if model[0].isupper() else word


def written_number(text: str, tokens: list[tuple[str, int, int]], first: int, last: int) -> str:
    """A number as the variant with punctuation wrote it, from its first token to its last:
    between them only marks Ultra's vocabulary can write, a long dash as "-", spaces of any
    width as one."""
    out = [text[tokens[first][1]: tokens[first][2]]]
    for k in range(first + 1, last + 1):
        gap = text[tokens[k - 1][2]: tokens[k][1]].replace("—", "-").replace("–", "-")
        gap = re.sub(r" +", " ", "".join(c if c in KEEP + "-" else " " for c in gap))
        out.append((gap or " ") + text[tokens[k][1]: tokens[k][2]])
    return "".join(out)


def align(plain_keys: list[str], source_keys: list[str]) -> tuple[list[tuple[int | None, int | None]], int]:
    """A cheapest edit path from RNNT's units to the other text's, with `match` as equality, and
    its cost. The path holds (i, j) for a unit of each (the same unit, or one put for the other),
    (i, None) for a unit only RNNT said and (None, j) for one only the other text said; among
    equally cheap paths it pairs units."""
    n, m = len(plain_keys), len(source_keys)
    cost = [[i + j if not i or not j else 0 for j in range(m + 1)] for i in range(n + 1)]
    for i in range(1, n + 1):
        for j in range(1, m + 1):
            cost[i][j] = min(cost[i - 1][j - 1] + (not match(plain_keys[i - 1], source_keys[j - 1])),
                             cost[i - 1][j] + 1, cost[i][j - 1] + 1)
    path, i, j = [], n, m
    while i or j:
        if i and j and cost[i][j] == cost[i - 1][j - 1] + (not match(plain_keys[i - 1], source_keys[j - 1])):
            path.append((i - 1, j - 1))
            i, j = i - 1, j - 1
        elif i and cost[i][j] == cost[i - 1][j] + 1:
            path.append((i - 1, None))
            i -= 1
        else:
            path.append((None, j - 1))
            j -= 1
    return path[::-1], cost[n][m]


def stronger(first: str, second: str) -> str:
    """Of two runs of marks that now fall in one gap, the one that ends more: a sentence end, a colon, a comma."""
    def rank(marks: str) -> int:
        return 3 if any(c in SENTENCE_END for c in marks) else 2 if ":" in marks else 1 if marks else 0
    return second if rank(second) > rank(first) else first


def transfer(plain: str, source: str, max_diff: float = 0.0) -> tuple[str | None, str | None]:
    """RNNT's words (`plain`) written in the form of `source`, a text with punctuation, capitals and
    digits (GigaAM's e2e variant, or Ultra): (label, None), or (None, the reason).

    The two are aligned unit by unit (`align`), and the source may differ in up to `max_diff` of
    RNNT's units (0: every unit must match). A pair of matching units is written as the source
    wrote it (a number in digits as it wrote it, a word in RNNT's spelling in the source's case,
    with the source's marks after it). A pair that differs keeps RNNT's word, in the source's
    case, with the source's marks after it. A unit only RNNT said is written in lower case in
    its place. A unit only the source said is left out, and its marks join the gap before it
    (the stronger of the two runs of marks wins). The source's last marks end the label, even
    when RNNT said a word after the source's last. A capital the source wrote because a sentence
    started there goes with the sentence start: where the label starts a sentence the source did
    not, the word is capitalized, and the other way round it is not."""
    if not plain.strip():
        return None, "empty"
    p_text, p_tokens, p_units = parse(plain)
    s_text, s_tokens, s_units = parse(source)
    path, cost = align([key for key, _, _ in p_units], [key for key, _, _ in s_units])
    if cost > max_diff * len(p_units) + 1e-9:
        return None, "words differ"
    marks_after, hyphen_after = [], []
    for n, (_, _, s1) in enumerate(s_units):
        gap = s_text[s_tokens[s1][2]: s_tokens[s1 + 1][1] if s1 + 1 < len(s_tokens) else len(s_text)]
        marks_after.append("".join(TRANSLATE.get(c, c) for c in gap if c in KEEP or c in TRANSLATE))
        hyphen_after.append(gap == "-")
    starts = [True] + [any(c in SENTENCE_END for c in marks) for marks in marks_after[:-1]]

    entries, holder = [], None       # holder: the entry with the source's last marks
    for step, (i, j) in enumerate(path):
        if i is None:
            if entries:
                entries[-1]["marks"] = stronger(entries[-1]["marks"], marks_after[j])
                holder = len(entries) - 1 if j == len(s_units) - 1 else holder
            continue
        key, p0, p1 = p_units[i]
        words = [p_text[start:end] for _, start, end in p_tokens[p0: p1 + 1]]
        if j is None:
            entries.append({"words": words, "model": None, "start": False, "marks": "", "hyphen": False})
            continue
        _, s0, s1 = s_units[j]
        entry = {"words": words, "model": s_text[s_tokens[s0][1]: s_tokens[s0][2]], "start": starts[j],
                 "marks": marks_after[j], "hyphen": hyphen_after[j] and path[step + 1: step + 2] == [(i + 1, j + 1)]}
        if match(key, s_units[j][0]) and key.startswith("#") and any(is_digits(w) for w, _, _ in s_tokens[s0: s1 + 1]):
            entry["number"] = written_number(s_text, s_tokens, s0, s1)
        entries.append(entry)
        holder = len(entries) - 1 if j == len(s_units) - 1 else holder
    if holder is not None and holder != len(entries) - 1:
        entries[-1]["marks"], entries[holder]["marks"] = entries[holder]["marks"], ""

    pieces = []
    sentence_start = not (s_tokens and s_text[s_tokens[0][1]].islower())
    for n, entry in enumerate(entries):
        words = list(entry["words"])
        if "number" in entry:
            words = [entry["number"]]
        elif entry["model"] is None:
            words[0] = words[0][:1].upper() + words[0][1:] if sentence_start else words[0]
        elif entry["start"] == sentence_start or not entry["model"][0].isalpha() or entry["model"].lower() in SYMBOLS:
            words[0] = cased(words[0], entry["model"], sentence_start)
        elif len(entry["model"]) > 1 and entry["model"].isupper():
            words[0] = words[0].upper()
        else:
            words[0] = words[0][:1].upper() + words[0][1:] if sentence_start else words[0]
        pieces.append(" ".join(words))
        if n == len(entries) - 1:
            pieces.append(entry["marks"])
        else:
            pieces.append("-" if entry["hyphen"] else entry["marks"] + " ")
        sentence_start = any(c in SENTENCE_END for c in entry["marks"])
    label = "".join(pieces).replace("ё", "е").replace("Ё", "Е")
    if keys(label) != keys(plain):
        return None, "merge changed the words"     # cannot happen; kept as a guard on the label
    return label, None


def merge(plain: str, e2e: str) -> tuple[str | None, str | None]:
    """(label, None) when the two variants say the same words, else (None, the reason)."""
    return transfer(plain, e2e, 0.0)


def check_wer(plain: str, check: str) -> float:
    """Units of `check` against RNNT's (`plain`): edit distance with `match` as equality, over RNNT's units."""
    reference = keys(plain)
    return align(reference, keys(check))[1] / max(1, len(reference))


def usable(source: str | None) -> bool:
    """Whether a text has punctuation to give: at least one mark."""
    return bool(source) and any(c in KEEP or c in TRANSLATE for c in source)


def label(plain: str, e2e: str, check: str, max_wer: float = 0.05,
          ultra: str | None = None) -> tuple[str | None, str | None, str | None]:
    """(label, form, None) for a kept clip; (None, None, reason) otherwise. `check` is the check
    model's text: e2e's own for --check e2e, Whisper's for --check whisper. The label is RNNT's
    words in e2e's written form (`transfer`), or, where e2e has no punctuation or differs from
    RNNT by more than `max_wer`, in Ultra's; form "written" when e2e's units all match RNNT's,
    "aligned" when e2e's form was carried over an alignment, "ultra" for Ultra's. A clip
    neither gives a written form is dropped ("no written form")."""
    if not plain.strip():
        return None, None, "empty"
    if check_wer(plain, check) > max_wer + 1e-9:
        return None, None, "check differs"
    for source, form in ((e2e, "e2e"), (ultra, "ultra")):
        if usable(source):
            text, _ = transfer(plain, source, max_wer)
            if text is not None:
                if form == "e2e":
                    form = "written" if check_wer(plain, e2e) == 0 else "aligned"
                return text, form, None
    return None, None, "no written form"


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--dir", type=Path, required=True, help="the folder label_ru.py wrote")
    parser.add_argument("--check", choices=["e2e", "whisper"], default="e2e",
                        help="what decides that RNNT's words are right: GigaAM's e2e variant, or Whisper turbo")
    parser.add_argument("--max-diff", type=float, default=0.05,
                        help="--check e2e: e2e's units may differ by this share of RNNT's (0: exact)")
    parser.add_argument("--max-wer", type=float, default=0.05, help="--check whisper: its units may differ by this share")
    args = parser.parse_args()
    rows = [json.loads(line) for line in (args.dir / "labels.jsonl").read_text().splitlines() if line.strip()]
    checks = teachers.read_rows(args.dir / "check.jsonl", repair=False) if args.check == "whisper" else {}
    ultras = {key: item.get("text") for key, item in teachers.read_rows(args.dir / "ultra.jsonl", repair=False).items()
              if not item.get("error")}
    kept, dropped, reasons = [], [], {}
    forms, form_seconds = {"written": 0, "aligned": 0, "ultra": 0}, {"written": 0.0, "aligned": 0.0, "ultra": 0.0}
    digits = digits_kept = 0      # clips whose punctuated variant wrote a digit
    for row in rows:
        check = checks.get(row["id"])
        ultra = ultras.get(row["id"])
        rate = None
        if row.get("plain_error") or row.get("e2e_error") or (check or {}).get("error"):
            text, form, reason = None, None, "error"
        elif args.check == "e2e":
            text, form, reason = label(row["plain"], row["e2e"], row["e2e"], args.max_diff, ultra)
            rate = check_wer(row["plain"], row["e2e"]) if row["plain"].strip() else None
            reason = "words differ" if reason == "check differs" else reason
        elif check is None:
            text, form, reason = None, None, "not checked yet"
        else:
            text, form, reason = label(row["plain"], row["e2e"], check["text"], args.max_wer, ultra)
            rate = check_wer(row["plain"], check["text"]) if row["plain"].strip() else None
        has_digits = any(c.isdigit() for c in row["e2e"])
        digits += has_digits
        if text is None:
            reasons[reason] = reasons.get(reason, 0) + 1
            dropped.append({"id": row["id"], "path": row["path"], "reason": reason, "wer": rate, "plain": row["plain"],
                            "e2e": row["e2e"], "check": (check or {}).get("text"), "ultra": ultra})
            continue
        digits_kept += has_digits and any(c.isdigit() for c in text)
        forms[form] += 1
        form_seconds[form] += row.get("duration") or 0.0
        extra = {"check": "whisper-large-v3-turbo"} if args.check == "whisper" else {}
        extra["diff"] = round(rate, 4)
        kept.append(teachers.training_row(row, text, "ru", "gigaam-v3", form=form, **extra))
    for name, items in (("train.jsonl", kept), ("dropped.jsonl", dropped)):
        (args.dir / name).write_text("".join(json.dumps(item, ensure_ascii=False) + "\n" for item in items))
    summary = {"clips": len(rows), "kept": len(kept), "kept_share": len(kept) / len(rows) if rows else None,
               "check": args.check, "max_diff": args.max_diff if args.check == "e2e" else args.max_wer, "forms": forms,
               "form_hours": {form: seconds / 3600 for form, seconds in form_seconds.items()},
               "ultra_texts": len(ultras),
               "kept_hours": sum(item["duration"] or 0.0 for item in kept) / 3600,
               "all_hours": sum(row.get("duration") or 0.0 for row in rows) / 3600,
               "dropped": reasons, "clips_with_digits": digits, "clips_with_digits_written_kept": digits_kept}
    (args.dir / "merge-summary.json").write_text(json.dumps(summary, indent=1) + "\n")
    print(json.dumps(summary, indent=1))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
