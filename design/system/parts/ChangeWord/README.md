An underlined word is changed: it shows what is so now, and a click opens what it can be instead.

- Write the value as a word of the sentence or of the row, never as a code: "right Ctrl", "only you", "forever".
- It opens a menu of what is possible, with a tick at what is so now. It takes effect at once, without Save.
- Use it for one choice out of a few. For on or off use a switch. For many words use a page.
- A name that a person or a device gave is marked as such (`isName`), so that it reads in its own direction.
- The line is edge, and ink under the pointer or while the menu is open. Two pixels in a large sentence, one and a half in a row.

```js
choiceWord({ name: "Keep my dictations", does: "keep", options: [{ id: "forever", label: "Forever" }, { id: "month", label: "For a month" }], choice, choose })
```

```swift
ChoiceWord(name: Setting.keep.title, options: Retention.allCases, choice: $retention) { $0.title }
```

## In code

| Where | Name | File |
| --- | --- | --- |
| Windows, Linux | `changeWord`, `choiceWord` | `apps/desktop/ui/window/controls.js` |
| Mac | `ChangeWord`, `ChoiceWord` | `apps/macos/OpenRamble/UI/Window/WindowControls.swift` |
| Mac, in the sentence on Home | `SentenceWord` | `apps/macos/OpenRamble/UI/Window/SentenceView.swift` |
