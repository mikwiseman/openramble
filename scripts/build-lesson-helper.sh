#!/bin/bash
# Build ramble-lessons, the program behind "Learn my voice" (Packages/LessonHelper).
#
#   ./scripts/build-lesson-helper.sh               into artifacts/lesson-helper
#   ./scripts/build-lesson-helper.sh some/folder   into that folder instead
#   ./scripts/build-lesson-helper.sh --check       only says whether this Mac can
#
# The folder then holds:
#   ramble-lessons          the program, for Apple silicon only
#   mlx-swift_Cmlx.bundle   its kernels for the graphics processor
#   lessons-LICENSES.txt    the licences of everything compiled into it
#   ramble-lessons.dSYM     its symbols, for the archive of a release
#
# build-dmg.sh calls this and puts the result into the application. A Debug
# build in Xcode takes what lies in artifacts/lesson-helper, if anything does.
#
# The first build takes minutes, the next ones use what it left in
# artifacts/lesson-helper-build. LESSON_HELPER_FRESH=1 forgets that first, and
# the signed image of a normal version always does.
#
# xcodebuild, because `swift build` makes no Metal library before Swift 6.4
# (https://github.com/ml-explore/mlx-swift#xcodebuild).

set -euo pipefail
cd "$(dirname "$0")/.."

# shellcheck source=lib/lesson-helper.sh
source scripts/lib/lesson-helper.sh

MIN_OS="14.0"
# What Package.swift asks for by version, by commit: a tag can be moved.
# A new version of MLX changes both, here and there, in one commit.
MLX_COMMIT="4838dd67987ffb10bfa75005cdf5f8766171d3e8"      # mlx-swift 0.33.1
NUMERICS_COMMIT="0c0290ff6b24942dadb83a929ffaaa1481df04a2" # swift-numerics 1.1.1

fail() {
  echo "$1" >&2
  exit 1
}

# --- Can this Mac build it? -----------------------------------------------

[[ "$(uname -s)" == "Darwin" ]] || fail "The lesson helper can only be built on a Mac."

SWIFT=$(xcrun swift --version 2>/dev/null \
  | sed -nE 's/.*Swift version ([0-9]+\.[0-9]+).*/\1/p' | head -1 || true)
