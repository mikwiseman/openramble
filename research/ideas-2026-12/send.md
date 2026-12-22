# Speak here, write there

A prototype from December 2026, on the branch `idea/send`. Nothing of it ships.

You talk into your phone while you walk around the room, and the words appear at the cursor of your computer. No account, no server, no internet: the two devices already know each other from Settings, Your devices.

## What it does

After a dictation, the phone shows one more action, **Write on Anna's laptop**, as long as a computer that can write is near. One line then says what became of the words: written, waiting on the other screen, not allowed there, not reached.

The first time, the computer asks: "Anna's phone wants to write here." **Allow** writes the words at the cursor, and later dictations need no question. For a moment the capsule says "From Anna's phone". Where no program takes the words, they wait in the capsule, like a dictation of the computer's own.

## How it is safe

Whoever holds the phone types on the computer. So:

- **Only a device you added.** The text is sealed with new keys for each conversation. Anybody else gets no answer.
- **Off until you say yes, on the computer, once for each device.** Only a click answers, never a key, and a click in the first 0.7 seconds does not count. A no is kept too. Settings has a switch for each device that has asked, and Forget takes the permission away.
- **Text only.** It is pasted, and no Enter follows. Line breaks and tabs become spaces, because a line break is Enter in a terminal. Control characters and signs that nobody sees are taken out. The computer does this itself, whatever the phone did.
- **10,000 characters at most**, and one text at a time.
- **Now or never.** If the phone gives up or leaves while the question is open, the question goes, and nothing is written later.
- **Never into a dictation.** While somebody dictates on the computer, the phone is told to try again.
- **Nothing is kept on the computer.** The words are in the history of the phone, and in no history, file or log of the computer. Words that wait are in memory only.

The core decides all of this (`core/ramble-sync/src/text.rs`, `circle.rs`), so every platform has the same rules. A computer says on the local network that it takes texts, with one letter in the Bonjour text. Version 0.66 does not say it, so it is never called with a text, and goes on sharing words and numbers as before.

## How it was tried

- `cargo test -p ramble-sync`: the rules, with two devices that have no network.
- `cargo test -p openramble-desktop devices`: two devices over real sockets. One sends, and the paste of the other one gets exactly that text.
- `scripts/e2e-write-there.sh`: the real Linux program finds the sender over Bonjour, a click allows it, and the words are in a real text field. The sender is a test that speaks the same protocol, not a phone.
- `DevicesTest.kt`: the phone's side with the real native library.

It has not been tried with a real phone, or on Windows.

## What is still missing

- **Mac:** the app opens the circle with `takes_texts()`, carries out `Effect::Type` with its own paste, and asks in its overlay. `ramble-ffi` needs one more parameter for that.
- **iPhone:** the same action after a dictation. The core is there; the page and one event are not.
- **Watch:** it reaches only the iPhone. The iPhone has to be the bridge, and iOS lets it reach the local network only while Ramble is on its screen. So a watch alone cannot do this yet.
- **Without a tap:** a mode in which every dictation goes to the computer, for walking around. Today it is one tap for each.
- **Keyboard and widget** of the phone do not send. Only the page of a dictation does.
- **Paragraphs:** a list arrives as one paragraph. Line breaks could stay where the program in front is surely no terminal.
- **Languages:** the texts are in English only. The tests that ask for all 26 languages fail on this branch, on purpose.

## What would have to change with it

- The promise in the release notes of 0.66, "Your dictations and recordings are never shared". It would be: "A dictation leaves your phone only when you send it to your own computer, over your own network." That is a new promise, and has to be said as news.
- `docs/privacy.md`: what passes between your own devices, what the devices are told ("Only the dictionary and the counts go to the devices you add yourself"), and that `devices.json` keeps the permission. `README.md`: the paragraph "Your own devices".
- `docs/sync.md`: "Your dictations, recordings and their sound are never part of it", what a device you added can do, what is open on the network (the new letter), what `devices.json` keeps (the permission), and the protocol (two new sealed frames).
- The note under Your devices, and the data safety form of Google Play and the privacy answers of the App Store, to be read again.
