#!/bin/bash
# The Linux desktop app, really running: hold the key, speak, let go, read.
#
#   scripts/e2e-desktop.sh <openramble-desktop> <models folder> [speech.wav]
#
# It opens a screen, a sound server and a text window of its own, in an empty
# home, and closes them again. It dictates twice, checks the typed text, the
# clipboard, History and the log. It looks at a second window before the words
# of the third dictation come. Then it kills the app while it records and looks
# whether the dictation comes back. It takes about a minute.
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

"$PYTHON" - "$APP" "$SPEECH" "$ROOT" <<'PY'
import json, os, re, signal, subprocess, sys, threading, time

import gi

gi.require_version("Gtk", "3.0")
from gi.repository import GdkX11, GLib, Gtk
from Xlib import XK, X, display
from Xlib.ext import xtest
from Xlib.protocol import event

app, speech, root = sys.argv[1:]
support = os.environ["XDG_DATA_HOME"] + "/openramble"
log = open(root + "/log", "ab")
screen = display.Display()
right_ctrl = screen.keysym_to_keycode(XK.XK_Control_R)
typed, other = Gtk.TextView(), Gtk.TextView()
numbers = {}
in_front = screen.intern_atom("_NET_ACTIVE_WINDOW")
failed = []


def say(ok, what):
    print(("ok    " if ok else "FAIL  ") + what, flush=True)
    if not ok:
        failed.append(what)


def key(down):
    xtest.fake_input(screen, X.KeyPress if down else X.KeyRelease, right_ctrl)
    screen.sync()


def start():
    return subprocess.Popen([app], stdout=log, stderr=log)


def look_at(view):
    # As a click in the taskbar does.
    to = screen.create_resource_object("window", numbers[view])
    ask = event.ClientMessage(window=to, client_type=in_front, data=(32, [2, X.CurrentTime, 0, 0, 0]))
    root = screen.screen().root
    root.send_event(ask, event_mask=X.SubstructureRedirectMask | X.SubstructureNotifyMask)
    return until(lambda: is_in_front(view), 5)


def is_in_front(view):
    now = screen.screen().root.get_full_property(in_front, X.AnyPropertyType)
    return bool(now) and now.value[0] == numbers[view]


def text(view=typed):
    got, done = [], threading.Event()

    def read():
        buffer = view.get_buffer()
        got.append(buffer.get_text(*buffer.get_bounds(), True))
        done.set()

    GLib.idle_add(read)
    done.wait(5)
    return got[0] if got else ""


def rows():
    try:
        return json.load(open(support + "/History/history.json"))
    except (OSError, ValueError):
        return []


def until(what, seconds):
    end = time.time() + seconds
    while time.time() < end:
        if what():
            return True
        time.sleep(0.05)
    return False


def clipboard():
    out = subprocess.run(["xclip", "-o", "-selection", "clipboard"], capture_output=True, text=True, timeout=5)
    return out.stdout


def walk():
    ramble = start()
    time.sleep(6)
    say(ramble.poll() is None, "it runs")
    subprocess.run(["xclip", "-selection", "clipboard"], input="mine", text=True, stdout=subprocess.DEVNULL)
    for turn in (1, 2):
        before = text()
        key(True)
        time.sleep(0.3)
        subprocess.run(["paplay", "--device=voice", speech], check=True)
        time.sleep(0.3)
        key(False)
        let_go = time.time()
        arrived = until(lambda: text() != before, 60)
        say(arrived, f"dictation {turn}: the words arrive ({time.time() - let_go:.1f} s after the key)")
        say(until(lambda: len(rows()) == turn, 5), f"dictation {turn}: History has it")
        time.sleep(1.5)
    say(clipboard() == "mine", "the clipboard is the person's again")

    look_at(typed)
    before = text()
    key(True)
    time.sleep(0.3)
    subprocess.run(["paplay", "--device=voice", speech], check=True)
    time.sleep(0.3)
    key(False)
    say(look_at(other), "the person looks at another window before the words come")
    say(until(lambda: text() != before, 60), "the words land in the window where the key went down")
    say(until(lambda: is_in_front(other), 5), "the person has the other window again")
    say(until(lambda: len(rows()) == 3, 5), "History has it")
    time.sleep(1.5)
    say(text(other) == "", "not a letter is in the other window")
    say(clipboard() == "mine", "the clipboard is the person's again")

    key(True)
    time.sleep(0.3)
    voice = subprocess.Popen(["paplay", "--device=voice", speech])
    time.sleep(3.5)
    ramble.send_signal(signal.SIGKILL)
    ramble.wait()
    key(False)
    voice.wait()
    time.sleep(1.5)
    ramble = start()
    back = until(lambda: len(rows()) == 4 and rows()[0].get("text"), 60)
    say(back, "killed while it recorded: the dictation is back, with words")
    ramble.terminate()
    ramble.wait(20)

    said = {w for row in rows() for w in re.findall(r"\w{6,}", row.get("text", "").lower())}
    logged = set(re.findall(r"\w{6,}", open(root + "/log", errors="replace").read().lower()))
    say(bool(said) and not said & logged, "no dictated word is in the log")


def run():
    try:
        walk()
    except Exception as error:
        say(False, f"the walk ended early: {error!r}")
    GLib.idle_add(Gtk.main_quit)


for title, view in (("Something to read", other), ("Text", typed)):
    window = Gtk.Window(title=title)
    window.set_default_size(700, 400)
    window.add(view)
    window.show_all()
    numbers[view] = GdkX11.X11Window.get_xid(window.get_window())
threading.Thread(target=run, daemon=True).start()
Gtk.main()
for child in (failed and [root + "/log"]) or []:
    sys.stdout.write(open(child, errors="replace").read()[-2000:])
sys.exit(1 if failed else 0)
PY
