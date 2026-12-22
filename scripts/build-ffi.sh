#!/bin/bash
# Builds the Rust core as an XCFramework the Mac and iPhone apps can link, and
# generates the Swift that calls into it.
#
#   ./scripts/build-ffi.sh                       for the Mac and the iPhone
#   FFI_PLATFORMS=macos ./scripts/build-ffi.sh   for one of them, to save time in CI
#
# The macOS app migrates onto the shared core module by module. This script is
# the seam: it produces Packages/RambleCoreFFI, a normal Swift package whose
# implementation happens to be Rust.
#
# Deliberately a separate step rather than part of `swift build`. Compiling Rust
# inside an Xcode build makes every Swift build slower and every Rust failure
# look like an Xcode failure; keeping it explicit means the artifact is
# inspectable and the failure says what it is.
set -euo pipefail
cd "$(dirname "$0")/.."

# rustup's toolchain, not whatever cargo happens to be first on PATH.
#
# rustup is keg-only here, so a shell that has not sourced the profile finds
# Homebrew's older rust instead and the build fails on a dependency's minimum
# version. That is a confusing failure to hit from a release script, so the
# path is resolved here rather than assumed.
if [[ -x /opt/homebrew/opt/rustup/bin/cargo ]]; then
  export PATH="/opt/homebrew/opt/rustup/bin:$PATH"
fi

PLATFORMS="${FFI_PLATFORMS:-macos ios}"
PACKAGE="Packages/RambleCoreFFI"
BUILD=".build-ffi"
LIB="libramble_ffi.a"

# Match the application's OS floor and Xcode SDK on both architectures.
# CMake otherwise may select a newer Command Line Tools SDK or host-only ISA.
export SDKROOT="$(xcrun --sdk macosx --show-sdk-path)"
export MACOSX_DEPLOYMENT_TARGET=14.0
# As in the package.
export IPHONEOS_DEPLOYMENT_TARGET=17.0
export TRANSCRIBE_CMAKE_ARGS="-DGGML_NATIVE=OFF -DCMAKE_OSX_SYSROOT=\"$SDKROOT\" -DCMAKE_OSX_DEPLOYMENT_TARGET=$MACOSX_DEPLOYMENT_TARGET"

# Leave host proc-macros and build scripts unstripped. At a 14.0 floor the
# linker writes chained fixups, and rustc's strip pass (rust-objcopy) then
# misaligns the string table, which macOS 27.0.1 refuses to load
# ("mis-aligned LINKEDIT string pool"). The shipped library is not affected.
export CARGO_PROFILE_RELEASE_BUILD_OVERRIDE_STRIP=false

TARGETS=()
[[ "$PLATFORMS" == *macos* ]] && TARGETS+=(aarch64-apple-darwin x86_64-apple-darwin)
[[ "$PLATFORMS" == *ios* ]] && TARGETS+=(aarch64-apple-ios aarch64-apple-ios-sim)
[[ ${#TARGETS[@]} -gt 0 ]] || { echo "FFI_PLATFORMS names neither macos nor ios." >&2; exit 1; }

echo "→ Building the core for ${TARGETS[*]}"
rustup target add "${TARGETS[@]}"
for target in "${TARGETS[@]}"; do
  cargo build -p ramble-ffi --lib --release --target "$target"
done

echo "→ Generating Swift"
rm -rf "$BUILD/swift"
mkdir -p "$BUILD/swift"
cargo run -p ramble-ffi --bin uniffi-bindgen -- generate \
  --library "target/${TARGETS[0]}/release/$LIB" \
  --language swift \
  --out-dir "$BUILD/swift" \
  --no-format

# UniFFI emits a modulemap per namespace; XCFramework wants one header directory.
echo "→ Assembling the framework"
rm -rf "$BUILD/headers" "$PACKAGE/RambleCoreFFI.xcframework"
mkdir -p "$BUILD/headers"
cp "$BUILD"/swift/*.h "$BUILD/headers/" 2>/dev/null || true
cat "$BUILD"/swift/*.modulemap > "$BUILD/headers/module.modulemap"

slices=()
if [[ "$PLATFORMS" == *macos* ]]; then
  lipo -create \
    "target/aarch64-apple-darwin/release/$LIB" \
    "target/x86_64-apple-darwin/release/$LIB" \
    -output "$BUILD/$LIB"
  slices+=(-library "$BUILD/$LIB" -headers "$BUILD/headers")
fi
if [[ "$PLATFORMS" == *ios* ]]; then
  slices+=(-library "target/aarch64-apple-ios/release/$LIB" -headers "$BUILD/headers")
  slices+=(-library "target/aarch64-apple-ios-sim/release/$LIB" -headers "$BUILD/headers")
fi
xcodebuild -create-xcframework "${slices[@]}" \
  -output "$PACKAGE/RambleCoreFFI.xcframework" > /dev/null

echo "→ Placing the generated Swift"
mkdir -p "$PACKAGE/Sources/RambleCore"
cp "$BUILD"/swift/*.swift "$PACKAGE/Sources/RambleCore/"

echo "The shared core is available to Swift as the RambleCore module."
