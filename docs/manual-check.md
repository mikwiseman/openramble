# Manual application verification

Use an installed, notarized build for these checks. Automated tests cover the
logic; this list covers macOS permissions and interaction with other apps.

Record each row as pass, fail, blocked, or not applicable; never infer a pass
from an automated test. Restore every system setting and clipboard value changed
for the check.

1. Launch Ramble from Finder on a Mac that never had it, and confirm its window
   opens on "Talk instead of typing." Go through the first steps with the
   keyboard alone: say hello, let Ramble type, say a sentence, whisper one.
   Press Escape while you say the first sentence: only the sentence goes, the
   page stays. Close it with the cross while something is missing: Home asks
   for that. "Not now" passes over one step, and "Finish setup…" in the menu
   opens the list of what is missing. With a microphone that opens slowly, such
   as AirPods, the page asks you to speak only once it hears you.
2. Grant Microphone and Accessibility access. Confirm the state refreshes after
   returning from System Settings and the app never requests Input Monitoring.
3. Download the model, cancel and resume once, then restart the app. Confirm
   it remains ready and recognition still works with Wi-Fi off.
4. Check Welcome, Home, Settings with its four doors, the menu, permission
   errors, model progress/errors, an empty/populated dictionary, and the
   recovery menu in light and dark appearances at the smallest supported
   display scale, with the window wide and at its narrowest. Repeat
   at 200%/the largest macOS Text Size and confirm content remains reachable
   without clipped labels or controls.
5. Repeat the transient HUD check with Reduce Motion, Reduce Transparency, and
   Increase Contrast enabled. Confirm recording is identifiable without color
   and with "Show words while I talk" off, no dictated words appear while
   you speak. Turn it on and check that any live words on the panel stay
   out of screen captures. Turn it off again. With VoiceOver on, check for
   a tone when the microphone opens and no announcements from Ramble while
   it is open. With the speech model ready, listen for "Writing it down"
   only if transcription lasts half a second or more. Check that an error
   ending a take, such as unplugging the microphone, is spoken once after
   the microphone closes. Start the next take while a notice is still
   showing and confirm it still gets its tone. Click through the listening
   panel away from its controls and confirm the app below gets the click.
   Let an identical warning auto-hide twice and confirm VoiceOver announces
   both impressions.
6. Dictate short, long, Russian, English, mixed-language, punctuation, technical
   vocabulary, silence, and immediate-release samples into TextEdit, Safari, and
   a code editor using hold-to-talk. Confirm the compact HUD disappears as soon
   as insertion starts; a successful paste must not leave a banner behind. In
   the dictionary form, confirm Return submits a populated pair and does not add
   an empty or half-filled replacement. Add an English product name the model
   misspells, say it in an English sentence, and confirm it is written as
   taught; delete the entry and confirm the same sentence reads as before.
   Teach "мой гитхаб" as a shortcut for a link and say it in a Russian sentence:
   the link stands there, also when Ramble hears "мой GitHub". Change the
   shortcut and say the new one right away, then do the same on an iPhone and an
   Android phone after opening the keyboard again.
   Say a long sentence, let go, and at once hold the key again and say another
   one: the panel shows the second take listening, no word of it is missing, and
   both texts stand in order once the key is up. Do it again with another app
   brought to the front in between: each text lands in its own app. Do it a
   third time and press Escape during the second: only the first text lands.
