The key of the keyboard is drawn as a key, with its name on it, wherever a sentence speaks of it.

- It is a picture and not a button. The one on Home can be pressed: it goes down with the real key.
- On the Mac it lies flat: one fine edge, corners of 8, and it sinks one point while the real key is down.
- Beside it stands what it does, as one sentence with a place for the key: "⌘ to finish". `KeyHint` on the Mac.
- Name it with its side in the language in use: "right Ctrl", "fn".
- In a menu, and in Record, a shortcut is written small in caption, without a cap.

## In code

| Where | Name | File |
| --- | --- | --- |
| Windows, Linux | `keyCap` | `apps/desktop/ui/window/controls.js` |
| Windows, Linux, on Home | `homeKey` | `apps/desktop/ui/window/home-key.js` |
| Mac | `KeyCap` | `apps/macos/OpenRamble/UI/Blocks.swift` |
| Mac, with what it does | `KeyHint` | `apps/macos/OpenRamble/UI/Blocks.swift` |
| Mac, on Home | `KeyWord` | `apps/macos/OpenRamble/UI/Window/HomeKey.swift` |
