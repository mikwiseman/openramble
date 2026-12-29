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

## What stays as it was

A take of up to half a minute from which nothing has left. The live words on the screen, which are the first microphone's. What follows a pause by
button. The end of a take over five minutes, which is read from its file.

## What to distrust

- Rooms are computed, and nobody speaks up in them the way people do.
- Every helper had all the time it wanted. How often one comes too late is a question for a Mac.
- 13 people chose the 8 and the 12 seconds.
- One word to this Mac at any moment of a long take opens it again for all of it, colleagues' words in the other pieces are left to Voice Lock.
