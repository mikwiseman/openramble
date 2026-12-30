#!/bin/bash
# Generates the iPhone app's project, builds it and runs its tests in the iOS
# Simulator. Used by ./scripts/check.sh --ios and by CI.
#
#   ./scripts/test-ios.sh            picks an iPhone + iPad simulator that exists here
#   IOS_SIMULATOR=<udid> ./scripts/test-ios.sh
#   IOS_PRIMARY_ONLY=1 ./scripts/test-ios.sh
#
# The simulator is chosen, not named, because the device names that come with
# Xcode change every year and a check must not fail for that alone.
set -euo pipefail
cd "$(dirname "$0")/.."

destinations=()
if [[ -n "${IOS_SIMULATOR:-}" ]]; then
  destinations=("$IOS_SIMULATOR")
else
  while IFS= read -r udid; do
    [[ -n "$udid" ]] && destinations+=("$udid")
  done < <(xcrun simctl list devices available --json | python3 -c '
import json, os, re, sys
devices = json.load(sys.stdin)["devices"]
# GitHub also has a runtime made for one iPhone, whose name holds no version.
versions = {r: [int(p) for p in m[1].split("-")] for r in devices if (m := re.search(r"iOS-(\d+(?:-\d+)*)$", r))}
runtimes = sorted(versions, key=versions.get, reverse=True)
picked_phone = None
picked_pad = None
for runtime in runtimes:
    if not picked_phone:
        phones = [d for d in devices[runtime] if d["name"].startswith("iPhone")]
        if phones:
            preferred = [d for d in phones if d["name"].endswith("Pro")] or phones
            picked_phone = preferred[0]["udid"]
    if not picked_pad:
        pads = [d for d in devices[runtime] if d["name"].startswith("iPad")]
        if pads:
            preferred = [d for d in pads if "Pro" in d["name"] or "Air" in d["name"]] or pads
            picked_pad = preferred[0]["udid"]
    if picked_phone and picked_pad:
        break
if picked_phone:
    print(picked_phone)
if picked_pad and os.environ.get("IOS_PRIMARY_ONLY") != "1":
    print(picked_pad)
')
fi
[[ ${#destinations[@]} -gt 0 ]] || { echo "No iOS simulator is installed; add one in Xcode → Settings → Components." >&2; exit 1; }

# The app links the shared core, whose binary is generated rather than committed.
echo "→ Building the shared core for Swift"
./scripts/build-ffi.sh > /dev/null

xcodegen=$(scripts/pinned-xcodegen.sh)
(cd apps/ios && "$xcodegen" generate > /dev/null)

DERIVED_DATA="${IOS_DERIVED_DATA:-$PWD/apps/ios/.build/DerivedData}"
mkdir -p "$DERIVED_DATA"

primary="${destinations[0]}"
# Boot the first simulator in the background while xcodebuild compiles against
# the generic iOS Simulator SDK, hiding the cold boot behind the build.
echo "→ Booting the simulator $primary (in background during build)"
(xcrun simctl boot "$primary" >/dev/null 2>&1 || true) &

# Progress is printed as it happens: a run that a time limit ends still says
# how far it got.
log=$(mktemp)
trap 'rm -f "$log"' EXIT

# Clear stale xctestrun files from cached DerivedData so we execute only this build.
rm -f "$DERIVED_DATA"/Build/Products/*.xctestrun

host_arch=$(uname -m)
echo "→ build-for-testing (generic/platform=iOS Simulator, arch=$host_arch)"
if ! (cd apps/ios && xcodebuild -project OpenRambleiOS.xcodeproj -scheme OpenRamble \
      -destination 'generic/platform=iOS Simulator' \
      -derivedDataPath "$DERIVED_DATA" \
      ARCHS="$host_arch" ONLY_ACTIVE_ARCH=YES \
      CODE_SIGNING_ALLOWED=NO build-for-testing) 2>&1 \
    | tee "$log" \
    | grep --line-buffered -E "^(Resolve Package Graph|Fetching from|Test Suite '.*' (started|passed|failed)|Test Case '.*' failed|\*\* .* \*\*)|error:"; then
  :
fi
if ! grep -qE "\*\* (BUILD|TEST BUILD) SUCCEEDED \*\*" "$log"; then
  grep -E -A12 "error:|failed|Failing" "$log" | head -60
  echo "The iOS app's build-for-testing failed." >&2
  exit 1
fi

# Use the generated .xctestrun directly so test-without-building skips
# re-opening the project and re-resolving the Swift package graph per simulator.
xctestrun=$(find "$DERIVED_DATA/Build/Products" -maxdepth 1 -name '*.xctestrun' | sort | tail -1)
[[ -n "$xctestrun" ]] || { echo "No .xctestrun file found under $DERIVED_DATA/Build/Products." >&2; exit 1; }

# Runs the tests on one device. Its own words go to a file, the short ones here.
test_on() {
  local dest="$1" log="$2"
  xcrun simctl boot "$dest" >/dev/null 2>&1 || true
  xcrun simctl bootstatus "$dest" -b > /dev/null
  echo "→ test-without-building ($dest)"
  xcodebuild test-without-building \
      -xctestrun "$xctestrun" \
      -destination "id=$dest" \
      -parallel-testing-enabled NO 2>&1 \
    | tee "$log" \
    | grep --line-buffered -E "^(Test Suite '.*' (started|passed|failed)|Test Case '.*' failed|\*\* .* \*\*)|error:" || true
  if ! grep -qE "\*\* (TEST EXECUTE|TEST) SUCCEEDED \*\*" "$log"; then
    # The simulator complains about itself in hundreds of dated lines, and the tests' names were lost in
    # them. The end counts: xcodebuild lists what failed, and what it had to start again, there.
    grep -vE '^[0-9]{4}-[0-9]{2}-[0-9]{2} ' "$log" \
      | grep -E -A12 "error:|failed|Failing|Restarting after|exceeded" | tail -60
    echo "The iOS app's test-without-building failed on $dest." >&2
    return 1
  fi
  echo "$dest: $(grep -E "Executed [0-9]+ tests, with" "$log" | tail -1)"
}

logs=$(mktemp -d)
trap 'rm -rf "$log" "$logs"' EXIT
# iPhone and iPad at once where there is room for both. A hosted runner has
# memory for one simulator at a time.
if [[ "$(sysctl -n hw.ncpu)" -ge 8 ]]; then
  running=()
  for dest in "${destinations[@]}"; do
    test_on "$dest" "$logs/$dest" &
    running+=($!)
  done
  code=0
  for one in "${running[@]}"; do wait "$one" || code=1; done
  exit "$code"
fi
for dest in "${destinations[@]}"; do
  test_on "$dest" "$logs/$dest"
  if [[ ${#destinations[@]} -gt 1 ]]; then
    xcrun simctl shutdown "$dest" 2>/dev/null || true
  fi
done
