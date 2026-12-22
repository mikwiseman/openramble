<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/ramble-night.svg">
  <img alt="Ramble. Think out loud. Even in a noisy room." src="docs/images/ramble.svg" width="100%">
</picture>

<p align="center">
  <a href="https://ramble.is/"><strong>Download Ramble</strong></a> · <a href="https://ramble.is/talk"><strong>Try it in your browser</strong></a><br>
  <a href="https://github.com/mikwiseman/openramble/releases/latest">Mac</a> · <a href="https://apps.apple.com/app/openramble/id6841435208">iPhone &amp; iPad</a> · <a href="https://play.google.com/store/apps/details?id=is.waiwai.dictation">Android</a> · <a href="https://github.com/mikwiseman/openramble/releases?q=desktop-v">Windows &amp; Linux</a>
</p>

**Ramble is free, open-source dictation for people who think as they speak.** Hold a key, talk through an idea and let go. Your words appear at the cursor. Dictation works offline after one model download. No account or subscription required.

## Change your mind

> **You say** Um, let's meet Thursday. Scratch that. Let's meet Friday at noon.<br>**Ramble types** Let's meet Friday at noon.

Add names and technical terms to your dictionary. In writing apps, pause after a sentence to start a new paragraph. [See the voice commands](docs/guide.md#voice-commands-and-terminal-behavior).

## Two voices, one mic

Read a short passage in a quiet spot to teach **Voice Lock** your voice. It takes about 15 seconds. Your voice profile stays on your device and helps Ramble follow you when the person at the next table starts talking.

We mixed two voices in 500 English and 500 Russian clips. The other speaker was as loud as you or louder. The chart shows **word error rates** with Voice 5.1. Lower is better.

<picture>
  <source media="(max-width: 640px) and (prefers-color-scheme: dark)" srcset="docs/images/talk-over-small-night.svg">
  <source media="(max-width: 640px)" srcset="docs/images/talk-over-small.svg">
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/talk-over-night.svg">
  <img alt="English word error fell from 79.60% to 13.42% with a voice profile. Russian fell from 89.94% to 29.82%." src="docs/images/talk-over.svg" width="100%">
</picture>

Voice 5.2 made fewer errors during overlap, but picked up more of the crowd when the speaker paused. On English café recordings with only background voices, that rose from 3.37 to 28.47 words per minute. **Ramble defaults to 5.1.**

[Try the two-voice demo](research/crowded-rooms-2026-12/DEMO_TWO_VOICES.md) · [Voice 5.1 results](research/crowded-rooms-2026-12/results/voice-v5.1.md) · [Voice 5.2 experiment](research/crowded-rooms-2026-12/results/voice-v5.2.md)

## Privacy

Your speech and transcripts stay on your device. No account or analytics. [See what uses the network](docs/privacy.md).

## Build with OpenRamble

Run the [speech engine](engine/README.md) with the [open model](https://huggingface.co/mikwiseman/openramble-voice-v5-gguf), transcribe files from the [command line](docs/guide.md#command-line-tool-openramble) or host a [Linux server](docs/server.md).

[Build from source](docs/guide.md#build-from-source) · [Engine benchmarks](research/ore-bench-2026-12/BOARD.md) · [Contribute](CONTRIBUTING.md) · [Security](SECURITY.md)

[MIT code](LICENSE) · [CC BY 4.0 weights and credits](THIRD_PARTY_LICENSES.md) · [Engine credits](engine/NOTICE.md) · [Trademarks](NOTICE)
