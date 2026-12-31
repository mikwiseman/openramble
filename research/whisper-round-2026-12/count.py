#!/usr/bin/env python3
"""Counts what every app wrote, by RULE.md. Once.

    python3 -B count.py --differences ROUND    what differs, without the apps' names, for the judge
    python3 -B count.py ROUND                  the result: ROUND/result.txt and ROUND/counts.tsv

Neither says anything before every app has read everybody. Needs numpy.
"""
import collections
import functools
import itertools
import json
import random
import sys
from pathlib import Path

import numpy as np

import prepare
from serve import AGAIN, APPS, again, rows_of
from words import GROUP, mistakes, pieces, read_accepted, words

RAMBLE, UNTAUGHT = "ramble", "ramble-new"       # the rows of the reader: the first decides, the second stands beside it
NAMES = {RAMBLE: "Ramble", UNTAUGHT: "Ramble, nothing taught, no camera", **{app: name for app, (name, _) in APPS.items()}}
DECIDE = ("softer", "as loud")                  # the rooms that decide, together
DRAWS, OUTSIDE = 10_000, 100                    # so many draws over people, and so many left out at each end
PEOPLE = 16                                     # fewer give a direction and no sentence
STEPS = {1: "Whispering beside people who talk: at most a third of the mistakes of the best other dictation app we tried.",
         2: "Whispering beside people who talk: at most half the mistakes of the best other dictation app we tried.",
         3: "Whispering beside people who talk: fewer mistakes than every other dictation app we tried."}


# ---- What was written

def load(folder: Path) -> tuple:
    """The takes that count, the text of every row for each of them, and what has to be told about the apps."""
    made = json.loads((folder / "takes.json").read_text(encoding="utf-8"))
    for name, was in (("RULE.md", made["rule"]), ("accepted.txt", made["accepted"])):
        if prepare.checksum(name) != was:
            sys.exit(f"{name} was changed after the sounds were made. No result.")
    if not made["rehearsal"]:
        prepare.fixed_rule()
    takes = [take for take in made["takes"] if take["kind"] != "practice"]
    known, texts, notes, lacking = {take["take"] for take in takes}, {}, [], []
    for app in APPS:
        rows = rows_of(folder, app)
        out = next((row["why"] for row in rows if row["status"] == "out"), None)
        if out:
            notes.append(f"{NAMES[app]} was left out: {out}. It heard nothing.")
            continue
        heard = {row["take"]: row for row in rows if row["status"] in ("ok", "empty")}
        lacking += [f"{NAMES[app]}: {len(known - set(heard))} takes not heard yet"] * bool(known - set(heard))
        texts[app] = {take: row["text"] for take, row in heard.items()}
        used = sorted({f"{row['version']} ({row['setup']})" for row in heard.values()})
        lacking += [f"{NAMES[app]}: {again(rows)} times something was played once more, and the rule allows {AGAIN}"] * (again(rows) > AGAIN)
        faults = collections.Counter(row["why"] for row in heard.values() if row["why"])
        notes.append(f"{NAMES[app]} {', '.join(used)}. Played once more: {again(rows)}." + "".join(f" Kept all the same, {many} takes: {why}." for why, many in faults.items()))
    read = rows_of(folder, "ramble")
    # The same version can be built from another commit, so all three have to be one.
    builds = sorted({(row["version"], row["build"], row["commit"]) for row in read})
    named = [f"{version} ({build}) of {commit[:12]}" for version, build, commit in builds]
    if len(builds) > 1:
        lacking.append(f"Ramble was read with more than one build: {', '.join(named)}")
    elif builds and not made["rehearsal"] and builds[0][::2] != (made["version"], made["commit"]):
        lacking.append(f"RULE.md names Ramble {made['version']} of {made['commit'][:12]}, and it was read with {named[0]}")
    notes.append(f"Ramble {', '.join(named)}.")
    for name in (RAMBLE, UNTAUGHT):
        mine = [row for row in read if row["row"] == name and row["take"] in known]
        texts[name] = {row["take"]: row["text"] for row in mine}
        lacking += [f"{NAMES[name]}: {len(known - set(texts[name]))} takes not read yet"] * bool(known - set(texts[name]))
        lacking += [f"{NAMES[name]}: some takes were read twice"] * (len(mine) > len(texts[name]))
        notes.append(f"{NAMES[name]}: {sum(bool(row['waited']) for row in mine)} texts wait for a click and count as not written.")
    if lacking or len(texts) < 4:
        sys.exit("NOTHING IS OPENED YET:\n" + "\n".join(lacking or ["fewer than two other apps are left, so there is no sentence"]))
    return made, takes, texts, notes


