# WAI Paper in OpenRamble

The first job of the interface is to make it clear when a microphone is live and where the words will go. Leave the editor in front. Keep the last sentence readable, even when insertion fails.

## Shared source

Edit [tokens.json](tokens.json), run `python3 scripts/generate-tokens.py` from the repository root and include its Swift, Kotlin and CSS outputs. The internal `Bauspiel` names preserve existing call sites and font registration. The system uses Geologica Light for reading and display, Medium for emphasis, and platform text styles for controls and details. Respect sentence case, user text, shortcut names and writing direction.

Onest has no Greek or Hebrew letters, so their face is chosen, never left to chance: on Mac and iPhone [OnestCascade.swift](OnestCascade.swift) sends them to the system font at Onest's weight, on Windows and Linux the font stacks in `tokens.json` name Greek and Hebrew families right after Onest, and on Android the system's own fallback draws them (see `BauspielTheme.kt`).

| Role | Use |
| --- | --- |
| page, card, soft | Solid canvas, raised content, grouped rows |
| soft2, soft3 | Hover and press |
| divider, edge | Decorative rule and identifiable control boundary |
| ink, secondary, caption | Text by prominence. Use secondary on pressed fills. |
| live | Confirmed microphone input |
| danger, dangerTint | Destructive action on its own background |

## Materials

Floating controls live over translucent material where the platform supports it. Content stays solid, never glass on glass, and dictated text never sits on glass.

| Platform | Glass control layer | Fallback |
| --- | --- | --- |
| macOS 26+, iOS 26+, iPadOS 26+ | System Liquid Glass (`glassEffect`, `.glass`, `.glassProminent`, native toolbars and tab bars) | System Reduce Transparency and OS < 26 use solid `card` / `soft` fills |
| Android 13+ (API 33+) | 3-tier `Modifier.floatingGlass` with live backdrop blur and edge refraction | API 31–32 blur without refraction; API 29–30, Battery Saver, and high contrast use solid tonal surfaces |
| Windows 11 | Mica window backdrop, Acrylic capsule, and `glass.css` / `lens.js` control glass | Solid surfaces when transparency is off, on Battery Saver, when inactive, or when Solid surfaces is enabled |
| Windows 10, Linux | Solid `page` / `card` / `soft` surfaces | Same solid palette in light and dark |

Use a four-point grid, 24-point outer corners and 16-point inset panels. Keep the focus outline two points wide with three points of clear space. The iPhone recording face is 64 points inside a stationary 84-point target.

## Red rule

Live red (`live`) is reserved for active capture, the stationary recording dot at rest, and destructive actions (`danger`). Voice Lock uses live red only while actively listening and following your voice.

## Six status marks

Every state of the menu bar and system tray mark is distinguishable in monochrome, without relying on colour:

| State | Mark | Visible response | Check |
| --- | --- | --- | --- |
| Ready | `mark-ready` | Reed has a small, neutral dot at rest. | The shortcut or Record action is discoverable. |
| Turning on | `mark-turning-on` | Neutral open ring above Reed before audio flows. | Acknowledge the press without live color; cancel before the microphone opens. |
| Listening | `mark-listening` | Live-red Reed dot with active bars / input levels. | Center the bars and use actual input levels; a pause leaves the microphone open. |
| Recording | `mark-recording` | All-red Reed with enlarged live dot during meeting or screen capture. | Stays visibly distinct from single-utterance listening. |
| Writing | `mark-writing` | Neutral Reed with working stroke indicator. | Quick results skip the working indication; appears after half a second on longer waits. |
| Needs you | `mark-needs` | Neutral Reed with an attention badge. | Explain why insertion failed and keep the text covered until opened. |

A quiet level alone cannot diagnose a failed microphone. Keep the menu bar still. Pair status with an accessible label, avoid repeated announcements of elapsed seconds and honor Reduce Motion. The existing app identity check does not guarantee that the same field inside a single app still has focus.

## Artwork

[Paper.icon](Paper.icon) contains the softened Reed artwork for both Apple apps. The red recording dot sits on the centerline of the letter’s shoulder. The launcher keeps the dot red in the default and dark appearances. Themed icons can recolor both shapes.

In the menu bar and tray, [Reed at rest](marks/states/mark-ready.svg) has a small dot in the same ink as the letter. [Turning on](marks/states/mark-turning-on.svg) draws a neutral open ring, [Listening](marks/states/mark-listening.svg) lights the dot live red, [Recording](marks/states/mark-recording.svg) enlarges the dot and turns the full mark live red, [Writing](marks/states/mark-writing.svg) shows the working stroke, and [Needs you](marks/states/mark-needs.svg) adds the attention mark. Keep the letter and the bars in their original order in right-to-left layouts. Directional navigation marks follow reading direction.

Two cuts share the same 24-unit grid and Reed geometry:

- **Reed Line** (`il-*`, 1.75 px stroke, round caps and joins): toolbar buttons, navigation items, settings rows, and secondary controls.
- **Reed Solid** (`ic-*` and `ic-*-16` compact drawings): active tab-bar items, state signs, chips, tray and menu bar marks, keyboard keys, widgets, and Control Center. Use even-odd paths for transparent openings so the surface shows through in any appearance. Arrows that follow text mirror in right-to-left layouts; playback and the letter stay fixed.

- Run `python3 design/icons/make.py` to build the 16 and 24 unit assets for the Apple catalogs, Android vectors and desktop webviews. The common tools keep their original resource names. The extra tools ship only where needed. The [Control Center symbol](../apps/ios/OpenRamble/Assets.xcassets/Bauspiel/reed-control.symbolset) has separate weights and scales for the system tint.
- Run `python3 design/marks/make.py` on macOS with Xcode, Pillow and rsvg-convert for the menu, tray, desktop, plugin and Android launcher artwork.
- Run `python3 scripts/tests/test_paper.py` and `python3 scripts/generate-tokens.py --check`. Render the screens as well. Token ratios cannot catch translucent backgrounds, clipping or errors in bundled fonts.

For Mac snapshots, build the shared bridge and generate the Xcode project as in [the release guide](../docs/release.md). With the test command run from the repository root, set `TEST_RUNNER_OPENRAMBLE_RENDER_PAPER_SHOTS` to an absolute output directory and `TEST_RUNNER_OPENRAMBLE_PAPER_FONTS` to the absolute path of `design/fonts`. Run `OpenRambleTests/PaperRenderTests` to exercise the SwiftUI views with sample data in both appearances.

## Release review

Run setup, cancellation, recovery, history and deletion on each supported platform. On iPhone include the keyboard, Live Activity and large text. On Android check the input method and widget in both themes. On Windows and Linux test the tray and fallback text under scaling and with the keyboard alone. Compare light, dark and increased contrast. Record gaps separately from successful checks.
