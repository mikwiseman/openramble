#!/bin/bash
# Probe, not to be merged: every variant of the list, on the Mac this runs on.
here=$(cd "$(dirname "$0")" && pwd); out=${1:-/tmp/list-probe}; mkdir -p "$out"
sw_vers; sysctl -n machdep.cpu.brand_string hw.ncpu
limit() { perl -e 'alarm shift; exec @ARGV' "$@"; }
try() { # name "flags" sizes…
  local name=$1 flags=$2; shift 2
  xcrun swiftc -parse-as-library -swift-version 5 -O $flags "$here/list.swift" -o "$out/$name" 2>"$out/$name.err" \
    || { echo "$name does not compile"; grep error: "$out/$name.err" | head -5; return; }
  for size in "$@"; do printf '%-13s ' "$name"; limit 100 "$out/$name" $size later || echo "gave up at $size"; done
}
try flat-inset "-D FLAT -D SMALL -D INSET" "5000 416" "20000 1600"
for size in 3 2; do
  defaults write -g NSTableViewDefaultSizeMode -int $size; echo "== icons of the sidebar: $size"
  try flat-inset "-D FLAT -D SMALL -D INSET" "9 3"
done
defaults delete -g NSTableViewDefaultSizeMode
try no-size "-D FLAT -D SMALL -D NOSIZE" "5000 416" "9 3"
try no-room "-D FLAT -D SMALL -D NOROOM" "5000 416" "9 3"
printf 'sampled       '; limit 100 "$out/no-room" 5000 416 later "$out/sample.txt" || echo "gave up"
try sidebar "-D FLAT -D SMALL" "5000 416"
true
