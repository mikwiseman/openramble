#!/bin/bash

set -euo pipefail

REPOSITORY_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
RELEASE_SCRIPT="$REPOSITORY_ROOT/scripts/release.sh"
BUILD_SCRIPT="$REPOSITORY_ROOT/scripts/build-dmg.sh"
PROJECT_YML="$REPOSITORY_ROOT/apps/macos/project.yml"
SMOKE_SCRIPT="$REPOSITORY_ROOT/scripts/smoke-installed-artifact.sh"
NETWORK_SCRIPT="$REPOSITORY_ROOT/scripts/check-network-surface.sh"
RELEASE_DOC="$REPOSITORY_ROOT/docs/release.md"
CI_WORKFLOW="$REPOSITORY_ROOT/.github/workflows/ci.yml"
PROOF_SCRIPT="$REPOSITORY_ROOT/scripts/ci/proof.py"
APP_ENTITLEMENTS="$REPOSITORY_ROOT/apps/macos/OpenRamble/OpenRamble.entitlements"

fail_test() {
  printf 'FAIL: %s\n' "$1" >&2
  exit 1
}

camera_entitlement=$(/usr/bin/plutil -extract 'com\.apple\.security\.device\.camera' raw -o - "$APP_ENTITLEMENTS" 2>/dev/null || true)
[[ "$camera_entitlement" == "true" ]] \
  || fail_test "camera capture ships without its hardened-runtime entitlement"
grep -Fq 'com.apple.security.device.camera=true' "$SMOKE_SCRIPT" \
  || fail_test "the mounted artifact does not check its signed camera entitlement"

if grep -Eq 'LIVE_BENCHMARK_REPORT|validate-live-benchmark|RELEASE_EVIDENCE|validate-release-evidence' "$RELEASE_SCRIPT"; then
  fail_test "a human quality report still blocks or participates in release.sh"
fi

for required_gate in \
  'check-network-surface.sh' \
  'test-zero-network-trace.sh' \
  'smoke-installed-artifact.sh' \
  '--verify --ed-key-file' \
  'stapler validate' \
  'spctl --assess'
do
  grep -Fq -- "$required_gate" "$RELEASE_SCRIPT" \
    || fail_test "release safety gate disappeared: $required_gate"
done

# Tests are not repeated when CI was green for exactly these files. That is only
# true while the proof is asked for, the compiler is the same one, and the shared
# core and the image are still made anew.
for proof_gate in \
  'python3 scripts/ci/proof.py missing "$HEAD_SHA"' \
  './scripts/ci/xcode.sh --check' \
  'FFI_REBUILD=1 ./scripts/build-ffi.sh' \
  'swift test --package-path Packages/LocalASR'
do
  grep -Fq -- "$proof_gate" "$RELEASE_SCRIPT" \
    || fail_test "a release no longer proves that its code was tested: $proof_gate"
done

if grep -Fq 'REUSE_VERIFIED_ARTIFACT' "$RELEASE_SCRIPT"; then
  fail_test "release.sh can still reuse an artifact that may belong to another SHA"
fi
grep -Fq 'assert_release_source_unchanged "before the fresh archive build"' "$RELEASE_SCRIPT" \
  || fail_test "release source snapshot is not rechecked before the archive"
grep -Fq 'assert_release_source_unchanged "after building and verifying the exact DMG"' "$RELEASE_SCRIPT" \
  || fail_test "release source snapshot is not rechecked before publishing"
grep -Fq 'assert_release_source_unchanged "immediately before appcast mutation"' "$RELEASE_SCRIPT" \
  || fail_test "release source snapshot is not rechecked at the publication boundary"
if grep -Fq 'generate_keys' "$RELEASE_SCRIPT"; then
  fail_test "release.sh still instructs the operator to generate a replacement Sparkle key"
fi
if grep -Fq 'SUPublicEDKey: \"$DERIVED_KEY\"' "$RELEASE_SCRIPT"; then
  fail_test "release.sh still tells the operator to replace the permanent public key"
fi
grep -Fq 'Do not change SUPublicEDKey.' "$RELEASE_SCRIPT" \
  || fail_test "private-key mismatch no longer directs permanent-key recovery"
if grep -Fq 'generate_keys' "$PROJECT_YML"; then
  fail_test "project.yml still tells maintainers to generate a replacement Sparkle key"
fi
grep -Fq 'Do not run Sparkle `generate_keys`' "$RELEASE_DOC" \
  || fail_test "release docs no longer prohibit replacement Sparkle key generation"
grep -Fq './scripts/bootstrap-release-secrets.sh' "$RELEASE_DOC" \
  || fail_test "release docs do not point to permanent-key recovery"
grep -Fq 'Do not describe this binary as transport-free' "$RELEASE_DOC" \
  || fail_test "release docs conceal the worker's linked downloader symbols"

