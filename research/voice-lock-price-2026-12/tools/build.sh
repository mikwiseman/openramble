#!/bin/sh
# build.sh OUT.so : the reading library, with the engine of this checkout
here=$(cd "$(dirname "$0")" && pwd); e=$here/../../../engine
exec gcc -O3 -march=x86-64 -ffp-contract=off -std=gnu11 -fPIC -shared -DORE_NO_METAL -D_DEFAULT_SOURCE -I"$e/include" -I"$e/src" -o "$1" "$here/read.c" $(ls "$e"/src/*.c | grep -v ore_decoder.c) -lm -lpthread
