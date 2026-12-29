#!/bin/bash
# presses.sh MODE   builds presses.swift and runs it again and again for 20 minutes, half of the time with every core busy; says how often it died
cd "$(dirname "$0")"; swiftc -O -swift-version 5 -o "$TMPDIR/presses" presses.swift || exit 1
end=$((SECONDS + 1200)); runs=0; dead=0; busy=()
while [ $SECONDS -lt $end ]; do
  runs=$((runs + 1))
  if [ $((runs % 2)) = 0 ]; then for _ in $(seq "$(sysctl -n hw.ncpu)"); do yes > /dev/null & busy+=($!); done; fi
  "$TMPDIR/presses" "$1" 150 switch 0.6 & p=$!
  ( sleep 300; kill -ABRT $p 2> /dev/null ) & w=$!
  wait $p; s=$?
  kill $w "${busy[@]}" 2> /dev/null; busy=()
  if [ $s != 0 ]; then dead=$((dead + 1)); echo "DIED with $s in round $runs"; fi
done
echo "RESULT mode $1: $dead of $runs rounds died"
