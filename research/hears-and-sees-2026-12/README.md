# One model that hears and sees

Ramble's English model listens. FLARE reads lips. Until now each wrote a sentence of its own and a vote chose. Here the English model gets
what FLARE sees while it listens, picture by picture. 29 and 30 December 2026. **Alone it missed its line. Asked only where Ramble's own ears
disagree it passed.**

## What it is

Cohere Transcribe 2.0 as Ramble runs it, with the whisper lesson and Voice Lock in it, stays as it is. FLARE's encoder writes 768 numbers for
each of the 25 pictures a second. Small layers of our own, 11 million numbers, carry them into the English model: a norm and a matrix to 256 numbers,
six blocks over time, a small adapter beside every layer, nine pictures wide. They are the layers the engine had already for a smaller lip reader
(`engine/src/ore_scribe_mouth.c`); new is only the first step from 768 to 256.

They learned for five hours on one L40S from 134 hours of free talks, 930 recordings of 841 people: FOSDEM (CC BY 2.0 BE), media.ccc.de (CC BY 3.0
and 4.0), DebConf (its own licence, like MIT). Half of the voices were turned into computed whispers, and other talks were laid under them as
colleagues. Words came from the English model and were kept where a second recognizer agreed.

## What it brings

28 people who whisper on free films, 92 whispers in each computed MacBook room, three aimed microphones, a voice that Ramble knows. They had helped
to choose things before, so this is practice. Wrong words of 100:

| | quiet | softer colleagues | as loud | louder | as loud and louder | words written while the person is silent |
|---|---:|---:|---:|---:|---:|---:|
| Ramble's vote of 0.78 | 2.3 | 3.4 | 9.5 | 30.8 | 20.1 | 0 |
| the one model alone | 4.4 | 5.4 | 8.7 | 16.7 | 12.7 | 61 |
| as a fifth seat | 2.7 | 3.7 | 8.0 | 16.7 | 12.3 | 0 |

**Alone it missed.** The line, written before the lesson, allowed a quiet room 0.5 more wrong words and a silent person no more words than today's
English model (40). With somebody else's lips it falls to 27.9 beside colleagues, so it does use the lips.

**As a fifth seat** means: if the aiming network says that nobody spoke, or if the English reading and the one that follows the person's voice nearly
agree (`LipTeam.isNearly`), Ramble's own sentence stays. Otherwise the new model's goes in. 39 of 100 fewer wrong words beside colleagues (29 to 48), 23 people
better, none worse. That was found on these whispers after looking, so it got a rule of its own and one count on 47 other people by somebody
else: at least 20 of 100 fewer beside colleagues with a range above zero, quiet at most 0.5 worse, silence no more words. **Passed**, in both
ways of counting. Those people had been used once before, so there is no number here and none for the public: it is good enough to build and
to try. A number needs new people.

**Somebody else's face in the picture.** The same practice whispers with a stranger's film, 328 takes: in a quiet room the seat makes 9.0 of 100 wrong
where Ramble without a camera makes 5.2. Beside colleagues it is better than Ramble without a camera, 25.1 to 37.6, but far from its 12.4 with the right
lips. A guard for a mouth that Ramble doesn't know yet: the new sentence counts only if it shares at least 0.4 of its letters with what the lips
say by themselves. Then no stranger got in (0 of 70) and the person in 59 of 85, and beside colleagues 14.8 are left with one's own lips instead of
12.3. A mouth that Ramble knows needs no guard. 0.4 was picked on these takes, out of three. Nobody has tried a colleague who talks into the camera: there
lips and ear agree on the wrong person.

## In our own engine

An ORMOUTH1 file may say `"sees": 768` and bring `sees.norm.w`, `sees.norm.b`, `sees.w`, `sees.b`. Then `ore_scribe_mouth_dim()` is 768 and
`ore_scribe_set_mouth()` takes `ore_lips_enc` as the lip reader wrote it. Files without it work as before. In whole numbers of 8 bits the file has
11.6 MB instead of 43.5.

The same 396 practice takes, everything in the files the app runs, in plain C on a processor, against PyTorch on a graphics card with full numbers:

| wrong words of 100, as a fifth seat | quiet | softer | as loud | louder | as loud and louder |
|---|---:|---:|---:|---:|---:|
| graphics card | 2.7 | 3.7 | 8.0 | 16.7 | 12.3 |
| our engine, small files | 2.7 | 3.5 | 7.5 | 16.2 | 11.9 |
| our engine, and the app's own small lip reader in front | 2.7 | 3.4 | 7.7 | 16.3 | 12.0 |

347 of 396 takes have the very same words, 152 of 4,904 words differ, and no more of them are wrong. Silent takes stay empty in the seat.

On a Mac Studio (M5 Max, 64 GB, macOS 27.3.1), one more reading that follows the voice, middle of five in milliseconds:

| seconds of sound | voice only, graphics chip | with the lips | with the lips, processor alone |
|---|---:|---:|---:|
| 3 | 52 | 50 | 2,163 |
| 5 | 69 | 70 | 3,581 |
| 10 | 145 | 148 | 7,245 |
| 20 | 303 | 300 | 15,404 |

The lips cost nothing beside the voice. What the seat costs is the reading itself, and only in whispers where the two English readings disagree: 85 of 368
here, 51 of them beside louder colleagues. Chip and processor wrote the same words, 12 of 12. The whole program held 1.1 to 1.2 GB, of which the
English model's file is 1.0. A processor alone is too slow for it.

- The lip reader has to be the one it learned with, without a personal lesson worn. The file carries its mark (`ore_lips_model_mark`).
- It learned on pieces of 1 to 20 seconds and was counted up to 12.

## Through the app's own code

31 December 2026, one of GitHub's Macs, with the public files. The click on "Read my lips" downloaded the lip reader, the English model and
this file in 44 seconds. Then the app's face finder, lip reader, Voice Lock and English model read 14 sentences of one free talk (Corey Stephan,
"FOSS for the Professional Historian", FOSDEM 2021, CC BY 2.0 BE). They were turned into computed whispers, with another talk laid under them
twice as loud. Of 160 words were wrong, against what the English model writes for the clear voice: 85 following the voice alone, 37 with this file, and
42 with this file and lips that say another sentence. Spoken aloud and as loud as the other talk, 210 words: 4 without lips, 8 with them. There the
app's ears agree and nobody asks this file.

That shows that the parts work together, and no more. It is one person, and their talk is among those that the lesson was chosen from. 37 against 42 is too
close to say how much the right lips did here.

## Not known

Seconds on a smaller Mac than the one above. Real whispers at a desk: every room here is computed.
Talking aloud beside colleagues. Any language but English.

## Trying it at a real desk

`trial/` leads one person through ten minutes at their own Mac with Ramble 0.79.0 or newer: twelve made-up sentences, each whispered twice
while somebody talks on a phone beside them, once with the model and once without, in an order nobody sees. `trial.py` lays the file where Ramble
looks for it before a take and takes it away before the next one, reads from the Mac's own log whether the model was asked, counts the wrong
words, and takes the file out again at the end, also when its window is closed. What counts as a difference was written down before the first
whisper: five wrong words of 100, and two more sentences better than worse, or the other way round. Nothing leaves the Mac. The model's file
has to lie beside the script and isn't in this repository.

A `setting.json` beside the script brings another model, another language or other sentences; `SETTING` in `trial.py` names what it may say.

## The programs

`mouth_file.py` turns what PyTorch learned into the engine's file. `one-on-a-mac.sh` builds `one_bench.c` on a Mac and times readings with and without
the lips, with made-up rows, so it needs no film. Both need files that aren't in this repository.
