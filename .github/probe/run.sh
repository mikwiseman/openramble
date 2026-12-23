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
try ours "" "14 2" "500 42" "2000 166" "5000 416"
try flat "-D FLAT" "14 2" "500 42" "2000 166" "5000 416" "20000 1600"
try flat-switch "-D FLATSWITCH" "500 42" "5000 416"
try flat-inset "-D FLAT -D INSET" "500 42" "5000 416" "20000 1600"
try flat-plain "-D FLAT -D PLAIN" "500 42" "5000 416" "20000 1600"
try inset "-D INSET" "5000 416" "20000 1600"
try bare "-D FLAT -D NOMENU -D NOHOVER -D NOHELP -D NOMINIMUM" "5000 416"
printf 'sampled       '; limit 120 "$out/flat" 20000 1600 first "$out/sample-flat.txt" || echo "gave up"
true
