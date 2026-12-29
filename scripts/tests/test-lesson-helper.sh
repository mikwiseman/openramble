#!/bin/bash
# scripts/build-lesson-helper.sh must refuse every helper that would reach a
# person broken: built with the wrong Xcode or from another commit of MLX, for
# the wrong Mac or a newer macOS, without its kernels, or with a way to the
# network that Package.swift switches off.
#
# Apple's tools are replaced by stubs, so this runs anywhere in a second and
# says nothing about a real build. That one runs in CI's "Mac app and release".

set -euo pipefail

REPOSITORY_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
TEMP_DIRECTORY="$(mktemp -d)"
trap 'rm -rf "$TEMP_DIRECTORY"' EXIT

fail_test() {
  printf 'FAIL: %s\n' "$1" >&2
  sed 's/^/  /' "$TEMP_DIRECTORY/out" >&2 2>/dev/null || true
  exit 1
}

STUBS="$TEMP_DIRECTORY/stubs"
TREE="$TEMP_DIRECTORY/tree"
mkdir -p "$STUBS" "$TREE/scripts/lib" "$TREE/Packages/LessonHelper"
cp "$REPOSITORY_ROOT/scripts/build-lesson-helper.sh" "$TREE/scripts/"
cp "$REPOSITORY_ROOT/scripts/lib/lesson-helper.sh" "$TREE/scripts/lib/"

stub() {
  { echo '#!/bin/bash'; cat; } > "$STUBS/$1"
  chmod +x "$STUBS/$1"
}
stub uname <<< 'echo "${STUB_SYSTEM:-Darwin}"'
stub xcode-select <<< 'echo /Applications/Xcode.app/Contents/Developer'
stub codesign <<< 'exit 0'
stub lipo <<< 'echo "${STUB_ARCHS:-arm64}"'
stub vtool <<< 'printf "Load command 10\n    minos %s\n      sdk 26.5\n" "${STUB_MINOS:-14.0}"'
stub nm <<< 'printf "                 U _connect\n                 U _socket\n%s\n" "${STUB_IMPORTS-                 U _sandbox_init}"'
stub otool <<'EOF_STUB'
printf '%s:\n' "$2"
printf '\t%s (compatibility version 1.0.0, current version 1.0.0)\n' \
  /usr/lib/libSystem.B.dylib /usr/lib/swift/libswiftCore.dylib \
  /System/Library/Frameworks/Metal.framework/Versions/A/Metal ${STUB_LIBRARY:-}
EOF_STUB
stub xcrun <<'EOF_STUB'
case "$1" in
  swift) printf 'swift-driver version: 1.148.6 Apple Swift version %s (swiftlang-6.3.3.1.3 clang-2100.1.1.101)\nTarget: arm64-apple-macosx26.0\n' "${STUB_SWIFT:-6.3.3}" ;;
  metal) exit "${STUB_NO_METAL:-0}" ;;
  strip) exit 0 ;;
esac
EOF_STUB
stub git <<'EOF_STUB'
case "$2" in
  */mlx-swift) echo "${STUB_MLX:-4838dd67987ffb10bfa75005cdf5f8766171d3e8}" ;;
  */swift-numerics) echo 0c0290ff6b24942dadb83a929ffaaa1481df04a2 ;;
esac
EOF_STUB
stub xcodebuild <<'EOF_STUB'
[[ "$PWD" == */Packages/LessonHelper ]] || { echo "error: not in the package"; exit 65; }
work="" packages="" action="$1"
schemes="${STUB_SCHEMES:-LessonHelper-Package ramble-lessons}"
if [[ "$action" == "-list" ]]; then
  [[ " $* " != *" -derivedDataPath "* ]] || { echo "xcodebuild: error: -derivedDataPath needs a scheme" >&2; exit 64; }
  printf 'Information about workspace "LessonHelper":\n    Schemes:\n'
  printf '        %s\n' $schemes
  exit 0
fi
case " $* " in
  *" -scheme ramble-lessons "*) [[ " $schemes " == *" ramble-lessons "* ]] ;;
  *" -scheme LessonHelper "*) [[ "$schemes" == LessonHelper ]] ;;
  *) false ;;
