# A cleaner that keeps only the owner's voice (December 2026)

Research. Nothing here is part of the app.

Voice 5.1 with Voice Lock still writes some words of other people and loses some of the owner's when others talk over the owner. An open network takes a recording and ten seconds of one person's voice and gives back that person alone. Voice 5.1 then reads this cleaned sound. The new text counts only if the owner's voice is no less clear there than in the plain sound, and nothing is typed when Voice 5.1 hears nobody in the plain sound. Takes in which Voice Lock's own marks hear nobody else aren't cleaned at all.

Two networks of the same shape were compared, BSRNN with ECAPA:

- WeSep, by the makers of WeNet (ModelScope `wenet/wesep_pretrained_models`, licence field Apache License 2.0; as ONNX: Hugging Face `yaleh/wesep-bsrnn-ecapa-onnx`). The better one here.
- [PS4](https://huggingface.co/TaurenMountain/PS4), WeSep taught further on real rooms (Apache 2.0 by its card).

What it brings, wrong words of 100 with Voice Lock on, voice samples of 12 s of voice, clips mixed by a computer unless it says otherwise:

| | Today | Cleaned |
|---|---|---|
| Stranger over the owner, English / Russian (160 / 158) | 12.7 / 23.1 | 7.8 / 16.9 |
| Real meetings, others over the owner, English (NOTSOFAR-1, 191 takes, 11 people) | 19.2 | 15.7 |
| Cafe, English / Russian (160 / 154) | 12.5 / 23.9 | 10.0 / 20.4 |
| Quiet, English / Russian (160 / 157) | 2.9 / 6.2 | 2.9 / 6.1 |
| Long dictation, strangers in the pause, English (160) | 7.0 | 5.9 |
| The same, Russian, Common Voice (143) | 17.0 | 16.6, **but 1.9 more left out** |
| The same, Russian, fresh, 11 sure readers (110) | 21.3 | 19.4, nothing more left out |

0.3 more left-out words were allowed. One row breaks that, so it isn't switched on: real dictations have to settle it. The people of the meetings helped to choose the check, so that row is a direction.

Files:

- `voice_cleaner.c`: the whole thing in plain C, one file, no other library (Accelerate on a Mac). It learns a voice from ten seconds of it (6 million numbers) and cleans a recording (21 million), all at once or while it still comes in. Then it goes on from what it knows every two seconds, looks one second ahead, and only the rest is left after the last word. Against the original program: the voice -105 dB, the sound -98 to -129 dB.
- `export.py`: brings the weights into the order the C file reads. With `8` at the end the big blocks are stored in 8 bits: 31 MB instead of 110, and the C file opens both. Counted on 182 takes with a stranger over the owner, the 31 MB file writes as well as the original program (wrong words of 100: English 7.07 and 7.20, Russian 12.87 and 13.29), so it is the one to use.
- `speed.c`: times it with made-up weights. On a Mac: `clang -O3 -mcpu=apple-m1 -ffast-math -DACCELERATE_NEW_LAPACK speed.c voice_cleaner.c -framework Accelerate -o speed && ./speed 10`.

The weights aren't in the repository.
