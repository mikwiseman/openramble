# A window of its own with one text field. Every change goes to a file.
import sys, time
import gi
gi.require_version("Gtk", "3.0")
from gi.repository import GLib, Gtk
title, path, busy = sys.argv[1], sys.argv[2], len(sys.argv) > 3
view = Gtk.TextView()
def write(*_):
    b = view.get_buffer(); open(path, "w").write(b.get_text(*b.get_bounds(), True))
view.get_buffer().connect("changed", write); write()
window = Gtk.Window(title=title); window.set_default_size(500, 300); window.add(view); window.show_all()
window.connect("destroy", Gtk.main_quit)
if busy:  # Answers only every 120 ms, as an app that is loaded does.
    GLib.timeout_add(50, lambda: (time.sleep(0.12), True)[1])
Gtk.main()
