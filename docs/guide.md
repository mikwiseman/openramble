# Ramble guide

How to talk to Ramble, record, turn files into text, use it from the command line, and build it yourself.

[The key](#the-key) · [Voice commands](#voice-commands-and-terminal-behavior) · [Only me](#only-me) · [Recordings and files](#recordings-and-files) · [Command line](#command-line-tool-openramble) · [Apple Watch](#apple-watch) · [Browser](#in-the-browser) · [Languages](#languages) · [Speech models](#speech-models) · [Windows](#windows) · [Linux](#linux) · [Build from source](#build-from-source)

[How did dictation go?](https://github.com/mikwiseman/openramble/issues/new?template=dictation.yml) Tell us what worked or where Ramble lost you. Reports are public. Leave out recordings and private text.

## The key

Hold the key, talk, let go. The text appears where your cursor is, and your clipboard is put back.

| | Dictation key | Without holding |
|---|---|---|
| Mac | right ⌘ | press it twice, then once to stop |
| Windows, Linux with X11 | right Ctrl | press it twice, then once to stop |
| Linux with Wayland | [Ctrl+Super+Space](#linux), or the keys you choose | press them twice, then once to stop |
| iPhone, Android | the record button, or the Ramble keyboard in another app | tap, then tap again |

You can choose another key in Settings. Escape cancels dictation on Mac. **Turn sound down while I talk** (macOS 14.2+, Windows, Linux with `pactl`) lowers speaker audio while you speak, never in headphones or calls.

**Need time to think?** Press the Mac dictation key twice to go hands-free. Press it once more to finish. To finish automatically after a pause, open **Settings → Advanced → Finish when I stop talking**. Pick 2, 5, 10 or 30 seconds. If you previously had this on, it stays at 2 seconds.

Ramble measures microphone volume. After a loud enough sound, it counts seconds of quiet. A whisper can count as quiet, and background noise can restart the timer. Choose **Off** to finish by hand. The timer never runs while you hold the key to dictate.

While you talk, a small window shows moving lines, red while Ramble listens. To change its size, open **Size of the dictation window** in Settings. On the Mac it’s under **Advanced**.

On the Mac, **Small** is the default. **Tiny** is hardly larger than a word. Both show the moving lines. The first time you talk hands-free, you also see which key finishes. You see that hint again if you use a different key. Changing size alone doesn’t bring it back.

Choose **With details** or rest the pointer on the window to see more. While you hold the key, you see **Listening**. After ten seconds the time takes its place. Hands-free, you see the finishing key each time and the time appears beside it after ten seconds. Pointing also shows the switches for **Only me** and **Read my lips** when they’re ready to use.

On Windows and Linux you start with **Normal**. While you hold the key, the time replaces the word at ten seconds. **Small** shows which key to press when you talk without holding it. **Tiny** is the lines alone. On all three platforms even a tiny window grows for a message that needs your attention.

**No right Ctrl on your keyboard?** On Windows or Linux (X11), click **right Ctrl** in the sentence on Home. Choose **left Ctrl**, **right Shift** or **right Alt**. Home shows it.

On Windows and Linux you can also choose the microphone, in Settings or in the menu of the tray icon. If it is not plugged in, the system's own microphone hears until it is back.

Inside Windows App or Microsoft Remote Desktop on the Mac, a paste from another app arrives as a bare "v", so Ramble types the text there letter by letter. Set that app's Keyboard Mode to Unicode, so that it carries every language.

More shortcuts on the Mac, all of which you can change:

| Shortcut | What it does |
|---|---|
| ⌃⌘V | Pastes the last dictation again |
| ⌃⌘R | Starts an audio recording or stops the current recording. The first time, Ramble may wait for you to choose Continue. |
| ⌃⇧⌘R | Opens screen recording choices. Press Return to start. If a recording is running or paused, the shortcut stops it. |
| ⌃⌘E | Changes selected text by voice, with Apple Intelligence on macOS 26 |
| ⌃⌘M | Bookmarks this moment in a recording: the one that runs, or the one you are listening to |

In Ramble's window:

| Key | What it does |
|---|---|
| ⌘N | Starts a voice note, like the Record button |
| ⌘F | Searches everything you have said, and the settings and the dictionary |
| ⌘O | Opens an audio or video file to transcribe |
| ⌘C | Copies what is chosen, one item or several |
| Space | Plays and pauses it |
| Return | Renames a recording |
| Delete | Deletes what is chosen. For ten seconds Undo or ⌘Z brings a dictation back; a recording is in the Trash |

In the window on Windows and Linux:

| Key | What it does |
|---|---|
| Ctrl+N | Starts a recording, like the Record button |
| Ctrl+F | Searches everything you have said, and the settings and the dictionary |
| Ctrl+C | Copies the dictations that are chosen. Ctrl or Shift with a click chooses several |
| Space | Plays and pauses it |
| F2 | Gives a recording a name. A double click on it does the same |
| Delete | Deletes what is chosen. For ten seconds Undo or Ctrl+Z brings it back, then it is gone for good |

On an iPad or an Android tablet with a keyboard: ⌘ or Ctrl with N starts a recording and with F searches. On a dictation's page, ⌘ or Ctrl with C copies the text and Space plays the sound.

## Voice commands and terminal behavior

Ramble looks at the app you are in and decides how to lay out the text:

- **Terminals and code editors** (Terminal, iTerm2, Warp, Ghostty, Cursor, VS Code, Xcode) get one line, so that a line break never runs a command. File paths, code names and text in backticks stay as they are.
- **Writing apps** (Mail, Notes, Slack, browsers) get a new paragraph when you pause for about 1.5 seconds after a sentence.
- **Apps Ramble does not know** get one line too.

Every dictation starts with a capital letter, in every app. Fillers and repeats are removed. Nothing is reworded. Clean-up and the commands work in English and Russian.

| Say | What happens | Where |
|---|---|---|
| "scratch that", "отмени последнее", "удали последнее", "сотри последнее" or "забудь это" | Takes back the sentence or phrase before it | Any app |
| "new line", "новая строка" or "с новой строки" at the end | Ends the text with a line break | Any app |
| "New paragraph." or "Новый абзац." | Starts a new paragraph | Writing apps |
| "bullet point", "new bullet", "новый пункт" or "буллет" | Makes a list | Writing apps |
| "Send it.", "Press enter.", "Отправь." or "Энтер." as the last sentence | Presses Return after the text | On Mac, choose destinations in Settings → Advanced → Say “send it” to press Return. Terminals start on. You can turn them off and keep individual apps on. |

**Want to write the words “Send it”?** On Mac, if you say “Quote this. Send it.”, Ramble types both sentences and leaves the draft open. If you mean to send, use “It’s ready. Send it.” in an app where sending is on. If you never want Ramble to press Return in a chat app, leave that app off in Settings.

**Want an AI to know what you whispered?** On Mac, choose Claude, ChatGPT, Cursor, Antigravity or Windsurf in Settings → Advanced → Mark whispers in AI apps. It is off until you choose one. Then say “Write a caption” aloud, whisper “my toes are still numb”, and Ramble adds a line under your text:

```
Write a caption. My toes are still numb.
↳ whispered: "My toes are still numb"
```

- In Cursor, Antigravity, Windsurf and the ChatGPT app with Codex, the note follows your text on the same line, because a line break could run a command there.
- If you whisper several whole dictations in a row, only the first one gets the note.
- With a note, Ramble leaves the draft open, even if you said “Send it”.
- The note goes only into that app. Your list of dictations and **Copy** have just your words.
- Where Ramble isn't sure which words you whispered, it adds nothing.

You can also just correct yourself. "Let's meet Tuesday, no, Wednesday" becomes "Let's meet Wednesday". It works for one day, month or number at a time. If you correct a whole range such as "from 3 to 5", or it is not clear what you changed, Ramble keeps every word.

Spoken addresses are written as addresses: "john dot smith at example dot com" becomes john.smith@example.com. Ordinary uses of "at" stay.

## Only me

Turn on **Only me** when others talk around you: Ramble then leaves out most of what they say. On the Mac, turn off **Only me** to include other speakers. You’ll find the switch on Home and in the menu bar. Once it’s ready to use, it also appears when you point at the small window while you speak. You can also hold the key and say "Ramble, only me" or "Ramble, everyone". The same places have **Read my lips**, and there you say "Ramble, read my lips" or "Ramble, lips off". **Only me** isn’t perfect. It can miss some of your words or let in someone else’s, especially while you pause. Someone else's whisper is the hardest to tell apart. Where Ramble isn't sure of a whisper, it asks nothing and decides by itself. If it was probably you, it pastes the words and shows **Undo** for a few seconds. In a terminal there's no **Undo**. If it was probably somebody else, it pastes nothing, and you find the words in the list of your dictations. The saved sound can still have other voices in it.

Until December 2026 this was called Voice Lock.

### Add your voice on a Mac

1. Open **Settings** and turn on **Only me**. If Ramble asks for a small download, say yes.
2. Choose **Start** and read the lines in your usual voice, in a quiet place, until Ramble says that it knows your voice. You can repeat a line. After that **Only me** is on.
3. Your whisper is optional. Choose **Add my whisper**, then choose **Start** and whisper close to the microphone until Ramble stops listening. Choose **Done** (or **Later**) to skip it and come back to **My voice** in Settings later. With it, Ramble leaves out your own whispers less often. **Remove whisper** takes it back.

What Ramble learns about your voice stays on this Mac. Opening **My voice** takes nothing from your earlier dictations. To delete your voice, open the three dots beside **My voice** in Settings and choose **Delete my voice…**.

On Macs that can tell voices apart, choose **Help → What’s New in Ramble → Only me** for the café test. Choose **More** if needed. The test is unavailable when the app is in Hebrew. To try it here, Ramble needs your voice lesson, both the speech and voice models, and microphone access. After a lesson, Ramble can also play what you read mixed with café noise and another voice. That comparison stays in memory until you leave the page. **A reading game** is a separate option once Ramble knows your voice.

### If nothing appears on your Mac

If **Only me** hears only someone else in a clear recording, Ramble may show **Your voice wasn’t heard**. It keeps the sound in the dictation list without the words. If it was you, open the dictation and choose **Transcribe anyway**. This writes down everyone on that recording and leaves **Only me** on for your next dictation.

If Ramble can’t check your voice because a download is missing, the dictation waits. Look at **My voice** in Settings before trying again. With history on, look in the dictation list. With **Keep my dictations → Never**, audio without text can stay until you quit. Unfinished dictations, including failed voice checks, may appear under **Recovered Recordings** in the menu after a restart. Open it to review or delete the files in Finder. See [how long audio stays](privacy.md#on-the-mac).

On Windows and Linux, use **Only me** in the menu or **Who Ramble listens to** in Settings, and read the lines in a quiet place. The café test then shows what Ramble writes when it knows your voice, and when it doesn’t. If **Only me** leaves a dictation blank, open it and choose **Transcribe anyway** to write down everyone on that recording.

[How well it works, with numbers](../research/crowded-rooms-2026-12/results/voice-v5.1.md)

## Recordings and files

- **Voice notes on the Mac.** Click **Record** at the bottom of the window to start a note with your microphone. Click Stop to finish. To include sound from a call, right-click **Record** and choose **With this Mac’s sound** if available.
- **Who appears in a voice note?** Once Ramble knows your voice, the Mac uses the setting you chose when you spoke. If you turn **Only me** on or off in the middle of a phrase, Ramble checks the whole phrase against your voice. This affects the transcript. Other voices can still be heard in the audio.
- **Missing words in a voice note?** If the transcript is incomplete and the original audio is available, turn off **Only me** and choose **Transcribe again**. This reads the entire recording and may include other speakers. Switch back to **Only me** when you’re done.
- **Meetings on the Mac (⌃⌘R).** To include the other side of a call, allow Ramble to record what your Mac plays. Without that access, the recording can have only your microphone. With both sources, Ramble labels You and Others. **Show who said what** separates the others, and you can name them. On macOS 26 with Apple Intelligence, **Make a summary** writes an overview, decisions, tasks and open questions on the Mac. The other side of a call needs macOS 14.2 or later.
- **Meetings on Windows and Linux.** Choose **Record me and this computer’s sound** in the tray menu, or open the arrow beside **Record** and choose **With this computer’s sound**. Ramble records your microphone and what the computer plays, and labels You and Them. **Record** alone records only your microphone. While it runs you can pause it and bookmark a moment.
- **When a call starts,** the Mac app shows a Record button. It does not join calls, does not read your calendar and never records by itself. You can turn this off in Settings, Recordings. When the call ends, or after two quiet minutes, a long recording asks "Still recording?". With no answer for five more minutes it stops, keeps everything up to the last sound, and offers **Continue**.
- **Screen (⌃⇧⌘R, Mac).** Click the screen icon beside **Record** or choose **Record the screen…** from the menu bar icon. Choose a display and press Return to start. Ramble saves an MP4 on the Mac, with your microphone, the Mac’s sound and a camera bubble if you want them. To show an AI app a problem, talk while you point, then choose Share, **For an AI app**, and paste. The text includes pictures of what the screen showed while you spoke. `openramble meetings get latest` gives an agent the same.
- **Video quality (Mac).** Open **Settings → Recordings → Video quality**. **Small file** is the default. For ordinary work on a 1080p screen, allow about 175 MB per hour for the MP4. Choose **Sharp** for smoother scrolling (about 380 MB per hour) or **Best** for a large camera bubble or a playing film (about 850 MB per hour, and two to three times as much while a film plays). These [estimates](../research/screen-video-size-2027-01/README.md) vary with the screen and how much moves. A change applies to the next recording. The separate sound used for transcription stays the same.
- **Files.** On the Mac, drop audio or video onto Ramble's window: M4A, MP3, WAV, AIFF, FLAC, CAF, AMR, Ogg, Opus, MP4 or MOV. On iPhone and Android, open a file in Ramble or share it from another app.
- **Save as a web page** (new in 0.66, on Mac, Windows and Linux; on the Mac choose Share, "Web page with words and sound"). Turns a recording into one HTML file in Downloads, with the words and the sound. It opens in any browser and loads nothing from the internet. Ramble does not send it anywhere. Whoever gets the file has the whole recording.

  An hour takes 14 to 19 MB. Most mail stops at 20 to 25 MB, and an attachment grows by about a third on its way. So send a page of more than 45 minutes with a messenger or a shared folder. `openramble meetings page latest --without-sound` on the Mac makes a page with the words only.

## History and your numbers

- **The line of a dictation** (new in 0.67). A dictation shows how it was said: a tall stroke where you were loud, a short one where you paused. On the Mac the line stands on the page of the dictation, elsewhere also beside each dictation in the list. Open a dictation and press on its line to play from there. A dictation without its sound has no line.
- **Your numbers.** On Windows and Linux they stand on Home. On the Mac, one line under the two cards on Home says how much you have said. A click on it opens the days, the hours and your speed. On a phone the word count beside the title of History opens them.
- **Your year as a picture** (new in 0.67). At the end of your numbers, on the Mac behind their three dots: one reed for every day, a line for every month, and a red sun on your best day. It says how much you said and in which months, and nothing of what you said. On a phone, Share gives it away. On the Mac, **Save picture** opens a Save dialog; on Windows and Linux it puts the picture into Downloads.

## Command-line tool (`openramble`)

On the Mac, open **Settings → Advanced** and choose **Install** beside **Terminal command**. It appears as `~/.local/bin/openramble`.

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

### On Linux

Linux has a tool of its own with the same name, for computers without a screen too. You [build it from source](#command-line-and-server-for-linux). It needs `ffmpeg` and reads the usual sound and video files: M4A, MP3, WAV, FLAC, Ogg, Opus, MP4, MOV, MKV, WebM and a few more.

```bash
openramble interview.m4a > interview.txt
openramble *.m4a --output-dir transcripts
openramble talk.mp4 --format srt > talk.srt
arecord -f S16_LE -r 16000 -d 60 | openramble - > note.txt
```

- The words of one file go to standard output, with the time in front of each part. Several files need `--output-dir`, so that each keeps its own words.
- `-` reads the sound from standard input. After `--`, a name may start with a dash.
- A file that is there already is never overwritten. A file that cannot be read does not stop the others.
- `--vocabulary FILE` favours the names in a text file, one per line.
- It writes every word as it was said. Clean-up and your dictionary belong to the apps.

`openramble --help` lists the rest. The same tool can answer other programs over HTTP: [the server](server.md).

## Apple Watch

New in iPhone version 1.11. Tap, talk, tap again. The watch records, your iPhone writes, and the words appear on both. If the iPhone is away, the recording waits on the watch until the iPhone has saved it. The iPhone needs the speech model, the watch needs none.

## In the browser

Ramble also runs inside a browser tab, at [ramble.is/talk](https://ramble.is/talk). You can also [build it yourself](#browser). Hold Space or the red button and talk, or choose an audio file.

- The speech model (489 MB) is downloaded once and kept in this browser.
- The text stays on the page until you press Clear. The sound is not stored.
- Safari deletes what a site has kept after seven days in which you used Safari and did not open the page. Then the model has to be downloaded again and the text is gone, so copy what you want to keep.
- A private window may not be able to keep the model. The page then says so, holds the model as long as the tab is open, and downloads it again on the next visit.
- On a phone, use the app.

[What it keeps and where](privacy.md#in-the-browser)

## Languages

Ramble hears 25 European languages and tells them apart by itself: Bulgarian, Croatian, Czech, Danish, Dutch, English, Estonian, Finnish, French, German, Greek, Hungarian, Italian, Latvian, Lithuanian, Maltese, Polish, Portuguese, Romanian, Russian, Slovak, Slovenian, Spanish, Swedish and Ukrainian. You can change between English and Spanish, French, German or Russian in one dictation ([our tests](benchmarks.md#you-switch-between-two-languages)). With other languages, speak one per dictation.

A word or two say little about their language, so the app also looks at which languages your computer or phone is in, and on the Mac and the iPhone at which keyboards you have. With an English and a Russian keyboard, "девять" is written in Russian letters and not as "Devite". Ramble reads only the names of the languages, never what you type.

**Hebrew** has a speech model of its own (741 MB). On the Mac, download it in Settings, under Advanced; when your keyboard is set to Hebrew, Ramble listens in Hebrew. On Windows and Linux, put the Hebrew model in the models folder by hand, then choose **Always** under **Hebrew dictation** in Settings. For **Auto**, add the language detector to the same folder too. It is [`parakeet-tdt-0.6b-v3-he-gguf`](https://huggingface.co/vladkens/parakeet-tdt-0.6b-v3-he-gguf), trained by Yakov Kolani on [ivrit.ai](https://www.ivrit.ai), CC BY 4.0.

The app itself is in 26 languages: the 25 above and Hebrew.

## Speech models

Every app uses OpenRamble Voice 5.1. The files are in [`mikwiseman/openramble-voice-v5-gguf`](https://huggingface.co/mikwiseman/openramble-voice-v5-gguf):

| File | Size | Used by |
|---|---:|---|
| `openramble-voice-v5-Q8_0.gguf` | 894 MB | Mac, Windows, Linux |
| `openramble-voice-v5-Q4_plus_heads.gguf` | 489 MB | browser, and older versions on iPhone and Android |
| `openramble-voice-v5-Q4_careful.gguf` | 489 MB | iPhone from 1.15.0, Android from 1.14.0 |

Voice 5.2 is there too. It makes fewer errors with two voices at once and writes more of the crowd in pauses: 28 words a minute vs 3 on that engine (4 in 0.76) in English with **Only me**. So 5.1 is the one the apps use. [The comparison](../research/crowded-rooms-2026-12/results/voice-v5.2.md) If a Windows or Linux computer still has 5.2, which came with 0.58.0, choose **Download update** under **Speech model** in Settings.

On the Mac the model stays in memory for an hour after the last dictation, so that the next one starts at once.

To use the model in your own program, download it and open it with our engine, [`ore`](../engine/README.md):

```bash
hf download mikwiseman/openramble-voice-v5-gguf openramble-voice-v5-Q8_0.gguf
```

Voice 5 has extra weights for a known voice, which only `ore` reads. Programs built on [`transcribe.cpp`](https://github.com/handy-computer/transcribe.cpp) or expecting an ordinary Parakeet GGUF file can use [Voice 4](https://huggingface.co/mikwiseman/openramble-voice-v4-gguf) (`openramble-voice-v4-Q4_K_M.gguf`, 486 MB).

## Windows

The installer is not signed yet, so Windows warns when you start it the first time. Choose "More info", then "Run anyway". Ramble waits in the tray. Closing its window does not quit it. The menu of its icon records, chooses the microphone, turns on **Only me**, copies the last dictation, and opens the window.

## Linux

The dictation key works in both kinds of session, on Wayland since version 0.80.0.

- The packages are built on Ubuntu 22.04 and need a system at least as new.
- On **Wayland**, as in Ubuntu 26.04, press **Allow** on Ramble's first page. Your desktop then asks two things. The first is which keys you hold: it proposes Ctrl+Super+Space, and the pencil beside them takes others. The second is called "Remote Desktop" and lets Ramble paste your words: turn on **Allow Remote Interaction**, then press **Share**. Nobody gets into your computer that way. After each dictation GNOME shows its orange sign for screen sharing for five seconds, because Ramble borrows a keyboard from it to paste. Ramble gets no picture of your screen.
- That needs a desktop that can lend an app keys, such as GNOME 48 or newer. KDE Plasma can too, but nobody has tried Ramble there yet. Ramble says so when yours cannot: sign in to an X11 session then, or press Record in Ramble's window and copy the words.
- If you do not let Ramble paste, it copies the words and you press Ctrl+V.
- On Wayland the words go where the cursor is when they are ready, so stay in that window until they are there. The terminals kitty, Alacritty and foot do not take them, because they do not tell Ramble that they are terminals: copy the words from Ramble's window there.
- With a Russian or another layout without Latin letters, GNOME's terminals (Console and Ptyxis) paste nothing there, also when you press Ctrl+Shift+V yourself. The words wait in Ramble's History.
- On Wayland, pressing another key while you hold the dictation keys ends the dictation: GNOME no longer says then whether you still hold them, and the microphone must not stay open. What you said until then is written.
- In an **X11** session the key works at once: hold the right Ctrl.
- Some clipboard managers, such as Clipman in Xfce, can keep dictated text although Ramble marks it as private.

## Try new things early

New features for the Mac can reach you before they are proven. On a Mac with Apple silicon, go to **Settings → Advanced** and turn on **Try new things early**. It starts off in a normal version. If you install an early version by hand and haven’t chosen yet, it turns on automatically. A choice you’ve already made stays in place.

- Early versions then come as updates, and each one waits for your click. They need a Mac with Apple silicon.
- Some features start automatically. If a feature has its own switch below **Try new things early**, you can choose separately.
- **Tell us what works and what doesn’t** stands under the switch. It opens a form on GitHub, which is public, or a letter in your mail app. You write it and send it yourself. Ramble sends nothing.
- Turn it off to stop trying features exclusive to early versions. Features available to everyone keep their own settings. The next normal update replaces the early version.

If your Ramble doesn't have the switch yet, get your first early version [here](https://mikwiseman.github.io/openramble/early/).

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

`./scripts/build-dmg.sh` builds an app called `OpenRambleDev` with an identifier of its own (`is.waiwai.dictation.dev`), so the permissions of your installed Ramble stay as they are. By default it omits the inactive on-device adaptation helper (`ramble-lessons`); pass `LESSON_HELPER=1 ./scripts/build-dmg.sh` to include it (needs Xcode 26.4 and `xcodebuild -downloadComponent MetalToolchain`). You can still add your voice without it. To include it in an Xcode Debug build, run `./scripts/build-lesson-helper.sh` once first.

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

Needs [Emscripten](https://emscripten.org/docs/getting_started/downloads.html) and Node.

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
