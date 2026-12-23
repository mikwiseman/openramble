#!/bin/bash
# Opens the real Mac app on a made-up library, to look at it and to try it.
#
#   ./scripts/show-window.sh <folder> [setting value ...]
#   e.g. ./scripts/show-window.sh /tmp/ramble-show -rambleAppearance dark -interfaceLanguage ru
#
# Builds the Debug app, which has an identity of its own (is.waiwai.dictation.dev)
# beside an installed Ramble, and lays a year of made-up dictations and
# recordings into <folder>. The app keeps everything there. The library, the
# settings and the permissions of the installed Ramble are neither read nor
# changed; only its speech model is cloned, which takes no space.
#
# The settings are given for this one start. SHOW_WINDOW_KEEP=1 opens what was
# built and laid out before. SHOW_WINDOW_LAY_ONLY=1 stops before the app opens.
set -euo pipefail

folder="${1:?usage: show-window.sh <folder> [setting value ...]}"
shift
mkdir -p "$folder"
folder=$(cd "$folder" && pwd)
cd "$(dirname "$0")/.."

arch=$(uname -m)
build=(xcodebuild -project OpenRamble.xcodeproj -scheme OpenRamble -configuration Debug
  -destination "platform=macOS,arch=$arch" ONLY_ACTIVE_ARCH=YES)
[[ -z "${SHOW_WINDOW_DERIVED_DATA:-}" ]] || build+=(-derivedDataPath "$SHOW_WINDOW_DERIVED_DATA")

if [[ -z "${SHOW_WINDOW_KEEP:-}" ]]; then
  [[ ! -e "$folder/arguments" && -z "$(ls -A "$folder")" ]] \
    || { echo "$folder is not empty. Choose another folder, or open it again with SHOW_WINDOW_KEEP=1."; exit 64; }
  work=$(mktemp -d)
  trap 'rm -rf "$work"' EXIT
  [[ -d Packages/RambleCoreFFI/RambleCoreFFI.xcframework && -n "${SHOW_WINDOW_KEEP_FFI:-}" ]] || ./scripts/build-ffi.sh > /dev/null
  (cd apps/macos && "$(../../scripts/pinned-xcodegen.sh)" generate > /dev/null \
    && "${build[@]}" build-for-testing > "$work/build.log" 2>&1) \
    || { grep -E "error:" "$work/build.log" | sort -u | head -40; exit 1; }
fi
products=$(cd apps/macos && "${build[@]}" -showBuildSettings 2>/dev/null \
  | sed -n 's/^ *BUILT_PRODUCTS_DIR = //p' | head -1)
app="$products/OpenRambleDev.app"
[[ -d "$app" ]] || { echo "There is no app at $app."; exit 1; }

if [[ -z "${SHOW_WINDOW_KEEP:-}" ]]; then
  RAMBLE_SHOW_ROOT="$folder" RAMBLE_SHOW_MODELS="$HOME/Library/Application Support/OpenRamble/Models" \
    xcrun xctest -XCTest OpenRambleTests.WindowShow/testLayOutTheWorld \
    "$products/OpenRambleTests.xctest" > "$work/run.log" 2>&1 || true
  grep -q "Executed 1 test, with 0 failures" "$work/run.log" || { grep -E "error:" "$work/run.log" | head; exit 1; }
fi

settings=()
while IFS= read -r word; do settings+=("$word"); done < "$folder/arguments"
echo "App: $app"
[[ -z "${SHOW_WINDOW_LAY_ONLY:-}" ]] || exit 0
open -n "$app" --env OPENRAMBLE_SUPPORT_ROOT="$folder" --args "${settings[@]}" "$@"
# It starts in the menu bar. Opened once more, as from the Dock, it shows its window.
for _ in $(seq 50); do
  pgrep -f "$app/Contents/MacOS/" > /dev/null && break
  sleep 0.2
done
sleep 2
open "$app"
