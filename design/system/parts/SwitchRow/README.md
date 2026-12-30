A switch is on or off, and a click anywhere on its row turns it.

- First ask whether the feature needs a switch at all. Most features here work by themselves, or show up only where they are needed.
- The name says what happens while it is on: "Pause music while I talk". Never a question, and never "Enable".
- A hint under it only where the name leaves something open. One sentence.
- It works at once. Where the computer refuses, the switch goes back and the row says why.
- On is an ink track with the knob at its end. On the Mac off is a grey track with a white knob of the same size, as in the Mac's own switch. In the dark that knob is grey, because white means on there. On Windows and Linux off is an empty track with an edge. The Mac app has one drawing for all its switches, because the system's own turns grey in a window that is not in front.
- Two states only. For three use a word that can be changed.

```js
turnRow({ id: "pauseMusic", title: "settings.pauseMusic", says: () => app.say.say("dictating.mediaAutoPauseNote"), isOn, turn })
```

```swift
SwitchRow(title: Setting.pauseMusic.title, hint: hint, isOn: $isOn)
```

## In code

| Where | Name | File |
| --- | --- | --- |
| Windows, Linux | `switchRow` | `apps/desktop/ui/window/controls.js` |
| Windows, Linux, in Settings | `turnRow` | `apps/desktop/ui/window/settings-rows.js` |
| Mac | `SwitchRow` | `apps/macos/OpenRamble/UI/Window/WindowControls.swift` |
| Mac, the switch itself | `BlockSwitchStyle` | `apps/macos/OpenRamble/UI/Blocks.swift` |
| Mac, only its picture, in two sizes | `SwitchFace` | `apps/macos/OpenRamble/UI/Blocks.swift` |
| Android | `BauspielSwitch` | `apps/android/app/src/main/java/com/waiwai/openramble/ui/components/Blocks.kt` |
