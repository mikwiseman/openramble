#!/usr/bin/env bash
#
# Builds Ramble for the browser into web/ramble/dist: a folder of plain files.
#
#   ./scripts/build-web.sh [HOME]
#
# HOME is the path of the files on their server, when the page has an address
# of its own: ramble.is gives it out at /talk, and its files at /ramble/talk/.
#
# Needs Emscripten (emcc) for the engine, Rust with wasm32-unknown-unknown for
# the text, and Node. The server that gives the folder out has to send two
# headers, or the browser refuses to share memory between threads:
#
#   Cross-Origin-Opener-Policy: same-origin
#   Cross-Origin-Embedder-Policy: require-corp
#
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/web/ramble/dist"
WORK="$ROOT/target/web"

command -v emcc >/dev/null || { echo "emcc is missing. Install Emscripten: https://emscripten.org/docs/getting_started/downloads.html" >&2; exit 1; }
rm -rf "$OUT"
mkdir -p "$OUT" "$WORK"

# One engine for browsers with relaxed vectors, a third faster, and one for the
# rest. The words are the same.
engine() {
  local name="$1" objects="$WORK/$1" source object
  shift
  rm -rf "$objects"
  mkdir -p "$objects"
  local flags=(-O3 -msimd128 -pthread -std=c11 -ffp-contract=off -DORE_NO_METAL -D_DEFAULT_SOURCE -Wno-c23-extensions
    -I"$ROOT/engine/include" -I"$ROOT/engine/src" "$@")
  for source in "$ROOT"/engine/src/*.c "$ROOT/web/ramble/engine.c"; do
    object="$objects/$(basename "$source" .c).o"
    case "$source" in
      *_sse.c) emcc "${flags[@]}" -msse4.1 -c "$source" -o "$object" ;;
      *) emcc "${flags[@]}" -c "$source" -o "$object" ;;
    esac
  done
  emcc "${flags[@]}" "$objects"/*.o -o "$OUT/$name.js" \
    -sMODULARIZE=1 -sEXPORT_ES6=1 -sENVIRONMENT=web,worker -sFILESYSTEM=0 \
    -sEXPORTED_RUNTIME_METHODS=UTF8ToString,wasmMemory,PThread \
    -sINCOMING_MODULE_JS_API=mainScriptUrlOrBlob \
    -sINITIAL_MEMORY=640MB -sALLOW_MEMORY_GROWTH=1 -sMAXIMUM_MEMORY=2GB \
    -sSTACK_SIZE=4MB -sDEFAULT_PTHREAD_STACK_SIZE=2MB -sPTHREAD_POOL_SIZE='Module["threads"]' \
    -Wno-pthreads-mem-growth
}
engine engine & plain=$!
engine engine-relaxed -mrelaxed-simd & relaxed=$!
wait "$plain"
wait "$relaxed"

cargo build --quiet --release --locked --manifest-path "$ROOT/Cargo.toml" -p ramble-web --target wasm32-unknown-unknown
cp "$ROOT/target/wasm32-unknown-unknown/release/ramble_web.wasm" "$OUT/"

node "$ROOT/web/ramble/lay.mjs" "$OUT" "${1:-}"
du -sh "$OUT" | cut -f1 | sed 's/$/ in web\/ramble\/dist/'
