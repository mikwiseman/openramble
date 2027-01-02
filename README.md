<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/opening-night.png">
  <img alt="Ramble. Whisper instead of typing. Free, open source, offline. In a chat somebody asks: So? How did the interview go? You whisper: i got the job, don't tell anyone yet. Ramble types: I got the job. Don't tell anyone yet." src="docs/images/opening.png" width="100%">
</picture>

**Ramble types what you say, in any app.** Hold a key, speak or whisper, let go. Your voice never leaves your device, so it works without the internet, too. Free, open source, no account.

[**Mac**](https://github.com/mikwiseman/openramble/releases/latest) · [**iPhone and iPad**](https://apps.apple.com/app/openramble/id6841435208) · [**Android**](https://play.google.com/store/apps/details?id=is.waiwai.dictation) · [**Windows and Linux**](https://github.com/mikwiseman/openramble/releases?q=desktop-v&expanded=true) · [**Try it in the browser**](https://ramble.is/talk)

<a id="noisy-rooms"></a>
## When somebody talks over you, Ramble still hears you

We compared Ramble with twelve other AI models that turn speech into text. All of them got the same recordings, and we counted the mistakes. Here somebody talks over you:

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/numbers/talk-over-night.svg">
  <img alt="Wrong words out of 100: Ramble 12, Xiaomi CocktailASR-1 6, OpenAI Whisper 54, Apple's speech model 78." src="docs/images/numbers/talk-over.svg" width="100%">
</picture>

Xiaomi's model is better here. It can follow a voice, too, but it takes 17.8 GB on your disk. Ramble's takes 0.9 GB. For Ramble, you turn on **Only me** and read a few lines aloud, once. With it off, Ramble gets 75 words of 100 wrong here.

### You say nothing in a loud café

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/numbers/silent-cafe-night.svg">
  <img alt="Strangers' words in your text each minute: Ramble 4, Apple's speech model 10, OpenAI Whisper 104, Xiaomi CocktailASR-1 112." src="docs/images/numbers/silent-cafe.svg" width="100%">
</picture>

Ramble also beats the eight models that aren't shown here.

### You switch between English and Spanish

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/numbers/english-spanish-night.svg">
  <img alt="Wrong words out of 100: Ramble 3, Alibaba Qwen3-ASR 13, Nvidia Parakeet 15, OpenAI Whisper 48." src="docs/images/numbers/english-spanish.svg" width="100%">
</picture>

Ramble wins with Russian, German and French, too. You don't have to choose a language.

### In Russian

When somebody talks over you, Ramble gets 26 words of 100 wrong. It beats all ten others, and the best of them gets 71 wrong.

### Where others are better

When you dictate in a loud café, Cohere Transcribe gets 8 words of 100 wrong, and Ramble 12. In a quiet room it's 2.0 and 2.6. In Russian, GigaAM gets 13 wrong in the café and Ramble 29, and in a quiet room it's 1.5 and 5.1. We're working on all of it.

[**See all our tests**](docs/benchmarks.md) · [Try two voices yourself](research/crowded-rooms-2026-12/DEMO_TWO_VOICES.md)

<sub>Ramble 0.76.0, December 2026, 500 recordings for each test and 200 with Spanish. People speak aloud, and we mixed the other voices in ourselves. There Ramble and Xiaomi's model got a short sample of the voice to follow, the others can't use one. The recordings in two languages are joined from different speakers. Nobody got a sample for them, and neither Apple's nor Xiaomi's model was in that test. We compared the models, not whole apps: Apple's is the one that macOS offers to every app, not the microphone key. Where a company has two models, you see the better one.</sub>

## And it's fast

On a Mac with an M4 Pro, our [engine](engine/README.md) turns ten seconds of speech into text in 53 milliseconds. We wrote it ourselves, and with the same speech model no other engine we tested was faster:

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/numbers/engine-night.svg">
  <img alt="Milliseconds for ten seconds of speech: Ramble 53, FluidAudio 60, transcribe.cpp 100, parakeet-mlx 162." src="docs/images/numbers/engine.svg" width="100%">
</picture>

On Windows, without a graphics card, it needs half the time of transcribe.cpp. [How we measured](docs/benchmarks.md#speed)

## Whose work is in it

The app and the engine are ours. The speech model isn't ours from the first word: we taught our Voice 5.1 on top of [Parakeet Ultra](https://huggingface.co/moondream/parakeet-ultra) by Moondream, which grew out of NVIDIA's [Parakeet TDT 0.6B v3](https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3). We added the way it follows one voice, two languages in one dictation, and more Russian speech. [Everybody we owe thanks to](THIRD_PARTY_LICENSES.md).

## Whispers

Hold the same key and whisper. There is nothing to switch on.

- **In English** Ramble offers a better model after a whisper, up to twice: 995 MB, on a Mac with Apple silicon and 16 GB of memory. It is Cohere Transcribe 2.0, which we taught whispered speech. Your text then comes a moment later.
- **While others talk,** turn on **Only me** on Home. A MacBook with Apple silicon then aims its three microphones at you, too. The first dictation after a pause has the usual microphone, the next ones within five minutes have all three. **Aim the microphones at me** in Settings → Advanced turns that off.
- **Read my lips** on Home is an experiment, too: only for English, and off until you turn it on. It turns on the aimed microphones, and **Only me** if Ramble knows your voice. No picture is saved.

Whispers got better only in English so far. We tested them beside other people with recordings and computed rooms, not in a real office, and haven't published a number yet.

## What it does

> **You say** Um, let's meet Thursday. Scratch that. Let's meet Friday at noon.<br>**Ramble types** Let's meet Friday at noon.

- **Writes in 25 European languages** and hears by itself which one you speak. Hebrew is an extra download on the Mac, and can be added by hand on Windows and Linux.
- **Cleans up, never rewords.** Fillers, repeats and "scratch that" go: "I I think" becomes "I think". This works in English and Russian.
- **Spells your names.** Add names and terms to the dictionary.
- **Keeps a history** with the sound, so you can search it and play a word again. It keeps every one until you delete it, unless you set a shorter time. Every dictation has a small drawing of your voice, and your year becomes a picture.
- **Records meetings** on Mac, Windows and Linux, with both sides of a call in writing. Nobody joins the call.
- **Turns files into text** on the Mac, iPhone and Android, and from the [command line](docs/guide.md#command-line-tool-openramble).
- **Has a keyboard** on iPhone and Android, for dictation in every app.
- **Listens on Apple Watch.** The watch records, and your iPhone writes.

The [guide](docs/guide.md) has the voice commands, shortcuts and limits.

## Get it

| | Where | You need |
|---|---|---|
| **Mac** | [Download](https://github.com/mikwiseman/openramble/releases/latest) | macOS 14, Apple silicon or Intel |
| **iPhone, iPad** | [App Store](https://apps.apple.com/app/openramble/id6841435208) | iOS 26 |
| **Android** | [Google Play](https://play.google.com/store/apps/details?id=is.waiwai.dictation) | Android 10 |
| **Windows** | [Download](https://github.com/mikwiseman/openramble/releases?q=desktop-v&expanded=true) | Windows 10, x64 |
| **Linux** | [AppImage, deb, rpm](https://github.com/mikwiseman/openramble/releases?q=desktop-v&expanded=true) | x86-64, X11 and [Wayland](docs/guide.md#linux) |

The first start downloads the speech model once: 894 MB on a computer, 489 MB on a phone. The app is called Ramble, and its website is [ramble.is](https://ramble.is/). The project and its files are called OpenRamble.

**Want new features before everybody else?** On a Mac with Apple silicon you can [try new things early](https://mikwiseman.github.io/openramble/early/).

## Privacy

Your voice and your words stay on your device. Ramble has no account, no analytics and no cloud, and it never logs what you say.

### Network

The Mac app reaches the internet from two places, and your local network from one:

1. **Models** (`ModelDownloading.swift`), only when you press Download. Every file is requested from one pinned revision and checked against its SHA-256 checksum before it is used.
2. **Updates on the Mac** (`SparkleUpdater.swift`). Once a day it asks GitHub Pages for the newest version number. You can turn this off. Nothing is downloaded or installed until you click. **Try new things early** in Settings asks for the same list and offers you the early versions in it too.
3. **Your own devices** (`Nearby.swift`), if you add one. From version 0.66 they share your dictionary and your word counts over your local network, encrypted, never over the internet.

An [automatic check](scripts/check-network-surface.sh) fails the build if any other code reaches for the network (besides two local-file-only audio wrappers). [Everything Ramble stores and sends](docs/privacy.md)

<details>
<summary><b>Models downloaded by the app</b></summary>

| Model | Size | Licence | Where it comes from |
|---|---:|---|---|
| OpenRamble Voice 5.1 `Q8_0` (Mac, Windows, Linux) | 894 MB | CC BY-SA 4.0 | Hugging Face (`mikwiseman/openramble-voice-v5-gguf`), GitHub Releases fallback |
| OpenRamble Voice 5.1 `Q4_plus_heads` (browser, and older versions on iPhone and Android) | 489 MB | CC BY-SA 4.0 | Hugging Face (`mikwiseman/openramble-voice-v5-gguf`); GitHub fallback on phones |
| OpenRamble Voice 5.1 `Q4_careful` (iPhone from 1.15.0, Android from 1.14.0) | 489 MB | CC BY-SA 4.0 | Hugging Face (`mikwiseman/openramble-voice-v5-gguf`), GitHub Releases fallback |
| Speaker model (Mac, iPhone) | 14 MB | MIT / CC BY 4.0 | Hugging Face (`FluidInference/speaker-diarization-coreml`) |
| Speaker model (Windows, Linux, Android) | 7 MB | CC BY 4.0 | Hugging Face (`FluidInference/speaker-diarization-coreml`) |
| Optional English model (Mac with Apple silicon and 16 GB of memory) | 995 MB | Apache 2.0 | Hugging Face (`mikwiseman/openramble-second-ear-english`), GitHub Releases fallback |
| Optional Russian model (Mac with Apple silicon and 16 GB of memory) | 867 MB | MIT | Hugging Face (`mikwiseman/openramble-second-ear-russian`), GitHub Releases fallback |
| Another Russian model, an experiment in early versions (Mac with Apple silicon and 16 GB of memory) | 886 MB | CC BY 4.0 | Hugging Face (`mikwiseman/openramble-second-ear-russian-thewhisper`), GitHub Releases fallback |
| Optional Hebrew model (Mac) | 741 MB | CC BY 4.0 | Hugging Face (`vladkens/parakeet-tdt-0.6b-v3-he-gguf`) |
| Lip reader FLARE, an experiment (MacBook with Apple silicon and 16 GB of memory) | 430 MB | MIT | Hugging Face (`mikwiseman/openramble-lip-reader`), GitHub Releases fallback |
| What lets the English model see your lips, in versions after 0.80 (the same MacBook) | 12 MB | Apache 2.0 | Hugging Face (`mikwiseman/openramble-seeing-layers`), GitHub Releases fallback |

</details>

### Not in this version

The source code also includes a sound cleaner and "Learn from my dictations", which are not published yet. The app hides and does not offer them.

### Camera and microphone

**Microphone.** Ramble listens only while you hold the dictation key (or use hands-free mode), record a meeting or screen, add your voice or your whisper, or play "Reed aloud". With **Only me** on, a MacBook with Apple silicon aims its three built-in microphones at you when you dictate again within five minutes (**Aim the microphones at me** in Settings → Advanced turns this off, or on without **Only me**). Between two dictations macOS keeps them ready, and Ramble doesn't listen. The three channels are combined in memory and discarded at the end. An older way of joining them is off by default, and with it quiet solo built-in dictations can update a numeric microphone-direction profile (`three-mic-direction.orr1`, about 51 KB, zero audio or voiceprint) to guide the array from the first frame.

**Screen recordings (Mac).** New recordings use **Small file** by default. A [1080p test](research/screen-video-size-2027-01/README.md) came to about 175 MB per hour for the H.264 MP4 with sound. For smoother motion or more detail, choose **Sharp** or **Best** in [Settings → Recordings → Video quality](docs/guide.md#recordings-and-files). Existing recordings stay as they are.

**Camera (Mac).** Off by default. Ramble uses the camera for two things. The camera bubble of a screen recording is saved with it in Recordings. **Read my lips** opens the camera while you dictate, and keeps no picture.

<details>
<summary><b>What stays on your Mac, file by file</b></summary>

**Dictations and recordings.** **Keep my dictations** controls your history, including sound, word times and flagged moments. Saved sound can include voices that **Only me** left out of the text. With **Never**, audio without text can stay until you quit. Interrupted dictations and failed voice checks can leave audio in **Recovered Recordings** after a restart. Words that Ramble doesn't paste because they were probably somebody else's stay in `history.json`, marked as not pasted; deleting that entry or choosing **Delete all** removes them. With **Never** only their sound stays, until you quit. A hidden setting (`otherVoiceWaits`, off by default) checks every dictation that way, not only whispers. Ramble also notes which language you dictated last (`lastDictationLanguage` in its settings, never a word), so that it understands your first whisper after a restart. [What stays and how to delete it](docs/privacy.md#on-the-mac). Separate recordings stay until you delete them.

**Only me.** Adding your voice saves numeric voice measurements, lesson loudness, and your microphone identifier in `voice-lock-profile.json` (a few kilobytes, mode `0600`, left out of backups). Adding a whispered sample (or keeping an earlier second-language sample) stores another voice vector in that same file. If Ramble isn't sure that a whisper was yours, it decides by itself whether to paste it, and learns nothing from it. **Remove whisper** or **Remove other language** removes an extra sample; **Delete my voice** removes everything learned from your voice (spoken and whispered): `voice-lock-profile.json`, `usual-voices.json`, `voice-offer-state.json`, and `three-mic-direction.orr1`. Voices you named in recordings stay until you forget them by name.

**Extra downloads.** The optional English and Russian models come only when you switch them on, and they run on your Mac: no sound and no words leave it. Switching a language's model off deletes it. If Ramble quits before a download is done, the download starts again the next time. **Read my lips** downloads the lip reader and the English model when you turn it on and, in versions after 0.80, a small file (`sees.ormouth`, 12 MB) with which the English model sees your lips while it listens. The file holds nothing about you. **Remove…** beside **Extra downloads** in Settings deletes it together with the lip reader.

**Built-in three-microphone direction (`three-mic-direction.orr1`).** When optional three-microphone joining is switched on for an eligible Apple silicon MacBook with **Only me** on, verified quiet solo built-in dictations update a 1,025-bin relative transfer function vector in `three-mic-direction.orr1` (about 51 KB, mode `0600`, left out of backups). It holds only relative phase/gain transfer ratios and inter-take variance across the three built-in capsules — never audio, words, or a voiceprint — and is removed by both **Delete my voice** and **Delete all** (and cleared when you teach a replacement voice).

**Usual voice likenesses (`usual-voices.json`).** While **Only me** is on, Ramble keeps up to nineteen numbers per microphone in `usual-voices.json` (mode `0600`, left out of backups, migrated once from earlier app settings): how much your voice resembled your sample in your last nine dictations, how loud you spoke in the last nine that were surely yours, and how far that microphone was turned up. Joined audio from several microphones cannot teach loudness. No sound, words or voice print are in them, and **Delete my voice** deletes them.

**Whose lips (`knowsYourMouth`).** Where Ramble reads your lips on a Mac, it keeps no picture and nothing about a face. It keeps one yes or no in its settings: whether the mouth in the picture has once said the same as the voice that Ramble knows, or a line that Ramble gave you to read. After a yes the lips may also correct what the microphones heard. If Ramble knows no voice, they may do so in a whisper in which they say the same as the microphones heard, and for ten minutes after it; nothing is kept of that. Where nobody was heard, Ramble writes what it reads from the lips in the picture. It can't tell faces apart. **Delete what it learned…**, behind the three dots beside **Read my lips** in Settings, removes it, and so do **Delete all** and **Delete my voice**.

**A lesson of your lips (`Models/PersonalLips`).** No version offers it yet. Only if you read sixteen lines for **Let Ramble learn my lips**, Ramble learns how your lips move. While you read, it keeps what the lip reader made of each moment: numbers, about 5 MB, never a picture or a sound. They are deleted when the lesson ends or you leave the page. What was learned stays (about 19 MB, mode `0600`, left out of backups) until you choose **Delete what it learned…** beside **Read my lips** in Settings, or **Delete all**.

**Whispers and lips, as numbers (`whispers-and-lips.json`).** For the page **Numbers** the Mac counts how many dictations and words you whispered on each day and, only where Ramble reads your lips, since which day, in how many dictations and how many words came out differently because of them. For the last 56 dictations read from the lips it keeps the day, the number of words, how many of those changed, and which row of the library it was, so that a click can open it. No word, sound or picture is in the file (mode `0600`, left out of backups). It is not sent anywhere, not even to your other devices. Like your daily totals, from which that page draws the days and the year, it stays when you delete a dictation or all of them. While **Keep my dictations** is on **Never**, none of these numbers is counted. The hours, the pace and the words you say most are counted anew from the dictations you still have each time you open it, and are never saved.

**Suggestions on Home.** Ramble can check a finished dictation on this Mac for another speaker or a whisper. If an English whisper competed with noise or another voice, it can suggest **Read my lips**. The check uses no camera and teaches Ramble no voice. The café comparison uses the lines you just read, held in memory until you leave the lesson or setup.

Ramble keeps counts and dates in `voice-offer-state.json` (mode `0600`, excluded from backups). Home suggestions, update cards and the screen recording tip share a 24-hour interval. Two **Not now** answers stop a suggestion. One stops a model offer or a reminder to turn **Only me** back on. The file contains no words, sound or voiceprint. **Delete my voice** and **Delete all** remove it. App preferences remember pending update cards and whether you’ve tried lip reading.

**Support journal, volume recovery, deletion retry and game position.** A local technical journal (`SupportLogs/events-YYYY-MM-DD.jsonl`, up to 7 days and 5 MB, readable only by you and left out of backups) records timings and numeric error codes, whether the three microphones made a take's sound, and whether the camera opened and saw a face — never words, audio or pictures — and clears when you turn off **Keep notes about problems**. While **Turn sound down while I talk** lowers speakers, `volume.json` (`0600`, left out of backups) holds the prior volume until sound returns (or next launch after a crash). If a file cannot be deleted, Ramble tells you, notes that exact file (its place, number, dates and size, nothing of what is in it) in `pending-deletions.json` (`0600`, left out of backups) and tries again at the next launch. If the file has changed by then, Ramble deletes nothing and asks you to delete it again. Playing "Reed aloud" saves only the next story number in settings (`voiceGameNextStory`, cleared by **Delete all**), with no audio or words kept.

**Optional private builds on Mac.** Running `scripts/swap-in.py in` saves the app, settings, dictionary, history, recordings, voice profiles and statistics in `~/.openramble/before-lips`. It skips `Models/Personal`. **Delete all**, automatic expiry and **Delete my voice** leave the copy alone. Ordinary `back` keeps your current history. Only `back --with-old-data` restores the saved files, including deleted dictations, and saves the newer files alongside them. After rollback, the folder has a number at the end of its name. Delete copies you no longer need, including any interrupted copy in `before-lips.unfinished`.

The separate `scripts/private-copy.py` tool can also copy your settings and voice files. It gives the private app its own preferences and data folder. Use `--fresh` to skip importing your preferences and voice, or `--app-only` to copy just the app.

**Windows, Linux and iPhone.** On Windows and Linux, `volume.json` holds the output device and previous channel volumes while **Turn sound down while I talk** lowers speakers, and is deleted when sound returns or at the next launch. Playing "Reed aloud" on Windows and Linux saves only the next story number (`nextGameStory`) in `preferences.json`; **Delete all** resets it. If you place the sound cleaner file by hand and turn it on on Windows or Linux, `machine-speed.json` stores processor details and speed numbers with no in-app delete button. On iPhone and iPad, the shared keyboard folder also stores your enabled keyboard language names in `languages.txt` (never what you type) and your keyboard style choice.

</details>

## Use it in your own program

Take the [engine](engine/README.md), written in C with Metal on Apple silicon, and the [open speech model](https://huggingface.co/mikwiseman/openramble-voice-v5-gguf), or run a [transcription server](docs/server.md) on Linux.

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
