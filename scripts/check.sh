#!/bin/bash
# What should be green before a commit, and at night all the rest.
#
# ./scripts/check.sh           the core that every version waits for: minutes, not a quarter of an hour
# ./scripts/check.sh --all     every test: packages, shared core and application
# ./scripts/check.sh --fast    all of it without the application
# ./scripts/check.sh --app     the application only
# ./scripts/check.sh --ios     the iPhone app, in the iOS Simulator (CI runs it on
#                              every pull request; it needs an iOS simulator here)
# ./scripts/check.sh packages mac-core    these parts, by the names CI has for them:
#                              network-surface core packages mac-core mac-app iphone
#                              and voice: the core's tests that need the real voice
#
# The core is what scripts/ci/core-tests.txt names: no lost word, the microphone, privacy,
# updates, a Ramble that opens. The same command decides at GitHub, on the Mac mini and on
# the Mac that makes the version.
#
# A part that was green is not run a second time for exactly the same files,
# Xcode, macOS and models: scripts/ci/proof.py keeps a note of it, committed or
# not. CHECK_AGAIN=1 runs it nevertheless.
#
# The script itself fixes the build freeze, which everyone else stumbles over: SwiftPM
# asks Keychain for credentials for the binary artifact download host
# Sparkle, but there is no one to show the dialog from the terminal - and the request waits forever, at 0%
# CPU, without a single line in the log. It can be treated by placing the artifact once
# to the shared cache by running with --disable-keychain; then xcodebuild takes it
# does not go from there to Keychain at all.
#
# The cache is shared and survives DerivedData deletion, but does not survive purge
# ~/Library/Caches. Therefore, the check is cheap and done every time.

set -euo pipefail
cd "$(dirname "$0")/.."

ARTIFACT_CACHE="$HOME/Library/Caches/org.swift.swiftpm/artifacts"

green() { printf '\033[32m%s\033[0m\n' "$1"; }
red()   { printf '\033[31m%s\033[0m\n' "$1"; }

fail() { red "$1"; exit 1; }

# --- Warming up the binary artifact cache ---------------------------------------

warm_artifact_cache() {
  # We take the revision from project.yml, and not hardcode: when updating Sparkle
  # The cache will warm up for the new version on its own, without editing this script.
  local revision
  revision=$(sed -n 's/^ *revision: *\([0-9a-f]\{40\}\).*/\1/p' apps/macos/project.yml | head -1)
  [[ -n "$revision" ]] || fail "Can't find Sparkle revision in apps/macos/project.yml"

  if compgen -G "$ARTIFACT_CACHE/*Sparkle*" > /dev/null 2>&1; then
    return 0
  fi

  echo "→ Artifact cache is empty - I'm warming it up (otherwise xcodebuild will hang on Keychain)"
  local work
  work=$(mktemp -d)
  mkdir -p "$work/Sources/Warm"
  cat > "$work/Package.swift" <<SWIFT
// swift-tools-version:5.9
import PackageDescription
let package = Package(
    name: "Warm",
    platforms: [.macOS(.v13)],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", revision: "$revision")
    ],
    targets: [
        .target(name: "Warm", dependencies: [.product(name: "Sparkle", package: "Sparkle")])
    ]
)
SWIFT
  echo "public let warm = 1" > "$work/Sources/Warm/Warm.swift"

  if (cd "$work" && swift build --disable-keychain > /dev/null 2>&1); then
    green "cache is warm"
  else
    rm -rf "$work"
    fail "Failed to warm up the artifact cache.
Check the network: curl -sSI https://github.com/sparkle-project/Sparkle/releases/latest | head -1"
  fi
  rm -rf "$work"
}

# --- Never the same twice ---------------------------------------------------

