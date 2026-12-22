# Ramble guide

This guide covers voice commands, terminal dictation, meeting and screen recording, CLI options, languages, and building from source.

## Voice commands and terminal behavior

Ramble checks which app is focused to decide how to format line breaks:

- **Terminals and code editors** (Terminal, iTerm2, Warp, Ghostty, Cursor, VS Code, Xcode) receive a single line so a stray newline never runs a command. Text in backticks, file paths, and code identifiers is left untouched.
- **Writing apps** (Mail, Notes, Slack, browsers, word processors) start a new paragraph when you pause for about 1.5 seconds after a sentence or say "New paragraph."
- **Apps Ramble does not know** receive a single line too.

Spoken commands:

| Say | What happens | Where it works |
|---|---|---|
| "new line", "новая строка", or "с новой строки" at the end of a take | Ends the text with a line break | Any app |
| "New paragraph." or "Новый абзац." | Starts a new paragraph | Writing apps |
| "bullet point", "new bullet", "новый пункт", or "буллет" | Formats spoken items as a bulleted list | Writing apps |
| "Send it.", "Press enter.", "Отправь.", or "Энтер." as the last sentence | Presses Return after pasting | Terminals, and the apps you turn on in Settings, Integrations |
| "Scratch that", "отмени последнее", "удали последнее", "сотри последнее", or "забудь это" | Removes the sentence or phrase just before it | Any app (English and Russian) |

You can also just correct yourself. "Let's meet Tuesday, no, Wednesday" becomes "Let's meet Wednesday". It works for one day, month or number at a time, in English and Russian. If you correct a whole range such as "from 3 to 5", or it is not clear what you changed, Ramble keeps every word.

Clean Verbatim also formats spoken email addresses and URLs (such as `john dot smith at example dot com`) without touching ordinary uses of "at" or code tokens.

## Meeting, screen, and file transcription

- **Meeting recorder (⌃⌘R).** Records your microphone and Mac audio locally, labeling You and Others. Identify speakers splits the others into separate speakers, offline, with the 14 MB speaker model that comes with the speech model. You can name them and save local Voiceprints. On macOS 26 with Apple Intelligence enabled, Summarize generates an overview, decisions, action items, and open questions on device. When a call starts, a floating Record button offers to record it, without joining calls or reading your calendar; it never records by itself and can be turned off in Settings. When the call ends, or after two quiet minutes, a long recording asks "Still recording?"; with no answer for five more minutes it stops, keeps everything up to the last sound, and offers Continue.
- **Screen recording (⌃⇧⌘R).** Records your screen with optional microphone, system audio, and a movable camera bubble into a local MP4 next to the transcript.
- **File import.** Drop M4A, MP3, WAV, AIFF, FLAC, CAF, AMR, Ogg, Opus, MP4, or MOV files onto the History window to transcribe locally while keeping dictation responsive.

## Command-line tool (`openramble`)

Install the CLI link at `~/.local/bin/openramble` from Settings, Integrations, Install command-line tool:

```bash
openramble interview.m4a > transcript.txt
openramble interview.m4a --diarize --format txt > speakers.txt
openramble interview.m4a --format srt > subtitles.srt
openramble *.m4a --format json --output-dir transcripts
openramble lecture.m4a --hebrew > lecture.txt
openramble meetings list --json --completed-only
openramble meetings get latest
openramble meetings page latest --notes notes.md
openramble dictionary add "WaiWai" --spoken "вай вай"
openramble --check-model
```

The CLI uses the installed model offline, never overwrites files with `--output-dir`, and pauses while you dictate in the app. Run `openramble --help` for every option.

The universal AI workspace plugin in [`plugins/openramble`](../plugins/openramble/README.md) teaches Antigravity, Claude Code and Codex to learn your names for the dictionary, to search your recordings, and to make a page from a recording. It puts a page online only when you ask for a link.

## Languages

OpenRamble Voice, the speech model, detects 25 European languages automatically with no language switch: Bulgarian, Croatian, Czech, Danish, Dutch, English, Estonian, Finnish, French, German, Greek, Hungarian, Italian, Latvian, Lithuanian, Maltese, Polish, Portuguese, Romanian, Russian, Slovak, Slovenian, Spanish, Swedish, and Ukrainian.

An optional standalone Hebrew model ([`vladkens/parakeet-tdt-0.6b-v3-he-gguf`](https://huggingface.co/vladkens/parakeet-tdt-0.6b-v3-he-gguf), trained by Yakov Kolani on [ivrit.ai](https://www.ivrit.ai), CC BY 4.0) is available in Settings on Mac. Switching your macOS keyboard to Hebrew automatically switches dictation to the Hebrew model, and `openramble file.m4a --hebrew` selects it from the CLI.

Every app uses Voice 5.1. If a Windows or Linux computer still has 5.2, which came with 0.58.0, choose **Download update** under **Speech model** in Settings. Your current model remains usable until the new download is verified. Voice 5.2 can pick up more background words during pauses.

## Use OpenRamble Voice in `ore` and other tools

To download Voice 5.1, the model the apps use, directly from Hugging Face:

```bash
hf download mikwiseman/openramble-voice-v5-gguf openramble-voice-v5-Q8_0.gguf
```

Mac, Windows and Linux use `openramble-voice-v5-Q8_0.gguf` (894 MB). iPhone and Android use `openramble-voice-v5-Q4_plus_heads.gguf` (489 MB). The same page holds the later experiment, Voice 5.2 (`openramble-voice-v5.2-Q8_0.gguf`, 1166 MB, and `openramble-voice-v5.2-Q4_plus_top8.gguf`, 736 MB). Both include speaker-conditioning weights, which OpenRamble's [`ore`](../engine/README.md) engine reads. For tools that require standard Parakeet GGUF weights without speaker-conditioning tensors (such as [Handy](https://github.com/cjpais/Handy) or [`transcribe.cpp`](https://github.com/handy-computer/transcribe.cpp)), OpenRamble Voice v4 remains available at [`mikwiseman/openramble-voice-v4-gguf`](https://huggingface.co/mikwiseman/openramble-voice-v4-gguf) (`openramble-voice-v4-Q4_K_M.gguf`, 486 MB).

## Build from source

Requirements: Xcode (Swift 6 toolchain), rustup (pinned Rust in `rust-toolchain.toml`), and CMake. XcodeGen is fetched at a pinned SHA-256 automatically.

```bash
git clone https://github.com/mikwiseman/openramble.git
cd openramble

./scripts/check.sh --fast
./scripts/build-ffi.sh
"$(./scripts/pinned-xcodegen.sh)" generate --spec apps/macos/project.yml
xcodebuild -project apps/macos/OpenRamble.xcodeproj -scheme OpenRamble \
  -destination 'generic/platform=macOS' CODE_SIGNING_ALLOWED=NO build
```

For iPhone (Xcode 26+, iOS 26+):

```bash
"$(./scripts/pinned-xcodegen.sh)" generate --spec apps/ios/project.yml
xcodebuild -project apps/ios/OpenRambleiOS.xcodeproj -scheme OpenRamble \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' CODE_SIGNING_ALLOWED=NO test
```

Run `./scripts/check.sh` before committing. `./scripts/build-dmg.sh` builds a development DMG named `OpenRambleDev` (`is.waiwai.dictation.dev`) so your installed release permissions stay untouched.
