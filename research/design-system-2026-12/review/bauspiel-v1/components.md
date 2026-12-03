# Bauspiel v1: components, states, accessibility and motion

Reviewer lens: every control and its states. Sheets read: 01, 02, 03, 04, 13, 15, 21, 25, 26, 27, 28, 29, and the constants in `gen/bauspiel.py`. I judged the decisions, not the drawing noise. Contrast is computed with the WCAG 2 formula from the stated colours. Sizes are in points.

## Verdict

The signs are right and should not change. The control layer under them is not finished. One pale fill does sixteen jobs at 1.11:1. The text-only button cannot be told from a label. The record block goes grey at the one moment it has to stay pushable. Nothing except record has a pressed, focused, disabled or loading state. The capsule, which is the whole product on the desktop, sits on clear glass with no promise about what is behind it. All of this can be fixed without adding a colour and without touching the seven signs.

## Positions on the eight questions

1. **Affordance.** Keep the rim exclusive, and restate the rule by meaning: the rim marks the thing you push to speak (record block, stop block, the dictation key cap). Flat ink blocks read as buttons. Soft grey blocks read as buttons only on a good screen with good eyes. The quiet word does not read as a button at all. Every pushable thing shares one press movement instead of one resting depth. Findings 2, 4, 8.
2. **Corner radius.** 3 pt is right for blocks from 12 to 56 pt. Below that use 1.5 pt, above it 6 pt. Inside glass, blocks keep their own radius and stay out of the corner zone: a square sign sits 16 pt from the end of a 44 pt capsule, and a panel's padding is at least its radius. Finding 12.
3. **Custom or system controls.** Keep the block toggle and the block switcher, built as styles on the system controls, in the app's own content. Use the system's controls on glass and on everything the system owns: sidebar, toolbar, settings pane tabs, search, menus, alerts, widgets, Live Activities. There is no block checkbox. Findings 6, 10, 11.
4. **Missing states.** One rule set for all blocks, in finding 8 and the table.
5. **One colour, one meaning.** It holds once two rules are added. The four colours appear only as filled signs, never as text, lines or tints. The app's accent colour is ink. Findings 9, 10.
6. **Progress.** Ten blocks are honest only if the block in progress fills in proportion and a figure always stands beside it. Unknown length is the three blue dots. Finding 13.
7. **Motion.** Full values in finding 14.
8. **Accessibility.** Findings 5, 17, 18.

## Findings, most important first

### 1. One pale fill does sixteen jobs and cannot be seen
- **Where:** 02 controls, 13, 15, 26, 27, 28, 29.
- **What is wrong:** Soft grey #F1EEE6 on the page #FBFAF6 is 1.11:1 (dark: #2A2926 on #161616 is 1.24:1). The same fill is the secondary button, the field, the pop-up, the unselected segment, the off toggle, the empty progress block, the unplayed track, the selected row, the selected settings pane, the chip, the try-out field, the drop zone, the copy block, the step to come, the switched-off record block and the empty-state shapes. Some can be pushed, some cannot, some mean "selected", one means "off".
- **Why it matters:** A signifier works only if it can be seen and always means the same thing (Norman). WCAG 1.4.11 asks 3:1 for the visual information that shows a state; the selected row, the selected pane and the off toggle have nothing else. Labelled buttons and fields with a placeholder pass 1.4.11 on their text, so most of this is an affordance failure, not a legal one.
- **Fix:** A soft grey block holding a bold ink word means "push" and nothing else. Things that cannot be pushed lose the block: chips become plain grey text, step-to-come blocks go. Every state gets a second cue of 3:1 or more. Selected row: soft grey block plus a 3 pt ink bar on its leading edge. Field: soft grey block plus a 1.5 pt #6B6962 writing line along its lower edge (5.26:1). Off toggle: #6B6962 knob (4.74:1). When Increase Contrast or Button Shapes is on, every soft grey block gains a 1 pt inner edge #8C897F (3.35:1 on the page; dark #7A7770, 4.05:1).

