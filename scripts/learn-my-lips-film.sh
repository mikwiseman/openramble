#!/bin/bash
# "Learn my lips" from everyday dictations, once through on this Mac, with a film that never leaves it:
# EverydayLipsFilmTests, from products that may have been built somewhere else.
#
#   learn-my-lips-film.sh pack PRODUCTS TAR
#       after `xcodebuild build-for-testing` of the app and build-lesson-helper.sh. PRODUCTS is Xcode's folder.
#   learn-my-lips-film.sh (--products TAR | --run ID) --voice DIR --speakers DIR --lips FILE [options] rehearsal
#   learn-my-lips-film.sh (--products TAR | --run ID) --voice DIR --speakers DIR --lips FILE [options] film --film ...
#
#   --products TAR  what `pack` made
#   --run ID        or the run at GitHub that has it as its artifact learn-my-lips-products
#   --voice DIR     the folder with the voice model
#   --speakers DIR  the folder with the model that tells voices apart
#   --lips FILE     the lip reader
#   --work DIR      where its own folder goes, on the disk of the models: there a copy costs nothing. Default: $TMPDIR
#   --log FILE      keep all that the test said
#   --load N        wait until the load is under N, for ten minutes at most. Default: the number of cores
#   --free-gb N     how much of the disk has to be free. Default: 3
#   --minutes N     stop it after so long. Default: 45
#
# What comes after `film` goes to learn-my-lips-film.py, which cuts the film.
#
# It opens no window, no microphone and no camera, asks for nothing and touches neither the app nor its data: the
# models are copied from where they lie, and everything else is in one folder that is gone when it ends. It prints the
# counts and times of the test, and never a word, a name or a path of a film.
set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
REPO=mikwiseman/openramble
RUN="" PRODUCTS="" VOICE="" SPEAKERS="" LIPS="" LOG="" PLACE="${TMPDIR:-/tmp}" FREE=3 MINUTES=45

fail() { echo "$1" >&2; exit 1; }

# One tar, because an artifact at GitHub forgets which files are programs. The helper lies as in the app: it looks for
# its kernels in ../Resources.
pack() {
  local made
  made=$(mktemp -d)
  mkdir -p "$made/products" "$made/helper/Contents/MacOS" "$made/helper/Contents/Resources"
  # shellcheck source=scripts/lib/lesson-helper.sh
  source "$HERE/lib/lesson-helper.sh"
  put_lesson_helper_in "$HERE/../artifacts/lesson-helper" "$made/helper"
  find "$1" -maxdepth 1 \( -name '*.xctest' -o -name '*.framework' -o -name '*.bundle' -o -name '*.dylib' -o -name PackageFrameworks \) \
    -exec cp -R {} "$made/products/" \;
  tar -cf "$2" -C "$made" products helper
  rm -rf "$made"
}
if [[ "${1:-}" == pack ]]; then
  [[ -d "${2:-}" && -n "${3:-}" ]] || fail "pack PRODUCTS TAR"
  pack "$2" "$3"
  exit 0
fi

LOAD=$(sysctl -n hw.ncpu)
while [[ "${1:-}" == --* ]]; do
  [[ $# -ge 2 ]] || fail "$1 needs a value."
  case "$1" in
    --run) RUN=$2 ;; --products) PRODUCTS=$2 ;; --voice) VOICE=$2 ;; --speakers) SPEAKERS=$2 ;; --lips) LIPS=$2 ;;
    --work) PLACE=$2 ;; --log) LOG=$2 ;; --load) LOAD=$2 ;; --free-gb) FREE=$2 ;; --minutes) MINUTES=$2 ;;
    *) fail "What is $1?" ;;
  esac
  shift 2
done
KIND="${1:-}"
[[ "$KIND" == rehearsal || "$KIND" == film ]] || fail "Say rehearsal or film. The head of this script tells more."
shift
[[ -n "$RUN" || -f "$PRODUCTS" ]] || fail "No products: --run or --products."
[[ -d "$VOICE" && -d "$SPEAKERS" && -f "$LIPS" ]] || fail "A model is missing: --voice, --speakers, --lips."
[[ -z "$PRODUCTS" ]] || PRODUCTS=$(cd "$(dirname "$PRODUCTS")" && pwd)/$(basename "$PRODUCTS")

# --- Is there room? ------------------------------------------------------------

FREE_KB=$(df -Pk "$PLACE" | awk 'NR == 2 { print $4 }')
(( FREE_KB >= FREE * 1024 * 1024 )) || fail "Only $(( FREE_KB / 1024 )) MB of the disk are free, and it wants $FREE GB."
load() { sysctl -n vm.loadavg | awk '{ print $2 }'; }
for (( waited = 0; ; waited += 15 )); do
  awk "BEGIN { exit !($(load) < $LOAD) }" && break
  (( waited < 600 )) || fail "The load is still $(load), and it wants less than $LOAD: a dictation is played in real time."
  (( waited )) || echo "waiting: the load is $(load)"
  sleep 15
done
echo "$(( FREE_KB / 1024 / 1024 )) GB of the disk free, load $(load), $(memory_pressure -Q | sed -n 's/.*free percentage: //p') of the memory free"

