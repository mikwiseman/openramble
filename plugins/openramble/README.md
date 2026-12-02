# OpenRamble AI Plugin

One universal plugin connecting **offline, zero-cloud OpenRamble** (Mac + iPhone + Desktop) with **Antigravity**, **Claude Code**, and **Codex**.

OpenRamble itself never adds cloud accounts, sync servers, or telemetry. Instead, your AI system handles the two things AI is great at:

1. **Instant personalization across Mac and iPhone (`openramble-personalize`)** — scans your real repos, docs, and connected workspace tools for people names, companies, products, acronyms, and voice snippets; imports them live into Mac OpenRamble (`openramble dictionary import`) with zero restart; and outputs a zero-cloud QR code, `openramble://dictionary` link, AirDrop `.json`, or Apple Continuity Handoff for your iPhone.
2. **Automatic & on-demand meeting publishing (`openramble-publish`)** — reads finished recordings offline (`openramble meetings get`) and publishes them to **Codex Sites**, **ChatGPT Pages**, **Antigravity Artifacts**, **Claude Artifacts**, or a **local offline HTML page**. Turn on `openramble-bridge enable --target codex-sites` once and receive a clickable macOS notification with the live link right after every meeting ends.
3. **Offline file transcription & diarization (`openramble-transcribe`)** — transcribe local audio/video files to TXT, JSON, SRT, or VTT with optional offline speaker identification.

## Install

### One command for all three (Antigravity + Claude Code + Codex)

```sh
python3 plugins/openramble/scripts/openramble-bridge.py install-plugin --all
```

### Platform-specific install

- **Antigravity:** copy `plugins/openramble/` to `~/.gemini/config/plugins/openramble/`.
- **Claude Code:**
  ```sh
  claude plugin marketplace add mikwiseman/openramble
  claude plugin install openramble@openramble
  ```
- **Codex:** add this repository's `.agents/plugins/marketplace.json` or copy `plugins/openramble/skills/*` into `~/.agents/skills/`.

## CLI quick reference

```sh
# Personal dictionary & Mac -> iPhone zero-cloud sync
openramble dictionary list --json
openramble dictionary add "WaiWai" --spoken "вай вай" --no-inflect
openramble dictionary snippet "my calendar" "https://cal.example.com"
openramble dictionary import my-terms.json
openramble dictionary link --qr

# Meetings & automatic publishing bridge
openramble meetings list --json --completed-only
openramble meetings get latest --format json
openramble-bridge enable --target codex-sites
openramble-bridge status
openramble-bridge history
```