7. Choose Small in Settings → Advanced → Size of the dictation window. Turn
   off "Show words while I talk" and "Finish when I stop talking". Use a key
   different from the last hands-free key, for example Right Option. Keep the
   pointer away. Double-press to start hands-free, speak, then press once to
   stop. The first time the key appears beside the moving lines. Start again
   with the same key and check for the lines alone.
   Rest the pointer on the panel. It grows and shows the finishing key and any
   switches ready to use. Keep talking past ten seconds and check for the clock
   beside the key. A click beside a switch reaches the app below. Move away
   and check that the panel shrinks. Repeat in Tiny at the bottom of the
   screen. The size change alone must not repeat the key hint. Switch to a
   different key and check that the new hint appears once.
   Choose With details. Check for the key on two hands-free takes. Then hold
   the key and check that Listening gives way to the clock after ten seconds,
   with no finishing key. Restore Small and Right Command.
   Confirm Escape and a conflicting shortcut cancel without inserting text.
   Hold the hotkey and press C right away (a shortcut such as ⌘C): nothing is
   inserted. In an empty TextEdit document, hold it, speak for a second or
   two, press Down Arrow, keep talking and release: the whole take is
   inserted, including the words after the key. The key is not swallowed:
   under Right Command it reaches the app as ⌘↓, which an empty document has
   nowhere to act on, and in any other field a late chord (⌘A, ⌘↓) acts
   before the paste lands.
   Turn off Only me and Read my lips. Use a microphone with a readable input
   level. Set it to zero and hold the key for two seconds of silence. Check
   for "Too quiet to hear." and "Turn it up". With a silent input whose
   level Ramble cannot read, expect "No sound from" and the device name
   if known. Neither silent take should appear in the list.
   Restore the volume and enable history. Hold the key for two seconds and
   make a clear sound without words. For a saved take with no words and no
   low-volume warning, check for "Nothing recognized. The recording is in
   Ramble." once. Its page plays the sound and offers "Transcribe again"
   and Delete, with no Copy.