# --- Its own folder ----------------------------------------------------------------

WORK=$(mktemp -d "${PLACE%/}/learn-my-lips.XXXXXX")
CHILD=""
clean() {
  local status=$?
  trap - EXIT INT TERM HUP
  # Its group: the helper is in it.
  if [[ -n "$CHILD" ]]; then
    kill -TERM -- "-$CHILD" 2>/dev/null || true
    for _ in 1 2 3 4 5 6 7 8 9 10; do kill -0 -- "-$CHILD" 2>/dev/null || break; sleep 0.5; done
    kill -KILL -- "-$CHILD" 2>/dev/null || true
  fi
  if [[ -n "$LOG" && -f "$WORK/log" ]]; then cp "$WORK/log" "$LOG"; fi
  rm -rf "$WORK"
  exit "$status"
}
trap clean EXIT
trap 'exit 130' INT TERM HUP
mkdir -p "$WORK/home" "$WORK/support" "$WORK/tmp" "$WORK/films" "$WORK/models" "$WORK/built"

if [[ -n "$RUN" ]]; then
  echo "fetching what run $RUN built"
  gh run download "$RUN" -R "$REPO" -n learn-my-lips-products -D "$WORK/fetched"
  PRODUCTS=$(find "$WORK/fetched" -name '*.tar' | head -1)
fi
tar -xf "$PRODUCTS" -C "$WORK/built"
rm -rf "$WORK/fetched"
TESTS="$WORK/built/products/OpenRambleTests.xctest"
HELPER="$WORK/built/helper/Contents/MacOS/ramble-lessons"
[[ -d "$TESTS" && -x "$HELPER" ]] || fail "These are not the products."

# Clones where the disk can, and no second copy of a gigabyte. Never the folders themselves: the test may delete what it has.
cp -Rc "$VOICE" "$WORK/models/voice" 2>/dev/null || { rm -rf "$WORK/models/voice"; cp -R "$VOICE" "$WORK/models/voice"; }
cp -Rc "$SPEAKERS" "$WORK/models/speakers" 2>/dev/null || { rm -rf "$WORK/models/speakers"; cp -R "$SPEAKERS" "$WORK/models/speakers"; }
cp -c "$LIPS" "$WORK/models/lips.gguf" 2>/dev/null || cp "$LIPS" "$WORK/models/lips.gguf"

echo "cutting the film"
nice -n 10 python3 "$HERE/learn-my-lips-film.py" "$KIND" "$WORK/films" "$@"

# --- The test ------------------------------------------------------------------------

PLATFORM="$(xcrun --sdk macosx --show-sdk-platform-path)/Developer"
XCTEST=$(xcrun --find xctest)
BUILT="$WORK/built/products"
echo "the test begins at $(date +%H:%M)"
: > "$WORK/log"
set -m
# Awake to the end, and a little behind whoever works here. Not in the background class: then it couldn't keep time.
caffeinate -i nice -n 5 /usr/bin/env \
  HOME="$WORK/home" CFFIXED_USER_HOME="$WORK/home" OPENRAMBLE_SUPPORT_ROOT="$WORK/support" TMPDIR="$WORK/tmp/" \
  LIPS_FILM="$WORK/films" LIPS_FILM_MODELS="$WORK/models" LIPS_FILM_HELPER="$HELPER" \
  DYLD_FRAMEWORK_PATH="$PLATFORM/Library/Frameworks:$BUILT/PackageFrameworks:$BUILT" \
  DYLD_LIBRARY_PATH="$PLATFORM/usr/lib:$BUILT/PackageFrameworks:$BUILT" \
  "$XCTEST" -XCTest OpenRambleTests.EverydayLipsFilmTests "$TESTS" >> "$WORK/log" 2>&1 < /dev/null &
CHILD=$!
set +m

# Only what the test means to say, and what was red. Everything else is for --log.
show() {
  local lines
  lines=$(wc -l < "$WORK/log" | tr -d ' ')
  (( lines > SHOWN )) || return 0
  sed -n "$(( SHOWN + 1 )),${lines}p" "$WORK/log" \
    | grep -aE '^LIPS |error: |^Test Case .*(passed|failed|skipped)|Fatal error|Executed 1 test' \
    | sed "s|$WORK|…|g; s|^/.*/\([A-Za-z]*\.swift:\)|\1|" || true
  SHOWN=$lines
}
SHOWN=0 BEGAN=$SECONDS
while kill -0 "$CHILD" 2>/dev/null; do
  show
  (( SECONDS - BEGAN < MINUTES * 60 )) || fail "Stopped after $MINUTES minutes."
  sleep 2
done
STATUS=0
wait "$CHILD" || STATUS=$?
show
CHILD=""
# Skipped is not green: then something above was wrong.
grep -aq '^LIPS over after' "$WORK/log" || { echo "It didn't come to the end."; (( STATUS )) || STATUS=1; }
echo "ended with $STATUS after $(( (SECONDS - BEGAN) / 60 )) minutes $(( (SECONDS - BEGAN) % 60 )) seconds"
exit "$STATUS"
