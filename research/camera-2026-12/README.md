# Can the camera help Ramble hear?

December 2026. A test, nothing of it is in the app. The rule was written before the first result: [RULE.md](RULE.md).

Two questions:

1. **Lips check the words.** Ramble hears a sentence and also reads the lips. Fewer wrong words in noise?
2. **Whose mouth is it?** No words are read. The mouth in the picture and Voice Lock together decide whether a word is the owner's.

## What came out

Voice 5.1 with Voice Lock on, wrong words of 100, people nobody chose anything with, read once. Ranges are what chance leaves (95%, whole people drawn).

| | Today | With the owner's lips | Somebody else's lips |
|---|---|---|---|
| Cafe, 516 takes of 258 clips | 19.1 | **13.8** (28% fewer, 22 to 33) | 20.6 |
| as loud as the voice | 27.3 | **19.0** | 28.5 |
| 5 dB quieter than the voice | 10.9 | **8.6** | 12.7 |
| Quiet, 258 takes | **3.6** | 4.1 (+0.5, -0.1 to +1.2) | 4.7 |

- **Lips in noise: works** (asked were 25% fewer). **Lips in quiet: doesn't pass** (allowed were 0.3 worse). So the camera may only help when the room is loud, or when somebody whispers.
- **Whispering:** the strongest hint. Four English sentences on a MacBook, one person: 27 of 59 words wrong, with lips 2. Twenty more sentences decide.
- **Whose mouth, the form of this folder: not sure.** With nobody but strangers talking 114.8 to 32.7 words a minute, 71% fewer, asked were 75% (382 takes of real AMI meetings).
- **English only.** The lip reader is for tests: its own paper names recordings given out for research only, so it can't ship.

The second round, with new people, Russian and the question of a reader of our own, is in [`night/`](night/README.md).

## The lip reader without Python

`reader/lips.c` is FLARE Large on the kernels of `engine/`, `reader/pack.py` writes its file (8 bits, 430 MB). It names the same next piece as the original in 103 of 104 places on five clips.

## One session on a real MacBook

`macbook/` counts what the camera adds to a session of the test app "Three Microphones" (`research/second-ear-2026-12/macbook`). It runs on the Mac
the sentences were read on. `setup.sh` downloads the open models once. After that nothing goes over the network: films and texts stay in the session's folder,
and only counts are printed.

```sh
./setup.sh                                   # once: about 6 GB while it runs, 1 GB afterwards
uv run session.py SESSION --films            # picture rate, face, delay between mouth and sound
uv run session.py SESSION --model openramble-voice-v5-Q8_0.gguf --speaker weight.bin
uv run session.py SESSION --model ... --speaker ... --under 3   # the session's own room made louder
```

| File | What it does |
|---|---|
| `face.py` | finds the face, cuts out lips and face, asks Light-ASD if this mouth makes this sound |
| `lips.py` | FLARE Large, the lip reader of Speechless: its best sentences, and how well a word fits the mouth |
| `join.py` | tries every way through the words that ear and lips heard, each word counted by sound and by sight |
| `mouth.py` | adds up mouth and Voice Lock, for the take and for each word |
| `engine.py`, `read.c` | Ramble's own engine from Python |
| `words.py` | how words are compared |

Models, none of them in this repository: [FLARE](https://huggingface.co/Anony94/FLARE-checkpoints) and [Speechless](https://github.com/andytyler/speechless) (MIT),
[Light-ASD](https://github.com/Junhua-Liao/Light-ASD) (MIT), Google's face landmarker (Apache 2.0). What FLARE and Light-ASD were taught on includes recordings
given out for research only, so the licences need another look before anything ships.
