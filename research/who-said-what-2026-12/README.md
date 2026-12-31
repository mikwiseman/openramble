# Who said what in a meeting (December 2026)

"Show who said what" tells the voices of a recording apart and puts a name beside every paragraph. How often is the name right?

Eight recorded meetings of the [AMI corpus](https://groups.inf.ed.ac.uk/ami/corpus/) (four people each, English, 25 to 44 minutes, CC BY 4.0, the sound of all headsets mixed) come with every word, its time and who said it. Four meetings were for choosing the rules. The other four had no part in the choice.

Words of 100 that stand under the wrong name, each name given to the person for whom that is best:

| | Words | 0.79.1 | Now |
|---|---|---|---|
| Four meetings for choosing (ES2011b, IB4004, IS1008d, TS3004b) | 18,371 | 33.2 | 5.5 |
| Four others (ES2004b, IS1009b, TS3003d, EN2002b) | 19,308 | 29.0 | 5.1 |

With the numbers of the Mac's own voice network (below) it is 5.9 and 5.3.

Every one of the eight became better. The worst are now at 7.8 and 8.1, both meetings in which people often talk at once. Four people were 96 to 239 voices behind the page, now they are 4 to 10, and 4 to 7 of them stand beside a paragraph.

## What was wrong

- **One name for a whole paragraph.** A paragraph lasts up to a minute, and in these meetings several people often speak in one. It got the name of whoever spoke longest. Now it is parted where another voice takes over: a change has to win back a third of a word after a sentence, one after a comma and two inside a sentence. After a sentence anything from 0.2 to 0.5 does nearly the same. Without the times of the words, when a paragraph is parted by the length of its words alone, 13.1 of 100 are wrong on the four others, so the app reads paragraphs with two voices once more for the times. It cuts them in the same pauses as the first time. Cut every 30 s instead, one word of twenty is heard differently, and 5.7 of 100 are wrong on the four meetings for choosing.
- **A word that was heard differently put the next ones out of step.** The text on the page and the words with times were matched word by word, looking at most eight words ahead. Matched as a whole (the longest common sequence), the cuts every 30 s went from 7.7 to 5.7 of 100 wrong.
- **A stray bit of a voice was a person.** A laugh or a word in somebody else's sentence gives a voice that is like nobody's. Groups of turns now join the person they are nearest to unless they are clearly somebody else: at least 5 s of turns and further than 0.65 (cosine distance) from everybody, or further than 0.42 and at least 30 s of turns, in a short recording a twentieth of all speech. Turns come from windows that overlap, so most speech counts twice.
- **Grouping was slow.** 4,513 turns, about two hours of talk, took 128 s and take 3.7 s now, with the same groups on nine recordings.

A guest who says little must not disappear. Somebody with a saved name may say a single word: turns of less than a second are like the saved voice in 58 of 100 cases, and none of 85 stray bits was like the voice of a person from another meeting.

Without a saved name it takes 5 s of turns. A person of another meeting was put into two of the meetings for 8, 16, 30 and 60 s of turns, 96 times in all, with the same rule written in Python. Each time the guest got a name of their own for most of what they said, and at most 4 s of the others went with it.

Tried and left out:

- Counting the two windows that hear the same speech only once: 1,037 instead of 1,020 wrong words of 18,371.
- Never giving a word to a voice that is not heard during it: 994 instead of 1,037, but in one meeting a sixth more parts, many of a single word.

## Short recordings

The same meetings cut into recordings of 5, 10 and 20 minutes, each told apart alone:

| Length | Recordings | 0.79.1 | Now | The worst one now |
|---|---|---|---|---|
| 5 minutes | 23 and 26 | 32.1 and 26.4 | 7.5 and 5.8 | 28.0 |
| 10 minutes | 10 and 12 | 29.4 and 25.4 | 5.8 and 5.5 | 16.4 |
| 20 minutes | 4 and 5 | 26.6 and 25.9 | 3.8 and 5.7 | 8.9 |

The first number is for the meetings for choosing, the second for the others. The ten-second windows are those of the whole meeting, only the grouping and the names begin anew.

## On a Mac

The app itself went through a call of 4:55 and a meeting in one room of 1:40, with the real models: the person's side from IS1008d, the other side and the room from TS3004b, 1630 to 1790 s and 1900 to 1970 s. No word changed, "You" stayed, given names stayed the second time. This is a hard stretch, very quiet and often with two people at once. Words of 100 under the wrong name in the call: 24 on the Mac, 18 with the ONNX files, 51 in 0.79.1. The Mac gave three sentences of one person to another, whose voice is close there, and showed five others where four people speak.

Why the Mac differs: the Core ML file of the voice network squeezes its weights to 256 values each, down to the sine table. Built again from that file, the network gives nearly the same voices (0.995 to 0.999 alike) and the same result for this call, and so does sound that went through AAC (17 to 19). What tipped it was not found. The segmentation network, which the Mac runs in half precision, and Apple's own AAC are left. In so quiet a stretch a small difference moves a whole group.

## What this does not show

- The large measurement ran on Linux: the grouping, the parting and the names are the app's own Swift, the two networks are the public ONNX files. The Mac's file was built again only for the voice network.
- Only English, and only four people who sit in one room. No Russian meetings and no real calls were measured.
- A word counts only where the recognizer and the people who wrote the meeting down agree on it within 0.6 s. Words spoken while another person talks are underrepresented.
- The app cuts a live call in blocks of its own size, so on a Mac the cuts can fall a few hundredths of a second elsewhere.

## Doing it again

`voices.py` makes the turns of a recording, `read.c` reads the words with their times (build it with `engine/tools/tools.h`), `main.swift` is the app's code around them and `measure.py` counts. The head of each file says how. To measure an older version, build `main.swift` with that version's sources.

Worth repeating with Russian meetings of three or more people, or when one of the two networks changes.
