# Words lost and words invented (24 Dec 2026)

How often does Voice 5.1 leave out what was said, or write what nobody said, and what of it can the
engine repair without training? Three things could be repaired. All three live in `engine/src/ore.c`
and `engine/src/ore_decoder.c`.

## How it works

**A passage that stays blank after a cut** (`retry_clear_gaps`, `ore_read_passage`). Long sound is read
in pieces. After a cut the model can sit silent through seconds of clear speech. Its first word is there,
0.5 to 2 nats behind silence, and once it is written the rest follows with hardly a doubt: the same
22 s of a talk gave nothing or 72 words, depending on a tenth of a second in where the cut fell. So
a stretch of 2 s or more without a word at the start or the end of a piece is read again with a fresh
memory and a push of 0, 0.8, 1.5, 2.5 and 4 nats toward a first word, when the speech detector hears
speech at least half of the time and one clear voice speaks there. First in the frames that exist, then,
if that gives nothing, in the stretch encoded on its own. A reading counts when it has a word a second
(three at least, six are enough), covers half of the stretch, and the model is sure of it, 0.9 on average.
The gentlest push wins, unless a harder one brings three words more. A blank piece gets the same look.

**One clear voice** (`ore_clear_voice`). Without this sign the push also wrote 244 words more of what
strangers say in a pause (320 clips, Voice Lock off), where silence is right. One voice is nearly still
between its syllables, a crowd fills these moments: in lost speech the louder half of the 20 ms frames
lies 17 to 35 dB over the quietest tenth, in crowds 6 to 14. The line is at 15 dB. And the stretch must
not lie more than 12 dB under the piece it stands in: lost speech lies 5 dB under at most, a neighbour
heard through somebody's headset 16 and 18. Both compare the sound with itself, so a quiet person passes
like a loud one. Where the signs are missing everything stays as it was.

**Only at the edges of a piece** (`ore_passage_edge`). One clear voice can still be a stranger who speaks
alone while the owner pauses. Such words stand between two words of the owner, while the lost passages lie
where a piece starts or ends. Recordings under 10 s are left alone: of 4,325 ordinary ones the push changed
two, but where two people talk at once it wrote the other one in 24 of 292.

**The words beside it must be sure too** (`sure_beside`). Where one stranger talks over the whole take the
model is unsure of everything it writes, and the push then finds the stranger. In lost speech the words
beside the hole have 0.92 to 0.99 on average, in most of these takes 0.75 to 0.90. The line is at 0.9.

With Voice Lock nothing is pushed, because there such a voice is often a stranger, and in the talks
nothing was lost with it. With four guesses nothing is pushed either (see below).

**Words from noise** (`ore_words_hold`). They come almost only from the second look at a blank take, not
from the first reading. What this look finds is now read once more with silence weighing 2 nats more. A
word that was said stays, a word from a door or a cough falls away.

**An ending nobody said** (`ore_drop_timeless_tail`). When a recording stops inside a word, the model
sometimes finishes the sentence: "linked" became "linked to the bank". All pieces of such words stand on
one step and last no time. They are dropped from the first one the model is not sure of (0.8). The
closing mark stays.

## Result

Voice 5.1, 8-bit file, one guess (Mac, iPhone, Android, browser), quiet voices raised as the apps do, open
recordings. "Lost" are words in runs of three or more that the text leaves out.

| Long speech | words | lost, today | lost, repaired | wrong of 100, today | repaired |
|---|---|---|---|---|---|
| TED talks, validation (8), used to choose | 17,706 | 152 | 21 | 3.41 | 2.63 |
| TED talks, test (11) | 26,542 | 55 | 55 | 2.52 | 2.51 |
| TV monologues, "meanwhile" (64, an hour) | 10,415 | 265 | 11 | 8.10 | 5.84 |
| Dictation-like takes of 5 to 30 s (167) | 8,646 | | 79 words back | 2.67 | 1.76 |
| Cut in pauses as dictation does: TED validation | 17,706 | 56 | 24 | 2.93 | 2.73 |
| Cut in pauses as dictation does: monologues | 10,415 | 253 | 48 | 7.79 | 5.96 |

Of the 64 monologues nine get better and none worse (change -2.27, 95% between -4.35 and -0.58). They were
read blind with the first form of the push, but the last two signs were chosen with them, the TED talks and
the dictation-like takes in view. So the final form got three sets that nobody had read before:

| Blind, final form | words | lost, today | lost, repaired | wrong of 100, today | repaired |
|---|---|---|---|---|---|
| Ten whole French TEDx talks (116 min) | 16,905 | 46 | 16 | 9.48 | 8.96 |
| Two English earnings calls (58 min) | 7,682 | 7 | 7 | 6.70 | 6.70 |
| 36 Russian talks from YouTube (123 min, text by GigaAM v3) | 14,489 | 0 | 0 | 6.59 | 6.59 |

In French all ten talks get better and none worse (95% between -0.79 and -0.30): one passage of 32 words comes
back, and the rest are endings nobody said at the cuts ("en train de se faire" stood there six times, now never).
In calls and in the Russian talks the model loses hardly anything today, and the repair changes not one word.
The losses we found stand mostly in talks before an audience (applause, laughter, long pauses).

