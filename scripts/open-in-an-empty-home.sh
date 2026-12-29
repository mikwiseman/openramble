#!/bin/bash
# Opens a finished app in a home of its own and looks whether it lives.
#
#   ./scripts/open-in-an-empty-home.sh /path/OpenRamble.app [seconds]
#
# An app that ends right after its start can't even fetch the version that repairs
# it, so this is asked before anybody gets one. Somebody may be dictating on this
# Mac meanwhile, so the app gets nothing of theirs:
#
# - The library is in an empty folder (CFFIXED_USER_HOME).
# - The settings are closed. CFFIXED_USER_HOME doesn't move them: macOS goes on
#   writing them into the person's own home, with its daemon and without it.
# - macOS isn't asked for permissions. With the person's own, two Rambles would hear
#   the dictation key, and the words would be typed twice.
# - There is no network.
#
# Whether all of that holds is tried first with a small program. If it doesn't, the
# app is not opened.
set -euo pipefail
app="${1:?usage: open-in-an-empty-home.sh /path/OpenRamble.app [seconds]}"
seconds="${2:-12}"
# A private copy (scripts/private-copy.py) has another name than its program, and a folder of its own.
said_of() { plutil -extract "$1" raw -o - "$app/Contents/Info.plist" 2>/dev/null || true; }
program="$app/Contents/MacOS/$(said_of CFBundleExecutable)"
own=$(said_of RambleOwnFolder)
[[ -f "$program" && -x "$program" ]] || { echo "No program at $program" >&2; exit 64; }

home=$(cd "$(mktemp -d)" && pwd -P)
opened=""
cleanup() {
  # Until it is really gone, macOS doesn't let go of the image that it was opened from.
  [[ -z "$opened" ]] || { kill -KILL "$opened" && wait "$opened"; } 2>/dev/null || true
  rm -rf "$home"
}
trap cleanup EXIT

# Its own settings start with the bundle identifier, and so does the probe's name.
cat > "$home/closed.sb" <<'PROFILE'
(version 1)
(allow default)
(deny network*)
(deny mach-lookup
  (global-name "com.apple.cfprefsd.agent") (global-name "com.apple.cfprefsd.daemon")
  (global-name "com.apple.tccd") (global-name "com.apple.tccd.system"))
(deny file-read* file-write* (regex #"/Library/Preferences/(ByHost/)?is\.waiwai\."))
PROFILE
closed() { CFFIXED_USER_HOME="$home" sandbox-exec -f "$home/closed.sb" "$@"; }

probe="is.waiwai.empty-home-probe.$$"
cat > "$home/probe.swift" <<'SWIFT'
import ApplicationServices
import Foundation
let name = CommandLine.arguments[1]
if let app = Int(name) {
    // Asked about a program: how many windows of it are on the screen.
    let all = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[CFString: Any]]
    let its = (all ?? []).filter { $0[kCGWindowOwnerPID] as? Int == app && $0[kCGWindowLayer] as? Int == 0 }
    print(its.count)
    exit(0)
}
UserDefaults(suiteName: name)!.set("here", forKey: "where")
CFPreferencesAppSynchronize(name as CFString)
print(FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].resolvingSymlinksInPath().path)
print(AXIsProcessTrusted() ? "may type" : "may not type")
SWIFT
swiftc -o "$home/probe" "$home/probe.swift"
said=$(closed "$home/probe" "$probe")
if [[ "$said" != "$home"* && "$said" != "${home#/private}"* ]]; then
  echo "macOS keeps the library at $said, so the app is not opened here." >&2
  exit 1
fi
if [[ "$said" != *"may not type" ]]; then
  echo "The app would have the person's permission to type, so it is not opened here." >&2
  exit 1
fi
if defaults read "$probe" where >/dev/null 2>&1; then
  defaults delete "$probe" >/dev/null 2>&1 || true
  echo "macOS keeps the settings in the person's own home, so the app is not opened here." >&2
  exit 1
fi

# exec, so that the number is the app's own and not a shell's around it.
(export CFFIXED_USER_HOME="$home"; exec sandbox-exec -f "$home/closed.sb" "$program") > "$home/said.txt" 2>&1 &
opened=$!
for ((second = 0; second < seconds; second++)); do
  sleep 1
  if ! kill -0 "$opened" 2>/dev/null; then
    code=0
    wait "$opened" || code=$?
    opened=""
    echo "The app ended by itself after $((second + 1)) s (code $code):" >&2
    tail -20 "$home/said.txt" >&2
    exit 1
  fi
done
if [[ ! -d "$home/Library/Application Support/${own:+$own/}OpenRamble" ]]; then
  echo "The app runs, but it made no library in its new home. It did not really start:" >&2
  tail -20 "$home/said.txt" >&2
  exit 1
fi
# Whoever has no model yet is asked for one, so an empty home always gets a window.
# An app that hangs at its start is alive, too, and has none.
if [[ "$("$home/probe" "$opened")" == 0 ]]; then
  echo "The app is alive after $seconds s, but no window of it is on the screen." >&2
  tail -20 "$home/said.txt" >&2
  exit 1
fi
echo "It opened its window in an empty home and was alive after $seconds s."
