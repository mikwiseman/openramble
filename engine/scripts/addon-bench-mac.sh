#!/bin/bash
# One-command Metal (+ CPU) benchmark and correctness check for ORLORA01
# small-rank add-ons on Apple Silicon using made-up sound (no model files
# or recordings required).
#
#   engine/scripts/addon-bench-mac.sh [EXTRA_ADDON_BENCH_ARGS...]
#
# Examples:
#   engine/scripts/addon-bench-mac.sh
#   engine/scripts/addon-bench-mac.sh --full --reps 7
#   engine/scripts/addon-bench-mac.sh --scribe /path/to/second-ear-en.gguf --only scribe
#
# Builds in a fresh temporary directory, checks libore.a symbol hygiene,
# runs test_addon (CPU + Metal), benchmarks rank-16 in all layers on Metal
# (and CPU), and cleans up the temporary directory on exit.
set -euo pipefail

engine="$(cd "$(dirname "$0")/.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

flags=(-std=gnu11 -O3 -ffp-contract=off -I"$engine/include" -I"$engine/src")
for file in "$engine"/src/*.c; do
  clang "${flags[@]}" -c "$file" -o "$work/$(basename "$file" .c).o"
done
for file in "$engine"/src/*.m; do
  clang -fobjc-arc "${flags[@]}" -c "$file" -o "$work/$(basename "$file" .m).o"
done
ar rcs "$work/libore.a" "$work"/*.o

"$engine/scripts/check-symbols.sh" --allow-metal "$work/libore.a"

link_prog() {
  clang "${flags[@]}" "$engine/$1" "$work/libore.a" \
    -framework Accelerate -framework Metal -framework Foundation -o "$work/$2"
}
link_prog tests/test_addon.c test-addon
link_prog tools/addon_bench.c addon-bench

sysctl -n machdep.cpu.brand_string hw.memsize
sw_vers -productVersion

echo "=== test_addon (CPU + Metal) ==="
"$work/test-addon" "$work/selftest"

echo "=== addon-bench (Metal, rank 16, all encoder layers, made-up sound) ==="
"$work/addon-bench" --scratch "$work" "$@"

echo "=== addon-bench (CPU NEON, rank 16, all encoder layers, made-up sound) ==="
"$work/addon-bench" --scratch "$work" --cpu "$@"
