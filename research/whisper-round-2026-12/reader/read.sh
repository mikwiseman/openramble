#!/bin/bash
# Ramble itself writes down what people said in the whisper round. For a Mac with Apple's chip.
#
#   read.sh build SOURCE                    makes the reader out of a clean checkout of the version that is counted
#   read.sh [--try] PEOPLE OUT [NUMBER ...] reads everybody in PEOPLE (~/Ramble Whispers) who counts, or these numbers
#
# OUT gets one line of JSON for each take and row and holds words: keep it as private as the sound.
# Whoever stands in OUT already is not read again. Nothing here opens the network after `build`,
# and no word is shown or logged. README.md says the rest.
set -euo pipefail
umask 077
here=$(cd "$(dirname "$0")" && pwd)
built=$here/built
app=/Applications/OpenRamble.app
stop() { echo "$*" >&2; exit 1; }
[[ $(uname -sm) == "Darwin arm64" ]] || stop "This needs a Mac with Apple's chip."

build() {
  local source=${1:?SOURCE is missing} version commit weights product log=$built/build.log
  [[ -z $(git -C "$source" status --porcelain) ]] || stop "$source has changes that are in no version."
  commit=$(git -C "$source" rev-parse HEAD)
  rm -rf "$built" && mkdir "$built"
  git clone --quiet --no-checkout "$source" "$built/source"
  cd "$built/source"
  git checkout --quiet --detach "$commit"
  version=$(sed -n 's/^ *MARKETING_VERSION: "\(.*\)"/\1/p' apps/macos/project.yml)
  # The network that aims is in no repository. It comes out of the version that people have.
  [[ $(defaults read "$app/Contents/Info" CFBundleShortVersionString) == "$version" ]] || stop "$app has to be Ramble $version."
  weights=$(find "$app" -name aim-at-me.bin)
  [[ -f $weights ]] || stop "There is no aim-at-me.bin in $app."
  cp "$weights" Packages/LocalASR/Sources/LocalASR/Resources/
  python3 scripts/ci/proof.py weights normal || stop "aim-at-me.bin is another one than $version was made with."
  cp "$here"/mac/*.swift apps/macos/OpenRambleTests/

  echo "Building Ramble $version, which takes a while."
  ./scripts/build-ffi.sh > "$log" 2>&1 || stop "See $log"
  cd apps/macos
  # As scripts/speed-lab.sh does it.
  product=(xcodebuild -project OpenRamble.xcodeproj -scheme OpenRamble -configuration Release -derivedDataPath "$built/products"
    -destination "platform=macOS,arch=arm64" ONLY_ACTIVE_ARCH=YES ENABLE_TESTABILITY=YES CODE_SIGNING_ALLOWED=NO SWIFT_TREAT_WARNINGS_AS_ERRORS=NO)
  { "$(../../scripts/pinned-xcodegen.sh)" generate && "${product[@]}" build-for-testing; } >> "$log" 2>&1 \
    || { grep -E "error:" "$log" | sort -u | head -20; stop "See $log"; }
  {
    echo "version=$version"
    echo "build=$(sed -n 's/^ *CURRENT_PROJECT_VERSION: "\(.*\)"/\1/p' project.yml)"
    echo "commit=$commit"
    echo "tests='$("${product[@]}" -showBuildSettings 2>/dev/null | sed -n 's/^ *BUILT_PRODUCTS_DIR = //p' | head -1)/OpenRambleTests.xctest'"
  } > "$built/about"
  echo "Built Ramble $version from $commit."
}

# The models that Ramble downloads for this, by its own lists. Copies share their place on
# the disk, and Ramble checks the sums of all of them again. What this Mac's owner taught stays out.
models() {
  local resources=$built/source/Packages/LocalASR/Sources/LocalASR/Resources list place
  local from="$HOME/Library/Application Support/OpenRamble/Models" to=$1/OpenRamble/Models
  for list in model diarization-model second-ear-english lip-reader; do
    place=$(python3 -I -c 'import json, sys; one = json.load(open(sys.argv[1])); print(one["modelID"], one["revision"], sep="/")' "$resources/$list-manifest.json")
    [[ -d $from/$place ]] || stop "This Mac lacks a model ($list). Open Ramble, turn on \"Read my lips\" and wait until everything is here."
    mkdir -p "$to/${place%/*}"
    cp -cRp "$from/$place" "$to/$place"
  done
}

# A Ramble that nobody has used yet, for one person and one row.
one() {
  local root=$work/$2
  mkdir "$root"
  models "$root"
  : > "$work/lines"
  WHISPERS=$people PERSON=$1 ROW=$2 OUT=$work/lines ROOT=$root TRY=$try VERSION=$version BUILD=$build COMMIT=$commit \
    sandbox-exec -p '(version 1)(allow default)(deny network*)' \
    "$(xcrun -f xctest)" -XCTest OpenRambleTests.WhisperReader/test "$tests" > "$work/log" 2>&1 || true
  grep "^READ" "$work/log" || true
  grep -q "Executed 1 test, with 0 failures" "$work/log" && [[ $(wc -l < "$work/lines") -eq 11 ]] \
    || { grep -E "error:|skipped|Fatal|crash" "$work/log" >&2; stop "Person $1 was not read, row $2. Nothing of it was kept."; }
  cat "$work/lines" >> "$out"
  rm -rf "$root"
}

if [[ ${1:-} == build ]]; then build "${2:-}"; exit; fi
try=0
if [[ ${1:-} == --try ]]; then try=1; shift; fi
people=$(cd "${1:?PEOPLE is missing}" && pwd) out=${2:?OUT is missing}
shift 2
[[ -f $built/about ]] || stop "First: read.sh build SOURCE"
source "$built/about"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
# The screen has to stay on: Ramble takes no dictation while it is locked.
caffeinate -dims -w $$ &
mkdir -p "$(dirname "$out")"
touch "$out"
# prepare.py wrote down beside the folder of OUT who counts, and which commit the rule names.
count=$(dirname "$out")/../takes.json
if ((!try)) || ! (($#)); then [[ -f $count ]] || stop "First: prepare.py."; fi
if ((!try)); then
  named=$(python3 -I -c 'import json, sys; one = json.load(open(sys.argv[1])); print(one["commit"] or "none, because this is a rehearsal")' "$count")
  [[ $named == "$commit" ]] || stop "RULE.md names the commit $named, and this reader is built from $commit."
fi
if ! (($#)); then
  set -- $(python3 -I -c 'import json, sys; print(*(one["person"] for one in json.load(open(sys.argv[1]))["people"] if not one["why"]))' "$count")
fi
for number; do
  for row in ramble ramble-new; do
    grep -q "\"person\":\"$number\".*\"row\":\"$row\"" "$out" || one "$number" "$row"
  done
done