### 2. The quiet button is a label
- **Where:** 13 "feature guide" and "set up"; 21 "later"; 27 "back"; 28 "import…" and "export…".
- **What is wrong:** The quiet button is a bold lowercase ink word. Every row label is also a bold lowercase ink word. On 13 "feature guide" and "copy each take" are the same object. On 28 "import…" matches "dictation key".
- **Why it matters:** There is no signifier (Norman), so the person has to remember which words act (Nielsen 6). The iPhone has no hover to reveal it. Apple ships a Button Shapes setting for exactly this case.
- **Fix:** A quiet button is a bold word standing on a slab: a 2 pt ink bar as wide as the word, 3 pt under the baseline. Target 44 pt high on iPhone, 28 pt on Mac, 8 pt side padding. Hover: a soft grey block behind it. Pressed: #DAD5C9 block, 1 pt down.

### 3. The record block goes grey when it is needed most
- **Where:** 15 "no microphone"; 21 "getting ready".
- **What is wrong:** Without the microphone the record block becomes a flat soft grey circle at 1.11:1, the same picture as the decoration circle on the empty screens (29). The person's natural move, pressing record, is taken away. In the Mac capsule "getting ready…" shows a soft grey circle: the app is working, shown as a switched-off sign.
- **Why it matters:** The control that failed is the shortest way to the fix (Nielsen 9). Apple asks for a permission at the moment of use. The system's own rule says blue means working.
- **Fix:** The record block has no disabled state. It stays red with its rim. If the microphone is missing, pressing it asks for it, or opens Settings if it was refused. If the model is missing, pressing it starts the download. The yellow pill stays above it. "Getting ready…" shows the three blue dots.

### 4. The rim rule is not the rule the sheets follow
- **Where:** system paragraph; 01, 02, 21, 25, 26.
- **What is wrong:** "Only the record block has depth" is already untrue. The stop block and every key cap have a lower edge. The listening dot on 21 has a rim although it is a status light. The red "record" button on 26 starts a recording and has no rim. Rim colour, height and travel are not given.
- **Why it matters:** A depth cue used loosely teaches nothing. Keeping depth for one thing is a strong way to show what the product is, but only if the rule is about meaning.
- **Fix:** Rule: the rim marks the thing you push to speak. That is the record block, the stop block and the dictation key cap. Nothing else has depth at rest, and a status sign never has a rim. Rim height is 7% of the block, at least 2 pt: 84 pt block, 6 pt rim; 72 pt, 5 pt; 28 pt, 2 pt. Rim colour #A82616 (1.63:1 against the face, 6.81:1 on the page); dark #B5382A (1.66:1 and 3.07:1). Press travel equals the rim height. No rim means it is down.

### 5. The capsule on clear glass has no known background
- **Where:** 02 capsule, 21, 25; the glass constant says "clear, no tint".
- **What is wrong:** The capsule floats over any app with fixed colours inside. On the calm wallpaper #D9D4C8 alone, grey text is 3.72:1 (needs 4.5), red is 2.96:1 and green 2.73:1 (need 3). Over a dark window (#3A3A3A) ink text is 1.59:1. Over mid grey #808080 the red skyline is 1.11:1. Even an 80% page-colour backing leaves red at 2.61:1 over black.
- **Why it matters:** WCAG 1.4.3 and 1.4.11. Apple's guidance keeps clear glass for rich media with a dimming layer and gives the regular glass for legible content. On the desktop this capsule is the product's only status display (Nielsen 1).
- **Fix:** Use the system's regular glass, not clear. The content follows the capsule's own light or dark state, not the system setting. No grey text in any capsule or glass panel: ink or white only. Acceptance test: over black, #808080 and white, text holds 4.5:1 and signs hold 3:1. A 90% backing is what passes in the worst case (light capsule over black: red 3.34:1, green 3.09:1; dark capsule over white: red 3.88:1, blue 3.49:1). Reduce Transparency: solid #FBFAF6 or #1F1E1C. Increase Contrast: solid plus a 1 pt ink or white edge.

