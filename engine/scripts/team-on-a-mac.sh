#!/bin/bash
# What it costs this Mac to have several models read one dictation: waiting,
# memory and energy. See engine/tools/team_bench.c for what is measured.
#
#   engine/scripts/team-on-a-mac.sh VOICE.gguf EAR.gguf [THIRD.gguf] FOLDER_OF_WAVS
#
# VOICE is Voice 5.1 in 8 bits, EAR a helper's file: the Russian one of ore_ear.h
# or the English one of ore_scribe.h. THIRD is only for whoever wants two helpers
# at once, and may also be another recognizer's file. The recordings are 16 kHz
# WAVs; 24 of them are used.
#
# Works in a new temporary folder, installs, downloads and deletes nothing, only
# reads what is named above, and prints times and counts, no words. Needs
# Xcode's command line tools. About four minutes, or ten with THIRD, on a Mac
# that has nothing else to do: the energy counters see everything that runs.
set -euo pipefail

if [ $# -ne 3 ] && [ $# -ne 4 ]; then
  sed -n '2,15p' "$0"
  exit 2
fi
folder="${!#}"
models=("${@:1:$#-1}")
for file in "${models[@]}"; do
  [ -f "$file" ] || { echo "no such file: $file"; exit 1; }
done
[ -d "$folder" ] || { echo "no such folder: $folder"; exit 1; }
helpers=(--ear "$2")
[ $# -eq 3 ] || helpers+=(--third "$3")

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
while IFS= read -r file; do clips+=("$file"); done < <(find "$folder" -maxdepth 1 -name '*.wav' | sort | head -24)
[ ${#clips[@]} -gt 0 ] || { echo "no WAV files in $folder"; exit 1; }

state() {
  echo "busy: $(sysctl -n vm.loadavg)  swap: $(sysctl -n vm.swapusage)"
  pmset -g batt | head -1
}
sysctl -n machdep.cpu.brand_string hw.memsize
sw_vers -productVersion
state
"$work/team-bench" "$1" "${clips[@]}" "${helpers[@]}"
state
echo "done; $work can be deleted"
