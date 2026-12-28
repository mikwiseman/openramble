"""Whose words are these? The mouth in the picture and Voice Lock are added up, for the whole take and for every word. Form and numbers: RULE.md."""
import numpy as np

REPO = "Light-ASD"
WEIGHT, LIKE = 20.0, 0.30  # matcher + 20 * (likeness of the voice - 0.30) must be above zero
AROUND = 0.3               # seconds looked at before and after a word


def smooth(m, k=5):
    return np.convolve(np.pad(m, k // 2, mode="edge"), np.ones(k) / k, "valid") if len(m) >= k else m


def top(a): return float(np.sort(a)[-3:].mean()) if len(a) else -1.0


def visible(match, seen):
    """The matcher's numbers, with gaps where no face was seen; None if there was a face in less than half of the take."""
    m = smooth(np.asarray(match))
    if not len(m): return None
    s = np.asarray(seen)[: len(m)].astype(float)
    near = np.convolve(s, np.ones(13) / 13, "same") > 0.3 if len(m) >= 13 else s > 0
    m = np.where(near, m, np.nan)
    return m if np.isfinite(m).mean() >= 0.5 else None


def gate(text, said, rows, match, seen):
    """said: (start ms, end ms, word). rows: Voice Lock's likeness for each 80 ms. Without a face the text stays as it is."""
    m = visible(match, seen)
    if m is None: return text
    like = np.maximum(rows[:, 0], rows[:, 1])
    if np.nanmax(m) + WEIGHT * (max(top(rows[:, 0]), top(rows[:, 1])) - LIKE) < 0: return ""
    kept = []
    for start, end, word in said:
        a, b = start / 1000 - AROUND, end / 1000 + AROUND
        q = m[max(0, int(a * 25)) : int(b * 25) + 1]
        if not np.isfinite(q).any() or np.nanmax(q) + WEIGHT * (top(like[max(0, int(a * 12.5)) : int(b * 12.5) + 1]) - LIKE) >= 0: kept.append(word)
    return " ".join(kept)
