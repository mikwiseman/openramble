#!/usr/bin/env bash
#
# Builds "Voices for Ramble.app", the recording app for a Mac, or "Whisper
# Round.app", which has papers and a camera of its own.
#
#   ./apps/voices-mac/build.sh OUT [PLACE.json]
#   ROUND=whisper ./apps/voices-mac/build.sh OUT [PLACE.json]
#
# PLACE.json is what web/voices/lay.mjs takes: without it the app is a try. The
# app is signed for this Mac alone, or with IDENTITY, a Developer ID, for others,
# who can open it once Apple has notarized it.
#
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
OUT="${1:?where to}"
if [[ "${ROUND:-}" == whisper ]]; then
  NAME="Whisper Round" KIND=Whisper PLIST="$HERE/Whisper.plist"
else
  NAME="Voices for Ramble" KIND=Voices PLIST="$HERE/Info.plist"
fi
APP="$OUT/$NAME.app"

[[ -f "$ROOT/web/voices/sounds/goose.mp3" && -f "$ROOT/web/voices/sounds/colleagues.mp3" ]] || "$ROOT/scripts/voices-sounds.sh"
swift build --package-path "$HERE" -c release --arch arm64 --arch x86_64 --product Voices
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$(swift build --package-path "$HERE" -c release --arch arm64 --arch x86_64 --show-bin-path)/Voices" "$APP/Contents/MacOS/Voices"
cp "$PLIST" "$APP/Contents/Info.plist"
# The round is in English only, and says everything in its Info.plist.
[[ $KIND == Whisper ]] || cp -R "$HERE/en.lproj" "$HERE/ru.lproj" "$APP/Contents/Resources/"
ICONS="$(mktemp -d)/icon.iconset"
mkdir "$ICONS"
for size in 16 32 128 256 512; do
  sips -z $size $size "$HERE/icon.png" --out "$ICONS/icon_${size}x$size.png" >/dev/null
  sips -z $((size * 2)) $((size * 2)) "$HERE/icon.png" --out "$ICONS/icon_${size}x$size@2x.png" >/dev/null
done
iconutil --convert icns "$ICONS" --output "$APP/Contents/Resources/icon.icns"
node "$ROOT/web/voices/lay.mjs" "$APP/Contents/Resources/pages" "${@:2}"
# The round plays nothing but the two who talk.
[[ $KIND == Voices ]] || find "$APP/Contents/Resources/pages/sounds" -name '*.mp3' ! -name colleagues.mp3 -delete
codesign --force --options runtime --entitlements "$HERE/$KIND.entitlements" --sign "${IDENTITY:--}" "$APP"
echo "$APP"
