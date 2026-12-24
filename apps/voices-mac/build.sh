#!/usr/bin/env bash
#
# Builds "Voices for Ramble.app", the recording app for a Mac.
#
#   ./apps/voices-mac/build.sh OUT [PLACE.json]
#
# PLACE.json is what web/voices/lay.mjs takes: without it the app is a try. The
# app is signed for this Mac alone, or with IDENTITY, a Developer ID, for others,
# who can open it once Apple has notarized it.
#
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
OUT="${1:?where to}"
APP="$OUT/Voices for Ramble.app"

[[ -f "$ROOT/web/voices/sounds/song-1.mp3" ]] || "$ROOT/scripts/voices-sounds.sh"
swift build --package-path "$HERE" -c release --arch arm64 --arch x86_64 --product Voices
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$(swift build --package-path "$HERE" -c release --arch arm64 --arch x86_64 --show-bin-path)/Voices" "$APP/Contents/MacOS/Voices"
cp "$HERE/Info.plist" "$APP/Contents/Info.plist"
cp -R "$HERE/en.lproj" "$HERE/ru.lproj" "$APP/Contents/Resources/"
ICONS="$(mktemp -d)/icon.iconset"
mkdir "$ICONS"
for size in 16 32 128 256 512; do
  sips -z $size $size "$HERE/icon.png" --out "$ICONS/icon_${size}x$size.png" >/dev/null
  sips -z $((size * 2)) $((size * 2)) "$HERE/icon.png" --out "$ICONS/icon_${size}x$size@2x.png" >/dev/null
done
iconutil --convert icns "$ICONS" --output "$APP/Contents/Resources/icon.icns"
node "$ROOT/web/voices/lay.mjs" "$APP/Contents/Resources/pages" "${@:2}"
codesign --force --options runtime --entitlements "$HERE/Voices.entitlements" --sign "${IDENTITY:--}" "$APP"
echo "$APP"
