# OpenRamble for iPhone: proposal, 1 December 2026

The iPhone app should do one thing better than any other app. You talk, the words appear on the page while you talk, and they are ready in whatever app you go to next. Nothing leaves the phone.

## What people do with local dictation on a phone

- **Say something into another app.** A message, an e-mail, a search.
- **Think out loud and keep it.** A note, an idea on a walk, a lecture, a meeting.
- **Read something that was spoken.** A voice message from Telegram or WhatsApp, a memo, any audio file.

## What I am building now

None of the following adds network use, so none of it waits for a decision.

- **A page that is written while you speak.** At each breath the words you said appear. A long recording is written piece by piece, so stopping an hour of speech leaves a few seconds of work, not minutes.
- **The sound behind every word.** Play a take and the words darken as they are spoken. Tap a word to hear it again.
- **A library at your thumb.** Search, write a take again, share it. All controls sit in one group at the bottom, and the page holds only your words.
- **The Mac's cleanup, with your own words.** Clean Verbatim and written addresses already run. The dictionary is new on the phone and reads the file the Mac exports.
- **Voice messages.** iOS 18.4 and later reads Ogg Opus, the format Telegram and WhatsApp share, so "Open in OpenRamble" turns a voice message into text.

The Action button, Control Center, the Lock Screen, the Dynamic Island, Siri and Shortcuts already start a take, and they stay.

## Decisions for you

### 1. Synchronization with the Mac

| Option | What moves | Network use in our code | Privacy text |
|---|---|---|---|
| None | Nothing | None | No change |
| One take by hand | The take you choose, by AirDrop from the share sheet, or by the clipboard your Apple devices share | None. Apple's system carries it | One sentence changes if the shared clipboard is allowed |
| Direct sync on your Wi-Fi | All takes and the dictionary, device to device, no server | A new network area in both apps, plus the Local Network permission and pairing | New paragraphs and a wider gate for Mac and iPhone |
| iCloud | Everything, stored on Apple's servers | CloudKit, which the gate forbids by name | "Nothing you say leaves this iPhone" stops being true |

I recommend "one take by hand". AirDrop already works, and this pull request adds the dictionary file in both directions. The one thing that needs your yes is a switch, off by default, that copies a take to the clipboard your Mac shares, so you speak on the phone and press ⌘V on the Mac. I would not build library sync now. No competitor syncs history. Wispr Flow and Spokenly sync only the dictionary, through accounts, and Superwhisper syncs nothing.

### 2. A keyboard that types your speech into any app

iOS gives a keyboard no microphone. Since 19 November 2026 Wispr Flow and Raycast record inside the keyboard through a hidden web view, which Apple may still reject. Our engine needs about 150 MB, more than a keyboard may use, so recognition must stay in the app. The design that fits OpenRamble is a keyboard that asks the app to listen for a few minutes and types the words at the cursor. It needs "Allow Full Access", and iOS warns about that switch even though the keyboard would have no network code. I recommend building it as the next pull request, after the first run on a real iPhone.

### 3. Hebrew

Hebrew needs its own model, a second download of 741 MB, and nobody has measured it on the iPhone's engine. Say if you want it, and I will measure before building.

## What only you can do

- Run the app on a real iPhone. Every number so far is from the Simulator.
- Set the development team, and register the App IDs `is.waiwai.dictation` and `is.waiwai.dictation.widgets`.
- Create the App Store record and the first TestFlight build.
