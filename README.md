<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/ramble-night.svg">
  <img alt="Ramble. Think out loud. Even in a noisy room." src="docs/images/ramble.svg" width="100%">
</picture>

**Ramble types what you say, in any app.** Hold a key, talk or whisper, let go. Read a few lines aloud once, and it can follow your voice while other people talk. Speech becomes text on your own device: free, open source, no account, no cloud.

| | Get it | You need |
|---|---|---|
| **Mac** | [Download](https://github.com/mikwiseman/openramble/releases/latest) | macOS 14, Apple silicon or Intel |
| **iPhone, iPad** | [App Store](https://apps.apple.com/app/openramble/id6841435208) | iOS 26 |
| **Android** | [Google Play](https://play.google.com/store/apps/details?id=is.waiwai.dictation) | Android 10 |
| **Windows** | [Download](https://github.com/mikwiseman/openramble/releases?q=desktop-v&expanded=true) | Windows 10, x64 |
| **Linux** | [AppImage, deb, rpm](https://github.com/mikwiseman/openramble/releases?q=desktop-v&expanded=true) | x86-64, an [X11 session](docs/guide.md#linux) |

The first start downloads the speech model once: 894 MB on a computer, 489 MB on a phone. After that Ramble works without the internet. The app is called Ramble, and its website is [ramble.is](https://ramble.is/). The project and its files are called OpenRamble.

**Want new features before everybody else?** On a Mac with Apple silicon you can [try new things early](https://mikwiseman.github.io/openramble/early/).

[Noisy rooms](#noisy-rooms) · [Whispers](#whispers) · [What it does](#what-it-does) · [Privacy](#privacy) · [The engine](#the-engine) · [Build from source](#build-from-source) · [Help and bugs](#help-and-bugs)

## Noisy rooms

**Voice Lock** helps keep nearby conversations out of your text. On a Mac, choose **Only me** in Settings and press **Start** to read a few lines aloud. Ramble builds a small voice profile on your device. Opening **My voice** does not enroll you from saved dictations. The first completed spoken lesson turns on **Only me**. Choose **Everyone here** when you want to include other people. You can add a whispered sample later. Turning on **Read my lips** teaches both at once, with six short lines in English. [The guide](docs/guide.md#voice-lock) covers the lesson.

We mixed a second person into 500 English and 500 Russian recordings, as loud as the speaker or louder. This is how many words came out wrong (word error rate, lower is better):

| Two people talk at once | English | Russian |
|---|---:|---:|
| **Ramble, knows your voice** | **13.4%** | **29.8%** |
| Best other open model we tested | 53.7% | 70.7% |
| Ramble, does not know your voice | 79.6% | 89.9% |

The other models are Whisper large-v3-turbo in English and Parakeet TDT 0.6B v3 in Russian. They cannot learn a voice, so the table shows what a voice profile does. It does not rank the models. Without a second voice near you others can be better: with a café behind the speaker, Cohere Transcribe gets 7.6% of English words wrong and Ramble 11.8%.

[Every result, with the losses](research/crowded-rooms-2026-12/results/voice-v5.1.md) · [How the test is made](research/crowded-rooms-2026-12/README.md) · [Try two voices yourself](research/crowded-rooms-2026-12/DEMO_TWO_VOICES.md)

## Whispers

Hold the same key and whisper. There is nothing to switch on.

- **In English** Ramble offers a better model after your first whisper, once: 995 MB, on a Mac with Apple silicon and 16 GB of memory. It is Cohere Transcribe 2.0, which we taught whispered speech. Your text then comes a moment later.
- **While others talk,** try **Whisper beside people** in Settings → General, together with **Only me**. A MacBook with Apple silicon then aims its microphones at you, but it can miss your first word.
- **Read my lips** on Home is an experiment, only for English, and off until you turn it on. It turns on **Whisper beside people**, too. No picture is saved.

Whispers got better only in English so far. We tested them beside other people with recordings and computed rooms, not in a real office, and haven't published a number yet.

## What it does

> **You say** Um, let's meet Thursday. Scratch that. Let's meet Friday at noon.<br>**Ramble types** Let's meet Friday at noon.

- **Writes in 25 European languages** and hears by itself which one you speak. Hebrew is an extra download on the Mac, and can be added by hand on Windows and Linux.
- **Cleans up, never rewords.** Fillers, repeats and "scratch that" go: "I I think" becomes "I think". This works in English and Russian.
- **Spells your names.** Add names and terms to the dictionary.
- **Keeps a history** with the sound, so you can search it and play a word again. It keeps every one until you delete it, unless you set a shorter time. New in 0.67: every dictation has a small drawing of your voice, and your year becomes a picture.
- **Records meetings** on Mac, Windows and Linux, with both sides of a call in writing. Nobody joins the call.
- **Turns files into text** on the Mac, iPhone and Android, and from the [command line](docs/guide.md#command-line-tool-openramble).
- **Has a keyboard** on iPhone and Android, for dictation in every app.
- **Listens on Apple Watch,** new in iPhone version 1.11. The watch records, and your iPhone writes.

The [guide](docs/guide.md) has the voice commands, shortcuts and limits.

## Privacy

Your voice and your words stay on your device. Ramble has no account, no analytics and no cloud, and it never logs what you say.

### Network

The Mac app reaches the internet from two places, and your local network from one:

1. **Models** (`ModelDownloading.swift`), only when you press Download. Every file is requested from one pinned revision and checked against its SHA-256 checksum before it is used.
2. **Updates on the Mac** (`SparkleUpdater.swift`). Once a day it asks GitHub Pages for the newest version number. You can turn this off. Nothing is downloaded or installed until you click. **Try new things early** in Settings asks for the same list and offers you the early versions in it too.
3. **Your own devices** (`Nearby.swift`), if you add one. From version 0.66 they share your dictionary and your word counts over your local network, encrypted, never over the internet.

An [automatic check](scripts/check-network-surface.sh) fails the build if any other code reaches for the network (besides two local-file-only audio wrappers). [Everything Ramble stores and sends](docs/privacy.md)

### Models downloaded by the app

| Model | Size | Licence | Where it comes from |
|---|---:|---|---|
| OpenRamble Voice 5.1 `Q8_0` (Mac, Windows, Linux) | 894 MB | CC BY-SA 4.0 | Hugging Face (`mikwiseman/openramble-voice-v5-gguf`), GitHub Releases fallback |
| OpenRamble Voice 5.1 `Q4_plus_heads` (iPhone, Android, browser) | 489 MB | CC BY-SA 4.0 | Hugging Face (`mikwiseman/openramble-voice-v5-gguf`), GitHub Releases fallback |
| Speaker model (Mac, iPhone) | 14 MB | MIT / CC BY 4.0 | Hugging Face (`FluidInference/speaker-diarization-coreml`) |
| Speaker model (Windows, Linux, Android) | 7 MB | CC BY 4.0 | Hugging Face (`FluidInference/speaker-diarization-coreml`) |
| Optional English model (Mac with Apple silicon and 16 GB of memory) | 995 MB | Apache 2.0 | Hugging Face (`mikwiseman/openramble-second-ear-english`), GitHub Releases fallback |
| Optional Russian model (Mac with Apple silicon and 16 GB of memory) | 867 MB | MIT | Hugging Face (`mikwiseman/openramble-second-ear-russian`), GitHub Releases fallback |
| Another Russian model, an experiment in early versions (Mac with Apple silicon and 16 GB of memory) | 886 MB | CC BY 4.0 | Hugging Face (`mikwiseman/openramble-second-ear-russian-thewhisper`), GitHub Releases fallback |
| Optional Hebrew model (Mac) | 741 MB | CC BY 4.0 | Hugging Face (`vladkens/parakeet-tdt-0.6b-v3-he-gguf`) |
| Lip reader FLARE, an experiment (MacBook with Apple silicon and 16 GB of memory) | 430 MB | MIT | Hugging Face (`mikwiseman/openramble-lip-reader`), GitHub Releases fallback |

### Not in this version

The source code also includes a sound cleaner and "Learn my voice", which are not published yet. The app hides and does not offer them.

### Camera and microphone

**Microphone.** Ramble listens only while you hold the dictation key (or use hands-free mode), record a meeting or screen, teach Voice Lock or your whisper, or play "Reed aloud". A MacBook with Apple silicon can aim its three built-in microphones at you while you dictate; the three channels are combined in memory and discarded at the end. An older way of joining them is off by default, and with it quiet solo built-in dictations can update a numeric microphone-direction profile (`three-mic-direction.orr1`, about 51 KB, zero audio or voiceprint) to guide the array from the first frame.

**Camera (Mac).** Off by default. Ramble uses the camera for two things. The camera bubble of a screen recording is saved with it in Recordings. **Read my lips** opens the camera while you dictate, and keeps no picture.

### What stays on your Mac

**Dictations and recordings.** **Keep my dictations** controls your history, including sound, word times and flagged moments. Saved sound can include voices that Voice Lock left out of the text. With **Never**, audio without text can stay until you quit. Interrupted dictations and failed voice checks can leave audio in **Recovered Recordings** after a restart. A hidden setting (`otherVoiceWaits`, off by default) can hold uncertain Voice Lock dictations in `history.json` instead of pasting them; deleting that entry or choosing **Delete all** removes them. [What stays and how to delete it](docs/privacy.md#on-the-mac). Separate recordings stay until you delete them.

**Voice Lock.** Teaching Voice Lock saves numeric voice measurements, lesson loudness, and your microphone identifier in `voice-lock-profile.json` (a few kilobytes, mode `0600`, left out of backups). Adding a whispered sample, in the lesson or with the click that puts in a whisper that had to wait (or keeping an earlier second-language sample) stores another voice vector in that same file. **Remove whisper** or **Remove other language** removes an extra sample; **Forget my voice** removes everything learned from your voice (spoken and whispered): `voice-lock-profile.json`, `usual-voices.json`, `voice-offer-state.json`, and `three-mic-direction.orr1`. Voices you named in recordings stay until you forget them by name.

**Extra models.** The optional English and Russian models come only when you switch them on, and they run on your Mac: no sound and no words leave it. Switching a language's model off deletes it. If Ramble quits before a download is done, the download starts again the next time.

**Built-in three-microphone direction (`three-mic-direction.orr1`).** When optional three-microphone joining is switched on for an eligible Apple silicon MacBook with Voice Lock active, verified quiet solo built-in dictations update a 1,025-bin relative transfer function vector in `three-mic-direction.orr1` (about 51 KB, mode `0600`, left out of backups). It holds only relative phase/gain transfer ratios and inter-take variance across the three built-in capsules — never audio, words, or a voiceprint — and is removed by both **Forget my voice** and **Delete all** (and cleared when you teach a replacement voice).

**Usual voice likenesses (`usual-voices.json`).** While Voice Lock is on, Ramble keeps up to nineteen numbers per microphone in `usual-voices.json` (mode `0600`, left out of backups, migrated once from earlier app settings): how much your voice resembled your sample in your last nine dictations, how loud you spoke in the last nine that were surely yours, and how far that microphone was turned up. Joined audio from several microphones cannot teach loudness. No sound, words or voice print are in them, and **Forget my voice** deletes them.

**Whose lips (`knowsYourMouth`).** Where Ramble reads your lips on a Mac, it keeps no picture and nothing about a face. It keeps one yes or no in its settings: whether the mouth in the picture has once said the same as the voice that Voice Lock knows, or a line that Ramble gave you to read. After a yes the lips may also bring words that the microphones missed. Ramble can't tell faces apart. **Forget** beside the switch removes it, and so do **Delete all** and **Forget my voice**.

**A lesson of your lips (`Models/PersonalLips`).** No version offers it yet. Only if you read sixteen lines for **Teach it my lips**, Ramble learns how your lips move. While you read, it keeps what the lip reader made of each moment: numbers, about 5 MB, never a picture or a sound. They are deleted when the lesson ends or you leave the page. What was learned stays (about 19 MB, mode `0600`, left out of backups) until you press **Forget** beside **Read my lips** or choose **Delete all**.

**Whispers and lips, as numbers (`whispers-and-lips.json`).** For the page **Your numbers** the Mac counts how many dictations and words you whispered on each day and, only where Ramble reads your lips, since which day, in how many dictations and how many words came out differently because of them. For the last 56 dictations read from the lips it keeps the day, the number of words, how many of those changed, and which row of the library it was, so that a click can open it. No word, sound or picture is in the file (mode `0600`, left out of backups). It is not sent anywhere, not even to your other devices. Like your daily totals, from which that page draws the days and the year, it stays when you delete a dictation or all of them. While **Keep my dictations** is on **Never**, none of these numbers is counted. The hours, the pace and the words you say most are counted anew from the dictations you still have each time you open it, and are never saved.

**Voice and whisper offers (`voice-offer-state.json`).** Ramble can check for another speaker on this Mac while **Everyone here** is selected, and offer a voice lesson, or **Only me** if it knows your voice. The check does not enroll a voice. To avoid repeated prompts, Ramble keeps offer counts and last-shown dates in `voice-offer-state.json` (mode `0600`, left out of backups, migrated once from earlier app settings; capped at once a day, three times per offer, once when it first notices you whispering with the English model on, at most twice about each download that English or Russian whispers gain from, which one "Not now" ends, the same for **Only me**, which also waits a day after you turned it off, and otherwise stopped after "Not now" twice). No sound, words or voice print are kept, and both **Forget my voice** and **Delete all** remove it.

**Support journal, volume recovery, deletion retry and game position.** A local technical journal (`SupportLogs/events-YYYY-MM-DD.jsonl`, up to 7 days and 5 MB, readable only by you and left out of backups) records timings and numeric error codes, and whether the camera opened and saw a face — never words, audio or pictures — and clears when you turn off **Keep a problem log on this Mac**. While **Turn sound down while I talk** lowers speakers, `volume.json` (`0600`, left out of backups) holds the prior volume until sound returns (or next launch after a crash). If a file cannot be deleted, Ramble tells you, notes that exact file (its place, number, dates and size, nothing of what is in it) in `pending-deletions.json` (`0600`, left out of backups) and tries again at the next launch. If the file has changed by then, Ramble deletes nothing and asks you to delete it again. Playing "Reed aloud" saves only the next story number in settings (`voiceGameNextStory`, cleared by **Delete all**), with no audio or words kept.

**Optional private builds on Mac.** Running `scripts/swap-in.py in` saves the app, settings, dictionary, history, recordings, voice profiles and statistics in `~/.openramble/before-lips`. It skips `Models/Personal`. **Delete all**, automatic expiry and **Forget my voice** leave the copy alone. Ordinary `back` keeps your current history. Only `back --with-old-data` restores the saved files, including deleted dictations, and saves the newer files alongside them. After rollback, the folder has a number at the end of its name. Delete copies you no longer need, including any interrupted copy in `before-lips.unfinished`.

The separate `scripts/private-copy.py` tool can also copy your settings and voice files. It gives the private app its own preferences and data folder. Use `--fresh` to skip importing your preferences and voice, or `--app-only` to copy just the app.

**Windows, Linux and iPhone.** On Windows and Linux, `volume.json` holds the output device and previous channel volumes while **Turn sound down while I talk** lowers speakers, and is deleted when sound returns or at the next launch. Playing "Reed aloud" on Windows and Linux saves only the next story number (`nextGameStory`) in `preferences.json`; **Delete all** resets it. If you place the sound cleaner file by hand and turn it on on Windows or Linux, `machine-speed.json` stores processor details and speed numbers with no in-app delete button. On iPhone and iPad, the shared keyboard folder also stores your enabled keyboard language names in `languages.txt` (never what you type) and your keyboard style choice.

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

- **Tried dictation?** [Tell us what worked or got in the way](https://github.com/mikwiseman/openramble/issues/new?template=dictation.yml). A short public report is enough. Please leave out recordings and private text.
- **Something is wrong?** [Open an issue](https://github.com/mikwiseman/openramble/issues/new/choose). Say what you did, what you expected and what happened. Please never attach recordings or dictated text, and look through screenshots before you send them. [What helps us most](CONTRIBUTING.md#report-a-bug)
- **Want to help?** Translations, testing on your computer and small fixes are welcome. [How to start](CONTRIBUTING.md)
- **Planning a change?** Check [what we tried, what worked and what still needs testing](research/README.md).
- **Found a security problem?** Please write to us [in private](SECURITY.md).

[MIT code](LICENSE) · [CC BY-SA 4.0 weights and credits](THIRD_PARTY_LICENSES.md) · [Engine credits](engine/NOTICE.md) · [Trademarks](NOTICE)
