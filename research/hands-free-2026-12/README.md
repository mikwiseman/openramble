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
