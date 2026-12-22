#!/usr/bin/env bash
#
# Builds the browser version and tries it: the engine's own tests in both
# WebAssembly builds, then the page in Chromium with the real model.
#
#   ./scripts/test-web.sh [MODEL]
#
# MODEL is where the speech model is, or where to put it (490 MB, once).
# Needs what scripts/build-web.sh needs, and Playwright, found through NODE_PATH.
#
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VOICE="${1:-$ROOT/target/web/voice.gguf}"

"$ROOT/scripts/build-web.sh"

engine_tests() {
  local name="$1" out="$ROOT/target/web/selftest-$1" source flags
  shift
  mkdir -p "$out"
  flags=(-O2 -msimd128 -pthread -std=c11 -ffp-contract=off -DORE_NO_METAL -D_DEFAULT_SOURCE
    -I"$ROOT/engine/include" -I"$ROOT/engine/src" -I"$ROOT/engine/tests" "$@")
  for source in "$ROOT"/engine/src/*.c "$ROOT/engine/tests/selftest.c"; do
    case "$source" in
      *_sse.c) emcc "${flags[@]}" -msse4.1 -c "$source" -o "$out/$(basename "$source" .c).o" ;;
      *) emcc "${flags[@]}" -c "$source" -o "$out/$(basename "$source" .c).o" ;;
    esac
  done
  emcc "${flags[@]}" "$out"/*.o -o "$out/selftest.cjs" -sNODERAWFS=1 -sINITIAL_MEMORY=1000MB -sSTACK_SIZE=4MB \
    -sDEFAULT_PTHREAD_STACK_SIZE=2MB -sPTHREAD_POOL_SIZE=8 -sEXIT_RUNTIME=1 -sENVIRONMENT=node,worker
  (cd "$out" && node selftest.cjs > selftest.log 2>&1) || { cat "$out/selftest.log" >&2; return 1; }
  echo "engine tests pass: $name"
}
engine_tests plain & plain=$!
engine_tests relaxed -mrelaxed-simd & relaxed=$!
wait "$plain"
wait "$relaxed"

node "$ROOT/web/ramble/tests/voice.mjs" "$VOICE"
RAMBLE_VOICE="$VOICE" node --test --test-reporter=spec "$ROOT/web/ramble/tests/page.test.mjs"
