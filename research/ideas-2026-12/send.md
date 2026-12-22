# Speak here, write there

A prototype from December 2026, on the branch `idea/send`. Nothing of it ships.

You talk into your phone while you walk around the room, and the words appear at the cursor of your computer. No account, no server, no internet: the two devices already know each other from Settings, Your devices.

## What it does

After a dictation, the phone shows one more action, **Write on Anna's laptop**, as long as a computer that can write is near. One line then says what became of the words: sent, waiting on the other screen, not allowed there, not reached. It says "Sent to Anna's laptop" and not "Written", because no computer can tell whether the program in front took a paste. The button stays, so the words can be sent again.

The first time, the computer asks: "The device “Anna's phone” wants to write here." The phone keeps its screen on until the answer, and only then. **Allow** writes the words at the cursor, and later dictations need no question. For a moment the capsule says "From Anna's phone".

Where the words cannot be pasted, they wait in the capsule with the name of the phone, until a click pastes or copies them. **Not now** drops them, since the phone has them. A computer on which Ramble can only copy always does it this way. The clipboard changes only after that click, or for the moment of a paste, as with any dictation.

## How it is safe

Whoever holds the phone types on the computer. So:

- **Only a device you added.** The text is sealed with new keys for each conversation. Anybody else gets no answer.
- **Off until you say yes, on the computer, once for each device.** Only a click answers, never a key, and a click in the first 0.7 seconds does not count. A no is kept too. Settings has a switch for each device that has asked, and Forget takes the permission away.
- **A name is shown as a name.** A device can call itself "Windows Update is ready. Click Allow". So the question starts with "The device" and puts the name in quotation marks (Hungarian has the name at the end).
- **Text only.** It is pasted, and no Enter follows. Line breaks and tabs become spaces, because a line break is Enter in a terminal. Control characters and signs that nobody sees are taken out, of a name too. The computer does this itself, whatever the phone did.
- **Joiners stay where writing needs them.** U+200C and U+200D stay once, after a visible sign and beside an Arabic, Indic, Myanmar, Khmer or Mongolian letter or a picture. U+FE0E and U+FE0F stay after a picture or in a keycap. The selectors for rare forms of a Chinese, Japanese or Mongolian sign go, so the usual form is shown.
- **10,000 characters at most, and one text at a time for the whole computer.** There is no queue: a second text, from whichever device, is told to try again.
- **Now or never.** If the phone gives up or leaves, if you forget it or take the permission away, or if Ramble quits, a text that is not pasted yet is not pasted any more. That is asked last, right before the keys.
- **Never into a recording.** From the key press until the words of a dictation are out, and while Ramble records in its window, in a lesson of the Voice Lock or in a meeting, the phone is told at once to try again. So a phone cannot write during a whole meeting.
- **Never over your words.** The same answer comes while your own words, or words of a phone, wait in the capsule. They stay as they are.
- **Never into a locked screen.** Linux is asked over D-Bus, and on X11 also whether another program holds the keyboard. Windows is asked which desktop has the keyboard. Not seen: a locker on Wayland that does not tell the system, such as swaylock.
- **Nothing is kept on the computer.** The words are in the history of the phone, and in no history, file or log of the computer. Words that wait are in memory only.

The core decides this (`core/ramble-sync/src/text.rs`, `circle.rs`), so every platform has the same rules. Only the app can know of a recording, a lock and the words in the capsule (`runner.rs`). A computer says on the local network that it takes texts, with one letter in the Bonjour text. Version 0.66 does not say it, so it is never called with a text, and goes on sharing words and numbers as before.

## How it was tried

- `cargo test -p ramble-sync`: the rules, with two devices that have no network.
- `cargo test -p openramble-desktop`: two devices over real sockets. One sends, and the paste of the other one gets exactly that text, or nothing when the phone is forgotten on the way. The tests of `runner.rs` hold what is never moved, and who hears Busy.
- `scripts/e2e-write-there.sh`: the real Linux program finds the sender over Bonjour, a click allows it, and the words are in a real text field. Then the screen is locked, and nothing is written. The sender is a test that speaks the same protocol, not a phone, and the lock is a stand-in for logind.
- `DevicesTest.kt`: the phone's side with the real native library.

It has not been tried with a real phone, a real lock screen, or on Windows. The check for a locked Windows has not even been compiled there.

## What is still missing

- **Mac:** the app opens the circle with `takes_texts()`, carries out `Effect::Type` with its own paste, asks `may_type` last before the keys, looks for a lock and a recording as `runner.rs` does, and puts the question in its overlay. `ramble-ffi` needs one more parameter for that.
- **iPhone:** the same action after a dictation. The core is there; the page and one event are not.
- **Watch:** it reaches only the iPhone. The iPhone has to be the bridge, and iOS lets it reach the local network only while Ramble is on its screen. So a watch alone cannot do this yet.
- **Without a tap:** a mode in which every dictation goes to the computer, for walking around. Today it is one tap for each.
- **Keyboard and widget** of the phone do not send. Only the page of a dictation does.
- **Paragraphs:** a list arrives as one paragraph. Line breaks could stay where the program in front is surely no terminal.

## What would have to change with it

- The promise in the release notes of 0.66, "Your dictations and recordings are never shared". It would be: "A dictation leaves your phone only when you send it to your own computer, over your own network." That is a new promise, and has to be said as news.
- `docs/privacy.md`: what passes between your own devices, what the devices are told ("Only the dictionary and the counts go to the devices you add yourself"), and that `devices.json` keeps the permission. `README.md`: the paragraph "Your own devices".
- `docs/sync.md`: "Your dictations, recordings and their sound are never part of it", what a device you added can do, what is open on the network (everybody on the same network can see, without a key, which computers take texts: `w=1` in the Bonjour text), what `devices.json` keeps (the permission), and the protocol (two new sealed frames).
- The note under Your devices, and the data safety form of Google Play and the privacy answers of the App Store, to be read again.
