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
