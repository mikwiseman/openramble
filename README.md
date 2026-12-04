# OpenRamble

OpenRamble is a free, open-source, local dictation app for Mac. Hold a key, speak and let go, and your words appear as text at the cursor in any app.

OpenRamble's speech-to-text runs offline with Parakeet Ultra, a model built on NVIDIA Parakeet TDT 0.6B v3, so your voice and text never leave your Mac. OpenRamble removes filler words such as "um" and "uh" without rewording you. It also records meetings and your screen and transcribes the audio locally. The code is MIT licensed, and there is no account and no subscription.

**[Download OpenRamble for Mac](https://github.com/mikwiseman/openramble/releases/latest)**

OpenRamble is free and needs macOS 14 or later on an Apple Silicon Mac. Support for Intel Macs is experimental. Each build is signed with an Apple Developer ID and notarized by Apple.

## How it works

1. Hold Right Command.
2. Speak.
3. Let go. OpenRamble turns your speech into text on your Mac and pastes it at your cursor.

Double-press the key to dictate hands-free, and press it once more to finish. One dictation, from pressing the key until you let go or finish, is called a take. Press Escape to cancel a take.

## Install

1. Download the DMG from the [latest release](https://github.com/mikwiseman/openramble/releases/latest) and drag OpenRamble to Applications.
2. Open OpenRamble. It offers to download the speech model, which is about 490 MB, and it starts the download only when you click. It then asks for Microphone and Accessibility access.

OpenRamble is in public beta. It installs an update only after you click.

## What OpenRamble does

### Dictation in any app

OpenRamble's voice typing works in any app that accepts text, from Mail, Slack and browsers to Cursor, VS Code and the terminal.

- **Hold to talk (push-to-talk).** The default key is Right Command, and you can choose Fn, Right Option, Right Control, Left Command, Left Option or Left Control instead.
- **Hands-free.** Double-press the key to dictate without holding it. In Settings, you can also let hands-free dictation finish when you stop talking.
- **Long dictation.** You can dictate for longer than five minutes, and OpenRamble starts transcribing while you are still speaking.
- **Personal dictionary and voice snippets.** Tell OpenRamble how a word sounds and how to write it. The speech model also receives the spellings you added and leans toward them while it listens, so a name you taught is more often written correctly the first time. A built-in list already covers common technical terms. You can also add voice snippets that expand a short spoken trigger phrase such as "my calendar" into an exact link, email address, or template completely offline. You can import and export your dictionary and snippets together as one file.
- **Live preview, notch placement, and microphone picker.** While you speak, the dictation capsule shows recognized words live and stays hidden from screenshots, screen shares, and screen recordings while words are visible. You can turn live preview off in Settings → General, place the capsule at the top, under the MacBook notch, or at the bottom of the screen, and switch microphones directly from the menu bar.
- **Per-app formatting modes.** Code editors and terminals stay in Verbatim mode so commands and identifiers are not broken across lines, while mail, messages, and notes use Prose mode with paragraphs and spoken bullet lists. You can override the mode for any app in Settings → General.
- **On-device editing of selected text.** On macOS 26 with Apple Intelligence enabled, select text in any app, press Control-Command-E (⌃⌘E), and say how to rewrite it. OpenRamble runs Apple's on-device Foundation Models and never sends selected text over the network. Regular dictation never uses an AI language model and stays Clean Verbatim.
- **Your clipboard comes back.** Once the text has been read, usually a quarter of a second after the paste, OpenRamble puts back what was on your clipboard, images included. If no app reads the text within three seconds, OpenRamble puts your clipboard back and keeps your words on screen, where you are working, until you paste them or set them aside. Dictated text is marked so that it stays off Universal Clipboard and out of clipboard managers that respect the standard privacy markers.
- **Words wait where you work.** If a paste cannot land, the words stay on the dictation panel with the reason and one action. Tap the dictation key to paste them once you are in a text field. A password field or a terminal that protects typing does not stop a paste. If one still goes unread while typing is protected, the tap copies the words instead, and your own ⌘V pastes. Later keeps them in History, and holding the key starts a new dictation.
- **Your last takes, one click away.** The OpenRamble menu starts with your three newest dictations, as their own words. Click one to paste it into the app in front, or hold Option and click to copy it. ⌃⌘V pastes the newest from any app.
- **Four shortcuts that work from any app.** ⌃⌘V pastes the last take, ⌃⌘E edits selected text on-device, ⌃⌘R starts and stops a recording, and ⌃⇧⌘R opens the screen recording choices. You can change or clear each one in Settings → General. The menu prints only these, because they are the ones that work wherever you are.
- **History and optional Spotlight search.** One window holds everything you said: your recent dictations and your recordings, by day, with one search (⌘K). Replay, copy, delete, or recognize a dictation again. You can also turn on optional Spotlight indexing in Settings → General so macOS Spotlight can find your local transcripts on this Mac only. Turning Spotlight indexing off clears all OpenRamble items from Spotlight immediately.
- **VoiceOver.** With VoiceOver on, OpenRamble plays a short tone when the microphone opens instead of a spoken announcement, so VoiceOver's speech does not end up in your dictation.

### Clean Verbatim removes filler words without rewording you

Clean Verbatim removes filler words such as "uh" and "um", hedges such as "like", "you know" and "I mean", short stutters such as "the the", restarts such as "a, uh, a" and "we need to, we need to", and anything you take back with "scratch that". It only deletes words, and it never rewords, reorders or adds one, so OpenRamble never paraphrases you unless you ask. Clean Verbatim is a set of written rules, not an AI model.

| You say | OpenRamble types |
|---|---|
| Um, so the deploy failed, uh, scratch that, the deploy passed. | The deploy passed. |
| Uh, I need you to um, fix the login bug, um, and then update the readme. | I need you to fix the login bug and then update the readme. |
| It's a, uh, a leak. | It's a leak. |
| So, I think we, we should, like, roll back the release. | I think we should roll back the release. |
| I like the new design, and it took like 10 minutes. | I like the new design, and it took like 10 minutes. |
| Мы, э, думаем, что, ээ, надо подождать. | Мы думаем, что надо подождать. |
| Um 5 Uhr treffen wir uns im Büro. | Um 5 Uhr treffen wir uns im Büro. |

The second row is what Parakeet wrote when a Mac voice read the sentence aloud.

- If a word might be one you meant, it stays. In the last row, the German "um" means "at", so OpenRamble keeps it. "Like" stays when it is a verb or a comparison, or when it means "about" before a number. "I mean" stays before a correction, as in "Tuesday, I mean Wednesday". "Kind of" stays unless pauses set it apart, because "I'm kind of nervous" says something different from "I'm nervous". "So" stays in "so far" and when it draws a conclusion, as in "So it is likely that".
- If a take was only a correction, OpenRamble pastes nothing and tells you so. The take stays in History.
- Meeting transcripts drop filler words but keep "scratch that" and one-word replies, because in a meeting those are things a person said.

Clean Verbatim was scored blind on 160 examples that were set aside while it was built. AI models wrote the examples and, for each one, the version a careful editor would produce by deleting words only. Two AI judges checked each example, and only the examples they both agreed on were kept. Clean Verbatim's output matched the editor's version exactly for 86.9% of the examples, and 0 of the 160 examples lost a real word. [PR #73](https://github.com/mikwiseman/openramble/pull/73) describes the method.

The rules for hedges and restarts were scored the same way on 160 new examples in English and Russian, set aside before the rules were written. The output matched the editor's version exactly for 81.9% of them, and 0 lost a real word. 17 of the 29 misses keep a "kind of" that the examples delete and OpenRamble keeps on purpose. On the speech model's text for 1,422 sentences read aloud from Wikipedia, where every word is meant, these rules change nothing.

Clean Verbatim removes filler words in English, Russian, German and French, hedges in English and Russian, and stutters and restarts in English and Russian. "Scratch that" works in English.

One more rule writes a spoken e-mail address or link the way it is written. The speech model already writes "billing.ts" and "example.com" by itself, so this rule changes only the words it leaves spoken: the "at" of an address and the "slash", "colon" and "underscore" of a link.

| You say | OpenRamble types |
|---|---|
| Send it to john dot smith at example dot com. | Send it to john.smith@example.com. |
| Go to github dot com slash openramble slash releases. | Go to github.com/openramble/releases. |
| I bought it at amazon dot com. | I bought it at amazon.com. |

An "at" that says where, as in the last row, stays a word. An address needs a name with a dot, an underscore or a digit in it, or a sentence about mail such as "email Anna at…". The rule never touches text in backticks, file paths or code identifiers, and it works in English. On 100 new examples set aside before the rule was written, scored blind, it matched the editor's version for 89.0% of them and never wrote an address or link the editor did not. On the speech model's text for 1,422 sentences read aloud from Wikipedia, it changes nothing.

### Dictation for Claude Code and the terminal

OpenRamble pastes into Claude Code, Codex, Cursor and any terminal the same way it pastes into any other app. Its cleanup and other text fixes, including dictionary matches by sound, leave text in backticks, file paths and code identifiers alone. A dictionary entry that matches a word exactly applies there too. The `openramble` command-line tool and the `openramble-transcribe` skill let an agent transcribe audio files, as [described below](#transcribe-audio-files-from-the-command-line).

OpenRamble also checks which app you are dictating into, and it decides from that whether to add line breaks or press Return.

- **Terminals and code editors get one line.** Terminal, iTerm2, Warp, Ghostty, Cursor, VS Code, Xcode and apps OpenRamble does not know never get a line break you did not ask for, because a line break in a terminal can run a command.
- **"Send it." presses Return in a terminal.** End a take with "Send it." as its own sentence, and OpenRamble presses Return after the text, so you can send a prompt to Claude Code or Codex without pressing Return yourself. If you say "send it" in the middle of a sentence, it stays as text. OpenRamble never presses Return outside a terminal.
- **Writing apps get paragraphs.** In Mail, Notes, Slack, browsers and document editors, say "New paragraph." to start a new paragraph, or pause for about a second and a half after a sentence.

### Voice commands

OpenRamble acts on the spoken commands below.

| Say | What happens | Where it works |
|---|---|---|
| "new line", "новая строка" or "с новой строки" at the end of a take | Ends the text with a line break | Any app |
| "New paragraph." or "Новый абзац." | Starts a new paragraph | Mail, Notes, Slack, browsers and document editors |
| "bullet point", "next bullet", "пункт списка" or "следующий пункт" | Formats spoken items as a bulleted list | Mail, Notes, Slack, browsers and document editors |
| "Send it.", "Press enter.", "Отправь." or "Энтер." as the last sentence | Presses Return after the text | Terminal apps only |
| "Scratch that", "отмена", "зачеркни" or "сотри", right after the words you want to remove | Removes the sentence or phrase you said just before it | Dictation in any app, in English and Russian |

### Meeting recorder

- OpenRamble records your microphone and what your Mac plays. It transcribes both on your Mac while you record and labels them You and Others.
- **On-device speaker identification and Voiceprints.** Download the optional 14 MB CoreML speaker model in Settings → Setup to split multi-person meetings and imported audio files into individual speakers completely offline. Click any speaker label in the Library to rename that speaker and optionally save their voice embedding locally in `voiceprints.json` so future recordings on this Mac recognize them automatically.
- **On-device meeting summaries.** On macOS 26 with Apple Intelligence enabled, click Summarize on any recording to generate an overview, decisions, action items, and open questions locally using Apple's on-device Foundation Models.
- **Optional botless call detection.** Turn on "Notify when a call starts" in Settings → General to show a floating Record button when a conferencing app uses your microphone. OpenRamble never joins your calls, never reads your calendar, and never records until you click Record.
- Press Control-Command-R (⌃⌘R) in any app to start or stop a recording, and you can change the shortcut. The app in front does not receive the shortcut. You can also start, pause, resume and stop a recording from the menu bar.
- You can rename a recording, copy the transcript, copy a structured Markdown bundle with Copy for Agent, or export a Markdown transcript or an M4A audio file.
- OpenRamble does not tell the other people in a call that you are recording. In many places recording a conversation without everyone's consent is illegal, so asking them is your responsibility.

### Screen recording

Choose Record Screen, or press Control-Shift-Command-R (⌃⇧⌘R) in any app, to record your screen, optionally with your microphone, your Mac's audio and a camera bubble that you can move and resize while you talk. OpenRamble saves an MP4 video next to the audio and the transcript on your Mac. OpenRamble does not upload the video, make a share link or store it in the cloud. To put a copy somewhere else, choose Save Video.

### Transcribe an audio or video file

Drop a file on the History window, or click the import button in its toolbar. OpenRamble copies the file's sound into History as a recording and transcribes it on your Mac. You can play it at once, and the words appear as they are read.

- It reads the audio and video files macOS can decode: M4A, MP3, WAV, AIFF, FLAC, CAF, AMR, Ogg and Opus voice notes on recent macOS, and the sound of MP4 and MOV videos. It does not read WebM, MKV or WMA. It keeps a video's sound, not its picture.
- The language is recognized without asking, in any of the model's 25 languages. Only if you installed the optional Hebrew model does an import ask one question, whether the file is in Hebrew.
- Several files are transcribed one at a time. Dictation and recording keep working meanwhile, and a file waits while you dictate. A file is transcribed by a second copy of the speech engine, so it never changes the model your dictation uses, and that copy's memory is given back when the last file is done.
- Your original file is only read. If you quit before a transcript is finished, OpenRamble finishes it the next time it starts.
- A transcript of an imported file has times and no speaker names, because OpenRamble does not know who speaks in it.

### Transcribe audio files from the command line

The `openramble` command-line tool comes inside the app. To install it, open Settings → Setup → Install command-line tool, which creates a link at `~/.local/bin/openramble` without administrator rights. If your shell cannot find `openramble`, add `~/.local/bin` to your PATH.

```bash
openramble interview.m4a > transcript.txt
openramble interview.m4a --diarize --format txt > speakers.txt
openramble interview.m4a --format srt > subtitles.srt
openramble *.m4a --format json --output-dir transcripts
openramble lecture.m4a --hebrew > lecture.txt
openramble meetings list --json --completed-only
openramble meetings get latest
openramble meetings path latest
openramble dictionary list --json
openramble dictionary add "WaiWai" --spoken "вай вай"
openramble dictionary import personal-terms.json
openramble dictionary link --qr
openramble --check-model
```

- It writes plain text, JSON with word timestamps, SRT subtitles or VTT subtitles.
- With `--diarize`, it labels separate speakers offline using the optional 14 MB speaker model from Settings → Setup and matches any local Voiceprints saved on this Mac.
- `openramble meetings list`, `openramble meetings get <id|latest>`, and `openramble meetings path <id|latest>` read your local Library directly from disk and output structured Markdown, JSON, or plain text for local scripts and AI agents without opening any socket or server.
- `openramble dictionary` reads, imports, exports, and updates your personal dictionary and voice snippets offline, reloading the running Mac app immediately without restarting. `openramble dictionary link --qr` generates a compact zero-cloud `openramble://dictionary` link and QR code that OpenRamble on iPhone (or another Mac) imports directly, alongside AirDrop `.json` files and Apple Continuity Handoff in Settings → Dictionary.
- It uses the model the app installed and downloads nothing, and the app can stay closed.
- With `--output-dir`, it never overwrites a file, and only you can read what it writes.
- Dictation in the app comes first, so the tool pauses while you dictate and then continues.
- Its output is the model's text, without the app's dictionary or cleanup.
- With `--hebrew`, it uses the optional Hebrew model for audio in Hebrew. Download that model first in Settings → Setup.

Run `openramble --help` for every option.

**AI plugin for Antigravity, Claude Code, and Codex.** The universal plugin in [`plugins/openramble`](plugins/openramble/README.md) keeps OpenRamble 100% offline while connecting it to your AI workspace:
- `openramble-personalize` scans your local projects, docs, and any connected workspace tools for people names, companies, products, and domain terms, imports them live into OpenRamble on Mac, and outputs a QR code or AirDrop file so iPhone gets the same vocabulary in seconds.
- `openramble-publish` publishes any finished recording to Codex Sites, ChatGPT Pages, Antigravity Artifacts, Claude Artifacts, or a local offline HTML page, and `openramble-bridge enable --target codex-sites` watches your local Recordings folder via macOS `launchd` so finishing a meeting automatically sends you a clickable notification with the published link.
- `openramble-transcribe` transcribes local audio and video files offline.

Install across Antigravity, Claude Code, and Codex with one command: `python3 plugins/openramble/scripts/openramble-bridge.py install-plugin --all`.

**Meeting pages.** The skill in [`skills/openramble-meeting-page`](skills/openramble-meeting-page/SKILL.md) turns a meeting into one HTML page with the outcome, the decisions, the tasks by owner, the open questions and the full transcript. Every item links to the sentence it came from, so you can check it, and the page names a speaker only when a separate audio file, a recording channel or a label in the transcript shows who spoke. It works from Zoom's per-participant audio files, a single recording, an OpenRamble recording or a transcript with speaker labels. It transcribes with the `openramble` tool on your computer, or with your own OpenRamble server when you set `OPENRAMBLE_SERVER` and `OPENRAMBLE_SERVER_KEY`, and it sends audio nowhere else. The page makes no network requests and works offline. Install it the same way as `openramble-transcribe`. [The example page](skills/openramble-meeting-page/example/grosik-release.html) shows a synthetic meeting.

## Privacy

Your voice and text never leave your Mac. OpenRamble turns speech into text on your Mac without the network, so dictation works offline once the model is installed. OpenRamble has no account, no analytics, no telemetry, no crash reporting service and no cloud sync, and it never writes dictated text, words or keystrokes to its logs.

"Learn from your edits" is off by default. When you turn it on, OpenRamble reads the text field it pasted into 8 seconds and 25 seconds after the paste, so that it can learn a word you corrected. It reads no other field.

### When OpenRamble uses the network

The Mac app connects to the internet only to download a speech model and to check for and download updates.

| Action | When | Goes to | What the service can see |
|---|---|---|---|
| Download the speech model | When you start a download | GitHub Releases, with Hugging Face as a fallback | Your IP address and the download request |
| Download the optional speaker model (14 MB) | When you start that download | Hugging Face | Your IP address and the download request |
| Download the optional Hebrew model | When you start that download | Hugging Face | Your IP address and the download request |
| Check for updates | About once a day, unless you turn it off in Settings → About | GitHub Pages | Your IP address and the app version |
| Download an update | Only after you click | GitHub Releases | Your IP address and the download request |

The update check sends no report about your Mac, its system version or its language. OpenRamble downloads fixed versions of the model files and checks each file against its SHA-256 checksum before it installs the model. The early Windows and Linux version connects to the internet only to download the speech model when you start the download. The iPhone version in `apps/ios` connects to the internet only to download the speech model (from GitHub Releases, with Hugging Face as a fallback) and the 14 MB speaker identification model (from Hugging Face) when you tap Download. It asks iOS to carry on with the speech model transfer while you use other apps, and verifies every file against its SHA-256 checksum before installing. The Android version in `apps/android` connects to the internet only to download the speech model (from GitHub Releases, with Hugging Face as a fallback) when you tap Download, and verifies every byte against its SHA-256 checksum before installing. The Linux transcription server in `apps/cli` accepts connections from your own applications and makes none.

You can verify the network limits yourself. On every pull request and every push to main, an automated check runs [`scripts/check-network-surface.sh`](scripts/check-network-surface.sh). The check fails the build if any app code uses a network API outside the model download code, the update code and one file that opens local recordings for playback. In the iPhone and Android apps, the one file it allows is the model download. With a model installed, the first script below runs recognition with the network blocked. The second script records every network call and fails if recognition makes one.

```bash
./scripts/test-zero-network.sh
./scripts/test-zero-network-trace.sh
```

### What OpenRamble keeps on your Mac

OpenRamble stores audio and text from your dictations and recordings only on your Mac, in `~/Library/Application Support/OpenRamble`:

- **Dictation history.** OpenRamble keeps your recent dictations with their audio, so you can replay, copy or delete them. It keeps the last 5 by default, and you can change that to 10, 20 or 50 in Settings → General → History keeps. The dictations themselves are in the Library, next to your recordings. When a new dictation pushes an old one past the limit, OpenRamble deletes the old one's text and audio. A dictation you star with "Keep this one" does not count toward the limit and stays until you delete it. Each dictation also notes the kind of app it went to, such as mail, chat or terminal, never the app's name, so recognizing it again shapes the text the same way. You can also delete one dictation or all of them at any time. OpenRamble also keeps a take in which it recognized no words, so you can play it or recognize it again. Such takes never push out a dictation, because they have their own limit of the same number. A take that heard only silence is not kept.
- **Recordings.** OpenRamble keeps each meeting or screen recording with its audio, its transcript and any screen video. A file you import is kept the same way: OpenRamble stores its own copy of the sound and the transcript, under the file's name, and leaves the original where it was. The audio takes about 230 MB per hour while you record, and about 43 MB per hour after OpenRamble compresses it once the transcript is done. A recording stays until you delete it, and deleting it moves it to the Trash. Your Mac's backups include your recordings but skip the folders that hold temporary dictation audio.

| Other local data | How long it stays |
|---|---|
| Speech model and optional speaker or Hebrew models | Until you delete them in Settings |
| Audio saved after a technical failure, so a take is not lost | Up to 10 WAV files, for at most 7 days and about 1 GB |
| Technical journal, with no speech or text in it | On by default, for 7 days and at most 5 MB, and cleared when you turn it off |
| Settings, dictionary, and voice snippets | Until you change or delete them |
| Local Voiceprints (`voiceprints.json`, excluded from backups) | Only when you choose "Remember this voice locally", until you delete them in Settings → Setup |
| Local Spotlight index | Off by default. When turned on, indexed locally on this Mac only and cleared immediately when turned off |
| The words of your last three dictations, kept so that ⌃⌘V and the menu can paste them again | In memory only, until later dictations replace them, you delete their History entries, or you quit. Dictation history keeps its own copy. While words that could not be pasted or live preview words are on screen, the panel that shows them is left out of screenshots and screen recordings. |

On iPhone, OpenRamble keeps each take in its own storage on the iPhone: the words, the audio, when you recorded it, any local speaker segments, and the moment in the audio at which each word was spoken, so that a take can be played back word by word. A take stays until you delete it, and deleting it removes its words, its audio and those word times. A recording whose words were not written yet, for example because the app was closed, is kept and written the next time the app opens. A file you open in OpenRamble or pass to its Shortcuts action is copied in and kept as a take the same way, and the original stays where it was. The words and voice snippets you teach the app in Settings → Words & Snippets are kept the same way, until you remove them. You can share that list as a file, for example by AirDrop to your Mac, and OpenRamble sends it nowhere by itself. If you enable the OpenRamble Dictation Keyboard in iOS Settings, the keyboard communicates with the main app strictly through a local App Group container on this iPhone with zero network code. When you view a take on iPhone, local Apple Continuity Handoff lets you pick it up on your Mac over Bluetooth and peer-to-peer Wi-Fi without cloud storage. Optional 14 MB speaker identification and optional Spotlight indexing stay strictly on this iPhone, and turning Spotlight indexing off clears all indexed takes immediately. The takes, your words and snippets, and the models are left out of iCloud Backup, and all are deleted with the app. When "Copy each take" is on, which it is unless you turn it off, the words of each new take are copied to this iPhone's clipboard only, never to the clipboard your other Apple devices share. The Lock Screen and the Dynamic Island show that a take is recording or written, and how many words it has, never the words.

On Android, OpenRamble keeps your takes, WAV recordings, word timings, personal dictionary, voice snippets, and the downloaded voice model strictly inside the app's private on-device storage, excluded from Android cloud backup and device transfer (`allowBackup="false"`). Every recording stays on the phone until you delete it or uninstall the app. Audio and video files shared into OpenRamble are decoded and transcribed locally with zero network access. If you enable the OpenRamble Voice Keyboard, it runs on the same local on-device engine with zero network code. When auto-copy is on, copied dictation is marked `EXTRA_IS_SENSITIVE` on Android 13+ so clipboard previews stay concealed.

To report a problem, choose Settings → About → Save Error Report. OpenRamble saves a ZIP file on your Mac, and you decide whether to send it to the developer. The file holds technical events, timings, error codes, the kind of microphone each dictation used (built-in, Bluetooth, USB or other, never its name), the app and macOS versions, the app's architecture (arm64 or x86_64), and up to five recent Apple crash reports rebuilt without your file paths or device identifiers. It never holds audio, transcripts or clipboard contents, and OpenRamble does not upload it. [docs/diagnostics.md](docs/diagnostics.md) lists exactly what it contains.

### The Linux transcription server

`openramble serve` in [`apps/cli`](apps/cli) is a separate program you run on your own Linux server so your other applications can turn audio into text. Unlike the Mac app, it receives audio over the network. Your applications send each file to it, and a reverse proxy on the same machine provides HTTPS. It accepts connections on one local port and opens none. It writes each upload and its decoded audio only to temporary files that have no name on disk, and the system frees them when the request ends, even if the server crashes. Its ssh client, `transcribe-stdin`, keeps an upload it receives the same way until it has sent it. It keeps no audio, no transcripts and no history. Its log records the caller's key label, lengths, timings and status codes, never text, words, key terms or file names. The automated network check allows exactly one file, `apps/cli/src/listen.rs`, to accept connections, and forbids the unsafe code a raw socket would need and any dependency not on its list; the systemd service blocks every address outside the machine, for the server and for the ffmpeg decoder it runs. [docs/server.md](docs/server.md) describes its API and how to run it.

## How OpenRamble compares

The table lists facts from each app's own website or repository, checked on 20 October 2026. Prices and features change, so check the linked pages before you decide.

| App | Where speech becomes text | Price | Open source | Platforms |
|---|---|---|---|---|
| OpenRamble | On your Mac, with no cloud option | Free | Yes, MIT | Mac, plus an early Windows and Linux version ([see FAQ](#does-openramble-work-on-windows-or-linux)) |
| [macOS Dictation](https://support.apple.com/guide/mac-help/mh40584/mac) | On the Mac for general text where supported. Keyboard settings show whether it stays on the Mac. | Free, built in | No | Apple devices |
| [Wispr Flow](https://wisprflow.ai/data-controls) | In the cloud | Subscription, with 2,000 free words a week on desktop | No | Mac, Windows, iOS, Android |
| [Superwhisper](https://superwhisper.com) | On the device or in the cloud, depending on the model | Free tier, then a subscription or a lifetime license | No | Mac, Windows, iOS, Android |
| [MacWhisper](https://macwhisper.com) | On the Mac, with optional cloud models | Free, or a one-time Pro license | No | Mac |
| [VoiceInk](https://github.com/Beingpax/VoiceInk) | On the Mac | One-time license, or free if you build it from source | Yes, GPL-3.0 | Mac with Apple Silicon, iOS |
| [Handy](https://github.com/cjpais/Handy) | On the computer | Free | Yes, MIT | Mac, Windows, Linux |
| [Aqua Voice](https://aquavoice.com/pricing) | Not stated. Aqua uses its own Avalon model, and its site describes no local mode. | Subscription, with 1,000 free words | No | Mac, Windows, iOS, Android |

Regular dictation never rewrites your words with an AI model. When you explicitly press ⌃⌘E on selected text or click Summarize on a recording on macOS 26 or iOS 26 with Apple Intelligence, OpenRamble runs Apple's on-device Foundation Models locally and never sends text to the cloud. Some other apps in the table offer cloud AI rewriting as well.

## Accuracy and speed

All numbers below come from one MacBook Pro with an M4 Pro chip and 24 GB of memory on macOS 27.0.1. They use recorded read speech, not live dictation, so they describe recognition and not the time until text appears in an app. The method, the data and every raw output are in [the model comparison](research/model-upgrade-2026-10/README.md), [the scorecard baseline](research/scorecard/BASELINE.md) and [the October 2026 product benchmark](research/product-benchmark-2026-10/README.md).

Word error rate (WER) is the share of words that are wrong, missing or added compared with a human transcript, so lower is better. FLEURS is a public speech dataset from Google. The hour rows join public recordings with short pauses between them, so they are not natural meetings.

| Test | Parakeet v3, the previous model | Parakeet Ultra, the current model |
|---|---|---|
| WER on all 1,422 English and Russian FLEURS test recordings | 5.51% | 4.85% |
| Words invented on 11 recordings of silence and noise | 0 | 0 |
| English clips that came out in Cyrillic letters, out of 199 clips of one speaker | 20 | 0 |
| WER on one hour of English | 9.76% | 7.27% |
| Spoken words missing from that hour | 4.80% | 2.71% |
| WER on one hour that alternates Russian and English | 39.04% | 37.99% |

- Each hour row comes from a single run. On the alternating hour, Ultra's 8-bit file scored 39.79%, so the two models are about the same there. Both drop about a third of the words in that hour.
- The 199 clips were made to reproduce a known problem, so they show that Ultra fixed it on those clips, not how often it happens in daily use.
- On a sample of 100 English and 100 Russian FLEURS recordings, whisper.cpp with Whisper Large v3 Turbo had a WER of 5.10% in English and 5.15% in Russian, against 5.57% and 5.95% for Parakeet v3. On the same sample, Parakeet Ultra's 8-bit file scored 5.05% in English and 5.37% in Russian, so Whisper Turbo still made fewer errors on Russian read sentences.
- With the model loaded, four recordings shorter than 15 seconds were each recognized ten times, and half of those 40 runs took 75 ms or less and 95% took 125 ms or less. The time does not include recording or pasting. The times come from Ultra's 8-bit file, and the 4-bit file that the Mac downloads stayed within 3% of the 8-bit file's 95% figure.
- Transcribing one hour of English took 46.5 seconds in one run. Loading the model took 0.19 seconds when macOS already had the model file in memory. The recognition process peaked at 842 MB of memory.

## FAQ

### Is OpenRamble free and open source?

Yes. OpenRamble is free, and its source code is under the MIT License. There is no account, no subscription and no paid tier. The OpenRamble name, icon and marks are not covered by the license, and third-party components keep their own licenses.

### Does OpenRamble work offline? Does anything leave my Mac?

Yes, OpenRamble works offline once the model is installed, because it turns speech into text on your Mac without the network. Your voice and text never leave your Mac. The app goes online only to download the model, to check for updates and to download an update you click to install. [The privacy section](#when-openramble-uses-the-network) lists what each connection sends.

### How is OpenRamble different from Handy?

Both are free and MIT licensed. OpenRamble runs on its own speech engine in [`engine`](engine) (Metal on Apple silicon, CPU on Intel, Windows, Linux and iPhone), which uses the Parakeet GGUF conversions that CJ Pais and the Handy team publish. Handy runs on Windows, macOS and Linux and lets you choose Whisper or Parakeet models. OpenRamble is a native Mac app with one Parakeet model. The Mac app also has "scratch that" to remove what you just said, a spoken "Send it." that presses Return in a terminal only on the takes where you say it, a meeting and screen recorder, and a command-line tool that writes SRT, VTT and JSON. If Handy works well for you, keep using it.

### Why not use the built-in macOS dictation?

You can, and it is free. OpenRamble adds a personal dictionary, a history you can replay, removal of filler words, and "Send it." for terminals. It also records meetings and screens and transcribes audio files from the command line.

### Is OpenRamble a free alternative to Wispr Flow or Superwhisper?

Yes. OpenRamble is a free, open-source dictation app for Mac and iPhone, and it recognizes speech only on your device. Wispr Flow says on [its data controls page](https://wisprflow.ai/data-controls) that its transcription always happens in the cloud. Superwhisper offers local and cloud models, with a free tier and paid plans. OpenRamble keeps regular dictation Clean Verbatim, and its optional Edit Mode (⌃⌘E) and meeting summaries run strictly on-device with Apple Foundation Models.

### Does OpenRamble use Whisper or Parakeet?

OpenRamble uses Parakeet Ultra, a version of NVIDIA's Parakeet TDT 0.6B v3 that Moondream trained further, run by OpenRamble's own engine on your Mac. It does not use Whisper. In [OpenRamble's tests](research/scorecard/BASELINE.md), Parakeet invented no words on recordings of silence and noise, where Whisper Large v3 Turbo invented 19. On 200 short read sentences, Whisper Turbo made fewer errors than Parakeet v3, and compared with [Parakeet Ultra's 8-bit file](research/model-upgrade-2026-10/README.md) it made fewer errors in Russian and slightly more in English.

### Which languages does OpenRamble support?

OpenRamble recognizes 25 European languages, one language at a time, including English, Russian, German, French, Spanish, Italian, Polish and Ukrainian. Hebrew is an optional second download in Settings → Setup. It does not support Chinese, Japanese or Korean, and [Languages](#languages) has the full list.

### Which Macs does OpenRamble run on? Does it work on Intel?

OpenRamble needs macOS 14 or later and runs on every Apple Silicon Mac, M1 included, where it recognizes speech on the GPU. Support for Intel Macs is experimental. On an Intel Mac, OpenRamble recognizes speech on the processor. Each change is checked on an Intel Mac, where the recognizer is built and has to recognize a spoken phrase. On that Mac recognition was slower than the speech itself, and nobody has tried the app by hand on an Intel Mac.

### Does OpenRamble remove filler words like "um" and "uh"? Will it rewrite what I said?

Yes. OpenRamble's Clean Verbatim removes filler words such as "uh" and "um", hedges such as "like" and "you know", short stutters such as "the the", and whatever you take back with "scratch that". It only deletes words and never rewords, reorders or adds one, so OpenRamble never paraphrases you unless you ask. If a word might be one you meant, such as "um" in German, it stays.

### Can I dictate into Claude Code, Cursor or the terminal? Can OpenRamble press Enter?

Yes. OpenRamble pastes into any app, and its cleanup leaves text in backticks, file paths and code identifiers alone. Terminals and code editors such as Cursor never get a line break you did not ask for. In a terminal app such as Terminal, iTerm2, Warp or Ghostty, end a take with "Send it." as its own sentence, and OpenRamble presses Return (Enter) for you. The terminal panel inside a code editor does not get a Return.

### Can OpenRamble record and transcribe meetings? Does it tell the other people?

Yes. OpenRamble records your microphone and what your Mac plays, and it transcribes both on your Mac while you record. It labels the two sides You and Others. It does not tell the other people, and in many places recording without everyone's consent is illegal, so asking them is your responsibility.

### Can OpenRamble transcribe audio files or make subtitles?

Yes. Drop an audio or video file on the History window, or use the import button there, and OpenRamble transcribes it on your Mac. For subtitles and scripts, the `openramble` command-line tool comes with the app and writes plain text, JSON with word timestamps, SRT or VTT. For example, `openramble interview.m4a --format srt > interview.srt` writes a subtitle file. The tool uses the model the app already installed and downloads nothing.

### How accurate and how fast is OpenRamble?

On all 1,422 English and Russian FLEURS test recordings of read speech, OpenRamble's model, Parakeet Ultra, had a word error rate of 4.85%. On a sample of 200 of those recordings, Whisper Large v3 Turbo made fewer errors than Parakeet v3, the model OpenRamble used before, and about as many as Parakeet Ultra's 8-bit file. Once the model is loaded, recognizing four recordings under 15 seconds, ten times each, took a median of 75 ms on an M4 Pro MacBook Pro, measured with Ultra's 8-bit file. The 75 ms covers the speech model alone, without recording or pasting, so it is not the time until text appears. [Accuracy and speed](#accuracy-and-speed) and [the scorecard](research/scorecard/README.md) have the method and the limits.

### What does OpenRamble store, and for how long?

OpenRamble keeps your last 5 dictations with their audio so you can replay or copy them. You can raise the limit to 10, 20 or 50, or delete dictations at any time. Recordings stay until you delete them, and both are stored on your Mac in `~/Library/Application Support/OpenRamble`.

### What permissions does OpenRamble need? Does it log my keystrokes?

OpenRamble needs Microphone access to hear you and Accessibility access to notice the dictation key and paste the text. It compares each key press only with the dictation key and Escape, and it does not record, store or send any other key. The shortcuts you set in Settings, such as Control-Command-R for recording, are registered with macOS, which tells OpenRamble only that one of them was pressed. Input Monitoring is not needed.

### Does OpenRamble work on Windows or Linux?

An early Windows and Linux version is in [`apps/desktop`](apps/desktop), and its latest installers are in the [desktop-v0.52.0 release](https://github.com/mikwiseman/openramble/releases/tag/desktop-v0.52.0) from December 2026. It shows the same dictation panel as the Mac, and words that cannot be pasted wait on it. Automated checks build and test this version on both systems; nobody has yet tried it by hand on either. It needs Windows 10 or later on x86_64, or Linux with X11 or Wayland. It recognizes speech on the processor with OpenRamble's own engine, about three times as fast as the version before it. A processor without AVX2, older than Intel Core from 2013 or AMD from 2015, still recognizes, more slowly, and the settings window says so. It has no meeting or screen recorder and no automatic updates. Its only network use is the model download you start.

### Is there an OpenRamble for iPhone?

OpenRamble for iPhone is in the [App Store](https://apps.apple.com/app/openramble/id6841435208), and its source is in [`apps/ios`](apps/ios). Tap the button and speak: your words appear on the page while you talk, written on the iPhone with the same model and the same cleanup as the Mac, and when you stop they are copied so you can paste them anywhere. A long recording is written piece by piece as it goes. Every take keeps its audio, so you can play it and tap any word to hear it, search all your takes, and have a take written again. Settings → Your words holds the names and terms you teach it, in the same file format as the Mac's dictionary. It needs iOS 26. It recognizes speech on the iPhone's processor with OpenRamble's own engine, so it keeps working when you leave the app or lock the phone, and in a test on 1,422 English and Russian clips it got as many words wrong as the Mac app, about 5%. You can start and stop a take from the Dynamic Island, the Lock Screen, Control Center, the Action button (Settings → Action Button → Controls → Dictate), Siri and Shortcuts, and a shortcut can turn any audio file into text. A voice message shared from Telegram or WhatsApp opens in OpenRamble the same way.

## Requirements

- macOS 14 or later. Recording what your Mac plays needs macOS 14.2 or later. On 14.0 and 14.1, recordings capture only your microphone.
- A Mac with Apple Silicon, where recognition runs on the GPU. Support for Intel Macs is experimental. On an Intel Mac, recognition runs on the processor and is much slower. Each change is checked on an Intel Mac, but nobody has tried the app by hand on one.
- About 490 MB of disk space for the speech model, plus temporary space while it downloads.
- If you used Parakeet v3 before, Settings offers the upgrade to Parakeet Ultra, and nothing downloads until you click. Both models stay on disk, about 1.2 GB together, until Ultra has been verified and loaded. OpenRamble then deletes v3.
- In OpenRamble's tests, the recognition process used at most 842 MB of memory with the model loaded. The model stays loaded until an hour passes with no dictation or recording, and nothing unloads it earlier, memory pressure included. The next dictation reloads it while you speak, and recording starts at once either way.
- Permissions:
  - Microphone, to hear you.
  - Accessibility, to notice the dictation key and paste the text.
  - System Audio Recording, only when a meeting or screen recording includes what your Mac plays, so that the other people in a call are recorded too. OpenRamble asks for it the first time you record, and dictation works without it.
  - Screen Recording, only when you record your screen.
  - Camera, only for the camera bubble.

## Languages

OpenRamble recognizes 25 European languages:

Bulgarian, Croatian, Czech, Danish, Dutch, English, Estonian, Finnish, French, German, Greek, Hungarian, Italian, Latvian, Lithuanian, Maltese, Polish, Portuguese, Romanian, Russian, Slovak, Slovenian, Spanish, Swedish and Ukrainian.

There is no language setting, because the model detects the language by itself. The model writes one language at a time, so when a take mixes languages, many words of the other language are dropped. In the measured hour that alternates Russian and English, about a third of the words were missing. Chinese, Japanese, Korean and languages outside the list are not supported. OpenRamble has measured accuracy only in English and Russian. [Moondream's model card](https://huggingface.co/moondream/parakeet-ultra) reports accuracy for all 25 languages.

### Hebrew

Hebrew is an optional second model, because the main model does not hear Hebrew. Download it in Settings → Setup → More languages, about 740 MB. First-run setup also offers it, but only on a Mac that has a Hebrew keyboard, so nobody else is asked about it while setting up.

There is still no language setting. A take is recognized in Hebrew while your keyboard is set to Hebrew, and with the main model on any other keyboard, so you change the dictation language the way you already change the typing language. If your Mac has no Hebrew keyboard, the Hebrew row says so after the download, says that imported files already work, and opens Keyboard settings, where you add a keyboard under Input Sources. Switching keyboards loads the other model in about a second, and the first time after a restart it can take a few seconds. A take or a recording keeps the model it started with: if you switch keyboards in the middle, the change applies when it ends. A recording that is already made cannot be recognized again in the other language. A file is different: when you import one, OpenRamble asks whether it is in Hebrew, so a Hebrew file needs the Hebrew model and no Hebrew keyboard. The command-line tool has the same choice: `openramble lecture.m4a --hebrew`.

The Hebrew model is [Parakeet TDT 0.6B v3 Hebrew](https://huggingface.co/thewh1teagle/parakeet-tdt-0.6b-v3-he) by Yakov Kolani, the same family as the main model. It writes Hebrew only: English words said in a Hebrew take are recognized less well, so switch the keyboard for an English sentence. OpenRamble has not measured its accuracy. On ivrit.ai's test sets, the [file OpenRamble downloads](https://huggingface.co/vladkens/parakeet-tdt-0.6b-v3-he-gguf) is reported at 5.3% word errors on podcast speech and 8.4% on voice notes. Removing the filler words and the spoken commands work in English and Russian, not in Hebrew. The Windows and Linux version does not offer Hebrew yet.

### Interface language

The interface is in English or Russian. It follows your Mac, so it is in Russian when Russian comes before English in your preferred languages and in English otherwise. You can change it in Settings → General → Interface language. The interface language does not change speech recognition.

## Build from source

You need Xcode with the Swift 6 toolchain, rustup and CMake. The repository pins Rust 1.97.1 in `rust-toolchain.toml`, and XcodeGen is downloaded at a pinned version and checked by SHA-256.

```bash
git clone https://github.com/mikwiseman/openramble.git
cd openramble

swift test --package-path Packages/DictationCore
swift test --package-path Packages/LocalASR

./scripts/build-ffi.sh
"$(./scripts/pinned-xcodegen.sh)" generate --spec apps/macos/project.yml
xcodebuild -project apps/macos/OpenRamble.xcodeproj -scheme OpenRamble \
  -destination 'generic/platform=macOS' CODE_SIGNING_ALLOWED=NO build
```

The iPhone app needs Xcode 26 or later and runs on iOS 26:

```bash
"$(./scripts/pinned-xcodegen.sh)" generate --spec apps/ios/project.yml
xcodebuild -project apps/ios/OpenRambleiOS.xcodeproj -scheme OpenRamble \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' CODE_SIGNING_ALLOWED=NO test
```

Run `./scripts/check.sh` before you commit, because it runs every test and check. `./scripts/build-dmg.sh` builds a development DMG. Development builds are named OpenRambleDev and use the bundle identifier `is.waiwai.dictation.dev`, so they do not touch the permissions of the released app.

- [Contributing](CONTRIBUTING.md)
- [Security policy](SECURITY.md)
- [Manual verification](docs/manual-check.md)
- [Release process](docs/release.md)
- [Benchmark methodology](docs/benchmarks.md)
- [Model lifecycle](docs/model-lifecycle.md)

## Credits and licenses

- Speech recognition on every platform (Apple silicon Macs on Metal, Intel Macs, iPhone, Windows, Linux and the Linux server) runs on OpenRamble's own engine in [`engine`](engine), built for the Parakeet models. It follows transcribe.cpp and ggml closely where it has to give the same words, and their MIT notices are in [`engine/NOTICE.md`](engine/NOTICE.md).
- The speech model is [Parakeet Ultra](https://huggingface.co/moondream/parakeet-ultra) by Moondream, a version of NVIDIA's [Parakeet TDT 0.6B v3](https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3) trained further. Both are licensed CC BY 4.0. OpenRamble uses handy-computer's [GGUF conversion](https://huggingface.co/handy-computer/parakeet-ultra-gguf), quantized to Q4_K_M for the Mac. Windows and Linux builds made from this version use Q8_0.
- Macs that have not upgraded yet, and the desktop-v0.21.2 release for Windows and Linux, use NVIDIA's Parakeet TDT 0.6B v3 in handy-computer's [GGUF conversion](https://huggingface.co/handy-computer/parakeet-tdt-0.6b-v3-gguf), quantized to Q8_0.
- The optional Hebrew model is [Parakeet TDT 0.6B v3 Hebrew](https://huggingface.co/thewh1teagle/parakeet-tdt-0.6b-v3-he) by Yakov Kolani, a version of NVIDIA's Parakeet TDT 0.6B v3 trained further on [ivrit.ai](https://www.ivrit.ai) audio, licensed CC BY 4.0. OpenRamble uses vladkens's [GGUF conversion](https://huggingface.co/vladkens/parakeet-tdt-0.6b-v3-he-gguf), quantized to Q8_0.
- Updates come through [Sparkle](https://sparkle-project.org), under the MIT License.
- The benchmarks use Google's [FLEURS](https://huggingface.co/datasets/google/fleurs) dataset, licensed CC BY 4.0.

Third-party notices are listed in [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md).

## License

OpenRamble's source code is under the [MIT License](LICENSE), © 2026 Mik Wiseman. The OpenRamble name, icon and marks are not covered by that license, as [NOTICE](NOTICE) explains.