# once <part> <function>
once() {
  local part="$1" note
  note=$(python3 scripts/ci/proof.py here "$part")
  if [[ -e "$note" && "${CHECK_AGAIN:-0}" != "1" ]]; then
    green "$part: was green on this Mac for exactly these files"
    return 0
  fi
  "$2"
  # What changed while the tests ran, they may not have seen.
  if [[ "$(python3 scripts/ci/proof.py here "$part")" == "$note" ]]; then
    mkdir -p "$(dirname "$note")"
    find "$(dirname "$note")" -name 'proof-*' -mtime +14 -delete
    : > "$note"
  fi
}

# --- Steps ------------------------------------------------------------------

# What scripts/ci/mac-tests.py says at its end, and which tests needed a second try.
said_side_by_side() {
  grep -E "^  (red at first|green alone)|: Executed [0-9]+ tests, with|^Longest: |^Side by side" "$1"
}

build_packages() {
  local log package
  log=$(mktemp)
  for package in "$@"; do
    echo "→ $package"
    # -warnings-as-errors because that is what CI does. Without it this script
    # said "everything is green" on code CI then rejected, which is worse than
    # no check at all: it spends the trust it was built to earn.
    if ! swift build --package-path "Packages/$package" --build-tests \
         -Xswiftc -warnings-as-errors > "$log" 2>&1; then
      grep "error:" "$log" | head -20 || true
      rm -f "$log"
      fail "$package does not compile."
    fi
  done
  rm -f "$log"
}

# test_side_by_side <what they are> <words for mac-tests.py>
test_side_by_side() {
  local log what="$1"
  shift
  log=$(mktemp)
  echo "→ $what, side by side"
  if ./scripts/ci/mac-tests.py "$@" > "$log" 2>&1; then
    said_side_by_side "$log"
    rm -f "$log"
  else
    grep -E "error:|^  red" "$log" | tail -40 || true
    rm -f "$log"
    fail "$what: not all were green."
  fi
}

run_packages() {
  build_packages DictationCore LocalASR VoiceLessons
  test_side_by_side "Tests of the packages" DictationCore LocalASR VoiceLessons
}

run_core() {
  # Beside each other: neither keeps all processors busy, and a version waits for both.
  local app packages red=0
  (build_app_tests) & app=$!
  (build_packages DictationCore LocalASR) & packages=$!
  wait "$app" || red=1
  wait "$packages" || red=1
  [[ "$red" == 0 ]] || exit 1
  test_side_by_side "The core" --core app DictationCore LocalASR
  [[ -n "${WAI_MODELS_ROOT:-}" ]] \
    || echo "  Nothing dictated with the real voice: WAI_MODELS_ROOT would say where it lies."
}

run_voice() {
  build_packages LocalASR
  test_side_by_side "Dictating with the real voice" --core LocalASR
}

# Its graphics code too, so only here: GitHub's Macs have no graphics chip that the engine
# takes, and are slower than some of these tests allow.
run_engine() {
  echo "→ The recognition engine's own tests"
  command -v cmake > /dev/null || fail "cmake is not installed (brew install cmake)."
  local log
  log=$(mktemp)
  if ./scripts/ci/engine-tests.sh > "$log" 2>&1; then
    grep "tests passed" "$log"
    rm -f "$log"
  else
    grep -E "error:|^ *FAIL|\*\*\*" "$log" | head -40 || true
    rm -f "$log"
    fail "The engine's own tests: not all were green."
  fi
}