def forms_of(folder: Path, takes: list) -> dict:
    """What is right, by the words of the sentence: the list of the kit and what the judge added to it."""
    forms, more = read_accepted(prepare.HERE / "accepted.txt"), folder / "accepted-more.txt"
    if more.exists():
        read = {tuple(words(take["said"])) for take in takes}
        for key, line in read_accepted(more).items():
            if key not in read:
                sys.exit(f"accepted-more.txt has a sentence that nobody read, so it would change nothing: {line}")
            old = forms.get(key, " ".join(key))
            for choice in itertools.product(*pieces(old)):
                if mistakes(line, " ".join(itertools.chain(*choice)))[0]:
                    sys.exit(f"accepted-more.txt may only add. This was right before and isn't any more: {' '.join(itertools.chain(*choice))}")
            forms[key] = line
    return forms


def form_of(take: dict, forms: dict) -> str:
    return forms.get(tuple(words(take["said"])), take["said"])


# ---- By the rule

@functools.lru_cache(None)
def draws(people: int) -> np.ndarray:
    """For each draw, how often each person is in it: as many as there are people, drawn with putting back."""
    return np.random.default_rng(1).multinomial(people, [1 / people] * people, DRAWS).astype(float)


def ends(values: np.ndarray) -> tuple:
    """98 of 100 draws lie between these two."""
    row = np.sort(values)
    return float(row[OUTSIDE]), float(row[-OUTSIDE - 1])


def times(ours, others):
    """How many times as many mistakes. Without any of ours it is without end, and without any at all it is level."""
    with np.errstate(divide="ignore", invalid="ignore"):
        return np.where(ours > 0, others / ours, np.where(others > 0, np.inf, 1.0))


def proof(ours: np.ndarray, others: np.ndarray) -> tuple:
    """`ours` are the wrong words of each person, `others` those of each app (a row) and person.
    How many times as many the best other app has, and the range. In each draw the best one is chosen anew."""
    many = draws(len(ours))
    return (float(times(ours.sum(), others.sum(axis=1).min())), *ends(times(many @ ours, (many @ others.T).min(axis=1))))


def step(low: float) -> int:
    return 1 if low >= 3 else 2 if low >= 2 else 3 if low > 1 else 4


# ---- The result