if [[ -z "$SWIFT" ]] || (( ${SWIFT%.*} * 100 + ${SWIFT#*.} < 603 )); then
  fail "The lesson helper needs Swift 6.3, which comes with Xcode 26.4. The chosen Xcode has ${SWIFT:-none}:
  $(xcode-select -p 2>/dev/null || echo "no Xcode")
Choose a newer one with xcode-select or DEVELOPER_DIR. LESSON_HELPER=0 ./scripts/build-dmg.sh
builds the app without the helper; it then does not offer to learn a voice."
fi
xcrun metal --version >/dev/null 2>&1 \
  || fail "This Xcode has no Metal compiler. Download it once: xcodebuild -downloadComponent MetalToolchain"

if [[ "${1:-}" == "--check" ]]; then
  echo "This Mac can build the lesson helper (Swift $SWIFT)."
  exit 0
fi

# --- Build ------------------------------------------------------------------

OUT="${1:-artifacts/lesson-helper}"
WORK="$PWD/artifacts/lesson-helper-build"
PACKAGES="$WORK/SourcePackages"
PRODUCTS="$WORK/Build/Products/Release"
LOG="$WORK/build.log"

if [[ "${LESSON_HELPER_FRESH:-0}" == "1" ]]; then
  rm -rf "$WORK"
fi
mkdir -p "$WORK"

# Xcode 26 makes a scheme for every product of a package, Xcode 27 only one, with the name of the package.
# No -derivedDataPath here: xcodebuild takes it only together with a scheme, and refuses -list with it.
SCHEME=ramble-lessons
SCHEMES=$(cd Packages/LessonHelper && xcodebuild -list -clonedSourcePackagesDirPath "$PACKAGES" 2>/dev/null || true)
if [[ "$SCHEMES" == *Schemes:* ]] && ! grep -Eq '^[[:space:]]*ramble-lessons$' <<< "$SCHEMES"; then
  SCHEME=LessonHelper
fi

in_package() {
  (cd Packages/LessonHelper && xcodebuild "$@" \
    -scheme "$SCHEME" \
    -derivedDataPath "$WORK" \
    -clonedSourcePackagesDirPath "$PACKAGES") > "$LOG" 2>&1 || {
    grep -E "error:|does not contain a scheme" "$LOG" | sort -u | head -20 >&2 || true
    fail "The lesson helper was not built. The whole log: $LOG"
  }
}

expect_commit() {
  local commit
  commit=$(git -C "$PACKAGES/checkouts/$1" rev-parse HEAD 2>/dev/null || true)
  [[ "$commit" == "$2" ]] \
    || fail "$1 is at ${commit:-no commit}, expected $2.
Read what changed, then change the version in Packages/LessonHelper/Package.swift and the commit in this script."
}

echo "→ Lesson helper: fetching MLX"
in_package -resolvePackageDependencies
expect_commit mlx-swift "$MLX_COMMIT"
expect_commit swift-numerics "$NUMERICS_COMMIT"

echo "→ Lesson helper: building (Swift $SWIFT)"
# Nothing of the last build may stand in for a file that this one did not make.
rm -rf "$PRODUCTS/ramble-lessons" "$PRODUCTS/ramble-lessons.dSYM" "$PRODUCTS/mlx-swift_Cmlx.bundle"
in_package build \
  -configuration Release \
  -destination 'generic/platform=macOS' \
  ARCHS=arm64 ONLY_ACTIVE_ARCH=NO \
  MACOSX_DEPLOYMENT_TARGET="$MIN_OS" \
  DEAD_CODE_STRIPPING=YES \
  DEBUG_INFORMATION_FORMAT=dwarf-with-dsym \
  COMPILER_INDEX_STORE_ENABLE=NO \
  CODE_SIGNING_ALLOWED=NO

# --- Is it what it should be? -----------------------------------------------

PROGRAM="$PRODUCTS/ramble-lessons"
check_lesson_helper "$PROGRAM" "$PRODUCTS/mlx-swift_Cmlx.bundle" "$MIN_OS"
[[ -d "$PROGRAM.dSYM" ]] || fail "The lesson helper has no symbols: $PROGRAM.dSYM"

# MLX's ring of computers stays compiled in and cannot be left out, so the
# program names sockets. It shuts them for itself before anything else; here is
# only checked that the call is there and that the second way, JACCL, is not.
# smoke-installed-artifact.sh asks the finished program to try.
IMPORTS=$(nm -u "$PROGRAM")
grep -Eq '(^|[[:space:]])_sandbox_init$' <<< "$IMPORTS" \
  || fail "The lesson helper does not shut its network: it never calls sandbox_init."
if LC_ALL=C grep -aqF 'librdma.dylib' "$PROGRAM"; then
  fail "MLX was built with JACCL, its way to other computers. Package.swift must ask for mlx-swift with traits: []."
fi

# Only what macOS brings. Anything else would have to be put into the app too.
FOREIGN=$(otool -L "$PROGRAM" | awk 'NR > 1 { print $1 }' \
  | grep -vE '^(/usr/lib|/System/Library)/' || true)
[[ -z "$FOREIGN" ]] || fail "The lesson helper needs libraries that macOS does not have:
$FOREIGN"

# --- The result ---------------------------------------------------------------

mkdir -p "$OUT"
rm -rf "$OUT/ramble-lessons" "$OUT/ramble-lessons.dSYM" "$OUT/mlx-swift_Cmlx.bundle" "$OUT/lessons-LICENSES.txt"
cp "$PROGRAM" "$OUT/ramble-lessons"
cp -R "$PROGRAM.dSYM" "$OUT/ramble-lessons.dSYM"
cp -R "$PRODUCTS/mlx-swift_Cmlx.bundle" "$OUT/mlx-swift_Cmlx.bundle"

# The names of functions stay in the dSYM. Stripping ends the linker's own
# signature, and a Mac opens no unsigned arm64 program, so it gets a new one;
# build-dmg.sh signs it again with the identity of the application.
{ xcrun strip "$OUT/ramble-lessons" \
  && codesign --force --sign - --identifier is.waiwai.dictation.lessons "$OUT/ramble-lessons"
} > "$LOG" 2>&1 || fail "The lesson helper could not be stripped and signed: $(cat "$LOG")"

# The texts come from the same commits the program was built from. Some parts of
# MLX carry their licence only at the head of a source file.
notice_in() {
  awk -v name="$2" '
    function finish() { if (index(block, name)) { printf "%s", block; found = 1; exit }; block = "" }
    /^\/\*/ { inside = 1 }
    inside || /^\/\// { block = block $0 "\n"; if (/\*\//) { inside = 0; finish() }; next }
    { finish() }
    END { if (!found) exit 1 }
  ' "$1" || fail "The notice of $2 is no longer in $1."
}
license() {
  printf '\n\n======== %s ========\n\n' "$1"
  if [[ -n "${3:-}" ]]; then
    notice_in "$2" "$3"
  else
    [[ -s "$2" ]] || fail "No licence at $2"
    cat "$2"
  fi
}
CMLX="$PACKAGES/checkouts/mlx-swift/Source/Cmlx"
{
  echo "Third-party software in ramble-lessons, the program that teaches Ramble your voice."
  license "MLX Swift" "$PACKAGES/checkouts/mlx-swift/LICENSE"
  license "MLX" "$CMLX/mlx/LICENSE"
  license "MLX C" "$CMLX/mlx-c/LICENSE"
  license "metal-cpp" "$CMLX/metal-cpp/LICENSE.txt"
  license "{fmt}" "$CMLX/fmt/LICENSE"
  license "JSON for Modern C++" "$CMLX/json/LICENSE.MIT"
  license "Swift Numerics" "$PACKAGES/checkouts/swift-numerics/LICENSE.txt"
  license "PocketFFT, in MLX" "$CMLX/mlx/mlx/3rdparty/pocketfft.h" "Max-Planck-Society"
  license "Small vector from V8, in MLX" "$CMLX/mlx/mlx/small_vector.h" "the V8 project authors"
  license "ThreadPool, in MLX" "$CMLX/mlx/mlx/threadpool.h" "Jakob Progsch"
  license "expm1f, in MLX" "$CMLX/mlx/mlx/backend/metal/kernels/expm1f.h" "Norbert Juffa"
  license "cexpf from Thrust, in MLX" "$CMLX/mlx/mlx/backend/metal/kernels/cexpf.h" "NVIDIA Corporation"
} > "$OUT/lessons-LICENSES.txt"

echo "→ Lesson helper: $OUT"
(cd "$OUT" && du -sh ramble-lessons mlx-swift_Cmlx.bundle | sed 's/^/  /')
