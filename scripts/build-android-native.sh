#!/bin/bash
# Builds libopenramble_android.so (C speech engine + Rust conformance text pipeline)
# for Android 64-bit ABIs (arm64-v8a and x86_64) with 16 KB ELF page alignment
# required by Android 15+ and Google Play.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
NATIVE_DIR="$ROOT/apps/android/native"
JNI_OUT="$ROOT/apps/android/app/src/main/jniLibs"
API_LEVEL=29

ANDROID_SDK="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-$HOME/Library/Android/sdk}}"
if [[ -z "${ANDROID_NDK_HOME:-}" ]]; then
  ANDROID_NDK_HOME="$(ls -d "$ANDROID_SDK"/ndk/* 2>/dev/null | sort -V | tail -1 || true)"
fi
if [[ -z "$ANDROID_NDK_HOME" || ! -d "$ANDROID_NDK_HOME" ]]; then
  echo "Android NDK not found under $ANDROID_SDK/ndk" >&2
  exit 1
fi

HOST_TAG="darwin-x86_64"
if [[ "$(uname -s)" == "Linux" ]]; then
  HOST_TAG="linux-x86_64"
fi
TOOLCHAIN="$ANDROID_NDK_HOME/toolchains/llvm/prebuilt/$HOST_TAG/bin"
[[ -d "$TOOLCHAIN" ]] || { echo "NDK toolchain missing: $TOOLCHAIN" >&2; exit 1; }

READELF="$TOOLCHAIN/llvm-readelf"

build_abi() {
  local rust_target="$1"
  local abi="$2"
  local clang_prefix="$3"
  local env_target
  env_target="$(echo "$rust_target" | tr 'a-z-' 'A-Z_')"

  local cc="$TOOLCHAIN/${clang_prefix}${API_LEVEL}-clang"
  local ar="$TOOLCHAIN/llvm-ar"
  [[ -x "$cc" ]] || { echo "Compiler missing: $cc" >&2; exit 1; }

  echo "→ Building $abi ($rust_target)..."
  (
    cd "$NATIVE_DIR"
    export "CC_${rust_target//-/_}=$cc"
    export "AR_${rust_target//-/_}=$ar"
    export "CARGO_TARGET_${env_target}_LINKER=$cc"
    export "CARGO_TARGET_${env_target}_AR=$ar"
    export "CARGO_TARGET_${env_target}_RUSTFLAGS=-C link-arg=-Wl,-z,max-page-size=16384"
    cargo build --release --target "$rust_target"
  )

  local out_dir="$JNI_OUT/$abi"
  mkdir -p "$out_dir"
  local so="$out_dir/libopenramble_android.so"
  cp "$NATIVE_DIR/target/$rust_target/release/libopenramble_android.so" "$so"

  # Verify 16 KB LOAD segment alignment (required by Google Play on Android 15+).
  if [[ -x "$READELF" ]]; then
    local aligns
    aligns="$("$READELF" -l "$so" | awk '/LOAD/{print $NF}')"
    while IFS= read -r a; do
      [[ -z "$a" ]] && continue
      local dec=$((a))
      if (( dec < 16384 )); then
        echo "ERROR: $so has LOAD segment alignment $a (< 0x4000 / 16 KB)" >&2
        exit 1
      fi
    done <<< "$aligns"
    echo "  ✓ $abi verified (16 KB ELF aligned, $(du -h "$so" | awk '{print $1}'))"
  fi
}

ABIS="${1:-all}"
case "$ABIS" in
  arm64) build_abi aarch64-linux-android arm64-v8a aarch64-linux-android ;;
  x86_64) build_abi x86_64-linux-android x86_64 x86_64-linux-android ;;
  all)
    build_abi aarch64-linux-android arm64-v8a aarch64-linux-android
    build_abi x86_64-linux-android x86_64 x86_64-linux-android
    ;;
  *)
    echo "Usage: $0 [all|arm64|x86_64]" >&2
    exit 1
    ;;
esac
