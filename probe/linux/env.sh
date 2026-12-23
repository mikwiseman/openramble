#!/bin/bash
# The Linux desktop app, really running: hold the key, speak, let go, read.
#
#   scripts/e2e-desktop.sh <openramble-desktop> <models folder> [speech.wav]
#
# It opens a screen, a sound server and a text window of its own, in an empty
# home, and closes them again. It dictates twice, checks the typed text, the
# clipboard, History and the log, then kills the app while it records and
# looks whether the dictation comes back. It takes about a minute.
#
# The models folder is the `models` folder of an installed Ramble
# (~/.local/share/openramble/models): nothing is downloaded. The speech is
# the clip of the browser version's test, or any WAV of 4 to 20 seconds. Build
# the app with
#   cargo build --release --features tauri/custom-protocol
#
# Debian and Ubuntu: xvfb openbox dbus pulseaudio pulseaudio-utils xclip
#   python3-gi gir1.2-gtk-3.0 python3-xlib
set -euo pipefail

if [ $# -lt 2 ]; then sed -n '2,18p' "$0" | sed 's/^# \{0,1\}//'; exit 2; fi
APP=$(realpath "$1") MODELS=$(realpath "$2") SPEECH=$(realpath "${3:-$(dirname "$0")/../web/ramble/tests/inaugural.wav}")
for tool in Xvfb openbox dbus-daemon pulseaudio pactl paplay xclip; do
  command -v "$tool" >/dev/null || { echo "$tool is missing"; exit 2; }
done

# The first python3 is not always the system's, which has the window toolkit.
PYTHON=
for one in python3 /usr/bin/python3 /usr/bin/python3.[0-9]*[0-9]; do
  if "$one" -c 'import Xlib; from gi.repository import Gtk' 2>/dev/null; then PYTHON=$one; break; fi
done
[ -n "$PYTHON" ] || { echo "python3-gi, gir1.2-gtk-3.0 or python3-xlib is missing"; exit 2; }

ROOT=$(mktemp -d)
STARTED=()
finish() {
  for pid in "${STARTED[@]}"; do kill "$pid" 2>/dev/null || true; done
  wait 2>/dev/null || true
  rm -rf "$ROOT"
}
trap finish EXIT

unset WAYLAND_DISPLAY
export HOME="$ROOT/home" XDG_RUNTIME_DIR="$ROOT/run" XDG_SESSION_TYPE=x11
export XDG_DATA_HOME="$HOME/.local/share" XDG_CONFIG_HOME="$HOME/.config" XDG_CACHE_HOME="$HOME/.cache"
export PULSE_SERVER="unix:$ROOT/run/sound" DBUS_SESSION_BUS_ADDRESS="unix:path=$ROOT/run/bus"
export LIBGL_ALWAYS_SOFTWARE=1
mkdir -p "$XDG_RUNTIME_DIR" "$XDG_DATA_HOME/openramble"
chmod 700 "$XDG_RUNTIME_DIR"
ln -s "$MODELS" "$XDG_DATA_HOME/openramble/models"

Xvfb -displayfd 3 -screen 0 1280x860x24 -nolisten tcp 3>"$ROOT/display" 2>/dev/null &
STARTED+=($!)
for _ in $(seq 50); do [ -s "$ROOT/display" ] && break; sleep .1; done
DISPLAY=":$(cat "$ROOT/display")"
export DISPLAY
dbus-daemon --session --address="$DBUS_SESSION_BUS_ADDRESS" --nofork --nopidfile 2>/dev/null &
STARTED+=($!)
openbox >/dev/null 2>&1 &
STARTED+=($!)
pulseaudio -n --daemonize=no --exit-idle-time=-1 --use-pid-file=no \
  -L "module-native-protocol-unix socket=$ROOT/run/sound auth-anonymous=1" \
  -L "module-null-sink sink_name=speakers" \
  -L "module-null-sink sink_name=voice" \
  -L "module-remap-source source_name=microphone master=voice.monitor" 2>/dev/null &
STARTED+=($!)
for _ in $(seq 50); do pactl info >/dev/null 2>&1 && break; sleep .1; done
pactl set-default-sink speakers
pactl set-default-source microphone
export RAMBLE_ROOT="$ROOT"
"$PYTHON" "$WALK" "$APP" "$SPEECH" "$ROOT"
