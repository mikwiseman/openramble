"""The second count of the whisper round: python3 -B second.py ROUND

RULE.md says what counts, README.md how the files look. Whoever wrote this has
not seen the first program. Both must give the same counts and the same step.
"""
import hashlib
import itertools
import json
import random
import re
import sys
import unicodedata
from pathlib import Path

HERE = Path(__file__).resolve().parent
OTHERS = ["apple-dictation", "superwhisper", "typeless", "wispr-flow"]
DECIDE = ["softer", "as loud"]
# The seed is fixed so that nobody can draw until the range suits.
DRAWS, CUT, ENOUGH, SEED = 10_000, 100, 16, 1
AGAIN = 10  # so often may something be played once more to one app


def refuse(why):
    sys.exit(f"No result: {why}")


def read(path):
    if not path.is_file():
        refuse(f"{path} is missing.")
    return path.read_text(encoding="utf-8")


def words_of(text):
    # The same letter can be written as one sign or as two.
    text = re.sub("[’‘ʼ`]", "'", unicodedata.normalize("NFC", text).lower())
    # [^\W_] is a letter or a digit of any language.
    return re.findall(r"[^\W_]+(?:'[^\W_]+)*|[€$£%]", text)


def right_ways(line):
    """Every choice of the forms in one line, as words. The first is what is read."""
    parts = re.split(r"\{([^{}]*)\}", line)
    if re.search("[{}]", "".join(parts)):
        refuse(f"the brackets don't match in this line: {line}")
    # What stands in brackets is at the odd places, the text between them at the even ones.
    forms = [part.split("|") if i % 2 else [part] for i, part in enumerate(parts)]
    return [words_of("".join(choice)) for choice in itertools.product(*forms)]


def accepted(text):
    """All that is right for each sentence as it is read. A later line replaces."""
    lines = [line.strip() for line in text.splitlines()]
    ways = [right_ways(line) for line in lines if line and line[0] != "#"]
    return {tuple(w[0]): w for w in ways}


def apart(a, b):
    """The fewest changed, missing and added words between two rows of words."""
    above = list(range(len(b) + 1))
    for i, x in enumerate(a, 1):
        row = [i]
        for j, y in enumerate(b, 1):
            row.append(min(above[j] + 1, row[j - 1] + 1, above[j - 1] + (x != y)))
        above = row
    return above[-1]


def mistakes(said, text, right):
    wrote, asked = words_of(text), words_of(said)
    if not wrote:
        # RULE.md: who writes nothing has missed every word. Without this a shorter
        # form ("8:30") would make the empty text a little less wrong.
        return len(asked)
    return min(apart(wrote, way) for way in right.get(tuple(asked), [asked]))


def fixed():
    """The version and the commit in the last line of the rule. Its sum covers what stands above and accepted.txt."""
    rule = (HERE / "RULE.md").read_bytes().rstrip()
    end = rule.rfind(b"\n") + 1
    named = re.search(r"version: (\S+) \. Commit: (\w+) .*Sum: (\w+) \. FIXED$", rule[end:].decode())
    if not named or named[3] != hashlib.sha256(rule[:end] + (HERE / "accepted.txt").read_bytes()).hexdigest():
        refuse("RULE.md or accepted.txt was changed after the rule was fixed, or it isn't fixed.")
    return named[1], named[2]


def answers(folder, named):
    """What each row wrote: {row: {take: text}}. An app that is left out is no row."""
    rows = {"ramble": {}, "ramble-new": {}}
    ours = [json.loads(line) for line in read(folder / "ramble.jsonl").splitlines()]
    makes = {(x["version"], x["commit"], x["build"]) for x in ours}
    if len(makes) != 1:
        refuse(f"Ramble was read with more than one build, or not at all: {len(makes)}.")
    for version, commit, _ in makes:
        if named and (version, commit) != named:
            refuse(f"RULE.md names {named[0]} of {named[1][:12]}, and ramble.jsonl says {version} of {commit[:12]}.")
    for x in ours:
        if x["take"] in rows[x["row"]]:
            refuse(f"{x['row']} read the take {x['take']} twice.")
        rows[x["row"]][x["take"]] = x["text"]
    for app in OTHERS:
        lines = [json.loads(line) for line in read(folder / f"{app}.jsonl").splitlines()]
        if not any(x["status"] == "out" for x in lines):
            # Of two lines for one take the later one stays.
            rows[app] = {x["take"]: x["text"] for x in lines if x["status"] in ("ok", "empty")}
            starts = [x["take"] for x in lines if x["status"] == "played"]
            if len(starts) - len(set(starts)) > AGAIN:
                refuse(f"{app} was played something once more {len(starts) - len(set(starts))} times, and the rule allows {AGAIN}.")
    if len(rows) < 4:
        refuse("fewer than two other apps are left, so there is no sentence.")
    return rows


