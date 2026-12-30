#!/bin/bash

set -euo pipefail

REPOSITORY_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
TEST_DIRECTORY="$(mktemp -d)"

cleanup() {
  local exit_code=$?
  find "$TEST_DIRECTORY" -type f -delete 2>/dev/null || true
  find "$TEST_DIRECTORY" -depth -type d -delete 2>/dev/null || true
  exit "$exit_code"
}
trap cleanup EXIT

fail_test() {
  printf 'FAIL: %s\n' "$1" >&2
  exit 1
}

KEYCHAIN="$TEST_DIRECTORY/release.keychain-db"
PASSWORD_FILE="$TEST_DIRECTORY/release-keychain-password"
SECURITY_LOG="$TEST_DIRECTORY/security.log"
SECURITY_MOCK="$TEST_DIRECTORY/security"
NAME="Developer ID Application: WaiWai, LLC (R4A779QVVY)"

# Certificates of one team all have the same name. The old one stands first in the keychain,
# the one that ends last of all lacks its private key, so macOS doesn't call it valid.
certificate() {
  openssl req -x509 -newkey rsa:2048 -nodes -keyout /dev/null -subj "/CN=$NAME" -days "$1" 2>/dev/null
}
fingerprint() {
  openssl x509 -noout -fingerprint -sha1 | sed 's/.*=//; s/://g'
}
OLD=$(certificate 30)
NEW=$(certificate 365)
printf '%s\n' "$OLD" "$NEW" "$(certificate 900)" > "$TEST_DIRECTORY/certificates.pem"
OLD_FINGERPRINT=$(fingerprint <<< "$OLD")
NEW_FINGERPRINT=$(fingerprint <<< "$NEW")

printf 'encrypted-keychain-fixture' > "$KEYCHAIN"
printf 'non-secret-test-password' > "$PASSWORD_FILE"
chmod 600 "$KEYCHAIN" "$PASSWORD_FILE"

cat > "$SECURITY_MOCK" <<'MOCK'
#!/bin/bash
set -euo pipefail
printf '%s\n' "$*" >> "$SECURITY_LOG"
case "$1" in
  unlock-keychain)
    exit 0
    ;;
  list-keychains)
    if [[ "$*" != *" -s "* ]]; then
      printf '    "%s"\n' "$LOGIN_KEYCHAIN"
    fi
    ;;
  find-identity)
    printf '  1) %s "%s"\n' "$OLD_FINGERPRINT" "$NAME" "$NEW_FINGERPRINT" "$NAME"
    printf '     2 valid identities found\n'
    ;;
  find-certificate)
    cat "$TEST_DIRECTORY/certificates.pem"
    ;;
  *)
    exit 64
    ;;
esac
MOCK
chmod +x "$SECURITY_MOCK"

export SECURITY_LOG LOGIN_KEYCHAIN="$TEST_DIRECTORY/login.keychain-db"
export NAME OLD_FINGERPRINT NEW_FINGERPRINT TEST_DIRECTORY
RELEASE_KEYCHAIN_PATH="$KEYCHAIN"
RELEASE_KEYCHAIN_PASSWORD_PATH="$PASSWORD_FILE"
SECURITY_BIN="$SECURITY_MOCK"
DEVELOPER_ID=""

# shellcheck source=../lib/release-keychain.sh
source "$REPOSITORY_ROOT/scripts/lib/release-keychain.sh"
load_release_keychain || fail_test "valid release keychain was rejected"

[[ "$RELEASE_KEYCHAIN_ACTIVE" == "1" ]] \
  || fail_test "release keychain was not activated"
[[ "$DEVELOPER_ID" == "$NEW_FINGERPRINT" ]] \
  || fail_test "of two certificates with one name, the one that ends last was not chosen"
[[ "${CODESIGN_KEYCHAIN_ARGS[*]}" == "--keychain $KEYCHAIN" ]] \
  || fail_test "codesign keychain arguments are wrong"
[[ "${XCODE_KEYCHAIN_SIGN_ARGS[*]}" == "OTHER_CODE_SIGN_FLAGS=--keychain $KEYCHAIN" ]] \
  || fail_test "Xcode keychain arguments are wrong"
grep -Fq "unlock-keychain -p non-secret-test-password $KEYCHAIN" "$SECURITY_LOG" \
  || fail_test "release keychain was not unlocked"
grep -Fq "list-keychains -d user -s $KEYCHAIN $LOGIN_KEYCHAIN" "$SECURITY_LOG" \
  || fail_test "release keychain was not added to the search list"

chmod 644 "$PASSWORD_FILE"
if load_release_keychain >/dev/null 2>&1; then
  fail_test "insecure password-file permissions were accepted"
fi

# Without a release keychain the login keychain signs. codesign signs nothing there with a
# name that fits two certificates.
rm "$KEYCHAIN" "$PASSWORD_FILE"
DEVELOPER_ID="$NAME"
load_release_keychain || fail_test "the login keychain was rejected"
[[ "$RELEASE_KEYCHAIN_ACTIVE" == "0" && "$DEVELOPER_ID" == "$NEW_FINGERPRINT" ]] \
  || fail_test "the login keychain signs with a name instead of the certificate that ends last"
DEVELOPER_ID="$OLD_FINGERPRINT"
load_release_keychain || fail_test "a certificate chosen by hand was rejected"
[[ "$DEVELOPER_ID" == "$OLD_FINGERPRINT" ]] \
  || fail_test "a certificate chosen by hand was replaced"
DEVELOPER_ID="Developer ID Application: Somebody Else (0000000000)"
if load_release_keychain >/dev/null 2>&1; then
  fail_test "a certificate that is not there was accepted"
fi

printf 'PASS: autonomous release keychain\n'