esac || { echo "error: another scheme"; exit 65; }
while (($#)); do
  case "$1" in
    -derivedDataPath) work="$2" ;;
    -clonedSourcePackagesDirPath) packages="$2" ;;
  esac
  shift
done
if [[ "$action" == "-resolvePackageDependencies" ]]; then
  cmlx="$packages/checkouts/mlx-swift/Source/Cmlx"
  mkdir -p "$cmlx"/{mlx/mlx/3rdparty,mlx/mlx/backend/metal/kernels,mlx-c,metal-cpp,fmt,json} "$packages/checkouts/swift-numerics"
  for text in "$packages/checkouts/mlx-swift/LICENSE" "$cmlx"/{mlx/LICENSE,mlx-c/LICENSE,metal-cpp/LICENSE.txt,fmt/LICENSE,json/LICENSE.MIT} \
    "$packages/checkouts/swift-numerics/LICENSE.txt"; do
    echo "the text of ${text#"$packages/checkouts/"}" > "$text"
  done
  printf '/*\nCopyright Max-Planck-Society\n*/\ncode\n' > "$cmlx/mlx/mlx/3rdparty/pocketfft.h"
  printf '// Copyright 2018 the V8 project authors.\n// its terms\n\ncode\n' > "$cmlx/mlx/mlx/small_vector.h"
  printf '// Copyright Jakob Progsch\n#pragma once\n' > "$cmlx/mlx/mlx/threadpool.h"
  printf '// Copyright Apple Inc.\n\ncode\n\n// Copyright %s\n// his terms\n\ncode\n' "${STUB_AUTHOR:-Norbert Juffa}" \
    > "$cmlx/mlx/mlx/backend/metal/kernels/expm1f.h"
  printf '// Copyright NVIDIA Corporation\n\ncode\n' > "$cmlx/mlx/mlx/backend/metal/kernels/cexpf.h"
  exit 0
fi
[[ -z "${STUB_BUILD_FAILS:-}" ]] || { echo "LessonNet.swift:3:1: error: something is wrong"; exit 65; }
[[ -z "${STUB_BUILDS_NOTHING:-}" ]] || exit 0
products="$work/Build/Products/Release"
bundle="$products/mlx-swift_Cmlx.bundle/Contents/Resources"
mkdir -p "$products/ramble-lessons.dSYM" "$bundle"
printf 'program %s' "${STUB_NAMES:-}" > "$products/ramble-lessons"
chmod +x "$products/ramble-lessons"
[[ -n "${STUB_NO_KERNELS:-}" ]] || printf "MTLB\001\200\002\000\010\000\000${STUB_KERNELS:-\201\016\000\000\000}rest" > "$bundle/default.metallib"
EOF_STUB

build() {
  (cd / && env "$@" PATH="$STUBS:/usr/bin:/bin" "$TREE/scripts/build-lesson-helper.sh" ${ARGUMENT:-}) > "$TEMP_DIRECTORY/out" 2>&1
}
refuses() {
  local reason="$1" sentence="$2"
  shift 2
  if build "$@"; then fail_test "$reason passed"; fi
  grep -qF -- "$sentence" "$TEMP_DIRECTORY/out" || fail_test "$reason was refused without saying: $sentence"
}

HELPER="$TREE/artifacts/lesson-helper"
build STUB=0 || fail_test "a good helper was refused"
for part in ramble-lessons ramble-lessons.dSYM mlx-swift_Cmlx.bundle/Contents/Resources/default.metallib lessons-LICENSES.txt; do
  [[ -e "$HELPER/$part" ]] || fail_test "a good build left out $part"
done
for text in "the text of mlx-swift/LICENSE" "the text of mlx-swift/Source/Cmlx/fmt/LICENSE" \
  "the text of swift-numerics/LICENSE.txt" "Max-Planck-Society" "// its terms" "// his terms"; do
  grep -qF "$text" "$HELPER/lessons-LICENSES.txt" || fail_test "the licences leave out: $text"
