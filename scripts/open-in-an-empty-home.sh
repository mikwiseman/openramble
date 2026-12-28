#!/bin/bash
# Opens a finished app in a home of its own and looks whether it lives.
#
#   ./scripts/open-in-an-empty-home.sh /path/OpenRamble.app [seconds]
#
# An app that ends right after its start can't even fetch the version that repairs
# it, so this is asked before anybody gets one. The release build keeps everything
# in the person's own library and settings, and somebody may be dictating on this
# Mac. CFFIXED_USER_HOME moves both elsewhere. Whether macOS really does that is
# tried first with a small program, and without it the app is not opened.
set -euo pipefail
app="${1:?usage: open-in-an-empty-home.sh /path/OpenRamble.app [seconds]}"
seconds="${2:-12}"
program="$app/Contents/MacOS/$(basename "$app" .app)"
[[ -x "$program" ]] || { echo "No program at $program" >&2; exit 64; }

home=$(cd "$(mktemp -d)" && pwd -P)
opened=""
cleanup() {
  [[ -z "$opened" ]] || kill -KILL "$opened" 2>/dev/null || true
  rm -rf "$home"
}
trap cleanup EXIT

probe=is.waiwai.empty-home-probe
said=$(CFFIXED_USER_HOME="$home" swift - "$probe" <<'S'
import Foundation
let settings = UserDefaults(suiteName: CommandLine.arguments[1])!
settings.set("here", forKey: "where")
CFPreferencesAppSynchronize(CommandLine.arguments[1] as CFString)
print(FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].resolvingSymlinksInPath().path)
S
)
if [[ "$said" != "$home"* && "$said" != "${home#/private}"* ]]; then
  echo "macOS keeps the library at $said, so the app is not opened here." >&2
  exit 1
fi
if defaults read "$probe" where >/dev/null 2>&1; then
  defaults delete "$probe" >/dev/null 2>&1 || true
  echo "macOS keeps the settings in the person's own home, so the app is not opened here." >&2
  exit 1
fi

CFFIXED_USER_HOME="$home" "$program" > "$home/said.txt" 2>&1 &
opened=$!
for ((second = 0; second < seconds; second++)); do
  sleep 1
  if ! kill -0 "$opened" 2>/dev/null; then
    code=0
    wait "$opened" || code=$?
    opened=""
    echo "The app ended by itself after $((second + 1)) s (code $code):" >&2
    tail -20 "$home/said.txt" >&2
    exit 1
  fi
done
if [[ ! -d "$home/Library/Application Support/OpenRamble" ]]; then
  echo "The app runs, but it made no library in its new home. It did not really start:" >&2
  tail -20 "$home/said.txt" >&2
  exit 1
fi
echo "It opened in an empty home and was alive after $seconds s."
