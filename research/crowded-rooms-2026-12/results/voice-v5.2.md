# OpenRamble Voice v5.2 in crowded rooms

[Benchmark design and source data](../README.md), [Voice v5.2 model card](https://huggingface.co/mikwiseman/openramble-voice-v5-gguf), [Earlier Voice v5.1 results](voice-v5.1.md), and [Two-voice demo](../DEMO_TWO_VOICES.md).

OpenRamble Voice v5.2 (`c7_soup_85_15_v51`) expands our target-speaker FastConformer (`TS-FastConformer`) encoder from 32 layers in Voice v5.1 to 42 layers and pairs it with updated local `ore` engine decoding (`beam width 4 with token reward 0.0 and zero-init 42-layer FastConformer support`). The speech encoder reads an enrolled speaker embedding of 256 floats and 80 ms frame features computed locally by `weight.bin` (WeSpeaker ResNet34-LM under CC BY 4.0). Earlier versions filtered out nearby speakers only after transcription, while Voice v5.2 follows your voice inside the speech encoder itself, offline on your computer or phone. Other products also ship on-device voice isolation, such as Windows 11 Voice Access Voice Isolation (Insider Beta Build 26220), so the claims below cover only the open offline speech recognition models measured on the named sealed benchmarks.

Among the tested open offline speech recognition models, OpenRamble Voice v5.2 (`Q8_0` with `Profile ON`) gets the lowest error or leakage score strictly outside the paired 95% confidence interval on the following sets: `CR-TalkOver-EN`, `CR-TalkOver-RU`, `CR-Ramble-Pause-EN`, `CR-Ramble-Pause-RU`, `CR-Bystander-EN`, and `CR-Bystander-RU` (comparing against all external open models, including Russian-only `GigaAM-v4`).

**No Ramble app uses Voice v5.2 today.** Only Windows and Linux 0.58.0 shipped it; every app uses [Voice v5.1](voice-v5.1.md), because v5.2 picks up more background words in pauses.

The desktop file is `openramble-voice-v5.2-Q8_0.gguf` (1166 MB, steady RTF `0.1249 (4t) and 0.0935 (6t)` on 4 x86_64 CPU threads), and the mobile file is `openramble-voice-v5.2-Q4_plus_top8.gguf` (736 MB, top 8 encoder layers and heads in `Q8_0`, steady RTF `0.1069 (4t) and 0.0837 (6t)`). We scored every open model below on the same sealed 16 kHz WAV files using `jiwer==4.0.0` and 2,000 paired cluster bootstrap resamples grouped by speaker or recording. None of the sealed clips appeared in training or checkpoint selection. Bold numbers in the tables mark only cells where `v5.2 Q8_0` with `Profile ON` beats every compared open model (including Russian-only `GigaAM-v4`) strictly outside the paired 95% confidence interval. Scores inside the 95% confidence interval, ties, and losses appear in plain text.

## Sealed crowded rooms benchmark (Board 1, `crowded-rooms-2026-12`)

Board 1 covers 12,491 openly licensed sealed clips across crowded-room and hold suites, plus 2,000 local ESC-50 non-speech clips (`CR-Sounds-Local-ESC50`). A lower number is better on every row except `CR-Short-Quiet`, where a higher kept percentage is better. Every external rival runs without speaker enrollment (`Profile OFF`). `GigaAM-v4` lists Russian-only `GigaAM-v4 rnnt (e2e)` (`MIT`) on Russian rows and `H-Switch-EN-RU`, and `v5.1 Q8 ON` lists the earlier shipped `openramble-voice-v5-Q8_0.gguf`. Each synthetic `H-Switch` clip joins two different speakers, so Voice Profile stays OFF on switching rows in production.

| Suite (clips, metric) | v5.2 Q8 Profile OFF | v5.2 Q8 Profile ON | v5.2 Q4+Top8 Profile OFF | v5.2 Q4+Top8 Profile ON | v5.1 Q8 Profile ON | Cohere-2 (Profile OFF) | TheStage (Profile OFF) | Whisper-v3-turbo (Profile OFF) | GigaAM-v4 (Profile OFF) | v4 Q8 (Profile OFF) | Status for v5.2 Q8 Profile ON |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| `CR-TalkOver-EN` (500, WER %) | 72.38 | **11.50** | 74.38 | 12.86 | 13.42 | 71.76 | 54.08 | 53.69 | N/A | 82.37 | First outside 95% CI (-42.20 pp vs Whisper-v3-turbo, -1.92 pp vs v5.1) |
| `CR-TalkOver-RU` (500, WER %) | 78.01 | **22.46** | 77.42 | 23.98 | 29.82 | 117.15 | 71.75 | 72.98 | 73.32 | 83.52 | First outside 95% CI (-48.27 pp vs Parakeet-v3, -50.85 pp vs GigaAM-v4, -7.35 pp vs v5.1) |
| `CR-Ramble-Pause-EN` (500, WER %) | 8.87 | **5.67** | N/A | N/A | 5.91 | 17.84 | 24.16 | 17.71 | N/A | 25.42 | First outside 95% CI (-12.03 pp vs Whisper-v3-turbo, level with v5.1 -0.24 pp) |
| `CR-Ramble-Pause-RU` (500, WER %) | 25.25 | **15.16** | N/A | N/A | 20.12 | 114.33 | 30.67 | 37.54 | 21.52 | 39.09 | First outside 95% CI (-6.36 pp [-8.25, -4.63] vs GigaAM-v4, -15.51 pp vs TheStage, -4.96 pp vs v5.1) |
| `CR-Bystander-EN` (500, wpm) | 153.81 | **24.24** | 153.32 | 25.96 | 22.58 | 154.11 | 153.95 | 154.41 | N/A | 153.62 | First outside 95% CI vs all external models (-128.67 wpm vs v3), level with v5.1 (+1.66 wpm [-4.69, +9.58]) |
| `CR-Bystander-RU` (500, wpm) | 86.31 | **19.38** | 86.29 | 22.62 | 12.16 | 97.25 | 87.09 | 97.63 | 85.61 | 85.02 | First outside 95% CI vs all external models (-66.24 wpm vs GigaAM-v4), behind v5.1 (+7.22 wpm [+4.62, +9.86]) |
| `CR-Pause-EN` (500, wpm) | 77.24 | 28.47 | 75.04 | 27.62 | 3.37 | 164.11 | 179.63 | 186.16 | N/A | 4.45 | Regression vs v5.1 (+25.10 wpm ON) and v3 (+25.47 wpm ON), still far below external models (164 to 186 wpm) |
| `CR-Pause-RU` (500, wpm) | 71.39 | 12.30 | 70.98 | 9.43 | 3.13 | 129.02 | 96.74 | 103.33 | 51.55 | 3.80 | Regression vs v5.1 (+9.17 wpm ON) and v3 (+9.10 wpm ON), beats GigaAM-v4 (-39.25 wpm) and external models |
| `CR-Cafe-EN` (500, WER %) | 11.71 | 11.45 | 12.33 | 12.18 | 11.81 | 7.64 | 12.83 | 36.37 | N/A | 14.10 | Behind Cohere-2 (+3.81 pp), beats TheStage, v4, and v5.1 OFF (-1.03 pp) |
| `CR-Cafe-RU` (500, WER %) | 24.57 | 23.92 | 25.17 | 25.63 | 29.05 | 147.74 | 20.74 | 40.25 | 18.04 | 27.12 | Behind GigaAM-v4 (+5.88 pp) and TheStage (+3.18 pp), improved -5.13 pp ON vs v5.1 and beats v4 |
| `CR-Short-Quiet` (1500, kept %) | 100.00 | 99.50 | N/A | N/A | 99.80 | 100.00 | 100.00 | 100.00 | N/A | 99.90 | 100.00% kept OFF and 99.50% ON, 260 of 500 silence false accepts (improved from 305 in v5.1, behind 76 in v4) |
| `CR-Sounds-Open` (500, w/100c) | 26.60 | N/A | N/A | N/A | 73.40 (OFF) | 91.80 | 382.20 | 399.20 | N/A | 19.20 | Profile OFF improved -46.80 w/100c vs v5.1 (73.40), level with v3 (18.20) inside 95% CI [-14.80, +29.20] |
| `CR-Sounds-Local-ESC50` (2000, words) | 171 words (53 clips) | N/A | N/A | N/A | 663 words (OFF) | N/A | N/A | N/A | N/A | 20 words | Profile OFF improved from 663 words (325 clips) in v5.1 (1,947 of 2,000 clips blank), behind v4 (20 words) |
| `H-Quiet-EN` (500, WER %) | 2.77 | 2.71 | 2.71 | 2.73 | 2.63 | 2.00 | 2.90 | 3.28 | N/A | 2.66 | Behind Cohere-2 (+0.71 pp), level with v5.1 and v4, beats TheStage and Whisper-v3-turbo |
| `H-Quiet-RU` (500, WER %) | 4.73 | 5.94 | 5.06 | 6.45 | 7.10 | 120.26 | 3.23 | 5.41 | 2.46 | 4.55 | Behind GigaAM-v4 (+3.48 pp) and TheStage (+2.72 pp), improved -1.16 pp ON vs v5.1 (6 blanks ON vs 12 in v5.1) |
| `H-Greek-Quiet` (200, WER %) | 7.37 | 6.90 | N/A | N/A | 18.81 | 5.96 | 8.31 | 19.12 | N/A | 8.46 | Level with Cohere-2 (+0.94 pp [-0.66, +2.57]), improved -11.91 pp ON vs v5.1 and beats TheStage and v4 |
| `H-Switch-EN-RU` (500, WER %) | 3.53 | N/A | 3.55 | N/A | 7.60 (OFF) | 36.13 | 61.37 | 52.28 | 7.16 | 3.53 | Profile OFF ties v4 (3.53%), beats GigaAM-v4 (-3.63 pp [-4.68, -2.68]), improved -4.06 pp vs v5.1 |
| `H-Switch-EN-RU-EL` (200, WER %) | 5.91 | N/A | N/A | N/A | 18.66 (OFF) | 48.78 | 61.59 | 68.59 | N/A | 5.56 | Profile OFF level with v4 (5.56%), improved -12.76 pp vs v5.1, beats all external models |

## Recorded multi-speaker rooms and loud music (Boards 2 and 3)

Board 2 (`real-rooms-eval`, 4,900 clips) covers seven recorded meeting and dinner-party rooms with 100% owner enrollment (`VP7`, 3,400 clips) plus three unenrolled Google SVQ sets (`RR-SVQ-EN`, `RR-SVQ-RU`, `RR-SVQ-FI`, 500 clips each, `Profile OFF` only). Board 3 (`loud-music-eval`, 2,000 clips) mixes English and Russian speakers with loud music at normal and quiet speech levels.

| Suite (clips, WER %) | v5.2 Q8 Profile OFF | v5.2 Q8 Profile ON | v5.2 Q4+Top8 Profile OFF | v5.2 Q4+Top8 Profile ON | Q8 Blanks OFF / ON | v5.1 Q8 Profile ON | Cohere-2 (Profile OFF) | TheStage (Profile OFF) | Whisper-v3-turbo (Profile OFF) | GigaAM-v4 (Profile OFF) | v4 Q8 (Profile OFF) | Status for v5.2 Q8 Profile ON |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| `RR-NOTSOFAR-Eval` (500) | 29.52 | 25.94 | 30.46 | 25.39 | 34 / 27 | 23.95 | 25.50 | 32.60 | 36.44 | N/A | 38.34 | Level with Cohere-2 (+0.45 pp [-1.98, +2.87]), behind v5.1 (+1.99 pp [+0.25, +3.81]), beats TheStage and Qwen3 |
| `RR-CHiME6-Eval` (500) | 43.56 | 39.26 | 45.71 | 40.88 | 23 / 26 | 41.33 | 42.28 | 45.91 | 52.08 | N/A | 52.05 | Lower point estimate than Cohere-2 (-3.02 pp [-6.66, +0.11], level inside CI), beats v5.1 (-2.07 pp [-3.31, -0.63]) |
| `RR-DiPCo-Eval` (500) | 44.58 | 39.19 | 44.53 | 39.77 | 44 / 42 | 38.91 | 41.62 | 43.40 | 53.58 | N/A | 57.05 | Lower point estimate than Cohere-2 (-2.43 pp [-5.64, +0.94], level inside CI), level with v5.1 (+0.28 pp) |
| `RR-AMI-SDM-Test` (500) | 19.84 | 18.10 | 20.52 | 18.49 | 8 / 6 | 17.44 | 20.41 | 18.42 | 34.35 | N/A | 29.58 | Level with TheStage (-0.32 pp [-2.02, +1.19]) and v5.1 (+0.66 pp), beats Cohere-2 (-2.31 pp) |
| `RR-ICSI-Far-Test` (500) | 20.26 | 17.22 | 20.85 | 17.37 | 20 / 16 | 16.50 | 18.46 | 18.65 | 29.42 | N/A | 28.28 | Lower point estimate than Cohere-2 (-1.25 pp [-5.57, +1.54], level inside CI), level with v5.1 (+0.72 pp) |
| `RR-VOiCES-Eval` (400) | 11.51 | 10.66 | 12.01 | 11.17 | 6 / 6 | 11.09 | 7.67 | 11.06 | 18.96 | N/A | 16.71 | Behind Cohere-2 (+2.99 pp [+0.25, +4.88]), level with TheStage and v5.1 (-0.43 pp) |
| `RR-LibriCSS-Overlap` (500) | 14.90 | 8.90 | 13.92 | 7.35 | 53 / 28 | 4.96 | 7.55 | 12.41 | 23.06 | N/A | 23.36 | Level with Cohere-2 (+1.35 pp [-1.80, +5.60]), regression vs v5.1 (+3.94 pp [+1.04, +8.02]) |
| VP7 macro (7 rooms, 3400) | 26.31 | 22.75 | 26.86 | 22.92 | 188 / 151 | 22.03 | 23.36 | 26.07 | 35.41 | N/A | 35.05 | -12.30 pp better than v4 Q8 OFF, -0.61 pp better than Cohere-2 point macro, +0.72 pp vs v5.1 ON |
| `RR-SVQ-EN` (500, no enroll) | 11.31 | N/A | 11.55 | N/A | 1 / N/A | 15.09 (OFF) | 8.45 | 9.29 | 11.44 | N/A | 15.06 | Behind Qwen3 (7.69%), Cohere-2, and TheStage, improved -3.78 pp vs v5.1 (Profile OFF only) |
| `RR-SVQ-RU` (500, no enroll) | 19.39 | N/A | 19.73 | N/A | 0 / N/A | 28.72 (OFF) | 109.81 | 18.27 | 20.21 | 16.98 | 23.97 | Level with GigaAM-v4 (+2.42 pp [-1.08, +4.70]) and Whisper-v3 (18.04%), improved -9.33 pp vs v5.1 (Profile OFF only) |
| `CR-LoudMusic-EN` (500) | 6.97 | 6.87 | 7.29 | 7.02 | 1 / 1 | 6.44 | 4.27 | 7.67 | 9.69 | N/A | 8.92 | Behind Cohere-2 (+2.60 pp) and v5.1 (+0.43 pp), beats TheStage and v4, 1 blank ON |
| `CR-LoudMusic-RU` (500) | 19.20 | 22.03 | 19.48 | 22.41 | 4 / 32 | 22.81 | 116.51 | 16.75 | 25.08 | 16.15 | 22.93 | Behind GigaAM-v4 (+5.88 pp) and TheStage (+5.27 pp), improved -0.78 pp and 8 fewer blanks ON vs v5.1 |
| `CR-QuietOwner-Music-EN` (500) | 9.99 | 8.53 | 10.23 | 8.88 | 6 / 1 | 8.41 | 6.10 | 11.45 | 12.39 | N/A | 11.22 | Behind Cohere-2 (+2.42 pp), level with v5.1 (+0.11 pp), beats TheStage and v4, 1 blank ON |
| `CR-QuietOwner-Music-RU` (500) | 22.39 | 25.48 | 23.92 | 26.69 | 9 / 41 | 26.78 | 118.87 | 17.79 | 31.96 | 19.37 | 26.43 | Behind TheStage (+7.68 pp) and GigaAM-v4 (+6.10 pp), improved -1.30 pp and 6 fewer blanks ON vs v5.1 |

## Additional checks on `v5.2 Q8_0`

- **22 European FLEURS languages (50 clips per language, excluding Greek):** macro WER is `11.71%` vs `11.82%` in `v5.1` (`-0.11 pp`) and `11.84%` in `v5`, with Ukrainian at `5.85%` (`-0.11 pp`), Bulgarian at `9.67%` (`-0.87 pp`), and Greek improving from `32.44%` to `17.36%` (`-15.08 pp`); German (`de_de` `13.88%`, `+9.66 pp`) and Latin American Spanish (`es_419` `7.29%`, `+3.91 pp`) regressed on FLEURS despite improving on `H-Switch-EN-DE` (`4.33%`) and `H-Switch-EN-ES` (`3.09%`).
- **Four public Russian test sets (600 clips each):** in-domain sets (trained on train splits): `golos_crowd` `8.30%` (`+4.64 pp` vs `v5.1`), `golos_farfield` `7.09%` (`+0.49 pp`, capped at 2.5% RU share), and `sova_devices` `15.02%` (`-0.56 pp`); out-of-domain for `v5.1`/`v5.2` polish: `ruls` `10.61%` (`+0.17 pp`).
- **Russian wake-word audit across sealed Russian rows:** across `5,261` clips with `Profile OFF`, `4` hallucinated hits (`1` Салют, `1` Сбер, `0` Афина, `2` Джой); across `3,924` active clips with `Profile ON`, `1` hit (`0` Салют, `0` Сбер, `0` Афина, `1` Джой).
- **Two conflicting voices (`Gate-3`, 6 mixes):** both `Q8_0` and `Q4_plus_top8` flip cleanly between Speaker A and Speaker B on `6` of `6` mixes with `0` crosstalk words on `6` of `6` mixes; when enrolled on an absent Speaker C, both stay silent on `3` of `6` mixes and emit `60` words across the other `3` mixes (down from `80` words in `v5.1`).
- **One-hour continuous takes:** native `ore_longform.c` (6 CPU threads, beam width 4) cuts WER across all three 59-minute takes vs `v5.1`: `en-3540s` `8.76%` (`97.25%` word retention, down from `14.61%`), `ru-3540s` `6.88%` (`99.52%` retention, down from `7.16%`), and `mixed-3540s` `10.22%` (`98.10%` retention, down from `15.43%`) at `0.14` to `0.16` RTF.

## Known losses and trade-offs

Voice v5.2 makes clear trade-offs that you should weigh before upgrading. First, pure cafe pauses leak more stray words than Voice v5.1 and Voice v3 (`CR-Pause-EN` is `28.47` wpm with `Profile ON` and `77.24` wpm with `Profile OFF`, vs `3.37` wpm in `v5.1` and `3.00` wpm in `v3`; `CR-Pause-RU` is `12.30` wpm ON vs `3.13` wpm in `v5.1`), and Russian bystander leakage rose from `12.16` to `19.38` wpm ON. Second, two real-room suites regressed relative to `v5.1` (`RR-NOTSOFAR-Eval` ON rose from `23.95%` to `25.94%`, and `RR-LibriCSS-Overlap` ON rose from `4.96%` to `8.90%`, bringing VP7 macro ON from `22.03%` to `22.75%`), while `RR-CHiME6-Eval` ON improved from `41.33%` to `39.26%`. Third, Voice v5.2 still trails `Cohere-2` on English cafe (`11.45%` vs `7.64%`), English loud music (`6.87%` vs `4.27%`), English quiet speech (`2.71%` vs `2.00%`), and `RR-VOiCES-Eval` (`10.66%` vs `7.67%`), and still trails `GigaAM-v4` and `TheStage` on Russian cafe (`23.92%` vs `18.04%` and `20.74%`), Russian loud music (`22.03%` vs `16.15%` and `16.75%`), and quiet Russian (`5.94%` ON vs `2.46%` and `3.23%`), with Russian owner blanks remaining elevated in loud music (`32` and `41` of `500`). Fourth, on 22-EU FLEURS, German (`de_de` `13.88%`) and Spanish (`es_419` `7.29%`) regressed even though the 22-language macro improved to `11.71%`, `golos_crowd` rose to `8.30%`, `CR-Short-Quiet` still has `260` of `500` silence false accepts, `CR-Sounds-Local-ESC50` emits `171` words across `53` clips (down from `663` in `v5.1` but behind `20` in `v4`), and the 42-layer model is larger (`1,166` MB desktop, `736` MB mobile) and slower (`0.125` RTF on 4 CPU threads vs `0.076` in `v5.1`).

## Download and reproduce

Download weights from [`mikwiseman/openramble-voice-v5-gguf`](https://huggingface.co/mikwiseman/openramble-voice-v5-gguf) (`openramble-voice-v5.2-Q8_0.gguf`, 1166 MB for desktop, and `openramble-voice-v5.2-Q4_plus_top8.gguf`, 736 MB for mobile):

```bash
hf download mikwiseman/openramble-voice-v5-gguf openramble-voice-v5.2-Q8_0.gguf
```

Reproduce the two-conflicting-voices demo locally on any computer with [`../DEMO_TWO_VOICES.md`](../DEMO_TWO_VOICES.md). Previous Voice v5.1, Voice v4, and Voice v3 weights remain available on Hugging Face under [`mikwiseman/openramble-voice-v5-gguf`](https://huggingface.co/mikwiseman/openramble-voice-v5-gguf), [`mikwiseman/openramble-voice-v4-gguf`](https://huggingface.co/mikwiseman/openramble-voice-v4-gguf), and [`mikwiseman/openramble-voice-v3-gguf`](https://huggingface.co/mikwiseman/openramble-voice-v3-gguf).
