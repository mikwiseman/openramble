#!/bin/bash
# One compiler everywhere: the Xcode that makes the release is the Xcode that
# tests it. An older one refused lines that the release Mac had accepted, and
# each of them cost a whole round of CI.
#
#   ./scripts/ci/xcode.sh          select it in CI (writes DEVELOPER_DIR for the next steps)
#   ./scripts/ci/xcode.sh --check  does this Mac have it? (exit 0)
#
# To move to a new Xcode, install it on the release Mac and change the file.
set -euo pipefail
cd "$(dirname "$0")/../.."
PINNED=$(sed -n 's/^build=//p' scripts/ci/xcode-version)
[[ -n "$PINNED" ]] || { echo "scripts/ci/xcode-version names no build." >&2; exit 1; }

if [[ "${1:-}" == "--check" ]]; then
  here=$(xcodebuild -version | sed -n 's/^Build version //p')
  [[ "$here" == "$PINNED" ]] && exit 0
  echo "This Mac has Xcode build $here, CI tests with $PINNED (scripts/ci/xcode-version)." >&2
  exit 1
fi

for app in /Applications/Xcode*.app; do
  build=$(/usr/libexec/PlistBuddy -c "Print :ProductBuildVersion" "$app/Contents/version.plist" 2>/dev/null || true)
  if [[ "$build" == "$PINNED" ]]; then
    echo "DEVELOPER_DIR=$app/Contents/Developer" >> "${GITHUB_ENV:-/dev/stdout}"
    echo "Xcode build $PINNED: $app"
    exit 0
  fi
done
echo "No Xcode with build $PINNED on this machine. It has:" >&2
ls -d /Applications/Xcode*.app >&2
exit 1
