# OpenRamble

Free, open-source offline dictation built for noisy rooms. Hold a key, ramble freely, and let go. Your words appear at the cursor in any app, with filler words and false starts removed and nothing reworded.

OpenRamble runs on Mac, iPhone, Windows, Linux, and Android using our own speech engine ([`ore`](engine/README.md)) and our own open speech model ([OpenRamble Voice v3](https://huggingface.co/mikwiseman/openramble-voice-v3-gguf)). There is no account, no subscription, and no telemetry.

[Download](https://waiwai.is/ramble) | [ORE Speech Engine](engine/README.md) | [How we built Voice v3](https://waiwai.is/ramble/voice-v3) | [Hugging Face (GGUF)](https://huggingface.co/mikwiseman/openramble-voice-v3-gguf) | [Benchmarks](research/ore-bench-2026-12/BOARD.md)

## Built on our own speech engine (`ore`)

![OpenRamble ORE speech engine benchmark overview comparing Mac M4 Pro Metal and CPU, Linux Intel Xeon, Windows, Linux arm64, Apple M1, Intel Mac, and accuracy gates](docs/images/ore-engine-benchmarks.png)

[`ore`](engine/README.md) is a standalone Parakeet TDT speech engine written in plain C11 and Metal with zero third-party runtime dependencies. Every rival below was measured on the exact same base Parakeet v3 weights using interleaved ABBA rounds ([full methodology and raw data](research/ore-bench-2026-12/BOARD.md)):

- **Faster and more accurate than Apple Neural Engine CoreML.** On an M4 Pro across 200 clips (34.3 minutes of English and Russian), `ore` Metal finishes at 52.8 ms median (`174×` real time, 5.75% word error rate, 62 MB peak RAM), ahead of FluidAudio CoreML (59.6 ms, 6.72% error, 9 lost words), `transcribe.cpp` Metal (100.2 ms, 299 MB RAM), `parakeet-mlx` (161.9 ms, 18.3 GB peak footprint), and `sherpa-onnx` (278.6 ms, 8.16% error, 2.2 GB RAM). After a 5 second pause between sentences, `ore` keeps 95th percentile latency at 86.7 ms compared with 232.2 ms for CoreML and 503.8 ms for MLX.
- **Fast on every CPU, even when your computer is busy.** On a dedicated 4-core Linux Intel Xeon with no GPU, `ore` runs at 818 ms median (`11.5×` real time, 5.77% error, 770 MB RAM, 0.01 s load), ahead of `sherpa-onnx` (928 ms, 8.01% error, 1,097 MB RAM, 3.54 s load) and `transcribe.cpp` (1,162 ms, 1,316 MB RAM). Across Windows x86_64, Linux arm64, Apple M1, and Intel Mac CI runners, `ore` is `2.0×` to `2.9×` faster idle and up to `35×` faster under full CPU load, producing the identical SHA-256 output checksum (`b8fecc52e7b04045`) on all five architectures.
- **Live recognition while you speak.** Pause detection in the shared Rust core transcribes finished sentences in the background on Mac, iPhone, Windows, Linux, and Android, cutting key-release wait by `2.5×` on longer takes. A full 1-hour continuous recording finishes in 19.5 seconds (`185×` real time, 99.4% words preserved, bounded memory).
- **Drop-in C library and CLI.** Build [`engine/`](engine/README.md) with CMake, SwiftPM, or Cargo in seconds, with zero external runtime dependencies and CI-verified offline symbols:

```bash
cmake -S engine -B build && cmake --build build --parallel
./build/ore-cli run openramble-voice-v3-Q4_K_M.gguf speech.wav
```

See [`engine/README.md`](engine/README.md) for the full C API, benchmark tables, kernel dispatch (`metal`, `neon`, `avx512`, `avx2`, `sse`, `generic`), and the 8-bit pointwise convolution quantizer (`-70.8 MB` disk, 14/14 pass across 6,767 clips).

## Trained for noisy rooms (OpenRamble Voice v3)

![OpenRamble Voice v3 benchmark overview comparing noisy pauses, cafe chatter, Google SVQ, engine speed and memory, and Dictation Bench](research/voice-2026-11/publish/openramble-voice-v3-infographic.png)

All models below were measured locally on Apple Silicon with the same audio clips and scoring scripts (4-bit Mac gate; full 42-suite results at [waiwai.is/ramble/voice-v3](https://waiwai.is/ramble/voice-v3)):

| Benchmark | OpenRamble Voice v3 | FluidVoice Pro | Whisper Large-v3 Turbo | Apple Speech | Base Parakeet Ultra |
|---|---|---|---|---|---|
| Pauses beside background speech (-15 dB, EN / RU bad takes) | **3.0% / 4.0%** | 9.0% / 9.0% | 14.0% / 25.0% | 76.0% / n/a | 78.0% / 93.0% |
| Silence in 4-person cafe chatter (EN / RU words/min) | **1.0 / 2.5** | 30.5 / 48.9 | 33.6 / 27.9 | 22.6 / n/a | 53.5 / 67.8 |
| Google SVQ background speech (EN / RU extra words per 100) | **1.31 / 2.54** | 1.61 / 4.91 | n/a | 14.88 / n/a | 4.43 / 8.35 |
| Google SVQ background speech (RU word error rate) | **13.88%** | 16.60% | n/a | n/a | 20.57% |
| Dictation Bench zero-edit drafts (higher is better) | **53.6%** | 49.7% | n/a | n/a | 50.3% |

OpenRamble Voice v3 is open under CC BY 4.0 (25 European languages plus optional Hebrew) and runs in OpenRamble, [Handy](https://github.com/cjpais/Handy), [`transcribe.cpp`](https://github.com/handy-computer/transcribe.cpp), and PyTorch:

```bash
hf download mikwiseman/openramble-voice-v3-gguf openramble-voice-v3-Q8_0.gguf
```

Weights: [`mikwiseman/openramble-voice-v3-gguf`](https://huggingface.co/mikwiseman/openramble-voice-v3-gguf) (`F32`, `F16`, `Q8_0`, `Q6_K`, `Q5_K_M`, `Q4_K_M`) and [`mikwiseman/openramble-voice-v3`](https://huggingface.co/mikwiseman/openramble-voice-v3) (float32 safetensors).

## Ramble freely, keep your own words

Think out loud, pause, stumble, or cancel a sentence with "scratch that". Deterministic Clean Verbatim rules remove fillers and false starts with 0 real words dropped across 160 blind test examples ([PR #73](https://github.com/mikwiseman/openramble/pull/73)) and never paraphrase you:

| You say | OpenRamble types |
|---|---|
| Um, so the deploy failed, uh, scratch that, the deploy passed. | The deploy passed. |
| It's a, uh, a leak. | It's a leak. |
| Мы, э, думаем, что, ээ, надо подождать. | Мы думаем, что надо подождать. |
| Um 5 Uhr treffen wir uns im Büro. | Um 5 Uhr treffen wir uns im Büro. |

## Install

- **Mac (macOS 14+, Apple Silicon and Intel).** Signed and notarized app in 26 interface languages (including right-to-left Hebrew) at [waiwai.is/ramble](https://waiwai.is/ramble) or [GitHub Releases](https://github.com/mikwiseman/openramble/releases/latest).
- **iPhone (iOS 26+).** Offline app and system voice keyboard on the [App Store](https://apps.apple.com/app/openramble/id6841435208).
- **Windows and Linux.** Offline dictation and dual-track local meeting recording (microphone + system audio via WASAPI loopback or PipeWire/PulseAudio monitor, zero cloud upload). Download `.exe`, `.msi`, `.AppImage`, `.deb`, or `.rpm` from [desktop releases](https://github.com/mikwiseman/openramble/releases?q=desktop-v).
- **Android.** Offline app and voice keyboard on Google Play, or build from [`apps/android`](apps/android).
- **CLI and Linux server.** Transcribe files, meetings, and screen recordings locally ([`docs/guide.md`](docs/guide.md), [`docs/server.md`](docs/server.md)).

## Privacy and build from source

OpenRamble connects to the network only to download SHA-256 verified models (Hugging Face first, GitHub Releases fallback) and check for Sparkle updates. CI enforces the zero-network recognition surface on every commit ([`docs/privacy.md`](docs/privacy.md), [`scripts/check-network-surface.sh`](scripts/check-network-surface.sh), [`engine/scripts/check-symbols.sh`](engine/scripts/check-symbols.sh)).

```bash
git clone https://github.com/mikwiseman/openramble.git
cd openramble
./scripts/check.sh --fast
```

Full build, benchmark, and release docs live in [`docs/guide.md`](docs/guide.md), [`docs/benchmarks.md`](docs/benchmarks.md), [`docs/release.md`](docs/release.md), [CONTRIBUTING.md](CONTRIBUTING.md), and [SECURITY.md](SECURITY.md).

## License and credits

Source code is under the [MIT License](LICENSE), © 2026 Mik Wiseman (see [NOTICE](NOTICE) for marks). OpenRamble Voice v3 is fine-tuned from Moondream's [Parakeet Ultra](https://huggingface.co/moondream/parakeet-ultra) and NVIDIA's [Parakeet TDT 0.6B v3](https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3) and licensed under CC BY 4.0. Full notices are in [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md) and [`engine/NOTICE.md`](engine/NOTICE.md).
