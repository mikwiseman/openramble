#!/bin/sh
# state.sh en|ru [APP]: puts the English or the Russian sample takes into the simulator and starts the app; with APP, installs that build first
U=702F5597-A0E5-4FF0-8ED4-67C972C2CF6A; B=is.waiwai.dictation.dev
cd "$(dirname "$0")"
xcrun simctl terminate $U $B 2>/dev/null
[ -n "$2" ] && xcrun simctl install $U "$2"
T="$(xcrun simctl get_app_container $U $B data)/Library/Application Support/Takes/takes.json"
[ -f _takes-ru.json ] || cp "$T" _takes-ru.json
cp "_takes-$1.json" "$T"
xcrun simctl ui $U appearance light
if [ "$1" = ru ]; then xcrun simctl launch $U $B -AppleLanguages "(ru)" -AppleLocale ru_RU >/dev/null
else xcrun simctl launch $U $B >/dev/null; fi
python3 -c "import time; time.sleep(4)"
