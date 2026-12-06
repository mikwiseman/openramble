# Privacy and offline guarantees

Your voice and text never leave your device. OpenRamble turns speech into text locally without the network, so dictation works offline once the model is installed. OpenRamble has no account, no analytics, no telemetry, no crash reporting service, and no cloud sync, and it never writes dictated text, words, or keystrokes to its logs.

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

- **Windows and Linux:** Connects only to download the speech model when you start the download.
- **iPhone:** Connects only to download the speech model (Hugging Face first, GitHub Releases fallback) and the optional 14 MB speaker model (Hugging Face) when you tap Download, verifying every SHA-256 checksum before installing.
- **Android:** Connects only to download the speech model (Hugging Face first, GitHub Releases fallback) when you tap Download, verifying every byte against its SHA-256 checksum before installing.
- **Linux transcription server (`apps/cli`):** Accepts connections from your own applications on one local port and opens no outbound connections. See [docs/server.md](server.md).

## Verify the network limits yourself

On every pull request and every push to main, CI runs [`scripts/check-network-surface.sh`](../scripts/check-network-surface.sh). The check fails the build if app code uses a network API outside the model download code, the update code, and one file that opens local recordings for playback. In the iPhone and Android apps, the only allowed network file is the model download.

With a model installed, you can verify offline execution locally:

```bash
./scripts/test-zero-network.sh
./scripts/test-zero-network-trace.sh
```

## What OpenRamble stores locally

On macOS, OpenRamble stores audio and transcripts only on your Mac in `~/Library/Application Support/OpenRamble`:

- **Dictation history.** Keeps your last 5 dictations with their audio by default (configurable to 10, 20, or 50) so you can replay, copy, or delete them. Starred dictations stay until you delete them.
- **Recordings.** Keeps each meeting, screen recording, or imported file copy with its audio and transcript until you delete it (deleting moves it to Trash). Audio compresses to about 43 MB per hour once transcribed.
- **Voiceprints and Spotlight.** Local Voiceprints (`voiceprints.json`) are created only when you choose "Remember this voice locally" and are excluded from backups. Optional local Spotlight indexing is off by default and clears immediately when turned off.
- **Error reports.** Choosing Settings, About, Save Error Report writes a local ZIP with technical events, timings, error codes, and scrubbed crash reports. It never contains audio, transcripts, or clipboard contents, and OpenRamble never uploads it. See [docs/diagnostics.md](diagnostics.md).

On iPhone, takes, word timings, dictionary entries, and models stay strictly on the device, excluded from iCloud Backup. The optional Dictation Keyboard communicates with the main app only through a local App Group container with zero network code, and Handoff runs over local Bluetooth and peer-to-peer Wi-Fi.

On Android, takes, audio, dictionary entries, and models stay in private on-device storage with cloud backup disabled (`allowBackup="false"`), and copied text is marked `EXTRA_IS_SENSITIVE` on Android 13 and newer.
