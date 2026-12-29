#!/bin/bash
# Build an image for distribution.
#
# Without Developer ID a local run gets only a Debug probe with a separate name
# and bundle id. CI may additionally exercise the production Release topology
# with UNSIGNED_RELEASE_TOPOLOGY=1; that mode is rejected outside CI and is not
# an installable release.
#
#   DEVELOPER_ID   — «Developer ID Application: …»
# NOTARY_PROFILE - notarytool profile, created via `xcrun notarytool store-credentials`
# Defaults to key_filepath, key_id and issuer_id from
# ~/.appstoreconnect/config.json. Profile and API key cannot be mixed.
#
# Run:
#   ./scripts/build-dmg.sh            Debug-probe: OpenRambleDev
#   DEVELOPER_ID="…" ./scripts/build-dmg.sh
#   LESSON_HELPER=1 ./scripts/build-dmg.sh    with the helper that teaches Ramble
#                                             a voice, which needs Xcode 26.4. Left
#                                             out while no lesson can begin
#   APPLE_SILICON_ONLY=1 ./scripts/build-dmg.sh   an early version: one slice, and
#                                             only what changed is compiled again
#   FROM_APP=/path/OpenRamble.app BUILD_NUMBER_OVERRIDE=153.4 ./scripts/build-dmg.sh
#                                             compiles nothing: a finished app gets a
#                                             higher number and is signed anew

set -euo pipefail
cd "$(dirname "$0")/.."

# Names what begins and how long the script has run, so a slow step shows itself.
step() { printf '→ %s (%d:%02d)\n' "$1" $((SECONDS / 60)) $((SECONDS % 60)); }

SCHEME="OpenRamble"
PROJECT="apps/macos/OpenRamble.xcodeproj"
BUILD_DIR="artifacts/build"
DMG_DIR="artifacts/dmg"
APP_ENTITLEMENTS="apps/macos/OpenRamble/OpenRamble.entitlements"
OFFICIAL_FEED_URL="https://mikwiseman.github.io/openramble/appcast.xml"
PERMANENT_PUBLIC_KEY="9ATQM2BrR8XItn19YR1bHKzPn32SZ2oiyJb3dbqaJOI="
EXPECTED_MIN_OS="14.0"

DEVELOPER_ID="${DEVELOPER_ID:-}"
NOTARY_PROFILE="${NOTARY_PROFILE:-}"
NOTARY_KEY="${NOTARY_KEY:-}"
NOTARY_KEY_ID="${NOTARY_KEY_ID:-}"
NOTARY_ISSUER="${NOTARY_ISSUER:-}"
APPSTORECONNECT_CONFIG="${APPSTORECONNECT_CONFIG:-$HOME/.appstoreconnect/config.json}"
REQUIRE_NOTARIZATION="${REQUIRE_NOTARIZATION:-0}"
if [[ -z "${REQUIRE_OFFLINE_RECOGNITION+x}" ]]; then
  if [[ "$REQUIRE_NOTARIZATION" == "1" || -n "$DEVELOPER_ID" ]]; then
    REQUIRE_OFFLINE_RECOGNITION=1
  else
    REQUIRE_OFFLINE_RECOGNITION=0
  fi
fi
UNSIGNED_RELEASE_TOPOLOGY="${UNSIGNED_RELEASE_TOPOLOGY:-0}"
APPLE_SILICON_ONLY="${APPLE_SILICON_ONLY:-0}"
FROM_APP="${FROM_APP:-}"
BUILD_NUMBER_OVERRIDE="${BUILD_NUMBER_OVERRIDE:-}"
BUILD_OVERRIDES=()

# shellcheck source=lib/notary-credentials.sh
source scripts/lib/notary-credentials.sh
# shellcheck source=lib/release-keychain.sh
source scripts/lib/release-keychain.sh
# shellcheck source=lib/lesson-helper.sh
source scripts/lib/lesson-helper.sh
LESSON_HELPER=$(lesson_helper_wanted)

project_value() {
  sed -n "s/^ *$1: *\"\{0,1\}\([^\"]*\)\"\{0,1\} *$/\1/p" apps/macos/project.yml | head -1
}

PROJECT_VERSION=$(project_value MARKETING_VERSION)
PROJECT_BUILD=$(project_value CURRENT_PROJECT_VERSION)
PROJECT_MIN_OS=$(project_value MACOSX_DEPLOYMENT_TARGET)
PROJECT_FEED_URL=$(project_value SUFeedURL)
PROJECT_PUBLIC_KEY=$(project_value SUPublicEDKey)

if [[ -n "$FROM_APP" ]]; then
  [[ -d "$FROM_APP" && -n "$BUILD_NUMBER_OVERRIDE" && ( -n "$DEVELOPER_ID" || "$UNSIGNED_RELEASE_TOPOLOGY" == "1" ) ]] || {
    echo "FROM_APP needs a finished app, BUILD_NUMBER_OVERRIDE and DEVELOPER_ID." >&2
    exit 1
  }
  PROJECT_VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$FROM_APP/Contents/Info.plist")
  LESSON_HELPER=0
  [[ ! -e "$FROM_APP/$LESSON_PROGRAM" ]] || LESSON_HELPER=1
fi

