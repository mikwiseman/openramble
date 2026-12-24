#!/bin/bash
# Probe, not to be merged: every variant of the list, on the Mac this runs on.
here=$(cd "$(dirname "$0")" && pwd); out=${1:-/tmp/list-probe}; mkdir -p "$out"
sw_vers; sysctl -n machdep.cpu.brand_string hw.ncpu
limit() { perl -e 'alarm shift; exec @ARGV' "$@"; }
try() { # name "flags" sizes…
  local name=$1 flags=$2; shift 2
  xcrun swiftc -parse-as-library -swift-version 5 -O $flags "$here/list.swift" -o "$out/$name" 2>"$out/$name.err" \
    || { echo "$name does not compile"; grep error: "$out/$name.err" | head -5; return; }
  for size in "$@"; do printf '%-13s ' "$name"; echo; limit 100 "$out/$name" $size || echo "gave up at $size"; done
}
try sections "" heights
try flat "-D FLAT -D SMALL -D ONCE" heights
try inset "-D FLAT -D SMALL -D ONCE -D INSET" heights
true
