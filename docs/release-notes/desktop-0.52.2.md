# OpenRamble for Windows and Linux 0.52.2

- Paste reliably on Windows with Russian and other non-Latin keyboard layouts and in classic Windows Console (`cmd.exe`).
- Keep dictated words in the waiting panel on Windows when the desktop or taskbar is focused and no text field is active.
- Prevent crashes on Ubuntu 22.04 and older X11 stacks by initializing Xlib thread support and keeping GTK window and tray updates on the main thread.
- Paste into Linux terminal emulators with `Ctrl+Shift+V`.
- Mark text copied from Settings History and restored after pasting as private so clipboard history and cloud sync skip it, and clear an originally empty clipboard instead of writing a blank entry.

OpenRamble marks temporary clipboard text as private. Clipboard managers such as Xfce Clipman can still retain it.
