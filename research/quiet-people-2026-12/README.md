# Who sits far from the Mac (December 2026)

A meeting in one room is recorded by one microphone. Does the page hold what the people at the far end of the table said?

Two AMI meetings ([CC BY 4.0](https://groups.inf.ed.ac.uk/ami/corpus/)), recorded by one microphone on the table (Array1-01), read as the app reads a meeting while it is being made. Of 100 words that people wrote down, so many were heard within a second of their place:

| | 0.79.1 | Now | Heard words without a match, before and now |
|---|---|---|---|
| TS3004b (6,462 words) | 32.4 | 72.0 | 13.1 and 12.2 |
| ES2011b (4,531 words) | 54.4 | 78.9 | 9.9 and 11.1 |

In two other meetings (IB4004, IS1008d) the people were loud enough: nothing was lost before, nothing is now.

## What was wrong

The recorder gives the model only what peaks at 0.02 or more. Half a table away a voice stays below that. 49.5 and 28.3 of 100 words of the two meetings stood in no piece at all. The sound was kept, the words were never looked for.

## What it is now

- **Quiet sound counts if it rises above the room.** The rule is the one for whispers (`QuietVoice`): two and a half times the quietest tenth of a second of late, never below 0.005, never above the old 0.02. Its other half, a twelfth of the loudest sound, is left out here: with somebody loud beside the Mac 28.6 of 100 words of ES2011b would be lost again. 2.6 and 0.4 of 100 words still stand in no piece.
- **The limit is found over a tenth of a second,** whatever a microphone delivers at a time. Over blocks of 512 frames pink hiss jumps 3.4 times above its quietest one, over a tenth 2.7 times and almost never. With small blocks the model wrote two Spanish sentences out of hiss. Now quiet hiss is not read.
- **In a call nothing changes.** For a minute after the other side played, sound below 0.02 stays out: it leaks from the loudspeakers, or it is a colleague at the next desk.
- **A sentence out of an empty room is left out.** Six such sentences ("Las tierras de la próxima caja negra.") had a mean certainty of 0.49 to 0.70. Quiet speech of four words or more had 0.84 or more in 152 pieces of the two meetings and 0.79 or more in 151 pieces of Russian (FLEURS, made as quiet, half of it with a made-up echo). 68 pieces of whispers, made from the same kind of speech with noise instead of the vocal cords, had 0.86 or more. The limit is 0.75. Only a piece with less than half a second of loud sound is asked. In the two meetings the rule left out nothing. Two words like "That's it." can be at 0.71, so short answers stay.

## Words out of nothing

Fifty minutes without anybody speaking to the microphone: four rooms of [DEMAND](https://zenodo.org/records/1227121) (kitchen, washing room, hallway, office) and white and pink hiss at three levels. Three ways to cut each.

| | Words in 50 minutes |
|---|---|
| 0.79.1 | 1, 3 and 1 |
| Only a lower limit | 19 |
| Now | 1, 6 and 2 |

What is left are single words like "Yeah", nearly all in pieces with a loud moment, which 0.79.1 reads as well.

Thirty everyday sounds of [ESC-50](https://github.com/karolpiczak/ESC-50) (keyboard, dog, rain, sneezing), each repeated for over three minutes and made so quiet that 0.79.1 doesn't read them: 53 words in 100 minutes, 40 without the sentence that is now left out. The same sounds somewhat louder, at 0.05, give 86 words in 0.79.1. So a keyboard in a quiet meeting can now write a "Mm" where it stayed out before.

## What this does not show

- Nothing was measured in a real room with a MacBook, whose microphones and noise suppression are different.
- No Russian meeting was measured, only read sentences made quiet.
- A meeting with people in the room and on the other side stays as it was, so quiet people in the room are still lost there.
- Windows and Linux still use the fixed limit.

## Doing it again

`live.swift` gives the pieces of a recording, `../who-said-what-2026-12/read.c` reads them, `heard.py` counts.