run_shared_core() {
  run_engine
  echo "→ Shared core"
  command -v cargo > /dev/null || fail "cargo is not installed; the shared core cannot be checked."

  # A local toolchain older than the pinned one runs an older clippy, which has
  # fewer lints. It will call code green that CI then rejects — the exact
  # failure mode this script exists to prevent, so it is said out loud.
  local pinned local_version
  pinned=$(sed -n 's/^channel = "\(.*\)"/\1/p' rust-toolchain.toml)
  local_version=$(cargo --version | awk '{print $2}')
  if [[ -n "$pinned" && "$pinned" != "$local_version" ]]; then
    echo "  note: local Rust is $local_version, CI pins $pinned."
    echo "        Lint results here are advisory; CI is authoritative."
  fi
  local log
  log=$(mktemp)
  # The same gate CI runs. Saying "green" here on code CI then rejects spends
  # exactly the trust this script exists to earn.
  # The same scope CI uses: the core crates. The desktop app is built by its
  # own job, because on Linux it needs GTK and WebKit and a missing system
  # library is not a regression in the shared logic.
  CORE_PACKAGES=(-p ramble-core -p ramble-text -p ramble-model -p ramble-audio -p ramble-history -p ramble-engine -p ramble-recall -p ramble-sync -p ramble-page -p ramble-web -p ramble-game)
  if cargo fmt --all --check > "$log" 2>&1 \
     && cargo clippy "${CORE_PACKAGES[@]}" --all-targets --all-features -- -D warnings >> "$log" 2>&1 \
     && cargo test "${CORE_PACKAGES[@]}" --all-features >> "$log" 2>&1; then
    # Sum every suite rather than tailing: the last line is the doc-test run,
    # which reports zero and reads like nothing happened.
    awk '/^test result: ok/ { total += $4 } END { printf "\t Executed %d tests, with 0 failures\n", total }' "$log"
  else
    grep -E "^error|panicked|FAILED|Diff in" "$log" | head -20 || true
    rm -f "$log"
    fail "Shared core checks failed."
  fi
  rm -f "$log"

  # One design language, generated into both platforms. Typing the numbers
  # twice is what makes them drift.
  ./scripts/generate-tokens.py --check > /dev/null \
    || fail "The visual tokens no longer match design/tokens.json; run scripts/generate-tokens.py."
  python3 scripts/tests/test_design_system.py 2> /dev/null \
    || fail "design/system no longer says what the code does; run scripts/tests/test_design_system.py."

  # The bridge the macOS migration crosses. Built here so an API change Swift
  # cannot call fails now rather than at migration time.
  echo "→ Swift calls the core"
  if ./scripts/build-ffi.sh > /dev/null 2>&1 \
     && swift test --package-path Packages/RambleCoreFFI > /dev/null 2>&1; then
    green "the boundary holds"
  else
    fail "The Swift bridge to the shared core failed."
  fi

  # The fixtures are recordings of the shipping Swift pipeline. Regenerating
  # them is how a change to DictationCore that the port has not followed gets
  # noticed here rather than on a Windows machine three phases from now.
  echo "→ Core matches macOS"
  local generator=core/conformance/generator
  if swift build --package-path "$generator" > /dev/null 2>&1 \
     && "$generator/.build/debug/GenerateFixtures" \
          core/conformance/corpus-text.json \
          core/conformance/fixtures/text/pipeline.json 2> /dev/null; then
    git diff --quiet -- core/conformance/fixtures \
      || fail "The macOS pipeline or starter dictionary no longer matches what is committed."
    cargo test -p ramble-text --test conformance > /dev/null 2>&1 \
      && cargo test -p ramble-core --test voice_lock_conformance > /dev/null 2>&1 \
      && cargo test -p ramble-core --test draft_hold_conformance > /dev/null 2>&1 \
      || fail "The Rust core no longer reproduces what macOS produced."
    green "both implementations agree"
  else
    fail "Could not regenerate the conformance fixtures."
  fi
}

build_app_tests() {
  # The application links the shared core, whose binary is generated rather
  # than committed.
  ./scripts/build-ffi.sh > /dev/null 2>&1 || fail "The shared core could not be built for Swift."
  warm_artifact_cache
  echo "→ Generating a project"
  local xcodegen
  xcodegen=$(scripts/pinned-xcodegen.sh)
  (cd apps/macos && "$xcodegen" generate > /dev/null)

  echo "→ The application and its tests"
  local log
  log=$(mktemp)
  if ! (cd apps/macos && xcodebuild -project OpenRamble.xcodeproj -scheme OpenRamble \
        -destination 'platform=macOS,arch=arm64' CODE_SIGNING_ALLOWED=NO \
        build-for-testing) > "$log" 2>&1; then
    grep -E "error:" "$log" | head -40 || true
    rm -f "$log"
    fail "The application does not compile."
  fi
  rm -f "$log"
}

