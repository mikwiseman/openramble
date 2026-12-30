# How Ramble looks

The first job of the interface is to make it clear when a microphone is live and where the words will go. Leave the editor in front. Keep the last sentence readable, even when insertion fails.

## Adding something to it

[system](system) is the design as parts. Before you draw anything new, read these:

- [system/book/adding-a-feature.md](system/book/adding-a-feature.md): whether it needs a screen at all, where it lives, which part to take, how to write its words, and how to look at it.
- [system/book/README.md](system/book/README.md): the rules, from the five moves to the colours and the words.
- [system/parts](system/parts): 29 parts and pages, each with its rules and with its name and file in the code of every platform.

`node design/system/make.mjs OUT` makes a design system to look at from the shipping code: the previews are the window's own modules on made-up words. The code comes first. A change to a shared control changes its part in the same pull request, and `scripts/tests/test_design_system.py` fails when they part ways.

## Shared source

Edit [tokens.json](tokens.json), run `python3 scripts/generate-tokens.py` from the repository root and include its Swift, Kotlin and CSS outputs. The internal `Bauspiel` names preserve existing call sites and font registration. There is one typeface, Onest: Regular for reading and Medium for emphasis, with the platform's own text style for a field, a list row and small details. Everything is in sentence case. A token that no screen uses any more is removed.

Onest has no Greek or Hebrew letters, so their face is chosen, never left to chance: on Mac and iPhone [OnestCascade.swift](OnestCascade.swift) sends them to the system font at Onest's weight, on Windows and Linux the font stacks in `tokens.json` name Greek and Hebrew families right after Onest, and on Android the system's own fallback draws them (see `BauspielTheme.kt`).

| Role | Use |
| --- | --- |
| page, card, soft | Solid canvas, raised content, grouped rows |
| soft2, soft3 | Hover and press |
| divider, edge | Decorative rule and identifiable control boundary |
| ink, secondary, caption | Text by prominence. Use secondary on pressed fills. |
| live | Confirmed microphone input |
| danger, dangerTint | Destructive action on its own background |

## Movement

The reeds are the one picture that moves, and they move in one place: the dictation window, while Ramble listens, because there they show how loud the microphone hears you. Nothing else is decorated with them. The Mac follows this, and the other platforms when each is next worked on. The rule is in [system/book/README.md](system/book/README.md), and the drawing and how to change it in [motion/README.md](motion/README.md).

Everything else moves only to show what happened: a button goes down 1 point, the capsule arrives in 150 ms and is gone in 200. Nothing moves to decorate, and Reduce Motion turns a movement into a short fade.

## Materials

There are two layers. What is read lies on paper: solid and still. On the Mac a page of long text is paper from edge to edge, and every other page and the first run stand on the Mac's own material for a window (`StageGround`), with their groups on it as panes of light paper. What is pressed floats over it, and is the system's own glass where the platform has it. Glass never lies on glass, and a page of long text never stands on it. On the Mac the list at the left stands on glass with a sheet of paper on it, about two thirds of the way to solid (`SidebarGround`), and Record lies on it as paper. What can be done with a page stands in one bar of glass at its foot (`.dock`). Everything that floats there asks for it in one place, `Floating.swift`.

The small window of a dictation lies over other people's pages, so on the Mac a sheet of paper lies on its glass (`PaperOnGlass`): light and colour come through, words do not. Its edge stays clear, with a line of light on it and a shade outside. On Windows and Linux it is solid. The rules are in [system/book/README.md](system/book/README.md), "Two layers".

| Platform | Glass control layer | Fallback |
| --- | --- | --- |
| macOS 26+, iOS 26+, iPadOS 26+ | System Liquid Glass (`glassEffect`, `.glass`, `.glassProminent`, native toolbars and tab bars) | Reduce Transparency, and on the Mac also more contrast, make it solid: `raised` with a fine edge on the Mac, `card` / `soft` on the phone. So do older systems |
| Android 13+ (API 33+) | 3-tier `Modifier.floatingGlass` with live backdrop blur and edge refraction | API 31–32 blur without refraction; API 29–30, Battery Saver, and high contrast use solid tonal surfaces |
| Windows 11 | Mica behind the list of the window. Its sheet and the capsule are solid | Solid surfaces when transparency is off, on Battery Saver, when inactive, or when Solid surfaces is enabled |
| Windows 10, Linux, browser | Solid `page` / `card` / `soft` surfaces | Same solid palette in light and dark |

