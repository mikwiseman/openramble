# Privacy and offline guarantees

Your voice and text never leave your device. OpenRamble turns speech into text locally without the network, so dictation works offline once the model is installed. OpenRamble has no account, no analytics, no telemetry, no crash reporting service, and no cloud sync, and it never writes dictated text, words, or keystrokes to its logs.

If you add another device of yours, your dictionary and your numbers are kept the same on both, over your own network and never over the internet. [What the two devices say to each other](sync.md).

"Learn from your edits" is off by default. When you turn it on, OpenRamble reads the text field it pasted into 8 seconds and 25 seconds after the paste, so it can learn a word you corrected. It reads no other field.

## When OpenRamble uses the network

The Mac app connects to the internet only to download a speech model and to check for and download updates.

| Action | When | Goes to | What the service can see |
|---|---|---|---|
| Download the speech model | When you start a download | Hugging Face, with GitHub Releases as a fallback | Your IP address and the download request |
| Download the optional speaker model (14 MB) | When you start that download | Hugging Face | Your IP address and the download request |
| Download the optional Hebrew model | When you start that download | Hugging Face | Your IP address and the download request |
| Check for updates | About once a day, unless turned off in Settings | GitHub Pages | Your IP address and the app version |
| Download an update | Only after you click | GitHub Releases | Your IP address and the download request |

The update check sends no report about your Mac, its system version, or its language. OpenRamble downloads pinned model commits and checks every file against its SHA-256 checksum before installing.

- **Windows and Linux:** Connects to the internet only to download the speech model when you start the download.
- **iPhone:** Connects only to download the speech model (Hugging Face first, GitHub Releases fallback) and the optional 14 MB speaker model (Hugging Face) when you tap Download, verifying every SHA-256 checksum before installing. The Dictation Keyboard makes no connection at all. It hears through a web view, the only microphone iOS gives a keyboard, and that view shows one page built into the keyboard, which can load nothing.
- **Android:** Connects only to download the speech model (Hugging Face first, GitHub Releases fallback) when you tap Download, verifying every byte against its SHA-256 checksum before installing.
- **In the browser:** The page connects only to download the speech model from Hugging Face when you press Download, and checks it against its SHA-256 checksum. Recognition runs inside the tab, and the page's own policy tells your browser to refuse every other address.
- **Linux transcription server (`apps/cli`):** Accepts connections from your own applications on one local port and opens no outbound connections. See [docs/server.md](server.md).

On every platform with a screen, Ramble also talks to the devices you added yourself: after you choose Add a device, on your local network only, encrypted, and on a phone only while the app is on the screen. Without an added device nothing is opened or announced. The devices are kept in `devices.json` beside the app's other data, with the keys that let them recognize each other, the shared dictionary and each device's daily numbers. The file is readable only by you, and phones and the Mac leave it out of backups. Choosing Forget removes a device's key.

## Verify the network limits yourself

On every pull request and every push to main, CI runs [`scripts/check-network-surface.sh`](../scripts/check-network-surface.sh). The check fails the build if app code uses a network API outside the model download code, the update code, the connection to your own devices, and one file that opens local recordings for playback. The connection to your own devices is one file on each platform, and the check fails if that file stops asking whether an address is local. The iPhone keyboard's web view lives in one file, and the check fails if that file opens anything but its built-in page or if the page allows any load. In the browser version one file asks for the model, and the check fails if any other file asks another server for anything or if the page's policy allows it.

With a model installed, you can verify offline execution locally:

```bash
./scripts/test-zero-network.sh
./scripts/test-zero-network-trace.sh
```

## What OpenRamble stores locally

On macOS, OpenRamble stores audio and transcripts only on your Mac in `~/Library/Application Support/OpenRamble`:

- **Dictation history.** Keeps your dictations with their audio so you can replay, copy, or delete them. By default it keeps every one (Keep dictations: Forever); you can choose 30 days, 7 days, 24 hours or Never, or keep only the last 5, 10, 20 or 50. Starred dictations stay until you delete them. When Voice Lock hears another voice, none of its words are shown or kept, but the sound of the dictation stays in History like any other, in case the lock missed yours. Recognizing it again still leaves the other voice out. With Never, such a dictation is deleted at once.
- **Recordings.** Keeps each meeting, screen recording, or imported file copy with its audio and transcript until you delete it (deleting moves it to Trash). Audio compresses to about 43 MB per hour once transcribed. **Make a page** writes one more file, only when you ask for it: the words, the names, the summary if there is one, and the sound, in your Downloads folder. The page loads nothing from the internet and tells nobody that it was opened. Ramble does not send it; whoever you give the file to has all of that recording.
- **Voiceprints, Voice Lock, and Spotlight.** Local Voiceprints (`voiceprints.json`) are created only when you choose "Remember this voice locally", and the optional Voice Lock profile (`voice-lock-profile.json`, ~1 KB vector) is learned only when Voice Lock is turned on; both stay on this Mac, are excluded from backups, and can be deleted in one click. Optional local Spotlight indexing is off by default and clears immediately when turned off.
- **Error reports.** Choosing Settings, About, Save Error Report writes a local ZIP with technical events, timings, error codes, and scrubbed crash reports. It never contains audio, transcripts, or clipboard contents, and OpenRamble never uploads it. See [docs/diagnostics.md](diagnostics.md).
- **Local numbers and recovery.**
  - **Your numbers (local stats)** stores only numeric counters and calendar dates (`YYYY-MM-DD`), never a single spoken word. Only the devices you add yourself are told the counts.
  - **Crash recovery drafts** keep local checkpoints of in-progress or Esc-canceled takes until cleared or recovered, until your History setting says that a take of that age goes, or until you choose Delete all in History.
  - **Beside a take** History keeps when each word was said, and any moments you flagged with their labels. Deleting the take deletes them too. A recording made in 0.64 may also hold the notes you typed beside it; they stay with it until you delete it.
  - **Zero-config repo context** reads repository filenames and documentation into ephemeral RAM for the active take only and never writes paths or symbols to disk or logs.
  - **Local MCP server (`plugins/openramble`)** runs strictly over local `stdio` pipes with zero sockets and zero cloud tokens.

On Windows and Linux, dictation history, local dual-track meeting recordings (`Recordings/<UUID>/` containing stereo 16 kHz `audio.wav`, `meta.json`, `transcript.json`, and `peaks.bin` in the exact macOS format, kept until you delete them), dictionary entries, models, and the optional Voice Lock profile (`voice-lock-profile.json`, a ~1 KB 256-float vector learned only when Voice Lock is turned on in Settings) stay strictly in local application data on your computer (`%LOCALAPPDATA%\OpenRamble` on Windows, `~/.local/share/openramble` on Linux). Meeting capture, echo cancellation, and transcription run 100% offline with zero cloud upload and no added network surface, and Voice Lock can be wiped in one click in Settings.

On iPhone, takes, word timings, dictionary entries, models, and the optional main-app Voice Lock profile (`voice-lock-profile.json`, ~1 KB vector, removable in one tap) stay on the device, excluded from iCloud Backup. Only the dictionary and the counts go to the devices you add yourself. The optional Dictation Keyboard writes what you say in the app you are typing in, with the same speech model, which it reads from a local App Group container it shares with the main app. A take spoken into the keyboard waits in that container, with its recording and its words, until you next open OpenRamble, which moves it into your takes. The keyboard stays lean without CoreML speaker models and makes no network connection, and Handoff runs over local Bluetooth and peer-to-peer Wi-Fi.

On Apple Watch, a recording stays on the watch until your iPhone has saved it, and then the watch deletes its copy. It is left out of backups. It travels over Apple's own connection between your watch and your iPhone, and the words come back the same way. The watch shows the words of the last dictation while the app is open and keeps no text. The watch app has no speech model and makes no network connection of its own.

On Android, takes, audio, dictionary entries, models, and the optional Voice Lock profile (`voice-lock-profile.json`, ~1 KB vector, removable in one tap in Settings) stay in private on-device storage with cloud backup disabled (`allowBackup="false"`), and copied text is marked `EXTRA_IS_SENSITIVE` on Android 13 and newer. With **Keep dictations** set to Never, a sound file you open or share into the app becomes a temporary file, deleted when you close its sheet, or at the next start if Android ended the app first. A recording you pause is listed at once, so it is still there to write down if Android ends the app.

In the browser version, the speech model and the text on the page are kept in that browser for that site. The text stays until you press Clear, or until you clear the site's data in the browser, which removes the model too. Sound is never stored: it is in the tab's memory until its words are on the page, and closing the tab before that asks you first. In a private window nothing is kept after you close it.
