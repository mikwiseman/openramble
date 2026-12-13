# Stage 1 engine baselines · 14 December 2026

These are whole-file engine replays, with Voice Lock off. No live application wins have been measured. Every entry is a point estimate followed by a 95% interval. Each difference uses paired source draws on the same recordings. Lower is better. A dash means the matching replay is still missing.

Main is `44be5dfa`. The historical control is `b0b6d83`. All three builds share the same Voice v3 Q4_K_M weights, SHA-256 `ef6e64d593d261ad2110925d0fe08c3b8cce0ea331852c886c4aa8baa2af83d2`. Each command used one decoder thread, beam 1 and the whole recording.

## Linux CPU

The release control is the engine in desktop 0.55.1. Units are word error percentages, except words per minute for N3 and N5. N3 groups by the absent owner's sentence. The repeated background speech limits those intervals to the fixture. The N2 sample includes only six Russian speakers. The N6b supplemental set shares sentences with N6.

| Test | Clips / groups | Main | 0.55.0 | Main minus 0.55.0 | Prior release | Main minus release |
|---|---:|---|---|---|---|---|
| N1 en | 100/94 | 8.09 [6.27, 10.01] | 8.09 [6.27, 10.01] | 0.00 [0.00, 0.00] | 8.09 [6.27, 10.01] | 0.00 [0.00, 0.00] |
| N1 ru | 100/88 | 12.11 [9.71, 14.60] | 12.11 [9.71, 14.60] | 0.00 [0.00, 0.00] | 12.11 [9.71, 14.60] | 0.00 [0.00, 0.00] |
| N2 en | 730/15 | 11.23 [8.88, 14.02] | 11.83 [9.26, 14.75] | -0.60 [-1.08, -0.19] | 11.40 [8.86, 14.34] | -0.17 [-0.48, 0.06] |
| N2 ru | 761/6 | 14.04 [11.40, 17.11] | 13.85 [11.22, 16.87] | 0.19 [0.04, 0.42] | 14.02 [11.44, 17.01] | 0.02 [-0.06, 0.11] |
| N3 en | 100/94 | 2.13 [0.00, 5.29] | 1.42 [0.00, 3.99] | 0.71 [0.00, 2.27] | 2.13 [0.00, 5.29] | 0.00 [0.00, 0.00] |
| N3 ru | 100/88 | 9.35 [3.99, 15.74] | 3.98 [1.21, 7.36] | 5.36 [0.99, 11.34] | 9.35 [3.99, 15.74] | 0.00 [0.00, 0.00] |
| N5 en | 100/80 | 98.53 [85.31, 112.08] | 29.55 [19.87, 40.92] | 68.99 [53.22, 84.10] | 108.23 [96.39, 120.42] | -9.70 [-14.97, -4.99] |
| N5 ru | 100/82 | 94.07 [88.84, 99.39] | 52.37 [44.03, 61.66] | 41.70 [31.62, 51.00] | 94.13 [89.15, 99.04] | -0.05 [-1.14, 0.83] |
| N6 en | 100/94 | 11.18 [7.69, 14.78] | 14.41 [8.75, 20.67] | -3.23 [-6.98, 0.00] | 11.18 [7.69, 14.78] | 0.00 [0.00, 0.00] |
| N6 ru | 100/88 | 15.04 [11.61, 18.86] | 14.67 [11.54, 18.31] | 0.37 [-0.93, 1.86] | 15.41 [11.90, 19.26] | -0.37 [-1.20, 0.00] |
| N6a en | 100/94 | 7.16 [5.51, 8.81] | 7.16 [5.51, 8.81] | 0.00 [0.00, 0.00] | 7.16 [5.51, 8.81] | 0.00 [0.00, 0.00] |
| N6a ru | 100/88 | 8.77 [6.91, 10.70] | 8.82 [6.97, 10.75] | -0.05 [-0.17, 0.00] | 8.82 [6.97, 10.75] | -0.05 [-0.17, 0.00] |
| N6b en | 350/263 | 10.90 [9.25, 12.71] | — | — | — | — |
| N6b ru | 350/249 | 11.93 [10.53, 13.46] | — | — | — | — |
| quiet en | 100/94 | 5.89 [4.32, 7.57] | 5.89 [4.32, 7.57] | 0.00 [0.00, 0.00] | 5.89 [4.32, 7.57] | 0.00 [0.00, 0.00] |
| quiet ru | 100/88 | 5.58 [4.27, 7.01] | 5.58 [4.27, 7.01] | 0.00 [0.00, 0.00] | 5.58 [4.27, 7.01] | 0.00 [0.00, 0.00] |
| switch en-ru | 100/100 | 5.74 [4.84, 6.69] | 5.76 [4.87, 6.70] | -0.02 [-0.07, 0.00] | 5.74 [4.84, 6.69] | 0.00 [0.00, 0.00] |
| switch en-ru-el | 50/50 | 14.61 [13.03, 16.11] | 14.88 [13.14, 16.63] | -0.27 [-0.93, 0.13] | 14.64 [13.04, 16.17] | -0.03 [-0.09, 0.00] |

