# Ramble guide

How to talk to Ramble, record, turn files into text, use it from the command line, and build it yourself.

[The key](#the-key) · [Voice commands](#voice-commands-and-terminal-behavior) · [Voice Lock](#voice-lock) · [Recordings and files](#recordings-and-files) · [Command line](#command-line-tool-openramble) · [Languages](#languages) · [Speech models](#speech-models) · [Windows](#windows) · [Linux](#linux) · [Build from source](#build-from-source)

## The key

Hold the key, talk, let go. The text appears where your cursor is, and your clipboard is put back.

| | Dictation key | Without holding |
|---|---|---|
| Mac | right ⌘ | press it twice, then once to stop |
| Windows, Linux | right Ctrl | click the red button in the window, then click it again to stop |
| iPhone, Android | the record button, or the Ramble keyboard in another app | tap, then tap again |

You can choose another key in Settings. On the Mac, Escape throws the dictation away.

More shortcuts on the Mac, all of which you can change:

| Shortcut | What it does |
|---|---|
| ⌃⌘V | Pastes the last dictation again |
| ⌃⌘R | Starts and stops a recording |
| ⌃⇧⌘R | Records the screen |
| ⌃⌘E | Changes selected text by voice, with Apple Intelligence on macOS 26 |
| ⌃⌘M | Flags this moment in a recording |

## Voice commands and terminal behavior

Ramble looks at the app you are in and decides how to lay out the text:

- **Terminals and code editors** (Terminal, iTerm2, Warp, Ghostty, Cursor, VS Code, Xcode) get one line, so that a line break never runs a command. File paths, code names and text in backticks stay as they are.
- **Writing apps** (Mail, Notes, Slack, browsers) get a new paragraph when you pause for about 1.5 seconds after a sentence.

Every dictation starts with a capital letter, in every app. Fillers and repeats are removed. Nothing is reworded. Clean-up and the commands work in English and Russian.

| Say | What happens | Where |
|---|---|---|
| "scratch that", "отмени последнее", "удали последнее", "сотри последнее" or "забудь это" | Takes back the sentence or phrase before it | Any app |
| "new line", "новая строка" or "с новой строки" at the end | Ends the text with a line break | Any app |
| "New paragraph." or "Новый абзац." | Starts a new paragraph | Writing apps |
| "bullet point", "new bullet", "новый пункт" or "буллет" | Makes a list | Writing apps |
| "Send it.", "Press enter.", "Отправь." or "Энтер." as the last sentence | Presses Return after the text | Terminals on the Mac, and the apps you turn on in Settings, Integrations |

You can also just correct yourself. "Let's meet Tuesday, no, Wednesday" becomes "Let's meet Wednesday". It works for one day, month or number at a time. If you correct a whole range such as "from 3 to 5", or it is not clear what you changed, Ramble keeps every word.

Spoken addresses are written as addresses: "john dot smith at example dot com" becomes john.smith@example.com. Ordinary uses of "at" stay.

## Voice Lock

Voice Lock follows your voice and leaves out other people. Turn it on when you dictate alone in a noisy place. Leave it off when several people should be written down.

Teach it once by reading a few lines aloud in a quiet place. It needs 12 seconds of speech, which takes about 15 seconds. Voice Lock learns each microphone separately, because the same voice sounds different on another one. The profile is about 1 KB, stays on the device, and can be deleted in Settings.

When Ramble hears only another voice, it types nothing. The sound stays in History, in case it was you.

[How well it works, with numbers](../research/crowded-rooms-2026-12/results/voice-v5.1.md)

## Recordings and files

- **Meetings on the Mac (⌃⌘R).** Records your microphone and what the Mac plays, and labels You and Others. A second small download (14 MB) tells the others apart. On macOS 26 with Apple Intelligence, Summarize writes an overview, decisions, tasks and open questions on the Mac. The other side of a call needs macOS 14.2 or later.
- **Meetings on Windows and Linux.** "Start recording" records your microphone and the computer's sound, and labels You and Them.
- **When a call starts,** the Mac app shows a Record button. It does not join calls, does not read your calendar and never records by itself. You can turn this off in Settings, Integrations. When the call ends, or after two quiet minutes, a long recording asks "Still recording?". With no answer for five more minutes it stops and keeps everything up to the last sound.
- **Screen (⌃⇧⌘R, Mac).** Records the screen into an MP4 on the Mac, with your microphone, the Mac's sound and a camera bubble if you want them.
- **Files.** On the Mac, drop audio or video onto the History window: M4A, MP3, WAV, AIFF, FLAC, CAF, AMR, Ogg, Opus, MP4 or MOV. On iPhone and Android, open a file in Ramble or share it from another app.
- **Make a page** (new in 0.66, on Mac, Windows and Linux). Turns a recording into one HTML file in Downloads, with the words and the sound. It opens in any browser and loads nothing from the internet. Ramble does not send it anywhere. Whoever gets the file has the whole recording.

## Command-line tool (`openramble`)

On the Mac, install it in Settings, Integrations. It appears as `~/.local/bin/openramble`.

```bash
openramble interview.m4a > transcript.txt
openramble interview.m4a --diarize > speakers.txt
openramble interview.m4a --format srt > subtitles.srt
openramble *.m4a --format json --output-dir transcripts
openramble lecture.m4a --hebrew > lecture.txt

openramble last
openramble search "release date"
openramble meetings list --json --completed-only
openramble meetings get latest
openramble meetings page latest --notes notes.md
openramble dictionary add "WaiWai" --spoken "вай вай"
```

It uses the installed speech model without the internet, also when the app is closed. It never overwrites files in `--output-dir`, and it waits while you dictate. `openramble --help` shows every option. `meetings page` is new in 0.66.

The [plugin](../plugins/openramble/README.md) for Claude Code, Codex and Antigravity teaches your AI app to learn your names for the dictionary, to search your recordings, and to make a page from a recording. It puts a page online only when you ask for a link.

On Linux there is a separate tool with the same name for servers. [Its guide](server.md)

## Languages

Ramble hears 25 European languages and tells them apart by itself: Bulgarian, Croatian, Czech, Danish, Dutch, English, Estonian, Finnish, French, German, Greek, Hungarian, Italian, Latvian, Lithuanian, Maltese, Polish, Portuguese, Romanian, Russian, Slovak, Slovenian, Spanish, Swedish and Ukrainian. Speak one language per dictation.

**Hebrew** has a speech model of its own, on the Mac only. Download it in Settings, About. When your keyboard is set to Hebrew, Ramble listens in Hebrew. It is [`parakeet-tdt-0.6b-v3-he-gguf`](https://huggingface.co/vladkens/parakeet-tdt-0.6b-v3-he-gguf), trained by Yakov Kolani on [ivrit.ai](https://www.ivrit.ai), CC BY 4.0.

The app itself is in 26 languages: the 25 above and Hebrew.

## Speech models

Every app uses OpenRamble Voice 5.1. The files are in [`mikwiseman/openramble-voice-v5-gguf`](https://huggingface.co/mikwiseman/openramble-voice-v5-gguf):

| File | Size | Used by |
|---|---:|---|
| `openramble-voice-v5-Q8_0.gguf` | 894 MB | Mac, Windows, Linux |
| `openramble-voice-v5-Q4_plus_heads.gguf` | 489 MB | iPhone, Android, browser |

Voice 5.2 is there too. It makes fewer errors when two people talk at once and writes down more of the crowd when you pause: 28 words a minute instead of 3 in English with a voice profile. So 5.1 is the one the apps use. [The comparison](../research/crowded-rooms-2026-12/results/voice-v5.2.md)

To use the model in your own program, download it and open it with our engine, [`ore`](../engine/README.md):

```bash
hf download mikwiseman/openramble-voice-v5-gguf openramble-voice-v5-Q8_0.gguf
```

Voice 5 has extra weights for the voice profile, which only `ore` reads. Programs that expect an ordinary Parakeet file, such as [Handy](https://github.com/cjpais/Handy) and [`transcribe.cpp`](https://github.com/handy-computer/transcribe.cpp), can use [Voice 4](https://huggingface.co/mikwiseman/openramble-voice-v4-gguf) (`openramble-voice-v4-Q4_K_M.gguf`, 486 MB).

## Windows

The installer is not signed yet, so Windows warns when you start it the first time. Choose "More info", then "Run anyway". Ramble waits in the tray. Closing its window does not quit it.

## Linux

- The packages are built on Ubuntu 22.04 and need a system at least as new.
- The dictation key works in an **X11 session**. Wayland does not let an app listen to the keyboard. Sign in to an X11 session to use the key, or press the record button in Ramble's window.
- On Wayland, Ramble types through `ydotool` if it is running, or `wtype` outside GNOME. Otherwise it copies the text and you press Ctrl+V.
- Some clipboard managers, such as Clipman in Xfce, can keep dictated text although Ramble marks it as private.

## Build from source

Every platform needs [rustup](https://rustup.rs). It reads `rust-toolchain.toml` and installs the right version of Rust by itself.

```bash
git clone https://github.com/mikwiseman/openramble.git
cd openramble
```

### Mac

Xcode with Swift 6. XcodeGen comes by itself, pinned by its checksum.

```bash
./scripts/check.sh --fast
./scripts/build-ffi.sh
"$(./scripts/pinned-xcodegen.sh)" generate --spec apps/macos/project.yml
xcodebuild -project apps/macos/OpenRamble.xcodeproj -scheme OpenRamble \
  -destination 'generic/platform=macOS' CODE_SIGNING_ALLOWED=NO build
```

`./scripts/build-dmg.sh` builds an app called `OpenRambleDev` with an identifier of its own (`is.waiwai.dictation.dev`), so the permissions of your installed Ramble stay as they are.

### iPhone and iPad

Xcode 26 with an iOS 26 simulator.

```bash
./scripts/test-ios.sh
```

It builds the app, installs it in a simulator and runs its tests.

### Android

JDK 17, and the Android SDK 36 with an NDK. Set `ANDROID_HOME` to the SDK.

```bash
rustup target add aarch64-linux-android x86_64-linux-android
./scripts/test-android.sh
```

The app is then in `apps/android/app/build/outputs/apk/debug/`.

### Windows and Linux

On Windows, the C++ build tools of Visual Studio. On Debian and Ubuntu:

```bash
sudo apt-get install -y build-essential libwebkit2gtk-4.1-dev libappindicator3-dev \
  librsvg2-dev patchelf libasound2-dev libxdo-dev libxkbcommon-dev
```

Then start it:

```bash
cargo run --release -p openramble-desktop
```

To build the installers:

```bash
cargo install tauri-cli --version "^2" --locked
cargo tauri build --config apps/desktop/src-tauri/tauri.conf.json
```

They are then in `target/release/bundle/`.

### Browser

New on `main` and not in a release yet. Needs [Emscripten](https://emscripten.org/docs/getting_started/downloads.html) and Node.

```bash
rustup target add wasm32-unknown-unknown
./scripts/build-web.sh
node web/ramble/tests/serve.mjs 8000
```

Then open the address it prints. A server of your own has to send the two headers named at the top of `scripts/build-web.sh`.

### Command line and server for Linux

Needs `ffmpeg` to read audio files.

```bash
cargo build --release -p openramble-cli
hf download mikwiseman/openramble-voice-v5-gguf openramble-voice-v5-Q8_0.gguf --local-dir models
./target/release/openramble --model-dir models recording.m4a
```

[How to run it as a server](server.md)

### Engine only

```bash
cmake -S engine -B build && cmake --build build --parallel && ctest --test-dir build
```

Before you send a change, read [CONTRIBUTING.md](../CONTRIBUTING.md).
