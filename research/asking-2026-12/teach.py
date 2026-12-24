"""Makes engine/src/ore_asks_v51.h: the row that tells where a question ends.

    python3 research/asking-2026-12/teach.py lessons.npz

lessons.npz (not in the repository) holds one line for each word after which a mark could stand:
  state    640 numbers, the hidden layer of Voice 5.1's joint network at the end of the word: relu(frame + prediction), the mean
           over the frames from the word's last one to the next word's first one, at most 13
  asked    whether the hand-written text has a question mark there
  wrote    whether Voice 5.1 wrote one itself
  who      the person or the video, as a number
  part     where it comes from: "meetings", "captions en", ..., and "test ..." for people in none of the lessons

Needs numpy and scikit-learn. A few seconds on any computer.
"""
import pathlib
import sys

import numpy as np
from sklearn.model_selection import GroupKFold

RIDGE = 100.0
SURE = 0.05  # chosen on the lessons, each person judged by a row that never heard them, with the rules of ore_hear_questions
HEADER = pathlib.Path(__file__).resolve().parents[2] / "engine/src/ore_asks_v51.h"
NOTE = """\
// Made by research/asking-2026-12/teach.py, do not edit. Lessons: words of
// public meetings with a hand-written text (AMI, CC BY 4.0) and of videos with
// captions written by people (YODAS2, CC BY).
"""


def fit(states, asked):
    """Ridge regression to -1 (no question ends here) and 1 (one does)."""
    mean, spread = states.mean(0), states.std(0) + 1e-6
    z = np.c_[(states - mean) / spread, np.ones(len(states))]
    row = np.linalg.solve(z.T @ z + RIDGE * len(z) / 1000 * np.eye(z.shape[1]), z.T @ (asked * 2.0 - 1))
    weight = row[:-1] / spread
    return weight, float(row[-1] - (weight * mean).sum())


def write(weight, bias):
    scale = np.abs(weight).max() / 127
    small = np.round(weight / scale).astype(int)
    lines = [NOTE + "#ifndef ORE_ASKS_V51_H", "#define ORE_ASKS_V51_H", "", '#include "ore_internal.h"', ""]
    lines.append(f"static const int8_t k_asks_v51_weight[{len(small)}] = {{")
    lines += ["    " + ", ".join(map(str, small[i : i + 20])) + "," for i in range(0, len(small), 20)]
    lines += ["};", "", "static const ore_word_row k_asks_v51 = {"]
    lines += [f"    k_asks_v51_weight, {scale:.8g}f, {bias:.6g}f, {SURE:.4g}f,", "};", ""]
    lines += ["#endif  // ORE_ASKS_V51_H", ""]
    HEADER.write_text("\n".join(lines))
    return small * scale


def report(name, score, asked, wrote):
    now = wrote | (score > SURE)
    new = now & ~wrote
    found = lambda marks: 100 * (marks & asked).sum() / asked.sum()
    right = lambda marks: 100 * (marks & asked).sum() / max(marks.sum(), 1)
    print(
        f"{name:32s} {asked.sum():4d} questions; written before {found(wrote):.0f} of 100 ({right(wrote):.0f} right), "
        f"now {found(now):.0f} ({right(now):.0f} right); new {new.sum()} ({right(new):.0f} right)"
    )


def main():
    data = np.load(sys.argv[1])
    states, asked, wrote = data["state"].astype("f8"), data["asked"], data["wrote"]
    who, part = data["who"], data["part"]
    test = np.char.startswith(part, "test")
    x, y, people = states[~test], asked[~test], who[~test]

    # Each person is judged by a row that never heard them.
    score = np.zeros(len(y))
    for a, b in GroupKFold(6).split(x, y, people):
        weight, bias = fit(x[a], y[a])
        score[b] = x[b] @ weight + bias
    print(f"lessons: {len(y)} places, {y.sum()} questions, {len(set(people))} people")
    for name in sorted(set(part[~test])):
        m = part[~test] == name
        report(name, score[m], y[m], wrote[~test][m])

    weight, bias = fit(x, y)
    weight = write(weight, bias)
    for name in sorted(set(part[test])):
        m = part == name
        report(name, states[m] @ weight + bias, asked[m], wrote[m])


if __name__ == "__main__":
    main()
