# Privacy and offline guarantees

Ramble never sends your voice or your text to a server. It turns speech into text on your own device, so dictation works offline once the model is installed. Ramble has no account, no analytics, no telemetry, no crash reporting service, and no cloud sync, and it never writes dictated text, words, or keystrokes to its logs.

A few things pass between your own devices:

- If you add another device of yours, your dictionary, with its snippets, and your numbers are kept the same on both, over your own network and never over the internet. [What the two devices say to each other](sync.md).
- A recording made on Apple Watch goes to your iPhone, and its words come back.
- While a dictation is open on the iPhone, Apple's Handoff offers its text to your other devices nearby that use the same Apple Account. The Mac app takes it only when you click the Handoff icon. You can turn Handoff off in the iPhone's settings.

On the Mac, Ramble reads text in another app only in these cases, and never sends it anywhere:

- **Learn from your edits**, off by default, reads the text field Ramble pasted into 8 seconds and 25 seconds after the paste, to learn a word you corrected.
- **Use the text already in the field**, off by default, reads the field you dictate into when you start, to spell the names in it right. It is forgotten after the dictation.
- **Editing by voice** reads the text you selected when you press its shortcut.
- In a terminal or a code editor, Ramble asks which file or folder the front window shows, to spell the names of that project right. See "Zero-config repo context" below.

## When OpenRamble uses the network

The Mac app connects to the internet only to download a speech model and to check for and download updates.

| Action | When | Goes to | What the service can see |
|---|---|---|---|
| Download the speech model | When you start a download | Hugging Face, with GitHub Releases as a fallback | Your IP address and the download request |
| Download the speaker model (14 MB) | Together with the speech model | Hugging Face | Your IP address and the download request |
| Download the optional Hebrew model | When you start that download | Hugging Face | Your IP address and the download request |
| Check for updates | About once a day, unless turned off in Settings | GitHub Pages | Your IP address and the app version |
| Download an update | Only after you click | GitHub Releases | Your IP address and the download request |

The update check sends no report about your Mac, its system version, or its language. OpenRamble downloads pinned model commits and checks every file against its SHA-256 checksum before installing.

- **Windows and Linux:** Connects to the internet only when you start the download of the speech model (Hugging Face first, GitHub Releases fallback). A 7 MB speaker model (Hugging Face) comes with it. Every file is checked against its SHA-256 checksum before installing. Ramble does not look for updates there.
- **iPhone:** Connects to the internet only when you tap Download, for the speech model (Hugging Face first, GitHub Releases fallback) and the 14 MB speaker model for Voice Lock (Hugging Face), verifying every SHA-256 checksum before installing. The Dictation Keyboard makes no connection at all. It hears through a web view, the only microphone iOS gives a keyboard, and that view shows one page built into the keyboard, which can load nothing.
- **Android:** Connects to the internet only when you tap Download, for the speech model (Hugging Face first, GitHub Releases fallback) and a 7 MB speaker model (Hugging Face), verifying every byte against its SHA-256 checksum before installing.
- **In the browser (not published yet):** The page connects only to download the speech model from Hugging Face when you press Download, and checks it against its SHA-256 checksum. Recognition runs inside the tab, and the page's own policy tells your browser to refuse every other address.
- **Linux transcription server (`apps/cli`):** Accepts connections from your own applications on one local port and opens no outbound connections. See [docs/server.md](server.md).

On every platform with a screen, Ramble also talks to the devices you added yourself: after you choose Add a device, on your local network only, encrypted, and on a phone only while the app is on the screen. Without an added device nothing is opened or announced. The devices are kept in `devices.json` beside the app's other data, with the keys that let them recognize each other, the shared dictionary and each device's daily numbers. The file is readable only by you, and phones and the Mac leave it out of backups. Choosing Forget removes a device's key. From ten minutes later your other devices remove it too, when they next meet the one where you chose it.

## Verify the network limits yourself

On every pull request and every push to main, CI runs [`scripts/check-network-surface.sh`](../scripts/check-network-surface.sh). The check fails the build if app code uses a network API outside the model download code, the update code, the connection to your own devices, and the two files that open local recordings. Apple's connection between the watch and the iPhone is allowed in one file on each side. The connection to your own devices is one file on each platform, and the check fails if that file stops asking whether an address is local. The iPhone keyboard's web view lives in one file, and the check fails if that file opens anything but its built-in page or if the page allows any load. In the browser version one file asks for the model, and the check fails if any other file asks another server for anything or if the page's policy allows it.

With a model installed, you can verify offline execution locally:

```bash
./scripts/test-zero-network.sh
./scripts/test-zero-network-trace.sh
```

## What OpenRamble stores locally

On macOS, OpenRamble stores audio and transcripts only on your Mac in `~/Library/Application Support/OpenRamble`:

- **Dictation history.** Keeps your dictations with their audio so you can replay, copy, or delete them. By default it keeps every one (Keep dictations: Forever); you can choose 30 days, 7 days, 24 hours or Never. Pinned dictations stay until you delete them. When Voice Lock hears another voice, none of its words are shown or kept, but the sound of the dictation stays in History like any other, in case the lock missed yours. Recognizing it again still leaves the other voice out. With Never, such a dictation is deleted at once.
- **Recordings.** Keeps each meeting, screen recording, or imported file copy with its audio and transcript until you delete it (deleting moves it to Trash). Audio compresses to about 43 MB per hour once transcribed. **Make a page** writes one more file, only when you ask for it: the words, the names, the summary if there is one, and the sound, in your Downloads folder. The page loads nothing from the internet and tells nobody that it was opened. Ramble does not send it; whoever you give the file to has all of that recording.
- **Backups.** Your History and Recordings are in Time Machine like any other document of yours. Left out are the models, the sound of a dictation that is being written, sound saved after an error, your voice profiles, crash drafts, your numbers, and the keys of the devices you add.
- **Voiceprints, Voice Lock, and Spotlight.** Local Voiceprints (`voiceprints.json`) are created only when you choose "Remember this voice locally", and the optional Voice Lock profile (`voice-lock-profile.json`, about 1 KB) is made only when you teach Ramble your voice. You teach it once, for every microphone, and teaching again replaces it. Both files stay on this Mac and can be deleted in one click. Optional local Spotlight indexing is off by default and clears immediately when turned off.
- **Technical events and error reports.** Ramble keeps a journal of technical events, timings and error codes for up to 7 days and 5 MB. **Keep local diagnostics** in Settings, Privacy turns it off and clears it. **Save error report…** on the same page writes a local ZIP with that journal and scrubbed crash reports. Neither contains audio, transcripts, or clipboard contents, and Ramble never uploads them. See [docs/diagnostics.md](diagnostics.md).
- **Local numbers and recovery.**
  - **Your numbers (local stats)** stores only numeric counters and calendar dates (`YYYY-MM-DD`), never a single spoken word. Only the devices you add yourself are told the counts.
  - **Crash recovery drafts** keep local checkpoints of in-progress or Esc-canceled takes until cleared or recovered, until your History setting says that a take of that age goes, or until you choose Delete all in History.
  - **Beside a take** History keeps when each word was said, and any moments you flagged with their labels. Deleting the take deletes them too. A recording made in 0.64 may also hold the notes you typed beside it; they stay with it until you delete it.
  - **Zero-config repo context** works only in terminals and code editors. It reads the project's file names, its branch, `CLAUDE.md`, `AGENTS.md` and `.github/dictation.md` into memory for the active take only and never writes paths or symbols to disk or logs.
  - **Local MCP server (`plugins/openramble`)** runs strictly over local `stdio` pipes with zero sockets and zero cloud tokens.

On Windows and Linux, dictation history, local dual-track meeting recordings (`Recordings/<UUID>/` containing stereo 16 kHz `audio.wav`, `meta.json`, `transcript.json`, and `peaks.bin` in the exact macOS format, kept until you delete them), dictionary entries, models, and the optional Voice Lock profile (`voice-lock-profile.json`, about 1 KB, one voice for every microphone, made only when you teach Ramble your voice or turn Voice Lock on) stay strictly in local application data on your computer (`%LOCALAPPDATA%\OpenRamble` on Windows, `~/.local/share/openramble` on Linux). Meeting capture, echo cancellation, and transcription run 100% offline with zero cloud upload and no added network surface, and Voice Lock can be wiped in one click in Settings.

On iPhone, takes, word timings, dictionary entries, models, and the optional main-app Voice Lock profile (`voice-lock-profile.json`, about 1 KB, removable in one tap) stay on the device, excluded from iCloud Backup. Takes stay until you delete them, or for as long as **Keep dictations** says. For a dictation from Apple Watch that time begins when the iPhone first shows it, so that one from a day away is not gone before you have seen it; under **Never** it stays for one hour after that. Only the dictionary and the counts go to the devices you add yourself. The optional Dictation Keyboard writes what you say in the app you are typing in, with the same speech model, which it reads from a local App Group container it shares with the main app. A take spoken into the keyboard waits in that container, with its recording and its words, until you next open Ramble, which moves it into your takes. The container also holds a copy of your dictionary for the keyboard and, only if you turn on **Show recent dictations on the keyboard**, the text of your last six dictations. The keyboard has no speaker model and makes no network connection.

On Apple Watch, a recording stays on the watch until your iPhone has saved it, and then the watch deletes its copy. It is left out of backups. It travels over Apple's own connection between your watch and your iPhone, and the words come back the same way. The watch shows the words of the last dictation while the app is open and keeps no text. The watch app has no speech model and makes no network connection of its own.

On Android, takes, audio, dictionary entries, models, and the optional Voice Lock profile (`voice-lock-profile.json`, ~1 KB vector, removable in one tap in Settings) stay in private on-device storage with cloud backup disabled (`allowBackup="false"`), and copied text is marked `EXTRA_IS_SENSITIVE` on Android 13 and newer. With **Keep dictations** set to Never, a sound file you open or share into the app becomes a temporary file, deleted when you close its sheet, or at the next start if Android ended the app first. A recording you pause is listed at once, so it is still there to write down if Android ends the app.

In the browser version, the speech model and the text on the page are kept in that browser for that site. The text stays until you press Clear, or until you clear the site's data in the browser, which removes the model too. Safari clears it itself after a week of use without a visit. Sound is never stored: it is in the tab's memory until its words are on the page, and closing the tab before that asks you first. In a private window nothing is kept after you close it. Private windows of Safari and Firefox hold the model in the tab's memory, so it is downloaded again next time.