def count(folder):
    """Whether it is a rehearsal, the people who count, and the lines of counts.tsv."""
    book = json.loads(read(folder / "takes.json"))
    for name, key in (("RULE.md", "rule"), ("accepted.txt", "accepted")):
        if hashlib.sha256((HERE / name).read_bytes()).hexdigest() != book[key]:
            refuse(f"{name} is not the one that this round was made with.")
    right = accepted(read(HERE / "accepted.txt") + "\n" + read(folder / "accepted-more.txt"))
    people = sorted({p["person"] for p in book["people"] if not p["why"]})
    takes = [t for t in book["takes"] if t["person"] in people and t["kind"] != "practice"]
    unlisted = {t["said"] for t in takes if t["said"] and tuple(words_of(t["said"])) not in right}
    if unlisted:
        print(f"{len(unlisted)} sentences are not in accepted.txt: only their own words are right.")
    lines = []
    for row, texts in sorted(answers(folder / "answers", None if book["rehearsal"] else fixed()).items()):
        for t in sorted(takes, key=lambda t: t["take"]):
            if t["take"] not in texts:
                refuse(f"{row} has no answer for the take {t['take']}.")
            silent, asked, text = t["kind"] == "silent", len(words_of(t["said"])), texts[t["take"]]
            wrong = len(words_of(text)) if silent else mistakes(t["said"], text, right)
            room = "silent" if silent else t["room"]
            lines.append((row, t["person"], t["take"], room, t["trouble"], asked, wrong))
    return book["rehearsal"], people, lines


def times(ramble, others):
    """How many times as many mistakes the best other app makes."""
    return min(others) / ramble if ramble else float("inf") if min(others) else 1.0


def middle(figures):
    return sorted(figures)[CUT], sorted(figures)[-CUT - 1]


def drawn(people, wrong):
    """The range. wrong is {row: {person: mistakes}}, without ramble-new."""
    dice, figures = random.Random(SEED), []
    for _ in range(DRAWS):
        draw = dice.choices(people, k=len(people))
        sums = {row: sum(own[person] for person in draw) for row, own in wrong.items()}
        figures.append(times(sums.pop("ramble"), sums.values()))
    return middle(figures)


def step(people, low):
    if people < ENOUGH:
        return f"too few people ({people}, not {ENOUGH}), a direction and no sentence"
    return ("step 1, at most a third of the mistakes" if low >= 3 else
            "step 2, at most half the mistakes" if low >= 2 else
            "step 3, fewer mistakes than every other app" if low > 1 else "step 4, no sentence")


def tell(rehearsal, people, lines, title, size):
    """One result on the screen. size says how many mistakes a sentence stands for."""
    print(f"\n{title}\nWrong words of 100, softer and as loud together:")
    wrong = {}
    for row in sorted({x[0] for x in lines}):
        mine = [x for x in lines if x[0] == row and x[3] in DECIDE]
        wrong[row] = {p: sum(size(x[6], x[5]) for x in mine if x[1] == p) for p in people}
        bad, asked = sum(wrong[row].values()), sum(x[5] for x in mine)
        print(f"  {row:16}{100 * bad / asked:7.2f}   ({bad} of {asked})")
    del wrong["ramble-new"]  # It stands beside the result and is nobody's rival.
    low, high = drawn(people, wrong)
    sums = {row: sum(own.values()) for row, own in wrong.items()}
    figure = times(sums.pop("ramble"), sums.values())
    print(f"{len(sums)} other apps were tried. The best other app makes {figure:.3f} times as many mistakes as Ramble.")
    print(f"Range: {low:.3f} to {high:.3f}. {'In a real round' if rehearsal else 'By the rule'}: {step(len(people), low)}.")


def main(folder):
    # A file of an earlier run must not be taken for the result of this one.
    (folder / "second.tsv").unlink(missing_ok=True)
    rehearsal, people, lines = count(folder)
    if not any(x[3] in DECIDE for x in lines):
        refuse("there is no sentence that decides.")
    if rehearsal:
        print("A REHEARSAL. Nothing here is a result.")
    top = "row person take room trouble words mistakes".split()
    table = "".join("\t".join(map(str, x)) + "\n" for x in [top, *lines])
    (folder / "second.tsv").write_bytes(table.encode())
    print(f"{len(people)} people count.")
    tell(rehearsal, people, lines, "THE COUNT", min)
    tell(rehearsal, people, lines, "BESIDE IT, WITH EVERY ADDED WORD", lambda wrong, words: wrong)
    print("\nWords written in the silent half minutes:")
    for row in sorted({x[0] for x in lines}):
        print(f"  {row:16}{sum(x[6] for x in lines if x[0] == row and x[3] == 'silent'):4}")


if __name__ == "__main__":
    if len(sys.argv) != 2:
        refuse("say which round, as in: python3 -B second.py ROUND")
    main(Path(sys.argv[1]))
