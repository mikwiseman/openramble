# OpenRamble

Free, open-source offline dictation built for noisy rooms. Hold a key, ramble freely, and let go. Your words appear at the cursor in any app, with filler words and false starts removed and nothing reworded.

OpenRamble runs on Mac, iPhone, Windows, Linux, and Android using our own speech engine (`ore`) and our own open speech model ([OpenRamble Voice v3](https://huggingface.co/mikwiseman/openramble-voice-v3-gguf)). There is no account, no subscription, and no telemetry.

[Download](https://waiwai.is/ramble) | [How we built Voice v3](https://waiwai.is/ramble/voice-v3) | [Hugging Face (GGUF)](https://huggingface.co/mikwiseman/openramble-voice-v3-gguf) | [Hugging Face (float32)](https://huggingface.co/mikwiseman/openramble-voice-v3)

![OpenRamble Voice v3 benchmark overview comparing noisy pauses, cafe chatter, Google SVQ, engine speed and memory, and Dictation Bench](research/voice-2026-11/publish/openramble-voice-v3-infographic.png)

## Where OpenRamble leads

- **Noisy rooms and background voices.** In pauses beside a background speaker (-15 dB), Voice v3 leaks other people's speech on 3.0% of English takes and 4.0% of Russian takes, compared with 9.0% / 9.0% for FluidVoice Pro, 14.0% / 25.0% for Whisper Large-v3 Turbo, 76.0% for Apple Speech, and 78.0% / 93.0% for base Parakeet Ultra.
- **Silence without invented words.** Left open in four-person cafe chatter, Voice v3 averages 1.0 word per minute in English and 2.5 in Russian, down from 22.6 to 67.8 across the other tested models, and invents 0.0 words per minute across 2,000 recorded non-speech clips.
- **Drafts ready to send without editing.** On the 151-clip Dictation Bench (code, notes, email, work chat, and messaging), Voice v3 produces 53.6% zero-edit drafts with 1.15% characters to change, ahead of base Parakeet Ultra (50.3%, 1.52%) and FluidVoice Pro (49.7%, 1.56%).
- **Fast, lightweight native engine (`ore`).** Written in C and Metal with zero third-party runtime dependencies, `ore` transcribes 30 seconds of audio in 133 ms on an M4 Pro (about 2x faster than `transcribe.cpp`), uses about 60 MB of peak memory (down from about 299 MB), and finishes a 1-hour file in 34.1 seconds.
- **Ramble freely without LLM rewording.** Deterministic rules strip filler words, stutters, restarts, and "scratch that" with 0 real words dropped across 160 blind test examples ([PR #73](https://github.com/mikwiseman/openramble/pull/73)), while keeping your own phrasing intact.
- **Open code, open weights, verified offline.** Both the app and engine are MIT licensed, OpenRamble Voice v3 weights are CC BY 4.0 on Hugging Face, and CI enforces the zero-network recognition surface on every commit ([`docs/privacy.md`](docs/privacy.md)).

### Head-to-head on the same Mac

All models below were measured locally on Apple Silicon with the same audio clips and scoring scripts (4-bit Mac gate; full 42-suite results at [waiwai.is/ramble/voice-v3](https://waiwai.is/ramble/voice-v3)):

| Benchmark | OpenRamble Voice v3 | FluidVoice Pro | Whisper Large-v3 Turbo | Apple Speech | Base Parakeet Ultra |
|---|---|---|---|---|---|
| Pauses beside background speech (-15 dB, EN / RU bad takes) | **3.0% / 4.0%** | 9.0% / 9.0% | 14.0% / 25.0% | 76.0% / n/a | 78.0% / 93.0% |
| Silence in 4-person cafe chatter (EN / RU words/min) | **1.0 / 2.5** | 30.5 / 48.9 | 33.6 / 27.9 | 22.6 / n/a | 53.5 / 67.8 |
| Google SVQ background speech (EN / RU extra words per 100) | **1.31 / 2.54** | 1.61 / 4.91 | n/a | 14.88 / n/a | 4.43 / 8.35 |
| Google SVQ background speech (RU word error rate) | **13.88%** | 16.60% | n/a | n/a | 20.57% |
| Dictation Bench zero-edit drafts (higher is better) | **53.6%** | 49.7% | n/a | n/a | 50.3% |

## Ramble freely, keep your own words

Think out loud, pause, stumble, or cancel a sentence with "scratch that". Clean Verbatim deletes only fillers and false starts and never paraphrases you:

| You say | OpenRamble types |
|---|---|
| Um, so the deploy failed, uh, scratch that, the deploy passed. | The deploy passed. |
| It's a, uh, a leak. | It's a leak. |
| Мы, э, думаем, что, ээ, надо подождать. | Мы думаем, что надо подождать. |
| Um 5 Uhr treffen wir uns im Büro. | Um 5 Uhr treffen wir uns im Büro. |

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
- **The Mac app in 26 languages.** Menus, Settings and the first run follow your Mac's language, from Bulgarian to Ukrainian, with Hebrew laid out from the right. Change it on the first screen or in Settings.
- **Offline meeting, screen, and file transcription**, plus the `openramble` CLI and Linux server ([`docs/guide.md`](docs/guide.md), [`docs/server.md`](docs/server.md)).
- **Safe in terminals.** Protects code tokens, avoids stray newlines, and supports "Send it." in terminals ([`docs/guide.md`](docs/guide.md)).
- **Enforced offline privacy.** Connects only to download SHA-256 verified models (Hugging Face first, GitHub Releases fallback) and check for Sparkle updates ([`docs/privacy.md`](docs/privacy.md), checked in CI by [`scripts/check-network-surface.sh`](scripts/check-network-surface.sh)).

## Build from source

```bash
git clone https://github.com/mikwiseman/openramble.git
cd openramble
./scripts/check.sh --fast
```

Full Mac, iPhone, and DMG build steps are in [`docs/guide.md`](docs/guide.md). See also [CONTRIBUTING.md](CONTRIBUTING.md), [SECURITY.md](SECURITY.md), [docs/release.md](docs/release.md), and [docs/benchmarks.md](docs/benchmarks.md).

## License and credits

Source code is under the [MIT License](LICENSE), © 2026 Mik Wiseman (see [NOTICE](NOTICE) for marks). OpenRamble Voice v3 is fine-tuned from Moondream's [Parakeet Ultra](https://huggingface.co/moondream/parakeet-ultra) and NVIDIA's [Parakeet TDT 0.6B v3](https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3) and licensed under CC BY 4.0. Full notices are in [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md) and [`engine/NOTICE.md`](engine/NOTICE.md).
