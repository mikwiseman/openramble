# Listening again when unsure

In a noisy room Voice 5.1 writes other words when the same sound comes a little changed, and its own sureness tells which text is better. So a
dictation it was not sure of is heard two more times, and one of the three texts stays. Nobody has to do anything, nothing is trained, and
the model file is the same.

## The rule in the engine

`listen_again` in `engine/src/ore.c`, switched on by `ore_session_set_listening_again`.

1. How sure: the mean over the pieces of a text of the logarithm of their confidence. At -0.02 or above the first text stays, with no second listen.
2. The second listen gets the sound 7% slower, the third gets it as from a shorter throat (the mel filters sit 6% higher).
3. The surest text stays. A text loses 0.2 times the part of its words that the other two heard otherwise.
4. Every listen takes as long as the first. If two more do not fit into the time the app allows (300 ms), one does or none.
5. A file that `openramble-cli` reads, and any file longer than half a minute that goes through `FileTranscriber`, is heard once (`OreAdapter.listeningAgain`). Thirty seconds
   of it take 134 ms, so two more listens are right at the limit: in 22 runs the same three minutes came out in three ways, and they took 3.8 s instead of 1.8. What it
   would bring for pieces of half a minute was not measured. Recorded meetings and files imported in the app are cut before, and their pieces keep the limit of a dictation.

Only for dictations that the engine reads in one piece. Live words while someone still speaks are heard once.

## Numbers, 23 December 2026

Clips of `crowded-rooms-2026-12`. The rule and its numbers were chosen on 240 clips, then written down, then read once on clips not used for choosing:
wrong words of 100, and in brackets the 95% range over people.

| Not used for choosing | clips | unsure | heard once | with the rule | change |
|---|---|---|---|---|---|
| Café, English | 100 | 63 of 100 | 13.30 | 11.44 | -13.9% [-25.7, -4.9] |
| Café, Russian | 100 | 56 of 100 | 22.64 | 20.57 | -9.1% [-15.4, -3.2] |
| Quiet, English | 100 | 14 of 100 | 3.26 | 3.26 | 0 |
| Quiet, Russian | 100 | 5 of 100 | 6.06 | 5.96 | -1.7% [-10.3, 0] |
| **Voice Lock on:** people talk over the owner, English | 60 | 55 of 100 | 11.91 | 10.78 | -9.5% [-18.1, -2.9] |
| People talk over the owner, Russian | 60 | 55 of 100 | 21.52 | 19.94 | -7.4% [-23.4, +1.4] |
| Café, English | 60 | 52 of 100 | 11.80 | 11.45 | -2.9% [-10.7, +1.1] |
| Café, Russian | 60 | 50 of 100 | 21.80 | 19.47 | -10.7% [-32.5, 0] |

Both cafés without the lock: -11.6% [-17.7, -6.1], 26 people better and 6 worse. All four rows with the lock: -7.6% [-14.7, -2.9], 16 better and 3 worse.
Those rows come from the lab's separate listens. The finished engine on the same 240 clips with the lock: 15.19 to 14.14, -6.9% [-11.6, -2.8], 19 better and 6 worse.

**Windows and Linux** search with a beam of four, whose confidences are probabilities and fall 3.75 times faster, so the engine divides by that
(found on the choosing clips). On 240 clips not used for choosing: both cafés 14.99 to 13.68, -8.7% [-16.6, -3.0], 12 people better and 2 worse;
quiet rooms 4.02 to 3.96.

**In real rooms the gain is small.** Meetings with one microphone on the table and people talking into each other (AMI, the array's first microphone; nothing was chosen on
them), wrong words of 100:

| people | utterances | words | heard once | with the rule | fewer |
|---|---|---|---|---|---|
| 16 | 224 | 3,995 | 11.66 | 11.21 | 3.9% (0.3 to 7.6) |
| 21 others | 252 | 4,442 | 12.58 | 12.63 | none (4.0 fewer to 5.4 more) |
| 79 others | 260 | 4,516 | 14.99 | 14.48 | 3.4% (0.0 to 6.9) |
| all 116 | 736 | 12,953 | 13.14 | 12.82 | 2.4% (0.1 to 4.7) |

The first row was counted through the engine and missed its bar of 5%; the others with the lab's three listens. So the 12 of 100 belong to strangers talking over a clean voice,
and nobody should promise them for every room.

The first written bar (at least 5% fewer wrong words in cafés with the range below zero, quiet rooms not worse) was read with six listens, which gave
-12.9% [-19.8, -6.3]. The engine has three, because those give nearly all of it for half the time.

## How long a person waits, and how often

Worked out, not measured in the apps: which listens fit is the engine's rule (at most 300 ms more) with the measured time of one listen, on an M4 Pro
(53 ms for ten seconds of speech, 134 ms for thirty; `research/ore-bench-2026-12`) and on a hosted Windows machine with four threads and AVX2 (391 ms for eight seconds). The
clips are 3 to 20 seconds long, 6 to 7 in the middle. All with the clips not used for choosing.

