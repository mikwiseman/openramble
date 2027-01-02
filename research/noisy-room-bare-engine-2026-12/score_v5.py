"""Scores out-v5/<label>.json against manifest.json.

    python3 score_v5.py

Clips where the target speaks: word error rate, plus the words deleted, inserted and
substituted. Clips where the target says nothing (bgonly, noise): words written, words
per minute of audio and the number of clips with any text.
"""
import json
import re
import sys
import wave
from pathlib import Path

SILENT = ("bgonly", "noise")


def words(s):
    return re.findall(r"[^\W_]+(?:'[^\W_]+)*", s.lower().replace("ё", "е"))


def errors(ref, hyp):
    """Word Levenshtein distance as (substitutions, deletions, insertions)."""
    row = [(0, 0, j) for j in range(len(hyp) + 1)]
    for i, r in enumerate(ref, 1):
        prev, row[0] = row[0], (0, i, 0)
        for j, h in enumerate(hyp, 1):
            s, d, n = prev
            best = (s + (r != h), d, n)
            s, d, n = row[j]
            best = min(best, (s, d + 1, n), key=sum)
            s, d, n = row[j - 1]
            best = min(best, (s, d, n + 1), key=sum)
            prev, row[j] = row[j], best
    return row[-1]


def seconds(path):
    with wave.open(path) as w:
        return w.getnframes() / w.getframerate()


def score(manifest, out):
    speech, silent = {}, {}
    for c in manifest:
        key = f"{c['id']}_{c['cond']}"
        hyp = words(out[key]["text"])
        if c["cond"] in SILENT:
            name = c["cond"] if c["cond"] == "noise" else f"bgonly|{c['lang']}"
            t = silent.setdefault(name, dict(words=0, seconds=0.0, clips=0, with_text=0))
            t["words"] += len(hyp)
            t["seconds"] += seconds(f"audio/{key}.wav")
            t["clips"] += 1
            t["with_text"] += bool(hyp)
            continue
        ref = words(c["ref"])
        s, d, n = errors(ref, hyp)
        for name in (f"{c['cond']}|{c['lang']}", f"{c['cond']}|all"):
            t = speech.setdefault(name, dict(sub=0, dele=0, ins=0, ref=0, clips=0, empty=0))
            t["sub"] += s
            t["dele"] += d
            t["ins"] += n
            t["ref"] += len(ref)
            t["clips"] += 1
            t["empty"] += not hyp
    return speech, silent


def main(labels):
    manifest = json.loads(Path("manifest.json").read_text(encoding="utf-8"))
    for label in labels:
        speech, silent = score(manifest, json.loads(Path(f"out-v5/{label}.json").read_text(encoding="utf-8")))
        print(label)
        for name, t in sorted(speech.items()):
            wrong = t["sub"] + t["dele"] + t["ins"]
            print(f"  {name:12s} WER {100 * wrong / t['ref']:5.1f}%  {wrong}/{t['ref']} "
                  f"(sub {t['sub']} del {t['dele']} ins {t['ins']}), empty {t['empty']}/{t['clips']}")
        for name, t in sorted(silent.items()):
            print(f"  {name:12s} {t['words']} words, {60 * t['words'] / t['seconds']:.0f}/min, "
                  f"text in {t['with_text']}/{t['clips']} clips")


if __name__ == "__main__":
    main(sys.argv[1:] or ["ore-v3", "ore-v5", "ore-v5-owner"])
