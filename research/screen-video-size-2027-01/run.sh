#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p .build
export TMPDIR="$PWD/.build"
swiftc -j 4 -O -target "$(uname -m)-apple-macos14.0" \
    ../../Packages/DictationCore/Sources/DictationCore/ScreenVideoQuality.swift \
    ../../apps/macos/OpenRamble/System/LocalRecordingAsset.swift \
    Screens.swift Measure.swift -o .build/measure
exec .build/measure "$@"