| | dictations that wait at all | those wait longer by, in the middle | 95 of 100 under | the longest | wrong words of 100 |
|---|---|---|---|---|---|
| Mac, café | 60 of 100 | 68 ms | 128 ms | 169 ms | 16.63 to 14.70 |
| Mac, quiet room | 10 of 100 | 51 ms | 80 ms | 82 ms | 4.25 to 4.21 |
| Windows, café | 31 of 100 | 225 ms | 278 ms | 282 ms | 14.99 to 13.85 |
| Windows, quiet room | 17 of 100 | 204 ms | 281 ms | 283 ms | 4.02 to 3.96 |

- For anything longer the limit holds: a Mac hears half a minute two more times within 300 ms, the Windows machine hears nothing longer than about five and a half seconds a second time once the key is up.
- Windows and Linux already hear the pieces of a dictation in its pauses, while the person still speaks. Nobody waits for those, so there the limit is a quarter of the
  piece's length instead (`ore_session_set_awaited`), which leaves out only processors that could not keep up. The moment the key goes up, the 300 ms count from there, and a listen
  that needs more is given up. This part is tested with made-up models, not yet timed on a real computer.
- An iPhone and an older Intel Mac were not worked out.

## When nobody speaks to it

A take with nothing written in it is never heard a second time, so words can't appear out of silence. What could go wrong is a take where the first listen
already wrote something. With no time limit:

| recordings | something written | of these unsure, heard three times | words, heard once | words, with the rule |
|---|---|---|---|---|
| 160 with only strangers talking, English, Voice Lock on (14.5 min) | 22 | 5 | 278 | 278, the same texts |
| 160 with only strangers talking, Russian, Voice Lock on (14.5 min) | 17 | 5 | 156 | 156, one name spelled differently |
| 160 with sounds and no speech, Voice Lock off (16.4 min) | 26 | 26 | 46 in 10 takes | 45 in 7 takes |

"Mm" and its kin are not counted as words. The strangers' words that Voice Lock lets through today stay as they are: the rule neither helps nor harms there.

## What gave nothing

- Voting word by word between the listens, and joining what the encoder heard in them, before a text is written: no better than keeping one whole text.
- 7% faster, a longer throat, the sound moved by 40 ms, each beside the two that stayed: some rows a little better, others a little worse.
- The 0.2 for contradicted words helped on the choosing clips (cafés 14.18 and 21.24 without it, 13.76 and 20.44 with it) and made no difference on the others.
- A learned judge of the three listens. The best of the three every time would take another 10 of 100 wrong words out of the cafés, so a row of weights on the
  640 numbers of each word was taught which words are wrong (752 recordings of 285 people, free sound, other noises than the tests). It knows better than the model
  itself (AUC 0.885 against 0.844), but choosing whole listens with it changes nothing, and taking the better piece wherever two listens differ gave 1.4 of 100 fewer
  in the cafés of the last test (range 5.0 fewer to 2.6 more; the bar was 4) after 5.6 and 8.6 in English while choosing. Not built.
- Other sounds for one more listen, on the choosing clips (both cafés 17.10 with today's two): the noise turned down 16.79, only what a telephone carries 17.39,
  no low rumble 17.87, brighter 18.14. In place of one of the two, each is worse.
- The person's own earlier words as the judge (real rooms, 148 unsure takes of 37 people, about 3,150 earlier words each, typed out by people): 23.98 against
  23.08 with today's choice, and no setting was better than today.
- Hearing each person in the way their earlier dictations were heard surest (slower, faster, filters up or down; 12 earlier takes choose, 255 later ones count, 17
  people): 12.44 against 12.27 as today, 6 people better and 9 worse.
- A price for writing nothing (`ore_session_set_blank_bias`), since most of the mistakes in the cafés are words left out. On the choosing clips 0.5 makes the
  cafés 15.55 and 22.66 instead of 15.34 and 22.35, 1 makes them 15.97 and 22.82, and as one more text beside the other listens it takes away part of their gain.
- A search with a beam of four on the Mac as well: the same as its one path, on 480 clips.
- A notebook of moments from the person's earlier, corrected dictations that the model looks up while it writes (20 people, ten settings): 6.58 without it, 6.58 to 6.80 with it.
- Something in front of very short dictations (0.6 to 4 seconds, 200 clips, 20 people), today 19.65: the person's own voice 25.48, a stranger's 26.17, the same dictation
  twice 29.65.
- Cutting away the quiet around the talk, by loudness, before the model hears it: 16.06 to 15.03 in 124 Russian voice messages with four seconds of quiet each
  (range 14% fewer to 1% more), 29.09 to 28.06 in 216 moments of meetings where nobody talks for two seconds before the sentence (3.5% fewer, range 0.6 to 8.3; the
  bar was 5), nothing in 151 real dictations. Not built; people who hold the key and think first would be the next test.
- Remembering the microphone's sound from the person's earlier dictations instead of measuring it in each one: 15 to 48% more wrong words.
- Letting the word part of the model read the end of the previous dictation first: 3 to 268% more wrong words.

## What to know

- The cafés are made up: a clean voice and four other people talking, with the echo of simulated rooms, as loud as the voice or 5 dB below it. Real cafés were not measured.
- Russian numbers move by several points with other clips, since a hundred clips hold a thousand words.
