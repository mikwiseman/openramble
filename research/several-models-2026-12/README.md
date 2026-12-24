# Several models on one dictation (24 December 2026)

Voice 5.1 writes the dictation, and other models listen to the same sound and may correct it. This page
is about the machine under it: when the others read, how long a person waits, and what it takes in
memory and energy. Which words a helper may change is the rule in `SecondEar.swift`, not decided here.

## What was found

- **Several models in memory are no problem for the engine.** Each has its own file, mapped, and its own
  session on its own thread. Two and three of them side by side wrote exactly what each writes alone.
- **Running them at the same moment does not make it faster on a processor.** They take the cores from
  each other, and Voice 5.1 is then late too. On four cloud cores, 5 seconds of speech:

  | | until the last model is done |
  |---|---|
  | Voice 5.1 alone | 0.37 s |
  | then the Russian helper | 0.95 s |
  | both at once | 1.10 s, and Voice 5.1 alone is done after 0.90 s |
  | then a third model as well | 1.35 s |
  | all three at once | 1.45 s |

- **Asking the helper only when Voice 5.1 is unsure saves little.** Every word is at 0.98 or more in 16 of
  160 quiet Russian clips, 4 of 156 from cafés and none of 158 rambling ones.
- **Reading early is what helps.** Voice 5.1 already reads every pause and every finished piece while the
  person speaks. A helper that follows it is done, or nearly, when the key goes up in a pause.

## What was built

`EarlyReadings` in DictationCore: it gets the same events as the recognizer of the take, begins to read
when the first model is done with a stretch, reads one at a time, and gives a pause up when the person
speaks on. It knows nothing of languages or rules, so every helper can have its own.

The Russian trial uses it when it is told to, and otherwise does what it did:

| `defaults write is.waiwai.dictation secondEarPace …` | the helper reads | the text |
|---|---|---|
| not set (`atTheEnd`) | the whole take after the key, up to 30 s | as measured |
| `inPauses` | the whole take so far, in every pause, up to 30 s | the reading of the end, only earlier and with less quiet after the last word. Nearly always the same words, see below |
| `inPieces` | every pause and every finished piece for itself | put together from pieces, so a take may be of any length. **Another text than the whole reading**, not to be used before it is counted |

Both help only when the key goes up in a pause, about 0.4 seconds or more after the last word. If the
person said more after the last pause, the reading from that pause is out of date: with `inPauses` the
helper then reads the whole take anew and the wait is today's, with `inPieces` it reads the last piece.

**What the helper hears after the last word:** 0.36 to 0.47 seconds of quiet. The app looks at the sound in
blocks of 90 ms, and the fourth quiet block in a row starts the reading, which ends there. After the key
it hears all the quiet up to the key.

The price is reading more sound than was spoken. In the takes below a helper reads 1 time the take after
the key, 3.1 times in `inPauses` and 2.9 times in `inPieces`. Voice 5.1 reads as much today.

`how_takes_end.py FOLDER` says what this is worth on a person's own recordings: how often the key goes up
in a pause that was read, how often after more words, and the wait and the sound read for each of the
three ways. It prints no words and no names. Not run on real dictations yet; the takes below all end in a
pause because they were made so, and say nothing about it.

## Whole or in pieces

A first look for the direction, on a cloud processor: Russian FLEURS recordings (development part), joined to
takes with pauses inside and between the sentences, cut by the app's own `SpeechSegmenter`, once quiet and
once with other people talking 5 dB below. Read by Voice 5.1 and the helper, joined by the rule of
`SecondEar.swift`. Wrong words of 100:

| | Voice 5.1 | helper after the key | in pieces |
|---|---|---|---|
| 22 to 30 s, quiet (30 takes) | 4.2 | 3.4 | 3.6 |
| 22 to 30 s, people talking (30) | 19.7 | 15.7 | 14.2 |
| 45 to 75 s, quiet (10) | 7.5 | not asked | 5.0 |
| 45 to 75 s, people talking (10) | 23.3 | not asked | 15.7 |

- **In the last pause** (`inPauses`), the 54 shorter takes that had been read both ways: the finished text
  was the same in 49, and 8 words apart in the other five. Wrong words 3.8 against 3.6 after the key in
  quiet, 15.1 against 15.1 with people talking. In 33 recordings of one person each, up to 20 seconds,
  the helper wrote exactly the same words both ways.
- **In pieces:** no sign that it costs words, and long takes get a helper at all. The real count, on
  recordings the app really cuts, belongs to the work on pull request 286. Until then it stays off.
- The helper alone leaves out a fifth of the words of a take of half a minute read whole, and a tenth in
  pieces. The rule hides that: it only respells words Voice 5.1 has written.
- Limits: few takes, each made of several speakers, and either model may have met FLEURS in its training.

## On a Mac

Not measured yet. `engine/scripts/team-on-a-mac.sh VOICE EAR THIRD FOLDER` does it in about nine minutes
in a folder of its own: the wait for 5, 10, 20 and 30 seconds of speech in each arrangement, memory, and
the energy from the chip's own counters, once after the key and in every pause. Known so far from the
trial itself, on an M4 Pro with the helper after the key: 0.07 s more after 5 seconds of speech, 0.11
after 10, 0.33 after 30, and 15 to 46 MB beside the mapped file of 855 MB.

## What another helper would need from the engine

| kind of model | examples | to do |
|---|---|---|
| FastConformer with a transducer | Parakeet v2, v3, Ultra and what is trained from them | nothing, `ore_session_open` runs it today |
| Conformer with a transducer or CTC | GigaAM | done for GigaAM (`ore_ear.c`), a new converter for each other one |
| Conformer with a writing decoder | Cohere Transcribe | the encoder's own parts, and a decoder that writes word by word with a memory of what it wrote. Word times come from a CTC head of its own ([Cohere's page](https://docs.cohere.com/docs/transcribe)) |
| encoder in front of a language model | Granite, Qwen | a language model runtime, the largest piece of work |

A helper of the last two kinds writes one word after another, so its time grows with the words, and it
can't be stopped halfway with a use for what it has. Reading early helps those most.
