#!/bin/bash
# read.sh PART : opens made-up windows and lets the probe read them. Every call has a limit, or one frozen application eats the run.
set +e
W="$(cd "$(dirname "$0")/world" && pwd)"; cd "$RUNNER_TEMP" || exit 1; mkdir -p out; begun=$SECONDS
soon() { perl -e 'alarm shift; exec @ARGV' "$@"; }
see() { local label=$1 times=${2:-5}; shift 2; echo "== $((SECONDS-begun)) s $label"; soon 25 ./bin/probe "$label" "$times" "$@" 2>&1; soon 10 screencapture -x "out/$label.png"; }
keys() { soon 15 osascript -e "tell application \"System Events\" to $1"; }
go() { soon 20 open "$@" || echo "   (open gave up: $*)"; }
gone() { pkill -f "$1"; sleep 2; pkill -9 -f "$1"; sleep 1; }

safari() {
  go -a Safari "file://$W/en-mail1.html"; sleep 12; keys 'key code 53'; see safari-mail 6; take safari-mail 3 after
  go -a Safari "file://$W/en-chat1.html"; sleep 3; see safari-chat 5
  go -a Safari "file://$W/ru-mail1.html"; sleep 3; see safari-ru-mail 5
  go -a Safari "file://$W/long.html"; sleep 4; see safari-long 5
  go -a Safari "file://$W/password.html"; sleep 3; see safari-password 2
  keys 'keystroke tab'; keys 'keystroke "x"'; sleep 1; see safari-password-typing 2
  private safari
  gone /Safari.app/Contents/MacOS/Safari
  soon 20 open -na Safari --args -AppleLanguages "(ru)"; sleep 6
  go -a Safari "file://$W/ru-mail1.html"; sleep 3; see safari-in-russian 2 tree
  private safari-in-russian
  gone /Safari.app/Contents/MacOS/Safari
}
private() {
  keys 'keystroke "n" using {command down, shift down}'; sleep 4; see "$1-private-empty" 1 tree
  keys "keystroke \"file://$W/en-mail1.html\""; keys 'key code 36'; sleep 4; see "$1-private-page" 2 tree
  keys 'keystroke "l" using {command down, shift down}'; sleep 2; see "$1-private-sidebar" 1 tree
  keys 'keystroke "l" using {command down, shift down}'; sleep 2
  keys 'keystroke "t" using {command down}'; sleep 1; keys "keystroke \"file://$W/en-chat1.html\""; keys 'key code 36'; sleep 3; see "$1-private-two-tabs" 1 tree
  keys 'keystroke "f" using {command down, control down}'; sleep 4; see "$1-private-full-screen" 1 tree
}

# The program itself instead of `open`, which never came back on macOS 15.
chromium() {
  local program=$1 folder=$2; shift 2
  nohup "$program" --no-first-run --no-default-browser-check --use-mock-keychain --disable-search-engine-choice-screen --user-data-dir="$RUNNER_TEMP/$folder" "$@" > /dev/null 2>&1 &
  sleep 9
}
cost() { ps -axo rss=,time=,comm= | grep "$1" | awk -v l="$2" '{m+=$1; split($2,t,/[:.]/); c+=t[1]*60+t[2]+t[3]/100} END {printf "   COST %s: %d MB, %.2f s of processor\n", l, m/1024, c}'; }
take() { echo "== $((SECONDS-begun)) s $1, a take of $2 s"; soon 40 ./bin/probe names "$2" $3 2>&1; }
# What a take costs the other application, against as many seconds of rest.
price() { cost "$1" start; sleep 8; cost "$1" "after 8 s of rest"; soon 40 ./bin/probe names 6 > /dev/null; sleep 2; cost "$1" "after a take of 6 s"; soon 40 ./bin/probe names 6 > /dev/null; sleep 2; cost "$1" "after another"; }
chrome() {
  local c="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" e="/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge"
  # The first start of Chrome on a fresh machine can stand still for minutes.
  chromium "$c" c0 about:blank; gone "Google Chrome.app"
  chromium "$c" c1 "file://$W/en-mail1.html"; sleep 6; take chrome-mail 8 after
  chromium "$c" c1 "file://$W/long.html"; take chrome-long 8 after
  soon 40 ./bin/probe frames AXEnhancedUserInterface 2>&1
  gone "Google Chrome.app"
  chromium "$e" e1 "file://$W/long.html"; sleep 6; take edge-long 8 after; gone "Microsoft Edge.app"
}
others() {
  local e="/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge" f="/Applications/Firefox.app/Contents/MacOS/firefox"
  chromium "$e" e1 "file://$W/en-mail1.html"; see edge-mail 5 tree; gone "Microsoft Edge.app"
  chromium "$e" e2 --inprivate "file://$W/en-mail1.html"; see edge-private 2 tree; gone "Microsoft Edge.app"
  chromium "$e" e3 --inprivate --lang=ru -AppleLanguages "(ru)" "file://$W/en-mail1.html"; see edge-private-ru 2 tree; gone "Microsoft Edge.app"
  nohup "$f" "file://$W/en-mail1.html" > /dev/null 2>&1 & sleep 12; see firefox 1; gone "Firefox.app"
}
apple() {
  sed 's/<[^>]*>/ /g' "$W/long.html" | tr '\n' ' ' | sed 's/Friday\./Friday.\n/g' > long.txt
  cp "$W/en-chat1.txt" chat.txt; printf '#!/bin/bash\nclear; cat "%s/chat.txt"; sleep 40\n' "$PWD" > chat.command; chmod +x chat.command
  go -a TextEdit "$W/en-doc1.txt"; sleep 5; see textedit-doc 5 tree
  go -a TextEdit long.txt; sleep 4; see textedit-long 5
  go -a Terminal chat.command; sleep 6; see terminal-chat 5 tree
  go "$W"; sleep 4; see finder 5 tree
  soon 20 cupsfilter "$W/en-doc2.txt" > doc2.pdf 2>/dev/null; go -a Preview doc2.pdf; sleep 5; see preview-pdf 5 tree
  printf 'From: Oisin Gallagher <oisin@example.com>\nTo: Mark Szymanski <mark@example.com>\nSubject: Handover\nDate: Mon, 21 Dec 2026 10:00:00 +0000\nContent-Type: text/plain; charset=utf-8\n\nXiomara Quintero decides there. Best, Oisin\n' > a.eml
  go -a Mail a.eml; sleep 7; see mail-letter 3 tree
}
# macOS asks once whether a downloaded app may be opened. We want it to be.
yes_open() { for _ in 1 2 3; do soon 10 osascript -e 'tell application "System Events" to tell process "CoreServicesUIAgent" to click button "Open" of window 1' 2>&1 | head -2; sleep 3; done; }
electron() {
  local v="/Applications/Visual Studio Code.app"
  [ -d "$v" ] || soon 200 brew install --cask visual-studio-code 2>&1 | tail -2
  (open "$v" > /dev/null 2>&1 &); sleep 8; yes_open; sleep 12; go -a "$v" "$W/en-code1.txt"; sleep 10
  keys 'key code 53'; sleep 2; keys 'key code 53'; sleep 2; go -a "$v" "$W/en-code1.txt"; sleep 4; see vscode 3
  take vscode 8 after; soon 10 screencapture -x out/vscode-after.png
}
"$1"
exit 0
