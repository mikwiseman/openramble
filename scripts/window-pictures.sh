#!/bin/bash
# Pictures of the one window: every page, wide and narrow, light and dark.
#
#   ./scripts/window-pictures.sh <folder>      e.g. ./scripts/window-pictures.sh /tmp/window
#
# A second word draws only what that test shows: ... /tmp/window testAround
#
# Runs only OpenRambleTests/WindowPicturesTests. It shows the real window with a
# made-up library, far outside the screen, and writes one PNG of each page at two
# pixels to a point, named <page>-<width>-<light or dark>.png. Nothing of the
# person's own library is touched, and no microphone or camera is opened.
#
# The same tests run in every check without the pictures. Here they print how
# long each page keeps the main thread in a library of 5,000 dictations, too.
set -euo pipefail

out="${1:?usage: window-pictures.sh <folder> [test]}"
only="${2:+/$2}"
mkdir -p "$out"
out=$(cd "$out" && pwd)
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

arch=$(uname -m)
[[ -d Packages/RambleCoreFFI/RambleCoreFFI.xcframework && -n "${WINDOW_PICTURES_KEEP_FFI:-}" ]] || ./scripts/build-ffi.sh > /dev/null
build=(xcodebuild -project OpenRamble.xcodeproj -scheme OpenRamble
  -destination "platform=macOS,arch=$arch" ONLY_ACTIVE_ARCH=YES CODE_SIGNING_ALLOWED=NO)
(cd apps/macos && "$(../../scripts/pinned-xcodegen.sh)" generate > /dev/null \
  && "${build[@]}" build-for-testing > "$work/build.log" 2>&1) \
  || { grep -E "error:" "$work/build.log" | sort -u | head -40; exit 1; }
products=$(cd apps/macos && "${build[@]}" -showBuildSettings 2>/dev/null \
  | sed -n 's/^ *BUILT_PRODUCTS_DIR = //p' | head -1)

RAMBLE_WINDOW_PICTURES="$out" \
  xcrun xctest -XCTest "OpenRambleTests.WindowPicturesTests$only" "$products/OpenRambleTests.xctest" 2>&1 \
  | tee "$work/run.log" | grep -E "^WINDOW|error:|failed|skipped" || true
echo "$(find "$out" -maxdepth 1 -name '*.png' -newer "$work/build.log" | wc -l | tr -d ' ') pictures in $out"
grep -Eq "Executed [0-9]+ tests?, with ([0-9]+ tests? skipped and )?0 failures" "$work/run.log"
