#!/bin/bash
# One-command synthetic benchmark for all four dictation networks on a Mac
# (Voice 5.1, Scribe/Ear helpers, Sound Cleaner, and Lip Reader / Mine / Sync /
# Eyes). Generates made-up weights and made-up sound in a temporary folder,
# prints milliseconds and physical footprint (MB) per network on Metal and CPU,
# and cleans up everything on exit.
#
#   engine/scripts/chain-on-a-mac.sh [--cpu] [--threads N]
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
clang "${flags[@]}" "$engine/tools/chain_bench.c" "$work/libore.a" \
  -framework Accelerate -framework Metal -framework Foundation \
  -o "$work/chain-bench"

sysctl -n machdep.cpu.brand_string hw.memsize 2>/dev/null || true
sw_vers -productVersion 2>/dev/null || true
echo "--- Metal + CPU default ---"
"$work/chain-bench" --dir "$work" "$@"
if [[ " $* " != *" --cpu "* ]]; then
  echo "--- CPU only (--cpu) ---"
  "$work/chain-bench" --dir "$work" --cpu "$@"
fi
