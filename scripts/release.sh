#!/bin/bash
# Release: image, update signature, write to appcast.
#
# Sparkle updates are verified by the EdDSA signature - the application will only deliver
# the image that is signed with your key. The private key is not included in the repository
# never hits: it is a separate file, the path is passed to a variable
# SPARKLE_KEY_PATH.
#
# On the release machine, run scripts/bootstrap-release-secrets.sh once.
# The Sparkle key for this product is never regenerated.
#
# Run:
#   SPARKLE_KEY_PATH=~/.openramble/sparkle-key \
#   ./scripts/release.sh
#
# The default notarization reads ~/.appstoreconnect/config.json. Explicit
# NOTARY_KEY/NOTARY_KEY_ID/NOTARY_ISSUER or NOTARY_PROFILE are supported,
# but the two authentication methods cannot be mixed.
#
# Step by step - docs/release.md.

set -euo pipefail
cd "$(dirname "$0")/.."

APP_NAME="OpenRamble"
APPCAST="docs/appcast.xml"
NOTES_DIR="docs/release-notes"
EXPECTED_BUNDLE_ID="is.waiwai.dictation"
EXPECTED_FEED_URL="https://mikwiseman.github.io/openramble/appcast.xml"
EXPECTED_PUBLIC_KEY="9ATQM2BrR8XItn19YR1bHKzPn32SZ2oiyJb3dbqaJOI="
EXPECTED_MIN_OS="14.0"
# Where the images will be located. GitHub releases - regular static from your server
# the product does not have.
DOWNLOAD_BASE="${DOWNLOAD_BASE:-https://github.com/mikwiseman/openramble/releases/download}"
# How many versions to keep in the feed. Nobody needs the old ones: Sparkle looks
# only for the latest.
KEEP_ITEMS=1

SPARKLE_KEY_PATH="${SPARKLE_KEY_PATH:-}"
DEVELOPER_ID="${DEVELOPER_ID:-}"
RELEASE_KEYCHAIN_PATH="${RELEASE_KEYCHAIN_PATH:-$HOME/.openramble/release.keychain-db}"
RELEASE_KEYCHAIN_PASSWORD_PATH="${RELEASE_KEYCHAIN_PASSWORD_PATH:-$HOME/.openramble/release-keychain-password}"
NOTARY_PROFILE="${NOTARY_PROFILE:-}"
NOTARY_KEY="${NOTARY_KEY:-}"
NOTARY_KEY_ID="${NOTARY_KEY_ID:-}"
NOTARY_ISSUER="${NOTARY_ISSUER:-}"
APPSTORECONNECT_CONFIG="${APPSTORECONNECT_CONFIG:-$HOME/.appstoreconnect/config.json}"
SPARKLE_BIN="${SPARKLE_BIN:-}"

fail() {
  echo "" >&2
  echo "$1" >&2
  exit 1
}

# shellcheck source=lib/notary-credentials.sh
source scripts/lib/notary-credentials.sh
# shellcheck source=lib/release-keychain.sh
source scripts/lib/release-keychain.sh

# --- One SHA and confirmed CI -------------------------------------------

[[ -z "$(git status --porcelain)" ]] || fail "Release requires a clean tree."
[[ "$(git branch --show-current)" == "main" ]] || fail "Release is allowed only from main."
git fetch --quiet origin main
HEAD_SHA=$(git rev-parse HEAD)
ORIGIN_SHA=$(git rev-parse origin/main)
[[ "$HEAD_SHA" == "$ORIGIN_SHA" ]] || fail "HEAD does not match origin/main."

assert_release_source_unchanged() {
  local checkpoint="$1"
  [[ "$(git rev-parse HEAD)" == "$HEAD_SHA" ]] \
    || fail "HEAD changed $checkpoint; refusing to publish an artifact from a mixed source snapshot."
  [[ -z "$(git status --porcelain)" ]] \
    || fail "Tracked release inputs changed $checkpoint; restart from a clean tree."
}

