#!/usr/bin/env python3
"""How many words of a meeting stand under the wrong name.

    measure.py SAY ANNOTATIONS READINGS TURNS [again|none] MEETING...

SAY is main.swift, built with the app's sources of the version to measure. ANNOTATIONS
is the folder of the AMI corpus's manual annotations. READINGS holds MEETING.jsonl from
read.c (and again/MEETING.jsonl), TURNS holds MEETING.turns.

A word counts where the people who wrote the meeting down have the same word within
0.6 s, so what the recognizer misheard says nothing here. Each name goes to the
person for whom that is best, one to one: a voice in two parts has one wrong name.
"""
import bisect
import collections
import glob
import itertools
import json
import re
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ElementTree


def bare(word):
    return re.sub(r"[^a-z0-9']", "", word.lower())


def written_down(annotations, meeting):
    words = []
    for path in glob.glob(f"{annotations}/words/{meeting}.*.words.xml"):
        person = path.split(".")[-3]
        for word in ElementTree.parse(path).getroot():
            if word.tag == "w" and word.get("punc") != "true" and word.get("starttime") and word.get("endtime") and word.text:
                words.append((float(word.get("starttime")), float(word.get("endtime")), person, bare(word.text)))
    return sorted(words)


def who_said(words, written):
    """The person behind each heard word, or None."""
    starts, people = [word[0] for word in written], []
    for text, start, end in words:
        best = None
        for other in written[bisect.bisect_left(starts, start - 1.5):bisect.bisect_right(starts, end + 0.6)]:
            apart = abs((other[0] + other[1]) / 2 - (start + end) / 2)
            if other[3] == bare(text) and apart < 0.6 and (best is None or apart < best[0]):
                best = (apart, other[2])
        people.append(best and best[1])
    return people


def wrong(names, people):
    pairs = collections.Counter((name, person) for name, person in zip(names, people) if person)
    each = collections.Counter()
    for (name, _), count in pairs.items():
        if name:
            each[name] += count
    persons = sorted({person for _, person in pairs})
    known = [name for name, _ in each.most_common(7)] + [None] * len(persons)
    right = max(
        sum(pairs[pair] for pair in zip(order, persons) if pair[0])
        for order in set(itertools.permutations(known[:max(7, len(persons))], len(persons)))
    )
    return sum(pairs.values()) - right, sum(pairs.values())


def main(say, annotations, readings, turns, *rest):
    how = rest[0] if rest[0] in ("again", "none") else None
    faults = words = 0
    for meeting in rest[1 if how else 0:]:
        reading = f"{readings}/{meeting}.jsonl"
        extra = {"again": [f"{readings}/again/{meeting}.jsonl"], "none": ["none"], None: []}[how]
        with tempfile.NamedTemporaryFile(suffix=".json") as out:
            subprocess.run([say, reading, f"{turns}/{meeting}.turns", out.name, *extra], check=True)
            done = json.load(open(out.name))
        heard = [tuple(word) for line in open(reading) for word in json.loads(line)["words"]]
        names = [line.get("speaker") for line in done["lines"] for _ in line["text"].split()]
        assert len(names) == len(heard), "a word was lost"
        fault, count = wrong(names, who_said(heard, written_down(annotations, meeting)))
        faults, words = faults + fault, words + count
        print(
            f"{meeting}: {100 * fault / count:.1f}% of {count} words, {done['voices']} voices,"
            f" {len(set(names) - {None})} names shown, {done['paragraphs']} paragraphs in {len(done['lines'])} parts"
        )
    print(f"together {100 * faults / words:.1f}% of {words} words")


if __name__ == "__main__":
    main(*sys.argv[1:])
