#!/usr/bin/env bash
# The recognition engine's own tests, in a folder of their own: engine-tests.sh [FOLDER]
# Each makes the small model it needs, so nothing is downloaded.
set -euo pipefail
cd "$(dirname "$0")/../.."
FOLDER="${1:-.build/engine-tests}"
cmake -S engine -B "$FOLDER" -DCMAKE_BUILD_TYPE=Release
cmake --build "$FOLDER" --config Release --parallel 4
ctest --test-dir "$FOLDER" --build-config Release --output-on-failure --parallel 2