def report(folder: Path) -> tuple:
    made, takes, texts, notes = load(folder)
    if not (folder / "accepted-more.txt").exists():
        sys.exit("First the judge: `count.py --differences`, and what they accept goes to accepted-more.txt, an empty file if it is nothing.")
    forms = forms_of(folder, takes)
    people = [one["person"] for one in made["people"] if not one["why"]]
    rows = [RAMBLE, UNTAUGHT, *(app for app in APPS if app in texts)]
    apps = rows[2:]
    said = {take["take"]: len(words(take["said"])) for take in takes}
    # Whoever writes nothing has missed every word, also where a shorter form is right.
    every = {(row, take["take"]): mistakes(form_of(take, forms), text)[0] if words(text := texts[row][take["take"]]) else said[take["take"]] for row in rows for take in takes}
    # Whoever writes a whole story has missed the sentence, not more.
    count = {(row, take): min(wrong, said[take]) for (row, take), wrong in every.items()}
    whispers = [take for take in takes if take["kind"] == "whisper"]
    deciding = [take for take in whispers if take["room"] in DECIDE]
    out = ["A REHEARSAL. Nothing here is a result.", ""] if made["rehearsal"] else []

    def each(chosen: list, value) -> np.ndarray:
        """The sum over the chosen takes of each person."""
        return np.array([sum(value(take["take"]) for take in chosen if take["person"] == person) for person in people], float)

    def wrong(row: str, chosen: list, counted: dict = count) -> np.ndarray:
        return each(chosen, lambda take: counted[row, take])

    def table(title: str, chosen: list) -> str:
        """How the rows did on these takes. Gives the best other app."""
        spoken = each(chosen, said.get)
        out.append(f"{title}: {len(chosen)} sentences of {int((spoken > 0).sum())} people, {int(spoken.sum())} words")
        if not chosen:
            return ""
        # Whoever said nothing in this room can't be drawn for it.
        there = spoken > 0
        many = draws(int(there.sum()))
        for row in rows:
            mine = wrong(row, chosen)
            low, high = ends(100 * (many @ mine[there]) / (many @ spoken[there]))
            out.append(f"  {NAMES[row]:34} {100 * mine.sum() / spoken.sum():5.1f} wrong of 100 ({low:.1f} to {high:.1f})")
        return min(apps, key=lambda app: wrong(app, chosen).sum())

    def against(row: str, chosen: list, counted: dict = count) -> tuple:
        there = each(chosen, said.get) > 0
        ratio, low, high = proof(wrong(row, chosen, counted)[there], np.array([wrong(app, chosen, counted)[there] for app in apps]))
        return low, "{} times as many ({} to {})".format(*(f"{one:.2f}" if one < np.inf else "endless" for one in (ratio, low, high)))

    best = table("SOFTER AND AS LOUD TOGETHER, THIS DECIDES", deciding)
    if not best:
        sys.exit("No sentence lies in the two rooms that decide.")
    low, figure = against(RAMBLE, deciding)
    reached = step(low)
    out += [f"{len(apps)} other apps were tried. The best other app is {NAMES[best]}. Beside Ramble it has {figure}.", ""]
    if len(people) < PEOPLE:
        out += [f"{len(people)} people: a direction and no sentence. The rule asks for {PEOPLE}."]
    elif made["rehearsal"]:
        out += [f"Step {reached} would be proven." if reached < 4 else "Nothing would be proven."]
    else:
        out += [f"STEP {reached}: “{STEPS[reached]}”" if reached < 4 else "STEP 4: no sentence. The numbers are published all the same."]
    out += ["", "BESIDE IT", f"Ramble with nothing taught and no camera: {against(UNTAUGHT, deciding)[1]}."]
    ours, theirs = wrong(RAMBLE, deciding), wrong(best, deciding)
    out += [f"With Ramble {(ours < theirs).sum()} people had fewer mistakes than with {NAMES[best]}, {(ours == theirs).sum()} as many, {(ours > theirs).sum()} more."]
    out += [f"With every added word counted: {against(RAMBLE, deciding, every)[1]}."]
    fine, wide = [take for take in deciding if not take["trouble"]], [take for take in whispers if take["room"] != "quiet"]
    out += [f"Without the {len(deciding) - len(fine)} sentences that the recorder found wrong: {against(RAMBLE, fine)[1]}." if fine else "The recorder found something wrong with every sentence."]
    out += [f"With the {len(wide) - len(deciding)} sentences outside both rooms: {against(RAMBLE, wide)[1]}.", ""]
    for title, chosen in [(room.capitalize(), [take for take in whispers if take["room"] == room]) for room in ("quiet", "softer", "as loud", "outside")]:
        beside = table(title, chosen)
        if beside:
            out.append(f"  The best other app is {NAMES[beside]}. Beside Ramble it has {against(RAMBLE, chosen)[1]}.")
        out.append("")
    silent = [take["take"] for take in takes if take["kind"] == "silent"]
    out.append(f"The person said nothing, {len(silent)} half minutes")
    out += [f"  {NAMES[row]:34} {sum(every[row, take] for take in silent):4} words, in {sum(every[row, take] > 0 for take in silent)} of them" for row in rows]
    out += ["", *notes, *(f"Person {one['person']} isn't counted: {one['why']}." for one in made["people"] if one["why"]),
            f"First file: {made['first'][:10]}. The rule's last line: {made['fixed']}", ""]
    lines = ["row\tperson\ttake\troom\ttrouble\twords\tmistakes"]
    lines += [f"{row}\t{take['person']}\t{take['take']}\t{take['room'] or 'silent'}\t{take['trouble']}\t{said[take['take']]}\t{every[row, take['take']]}" for row in sorted(rows) for take in sorted(takes, key=lambda one: one["take"])]
    return "\n".join(out), "\n".join(lines) + "\n"


def differences(folder: Path) -> str:
    """Every place where a text differs from the sentence, for a judge who doesn't know the app."""
    _, takes, texts, _ = load(folder)
    forms, seen = forms_of(folder, takes), set()
    for row in texts.values():
        for take in takes:
            form = form_of(take, forms)
            _, places = mistakes(form, row[take["take"]])
            if places and form:
                seen.add(form + "\n    " + ", ".join(f"[{right or '-'} > {heard or '-'}]" for right, heard in places))
    lines = sorted(seen)
    random.Random(1).shuffle(lines)
    return "\n".join(lines)


def count_once(folder: Path) -> str:
    text, counts = report(folder)
    result = folder / "result.txt"
    if result.exists() and result.read_text(encoding="utf-8") != text:
        sys.exit("This round was counted already, and now something else comes out. The first count stands: result.txt")
    result.write_text(text, encoding="utf-8")
    (folder / "counts.tsv").write_text(counts, encoding="utf-8")
    return text


if __name__ == "__main__":
    blind = sys.argv[1:2] == ["--differences"]
    if len(sys.argv) != 2 + blind:
        sys.exit(__doc__)
    print((differences if blind else count_once)(Path(sys.argv[-1]).expanduser().resolve()))