# What is signed is for people, and then nothing may be missing in it unsaid.
if [[ -n "$DEVELOPER_ID" && -z "$FROM_APP" ]]; then
  KIND=normal
  [[ "$APPLE_SILICON_ONLY" != "1" ]] || KIND=""
  python3 scripts/ci/proof.py weights $KIND || {
    echo "These files are not public and not here, or not the ones this code was made with," >&2
    echo "or they belong into early versions only." >&2
    exit 1
  }
fi

[[ -n "$PROJECT_VERSION" && -n "$PROJECT_BUILD" ]] || {
  echo "The project version/build is missing." >&2
  exit 1
}
[[ "$PROJECT_MIN_OS" == "$EXPECTED_MIN_OS" ]] || {
  echo "Project minOS must remain $EXPECTED_MIN_OS, got ${PROJECT_MIN_OS:-missing}." >&2
  exit 1
}
[[ "$PROJECT_FEED_URL" == "$OFFICIAL_FEED_URL" ]] || {
  echo "Project Sparkle feed must be $OFFICIAL_FEED_URL." >&2
  exit 1
}
[[ "$PROJECT_PUBLIC_KEY" == "$PERMANENT_PUBLIC_KEY" ]] || {
  echo "Project SUPublicEDKey does not match the permanent product key." >&2
  exit 1
}
[[ "$REQUIRE_OFFLINE_RECOGNITION" == "0" || "$REQUIRE_OFFLINE_RECOGNITION" == "1" ]] || {
  echo "REQUIRE_OFFLINE_RECOGNITION accepts only 0 or 1." >&2
  exit 1
}
[[ "$REQUIRE_NOTARIZATION" == "0" || "$REQUIRE_NOTARIZATION" == "1" ]] || {
  echo "REQUIRE_NOTARIZATION accepts only 0 or 1." >&2
  exit 1
}
if [[ "$REQUIRE_NOTARIZATION" == "1" && "$REQUIRE_OFFLINE_RECOGNITION" != "1" ]]; then
  echo "A notarized build requires recognition with network denied." >&2
  exit 1
fi
[[ "$UNSIGNED_RELEASE_TOPOLOGY" == "0" || "$UNSIGNED_RELEASE_TOPOLOGY" == "1" ]] || {
  echo "UNSIGNED_RELEASE_TOPOLOGY accepts only 0 or 1." >&2
  exit 1
}
[[ "$APPLE_SILICON_ONLY" == "0" || "$APPLE_SILICON_ONLY" == "1" ]] || {
  echo "APPLE_SILICON_ONLY accepts only 0 or 1." >&2
  exit 1
}
[[ "$LESSON_HELPER" == "0" || "$LESSON_HELPER" == "1" ]] || {
  echo "LESSON_HELPER accepts only 0 or 1." >&2
  exit 1
}
if [[ "$LESSON_HELPER" == "1" && -z "$FROM_APP" ]]; then
  # Before the minutes of the archive, not after them.
  ./scripts/build-lesson-helper.sh --check
fi
if [[ "$UNSIGNED_RELEASE_TOPOLOGY" == "1" && "${CI:-}" != "true" ]]; then
  echo "UNSIGNED_RELEASE_TOPOLOGY is a CI-only Release-topology check." >&2
  exit 1
fi
if [[ "$UNSIGNED_RELEASE_TOPOLOGY" == "1" && -n "$DEVELOPER_ID" ]]; then
  echo "UNSIGNED_RELEASE_TOPOLOGY cannot be combined with a Developer ID." >&2
  exit 1
fi

# Diagnostics builds are personal, never distributable.
#
# The switch is here rather than in a build configuration on purpose: the
# machine that has the slow takes runs the ordinary Release artifact with the
# shipping bundle identifier, and a Debug-only switch would instrument a
# different application that never sees the failure. Public releases go through
# scripts/release.sh, which refuses an artifact carrying the marker.
if [[ "${OPENRAMBLE_DIAGNOSTICS:-0}" == "1" ]]; then
  BUILD_OVERRIDES+=(OPENRAMBLE_DIAGNOSTICS_CONDITION=OPENRAMBLE_DIAGNOSTICS)
  step "Diagnostics build: per-take records go to Application Support/OpenRamble/Diagnostics"
  echo "  This artifact must not be distributed."
fi

# transcribe.cpp reads the other model for Russian (TheWhisperEar.swift), an
# experiment for early versions. Once scripts/build-cohere-ear.sh has built it in
# a folder it stays there, so an image takes it only when asked to, and
# scripts/release.sh refuses such a folder. A finished app (FROM_APP) has in it
# what it has, whatever lies in the folder.
if [[ "${WITH_TRANSCRIBE_CPP:-0}" == "1" ]]; then
  ./scripts/build-cohere-ear.sh --check || exit 1
  step "With transcribe.cpp, for an early version or a build that stays on one Mac"
elif [[ -z "${FROM_APP:-}" && -e Packages/CohereEar/CohereEar.xcframework ]]; then
  echo "This folder holds transcribe.cpp, which belongs into early versions only." >&2
  echo "Remove Packages/CohereEar/CohereEar.xcframework and Packages/CohereEar/Package@swift-6.swift," >&2
  echo "or set WITH_TRANSCRIBE_CPP=1 for an early version." >&2
  exit 1
fi

if [[ -n "$BUILD_NUMBER_OVERRIDE" ]]; then
  [[ "$BUILD_NUMBER_OVERRIDE" =~ ^[0-9]+(\.[0-9]+)?$ ]] || {
    echo "BUILD_NUMBER_OVERRIDE must be a number, or two with a dot for an early version." >&2
    exit 1
  }
  BUILD_OVERRIDES+=(CURRENT_PROJECT_VERSION="$BUILD_NUMBER_OVERRIDE")
  step "Build number override: $BUILD_NUMBER_OVERRIDE"
