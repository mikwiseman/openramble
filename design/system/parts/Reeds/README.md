The reeds are the one picture that moves, and they always mean something real: how loud the microphone hears you. They stand in the dictation window while Ramble listens, and as the same small sign on a page that listens by itself. They are nowhere else.

- The voice is the wind. In a silence they stand almost still. They are never moved for show, and never by a made-up sound in the app.
- They are red exactly while the microphone is open: from the moment sound flows, not when the button is pressed. Where there is a sun beside them, it is up for as long.
- When the person stops they go, and three plain dots say that Ramble writes. Windows, Linux and the phones still lay them down as a line of writing, until each is next worked on.
- Under Reduce Motion they stand still.
- There is one drawing. The web view has it in `reeds.js`; Swift and Kotlin are checked against it. The rules are in `design/motion/README.md`.

## In code

| Where | Name | File |
| --- | --- | --- |
| Windows, Linux, browser | `grow` | `apps/desktop/ui/field.js` |
| Windows, Linux, browser, the drawing | `plant`, `step`, `draw` | `apps/desktop/ui/reeds.js` |
| Windows, Linux, at the foot of a page | `reedFoot` | `apps/desktop/ui/window/reed-foot.js` |
| Mac, iPhone | `ReedsView` | `design/ReedsView.swift` |
| Mac, the small sign | `ListeningSign`, `GrassSign` | `apps/macos/OpenRamble/UI/ListeningSign.swift` |
| Android | `Reeds`, `QuietReeds` | `apps/android/app/src/main/java/com/waiwai/openramble/ui/components/Reeds.kt` |
