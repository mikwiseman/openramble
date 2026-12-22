#!/bin/bash
# Builds and verifies the signed Android App Bundle (app-release.aab) and release APK.
# Uses ~/.openramble/android-upload.jks and ~/.openramble/android-upload-password (mode 0600).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

KEYSTORE="${OPENRAMBLE_KEYSTORE:-$HOME/.openramble/android-upload.jks}"
PASS_FILE="${OPENRAMBLE_KEYSTORE_PASSWORD_FILE:-$HOME/.openramble/android-upload-password}"
ALIAS="${OPENRAMBLE_KEY_ALIAS:-openramble}"

if [[ ! -f "$KEYSTORE" || ! -f "$PASS_FILE" ]]; then
  echo "Missing Android upload keystore ($KEYSTORE) or password file ($PASS_FILE)." >&2
  exit 1
fi

export OPENRAMBLE_KEYSTORE="$KEYSTORE"
export OPENRAMBLE_KEYSTORE_PASSWORD="$(cat "$PASS_FILE")"
export OPENRAMBLE_KEY_ALIAS="$ALIAS"
export OPENRAMBLE_KEY_PASSWORD="$OPENRAMBLE_KEYSTORE_PASSWORD"

./scripts/build-android-native.sh all
./scripts/generate-tokens.py --check
./scripts/check-network-surface.sh

(
  cd apps/android/native
  # Some of the app's tests load the library that `cargo build` leaves for this
  # computer, and are skipped without it.
  cargo build
  cargo test
)

export ANDROID_HOME="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-$HOME/Library/Android/sdk}}"
if [[ -z "${JAVA_HOME:-}" && -d /opt/homebrew/opt/openjdk@17/libexec/openjdk.jdk/Contents/Home ]]; then
  export JAVA_HOME=/opt/homebrew/opt/openjdk@17/libexec/openjdk.jdk/Contents/Home
fi
export PATH="$JAVA_HOME/bin:$PATH"

(
  cd apps/android
  echo "sdk.dir=$ANDROID_HOME" > local.properties
  ./gradlew testDebugUnitTest bundleRelease assembleRelease --no-daemon "$@"
)

AAB="$ROOT/apps/android/app/build/outputs/bundle/release/app-release.aab"
APK="$ROOT/apps/android/app/build/outputs/apk/release/app-release.apk"

# Play upload certificates are self-signed. Verify against the expected
# keystore alias rather than the JDK's public CA list.
jarsigner -verify -strict -keystore "$KEYSTORE" -storepass:file "$PASS_FILE" "$AAB" "$ALIAS" >/dev/null
echo "✓ Signed AAB verified: $AAB ($(du -h "$AAB" | awk '{print $1}'))"
echo "✓ Signed APK ready:    $APK ($(du -h "$APK" | awk '{print $1}'))"