fi

if [[ -n "$DEVELOPER_ID" || "$UNSIGNED_RELEASE_TOPOLOGY" == "1" ]]; then
  if [[ -n "$DEVELOPER_ID" ]]; then
    load_release_keychain || exit 1
  fi
  APP_NAME="OpenRamble"
  BUNDLE_ID="is.waiwai.dictation"
  BUILD_CONFIGURATION="Release"
  DMG_BASENAME="OpenRamble"
else
  APP_NAME="OpenRambleDev"
  BUNDLE_ID="is.waiwai.dictation.dev"
  BUILD_CONFIGURATION="Debug"
  DMG_BASENAME="OpenRambleDev"
fi

if [[ "$UNSIGNED_RELEASE_TOPOLOGY" == "1" ]]; then
  step "CI-only unsigned production Release topology"
fi

if [[ -n "$NOTARY_PROFILE" || -n "$NOTARY_KEY" || -n "$NOTARY_KEY_ID" \
   || -n "$NOTARY_ISSUER" || -f "$APPSTORECONNECT_CONFIG" \
   || "$REQUIRE_NOTARIZATION" == "1" ]]; then
  if ! load_notary_credentials; then
    if [[ "$REQUIRE_NOTARIZATION" == "1" ]]; then
      echo "For installable beta, correct notarization credentials are required." >&2
    fi
    exit 1
  fi
else
  NOTARY_ARGS=()
fi

step "Build configuration $BUILD_CONFIGURATION"
rm -rf "$BUILD_DIR" "$DMG_DIR"
mkdir -p "$BUILD_DIR" "$DMG_DIR"

PACKAGE_CACHE="$BUILD_DIR/SourcePackages"
SLICES=("arm64 x86_64" "x86_64 arm64")
ARCH_ARGS=()
if [[ "$APPLE_SILICON_ONLY" == "1" ]]; then
  # The packages and what was compiled stay for the next early version. A fresh
  # checkout of the packages would have new times, and all of it be compiled again.
  PACKAGE_CACHE="artifacts/early/packages"
  SLICES+=("arm64")
  # As one whole, the optimizer goes through all of DictationCore on one processor
  # core, over three minutes after every change. File by file it uses all of them,
  # and does only what changed. The text steps are as quick either way.
  # SwiftPM asks for "-Owholemodule" in its packages, which outweighs the mode.
  DERIVED="artifacts/early/derived"
  ARCH_ARGS=(ARCHS=arm64 -derivedDataPath "$DERIVED" SWIFT_OPTIMIZATION_LEVEL=-O
             "SWIFT_COMPILATION_MODE=${SWIFT_COMPILATION_MODE:-singlefile}")
  step "For Apple silicon only"
