#!/bin/bash
# Exercise the real gate without fetching dependencies or running Cargo.
set -euo pipefail
cd "$(dirname "$0")/.."
bin=$(mktemp -d "${TMPDIR:-/tmp}/network-surface.XXXXXXXX")
trap 'rm -rf "$bin"' EXIT
cat > "$bin/cargo" <<'CARGO'
#!/bin/bash
[[ $1 == tree && $2 == --package ]] || exit 2
echo "$3 v1"
if [[ $3 == ramble-history ]]; then
  case "$GRAPH" in
    failed) echo "private diagnostic" >&2; exit 101 ;;
    forbidden) echo "reqwest v1" ;;
  esac
fi
CARGO
chmod +x "$bin/cargo"
# A clean fixture keeps independent source violations from masking the exit status.
mkdir -p "$bin"/{scripts,core,Packages,apps/macos,apps/android/native,apps/desktop/src-tauri/src}
cp scripts/check-network-surface.sh "$bin/scripts/"
cp apps/macos/project.yml "$bin/apps/macos/"
ln -s "$PWD"/Packages/{LessonHelper,VoiceLessons} "$bin/Packages/"
touch "$bin/Cargo.lock"
export PATH="$bin:$PATH"
cd "$bin"
GRAPH=clean bash scripts/check-network-surface.sh > "$bin/log" 2>&1 || { cat "$bin/log"; exit 1; }
for graph in failed forbidden; do
  if GRAPH=$graph bash scripts/check-network-surface.sh > "$bin/log" 2>&1; then
    echo "Network check accepted the $graph dependency graph" >&2
    exit 1
  fi
  if [[ $graph == failed ]]; then
    grep -qFx 'VIOLATION: cargo tree failed for ramble-history.' "$bin/log"
    ! grep -q 'private diagnostic' "$bin/log" || exit 1
  else
    grep -qF 'ramble-history depends on reqwest' "$bin/log"
  fi
done
rm Cargo.lock
if GRAPH=clean bash scripts/check-network-surface.sh > "$bin/log" 2>&1; then
  echo 'Network check skipped the missing lockfile' >&2
  exit 1
fi
grep -qFx 'VIOLATION: checking the shared core requires cargo and Cargo.lock.' "$bin/log"
echo 'Shared-core dependency graph checks passed.'
