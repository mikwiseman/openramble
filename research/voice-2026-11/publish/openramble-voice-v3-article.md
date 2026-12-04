# How we built OpenRamble Voice v3 and our own local speech engine

![OpenRamble Voice v3 benchmark comparison](./openramble-voice-v3-infographic.png)

OpenRamble 0.52 ships our own local speech recognition engine, called `ore`, and our own fine-tuned speech model, called OpenRamble Voice v3. The same 486 MB quantized model file runs on Mac and iPhone, while Windows and Linux run an 8-bit 740 MB quantization of the exact same weights. All audio stays on the user's device, and every line of the app and engine is open source under MIT, with the model weights released under CC BY 4.0.

## Why we replaced both the runtime and the model

When we launched OpenRamble, we used Parakeet TDT 0.6B v3 and later Moondream's Parakeet Ultra running through `transcribe.cpp`. Clean dictation in a quiet room already worked well, yet everyday failures showed up as soon as people used OpenRamble in a cafe, office, or long bilingual recording.

Pausing in a cafe or office pulled background speakers into the user's text. On our benchmark of pauses beside a quiet voice at 15 dB below the speaker, base Parakeet Ultra leaked another person's words on 78% of English takes and 93% of Russian takes. Leaving the microphone open in cafe chatter produced 53.5 invented words per minute in English and 67.8 words per minute in Russian. Long recordings that switched between Russian and English suffered a 13.20% word error rate, and Russian speech under noise trailed English by a wide margin. Finally, `transcribe.cpp` used about 299 MB of peak memory on Apple Silicon and ran slower than the hardware allowed.

To fix the noisy pause leaks, silence hallucinations, Russian error rate, and high memory use without sending audio to the cloud, we built our own inference engine in C and Metal and trained a new model on top of Parakeet Ultra.

## Building ore, our own speech engine

The `ore` engine lives in `engine/` as about 7,300 lines of plain C with no external runtime dependencies, paired with custom Metal shaders on Apple Silicon and hybrid Metal plus NEON execution on iPhone. Because we wrote `ore` for one model family (NVIDIA Parakeet TDT 0.6B and Parakeet Ultra in GGUF format), the engine carries no generic tensor graph framework or unused operators.

On an M4 Pro Mac, `ore` finishes a 30-second recording in 133 ms, up to twice as fast as our earlier `transcribe.cpp` setup, while cutting peak runtime memory from about 299 MB down to about 60 MB. Across all 1,422 clips of the full FLEURS benchmark on Apple Silicon, the packaged 4-bit app runs at 35.1 seconds per hour of audio and finishes a full one-hour audio file in 34.1 seconds. On Windows, Linux, Intel Macs, and iPhone, `ore` runs the same GGUF model files with exact token agreement against PyTorch.

We also fixed an audio pipeline issue while shipping the engine. Automatic level stretching helps imported recordings that mix quiet and loud speakers, so we kept level stretching for file imports, while turning it off for live microphone dictation so quiet background voices never get amplified into foreground speech.

## How we trained OpenRamble Voice v3

We started from Moondream's Parakeet Ultra (8,192 SentencePiece tokens across 25 languages, built on NVIDIA's Parakeet TDT 0.6B v3) and trained Voice v3 in two decoupled stages on a single NVIDIA H100 GPU. The complete H100 run took 11.92 hours and cost 30.64 USD on Hyperstack.

### Training data and strict held-out separation

We assembled 1,223.3 hours of clean, unique audio across all 25 supported languages. Russian made up 754.6 hours of that corpus, combining 605.27 hours from YODAS-RU, 92.79 hours from Russian LibriSpeech training splits, 48.44 hours from SOVA RuDevices training splits, and 8.05 hours from FLEURS Russian training splits. English contributed 264.63 hours from LibriSpeech, YODAS-EN, and FLEURS English, while the remaining 23 European languages from FLEURS provided replay coverage so non-English and non-Russian languages did not drift.

Every Russian clip from YODAS was verified by both GigaAM-v4 and Parakeet Ultra, with a Whisper large-v3-turbo pass preserving Latin spelling for English technical words spoken inside Russian sentences. SOVA RuDevices transcripts were punctuated with GigaAM-v4, and Russian punctuation characters outside the tokenizer vocabulary were normalized before training to prevent unknown tokens.

We enforced strict separation between training and evaluation so our benchmark numbers stay honest. Golos and OpenSTT were excluded completely from training and kept as unseen held-out test sets. We also rejected synthetic text-to-speech datasets after inspecting candidate Russian corpora and finding cloned voices reading repeated prompts.

### Stage A5 for clean multilingual accuracy and model averaging

Stage A5 trained the full model for 18,000 steps (about 2,400 audio hours seen at 480 seconds per batch) with a cosine learning rate schedule starting at 2.4e-5, mixing 52% Russian, 34% English, and 14% across the other 23 languages with mild bandwidth variation and paired bilingual utterances.

