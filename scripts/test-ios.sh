#!/bin/bash
# Generates the iPhone app's project, builds it and runs its tests in the iOS
# Simulator. Used by ./scripts/check.sh --ios and by CI.
#
#   ./scripts/test-ios.sh            picks an iPhone simulator that exists here
#   IOS_SIMULATOR=<udid> ./scripts/test-ios.sh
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
import json, sys
devices = json.load(sys.stdin)["devices"]
runtimes = sorted((r for r in devices if "iOS-" in r), key=lambda r: [int(p) for p in r.split("iOS-")[1].split("-")], reverse=True)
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
if picked_pad:
    print(picked_pad)
')
fi
[[ ${#destinations[@]} -gt 0 ]] || { echo "No iOS simulator is installed; add one in Xcode → Settings → Components." >&2; exit 1; }

xcodegen=$(scripts/pinned-xcodegen.sh)
(cd apps/ios && "$xcodegen" generate > /dev/null)

primary="${destinations[0]}"
# Booted first, on its own, so a slow boot is told apart from a slow build.
echo "→ Booting the simulator $primary"
xcrun simctl boot "$primary" 2>/dev/null || true
xcrun simctl bootstatus "$primary" -b > /dev/null

# Progress is printed as it happens: a run that a time limit ends still says
# how far it got.
log=$(mktemp)
trap 'rm -f "$log"' EXIT

echo "→ build-for-testing ($primary)"
if ! (cd apps/ios && xcodebuild -project OpenRambleiOS.xcodeproj -scheme OpenRamble \
      -destination "id=$primary" CODE_SIGNING_ALLOWED=NO build-for-testing) 2>&1 \
    | tee "$log" \
    | grep --line-buffered -E "^(Resolve Package Graph|Fetching from|Test Suite '.*' (started|passed|failed)|Test Case '.*' failed|\*\* .* \*\*)|error:"; then
  :
fi
if ! grep -qE "\*\* (BUILD|TEST BUILD) SUCCEEDED \*\*" "$log"; then
  grep -E -A12 "error:|failed|Failing" "$log" | head -60
  echo "The iOS app's build-for-testing failed." >&2
  exit 1
fi

for dest in "${destinations[@]}"; do
  echo "→ Booting the simulator $dest"
  xcrun simctl boot "$dest" 2>/dev/null || true
  xcrun simctl bootstatus "$dest" -b > /dev/null
  echo "→ test-without-building ($dest)"
  if ! (cd apps/ios && xcodebuild -project OpenRambleiOS.xcodeproj -scheme OpenRamble \
        -destination "id=$dest" CODE_SIGNING_ALLOWED=NO test-without-building) 2>&1 \
      | tee "$log" \
      | grep --line-buffered -E "^(Resolve Package Graph|Fetching from|Test Suite '.*' (started|passed|failed)|Test Case '.*' failed|\*\* .* \*\*)|error:"; then
    :
  fi
  if ! grep -qE "\*\* (TEST EXECUTE|TEST) SUCCEEDED \*\*" "$log"; then
    grep -E -A12 "error:|failed|Failing" "$log" | head -60
    echo "The iOS app's test-without-building failed on $dest." >&2
    exit 1
  fi
  grep -E "Executed [0-9]+ tests, with" "$log" | tail -1
  # Free CoreSimulator memory before booting a second simulator on hosted runners.
  if [[ ${#destinations[@]} -gt 1 ]]; then
    xcrun simctl shutdown "$dest" 2>/dev/null || true
  fi
done
