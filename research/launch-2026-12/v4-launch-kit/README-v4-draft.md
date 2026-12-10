<!--
DRAFT ONLY. Replace all [V4_NUMBER] placeholders with measured v4 results before merging to README.md.
Optional Product Hunt banner below can be enabled 7 days before Monday 11 January 2027 and removed on 12 January.
-->

<!-- Optional Product Hunt Monday 11 January banner:
> Launching OpenRamble on Product Hunt on Monday 11 January 2027. [Follow the launch page for notify-me updates](https://www.producthunt.com/products/openramble) (no account needed to download OpenRamble today).
-->

# OpenRamble

Free, open-source offline dictation for people who think out loud around other people. Hold a key, ramble for as long as you want, and let go. Your words appear at the cursor in any app, with filler words and false starts removed and nothing reworded.

OpenRamble runs on Mac, iPhone, Android, and early Windows and Linux builds using our own C and Metal speech engine ([`ore`](engine/README.md)) and our own open speech model (OpenRamble Voice v4, `[V4_NUMBER]` MB 4-bit GGUF; Voice v3 is 486 MB at [`mikwiseman/openramble-voice-v3-gguf`](https://huggingface.co/mikwiseman/openramble-voice-v3-gguf)). There is no account, no subscription, and no analytics in the app.

[Download](https://waiwai.is/ramble) | [ORE Speech Engine](engine/README.md) | [Pause-Leak Benchmark Kit](benchmarks/pause-leak/README.md) | [Leaderboard Kits](benchmarks/leaderboards/hf-open-asr/model_card_template.md) | [Hugging Face](https://huggingface.co/mikwiseman/openramble-voice-v3-gguf)

## Built around how developers actually dictate

- **Never cuts off or loses a take.** OpenRamble has no take length cap in code, unlike cloud and IDE voice tools that stop after 5 to 20 minutes or on silence. Takes longer than five minutes stream while you keep talking, every take stays in searchable local History (`⌘K`), your clipboard is restored after paste, and `⌃⌘V` pastes your last take if no field was focused.
- **Stays quiet when you pause in a busy room.** When you stop to think while four distant voices keep talking, Voice v3 types 0.97 words per minute in English and 3.03 in Russian (`[V4_NUMBER]` in v4), compared with 23 to 47 words per minute for five other local models, and 0 words across 2,000 recorded non-speech sounds (ESC-50).
- **Spells technical names and project terms offline.** OpenRamble passes your personal dictionary, active text field identifiers, and offline written-form rules into recognition so names like `Qwen 3`, `Claude`, `Gemini`, and `TestFlight` come out spelled right without sending screenshots to a cloud server, while guarding ordinary sentences against false flips (`[V4_NUMBER]`% term recall, `[V4_NUMBER]`% false flips).
- **Removes fillers without rewriting your prompt.** Deterministic Clean Verbatim deletes "um", "uh", stutters, restarts, and spoken cancellations ("scratch that") with 0 real words dropped across 160 blind test examples ([PR #73](https://github.com/mikwiseman/openramble/pull/73)). Backticks, file paths, URLs, flags, and CamelCase stay untouched, because no language model sits in the dictation loop to paraphrase instructions or drop "not".
- **Fast on your own hardware with open code and open weights.** The `ore` C11 and Metal engine has zero external runtime dependencies, verifies zero network symbols in CI, and lands finished text in `[V4_NUMBER]` ms after key release on Apple Silicon (v3 median engine latency is 52.8 ms on M4 Pro Metal for base Parakeet v3 weights, and 133 ms for a 30-second clip).

## Pause leak and accuracy benchmarks

All crowd-room mixtures are built from pinned public Google FLEURS test utterances (revision `70bb2e84b976b7e960aa89f1c648e09c59f894dd`, CC BY 4.0) using [`benchmarks/pause-leak/reproduce.py`](benchmarks/pause-leak/reproduce.py). Because these room mixtures are simulated on a computer, we also publish real phone recordings from Google SVQ (`benchmarks/leaderboards/google-mseb-svq/`) and third-party leaderboard kits (`benchmarks/leaderboards/`).

The shipped Mac and iPhone apps run the 4-bit `Q4_K_M` GGUF file (486 MB in v3; `[V4_NUMBER]` MB in v4), while Windows and Linux run the 8-bit `Q8_0` GGUF file (740 MB in v3). Public Hugging Face boards run the full-precision checkpoint. You can measure the exact `F32` versus `Q8_0` versus `Q4_K_M` difference on identical clips with `benchmarks/leaderboards/hf-open-asr/quant_delta.py`.

| Test (English / Russian, 4-bit Mac build for OpenRamble) | OpenRamble Voice v4 | OpenRamble Voice v3 | Fluid Speech Pro | Whisper Large-v3 Turbo | Apple DictationTranscriber |
|---|---:|---:|---:|---:|---:|
| Pause while 4 distant voices talk (`only_babble4`, words/min, lower is better) | `[V4_NUMBER]` | 0.97 / 3.03 | 30.5 / 48.9 | 33.6 / 27.9 | 0.0 / 0.0 |
| Talking over the same 4 voices (`babble4_5`, WER %, lower is better) | `[V4_NUMBER]` | 8.23% / 12.40% | 7.72% / n/a | n/a | 29.7% / 26.5% |
| Pause while 1 distant voice talks (`only_far1`, words/min, lower is better) | `[V4_NUMBER]` | 28.0 / 54.2 | 103+ | 103.0 | 54.0 |
| Voice keeps talking after you pause (`after15`, bad takes of 100) | `[V4_NUMBER]` | 3 / 3 | 9 / 9 | 14 / 25 | 13 / n/a |
| Quiet room (`FLEURS`, WER %, lower is better) | `[V4_NUMBER]` | 5.28% / 5.11% | 4.85% / 4.68% | 4.95% / n/a | 12.82% / n/a |
| 2,000 recorded non-speech sounds (ESC-50, words written) | `[V4_NUMBER]` | 0 | n/a | n/a | n/a |
| Google SVQ background speech (MSEB scorer, WER %) | `[V4_NUMBER]` | `[V4_NUMBER]` (our scorer: 11.78% / 13.83%) | n/a (our scorer: 10.93% / 16.60%) | n/a (Whisper Large-v3 on MSEB: 25.37% / 14.00%) | n/a (our scorer: 16.7% / n/a) |

Honest limits:

- **Quiet rooms.** On clean English speech, Fluid Speech Pro (4.85%) and Whisper Large-v3 Turbo (4.95%) make slightly fewer errors than Voice v3 (5.28%). Voice v4 targets `[V4_NUMBER]`%.
- **One nearby clear voice.** Ignoring one clear person talking across the room is harder than ignoring four overlapping voices for every model (Voice v3 writes 28 wpm in English, compared with 54 to 138 for rivals; Voice v4 targets under 10 wpm). A voice as loud as yours right beside the microphone still gets transcribed.
- **Occasional empty takes in heavy real noise.** On real SVQ recordings in Voice v3, the model returned empty text on 14 of 730 English background-speech clips and 30 of 746 traffic clips. On Mac and iPhone, OpenRamble keeps the recording locally so nothing you said is lost.
- **Measured languages.** Noise and pause-leak numbers are measured in English and Russian. The remaining 23 European languages inherit base Parakeet TDT v3 coverage and are not yet measured on pause leak.

Reproduce the pause-leak table in one command:

```bash
cmake -S engine -B build && cmake --build build --parallel --target ore-cli
uv run --with jiwer==4.0.0 --with numpy \
  python3 benchmarks/pause-leak/reproduce.py \
  --model openramble-voice-v3-Q4_K_M.gguf \
  --ore-cli ./build/ore-cli \
  --suite all --generate
```

## Built on our own speech engine (`ore`)

[`ore`](engine/README.md) is a standalone Parakeet TDT engine written in plain C11 and Metal with zero external runtime dependencies. Every engine row below was measured on identical base Parakeet TDT 0.6B v3 weights using interleaved ABBA rounds on 200 English and Russian FLEURS clips ([full methodology](research/ore-bench-2026-12/BOARD.md)). Engine benchmarks compare runtimes on identical weights and are separate from model accuracy above.

- **Apple Silicon (M4 Pro Metal).** `ore` Metal finishes at 52.8 ms median (`174.3x` real time, 5.75% pooled WER, 62 MB peak RSS), ahead of FluidAudio CoreML on the Neural Engine (59.6 ms, 6.72% WER, 9 lost words), `transcribe.cpp` Metal (100.2 ms, 299 MB RSS), `parakeet-mlx` (161.9 ms, 18.3 GB peak footprint), and `sherpa-onnx` (278.6 ms, 8.16% WER, 2.2 GB RSS). After a 5-second idle pause, `ore` holds p95 latency at 86.7 ms versus 232.2 ms for CoreML and 503.8 ms for MLX.
- **CPUs under load.** On a dedicated 4-core Linux Intel Xeon with no GPU, `ore` runs at 817.7 ms median (`11.5x` real time, 5.77% WER, 770 MB RSS, 0.01 s load), ahead of `sherpa-onnx` (928.4 ms, 8.01% WER, 1,097 MB RSS, 3.54 s load) and `transcribe.cpp` (1,161.7 ms, 1,316 MB RSS). Across Windows x86_64, Linux arm64, Apple M1, and Intel Mac CI runners, `ore` runs `2.0x` to `2.9x` faster idle and `3.0x` to `32x` faster under 100% CPU load, producing the identical SHA-256 output checksum (`b8fecc52e7b04045`).
- **One-hour files and release wait.** A 1-hour continuous recording finishes in 22 to 26 seconds on an M4 Pro with Voice v3 (`[V4_NUMBER]` seconds with Voice v4) in bounded memory. Live pause segmentation transcribes finished sentences while you speak so release wait drops to `[V4_NUMBER]` ms.

```bash
cmake -S engine -B build && cmake --build build --parallel
./build/ore-cli run openramble-voice-v3-Q4_K_M.gguf speech.wav
```

## Ramble freely, keep your own words

Think out loud, pause, stumble, or cancel a sentence with "scratch that". Clean Verbatim removes fillers and restarts without paraphrasing, and offline term rules fix written spellings for technical names:

| You say | OpenRamble types |
|---|---|
| Um, so the deploy failed, uh, scratch that, the deploy passed. | The deploy passed. |
| It's a, uh, a leak. | It's a leak. |
| Let's compare qwen three, claude, and gemini before pushing to test flight. | Let's compare Qwen 3, Claude, and Gemini before pushing to TestFlight. |
| Мы, э, думаем, что, ээ, надо подождать. | Мы думаем, что надо подождать. |
| Um 5 Uhr treffen wir uns im Büro. | Um 5 Uhr treffen wir uns im Büro. |

## Install

- **Mac (macOS 14+, Apple Silicon; Intel experimental).** Signed and notarized app in 26 interface languages (including right-to-left Hebrew) at [waiwai.is/ramble](https://waiwai.is/ramble) or [GitHub Releases](https://github.com/mikwiseman/openramble/releases/latest).
- **iPhone (iOS 26+).** Offline app and system voice keyboard on the [App Store](https://apps.apple.com/app/openramble/id6841435208).
- **Android.** Offline app and voice keyboard on [Google Play](https://play.google.com/store/apps/details?id=is.waiwai.dictation), or build from [`apps/android`](apps/android).
- **Windows and Linux (early versions).** Download `.exe`, `.msi`, `.AppImage`, `.deb`, or `.rpm` from [desktop releases](https://github.com/mikwiseman/openramble/releases?q=desktop-v).
- **CLI and agent hooks.** Transcribe files, meetings, and screen recordings locally, or wire OpenRamble into coding agents ([`docs/guide.md`](docs/guide.md), [`docs/server.md`](docs/server.md)).

## Privacy and build from source

There is no account, no subscription, and no analytics in the app. The marketing website (`waiwai.is`) runs Google Analytics, while the OpenRamble app itself connects to the network only when you start a SHA-256 verified model download or check for Sparkle updates on Mac (which you can turn off). CI enforces the zero-network recognition surface on every commit ([`docs/privacy.md`](docs/privacy.md), [`scripts/check-network-surface.sh`](scripts/check-network-surface.sh), [`engine/scripts/check-symbols.sh`](engine/scripts/check-symbols.sh)).

```bash
git clone https://github.com/mikwiseman/openramble.git
cd openramble
./scripts/check.sh --fast
```

## License and credits

Source code is licensed under the [MIT License](LICENSE), copyright 2026 Mik Wiseman (see [NOTICE](NOTICE) for marks). OpenRamble Voice weights are fine-tuned from Moondream's [Parakeet Ultra](https://huggingface.co/moondream/parakeet-ultra) and NVIDIA's [Parakeet TDT 0.6B v3](https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3) and licensed under CC BY 4.0. Full notices are in [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md) and [`engine/NOTICE.md`](engine/NOTICE.md).
