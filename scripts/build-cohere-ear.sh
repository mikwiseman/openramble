#!/bin/bash
# Builds transcribe.cpp as an XCFramework the Mac app links, for early versions:
# it reads the other model for Russian (TheWhisperEar.swift).
#
#   ./scripts/build-cohere-ear.sh           builds it, or says at once that it is current
#   ./scripts/build-cohere-ear.sh --check   builds nothing and fails when it is not current
#
#   COHERE_EAR_SOURCE=/path/transcribe.cpp-0.6.0.tar.gz   takes the source from there
#   COHERE_EAR_JOBS=4                                     compiles that many files at once
#
# Without it everything still builds, tests and runs; Packages/CohereEar then
# has only its stub, and the app doesn't offer that model. A build that wants it
# runs this script before anything that compiles Swift, and
# WITH_TRANSCRIBE_CPP=1 scripts/build-dmg.sh.
#
# The source is one released version, checked by its checksum, with the patches
# in Packages/CohereEar/patches on it:
#   1-three-bits          the loader takes the file packed to 3 bits
#   2-only-two            two model families of twenty-five, for English and Russian
#   3-rests-when-idle     no thread that wakes 200 times a second for as long as
#                         the app runs
#   4-starts-nothing      no debugger started when the library gives up
#   5-loads-nothing       the system is asked for its version, without dlsym
#   6-short-window        a short take needn't be filled up to half a minute
# What comes out is checked too: it may name no socket, no program to start and
# no code to load. Nothing it makes is committed.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION=0.6.0
URL="https://github.com/handy-computer/transcribe.cpp/archive/refs/tags/v$VERSION.tar.gz"
# Of the archive unpacked to a .tar: GitHub may compress the same files
# differently another day.
SOURCE_SHA256=6f6226f7bf479f2e54fa4c030ec706a5d7743c5d13f733e5897155b6fd181105

export MACOSX_DEPLOYMENT_TARGET=14.0
export ZERO_AR_DATE=1  # The same input gives the same library.
PACKAGE=Packages/CohereEar
BUILD=$PWD/.build-cohere-ear
FRAMEWORK=$PACKAGE/CohereEar.xcframework
MANIFEST=$PACKAGE/Package@swift-6.swift
SYMBOLS=(cohere_ear_is_built cohere_ear_open cohere_ear_close cohere_ear_run cohere_ear_text)

fail() { echo "$1" >&2; exit 1; }

