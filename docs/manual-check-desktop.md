# Manual verification — Windows and Linux

Use an installed package, not a `cargo run` build: half of what this list covers
is what installation and the operating system do to the app, and neither is
present in a development build.

Record each row as pass, fail, blocked, or not applicable; never infer a pass
from an automated test. Restore every system setting and clipboard value changed
for the check.

## Both platforms

1. Install from the package, launch, and confirm the tray icon appears and its
   menu opens. Close the window; dictation must keep working, because this is a
   tray application and a stray window close is not a quit.
2. On a machine with no model, confirm the welcome says so without colouring it
   as a fault, states the download size before asking for it, and downloads with
   visible progress. Leave the welcome and confirm that Home says the same. Cancel mid-download, confirm nothing is
   left behind, and download again to completion.
3. With the model installed, pull the network cable or disable Wi-Fi entirely
   and dictate. It must work: recognition is local, and this is the check that
   proves the claim in Settings, Privacy is true.
4. Hold the key, speak, release, and confirm the text lands in a plain text
   editor, a browser field, and a code editor. Then repeat while the target
   application is slow to accept a paste (a large document, a busy editor) and
   confirm nothing is lost.
   Look at another window before the words come, also with the first one in the
   taskbar: they land in the first, and yours is in front again. With the
   first one closed, the words wait.
5. Copy something of your own, dictate, and confirm your clipboard is back
   afterwards. Then copy something *during* the second after a dictation and
   confirm yours wins — the restore must never overwrite what a person did
   more recently than the dictation.
6. Copy an image, dictate, and confirm the image is not replaced by an empty
   clipboard. The dictation staying on the clipboard is recoverable; a
   destroyed image is not.
7. Hold the key and press a letter right away (the Ctrl+C shape). Confirm no
   text is inserted and no message appears: that was a shortcut, not a
   dictation. Then, in an empty plain text document, hold the key, speak for
   a second or two, press Down Arrow, keep talking and release: the whole take
   is inserted. The key is not swallowed: it reaches the app as Ctrl+Down,
   which an empty document has nowhere to act on, and in any other field a
   late chord acts before the paste lands.
8. Hold the dictation key while the *other* key of the same kind is also held,
   release only the dictation key, and confirm recording stops. This is the
   failure that leaves a microphone live forever, and it cannot be caught any
   other way from outside.
9. Tap the key and release it immediately without speaking. Nothing should
   appear and nothing should be said. Then hold it for two seconds in silence
   and confirm the app says the microphone gave nothing.
10. Quit from the tray while a dictation is being transcribed. The process must
    exit cleanly — no crash dialog, no report. The engine's threads are
    stopped on the way out, so this is the check for that.
11. Dictate into a password field and confirm the text does not appear in the
    system clipboard history afterwards.
12. In Settings, Privacy, choose Add a device beside My devices, here and on a
    second device in the same network. Confirm both show the same six digits. Pair them, add a
    word on one and find it on the other within a few seconds. Choose Forget
    and confirm the next word stays where it was added.
13. Make a page from a recording. One HTML file appears in Downloads. With the
    network off it still opens, shows the words and plays the sound.
14. Choose a microphone that is not the system's, in the tray menu and then in
    Settings: each shows the choice of the other. Dictate, and record in the
    window: that one hears both. Unplug it and dictate: the system's own hears,
    and Settings says so. Plug it in again: it hears without being chosen again.
15. Delete a dictation and a recording together. Both leave the list at once and
    Undo stands over the Record button. Press Ctrl+Z: both are back and chosen.
    Delete them again and wait ten seconds: Undo is gone, and so are their files
    in `History` and `Recordings`. Delete one more and quit from the tray within
    ten seconds: its files are gone too.
16. Click Record, speak, click Pause, wait half a minute, resume, mark a moment
    and stop. The clock stood still during the pause, the recording has no hole
    of silence, and the system shows no microphone in use while it is paused.
    Hold Record down and speak, then let go: it is paused.
17. Record with this computer's sound while something plays. The words are
    labelled You and Them. Double-click the recording in the list, write a name
    and press Enter: the name is there after the next start and in the search.
18. Make the window as narrow as it goes (620 pixels). The list lies over the
    page and its button opens and closes it. Walk through the list, Home, the
    dictionary and Settings with the keyboard alone, in light and in dark.

## Windows

19. Confirm the app does not open a console window at launch.
20. Open Clipboard History (Win+V) after a dictation and confirm the dictated
    text is absent. Then confirm it has not appeared on another device signed
    into the same Microsoft account — this is the promise the exclusion formats
    exist to keep, and it is the one that matters most.
21. Install over an existing version and confirm the model is not downloaded
    again.
22. Note the SmartScreen warning shown for an unsigned build and confirm the
    documented path past it still works.

## Linux

23. Check X11 and Wayland separately; they are different code paths and one
    passing says nothing about the other.
24. On Wayland, confirm that whatever cannot work is stated in the window
    rather than failing silently. A dictation tool that quietly does
    nothing is worse than one that says it cannot.
    On GNOME, press **Allow** and answer both windows, then dictate into the
    text editor and into the terminal: once letting go of Space first, once of
    Super first. Start Ramble again: nothing may be asked a second time.
25. Launch the AppImage on Ubuntu 22.04, the build baseline for the Linux
    packages. The AppImage needs the glibc version it was built against.
