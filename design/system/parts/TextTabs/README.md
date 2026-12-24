A text tab shows the same thing another way, and changes nothing.

- Use it over words that can be read as said, tidied or as a list, and over the list to see only recordings.
- Two to four of them, one word each. The chosen one is ink with a line under it, the others are caption.
- On a long page, such as Settings, they lead to a heading further down. They never hide the rest of it.
- Places are rows in the list and not tabs.

```js
textTabs({ name: "How the words look", options: [{ id: "said", label: "As said" }, { id: "list", label: "List" }], choice, choose })
```

```swift
TextTabs(name: name, options: Shape.allCases, choice: shape, title: \.title) { shape = $0 }
```

## In code

| Where | Name | File |
| --- | --- | --- |
| Windows, Linux | `textTabs` | `apps/desktop/ui/window/controls.js` |
| Mac | `TextTabs` | `apps/macos/OpenRamble/UI/Window/WindowControls.swift` |
| iPhone | `Switcher` | `apps/ios/OpenRamble/UI/Blocks.swift` |
| Android | `BauspielSegment` | `apps/android/app/src/main/java/com/waiwai/openramble/ui/components/Blocks.kt` |