# Everything the result depends on. Where it is the same as last time, there is
# nothing to do.
stamp=$( { xcrun clang --version; xcrun --sdk macosx --show-sdk-version
           cat scripts/build-cohere-ear.sh "$PACKAGE"/patches/* "$PACKAGE"/native/* \
             "$PACKAGE"/Sources/CohereEar/*.c "$PACKAGE"/Sources/CohereEar/include/*; } \
         | shasum -a 256 | cut -d' ' -f1)
if [[ -f "$MANIFEST" && -d "$FRAMEWORK" && "$(cat "$FRAMEWORK/stamp" 2>/dev/null)" == "$stamp" ]]; then
  echo "transcribe.cpp is current."
  exit 0
fi
[[ "${1:-}" != --check ]] || fail "transcribe.cpp is missing or out of date; run scripts/build-cohere-ear.sh."

command -v cmake > /dev/null || fail "cmake is not installed (brew install cmake)."
# From here on a failure leaves the stub, never yesterday's recognizer.
rm -rf "$FRAMEWORK" "$MANIFEST"
mkdir -p "$BUILD"

archive=${COHERE_EAR_SOURCE:-$BUILD/transcribe.cpp-$VERSION.tar.gz}
if [[ ! -s "$archive" ]]; then
  echo "→ Fetching transcribe.cpp $VERSION"
  curl --fail --silent --show-error --location --retry 3 --output "$archive.part" "$URL"
  mv "$archive.part" "$archive"
fi
[[ "$(gunzip -c "$archive" | shasum -a 256 | cut -d' ' -f1)" == "$SOURCE_SHA256" ]] \
  || fail "$archive is not transcribe.cpp $VERSION as it was when this was written."

echo "→ Unpacking and patching"
source=$BUILD/source
rm -rf "$source" "$BUILD/objects"
mkdir -p "$source" "$BUILD/objects"
# Only what is compiled: the rest is a hundred megabytes of other platforms.
top=transcribe.cpp-$VERSION
tar -xzf "$archive" -C "$source" --strip-components 1 \
  --exclude "$top/ggml/src/ggml-*/*" --exclude "$top/ggml/examples" --exclude "$top/ggml/tests" \
  "$top/CMakeLists.txt" "$top/LICENSE" "$top/include" "$top/src" "$top/cmake" "$top/ggml"
tar -xzf "$archive" -C "$source" --strip-components 1 "$top/ggml/src/ggml-cpu" "$top/ggml/src/ggml-metal"
for patch in "$PACKAGE"/patches/*.patch; do
  patch --directory "$source" --strip 1 --fuzz 0 --silent < "$patch" || fail "$patch does not apply."
done

echo "→ Compiling"
log=$BUILD/build.log
# No path of this Mac in the messages the library carries, and no commit of
# this repository as its version.
flags="-ffile-prefix-map=$source/="
export GIT_CEILING_DIRECTORIES=$BUILD
cmake -S "$source" -B "$BUILD/objects" -G "Unix Makefiles" -Wno-dev \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_OSX_SYSROOT="$(xcrun --sdk macosx --show-sdk-path)" \
  -DCMAKE_OSX_ARCHITECTURES=arm64 \
  -DCMAKE_OSX_DEPLOYMENT_TARGET="$MACOSX_DEPLOYMENT_TARGET" \
  -DCMAKE_C_FLAGS="$flags" -DCMAKE_CXX_FLAGS="$flags" \
  -DTRANSCRIBE_BUILD_SHARED=OFF -DTRANSCRIBE_BUILD_TESTS=OFF \
  -DTRANSCRIBE_BUILD_EXAMPLES=OFF -DTRANSCRIBE_BUILD_TOOLS=OFF -DTRANSCRIBE_INSTALL=OFF \
  -DTRANSCRIBE_METAL=ON -DGGML_METAL_EMBED_LIBRARY=ON \
  -DTRANSCRIBE_USE_OPENMP=OFF -DGGML_OPENMP=OFF -DGGML_NATIVE=OFF > "$log" 2>&1 \
  && cmake --build "$BUILD/objects" --target transcribe \
       --parallel "${COHERE_EAR_JOBS:-$(sysctl -n hw.ncpu)}" >> "$log" 2>&1 \
  || { tail -30 "$log" >&2; fail "The build failed; all of it is in $log."; }

headers=$PACKAGE/Sources/CohereEar/include
xcrun clang -c -O2 -std=c11 -Wall -Wextra -Werror -arch arm64 "$flags" -I "$headers" -I "$source/include" \
  "$PACKAGE/native/cohere_ear.c" -o "$BUILD/cohere_ear.o"
# The app runs on Intel as well, and there this is the stub.
xcrun clang -c -O2 -std=c11 -Wall -Wextra -Werror -arch x86_64 -I "$headers" \
  "$PACKAGE/Sources/CohereEar/absent.c" -o "$BUILD/absent.o"

echo "→ Assembling"
archives=()
while IFS= read -r one; do archives+=("$one"); done < <(find "$BUILD/objects" -name '*.a' | sort)
xcrun libtool -static -no_warning_for_no_symbols -o "$BUILD/arm64.a" "$BUILD/cohere_ear.o" "${archives[@]}" 2>> "$log"
xcrun libtool -static -o "$BUILD/x86_64.a" "$BUILD/absent.o"
# Two files of the same name in it are normal, and both have to be there.
members() { for one in "$@"; do ar t "$one"; done | grep -vc '^__.SYMDEF'; }
[[ "$(members "$BUILD/arm64.a")" -eq $(($(members "${archives[@]}") + 1)) ]] || fail "libtool dropped a part of the library."

# What the app gets of it, linked by itself: only what our five functions use.
roots=()
for symbol in "${SYMBOLS[@]}"; do roots+=("-Wl,-u,_$symbol" "-Wl,-exported_symbol,_$symbol"); done
frameworks=(Accelerate Foundation Metal MetalKit)
xcrun clang++ -dynamiclib -arch arm64 -Wl,-dead_strip "${roots[@]}" "$BUILD/arm64.a" \
  "${frameworks[@]/#/-Wl,-framework,}" -o "$BUILD/linked.dylib"
forbidden='_(socket|connect|bind|listen|sendto|recvfrom|getaddrinfo|gethostby.*|dlopen|dlsym|fork|vfork|exec[lv].*|posix_spawn.*|system|popen)$|NSURL(Session|Connection|Request|Download)|CFNetwork|CFSocket|CF(Read|Write)Stream|nw_|NSTask|curl_'
if nm -u "$BUILD/linked.dylib" | grep -E "$forbidden" || otool -L "$BUILD/linked.dylib" | grep -E 'CFNetwork|Network\.framework|curl'; then
  fail "The library names the network, a program to start or code to load."
fi
! strings -a "$BUILD/linked.dylib" | grep -F "$HOME" || fail "The library carries a path of this Mac."

rm -rf "$BUILD/headers"
# In a folder of its own: Xcode puts the headers of all such frameworks into one
# place, and RambleCoreFFI's module map is there already.
mkdir -p "$BUILD/headers/CohereEar"
cp "$headers/cohere_ear.h" "$BUILD/headers/CohereEar/"
{ echo "module CohereEar {"
  echo "    header \"cohere_ear.h\""
  echo "    link \"c++\""
  for framework in "${frameworks[@]}"; do echo "    link framework \"$framework\""; done
  echo "    export *"
  echo "}"; } > "$BUILD/headers/CohereEar/module.modulemap"
xcrun lipo -create "$BUILD/arm64.a" "$BUILD/x86_64.a" -output "$BUILD/libCohereEar.a"
xcodebuild -create-xcframework -library "$BUILD/libCohereEar.a" -headers "$BUILD/headers" \
  -output "$FRAMEWORK" > /dev/null
echo "$stamp" > "$FRAMEWORK/stamp"
cat > "$MANIFEST" <<'SWIFT'
// swift-tools-version: 6.0
import PackageDescription

// Written by scripts/build-cohere-ear.sh. Package.swift beside it says why.
let package = Package(
    name: "CohereEar",
    platforms: [.macOS(.v14)],
    products: [.library(name: "CohereEar", targets: ["CohereEar"])],
    targets: [.binaryTarget(name: "CohereEar", path: "CohereEar.xcframework")]
)
SWIFT

# The compiled parts are of no more use; the archive saves the next fetch.
rm -rf "$source" "$BUILD/objects"
echo "transcribe.cpp is built: $(($(stat -f %z "$BUILD/linked.dylib") / 1024)) KB in the app."
