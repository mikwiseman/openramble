"""The rules of the daily teaching. Every function here only looks at what it is given: no files, no sound, no network, no clock."""
import hashlib
import math
import re
import unicodedata
from datetime import date
from difflib import SequenceMatcher

PAUSE = 1200                    # seconds without a take that end a session
TEST_FROM = 1797948000          # 22 Dec 2026, 14:00 UTC: from here
TEST_UNTIL = 1797973200         # 23 Dec 2026, 00:00 Moscow: to here every session is test-only
ONE_IN = 5                      # after that one session in five is test-only
MIN_MINUTES = 30                # new teaching sound that is worth a rented hour
LEAST_LESSONS, MOST_LESSONS = 15, 60        # minutes a training of one person gets
NUMBERS_BYTES = 131072          # one training: 65,536 half floats, see fold.py
STRENGTHS = (1.0, .75, .5)      # tried in this order; the largest that passes all public rules is the one
LEAST_FREE = 5                  # GB on this Mac's disk: with less nothing starts
STEP = .08                      # seconds of one step of the voice check
SECOND = ("other voice", "maybe others")
STRANGER = "?"                  # a voice that is none of the people we know

# --- who may leave the Mac ----------------------------------------------------------------------------------------------


def _day(value, today):
    """A real date, not in the future."""
    try:
        return isinstance(value, str) and date.fromisoformat(value) <= today
    except ValueError:
        return False


def missing(person, today):
    """What this person still needs before their voice may be sent. Empty when nothing is missing."""
    if person.get("owner"):
        return [] if _day(person.get("own_yes"), today) else ["the owner's own yes"]
    need = (("agreement_signed", "a signed agreement"), ("abroad_notice_filed", "the filed notice about sending voices abroad"))
    return [words for key, words in need if not _day(person.get(key), today)]


def may_leave(verdict, person, today):
    """May this take leave the Mac? (yes or no, why not). Only a clear "solo" of a person with every paper; all else stays."""
    if verdict != "solo":
        return False, verdict or "not checked"
    if not person:
        return False, "nobody knows whose voice it is"
    need = missing(person, today)
    return (False, "needs " + " and ".join(need)) if need else (True, "")


def to_send(takes, people, never, today):
    """The takes that go to the teacher: on the teaching list, not taught yet, no text written elsewhere, not on a test list, and allowed to leave."""
    return [k for k, t in takes.items() if t.get("list") == "teach" and k not in never and not t.get("lesson") and not t.get("dropped") and not t.get("elsewhere")
            and may_leave(t.get("verdict"), people.get(t.get("person")), today)[0] and not held(t, people, today)]


def held(take, people, today):
    """Why a part of a recording with several people stays here: everyone heard in the whole recording needs every paper."""
    return why_waits(take.get("heard"), people, today) if take.get("of") else ""


def second_voice(take):
    """Takes with, perhaps, someone else in them. They wait on this Mac, on a path of their own."""
    return take.get("list") == "together" or take.get("verdict") in SECOND


def why_waits(heard, people, today):
    """Why a take with a second voice stays here. `heard` are the codes of everyone in it, None if nobody can say."""
    if not heard or len(set(heard)) < 2 or any(c not in people for c in heard):
        return "it is not known who the second voice is"
    return "; ".join(f"{c} needs " + " and ".join(missing(people[c], today)) for c in sorted(set(heard)) if missing(people[c], today))


# --- the voice check ----------------------------------------------------------------------------------------------------


def verdict(fields):
    """One line of voice_check without its index and length: is this the person alone?"""
    if fields == ["skip"]:
        return "short"
    try:
        whole, steps, low, run, _, loud = (float(x) for x in fields)
    except ValueError:
        return "check failed"
    if not all(map(math.isfinite, (whole, steps, low, run, loud))):
        return "check failed"
    if steps * STEP < 1.5:
        return "little speech"
    if whole < .55:
        return "other voice"
    if run >= 1.2 or low > .08 or loud > .05:
        return "maybe others"
    return "solo"


def answers(output, n):
    """The fields voice_check gave for each of `n` recordings, None where it gave none."""
    got = {}
    for line in output.splitlines():
        f = line.split()
        if len(f) > 2 and f[0].isdigit():
            got[int(f[0])] = f[2:]
    return [got.get(i) for i in range(n)]


def verdicts(output, n):
    return [verdict(f) if f else "not checked" for f in answers(output, n)]


