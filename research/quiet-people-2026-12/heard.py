"""How many of the words that people wrote down does the page hold?

    python heard.py ANNOTATIONS MEETING HEARD.jsonl

ANNOTATIONS is the folder of the AMI corpus' manual annotations, HEARD.jsonl what
../who-said-what-2026-12/read.c wrote. A word counts if the same word was heard
within a second of it, each once.
"""
import collections
import json
import pathlib
import sys

sys.path.insert(0, str(pathlib.Path(__file__).parent.parent / "who-said-what-2026-12"))
import measure  # noqa: E402

annotations, meeting, heard = sys.argv[1:]
written = measure.written_down(annotations, meeting)
words = [(measure.bare(w), start, end) for line in open(heard) for w, start, end in json.loads(line)["words"]]
places, used = collections.defaultdict(list), set()
for index, (start, end, _, word) in enumerate(written):
    places[word].append((index, (start + end) / 2))
for word, start, end in words:
    near = [(abs(middle - (start + end) / 2), index) for index, middle in places[word] if index not in used]
    if near and min(near)[0] < 1:
        used.add(min(near)[1])
print(f"{meeting}: {len(used)} of {len(written)} words written down were heard ({100 * len(used) / len(written):.1f}%), "
      f"{len(words)} words heard, {100 * (len(words) - len(used)) / len(words):.1f}% of them without a match")
