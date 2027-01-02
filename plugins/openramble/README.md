# Ramble in your AI app

A plugin for **Antigravity**, **Claude Code** and **Codex**. Ramble stays
offline: it has no account, no server and no telemetry. The plugin lets the AI
app you already use work with what is on your computer, when you ask it to.

- **Your names** (`openramble-personalize`). It finds the names you write most
  in your local AI chats, lets you approve one short list, and adds their right
  spelling to Ramble's dictionary. Your other devices get them over your own
  local network.
- **Your recordings** (`openramble-mcp.py`). It can search your dictations and
  recordings: "What did I promise this week?"
- **A page from a recording** (`openramble-publish`). It writes what was decided
  and what to do, and Ramble draws one page with the notes, the words and the
  sound. If you ask for a link, the app puts the page online privately and says
  where. Nothing is published by itself.
- **Files to text** (`openramble-transcribe`). Audio and video to TXT, JSON, SRT
  or VTT, with the speakers if you want them.

## Your names

Say "Ramble, learn my names" in Claude Code, Codex, or Antigravity, and one
local script scans your own messages from the last 90 days (you can leave any
app out) and prints the 300 names used on the most days with counts — never chat text.
The AI app throws out units, code names, headlines, plurals, ordinary words
like Slack, Linear, or Notion, and ordinary Russian first names and big cities,
then shows you one short list. Say yes once, and Ramble backs up your
dictionary first and adds only the right spelling of the approved names, up to
250 entries total. Misheard forms are added only when you name one (such as "it
writes Vercell when I say Vercel"), and you can undo any entry with remove or
restore from the exported backup. The script never uses the network, Ramble
stays offline, and your other devices get the dictionary over your own local
network.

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
openramble dictionary export backup.json
python3 plugins/openramble/scripts/names-from-chats.py --days 90 --dictionary backup.json
python3 plugins/openramble/scripts/names-from-chats.py --dictionary backup.json --import-file import.json --take approved.txt

openramble dictionary list --json
openramble dictionary add "Vercel" --spoken "Vercell" --no-inflect
openramble dictionary remove "WaiMesa"
openramble dictionary snippet "my calendar" "https://cal.example.com"
openramble dictionary import import.json

openramble meetings list --json --completed-only
openramble meetings get latest --format json
openramble meetings page latest --notes notes.md
```

Versions before 0.4 could publish every recording by themselves.
`openramble-bridge disable` turns that off where it is still on.
