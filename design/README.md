# WAI Paper in OpenRamble

The first job of the interface is to make it clear when a microphone is live and where the words will go. Leave the editor in front. Keep the last sentence readable, even when insertion fails.

## Shared source

Edit [tokens.json](tokens.json), run `python3 scripts/generate-tokens.py` from the repository root and include its Swift, Kotlin and CSS outputs. The internal `Bauspiel` names preserve existing call sites and font registration. The system uses Geologica Light for reading and display, Medium for emphasis, and platform text styles for controls and details. Respect sentence case, user text, shortcut names and writing direction.

| Role | Use |
| --- | --- |
| page, card, soft | Solid canvas, raised content, grouped rows |
| soft2, soft3 | Hover and press |
| divider, edge | Decorative rule and identifiable control boundary |
| ink, secondary, caption | Text by prominence. Use secondary on pressed fills. |
| live | Confirmed microphone input |
| danger, dangerTint | Destructive action on its own background |

Place floating controls over system material where available. Keep a solid fallback for reduced transparency. Use a four-point grid, 24-point outer corners and 16-point inset panels. Keep the focus outline two points wide with three points of clear space. The iPhone recording face is 64 points inside a stationary 84-point target.

## Dictation

| State | Visible response | Check |
| --- | --- | --- |
| Ready | Reed has a small, neutral dot at rest. | The shortcut or Record action is discoverable. |
| Preparing | Acknowledge the press without live color. | Cancel before the microphone opens. |
| Listening | Center the bars and use actual input levels. | A pause leaves the microphone open. On Mac the timer waits ten seconds. |
| Writing | A text cursor sits between two dots. | Quick results skip the working indication. It appears after half a second on longer waits. |
| Result | The text appears at its destination. | A completed take returns to ready. |
| Recovery | A warning triangle marks the problem. Explain why insertion failed and keep the text selectable. | Try a changed application, protected typing, a long sentence and a take that could not be saved. |

A quiet level alone cannot diagnose a failed microphone. Keep the menu bar still. Pair status with an accessible label, avoid repeated announcements of elapsed seconds and honor Reduce Motion. The existing app identity check does not guarantee that the same field inside a single app still has focus.

## Artwork

[Paper.icon](Paper.icon) contains the Reed artwork for both Apple apps. The red recording dot sits on the centerline of the letter’s shoulder. The launcher keeps the dot red in the default and dark appearances. Themed icons can recolor both shapes.

In the menu bar and tray, [Reed at rest](marks/states/mark-ready.svg) has a small dot in the same ink as the letter. [Recording](marks/states/mark-recording.svg) enlarges the dot and uses the live color. Preparing stays neutral. The three bars still show audio levels. Keep the letter and the bars in their original order in right-to-left layouts. Directional navigation marks follow reading direction.

The [Reed drawings](icons/signs) use solid shapes with circular details and square ends. Draw on a 24-unit square. Use even-odd paths for transparent openings so the surface shows through in any appearance. At 16 points use the [compact drawing](icons/signs/compact) when a small detail would close up. Arrows that follow text mirror in right-to-left layouts. Playback and the letter stay fixed.

- Run `python3 design/icons/make.py` to build the 16 and 24 unit assets for the Apple catalogs, Android vectors and desktop webviews. The common tools keep their original resource names. The extra tools ship only where needed. The [Control Center symbol](../apps/ios/OpenRamble/Assets.xcassets/Bauspiel/reed-control.symbolset) has separate weights and scales for the system tint.
- Run `python3 design/marks/make.py` on macOS with Xcode, Pillow and rsvg-convert for the menu, tray, desktop, plugin and Android launcher artwork.
- Run `python3 scripts/tests/test_paper.py` and `python3 scripts/generate-tokens.py --check`. Render the screens as well. Token ratios cannot catch translucent backgrounds, clipping or errors in bundled fonts.

For Mac snapshots, build the shared bridge and generate the Xcode project as in [the release guide](../docs/release.md). With the test command run from the repository root, set `TEST_RUNNER_OPENRAMBLE_RENDER_PAPER_SHOTS` to an absolute output directory and `TEST_RUNNER_OPENRAMBLE_PAPER_FONTS` to the absolute path of `design/fonts`. Run `OpenRambleTests/PaperRenderTests` to exercise the SwiftUI views with sample data in both appearances.

## Release review

Run setup, cancellation, recovery, history and deletion on each supported platform. On iPhone include the keyboard, Live Activity and large text. On Android check the input method and widget in both themes. On Windows and Linux test the tray and fallback text under scaling and with the keyboard alone. Compare light, dark and increased contrast. Record gaps separately from successful checks.
