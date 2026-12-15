# OpenRamble

Free, open-source offline dictation built for noisy rooms and natural rambling. Hold a key, speak freely across languages, and let go. Your words appear at the cursor in any app, with filler words and false starts removed and nothing reworded.

OpenRamble runs on Mac, iPhone, Windows, Linux, and Android using our own speech engine ([`ore`](engine/README.md)) and our own open speech model ([OpenRamble Voice v4](https://huggingface.co/mikwiseman/openramble-voice-v4-gguf)). There is no account, no subscription, and no telemetry.

[Download](https://waiwai.is/ramble) | [ORE Speech Engine](engine/README.md) | [OpenRamble Voice v4 (Hugging Face)](https://huggingface.co/mikwiseman/openramble-voice-v4-gguf) | [Engine Benchmarks](research/ore-bench-2026-12/BOARD.md)

## Built on our own speech engine (`ore`)

![OpenRamble ORE speech engine benchmark overview comparing Mac M4 Pro Metal and CPU, Linux Intel Xeon, Windows, Linux arm64, Apple M1, Intel Mac, and accuracy gates](docs/images/ore-engine-benchmarks.png)

[`ore`](engine/README.md) is a standalone Parakeet TDT speech engine written in plain C11 and Metal with zero third-party runtime dependencies. Every engine comparison below was measured on identical base Parakeet TDT 0.6B v3 weights using interleaved ABBA rounds ([full methodology and raw data](research/ore-bench-2026-12/BOARD.md)):

- **Faster and more accurate than Apple Neural Engine CoreML.** On an M4 Pro across 200 clips (34.3 minutes of English and Russian), `ore` Metal finishes at 52.8 ms median (`174×` real time, 5.75% word error rate, 62 MB peak RAM), ahead of FluidAudio CoreML (59.6 ms, 6.72% error, 9 lost words), `transcribe.cpp` Metal (100.2 ms, 299 MB RAM), `parakeet-mlx` (161.9 ms, 18.3 GB peak footprint), and `sherpa-onnx` (278.6 ms, 8.16% error, 2.2 GB RAM). After a 5 second pause between sentences, `ore` keeps 95th percentile latency at 86.7 ms compared with 232.2 ms for CoreML and 503.8 ms for MLX.
- **Fast on every CPU, even when your computer is busy.** On a dedicated 4-core Linux Intel Xeon with no GPU, `ore` runs at 818 ms median (`11.5×` real time, 5.77% error, 770 MB RAM, 0.01 s load), ahead of `sherpa-onnx` (928 ms, 8.01% error, 1,097 MB RAM, 3.54 s load) and `transcribe.cpp` (1,162 ms, 1,316 MB RAM). Across Windows x86_64, Linux arm64, Apple M1, and Intel Mac CI runners, `ore` is `2.0×` to `2.9×` faster idle and up to `35×` faster under full CPU load, producing the identical SHA-256 output checksum (`b8fecc52e7b04045`) on all five architectures. On OpenRamble Voice v4, the 486 MB `Q4_K_M` file runs 6% to 10% faster than `Q8_0` on x86_64 AVX2 CPUs with identical output, so all five platforms ship the same 486 MB file.
- **Live recognition while you speak.** Pause detection in the shared Rust core transcribes finished sentences in the background on Mac, iPhone, Windows, Linux, and Android, cutting key-release wait by `2.5×` on longer takes. On a 59 minute continuous mixed Russian and English recording (`3,543 s`, 6,622 reference words), Voice v4 with the simplified `ore` engine keeps 6,591 words (`99.53%` retention) in 114.9 seconds on 8 x86_64 CPU threads (`30.8×` real time, 866 MB peak RSS), and recovers 5,865 words on the extreme mixed-volume stress version (973 more words than Voice v3).
- **Drop-in C library and CLI.** Build [`engine/`](engine/README.md) with CMake, SwiftPM, or Cargo in seconds, with zero external runtime dependencies and CI-verified offline symbols:

```bash
cmake -S engine -B build && cmake --build build --parallel
./build/ore-cli run openramble-voice-v4-Q4_K_M.gguf speech.wav
```

See [`engine/README.md`](engine/README.md) for the full C API, benchmark tables, kernel dispatch (`metal`, `neon`, `avx512`, `avx2`, `sse`, `generic`), and the 8-bit pointwise convolution quantizer (`-70.8 MB` disk, 14/14 pass across 6,767 clips).

## Trained for noisy rooms and multilingual rambling (OpenRamble Voice v4)

OpenRamble Voice v4 fits 25 European languages, automatic language detection, and a built-in voice activity head inside one 486 MB 4-bit file (`openramble-voice-v4-Q4_K_M.gguf`). The paired measurements below were run on Linux `x86_64` with the exact shipped GGUF files in our current `ore` engine (`5e0cdb5`, zero statistically significant regressions across all 50 rows of the official 13-cohort `judge.py` gate) paired against Voice v3 on the exact same engine binary and against recorded comparators with 95% cluster-bootstrap intervals. Fresh Apple Silicon Metal timings on signed macOS 0.57.0 will be added when that Mac release ships.

| Benchmark | Voice v3 (`Q4_K_M`) | Voice v4 (`Q4_K_M`, 486 MB) | Reference comparator / paired 95% CI vs v3 |
|---|---:|---:|---|
| Dictation Bench zero-edit rate (151 clips, higher is better) | 52.32% | **52.98%** | +0.66 pp [-3.97, +5.30] (151/151 identical on `5e0cdb5`) |
| Dictation Bench characters to change (lower is better) | 1.14% | **1.04%** | Qwen3 ASR 1.19%, FluidVoice Pro 1.56% |
| Clean FLEURS EN / RU word error rate (100 clips each) | 5.89% / 5.58% | **5.80% / 5.21%** | -0.09 [-0.52, +0.36] / -0.37 [-1.09, +0.31] |
| Clean FLEURS Greek word error rate (`el`, 50 clips) | 32.52% | **17.11%** | -15.41 pp vs Voice v3 |
| Bilingual EN and RU switch word error rate (100 clips) | 5.76% | **5.45%** | -0.31 [-0.70, +0.07]; Qwen3 ASR 36.65% (-31.20 pp) |
| Trilingual EN, RU, and EL switch word error rate (50 clips) | 14.85% | **9.92%** | -4.93 [-6.24, -3.65] vs v3; TheStage 51.31% |
| Cafe chatter EN / RU (`N1`, 100 clips each) | 8.09% / 12.11% | **8.04% / 11.37%** | -0.05 [-0.61, +0.56] / -0.74 [-1.89, +0.33] |
| Google SVQ real-room background speech EN / RU (`N2`, 730 / 761 clips) | 11.72% / 13.88% | **11.46% / 13.33%** | RU -3.27 [-4.71, -1.91] ahead of FluidVoice Pro (16.60%) |
| Silence in 4-person cafe chatter EN / RU (`N3`, words/min) | 1.42 / 3.98 | **3.17 / 3.40** | +1.75 [0.00, +4.90] / -0.58 [-3.98, +2.88] (level) |
| Recorded non-speech sounds (`N4`, 2,000 clips, total words) | 2 | **6** | +4 [-2.02, +12.16] (level with v3) |
| Distant speaker alone EN / RU (`N5`, words/min, lock off) | 52.82 / 63.26 | **47.84 / 52.37** | RU -10.89 [-18.48, -4.44] vs v3 |
| Talk-over EN / RU (`N6`, 100 clips each) | 12.58% / 14.67% | **13.47% / 13.07%** | +0.89 [-0.32, +2.21] / -1.59 [-3.85, +0.22]; FluidVoice Pro RU 15.57% |
| Noisy Greek (`X1 el`, 25 clips) | 46.51% | **33.39%** | -13.12 [-17.11, -8.97] vs Voice v3 |
| Other 22 European languages mean WER (1,100 clips) | 11.41% | **10.88%** | Zero regressions; `bg`, `ro`, `sl` significantly better |
| Short quiet replies kept (60 clean / 60 noisy / 60 pure noise) | 35 / 13 / 0 | **38 / 21 / 0** | +3 clean, +8 noisy, 0 false accepts on pure noise |

OpenRamble Voice v4 is open under CC BY 4.0 (25 European languages plus optional Hebrew) and runs in OpenRamble, [Handy](https://github.com/cjpais/Handy), and [`transcribe.cpp`](https://github.com/handy-computer/transcribe.cpp):

```bash
hf download mikwiseman/openramble-voice-v4-gguf openramble-voice-v4-Q4_K_M.gguf
```

Weights: [`mikwiseman/openramble-voice-v4-gguf`](https://huggingface.co/mikwiseman/openramble-voice-v4-gguf) (`Q4_K_M` 486 MB and `Q8_0` 740 MB). Previous Voice v3 weights and safetensors remain available at [`mikwiseman/openramble-voice-v3-gguf`](https://huggingface.co/mikwiseman/openramble-voice-v3-gguf) and [`mikwiseman/openramble-voice-v3`](https://huggingface.co/mikwiseman/openramble-voice-v3).

## Hear-only-me Voice Profile

OpenRamble includes an optional offline Voice Profile (`ore_speaker.c`, running WeSpeaker ResNet34 under CC BY 4.0) that enrolls your voice locally and filters out nearby speakers who talk during your pauses. When turned off or before enrollment, recognition is byte-identical pass-through (`648/648` takes).

On a sealed 72-speaker held-out benchmark (36 speaker pairs, 648 takes, 128.4 minutes of audio, zero threshold tuning on the test split) running shipped Voice v4 `Q4_K_M` on 4 x86_64 AVX2 threads:

- **Enrollment and security:** 72 of 72 unseen speakers passed enrollment, and 72 of 72 mid-enrollment stranger attempts were blocked.
- **Interruption blocking:** Bystander leakage across 360 pause takes dropped from 173.01 words per minute to **4.46 words per minute** (95% CI `[1.08, 8.76]`, a 97.4% reduction; 0.29 words per minute in clean rooms). Thinking pauses (4 seconds) dropped from 170.00 to **2.08 words per minute**.
- **Trade-off and speed:** Speaker scanning ran in **282.2 ms** median on 12 second clips (`21.8 ms/s`), with a measured `+3.10 pp` extra owner word loss trade-off in unseen reverberant rooms (`+2.32 pp` on owner-only control).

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
- **Windows and Linux.** Offline dictation and dual-track local meeting recording (microphone and system audio via WASAPI loopback or PipeWire/PulseAudio monitor, zero cloud upload). Download `.exe`, `.msi`, `.AppImage`, `.deb`, or `.rpm` from [desktop releases](https://github.com/mikwiseman/openramble/releases?q=desktop-v).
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

Source code is under the [MIT License](LICENSE), © 2026 Mik Wiseman (see [NOTICE](NOTICE) for marks). OpenRamble Voice v4 is fine-tuned from Moondream's [Parakeet Ultra](https://huggingface.co/moondream/parakeet-ultra) and NVIDIA's [Parakeet TDT 0.6B v3](https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3) using permissive attribution-only corpora and licensed under CC BY 4.0. Voice Profile runs WeSpeaker ResNet34 under CC BY 4.0. Full notices are in [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md) and [`engine/NOTICE.md`](engine/NOTICE.md).
