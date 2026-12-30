# Who said what in a meeting (December 2026)

"Show who said what" tells the voices of a recording apart and puts a name beside every paragraph. How often is the name right?

Eight recorded meetings of the [AMI corpus](https://groups.inf.ed.ac.uk/ami/corpus/) (four people each, English, 25 to 44 minutes, CC BY 4.0, the sound of all headsets mixed) come with every word, its time and who said it. Four meetings were for choosing the rules. The other four were read once, after the choice.

Words of 100 that stand under the wrong name, each name given to the person for whom that is best:

| | Words | 0.79.1 | Now | If the first reading had kept its times |
|---|---|---|---|---|
| Four meetings for choosing (ES2011b, IB4004, IS1008d, TS3004b) | 18,371 | 33.2 | 6.0 | 5.5 |
| Four others (ES2004b, IS1009b, TS3003d, EN2002b) | 19,308 | 29.0 | 5.3 | 5.1 |

Every one of the eight became better. The worst are now at 8.3 and 8.5, both meetings in which people often talk at once. Four people were 96 to 239 voices behind the page, now they are 4 to 10, and 4 to 7 of them stand beside a paragraph.

## What was wrong

- **One name for a whole paragraph.** A paragraph lasts up to a minute, and in these meetings several people often speak in one. It got the name of whoever spoke longest. Now it is parted where another voice takes over: a change has to win back half a word after a sentence, one after a comma and two inside a sentence. Without the times of the words, when a paragraph is parted by the length of its words alone, 13.1 of 100 are wrong on the four others, so the app reads paragraphs with two voices once more for the times. It cuts them in the same pauses as the first time. Cut every 30 s instead, one word of twenty was heard differently, and on the four meetings for choosing 7.7 of 100 stood under the wrong name instead of 6.0.
- **A stray bit of a voice was a person.** A laugh or a word in somebody else's sentence gives a voice that is like nobody's. Groups of turns now join the person they are nearest to unless they are clearly somebody else: at least 5 s of turns and further than 0.65 (cosine distance) from everybody, or further than 0.42 and at least 30 s of turns, in a short recording a twentieth of all speech. Turns come from windows that overlap, so most speech counts twice.
- **Grouping was slow.** 4,513 turns, about two hours of talk, took 128 s and take 3.7 s now, with the same groups on nine recordings.

A guest who says little must not disappear. A person of another meeting was put into two of the meetings for 8, 16, 30 and 60 s of turns, 96 times in all, with the same rule written in Python. Each time the guest got a name of their own for most of what they said, and at most 4 s of the others went with it.

## What this does not show

- The two networks ran as public ONNX files, not through Core ML. The grouping, the parting and the names are the app's own Swift.
- Only English, and only four people who sit in one room. No Russian meetings and no real calls were measured.
- A word counts only where the recognizer and the people who wrote the meeting down agree on it within 0.6 s. Words spoken while another person talks are underrepresented.
- The app cuts a live call in blocks of its own size, so on a Mac the cuts can fall a few hundredths of a second elsewhere.

## Doing it again

`voices.py` makes the turns of a recording, `read.c` reads the words with their times (build it with `engine/tools/tools.h`), `main.swift` is the app's code around them and `measure.py` counts. The head of each file says how. To measure an older version, build `main.swift` with that version's sources.

Worth repeating with Russian meetings of three or more people, or when one of the two networks changes.
