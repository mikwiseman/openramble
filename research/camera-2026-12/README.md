# Can the camera help Ramble hear?

December 2026. A test, nothing of it is in the app. The rule was written before the first result: [RULE.md](RULE.md).

Two questions:

1. **Lips check the words.** Ramble hears a sentence and also reads the lips. Fewer wrong words in noise?
2. **Whose mouth is it?** No words are read. The mouth in the picture and Voice Lock together decide whether a word is the owner's.

The numbers of the open recordings come here when the deciding half has been counted.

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
