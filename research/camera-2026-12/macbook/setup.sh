#!/bin/sh
# Gets the lip reader, the face tracker and the matcher of mouth and sound, and builds Ramble's engine for them.
# setup.sh [FOLDER]   (default ~/.openramble/camera; about 6 GB while it runs, 1 GB afterwards)
set -eu
here=$(cd "$(dirname "$0")" && pwd)
engine=$(cd "$here/../../../engine" && pwd)
home=${1:-"$HOME/.openramble/camera"}
mkdir -p "$home"
cd "$home"

fetch() { # folder, address, commit
    [ -d "$1" ] && return
    git clone -q "$2" "$1.part"
    git -C "$1.part" checkout -q "$3"
    mv "$1.part" "$1"
}
fetch speechless https://github.com/andytyler/speechless 4daee8985574f964437d9e2fedc8a8fbed4e52a6
fetch Light-ASD https://github.com/Junhua-Liao/Light-ASD ed38c232de5efe0261dbd68627c0ade7cdfe14eb

get() { [ -s "$1" ] || { curl -fL --proto '=https' -o "$1.part" "$2" && mv "$1.part" "$1"; }; }
get face_landmarker.task https://storage.googleapis.com/mediapipe-models/face_landmarker/face_landmarker/float16/1/face_landmarker.task
if [ ! -s flare/spm.model ]; then
    get flare_last.pt https://huggingface.co/Anony94/FLARE-checkpoints/resolve/4274a85d71186eda7ac425e13e0de27596b3265a/exp_22_2_large/finetuned/checkpoints/checkpoint_last.pt
    uv run --script "$here/unpack.py" "$home"
    rm flare_last.pt
fi

# the microphones' own count, for the way it reads, joins and levels sound
[ -s count.py ] || get count.py https://raw.githubusercontent.com/mikwiseman/openramble/ae0fedd14b3e108a3a5b5c47637084068260cfbf/research/second-ear-2026-12/macbook/count.py

# the engine as in ../../voice-lock-price-2026-12, with a few small functions at the end of read.c
sources=$(ls "$engine"/src/*.c | grep -v ore_decoder.c)
case $(uname) in Darwin) out=libear.dylib ;; *) out=libear.so ;; esac
cc -O3 -ffp-contract=off -std=gnu11 -fPIC -shared -DORE_NO_METAL -D_DEFAULT_SOURCE -DORE_DECODER="\"$engine/src/ore_decoder.c\"" \
    -I"$engine/include" -I"$engine/src" -o "$out" "$here/read.c" $sources -lm -lpthread
echo "ready: $home"
