#!/bin/bash
# Lips in the Ramble of this Mac, before everybody gets them.
#
#   ./scripts/ramble-lips.sh FOLDER                builds and tries it, 10 to 20 minutes, installs nothing
#   ./scripts/ramble-lips.sh FOLDER --in           puts it in the installed Ramble's place, a minute
#   ./scripts/ramble-lips.sh --back                the Ramble from before again, a minute
#   ./scripts/ramble-lips.sh FOLDER --lips-only    only gets the lip reader ready
#   ./scripts/ramble-lips.sh FOLDER --time-only    only measures the wait again
#
# FOLDER holds what isn't public: aim-at-me.bin, whisper-owner.bin and lips.head. The rest
# of the lip reader is looked for on this Mac and then, by ssh, on the machine named in
# LIPS_FROM. If it is in neither place, its pieces (lips.gguf.00, .01 ...) have to be put
# into FOLDER. All of it stays on machines of our own.
#
# The first run opens the build in an empty home, lets it read a test sound, goes in and
# back once in a made-up home, looks whether it finds the same history and dictionary as the
# installed Ramble, and measures how long a person waits for the lips. If one of these fails,
# --in refuses. What --in and --back do is in swap-in.py. Nothing goes to Apple, GitHub or
# anybody else.
set -euo pipefail
cd "$(dirname "$0")/.."
[[ "${1:-}" != "--back" ]] || exec ./scripts/swap-in.py back "${@:2}"
given="${1:?usage: ramble-lips.sh FOLDER [--in | --lips-only | --time-only], or --back}"
given=$(cd "$given" && pwd)
old="/Applications/OpenRamble.app"
ready="$PWD/artifacts/ramble-lips/OpenRamble.app"
tried="$PWD/artifacts/ramble-lips/tried"
support="$HOME/Library/Application Support"
lips_sum=5f5d13986d2175a6d869bb90d6fe9ac8bd08a7ddcbdb2fd598feb9f208aa61c2
old_sum=c4b753d21ff94bb0b700ce4e6dc1b1a0f2038038f6f26b40a5a0329aa216b131
old_size=429866944 old_head=49600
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
    stop "Not done: \"$what\". The lines above are the end of what it said, the rest is in $log. The installed Ramble is untouched."
  fi
  echo "✓ $what ($((SECONDS - begun)) s)"
}

# The lip reader that the counts ran with has the same numbers as this one and lacks the
# list of its words. lips.head is that list, and everything else that stands before them.
is_whole() { echo "$lips_sum  $given/lips.gguf" | shasum -a 256 -c - > /dev/null 2>&1; }
is_old() { echo "$old_sum  $1" | shasum -a 256 -c - > /dev/null 2>&1; }

old_reader() {
  local file
  while IFS= read -r file; do
    if is_old "$file"; then echo "$file"; return; fi
  done < <({ mdfind "kMDItemFSSize == ${old_size}"; find "$HOME/.openramble" "$HOME/Downloads" /private/tmp -size "${old_size}c"; } 2> /dev/null)
  [[ -n "${LIPS_FROM:-}" ]] || return 1
  local far="ssh -o BatchMode=yes -o ConnectTimeout=10 $LIPS_FROM"
  file=$($far "find / -xdev -name '*.gguf' -size ${old_size}c 2> /dev/null | head -1" < /dev/null) || true
  [[ -n "$file" ]] || return 1
  $far "cat '$file'" < /dev/null > "$given/old.gguf" && is_old "$given/old.gguf" && echo "$given/old.gguf"
}

