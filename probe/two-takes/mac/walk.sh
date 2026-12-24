#!/bin/bash
# Says two quick dictations into the real app, with a window switch between
# them. Only for a machine of GitHub: it gives the app its permissions itself.
#   walk.sh /path/to/OpenRamble.app out-folder
set +e
app="$1"; out="$2"; here=$(cd "$(dirname "$0")" && pwd); root=$(cd "$here/../../.." && pwd)
work=$(mktemp -d); cd "$work" || exit 1; mkdir -p out; mkdir -p /tmp/pads
soon() { perl -e 'alarm shift; exec @ARGV' "$@"; }
id=$(defaults read "$app/Contents/Info" CFBundleIdentifier); name=$(defaults read "$app/Contents/Info" CFBundleExecutable)
echo "$name $id $(defaults read "$app/Contents/Info" CFBundleShortVersionString) ($(defaults read "$app/Contents/Info" CFBundleVersion)) on macOS $(sw_vers -productVersion)"
(brew install --cask blackhole-2ch; brew install switchaudio-osx) > brew.txt 2>&1 || tail -20 brew.txt
sudo killall coreaudiod; sleep 3
SwitchAudioSource -t input -s "BlackHole 2ch"; SwitchAudioSource -t output -s "BlackHole 2ch"
swiftc -Onone -swift-version 5 "$here/two.swift" -o two || exit 1
swiftc -O -swift-version 5 "$here/pad.swift" -o pad || exit 1
make() {
  mkdir -p "$1.app/Contents/MacOS"; cp pad "$1.app/Contents/MacOS/$1"
  plutil -create xml1 "$1.app/Contents/Info.plist"
  for pair in "CFBundleIdentifier=$2" "CFBundleExecutable=$1" "CFBundleName=$1" CFBundlePackageType=APPL; do plutil -insert "${pair%%=*}" -string "${pair#*=}" "$1.app/Contents/Info.plist"; done
  plutil -insert PadWindows -json "$3" "$1.app/Contents/Info.plist"; codesign -s - "$1.app"
}
make Pad test.ramble.pad '["quiet 10 40","one 340 40","two 670 40","three 10 290","gone 340 290"]'; make Shell test.ramble.shell '["shell 670 290"]'
say -v Samantha -r 175 -o long.aiff "The bakery on the corner opens early, so I can bring fresh bread to the breakfast on Sunday, and somebody else should bring the butter and the coffee."
say -v Samantha -r 175 -o short.aiff "Please water the tomatoes tonight."
say -v Samantha -r 175 -o other.aiff "The train leaves at seven in the morning."
home="$HOME/Library/Application Support/OpenRamble"
curl -L --fail --silent --show-error --retry 5 --retry-all-errors -o model.gguf https://github.com/mikwiseman/openramble/releases/download/models-2e016d73/openramble-voice-v5-Q8_0.gguf
python3 - "$home" "$root/apps/desktop/src-tauri/model-manifest.json" <<'P'
import json, os, shutil, sys, time
home, manifest = sys.argv[1], json.load(open(sys.argv[2]))
part = next(f for f in manifest["files"])
folder = f"{home}/Models/{manifest['modelID']}/{manifest['revision']}"; engine = f"{folder}/{manifest['repository'].split('/')[-1]}"
os.makedirs(engine, exist_ok=True); place = f"{engine}/{part['path']}"; shutil.move("model.gguf", place)
json.dump({"revision": manifest["revision"], "runtimeVersion": manifest["runtimeVersion"], "fileCount": 1, "totalByteCount": part["byteCount"], "verifiedAt": time.time() - 978307200,
           "installedFiles": [{"path": part["path"], "byteCount": part["byteCount"], "modifiedAt": os.stat(place).st_mtime - 978307200}]}, open(f"{folder}/.ready.json", "w"))
P
for key in SUEnableAutomaticChecks detectCalls spotlightIndexingEnabled; do defaults write "$id" $key -bool NO; done
for key in onboardingCompleted systemAudioIntroShown; do defaults write "$id" $key -bool YES; done
defaults write "$id" hotkey -string rightOption
for db in "/Library/Application Support/com.apple.TCC/TCC.db" "$HOME/Library/Application Support/com.apple.TCC/TCC.db"; do
  for service in kTCCServiceMicrophone kTCCServiceAccessibility kTCCServiceListenEvent kTCCServicePostEvent; do
    sudo sqlite3 "$db" "INSERT OR REPLACE INTO access (service,client,client_type,auth_value,auth_reason,auth_version,flags) VALUES('$service','$id',0,2,3,1,0)"
  done
done
sudo killall tccd; sleep 1
soon 20 open Pad.app; soon 20 open Shell.app; sleep 2; ls /tmp/pads
soon 30 open "$app"; sleep 45; pgrep -lf "$app"
screencapture -x out/begin.png
soon 2400 ./two "$home/History/history.json" long.aiff short.aiff other.aiff 2>&1 | tee out/two.txt
screencapture -x out/end.png
log show --last 40m --predicate "process == \"$name\" AND messageType >= error" --style compact 2>/dev/null | cut -c1-220 | tail -20
cp ~/Library/Logs/DiagnosticReports/OpenRamble* out/ 2>/dev/null
mkdir -p "$out"; cp out/* "$out/"
grep -q '^wrong: 0$' out/two.txt
