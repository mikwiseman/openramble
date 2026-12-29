# OpenRamble Voice v5.1 with the engine of 0.76.0

[Benchmark design and source data](../README.md) · [Voice v5.1 with the engine of 19 December](voice-v5.1.md) · [All other models](rivals-9-sealed-matrix.md) · [Apple's two models](apple-macos-27.md) · [All counts and intervals](voice-v5.1-engine-0.76.json)

Between 19 December and Ramble 0.76.0 our engine changed and the speech model didn't. So we read the whole sealed set again on 29 December 2026 with the version people download, once, by a rule written before the first clip. Every row of our public pages that this set covers now shows these numbers, better or worse.

Lower is better, except for `CR-Short-Quiet`. The first two columns are what a Mac and an iPhone do, with their 95% intervals: one guess for every word. Windows, Linux and the server follow four guesses.

<!-- table: page_engine_076.py -->
| Suite (clips, what is counted) | Ramble | Ramble, Only me | Engine of 19 December | The same, Only me | Cohere 2 | TheWhisper | Whisper turbo | Whisper large-v3 | Parakeet v3 | Parakeet Ultra | Qwen3-ASR | GigaAM v4 | Ramble is |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| `CR-TalkOver-EN` (500, wrong words of 100) | 75.37 [69.1 to 81.1] | 12.45 [10.3 to 14.6] | 79.60 | 13.42 | 71.76 | 54.08 | 53.69 | 58.35 | 80.58 | 82.74 | 65.34 |  | ahead |
| `CR-TalkOver-RU` (500, wrong words of 100) | 81.95 [77.1 to 86.8] | 26.23 [23.6 to 29.2] | 89.94 | 29.82 | 117.15 | 71.75 | 72.98 | 71.51 | 70.73 | 79.48 | 77.70 | 73.32 | ahead |
| `CR-Ramble-Pause-EN` (500, wrong words of 100) | 27.86 [25.4 to 30.4] | 5.97 [4.8 to 7.2] | 36.32 | 5.91 | 17.84 | 24.16 | 17.71 | 22.05 | 20.26 | 23.75 | 20.84 |  | ahead |
| `CR-Ramble-Pause-RU` (500, wrong words of 100) | 44.17 [41.6 to 46.9] | 19.73 [17.9 to 21.7] | 48.13 | 20.12 | 114.33 | 30.67 | 37.54 | 34.59 | 32.44 | 38.23 | 38.98 | 21.52 | level |
| `CR-Bystander-EN` (500, words a minute) | 154.41 [139.5 to 169.6] | 25.74 [14.7 to 37.4] | 154.39 | 22.58 | 154.11 | 153.95 | 154.41 | 153.56 | 153.34 | 153.66 | 153.44 |  | ahead |
| `CR-Bystander-RU` (500, words a minute) | 86.67 [83.9 to 89.5] | 14.79 [11.8 to 17.8] | 86.71 | 12.16 | 97.25 | 87.09 | 97.63 | 86.48 | 86.01 | 86.33 | 86.62 | 85.61 | ahead |
| `CR-Pause-EN` (500, words a minute) | 41.54 [37.6 to 45.0] | 3.81 [1.8 to 5.9] | 40.67 | 3.37 | 164.11 | 179.63 | 186.16 | 104.09 | 84.03 | 89.83 | 101.93 |  | ahead |
| `CR-Pause-RU` (500, words a minute) | 38.03 [32.9 to 43.1] | 3.96 [2.5 to 5.7] | 39.98 | 3.13 | 129.02 | 96.74 | 103.33 | 36.20 | 79.82 | 88.12 | 102.93 | 51.55 | ahead |
| `CR-Cafe-EN` (500, wrong words of 100) | 12.62 [10.2 to 15.0] | 11.93 [9.7 to 14.2] | 12.73 | 11.81 | 7.64 | 12.83 | 36.37 | 17.50 | 18.46 | 14.79 | 11.28 |  | behind |
| `CR-Cafe-RU` (500, wrong words of 100) | 28.85 [26.0 to 31.8] | 28.85 [25.9 to 32.0] | 29.00 | 29.05 | 147.74 | 20.74 | 40.25 | 41.11 | 36.05 | 29.62 | 37.67 | 18.04 | behind |
| `H-Quiet-EN` (500, wrong words of 100) | 2.61 [2.0 to 3.3] | 2.61 [2.0 to 3.4] | 2.58 | 2.63 | 2.00 | 2.90 | 3.28 | 2.94 | 2.79 | 2.75 | 2.47 |  | behind |
| `H-Quiet-RU` (500, wrong words of 100) | 5.06 [4.2 to 6.1] | 6.61 [5.0 to 8.6] | 4.97 | 7.10 | 120.26 | 3.23 | 5.41 | 5.01 | 5.38 | 5.34 | 8.15 | 2.46 | behind |
| `H-Greek-Quiet` (200, wrong words of 100) | 7.68 [5.8 to 9.7] | 8.23 [6.1 to 10.5] | 18.50 | 18.81 | 5.96 | 8.31 | 19.12 | 14.03 | 17.16 | 18.02 | 33.86 |  | behind |
| `H-Switch-EN-RU` (500, wrong words of 100) | 3.88 [3.4 to 4.4] |  | 7.60 |  | 36.13 | 61.37 | 52.28 | 53.03 | 19.11 | 15.64 | 22.87 | 7.16 | ahead |
| `H-Switch-EN-ES` (200, wrong words of 100) | 2.99 [2.5 to 3.5] |  |  |  | 22.47 | 36.98 | 49.09 | 48.14 | 23.69 | 14.79 | 12.91 |  | ahead |
| `H-Switch-EN-DE` (200, wrong words of 100) | 4.25 [3.6 to 4.8] |  |  |  | 29.65 | 42.13 | 39.83 | 47.48 | 18.53 | 10.51 | 15.84 |  | ahead |
| `H-Switch-EN-FR` (200, wrong words of 100) | 4.67 [4.1 to 5.3] |  |  |  | 23.09 | 42.23 | 44.95 | 51.98 | 21.42 | 9.23 | 16.57 |  | ahead |
| `H-Switch-EN-RU-EL` (200, wrong words of 100) | 6.05 [5.3 to 6.9] |  | 18.66 |  | 48.78 | 61.59 | 68.59 | 72.99 | 43.27 | 33.25 | 48.48 |  | ahead |
| `H-AMI-SDM` (1500, wrong words of 100) | 31.41 [29.4 to 33.5] |  |  |  | 31.35 | 27.39 | 42.81 | 42.51 | 34.04 | 34.75 | 37.23 |  | behind |
| `H-RealRoom-SVQ-EN` (730, wrong words of 100) | 20.24 [12.2 to 29.8] |  |  |  | 8.80 | 11.29 | 15.66 | 13.27 | 38.51 | 12.71 | 8.19 |  | behind |
| `H-RealRoom-SVQ-RU` (761, wrong words of 100) | 25.78 [17.6 to 35.2] |  |  |  | 108.63 | 10.98 | 13.12 | 12.09 | 24.48 | 19.16 | 13.54 | 9.40 | behind |
| `CR-Short-Quiet` (1500, % of replies kept) | 99.90 [99.7 to 100.0] | 99.90 [99.7 to 100.0] | 99.90 | 99.80 | 100.00 | 100.00 | 100.00 | 100.00 | 99.30 | 100.00 | 100.00 |  | level |
| `CR-Sounds-Open` (500, words for 100 sounds) | 17.40 [9.0 to 27.4] |  | 73.40 |  | 91.80 | 382.20 | 399.20 | 807.80 | 94.60 | 97.20 | 173.20 |  | ahead |
<!-- end of table -->

**The last column** compares the page's reading (**Only me** on where there is a voice sample) with every other maker's model, not with our own older ones. "Ahead" means ahead of each of them with 95% certainty, "behind" means behind at least one. Cohere 2, TheWhisper, GigaAM v4 and the two models of this day are compared clip by clip. Of the others only the counts were left, so for them our interval and their number with the same width around it may not touch. Apple's models stand on [their own page](apple-macos-27.md), so this column leaves them out.

## Read these beside the table

- **Only me** sometimes writes nothing though somebody dictates: in 50 of 500 recordings of `CR-TalkOver-RU`, 29 of `CR-TalkOver-EN`, 22 of `CR-Cafe-RU` and 9 of `H-Quiet-RU`. Without it that happens in 81 of `CR-TalkOver-EN`.
- `CR-Short-Quiet` keeps 99.9% of the short replies. In 305 of the 500 clips where nobody replies, Ramble wrote something all the same, with **Only me** and without it.
- In quiet Russian **Only me** makes more mistakes than Ramble without it, 6.61 against 5.06.
- `H-RealRoom-SVQ` has few speakers, 15 in English and 6 in Russian. There this model makes more mistakes than our own older Voice v4, which has 11.23 and 13.29.
- In the `H-Switch` suites the languages come from different people: each clip joins two or three recordings.

## How it was read

- **Engine:** `engine/` of the tag `v0.76.0`, unchanged, with Metal, one guess (the Mac's and the iPhone's way). **Model:** `openramble-voice-v5-Q8_0.gguf`, the file every Mac, Windows and Linux app has.
- **Machine:** Mac mini, M4, 16 GB, macOS 26.4. Other programs ran beside it, so nobody should take a speed from it.
- **Clips:** all 12,491 in 23 suites, each compared with its checksum first, and those over 28 seconds read whole, as the app does. **Count:** `score_benchmark.py`, unchanged, 2,000 draws.
- **No voice sample:** 82 clips have none though their suite does, 76 Russian and 6 Greek. They were read without one and stay in their rows, as in December. So were the 500 clips of `CR-Short-Quiet` in which nobody replies. The JSON gives the number as `without_sample`.
- **The closed Russian test.** Eight suites are made of Russian recordings that nobody may choose a model with, and four English ones have such voices in the background. They were opened for this one reading, and only counts came out. 168 clips of `CR-Bystander-RU` were read before that was settled. They weren't counted, and the suite was read again in full. A trial of the program had counted three clips of each suite. None of these numbers is used.
- **Not read:** the later boards with meeting rooms and loud music. Their rows on our pages still show the engine of 19 December.
