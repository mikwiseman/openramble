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

- **One helper at a time is enough.** The first count of the work on pull request 286 found nothing in a
  third model as a witness: one helper for each language. So the app has Voice 5.1 and at most one helper
  open, whatever the number of languages.
- **Asking the helper only when Voice 5.1 is unsure saves little.** Every word is at 0.98 or more in 16 of
  160 quiet Russian clips, 4 of 156 from cafés and none of 158 rambling ones.
- **Reading in the pauses saves next to nothing.** Voice 5.1 reads every pause while the person speaks, so a
  helper could follow it and be done when the key goes up. Built, counted on real dictations and taken out:
  the key goes up so soon after the last word that the helper isn't done, or something was said after the
  last pause. And it reads two to three times the sound.
- **Reading finished pieces can bring length, not speed.** A take of more than 30 seconds has no helper today,
  because read whole it loses too many words and lets the person wait. Piece by piece both go away.

## What was built

`EarlyReadings` in DictationCore: once a take is longer than 30 seconds, a helper reads its finished pieces,
each one once, as soon as Voice 5.1 has written it. When the key goes up only the last piece is left, 0.1
to 0.3 seconds on an M4 Pro by the speeds below, however long the take is. It knows nothing of languages
or rules, so every helper can have its own.

The Russian trial uses it with `defaults write is.waiwai.dictation secondEarHearsLongTakes -bool YES`. It is
off until it is counted on real dictations of that length.

On 88 joined takes of 20 people the first form failed: wrong words fell from 20.21 to 17.08 of 100, but 0.31
more were left out, at worst 0.65 where 0.30 is allowed. In pieces the helper drops small words. Where Voice
5.1 has "и в магозин" it has "магазин", and that is one place. So in pieces each of its words now stands only
for the word it sounds most like, and the others stay (`SecondEar.withoutLosses`). With that step, written
down before its count: 16.89 wrong, 0.06 fewer left out, at worst 0.03 more. With people talking behind (81
takes) 13.04 became 10.69. It was made for this fault and counted on the same takes, so fresh ones decide.

Up to 30 seconds nothing changes: one reading of the whole take, after the key, and the rule without the step.

`how_takes_end.py FOLDER` says what each way is worth on a person's own recordings: how often the key goes
up in a pause that was read, the wait, and the sound read. It prints no words and no names.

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

- **In pieces:** no sign that it costs words, and long takes get a helper at all. The real count, on
  recordings the app really cuts, belongs to the work on pull request 286. Until then it stays off.
- The helper alone leaves out a fifth of the words of a take of half a minute read whole, and a tenth in
  pieces. The rule hides that: it only respells words Voice 5.1 has written.
- Half a second more or less quiet at the end changed what the helper wrote in 18 of 54 of these joined
  takes, and in none of 33 recordings of one person.
- Limits: few takes, each made of several speakers, and either model may have met FLEURS in its training.

## On a Mac

Not measured yet. `engine/scripts/team-on-a-mac.sh VOICE EAR FOLDER` does it in about four minutes in a
folder of its own: the wait for 5, 10, 20 and 30 seconds of speech in each arrangement, memory, and
the energy from the chip's own counters. Known so far from the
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
can't be stopped halfway with a use for what it has.
