# OpenRamble for Windows and Linux 0.52.3

- **Live recognition while you speak.** On longer takes, OpenRamble now detects natural pauses and transcribes finished parts in the background while you keep talking. When you release the key, only the final phrase still needs to be decoded, cutting key-up wait by more than half on multi-sentence takes.
- **Faster engine decoding.** The speech engine combines paired decoder matrix work and skips near-zero tail scores, reducing decode time while keeping identical words.
- **Modern Greek final sigma.** Words ending in lowercase sigma now write the final form `ς`, and custom dictionary terms in Greek match both forms.

Your voice and text never leave your computer.
