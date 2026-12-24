# Hands-free: does the take end when the thought ends?

Night of 23 December 2026. Today only the Mac can end a hands-free take by
itself, behind a switch that is off: two seconds in which no sample reaches 0.02
(`SilencePolicy`). Everywhere else the person taps once more.

Two mistakes are possible. The take ends while the person thinks, or it goes on
after the last word.

## How it is measured

Dictations made with the key held down carry the truth: the person let go when
the thought was over, so every pause before that was thinking. Each rule is
asked at each pause. Counted are the takes it would have cut and how long it
would have waited after the last word.

- `listen/` reads the takes with our own engine: loudness, the silences between
  words by the model's speech head, and the words before each silence.
- `turn.py` asks Smart Turn v3.2 (pipecat-ai, BSD-2, 8 MB, 23 languages) at each
  silence whether the thought is finished.
- `pauses.py` tries the rules and prints counts, never words.

Takes: the public part of LiveKit's end-of-turn set (CC BY 4.0, real calls), and
Mik's own dictations on his own Mac, where the sound and the words stayed.

## The bar, written before any dictation was read

A rule may work by itself, without a switch, if it cuts at most 1 of 100 held
dictations, with the upper end of the 95% interval at 3, and at 9 of 10 ends the
take is over within 4 seconds. A rule that cuts more needs the person to watch
it, and that is a remove.

## What came out

Night of 23 to 24 December 2026, Voice 5.1.

### Real calls

1,600 takes of LiveKit's set, 5.2 hours, English, German, Spanish and French.
Each is one turn of a conversation, so shorter than most dictations.

| Rule | Takes cut | 95% | Wait after the last word |
|---|---|---|---|
| today: two seconds under 0.02 | 1.6% | 1.1 to 2.2 | 2.0 s, or for ever: in 33 of 1,522 the room alone is loud enough |
| the speech head hears nobody for 2 s | 1.6% | 1.0 to 2.2 | 2.0 s |
| the same for 3 s | 0.4% | 0.1 to 0.7 | 3.0 s |
| Smart Turn: 2 s if finished, else 4 s | 0.8% | 0.4 to 1.2 | 2.3 s, 9 of 10 within 4.0 |
| Smart Turn and the words: 2 or 4 s | 0.6% | 0.2 to 1.1 | 2.5 s, 9 of 10 within 4.0 |

Smart Turn calls 87% of the real ends finished, and 41% of the pauses in the
middle too: people also stop to think after a whole sentence. So a plain three
seconds of nobody speaking does as well as a second model.

### A screen recording for an agent

Eight made-up screen recordings, each with one fault and a voice that says
"this one" and never its name. A fresh agent read the words, another the words
with the pictures that `RecordingPictures` chose.

| | Named what is broken | Pictures |
|---|---|---|
| words only | 0 of 8 | |
| words and pictures | 8 of 8 | 28 in all, 2 to 5 each |

This is in the Mac app: Share, For an AI app, and `openramble meetings get`.

The same rule on five real screen recordings, counted without looking at them:
24 pictures for a film of a minute (26 without the limit) and 24 for one of 33
minutes (63), 3 to 7 for three of 9 to 18 seconds. Reading the film took 1.4
seconds for the minute and 82 for the 33. So the words are copied at once and
say where the pictures will be.

### Held dictations, which decide it

643 of one person's dictations of three and a half days, 3.0 hours, English and
Russian, among them all of eight seconds and longer (460). They were read on
that person's Mac, and only counts left it. The history doesn't say which were
held and which hands-free, so all count as held.

| Rule | Takes cut | 95% | Of those over 15 s | 9 of 10 ends within |
|---|---|---|---|---|
| today: two seconds under 0.02 | 4.8% | 3.3 to 6.5 | 9.4% | 2 s, or never |
| the speech head hears nobody for 3 s | 2.8% | 1.7 to 4.2 | 6.0% | 3 s |
| the same for 4 s | 2.2% | 1.2 to 3.4 | 4.7% | 4 s |
| the same for 5 s | 1.1% | 0.5 to 2.0 | 2.6% | 5 s |
| Smart Turn and the words: 2 or 4 s | 2.5% | 1.4 to 3.9 | 5.1% | 4 s |
| the same: 4 or 8 s | 0.9% | 0.3 to 1.7 | 2.6% | 8 s |

