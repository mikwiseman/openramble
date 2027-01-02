#!/usr/bin/env bash
#
# Builds "Voices for Ramble.app", the recording app for a Mac, or either of
# the filmed rounds, each with papers of its own.
#
#   ./apps/voices-mac/build.sh OUT [PLACE.json]
#   ROUND=whisper ./apps/voices-mac/build.sh OUT [PLACE.json]
#   ROUND=talk ./apps/voices-mac/build.sh OUT [PLACE.json]
#
# Without PLACE.json the app is a try and opens on this Mac alone. With it, the file
# that web/voices/lay.mjs takes, it is for real people: signed with the release keychain
# or DEVELOPER_ID, notarized as Ramble is, and packed beside the app as a ZIP that
# opens on any Mac.
#
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
OUT="${1:?where to}"
if [[ "${ROUND:-}" == talk ]]; then
  NAME="Talk Round" KIND=Filmed PLIST="$HERE/Talk.plist" SOUND=
elif [[ "${ROUND:-}" == whisper ]]; then
  NAME="Whisper Round" KIND=Filmed PLIST="$HERE/Whisper.plist" SOUND=colleagues
else
  NAME="Voices for Ramble" KIND=Voices PLIST="$HERE/Info.plist" SOUND=goose
fi
APP="$OUT/$NAME.app"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

if [[ -n "${2:-}" ]]; then
  # What can be missing is missed before the long part.
  # shellcheck source=../../scripts/lib/release-keychain.sh
  source "$ROOT/scripts/lib/release-keychain.sh"
  # shellcheck source=../../scripts/lib/notary-credentials.sh
  source "$ROOT/scripts/lib/notary-credentials.sh"
  load_release_keychain
  : "${DEVELOPER_ID:?an app for others needs a Developer ID}"
  load_notary_credentials
fi

[[ -z "$SOUND" || -f "$ROOT/web/voices/sounds/$SOUND.mp3" ]] || "$ROOT/scripts/voices-sounds.sh"
swift build --package-path "$HERE" -c release --arch arm64 --arch x86_64 --product Voices
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$(swift build --package-path "$HERE" -c release --arch arm64 --arch x86_64 --show-bin-path)/Voices" "$APP/Contents/MacOS/Voices"
cp "$PLIST" "$APP/Contents/Info.plist"
# Whisper is in English only. Talk has its own camera permission in Russian.
if [[ $KIND == Voices ]]; then
  cp -R "$HERE/en.lproj" "$HERE/ru.lproj" "$APP/Contents/Resources/"
elif [[ ${ROUND:-} == talk ]]; then
  cp -R "$HERE/en.lproj" "$HERE/Talk/ru.lproj" "$APP/Contents/Resources/"
fi
ICONS="$WORK/icon.iconset"
mkdir "$ICONS"
for size in 16 32 128 256 512; do
  sips -z $size $size "$HERE/icon.png" --out "$ICONS/icon_${size}x$size.png" >/dev/null
  sips -z $((size * 2)) $((size * 2)) "$HERE/icon.png" --out "$ICONS/icon_${size}x$size@2x.png" >/dev/null
done
iconutil --convert icns "$ICONS" --output "$APP/Contents/Resources/icon.icns"
node "$ROOT/web/voices/lay.mjs" "$APP/Contents/Resources/pages" "${@:2}"
# Only Whisper needs the two voices. Talk plays nothing.
[[ $KIND == Voices ]] || find "$APP/Contents/Resources/pages/sounds" -name '*.mp3' ! -name "$SOUND.mp3" -delete
SIGN=(codesign --force --options runtime --entitlements "$HERE/$KIND.entitlements")
if [[ -z "${2:-}" ]]; then
  "${SIGN[@]}" --sign - "$APP"
  echo "$APP"
  exit
fi
"${SIGN[@]}" ${CODESIGN_KEYCHAIN_ARGS[@]+"${CODESIGN_KEYCHAIN_ARGS[@]}"} --timestamp --sign "$DEVELOPER_ID" "$APP"
ditto -c -k --keepParent "$APP" "$WORK/app.zip"
xcrun notarytool submit "$WORK/app.zip" "${NOTARY_ARGS[@]}" --wait --timeout 30m
# There is something to staple only if Apple said yes.
xcrun stapler staple "$APP"
spctl --assess --type execute --verbose=2 "$APP"
ZIP="$OUT/${NAME// /-}.zip"
ditto -c -k --keepParent "$APP" "$ZIP"
echo "$ZIP"
