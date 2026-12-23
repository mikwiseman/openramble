# What Voice Lock costs, and what it still lets through

Night of 23 December 2026. Voice 5.1, 8-bit file (2e016d73…), engine of the main branch at 8a060112, one guess at a time as on the Mac. No training, no rented machine, no sealed clip. The rule was written first: [RULE.md](RULE.md).

Numbers are wrong words of 100. "Empty" is a take with speech that comes back without a word.

## In short

@@SHORT@@

## 1. The price in quiet Russian

On the sealed clips the lock took quiet Russian from 4.97 to 7.10, with 12 of 500 takes empty. Steering between a reading with the lock and one without it was meant to win that back. On open clips there is nothing to win back:

| Quiet Russian, today's engine | Takes | People | Lock off | Lock on | Empty, off / on |
|---|---|---|---|---|---|
| Project's development split (texts saved on 21 December) | 160 | @@P_PEOPLE@@ | 6.14 | 6.08 | 0 / 0 |
| Set A, Common Voice dev | @@A_N@@ | @@A_PEOPLE@@ | @@A_OFF@@ | @@A_ON@@ | @@A_EMPTY@@ |
| Speech-MASSIVE, people 5.1 was never chosen on | 456 | 38 | 6.45 | 6.74 (+0.29, -0.11 to +0.71) | 0 / 1 |
| Set B, read once for the verdict | @@B_N@@ | @@B_PEOPLE@@ | @@B_OFF@@ | @@B_ON@@ | @@B_EMPTY@@ |

The first two sets flatter Voice 5.1: all their Common Voice people are in the split that chose it. The third doesn't.

## 2. Where the price most likely comes from

`build_benchmark.py` keeps two recordings of a person as the voice sample, but only one if the person has just two (`min(enroll_per_speaker, len(utts) - 1)`). The sealed Russian comes from Common Voice's test part, where most people have very few recordings. The apps want 12 seconds of voice before the lock works at all.

The same 456 takes of the 38 new people, with one recording as the sample (2 to 8 seconds, middle 3.6):

| Sample | Engine | Wrong | Empty |
|---|---|---|---|
| lock off | today | 6.45 | 0 |
| 12 seconds or more | today | 6.74 | 1 |
| one recording | today | 8.57 | 11 |
| one recording | 19 December, when the 7.10 was read | 8.78 | 12 |
| *sealed set, for comparison* | *19 December* | *4.97 to 7.10* | *12 of 500* |

All 11 are one person, whose single recording of 2.3 seconds hardly resembles their other takes. With a proper sample the same person has one empty take. The likeness of a take to the sample decides:

| Likeness of the whole take | Takes, both samples | Empty |
|---|---|---|
| under 0.3 | 14 | 11 |
| 0.3 to 0.4 | @@L34@@ | @@L34E@@ |
| 0.4 and more | @@L4@@ | 0 |

This is a strong lead and not a proof. The sealed set could not be reached that night, so nobody has looked at how long its 12 samples are. That is the one check that would close it: wrong words and empties on the sealed set, apart for samples under 12 seconds and from 12 seconds up.

The engine is a small part. Since 20 December it tries an empty take again when the voice clearly is the owner's (`725eb5f2`). On 321 open takes the engine of the 19th left one empty that today's writes without a mistake.

## 3. Steering between the two readings

Tried on the first 140 clips of set A, on the letters' scores and on the encoder's output. Half way between the readings strangers come back: over the owner from 25 to between 33 and 83 wrong words of 100, and alone 13 to 158 words a minute. At 0.85 it is the lock as it is. The paper behind the idea (arXiv 2609.30476) trained its model for both readings, and got most of its gain from that. With no price to repair the idea is closed for Voice 5.1.

@@REST@@