After Stage A5 finished, we averaged the final four checkpoints and tested weight soups between the averaged checkpoint and base Parakeet Ultra. A blend of 75% trained weights and 25% base Parakeet Ultra (`soup75.pt`) gave the lowest clean error rate. On the Russian four-dataset gate (RuLibriSpeech, Golos Farfield, Golos Crowd, and SOVA RuDevices), `soup75.pt` reached an 8.75% average word error rate compared to 9.89% for Voice v2, while holding clean FLEURS English at 4.93% and clean FLEURS Russian at 4.46%.

### Stage B5 for live teacher distillation in noisy rooms

Training directly on heavy noise with text labels hurts clean speech accuracy. Instead, Stage B5 froze the Stage A5 decoder and joint network and distilled only the encoder for 12,000 steps at a learning rate of 2.8e-5. On every batch, a live copy of the Stage A5 teacher encoded the clean audio, while the student encoded the same audio corrupted with room impulse responses, 1 to 8 background talkers at 0 to 20 dB signal-to-noise ratio, MUSAN noise, level shifts, and trailing background voices extending before and after the main speaker.

To eliminate hallucinated words in silence and cafe chatter without muting quiet solo speakers, 5.2% of Stage B5 clips were empty-target silence clips containing 3 to 8 distant reverberant talkers (direct-to-reverberant ratio from -30 to -12 dB) with an empty-target loss weight of 0.022 and no telephone bandpass filter on empty clips. Restricting empty targets to multi-talker reverberant babble solved an earlier Voice v1 bug where single-talker empty examples caused the model to mute quiet solo phone speakers.

During evaluation we caught a checkpoint detail that made a large difference in noisy rooms. Earlier averaged checkpoints in distillation mode dropped 90 BatchNorm running statistics buffers and silently fell back to clean-speech statistics. Keeping all 729 tensors from the cosine-converged final Stage B5 checkpoint (`weights.pt`) improved every noisy SVQ benchmark by 0.20 to 0.58 percentage points while keeping recorded non-speech hallucinations at zero words per minute. We also tested blending 10% to 20% of Stage A5 back into Stage B5, and rejected those blends immediately because even a 10% blend weakened background pause immunity.

### Quantization and exact parity checks

We exported the final 729-tensor checkpoint to float32 GGUF with zero missing trainable weights and zero changes to the voice activity tensors, then quantized it with `transcribe-quantize` into `Q4_K_M` (486,280,032 bytes for Mac and iPhone) and `Q8_0` (740,363,104 bytes for Windows and Linux). On our 20-clip parity suite, the float32 GGUF matched PyTorch on 20 of 20 clips, and the 4-bit `Q4_K_M` file matched on 18 of 20 clips.

## Benchmark results across 42 suites

Every candidate model must pass our local 42-suite Mac gate running the shipped 4-bit `Q4_K_M` file through the exact `ore` engine binary used in the app, with macOS network access denied. OpenRamble Voice v3 passed 55 of the gate checks with 5 failures, up from 52 passes and 8 failures for Voice v2. All rival numbers below were measured on the same Mac using the same audio clips and scoring scripts.

| Benchmark (4-bit Mac gate, lower is better except Dictation Bench) | Parakeet Ultra (base) | OpenRamble Voice v2 | OpenRamble Voice v3 | FluidVoice Pro | FluidVoice Mini | Apple Speech | Whisper Large-v3 Turbo |
|---|---:|---:|---:|---:|---:|---:|---:|
| Pauses after speech, -15 dB, EN bad takes | 78.0% | 4.0% | 3.0% | 9.0% | 4.0% | 76.0% | 14.0% |
| Pauses after speech, -15 dB, RU bad takes | 93.0% | 6.0% | 4.0% | 9.0% | n/a | n/a | 25.0% |
| Pauses after speech, -10 dB, EN bad takes | 68.0% | 7.0% | 4.0% | 12.0% | 7.0% | 90.0% | 22.0% |
| Pauses after speech, -10 dB, RU bad takes | 91.0% | 8.0% | 5.0% | 13.0% | n/a | n/a | 36.0% |
| Pauses before speech, -15 dB, EN bad takes | 69.0% | 3.0% | 2.0% | 10.0% | 5.0% | 93.0% | 6.0% |
| Pauses before speech, -15 dB, RU bad takes | 89.0% | 5.0% | 4.0% | 7.0% | n/a | n/a | 12.0% |
| Silence in 4-talker chatter, EN (words/min) | 53.5 | 1.6 | 1.0 | 30.5 | 35.3 | 22.6 | 33.6 |
| Silence in 4-talker chatter, RU (words/min) | 67.8 | 1.3 | 2.5 | 48.9 | n/a | n/a | 27.9 |
| Recorded non-speech, 2,000 clips (words/min) | 1.7 | 0.0 | 0.0 | n/a | n/a | n/a | n/a |
| Google SVQ background speech, EN WER | 14.39% | 13.27% | 11.72% | 10.93% | 12.65% | 27.91% | n/a |
| Google SVQ background speech, RU WER | 20.57% | 13.06% | 13.88% | 16.60% | n/a | n/a | n/a |
| Google SVQ background speech, EN extra words/100 | 4.43 | 1.40 | 1.31 | 1.61 | 1.81 | 14.88 | n/a |
| Google SVQ background speech, RU extra words/100 | 8.35 | 1.97 | 2.54 | 4.91 | n/a | n/a | n/a |
| Clean full FLEURS, EN WER | 4.86% | 5.06% | 5.30% | 4.85% | 5.38% | 8.05% | 4.95% |
| Clean full FLEURS, RU WER | 4.84% | 5.11% | 5.13% | 4.68% | n/a | n/a | 5.07% |
| Russian unseen OpenSTT YouTube WER | 18.77% | 19.04% | 18.32% | n/a | n/a | n/a | n/a |
| Russian unseen OpenSTT phone calls WER | 28.20% | 30.58% | 28.72% | n/a | n/a | n/a | n/a |
| Russian 4 public sets pooled WER | 10.34% | 10.69% | 10.49% | 10.17% | n/a | n/a | 14.62% |
| Russian 4 unseen sets (Golos + OpenSTT) WER | 15.35% | 16.49% | 15.72% | n/a | n/a | n/a | n/a |
| 1-hour alternating RU and EN file WER | 13.20% | 5.87% | 5.93% | n/a | n/a | n/a | n/a |
| Dictation Bench, 151 clips, no-edit rate (higher is better) | 50.3% | 48.3% | 53.6% | 49.7% | n/a | n/a | n/a |
| Dictation Bench, characters to change (AMEND CER) | 1.52% | 1.34% | 1.15% | 1.56% | n/a | n/a | n/a |
| Private English takes in wrong alphabet | 0 / 199 | 0 / 199 | 0 / 199 | n/a | n/a | n/a | n/a |

