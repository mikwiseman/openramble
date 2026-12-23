#!/bin/bash
# Records with the real microphone of a phone or an emulator, faster than it
# opens, and on an emulator also while calls come and go, while another app has
# the microphone, in the dark, with the voice keyboard in another app, and when
# Android ends the app in the middle. It uses the test build and leaves nothing
# behind.
#
#     (cd apps/android && ./gradlew -PopenramblePhoneTest=RealMicrophone assembleDebug assembleDebugAndroidTest)
#     ./scripts/test-android-microphone.sh [folder with the apks] [case...]
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APKS="${1:-$ROOT/apps/android/app/build/outputs/apk}"
shift || true
APP=is.waiwai.dictation.dev
TEST="$APP.test/com.waiwai.openramble.RealMicrophone"
OUT="$(mktemp)"
CALLER=5550100

while IFS= read -r apk; do adb install -r -g -t "$apk" > /dev/null; done < <(find "$APKS" -name '*.apk')

runs() {
  adb logcat -b crash -c
  adb shell am instrument -w ${KEEP:+-e keep yes} "$@" "$TEST" | tee "$OUT" /dev/stderr | grep "INSTRUMENTATION_CODE: -1" > /dev/null && return
  adb logcat -b crash -d -v brief | head -60 >&2
  return 1
}

# Does $1 as soon as the recording runs that the rest of the line asks for.
while_it() {
  : > "$OUT"
  (
    until grep -q "MICROPHONE records" "$OUT"; do sleep 0.2; done
    sleep 6
    "$1"
  ) > /dev/null 2>&1 &
  local events=$! result=0
  shift
  runs "$@" || result=1
  kill "$events" 2> /dev/null || true
  hang_up
  return "$result"
}

rings() { adb emu gsm call "$CALLER" > /dev/null; }
is_answered() { adb shell input keyevent KEYCODE_CALL; }
hang_up() { adb emu gsm cancel "$CALLER" > /dev/null 2>&1 || true; }

declined_call() { rings; sleep 8; hang_up; }
short_call() { rings; sleep 4; is_answered; sleep 10; hang_up; }
long_call() { rings; sleep 4; is_answered; sleep 60; hang_up; }
other_app() { adb shell am start -n "$APP.test/com.waiwai.openramble.OtherApp" --ei seconds 10; }
dark() { adb shell input keyevent KEYCODE_SLEEP; sleep 62; adb shell input keyevent KEYCODE_WAKEUP; adb shell wm dismiss-keyguard; }
killed() { other_app; sleep 5; adb shell am force-stop "$APP"; }
nothing() { :; }
hidden() { adb shell input keyevent "$KEY"; }
to_our_keyboard() {
  local keyboard="$APP/com.waiwai.openramble.system.OpenRambleImeService"
  adb shell settings put secure show_ime_with_hard_keyboard 1
  adb shell ime enable "$keyboard" > /dev/null
  adb shell ime set "$keyboard" > /dev/null
}

try() {
  echo "--- $1"
  case "$1" in
    taps) runs ;;
    declined) while_it declined_call -e only whole -e seconds 25 ;;
    short) while_it short_call -e only goes-on -e seconds 35 ;;
    other) while_it other_app -e only goes-on -e seconds 25 ;;
    long) while_it long_call -e only ends -e seconds 80 ;;
    dark) while_it dark -e only whole -e seconds 75 ;;
    during)
      rings; sleep 4; is_answered; sleep 3
      while_it nothing -e only fails -e seconds 5
      ;;
    typed)
      to_our_keyboard
      adb shell settings put system screen_off_timeout 15000
      local result=0
      while_it nothing -e only typed -e seconds 30 || result=1
      adb shell settings put system screen_off_timeout 600000
      adb shell input keyevent KEYCODE_WAKEUP
      adb shell wm dismiss-keyguard
      return "$result"
      ;;
    back | home | lock)
      to_our_keyboard
      case "$1" in back) KEY=KEYCODE_BACK ;; home) KEY=KEYCODE_HOME ;; lock) KEY=KEYCODE_SLEEP ;; esac
      local result=0
      while_it hidden -e only hidden -e seconds 15 || result=1
      adb shell input keyevent KEYCODE_WAKEUP
      adb shell wm dismiss-keyguard
      return "$result"
      ;;
    killed)
      while_it killed -e only killed -e seconds 60 || true
      runs -e only afterwards -e seconds 5
      ;;
  esac
}

if [[ $# == 0 ]]; then
  set -- taps
  [[ "$(adb get-serialno)" != emulator-* ]] || set -- taps declined short other long dark during killed typed back home lock
fi
failed=()
for name in "$@"; do try "$name" || failed+=("$name"); done
rm -f "$OUT"
[[ ${#failed[@]} == 0 ]] || { echo "FAIL: ${failed[*]}" >&2; exit 1; }
