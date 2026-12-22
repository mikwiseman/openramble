#!/bin/bash
# "Speak here, write there", with the real Linux program: a known device sends
# a text, the person clicks Allow, and the words are in a real text field. Then
# the session is locked, as far as logind says, and nothing is written.
#
#   scripts/e2e-write-there.sh <openramble-desktop> [folder for pictures]
#
# It opens a screen and a text window of its own, in an empty home, and closes
# them again. The phone is a test of the desktop crate, which speaks the real
# protocol over the network of this machine. No voice model is needed. Needs
# what scripts/e2e-desktop.sh needs, without the sound, and xdotool.
set -euo pipefail

if [ $# -lt 1 ]; then sed -n '2,11p' "$0" | sed 's/^# \{0,1\}//'; exit 2; fi
APP=$(realpath "$1") PICTURES=${2:-}
REPO=$(realpath "$(dirname "$0")/..")
for tool in Xvfb openbox dbus-daemon xdotool; do
  command -v "$tool" >/dev/null || { echo "$tool is missing"; exit 2; }
done
PYTHON=
for one in python3 /usr/bin/python3 /usr/bin/python3.[0-9]*[0-9]; do
  if "$one" -c 'import Xlib; from gi.repository import Gtk' 2>/dev/null; then PYTHON=$one; break; fi
done
[ -n "$PYTHON" ] || { echo "python3-gi, gir1.2-gtk-3.0 or python3-xlib is missing"; exit 2; }
PHONE=$(cd "$REPO" && cargo test -p openramble-desktop --lib --no-run --message-format=json 2>/dev/null |
  "$PYTHON" -c 'import json, sys
print([row["executable"] for row in map(json.loads, sys.stdin) if row.get("executable")][-1])')

ROOT=$(mktemp -d)
STARTED=()
finish() {
  for pid in "${STARTED[@]}"; do kill "$pid" 2>/dev/null || true; done
  wait 2>/dev/null || true
  rm -rf "$ROOT"
}
trap finish EXIT
unset WAYLAND_DISPLAY
export HOME="$ROOT/home" XDG_RUNTIME_DIR="$ROOT/run" XDG_SESSION_TYPE=x11 LANG=en_US.UTF-8
export XDG_DATA_HOME="$HOME/.local/share" XDG_CONFIG_HOME="$HOME/.config" XDG_CACHE_HOME="$HOME/.cache"
export DBUS_SESSION_BUS_ADDRESS="unix:path=$ROOT/run/bus" LIBGL_ALWAYS_SOFTWARE=1
export DBUS_SYSTEM_BUS_ADDRESS=$DBUS_SESSION_BUS_ADDRESS
export RAMBLE_ROOT="$XDG_DATA_HOME/openramble"
export RAMBLE_FIRST="I’m still in the kitchen. Tell Pavel I’ll join in ten minutes." RAMBLE_SECOND=$' Ещё раз:\n14:30.\n'
mkdir -p "$XDG_RUNTIME_DIR" "$RAMBLE_ROOT"
chmod 700 "$XDG_RUNTIME_DIR"
Xvfb -displayfd 3 -screen 0 1280x860x24 -nolisten tcp 3>"$ROOT/display" 2>/dev/null &
STARTED+=($!)
for _ in $(seq 50); do [ -s "$ROOT/display" ] && break; sleep .1; done
DISPLAY=":$(cat "$ROOT/display")"
export DISPLAY
dbus-daemon --session --address="$DBUS_SESSION_BUS_ADDRESS" --nofork --nopidfile 2>/dev/null &
STARTED+=($!)
openbox >/dev/null 2>&1 &
STARTED+=($!)

"$PYTHON" - "$APP" "$PHONE" "$ROOT" "$PICTURES" <<'PY'
import os, subprocess, sys, threading, time

import gi

gi.require_version("Gtk", "3.0")
gi.require_version("Gdk", "3.0")
from gi.repository import Gdk, Gio, GLib, Gtk

app, phone, root, pictures = sys.argv[1:]
log = open(root + "/log", "ab")
typed = Gtk.TextView()
failed, heard, locks = [], [], []


def say(ok, what):
    print(("ok    " if ok else "FAIL  ") + what, flush=True)
    if not ok:
        failed.append(what)


def on_main(work):
    got, done = [], threading.Event()
    GLib.idle_add(lambda: (got.append(work()), done.set())[0] and False)
    done.wait(5)
    return got[0] if got else None


def text():
    return on_main(lambda: typed.get_buffer().get_text(*typed.get_buffer().get_bounds(), True))


def shoot(name):
    if pictures:
        screen = Gdk.get_default_root_window()
        on_main(lambda: Gdk.pixbuf_get_from_window(screen, 0, 0, 1280, 860).savev(f"{pictures}/{name}.png", "png", [], []))


def until(what, seconds=60):
    end = time.time() + seconds
    while time.time() < end:
        if what():
            return True
        time.sleep(0.05)
    return False


def block():
    """The capsule on the screen, as x, y, width, height."""
    seen = subprocess.run(
        ["xdotool", "search", "--onlyvisible", "--name", "^Ramble$", "getwindowgeometry", "--shell", "%@"],
        capture_output=True, text=True,
    ).stdout
    rows = [dict(line.split("=") for line in part.split()) for part in seen.split("WINDOW=")[1:] for part in ["WINDOW=" + part]]
    for row in rows:
        if int(row["WIDTH"]) < 600:
            return [int(row[key]) for key in ("X", "Y", "WIDTH", "HEIGHT")]


def walk():
    caller = subprocess.Popen(
        [phone, "--ignored", "--exact", "--nocapture", "devices::tests::a_phone_for_the_real_program"],
        stdout=subprocess.PIPE, stderr=log, text=True,
    )
    threading.Thread(target=lambda: [heard.append(line.strip()) for line in caller.stdout], daemon=True).start()
    told = lambda what: until(lambda: any(f"phone: {what}" in line for line in heard))
    say(told("added"), "the phone is known here")
    ramble = subprocess.Popen([app], stdout=log, stderr=log)
    time.sleep(5)
    # A first start opens Settings, because there is no voice model.
    on_main(lambda: window.present())
    subprocess.run(["xdotool", "search", "--name", "^Text$", "windowactivate", "--sync"])
    say(told("near"), "the phone finds the real program over Bonjour")
    say(told("asks"), "the phone hears that the person is asked")
    time.sleep(1.5)
    place = block()
    say(bool(place) and text() == "", f"the question is on the screen at {place}, and nothing is written")
    shoot("real-question")
    x, y, width, height = place
    # Allow is the first of the two buttons at the start of the last line.
    subprocess.run(["xdotool", "mousemove", str(x + 24 + 16 + 30), str(y + height - 24 - 16 - 16), "click", "1"])
    say(told("written"), "after one click the phone hears that it is written")
    first = os.environ["RAMBLE_FIRST"]
    say(until(lambda: text().startswith(first), 5), "exactly those words are in the text field")
    time.sleep(0.4)
    shoot("real-written")
    say(told("again"), "the second text needs no question")
    whole = first + "Ещё раз: 14:30."
    say(until(lambda: text() == whole, 5), f"one paragraph, and no Enter after it: {text()!r}")
    locks.append("now")
    open(os.environ["RAMBLE_ROOT"] + "/locked", "w").close()
    say(told("busy"), "while the screen is locked the phone hears that this is not the time")
    time.sleep(1)
    say(text() == whole, "and nothing is written")
    caller.wait(20)
    ramble.terminate()
    ramble.wait(20)
    logged = open(root + "/log", errors="replace").read()
    say("kitchen" not in logged and "14:30" not in logged, "no word is in the log")
    kept = subprocess.run(["grep", "-rl", "kitchen", os.environ["RAMBLE_ROOT"]], capture_output=True, text=True).stdout
    say(kept == "", "no word is in a file of this computer")


def run():
    try:
        walk()
    except Exception as error:
        say(False, f"the walk ended early: {error!r}, {heard}")
    GLib.idle_add(Gtk.main_quit)


# What logind says of the session.
session = "org.freedesktop.login1.Session"
hint = f'<node><interface name="{session}"><property name="LockedHint" type="b" access="read"/></interface></node>'
bus = Gio.bus_get_sync(Gio.BusType.SYSTEM)
bus.register_object(
    "/org/freedesktop/login1/session/auto", Gio.DBusNodeInfo.new_for_xml(hint).interfaces[0],
    None, lambda *_: GLib.Variant("b", bool(locks)), None,
)
Gio.bus_own_name_on_connection(bus, "org.freedesktop.login1", Gio.BusNameOwnerFlags.NONE, None, None)

window = Gtk.Window(title="Text")
window.set_default_size(700, 400)
window.add(typed)
window.show_all()
threading.Thread(target=run, daemon=True).start()
Gtk.main()
if failed:
    sys.stdout.write(open(root + "/log", errors="replace").read()[-2500:])
sys.exit(1 if failed else 0)
PY
