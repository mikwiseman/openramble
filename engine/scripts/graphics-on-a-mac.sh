#!/bin/bash
# The Vulkan path on this Mac's graphics chip, through MoltenVK, beside the
# processor and our own Metal path. A Mac is the one computer most of us have
# whose graphics chip we already know well, so it shows how much of a chip the
# Vulkan path uses. The apps on Macs stay with Metal.
#
#   engine/scripts/graphics-on-a-mac.sh [MODEL.gguf]
#
# Works in a new temporary folder and installs nothing. Needs Xcode's command
# line tools. Downloads MoltenVK, 80 public recordings (FLEURS) and, when no
# model is named, Voice 5.1 (894 MB). Prints times and counts, no speech.
# About five minutes, on a Mac that has nothing else to do.
set -euo pipefail

moltenvk=https://github.com/KhronosGroup/MoltenVK/releases/download/v1.4.2/MoltenVK-macos.tar
moltenvk_sha=f95765a6229cb7b915990a2890ce12ebe36a730b021545d3d52ae69ce4c4024e
voice=https://huggingface.co/mikwiseman/openramble-voice-v5-gguf/resolve/main/openramble-voice-v5-Q8_0.gguf
voice_sha=2e016d73aa546beb3577ef8787ddc6978ded961026af7a9e913e9f6b705d05ac

engine="$(cd "$(dirname "$0")/.." && pwd)"
model="${1:-}"
[ -n "$model" ] && model="$(cd "$(dirname "$model")" && pwd)/$(basename "$model")"
work="$(mktemp -d)"
cd "$work"

curl -L --fail --retry 3 -sS -o moltenvk.tar "$moltenvk"
echo "$moltenvk_sha  moltenvk.tar" | shasum -a 256 -c - > /dev/null
tar xf moltenvk.tar MoltenVK/MoltenVK/include MoltenVK/MoltenVK/dynamic/dylib/macOS/libMoltenVK.dylib
cp MoltenVK/MoltenVK/dynamic/dylib/macOS/libMoltenVK.dylib .
if [ -z "$model" ]; then
  model="$work/voice.gguf"
  curl -L --fail --retry 3 -sS -o "$model" "$voice"
  echo "$voice_sha  $model" | shasum -a 256 -c - > /dev/null
fi

flags=(-O3 -DORE_VULKAN -I"$engine/include" -I"$engine/src" -IMoltenVK/MoltenVK/include)
for file in "$engine"/src/*.c; do
  clang -std=gnu11 -ffp-contract=off "${flags[@]}" -c "$file" -o "$(basename "$file" .c).o"
done
clang -fobjc-arc "${flags[@]}" -c "$engine/src/ore_metal.m" -o ore_metal.o
for tool in try_card ore_cli; do
  clang -std=gnu11 "${flags[@]}" "$engine/tools/$tool.c" ./*.o -framework Metal -framework Foundation -o "$tool"
done
/usr/bin/python3 "$engine/tools/graphics_words.py" fetch clips 40
clip="$(head -1 clips/list.txt)"

# The tools look for libMoltenVK.dylib here.
export DYLD_LIBRARY_PATH="$work"
sysctl -n machdep.cpu.brand_string
echo "busy: $(sysctl -n vm.loadavg)"
echo "== try-card"
./try_card "$model" "$clip"
for path in neon metal vulkan; do
  echo "== $path"
  ORE_KERNELS=$path ./ore_cli time "$model" "$clip" 4 7 2 8 30
done
for path in neon metal vulkan; do
  name=$path
  [ "$path" = neon ] && name=processor
  ORE_WHOLE=1 ORE_KERNELS=$path ./ore_cli dump "$model" clips/list.txt 4 > "voice-$name.tsv" 2> "$path.log" || true
  echo "$path: $(tail -1 "$path.log")"
done
/usr/bin/python3 "$engine/tools/graphics_words.py" score clips voice-*.tsv
echo "done; $work can be deleted"