join_the_lips() {
  is_whole && return
  local old
  if [[ -f "$given/lips.gguf.00" ]]; then
    cat "$given"/lips.gguf.[0-9][0-9] > "$given/lips.gguf"
  elif old=$(old_reader); then
    { cat "$given/lips.head"; tail -c +$((old_head + 1)) "$old"; } > "$given/lips.gguf"
    rm -f "$given/old.gguf"
  else
    echo "Not found on this Mac${LIPS_FROM:+ or on $LIPS_FROM}. Its pieces have to come into $given."
    return 1
  fi
  is_whole || { echo "It was put together and is not what it should be."; return 1; }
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

fingerprint() { codesign -dvvv "$1" 2>&1 | grep '^CDHash='; }

# With the voice model of this Mac, and everything else of the person's out of reach.
reads_a_sound() {
  local empty said
  empty=$(mktemp -d)
  said=$(OPENRAMBLE_SUPPORT_ROOT="$empty" "$ready/Contents/MacOS/openramble-cli" web/ramble/tests/inaugural.wav) || return 1
  rm -rf "$empty"
  grep -qi "ask not what your country can do for you" <<< "$said" || { echo "It read: $said"; return 1; }
}

# Both only read, and only whether they say the same is kept: no word of it is shown.
finds_the_same() {
  local what others=""
  for what in "last" "dictionary list" "meetings list"; do
    # shellcheck disable=SC2086
    [[ "$("$old/Contents/MacOS/openramble-cli" $what --json 2>&1 | shasum)" == \
      "$("$ready/Contents/MacOS/openramble-cli" $what --json 2>&1 | shasum)" ]] || others="$others \"$what\""
  done
  if [[ -z "$others" ]]; then echo "✓ It finds the same history, dictionary and recordings as the installed Ramble"
  else echo "! It says something else than the installed Ramble to:$others. Look at both before --in."; fi
}

# Whether the English model that the lips need is on this Mac, by its name and size.
has_english() {
  python3 - "$support/OpenRamble/Models" <<'PY'
import json, pathlib, sys
wanted = json.load(open("Packages/LocalASR/Sources/LocalASR/Resources/second-ear-english-manifest.json"))["files"][0]
found = [f for f in pathlib.Path(sys.argv[1]).rglob(wanted["path"]) if f.stat().st_size == wanted["byteCount"]]
sys.exit(not found)
PY
}

# Of the installed Ramble: the program, the settings, and the size and time of each file.
installed() {
  fingerprint "$old" || true
  defaults export is.waiwai.dictation - | shasum -a 256
  find "$support/OpenRamble" -type f -exec stat -f '%z %m %N' {} + | sort -k 3 | shasum -a 256
}

measure() {
  command -v cmake > /dev/null || { echo "! The wait isn't measured: this Mac has no cmake."; return 0; }
  local tools="$PWD/artifacts/ramble-lips-tools" models="$support/OpenRamble/Models" english voice
  { cmake -S engine -B "$tools" -DCMAKE_BUILD_TYPE=Release && cmake --build "$tools" --target judge-bench chain-bench -j; } >> "$log" 2>&1
  "$tools/chain-bench" --lips "$given/lips.gguf" || return 1
  english=$(find "$models" -name 'second-ear-en-*.gguf' 2>/dev/null | head -1)
  voice=$(find "$models" -name 'openramble-voice-*.gguf' 2>/dev/null | head -1)
  [[ -n "$english" ]] || { echo "! The whole wait isn't measured: the English model is missing."; return 0; }
  "$tools/judge-bench" "$english" web/ramble/tests/inaugural.wav --noisy --lips "$given/lips.gguf" ${voice:+--voice "$voice"} || return 1
  echo "\"wait\" is the whole time from the key to the sentence, with the lips in it, for a whisper of that length."
  echo "Beside others Ramble waits up to 2.5 seconds for the lips. Later than that it writes without them."
}

[[ "$(sysctl -n hw.optional.arm64 2>/dev/null)" == 1 ]] || stop "This needs Apple silicon."
: > "$log"
case "${2:-}" in
  --time-only) measure; exit ;;
  --lips-only) step "The lip reader is whole" join_the_lips; exit ;;
  --in)
    [[ -f "$tried" && "$(cat "$tried")" == "$(fingerprint "$ready")" ]] \
      || stop "There is no build here that has passed everything. Run this without --in first."
    is_whole || stop "The lip reader in $given isn't whole. Run this with --lips-only first."
    exec ./scripts/swap-in.py in "$ready" --lips "$given/lips.gguf"
    ;;
  "") ;;
  *) stop "I don't know \"$2\"." ;;
esac
[[ -z "$(git status --porcelain)" ]] || stop "This checkout has changes that aren't committed."
if pmset -g batt | grep -q "Battery Power" && (($(pmset -g batt | grep -Eo '[0-9]+%' | head -1 | tr -d %) < 40)); then
  stop "The battery is under 40% and nothing charges it."
fi
(($(df -g . | awk 'NR == 2 {print $4}') >= 15)) || stop "Less than 15 GB are free."
identity="${DEVELOPER_ID:-Developer ID Application: WaiWai, LLC (R4A779QVVY)}"
caffeinate -i -w $$ &

echo "→ Ramble with lips from $(git rev-parse --short HEAD). Nothing is installed."
rm -f "$tried"
before=$(installed)
step "The lip reader is whole" join_the_lips
step "The two files of 0.73 are the right ones" put_the_weights_in
step "Built and signed for this Mac" build
built="$PWD/artifacts/build/OpenRamble.xcarchive/Products/Applications/OpenRamble.app"
step "It has its number, above 0.73" ./scripts/swap-in.py prepare "$built" "$(dirname "$ready")"
step "It opens in an empty home" ./scripts/open-in-an-empty-home.sh "$ready"
step "It reads a test sound" reads_a_sound
step "In and back again in a made-up home" ./scripts/swap-in.py try "$ready" --old "$old"
finds_the_same
has_english && echo "✓ The English model that the lips need is on this Mac" \
  || echo "! The newest English model isn't on this Mac: Settings, More accurate English, once (1 GB)"
[[ "$(installed)" == "$before" ]] && echo "✓ The installed Ramble: same program, same settings, same files" \
  || echo "! Something of the installed Ramble changed meanwhile. If it was open, that was itself."
measure || echo "! The wait isn't measured. The reason is above or in $log."
fingerprint "$ready" > "$tried"
echo "Ready after $((SECONDS / 60)) minutes. To put it in: $0 $given --in"
