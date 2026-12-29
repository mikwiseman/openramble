# Apple's two speech models in macOS 27

[Benchmark design and source data](../README.md) · [Voice v5.1 results](voice-v5.1.md) · [All counts and intervals](apple-macos-27.json) · [The program](../read_apple.swift)

macOS has two speech models that every app may use. Both read our sealed suites once, on 29 December 2026: five in English and three in Russian, which SpeechTranscriber doesn't know. The rule was written before the first clip.

| Suite (500 clips each) | DictationTranscriber | 95% interval | SpeechTranscriber | 95% interval | Better of the two | Ramble Voice v5.1, Only me on | Ramble Voice v5.1, Only me off |
|---|---:|---|---:|---|---:|---:|---:|
| `CR-TalkOver-EN` (wrong words of 100) | 83.46 | 80.00 to 86.58 | 77.74 | 72.71 to 83.06 | 77.74 | 13.42 | 79.60 |
| `CR-Ramble-Pause-EN` (wrong words of 100) | 36.00 | 31.85 to 40.65 | 33.43 | 29.84 to 37.26 | 33.43 | 5.91 | 36.32 |
| `CR-Bystander-EN` (a stranger's words, each minute) | 133.82 | 127.58 to 140.20 | 152.20 | 148.28 to 156.13 | 133.82 | 22.58 | 154.39 |
| `H-Quiet-EN` (wrong words of 100) | 11.94 | 10.99 to 13.01 | 3.90 | 3.32 to 4.51 | 3.90 | 2.63 | 2.58 |
| `CR-Pause-EN` (the crowd's words, each minute) | 9.5 | 7.4 to 11.9 | 84.2 | 78.5 to 89.7 | 9.5 | 3.37 | 40.67 |
| `CR-Pause-RU` (the crowd's words, each minute) | 4.3 | 3.3 to 5.5 | | | 4.3 | 3.13 | 39.98 |
| `CR-Bystander-RU` (a stranger's words, each minute) | 67.9 | 63.6 to 71.6 | | | 67.9 | 12.16 | 86.71 |
| `CR-TalkOver-RU` (wrong words of 100) | 79.4 | 76.9 to 81.8 | | | 79.4 | 29.82 | 89.94 |

Lower is better everywhere. Ramble's numbers are the published ones from [voice-v5.1.md](voice-v5.1.md). They weren't read again for this page.

**What it shows.** The large difference comes from **Only me**. Ramble heard a short sample of the owner's voice before, and Apple's models have no way to use one. Without **Only me**, Ramble is no better than Apple in any suite with other people.

**Where Apple is close.** In a quiet room its SpeechTranscriber is. And in a loud café where you say nothing its DictationTranscriber writes far less of the crowd than every open model we tested, almost as little as Ramble with **Only me**. Before this day our pages showed 84 and 36 words a minute as the best of the others there.

## This isn't the microphone key

Apple writes that DictationTranscriber ["uses the same speech-to-text machine learning models as system dictation features do"](https://developer.apple.com/documentation/speech/dictationtranscriber). But Apple also writes that with Apple Intelligence in macOS 27 the Mac's own dictation [uses an on-device model](https://support.apple.com/guide/mac-help/mh40584/mac) for spelling, punctuation and capitals, in English, on a Mac with an M3 chip or later and at least 12 GB of memory. The Mac of this test is one of those. We didn't press its microphone key, so we don't know how the key would do.

The rule had called DictationTranscriber "Apple Dictation" and made it the row that counts. After the count we dropped that name for the reason above. Our public pages show the better of the two models in each suite. That choice helps Apple in every row, and no number changed.

## How it was read

- **Mac:** a rented Mac Studio, M5 Max, 64 GB, macOS 27.3.1 (26C91), nobody signed in.
- **Sound:** each clip as its own 16 kHz file, from the first sample to the last, without a microphone. Every file was checked against the manifest's checksum.
- **Settings:** Apple's own presets, `.longDictation` for DictationTranscriber and `.transcription` for SpeechTranscriber. They were told the language (`en-US` or `ru-RU`). Ramble finds the language by itself.
- **Clips:** 500 in each suite. None was left out and none gave an error. Empty texts count as they are.
- **The closed Russian test:** its keeper allowed each model one reading. This was Apple's.
- **Count:** `score_benchmark.py`, unchanged. The intervals come from 2,000 draws, grouped by voice; by sentence in `H-Quiet-EN`.
- **Digits:** the count takes "20" for "twenty" as a mistake, for everybody. 22 clips of `H-Quiet-EN` hold a digit. Without them DictationTranscriber has 11.4 and SpeechTranscriber 3.4.

Still to come: the paired differences to Ramble on the same clips.