On four low-priority Linux CPU workers, the ten cold decode batches for main above took 30 minutes 43 seconds in total for 3,541 clips. This excludes N4, the multilingual screen, the 22-language floor, all rival runs and startup of the scorer. The grouped answers can be reused with `--answers`. Complete on-device latency and end-to-end board runtime remain open.

## Sounds without speech

The count is the total number of stray words. The 175 selected cases overrepresent prior failures. The full evaluation has 2,000 sounds from 1,524 source recordings. On that full set engine 0.55.0 produced 2.00 [0.00, 5.06] on Linux and 0.00 [0.00, 0.00] on Metal. A zero-width interval only describes this sample.

The release control is desktop 0.55.1 for Linux and Mac 0.56.0 for Metal.

| Test | Clips / groups | Main | 0.55.0 | Main minus 0.55.0 | Prior release | Main minus release |
|---|---:|---|---|---|---|---|
| N4d Linux | 175/158 | 81.00 [59.68, 103.78] | 2.00 [0.00, 5.09] | 79.00 [58.00, 101.48] | 158.00 [127.37, 187.88] | -77.00 [-103.00, -52.70] |
| N4d Metal | 175/158 | 67.00 [48.38, 88.00] | 0.00 [0.00, 0.00] | 67.00 [48.38, 88.00] | 67.00 [48.38, 88.00] | 0.00 [0.00, 0.00] |

## Additional languages

These simulated noise screens reuse the same 25 distinct prompts per language. X1 is a crowd. X3 is that crowd without the owner. X5 is one distant speaker alone. X6 and X6a mix the owner with a near or a distant voice. X3 and X5 count words per minute. All other columns give word error percentages. The repeated background recordings make these diagnostic results specific to the fixture. They cannot establish performance in a real room.

The Hebrew row routes the recordings through the optional model in the Mac manifest, SHA-256 `25fec5678d09a64676eb360d52908a6c78a8b8a5b80fc9c3396db408585cd1ea`. This was a Linux simulation of model selection. No Mac keyboard was involved.

| Language | X1 | X3 | X5 | X6 | X6a |
|---|---|---|---|---|---|
| de | 8.38 [5.83, 11.27] | 0.00 [0.00, 0.00] | 94.51 [79.29, 110.13] | 16.23 [8.70, 24.76] | 10.82 [4.51, 19.08] |
| el | 46.51 [39.05, 54.69] | 0.00 [0.00, 0.00] | 119.25 [107.97, 128.66] | 45.68 [38.41, 53.03] | 40.20 [34.41, 46.32] |
| es | 4.31 [2.69, 6.15] | 14.46 [0.00, 31.37] | 331.06 [106.86, 800.13] | 3.83 [2.05, 5.84] | 2.88 [1.45, 4.47] |
| fr | 10.31 [6.88, 14.09] | 4.01 [0.00, 11.94] | 115.73 [94.51, 134.82] | 18.32 [11.63, 25.41] | 9.23 [6.26, 12.65] |
| he | 43.97 [33.40, 54.77] | 36.61 [24.36, 50.62] | 101.27 [87.95, 116.18] | 51.12 [40.73, 61.98] | 42.41 [32.20, 52.30] |

One 12-second Spanish bystander clip produced 1,069 words. The score includes it. A sensitivity check removing that one recording gives 115.04 [104.42, 125.40] words per minute on the remaining 24 clips.

## Quiet speech in 22 additional languages

On 50 distinct prompts per language, main and desktop 0.55.1 produced identical transcripts for all 1,100 recordings, with each paired difference at 0.00 [0.00, 0.00]. The comparison with the base model is pending.

| Language | WER % | Language | WER % |
|---|---|---|---|
| bg | 10.28 [8.19, 12.39] | lt | 19.98 [17.33, 22.73] |
| cs | 9.44 [6.98, 12.00] | lv | 20.35 [16.72, 24.09] |
| da | 17.06 [13.90, 20.27] | mt | 20.70 [17.25, 23.98] |
| de | 4.48 [3.02, 6.25] | nl | 8.34 [6.37, 10.38] |
| es | 3.15 [2.01, 4.35] | pl | 8.92 [6.72, 11.37] |
| et | 15.11 [11.82, 18.60] | pt | 4.10 [2.81, 5.47] |
| fi | 11.57 [8.71, 14.50] | ro | 14.37 [11.62, 17.10] |
| fr | 5.44 [3.83, 7.24] | sk | 8.81 [6.47, 11.16] |
| hr | 10.29 [8.24, 12.38] | sl | 21.04 [16.86, 25.96] |
| hu | 14.23 [11.43, 17.20] | sv | 16.40 [13.04, 20.10] |
| it | 1.83 [0.98, 2.84] | uk | 5.21 [3.55, 6.97] |