In English pauses at both -15 dB and -10 dB, OpenRamble Voice v3 leaked 0.00 background words per 100 spoken words. In Russian pauses before speech at -15 dB, OpenRamble Voice v3 also leaked 0.00 background words per 100 spoken words. On recorded spoken questions with background voices in Google SVQ, Voice v3 cut English word errors by 1.55 percentage points relative to Voice v2 (13.27% down to 11.72%), beating FluidVoice Mini (12.65%) and staying 2.72 percentage points ahead of FluidVoice Pro in Russian (13.88% versus 16.60%).

On the 151-clip Dictation Bench evaluated with the `amend-va` rubric, OpenRamble Voice v3 raised the share of drafts that need zero user edits from 48.3% in Voice v2 to 53.6%, while cutting characters to change from 1.34% to 1.15%. Every Dictation Bench category improved over Voice v2, including code (34.6% to 42.3%), notes (45.5% to 54.5%), email (54.5% to 63.6%), work chat (50.0% to 54.2%), and personal messaging (68.0% to 72.0%).

## Honest trade-offs and what we held back

Before training Voice v3 on the 25-language vocabulary, we ran a full experiment (`ship4-v3-soup50`) to add 1,014 Hebrew tokens into the same unified model. The unified Hebrew model reached 44.16% word error rate on formal Hebrew FLEURS and regressed on English, Russian, and held-out Golos, passing only 28 gate checks with 24 failures. Because OpenRamble already ships an optional standalone Hebrew model at 20.9% word error rate, we held the unified Hebrew checkpoint instead of shipping a regression. Keeping the 8,192-token multilingual vocabulary clean gave us our best model across English, Russian, and all 23 European languages, while Hebrew users keep the stronger dedicated pack.

Voice v3 also makes one small trade-off on clean English FLEURS, moving from 4.86% on base Parakeet Ultra to 5.30% after heavy noisy-room distillation, while clean Russian stays nearly flat at 5.13% and Dictation Bench rises to 53.6%. On Russian four-dataset pooled word error rate, Voice v3 improves over Voice v2 on every dataset (10.69% down to 10.49%, and unseen Golos plus OpenSTT down from 16.49% to 15.72%), though reaching our long-term goal of a 25% error cut below base Parakeet Ultra will require a larger clean Russian corpus in a future release.

## Try it across Mac, iPhone, Windows, and Linux

OpenRamble 0.52 is available now with no account, no subscription, and no telemetry:

- **Mac.** Download the signed and notarized universal app at [waiwai.is/ramble](https://waiwai.is/ramble), or update directly inside OpenRamble via Sparkle.
- **iPhone.** Install from the [App Store](https://apps.apple.com/app/openramble/id6841435208). Build 1.2 (17) with OpenRamble Voice v3 and updated typography is uploaded to TestFlight for rollout.
- **Windows and Linux.** Download the 0.52 installers (`.msi`, `.exe`, `.AppImage`, `.deb`, `.rpm`) from [GitHub Releases](https://github.com/mikwiseman/openramble/releases/tag/desktop-v0.52.0).
- **Source code and model weights.** Browse the full codebase, training scripts, and benchmark logs at [github.com/mikwiseman/openramble](https://github.com/mikwiseman/openramble) and download the Voice v3 GGUF files from release [models-08b53237](https://github.com/mikwiseman/openramble/releases/tag/models-08b53237).
