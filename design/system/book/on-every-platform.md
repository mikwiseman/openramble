# On every platform

One design, drawn with what each platform has. The Mac is first: Windows and Linux follow it page by page, and the browser uses their files. The two layers, the dock and the pages from edge to edge are on the Mac now, and come to the others when each is next worked on. The phones share the colours, the type, the signs, the reeds and the words, and have a frame of their own.

| Platform | The frame | Glass | Its own |
| --- | --- | --- | --- |
| Mac | One window, the menu bar, the capsule | The system's, on what floats and under the list. Before macOS 26 solid, and the list has the system's own ground for a sidebar | Menus, questions, sheets and popovers are the system's |
| Windows | One window, the tray, the capsule | Windows 11 lets its own material through the ground. The sheet is solid | The system's title bar |
| Linux | One window, the tray, the capsule | None | The system's title bar |
| iPhone | Home with Record at the foot, History, the keyboard, widgets, the watch | The system's, on what floats. Before iOS 26 solid | The system's lists, sheets and switches |
| Android | The same, the keyboard and a tile | Drawn by us from Android 13, simpler or solid below | The system's sheets |
| Browser | One page | None | |

## Where a part is

The name in the code, and the file. A part without a name on a phone is the system's own control there.

<!-- parts -->

## Where the values are

- `design/tokens.json` holds the colours, the lines, the durations and the sizes of the phones. `python3 scripts/generate-tokens.py` writes them out for each platform: `Tokens.swift`, `BauspielTokens.kt` and `tokens.css`. In Swift they are `Bauspiel.Palette.ink`, in Kotlin `palette.ink`, in CSS `var(--ink)`.
- The type and the sizes of the window are in `WindowType.swift` for the Mac and at the top of `window/controls.css` for Windows and Linux. A test holds the two together.
- The reeds are drawn in `apps/desktop/ui/reeds.js`, `line.js` and `poster.js`, and the Swift and Kotlin versions are tested against them.
- The signs are in `design/icons/signs`, the six marks in `design/marks/states`.
- `Bauspiel` in names of types is the old name of the palette. It means nothing more.

## This design system

It is made from the code: `node design/system/make.mjs OUT` writes all of it. The previews are the shipping modules of the window on made-up words, so what works here works in the app. When the design changes, change the code, and make this again.
