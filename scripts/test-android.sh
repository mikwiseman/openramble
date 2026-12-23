#!/bin/bash
# Builds the Android native library (when missing or --rebuild-native is passed),
# runs all Android JUnit tests, builds the debug APK and its speed test, and checks network + token gates.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

if [[ "${1:-}" == "--rebuild-native" ]] || [[ ! -f apps/android/app/src/main/jniLibs/arm64-v8a/libopenramble_android.so ]]; then
  ./scripts/build-android-native.sh all
fi

./scripts/generate-tokens.py --check
./scripts/check-network-surface.sh
cmp THIRD_PARTY_LICENSES.md apps/android/app/src/main/assets/THIRD_PARTY_LICENSES.md

(
  cd apps/android/native
  # DevicesTest.kt loads the library that `cargo build` leaves for this computer.
  cargo build
  cargo test
)

export ANDROID_HOME="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-$HOME/Library/Android/sdk}}"
if [[ -z "${JAVA_HOME:-}" && -d /opt/homebrew/opt/openjdk@17/libexec/openjdk.jdk/Contents/Home ]]; then
  export JAVA_HOME=/opt/homebrew/opt/openjdk@17/libexec/openjdk.jdk/Contents/Home
fi

(
  cd apps/android
  echo "sdk.dir=$ANDROID_HOME" > local.properties
  ./gradlew testDebugUnitTest assembleDebug assembleDebugAndroidTest --no-daemon
)
