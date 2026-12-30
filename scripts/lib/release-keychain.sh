#!/bin/bash
# Non-interactive Developer ID keychain for release builds.
#
# The keychain is deliberately separate from login.keychain: release scripts
# can unlock it from a mode-0600 file without a SecurityAgent prompt, while
# ordinary applications keep using the user's normal keychain.

RELEASE_KEYCHAIN_PATH="${RELEASE_KEYCHAIN_PATH:-$HOME/.openramble/release.keychain-db}"
RELEASE_KEYCHAIN_PASSWORD_PATH="${RELEASE_KEYCHAIN_PASSWORD_PATH:-$HOME/.openramble/release-keychain-password}"
SECURITY_BIN="${SECURITY_BIN:-security}"
RELEASE_KEYCHAIN_ACTIVE=0
CODESIGN_KEYCHAIN_ARGS=()
XCODE_KEYCHAIN_SIGN_ARGS=()

release_keychain_error() {
  printf 'Release keychain: %s\n' "$1" >&2
  return 1
}

release_keychain_mode() {
  stat -f '%Lp' "$1"
}

ensure_release_keychain_in_search_list() {
  local line keychain found=0
  local -a keychains
  keychains=()

  while IFS= read -r line; do
    keychain="${line#*\"}"
    keychain="${keychain%\"*}"
    [[ -n "$keychain" ]] || continue
    [[ "$keychain" == "$RELEASE_KEYCHAIN_PATH" ]] && found=1
    keychains+=("$keychain")
  done < <("$SECURITY_BIN" list-keychains -d user)

  if [[ "$found" == "0" ]]; then
    "$SECURITY_BIN" list-keychains -d user -s \
      "$RELEASE_KEYCHAIN_PATH" "${keychains[@]}"
  fi
}

# Prints the fingerprint of the certificate to sign with: of the valid ones that $1 names, the
# one that ends last. $1 is a name, a fingerprint, or empty for any Developer ID. $2 is the
# keychain, or nothing for all that are open. Every year a new certificate has the name of the
# one before it, and codesign signs nothing with a name that fits two.
signing_certificate() {
  python3 - "$SECURITY_BIN" "$@" <<'PY'
import hashlib, re, ssl, subprocess, sys

security, wanted, *keychain = sys.argv[1:]


def said(*command, **more):
    return subprocess.run(command, check=True, stdout=subprocess.PIPE, text=True, **more).stdout


valid = re.findall(r'([0-9A-F]{40}) "(.+)"', said(security, "find-identity", "-v", "-p", "codesigning", *keychain))
fitting = {mark for mark, name in valid
           if wanted in (mark, name) or not wanted and name.startswith("Developer ID Application:")}
ends = {}
for text in re.findall("-----BEGIN CERTIFICATE-----.+?-----END CERTIFICATE-----",
                       said(security, "find-certificate", "-a", "-p", *keychain), re.S):
    mark = hashlib.sha1(ssl.PEM_cert_to_DER_cert(text)).hexdigest().upper()
    if mark in fitting:
        ends[mark] = said("openssl", "x509", "-noout", "-enddate", input=text).strip().partition("=")[2]
if not ends:
    sys.exit(f"No valid certificate to sign with: {wanted or 'Developer ID Application'}")
chosen = max(ends, key=lambda mark: ssl.cert_time_to_seconds(ends[mark]))
print(f"→ Signing with the certificate {chosen[:8]}…, which ends {ends[chosen]}", file=sys.stderr)
print(chosen)
PY
}

load_release_keychain() {
  local password

  RELEASE_KEYCHAIN_ACTIVE=0
  CODESIGN_KEYCHAIN_ARGS=()
  XCODE_KEYCHAIN_SIGN_ARGS=()

  if [[ ! -e "$RELEASE_KEYCHAIN_PATH" && ! -e "$RELEASE_KEYCHAIN_PASSWORD_PATH" ]]; then
    [[ -n "${DEVELOPER_ID:-}" ]] || return 0
    DEVELOPER_ID=$(signing_certificate "$DEVELOPER_ID") \
      || release_keychain_error "nothing to sign with in the login keychain." || return 1
    return 0
  fi

  [[ -f "$RELEASE_KEYCHAIN_PATH" ]] \
    || release_keychain_error "no $RELEASE_KEYCHAIN_PATH." || return 1
  [[ -f "$RELEASE_KEYCHAIN_PASSWORD_PATH" ]] \
    || release_keychain_error "no $RELEASE_KEYCHAIN_PASSWORD_PATH." || return 1
  [[ "$(release_keychain_mode "$RELEASE_KEYCHAIN_PATH")" == "600" ]] \
    || release_keychain_error "$RELEASE_KEYCHAIN_PATH must have mode 0600." || return 1
  [[ "$(release_keychain_mode "$RELEASE_KEYCHAIN_PASSWORD_PATH")" == "600" ]] \
    || release_keychain_error "$RELEASE_KEYCHAIN_PASSWORD_PATH must have mode 0600." || return 1

  IFS= read -r password < "$RELEASE_KEYCHAIN_PASSWORD_PATH"
  [[ -n "$password" ]] \
    || release_keychain_error "password file is empty." || return 1

  "$SECURITY_BIN" unlock-keychain -p "$password" "$RELEASE_KEYCHAIN_PATH" \
    || release_keychain_error "Failed to release keychain." || return 1
  ensure_release_keychain_in_search_list \
    || release_keychain_error "Failed to add keychain to search list." || return 1

  DEVELOPER_ID=$(signing_certificate "${DEVELOPER_ID:-}" "$RELEASE_KEYCHAIN_PATH") \
    || release_keychain_error "nothing to sign with in the release keychain." || return 1

  RELEASE_KEYCHAIN_ACTIVE=1
  CODESIGN_KEYCHAIN_ARGS=(--keychain "$RELEASE_KEYCHAIN_PATH")
  XCODE_KEYCHAIN_SIGN_ARGS=(OTHER_CODE_SIGN_FLAGS="--keychain $RELEASE_KEYCHAIN_PATH")
}
