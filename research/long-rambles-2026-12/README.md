# Rambles over half a minute beside louder colleagues

A MacBook has three microphones, and Ramble aims them at the person once the key is up. The small network that aims hears half a minute at most. So up
to 0.74 every take over 30 seconds, and every take from which a piece had already left for the recognizer (after 15 seconds, at a pause of 0.7), was
read from the first microphone alone. Nobody saw it in our counts, because their takes were short.

## Two losses

1. **Not aimed.** See above. This is the big one.
2. **Cut to the first words.** Voice 5.1's first listen sometimes stops in the middle of a long take, and its second listen finds the rest. By then the
   English text had been cut to the words of the first one: 41 of 104 words in one ramble. Now a first listen that leaves three seconds or more of loud
   speech without a word isn't the measure (`TakeWriting`). In 0.75.

## Aimed piece by piece

`AimedPieces` aims a long take on its way: a piece at every pause in which one leaves, and at the quietest place at least every 12 seconds, each heard
together with the 8 seconds before it. What was read once stays as it was read. The network makes every window as loud as the first microphone was in
it, which would raise a stretch in which only others talk, so every piece is brought to the loudness the take already has.

Practice, 13 rambles of 26 to 49 seconds, 1,081 words, colleagues 0 to 6 dB louder than the person, computed rooms, read from files on Linux through the
app's own parts with the real models:

| | wrong words of 100 |
|---|---:|
| 0.74, first microphone | 54.4 |
| pieces up to 25 s, each heard with all the network can hold | 21.0 |
| pieces up to 12 s, each heard with 8 s before it | **16.5** |
| the app as built: the same, but up to 30 s with nothing left yet as a whole, as before | **19.0** |

The worst that remain are takes in which Voice Lock hears nothing at all.

## The wait after the key

While the person speaks, the English model reads ahead. It followed the first microphone's sound, and `EarlyEnglish.matches` lets that work count only if
the take ends as the very same sound. An aimed take never does. So the first version threw all of it away and read the whole ramble again after the key,
in two or three pieces. Timed on an M5 Max (`asr-bench time-take --mics whole,aimed`, LibriSpeech read aloud, the middle of three):

| seconds of speech | first microphone | aimed in pieces, first version |
|---:|---:|---:|
| 10 | 280 ms | 278 ms |
| 20 | 482 ms | 479 ms |
| 35 | 471 ms | 752 ms |
| 60 | 510 ms | 982 ms |

Half a second is not the worst of it. The English text has 0.35 seconds after the first recognizer's. On a slower Mac those late readings would miss that,
and Voice 5.1's words would stand: the gain would be lost, and a count on files wouldn't show it, because there every reading gets the time it wants.

Now the capture hands out every stretch that is joined for good (`LiveSegmentEvent.joined`), once the take is too long to be joined as a whole, and the
English model starts again with that sound. After the key only the end is left. The words stay as good: 19.3 before and 19.0 after on the 13 rambles.

## A minute in which you say nothing

Up to half a minute the network that aims also says whether anybody spoke to this Mac, and where nobody did nothing is written. A take aimed in pieces has
such a sign for every piece, but nobody read them. All 13 practice people, 60 seconds of louder colleagues only: 0.74 wrote their words in 3 takes (30
words), the first version in 4 (77 words). In these takes every piece was surer than 0.996 that nobody spoke, and in none of the 73 aimed takes in which the
person speaks was every piece surer than 0.05. Now a long take is nobody's where every piece says so (`AimSigns.isNobody(_:of:firstWords:)`): read again, none of
the 13 takes writes a word.

## The count: 50 new people, read once

The people, the rooms, the limits and the counting program stood fixed before any of them was read. 50 people from free films, 127 stretches as they were
spoken in one piece (36 to 62 s and 18 to 29 s), the right words by Whisper large v3 turbo and Qwen3-ASR where the two agree. Voice Lock is taught with
14 seconds from another part of the film. Before is 0.74, after is commit 2ed2c957. Wrong words of 100, every word, against Whisper's text:

| | takes | 0.74 | aimed in pieces | fewer (over people, 95%) | people better, worse |
|---|---:|---:|---:|---:|---:|
| **over 30 s, colleagues louder** | 89 | 40.7 | **12.1** | 24.1 to 33.0 | 50, 0 |
| over 30 s, colleagues softer | 89 | 25.1 | **6.0** | 13.5 to 25.4 | 44, 2 |
| over 30 s, alone | 89 | 8.7 | **3.1** | 2.6 to 9.3 | 32, 6 |
| colleagues for 15 s, then the person | 38 | 48.9 | **18.3** | 23.6 to 37.5 | 35, 3 |
| 18 to 29 s, beside colleagues | 76 | 6.5 | 6.0 | 0.0 to 1.7 | 1, 0 |
| 18 to 29 s, alone | 38 | 2.5 | 2.3 | 0.0 to 0.7 | 1, 0 |

48 seconds in which the person says nothing beside louder colleagues, 100 takes: 0.74 wrote colleagues' words in 45 of them (753 words), now in none.

**Passed.** Against Qwen's text, without filler words and with Whisper's own normalizer the gain is the same (28.1 to 29.2 fewer in the first row), and no
limit against harm was touched. At the seams nothing doubles: of 100 words beside louder colleagues 24.7 were lost and 2.2 added, now 7.1 and 0.8.