**No rule passes the bar.** The 150 short takes that weren't read can't change
it: even if none of them is cut, four seconds cut 1.8%. Whoever thinks aloud
stops for longer than somebody in a call: 14 takes hold a silence of four
seconds, five one of eight. And it is the long rambles that would be cut, 8 of
the 83 over half a minute. Nor do the words tell: Smart Turn calls 32% of the
pauses of two seconds finished, and 18% of the real ends unfinished.

So a hands-free take goes on until the person ends it. Not built.

### In a café

120 takes of 60 readers (LibriSpeech), 6 to 14 seconds long. Two other people
talk all the time, 10 or 20 dB under the owner, and go on for nine seconds after
the last word (`listen/src/bin/cafe.rs`). The question is only if the take ends:
readers hardly pause, so this says nothing about cutting too early.

| Ends within nine seconds | Others 10 dB under | 20 dB under | Median wait |
|---|---|---|---|
| today: two seconds under 0.02 | 0 of 60 | 15 of 60 | |
| the speech head hears nobody for 3 s | 0 of 60 | 6 of 60 | 3.4 s |
| no new word for 3 s, Voice Lock off | 35 of 60 | 43 of 60 | 3.2 s |
| **no new word of the owner for 3 s, Voice Lock on** | **55 of 60** | **56 of 60** | 3.4 s |

So among other people only the words of the owner can end a take, not the sound.
The whole take was recognized at once here; the app would ask while it runs.

### A wrong word said again

The idea: select the wrong word, say it again, and it is replaced.

- It is rare. In 793 dictations of three and a half days one word was clearly
  said again after a miss, at most two (`again.py`, and a look at the pairs on
  the same Mac). A rule that did it without a selection, by likeness alone,
  would have replaced the wrong thing in at least three of five.
- A word on its own is harder than in a sentence. Of 274 lone words by many
  people (Speech Commands, 31 everyday words) Voice 5.1 wrote 79% right. Of 657
  rare words inside LibriSpeech sentences it wrote 91% right.
- Telling the engine "not this word" would not help: of 78 missed rare words,
  heard once more from the same reader, the same wrong word came back twice.
  (Those were cut out of another sentence, which is harder than a word said on
  purpose: 18% right.)

So the second try is less sure than the first, and it asks for the person's
hand and eye. Not built.

### The same words into a second window

`again.py` and a count of nearly equal takes in two apps within ten minutes: 0
of 764 dictations in three and a half days were spoken twice. On the Mac "Paste
last dictation" (Control, Command and V) already puts them into the next window
with one chord. Nothing to build.

### Dictating while muted in a call

Not tried in a real call yet. What is known on the Mac:

- Zoom, Teams and Meet mute themselves, not the microphone. Apple says of the
  mute that AirPods and an app share that it
  [is specific to the app and leaves the hardware alone](https://developer.apple.com/documentation/avfaudio/avaudioapplication/setinputmuted(_:)).
- Ramble opens the microphone beside other apps, without Apple's voice
  processing. The one report of an app that silences another
  [names two apps that both use it](https://developer.apple.com/forums/thread/751100).
- While Ramble itself recorded the microphone and the Mac's sound, 72 of 74
  dictations came through on one person's Mac, and 71 of the 74 in one long
  recording. That is one app, not two.

So there is probably nothing to build. The check takes two minutes with a second
person or phone in the call: mute in Zoom, Teams and Meet, hold the key, say one
sentence, and ask whether the call heard it. Once with the Mac's microphone and
once with AirPods, muted by their stem. A headset with its own mute switch is
silent for every app, and that is as it should be.