fi
compile_app() {
  step "Generating a project"
  XCODEGEN=$(./scripts/pinned-xcodegen.sh)
  (cd apps/macos && "$XCODEGEN" generate >/dev/null)

  step "I allow immutable package revisions"
  xcodebuild -resolvePackageDependencies \
    -project "$PROJECT" \
    -scheme "$SCHEME" \
    -clonedSourcePackagesDirPath "$PACKAGE_CACHE" >/dev/null

  if [[ -n "$DEVELOPER_ID" && "$APPLE_SILICON_ONLY" == "1" ]]; then
    # Every part is signed below, from the inside out. Xcode's own signatures would be
    # replaced there, and each asks Apple's clock: one that got no answer stopped 155.2.
    SIGN_ARGS=(CODE_SIGNING_ALLOWED=NO)
  elif [[ -n "$DEVELOPER_ID" ]]; then
    SIGN_ARGS=(CODE_SIGN_IDENTITY="$DEVELOPER_ID" CODE_SIGN_STYLE=Manual)
    if [[ "$RELEASE_KEYCHAIN_ACTIVE" == "1" ]]; then
      SIGN_ARGS+=("${XCODE_KEYCHAIN_SIGN_ARGS[@]}")
    fi
  else
    if [[ "$UNSIGNED_RELEASE_TOPOLOGY" == "1" ]]; then
      echo "Developer ID is not specified - building the CI-only production topology ad-hoc"
    else
      echo "Developer ID is not specified - building a separate Debug probe OpenRambleDev"
    fi
    SIGN_ARGS=(CODE_SIGNING_ALLOWED=NO)
  fi

  ARCHIVE_LOG=$(mktemp)
  # Only temporary files are trapped. A variable once visited here,
  # which was reused below under the path IN THE REPOSITORY - and each rehearsal
  # assemblies silently deleted licenses/CC-BY-4.0.txt, after which release.sh crashed
  # on a "dirty tree" with no hint of a reason.
  trap 'rm -f "$ARCHIVE_LOG"' EXIT
  # `archive` forgets what it compiled the last time and takes minutes for one
  # changed line. An early version is made by `build`, told to finish the program
  # as an archive does, and laid out like one below.
  local how=(archive -archivePath "$BUILD_DIR/$SCHEME.xcarchive")
  [[ "$APPLE_SILICON_ONLY" != "1" ]] || how=(build DEPLOYMENT_POSTPROCESSING=YES COMPILER_INDEX_STORE_ENABLE=NO)
  set +e
  xcodebuild "${how[@]}" \
    -project "$PROJECT" \
    -scheme "$SCHEME" \
    -configuration "$BUILD_CONFIGURATION" \
    -destination 'generic/platform=macOS' \
    ONLY_ACTIVE_ARCH=NO \
    ${ARCH_ARGS[@]+"${ARCH_ARGS[@]}"} \
    -clonedSourcePackagesDirPath "$PACKAGE_CACHE" \
    -showBuildTimingSummary \
    "${SIGN_ARGS[@]}" ${BUILD_OVERRIDES[@]+"${BUILD_OVERRIDES[@]}"} 2>&1 \
    | tee "$ARCHIVE_LOG" \
    | grep -E "error:|warning: .*deprecated|^\*\* |\| [0-9.]+ seconds"
  ARCHIVE_STATUS=${PIPESTATUS[0]}
  set -e
  if [[ $ARCHIVE_STATUS -ne 0 ]]; then
    # What failed without the word "error:", as a signature does, stands at the end.
    tail -40 "$ARCHIVE_LOG" >&2
    echo "Archive failed with exit code $ARCHIVE_STATUS" >&2
    exit "$ARCHIVE_STATUS"
  fi
  if [[ "$APPLE_SILICON_ONLY" == "1" ]]; then
    # A copy, because licences, the helper and the signature go into the app from
    # here on, and the next build should find its own as it left it.
    local made="$DERIVED/Build/Products/$BUILD_CONFIGURATION"
    local archive="$BUILD_DIR/$SCHEME.xcarchive"
    mkdir -p "$archive/Products/Applications" "$archive/dSYMs"
    /usr/bin/ditto "$made/$APP_NAME.app" "$archive/Products/Applications/$APP_NAME.app"
    cp -R "$made"/*.dSYM "$archive/dSYMs/"
  fi
}

# The finished program of an earlier version, bit for bit, only with a higher
# number, so that Sparkle takes it for newer: the way back from a bad version.
take_finished_app() {
  step "Compiling nothing: $FROM_APP becomes build $BUILD_NUMBER_OVERRIDE"
  codesign --verify --strict "$FROM_APP"
  mkdir -p "$(dirname "$APP_PATH")"
  /usr/bin/ditto "$FROM_APP" "$APP_PATH"
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER_OVERRIDE" "$APP_PATH/Contents/Info.plist"
}

APP_PATH="$BUILD_DIR/$SCHEME.xcarchive/Products/Applications/$APP_NAME.app"
HELPER_IS_BUILT_BY=""
if [[ -n "$FROM_APP" ]]; then
  take_finished_app
else
  # Beside the app, which has nothing to do with it. A release goes one by one.
  if [[ "$APPLE_SILICON_ONLY" == "1" && "$LESSON_HELPER" == "1" ]]; then
    ./scripts/build-lesson-helper.sh "$BUILD_DIR/lesson-helper" &
    HELPER_IS_BUILT_BY=$!
  fi
  compile_app
fi

if [[ ! -d "$APP_PATH" ]]; then
  echo "The build did not produce the application" >&2
  exit 1
fi
CLI="$APP_PATH/Contents/MacOS/openramble-cli"
CLI_IDENTIFIER="$BUNDLE_ID.cli"
[[ -x "$CLI" ]] || { echo "The build did not embed the openramble CLI" >&2; exit 1; }
if [[ -e "$APP_PATH/Contents/MacOS/openramble-mcp" ]]; then
  echo "The dictation-only build unexpectedly embedded openramble-mcp" >&2
  exit 1
fi
if [[ -e "$APP_PATH/Contents/MacOS/openramble-asr-worker" ]]; then
  echo "The build embedded the retired ASR worker" >&2
  exit 1
fi
if [[ -e "$APP_PATH/Contents/Frameworks/CTranscribe.framework" ]]; then
  echo "The build still embedded the retired CTranscribe.framework" >&2
  exit 1
fi

# The helper that teaches Ramble its owner's voice. It is no target of the
# project: every build of the app would then fetch and compile MLX and need the
# newest Xcode. The app offers lessons only if it finds this file, so without it
# the app is still whole. What a Debug build may have brought is taken out first.
LESSONS="$APP_PATH/$LESSON_PROGRAM"
LESSONS_IDENTIFIER="$BUNDLE_ID.lessons"
[[ -n "$FROM_APP" ]] || take_lesson_helper_out "$APP_PATH"
if [[ -n "$FROM_APP" ]]; then
  : # It has what it had.
elif [[ "$LESSON_HELPER" == "1" ]]; then
  # A signed image gets a helper made from nothing, as it gets a fresh archive.
  # An early version keeps what it has: MLX is minutes of compiling and seldom changes.
  if [[ -n "$DEVELOPER_ID" && "$APPLE_SILICON_ONLY" != "1" ]]; then
    export LESSON_HELPER_FRESH=1
  fi
  if [[ -n "$HELPER_IS_BUILT_BY" ]]; then
    wait "$HELPER_IS_BUILT_BY" || { echo "The lesson helper was not built." >&2; exit 1; }
  else
    ./scripts/build-lesson-helper.sh "$BUILD_DIR/lesson-helper"
  fi
  put_lesson_helper_in "$BUILD_DIR/lesson-helper" "$APP_PATH"
  mkdir -p "$BUILD_DIR/$SCHEME.xcarchive/dSYMs"
  cp -R "$BUILD_DIR/lesson-helper/ramble-lessons.dSYM" "$BUILD_DIR/$SCHEME.xcarchive/dSYMs/"
else
  step "Without the lesson helper: this app does not offer to learn a voice"
fi

# The full texts of the licenses should be in the artifact itself, and not just
# links in README. Sources are taken from the same immutable package revisions,
# with which the application was just built.
add_licenses() {
  step "Adding full third-party licenses"
  RESOURCES="$APP_PATH/Contents/Resources"
  SPARKLE_LICENSES="$PACKAGE_CACHE/checkouts/Sparkle"
  for source in \
    "engine/NOTICE.md" \
    "$SPARKLE_LICENSES/LICENSE"
  do
    [[ -s "$source" ]] || { echo "No license in resolved dependency: $source" >&2; exit 1; }
  done
  cp "engine/NOTICE.md" "$RESOURCES/ore-NOTICE.txt"
  cp "$SPARKLE_LICENSES/LICENSE" "$RESOURCES/Sparkle-LICENSE.txt"
  # The same cargo as in build-ffi.sh.
  PATH="/opt/homebrew/opt/rustup/bin:$PATH" python3 scripts/rust-licenses.py "$RESOURCES/Rust-LICENSES.txt"

  # CC BY 4.0 text has been submitted to the repository: the build should not require a network.
  # Checksum remains - the file is legal, silent substitution is unacceptable.
  CC_SOURCE="licenses/CC-BY-4.0.txt"
  CC_SHA=$(shasum -a 256 "$CC_SOURCE" | awk '{print $1}')
  if [[ "$CC_SHA" != "9ba9550ad48438d0836ddab3da480b3b69ffa0aac7b7878b5a0039e7ab429411" ]]; then
    echo "CC BY 4.0 legalcode checksum mismatch: $CC_SHA" >&2
    exit 1
  fi
  cp "$CC_SOURCE" "$RESOURCES/Parakeet-CC-BY-4.0.txt"
}
[[ -n "$FROM_APP" ]] || add_licenses

# Every executable must support both Macs, including the CLI and Sparkle helpers.
# In an early version Apple silicon is enough.
# One file is excepted, by its full path: the lesson helper, which must be for
# Apple silicon and nothing else, because MLX is. No Intel Mac ever opens it.
step "Checking universal code"
while IFS= read -r binary; do
  if ! file "$binary" | grep -q 'Mach-O'; then
    continue
  fi
  ARCHS=$(lipo -archs "$binary")
  echo "  ${binary#$APP_PATH/}: $ARCHS"
  if [[ "$LESSON_HELPER" == "1" && "$binary" == "$LESSONS" ]]; then
    check_lesson_helper "$LESSONS" "$APP_PATH/$LESSON_KERNELS" "$EXPECTED_MIN_OS"
    continue
  fi
  if ! grep -Fxq "$ARCHS" <<<"$(printf '%s\n' "${SLICES[@]}")"; then
    echo "Invalid slices in $binary: $ARCHS" >&2
    exit 1
  fi
  # 0.72 carried it four times: for both chips, in the app and in the command line.
  if [[ -z "$FROM_APP" ]] && LC_ALL=C grep -qa uniffi_bindgen "$binary"; then
    echo "$binary holds the generator of the bridge to Rust, which only the build needs (core/ramble-bindgen)." >&2
    exit 1
  fi
done < <(find "$APP_PATH" -type f)

step "Checking the minimum system version"
for architecture in $(lipo -archs "$APP_PATH/Contents/MacOS/$APP_NAME"); do
  MIN_OS=$(vtool -arch "$architecture" -show-build "$APP_PATH/Contents/MacOS/$APP_NAME" 2>/dev/null | awk '/minos/{print $2; exit}')
  echo "  $architecture minos $MIN_OS"
  if [[ "$MIN_OS" != "$EXPECTED_MIN_OS" ]]; then
    echo "Expected minOS $EXPECTED_MIN_OS, got $MIN_OS" >&2
    exit 1
  fi
done

# The release identifier must remain unchanged forever: it is based on
# user-issued universal access. Debug-probe intentionally uses
# separate .dev identifier. We check before the signature, because his signature and
# pins.
step "Checking ID"
ACTUAL_BUNDLE_ID=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$APP_PATH/Contents/Info.plist" 2>/dev/null || true)
echo "  $ACTUAL_BUNDLE_ID"
if [[ "$ACTUAL_BUNDLE_ID" != "$BUNDLE_ID" ]]; then
  echo "Wrong identifier: expected $BUNDLE_ID, got "$ACTUAL_BUNDLE_ID"." >&2
  echo "Configuration $BUILD_CONFIGURATION was expected." >&2
  exit 1
fi

ACTUAL_BUILD_NUMBER=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$APP_PATH/Contents/Info.plist" 2>/dev/null || true)
step "Build number: $ACTUAL_BUILD_NUMBER"
EXPECTED_BUILD_NUMBER="${BUILD_NUMBER_OVERRIDE:-$PROJECT_BUILD}"
if [[ "$ACTUAL_BUILD_NUMBER" != "$EXPECTED_BUILD_NUMBER" ]]; then
  echo "Wrong build number: expected $EXPECTED_BUILD_NUMBER, got ${ACTUAL_BUILD_NUMBER:-missing}." >&2
  exit 1
fi

ACTUAL_VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP_PATH/Contents/Info.plist" 2>/dev/null || true)
ACTUAL_PLIST_MIN_OS=$(/usr/libexec/PlistBuddy -c "Print :LSMinimumSystemVersion" "$APP_PATH/Contents/Info.plist" 2>/dev/null || true)
ACTUAL_FEED_URL=$(/usr/libexec/PlistBuddy -c "Print :SUFeedURL" "$APP_PATH/Contents/Info.plist" 2>/dev/null || true)
ACTUAL_PUBLIC_KEY=$(/usr/libexec/PlistBuddy -c "Print :SUPublicEDKey" "$APP_PATH/Contents/Info.plist" 2>/dev/null || true)
[[ "$ACTUAL_VERSION" == "$PROJECT_VERSION" ]] || {
  echo "Wrong app version: expected $PROJECT_VERSION, got ${ACTUAL_VERSION:-missing}." >&2
  exit 1
}
[[ "$ACTUAL_PLIST_MIN_OS" == "$EXPECTED_MIN_OS" ]] || {
  echo "Wrong Info.plist minOS: expected $EXPECTED_MIN_OS, got ${ACTUAL_PLIST_MIN_OS:-missing}." >&2
  exit 1
}
[[ "$ACTUAL_FEED_URL" == "$OFFICIAL_FEED_URL" ]] || {
  echo "Wrong Sparkle feed in the built app: ${ACTUAL_FEED_URL:-missing}." >&2
  exit 1
}
[[ "$ACTUAL_PUBLIC_KEY" == "$PERMANENT_PUBLIC_KEY" ]] || {
  echo "Wrong permanent Sparkle public key in the built app." >&2
  exit 1
}

# Every nested code object that must carry the release signature, in signing
# order. If Sparkle moves to a different version letter or removes a component,
# you can't skip it silently: the embedded code would keep the assembly signature.
SPARKLE="$APP_PATH/Contents/Frameworks/Sparkle.framework"
SPARKLE_VERSION="$SPARKLE/Versions/B"
NESTED_CODE_COMPONENTS=(
  "$CLI"
  "$SPARKLE_VERSION/XPCServices/Installer.xpc"
  "$SPARKLE_VERSION/XPCServices/Downloader.xpc"
  "$SPARKLE_VERSION/Autoupdate"
  "$SPARKLE_VERSION/Updater.app"
  "$SPARKLE"
)
if [[ "$LESSON_HELPER" == "1" ]]; then
  NESTED_CODE_COMPONENTS+=("$LESSONS")
fi
for component in "${NESTED_CODE_COMPONENTS[@]}"; do
  if [[ ! -e "$component" ]]; then
    echo "Can't find required nested code component: $component" >&2
    echo "The framework layout has changed - update the list, otherwise part of the code" >&2
    echo "will be released with an ad-hoc signature." >&2
    exit 1
  fi
done

if [[ -n "$DEVELOPER_ID" ]]; then
  step "I sign"

  CODESIGN_ARGS=(--force)
  if [[ "$RELEASE_KEYCHAIN_ACTIVE" == "1" ]]; then
    CODESIGN_ARGS+=("${CODESIGN_KEYCHAIN_ARGS[@]}")
  fi

  # You need to sign from the inside out, each nested component separately.
  # Order and composition - from Sparkle documentation (sparkle-project.org, section
  # about the sandbox and signature of components).
  #
  # Recursive signing is prohibited here: it applies the same options to every
  # nested object even though Sparkle's components are signed differently.
  # Downloader.xpc must preserve its own entitlements, while the other binaries
  # must not inherit them.
  sign() {
    sealed --options runtime "$@"
  }

  # Apple's clock is asked over the network for every signature. A moment without
  # one is no reason to compile everything again.
  sealed() {
    local pause
    for pause in 2 5 15 45; do
      codesign "${CODESIGN_ARGS[@]}" --timestamp --sign "$DEVELOPER_ID" "$@" && return
      echo "codesign: trying again in $pause s"
      sleep "$pause"
    done
    codesign "${CODESIGN_ARGS[@]}" --timestamp --sign "$DEVELOPER_ID" "$@"
  }

  # A bare executable has no Info.plist, so without an explicit identifier
  # codesign derives one from the file name.
  sign --identifier "$CLI_IDENTIFIER" "$CLI"
  # No entitlement. MLX has macOS compile its kernels, in a process of the
  # system, and writes no machine code into its own memory.
  if [[ "$LESSON_HELPER" == "1" ]]; then
    sign --identifier "$LESSONS_IDENTIFIER" "$LESSONS"
  fi

  sign "$SPARKLE_VERSION/XPCServices/Installer.xpc"
  # The only component that Sparkle specifically tells to save
  #entitlements. Our application is not in the sandbox, and now there is an empty list -
  # but this is exactly the place where the right to the network will appear if the sandbox is ever
  # will turn on. The flag is placed in advance so that the signature does not eat it silently.
  sign --preserve-metadata=entitlements "$SPARKLE_VERSION/XPCServices/Downloader.xpc"
  sign "$SPARKLE_VERSION/Autoupdate"
  sign "$SPARKLE_VERSION/Updater.app"
  sign "$SPARKLE"

  # Application last. We set the identifier explicitly so that it does not depend on
  # product name and build settings.
  sign --identifier "$BUNDLE_ID" --entitlements "$APP_ENTITLEMENTS" "$APP_PATH"

  # Verify the outer seal and every expected nested code object independently.
  # This makes a missing/replaced helper visible and avoids recursive verification
  # silently changing which code is considered part of the release.
  step "Checking signature"
  codesign --verify --strict --verbose=2 "$APP_PATH"

  # Why check: the missing component will remain with an ad-hoc signature
  # builds. Notarization will reject this, and if it misses it, it will break down
  # installing the update. We check the identity of each component with
  # application identity.
  APP_AUTHORITY=$(codesign -dvv "$APP_PATH" 2>&1 | sed -n 's/^Authority=//p' | head -1)
  echo "credentials: ${APP_AUTHORITY:-ad-hoc}"
  for component in "${NESTED_CODE_COMPONENTS[@]}"; do
    codesign --verify --strict --verbose=2 "$component"
    authority=$(codesign -dvv "$component" 2>&1 | sed -n 's/^Authority=//p' | head -1)
    if [[ "$authority" != "$APP_AUTHORITY" ]]; then
      echo "The component is not signed by the same identity: $component" >&2
      echo "application: ${APP_AUTHORITY:-ad-hoc}" >&2
      echo "component: ${authority:-ad-hoc}" >&2
      exit 1
    fi
  done
  echo "the attached code is signed by the same identity"
else
  # After thinning and adding license resources, signing ready Sparkle
  # components are no longer valid. The non-publishing artifact must still pass
  # strict local code verification, so rebuild the ad-hoc signature from the
  # inside out. A normal local probe uses its .dev identity; the production
  # identifier is available only in the ephemeral CI topology check.
  if [[ "$UNSIGNED_RELEASE_TOPOLOGY" == "1" ]]; then
    step "Applying verifiable ad-hoc signatures to the CI Release topology"
  else
    step "Applying verifiable ad-hoc signatures to the Debug probe"
  fi
  codesign --force --sign - --identifier "$CLI_IDENTIFIER" "$CLI"
  # With the hardened runtime here too, so that CI runs the helper under the
  # limits it has in a release.
  if [[ "$LESSON_HELPER" == "1" ]]; then
    codesign --force --options runtime --sign - --identifier "$LESSONS_IDENTIFIER" "$LESSONS"
  fi
  codesign --force --sign - "$SPARKLE_VERSION/XPCServices/Installer.xpc"
  codesign --force --sign - --preserve-metadata=entitlements \
    "$SPARKLE_VERSION/XPCServices/Downloader.xpc"
  codesign --force --sign - "$SPARKLE_VERSION/Autoupdate"
  codesign --force --sign - "$SPARKLE_VERSION/Updater.app"
  codesign --force --sign - "$SPARKLE"
  codesign --force --sign - --identifier "$BUNDLE_ID" \
    --entitlements "$APP_ENTITLEMENTS" "$APP_PATH"
  codesign --verify --strict --verbose=2 "$APP_PATH"
  for component in "${NESTED_CODE_COMPONENTS[@]}"; do
    codesign --verify --strict --verbose=2 "$component"
  done
fi

step "Assembling the image"
STAGING="$DMG_DIR/staging"
mkdir -p "$STAGING"
cp -R "$APP_PATH" "$STAGING/"
ln -s /Applications "$STAGING/Applications"
# How its window looks: the app, an arrow, Applications. Made by lay-out-dmg.py.
if [[ -f apps/macos/DiskImage/DS_Store ]]; then
  mkdir "$STAGING/.background"
  cp apps/macos/DiskImage/background.png "$STAGING/.background/"
  cp apps/macos/DiskImage/DS_Store "$STAGING/.DS_Store"
fi

# PlistBuddy, not defaults: defaults silently crashed along the way, and the fallback
# signed the image with someone else's version - release v0.1.0 with application 0.2.0 inside.
VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP_PATH/Contents/Info.plist")
DMG_PATH="$DMG_DIR/$DMG_BASENAME-$VERSION.dmg"

# LZMA takes a fifth less than UDZO, and every macOS that Ramble runs on opens it.
hdiutil create -volname "$APP_NAME" -srcfolder "$STAGING" -ov -format ULMO "$DMG_PATH" >/dev/null
rm -rf "$STAGING"

if [[ -n "$DEVELOPER_ID" ]]; then
  step "Signing DMG"
  sealed "$DMG_PATH"
  codesign --verify --verbose=2 "$DMG_PATH"
fi
hdiutil verify "$DMG_PATH" >/dev/null

if [[ -n "$DEVELOPER_ID" && ${#NOTARY_ARGS[@]} -gt 0 ]]; then
  if [[ "$REQUIRE_OFFLINE_RECOGNITION" != "1" ]]; then
    echo "A notarized build requires recognition with network denied." >&2
    exit 1
  fi
  step "Sending for notarization (this takes a few minutes)"
  NOTARY_RESULT=""
  NOTARY_ID=""
  NOTARY_COMMAND_STATUS=1
  NOTARY_STARTED_AT=$(date -u +%s)

  # Upload and wait are separated intentionally. notarytool can get the ID from
  # server, but fail with connectTimeout during subsequent polling. In this
  # in this case, re-upload is not needed: we find the latest submission by name and
  # we continue to wait for him.
  recover_recent_notary_id() {
    local history_json
    history_json=$(xcrun notarytool history \
      "${NOTARY_ARGS[@]}" --output-format json) || return 1
    NOTARY_HISTORY_JSON="$history_json" python3 - \
      "$(basename "$DMG_PATH")" "$NOTARY_STARTED_AT" <<'PY'
import datetime
import json
import os
import sys

name = sys.argv[1]
started_at = int(sys.argv[2])
payload = json.loads(os.environ["NOTARY_HISTORY_JSON"])
for item in payload.get("history", []):
    if item.get("name") != name:
        continue
    created = item.get("createdDate", "")
    try:
        created_at = int(datetime.datetime.fromisoformat(
            created.replace("Z", "+00:00")
        ).timestamp())
    except ValueError:
        continue
    if created_at >= started_at - 300:
        print(item["id"])
        break
PY
  }

  for attempt in 1 2 3; do
    if [[ -z "$NOTARY_ID" ]]; then
      set +e
      NOTARY_SUBMIT_RESULT=$(xcrun notarytool submit \
        "$DMG_PATH" "${NOTARY_ARGS[@]}" --output-format json)
      NOTARY_COMMAND_STATUS=$?
      set -e
      if [[ $NOTARY_COMMAND_STATUS -eq 0 ]]; then
        NOTARY_ID=$(printf '%s' "$NOTARY_SUBMIT_RESULT" \
          | /usr/bin/plutil -extract id raw -o - - 2>/dev/null || true)
      else
        sleep 2
        NOTARY_ID=$(recover_recent_notary_id || true)
        if [[ -n "$NOTARY_ID" ]]; then
          echo "upload accepted; continuing submission $NOTARY_ID after network failure"
        fi
      fi
    fi

    if [[ -n "$NOTARY_ID" ]]; then
      set +e
      NOTARY_RESULT=$(xcrun notarytool wait "$NOTARY_ID" \
        "${NOTARY_ARGS[@]}" --timeout 30m --output-format json)
      NOTARY_COMMAND_STATUS=$?
      set -e
      [[ $NOTARY_COMMAND_STATUS -eq 0 ]] && break
    fi

    if [[ $attempt -lt 3 ]]; then
      echo "notarytool: temporary network failure, trying $((attempt + 1)) of 3"
    fi
  done

  [[ $NOTARY_COMMAND_STATUS -eq 0 ]] || {
    echo "notarytool did not complete submission after three attempts." >&2
    exit 1
  }

  NOTARY_STATUS=$(printf '%s' "$NOTARY_RESULT" | /usr/bin/plutil -extract status raw -o - - 2>/dev/null || true)
  RESULT_NOTARY_ID=$(printf '%s' "$NOTARY_RESULT" | /usr/bin/plutil -extract id raw -o - - 2>/dev/null || true)
  [[ -n "$RESULT_NOTARY_ID" ]] && NOTARY_ID="$RESULT_NOTARY_ID"
  echo "  status: ${NOTARY_STATUS:-unknown}; id: ${NOTARY_ID:-unknown}"
  if [[ "$NOTARY_STATUS" != "Accepted" ]]; then
    if [[ -n "$NOTARY_ID" ]]; then
      xcrun notarytool log "$NOTARY_ID" "${NOTARY_ARGS[@]}" || true
    fi
    echo "Notarization rejected." >&2
    exit 1
  fi
  # It fetches Apple's answer, too.
  xcrun stapler staple "$DMG_PATH" || { sleep 10; xcrun stapler staple "$DMG_PATH"; }
  xcrun stapler validate "$DMG_PATH"
  spctl --assess --type open --context context:primary-signature --verbose=2 "$DMG_PATH"
  step "Notarized"
else
  if [[ "$REQUIRE_NOTARIZATION" == "1" ]]; then
    echo "Notarization is required, but Developer ID or credentials are not specified." >&2
    exit 1
  fi
  echo "Notarization missing: this is not an installable beta"
fi

step "Mounting and checking the exact DMG"
if [[ -n "$DEVELOPER_ID" ]]; then
  REQUIRE_DEVELOPER_ID_VALUE=1
else
  REQUIRE_DEVELOPER_ID_VALUE=0
fi
EXPECTED_APP_NAME="$APP_NAME" \
EXPECTED_BUNDLE_ID="$BUNDLE_ID" \
EXPECTED_VERSION="$PROJECT_VERSION" \
EXPECTED_BUILD="$EXPECTED_BUILD_NUMBER" \
EXPECTED_MIN_OS="$EXPECTED_MIN_OS" \
EXPECTED_FEED_URL="$OFFICIAL_FEED_URL" \
EXPECTED_PUBLIC_KEY="$PERMANENT_PUBLIC_KEY" \
REQUIRE_DEVELOPER_ID="$REQUIRE_DEVELOPER_ID_VALUE" \
REQUIRE_OFFLINE_RECOGNITION="$REQUIRE_OFFLINE_RECOGNITION" \
REQUIRE_LESSON_HELPER="$LESSON_HELPER" \
APPLE_SILICON_ONLY="$APPLE_SILICON_ONLY" \
./scripts/smoke-installed-artifact.sh "$DMG_PATH"

shasum -a 256 "$DMG_PATH" | tee "$DMG_PATH.sha256"
# 0.72 was twice as big as the version before, and nobody saw it.
megabytes() { echo "$((($1 + 500000) / 1000000)) MB"; }
LAST_SIZE=$(sed -n '/<enclosure .* length="/{s/.* length="\([0-9]*\)".*/\1/p;q;}' docs/appcast.xml)
echo ""
echo "Done: $DMG_PATH, $(megabytes "$(stat -f%z "$DMG_PATH")"). The last one in the feed: $(megabytes "${LAST_SIZE:-0}")"