### 6. The off toggle is a ghost
- **Where:** 02, 13, 26, 28.
- **What is wrong:** Off is a white knob on a soft grey track: 1.16:1 (1.11:1 with page white), on a track that is 1.11:1 against the page. The control and its state are both invisible. No sizes are given; on 13 it is about 34 pt high. In dark mode the "ink track" for on is the ground colour, so the on state is undefined.
- **Why it matters:** WCAG 1.4.11: a state has to be visible at 3:1. Knob position is a good second cue, but only if the knob can be seen.
- **Fix:** Keep the block toggle, built as a style on the system toggle so the switch trait, the keyboard and Switch Control come free. iPhone 52 by 32, Mac 40 by 24, track radius 3, knob inset 3, knob radius 1.5. Off: soft grey track, #6B6962 knob (4.74:1). On: ink track, page-white knob (17.33:1). Dark off: #2A2926 track, #A5A29A knob (5.70:1). Dark on: warm white track, ink knob. On iPhone the whole row is the target, 44 pt or more. The knob can be dragged and slides in 150 ms. When On/Off Labels is set, draw I and O.

### 7. White on red fails, and the dark tick fails
- **Where:** 26 "record" button; the same red button in the Russian sheet prompt; the dark palette; the done sign in dark mode.
- **What is wrong:** A white label on red is 4.19:1 in light (4.37:1 with pure white) and 3.40:1 in dark. A 13 to 17 pt bold label needs 4.5:1. A white tick on dark green #45AE74 is 2.66:1; a sign needs 3:1. The light tick on #2F8F5B is 3.87:1: it passes as a sign and would fail as text.
- **Why it matters:** WCAG 1.4.3 and 1.4.11. The system already says the record block has nothing printed on it.
- **Fix:** Nothing is ever printed on red. The record button in the dialog becomes the primary ink block holding a 12 pt red circle and the word "record" (red on ink 4.14:1; in dark, #F0503A on the warm white block 3.40:1; both pass as signs). In dark mode the tick is ink (6.51:1). Never set words on green or blue (white on dark blue is 3.77:1).

### 8. No control has pressed, hover, focus, disabled or loading states
- **Where:** 02, 04, and every applied sheet.
- **What is wrong:** Only record has a pressed state. On 13 "add" is drawn active with both fields empty. On 27 step 2 "continue" is drawn active before the download and the permissions are done. On 15 the failed take still has a copy block with nothing to copy.
- **Why it matters:** Feedback within 100 ms (Nielsen 1). Focus has to be visible (WCAG 2.4.7). Prevent the error before it happens (Nielsen 5).
- **Fix:** One press for every block: 1 pt down in 90 ms, fill one step towards mid grey. Ink: hover #33322F, pressed #45433E. Soft grey: hover #E7E3D9, pressed #DAD5C9. Focus: a 2 pt ink ring (white in dark), 2 pt away from the block. Disabled: 35% opacity, no movement. A control with nothing to act on is removed, not disabled. Loading: the block keeps its size, turns soft grey and holds three 6 pt blue dots (5.59:1); it cannot be pushed. Full values in the table.

### 9. The colour rule is broken four times in the sheets
- **Where:** 29 drop block; 15 "download stopped"; 21 "getting ready"; 03 menu bar row.
- **What is wrong:** A blue square with an arrow invites a drop while nothing is working. The stopped download still shows blue blocks. "Getting ready" is grey although the app is working. In the menu bar, listening and writing differ only by the colour of a dot.
- **Why it matters:** The rule is the system's whole promise. Colour alone fails WCAG 1.4.1 and the Differentiate Without Colour setting.
- **Fix:** The drop block is an ink square with a white arrow. Blue shows only while work is happening now: a stopped or stalled bar turns its filled blocks ink. Getting ready is three blue dots. Menu bar: listening is a 5 pt red circle, writing is three 2 pt blue dots in a row (8 pt wide), needs you is a 6 pt yellow triangle with its ink edge.

### 10. The platform already owns red, blue and green, and the system gives no rule
- **Where:** the system paragraph; every native part on 13 and 28; any place a take or a word is deleted (none is drawn).
- **What is wrong:** The platform uses red for delete and swipe-to-delete, blue for accent, focus ring, links, selection and the default button, and green for the iPhone switch. System red #FF3B30 and the brand red differ by 1.23:1, so they read as one colour.
- **Why it matters:** Consistency with the platform (Nielsen 4). A rule with unwritten exceptions is broken by the first person who builds a screen.
- **Fix:** Five rules.
  - A. The four colours appear only as filled signs (circle, square, columns, dots, tick block, triangle). Never as text, lines, tints or the fill of another control.
  - B. The app's accent colour is ink (#161616 light, #FBFAF6 dark; the same as the iPhone tint). Selection, cursor, focus ring, default button and system switches are then never blue or green. If the person chose their own accent on the Mac, the parts the system draws follow them.
  - C. Delete is an ink word with the bin sign. The confirmation is the system's own alert, where the system may colour its own text red. Swipe-to-delete is tinted ink.
  - D. A link is a quiet button: ink on a slab.
  - E. A tick in a square is only the green done sign. There is no block checkbox, and the "setup" pane icon on 28 (a tick in a square) changes to another sign.

### 11. The switcher reads as three buttons, and the ink block has four meanings
- **Where:** 02, 13, 27, 28, 29.
- **What is wrong:** Blocks with 4 pt gaps make the selected segment a primary button and the others secondary buttons. On 13 "words" (selected) sits above "add" (primary): two identical ink blocks with different jobs. On 28 "top / bottom" is the same picture as the button pair on 26. The same ink block with a bold white word is also the search hit (13) and the current step (27). The step blocks look like a switcher and cannot be pushed. On 29 the switcher and the search block sit on sidebar glass, where soft grey disappears.
- **Why it matters:** Things in one frame read as one control (Gestalt common region). A block that looks pushable and is not is a false affordance.
- **Fix:** A switcher is one tray: a soft grey block, radius 3, 2 pt padding, segments touching, the selected segment an ink block (radius 1.5) that slides in 150 ms. Mac 28 pt high, iPhone 40 pt inside a 44 pt target. On glass (sidebar, toolbar, settings pane tabs) use the system's segmented control and search field. Search hit: ink block, regular weight because dictated words are never bold, radius 1.5, 2 pt side padding. Steps: grey text "step 2 of 3".

### 12. A 3 pt radius cannot hold at every size, and glass has no rule
- **Where:** system paragraph; 01 stop block (drawn at about 8 pt); 27 progress blocks; 29 drop zone (drawn at about 14 pt); 21 "words waiting" panel; every capsule.
- **What is wrong:** At 3 pt a 4 pt skyline column or an 8 pt progress block turns into a blob (27), and a 72 pt stop block turns sharp, which is why the drawings round it more. Nothing says how a square block sits inside a capsule with a 22 pt radius.
- **Why it matters:** "Tiny radius" is seen as a ratio, not a number. Apple's shapes are concentric: inner radius equals outer radius minus the gap, and a fixed-radius shape too close to a round corner looks jammed.
- **Fix:** Three steps by the block's short side: up to 12 pt, radius 1.5; 12 to 56 pt, radius 3; over 56 pt, radius 6. A pane inside a window takes the window radius minus its inset, at least 6. In glass, blocks keep their fixed radius and stay out of the corner zone. In a 44 pt capsule a circle sign sits 10 pt from the end and a square sign 16 pt: its corner then clears the edge by 9.5 pt, against 6.3 pt at a 10 pt inset. In a panel the padding is at least the panel radius (20 and 20 on "words waiting"); if it has to be tighter, the block radius is the panel radius minus the padding.

### 13. Ten blocks alone are not honest enough
- **Where:** 02, 15, 27, 29, and the Linux prompt.
- **What is wrong:** With whole blocks, nothing shows for the first 10%: 48.6 MB, or 39 seconds at 10 Mbit/s. A two-hour file moves one block every few minutes and looks frozen. The figure has four formats ("213 of 486 MB", "213 MB of 486 MB", "0.31 GB of 0.74 GB", "42 percent"). There is no sign for unknown length. Empty blocks are 1.11:1.
- **Why it matters:** The person must always see that work continues (Nielsen 1). Apple's guidance: show how much when you know it, and never look stalled.
- **Fix:** Keep ten blocks. The block in progress fills left to right in proportion (a 16 pt block gives 0.6% per point). A figure always stands beside it in tabular digits: "213 of 486 MB" for bytes, "42%" for work. After 10 seconds add "about 4 min left". Unknown length is three blue dots and a verb, never an empty bar. No bytes for 10 seconds: filled blocks turn ink and the text says "waiting for the network". When done the bar gives way to the green tick block.

### 14. Motion is two numbers
- **Where:** 04.
- **What is wrong:** No easing, no stagger, no Reduce Motion, no haptics. Frame 6 "away" is unclear. Nothing limits how fast a large red skyline may flicker on the iPhone listening screen.
- **Why it matters:** WCAG 2.3.1 limits flashes to three a second, with a stricter test for saturated red. WCAG 2.3.3 and Apple's Reduce Motion ask that movement can be turned off. Haptics are disabled during recording unless the audio session allows them.
- **Fix:**
  - **Press:** starts in the same frame as touch or mouse down. 90 ms, cubic-bezier(0.2, 0, 0, 1). Record, stop and key cap travel their rim height; flat blocks travel 1 pt.
  - **Release:** spring with response 0.25 s and damping 0.6: one overshoot of about 0.6 pt, within 1 pt of rest at 150 ms. In CSS: 150 ms cubic-bezier(0.34, 1.4, 0.64, 1).
  - **Record to stop on iPhone:** 220 ms, same spring. 84 pt circle to 72 pt square, radius 42 to 6, the rim stays.
  - **Skyline:** a block that appears stays at least 180 ms and a block that leaves stays away at least 180 ms, so no block changes more than 2.8 times a second. Attack 80 ms ease-out, release 240 ms ease-in. After 300 ms of silence the columns pack down to one row, right to left, 25 ms apart, 150 ms each. The one row and the running time stay, so it never looks stopped.
  - **Writing dots:** land left to right 60 ms apart, each a 4 pt drop in 120 ms. Then one dot at a time hops 3 pt, 300 ms each, 900 ms loop.
  - **Done:** the tick block arrives at 0.8 scale on the release spring, holds 1.4 s, then the capsule fades and rises 4 pt in 200 ms ease-in. "Words waiting" never times out.
  - **Capsule in:** on screen within 100 ms of key down; fade and 4 pt drop, 180 ms ease-out. Nothing in the system runs longer than 300 ms.
  - **Reduce Motion:** no travel, no morph, no stagger, no hop. A press swaps the face to the rim colour. Shapes cross-fade in 120 ms. The skyline steps at most four times a second without tweening. Dots stand still beside their word. Capsules fade in 120 ms.
  - **Haptics on iPhone:** record down: impact rigid, intensity 1.0, fired before the microphone opens. Stop: impact soft, 0.8, fired after the microphone closes so it is not in the recording; this needs the audio session to allow haptics during recording. Copied: notification success. Needs you: notification warning, always the same one. Switcher and pop-up: selection. Toggle: impact light, 0.6. Nothing follows the voice.

### 15. On the iPhone listening row, the time looks like a button and cancel sits beside stop
- **Where:** 02 record "listening"; the listening row prompt; small buttons on 15.
- **What is wrong:** The running time sits in a glass circle identical to the cancel button, so it looks pushable. "12:04" and "1:02:33" do not fit 56 pt. The X that throws the take away is one gap from the stop block, with no way back. On 15 "allow", "try again" and the copy block are drawn under 44 pt.
- **Why it matters:** False affordance. A slip destroys the person's words (Nielsen 5). Apple asks 44 by 44 pt for every touch target.
- **Fix:** The time is plain ink tabular numerals, 20 pt regular, no glass. The X stays glass, at least 24 pt from the stop block. Discarding shows "discarded" with a quiet "undo" for 5 seconds. A small block may look 36 pt high, but its target is 44 by 44.

### 16. Three capsule states are missing their action or say the wrong thing
- **Where:** 21 "hands-free", "needs you", "words waiting"; 25 "paused".
- **What is wrong:** Hands-free has no visible way to stop, though no key is held. "No microphone" has no button, which breaks the system's own rule that yellow always stands beside one button that fixes it. The paused bar still says "recording". The "pastes" button holds a rimmed key cap inside a flat block.
- **Why it matters:** A mode needs a visible exit (Nielsen 3). The status has to match the state (Nielsen 1).
- **Fix:** The hands-free capsule ends with a 24 pt stop block (2 pt rim, target 28 by 44). The attention capsule ends with a 28 pt ink block "allow", and the whole capsule is the target. The paused bar says "paused". Inside a button the ⌘ is a plain glyph with no cap.

### 17. The Dynamic Island cannot follow the voice
- **Where:** 03 iPhone row; the Lock Screen and Island prompts.
- **What is wrong:** A skyline that follows the voice cannot be built in a Live Activity: the system limits how often it updates and runs the animation itself. The row is also drawn with the light palette on black: blue #2456C8 on black is 3.24:1.
- **Why it matters:** A sign that is promised live and arrives frozen or late is worse than a still one.
- **Fix:** On the Island and the Lock Screen the listening sign is a fixed five-column skyline, and the time is the system's own timer text. Always the dark palette there: blue #4C7BEA is 5.33:1, red #F0503A is 5.91:1, and the tick is ink on green.

### 18. There is no accessibility plan
- **Where:** all sheets.
- **What is wrong:** Nothing is said about a capsule that VoiceOver never lands on, about large text with a custom typeface and fixed-size blocks, or about the contrast settings.
- **Why it matters:** The Mac product types into another app. A blind person never sees the capsule, and focus must not leave their text.
- **Fix:**
  - **VoiceOver on Mac:** each capsule state is spoken as an announcement, without moving focus: "Listening", "Writing", "Pasted into Notes", "No microphone".
  - **Labels and traits:** the record block is a button named "Record" that starts a media session; while listening the same element is "Stop". The skyline is hidden. The timer is marked as updating often. Progress is one element: "Voice model, 44 percent, 213 of 486 megabytes". The switcher reads "all, selected, 1 of 3". A take is one element with the actions Copy, Play and Delete. The player track is adjustable in 5 second steps. A key cap reads "right command".
  - **Large text on iPhone:** load the typeface relative to the system text styles and test to the largest accessibility size. From the first accessibility size a row puts its label above its control, and the switcher stacks. The 84 and 56 pt bottom controls stay fixed and use the Large Content Viewer. With Bold Text, bold becomes weight 800 and regular becomes 500.
  - **Differentiate Without Colour:** the six signs already differ by shape. Fix the menu bar dots (finding 9) and draw I and O on toggles.
  - **Increase Contrast, light:** red #B82A19 (5.94:1), blue #1B46A8 (8.08:1), green #1F6B41 (6.21:1), grey text #45433E (9.46:1), soft grey blocks with a 1 pt #6B6962 edge. **Dark:** red #FF6B57 (6.46:1), blue #7FA2F2 (7.20:1), green #5FC78D (8.65:1), grey #C9C6BE (10.60:1).

## Contrast, computed

Text needs 4.5:1. A sign or a state needs 3:1.

| Pair | Ratio | Result |
|---|---|---|
| **Light** | | |
| ink on page | 17.33 | pass |
| grey #6B6962 on page | 5.26 | pass |
| grey on soft grey (placeholder, chip, step numeral) | 4.74 | pass, thin |
| ink on soft grey | 15.61 | pass |
| page white on ink (primary label) | 17.33 | pass |
| page white on red (record label) | 4.19 | **fail** (pure white 4.37, also fails) |
| page white on blue (drop arrow) | 6.21 | pass |
| white tick on green | 3.87 | pass as a sign, would fail as text |
| ink mark on yellow | 10.84 | pass |
| soft grey block on page | 1.11 | **fail** where it is the only cue: selected row, selected pane, off toggle track |
| white knob on soft grey track | 1.16 | **fail** (page white 1.11) |
| unplayed words or track, if soft grey | 1.11 | **fail**; "light grey" on the playback sheet has to be #6B6962 |
| red on page | 4.19 | pass |
| blue on page | 6.21 | pass |
| green on page | 3.87 | pass |
| yellow on page | 1.60 | fails alone; the ink edge rescues it |
| blue block against soft grey block | 5.59 | pass |
| red on soft grey | 3.77 | pass |
| **Through clear glass on the wallpaper #D9D4C8** | | |
| grey text | 3.72 | **fail** |
| red sign | 2.96 | **fail** |
| green sign | 2.73 | **fail** |
| blue sign | 4.38 | pass |
| ink text | 12.24 | pass |
| **Dynamic Island, black** | | |
| light blue #2456C8 | 3.24 | pass, thin; use dark blue (5.33) |
| light red #E03A26 | 4.80 | pass |
| **Dark** | | |
| white on ground | 17.33 | pass |
| grey #A5A29A on ground | 7.10 | pass |
| grey on quiet block | 5.70 | pass |
| ink on warm white (primary label) | 17.33 | pass |
| white on red #F0503A (record label) | 3.40 | **fail** |
| white tick on green #45AE74 | 2.66 | **fail** |
| white on blue #4C7BEA | 3.77 | pass as a sign, **fail** as text |
| quiet block #2A2926 on ground | 1.24 | **fail** where it is the only cue |
| red, blue, green, yellow on ground | 5.10, 4.59, 6.51, 11.85 | pass |
| blue block against quiet block | 3.69 | pass |

## Component specification

Rules for every row. Focus: a 2 pt ink ring (warm white in dark), 2 pt from the block. Disabled: 35% opacity and no movement. Press: 1 pt down in 90 ms unless a rim is named. Sizes are Mac / iPhone. On iPhone every target is at least 44 by 44, whatever the block looks like.

| Component | Size | Radius | Rest | Hover | Pressed | Other states |
|---|---|---|---|---|---|---|
| Record block | 28, rim 2 / 84, rim 6 | circle | face #E03A26, rim #A82616; dark #F0503A, #B5382A | none | face travels the rim height, rim hidden | no disabled state: pressing starts the fix |
| Stop block | 24, rim 2 / 72, rim 5 | 3 / 6 | same reds | none | same as record | appears only while listening or recording |
| Primary button | 32 high, 72 min wide, 16 padding / 50 high full width, or 44 | 3 | ink, label page white, bold 13 / 17; dark: warm white block, ink label | #33322F; dark #EDEAE2 | #45433E; dark #D9D5CB | loading: soft grey, three 6 pt blue dots |
| Secondary button | as primary | 3 | soft grey, bold ink label; dark #2A2926, white label | #E7E3D9; dark #353430 | #DAD5C9; dark #403F3A | Increase Contrast: 1 pt #8C897F edge |
| Quiet button | 28 / 44 high, 8 padding | slab 2 pt thick | bold ink word on a 2 pt ink slab, 3 pt under the baseline | soft grey block behind | #DAD5C9 block | delete: the word "delete" with the bin sign, never red |
| Icon block (copy) | 28 / 36 seen, 44 target | 3 | soft grey, 16 / 18 pt ink glyph | #E7E3D9 | #DAD5C9 | after copying: green tick block for 1.4 s; removed when there is nothing to copy |
| Toggle | 40 by 24 / 52 by 32 | track 3, knob 1.5 | off: soft grey track, #6B6962 knob. On: ink track, page-white knob. Dark off: #2A2926, #A5A29A. Dark on: warm white, ink | track one step darker | knob follows the finger | slide 150 ms; I and O with On/Off Labels |
| Switcher | tray 28 / 40 high, 2 padding | tray 3, segment 1.5 | tray soft grey; selected segment ink with page-white bold label; others bold ink | segment #E7E3D9 | segment #DAD5C9 | slide 150 ms; on glass use the system control |
| Field | 28 / 44 high | 3 | soft grey; 1.5 pt #6B6962 line on the lower edge; placeholder #6B6962 regular | none | none | focus: 2 pt ink line and ink cursor. Error: 2 pt ink line, 16 pt yellow triangle at the end, one sentence below |
| Pop-up | 28 / 44 high | 3 | soft grey, bold ink value, chevron pair 8 by 12, 10 pt from the end | #E7E3D9 | #DAD5C9, then the system's menu | the open menu is always the system's |
| Key cap | 24 / 28 min | 3 | #FFFFFF, 1 pt ink outline, 3 pt ink lower edge | none | held: lower edge 1 pt, cap 2 pt down | a picture, not a button; as a shortcut recorder: 2 pt outline and grey "press keys" |
| Progress | block 12, gap 3 / block 16, gap 4 | 1.5 / 3 | filled blue; the block in progress part filled; empty soft grey; figure beside | none | none | stalled: filled blocks ink. Unknown length: three blue dots |
| Row | 28 / 44 min high | 3 | plain text, no block | soft grey block | #E7E3D9 | selected: soft grey plus a 3 pt ink bar on the leading edge |
| Player | triangle 16 in a 28 / 44 target; columns 3 wide, 2 gap, 2 to 16 high | 1.5 | played ink; unplayed #C9C5BA; "0:02 / 0:06" beside | 2 pt ink playhead | drag anywhere on the track | Increase Contrast: unplayed #8C897F |
| Capsule | 244 by 44 | 22 | regular system glass; 24 pt sign box, 10 pt from the end for circles, 16 for squares; bold 13, ink or white; tabular time; no grey text | none | none | Reduce Transparency: solid #FBFAF6 or #1F1E1C. Increase Contrast: plus 1 pt edge |
| Done sign | 16, 24 or 64 | 3, 3, 6 | green block, white tick; dark: ink tick | | | never a control |
| Attention sign | 16 or 24 | none | yellow, 1.5 pt ink edge, ink mark | | | always beside one button that fixes it |

## Keep

1. **The six state signs differ by shape as well as colour** (circle, square, columns, dots, tick block, triangle). Differentiate Without Colour is passed by construction, and the ink edge on the yellow triangle rescues a colour that is 1.60:1 on the page.
2. **The rim on record and stop, and the press that removes it** (04, frames 1 and 2). It answers the owner's complaint. Keep it exclusive.
3. **The system's parts stay the system's:** glass bars, menus, the pop-up's open menu, the iPhone search at the bottom.
4. **Honest words beside every sign:** "213 MB of 486 MB are kept", "pasted into Notes", a running time, and yellow always with the button that fixes it (15).
5. **The type rule:** bold lowercase is the app speaking, regular with capitals is the person's own words. On the iPhone, the words are the playback timeline.

## Sources

- Apple Human Interface Guidelines, Accessibility (control sizes: 44 by 44 pt touch targets; Mac default 28 by 28, minimum 20 by 20): https://developer.apple.com/design/human-interface-guidelines/accessibility
- Apple Human Interface Guidelines, Materials (regular and clear glass, dimming layer): https://developer.apple.com/design/human-interface-guidelines/materials
- Apple, ConcentricRectangle: https://developer.apple.com/documentation/swiftui/concentricrectangle
- Apple, Displaying live data with Live Activities: https://developer.apple.com/documentation/activitykit/displaying-live-data-with-live-activities
- Apple Developer Forums, refreshing the Dynamic Island often: https://developer.apple.com/forums/thread/758465
- W3C, Understanding 1.4.11 Non-text Contrast: https://www.w3.org/WAI/WCAG22/Understanding/non-text-contrast
- W3C, What's New in WCAG 2.2 (target size, focus): https://www.w3.org/WAI/standards-guidelines/wcag/new-in-22/