for exact_release_gate in \
  'EXPECTED_BUNDLE_ID="is.waiwai.dictation"' \
  'EXPECTED_FEED_URL="https://mikwiseman.github.io/openramble/appcast.xml"' \
  'EXPECTED_PUBLIC_KEY="9ATQM2BrR8XItn19YR1bHKzPn32SZ2oiyJb3dbqaJOI="' \
  'EXPECTED_MIN_OS="14.0"' \
  'EXPECTED_BUILD=$(yml_value CURRENT_PROJECT_VERSION)' \
  'shasum -a 256 -c "$DMG_PATH.sha256"' \
  './scripts/smoke-installed-artifact.sh "$DMG_PATH"' \
  'REQUIRE_DEVELOPER_ID=1' \
  'REQUIRE_OFFLINE_RECOGNITION=1'
do
  grep -Fq -- "$exact_release_gate" "$RELEASE_SCRIPT" \
    || fail_test "exact release-artifact gate disappeared: $exact_release_gate"
done

for mounted_artifact_gate in \
  'hdiutil attach "$ARTIFACT"' \
  '-readonly' \
  'Unexpected top-level DMG entry:' \
  'EXPECTED_DMG_NAME="$EXPECTED_APP_NAME-$EXPECTED_VERSION.dmg"' \
  'expect_plist CFBundleIdentifier "$EXPECTED_BUNDLE_ID"' \
  'expect_plist CFBundleShortVersionString "$EXPECTED_VERSION"' \
  'expect_plist CFBundleVersion "$EXPECTED_BUILD"' \
  'expect_plist SUFeedURL "$EXPECTED_FEED_URL"' \
  'expect_plist SUPublicEDKey "$EXPECTED_PUBLIC_KEY"' \
  'expect_plist LSMinimumSystemVersion "$EXPECTED_MIN_OS"' \
  'app_signature_identifier' \
  'Unexpected retired runtime:' \
  'sandbox-exec -f "$PROFILE" /usr/bin/arch -"$architecture" "$CLI"' \
  'cli_signature_identifier'
do
  grep -Fq -- "$mounted_artifact_gate" "$SMOKE_SCRIPT" \
    || fail_test "mounted artifact/offline gate disappeared: $mounted_artifact_gate"
done

# The check runs this Mac's own half of the universal binary and no other.
# Run under Rosetta, the Intel half lands in macOS's Legacy Software list
# against OpenRamble's bundle identifier, and the person at the release Mac is
# told that OpenRamble "includes a component that will not open in macOS 28".
# CI's "Intel Mac" job runs that half on an Intel Mac, and a release needs it.
host_loops=$(grep -Fc 'for architecture in "$HOST_ARCH"; do' "$SMOKE_SCRIPT" || true)
arch_runs=$(grep -Fc '/usr/bin/arch -"$architecture"' "$SMOKE_SCRIPT" || true)
[[ "$arch_runs" -gt 0 && "$host_loops" == "$arch_runs" ]] \
  || fail_test "the artifact check runs an architecture other than this Mac's own ($arch_runs runs, $host_loops host loops)"
if grep -Eq 'arch -x86_64|arch -arch x86_64' "$SMOKE_SCRIPT"; then
  fail_test "the artifact check runs Intel code under Rosetta"
fi
grep -Fq '"Intel Mac": "intel"' "$PROOF_SCRIPT" && grep -Fq 'for part in intel lesson-helper; do' "$RELEASE_SCRIPT" \
  || fail_test "a release no longer requires the Intel Mac job"
grep -Fq 'name: Intel Mac' .github/workflows/ci.yml \
  || fail_test "CI no longer runs the Intel half on an Intel Mac"

# The lesson helper is the one program without an Intel half, and the one built
# on a library with sockets. The exception names its path and nothing wider, the
# finished program has to try the network, and a release says whether it is in.
for lesson_gate in \
  'check_lesson_helper "$LESSONS" "$APP/$LESSON_KERNELS" "$EXPECTED_MIN_OS"' \
  '[[ "$binary" != "$LESSONS" ]] || continue' \
  '"$LESSONS" --check-network' \
  'The lesson helper must have no entitlements'
do
  grep -Fq -- "$lesson_gate" "$SMOKE_SCRIPT" \
    || fail_test "the artifact check of the lesson helper lost: $lesson_gate"
done
grep -Fq 'sign --identifier "$LESSONS_IDENTIFIER" "$LESSONS"' "$BUILD_SCRIPT" \
  || fail_test "build-dmg.sh does not sign the lesson helper with its own identifier"
grep -Fq 'REQUIRE_LESSON_HELPER="$LESSON_HELPER"' "$RELEASE_SCRIPT" \
  || fail_test "release.sh no longer asks whether the lesson helper is in the image"
