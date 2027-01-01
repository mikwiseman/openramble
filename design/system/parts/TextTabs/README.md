A text tab shows the same thing another way, and changes nothing.

- Use it over words that can be read as said, tidied or as a list, and over an answer to ask the next question.
- Two to four of them, one word each. What is needed less often is behind three dots beside them.
- On the Mac they stand in one piece of glass, and the chosen one has a quiet block that slides to where it is pressed. In a sheet they lie flat. Elsewhere the chosen one is ink with a line under it and the others are caption, until each platform is next worked on.
- On Windows and Linux they also lead to a heading further down a long page, such as Settings. They never hide the rest of it.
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
| Mac | `TextTabs`, `TextTab` | `apps/macos/OpenRamble/UI/Window/WindowControls.swift` |
| iPhone | `Switcher` | `apps/ios/OpenRamble/UI/Blocks.swift` |
| Android | `BauspielSegment` | `apps/android/app/src/main/java/com/waiwai/openramble/ui/components/Blocks.kt` |
