#!/usr/bin/env python3
"""Margins for the boards: how far a number moves when the clips are drawn again.

The method is train/trials/intervals.py's, imported and not copied: the same 2,000 draws with the
same seed, and the same rule for the range that holds 95% of the scores. This file only applies
those draws to every number the boards report, and does the sums in numpy so that a set of
thousands of clips takes a second and not a minute.

A number here is a sum over clips divided by another sum over clips: word errors over reference
words, bad takes over clips, the other person's words over reference words, words written over
minutes of audio. `ratio` gives such a number with its margin. `gap` gives the difference between
two models on the same clips, drawn together, and says whether the difference is shown or lies
inside the noise. `verdict` reads a margin against a limit the way EVAL.md says a rule must.

What is drawn again is a group and not a clip, wherever the caller names groups: the speaker
where a set names one, and else the sentence that was read. Clips of one speaker or of one
sentence fail together, so drawing single clips gives a margin that is too narrow
(notes/evaluation-practice.md, section 1: Bisani and Ney). The clips of a group are summed first,
and the groups are then drawn with intervals.py's own seeded draws. With no groups every clip is
its own group.
"""
from __future__ import annotations

import functools
import sys
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "train" / "trials"))
import intervals  # noqa: E402

DRAWS = 2000


@functools.lru_cache(maxsize=64)
def picks(clips: int) -> np.ndarray:
    """intervals.py's draws for a set of this size, as one array of clip indexes per draw."""
    return np.array(list(intervals.draws(DRAWS, clips)), dtype=np.int32).reshape(DRAWS, clips)


def summed(values, groups) -> np.ndarray:
    """One sum per group, the groups in the order they first appear. With no groups, the values."""
    values = np.asarray(values, dtype=np.float64)
    if groups is None:
        return values
    place: dict = {}
    index = np.fromiter((place.setdefault(group, len(place)) for group in groups), dtype=np.int64, count=len(values))
    return np.bincount(index, weights=values, minlength=len(place))


def _drawn(top, bottom) -> np.ndarray:
    index = picks(len(top))
    below = bottom[index].sum(axis=1)
    return np.divide(top[index].sum(axis=1), below, out=np.zeros(DRAWS), where=below > 0)


def _whole(top, bottom) -> float:
    below = float(np.sum(bottom))
    return float(np.sum(top)) / below if below else 0.0


def ratio(top, bottom, scale: float = 1.0, groups=None) -> tuple[float, list[float]]:
    """sum(top) / sum(bottom) over the clips, times `scale`, with its 95% margin."""
    if not len(top):
        return 0.0, [0.0, 0.0]
    top, bottom = summed(top, groups), summed(bottom, groups)
    low, high = intervals.interval(list(_drawn(top, bottom) * scale))
    return _whole(top, bottom) * scale, [float(low), float(high)]


def gap(top_a, bottom_a, top_b, bottom_b, scale: float = 1.0, groups=None) -> dict:
    """B minus A on the same clips in the same order. `shown` is false when the margin holds zero."""
    if not len(top_a):
        return {"gap": 0.0, "margin": [0.0, 0.0], "shown": False}
    top_a, bottom_a, top_b, bottom_b = (summed(x, groups) for x in (top_a, bottom_a, top_b, bottom_b))
    drawn = (_drawn(top_b, bottom_b) - _drawn(top_a, bottom_a)) * scale
    low, high = (float(x) for x in intervals.interval(list(drawn)))
    return {"gap": (_whole(top_b, bottom_b) - _whole(top_a, bottom_a)) * scale, "margin": [low, high],
            "shown": not (low <= 0.0 <= high)}


def relative_gap(top_a, bottom_a, top_b, bottom_b, groups=None) -> dict:
    """(B minus A) over A, on the same draws: the form of a rule such as "25% fewer errors"."""
    top_a, bottom_a, top_b, bottom_b = (summed(x, groups) for x in (top_a, bottom_a, top_b, bottom_b))
    a, b = _drawn(top_a, bottom_a), _drawn(top_b, bottom_b)
    drawn = np.divide(b - a, a, out=np.zeros(DRAWS), where=a > 0)
    low, high = (float(x) for x in intervals.interval(list(drawn)))
    whole = _whole(top_a, bottom_a)
    return {"gap": (_whole(top_b, bottom_b) - whole) / whole if whole else 0.0, "margin": [low, high]}


def verdict(margin: list[float], limit: float) -> str:
    """Lower is better. Pass when the whole margin is at or under the limit, fail when the whole
    margin is over it, and "not shown" when the limit lies inside the margin (EVAL.md)."""
    low, high = margin
    return "pass" if high <= limit else "fail" if low > limit else "not shown"
