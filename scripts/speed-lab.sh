#!/bin/bash
# The speed lab: how long every screen of the Mac app keeps the main thread.
#
#   ./scripts/speed-lab.sh <label> [takes]     e.g. ./scripts/speed-lab.sh after 300,3000
#
# Runs OpenRambleTests/SpeedLab in the optimized build. It fills a made-up
# library with that many dictations, opens the real windows nearly transparent
# in a corner of the screen, and works in them: choose, scroll, play, record.
# Nothing of the person's own library, settings or microphone is touched.
# Results: $SPEED_LAB_OUT (research/speed-lab-2026-12/data by default), one JSON
# line per scenario, and a table on the terminal.
#
# Numbers from a Mac that is busy with something else are not worth keeping:
# the load is printed before and after.
set -euo pipefail
cd "$(dirname "$0")/.."

label="${1:?usage: speed-lab.sh <label> [takes]}"
out="${SPEED_LAB_OUT:-$PWD/research/speed-lab-2026-12/data}"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

arch=$(uname -m)
[[ -d Packages/RambleCoreFFI/RambleCoreFFI.xcframework && -n "${SPEED_LAB_KEEP_FFI:-}" ]] || ./scripts/build-ffi.sh > /dev/null
build=(xcodebuild -project OpenRamble.xcodeproj -scheme OpenRamble -configuration Release
  -destination "platform=macOS,arch=$arch" ONLY_ACTIVE_ARCH=YES ENABLE_TESTABILITY=YES CODE_SIGNING_ALLOWED=NO)
(cd apps/macos && "$(../../scripts/pinned-xcodegen.sh)" generate > /dev/null \
  && "${build[@]}" build-for-testing > "$work/build.log" 2>&1) \
  || { grep -E "error:" "$work/build.log" | sort -u | head -40; exit 1; }
products=$(cd apps/macos && "${build[@]}" -showBuildSettings 2>/dev/null \
  | sed -n 's/^ *BUILT_PRODUCTS_DIR = //p' | head -1)

mkdir -p "$out"
echo "load before: $(uptime)"
SPEED_LAB_LABEL="$label" SPEED_LAB_OUT="$out" SPEED_LAB_TAKES="${2:-300,3000}" \
  xcrun xctest -XCTest OpenRambleTests.SpeedLab/testEveryScreen "$products/OpenRambleTests.xctest" 2>&1 \
  | tee "$work/run.log" | grep -E "^SPEED|error:|failed|skipped" || true
echo "load after: $(uptime)"
grep -q "Executed 1 test, with 0 failures" "$work/run.log"
