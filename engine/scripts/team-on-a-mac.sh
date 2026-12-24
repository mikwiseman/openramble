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
# With a helper of ore_scribe.h two minutes more: its tests, and whether the
# graphics chip writes the words that the processor writes.
set -euo pipefail

if [ $# -ne 3 ] && [ $# -ne 4 ]; then
  sed -n '2,17p' "$0"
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
ar rcs "$work/libore.a" "$work"/*.o
program() {
  clang -std=gnu11 "${flags[@]}" "$engine/$1" "$work/libore.a" \
    -framework Metal -framework Foundation -framework CoreFoundation -o "$work/$2"
}
program tools/team_bench.c team-bench
program tools/ore_cli.c ore-cli
program tests/test_scribe.c test-scribe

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
"$work/team-bench" "$1" "${clips[@]}" "${helpers[@]}" | tee "$work/bench.txt"
state

# The words stay in this shell's memory: the recordings may be a person's own.
printf '%s\n' "${clips[@]:0:12}" > "$work/clips.txt"
if on_graphics="$("$work/ore-cli" scribe "$2" "$work/clips.txt" 2>"$work/why")"; then
  grep -q "^open.ear.*graphics$" "$work/bench.txt" || {
    echo "the graphics chip was not used: nothing to compare" >&2
    exit 1
  }
  if tests="$("$work/test-scribe" "$work/made-up.gguf")"; then
    echo "tests of the writing network: $(printf '%s\n' "$tests" | tail -5)"
  else
    printf 'tests of the writing network failed:\n%s\n' "$(printf '%s\n' "$tests" | tail -20)" >&2
    exit 1
  fi
  on_processor="$("$work/ore-cli" scribe "$2" "$work/clips.txt" --cpu)"
  awk -F'\t' '
    NR == FNR { text[$1] = $2; graphics += $3; next }
    { count++; same += $2 != "" && text[$1] == $2; processor += $3 }
    END { printf "graphics chip and processor: the same words in %d of %d clips, %.0f and %.0f ms a clip\n",
                 same, count, graphics / count, processor / count }
  ' <(printf '%s\n' "$on_graphics") <(printf '%s\n' "$on_processor")
elif ! grep -q '^cannot open' "$work/why"; then
  count() { grep -c "$1" "$work/why" || true; }
  echo "not compared: $(count '^cannot read') clips could not be read (35 seconds at most)," \
    "the graphics chip failed in $(count '^the graphics')" >&2
  exit 1
fi
echo "done; $work can be deleted"