# Evidence that this commit was tested, and nothing tested twice.
#
# A job that was green at GitHub leaves a proof for exactly these files, compiler
# and settings, also when it ran on the pull request and the merge changed
# nothing (scripts/ci/proof.py). What has no proof runs here, on the machine about
# to build the artifact, so a slow server holds up a release no longer than the
# tests take.
#
# Two things cannot run here, and this waits for them while GitHub is at it: the
# Intel half of this image ("Intel Mac", a quarter of an hour) and the arithmetic
# of a lesson ("Lesson helper", on Linux). RELEASE_WITHOUT="intel" goes ahead
# without, and is only for the day GitHub has no machine and somebody decided it.
#
# VERIFY=auto does this, VERIFY=local runs here whatever can run here, and
# VERIFY=ci runs nothing here and stops when a proof is missing.
VERIFY="${VERIFY:-auto}"
CAN_RUN_HERE=(network-surface packages mac-core mac-app)

proofs_missing() {
  command -v gh >/dev/null || { echo "gh is not installed." >&2; return 1; }
  python3 scripts/ci/proof.py missing "$HEAD_SHA"
}

[[ "$VERIFY" == "auto" || "$VERIFY" == "local" || "$VERIFY" == "ci" ]] \
  || fail "VERIFY must be auto, local or ci."
MISSING=$(proofs_missing) || fail "GitHub does not say what is proven for $HEAD_SHA."
if [[ "$VERIFY" == "local" ]] || ! ./scripts/ci/xcode.sh --check; then
  # Another Xcode builds another app than the one CI tested.
  MISSING=$(printf '%s\n' "$MISSING" "${CAN_RUN_HERE[@]}" | sort -u)
fi

RUN_HERE=()
for part in "${CAN_RUN_HERE[@]}"; do
  grep -qx "$part" <<<"$MISSING" && RUN_HERE+=("$part")
done
# Sets LEFT to what only GitHub can run and has not finished. Red is the end.
LEFT=""
ask_for_the_rest() {
  local part running=""
  LEFT=""
  for part in intel lesson-helper; do
    grep -qx "$part" <<<"$MISSING" || continue
    [[ " ${RELEASE_WITHOUT:-} " != *" $part "* ]] || continue
    LEFT="$LEFT $part"
  done
  [[ -n "$LEFT" ]] || return 0
  running=$(python3 scripts/ci/proof.py running "$HEAD_SHA") || return 0
  for part in $LEFT; do
    grep -qx "$part" <<<"$running" \
      || fail "Not green at GitHub, and it cannot run here: $part
Look at https://github.com/mikwiseman/openramble/commit/$HEAD_SHA/checks"
  done
}
[[ -z "${RELEASE_WITHOUT:-}" ]] || echo "→ WITHOUT asking for a proof of: $RELEASE_WITHOUT"
ask_for_the_rest

