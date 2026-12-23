#!/bin/bash
# Opens the Android test build on a phone or an emulator as a person does:
# first as it was installed, then with its widget on the home screen. The unit
# tests never start the app itself, and an app that dies at its start cannot
# even be opened to report it.
#
#     (cd apps/android && ./gradlew -PopenramblePhoneTest=PlacedWidget assembleDebug assembleDebugAndroidTest)
#     ./scripts/test-android-start.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APKS="${1:-$ROOT/apps/android/app/build/outputs/apk}"
APP=is.waiwai.dictation.dev

opens() {
  adb shell am force-stop "$APP"
  adb logcat -b crash -c
  adb shell am start -W -n "$APP/com.waiwai.openramble.MainActivity" > /dev/null
  sleep 8
  local crash
  crash="$(adb logcat -b crash -d -v brief | grep -v '^-' || true)"
  if [[ -n "$crash" ]] || ! adb shell pidof "$APP" > /dev/null; then
    head -40 <<< "$crash"
    echo "FAIL: the app does not stay open $1" >&2
    return 1
  fi
  echo "OK: the app stays open $1"
}

while IFS= read -r apk; do adb install -r -g -t "$apk" > /dev/null; done < <(find "$APKS" -name '*.apk')
opens "as it was installed"

adb shell appwidget grantbind --package "$APP" --user 0
adb shell am instrument -w "$APP.test/com.waiwai.openramble.PlacedWidget" | tee /dev/stderr | grep -q "INSTRUMENTATION_CODE: -1"
opens "with its widget on the home screen"
