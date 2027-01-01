# What Voice Lock costs, and what it still lets through

Night of 23 to 24 December 2026. Voice 5.1, 8-bit file (2e016d73…), engine of the main branch at 8a060112, one guess at a time as on the Mac. No training, no rented machine, no sealed clip. Every rule was written before its numbers: [RULE.md](RULE.md).

Numbers are wrong words of 100. "Empty" is a take with speech that comes back without a word.

## In short

1. **More than half of the price in quiet Russian is a mistake of the test.** On the verdict set the lock took quiet Russian from 4.14 to 5.53, with 8 of 700 takes empty. In 4 of those 8 another person speaks than in the voice sample: one Common Voice account can hold several people. The lock was right to leave them out. Without such takes it is 4.18 to 4.75, and chance can explain the rest. On three other sets there was no price beyond chance. The sealed set shows the same two mistakes: with a voice sample of 12 seconds or more it is 4.36 to 4.26. The apps ask for more than that: 12 seconds of voice, pauses not counted.
2. **Steering between two readings is closed for Voice 5.1.** It brings strangers back long before it repairs anything.
3. **The real gap is a stranger who speaks alone.** On read sentences Voice 5.1 writes about one such take in six (244 of 1,460). In real meetings with headsets it writes five of six (696 of 830).
4. **A rule against that, with no second reading and no training, helps, at a small price.** In real meetings with 60 people nobody here had used, it cuts the stranger takes written from 420 to 147 of 480 and holds back none of the 480 the owners say alone. But on the project's development split one take of 160, with a stranger over the owner, makes that row 0.31 worse where 0.3 was allowed, so by this folder's own limit it is a miss. The judge of the night, whose limits were set apart from these, read it once on sealed clips and passed it (section 5). The measurements below predate its use in the apps.

## 1. The price in quiet Russian

| Quiet Russian, today's engine | Takes | People | Lock off | Lock on | Difference | Empty, off / on |
|---|---|---|---|---|---|---|
| Project's development split (texts saved on 21 December) | 160 | 107 | 6.14 | 6.08 | -0.06 | 0 / 0 |
| Set A, for choosing | 400 | 159 | 4.22 | 4.04 | -0.17 (-0.59 to +0.22) | 0 / 0 |
| Speech-MASSIVE, people 5.1 was never chosen on | 456 | 38 | 6.45 | 6.74 | +0.29 (-0.11 to +0.71) | 0 / 1 |
| **Set B, read once for the verdict** | 700 | 164 | 4.14 | 5.53 | **+1.38 (+0.05 to +3.10)** | 0 / 8 |
| Set B without the takes of another person | 695 | 164 | 4.18 | 4.75 | +0.56 (-0.14 to +1.58) | 0 / 4 |
| *Sealed set, read on 19 December, for comparison* | *500* | | *4.97* | *7.10* | *+2.13* | */ 12* |

By the rule set B says "there is a price". The first two sets and set B's Russian come mostly from Common Voice's development part, whose people are in the split that chose Voice 5.1, so they flatter it. Speech-MASSIVE doesn't.

### Another person under the same name

`tools/same_person.py` asks two speaker models that have nothing to do with ours (CAM++ and ERes2Net from 3D-Speaker) whether take and voice sample are one person. The line is the likeness under which 1 of 200 takes with sure labels falls. "Another person" needs both models to say so.

| Quiet Russian | Takes | By another person | Empty with the lock on | Of them by another person |
|---|---|---|---|---|
| Development split | 160 | 0 | 0 | 0 |
| Set A | 400 | 0 | 0 | 0 |
| Speech-MASSIVE | 456 | 1 | 1 | 0 |
| Set B | 700 | 5, from 3 accounts | 8 | 4 |

The line lies at a likeness of 0.43 and 0.46, from 963 takes; the middle of all is 0.77 and 0.83. By its making it also marks 1 of 200 right takes or fewer. Set B's four empty ones lie at 0.14 to 0.22 for the first model and 0.30 to 0.42 for the second.

The pitch agrees: in three of set B's empty takes a voice around 195 Hz speaks while the sample lies at 121 Hz, in the fourth it is 119 against 185 Hz. This was looked at after set B was read, so it explains the result and doesn't replace it.

