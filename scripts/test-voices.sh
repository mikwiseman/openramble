#!/usr/bin/env bash
#
# Tests the recording app in web/voices: the rules, the tool on the Mac that
# takes the files in, and a walk through the app and the whisper round in Chromium
# with a made-up room in place of a microphone.
#
#   ./scripts/test-voices.sh
#
# Needs Node, Python 3.9, and Playwright, found through NODE_PATH.
#
set -euo pipefail

VOICES="$(cd "$(dirname "$0")/.." && pwd)/web/voices"

(cd "$VOICES/mac" && PYTHONDONTWRITEBYTECODE=1 python3 test_voices.py)
node --test --test-reporter=spec "$VOICES/tests/pure.test.mjs" "$VOICES/tests/app.test.mjs" "$VOICES/tests/whisper.test.mjs"
