A pill is pressed: it does one thing, at once.

- **Ink** is for the one thing a page is for. A page has one, or none.
- **Soft** is for everything else that is worth a button. Two or three beside an ink one are enough: what is left goes behind three dots.
- **Quiet** has no ground until the pointer is on it. It is for the way out, such as Cancel or Done, and for signs in a row.
- Say what happens in one or two words: Copy, Continue, Teach it my voice. No "OK" and no "Submit".
- A round pill holds a sign and no word, so `title` is its name for a pointer and a screen reader. Use one only where the sign is known: play, pause, close, three dots.
- What deletes is written in danger. It asks first only when nothing can bring it back; otherwise it does it and offers Undo.
- Under the pointer it is one step darker. Pressed it goes down by one point. It never grows by our doing.
- On the Mac an ink or a soft pill that stands free on a page is glass, and answers the pointer and the press as the Mac's own buttons do. In a row, a card, a form, the dock and everything else that floats it lies flat (`pillsLieFlat`). A quiet one is always flat.

```js
pill({ label: "Copy", kind: "ink", does: "copy", act: () => copy(text) })
pill({ icon: "il-close", title: "Close", kind: "quiet", does: "close", act: close })
```

```swift
Button(L10n.tr("Copy")) { copy() }.buttonStyle(.pill(.ink))
Group { … }.environment(\.pillsLieFlat, true)
Button(role: .destructive) { delete() } label: { Text(L10n.tr("Delete")) }.buttonStyle(.pill)
MoreMenu { Button(L10n.tr("Delete"), role: .destructive) { delete() } }
```

## In code

| Where | Name | File |
| --- | --- | --- |
| Windows, Linux | `pill`, `copyPill`, `peekPill`, `morePill` | `apps/desktop/ui/window/controls.js` |
| Mac | `PillButtonStyle`, `MoreMenu` | `apps/macos/OpenRamble/UI/Window/WindowControls.swift` |
| Mac, its glass | `floats`, `pillsLieFlat` | `apps/macos/OpenRamble/UI/Floating.swift` |
| iPhone | `InkButtonStyle`, `SoftButtonStyle`, `QuietButtonStyle`, `IconBlockStyle` | `apps/ios/OpenRamble/UI/Blocks.swift` |
| Android | `InkButton`, `SoftButton`, `QuietButton`, `DangerButton`, `IconBlock` | `apps/android/app/src/main/java/com/waiwai/openramble/ui/components/Blocks.kt` |
