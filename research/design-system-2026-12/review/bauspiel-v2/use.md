# Bauspiel v2: interaction and accessibility review

Reviewer lens: platform truth (iOS 26, macOS 26, Windows 11, GNOME), what a person presses and when, state coverage, accessibility, motion, and the page at phone width.

Sources: the tiles in `v2/shots/crit/` (scenes, controls, motion, hero, and every `*-phone-*` tile), the source files I was allowed to read, and the live page at `http://localhost:8843/dist/index.html`, which I opened at 390 px and 1300 px wide and measured with a script (overflow, smallest text, focusable elements, mock geometry). Contrast numbers are WCAG 2 ratios computed from the tokens in `system.css`.

Ranked list first, then the detail by section.

---

## The twelve that matter most

1. **The Mac capsule both cannot and must be clicked.** `scenes-light-02`, "needs you" row, Mac cell: an ink "allow" block sits inside the capsule the rules say cannot be clicked. `icons-phone-04` adds a second case: "While a hands-free take runs, the capsule shows the red stop block, the one thing to press." Pick one rule. Simplest strong version: the capsule takes a click only while it holds a block (needs you, hands-free stop) as a non-activating panel that never takes key focus, and the rules say exactly that. Otherwise, replace the block with a key cap hint ("right ⌘ opens Settings") and show hands-free stop as the key cap too.

2. **The iPhone first run skips the voice model.** `scenes-light-01`, "first run": the phone says "say anything." with a live red block, but the iPhone app cannot hear anything until its model download finishes (`controls-light-01` even has "No voice model yet. / download"). Make first run three frames: "download" ink block with the size (486 MB), the ten progress blocks with "213 of 486 MB · about 4 min left", then "say anything."

3. **No safe way out while listening.** `scenes-light-01`, "listening": the discard ✕ sits in the exact spot where search sat a second earlier, so a thumb aimed at search throws away the take, with no undo. CLAUDE.md says never silently discard a recording. Fix: after ✕ the take stays in the list as "discarded" with a quiet "undo" for 5 s (or make ✕ a hold). On the Mac there is no way out at all: no Esc, no "cancelled" capsule row. Add "Esc while holding cancels; nothing is pasted" and a capsule row "cancelled" in ink, no colour.

4. **The island column is not something iOS can draw.** `scenes-light-02`, iPhone column: a compact Live Activity cannot hold a button ("allow"), and the centre of the pill (about 126 pt) is the camera, yet "kept in library" runs straight across it. Keep only listening (sky leading, 0:07 trailing, nothing in the middle) and writing (minimal: three dots). Mark kept and needs you as "in the app".

5. **The same message is written four ways.** Microphone: "the microphone is off for OpenRamble." (`scenes` phone), "no microphone" (capsule), "The microphone is off." (controls), "The microphone is off. Allow it in Settings." (`type-phone-01`). Action: "open settings" (phone) and "allow" (capsule, controls). Once a person has said no, iOS and macOS only allow "open settings"; "allow" is wrong. Done: "kept", "kept in library", "pasted" (`motion`). Blue: "the app is writing" (brief) and "the app is working" (`colour-phone-01`). Keep one string table and use it everywhere.

6. **Increase Contrast makes dark mode worse.** `system.css` line 34: dark `--edge-hc` is #7A7770, darker than the normal dark `--edge` #7F7C75, so turning Increase Contrast on drops the edge from 4.35 to 4.05 on the page and from 3.22 to 3.00 on soft. Use #A5A29A (7.1 on page, 5.25 on soft). There is also no Reduce Transparency rule for the glass capsule, the glass phone buttons or the menu bar: under it, the capsule becomes solid `--page` with the 1.5 px `--edge`.

7. **A chosen segment looks exactly like the main action.** `controls-light-02`, switcher: "all" is an ink block with a page-coloured word, the same as "continue". The rules say an ink block is the one main action. Make the chosen segment a `--page` block with an ink word and a 1 px `--edge` on the soft tray. Page on soft alone is only 1.21:1; the edge brings it to 3.08:1. The terminal capsule's inverse "allow" (`scenes-light-02`) has the same problem, in a place where nothing can be clicked: write "run openramble allow" instead.

