"""Makes engine/src/ore_not_meant_russian_v51.h: the ear for Russian words a person did not mean.

    python3 research/not-meant-2026-12/teach_russian.py lessons-ru.npz

lessons-ru.npz (not in the repository, 160 MB) holds one line for each word, in the order they were said:
  frames   640 numbers, the mean of Voice 5.1's frames after joint.enc from the start to the end of the word
  after    640 numbers, the mean of the joint network's hidden layer over up to 13 frames from the word's last one, once the word is written
  word     the word in small letters without its marks
  take     the dictation it stands in, as a number
  who      the person, as a number
  crossed  whether it goes, after the second look
  editor   whether the first editor crossed it out
  asked    whether the engine would ask at all: no hum, number, name or "not", no question mark after it
  part     "talk" or "read" (every word meant)

Needs numpy and scikit-learn. About two minutes.
"""
import collections
import pathlib
import sys

import numpy as np
from sklearn.model_selection import GroupKFold

RIDGE_FRAMES, RIDGE_WORDS = 50.0, 10.0
LISTED = 60      # the words most often crossed out, the only ones the ear may take out
WEIGHT = 30.0    # of a listed word among the lessons: "вот" against "вот" is what it has to learn
RIGHT = 0.97     # of 100 words crossed out in people it did not learn from
STAY = ("ну", "вот")  # the text steps know them from their commas; "вот" was wrong too often in the first test
PAIRS = (("в", "общем"), ("как", "бы"), ("так", "сказать"), ("скажем", "так"))
ROWS = ("frames", "after", "next_frames", "after_last")
HEADER = pathlib.Path(__file__).resolve().parents[2] / "engine/src/ore_not_meant_russian_v51.h"
NOTE = """\
// Made by research/not-meant-2026-12/teach_russian.py, do not edit. Lessons: {talk:,}
// words of {people} people in Russian videos (YODAS2, CC BY) that an editor (Claude Opus
// 5.6) kept or crossed out, and {read:,} words read aloud (Russian LibriSpeech), all kept.
"""


def neighbour(x, take, step):
    """The line `step` further on in the same take, zeros where the take ends."""
    moved = np.roll(x, -step, axis=0)
    moved[np.roll(take, -step) != take] = 0
    if step > 0:
        moved[-step:] = 0
    else:
        moved[:-step] = 0
    return moved


def fit(x, crossed, weight):
    """Weighted ridge regression to -1 (kept) and 1 (crossed out)."""
    mean, spread = x.mean(0), x.std(0) + 1e-3
    z = np.c_[(x - mean) / spread, np.ones(len(x), "f4")].astype("f4")
    ridge = np.r_[np.full(4 * 640, RIDGE_FRAMES), np.full(x.shape[1] - 4 * 640, RIDGE_WORDS), 0.01]
    heavy = z * weight[:, None].astype("f4")
    a = (heavy.T @ z).astype("f8")
    a[np.diag_indices(len(a))] += ridge * weight.sum() / 1000
    row = np.linalg.solve(a, heavy.T @ (crossed * 2.0 - 1))
    row[:-1] /= spread
    return row[:-1], float(row[-1] - (row[:-1] * mean).sum())


def together(score, word, take):
    """Two words that are one filler get the surer score of the two."""
    score = score.copy()
    for a, b in PAIRS:
        i = np.where((word[:-1] == a) & (word[1:] == b) & (take[:-1] == take[1:]))[0]
        score[i] = score[i + 1] = np.maximum(score[i], score[i + 1])
    return score


def threshold(score, crossed):
    """The lowest score above which RIGHT of the words are rightly crossed out."""
    order = np.argsort(-score)
    right = np.cumsum(crossed[order]) / np.arange(1, len(order) + 1)
    return float(score[order][np.where(right >= RIGHT)[0][-1]])


def write(rows, words, says, bias, sure, counts):
    lines = [NOTE.format(**counts) + "#ifndef ORE_NOT_MEANT_RUSSIAN_V51_H", "#define ORE_NOT_MEANT_RUSSIAN_V51_H", ""]
    lines += ['#include "ore_internal.h"', ""]
    scales = []
    for name, row in zip(ROWS, rows):
        scale = np.abs(row).max() / 127
        small = np.round(row / scale).astype(int)
        scales.append(scale)
        lines.append(f"static const int8_t k_not_meant_russian_{name}[{len(small)}] = {{")
        lines += ["    " + ", ".join(map(str, small[i : i + 20])) + "," for i in range(0, len(small), 20)]
        lines += ["};", ""]
    lines.append(f"static const float k_not_meant_russian_says[{len(words)}] = {{")
    lines += ["    " + " ".join(f"{v:.4f}f," for v in says[i : i + 10]) for i in range(0, len(says), 10)]
    lines += ["};", "", "static const ore_russian_ear k_not_meant_russian_v51 = {"]
    lines += [f"    .{name} = {{ k_not_meant_russian_{name}, {scale:.8g}f, 0.f, 0.f }}," for name, scale in zip(ROWS, scales)]
    lines.append("    .words =")
    text = [" ".join(words[i : i + 12]) + " " for i in range(0, len(words), 12)]
    text[-1] = text[-1].rstrip()
    lines += [f'        "{t}"' for t in text]
    lines[-1] += ","
    lines += ["    .says = k_not_meant_russian_says,", f"    .bias = {bias:.6g}f,", f"    .sure = {sure:.4g}f,", "};", ""]
    lines += ["#endif  // ORE_NOT_MEANT_RUSSIAN_V51_H", ""]
    HEADER.write_text("\n".join(lines), encoding="utf-8")


def main():
    data = np.load(sys.argv[1])
    word, take, who, crossed, asked, part = (data[k] for k in ("word", "take", "who", "crossed", "asked", "part"))
    frames, after = data["frames"].astype("f4"), data["after"].astype("f4")
    talk = part == "talk"
    listed = [w for w, _ in collections.Counter(word[data["editor"]]).most_common(LISTED)]
    is_word = np.stack([word == w for w in listed], 1).astype("f4")
    x = np.concatenate([frames, after, neighbour(frames, take, 1), neighbour(after, take, -1), is_word], 1)
    del frames, after
    weight = np.where(is_word.any(1), WEIGHT, 1.0)
    may = asked & is_word.any(1) & ~np.isin(word, STAY)

    # The threshold comes from the lessons alone: each person is judged by an ear that never heard them.
    score = np.zeros(len(word))
    for a, b in GroupKFold(5).split(x, crossed, who):
        row, bias = fit(x[a], crossed[a], weight[a])
        score[b] = x[b] @ row + bias
    score = np.where(may, together(score, word, take), -9.0)
    sure = threshold(score[talk], crossed[talk])
    out = score > sure
    right = 100 * crossed[talk & out].mean()
    print(f"lessons, people it never heard: crosses out {(talk & out).sum()} of {talk.sum()} words, {right:.1f} of 100 right"
          f" ({100 * data['editor'][talk & out].mean():.1f} by the first editor alone),"
          f" {100 * (out & crossed)[talk].sum() / crossed[talk].sum():.1f} of 100 found; read aloud {(out & ~talk).sum()} of {(~talk).sum()}")

    row, bias = fit(x, crossed, weight)
    keep = [i for i, w in enumerate(listed) if w not in STAY]
    write(row[: 4 * 640].reshape(4, 640), [listed[i] for i in keep], row[4 * 640 :][keep], bias, sure,
          dict(talk=int(talk.sum()), people=len(set(who[talk])), read=int((~talk).sum())))
    print("threshold", round(sure, 4), "written to", HEADER.name)


if __name__ == "__main__":
    main()
