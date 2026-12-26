<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/ramble-night.svg">
  <img alt="Ramble. Think out loud. Even in a noisy room." src="docs/images/ramble.svg" width="100%">
</picture>

**Ramble types what you say, in any app.** Hold a key, talk, let go. It learns your voice, so it can follow you while other people talk. Speech becomes text on your own device: free, open source, no account, no cloud.

| | Get it | You need |
|---|---|---|
| **Mac** | [Download](https://github.com/mikwiseman/openramble/releases/latest) | macOS 14, Apple silicon or Intel |
| **iPhone, iPad** | [App Store](https://apps.apple.com/app/openramble/id6841435208) | iOS 26 |
| **Android** | [Google Play](https://play.google.com/store/apps/details?id=is.waiwai.dictation) | Android 10 |
| **Windows** | [Download](https://github.com/mikwiseman/openramble/releases?q=desktop-v&expanded=true) | Windows 10, x64 |
| **Linux** | [AppImage, deb, rpm](https://github.com/mikwiseman/openramble/releases?q=desktop-v&expanded=true) | x86-64, an [X11 session](docs/guide.md#linux) |

The first start downloads the speech model once: 894 MB on a computer, 489 MB on a phone. After that Ramble works without the internet. The app is called Ramble, and its website is [ramble.is](https://ramble.is/). The project and its files are called OpenRamble.

[Noisy rooms](#noisy-rooms) · [What it does](#what-it-does) · [Privacy](#privacy) · [The engine](#the-engine) · [Build from source](#build-from-source) · [Help and bugs](#help-and-bugs)

## Noisy rooms

Turn on **Voice Lock** and Ramble learns your voice, once. On the Mac it takes the dictations that are already there. Where there are fewer than ten in one voice, and on every other device, you read a few lines aloud for about 15 seconds. The voice profile is 1 KB and stays on your device. The speech model listens with that profile, so it can write you down and leave out the person at the next table.

We mixed a second person into 500 English and 500 Russian recordings, as loud as the speaker or louder. This is how many words came out wrong (word error rate, lower is better):

| Two people talk at once | English | Russian |
|---|---:|---:|
| **Ramble, knows your voice** | **13.4%** | **29.8%** |
| Best other open model we tested | 53.7% | 70.7% |
| Ramble, does not know your voice | 79.6% | 89.9% |

The other models are Whisper large-v3-turbo in English and Parakeet TDT 0.6B v3 in Russian. They cannot learn a voice, so the table shows what a voice profile does. It does not rank the models. Without a second voice near you others can be better: with a café behind the speaker, Cohere Transcribe gets 7.6% of English words wrong and Ramble 11.8%.

[Every result, with the losses](research/crowded-rooms-2026-12/results/voice-v5.1.md) · [How the test is made](research/crowded-rooms-2026-12/README.md) · [Try two voices yourself](research/crowded-rooms-2026-12/DEMO_TWO_VOICES.md)

## What it does

> **You say** Um, let's meet Thursday. Scratch that. Let's meet Friday at noon.<br>**Ramble types** Let's meet Friday at noon.

- **Writes in 25 European languages** and hears by itself which one you speak. Hebrew is an extra download on the Mac.
- **Cleans up, never rewords.** Fillers, repeats and "scratch that" go: "I I think" becomes "I think". This works in English and Russian.
- **Spells your names.** Add names and terms to the dictionary.
- **Keeps a history** with the sound, so you can search it and play a word again. It keeps every one until you delete it, unless you set a shorter time. New in 0.67: every dictation has a small drawing of your voice, and your year becomes a picture.
- **Records meetings** on Mac, Windows and Linux, with both sides of a call in writing. Nobody joins the call.
- **Turns files into text** on the Mac, iPhone and Android, and from the [command line](docs/guide.md#command-line-tool-openramble).
- **Has a keyboard** on iPhone and Android, for dictation in every app.
- **Listens on Apple Watch,** new in iPhone version 1.11. The watch records, and your iPhone writes.

The [guide](docs/guide.md) has the voice commands, shortcuts and limits.

## Privacy

Your voice and your words stay on your device. Ramble has no account, no analytics and no cloud, and it never logs what you say. It uses a network for these things only:

1. **The speech model,** and a small second one that tells voices apart, when you press Download. They come from Hugging Face or GitHub. On the Mac, switching on Learn my voice also downloads its teacher and some free recordings of other people (0.94 GB together, from Hugging Face).
2. **Updates on the Mac.** Once a day it asks GitHub for the newest version number. You can turn this off. Nothing is downloaded or installed until you click.
3. **Your own devices,** if you add one. From version 0.66 they share your dictionary and your word counts over your local network, encrypted, never over the internet.

Dictations and recordings are kept on your device until you delete them, or for as long as you set.

**Learn my voice,** new in 0.69 on Macs with Apple silicon, is off until you switch it on. At night, while the Mac is charging, or when you ask for it, Ramble learns from the dictations in your history, on the Mac itself. It keeps the version of the speech model that learned, about 0.9 GB and readable only by you, and a few numbers about the last lesson, until you delete them. Your words, copies of your dictations and what the teacher wrote are never written to the disk for it.

An [automatic check](scripts/check-network-surface.sh) fails the build if any other code reaches for the network. [Everything Ramble stores and sends](docs/privacy.md)

## The engine

Ramble recognizes speech with its own [engine](engine/README.md), written in C, with Metal on Apple silicon. On an M4 Pro, with the same Parakeet v3 model and the same 200 recordings, a typical one of ten seconds takes 53 ms. FluidAudio on the Neural Engine takes 60 ms and transcribe.cpp 100 ms. [All numbers and how they were measured](research/ore-bench-2026-12/BOARD.md)

You can use the engine and the [open speech model](https://huggingface.co/mikwiseman/openramble-voice-v5-gguf) in your own program, or run a [transcription server](docs/server.md) on Linux.

## Build from source

```bash
git clone https://github.com/mikwiseman/openramble.git
cd openramble
```

- **Mac:** [five commands](docs/guide.md#mac) with Xcode
- **iPhone and iPad:** `./scripts/test-ios.sh`
- **Android:** `./scripts/test-android.sh`
- **Windows and Linux:** `cargo run --release -p openramble-desktop`
- **Browser:** `./scripts/build-web.sh`
- **Command line and server on Linux:** `cargo build --release -p openramble-cli`

The [guide](docs/guide.md#build-from-source) says what each one needs and where to find the result.

## Help and bugs

- **Something is wrong?** [Open an issue](https://github.com/mikwiseman/openramble/issues/new/choose). Say what you did, what you expected and what happened. Please never attach recordings or dictated text, and look through screenshots before you send them. [What helps us most](CONTRIBUTING.md#report-a-bug)
- **Want to help?** Translations, testing on your computer and small fixes are welcome. [How to start](CONTRIBUTING.md)
- **Found a security problem?** Please write to us [in private](SECURITY.md).

[MIT code](LICENSE) · [CC BY-SA 4.0 weights and credits](THIRD_PARTY_LICENSES.md) · [Engine credits](engine/NOTICE.md) · [Trademarks](NOTICE)