done
if grep -q '^code$' "$HELPER/lessons-LICENSES.txt"; then fail_test "the licences hold more than notices"; fi

for version in 6.4.4 7.0; do
  build STUB_SWIFT="$version" || fail_test "Swift $version was refused"
done
build STUB_SCHEMES=LessonHelper || fail_test "Xcode 27, with one scheme for the whole package, was refused"
refuses "Swift 6.2" "needs Swift 6.3, which comes with Xcode 26.4. The chosen Xcode has 6.2" STUB_SWIFT=6.2.4
refuses "Swift 5.10" "needs Swift 6.3" STUB_SWIFT=5.10
refuses "Linux" "only be built on a Mac" STUB_SYSTEM=Linux
refuses "an Xcode without its Metal compiler" "xcodebuild -downloadComponent MetalToolchain" STUB_NO_METAL=1
ARGUMENT=--check refuses "the question whether it can be built" "needs Swift 6.3" STUB_SWIFT=6.2.4
rm -r "$TREE/artifacts"
ARGUMENT=--check build STUB=0 || fail_test "--check refused a good Mac"
[[ ! -e "$TREE/artifacts" ]] || fail_test "--check built something"

refuses "a moved tag of MLX" "mlx-swift is at 1111" STUB_MLX=1111
refuses "a failed build" "error: something is wrong" STUB_BUILD_FAILS=1
refuses "a universal helper" "must be arm64 and nothing else" STUB_ARCHS="x86_64 arm64"
refuses "a helper for a newer macOS" "must run on macOS 14.0, got 15.0" STUB_MINOS=15.0
refuses "a helper without kernels" "has no kernels" STUB_NO_KERNELS=1
refuses "kernels for a newer macOS" "kernels must run on macOS 14.0, got 26.2" STUB_KERNELS='\201\032\000\002\000'
refuses "kernels for an iPhone" "no version for macOS" STUB_KERNELS='\202\016\000\000\000'
refuses "a helper that never shuts its network" "never calls sandbox_init" STUB_IMPORTS=
refuses "a helper with JACCL" "traits: []" STUB_NAMES=/usr/lib/librdma.dylib
refuses "a library that macOS does not have" "@rpath/libswiftCompatibilitySpan.dylib" STUB_LIBRARY=@rpath/libswiftCompatibilitySpan.dylib
refuses "a licence that is gone" "The notice of Norbert Juffa is no longer in" STUB_AUTHOR=nobody

# What an earlier build left must not pass for what this one did not make.
build STUB=0 || fail_test "a good helper was refused after bad ones"
refuses "the program of an earlier build" "No lesson helper" STUB_BUILDS_NOTHING=1

# Into the application, over an older one, and out again without a trace.
build STUB=0
APP="$TEMP_DIRECTORY/OpenRamble.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/mlx-swift_Cmlx.bundle/Contents/Resources"
echo app > "$APP/Contents/MacOS/OpenRamble"
echo old > "$APP/Contents/Resources/mlx-swift_Cmlx.bundle/Contents/Resources/old.metallib"
# shellcheck source=../lib/lesson-helper.sh
source "$TREE/scripts/lib/lesson-helper.sh"
put_lesson_helper_in "$HELPER" "$APP"
[[ -x "$APP/Contents/MacOS/ramble-lessons" && -s "$APP/Contents/Resources/lessons-LICENSES.txt" ]] \
  || fail_test "the helper is not in the application"
# MLX looks for its kernels from the program's own folder.
[[ -s "$APP/Contents/MacOS/../Resources/mlx-swift_Cmlx.bundle/Contents/Resources/default.metallib" ]] \
  || fail_test "MLX would not find its kernels"
[[ ! -e "$APP/Contents/Resources/mlx-swift_Cmlx.bundle/Contents/Resources/old.metallib" ]] \
  || fail_test "an older helper left its kernels behind"
take_lesson_helper_out "$APP"
[[ "$(find "$APP" -type f)" == "$APP/Contents/MacOS/OpenRamble" ]] \
  || fail_test "something of the helper stayed in the application"

echo "lesson helper: every broken build was refused"