def whose(said):
    """Whose voice is this part? `said` has the answer of the voice check for every voice we know, by code. A code when it is clearly that
    person alone and clearly none of the others, STRANGER when it is far from all of them, "" when it is unclear or too little speech."""
    v = {c: verdict(f) if f else "not checked" for c, f in said.items()}
    solo = [c for c in v if v[c] == "solo"]
    if len(solo) == 1 and all(v[c] == "other voice" for c in v if c != solo[0]):
        return solo[0]
    return STRANGER if v and all(v[c] == "other voice" and float(said[c][0]) < .30 for c in v) else ""


def voiceprint(prints, least=3, seconds=60):
    """The mean voice of someone's takes, [(seconds, numbers)], without those that sound like someone else. None if it is not clear."""
    def unit(v):
        n = math.sqrt(sum(x * x for x in v)) or 1
        return [x / n for x in v]
    takes = [(s, unit(e)) for s, e in prints]
    alike = [[t for t in takes if sum(a * b for a, b in zip(e, t[1])) >= .45] for _, e in takes]
    kept = max(alike, key=len, default=[])
    if len(kept) < max(least, .7 * len(takes)) or sum(s for s, _ in kept) < seconds:
        return None
    return unit([sum(c) for c in zip(*(e for _, e in kept))])


# --- lists --------------------------------------------------------------------------------------------------------------


def sessions(takes):
    """The start of the session of every take. People have sessions of their own."""
    start, last = {}, {}
    for k, t in sorted(takes.items(), key=lambda kt: (kt[1]["date"], str(kt[0]))):
        p = t["person"]
        begin, end = last.get(p, (None, -math.inf))
        start[k] = t["date"] if t["date"] - end > PAUSE else begin
        last[p] = start[k], t["date"] + t["seconds"]
    return start


def chosen_for_test(person, start):
    return int(hashlib.sha256(f"{person}:{int(start)}".encode()).hexdigest()[:12], 16) % ONE_IN == 0


def assign(takes, known):
    """The list of every take: teach, test or left out. A list once given never changes; a session is never divided."""
    start, mates = sessions(takes), {}
    for k, lst in known.items():
        if k in start:
            mates.setdefault((takes[k]["person"], start[k]), set()).add(lst)
    out = {}
    for k, t in takes.items():
        s = start[k]
        if k in known:
            out[k] = known[k]
        elif s < TEST_UNTIL:
            out[k] = "test" if t["date"] >= TEST_FROM else "left out"
        else:
            had = mates.get((t["person"], s), set())
            out[k] = "test" if "test" in had or ("teach" not in had and chosen_for_test(t["person"], s)) else "teach"
    return out


def place(take):
    """The one line of `teach status` a take is counted in."""
    if second_voice(take):
        return "second voice"
    if take.get("verdict") in ("short", "little speech"):
        return "too short"
    if take.get("verdict") != "solo":
        return "not checked"
    if take["list"] != "teach":
        return take["list"]
    return "taught" if take.get("lesson") else "dropped" if take.get("dropped") else "elsewhere" if take.get("elsewhere") else "waiting"


# --- words --------------------------------------------------------------------------------------------------------------

RUSSIAN, ENGLISH = re.compile("[а-яё]"), re.compile("[a-z]")
FILLERS = {"um", "uh", "uhm", "erm", "hmm", "mm", "mhm", "э", "ээ", "эээ", "эм", "мм", "ммм", "хм"}
_MAP = str.maketrans({"ё": "е", "Ё": "Е", "ς": "σ", "’": "'", "‘": "'", "ʼ": "'", "‐": "-", "‑": "-", "…": ".", ";": ",", **dict.fromkeys("«»“”„‟\"‹›()[]{}")})


def words(text):
    return re.findall(r"[^\W_]+(?:'[^\W_]+)*", (text or "").lower().replace("ё", "е").replace("’", "'"))


def language(text):
    t = (text or "").lower()
    ru, en = len(RUSSIAN.findall(t)), len(ENGLISH.findall(t))
    return "?" if not ru + en else "ru" if ru > en else "en"


def side(text):
    """Which teacher and which judge hear a take, by the text Ramble has for it: "en" for Latin letters alone, otherwise "ru".
    Both alphabets, or no text yet, go to "ru": a model that writes Russian also writes English, the other way round it may not."""
    t = (text or "").lower()
    return "en" if ENGLISH.search(t) and not RUSSIAN.search(t) else "ru"


def loops(ws):
    """One to three words said four times in a row."""
    return any(ws[i:i + n] * 3 == ws[i + n:i + 4 * n] for n in (1, 2, 3) for i in range(len(ws) - 4 * n + 1))