TESTED_MODELS_HERE=0
if [[ ${#RUN_HERE[@]} -eq 0 ]]; then
  echo "→ Every test of this commit was green at GitHub, for exactly these files"
elif [[ "$VERIFY" == "ci" ]]; then
  fail "No proof from CI for $HEAD_SHA: ${RUN_HERE[*]}"
else
  echo "→ No proof yet for ${RUN_HERE[*]}; testing here"
  ./scripts/check.sh "${RUN_HERE[@]}" || fail "The checks did not pass; nothing was released."
  [[ " ${RUN_HERE[*]} " != *" packages "* ]] || TESTED_MODELS_HERE=1
fi

WAITING_SINCE=$(date +%s)
while [[ -n "$LEFT" ]]; do
  # No answer is not a proof: then what was missing still is.
  if ANSWER=$(proofs_missing); then MISSING="$ANSWER"; fi
  ask_for_the_rest
  [[ -n "$LEFT" ]] || break
  (( $(date +%s) - WAITING_SINCE < 45 * 60 )) \
    || fail "GitHub has not finished$LEFT for $HEAD_SHA within 45 minutes."
  echo "→ Waiting for GitHub:$LEFT"
  sleep 60
done

# --- Update signing key -------------------------------------------------

if [[ -z "$SPARKLE_KEY_PATH" ]]; then
  fail "SPARKLE_KEY_PATH is not specified - the file with the Sparkle private key.

If you don't have the key yet:
  ./scripts/bootstrap-release-secrets.sh

A new Sparkle key cannot be generated for this product: installed
copies need exactly the same key. The public half is already in
apps/macos/project.yml as SUPublicEDKey. Recover the permanent key;
never create a replacement."
fi

if [[ ! -f "$SPARKLE_KEY_PATH" ]]; then
  fail "There is no key file: $SPARKLE_KEY_PATH
Restore the previous key: ./scripts/bootstrap-release-secrets.sh"
fi

# --- Sparkle Tools -----------------------------------------------------

# sign_update comes inside the Sparkle package. Xcode unpacks it to
# DerivedData during the first build, so there is no need to install anything separately.
find_sparkle_tool() {
  local tool="$1" pattern candidate
  if [[ -n "$SPARKLE_BIN" ]]; then
    [[ -x "$SPARKLE_BIN/$tool" ]] && { printf '%s' "$SPARKLE_BIN/$tool"; return 0; }
    return 1
  fi
  for pattern in "OpenRamble-*" "*"; do
    for candidate in "$HOME/Library/Developer/Xcode/DerivedData"/$pattern/SourcePackages/artifacts/sparkle/Sparkle/bin/"$tool"; do
      [[ -x "$candidate" ]] && { printf '%s' "$candidate"; return 0; }
    done
  done
  return 1
}

SIGN_UPDATE=$(find_sparkle_tool sign_update) || fail "Couldn't find sign_update.

It's inside the Sparkle package that Xcode unpacks when building:
  ~/Library/Developer/Xcode/DerivedData/OpenRamble-*/SourcePackages/artifacts/sparkle/Sparkle/bin/

Build the application at least once, or specify the path manually:
  SPARKLE_BIN=/path/to/Sparkle/bin ./scripts/release.sh"

# --- Signing and notarization of the application itself ---------------------------------

load_release_keychain || fail "Offline release keychain failed verification."

# An unnotarized Gatekeeper image will not be allowed, and the update will turn into
# Broken application for everyone who installed it. Trial assemblies - separately,
# via scripts/build-dmg.sh.
if [[ -z "$DEVELOPER_ID" ]]; then
  fail "The release is only going to be signed and notarized.

First prepare a standalone keychain:
  ./scripts/bootstrap-release-secrets.sh

Legacy fallback without a separate keychain:
  DEVELOPER_ID=\"Developer ID Application: Name (TEAMID)\"

The default notarization credentials are read from:
  $APPSTORECONNECT_CONFIG

Separate Debug-probe: ./scripts/build-dmg.sh"
fi

if ! load_notary_credentials; then
  fail "Failed to load notarization credentials.

The preferred format is $APPSTORECONNECT_CONFIG with mode 0600:
  key_filepath path to .p8 in ~/.appstoreconnect/private_keys/
  key_id        App Store Connect API Key ID
  issuer_id     App Store Connect API Issuer ID

Alternative: exactly one NOTARY_PROFILE from notarytool store-credentials."
fi

echo "→ Notarization: $NOTARY_AUTH_SOURCE"

# --- Checks before assembly --------------------------------------------------

# "Learn my voice" needs a helper that only a new Xcode can build. After an
# update without it nobody who switched it on gets another lesson, so leaving it
# out is never a side effect of an old Xcode but decided by hand (LESSON_HELPER=0),
# or by the missing clips without which the app offers no lessons.
# shellcheck source=lib/lesson-helper.sh
source scripts/lib/lesson-helper.sh
LESSON_HELPER=$(lesson_helper_wanted)
if [[ "$LESSON_HELPER" == "1" ]]; then
  ./scripts/build-lesson-helper.sh --check || fail "This Mac cannot build the lesson helper."
else
  echo "→ WITHOUT the lesson helper: this version does not offer to learn a voice"
fi

# We take the version from project.yml before building. Then we’ll check it against the collected
# Info.plist, but a description of the changes must be requested earlier: assembly with
# notarization takes minutes, and runs into a missing text file after
# them - wasted time on each release.
PROJECT_YML="apps/macos/project.yml"
yml_value() {
  sed -n "s/^ *$1: *\"\{0,1\}\([^\"]*\)\"\{0,1\} *$/\1/p" "$PROJECT_YML" | head -1
}

MARKETING_VERSION=$(yml_value MARKETING_VERSION)
SHORT_VERSION=$(yml_value CFBundleShortVersionString)
EXPECTED_BUILD=$(yml_value CURRENT_PROJECT_VERSION)
PROJECT_MIN_OS=$(yml_value MACOSX_DEPLOYMENT_TARGET)
PROJECT_FEED_URL=$(yml_value SUFeedURL)
PROJECT_PUBLIC_KEY=$(yml_value SUPublicEDKey)

[[ -n "$MARKETING_VERSION" && -n "$EXPECTED_BUILD" ]] \
  || fail "MARKETING_VERSION or CURRENT_PROJECT_VERSION was not found in $PROJECT_YML"
[[ "$PROJECT_MIN_OS" == "$EXPECTED_MIN_OS" ]] \
  || fail "The release minOS must be $EXPECTED_MIN_OS, got ${PROJECT_MIN_OS:-missing}."
[[ "$PROJECT_FEED_URL" == "$EXPECTED_FEED_URL" ]] \
  || fail "The release feed must remain $EXPECTED_FEED_URL."
[[ "$PROJECT_PUBLIC_KEY" == "$EXPECTED_PUBLIC_KEY" ]] \
  || fail "SUPublicEDKey does not match the permanent key used by installed copies. Recover the existing key; never generate a replacement."

# Two lines about the same version must match: Sparkle shows the person
# CFBundleShortVersionString, and the image name is taken from it.
#
# A reference to the variable is the better of the two spellings and is accepted
# as-is: it cannot diverge, which is the whole point of this check. A literal
# copy can, and did — the two sat at 0.3.4 and 0.3.3 until CI compared them.
if [[ "$SHORT_VERSION" != "\$(MARKETING_VERSION)" \
   && "$MARKETING_VERSION" != "$SHORT_VERSION" ]]; then
  fail "Versions in $PROJECT_YML have diverged:
  MARKETING_VERSION           = $MARKETING_VERSION
  CFBundleShortVersionString  = $SHORT_VERSION
Both strings must be the same, or CFBundleShortVersionString must reference
\$(MARKETING_VERSION)."
fi

NOTES_PATH="$NOTES_DIR/$MARKETING_VERSION.md"
if [[ ! -f "$NOTES_PATH" ]]; then
  mkdir -p "$NOTES_DIR"
  LAST_TAG=$(git describe --tags --abbrev=0 2>/dev/null || true)
  {
    if [[ -n "$LAST_TAG" ]]; then
      git log --no-merges --pretty=format:'- %s' "$LAST_TAG..HEAD"
    else
      git log --no-merges --pretty=format:'- %s'
    fi
  } | grep -vE '^- (chore|docs|test|refactor|wip|ci)[(:]' > "$NOTES_PATH" || true
  echo "" >> "$NOTES_PATH"

  fail "There is no description of the changes - I sketched a draft from the commits:
  $NOTES_PATH

Rewrite it in clear English; everyone offered the update will see it.
Then run the script again. The release stops before the expensive build
and notarization steps."
fi

# The second recognizer for English has not been counted on a Mac yet; see
# scripts/build-dmg.sh. Before the tests, because they take minutes.
[[ ! -e Packages/CohereEar/CohereEar.xcframework && "${WITH_ENGLISH_HELPER:-0}" != "1" ]] \
  || fail "The second recognizer for English is not for the public yet: release from a folder without Packages/CohereEar/CohereEar.xcframework."

# The application links the shared core, and that binary is generated rather
# than committed — so a fresh checkout, which is exactly what a release worktree
# is, does not have it. Built before anything that compiles Swift.
echo "→ Building the shared core for Swift"
FFI_REBUILD=1 ./scripts/build-ffi.sh >/dev/null

echo "→ Checking the network surface"
./scripts/check-network-surface.sh >/dev/null

echo "→ Checking the diagnostics surface"
./scripts/check-diagnostics-surface.sh >/dev/null

# The one thing GitHub's machines leave out: they have no model, so there the
# tests that dictate for real are skipped.
if [[ "$TESTED_MODELS_HERE" == "0" ]]; then
  echo "→ Dictating with the real model"
  # Quiet while it passes, loud when it does not. Sending test output straight
  # to /dev/null once cost two full release cycles: the script exited 1 with no
  # reason anywhere, and the failing assertion was simply gone.
  output=$(mktemp -t openramble-release-test)
  if ! ./scripts/ci/watch-tests.py 600 swift test --package-path Packages/LocalASR >"$output" 2>&1; then
    echo "✗ LocalASR tests failed:"
    grep -E "error:|failed" "$output" | head -20 || true
    tail -40 "$output"
    fail "(full output: $output)"
  fi
  rm -f "$output"
fi

echo "→ Checking runtime without a network"
# The sandboxed recognition proof runs on the packaged CLI in
# smoke-installed-artifact.sh below; only the syscall trace is separate.
./scripts/test-zero-network-trace.sh >/dev/null
assert_release_source_unchanged "before the fresh archive build"

# --- Build the image -------------------------------------------------------------

echo "→ Assembling the image"
DEVELOPER_ID="$DEVELOPER_ID" \
NOTARY_PROFILE="$NOTARY_PROFILE" \
NOTARY_KEY="$NOTARY_KEY" \
NOTARY_KEY_ID="$NOTARY_KEY_ID" \
NOTARY_ISSUER="$NOTARY_ISSUER" \
APPSTORECONNECT_CONFIG="$APPSTORECONNECT_CONFIG" \
RELEASE_KEYCHAIN_PATH="$RELEASE_KEYCHAIN_PATH" \
RELEASE_KEYCHAIN_PASSWORD_PATH="$RELEASE_KEYCHAIN_PASSWORD_PATH" \
REQUIRE_NOTARIZATION=1 \
REQUIRE_OFFLINE_RECOGNITION=1 \
LESSON_HELPER="$LESSON_HELPER" \
./scripts/build-dmg.sh

VERSION="$MARKETING_VERSION"
BUILD="$EXPECTED_BUILD"
MIN_OS="$EXPECTED_MIN_OS"
FEED_URL="$EXPECTED_FEED_URL"
PUBLIC_KEY="$EXPECTED_PUBLIC_KEY"
DMG_PATH="artifacts/dmg/OpenRamble-$MARKETING_VERSION.dmg"
[[ -f "$DMG_PATH" ]] || fail "No image: $DMG_PATH"
[[ -f "$DMG_PATH.sha256" ]] || fail "No build checksum: $DMG_PATH.sha256"
shasum -a 256 -c "$DMG_PATH.sha256" >/dev/null \
  || fail "The DMG no longer matches the checksum produced by this build."

echo "→ Checking the exact mounted release DMG"
EXPECTED_APP_NAME="$APP_NAME" \
EXPECTED_BUNDLE_ID="$EXPECTED_BUNDLE_ID" \
EXPECTED_VERSION="$VERSION" \
EXPECTED_BUILD="$BUILD" \
EXPECTED_MIN_OS="$MIN_OS" \
EXPECTED_FEED_URL="$FEED_URL" \
EXPECTED_PUBLIC_KEY="$PUBLIC_KEY" \
REQUIRE_DEVELOPER_ID=1 \
REQUIRE_OFFLINE_RECOGNITION=1 \
REQUIRE_LESSON_HELPER="$LESSON_HELPER" \
./scripts/smoke-installed-artifact.sh "$DMG_PATH"
assert_release_source_unchanged "after building and verifying the exact DMG"

xcrun stapler validate "$DMG_PATH" >/dev/null \
  || fail "Staple ticket not confirmed for $DMG_PATH."
spctl --assess --type install --verbose=2 "$DMG_PATH" \
  || fail "Gatekeeper does not accept $DMG_PATH."

echo "version $VERSION, build $BUILD, minimum macOS $MIN_OS"

# --- Update signature ------------------------------------------------------

echo "→ I sign the image with the update key"
SIGNATURE=$("$SIGN_UPDATE" -p --ed-key-file "$SPARKLE_KEY_PATH" "$DMG_PATH")
[[ -n "$SIGNATURE" ]] || fail "sign_update did not issue a signature"

# We check immediately: a signature that has not been verified by anyone is not a signature.
"$SIGN_UPDATE" --verify --ed-key-file "$SPARKLE_KEY_PATH" "$DMG_PATH" "$SIGNATURE" >/dev/null \
  || fail "Signature does not match key $SPARKLE_KEY_PATH"

# And now what the previous check does not do at all.
#
# She checks the signature with the same private key she just signed with -
# that is, it cannot but converge. The real question is: does it fit?
# PUBLIC key hardcoded into the application for this private one. Separated - release
# goes green, the feed is published, but the update is not installed on anyone
# whom and never: the application verifies the signature with its own key, but it is someone else’s.
#
# Sparkle key file is base64 of 32 byte grain ed25519 so
# public is derived from it directly. Cross checked: derived like this
# the key confirms the signature made by sign_update itself.
echo "→ I check the public key in the application with the signing key"
DERIVED_KEY=$(swift - "$SPARKLE_KEY_PATH" <<'SWIFT'
import CryptoKit
import Foundation

let path = CommandLine.arguments[1]
guard let text = try? String(contentsOfFile: path, encoding: .utf8),
      let seed = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines)),
      seed.count == 32,
      let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: seed)
else {
    FileHandle.standardError.write(Data("signature key is not read as grain ed25519\n".utf8))
    exit(1)
}
print(key.publicKey.rawRepresentation.base64EncodedString())
SWIFT
) || fail "Failed to derive public key from $SPARKLE_KEY_PATH"

