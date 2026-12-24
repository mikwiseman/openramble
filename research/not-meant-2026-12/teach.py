"""Makes engine/src/ore_not_meant_v51.h: the row that tells words a person did not mean.

    python3 research/not-meant-2026-12/teach.py lessons.npz

lessons.npz (not in the repository, 49 MB) holds one line for each word:
  frames   640 numbers, the mean of Voice 5.1's frames after joint.enc from the start to the end of the word
  crossed  whether the editor crossed the word out
  who      the person, as a number
  part     "talk" (lessons), "read" (lessons, every word meant) or "test" (people in none of the lessons)

Needs numpy and scikit-learn. A few seconds on any computer.
"""
import pathlib
import sys

import numpy as np
from sklearn.model_selection import GroupKFold

RIDGE = 10.0
RIGHT = 0.98  # of 100 words crossed out in people it did not learn from
HEADER = pathlib.Path(__file__).resolve().parents[2] / "engine/src/ore_not_meant_v51.h"
NOTE = """\
// Made by research/not-meant-2026-12/teach.py, do not edit. Lessons: 21,100
// words of 67 people in public meetings (AMI, CC BY 4.0) that an editor (Claude
// Opus 5.6) kept or crossed out, and 4,000 words read aloud in English and
// Russian (LibriSpeech and Russian LibriSpeech), all kept.
"""


def fit(frames, crossed):
    """Ridge regression to -1 (kept) and 1 (crossed out)."""
    mean, spread = frames.mean(0), frames.std(0) + 1e-6
    z = np.c_[(frames - mean) / spread, np.ones(len(frames))]
    row = np.linalg.solve(z.T @ z + RIDGE * len(z) / 1000 * np.eye(z.shape[1]), z.T @ (crossed * 2.0 - 1))
    weight = row[:-1] / spread
    return weight, float(row[-1] - (weight * mean).sum())


def threshold(score, crossed):
    """The lowest score above which RIGHT of the words are rightly crossed out."""
    order = np.argsort(-score)
    right = np.cumsum(crossed[order]) / np.arange(1, len(order) + 1)
    return float(score[order][np.where(right >= RIGHT)[0][-1]])


def write(weight, bias, sure):
    scale = np.abs(weight).max() / 127
    small = np.round(weight / scale).astype(int)
    lines = [NOTE + "#ifndef ORE_NOT_MEANT_V51_H", "#define ORE_NOT_MEANT_V51_H", "", '#include "ore_internal.h"', ""]
    lines.append(f"static const int8_t k_not_meant_v51_weight[{len(small)}] = {{")
    lines += ["    " + ", ".join(map(str, small[i : i + 20])) + "," for i in range(0, len(small), 20)]
    lines += ["};", "", "static const ore_word_row k_not_meant_v51 = {"]
    lines += [f"    k_not_meant_v51_weight, {scale:.8g}f, {bias:.6g}f, {sure:.4g}f,", "};", ""]
    lines += ["#endif  // ORE_NOT_MEANT_V51_H", ""]
    HEADER.write_text("\n".join(lines))
    return small * scale


def main():
    data = np.load(sys.argv[1])
    frames, crossed, who, part = data["frames"].astype("f8"), data["crossed"], data["who"], data["part"]
    learn, test = part != "test", part == "test"
    x, y, people = frames[learn], crossed[learn], who[learn]

    # The threshold comes from the lessons alone: each person is judged by a row that never heard them.
    score = np.zeros(len(y))
    for a, b in GroupKFold(5).split(x, y, people):
        weight, bias = fit(x[a], y[a])
        score[b] = x[b] @ weight + bias
    sure = threshold(score, y)

    weight, bias = fit(x, y)
    weight = write(weight, bias, sure)
    out = frames[test] @ weight + bias > sure
    meant = crossed[test]
    print(f"{test.sum()} words of {len(set(who[test]))} people it never heard, {meant.sum()} crossed out by the editor")
    print(f"crosses out {out.sum()}: {100 * meant[out].mean():.1f} of 100 right, {100 * (out & meant).sum() / meant.sum():.1f} of 100 found")
    for person in sorted(set(who[test])):
        mine = who[test] == person
        print(f"  person {person}: {(out & mine).sum()} out, {100 * meant[out & mine].mean():.0f} of 100 right")


if __name__ == "__main__":
    main()
