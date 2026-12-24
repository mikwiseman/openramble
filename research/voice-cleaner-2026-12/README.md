# A cleaner that keeps only the owner's voice (December 2026)

Research. Nothing here is part of the app.

Voice 5.1 with Voice Lock still writes some words of other people and loses some of the owner's when others talk over the owner. [PS4](https://huggingface.co/TaurenMountain/PS4) is an open network (Apache 2.0 by its card) that takes a recording and ten seconds of one person's voice and gives back that person alone. Voice 5.1 then reads this cleaned sound. The new text counts only if the owner's voice is no less clear there than in the plain sound, and nothing is typed when Voice 5.1 hears nobody in the plain sound.

- `voice_cleaner.c`: PS4's network in plain C, 21 million numbers, one file. Against the original program the sound differs by less than one part in two thousand (-67 dB, the rounding of the 16-bit files it was compared with).
- `export.py`: brings PS4's weights into the order the C file reads.
- `speed.c`: times it. `.github/workflows/voice-cleaner-speed.yml` runs it on GitHub's Macs.

The weights aren't in the repository.