### A poor voice sample costs the most

The same 456 takes of the 38 people of Speech-MASSIVE, with one recording as the sample (2 to 8 seconds, middle 3.6) instead of 12 seconds and more:

| Sample | Engine | Wrong | Empty |
|---|---|---|---|
| lock off | today | 6.45 | 0 |
| 12 seconds or more | today | 6.74 | 1 |
| one recording | today | 8.57 | 11 |
| one recording | 19 December, when the 7.10 was read | 8.78 | 12 |

All 11 are one person, whose single recording of 2.3 seconds hardly resembles their other takes. What decides is the likeness of the take to the sample. On the two samples together: under 0.3, 11 of 15 takes are empty; from 0.3 to 0.4, 1 of 35; above that none of 862. On set B: under 0.3, 6 of 11; from 0.3 to 0.4, none of 14; from 0.4 to 0.5, 2 of 45 (one person); above that none of 630, and there the lock costs +0.07 (-0.27 to +0.37).

`build_benchmark.py` takes two recordings of a person as the sample, but only one from people who have just two (`min(enroll_per_speaker, len(utts) - 1)`). The apps ask for 12 seconds of voice before the lock works at all, pauses not counted. The seconds in this report are seconds of sound, so a sample of "12 seconds" here holds 6 to 9 seconds of voice and is still poorer than what the apps want. The sealed Russian comes from Common Voice's test part, where most people have very few recordings, so both mistakes were likely there too.

### The sealed set has both mistakes

Counted by the judge of the night on one half of the sealed quiet Russian, after the verdicts were written down. Voice 5.1, today's engine, 233 takes of 208 people:

| Voice sample | Takes | Lock off | Lock on | Empty with the lock on |
|---|---|---|---|---|
| all | 233 | 5.23 | 7.37, +2.14 (+0.10 to +5.25) | 4 |
| 12 seconds or more | 113 | 4.36 | 4.26 | 0 |
| under 12 seconds | 120 | 6.11 | 10.51 | 4 |
| all, without three takes of another person | 230 | 4.72 | 5.53, +0.81 (-0.10 to +2.20) | 1 |

The four empty takes have a likeness to the sample of 0.13 to 0.27, and none of the other 229 lies under 0.38. In three of the four, CAM++ and ERes2Net both hear another person than in the sample (two accounts), in the fourth one of them does. English has no price: 2.81 off, 2.74 on.

So the published 7.10 is mostly a mistake of the test. This was looked at afterwards: it explains that number and doesn't replace it. A test that is made again needs samples of 12 seconds and a check of who speaks.

Since 20 December the engine tries an empty take again when the voice clearly is the owner's (`725eb5f2`). On 321 open takes the engine of the 19th left one empty that today's writes without a mistake.

## 2. Steering between the two readings

Tried on the first 140 clips of set A, on the letters' scores and on the encoder's output, nine constant forms. Half way between the readings strangers come back: over the owner from 25 to between 33 and 83 wrong words of 100, and alone 13 to 158 words a minute. At 0.85 it is the lock as it is. The paper behind the idea (arXiv 2609.30476) trained its model for both readings and got most of its gain from that.

## 3. A stranger alone

Nobody is there to compare with, and Voice 5.1 often writes the stranger down. Takes with words, lock on:

| Only a stranger speaks | Takes | Written today | First form | Second form |
|---|---|---|---|---|
| Read sentences, Russian: set A | 200 | 35 | 16 | 34 |
| Read sentences, English: set A | 200 | 27 | 16 | 26 |
| Read sentences, Russian: Speech-MASSIVE | 240 | 77 | 51 | 76 |
| Read sentences, Russian: set B | 250 | 37 | 20 | 35 |
| Read sentences, English: set B | 250 | 28 | 9 | 22 |
| Project's development split, Russian | 160 | 18 | not counted | 16 |
| Project's development split, English | 160 | 22 | not counted | 18 |
| **Real meetings with headsets, English: set C, 35 people** | 350 | **276** | 70 | 81 |
| **Real meetings with headsets, English: set D, 60 other people** | 480 | **420** | 69 | 147 |

The thread "Make Ramble know you in a day" saw the meetings first (144 of 160). Read sentences flatter the lock.

## 4. The rule against it

