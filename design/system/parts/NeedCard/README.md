The card on Home is the one place where Ramble asks for something: a sentence, and the button that helps.

- There is one card at a time, the most urgent first. When it is done it goes by itself, and Home is calm again.
- A feature that needs something from the person (a permission, a download, a new voice) adds a kind of need here. It does not open a window, and it puts no dot on anything.
- The sentence is large and says what is missing for the person: "Download the speech model to start dictating."
- "Not now" stays away for as long as nothing changes.
- On the Mac it is a quiet block like the two cards under the sentence. Its buttons are glass, because they stand on the page.

## In code

| Where | Name | File |
| --- | --- | --- |
| Windows, Linux | `needCard` | `apps/desktop/ui/window/needs.js` |
| Windows, Linux, which one comes first | `needs` | `apps/desktop/ui/window/needs.mjs` |
| Mac | `NeedCard` | `apps/macos/OpenRamble/UI/Window/NeedsYou.swift` |