Everything stands on a four-point grid. The sizes and corners of the window are in `WindowType.swift` and `window/controls.css`, and the others in `tokens.json`. The focus outline is two points wide and stands clear of what it surrounds. The iPhone recording face is 64 points inside a stationary 84-point target.

## Red rule

Live red (`live`) is reserved for active capture, the stationary recording dot at rest, and destructive actions (`danger`). Voice Lock uses live red only while actively listening and following your voice.

## Six status marks

The mark in the menu bar and the system tray says the state by its shape, so it can be read without colour:

| State | Mark | What it draws | Rule |
| --- | --- | --- | --- |
| Ready | `mark-ready` | The letter with a filled dot. | The shortcut or the Record action is easy to find. |
| Turning on, or paused | `mark-turning-on` | The dot is an open ring. | Ramble doesn't hear you yet, or waits. Answers the press before sound flows, never in red. |
| Listening | `mark-listening` | Three bars, in live red. | The bars stand still; the reeds in the capsule show the real loudness. |
| Recording | `mark-recording` | The letter, with a ring around the dot, in live red. | A meeting or a screen recording never looks like a dictation. |
| Writing | `mark-writing` | A text cursor between two dots. | Appears only when the words take longer than half a second. |
| Needs you | `mark-needs-you` | A triangle with an exclamation mark. | Says why the words did not land, and keeps them covered until opened. |

A quiet level alone cannot diagnose a failed microphone. Keep the menu bar still. Pair status with an accessible label, avoid repeated announcements of elapsed seconds and honor Reduce Motion. The existing app identity check does not guarantee that the same field inside a single app still has focus.

## Artwork

[Paper.icon](Paper.icon) contains the softened Reed artwork for both Apple apps. The red recording dot sits on the centerline of the letter’s shoulder. The launcher keeps the dot red in the default and dark appearances. Themed icons can recolor both shapes.

The six marks are in [marks/states](marks/states). Keep the letter and the bars in their original order in right-to-left layouts. Directional navigation marks follow reading direction.

Two cuts share the same 24-unit grid and Reed geometry:

- **Reed Line** (`il-*`, 1.75 px stroke, round caps and joins): toolbar buttons, navigation items, settings rows, and secondary controls.
- **Reed Solid** (`ic-*` and `ic-*-16` compact drawings): active tab-bar items, state signs, chips, tray and menu bar marks, keyboard keys, widgets, and Control Center. Use even-odd paths for transparent openings so the surface shows through in any appearance. Arrows that follow text mirror in right-to-left layouts; playback and the letter stay fixed.

- Run `python3 design/icons/make.py` to build the 16 and 24 unit assets for the Apple catalogs, Android vectors and desktop webviews. The common tools keep their original resource names. The extra tools ship only where needed. The [Control Center symbol](../apps/ios/OpenRamble/Assets.xcassets/Bauspiel/reed-control.symbolset) has separate weights and scales for the system tint.
- Run `python3 design/marks/make.py` on macOS with Xcode, Pillow and rsvg-convert for the menu, tray, desktop, plugin and Android launcher artwork.
- Run `python3 scripts/tests/test_paper.py`, `python3 scripts/tests/test_design_system.py` and `python3 scripts/generate-tokens.py --check`. Render the screens as well. Token ratios cannot catch translucent backgrounds, clipping or errors in bundled fonts.

For Mac snapshots, build the shared bridge and generate the Xcode project as in [the release guide](../docs/release.md). With the test command run from the repository root, set `TEST_RUNNER_OPENRAMBLE_RENDER_PAPER_SHOTS` to an absolute output directory and `TEST_RUNNER_OPENRAMBLE_PAPER_FONTS` to the absolute path of `design/fonts`. Run `OpenRambleTests/PaperRenderTests` to exercise the SwiftUI views with sample data in both appearances.

## Release review

Run setup, cancellation, recovery, history and deletion on each supported platform. On iPhone include the keyboard, Live Activity and large text. On Android check the input method and widget in both themes. On Windows and Linux test the tray and fallback text under scaling and with the keyboard alone. Compare light, dark and increased contrast. Record gaps separately from successful checks.
