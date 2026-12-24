#!/usr/bin/env bash
#
# Tests the recording app in web/voices: the rules, the mailbox, and a walk
# through the app in Chromium with a made-up room in place of a microphone.
#
#   ./scripts/test-voices.sh
#
# Needs Node, Python 3.11, and Playwright, found through NODE_PATH.
#
set -euo pipefail

VOICES="$(cd "$(dirname "$0")/.." && pwd)/web/voices"

(cd "$VOICES/server" && PYTHONDONTWRITEBYTECODE=1 python3 -W error::SyntaxWarning test_voices.py)
node --test --test-reporter=spec "$VOICES/tests/pure.test.mjs" "$VOICES/tests/app.test.mjs"
