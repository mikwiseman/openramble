#!/bin/bash
# "Ramble Lips": the private Ramble that reads lips, from this checkout to an app that opens.
#
#   ./scripts/ramble-lips.sh FOLDER [--time-only]
#
# FOLDER holds what isn't public: aim-at-me.bin, whisper-owner.bin and the lip reader,
# whole (lips.gguf) or in pieces (lips.gguf.00, .01 ...). They stay on this Mac.
#
# It builds the app for this Mac, puts it beside the installed Ramble with a folder,
# settings and a key of its own (private-copy.py), starts it once with nothing allowed
# and once more in an empty home, and measures how long a person waits for the lips.
# Nothing goes to Apple, GitHub or anybody else. At the end it says whether the
# installed Ramble is still what it was.
set -euo pipefail
cd "$(dirname "$0")/.."
given="${1:?usage: ramble-lips.sh FOLDER [--time-only]}"
given=$(cd "$given" && pwd)
name="Ramble Lips"
app="/Applications/$name.app"
support="$HOME/Library/Application Support"
lips_sum=5f5d13986d2175a6d869bb90d6fe9ac8bd08a7ddcbdb2fd598feb9f208aa61c2
log="$PWD/artifacts/ramble-lips.log"
export PATH="$HOME/.cargo/bin:/opt/homebrew/bin:$PATH"
mkdir -p artifacts
SECONDS=0

stop() { echo "✗ $*" >&2; exit 1; }
# One step: its name, then its command. What it says goes into the log. bash doesn't stop
# at a fault inside a command that is asked about, so the steps say "|| return 1".
step() {
  local what="$1" begun=$SECONDS
  shift
  if ! "$@" >> "$log" 2>&1; then
    tail -25 "$log" >&2
    stop "$what. Everything it said: $log"
  fi
  echo "✓ $what ($((SECONDS - begun)) s)"
}

join_the_lips() {
  [[ -f "$given/lips.gguf" ]] || {
    cat "$given"/lips.gguf.[0-9][0-9] > "$given/joining" && mv "$given/joining" "$given/lips.gguf"
  } || return 1
  echo "$lips_sum  $given/lips.gguf" | shasum -a 256 -c -
}

put_the_weights_in() {
  local file
  for file in aim-at-me.bin whisper-owner.bin; do
    cp "$given/$file" Packages/LocalASR/Sources/LocalASR/Resources/ || return 1
  done
  python3 scripts/ci/proof.py weights
}

build() {
  FFI_PLATFORMS=macos ./scripts/build-ffi.sh || return 1
  # Without the key for Apple's check of downloads: this app is never downloaded.
  APPSTORECONNECT_CONFIG=/dev/null NOTARY_PROFILE="" NOTARY_KEY="" LESSON_HELPER=0 APPLE_SILICON_ONLY=1 \
    DEVELOPER_ID="$identity" ./scripts/build-dmg.sh
}

# Starts it as a person would, and ends it again. It has no permission yet, so it hears
# and types nothing.
start_once() {
  open -g "$app" || return 1
  local second pid=""
  for second in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do
    sleep 1
    pid=$(pgrep -f "$app/Contents/MacOS/OpenRamble" | head -1) || true
    [[ -n "$pid" || $second -lt 5 ]] || { echo "It ended by itself."; return 1; }
  done
  [[ -n "$pid" ]] || return 1
  kill "$pid"
  [[ -f "$support/$name/OpenRamble/dictation-priority.lock" ]] || { echo "It didn't use its own folder."; return 1; }
}

# Whether the English model that the lips need came along, by its name and size.
has_english() {
  python3 - "$support/$name/OpenRamble/Models" <<'PY'
import json, pathlib, sys
wanted = json.load(open("Packages/LocalASR/Sources/LocalASR/Resources/second-ear-english-manifest.json"))["files"][0]
found = [f for f in pathlib.Path(sys.argv[1]).rglob(wanted["path"]) if f.stat().st_size == wanted["byteCount"]]
sys.exit(not found)
PY
}

# Of the installed Ramble: the program, the settings, and the size and time of each file.
installed() {
  codesign -dvvv /Applications/OpenRamble.app 2>&1 | grep '^CDHash=' || true
  defaults export is.waiwai.dictation - | shasum -a 256
  find "$support/OpenRamble" -type f -exec stat -f '%z %m %N' {} + | sort -k 3 | shasum -a 256
}

measure() {
  command -v cmake > /dev/null || { echo "! The wait isn't measured: this Mac has no cmake."; return 0; }
  local tools="$PWD/artifacts/ramble-lips-tools" english
  { cmake -S engine -B "$tools" -DCMAKE_BUILD_TYPE=Release && cmake --build "$tools" --target judge-bench chain-bench -j; } >> "$log" 2>&1
  "$tools/chain-bench" --lips "$given/lips.gguf"
  english=$(find "$support/$name/OpenRamble/Models" "$support/OpenRamble/Models" -name 'second-ear-en-*.gguf' 2>/dev/null | head -1)
  [[ -z "$english" ]] || "$tools/judge-bench" "$english" web/ramble/tests/inaugural.wav --noisy
}

[[ "$(sysctl -n hw.optional.arm64 2>/dev/null)" == 1 ]] || stop "This needs Apple silicon."
: > "$log"
if [[ "${2:-}" == "--time-only" ]]; then measure; exit; fi
[[ -z "$(git status --porcelain)" ]] || stop "This checkout has changes that aren't committed."
if pmset -g batt | grep -q "Battery Power" && (($(pmset -g batt | grep -Eo '[0-9]+%' | head -1 | tr -d %) < 40)); then
  stop "The battery is under 40% and nothing charges it."
fi
(($(df -g . | awk 'NR == 2 {print $4}') >= 15)) || stop "Less than 15 GB are free."
identity="${DEVELOPER_ID:-Developer ID Application: WaiWai, LLC (R4A779QVVY)}"
caffeinate -i -w $$ &

echo "→ $name from $(git rev-parse --short HEAD), the installed Ramble stays as it is"
before=$(installed)
step "The lip reader is whole" join_the_lips
step "The two files of 0.73 are the right ones" put_the_weights_in
step "Built and signed for this Mac" build
built="$PWD/artifacts/build/OpenRamble.xcarchive/Products/Applications/OpenRamble.app"
step "$name stands beside the installed Ramble" ./scripts/private-copy.py "$built" "$name" --lips "$given/lips.gguf"
step "It opens in an empty home" ./scripts/open-in-an-empty-home.sh "$app"
step "It opens in its own" start_once
has_english && echo "✓ It has the English model" \
  || echo "! It lacks the newest English model: Settings, More accurate English, once (1 GB)"
[[ "$(installed)" == "$before" ]] && echo "✓ The installed Ramble: same program, same settings, same files" \
  || echo "! Something of the installed Ramble changed meanwhile. If it was open, that was itself."
measure
echo "Ready after $((SECONDS / 60)) minutes: $app"
