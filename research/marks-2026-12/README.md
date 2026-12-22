# Marks for English that comes without any (22 Dec 2026)

Voice 5 often writes hesitating English without a comma, a full stop or a capital "I". Read English,
Russian and the other languages keep their marks. A model that writes them itself is the real answer;
until then the engine puts them back, in `ore_restore_marks` at the end of `engine/src/ore_decoder.c`.

The model still hears where a mark belongs: there it is the second choice, a few nats behind writing
nothing. So the settled words are read to the model once more, over the encoder output it already has.

## How it works

- **The words are given, not guessed again.** After each word the pass asks whether `,` `.` or `?`,
  helped by a fixed lift, beats both silence and the next word on the frames between the two. A capital
  is chosen by comparing the large and the small spelling of the word's first piece. A mark takes no
  time, so word times stay as they are.
- **Checked letter by letter.** If the result differs from the first pass in anything but added marks
  and enlarged letters, the first pass stays.
- **When it runs.** The text is English (common English words, no letter outside ASCII) and ends in 12
  or more words without a mark. Only that stretch is changed. Read text ends with a full stop, and so
  does the text of a model that writes its own marks, so for both the pass is off.
- **Taught words** keep the spelling the person gave, with no mark inside a term of several words.
- Token ids come from the vocabulary. A model without the three marks is left alone.
- `ore_session_set_marks(session, 0)`, `ore-cli --no-marks` and `Engine::set_marks(false)` switch it
  off for measuring.

## Result

Public recordings only: Earnings-22 calls (243 clips, 79 calls) and AMI headsets. Settings were chosen
on 39 of the calls and on 108 AMI clips from other meetings; the numbers below are from the other 40
calls (118 clips) and from 70 AMI clips. Voice 5 Q8, pure C kernels, x86-64. Marks are scored where
the word before them agrees with the reference. Each cell is precision / recall / F1 in percent, on
the clips where the pass ran.

| Set | Pass ran on | No mark at all | Sentence ends | Commas | "I" large |
|---|---|---|---|---|---|
| Calls, greedy | 42 of 118 | 39 → 8 | 100/7/13 → 81/76/79 | 75/2/4 → 72/54/61 | 2 → 8 of 8 |
| Calls, beam of 4 | 39 of 118 | 38 → 8 | 100/8/14 → 81/65/72 | 67/1/3 → 69/49/58 | 3 → 10 of 10 |
| AMI, greedy | 63 of 70 | 63 → 32 | none → 78/16/26 | none → 50/51/50 | 8 → 30 of 30 |
| AMI, beam of 4 | 62 of 70 | 61 → 34 | none → 75/14/24 | none → 49/47/48 | 7 → 31 of 31 |

All 118 call clips together, greedy: sentence ends 75/61/68 → 76/86/81, commas 79/16/27 → 74/40/52,
capitals 80/80/80 → 78/87/82. "No mark at all" counts the whole set.

- **Words:** the same words in the same order in every clip of every set, with the same times.
- **Read speech:** the pass never ran on 271 FLEURS clips (English and Russian), so their text is byte
  for byte the same.
- **Other languages:** 0 of 2,619 FLEURS sentences in 21 other languages with Latin letters pass for
  English; 299 of 308 spontaneous English texts do.
- **Cost:** 30 to 50 ms of one core for a clip it runs on. Whole recognition took 1.1 to 3.6% more
  processor time in four runs on a busy machine: AMI greedy, AMI with taught words, the calls with a
  beam of 4, and two takes of 96 and 132 seconds. Nothing where it does not run.

## What else was tried

**A free second pass**, which guesses the words again with a lift for marks and is then aligned to the
first. F1 of any mark on the 42 tuning calls the pass ran on at that point; in brackets, clips where
the free pass wrote other words:

| Lift, nats | Guided | Guided, primed | Free | Free, primed | Free, primed, a mark takes no time |
|---|---|---|---|---|---|
| 2 | 41 | 53 | 38 (3) | 50 (10) | 46 (13) |
| 4 | 62 | 65 | 60 (8) | 62 (18) | 58 (20) |
| 6 | 65 | 65 | 64 (23) | 65 (24) | 52 (30) |
| 8 | 63 | 63 | 58 (33) | 53 (35) | 26 (38) |

The guided pass is as good or better at every lift, computes five tokens a frame instead of all
8,193, and cannot lose a word. Primed means that the model is told a full stop stood before the first word;
whole sentences as a primer did no better.

**Lifts**, guided and primed, on the tuning sets (46 call clips, 93 AMI clips). Precision / recall:

| Comma, stop | Calls: commas | Calls: ends | No mark | AMI: commas | AMI: ends | No mark |
|---|---|---|---|---|---|---|
| 3, 1 | 72/39 | 88/56 | 10 | 33/33 | 61/19 | 52 |
| **4, 2** | 70/50 | 92/89 | 2 | 30/43 | 65/26 | 35 |
| 4, 3 | 70/49 | 83/93 | 2 | 28/39 | 56/33 | 34 |
| 5, 2 | 65/56 | 92/89 | 2 | 28/50 | 71/26 | 25 |
| 5, 3 | 65/56 | 93/93 | 2 | 27/49 | 61/33 | 25 |
| 6, 4 | 62/65 | 86/93 | 2 | 26/55 | 67/48 | 18 |
| 8, 5 | 48/80 | 79/96 | 0 | 22/65 | 68/62 | 1 |

4 and 2 were chosen because a wrong mark is worse than a missing one. A larger lift for full stops also
puts more of them after clips that were cut in the middle of a sentence, comma lift 4: 7 of 44 at 1,
10 at 2, 14 at 3, 17 at 4 and 26 at 6. Without help the model does the same to 23 of the 78 cut clips
that the pass leaves alone.

## Limits

- A stretch of 8 to 11 words without marks stays as it is. The longest such ending in the read clips
  has 11 words, and lowering the limit would touch it.
- AMI people talk in fragments, and its texts mark few commas; about half of the added ones are not in
  the reference, though many read well.
- After a tail that was heard twice and kept as it was, the encoder output is no longer there and the
  pass is skipped.
- Metal hands the same encoder output to the same decoder, but these numbers are from the processor
  only.

## Repeat it

```bash
cmake -S engine -B /tmp/ore && cmake --build /tmp/ore --target ore-cli
ls "$WAVS"/*.wav > /tmp/ore/list
ORE_WHOLE=1 /tmp/ore/ore-cli dump "$MODEL" /tmp/ore/list 4 --no-marks | cut -f1,2 > /tmp/ore/without.tsv
ORE_WHOLE=1 /tmp/ore/ore-cli dump "$MODEL" /tmp/ore/list 4 | cut -f1,2 > /tmp/ore/with.tsv
diff /tmp/ore/without.tsv /tmp/ore/with.tsv
```

`$WAVS` holds 16 kHz mono WAV files, `$MODEL` is the `.gguf`. Each run ends with its encoder and decoder
time.
