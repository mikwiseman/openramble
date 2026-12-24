There are about a hundred signs in two cuts from one hand: Reed Line, drawn, for controls, and Reed Solid, filled, for states and small sizes.

- Take one that is here before drawing one. A sign stands beside a word, or alone only where everybody knows it.
- Line (`il-`) is 1.75 on a grid of 24, with round ends. It is shown at 18 in the window. Solid (`ic-`) is for play, pause, a flag that was set, and everything at 16.
- A sign has the colour of the words round it. It is never coloured, and it has no tile behind it.
- To add one: draw both cuts into `design/icons/signs` and `design/icons/signs/line`, name it in `design/icons/make.py`, and run that.

## In code

| Where | Name | File |
| --- | --- | --- |
| Windows, Linux | `sign` | `apps/desktop/ui/window/dom.js` |
| Mac | `ToolIcon` | `apps/macos/OpenRamble/UI/Blocks.swift` |
| iPhone | `ToolImage` | `apps/ios/OpenRamble/UI/Blocks.swift` |
| Android | `SignView` | `apps/android/app/src/main/java/com/waiwai/openramble/ui/components/Signs.kt` |
