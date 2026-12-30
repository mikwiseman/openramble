#!/bin/bash
# What one more English reading with the lips costs on this Mac, and whether chip and processor write the same.
#   bash one-on-a-mac.sh REPO ENGLISH.gguf [ONE.ormouth CLIP.wav...]     about three minutes; the Mac should have nothing else to do
# REPO: a checkout of openramble. Without ONE.ormouth and clips it takes those that lie beside this script. ENGLISH.orearlk lies beside ENGLISH.gguf.
# Builds in a temporary folder, installs, downloads and deletes nothing, prints times and counts, no words.
set -euo pipefail
n=0; here=$(cd "$(dirname "$0")" && pwd); engine=$1/engine; work=$(mktemp -d); flags=(-std=gnu11 -O3 -ffp-contract=off -I"$engine/include" -I"$engine/src" -I"$engine/tools")
grep -q sees_dim "$engine/src/ore_scribe_mouth.h" || { echo "the engine in $1 is too old: no sees_dim"; exit 2; }
for f in "$engine"/src/*.c; do clang "${flags[@]}" -c "$f" -o "$work/$(basename "$f" .c).o" & [ $(( ++n % 8 )) -ne 0 ] || wait; done; wait
for f in "$engine"/src/*.m; do clang -fobjc-arc "${flags[@]}" -c "$f" -o "$work/$(basename "$f" .m).m.o"; done
ar rcs "$work/libore.a" "$work"/*.o
link=("$work/libore.a" -framework Accelerate -framework Metal -framework Foundation -framework CoreFoundation)
clang "${flags[@]}" "$here/one_bench.c" "${link[@]}" -o "$work/one-bench"
clang "${flags[@]}" "$engine/tests/test_scribe.c" "${link[@]}" -o "$work/test-scribe"
english=$2; shift 2
[ $# -gt 1 ] || { mkdir "$work/sound"; tar -xf "$here/sound.tar" -C "$work/sound"; set -- "$here/ramble-hears-and-sees-en.ormouth" "$work"/sound/*.wav; }
sysctl -n machdep.cpu.brand_string hw.memsize; sw_vers -productVersion; echo "busy: $(sysctl -n vm.loadavg)"
"$work/one-bench" "$english" "$@"
echo "the engine's own tests:"; "$work/test-scribe" "$work/selftest.gguf" | tail -2