Of the 89 long takes beside louder colleagues 4 came out with at most 5 wrong of 100 in 0.74, now 42. Ten still have over 30. Part of the gain alone in the
room is the repair of the second loss above, which 0.75 already has; the two were not counted apart. These 50 people are used up.

## Counted again with the versions people have

The table above compares 0.74 with a branch. So the same 50 people, sounds, words and counting program were read once more with 0.76.0 (f4013b21c) and
0.77.0 (f2a752680), each built from its own commit, with the models the app downloads and every helper in time. Nothing in Ramble was chosen on these people
in between. "Read my lips" is on, because it opens the three microphones in 0.77.0; the camera itself isn't asked while somebody speaks aloud, so the gain is
the microphones'. Wrong words of 100:

| | takes | 0.76.0 | 0.77.0 | fewer (over people, 95%) | people better, worse |
|---|---:|---:|---:|---:|---:|
| **over 30 s, colleagues louder** | 89 | 41.0 | **12.1** | 24.6 to 33.0 | 50, 0 |
| over 30 s, colleagues softer | 89 | 13.1 | **6.0** | 5.2 to 9.4 | 43, 2 |
| over 30 s, alone | 89 | 4.0 | **3.1** | 0.3 to 1.4 | 28, 8 |
| colleagues for 15 s, then the person | 38 | 49.8 | **18.3** | 24.5 to 38.4 | 35, 3 |
| 18 to 29 s, beside colleagues | 76 | 6.5 | 6.0 | 0.0 to 1.7 | 1, 0 |
| 18 to 29 s, alone | 38 | 2.5 | 2.3 | 0.0 to 0.7 | 1, 0 |

48 seconds in which the person says nothing: colleagues' words in 45 of 100 takes, now in none. Passed again, with every limit against harm. This holds for a
take that begins within a minute after the last one, see "Who gets it".

## Joined with 0.76

0.76 begins a take with one microphone and goes over to three about a second later. The channels then begin later than the take. Without care every
piece would have been read a second off, and "nobody spoke" would never have been true again, because no piece held the first moment. Now the moments stay the
take's (`RawChannels.begin(at:)`), the beginning stays as one microphone heard it, and the first piece answers for it, as in a short take.

## Who gets it

Aiming costs something: asking macOS for the three microphones takes most of a second, and other programs hear the MacBook 28 dB quieter while they
are there. So 0.77.0 asks for them only after a whisper, or while the lips are read. Whoever talked aloud beside others had one microphone again, and
nothing of the table above reached them. Ramble asks for them after a take, so none begins later, and after more than a minute's rest the first take has
one microphone. The numbers here hold for a take that begins within that minute.

Can one ordinary microphone tell? We said yes at first, and it was wrong. In our computed rooms the small network that aims said "a voice beside others"
in 132 of 132 takes beside colleagues and in 2 of 113 alone. In the real app on a Mac it then said so of all 8 people in a quiet room. Our rooms had made
the hum of an empty room 10 to 18 dB softer than a person alone, and 18 to 26 dB softer than colleagues. So the hum gave the answer away, in the lessons of
the network as in our count. 13 people of LibriSpeech, one sentence each, the hum set by hand, takes called "beside others":

| the hum lies under the voice by | alone, one microphone | alone, all three | beside colleagues, one microphone |
|---|---:|---:|---:|
| 14 dB | 0 of 13 | 0 of 13 | 11 of 12 |
| 24 dB (22 beside colleagues) | 2 of 13 | 0 of 13 | 36 of 36 |
| 34 dB | 13 of 13 | 12 of 13 | 36 of 36 |
| 45 dB | 12 of 12 | 12 of 12 | |

A soft hum laid under the sound before the network is asked repairs that for a voice: 18 dB under it, made with one line of arithmetic, 0 of 36 alone and
48 of 48 beside colleagues (12 people). It doesn't repair it for whispers: beside a louder colleague one microphone takes the colleague for the person, 5 of
25 practice whispers, as it did on the Mac. So nothing decides this from one microphone, and from 0.78 on whoever turns aiming on gets the three after every take.

Nothing else in Ramble goes by these two signs. The two that matter don't share the fault (12 practice whisperers, all three microphones, hum 6 to 45 dB
under the voice): "a whisper" for 45 of 48 whispers alone and 24 of 24 beside colleagues, "nobody spoke" for 47 of 48 takes in which the person is silent
beside colleagues, and never for a whisper. About an ordinary voice in a very quiet room it does say "nobody" now and then, which was known, and Ramble
catches it by how much of the sound is left (`AimSigns.isNobody`).

## What stays as it was

A take of up to half a minute from which nothing has left. The live words on the screen, which are the first microphone's. What follows a pause by
button. The end of a take over five minutes, which is read from its file.

## What to distrust

- Rooms are computed, and nobody speaks up in them the way people do.
- Every helper had all the time it wanted. How often one comes too late is a question for a Mac.
- 13 people chose the 8 and the 12 seconds.
- One word to this Mac at any moment of a long take opens it again for all of it, colleagues' words in the other pieces are left to Voice Lock.
