#!/bin/bash
# Probe, not to be merged: the lesson, the café and the disk image in the real app on a Mac of GitHub.
#   walk-cafe.sh /path/to/OpenRambleDev.app /path/to/repository
set +e
app="$1"; root="$2"; mkdir -p out
id=$(defaults read "$app/Contents/Info" CFBundleIdentifier); name=$(defaults read "$app/Contents/Info" CFBundleExecutable); echo "$name $id on macOS $(sw_vers -productVersion)"
(brew install --cask blackhole-2ch; brew install switchaudio-osx) > brew.txt 2>&1 || tail -20 brew.txt
sudo killall coreaudiod; sleep 3
SwitchAudioSource -t input -s "BlackHole 2ch"; SwitchAudioSource -t output -s "BlackHole 2ch"
cat > press.swift <<'S'
import CoreGraphics
import Foundation
let words = CommandLine.arguments
let place = CGPoint(x: Double(words[1])!, y: Double(words[2])!)
for kind in [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
    CGEvent(mouseEventSource: nil, mouseType: kind, mouseCursorPosition: place, mouseButton: .left)?.post(tap: .cghidEventTap)
    usleep(120_000)
}
S
cat > look.swift <<'S'
import AppKit
import ApplicationServices
// look PROCESS all | look PROCESS at NAME
let words = CommandLine.arguments
let app = NSWorkspace.shared.runningApplications.first { $0.bundleIdentifier == words[1] || $0.localizedName == words[1] }
guard let app else { print("GONE"); exit(4) }
let root = AXUIElementCreateApplication(app.processIdentifier)
AXUIElementSetMessagingTimeout(root, 3)
func value(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
    var found: CFTypeRef?
    return AXUIElementCopyAttributeValue(element, name as CFString, &found) == .success ? found : nil
}
func text(_ element: AXUIElement, _ name: String) -> String { (value(element, name) as? String) ?? "" }
func frame(_ element: AXUIElement) -> CGRect {
    var place = CGPoint.zero, size = CGSize.zero
    if let found = value(element, kAXPositionAttribute) { AXValueGetValue(found as! AXValue, .cgPoint, &place) }
    if let found = value(element, kAXSizeAttribute) { AXValueGetValue(found as! AXValue, .cgSize, &size) }
    return CGRect(origin: place, size: size)
}
let wanted = words[2] == "at" ? words[3] : nil
var count = 0
var nearly: String?
func walk(_ element: AXUIElement, _ depth: Int) {
    count += 1
    guard count < 4000, depth < 40 else { return }
    let role = text(element, kAXRoleAttribute)
    if role == "AXMenuBar" { return }
    let names = [text(element, kAXTitleAttribute), text(element, kAXDescriptionAttribute), text(element, kAXValueAttribute)].filter { !$0.isEmpty }
    let place = frame(element)
    if let wanted {
        if role != "AXStaticText", place.width > 0 {
            let spot = "\(Int(place.midX)) \(Int(place.midY))"
            if names.contains(where: { $0 == wanted || $0.hasPrefix(wanted + ",") }) { print(spot); exit(0) }
            if role == "AXButton", nearly == nil, names.contains(where: { $0.hasPrefix(wanted) }) { nearly = spot }
        }
    } else if !names.isEmpty {
        print("\(role.dropFirst(2)) | \(names.joined(separator: " / ").prefix(400)) | \(Int(place.minX)) \(Int(place.minY)) \(Int(place.width)) \(Int(place.height))")
    }
    for child in (value(element, kAXChildrenAttribute) as? [AXUIElement]) ?? [] { walk(child, depth + 1) }
}
walk(root, 0)
if let nearly { print(nearly); exit(0) }
if wanted != nil { exit(1) }
S
swiftc -o press press.swift & swiftc -o look look.swift & wait

curl -sL --max-time 240 https://www.openslr.org/resources/12/test-clean.tar.gz | tar xz "LibriSpeech/test-clean/1089" 2>/dev/null &
begun=$(date +%s); at() { echo "$(( $(date +%s) - begun )) s  $*"; }
soon() { perl -e 'alarm shift; exec @ARGV' 15 "$@"; }
n=10; photo() { screencapture -x "out/$n-$1.png"; soon ./look $id all > "out/$n-$1.txt" 2>&1; at "photo $n $1"; n=$((n+1)); }
tap() { local p; p=$(soon ./look "$id" at "$1"); if [[ -z "$p" || "$p" == *[A-Z]* ]]; then at "NO $1: $p"; return 1; fi; ./press $p; at "pressed $1"; }
seen() { soon ./look $id all > now.txt; grep -q "$1" now.txt; }
until_seen() { for i in $(seq 1 "$2"); do seen "$1" && { at "seen: $1"; return 0; }; sleep 1; done; at "NEVER: $1"; return 1; }
for db in "/Library/Application Support/com.apple.TCC/TCC.db" "$HOME/Library/Application Support/com.apple.TCC/TCC.db"; do
  for service in kTCCServiceMicrophone kTCCServiceAccessibility kTCCServiceListenEvent kTCCServicePostEvent; do
    sudo sqlite3 "$db" "INSERT OR REPLACE INTO access (service,client,client_type,auth_value,auth_reason,auth_version,flags) VALUES('$service','$id',0,2,3,1,0)"
  done
