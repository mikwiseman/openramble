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
for size in 2 3 1; do
  defaults write -g NSTableViewDefaultSizeMode -int $size; echo "== icons of the sidebar: $size"
  try ours "" "9 3"
  try flat "-D FLAT -D SMALL" "9 3"
  try flat-large "-D FLAT" "9 3"
done
defaults delete -g NSTableViewDefaultSizeMode
try flat "-D FLAT -D SMALL" "5000 416" "20000 1600"
try flat-inset "-D FLAT -D SMALL -D INSET" "20000 1600"
true
