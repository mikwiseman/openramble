#!/bin/bash
# Tests run on Macs where somebody is dictating. None of them may take the
# installed Ramble's dictation lock, open its models, voices or History, or ask
# for the keychain. What a test needs lies in a folder of its own; real models
# are read only from the folder that WAI_MODELS_ROOT names.
set -euo pipefail
cd "$(dirname "$0")/.."

PLACES=(apps/macos/OpenRambleTests scripts/tests)
for folder in Packages/*/Tests; do PLACES+=("$folder"); done

FOUND=$(grep -rnE \
  'applicationSupportDirectory|Library/Application Support/OpenRamble|NSHomeDirectory\(|homeDirectoryForCurrentUser|Path\.home\(|SecItem|SecKeychain' \
  --include='*.swift' --include='*.py' "${PLACES[@]}" || true)
if [[ -n "$FOUND" ]]; then
  echo "A test reaches for what belongs to the installed Ramble or its person:" >&2
  echo "$FOUND" >&2
  exit 1
fi
echo "→ no test reaches for the installed Ramble"
