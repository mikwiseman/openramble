# Ramble (OpenRamble)

Hears you, not the room. Free, open-source offline dictation built for noisy rooms and natural rambling. Hold a key, speak freely across languages, and let go. Your words appear at the cursor in any app, with filler words and false starts removed and nothing reworded.

Ramble runs on Mac, iPhone, Windows, Linux, and Android using our own speech engine ([`ore`](engine/README.md)) and our own open speech model ([OpenRamble Voice v5](https://huggingface.co/mikwiseman/openramble-voice-v5-gguf)). There is no account, no subscription, and no telemetry.

[Download](https://ramble.is/) | [ORE Speech Engine](engine/README.md) | [OpenRamble Voice v5 (Hugging Face)](https://huggingface.co/mikwiseman/openramble-voice-v5-gguf) | [Crowded Rooms Benchmark](research/crowded-rooms-2026-12/README.md) | [Engine Benchmarks](research/ore-bench-2026-12/BOARD.md)

## Built on our own speech engine (`ore`)

![OpenRamble ORE speech engine benchmark overview comparing Mac M4 Pro Metal and CPU, Linux Intel Xeon, Windows, Linux arm64, Apple M1, Intel Mac, and accuracy gates](docs/images/ore-engine-benchmarks.png)

[`ore`](engine/README.md) is a standalone Parakeet TDT speech engine written in plain C11 and Metal with zero third-party runtime dependencies. Every engine comparison below was measured on identical base Parakeet TDT 0.6B v3 weights using interleaved ABBA rounds ([full methodology and raw data](research/ore-bench-2026-12/BOARD.md)):

- **Faster and more accurate than Apple Neural Engine CoreML.** On an M4 Pro across 200 clips (34.3 minutes of English and Russian), `ore` Metal finishes at 52.8 ms median (`174×` real time, 5.75% word error rate, 62 MB peak RAM), ahead of FluidAudio CoreML (59.6 ms, 6.72% error, 9 lost words), `transcribe.cpp` Metal (100.2 ms, 299 MB RAM), `parakeet-mlx` (161.9 ms, 18.3 GB peak footprint), and `sherpa-onnx` (278.6 ms, 8.16% error, 2.2 GB RAM). After a 5 second pause between sentences, `ore` keeps 95th percentile latency at 86.7 ms compared with 232.2 ms for CoreML and 503.8 ms for MLX.
- **Fast on every CPU, even when your computer is busy.** On a dedicated 4-core Linux Intel Xeon with no GPU, `ore` runs at 818 ms median (`11.5×` real time, 5.77% error, 770 MB RAM, 0.01 s load), ahead of `sherpa-onnx` (928 ms, 8.01% error, 1,097 MB RAM, 3.54 s load) and `transcribe.cpp` (1,162 ms, 1,316 MB RAM). Across Windows x86_64, Linux arm64, Apple M1, and Intel Mac CI runners, `ore` is `2.0×` to `2.9×` faster idle and up to `35×` faster under full CPU load, producing the identical SHA-256 output checksum (`b8fecc52e7b04045`) on all five architectures.
- **Live recognition while you speak.** Pause detection in the shared Rust core transcribes finished sentences in the background on Mac, iPhone, Windows, Linux, and Android, cutting key-release wait by `2.5×` on longer takes. On one-hour continuous recordings using chunked `ore-cli` (6 x86_64 CPU threads, `v5.1 Q8_0`), `ru-3540s` (5,668 ref words) retains 5,706 words (`100.67%`, `7.16%` WER, `0.90%` deletions, `0.0953` RTF), `en-3540s` (7,754 ref words) retains 8,302 words (`107.07%`, `14.61%` WER, `1.61%` deletions, `0.0962` RTF), and `mixed-3540s` (6,622 ref words) retains 7,079 words (`106.90%`, `15.43%` WER, `1.71%` deletions, `0.0941` RTF).
- **Drop-in C library and CLI.** Build [`engine/`](engine/README.md) with CMake, SwiftPM, or Cargo in seconds, with zero external runtime dependencies and CI-verified offline symbols:

```bash
cmake -S engine -B build && cmake --build build --parallel
./build/ore-cli run openramble-voice-v5-Q8_0.gguf speech.wav
```

See [`engine/README.md`](engine/README.md) for the full C API, benchmark tables, and kernel dispatch (`metal`, `neon`, `avx512`, `avx2`, `sse`, `generic`).

## Dictation in noisy rooms with Voice Lock (OpenRamble Voice v5)

OpenRamble Voice v5 (`v5.1`, candidate `soup-v5-v51final-5050`) conditions its FastConformer speech encoder directly on your enrolled voice (`TS-FastConformer`). The encoder reads an enrolled speaker embedding of 256 floats and 80 ms frame features computed locally by `weight.bin` (WeSpeaker ResNet34-LM under CC BY 4.0). Earlier versions filtered out other voices only by deleting words after transcription, while Voice v5 separates your voice from other speakers inside the speech model itself, offline on your computer or phone.

OpenRamble does not claim to be the first on-device voice isolation feature. Microsoft already shipped on-device Voice Isolation for Windows 11 Voice Access in Insider Beta Build 26220. Among the tested open offline speech recognition models, OpenRamble Voice v5 (`v5.1 Q8_0` with `Profile ON`) gets the lowest error or leakage score outside the paired 95% confidence interval on six named sets (`CR-TalkOver-EN`, `CR-TalkOver-RU`, `CR-Ramble-Pause-EN`, `CR-Bystander-EN`, `CR-Bystander-RU`, and `RR-LibriCSS-Overlap`).

Desktop apps (Mac, Windows, and Linux) ship `openramble-voice-v5-Q8_0.gguf` (894 MB, steady RTF `0.0756` on 4 x86_64 CPU threads), and mobile apps (iPhone and Android) ship `openramble-voice-v5-Q4_plus_heads.gguf` (489 MB, steady RTF `0.0570`). We scored every open model below in a single run on the same sealed 16 kHz WAV files using `jiwer==4.0.0` and 2,000 paired cluster bootstrap resamples grouped by speaker or recording. None of the sealed clips appeared in training or checkpoint selection. Bold numbers in the tables mark only cells where `v5.1 Q8_0` with `Profile ON` beats every compared open model (including Russian-only `GigaAM-v4`) strictly outside the paired 95% confidence interval. Scores inside the 95% confidence interval, ties, and losses appear in plain text.

### Sealed crowded rooms benchmark (Board 1, `crowded-rooms-2026-12`)

Board 1 covers 12,491 openly licensed sealed clips across crowded-room and hold suites, plus 2,000 local ESC-50 non-speech clips (`CR-Sounds-Local-ESC50`). A lower number is better on every row except `CR-Short-Quiet`, where a higher kept percentage is better. Every external rival runs without speaker enrollment (`Profile OFF`). `GigaAM-v4` lists Russian-only `GigaAM-v4 rnnt (e2e)` (`MIT`) on Russian rows and `H-Switch-EN-RU`, and `v4` lists shipped `openramble-voice-v4` (`Q8_0`, `Profile OFF`). Each synthetic `H-Switch` clip joins two different speakers, so Voice Profile stays OFF on switching rows in production.

| Suite (clips, metric) | v5.1 Q8 Profile OFF | v5.1 Q8 Profile ON | v5.1 Q4+H Profile OFF | v5.1 Q4+H Profile ON | Cohere-2 (Profile OFF) | TheStage (Profile OFF) | Whisper-v3-turbo (Profile OFF) | GigaAM-v4 (Profile OFF) | v4 Q8 (Profile OFF) | v3 (Profile OFF) | Status for v5.1 Q8 Profile ON |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| `CR-TalkOver-EN` (500, WER %) | 79.60 | **13.42** | 80.75 | 14.07 | 71.76 | 54.08 | 53.69 | N/A | 82.37 | 83.66 | First outside 95% CI (-40.28 pp vs Whisper-v3-turbo) |
| `CR-TalkOver-RU` (500, WER %) | 89.94 | **29.82** | 89.66 | 31.14 | 117.15 | 71.75 | 72.98 | 73.32 | 83.52 | 86.15 | First outside 95% CI (-40.92 pp vs Parakeet-v3 70.73%, -43.50 pp vs GigaAM-v4) |
| `CR-Ramble-Pause-EN` (500, WER %) | 36.32 | **5.91** | N/A | N/A | 17.84 | 24.16 | 17.71 | N/A | 25.42 | 22.79 | First outside 95% CI (-11.80 pp vs Whisper-v3-turbo) |
| `CR-Ramble-Pause-RU` (500, WER %) | 48.13 | 20.12 | N/A | N/A | 114.33 | 30.67 | 37.54 | 21.52 | 39.09 | 37.35 | First among multilingual rivals (-10.55 pp vs TheStage), level with Russian-only GigaAM-v4 (-1.40 pp [-3.52, +0.58]) |
| `CR-Bystander-EN` (500, wpm) | 154.39 | **22.58** | 154.27 | 27.48 | 154.11 | 153.95 | 154.41 | N/A | 153.62 | 152.91 | First outside 95% CI (-130.32 wpm vs v3) |
| `CR-Bystander-RU` (500, wpm) | 86.71 | **12.16** | 87.82 | 12.31 | 97.25 | 87.09 | 97.63 | 85.61 | 85.02 | 84.94 | First outside 95% CI (-72.78 wpm vs v3, -73.45 wpm vs GigaAM-v4) |
| `CR-Pause-EN` (500, wpm) | 40.67 | 3.37 | 36.32 | 4.04 | 164.11 | 179.63 | 186.16 | N/A | 4.45 | 3.00 | Level with v3 on Profile ON (+0.37 wpm), behind v3 and v4 on Profile OFF |
| `CR-Pause-RU` (500, wpm) | 39.98 | 3.13 | 36.32 | 2.09 | 129.02 | 96.74 | 103.33 | 51.55 | 3.80 | 3.20 | Level with v3 on Profile ON (-0.07 wpm), beats GigaAM-v4 by -48.43 wpm, behind v3 and v4 on Profile OFF |
| `CR-Cafe-EN` (500, WER %) | 12.73 | 11.81 | 13.31 | 12.61 | 7.64 | 12.83 | 36.37 | N/A | 14.10 | 14.62 | Behind Cohere-2 (+4.17 pp), beats TheStage, v4, and v3 |
| `CR-Cafe-RU` (500, WER %) | 29.00 | 29.05 | 30.71 | 29.67 | 147.74 | 20.74 | 40.25 | 18.04 | 27.12 | 29.36 | Behind GigaAM-v4 (+11.01 pp), TheStage (+8.31 pp), and v4 (+1.93 pp) |
| `CR-Short-Quiet` (1500, kept %) | 99.90 | 99.80 | N/A | N/A | 100.00 | 100.00 | 100.00 | N/A | 99.90 | 99.20 | Level on kept replies, 305 of 500 silence false accepts vs 76 in v4 |
| `CR-Sounds-Open` (500, w/100c) | 73.40 | N/A | N/A | N/A | 91.80 | 382.20 | 399.20 | N/A | 19.20 | 18.20 | Profile OFF regression vs v3 (+55.20 w/100c) and v4 (+54.20 w/100c) |
| `CR-Sounds-Local-ESC50` (2000, words) | 663 words (325 clips) | N/A | N/A | N/A | N/A | N/A | N/A | N/A | 20 words (12 clips) | 2 words | Profile OFF regression vs v4 and v3 (1,675 of 2,000 clips stayed blank) |
| `H-Quiet-EN` (500, WER %) | 2.58 | 2.63 | 2.66 | 2.73 | 2.00 | 2.90 | 3.28 | N/A | 2.66 | 2.78 | Behind Cohere-2 (+0.63 pp), level with v4, zero blanks OFF or ON |
| `H-Quiet-RU` (500, WER %) | 4.97 | 7.10 | 5.52 | 7.59 | 120.26 | 3.23 | 5.41 | 2.46 | 4.55 | 5.52 | Behind GigaAM-v4 (+4.64 pp), TheStage (+3.88 pp), and v4 (12 blanks ON vs 0 OFF) |
| `H-Greek-Quiet` (200, WER %) | 18.50 | 18.81 | N/A | N/A | 5.96 | 8.31 | 19.12 | N/A | 8.46 | 20.06 | Behind Cohere-2, TheStage, and v4 (improved -7.52 pp ON vs v5) |
| `H-Switch-EN-RU` (500, WER %) | 7.60 | N/A | 7.47 | N/A | 36.13 | 61.37 | 52.28 | 7.16 | 3.53 | 3.93 | Profile OFF behind v4 (+4.07 pp) and v3, level with GigaAM-v4 (+0.43 pp [-0.93, +1.92]), beats external multilingual rivals |
| `H-Switch-EN-RU-EL` (200, WER %) | 18.66 | N/A | N/A | N/A | 48.78 | 61.59 | 68.59 | N/A | 5.56 | 11.36 | Profile OFF behind v4 and v3 (improved -6.18 pp vs v5) |

### Recorded multi-speaker rooms and loud music (Boards 2 and 3)

Board 2 (`real-rooms-eval`, 4,900 clips) covers seven recorded meeting and dinner-party rooms with 100% owner enrollment (`VP7`, 3,400 clips) plus three unenrolled Google SVQ sets (`RR-SVQ-EN`, `RR-SVQ-RU`, `RR-SVQ-FI`, 500 clips each, `Profile OFF` only). Board 3 (`loud-music-eval`, 2,000 clips) mixes English and Russian speakers with loud music at normal and quiet speech levels.

| Suite (clips, WER %) | v5.1 Q8 Profile OFF | v5.1 Q8 Profile ON | v5.1 Q4+H Profile OFF | v5.1 Q4+H Profile ON | Q8 Blanks OFF / ON | Cohere-2 (Profile OFF) | TheStage (Profile OFF) | Whisper-v3-turbo (Profile OFF) | GigaAM-v4 (Profile OFF) | v4 Q8 (Profile OFF) | v3 (Profile OFF) | Status for v5.1 Q8 Profile ON |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| `RR-NOTSOFAR-Eval` (500) | 27.21 | 23.95 | 28.42 | 23.42 | 19 / 22 | 25.50 | 32.60 | 36.44 | N/A | 38.34 | 48.43 | Lower point estimate than Cohere-2 (-1.55 pp), level inside 95% CI [-3.27, +0.20] |
| `RR-CHiME6-Eval` (500) | 43.81 | 41.33 | 44.57 | 41.44 | 18 / 27 | 42.28 | 45.91 | 52.08 | N/A | 52.05 | 60.32 | Lower point estimate than Cohere-2 (-0.95 pp), level inside 95% CI [-4.31, +2.54] |
| `RR-DiPCo-Eval` (500) | 43.61 | 38.91 | 44.92 | 40.00 | 26 / 42 | 41.62 | 43.40 | 53.58 | N/A | 57.05 | 60.08 | Lower point estimate than Cohere-2 (-2.71 pp), level inside 95% CI [-5.50, +0.38] |
| `RR-AMI-SDM-Test` (500) | 19.86 | 17.44 | 20.62 | 18.29 | 5 / 7 | 20.41 | 18.42 | 34.35 | N/A | 29.58 | 35.63 | Lower point estimate than TheStage (-0.98 pp), level inside 95% CI [-3.13, +0.91] |
| `RR-ICSI-Far-Test` (500) | 19.59 | 16.50 | 20.29 | 17.15 | 3 / 12 | 18.46 | 18.65 | 29.42 | N/A | 28.28 | 36.83 | Lower point estimate than Cohere-2 (-1.96 pp), level inside 95% CI [-5.61, +0.59] |
| `RR-VOiCES-Eval` (400) | 11.22 | 11.09 | 11.37 | 11.81 | 3 / 8 | 7.67 | 11.06 | 18.96 | N/A | 16.71 | 13.91 | Behind Cohere-2 (+3.42 pp [+0.33, +5.93]), beats v4 |
| `RR-LibriCSS-Overlap` (500) | 11.94 | **4.96** | 11.19 | 5.41 | 15 / 12 | 7.55 | 12.41 | 23.06 | N/A | 23.36 | 28.59 | First outside 95% CI (-2.59 pp [-3.85, -1.31] vs Cohere-2) |
| VP7 macro (7 rooms, 3400) | 25.32 | 22.03 | 25.91 | 22.50 | 89 / 130 | 23.36 | 26.07 | 35.41 | N/A | 35.05 | 40.54 | -13.02 pp better than v4 Q8 OFF, -1.33 pp better than Cohere-2 point macro |
| `RR-SVQ-EN` (500, no enroll) | 15.09 | N/A | 16.06 | N/A | 1 / N/A | 8.45 | 9.29 | 11.44 | N/A | 15.06 | 11.79 | Behind Qwen3 (7.69%), Cohere-2, TheStage, and v3 (Profile OFF only) |
| `RR-SVQ-RU` (500, no enroll) | 28.72 | N/A | 29.54 | N/A | 0 / N/A | 109.81 | 18.27 | 20.21 | 16.98 | 23.97 | 20.55 | Behind GigaAM-v4 (+11.75 pp), Whisper-v3 (18.04%), TheStage, v3, and v4 (Profile OFF only) |
| `CR-LoudMusic-EN` (500) | 7.14 | 6.44 | 7.72 | 6.94 | 2 / 0 | 4.27 | 7.67 | 9.69 | N/A | 8.92 | 8.98 | Behind Cohere-2 (+2.17 pp), beats TheStage, v4, and v3, 0 blanks ON |
| `CR-LoudMusic-RU` (500) | 19.20 | 22.81 | 20.27 | 23.59 | 5 / 40 | 116.51 | 16.75 | 25.08 | 16.15 | 22.93 | 22.88 | Behind GigaAM-v4 (+6.66 pp) and TheStage (+6.05 pp), Profile ON adds 37 new blanks |
| `CR-QuietOwner-Music-EN` (500) | 10.71 | 8.41 | 10.94 | 8.77 | 4 / 1 | 6.10 | 11.45 | 12.39 | N/A | 11.22 | 12.42 | Behind Cohere-2 (+2.31 pp), beats TheStage, v4, and v3, 1 blank ON |
| `CR-QuietOwner-Music-RU` (500) | 22.56 | 26.78 | 23.90 | 27.26 | 8 / 47 | 118.87 | 17.79 | 31.96 | 19.37 | 26.43 | 25.77 | Behind TheStage (+8.98 pp) and GigaAM-v4 (+7.41 pp), Profile ON adds 43 new blanks |

Additional checks on `v5.1 Q8_0` (`Profile OFF`):

- **22 European FLEURS languages (50 clips per language, excluding Greek):** macro WER is `11.82%` vs `11.84%` in `v5` (`-0.02 pp`), with Ukrainian at `5.96%` (`+0.43 pp`), Bulgarian at `10.54%` (`-0.61 pp`), and Greek at `32.44%` (`-0.97 pp`).
- **Four public Russian test sets (600 clips each):** `golos_crowd` `3.66%` (`-0.32 pp` vs `v5`, in-domain trained on train split), `golos_farfield` `6.60%` (`-1.14 pp`, in-domain trained on train split), `sova_devices` `15.58%` (`-0.36 pp`, in-domain trained on train split), and `ruls` `10.44%` (`-0.08 pp`, out-of-domain for `v5.1` polish).
- **Russian wake-word audit across all sealed Russian rows (5,261 clips `OFF`, 3,924 clips `ON`):** 0 hallucinations of "Салют", "Сбер", or "Афина", and 1 phonetic spelling near-miss ("Джой" for "Джоуи").
- **Two conflicting voices (`Gate-3`, 6 mixes):** Both `Q8_0` and `Q4_plus_heads` flip cleanly between Speaker A and Speaker B on 6 of 6 mixes with 0 crosstalk words on 6 of 6 mixes. When enrolled on an absent Speaker C, both files stay silent on 2 of 6 mixes and still emit 20 words on 4 of 6 mixes (80 words total).

**Known losses and trade-offs:** With `Profile OFF`, `v5.1` emits more stray words than `v4` and `v3` in cafe pauses (`40.67` and `39.98` wpm vs `3.00` and `3.20` wpm in `v3`), non-speech sounds (`CR-Sounds-Open` `73.40` vs `18.20` w/100c, `CR-Sounds-Local-ESC50` `663` words across `325` clips vs `20` words in `v4`), and short-quiet silence false accepts (`305/500` vs `76/500` in `v4`). Turning `Profile ON` drops cafe pauses back to `3.37` and `3.13` wpm, while adding Russian owner blanks in loud music (`40/500` and `47/500`) and quiet Russian (`12/500`). `v5.1` also trails `Cohere-2` on English cafe, loud music, quiet speech, and `RR-VOiCES-Eval`, trails `GigaAM-v4` and `TheStage` on Russian cafe, loud music, quiet Russian, and `RR-SVQ-RU`, trails `v4` on code switching (`7.60%` vs `3.53%`) and Greek (`18.50%` vs `8.46%`), and still leaks words on 4 of 6 absent-speaker mixes during two-voice overlap.

Download weights from [`mikwiseman/openramble-voice-v5-gguf`](https://huggingface.co/mikwiseman/openramble-voice-v5-gguf) (`openramble-voice-v5-Q8_0.gguf` 894 MB for desktop and `openramble-voice-v5-Q4_plus_heads.gguf` 489 MB for mobile):

```bash
hf download mikwiseman/openramble-voice-v5-gguf openramble-voice-v5-Q8_0.gguf
```

Reproduce the two-conflicting-voices demo locally on any computer with [`research/crowded-rooms-2026-12/DEMO_TWO_VOICES.md`](research/crowded-rooms-2026-12/DEMO_TWO_VOICES.md). Previous Voice v4 and Voice v3 weights remain available at [`mikwiseman/openramble-voice-v4-gguf`](https://huggingface.co/mikwiseman/openramble-voice-v4-gguf) and [`mikwiseman/openramble-voice-v3-gguf`](https://huggingface.co/mikwiseman/openramble-voice-v3-gguf).

## Voice Lock

Ramble includes offline **Voice Lock**, which learns your voice locally in about 15 seconds and leaves out nearby speakers. With Voice v5 your voice profile steers the speech model itself; the profile is computed on your device by WeSpeaker ResNet34 (CC BY 4.0). In the tables above, `Profile ON` means Voice Lock is on, and `Profile OFF` is how Ramble hears before you teach it your voice or after you turn Voice Lock off.

Ramble stores one small (~1 KB) voice profile per microphone locally on your device (`voice-lock-profile.json` in app-private local storage). Profiles are excluded from iCloud Backup, Android Auto Backup, and cloud sync, are never uploaded, and can be deleted at any time in Settings → Voice Lock → **Delete voice profile**.

## Ramble freely, keep your own words

Think out loud, pause, stumble, or cancel a sentence with "scratch that". Deterministic Clean Verbatim rules remove fillers and false starts with 0 real words dropped across 160 blind test examples ([PR #73](https://github.com/mikwiseman/openramble/pull/73)) and never paraphrase you:

| You say | Ramble types |
|---|---|
| Um, so the deploy failed, uh, scratch that, the deploy passed. | The deploy passed. |
| It's a, uh, a leak. | It's a leak. |
| Мы, э, думаем, что, ээ, надо подождать. | Мы думаем, что надо подождать. |
| Um 5 Uhr treffen wir uns im Büro. | Um 5 Uhr treffen wir uns im Büro. |

## Install

- **Mac (macOS 14+, Apple Silicon and Intel).** Signed and notarized app in 26 interface languages (including right-to-left Hebrew) at [ramble.is](https://ramble.is/) or [GitHub Releases](https://github.com/mikwiseman/openramble/releases/latest).
- **iPhone (iOS 26+).** Offline app and system voice keyboard on the [App Store](https://apps.apple.com/app/openramble/id6841435208).
- **Windows and Linux.** Offline dictation and dual-track local meeting recording (microphone and system audio via WASAPI loopback or PipeWire/PulseAudio monitor, zero cloud upload). Download `.exe`, `.msi`, `.AppImage`, `.deb`, or `.rpm` from [desktop releases](https://github.com/mikwiseman/openramble/releases?q=desktop-v).
- **Android.** Offline app and voice keyboard on Google Play, or build from [`apps/android`](apps/android).
- **CLI and Linux server.** Transcribe files, meetings, and screen recordings locally ([`docs/guide.md`](docs/guide.md), [`docs/server.md`](docs/server.md)).

## Privacy and build from source

Ramble connects to the network only to download SHA-256 verified models (Hugging Face first, GitHub Releases fallback) and check for Sparkle updates. CI enforces the zero-network recognition surface on every commit ([`docs/privacy.md`](docs/privacy.md), [`scripts/check-network-surface.sh`](scripts/check-network-surface.sh), [`engine/scripts/check-symbols.sh`](engine/scripts/check-symbols.sh)).

```bash
git clone https://github.com/mikwiseman/openramble.git
cd openramble
./scripts/check.sh --fast
```

Full build, benchmark, and release docs live in [`docs/guide.md`](docs/guide.md), [`docs/benchmarks.md`](docs/benchmarks.md), [`docs/release.md`](docs/release.md), [CONTRIBUTING.md](CONTRIBUTING.md), and [SECURITY.md](SECURITY.md).

## License and credits

Source code is under the [MIT License](LICENSE), © 2026 Mik Wiseman (see [NOTICE](NOTICE) for marks). OpenRamble Voice v5 is fine-tuned from Moondream's [Parakeet Ultra](https://huggingface.co/moondream/parakeet-ultra) and NVIDIA's [Parakeet TDT 0.6B v3](https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3) with in-encoder speaker conditioning (`TS-FastConformer`) using WeSpeaker ResNet34-LM (`CC BY 4.0`). Model weights are published under CC BY 4.0 with zero training audio distributed. Full training dataset attributions, including Sber Golos (Public license with attribution and conditions reserved) and GigaAM-v4 (MIT), are listed in [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md) and [`engine/NOTICE.md`](engine/NOTICE.md).
