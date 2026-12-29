# Apple's two speech models in macOS 27

[Benchmark design and source data](../README.md) · [Ramble 0.76.0 on the same suites](voice-v5.1-engine-0.76.md) · [Counts of the first four suites](apple-macos-27.json) · [The program](../read_apple.swift)

macOS has two speech models that every app may use. Both read our sealed suites once, on 29 December 2026: five in English and three in Russian, which SpeechTranscriber doesn't know. The rule was written before the first clip.

| Suite (500 clips each) | DictationTranscriber | 95% interval | SpeechTranscriber | 95% interval | Better of the two | Ramble 0.76.0, Only me on | Ramble 0.76.0, Only me off | With it, Ramble is | Without it, Ramble is |
|---|---:|---|---:|---|---:|---:|---:|---|---|
| `CR-TalkOver-EN` (wrong words of 100) | 83.46 | 80.0 to 86.6 | 77.74 | 72.7 to 83.1 | 77.74 | 12.45 | 75.37 | ahead | level |
| `CR-TalkOver-RU` (wrong words of 100) | 79.41 | 76.9 to 81.8 |  |  | 79.41 | 26.23 | 81.95 | ahead | level |
| `CR-Ramble-Pause-EN` (wrong words of 100) | 36.00 | 31.9 to 40.7 | 33.43 | 29.8 to 37.3 | 33.43 | 5.97 | 27.86 | ahead | ahead |
| `CR-Bystander-EN` (a stranger's words, each minute) | 133.82 | 119 to 150 | 152.20 | 148.3 to 156.1 | 133.82 | 25.74 | 154.41 | ahead | behind |
| `CR-Bystander-RU` (a stranger's words, each minute) | 67.88 | 63.6 to 71.6 |  |  | 67.88 | 14.79 | 86.67 | ahead | behind |
| `CR-Pause-EN` (the crowd's words, each minute) | 9.50 | 7.4 to 11.9 | 84.18 | 78.5 to 89.7 | 9.50 | 3.81 | 41.54 | ahead | behind |
| `CR-Pause-RU` (the crowd's words, each minute) | 4.32 | 3.3 to 5.5 |  |  | 4.32 | 3.96 | 38.03 | level | behind |
| `H-Quiet-EN` (wrong words of 100) | 11.94 | 11.0 to 13.0 | 3.90 | 3.3 to 4.5 | 3.90 | 2.61 | 2.61 | ahead | ahead |

Lower is better everywhere. Ramble's numbers are [today's reading](voice-v5.1-engine-0.76.md) with the engine of 0.76.0, on the same clips. The last two columns compare Ramble with the better of Apple's two, clip by clip: "ahead" and "behind" are certain to 95%.

**What it shows.** The large difference comes from **Only me**. Ramble heard a short sample of the owner's voice before, and Apple's models have no way to use one. Without **Only me**, Ramble and Apple are level when somebody talks over the owner, and Apple writes fewer words of strangers when only strangers talk. Ramble is ahead without it in two English suites: when the owner stops to think, and in a quiet room.

**Where Apple is close.** In a loud café where you say nothing, its DictationTranscriber writes far less of the crowd than every open model we tested. In Russian it's level with Ramble with **Only me**. Before this day our pages showed 84 and 36 words a minute as the best of the others there.

## This isn't the microphone key

Apple writes that DictationTranscriber ["uses the same speech-to-text machine learning models as system dictation features do"](https://developer.apple.com/documentation/speech/dictationtranscriber). But Apple also writes that with Apple Intelligence in macOS 27 the Mac's own dictation [uses an on-device model](https://support.apple.com/guide/mac-help/mh40584/mac) for spelling, punctuation and capitals, in English, on a Mac with an M3 chip or later and at least 12 GB of memory. The Mac of this test is one of those. We didn't press its microphone key, so we don't know how the key would do.

The rule had called DictationTranscriber "Apple Dictation" and made it the row that counts. After the count we dropped that name for the reason above. Our public pages show the better of the two models in each suite. That choice helps Apple in every row, and no number changed.

## How it was read

- **Mac:** a rented Mac Studio, M5 Max, 64 GB, macOS 27.3.1 (26C91), nobody signed in.
- **Sound:** each clip as its own 16 kHz file, from the first sample to the last, without a microphone. Every file was checked against the manifest's checksum.
- **Settings:** Apple's own presets, `.longDictation` for DictationTranscriber and `.transcription` for SpeechTranscriber. They were told the language (`en-US` or `ru-RU`). Ramble finds the language by itself.
- **Clips:** 500 in each suite. None was left out and none gave an error. Empty texts count as they are.
- **The closed Russian test:** its keeper allowed each model one reading. This was Apple's.
- **Count:** `score_benchmark.py`, unchanged. The intervals come from 2,000 draws, grouped by voice; by sentence in `H-Quiet-EN`. The two last columns group by voice in every suite.
- **Digits:** the count takes "20" for "twenty" as a mistake, for everybody. 22 clips of `H-Quiet-EN` hold a digit. Without them DictationTranscriber has 11.4 and SpeechTranscriber 3.4.