if [[ "$DERIVED_KEY" != "$PUBLIC_KEY" ]]; then
  fail "The public key in the application is not from the private key with which the image was signed.

In Info.plist: $PUBLIC_KEY
Corresponds to the key: $DERIVED_KEY

You can’t release it like this: installed copies require the permanent public
key already embedded in the application. Do not change SUPublicEDKey. Recover
the matching permanent private key with ./scripts/bootstrap-release-secrets.sh."
fi

LENGTH=$(stat -f%z "$DMG_PATH")
DMG_URL="$DOWNLOAD_BASE/v$VERSION/$(basename "$DMG_PATH")"

# --- Update feed --------------------------------------------------------

shasum -a 256 -c "$DMG_PATH.sha256" >/dev/null \
  || fail "The verified DMG changed before appcast mutation."
# Retain this exact archive before a future build can delete artifacts/build.
# ship.sh also uploads it as a release asset, so it survives loss of this Mac.
python3 scripts/archive-release-symbols.py artifacts/build/OpenRamble.xcarchive \
  "$HOME/.openramble/release-symbols" --commit "$HEAD_SHA"

assert_release_source_unchanged "immediately before appcast mutation"
echo "→Updating $APPCAST"
APPCAST="$APPCAST" NOTES_PATH="$NOTES_PATH" KEEP_ITEMS="$KEEP_ITEMS" \
VERSION="$VERSION" BUILD="$BUILD" MIN_OS="$MIN_OS" FEED_URL="$FEED_URL" \
DMG_URL="$DMG_URL" LENGTH="$LENGTH" SIGNATURE="$SIGNATURE" APP_NAME="$APP_NAME" \
python3 scripts/update-appcast.py

# --- What's next --------------------------------------------------------------

cat <<TEXT

Done. All that remains is to put it in its place:

  1. Check the feed: git diff $APPCAST
  2. Create a release and upload the image and symbols:
       gh release create v$VERSION "$DMG_PATH" "$HOME/.openramble/release-symbols/OpenRamble-$VERSION-symbols.zip" --target "$HEAD_SHA" --title "$VERSION" --notes-file "$NOTES_PATH"
     The link in the feed is waiting for the image exactly here:
       $DMG_URL
  3. Commit the feed and description - GitHub Pages distributes them from docs/:
       git add $APPCAST $NOTES_PATH && git commit -m "release: $VERSION"
       git push
  4. After a couple of minutes, make sure the tape is live:
       curl -sSf $FEED_URL | head -20

And only then - “Check for updates...” in the old version of the application.
TEXT