grep -Fq '"Lesson helper": "lesson-helper"' "$PROOF_SCRIPT" \
  || fail_test "a release no longer requires the tests of the lesson helper"

grep -Fq 'Checking the recognition engine...' "$NETWORK_SCRIPT" \
  || fail_test "recognition engine network audit disappeared"
grep -Fq 'except PermissionError as error:' "$SMOKE_SCRIPT" \
  || fail_test "deny-network sandbox has no positive control"
grep -Fq 'Developer ID artifact smoke requires' "$SMOKE_SCRIPT" \
  || fail_test "Developer ID artifact smoke permits skipping offline recognition"

grep -Fq 'PRODUCT_NAME: OpenRamble' "$PROJECT_YML" \
  || fail_test "shipping product name is not OpenRamble"
grep -Fq 'APP_NAME="OpenRamble"' "$RELEASE_SCRIPT" \
  || fail_test "release.sh still publishes the old product name"
grep -Fq 'DMG_BASENAME="OpenRamble"' "$BUILD_SCRIPT" \
  || fail_test "production DMG still uses the old product name"
grep -Fq 'grep -qa uniffi_bindgen "$binary"' "$BUILD_SCRIPT" \
  || fail_test "build-dmg.sh no longer keeps the generator of the bridge out of the app"
grep -Fq 'DEAD_CODE_STRIPPING: YES' "$PROJECT_YML" \
  || fail_test "the app would carry the code that nothing calls again"
grep -Fq './scripts/smoke-installed-artifact.sh "$DMG_PATH"' "$BUILD_SCRIPT" \
  || fail_test "build-dmg.sh does not mount and smoke the DMG it just created"
grep -Fq 'A notarized build requires recognition with network denied.' "$BUILD_SCRIPT" \
  || fail_test "build-dmg.sh permits notarization without offline recognition"
grep -Fq 'UNSIGNED_RELEASE_TOPOLOGY="${UNSIGNED_RELEASE_TOPOLOGY:-0}"' "$BUILD_SCRIPT" \
  || fail_test "build-dmg.sh lost the CI-only production Release topology"
grep -Fq '"${CI:-}" != "true"' "$BUILD_SCRIPT" \
  || fail_test "unsigned production topology is no longer restricted to CI"
grep -Fq 'UNSIGNED_RELEASE_TOPOLOGY: "1"' "$CI_WORKFLOW" \
  || fail_test "CI no longer exercises the production Release topology"
grep -Fq 'artifacts/dmg/OpenRamble-*.dmg' "$CI_WORKFLOW" \
  || fail_test "CI does not smoke the production-shaped DMG"
if grep -Fq 'OpenRambleDev.app' "$CI_WORKFLOW"; then
  fail_test "release-build CI still validates the Debug application topology"
fi
if grep -Fq -- '--deep' "$BUILD_SCRIPT" "$SMOKE_SCRIPT"; then
  fail_test "release artifact verification still relies on recursive codesign"
fi
grep -Fq 'NESTED_CODE_COMPONENTS=(' "$SMOKE_SCRIPT" \
  || fail_test "artifact smoke no longer enumerates expected nested code"
grep -Fq 'if [[ "$RELEASE_KEYCHAIN_ACTIVE" == "1" ]]; then' "$BUILD_SCRIPT" \
  || fail_test "legacy Developer ID signing still expands an empty keychain array under nounset"
grep -Fq 'CODESIGN_ARGS=(--force)' "$BUILD_SCRIPT" \
  || fail_test "codesign arguments are not initialized for the legacy login-keychain path"
grep -Fq 'CODESIGN_ARGS+=("${CODESIGN_KEYCHAIN_ARGS[@]}")' "$BUILD_SCRIPT" \
  || fail_test "release-keychain codesign arguments are not appended conditionally"
if grep -Fq 'codesign --force "${CODESIGN_KEYCHAIN_ARGS[@]}"' "$BUILD_SCRIPT"; then
  fail_test "legacy Developer ID codesign still expands an empty keychain array under nounset"
fi

# The second recognizer for English may be in a build for one Mac, never in a
# public one, and nobody has to remember that: both scripts look for it.
grep -Fq '[[ ! -e Packages/CohereEar/CohereEar.xcframework && "${WITH_ENGLISH_HELPER:-0}" != "1" ]]' "$RELEASE_SCRIPT" \
  || fail_test "release.sh would publish the second recognizer for English"
grep -Fq 'elif [[ -e Packages/CohereEar/CohereEar.xcframework ]]; then' "$BUILD_SCRIPT" \
  || fail_test "build-dmg.sh takes the second recognizer for English without being asked"

printf 'PASS: autonomous release keeps machine-verifiable artifact gates\n'
