# Three listeners choose the sentence of a whisper

Somebody whispers in English beside people who talk. Voice 5.1 with Voice Lock knows whose voice it is and drops words. The English model writes
better and follows whoever is loudest. Instead of mixing their words, three whole sentences go on the table (Voice 5.1's with the Lock, its own
without it, the English model's), every listener says how likely it finds each of them, and a rule picks one. Nothing is made up: the text is
always one of the three, or nobody.

In the app: `SentenceTeam.swift` (the rule), `SentenceListeners.swift` (who is asked, and when), the switch "Compare whole sentences". In the
engine: `ore_score_frames` (the ear's chance of a whole text, summed over every way it can lie in the sound) and `ore_scribe_judge` (the English
model's chance of each word). `rule.py` is the rule in Python, `../../engine/tools/sentences_bench.c` measures the wait.

## What it brings

Wrong words of 100, 303 takes of 101 sentences whispered on films by 29 people, 28 December 2026. Computed rooms with a MacBook's measured
microphones and two colleagues who talk aloud, as loud as the whisper or 4 to 12 dB softer. All behind the small network that aims the
microphones.

| | beside colleagues | alone |
|---|---:|---:|
| Voice 5.1 with Voice Lock | 29.4 | 8.4 |
| the English model by itself | 39.2 | 2.9 |
| word by word (`TwoReaders`, the rule of 0.73) | 27.9 | 6.0 |
| **whole sentences (`SentenceTeam`)** | **24.3** | **6.0** |

- 13% fewer wrong words than word by word (4 to 22, drawn over whole people). Better in 39 of the 202 takes beside colleagues, worse in 4.
- Alone nothing is gained. A third of the wrong words there are one take that the network took for nobody.
- Where the Lock wrote nothing, word by word lets the English model write if it is sure, and it is often sure of a colleague's words: in 5 such
  takes that made more wrong words than silence. The sentences stay silent there.

## What it doesn't show

- The three numbers were chosen on these same takes. On halves of people that didn't choose them they did about as well, but only new people prove it.
- The rooms are computed and the whispers acted for films. A real room is still to come.
- The takes of the films are for measuring inside only. They aren't here, and neither are their words.

## What was left on the table

The same three judges get 17.7 beside colleagues when they may search together through many sentences instead of three. That takes seconds, not a
tenth of one. Of the 6 points in between, about 2.5 come back if the Lock offers its likeliest sentence from a small search instead of its first
thought, and about 2 more if the English model searches along.
