A field is a well to write in, with room round the words.

- It says what belongs in it while it is empty. Nothing stands over it, and no star says that it must be filled.
- On the Mac it is a pane of light paper, because the desk shines through the pages that have one.
- 44 high, corners of 12, one line. For more words use `textarea` with the same class.
- What is written is kept when the person leaves it or presses Enter. Escape gives back what was there.
- With the keyboard in it, the ink ring lies close round it. With more contrast it has an edge all the time.
- What stands in an empty field is paler than what somebody wrote. macOS 26 writes both alike, so every field of the Mac app, also one without a well, takes `PaleHint`.

```js
well({ name: "You say", placeholder: "saint exupery", does: "spoken" })
```

```swift
WellField(title: L10n.tr("You say"), text: $spoken)
```

## In code

| Where | Name | File |
| --- | --- | --- |
| Windows, Linux | `well` | `apps/desktop/ui/window/controls.js` |
| Mac | `WellField`, `PaleHint`, `ContrastEdge` | `apps/macos/OpenRamble/UI/Window/WindowControls.swift` |
| iPhone | `FieldBlock` | `apps/ios/OpenRamble/UI/Blocks.swift` |
| Android | `FieldBlock` | `apps/android/app/src/main/java/com/waiwai/openramble/ui/components/Blocks.kt` |
