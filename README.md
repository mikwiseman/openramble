<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/ramble-night.svg">
  <img alt="Ramble. Think out loud. Even in a noisy room." src="docs/images/ramble.svg" width="100%">
</picture>

<p align="center">
  <a href="https://ramble.is/"><strong>Download Ramble</strong></a> · <a href="https://github.com/mikwiseman/openramble/releases/latest">Mac</a> · <a href="https://apps.apple.com/app/openramble/id6841435208">iPhone &amp; iPad</a> · <a href="https://play.google.com/store/apps/details?id=is.waiwai.dictation">Android</a> · <a href="https://github.com/mikwiseman/openramble/releases?q=desktop-v">Windows &amp; Linux</a>
</p>

**Ramble is free, open-source dictation for people who think as they speak.** Hold a key, talk through an idea and let go. Your words appear at the cursor. Dictation works offline after one model download. No account or subscription required.

## Change your mind

> **You say** Um, let's meet Thursday. Scratch that. Let's meet Friday at noon.<br>**Ramble types** Let's meet Friday at noon.

Add names and technical terms to your dictionary. In writing apps, pause after a sentence to start a new paragraph. [See the voice commands](docs/guide.md#voice-commands-and-terminal-behavior).

## Two voices, one mic

Read a short passage in a quiet spot to teach **Voice Lock** your voice. It takes about 15 seconds. Your voice profile stays on your device and helps Ramble follow you when the person at the next table starts talking.

We mixed two voices in 500 English and 500 Russian clips. The other speaker was as loud as you or louder. Here’s the **word error rate** for Voice v5.2 on desktop. Lower is better.

<picture>
  <source media="(max-width: 640px) and (prefers-color-scheme: dark)" srcset="docs/images/talk-over-small-night.svg">
  <source media="(max-width: 640px)" srcset="docs/images/talk-over-small.svg">
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/talk-over-night.svg">
  <img alt="English word error fell from 72.38% to 11.50% with a voice profile. Russian fell from 78.01% to 22.46%." src="docs/images/talk-over.svg" width="100%">
</picture>

Overlapping speech saw the largest drops in error. Compared with Voice v5.1, Voice v5.2 also cut Russian cafe error from 29.05% to 23.92%, Greek quiet error from 18.81% to 6.90%, and English-Russian code switching error from 7.60% to 3.53%, while leaking more words during pure cafe pauses (28.47 wpm in English and 12.30 wpm in Russian with a voice profile).

[Try the two-voice demo](research/crowded-rooms-2026-12/DEMO_TWO_VOICES.md) · [Compare all results](research/crowded-rooms-2026-12/results/voice-v5.2.md)

## Privacy

Your speech and transcripts stay on your device. No account or analytics. [See what uses the network](docs/privacy.md).

## Build with OpenRamble

Run the [speech engine](engine/README.md) with the [open model](https://huggingface.co/mikwiseman/openramble-voice-v5-gguf), transcribe files from the [command line](docs/guide.md#command-line-tool-openramble) or host a [Linux server](docs/server.md).

[Build from source](docs/guide.md#build-from-source) · [Engine benchmarks](research/ore-bench-2026-12/BOARD.md) · [Contribute](CONTRIBUTING.md) · [Security](SECURITY.md)

[MIT code](LICENSE) · [CC BY 4.0 weights and credits](THIRD_PARTY_LICENSES.md) · [Engine credits](engine/NOTICE.md) · [Trademarks](NOTICE)