Hold a whole take back when the sound is clear and nothing in it resembles the owner. The likeness and the level are already there when the lock reads a take, and the third number costs about a millisecond. The model isn't asked twice.

| | First form | Second form |
|---|---|---|
| Likeness, mean of the three highest values | under 0.34 in the 1.6-second window | under 0.22 there *and* in the 0.64-second window |
| Loud against soft, 95th minus 10th percentile | from 22 dB | from 18 dB |
| 5 to 7.5 kHz against 300 to 3400 Hz | from -55 dB (not a phone-quality call) | the same |
| Chosen on | sets A and Speech-MASSIVE | sets A, B, C and Speech-MASSIVE |

**First form: failed on set B.** It held 18 of 2,010 owner takes (limit 1 in 200), 15 of them where a stranger talks over the owner. Those rows got 1.9 (Russian) and 1.3 (English) worse where 0.3 was allowed. Counted on set D afterwards, only to compare: it stops more strangers (420 to 69), holds 46 of 1,268 owner takes and makes the talk-over row 0.92 worse.

**Second form: passed on set D, missed on the development split, so not a pass.** Both sets were counted once, after the form was fixed.

| | Limit | Set D, 60 people | Development split |
|---|---|---|---|
| Stranger-only takes with words | a quarter fewer | 420 to 147 | 40 to 34 (shown only) |
| Owner alone, held | at most 1 in 200 | 0 of 480 | 0 of 320 quiet takes |
| A stranger over the owner | at most +0.3, bad end at most +1.0 | +0.20 (0 to +0.47) | Russian 0; **English +0.31** (0 to +0.99) |
| One short reply between two pieces of a stranger | the same | -2.65 (-5.75 to -0.41) | not in it |
| Café, pauses filled with others | the same | not in it | 0; Russian pauses +0.11 (0 to +0.33) |

The miss is one take of nine words. The limit was set beforehand and stays. The short replies look better than they are: the row improves because the stranger's words go, but 5 of 332 replies went with them.

All sets together, choosing and testing: 1 of 4,716 owner takes held when nobody talks over the owner, 7 of 1,239 when somebody does, and 485 of 940 written stranger-only takes stopped, nearly all of them in real meetings.

A take held by this rule stays in History with its sound alone. Only an explicit retry writes the words.

## 5. A second pair of eyes

The judge of the night counted the second form with limits of its own, fixed before the form existed, and read one half of the sealed clips once: 1,998 takes with the owner, 490 with a stranger alone.

| | Today | With the rule |
|---|---|---|
| One stranger alone, English, words a minute | 27.2 | 19.8 (-13.1 to -1.6) |
| One stranger alone, Russian | 12.4 | 11.2 (-2.5 to -0.1) |
| A stranger over the owner, English, wrong of 100 | 12.42 | 13.02 (-0.11 to +1.31) |
| A stranger over the owner, Russian | 28.32 | 28.47 |

It held 4 of 507 takes in which a stranger talks over the owner, two of them nearly or fully right today, and 0 of the 1,491 others. No row fell by the judge's limits: a pass. But all three sets lean the same way under a talking stranger, so the price is real: about 1 such take of 125. The judge also read 232 clips of set D with a reader of its own and got the same words in all of them.

**Very short answers and other languages**, looked at afterwards, on 720 more clips of the development split with the owner alone in them. The rule fires on 7, and today's lock already writes nothing in 6 of these.

| | Clips | The rule fires | Written today, held with the rule |
|---|---|---|---|
| One short answer, 1.5 to 5 seconds, quiet or noisy | 320 | 2 | 0 |
| Greek, quiet | 80 | 4 | 1 |
| English mixed with Spanish, German, French, or Russian and Greek | 320 | 1 | 0 |

The one new loss comes from a Common Voice account that seems to hold several people: two other speaker models hear somebody else than in the voice sample.

## 6. In the Mac app

On an Apple silicon Mac, with the app's own code, its speaker model and Voice 5.1, 84 clips of set D from 12 people (24 December).

| Voice sample | Strangers alone, held | Owner alone, held | A stranger over the owner, held |
|---|---|---|---|
| taken in one piece, as in this report | 36 of 48 | 0 of 24 | 0 of 12 |
| taught the app's way, in blended pieces of 3.5 seconds | 31 of 44 | 0 of 22 | 0 of 11 |

