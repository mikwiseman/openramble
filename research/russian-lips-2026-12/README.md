# A lip reader that also hears, for Russian

Switched off, and there is no model file here or anywhere to download. This folder and the engine's part are a draft for one person's own trial.

The reader is FLARE Large (`ore_lips`), taught Russian. Beside the pictures it gets what Voice 5.1's encoder made of the same take, one row of 1,024 numbers
for 80 ms, that is for two pictures. Four small layers carry it in: a norm, a matrix to two rows of 768 numbers, one matrix that adds them before the
18 layers and one that adds them after. The pictures' own part (`face.*`, `lip.*`) is untouched.

## In the engine

- A `flare-lips` file may bring `ear.norm`, `ear.two`, `ear.into` and `ear.tail`. Without them everything is as before, bit for bit.
- `ore_lips_set_ear()` hands over the rows of hearing, `ore_lips_encode_shut()` reads the take as if the eyes were closed.
- `ore_lips_two_write()` writes one sentence from both looks: the log chances of each next piece are joined, 0.6 of the open eyes and 0.4 of the closed ones.
- `ore_lips_two_sure()` says how sure the two looks are of a sentence that is known already.

## When its sentence may stand in for Ramble's

1. The face has to go with the voice. The closed eyes write what they hear. If open eyes, without any sound, don't find that sentence likelier than closed eyes
   without any sound do, by more than 0.1 (natural log) for each piece, Ramble's own sentence stays.
2. The two looks have to be surer of their own sentence than of Ramble's, by more than 6 (natural log of the whole sentence). Otherwise Ramble's stays.

## In the Mac app

`RussianLips` (DictationCore) holds the two rules and puts the reader's words into Ramble's marks and capitals. `OreRussianLips` (LocalASR) asks the engine.
The app looks for `LipReader/russian-trial/lips-ru.gguf` below its models in every dictation. Without that file, which nobody is offered, nothing of this runs.
With it the reader is asked only while "Read my lips" and "Only me" are on, for a take of at most 12 seconds that Ramble wrote in Russian words alone, and only if
a mouth was seen for half of it. Whoever dictates waits at most 6 seconds after the key. Later than that, or with any doubt, Ramble's own sentence is written.

Half of the work needs only the pictures, so it begins when the key comes up, while the recognizer still listens: the eyes, and the two looks without any sound.
The rest follows once the words are known. Four sessions of the engine share it, two at work at a time, and no look is taken twice. On a server's processor the
early start alone takes a little more than half off the time after the words are known, with the same numbers to the last digit for 15 takes, their own lips and
somebody else's.

On a MacBook with an M4 Pro, on battery and with other programs at work, twelve takes of 3 to 12 seconds were timed, the first version and this one in turns. After
the words were known the first version took 1.4 seconds for the take in the middle and 2.9 for the longest; this one takes 0.6 and 1.1. The early look takes 0.4
seconds of its own, 0.8 for the longest, while the recognizer works. The two haven't been timed side by side, and with the app at a lower priority on a busy Mac it
takes longer. Every sentence and decision was the same as on the server.

## The programs

`pack_ru.py` puts the taught reader and its pieces of words into the engine's file. `try_lips.c` reads takes that a graphics card has read before and prints the
engine's sentences, how sure it is, and how far its numbers are off. The takes are films of people and stay where they are.
