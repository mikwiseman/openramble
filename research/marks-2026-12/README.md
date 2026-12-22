# Marks for text that comes without any (22 Dec 2026)

Voice 5 often writes hesitating English without a comma, a full stop or a capital "I", and one Russian
request in ten. Read English, read Russian and the other languages keep their marks. A model that writes them itself is the real answer;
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
- **When it runs.** The text is English or Russian (below) and ends in 5 or more words without a mark. Only that stretch
  is changed. Read text ends with a full stop, and so does the text of a model that writes its own
  marks, so for both the pass is off.
- **English** means two different common English words, or one short form such as "i'm", no letter
  outside ASCII, and one common word in twelve.
- **Taught words** keep the spelling the person gave, with no mark inside a term of several words.
- **"The index i"** keeps its small letter unless the model asks for a large one, by the word lists of
  `EnglishPronoun.swift`. No full stop falls between the letters of a name spelled out ("the at m").
- **Letters the alphabet lacks** (`ore_raw_text` in `ore.c`) are read as they are written, so "don't"
  is English and keeps its apostrophe whatever is added around it.
- Token ids come from the vocabulary. A model without the three marks is left alone.
- `ore_session_set_marks(session, 0)`, `ore-cli --no-marks` and `Engine::set_marks(false)` switch it
  off for measuring.

## Result

Public recordings only. Settings were chosen on one half and the numbers are from the other. Voice 5.1
Q4_K_M, the model of the phones, one guess (greedy), pure C kernels, x86-64.

**Long takes**: Earnings-22 calls, 118 clips from 40 calls. Marks are scored where the word before them
agrees with the reference. Precision / recall / F1 in percent.

| Clips | No mark at all | Sentence ends | Commas | Capitals | "I" large |
|---|---|---|---|---|---|
| The 50 it ran on | 42 → 1 | 67/5/10 → 88/81/85 | 88/4/8 → 74/56/64 | 91/79/85 → 90/91/90 | 3 → 11 of 11 |
| All 118 | 48 → 7 | 82/55/66 → 85/89/87 | 80/14/23 → 75/44/55 | 85/86/85 → 85/91/88 | 22 → 30 of 32 |

AMI headsets, 70 clips: it ran on 41, and 63 → 32 have no mark at all. With a beam of 4 it ran on 37.

**Short takes**: people who ask a bank for something in their own words (MInDS-14, English from the US,
Britain and Australia, 530 takes of up to 14 s), and 484 takes cut from the calls after 5 to 11 words,
in the middle of a sentence. A request is a finished sentence and wants its last mark. A cut one does
not. Each cell is how many takes got one from the pass.

| Words without a mark at the end | 5 to 7 | 8 to 11 | 12 or more |
|---|---|---|---|
| Requests, tuning half | 23 of 34 | 27 of 27 | 32 of 33 |
| Requests, held out | 14 of 17 | 11 of 11 | 9 of 9 |
| Cut, tuning half | 16 of 96 | 16 of 122 | 2 of 14 |
| Cut, held out | 6 of 48 | 7 of 53 | 0 of 5 |

So about one short cut take in seven gets a full stop it should not have, no more often than the model
writes one there itself (62 of 336 and 18 of 148 of the same takes). The rule for 12 or more words did
it to 2 of 19, too few to tell the two apart. The requests of 5 to 7 words that stay open have fewer
than two common words in them ("set up a joint account").

- **Words:** the same words in the same order, with the same times, in every clip of every set.
- **Read speech:** 1 of 191 FLEURS clips (English and Russian) changes. "It's worth half an hour to
  stroll about the intriguing village" gets the full stop that its reference has. The other 190 keep
  their text. On 80 of them the whole output was compared, tokens and times too, greedy and with a beam
  of 4: 79 are byte for byte the same.
- **Other languages:** 0 of 3,024 FLEURS sentences in 21 other languages with Latin letters pass for
  English, and 0 of 2,649 stretches of eight words from them. Of 4,476 MInDS-14 requests in 8 other
  languages 21 do, and all 21 are in English. Of the English texts 97 in 100 do from 8 words on, and 81
  in 100 of those with 5 to 7.
- **The clean-up after it** (`core/ramble-text`) never writes a mark twice: no doubled mark, no lost
  spoken command and no full stop left in a chat in 242 texts with four tones each. It takes out more
  "um", "you know" and "I mean", because the commas show where they stand.

**Cost**, processor time of one thread, the pass against everything else:

| Take | Words | Pass | Share |
|---|---|---|---|
| 5 s | 17 | 21 ms | 2.7% |
| 30 s | 79 | 112 ms | 2.1% |
| 5 min | 845 | 1,280 ms | 2.0% |

Nothing where it does not run. With AVX2 and SSE kernels the share is lower (2.0 and 1.5% for 5 s).

**Words shown while a person still speaks.** The iPhone and Android recognize the audio so far again at
each breath, with the whole engine, so the pass runs there too: 33 ms a look on average. In 14 call
clips with 44 looks, 382 words were shown a second time: 17 got a mark later than at the first look
and 4 lost one, so 9 of 30 looks changed a mark behind the last word. Without the pass 4 did. The
words themselves changed in 11 of 30. `ore_stream.c`, which no app uses, never takes back what it has
settled, and compares words without their marks.

The first version waited for 12 words. Its numbers, for Voice 5 Q8 on the same held-out clips: 42 of
118 call clips read again, sentence ends 81/76/79 and commas 72/54/61 there, and 81/65/72 and 69/49/58
with a beam of 4.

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

**Lifts of 6 and 4** were read next to 4 and 2 once more. Held out, they find more commas (65/76
against 74/56) and more sentence ends (83/95 against 88/81). Finished requests gain nothing: every one
that 6 and 4 end is ended by 4 and 2, but for one. Takes cut in the middle pay for it: 70 instead of
34 of 232 get a wrong full stop. And commas begin to fall inside phrases: "And, the, ivitra that was
acquired", "at least a flat, issue, into, into next year", "I was trying to use my um. Credit card
today". So 4 and 2 stay. The step that costs least is 5 and 2: commas 70/66, no more wrong full stops.

## Limits

- A take of fewer than 5 words stays as it is, and so does one without a common English word. The
  clean-up still gives both their first capital.
- A text that ends with a full stop is left alone, even if nothing before it has a mark ("And as i said
  rounded we have uh cash of just below five uh half a billion dollars."): 3 of 243 call clips.
- AMI people talk in fragments, and its texts mark few commas; about half of the added ones are not in
  the reference, though many read well.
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

## Russian

The same pass reads Russian since 23 December. Only three things are different: letters of two bytes, the
words by which a text counts as Russian, and a full stop that is lifted by 3 nats, not by 2.

**Real requests.** The 539 Russian ones of MInDS-14, people who speak to a bank in their own words. Of the
first 501, 46 have five words or more and no mark at the end. One of these is English and one lacks only
its last mark. The settings were chosen on 25, and the numbers are from the 19 others. The marks were
written by hand, by one reader, before the result was seen. Precision / recall / F1 in percent.

| 19 held-out requests | No mark at all | Sentence ends | Commas | Capitals |
|---|---|---|---|---|
| Before | 16 | 100/12/21 | 100/21/35 | 100/27/42 |
| With the pass | 5 | 100/62/76 | 75/79/77 | 91/67/77 |

"Моя карта не работает я не знаю почему" becomes "Моя карта не работает, я не знаю, почему."

**Computer voices.** Two Piper voices read 200 made-up sentences. 136 come without a mark at the end, far
more than from people. On the half that did not choose the settings: sentence ends 71/59/65, commas
75/65/70.

- **Words:** the same words in the same order everywhere, as in English. The Metal engine says the same: of
  1,254 more clips (SVQ, MWS, FLEURS and Apple's Milena voice) not one word changes, and the clips without
  any mark go from 86 to 26.
- **Numbers stay in one piece.** That run also found a fault: someone who reads out "пять шесть один ноль"
  pauses after each word, the pass put commas there, and the parts no longer became one number. So nothing
  goes between two words of a number, in either language. Of 219 Russian and 200 English clips this changes
  one each, "в девять. Тридцать" to "в девять тридцать" and "five, thirty" to "five thirty".
- **English:** 100 clips, text and tokens byte for byte as before.
- **Other languages:** Voice 5 knows two more with these letters. 0 of 960 Bulgarian and Ukrainian FLEURS
  sentences pass for Russian, and 0 of 2,008 stretches of eight words from them.
- **A text counts as Russian** when one word in twelve is one that Bulgarian and Ukrainian lack, or has
  "ы", "э" or "ё". 478 of the 512 requests with five words or more do.
- **A take that stops in the middle** often gets a full stop, and this is the weak side. Of 193 clips of
  the computer voices, cut at their longest pause, the model itself ends 90 with a mark. Of the 82 others
  that are long enough the pass ends 52. Many of these cuts are at the end of a thought, so not every one
  is wrong, but it is far more than in English (one in seven).
