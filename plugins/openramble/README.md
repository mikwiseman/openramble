# Ramble in your AI app

A plugin for **Antigravity**, **Claude Code** and **Codex**. Ramble stays
offline: it has no account, no server and no telemetry. The plugin lets the AI
app you already use work with what is on your Mac, when you ask it to.

- **Your names** (`openramble-personalize`). It reads the projects, notes and
  tools you allow, finds the people, companies and terms in them, and adds them
  to Ramble's dictionary. Your other devices get them from the Mac over your own
  network.
- **Your recordings** (`openramble-mcp.py`). It can search your dictations and
  recordings: "What did I promise this week?"
- **A page from a recording** (`openramble-publish`). It writes what was decided
  and what to do, and Ramble draws one page with the notes, the words and the
  sound. If you ask for a link, the app puts the page online privately and says
  where. Nothing is published by itself.
- **Files to text** (`openramble-transcribe`). Audio and video to TXT, JSON, SRT
  or VTT, with the speakers if you want them.

## Install

On a Mac with Ramble: Settings → Advanced → Let AI apps use my dictations → Connect. Or from this repository, for
all three at once:

```sh
python3 plugins/openramble/scripts/openramble-bridge.py install-plugin --all
```

Claude Code alone:

```sh
claude plugin marketplace add mikwiseman/openramble
claude plugin install openramble@openramble
```

## The commands it uses

```sh
openramble dictionary list --json
openramble dictionary add "WaiWai" --spoken "вай вай" --no-inflect
openramble dictionary snippet "my calendar" "https://cal.example.com"
openramble dictionary import my-terms.json

openramble meetings list --json --completed-only
openramble meetings get latest --format json
openramble meetings page latest --notes notes.md
```

Versions before 0.4 could publish every recording by themselves.
`openramble-bridge disable` turns that off where it is still on.