done
sudo killall tccd; sleep 1
defaults write "$id" SUEnableAutomaticChecks -bool NO; defaults write "$id" detectCalls -bool NO
number=0; for line in "This is my voice on an ordinary day, at an ordinary pace." "When someone else speaks, leave their words where they are." "Coffee machines, open offices and trains are all fine by me." "I talk, Ramble types, and the room stays out of it."; do number=$((number+1)); say -v Samantha -r 170 -o "line$number.aiff" "$line"; done
read_aloud() { for f in "$@"; do afplay "$f"; sleep 0.6; done; }
soon open "$app"; until_seen "Know the words" 60; photo welcome; grep -E "StaticText|Button" now.txt | cut -c1-200
tap Download; until_seen "Teach, Know your voice" 60; sleep 3; photo offered
tap Teach; sleep 2; photo lesson; grep -E "StaticText|Button" out/12-lesson.txt | cut -c1-200
tap Start; read_aloud line1.aiff line2.aiff line3.aiff line4.aiff line1.aiff line2.aiff & sleep 7; photo reading; wait %%
until_seen "Ramble knows your voice" 25; photo taught; grep -E "StaticText|Button" now.txt | cut -c1-200
if ! seen "In a café"; then
  tap Done; sleep 1; photo after-the-lesson
  until_seen "The speech model is here" 240; until_seen "Try it in a café" 60; photo offers-the-cafe; tap "Try it in a café"
fi
until_seen "In a café" 180; sleep 1; photo cafe; grep StaticText now.txt | cut -c1-400
tap Play; sleep 2; photo playing; sleep 13; photo played
i=0; for f in LibriSpeech/test-clean/1089/*/*.flac; do
  d=$(afinfo "$f" 2>/dev/null | awk '/estimated duration/{print int($3)}'); [ "${d:-0}" -ge 3 ] && [ "$d" -le 6 ] && { cp "$f" "r$i.flac"; i=$((i+1)); }; [ $i -ge 7 ] && break; done
tap "Read it again"; sleep 0.5; read_aloud r*.flac
until_seen "In a café" 180; sleep 1; photo cafe-person; grep StaticText now.txt | cut -c1-400
tap Done; sleep 2; photo done; grep -E "StaticText|Button" out/*-done.txt | cut -c1-200
osascript -e 'tell application "System Events" to tell appearance preferences to set dark mode to true'; sleep 3; photo done-dark
log show --last 25m --predicate "process == \"$name\" AND messageType >= error" --style compact 2>/dev/null | cut -c1-200 | tail -12
pkill -x "$name"; osascript -e 'tell application "System Events" to tell appearance preferences to set dark mode to false'

# The window of the disk image.
curl -sL -o old.dmg https://github.com/mikwiseman/openramble/releases/download/v0.68.0/OpenRamble-0.68.0.dmg; mkdir -p stage/.background
hdiutil attach -nobrowse -mountpoint "$PWD/old" old.dmg > /dev/null; cp -R old/OpenRamble.app stage/; hdiutil detach old > /dev/null; ln -s /Applications stage/Applications
cp "$root/apps/macos/DiskImage/background.png" stage/.background/; cp "$root/probe/DS_Store" stage/.DS_Store
hdiutil create -volname OpenRamble -srcfolder stage -ov -format UDZO new.dmg > /dev/null
osascript -e 'tell application "Finder" to close every window'
look() { hdiutil attach "$1" | tail -1; sleep 2; open /Volumes/OpenRamble; sleep "$3"; screencapture -x "out/image-$2.png"; osascript -e 'tell application "Finder" to close every window'; sleep 1; hdiutil detach /Volumes/OpenRamble || hdiutil detach -force /Volumes/OpenRamble; sleep 2; }
open /Applications; sleep 15; screencapture -x out/image-warm.png; osascript -e 'tell application "Finder" to close every window'
look new.dmg light 40; look old.dmg light-old 15
osascript -e 'tell application "System Events" to tell appearance preferences to set dark mode to true'; sleep 5
look new.dmg dark 30; look old.dmg dark-old 15
true
