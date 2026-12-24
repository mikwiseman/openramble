#!/bin/bash
# What it costs this Mac to have several models read one dictation: waiting,
# memory and energy. See engine/tools/team_bench.c for what is measured.
#
#   engine/scripts/team-on-a-mac.sh VOICE.gguf EAR.gguf THIRD.gguf FOLDER_OF_WAVS
#
# VOICE is Voice 5.1 in 8 bits, EAR the second network's file, THIRD another
# recognizer's file, which stands in for a helper the engine can't run yet (the
# phone's Q4 file of Voice 5.1 is about as big as a small English one).
# The recordings are 16 kHz WAVs; 24 of them are used.
#
# Works in a new temporary folder, installs, downloads and deletes nothing, only
# reads the four things named above, and prints times and counts, no words. Needs
# Xcode's command line tools. About eight minutes, on a Mac that has nothing
# else to do: the energy counters see everything that runs.
set -euo pipefail

if [ $# -ne 4 ]; then
  sed -n '2,17p' "$0"
  exit 2
fi
for file in "$1" "$2" "$3"; do
  [ -f "$file" ] || { echo "no such file: $file"; exit 1; }
done
[ -d "$4" ] || { echo "no such folder: $4"; exit 1; }

engine="$(cd "$(dirname "$0")/.." && pwd)"
work="$(mktemp -d)"
flags=(-O3 -ffp-contract=off -I"$engine/include" -I"$engine/src")
for file in "$engine"/src/*.c; do
  clang -std=gnu11 "${flags[@]}" -c "$file" -o "$work/$(basename "$file" .c).o"
done
for file in "$engine"/src/*.m; do
  clang -fobjc-arc "${flags[@]}" -c "$file" -o "$work/$(basename "$file" .m).o"
done
clang -std=gnu11 "${flags[@]}" "$engine/tools/team_bench.c" "$work"/*.o \
  -framework Metal -framework Foundation -framework CoreFoundation -o "$work/team-bench"

clips=()
while IFS= read -r file; do clips+=("$file"); done < <(find "$4" -maxdepth 1 -name '*.wav' | sort | head -24)
[ ${#clips[@]} -gt 0 ] || { echo "no WAV files in $4"; exit 1; }

state() {
  echo "busy: $(sysctl -n vm.loadavg)  swap: $(sysctl -n vm.swapusage)"
  pmset -g batt | head -1
}
sysctl -n machdep.cpu.brand_string hw.memsize
sw_vers -productVersion
state
"$work/team-bench" "$1" "${clips[@]}" --ear "$2" --third "$3"
state
echo "done; $work can be deleted"
