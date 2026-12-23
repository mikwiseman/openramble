#!/bin/bash
# Probe, not to be merged: every variant of the list, on the Mac this runs on.
here=$(cd "$(dirname "$0")" && pwd); out=${1:-/tmp/list-probe}; mkdir -p "$out"
sw_vers; sysctl -n machdep.cpu.brand_string hw.ncpu
limit() { perl -e 'alarm shift; exec @ARGV' "$@"; }
build() { # name flags…
  local name=$1; shift
  xcrun swiftc -parse-as-library -swift-version 5 -O "$@" "$here/list.swift" -o "$out/$name" 2>"$out/$name.err" \
    || { echo "$name does not compile"; grep error: "$out/$name.err" | head -5; return 1; }
}
build ours && {
  for days in 1 50 416; do for how in later first; do echo -n "ours     "; limit 100 "$out/ours" 5000 "$days" "$how" || echo "gave up"; done; done
  echo -n "ours     "; limit 60 "$out/ours" 500 42 later || echo "gave up"
  echo -n "sampled  "; limit 120 "$out/ours" 5000 416 later "$out/sample-later.txt" || echo "gave up"
  echo -n "sampled  "; limit 120 "$out/ours" 5000 416 first "$out/sample-first.txt" || echo "gave up"
}
for flag in NOSECTION FLAT PLAIN INSET NOMINIMUM NOGROUND NOSEPARATOR NOTAG NOMENU NOHOVER NOHELP NOLINE FIXED; do
  build "$flag" -D "$flag" || continue
  for how in later first; do printf '%-9s' "$flag"; limit 100 "$out/$flag" 5000 416 "$how" || echo "gave up"; done
done
true