run_app() {
  build_app_tests
  test_side_by_side "Application tests" app

  local log
  echo "→ Application artifact"
  log=$(mktemp)
  if (cd apps/macos && xcodebuild -project OpenRamble.xcodeproj -scheme OpenRamble \
        -configuration Debug -destination 'platform=macOS,arch=arm64' \
        CODE_SIGNING_ALLOWED=NO build) > "$log" 2>&1; then
    :
  else
    grep -E "error:" "$log" | head -20 || true
    rm -f "$log"
    fail "Application artifact build failed."
  fi
  rm -f "$log"

  local settings built_products_dir full_product_name app
  settings=$(cd apps/macos && xcodebuild -project OpenRamble.xcodeproj \
    -scheme OpenRamble -configuration Debug -destination 'platform=macOS,arch=arm64' \
    -showBuildSettings 2>/dev/null)
  built_products_dir=$(sed -n 's/^ *BUILT_PRODUCTS_DIR = //p' <<<"$settings" | head -1)
  full_product_name=$(sed -n 's/^ *FULL_PRODUCT_NAME = //p' <<<"$settings" | head -1)
  app="$built_products_dir/$full_product_name"
  if [[ -e "$app/Contents/MacOS/openramble-mcp" ]]; then
    fail "The dictation-only artifact unexpectedly contains openramble-mcp."
  fi
  [[ ! -e "$app/Contents/MacOS/openramble-asr-worker" ]] \
    || fail "The application still embeds the retired ASR worker."
  [[ -x "$app/Contents/MacOS/openramble-cli" ]] \
    || fail "The application does not embed the openramble CLI."
  [[ ! -e "$app/Contents/Frameworks/CTranscribe.framework" ]] \
    || fail "The application still embeds the retired CTranscribe runtime."
}

run_ios() {
  echo "→ iPhone app"
  ./scripts/test-ios.sh || fail "The iPhone app's build or tests failed."
}

run_network_gate() {
  echo "→ Network Surface"
  ./scripts/check-network-surface.sh > /dev/null || fail "Network gate failed."
  green "the promise about the network stands"
  echo "→ Diagnostics Surface"
  ./scripts/check-diagnostics-surface.sh > /dev/null || fail "Diagnostics gate failed."
  green "diagnostics stay opt-in"
  ./scripts/check-tests-stay-away.sh > /dev/null || fail "A test reaches for the installed Ramble."
  green "tests leave the installed Ramble alone"
  ./scripts/check-long-functions.py || fail "A function grew too long for the compiler."
  green "everything compiles in reasonable time"
}

case "${1:---core}" in
  --core) PARTS=(network-surface core) ;;
  --all)  PARTS=(network-surface packages mac-core mac-app) ;;
  --fast) PARTS=(network-surface packages mac-core) ;;
  --app)  PARTS=(mac-app) ;;
  --ios)  PARTS=(iphone) ;;
  *)      PARTS=("$@") ;;
esac
for part in "${PARTS[@]}"; do
  case "$part" in
    # Takes seconds, and comes first because of it.
    network-surface) run_network_gate ;;
    core)            once core run_core ;;
    voice)           run_voice ;;
    packages)        once packages run_packages ;;
    mac-core)        once mac-core run_shared_core ;;
    mac-app)         once mac-app run_app ;;
    iphone)          once iphone run_ios ;;
    *)               fail "There is no part called $part; see the top of scripts/check.sh." ;;
  esac
done

green "
Green: ${PARTS[*]}."
