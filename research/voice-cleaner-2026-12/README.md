# A cleaner that keeps only the owner's voice (December 2026)

Research. Nothing here is part of the app.

Voice 5.1 with Voice Lock still writes some words of other people and loses some of the owner's when others talk over the owner. An open network takes a recording and ten seconds of one person's voice and gives back that person alone. Voice 5.1 then reads this cleaned sound. The new text counts only if the owner's voice is no less clear there than in the plain sound, and nothing is typed when Voice 5.1 hears nobody in the plain sound. Takes in which Voice Lock's own marks hear nobody else aren't cleaned at all.

Two networks of the same shape were compared, BSRNN with ECAPA:

- WeSep, by the makers of WeNet (ModelScope `wenet/wesep_pretrained_models`, licence field Apache License 2.0; as ONNX: Hugging Face `yaleh/wesep-bsrnn-ecapa-onnx`). The better one here.
- [PS4](https://huggingface.co/TaurenMountain/PS4), WeSep taught further on real rooms (Apache 2.0 by its card).

Files:

- `voice_cleaner.c`: the whole thing in plain C, one file, no other library (Accelerate on a Mac). It learns a voice from ten seconds of it (6 million numbers) and cleans a recording (21 million), all at once or while it still comes in. Then it goes on from what it knows every two seconds, looks one second ahead, and only the rest is left after the last word. Against the original program: the voice -105 dB, the sound -98 to -129 dB.
- `export.py`: brings the weights into the order the C file reads. With `8` at the end the big blocks are stored in 8 bits: 31 MB instead of 110, and the C file opens both. On two takes the cleaned sound was 15 and 43 dB from the full one, so the words still have to be counted before that file is used.
- `speed.c`: times it with made-up weights. `.github/workflows/voice-cleaner-speed.yml` runs it on GitHub's Macs.

The weights aren't in the repository.
