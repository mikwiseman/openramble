# OpenRamble

Free, open-source offline dictation built for noisy rooms. Hold a key, ramble freely, and let go. Your words appear at the cursor in any app, with filler words and false starts removed and nothing reworded.

OpenRamble runs on Mac, iPhone, Windows, Linux, and Android using our own speech engine (`ore`) and our own open speech model ([OpenRamble Voice v3](https://huggingface.co/mikwiseman/openramble-voice-v3-gguf)). There is no account, no subscription, and no telemetry.

[Download](https://waiwai.is/ramble) | [How we built Voice v3](https://waiwai.is/ramble/voice-v3) | [Hugging Face (GGUF)](https://huggingface.co/mikwiseman/openramble-voice-v3-gguf) | [Hugging Face (float32)](https://huggingface.co/mikwiseman/openramble-voice-v3)

## Built for noisy rooms

Most local speech models break down in a cafe or office, pulling background speakers into your text whenever you pause. We trained [OpenRamble Voice v3](https://waiwai.is/ramble/voice-v3) to stay focused on your voice and built `ore`, a C and Metal speech engine with zero third-party runtime dependencies.

| Benchmark (4-bit Mac gate) | Base Parakeet Ultra | OpenRamble Voice v3 |
|---|---|---|
| Pauses beside a background speaker (-15 dB, EN / RU bad takes) | 78.0% / 93.0% | 3.0% / 4.0% |
| Silence in four-person cafe chatter (EN / RU invented words/min) | 53.5 / 67.8 | 0.0 / 0.0 |
| Recorded background speech, Google SVQ (EN / RU WER) | 14.39% / 20.57% | 11.72% / 13.88% |

On an M4 Pro Mac, `ore` finishes 30 seconds of audio in 133 ms using about 60 MB of peak memory. Read the full 42-suite benchmarks and training notes at [waiwai.is/ramble/voice-v3](https://waiwai.is/ramble/voice-v3).

## Ramble freely, keep your own words

Speak naturally, pause to think, repeat yourself, or cancel a thought with "scratch that". Deterministic rules strip filler words, stutters, and restarts without using an LLM to rewrite your meaning.

| You say | OpenRamble types |
|---|---|
| Um, so the deploy failed, uh, scratch that, the deploy passed. | The deploy passed. |
| It's a, uh, a leak. | It's a leak. |
| Мы, э, думаем, что, ээ, надо подождать. | Мы думаем, что надо подождать. |
| Um 5 Uhr treffen wir uns im Büro. | Um 5 Uhr treffen wir uns im Büro. |

Scored blind on 160 examples with 0 real words dropped ([PR #73](https://github.com/mikwiseman/openramble/pull/73)).

## Install

- **Mac (macOS 14+, Apple Silicon and Intel).** Download the signed and notarized app at [waiwai.is/ramble](https://waiwai.is/ramble) or [GitHub Releases](https://github.com/mikwiseman/openramble/releases/latest).
- **iPhone (iOS 26+).** Install from the [App Store](https://apps.apple.com/app/openramble/id6841435208).
- **Windows and Linux.** Download `.exe`, `.msi`, `.AppImage`, `.deb`, or `.rpm` from [desktop releases](https://github.com/mikwiseman/openramble/releases?q=desktop-v).
- **Android.** Source and build instructions live in [`apps/android`](apps/android).

## OpenRamble Voice v3 on Hugging Face

Our fine-tuned 25-language speech model is open under CC BY 4.0 and runs in OpenRamble, [Handy](https://github.com/cjpais/Handy), [`transcribe.cpp`](https://github.com/handy-computer/transcribe.cpp), and PyTorch:

- **GGUF weights (`F32`, `F16`, `Q8_0`, `Q6_K`, `Q5_K_M`, `Q4_K_M`).** [`mikwiseman/openramble-voice-v3-gguf`](https://huggingface.co/mikwiseman/openramble-voice-v3-gguf)
- **Full float32 safetensors.** [`mikwiseman/openramble-voice-v3`](https://huggingface.co/mikwiseman/openramble-voice-v3)

```bash
hf download mikwiseman/openramble-voice-v3-gguf openramble-voice-v3-Q8_0.gguf
```

## Also included

- **25 European languages plus optional Hebrew**, detected automatically ([`docs/guide.md`](docs/guide.md)).
- **Offline meeting, screen, and file transcription**, plus the `openramble` CLI and Linux server ([`docs/guide.md`](docs/guide.md), [`docs/server.md`](docs/server.md)).
- **Safe in terminals.** Protects code tokens, avoids stray newlines, and supports "Send it." in terminals ([`docs/guide.md`](docs/guide.md)).
- **Enforced offline privacy.** Connects only to download SHA-256 verified models (Hugging Face first, GitHub Releases fallback) and check for Sparkle updates ([`docs/privacy.md`](docs/privacy.md), enforced in CI by [`scripts/check-network-surface.sh`](scripts/check-network-surface.sh)).

## Build from source

```bash
git clone https://github.com/mikwiseman/openramble.git
cd openramble
./scripts/check.sh --fast
```

Full Mac, iPhone, and DMG build steps are in [`docs/guide.md`](docs/guide.md). See also [CONTRIBUTING.md](CONTRIBUTING.md), [SECURITY.md](SECURITY.md), [docs/release.md](docs/release.md), and [docs/benchmarks.md](docs/benchmarks.md).

## License and credits

Source code is under the [MIT License](LICENSE), © 2026 Mik Wiseman (see [NOTICE](NOTICE) for marks). OpenRamble Voice v3 is fine-tuned from Moondream's [Parakeet Ultra](https://huggingface.co/moondream/parakeet-ultra) and NVIDIA's [Parakeet TDT 0.6B v3](https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3) and licensed under CC BY 4.0. Full notices are in [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md) and [`engine/NOTICE.md`](engine/NOTICE.md).