def drop_reason(text, seconds):
    """Why a text of the teacher is not believed. Empty when it is."""
    ws = words(text)
    if not ws:
        return "empty"
    if any(c.isalpha() and not RUSSIAN.match(c) and not ENGLISH.match(c) for c in unicodedata.normalize("NFC", text).lower()):
        return "another alphabet"
    if loops(ws):
        return "repeats itself"
    return "too fast" if len(ws) > 6 * seconds else ""


def to_alphabet(text):
    """The text in the characters our model has: no ё, quotes, brackets, long dashes or semicolons. The words stay."""
    t = re.sub(r"[‒-―]|-{2,}|(?<!\S)-(?!\S)", " ", (text or "").translate(_MAP))
    t = re.sub(r"\s+([.,?!:])", r"\1", " ".join(t.split()))
    return re.sub(r"^[.,?!:\s]+", "", re.sub(r"([.,?!:])[.,]+", r"\1", t))


def with_names(plain, listed, names):
    """The text made with the word list, if the list only respelled names in it. Otherwise the text made without the list."""
    a, b, known = words(plain), words(listed), {w for n in names for w in words(n)}
    for op, a0, a1, b0, b1 in SequenceMatcher(None, a, b, autojunk=False).get_opcodes():
        if op != "equal" and (op != "replace" or not set(b[b0:b1]) <= known or abs((a1 - a0) - (b1 - b0)) > 2):
            return plain
    return listed if a else plain


def only_leaves_out(spoken, clean):
    """Is the clean text the spoken one with some words left out, and nothing else changed?"""
    rest = iter(words(spoken))
    return bool(words(clean)) and all(w in rest for w in words(clean))


def terms(items, most=200):
    """Names for the teacher's word list from Ramble's dictionary. No addresses, numbers or prepared answers."""
    out = dict.fromkeys(w.strip() for w in (i.get("written") or "" for i in items)
                        if w.strip() and len(w) <= 40 and len(w.split()) <= 3 and not re.search(r"[@/\n\r\t]|\d{3}", w))
    return list(out)[:most]


# --- pieces of 2 to 20 seconds ------------------------------------------------------------------------------------------


def pauses(db, hop=.01, least=.25):
    """(middle, length) in seconds of the quiet runs in a row of loudness values, one every `hop` seconds."""
    if not len(db):
        return []
    s = sorted(db)
    loud, low = s[int(.95 * (len(s) - 1))], s[int(.02 * (len(s) - 1))]
    quiet = min(max(loud - 30, low + 6), loud - 10)     # sound of one loudness has no pauses
    out, begin = [], None
    for i, x in enumerate(list(db) + [math.inf]):
        if x < quiet and begin is None:
            begin = i
        elif x >= quiet and begin is not None:
            if (i - begin) * hop >= least:
                out.append(((begin + i) / 2 * hop, (i - begin) * hop))
            begin = None
    return out


def cuts(total, ps, least=2, most=20):
    """(start, end) of the pieces of one take, cut only in pauses, in the longest one in reach. Speech with no pause is left out."""
    out, s = [], 0
    while total - s > most:
        reach = [(round(n, 2), c) for c, n in ps if s + least <= c <= s + most]
        if reach:
            out.append((s, max(reach)[1]))
            s = out[-1][1]
        else:
            s = min((c for c, _ in ps if c > s + most), default=total)
    return out + [(s, total)] if total - s >= min(least, total) and total > s else out


def pieces(total, db):
    """The pieces of one take, cut in pauses of a quarter of a second, or in shorter ones where that saves more speech."""
    return max((cuts(total, pauses(db, least=n)) for n in (.25, .15)), key=lambda plan: round(sum(b - a for a, b in plan), 1))


def halves(a, b, ps, least=2):
    """A part cut in two in its longest pause. Nothing when it has no pause or a half would be too short."""
    inside = [(round(n, 2), c) for c, n in ps if a + least <= c <= b - least]
    return [(a, max(inside)[1]), (max(inside)[1], b)] if inside else []


# --- teachers and judges -----------------------------------------------------------------------------------------------


SMALL = {"gigaam": ("ru", "en"), "cohere": ("en",)}     # the small teachers server/small.py knows, and the languages they may teach


def stem(name):
    """Which family a teacher is of. Files of texts from elsewhere are named by it."""
    return next((s for s in SMALL if name.lower().split("/")[-1].startswith(s)), "nemotron")