8. Switch focus during transcription and verify insertion returns to the field
   where dictation began, and that the window you went to is in front again.
   Cover rich text, a multiline field, an empty field, a secure field, a second
   window of the same app, and a destination that rejects paste.
   With two displays, repeat while the keyboard focus and pointer are on different
   screens; verify insertion still targets the original field and the HUD stays
   visible without stealing focus.
   Open a Spotlight or Raycast panel over a terminal, end a take with
   "Send it.", and confirm both the text and Return reach the panel, never the
   terminal behind it. With the Dvorak and Turkish F layouts selected, confirm
   a dictation pastes rather than typing ⌘K or copying.
   Dictate with no text field focused (Finder's desktop) and confirm the
   panel says "Copied. Press ⌘V to paste." within three seconds, shows the
   words behind the eye, and that ⌘V pastes them into the next
   field you click. Home says why. The panel leaves by itself, and stays while the pointer
   rests on it. Repeat, and hold the key while the panel shows: the panel goes at once and
   does not come back, a new take starts and the earlier words are in the list.
   With **Only me** on, let somebody else say a sentence: "That didn’t sound like you." stands
   there for four seconds, with nothing to press. Nothing is pasted, and ⌃⌘V still pastes your
   own last dictation.
   With Terminal's Secure Keyboard Entry on, dictate into Terminal and into
   another app: the words paste as usual, and ⌃⌘V pastes the last take. Still
   protected, dictate with no text field focused: the words are copied, Home
   names Terminal, your own ⌘V pastes, and the panel does not appear in
   a screenshot while it shows the words.
9. Confirm clipboard text, rich content, files, and multiple items are restored
   after insertion and do not appear on another device through Universal
   Clipboard. Verify password-manager values, lazy file promises, and content
   above 16 MiB use the safe Copy/Retry recovery instead.
10. Force capture, transcription, insertion, and kill/relaunch failures. Verify
    uninserted recognized text is copied, shows on the panel and is in the
    menu as "Paste last dictation"; retained voice is
    disclosed once and appears as `Recovered Recordings (N)…`, which opens the
    exact Finder folder for Preview/Delete. Verify the count, explicit Finder
    deletion, seven-day/count/size expiry, and bounded-background removal of
    ordinary successful audio. The app must not transcribe retained voice in the
    background. Inject a delete-intent storage failure and confirm automatic
    recovery fails closed: ambiguous WAVs remain byte-for-byte untouched and
    the idle menu persistently offers `Recovery is off: show files…` rather than
    importing or deleting them.
11. Enable correction learning, correct an inserted term in the same field, and
    verify the learned replacement. Disable the setting and confirm the field is
    no longer re-read. Add and delete a personal replacement using keyboard and
    VoiceOver, then confirm it survives relaunch.
12. In Settings → Advanced, press Check now beside Version and verify that Sparkle
    offers the latest English release from
    `https://mikwiseman.github.io/openramble/appcast.xml`. Turn Look for updates
    off and confirm scheduled network access stops.
12b. On Apple silicon, compare fresh installs in separate test accounts
    when both builds are available. In Settings → Advanced, Try new things
    early starts off in a normal build and on in a manually installed early
    build. Turn it off and reopen the early build. It must stay off.
    Where Aim the microphones at me is available, check that it keeps its
    own setting when you turn early access off. On a MacBook that never
    touched it, it is on exactly while Only me is on. Turn it off by hand,
    then Only me off and on again. It must stay off.
13. Press ⌃⌘R for the first time on a build that has never asked. Confirm the
    window opens and "Ready to record" appears once over the Record button.
    Cancel records nothing and it is asked again; Continue starts, macOS then
    shows Ramble's own System Audio Recording prompt with the string from
    `project.yml`, and the recording starts whichever button is pressed there.
    Confirm the question never appears again. The Record button and ⌘N record
    the microphone alone and never ask.
13a. With a fresh setup, finish a voice note with the window in front. Check
    that “You can record the screen too” appears above Record. Hover to keep
    the line, then click it. The screen choices open and nothing starts.
    Cancel, quit and reopen. The next voice note should bring no hint.
    Repeat with the first note saved in the background. The line should wait
    for the window and never appear while recording. Opening the screen
    choices first should skip it altogether.
13b. Click the screen sign beside Record and check the same page opens.
    Check its name with VoiceOver. Right-click Record in the smallest window
    with the list hidden and check that the same choices are available.
    The menu bar icon should show the chosen screen shortcut just below
    Record. While recording or paused, check for one Stop and neither start.
14. Record a meeting with ⌃⌘R on built-in speakers with something playing.
    Confirm the other side is transcribed as Others and that the same words do not also
    appear as You. Repeat on headphones and confirm both sides are attributed
    with nothing suppressed.
15. Record with the output on AirPods or AirPlay, the case where a tap returns
    silence. Confirm the warning on the page of the recording and, with another
    page open, over the Record button, the menu-bar badge, and the VoiceOver
    announcement after a minute; the recording must continue and file as
    degraded rather than stop.
15b. Join a Zoom, Meet, Teams or FaceTime call, then start a recording. Confirm
    no warning stands over the words while you speak and that the finished
    file has your voice on the left. If another app has exclusive microphone
    access, confirm the warning says your microphone isn't being captured, the
    menu line says "not your microphone", and the filed recording carries that
    note — rather than a healthy-looking file of only the other side.
16. Deny System Audio Recording, then grant it in System Settings while the app
    runs. Confirm the app says a relaunch is needed rather than claiming to
    capture, and that it captures after relaunching. On macOS 14.0 or 14.1
    confirm the app says system audio needs 14.2 and records the microphone.
17. Record for ninety minutes. Confirm memory stays flat, disk grows at about
    230 MB an hour, the transcript keeps up or says how far behind it is, and
    that dictating mid-recording wins the engine without stopping the recording.
18. Save a transcript and an audio file from a finished recording. Confirm the
    names come from the recording's title, that the m4a plays in QuickTime with
    you on the left and the other side on the right, that a degraded recording
    says so inside the Markdown, and that cancelling a long export leaves no
    file behind. Share… opens the system's share menu with the transcript.
    All of it stands under Share on the page of the recording. Choose "Web page
    with words and sound": one HTML file appears in Downloads and opens in the
    browser. With Wi-Fi off it still shows the words and plays the sound.
19. Force-quit during a recording. Confirm the next launch repairs the file,
    publishes it as recovered, plays it, and transcribes the untranscribed tail.
    Repeat with Command-Q and confirm the dialog and a sealed, playable file.
20. Hebrew. On a Mac without a Hebrew keyboard, confirm Settings → Advanced has a
    Hebrew row and Welcome shows nothing about Hebrew. Download it, cancel and
    resume once, and confirm dictation in another language keeps working
    meanwhile. Confirm the row then says to add the Hebrew keyboard, and that
    Keyboard settings… opens the Keyboard pane of System Settings. Add the
    Hebrew keyboard there and confirm the row no longer asks for it without a
    relaunch. With the model installed, run `openramble <a Hebrew file>
    --hebrew` and confirm Hebrew text.
20b. On a Mac that supports Only me, open Help → What’s New in Ramble
    with the app in English. Use More if needed and find the café test
    under Only me. Switch the app language to Hebrew and open the sheet
    again. Even with all rows shown, the café test should be absent.
    Check that the voice note shortcut still reads ⌘N from left to right.
21. Importing a file. Drop an M4A on the window: it dims and says "Drop to
    transcribe", the file appears as a recording under its own name and plays
    at once, and its words arrive with a progress line. No paragraph is
    labelled You. Right-click Record, choose From a file…, and select
    an MP4 and an Ogg voice note together: the first is shown and transcribed,
    the second says "Waiting its turn." Dictate while a long file is being
    transcribed: the dictation lands as fast as usual and the file's line says
    it is paused. Start a recording during an import: both carry on. Quit
    during an import and relaunch: the transcript is finished without asking.
    Drop a PDF: a notice names the file and nothing is added. Move an import to
    the Trash while it is being transcribed: it stops. With the Hebrew model
    installed, an import asks which language the file is in, with the
    keyboard's language first, and a Hebrew file comes out in Hebrew while the
    keyboard is English. Without it, nothing is asked.
22. The menu and the shortcuts. At rest the seven rows are Copy last
    dictation, Record, Record the screen…, the microphone, Only me, Open Ramble
    and Quit. Read my lips appears where available. After a dictation that
    could not be pasted the menu also has "Paste last
    dictation" with ⌃⌘V in the shortcut column: a click pastes it into the app
    in front, and with Option held it reads "Copy last dictation". Open Ramble shows no shortcut, and ⌘, and ⌘Q work
    with the window in front.
    In the window, without a click first: the arrows move the choice in the
    list, Space plays it, ⌘C copies it. After Return on a recording, a new name
    and Return, the arrows still work. ⌘N starts a voice note like the Record
    button; ⌘N again shows it and stops nothing. ⌘M puts the window away,
    during a recording too. ⌘F puts the caret into the search, also with the
    list hidden and also a second time; ⌘O asks for a file. ⌘1 opens Home and
    ⌘2 the dictionary. ⌃⌘S hides the list and brings it back. With Settings open, and with the window closed, ⌘N, ⌘F
    and ⌘O do the same. Do it once with the Russian keyboard on. On a finished
    recording, ⌃⌘M marks the moment that plays; with nothing recording and
    another app in front it says so.
    In Xcode or a browser, press ⌃⌘R. If "Ready to record" appears, check
    that recording waits for Continue. Check that the recording starts and
    the app in front does nothing. Press ⌃⇧⌘R to stop. Press ⌃⇧⌘R again
    and check that the screen recording choices open without starting a
    recording. With permissions granted and a screen selected, press
    Return to start, then ⌃⌘R to stop. With Terminal's
    Secure Keyboard Entry on, confirm ⌃⌘R still starts and stops a recording.
    In Settings → Shortcuts, set Record the screen to the chord Record uses and
    confirm it is refused by name; clear the one of Record and confirm its menu
    row shows no shortcut. ⌘C there is refused too, and no dictation begins while the field
    waits. Right after a dictation, while its words are still being written,
    press the dictation key and Return: the words still arrive. With the screen
    choices open behind another window, ⌃⇧⌘R brings them back. With the
    keyboard on Hebrew, dictate a Hebrew sentence and confirm Hebrew text lands
    right to left; switch to an English keyboard and confirm the next take is
    English. Switch keyboards during a take and during a recording and confirm
    neither changes language halfway. Remove Hebrew and confirm it asks first
    and that other dictation still works. Remove the Hebrew keyboard
    afterwards.
23. Your devices. In Settings → Privacy, choose Add a device beside My devices,
    and add this Mac on a second device in the same network. Confirm both show
    the same six digits and that answering No on one shares nothing. Pair them,
    add a word on one and find it on the other within a few seconds. Switch
    Wi-Fi off on one, add a word on both, switch it on again: both have both
    words. Click the name of the device beside My devices, choose Remove, and
    confirm the next word stays where it was added.
24. A question of an AI app. In Terminal, run
    `openramble listen --question "Green or blue?" --from "Claude Code"`. The
    question stands in the small window, the microphone stays closed, and a
    screenshot shows none of it. Tap the dictation key, say a few words and tap
    it again: the words stand in Terminal's output, nothing is pasted, and the
    window says who has the answer. Ask again and hold the key instead: that
    dictation goes into the app in front, and the question is back afterwards.
    Choose "Not now": the command says so and ends. Ask once more, tap, and
    press ⌃C in Terminal while you speak: the microphone closes, and what you
    said waits in the small window with Copy.

Do not attach recordings or dictated text to bug reports. Record only the app
version, macOS version, hardware, step number, and observed behavior.
