The reeds are the one picture that moves, and they always mean something real: how loud the microphone hears you.

- The voice is the wind. In a silence they stand almost still. They are never moved for show, and never by a made-up sound in the app.
- The red sun is up exactly while the microphone is open. It comes when sound flows, not when the button is pressed.
- When the person stops they lie down as a line of writing, in ink.
- Under Reduce Motion they stand still, and the size of the sun says how loud it is.
- There is one drawing. The web view has it in `reeds.js`; Swift and Kotlin are checked against it. The rules are in `design/motion/README.md`.

## In code

| Where | Name | File |
| --- | --- | --- |
| Windows, Linux, browser | `grow` | `apps/desktop/ui/field.js` |
| Windows, Linux, browser, the drawing | `plant`, `step`, `draw` | `apps/desktop/ui/reeds.js` |
| Windows, Linux, at the foot of a page | `reedFoot` | `apps/desktop/ui/window/reed-foot.js` |
| Mac, iPhone | `ReedsView` | `design/ReedsView.swift` |
| Android | `Reeds`, `QuietReeds` | `apps/android/app/src/main/java/com/waiwai/openramble/ui/components/Reeds.kt` |