In one piece all 84 clips agree with the tools here. Taught the app's way five clips change sides, all of them strangers close to the limit of 0.22, and one person's sample was refused as too quiet. The strangers written went from 40 of 44 to 13. The check takes 0.5 ms in the middle and 1.25 ms at most.

All 12 samples hold less voice than the app wants, so they were marked as taught by hand. A person who really teaches the lock gives it more.

## 7. The owner far away or on a call

First form, set A's quiet takes changed on purpose (`tools/elsewhere.py`), 160 of each. Across a simulated room: none held. Phone-quality sound: 6 to 10 of 160 would be held by likeness and spread alone, more with a room on top, which is why the third condition is there. Real clips lie at -47 dB and above, phone-quality ones at -66 dB and below. In the real meetings of set C no clip was under the line. Real Bluetooth headsets were not tested.

## 8. Time

On this cloud computer, one thread, a take of about 8 seconds: 0.8 s for the likeness, 2.6 s for one reading. A second reading would have added those 2.6 s. The rule adds none.

## 9. Whole sentences in long takes

Another test had seen whole sentences missing with the lock on, the more the longer the take, in recordings joined from single ones. So here are takes of 10 to 30 seconds of one person alone, read with the lock off and on (24 December; the rule was written first). A lost stretch is four or more words in a row that stand in the first text and have nothing in their place in the second.

| | People | Takes | Lost stretch | Where the same person speaks |
|---|---|---|---|---|
| Unbroken, Russian books (LibriVox) | 49 | 250 | 1 | 1 |
| Unbroken, Russian talks (mTEDx) | 16 | 215 | 12 | 1 |
| Unbroken, English talks (TED) | 18 | 130 | 0 | |
| Joined from short pieces of the books | 28 | 60 | 0 | |
| Joined from Common Voice recordings of one account | 113 | 160 | 0 | |
| **The same 160 with a voice sample of 4 to 6 seconds** | 113 | 160 | **6** | 5 |

With a sample of 14 to 17 seconds of sound the lock loses hardly anything: 2 of 595 unbroken takes, and as many the other way round. Eleven of the losses in the talks are a second voice in one talk. The joints aren't the reason either. The short sample is: the same takes, only the sample changes.

How much voice the sample holds decides. By the app's own count, which leaves out every pause, these samples hold 5 to 15 seconds, 8 to 9 in the middle, about what the lesson of 0.69 gives; none of this was read with 12 seconds. The joined Common Voice takes once more, with samples made by the rules of that lesson:

| Voice in the sample | Takes | Lost stretch |
|---|---|---|
| 3 s, the least the lesson's first rule let through | 94 | 3 |
| 6 s, the least since f0bef98a | 89 | 1 (0 to 3.5 of 100) |
| 8.3 s in the middle, an ordinary lesson | 160 | 0 |

The rule of section 4 isn't stricter here. It holds three of the 595, all of that second voice, and today's lock writes nothing in them either.

This is read and prepared speech, no real dictation.

## 10. What was not checked

- The other half of the sealed quiet Russian.
- Beam search, which Windows, Linux and the server use. The rule looks only at the sound, so it holds the same takes there, but how many strangers are written may differ.
- Takes longer than about 15 seconds that the apps read in pieces. The rule looks at whole takes only and leaves those alone.
- Real meetings in Russian. All of them here are English, recorded with headsets twenty years ago.
- A person at a real desk with the app.

## How to run it

```
tools/build.sh OUT.so                           # the engine of this checkout as a reading library
python tools/pools.py; python tools/sets.py …   # clips from open recordings, sets A and B
python tools/meetings.py AMI_DIR sets/C         # real meetings; meetings_new.py makes set D
python tools/read.py SET 4 0 H-Quiet-RU H-Quiet-RU,H-Quiet-EN
python tools/rule.py SET --rule 0.34 22         # today's lock against the first form
python tools/rule.py SET --rule 0.22 18 --both  # against the second
python tools/same_person.py MODEL_DIR SET       # does the voice sample belong to the speaker?
```

Counts only are kept here. Clips, texts, voice samples and models stay out of the repository.