8. **Touch sizes break on iPhone.** `controls-light-02`, switcher, "iPhone 40": each segment is 36 tall inside a 40 tray, under 44. Make the tray 44 (segment 40 plus 2+2). The iPhone "kept" scene uses the Mac-size `.btn.soft.s` (28 tall, 13 px label) for "copy". Use the iPhone icon block (36 seen, 44 target). The switcher also shows "meetings" at iPhone size, and the iPhone app has no recorder.

9. **Field focus and field error are too weak and look alike.** `controls-light-02`, field: focus changes the line from 1.5 px grey to 2 px ink, a 2.8:1 change on one edge only. "wrong" uses the same 2 px ink line, so an unfocused wrong field looks focused, and its sentence is grey. Focus: 3 px ink line. Wrong: keep the 1.5 px line, show the sign, and set the sentence in ink.

10. **"every state" is missing states.** Missing: cannot for icon block, pop-up, field and delete; pressed, focus and cannot for the switcher; pointer over for the switch; pointer over, pressed and focus for a take row; every Mac cell shows rest only. Sizes for Windows and Linux are never given, though the rules say the app draws its own controls there: 28 is below both platforms (Windows 11 buttons 32, libadwaita 34). Add a Windows and Linux column, or a line: "Windows 32, Linux 34, both 40 when touch is used."

11. **The motion rule contradicts itself and stops short.** "nothing takes longer than 300 ms" (`motion-light-01`), but the dots loop in 900 ms, the skyline packs away over 500 ms (300 ms wait plus 8 × 25 ms) and the hero's done sign drops in 320 ms. The demo ends on "pasted", which the capsule never shows. Missing numbers: the capsule appearing and leaving, the half second with no colour after release, how long counts as a "long wait" before "writing" shows, how long "kept" stays. Reduce Motion freezes the writing dots, so a long wait looks hung. Pulse their opacity from 100% to 40% once a second instead; that moves nothing.

12. **The hero teaches the wrong thing and chatters.** `hero-phone-01`: "or hold space" on a phone with no keyboard. Hide it under `(hover: none)`. After stop the hero shows blue dots at once and then a green "pasted", against the no-colour half second and the long-wait rule. The `aria-live` line is rewritten every 110 ms (`page.js` line 50), so VoiceOver keeps reading "listening 0:03". Announce state changes only, and keep the clock out of the live region. At rest the beige stage is empty above the block. Draw the one flat row, as the motion section already does.

Next in line (also worth fixing): 16 dead buttons you can Tab to in the scenes; the iPhone scenes use our search glyph and an upright "more" inside system glass, against the icons rule; the capsule table clips its own shadow; the Mac scene has no Apple menu and no Dock; glass that stays light over black is not how Liquid Glass behaves; GNOME on Wayland cannot place a window on top. Details below.

### Keep

- **The record block's single rule:** never grey, never disabled, pressing it starts the fix, and the rim is how far it travels. Clear, physical and honest; the `rec` CSS backs it up exactly (rim 6/5/2, focus ring outside the rim).
- **Shape before colour.** Circle, square, columns, dots, tick and triangle all survive in one colour (`colour-phone-02` "without" row, the mono marks). Nothing depends on colour alone, which is rare and right.
- **The five-phone story agrees with itself.** 9:30 first run, 9:31 needs you, the first take at 9:32, 12:50 ready, 12:51 listening at 0:06, kept as "12:51 · 6 s" with the same words. Live words in `--grey`, with "on Monday." still being heard, are a lovely, truthful touch.

### What I could not check

