#!/bin/bash
# How long the iPhone app holds the main thread, in the simulator, with a
# made-up library of 300 and 3,000 dictations and one an hour long.
#
#   IOS_SIMULATOR=<udid> ./scripts/speed-ios.sh [derived data folder]
#
# The code is optimized as in a release and still counts what it draws. A
# simulator is not a phone: compare two runs of this, not one run with a phone.
# Needs the shared core: ./scripts/build-ffi.sh
set -euo pipefail
cd "$(dirname "$0")/.."
simulator=${IOS_SIMULATOR:?"Say which simulator: IOS_SIMULATOR=<udid>"}
data=${1:-$PWD/apps/ios/.build/speed}
xcodegen=$(scripts/pinned-xcodegen.sh)
mkdir -p "$data"
(cd apps/ios && "$xcodegen" generate > /dev/null)
rm -f "$data"/Build/Products/*.xctestrun
log="$data/speed.log"
if ! (cd apps/ios && xcodebuild -project OpenRambleiOS.xcodeproj -scheme OpenRamble \
      -destination 'generic/platform=iOS Simulator' -derivedDataPath "$data" -jobs "${JOBS:-8}" \
      ARCHS="$(uname -m)" ONLY_ACTIVE_ARCH=YES CODE_SIGNING_ALLOWED=NO ENABLE_TESTABILITY=YES \
      SWIFT_OPTIMIZATION_LEVEL=-O SWIFT_COMPILATION_MODE=wholemodule GCC_OPTIMIZATION_LEVEL=3 \
      build-for-testing) > "$log" 2>&1; then
  grep -E "error:" "$log" | sort -u | head -30
  exit 1
fi
started=$(xcrun simctl list devices booted | grep -c "$simulator" || true)
xcrun simctl boot "$simulator" > /dev/null 2>&1 || true
xcrun simctl bootstatus "$simulator" -b > /dev/null
[[ "$started" != 0 ]] || trap 'xcrun simctl shutdown "$simulator" > /dev/null 2>&1' EXIT
echo "load before: $(sysctl -n vm.loadavg)"
TEST_RUNNER_RAMBLE_SPEED=1 xcodebuild test-without-building \
  -xctestrun "$(find "$data/Build/Products" -maxdepth 1 -name '*.xctestrun' | head -1)" \
  -destination "id=$simulator" -parallel-testing-enabled NO -collect-test-diagnostics never \
  -only-testing:OpenRambleTests/SpeedTests > "$log.run" 2>&1 || grep -E "error:" "$log.run" | sort -u | head
echo "load after:  $(sysctl -n vm.loadavg)"
echo "what | dictations or words | main thread ms | longest ms | wall ms (scrolling: 95th percentile) | drawn"
grep -E "^SPEED\|" "$log.run" | cut -d'|' -f2-
