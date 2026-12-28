#!/bin/sh
set -eu
cmake -S engine -B build -DCMAKE_BUILD_TYPE=Release
cmake --build build -j2
