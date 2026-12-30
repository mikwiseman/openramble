#!/bin/sh
# Builds "Three Microphones.app" into the folder given, or ~/.openramble/three-mics.
# With a plan.json from played/make.py as the second word: "Three Microphones Alone.app", in which nobody reads.
# With the word whispers: "Three Microphones Whispers.app", a short round for the camera, all in quiet.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
out=${1:-"$HOME/.openramble/three-mics"}
plan='' reading='' name="Three Microphones"
case ${2:-} in
    '') ;;
    whispers) reading=whispers name="$name Whispers" ;;
    *) plan=$2 name="$name Alone" ;;
esac
app="$out/$name.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
if [ -n "$plan" ]; then cp "$plan" "$app/Contents/Resources/plan.json"; fi
# shellcheck disable=SC2086
swiftc -O -warnings-as-errors -target "${ARCH:-$(uname -m)}-apple-macosx14.0" ${SWIFTC_FLAGS:-} -parse-as-library "$here/ThreeMicrophones.swift" "$here/Played.swift" -o "$app/Contents/MacOS/ThreeMicrophones"
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>ThreeMicrophones</string>
<key>CFBundleIdentifier</key><string>is.waiwai.three-microphones-test</string>
<key>CFBundleName</key><string>$name</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>3</string>
<key>CFBundleVersion</key><string>3</string>
<key>Reading</key><string>$reading</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSCameraReactionEffectGesturesEnabledDefault</key><false/>
<key>NSCameraUsageDescription</key><string>It films your lips while you read. The films stay on this Mac.</string>
<key>NSMicrophoneUsageDescription</key><string>It records the sentences. The recordings stay on this Mac.</string>
</dict></plist>
PLIST
codesign --force --sign - "$app"
echo "$app"
