"""How often would a rule end a take too early, and how long would it wait at the end?

    python pauses.py TAKES.jsonl...

TAKES is what `listen` wrote, with a "turn" at each pause if `turn.py` ran too.
Prints counts and seconds only, never a word. Every take in it ended because
its speaker ended it, so every pause with words after it was no ending.
"""
import json
import random
import re
import sys

LOUD = 0.02      # today's rule on the Mac: a sample this loud is a sound
RATE = 10        # peaks a second

# Words nobody ends on. Only a check of the words before a pause; the lists are
# short on purpose, one for each language that was tried.
HANGING = set("""
a an the and or but so because if when while that which who whose what where how than then as like of to in on at for
from with without by about into over under between through during before after is are was were be been am do does did
have has had will would can could should may might must my your his her its our their this these those i we you he she
they it's i'm we're you're they're there's not no very just also um uh erm hmm well maybe actually basically
и а но или что чтобы если когда пока который которая которое которые как так где куда чем потому поэтому то есть в во
на с со к ко по о об от до из за для без при под над между через у же ли бы не ни мой моя моё мои твой наш наша ваш его
её их этот эта это эти тот та те мы я ты он она они вы ну э эм вот типа короче значит например может просто ещё также
""".split())


def words_done(text):
    text = text.strip()
    if not text or text[-1] not in ".!?…":
        return False
    last = re.findall(r"[\w'’]+", text.lower())
    return bool(last) and last[-1].replace("’", "'") not in HANGING and not text.endswith(("...", "…"))


def quiet_runs(peaks):
    """Today's rule: seconds at which two quiet seconds after a sound are full."""
    heard, run, ends = False, 0, []
    for i, peak in enumerate(peaks):
        if peak >= LOUD:
            heard, run = True, 0
        elif heard:
            run += 1
            if run == 2 * RATE:
                ends.append((i + 1) / RATE)
    return ends


def share(part, whole):
    return f"{100 * part / whole:5.1f}%" if whole else "    -"


def interval(flags, rounds=1000):
    """95% of resamplings of the takes."""
    if not flags:
        return ""
    pick = random.Random(7)
    seen = sorted(sum(pick.choices(flags, k=len(flags))) / len(flags) for _ in range(rounds))
    return f"({100 * seen[int(rounds * .025)]:.1f} to {100 * seen[int(rounds * .975)]:.1f})"


def main():
    takes = [json.loads(line) for path in sys.argv[1:] for line in open(path)]
    takes = [t for t in takes if t["pauses"]]
    has_turn = all("turn" in p for t in takes for p in t["pauses"])
    has_words = any(p["text"] for t in takes for p in t["pauses"])
    hours = sum(t["seconds"] for t in takes) / 3600
    inner = [p for t in takes for p in t["pauses"] if not p["last"]]
    print(f"{len(takes)} takes with speech, {hours:.2f} hours, {len(inner)} silences of a second or more inside them")
    for limit in (1, 1.5, 2, 3, 4, 5, 6, 8, 10):
        some = sum(any(not p["last"] and p["end"] - p["start"] >= limit for p in t["pauses"]) for t in takes)
        many = sum(p["end"] - p["start"] >= limit for p in inner)
        print(f"  {limit:>4} s or longer: {many:4d} silences, in {some:3d} takes ({share(some, len(takes)).strip()})")

    last = [p for t in takes for p in t["pauses"] if p["last"]]
    long = [p for p in inner if p["end"] - p["start"] >= 2]
    if has_turn:
        print(f"Smart Turn calls it finished: {share(sum(p['turn'] >= .5 for p in last), len(last))} of real ends, "
              f"{share(sum(p['turn'] >= .5 for p in inner), len(inner))} of pauses of 1 s, "
              f"{share(sum(p['turn'] >= .5 for p in long), len(long))} of pauses of 2 s")
    if has_words:
        print(f"The words look finished:      {share(sum(words_done(p['text']) for p in last), len(last))} of real ends, "
              f"{share(sum(words_done(p['text']) for p in inner), len(inner))} of pauses of 1 s, "
              f"{share(sum(words_done(p['text']) for p in long), len(long))} of pauses of 2 s")

    rules = {f"speech head, {t:g} s": (lambda p, t=t: t) for t in (1.5, 2, 3, 4, 5, 6, 8)}
    for a, b in ((1.5, 4), (2, 4), (2, 6), (2, 8), (3, 6), (3, 8), (4, 8)):
        if has_turn:
            rules[f"Smart Turn, {a:g} or {b:g} s"] = lambda p, a=a, b=b: a if p["turn"] >= .5 else b
        if has_words:
            rules[f"words, {a:g} or {b:g} s"] = lambda p, a=a, b=b: a if words_done(p["text"]) else b
        if has_turn and has_words:
            rules[f"both, {a:g} or {b:g} s"] = lambda p, a=a, b=b: a if p["turn"] >= .5 and words_done(p["text"]) else b

    print(f"\n{'rule':<26}{'takes cut':>10}{'95%':>18}{'cuts an hour':>14}{'wait at the end: mean':>23}{'9 of 10 within':>16}")
    ends = [[e for e in quiet_runs(t["peaks"]) if e < t["pauses"][-1]["start"]] for t in takes]
    never = sum(max(t["peaks"][int(p["start"] * RATE) + 3:] or [0]) >= LOUD
                for t in takes for p in t["pauses"] if p["last"] and p["end"] - p["start"] >= .5)
    tails = sum(p["end"] - p["start"] >= .5 for p in last)
    cut = [bool(e) for e in ends]
    print(f"{'today: loudness, 2 s':<26}{share(sum(cut), len(cut)):>10}{interval(cut):>18}{sum(map(len, ends)) / hours:>14.1f}"
          f"{'2.0 or never':>23}{'':>16}   room alone is a sound in {never} of {tails}")
    for name, wait in rules.items():
        cuts = [sum(not p["last"] and p["end"] - p["start"] >= wait(p) for p in t["pauses"]) for t in takes]
        waits = sorted(wait(p) for p in last)
        flags = [c > 0 for c in cuts]
        print(f"{name:<26}{share(sum(flags), len(flags)):>10}{interval(flags):>18}{sum(cuts) / hours:>14.1f}"
              f"{sum(waits) / len(waits):>23.1f}{waits[int(.9 * (len(waits) - 1))]:>16.1f}")


if __name__ == "__main__":
    main()
