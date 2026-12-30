Home is one large sentence that says what Ramble does, and the words in it that can be changed are the settings.

On the Mac it is "Hold right ⌘, talk, let go.", all of it in ink, and only the key can be changed. Everything else Ramble arranges by itself, but for two choices that are the person's own: **Only me** and **Read my lips**. Each is a card under the sentence.

- The sentence keeps to one line: where a language is longer, it gets up to 15% smaller. What is longer than that breaks into lines of one length.
- The whole card is the switch. A small picture made of strokes shows what it does, and one line says it. The name and the switch stand in one line.
- At the foot of a card stands one more thing, at the same height in both: under **Only me** what to say to turn it by voice, under **Read my lips** **Try it**. A foot that has nothing to say takes no room.
- Under the cards stand the numbers, and before there are any, "Ramble types where your cursor is, in any app."
- One click brings everything that it needs. What costs something, a camera or a download, is said once before it happens, with **Turn on** and **Not now**.
- When something is missing, the card says the one thing that helps, with its button.
- What Ramble noticed in a dictation and could do better, such as a whisper it doesn't know yet, stands as one quiet line with one button under the sentence. There is one at a time, and whoever sees it and dictates on has answered.
- In a low window the pictures give way, and the switches stay.

On every platform:

- The sentence is always true: it names the key that works now, the microphone that hears now and whose voice is written now.
- With several words to change, those are ink with a line under them and the rest is caption, so the eye goes to what matters.
- A new daily choice may become a word here, but only if people change it every day. There is room for three, on the Mac for one. Everything else is a row in Settings.
- The whole sentence is one text for the translators, with places for the words: never glue pieces together.

## In code

| Where | Name | File |
| --- | --- | --- |
| Windows, Linux | `homePage` | `apps/desktop/ui/window/home.js` |
| Mac | `HomeSentence`, `SentenceLine`, `SentenceWord` | `apps/macos/OpenRamble/UI/Window/SentenceView.swift` |
| Mac, the two cards | `HomeFacesView`, `ReedPictureView` | `apps/macos/OpenRamble/UI/Window/HomeFaces.swift`, `HomePictures.swift` |
