#!/usr/bin/env bash
#
# Tests the recording app in web/voices: the rules, the tool on the Mac that
# takes the files in, and a walk through the game and both filmed rounds in Chromium
# with a made-up room in place of a microphone.
#
#   ./scripts/test-voices.sh
#
# Needs Node, Python 3.9, ffmpeg, and Playwright, found through NODE_PATH.
#
set -euo pipefail

VOICES="$(cd "$(dirname "$0")/.." && pwd)/web/voices"

(cd "$VOICES/mac" && PYTHONDONTWRITEBYTECODE=1 python3 test_voices.py)
python3 -B "$VOICES/../../research/smile-round-2027-01/test_label.py"
node --test --test-reporter=spec "$VOICES/tests/pure.test.mjs" "$VOICES/tests/app.test.mjs" "$VOICES/tests/whisper.test.mjs" "$VOICES/tests/talk.test.mjs"
