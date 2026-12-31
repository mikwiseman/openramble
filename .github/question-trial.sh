#!/bin/bash
# The whole way on a real Mac (a trial, not kept): a question from the command line, the small window,
# a tap of the real key, a spoken answer through a microphone that is only a cable, and the answer back.
products="$1"; out="$2"
cd "$(dirname "$0")/.."
id=is.waiwai.dictation.dev
work="$RUNNER_TEMP/real"; mkdir -p "$work" "$out"
app="$work/OpenRambleDev.app"; rm -rf "$app"; cp -R "$products/OpenRambleDev.app" "$app"
step() { echo; echo "== $* ($(date +%T))"; }

step "A cable for a microphone, and the model"
model=openramble-voice-v5-Q8_0.gguf
revision=$(python3 -c 'import json;print(json.load(open("Packages/LocalASR/Sources/LocalASR/Resources/model-manifest.json"))["revision"])')
engine="$work/models/openramble-voice-v5-gguf/$revision/openramble-voice-v5-gguf"; mkdir -p "$engine"
(brew install --cask blackhole-2ch && brew install switchaudio-osx) > "$work/brew.log" 2>&1 &
curl -L --fail --silent --show-error --retry 3 -o "$engine/$model" "https://github.com/mikwiseman/openramble/releases/download/models-2e016d73/$model"
wait; tail -2 "$work/brew.log"; ls -l "$engine"
sudo killall coreaudiod; sleep 3
SwitchAudioSource -a; SwitchAudioSource -t input -s "BlackHole 2ch"; SwitchAudioSource -t output -s "BlackHole 2ch"
osascript -e 'set volume input volume 90' -e 'set volume output volume 90'

step "A made-up library with the real model"
RAMBLE_SHOW_ROOT="$work/support" RAMBLE_SHOW_MODELS="$work/models" \
  xcrun xctest -XCTest OpenRambleTests.WindowShow/testLayOutTheWorld "$products/OpenRambleTests.xctest" > "$work/lay.log" 2>&1
grep -E "error:|Executed" "$work/lay.log" | head -5; ls "$work/support" "$work/support/OpenRamble"

step "Permissions of this throwaway machine"
csrutil status
codesign --force --deep -s - --entitlements apps/macos/OpenRamble/OpenRamble.entitlements "$app" 2>&1 | tail -1
allow() { # database, service, client, kind
  $5 sqlite3 "$1/Library/Application Support/com.apple.TCC/TCC.db" "INSERT OR REPLACE INTO access(service,client,client_type,auth_value,auth_reason,auth_version,indirect_object_identifier,flags,last_modified) VALUES('$2','$3',$4,2,4,1,'UNUSED',0,strftime('%s','now'));" || echo "not allowed: $2"
}
swiftc -o "$work/hand" .github/question-hand.swift || exit 1
for client in "$id 0" "$work/hand 1" "/bin/bash 1"; do
  set -- $client
  for service in kTCCServiceAccessibility kTCCServiceListenEvent kTCCServicePostEvent; do allow "" $service "$1" "$2" sudo; done
  allow "" kTCCServiceMicrophone "$1" "$2" sudo
  allow "$HOME" kTCCServiceMicrophone "$1" "$2" sudo
done
sudo find / -name TCC.db -not -path '/System/Volumes/*' 2>/dev/null
sudo ls -la "$HOME/Library/Application Support/com.apple.TCC" "/Library/Application Support/com.apple.TCC"
sudo killall tccd; sleep 1

step "Ramble starts, and a text stands in front"
settings=(); while IFS= read -r word; do settings+=("$word"); done < "$work/support/arguments"
open -n "$app" --env OPENRAMBLE_SUPPORT_ROOT="$work/support" --args "${settings[@]}" -quieterSound NO
sleep 12
# Where the system still asks, somebody says yes.
osascript -e 'tell application "System Events" to get name of every process whose visible is true' 2>&1 | head -3
ramble=$(pgrep -f "$app/Contents/MacOS/OpenRamble" | head -1); echo "Ramble: $ramble"
printf 'Dear diary: ' > "$work/diary.txt"; open -a TextEdit "$work/diary.txt"; sleep 5
text=$(pgrep -x TextEdit); "$work/hand" front
printf 'untouched' | pbcopy
cli="$app/Contents/MacOS/openramble-cli"; export OPENRAMBLE_SUPPORT_ROOT="$work/support"
photo() { screencapture -x "$out/real-$1.png"; echo "-- the small window:"; "$work/hand" see "$ramble"; }
yes_to_it() { for asker in UserNotificationCenter universalAccessAuthWarn; do for one in $(pgrep -x "$asker"); do "$work/hand" see "$one"; "$work/hand" press "$one" Allow; done; done; }
ask() { "$cli" listen --question "$1" --from "Claude Code" --timeout 60 --json > "$work/said" 2>&1; echo "exit $?" >> "$work/said"; }

step "1. A tap answers"
ask "The pay button: green or blue?" & asking=$!
sleep 3; photo 1-asked; ls -lA "$work/support/OpenRamble/Questions"
"$work/hand" tap; sleep 2; photo 2-answering; yes_to_it
say -a "BlackHole 2ch" "Take the blue one, and make it a bit larger."; sleep 1
"$work/hand" tap; sleep 1.5; photo 3-answered
wait $asking; cat "$work/said"
echo "-- the text in front:"; "$work/hand" see "$text"; echo "-- clipboard: $(pbpaste)"
ls -lA "$work/support/OpenRamble/Questions"

step "2. Not now"
ask "Shall I send it to everybody?" & asking=$!
sleep 6; "$work/hand" press "$ramble" "Not now"; wait $asking; cat "$work/said"

step "3. Holding the key dictates into the text in front, and the question comes back"
ask "Which one is better?" & asking=$!
sleep 3; "$work/hand" down; sleep 1; say -a "BlackHole 2ch" "I like the sea in winter."; sleep 0.5; "$work/hand" up; sleep 4
photo 4-back; echo "-- the text in front:"; "$work/hand" see "$text"
step "4. Whoever asked is gone, and the question with them"
pkill -f "listen --question"; sleep 1.5; photo 5-gone; cat "$work/said"

step "What Ramble noted"
cat "$work"/support/OpenRamble/SupportLogs/*.jsonl | tail -40 | cut -c1-300
ls ~/Library/Logs/DiagnosticReports | tail -5
kill "$ramble"
