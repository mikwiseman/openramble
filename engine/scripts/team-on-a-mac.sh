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
flags=(-std=gnu11 -O3 -ffp-contract=off -I"$engine/include" -I"$engine/src")
for file in "$engine"/src/*.c; do
  clang "${flags[@]}" -c "$file" -o "$work/$(basename "$file" .c).o"
done
for file in "$engine"/src/*.m; do
  clang -fobjc-arc "${flags[@]}" -c "$file" -o "$work/$(basename "$file" .m).o"
done
ar rcs "$work/libore.a" "$work"/*.o
program() {
  clang "${flags[@]}" "$engine/$1" "$work/libore.a" \
    -framework Accelerate -framework Metal -framework Foundation -framework CoreFoundation -o "$work/$2"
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

# Only a positively identified non-Scribe helper can skip the comparison.
kind="$(awk -F'\t' '$1 == "kind" && $2 == "ear" { if (NF != 3 || seen++) exit 1; print $3 }' "$work/bench.txt")"
case "$kind" in
  ear|voice) echo "no writing network to compare ($kind)" ;;
  scribe)
    grep -Eq $'^open\tear\t[0-9]+ ms\tgraphics$' "$work/bench.txt" || {
      echo "the graphics chip was not used: nothing to compare" >&2
      exit 1
    }
    tests="$("$work/test-scribe" "$work/made-up.gguf")" || {
      printf 'tests of the writing network failed:\n%s\n' "$tests" >&2
      exit 1
    }
    [ "$tests" = $'graphics processor: checked\nok' ] || {
      printf 'the tests did not try the graphics chip:\n%s\n' "$tests" >&2
      exit 1
    }
    printf 'tests of the writing network: %s\n' "$tests"

    # Keep transcripts off disk. Check both streams against the requested
    # names, including their order, so two identical omissions cannot pass.
    printf '%s\n' "${clips[@]:0:12}" > "$work/clips.txt"
    read_clips() {
      "$work/ore-cli" scribe "$1" "$work/clips.txt" "${@:2}" --show-backend 2>"$work/why" || {
        local code=$?
        echo "not compared: CLI exit $code, $(grep -c '^cannot read' "$work/why" || true) clips could not be read" \
          "(35 seconds at most), the graphics chip failed in $(grep -c '^the graphics' "$work/why" || true)" >&2
        return "$code"
      }
    }
    on_graphics="$(read_clips "$2")"
    on_processor="$(read_clips "$2" --cpu)"
    LC_ALL=C awk -F'\t' '
      FILENAME == ARGV[1] { sub(/^.*\//, ""); name[++n] = $0; next }
      {
        gpu = FILENAME == ARGV[2]
        row = ++rows[gpu]
        if (NF != 7 || $1 != name[row] || $2 !~ /[^[:space:]]/ ||
            $3 !~ /^[0-9]+$/ || $4 !~ /^[0-9]+$/ || $5 !~ /^[1-9][0-9]*$/ ||
            $6 !~ /^[1-9][0-9]*$/ || $7 != (gpu ? "graphics" : "processor")) bad = 1
        if (gpu) text[row] = "x" $2
        else same += (text[row] == ("x" $2))
        ms[gpu] += $3
      }
      END {
        if (bad || !n || rows[1] != n || rows[0] != n) {
          print "not compared: missing or invalid readings, no words or wrong processor" > "/dev/stderr"
          exit 1
        }
        printf "graphics chip and processor: the same words in %d of %d clips, %.0f and %.0f ms a clip\n",
               same, n, ms[1] / n, ms[0] / n
      }
    ' "$work/clips.txt" <(printf '%s\n' "$on_graphics") <(printf '%s\n' "$on_processor")
    ;;
  *) echo "cannot identify helper" >&2; exit 1 ;;
esac
echo "done; $work can be deleted"