- Real Increase Contrast, Reduce Motion, Reduce Transparency, Bold Text and forced colours. I judged them from the CSS, not by turning them on.
- VoiceOver or a screen reader on the page. The live-region fault comes from reading the code.
- Dynamic Type. The page states no Dynamic Type scale and shows no screen at large text sizes. The listening row (✕, stop, 0:06) at AX5 is the riskiest layout and is unproven.
- Real Liquid Glass rendering, Windows Acrylic and Mica, and GNOME. Platform claims come from my knowledge of each platform, not from a device.
- Animation timing. I read the numbers in code and saw still tiles; I did not record frames.

---

## Scenes ("in place")

### iPhone, the five phones

**Platform truth**
- The status bar, island, home indicator and the 40 px corner radius are in proportion. The island is 84/256 = 0.33 of the width (real: 126/393 = 0.32), and the home indicator is 0.34 (real: 0.34). Good.
- The record block clears the home indicator by 11 px on screen at 1300 wide (measured: the block's rim ends 466 px into a 489 px phone, and the home bar starts at 477). In real points that is about 19 pt above the indicator and about 40 pt above the bottom edge, so it clears the 34 pt safe area by 6 pt. That is legal but tight against the home swipe. Lift `.sc-ctl` from `bottom: 24px` to `bottom: 32px`.
- The bottom glass row (search, record, more) is described in `scenes.css` as "system glass". The rules say system surfaces take the system's own controls, and `icons-phone-05` says "On iPhone and Mac the system's own symbols stay for search, copy, share, delete and more". Yet the scene draws our own search glyph and an upright ⋮. Use SF Symbols `magnifyingglass` and `ellipsis` here. The upright dots also read as Android.
- When the microphone is on, iOS shows an orange dot in the status bar. The listening phone does not draw it. It is worth drawing, because it supports "red is your voice".

**What to press, at every moment**
- First run: see item 2 above. The model download is missing.
- Ready: clear. The red block is the only big thing.
- Listening: stop is the obvious target, which is good. The ✕ problem is item 3 above. The ✕ is also 44 tall while search and more are 52, and it sits 4 px lower (`.sc-live .sc-gb`), so the bottom row jumps between states. Keep all three glass buttons at 52, or all at 44.
- Kept: what happened after stop is clear (a green tick, "kept", the take at the bottom). The next likely act is to paste the words somewhere, and the "copy" block is the smallest thing on the screen. It is drawn at the Mac size (`.btn.soft.s`): 28 tall with an 11.4 px label in the mock. Make it the iPhone icon block, or a 44-tall soft "copy".
- Needs you: there are two pushable things. "open settings" is an ink block, and below it the red block does the same thing. That is acceptable because the rules want the red block to fix it, but the sentence above them is the quietest text on the screen: `.t-note` grey, lowercase, ending in a full stop. Set it in ink at the words size and in sentence case, which is the system-face rule.

**Agreement across the phones.** Times, durations and words agree (see Keep). Across sections they do not: the controls "take in a list" puts the dentist take at "12:51 · 6 s" and "The deploy passed…" at "9:32 · 4 s", with different words ("ship the fix" against "ship the menu bar fix"). The time also sits below the words in controls and above them in the scenes. Pick one order; above, as in the scenes, works best.

**Missing states a person needs:** model download (item 2); "nothing heard" after a silent take, and a failed take (CLAUDE.md: surface failures); discarded with undo (item 3); a take playing back (the iPhone app has playback). Also missing on iPhone: "writing" on a long wait. The island shows it, but the phone never does.

### Mac scene
- The menu bar has no Apple menu. Every real Mac menu bar starts with it, and its absence makes the scene read as a mock-up. Draw a neutral placeholder glyph if the logo cannot be used.
- There is no Dock. The capsule sits `bottom: 40px` at the bottom centre, which is where the Dock lives on most Macs. Either draw the Dock and place the capsule above it, or say where the capsule goes when the Dock is at the bottom, on the side, or hidden.
- The orange microphone dot that macOS shows in the menu bar is missing. Draw it.
- The menu bar mark (listening) is a 16 px triangle. In one colour, "listening" differs from "ready" only by a 2 px slit at the tip (`marks-phone-04`). For the state that matters most for privacy, that is too quiet at a glance. Fill the listening triangle solid with a cut-out sky, or let the colour version be the default. The triangle shape also echoes the yellow "needs you" warning triangle.
- The "right ⌘ / hold, speak, let go" hint under the scene is good and short.

### Capsule table
- **Mac, regular glass.** The rules call it "regular, nearly opaque glass", and the mock is 86% page colour over the backdrop. Real Liquid Glass regular adapts: over dark content it turns dark even in light mode, and over mid-grey it can flip as content scrolls underneath. The three backdrops (`scenes-light-02`, bottom) show light glass staying light over black. Either use a fixed material (an opaque `--page` fill with the 1.5 px edge, which is also the Reduce Transparency fallback) or draw both glass appearances. Measured on the mock: red on light glass over black is 3.10:1 and blue on dark glass over white is 3.11:1. Both only just pass 3:1.
- **iPhone, the island.** See item 4.
- **Windows, solid above the taskbar.** Plausible. Windows 11 uses Acrylic for transient surfaces, but solid is fine and holds up when transparency is turned off. The 8 px radius matches Windows 11 windows.
- **Linux, flat, light or dark.** GNOME on Wayland does not let an app place its own window or keep it above other windows (no layer-shell in Mutter). "Over any window, at the bottom centre" cannot be promised on GNOME. Say that the top-bar mark is the main sign there and the capsule is best effort (it works on KDE). GNOME's own on-screen displays are dark pills without an outline, so the 1.5 px outlined pill reads as foreign.
- **Terminal.** The inverse "allow" looks like a button in a place where nothing is clickable (item 7). Terminal colours come from the user's ANSI palette, and in a light terminal the yellow ▲ can drop to about 1.6:1. Put the meaning in the words ("no microphone: run openramble allow").
- **Needs you, Mac cell.** The capsule's own shadow is clipped by the table's scroll container (`.sc-tw { overflow-x: auto }`). There is a hard edge on its left and bottom in `scenes-light-02`, at x 44 and y 870. Give `.sc-tw` 24 px of padding with a matching negative margin, or turn the overflow on only below 1180 px.
- **Missing rows:** cancelled (Mac Esc), hands-free listening with its stop, nothing heard, and the half second with no colour after release. That half second is a rule with no picture anywhere.

### Scenes at phone width
- No sideways page overflow (measured `scrollWidth` 390 at 390). The phone strip snaps, and the second phone peeks about 60 px, which hints at the swipe. There is no count of five phones, so add the state names as a row of small labels that scroll with the strip, or "1 of 5".
- The capsule table is 1144 px wide inside a 390 px screen: three swipes per row to compare five platforms, and the platform header scrolls away from later rows. At phone width, turn it into five stacked blocks, one per platform, each with its four states.
- The Mac scene fits. The menu bar drops View, Window and the date, which is correct.

### Accessibility of the scenes
- 16 buttons in the mocks are focusable and do nothing: record ×4, search ×2, more ×2, discard, stop, copy, open settings, allow ×4 (measured). Keyboard users Tab through them, and screen readers announce them. Add `inert` to `.sc-dev`, `.sc-mac` and `.sc-tbl`. Or make the ready phone's record block live, which would also be a small delight.

---

## Controls ("every state")

### State coverage

| control | rest | over | pressed | focus | cannot | busy | gaps |
|---|---|---|---|---|---|---|---|
| record / stop | yes | yes | yes | yes | n/a (never) | n/a | Mac shows rest only |
| main action | yes | yes | yes | yes | yes | yes | |
| other action | yes | yes | yes | yes | yes | yes | |
| quiet action | yes | yes | yes | yes | yes | yes | |
| delete | yes | yes | yes | yes | **no** | **no** | no undo shown |
| icon block | yes | yes | yes | yes | **no** | done only | |
| key cap | rest, held | | | | | | fine (a picture) |
| switch | yes | **no** | yes | yes | yes | | |
| switcher | yes | yes | **no** | **no** | **no** | | |
| pop-up | yes | yes | yes | yes | **no** | | |
| field | empty, focused, filled, wrong | | | | **no** | | |
| progress | going, stalled, unknown | | | | | | no failed or done state |
| take row | rest, chosen, search match | **no** | **no** | **no** | | | no playing or new take |

### Does "push" read as push?
- A soft block on the page is 1.21:1 (light) and 1.35:1 (dark). The bold word does most of the work. That is fine on the page, but a soft button on a soft surface (a sheet or a selected row) disappears (1.0:1). Rule: a soft block on soft uses `--soft-2`.
- "cannot" removes the block and leaves a grey bold word (`controls-light-01`, the "continue" and "export" cannot cells). It reads as a caption: the captions under every cell are also grey and bold in Geologica. All three button kinds look the same when they cannot act. Keep the block's footprint as a 1.5 px dashed `--edge` outline with the grey word, so it reads as a block that is switched off.
- Quiet "undo" and "delete" look exactly alike. That is intended (red is never danger), but delete then needs its safety somewhere else: show "deleted · undo" as a state. In system-owned menus and swipe actions, iOS and macOS draw `.destructive` in red whatever we decide. Either accept system red there and say so, or never use the destructive role, which also loses VoiceOver's destructive hint. The page should state which.
- Busy hides the word (`color: transparent`), and the main and other actions become the same soft block. Acceptable, because the block stays where it was, but put the word in the accessible name ("exporting"), not "working".
- Stalled progress turns the blocks ink. In dark mode ink is the brightest colour on the page, so "stalled" looks louder than "going" (`controls-dark-03`). Use `--grey` blocks for stalled in both themes.
- Main action pressed (#45433E) is lighter than hover (#33322F) in light mode, so the block seems to fade under the finger. Make it darker (#000) or keep the hover colour and rely on the 1 px travel.

### Sizes
- iPhone: record 84, stop 72, buttons 44, icon block 44 target, switch 44 target. All good. The switcher is 40 (fails); see item 8.
- Mac: 28 throughout. The switch is 24 tall with a 28 target (fine). Stop is drawn with `scale: .857`, which shrinks the hit area too, to 24. Give `.rec.s.is-on` a `::before` with `inset: -2px`.
- Windows and Linux: no sizes given (item 10).

### Focus
- One 2 px ink ring with a 2 px offset. It is visible on every block in both themes, and the record ring clears the rim. Good.
- The field uses its own line instead (item 9).
- Rows have a focus style in CSS, but the page does not show it.

### Contrast (computed)
- `--grey` text: 6.1 on page, 5.1 on soft, **4.49 on soft-2 (light) and 4.46 (dark)**. The time under a pressed row (soft-2) falls just under 4.5 for 13 px text. Either darken `--grey` to #5A5852 in light (5.0 on soft-2) and lighten it to #B0ADA5 in dark (5.08), or leave the time on pressed rows in ink.
- `--edge`: 3.71 / 3.08 on page and soft (light), 4.35 / 3.22 (dark). It fails on soft-2 (2.72) and soft-3 (2.37), so never draw an edge on a pressed block.
- Signs on page: red 4.19, blue 6.21, green 3.87, yellow 1.60 (saved by its ink edge). In dark: red 5.10, blue 4.59, green 6.51.
- Red on soft-3: 2.68 (light). That is the hero stage if it ever goes one step darker. It is fine on soft (3.47).
- Increase Contrast dark edge bug: item 6.

---

## Motion ("how it moves")

- The durations themselves are believable for blocks: 90 ms down, 150 ms back on a spring with overshoot (1.4), and 220 ms from circle to square. A 150 ms spring with overshoot on a 1 px travel cannot be seen, which is harmless. On the 6 px rim it gives a nice small bounce.
- The 300 ms headline is contradicted (item 11). Rewrite it as: "Every change ends within 300 ms. The skyline and the dots are signals, and they run while their state lasts."
- Missing rows with numbers: the capsule appearing (it should show within one frame of key-down, because the person needs proof it is listening before speaking) and leaving; the half second with no colour after release, and what the capsule shows during it; the long-wait threshold for "writing" (suggest 700 ms); how long "kept" holds (suggest 1.5 s) and how it leaves; a new take entering the iPhone list; the switch and switcher slides (150 ms, in CSS but not on the page); the island expanding (system-driven, so say so).
- "done / pasted": the capsule table has no pasted state, and the rules say the cursor shows it. Either drop this row or rename it to the place it actually appears (the iPhone "kept" tick).
- Reduce Motion story: press turns the block to its rim colour (good, visible at 1.6:1 luminance with the shape unchanged); shapes cross-fade (in code it is a fade-in from 30% opacity, which is fine); the skyline steps 4 times a second (good, a level meter is not a vestibular trigger); the dots stand still (bad, see item 11). Missing: what the capsule and island do under Reduce Motion (fade, no scale or slide), and whether the record block's size change also cross-fades.
- At phone width, the description lines leave single orphan words ("rim", "along"). Use `text-wrap: pretty` on `.mo-h span`. The "again" buttons are Mac size (28 tall) on a phone page.

---

## Hero

See item 12. Also:
- On a desktop, holding space only works while the stage is 60% visible (`IntersectionObserver`). That is a reasonable guard, but nothing tells you when it is off.
- The tap-or-hold behaviour is good and matches the product (tap toggles, a hold over 350 ms stops on release).

---

## Phone-width pass over every section

Measured at 390 px: no element runs past the page edge; the smallest text is 11 px (the Mac row time in controls, `.cells .row.s .t-meta`), so nothing is under 11. At 1300 px the mock-phone status bars, times, "kept" and "copy" render at 11.4 px because of `zoom: .879`, which is acceptable for drawings smaller than life.

- `scenes-phone-01/02`: horizontal strip and table (see above).
- `controls-phone-01..05`: two columns read well. The Mac cell loses its divider and floats among the iPhone cells. Add a small "Mac" rule above it instead of the hidden `::before`. In "record, needs you", the "allow" block and the red block are centred under a sentence that is left-aligned, so the column wobbles. Left-align all three.
- `motion-phone-01/02`: the stage drops below the text and leaves a 200 px gap in the listening row. Reduce `.mo-stage` `min-height` at phone width.
- `type-phone-01..03`: fine. The display size disagrees between `system.css` `.t-display` (56) and the scale table (iPhone 40/42). "timer" is listed under the system face (600, 17), but `.t-time` is Geologica 700, and the scenes use Geologica. Pick one.
- `colour-phone-01/02`: fine. Blue is labelled "the app is working" here (see item 5).
- `shape-phone-01`: fine.
- `icons-phone-01..05`: fine at width. On prose, see below.
- `marks-phone-01..06`: fine at width.

---

## Prose to cut

- Controls intro: cut ", and every one of them works." (it is also untrue until the missing states land).
- Controls footer "These blocks live in the app's own pages. In Settings, sidebars, toolbars, menus and alerts, the system's own controls take input.": this is a rule, not a footnote. Move it to the top as one line: "In Settings, sidebars, toolbars, menus and alerts, the system's controls."
- Scenes intro: "The same blocks where people meet them: under a thumb, at a cursor, over any window." can go; the heading and pictures say it.
- Motion intro: replace "Short and physical, like a block in your hand, and nothing takes longer than 300 ms." with the corrected rule (motion section above).
- Icons intro: cut "and each says why it is not the usual drawing."
- Icon captions: cut every reason that argues with another icon set: "a ball on a stick is a joystick.", "a box with one says log out.", "a second wave clogs.", "two squares mean restore on Windows.", "one cap alone reads as a screen.", "a thin chevron fades at 16 px.", "A padlock would say secure." Keep only what the sign means.
- "writing lies down, more stands up.": keep the bold line and cut the two sentences after it.
- Marks: the whole "lost" block is design history, not system. Move it to a notes file.
- Marks intro: cut the second sentence ("The same mark sits in the menu bar and shows what the app is doing."); the menu bar section shows it.