def teacher(lang, settings):
    """Who writes the lessons of a language, and where: {"name", "place": "server" or "mac", "run", "small"}. The large one on the server,
    unless config.json names another for this language under "teachers"."""
    s = settings.get("server") or {}
    server, small = s.get("teacher") or "", (s.get("small") or {}).get("weights") or {}
    t = {"name": server, "place": "server", **(settings.get("teachers") or {}).get(lang, {})}
    if t["place"] not in ("server", "mac"):
        raise ValueError(f"the place of the {lang} teacher must be server or mac")
    if t["place"] == "mac" and not (t["name"] and t.get("run")):
        raise ValueError(f"the {lang} teacher on this Mac needs a name and a program to run")
    if t["place"] == "server" and t["name"] != server:
        if t["name"] not in small:
            raise ValueError(f"the server has no teacher of the name given for {lang}")
        if lang not in SMALL.get(stem(t["name"]), ()):
            raise ValueError(f"{t['name']} cannot teach {lang}")
        t["small"] = True
    return t


def one_run(settings):
    """One run a day starts either the large teacher or the small ones. Raises when the two languages want both."""
    if len({t.get("small", False) for t in (teacher(lang, settings) for lang in ("ru", "en")) if t["place"] == "server"}) > 1:
        raise ValueError("one run starts the large teacher or the small ones, so on the server both languages need the same kind")


def same(a, b):
    """One model under two spellings of its name. Two versions of a small teacher, or its family's name alone, count as one too: such a judge is not independent."""
    a, b = (re.sub(r"[^a-z0-9.]+", "", x.lower().split("/")[-1]) for x in (a, b))
    return a == b or any(a.startswith(f) and b.startswith(f) for f in SMALL)


def barred(name):
    """Apple's models neither teach nor judge. Its developer licence (section 3.2, read on 23 December 2026) forbids using what an Apple model writes "to train,
    fine-tune, or improve another artificial intelligence model", and choosing versions by such texts may well be improving."""
    return name.lower().lstrip().startswith("apple")


def judge(lang, settings):
    """The independent model for the test-only takes of a language, always on this Mac: {"name", "run"}. None if config.json has none under
    "judges". It may never be the teacher of that language: of several judges the first that is not the teacher is taken."""
    js = (settings.get("judges") or {}).get(lang) or []
    js = js if isinstance(js, list) else [js]
    if not all(j.get("name") and j.get("run") for j in js):
        raise ValueError(f"the {lang} judge needs a name and a program to run")
    if any(barred(j["name"]) for j in js):
        raise ValueError(f"the {lang} judge is a model of Apple's, whose terms speak against it")
    free = [j for j in js if not same(j["name"], teacher(lang, settings)["name"])]
    if js and not free:
        raise ValueError(f"the {lang} judge is also the {lang} teacher")
    return free[0] if js else None


# --- money and scores ---------------------------------------------------------------------------------------------------


def may_spend(ledger, today, worst, limits, fixed=0.0):
    """Why a run that costs at most `worst` dollars may not start. Empty when it may. `fixed` is what is paid in a month anyway."""
    if not (isinstance(worst, (int, float)) and worst > 0):
        return "no price is known, so nothing is started"
    if worst > limits["run"]:
        return f"a run could cost ${worst:.2f}, over the limit of ${limits['run']:.2f} a run"
    if any(r["day"] == today.isoformat() and r["minutes"] > 0 for r in ledger):
        return "one run a day: today's is done"
    spent = month(ledger, today) + fixed
    if spent + worst > limits["month"]:
        return f"${spent:.2f} of ${limits['month']:.2f} is spent this month, a run could go over"
    return ""


def month(ledger, today):
    return sum(r["cost"] for r in ledger if r["day"][:7] == today.isoformat()[:7])


def wrong(text, reference):
    """(wrong, missing and extra words; words of the reference). Marks and capitals do not count, nor do um and uh."""
    a, b = ([w for w in words(t) if w not in FILLERS] for t in (text, reference))
    row = list(range(len(b) + 1))
    for i, x in enumerate(a, 1):
        last, row[0] = row[0], i
        for j, y in enumerate(b, 1):
            last, row[j] = row[j], min(row[j] + 1, row[j - 1] + 1, last + (x != y))
    return row[-1], len(b)


def score_line(teacher, other, other_name):
    """Words of 100 that differ. The other text has mistakes of its own, so this compares models and does not count mistakes. A pupil is
    never scored against its own teacher alone: without an independent text there is no number at all. A teacher on the server never hears
    a test-only take, so the independent text may stand alone."""
    if other is None or not other_name:
        return "not scored (no independent text yet)"
    return (f"{teacher:.1f} of 100 words differ from the teacher's text, " if teacher is not None else "") + f"{other:.1f} of 100 words differ from {other_name}"