| Must stay as it is, Voice Lock off | takes | changed |
|---|---|---|
| Ordinary recordings: meetings, podcasts, far microphones, short replies, quiet rooms | 4,848 | 2, the two takes above |
| Strangers only, cafes, a stranger in the speaker's pause | 1,280 | 0 |
| A stranger before and after the speaker | 100 | 0 |
| Everyday sounds and quiet rooms (esc, esc2, open sounds) | 2,160 | 1, no new clip with words |
| A stranger over short takes (TalkOver) | 320 | 2, one with 24 words of the stranger |
| A stranger over the whole take, used to choose | 100 | 1, with the stranger's words |
| The same, fresh, the rule written before (at most 2) | 200 | 2, both with the stranger's words; wrong words 58.38 to 58.32 of 100 |

| Words from noise | clips | with words, today | with the check | right short replies lost |
|---|---|---|---|---|
| Everyday sounds (esc 1-800, open sounds) | 960 | 152 | 47 | 2 of 978 |
| Fresh ones (esc 801-2000) | 1,200 | 193 | 61 | |

| Endings nobody said (recordings that stop inside a word) | takes | invented words, today | without timeless tails |
|---|---|---|---|
| English | 234 | 89 | 20 |
| Russian | 300 | 54 | 33 |

No right word goes there. In 3,187 ordinary recordings 8 words go, none of them right.

The cost in time, one thread on a slow server: nothing that stands out from the noise of measuring on
ordinary takes, half a second to 2.3 seconds on the few takes where a passage comes back.

### Four guesses (Windows, Linux, the server)

They lose the same passages, and the push finds them there as well: 269 to 103 lost words in the
monologues, 39 to 18 in the TED validation talks. But of the 200 fresh takes with a stranger over the
speaker 4 got more of the stranger's words, 2 were allowed. So four guesses leave such stretches alone, as
before. The check against words from noise changes little there (22 to 21 of 960 sounds with words), and
timeless endings are dropped there too.

### The smaller file (Q4, iPhone, Android and browser)

One guess as well, but rounded harder, and it loses far more. The same 64 monologues (10,415 words):

| File | lost, today | lost, repaired | wrong of 100, today | repaired |
|---|---|---|---|---|
| 8-bit (Mac, Windows, Linux), 894 MB | 265 | 11 | 8.10 | 5.84 |
| 4-bit (iPhone, Android, browser), 489 MB | 720 | 439 | 12.56 | 10.07 |
| 4-bit, rounded with more care, 489 MB, not released | 257 | 54 | 8.26 | 6.45 |

The careful file is the work of another test of the same night. What the released 4-bit file still loses lies
mostly between two words of the speaker, up to 15 seconds long, where the signs for strangers keep the push
away. In the eight TED validation talks it is 184 to 28 lost words and 3.74 to 2.82 wrong of 100. On the 200
fresh takes with a stranger the push writes more of the stranger in 2, as with the 8-bit file, and so it does
with the careful file (wrong words 59.57 to 59.39 and 58.55 to 58.40 of 100). With the careful file a stranger
before or after the speaker changes nothing (100 takes), and two of the 167 dictation-like takes get 95 words
back, 92 of them right.

The check against words from noise works here too (87 to 26 of 560 sounds with words), but at 2 nats it
takes 4 of 322 right short replies, and even at 1 nat 4 of 686. The rule, written before, allowed 1 in 200.
So `isolated_doubt` leaves the 4-bit file as it was. The careful file writes on fewer sounds by itself (39 of
400, the released one 62, the 8-bit one 51), and the check would bring it to 11, but there too it takes 4 of
684 right short replies.

## What is still lost

- Passages between two words of the speaker (17 and 9 words in the TED test talks, 5 in the monologues):
  there the sign for strangers is stronger than the hint of a loss.
- A sentence in a podcast whose voice lies 13 dB over its quietest moments.
- In recordings under 10 s everything stays as before.
- Short replies: 33 to 48 of 500 English ones far from the microphone stay blank, 7 to 9 of 500 Russian ones.
- Small words such as "not": 531 of 574 are right (English 216 of 239, Russian 315 of 335), and most of
  the others are heard as another word. A sentence turned into its opposite is about 1 "not" in 100. No
  setting of the engine changes that.

## What did not help

- **A second look without Voice Lock at a blank take.** Of 116 blank takes in which the owner speaks it
  writes something in 18 and is right in 7. A voice check that lets 4 of these through lets through 78 of
  640 recordings with strangers only.
- **Filling the empty upper half of telephone sound** (mirrored from the lower half, or by a rectifier, or
  with noise). The best of four gave -0.57 wrong words of 100 on 240 made-up clips, and nothing on 700 real
  telephone recordings (MInDS-14: English 23.1 to 23.3, Russian 14.4 to 14.2). AirPods-like 16 kHz sound,
  very quiet sound and hum cost next to nothing today. The old 8 kHz band does (5.1 and 11.7 wrong of 100
  against 3.6 and 10.6), and so does a badly overdriven microphone (5.3 and 13.8), for which nothing was tried.
- **Reading the stretch again half a second later** to tell a stranger from the speaker: a stranger as loud
  as the speaker is read the same way twice.

The sounds of ESC-50 are CC BY-NC and were used for this measurement only.
