#!/bin/bash
# Records with the real microphone of a phone or an emulator, faster than it
# opens, and on an emulator also while a call comes in. It uses the test build
# and leaves nothing behind.
#
#     (cd apps/android && ./gradlew -PopenramblePhoneTest=RealMicrophone assembleDebug assembleDebugAndroidTest)
#     ./scripts/test-android-microphone.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APKS="${1:-$ROOT/apps/android/app/build/outputs/apk}"
TEST=is.waiwai.dictation.dev.test/com.waiwai.openramble.RealMicrophone

while IFS= read -r apk; do adb install -r -g -t "$apk" > /dev/null; done < <(find "$APKS" -name '*.apk')

runs() {
  adb logcat -b crash -c
  adb shell am instrument -w "$@" "$TEST" | tee /dev/stderr | grep "INSTRUMENTATION_CODE: -1" > /dev/null && return
  adb logcat -b crash -d -v brief | head -60 >&2
  return 1
}

runs

[[ "$(adb get-serialno)" == emulator-* ]] || exit 0
(
  sleep 12
  adb emu gsm call 5550100
  sleep 4
  adb shell input keyevent KEYCODE_CALL
) > /dev/null 2>&1 &
trap 'adb emu gsm cancel 5550100 > /dev/null' EXIT
runs -e only call
