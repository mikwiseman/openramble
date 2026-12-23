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

said="$(adb shell am instrument -w "$TEST" | tee /dev/stderr)"
grep -q "INSTRUMENTATION_CODE: -1" <<< "$said"

[[ "$(adb get-serialno)" == emulator-* ]] || exit 0
(
  sleep 12
  adb emu gsm call 5550100
  sleep 4
  adb shell input keyevent KEYCODE_CALL
) > /dev/null 2>&1 &
said="$(adb shell am instrument -w -e only call "$TEST" | tee /dev/stderr)"
adb emu gsm cancel 5550100 > /dev/null
grep -q "INSTRUMENTATION_CODE: -1" <<< "$said"
