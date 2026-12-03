# Bauspiel v2: craft review (light and dark, 1300 px)

Reviewer lens: visual craft of the whole page. Source: shots/crit/*-light-* and *-dark-* tiles (36 tiles, 1300 px).
Status: complete.

## The 12 faults that matter most, ranked

1. marks-light-02/03/04: the section shows the runner-up mark in full (four panels), seven lost marks and three rejected wordmarks at the same weight as the chosen mark, and the page ends on rejected work. Move "second", "lost" and the wordmark trials to a linked explorations page.
2. All sections: no middle heading level. h2 76 px, then h3 12 px grey for whole chapters ("tools", "capsule", "lost", "menu bar and tray", "the name"). Add sub-section titles at 28/32 bold ink, 64 px above.
3. All sections: explanatory text uses two faces and six sizes (12, 13, 14, 15, 16, 19); `.why`, motto and `.mk-note` are Geologica 400, a weight the scale lacks, while the system gives sentences to the platform face. All sentences in `--text`: 20/28, 15/20, 13/18.
4. icons-light-01 signs: `.why` says "Eight carry a meaning in colour" but play and pause are ink. The drawn signs ignore the stated keylines (record 16, stop 14, play 11 x 12 units vs circle 20, square 18, triangle 22), so play is the smallest sign in its row. Move play/pause to tools; redraw on the keylines.
5. icons-light-01/02: about 80 lines of grey notes. Delete the sign notes; keep tool notes only where the drawing departs from habit (about 10 of 28); cut the writing/more, hands-free and platform paragraphs to one line each.
6. shape-light-01: three icon blocks are empty squares (grid demo, targets 44 and 28). `class="ic copy"` should be `ic ic-copy`.
7. marks-dark-01..03: the light desktop gradient (#DED8CC to #B7C0C8) stays light in dark, four bright slabs on #161616; its blue-grey is off-palette. Home screen neighbours are blue and orange; the white "OpenRamble" label is unreadable. Use `.mk-wd` in dark, warm soft gradient in light, grey neighbours.
8. controls-light-01/02: the Mac divider jumps from x 1083 to 737 ("record, needs you", "switcher") and 910 ("wrong" field). Keep it at 1083 in every row.
9. hero-light-01: 58 % of the play panel is empty at rest, and "Bauspiel" starts 11 px right of the kicker and motto. Show the grey resting bars or centre the disc; `h1 { margin-left: -.07em }`.
10. scenes-light-01/02: phone strip overruns the column by 9 px (ends x 1256, column 1247); capsule shadows are clipped by `overflow-x: auto` in the needs-you row; the three-backgrounds row has no label.
11. controls-light-01/02: record focus ring is off centre (8 px clearance above, 2 px below the rim); switch "pressed" is identical to "on"; "delete" row duplicates "quiet action".
12. controls-dark-02 and marks: rule breaks. Dark key cap rim (#A5A29A) is lighter than its face (#2A2926), so the "darker lower edge" reads as a highlight; marks write "iphone", "mac", "windows", "gnome" against "a name keeps its capital".

## Keep

1. The controls table: one control per row, one state per column, Mac at the end. Clear and honest.
2. The menu bar and tray table in marks: actual-size chip beside the pixel enlargement, per platform, per state.
3. The iPhone strip plus the capsule-per-platform table: the system shown in place, not in isolation. (Close fourth: colour's "in colour / without" strip.)

## Per section notes

### hero (hero-light-01, hero-dark-01)

- The play panel is bottom-heavy at rest. The red disc and the state line sit in the lowest third; the top 60 % of a 550 x 370 soft box is empty (the words line is a blank `&nbsp;` and the bars are scaled to zero). At first sight the panel reads unfinished. Fix: at rest, show the bars in their grey "wait" state (`.sky.wait`) so the stage is drawn, or vertically centre the disc + state (`align-content: center` on `.play`) and let words appear above it later.
- "Bauspiel" is optically indented. Measured: the B's stem starts at x 64 while the kicker and the motto start at x 53. At 148 px that is an 11 px misalignment, the most visible one on the page. Fix: `h1 { margin-left: -.07em }` (about -10 px), check by eye.
- Measured: the motto's descenders end at y 423 and the panel ends at y 426, so the bottom edge holds. The red disc and state line occupy y 270 to 404 of a panel that runs 56 to 426: 58 % of the panel is empty above the disc.
- Rule break (page vs. system): the motto is a sentence set in Geologica regular (`.motto` uses `--face` 400). The system says Geologica is bold, short, lowercase labels and titles; sentences use the platform face. Same for every `.why` line on the page and for the kicker, which is title case ("OpenRamble design system"). Either the page is exempt (then say so nowhere, just accept it) or set `.motto` and `.why` in `--text`. I would set them in `--text`: the page then demonstrates its own two-face rule in its first ten seconds.
- Dark: fine. The panel (#302F2B) on #161616 holds; the red disc's rim reads.

### scenes "in place" (scenes-light-01/02, scenes-dark-01/02)

- Column overrun: the phone strip runs from x 52 to x 1256; every other element on the page ends at x 1247. The last phone sticks out 9 px past the column. Cause: `.sc-strip { margin-inline: min(0px, calc(50% - 50vw + 24px)) }` makes the strip 28 px wider than the column at 1300. Fix: at widths where five phones fit, set `margin-inline: 0` and size the phones so 5 x w + 4 x gap = column width (for example w 224, gap 19).
- Clipped shadow, light: in the capsule table the "needs you" row (Mac glass and Windows capsules) shows a hard horizontal edge where the soft shadow is cut off about 20 px under the capsules. Cause: `.sc-tw { overflow-x: auto }` clips the y axis too. Fix: `.sc-tw { padding-bottom: 24px; margin-bottom: -24px }`, or `overflow: visible` above 1144 px.
- Crowded last row: the "no microphone allow" capsules nearly touch the next column (iPhone ends x 522, Windows starts x 535; Windows ends 765, Linux starts 777; Linux ends 1005, terminal starts 1018). 12 px between unrelated objects is less than the 16 px gap inside the row heads. Fix: `column-gap: 24px`, or shorten the label to "no mic" in the table.
- The three backgrounds row at the bottom (light, mid grey, black, each with a glass capsule) has no caption. A reader cannot tell what it proves. The flat #7C7C7A middle panel is the deadest surface on the page. In dark mode the #F4F4F2 left panel is the brightest object in the whole dark page. Fix: give it one h3 ("glass over anything") or delete the row; the Mac desktop above already shows glass over a window.
- The keycap line ("right ⌘  hold, speak, let go") is centred under the desktop while every other label on the page is left aligned on the column. It floats. Fix: left align it at x 52, or put it inside the desktop frame bottom left like a caption.
- "needs you" phone has three focal points: yellow sign, ink "open settings", and a red record disc that cannot work while the microphone is off. One clear focus per screen is the owner's rule. Fix: show the disc at rest but greyed (soft fill, no rim) or drop it in this state.
- The phone timestamps jump (9:30, 12:50, 12:51, 12:51, 9:31). Noise without meaning. Fix: 12:50, 12:50, 12:51, 12:51, 12:52.
- Type sizes: section h3 labels ("iPhone", "Mac", "capsule") are 12 px bold grey, and the table sub-captions ("regular glass", "only on a long wait") are 12 px regular grey. At 1300 px these are the smallest text on the page and they label the biggest objects. Fix: h3 to 15 px (the .t-label/.t-note step) with ink colour; sub-captions to 13 px (.t-meta).
- Dark: the iPhone island capsule (#000) on #161616 almost disappears; acceptable as realism, but in the table it makes the iPhone column look empty-centred. The Mac window (#1a1a1a-ish) is nearly the page colour. Acceptable.
- Prose: `.why` "The same blocks where people meet them: under a thumb, at a cursor, over any window." Cut to "Under a thumb, at a cursor, over any window."

### icons "signs and icons" (icons-light-01..03, icons-dark-01..03)

- Factual contradiction: the `.why` says "Eight carry a meaning in colour", but the eight signs shown include play and pause, which are ink. Six are coloured. Either move play and pause to the tools list, or change the line. The system rule is "signs have colour, tools are ink", so play and pause belong with the tools.
- Size inconsistency in the signs grid: record disc ~64 px and done ~72 px, but play is ~46 px and pause ~44 x 56 px in the same row. The grid says triangle 22, so play should be the largest of the row, not the smallest. Fix: draw play and pause at the same 24-unit scale as the others (play ~70 px at this size).
- The writing dots sit lower than every other sign in the row (centre y ~1017 vs ~993). Intended ("they sit on the line"), but in a grid of centred specimens it reads as an alignment error. Fix: in the specimen grid, align all eight to one baseline at the bottom of the glyph box, so the dots' low position is shared by all.
- Three levels of text per sign (name, ink one-liner, grey 2-line note) is too much. 8 signs x 3 lines. Fix: keep name + ink one-liner; delete the grey notes or keep at most the three that change behaviour (record "red, because red is you", done "nothing is printed on green", needs you "stands on ink").
- Rules row: four rules in a three-column grid leave "16 pixels is its own drawing" alone on a second row. Fix: four columns, or cut one. "parts 3 units thick, gaps 2" repeats the caption "every member 3 units thick, every gap 2" right above it; cut the rule.
- The bold lead-ins end three different ways: with a period ("solid shapes only."), a comma ("parts 3 units thick, gaps 2,"), and nothing ("16 pixels is its own drawing"). Pick one (no punctuation).
- Casing is inconsistent across the section's sentences: grey notes are all lowercase even after a full stop ("a disc, as on every recorder. red, because red is you."), while the rules row, the writing/more note, "hands-free" and "on each platform" use sentence case. Sentences are the platform face's job, so use sentence case everywhere a sentence appears.
- Top block is unbalanced: the grid diagram, the tool diagram and the kit sit in the left 70 %; the right ~360 px are empty. The kit glyphs (~30 px) are a big scale drop from the 212 px diagrams beside them. Fix: three equal columns (grid, tool, kit), the kit at 2 x 4 with 48 px glyphs.
- The tools list: 28 notes of two grey lines each, ~56 lines of prose. The `.why` promises "each says why it is not the usual drawing", but many say only what the usual drawing is ("file: a page with its corner folded over", "folder: a block with a tab, as in every file window", "download: an arrow landing on the floor"). Fix: keep notes only where the drawing departs from habit (delete, more, close, back, microphone, sound out, key, your words, meeting, on this device), delete the rest, and keep the name.
- Cut the "writing lies down, more stands up." paragraph to its bold line; the specimen beside it already shows it.
- Cut "on each platform." to one line: "Mac and iPhone keep system symbols for common tools. Windows and Linux use this whole family."
- Cut "hands-free: no icon." to its bold line plus "The word wins."
- The grid caption promises keylines "circle 20, square 18, triangle 22". The drawn signs do not follow them: record disc 16 units, stop 14, done 18, needs-you triangle ~20, play 11 x 12, pause 11 x 14. That is why the specimen row looks uneven (needs you is the biggest object, play the smallest). Fix: redraw record at 20, stop at 18 (the 0.857 squaring can stay as a ratio), play at the 22 triangle keyline, pause at 18 tall; or change the caption to what is drawn.
- Dark: the "needs you" note says "it stands on ink, so it shows on white", but in dark the triangle's edge becomes yellow (`--yellow-edge: #F7CD3A`), so the note is false in dark. The inverse family panel (cream) is the largest bright slab on the dark page; acceptable because it demonstrates the inverse, but it pulls the eye harder than anything above it.

### controls "every state" (controls-light-01..03, controls-dark-01..03)

The table is the strongest structure on the page: one control per row, one state per column, a 173 px state grid that holds from x 52 to x 918. Faults:

- The Mac column wanders. In most rows the divider and the Mac sample sit at x 1083. In "record, needs you" and "switcher" the divider jumps to x 737; in the "wrong" field row it is at x 910. Cause: `.cells .mac.w2/.w3 { grid-column: span 2/3 / -1 }`. A vertical rule that moves from row to row breaks the one structure the table has. Fix: keep the divider at x 1083 in every row; right-align wide Mac samples so their right edge meets 1248 and let them overlap the empty state columns without the rule, or move wide Mac samples under the row on their own line.
- "record, needs you" is the emptiest row: two stacks on the left, then x 737 to 1248 is blank except a small Mac line at the bottom. Inside each stack the warning line is left aligned while the ink button and the disc are centred on each other, so one cell has two alignments. Fix: left align the button and the disc with the warning line (x 52 and x 398), and keep the Mac sample in the last column.
- Keyboard focus ring on record is off centre: the ring has 8 px clearance above the disc and about 2 px below the rim (`outline-offset: calc(var(--rim) + 2px)` measured from the button box, not from disc plus rim). Fix: draw the ring as a circle centred on disc plus rim, shifted down by rim / 2 (3 px at iPhone size), clearance 5 px all round. Same on stop.
- Switch "pressed" is pixel-identical to "on" in both looks. A state column with no visible change says the state is missing. Fix: show the knob stretched 4 px toward its travel when pressed, or delete the column.
- The "delete" row repeats the "quiet action" row (underlined bold word, same four states). The only idea in it is "never red". Fix: delete the row and put "never red, even for delete" in the quiet action note.
- In "a take in a list", the "search match" sample is one line and is vertically centred, so its first line sits 22 px below the first lines of "rest" and "chosen". Fix: `align-items: start` on that row.
- Rule drift on blue. The brief says blue = the app is writing. Here blue also means "busy" (blue dots on a busy "continue"/"export"/"undo") and "downloading" (blue progress blocks for 213 of 486 MB). That is the app working, not writing. Either widen the rule to "the app is working" everywhere (system.css already says that) or draw download progress in ink.
- Pop-up uses the platform face at regular weight ("English") in a soft block. Every other soft push block holds a bold Geologica word. The pop-up then reads like a field. If the value is deliberately the person's data, say nothing; otherwise set it 700 in `--face`.
- Dark: the key cap's rim is lighter than its face (`--key-face: #2A2926`, `--key-edge: #A5A29A`). The rule says a rim is a darker lower edge; in dark it reads as a lit line under the key, not depth. The red rim in dark is correctly darker. Fix: dark key face #3B3A36 with a #000 rim, keep a 1 px inset edge in `--edge`.
- Light: the key face is pure #FFFFFF, the only pure white on the page and outside the palette (page is #FBFAF6). Fix: use `--page` or a one-step lighter page tint.
- The state labels under each sample ("rest", "pointer over", "pressed") are 12 px bold grey. Readable, but the smallest text in the table. 13 px would match the row notes.
- Prose: `.why` "Every block you can push, in every state it can be in, and every one of them works." Cut to "Every block you can push, in every state." The closing note "These blocks live in the app's own pages. In Settings, sidebars, toolbars, menus and alerts, the system's own controls take input." Cut to "In Settings, menus and alerts, the system's own controls take over."
- Dark is otherwise good: ink inverts to cream cleanly, focus rings read, soft blocks hold.

### type "two faces" (type-light-01/02, type-dark-01/02)

Clear section, the best single idea on the page ("the app" vs "you", side by side). Faults:

- The "roles" row (label / words / note / meta) repeats four rows of the scale table directly below it. The section shows the same thing twice. Fix: delete the roles row.
- Two column systems stacked 60 px apart: the scale table's specimens start at x 380, the language samples start at x 204. The eye reads them as one list and sees a jog. Fix: put the language text at x 380 (same grid template as `.tscale`).
- Label style changes between adjacent tables: scale rows are labelled in bold Geologica 15 ("display", "title"); language rows in 13 px grey platform face ("Russian", "Greek"). Fix: one label style for both.
- The two captions under "the app" and "you" sit 3 px apart vertically (y 515 vs 518). Fix: align the caption row on one baseline (`align-items: end` on the specimens, captions in their own row).
- "states carry no ellipsis and no dash. The three blue dots already say it is not finished." The specimen above shows "writing" with no dots. The proof is missing. Fix: show the three blue dots beside "writing".
- "timer 17 13" breaks the "size / leading" pattern of every other row. Fix: "17 / 22", "13 / 16".
- The page's own sentences break the rule this section teaches. `.why`, `.motto` and `.mk-note` are Geologica at weight 400, a weight the scale does not have ("Geologica is 700 from 15 up and 600 below"). See the global note on caption type.
- Prose: `.why` "The app speaks in round Geologica; what you said stays in your device's own face, which has every letter you can say." Cut to "The app speaks in Geologica. Your words stay in your device's own face."
- Dark: equal to light. Good.

### colour "four colours" (colour-light-01, colour-dark-01)

- Title says four colours; the top row shows five equal swatches because ink sits among them at the same size. That weakens the one idea. Fix: move ink to the ground row (page, soft, edge, grey, ink). The top row then is exactly four.
- The grid changes three times in one section: 5 columns (colours), 5 (Increase Contrast), 4 (ground), then a label column plus 6 (signs in colour / without). Edges do not line up between rows. Fix: moving ink down makes the ground row 5 columns; the sign strip can use the same 5 + label or sit on 6 equal columns with no label column.
- Naming drift on blue: here "the app is working"; in signs it is "writing, your words are on the way". Pick one word and use it in both.
- Rules row repeats the `.why`: "colour only fills a sign, never words, lines, tints or another control" says what the `.why` already said. Cut the rule. "A sign needs 3" means 3:1 contrast; write "3 : 1" so it is not a riddle.
- Bold lead-ins end three ways again ("numbers are measured" no stop, "colour only fills a sign," comma, "red is never danger." stop).
- Dark: good. The yellow swatch correctly loses its ink edge; ink becomes a cream slab.
- Strong: the "in colour / without" strip is the clearest proof on the page that the signs survive without colour. Keep.

### shape "shape and size" (shape-light-01, shape-dark-01)

- Bug: three icon blocks are empty soft squares (the 4 px grid demo at x 317, y 430; targets iPhone 44 x 44 and Mac 28 x 28). The markup uses `class="ic copy"`; the icon class is `ic-copy`. Looks unfinished in both themes. Fix: `class="ic ic-copy"`.
- "16 inside the edge  8 between  44 and 28 tall" captions point at nothing. The 4 px grid texture is too faint to show either distance. Fix: draw the 16 and 8 as two dimension marks in `--edge` on the demo, or delete the captions.
- The 4 px grid demo is small (320 x 120) and the right 250 px of its quadrant are empty. Fix: let the demo fill the quadrant width.
- The 2 x 2 layout is calm and the rim quadrant ("rim 6, rim 5, rim 2 | flat, flat" and one sentence) is exactly one idea. Keep.
- Dark: same quality as light.

### motion "how it moves" (motion-light-01, motion-dark-01)

- Static tiles cannot show motion. I judged layout only.
- Rows are 160 px tall with about 50 px of content; the stage column ends near x 724 and the next 460 px before "again" are empty. The rows feel like an empty table. Fix: shorten rows to 112 px, or move "again" right next to the stage.
- The "listening" stage sits at the bottom of its stage (y 805) while every other stage is centred on its label (y ~760). Static, it looks misaligned. Fix: centre the sky's resting row on the label block.
- Five identical "again" buttons in a column. Consider playing each demo when it scrolls into view and keeping one "again" per row as a quiet text button. Owner's call.
- `.why` "nothing takes longer than 300 ms" is contradicted on the page by the 900 ms dot loop and the 1.05 s hero dots, unless loops are excluded. Fix: "No transition takes longer than 300 ms."
- Cut the Reduce Motion note to "Reduce Motion: nothing travels; shapes cross-fade in 120 ms."
- Dark: equal to light.

### marks "the mark" (marks-light-01..04, marks-dark-01..04)

- The section says four things: the chosen mark, a full presentation of the runner-up ("second": hero, sizes, six looks, home screen, the same four panels again), seven "lost" marks, and three rejected wordmarks. Rejected work is shown at the same weight as the decision, and the page ends on it. Fix: keep the chosen mark, the menu bar table and the chosen lockup. Move "second", "lost" and the three wordmark trials to a separate explorations page linked in one line.
- Dark is worse than light here. The presentation panels (`.mk-wl`, #DED8CC to #B7C0C8) stay light in dark: four large bright panels on #161616, the brightest area of the dark page. The gradient's blue-grey end is also off the warm palette and reads like a generic icon mock-up. Fix: in dark use `.mk-wd`; in light use the page's own soft gradient (the one under the Mac scene).
- Home screen strip: the neighbour icons are flat blue (#7FA6D9-ish), orange and sage. On a page where blue means "the app is working", a blue square next to the mark is noise. The "OpenRamble" label is white 12 px on a light gradient with a text shadow, hard to read. Fix: neighbours in soft-2, soft-3 and edge greys; label in ink, or put the strip on the dark wallpaper.
- Names lose their capitals: "iphone", "mac", "mac 128", "windows", "gnome". The type section's own rule: "A name keeps its capital." The scenes section writes "iPhone" and "Mac". Fix: iPhone, Mac, Windows, GNOME.
- The hero pair is 15 px left of the panel centre (pair spans x 315 to 956 in a panel centred at 650). Fix: centre on the visual mass.
- "lost" is seven tiles in a four-column grid; the second row has an empty fourth cell. Moot if the block moves.
- Wordmark trials: the three captions start at y 532, 523 and 528. Fix: align captions on one line.
- Prose: the menu bar paragraph is four lines ("One picture per state, never animated. The triangle stays and what is cut into it changes: listening, the tall column breaks through the point; writing, three dots; needs you, the warning sign. Done has no picture: the mark goes back to ready."). The table already shows each state. Keep "One picture per state, never animated. Done goes back to ready." The `.why` second sentence ("The same mark sits in the menu bar and shows what the app is doing.") duplicates the menu bar block; cut it.
- The menu bar table label column is 130 px; the controls and type tables use 150 px. Fix: 150 px everywhere so table edges stack down the page.
- The "snippets" tool icon (two quote marks) is the same drawing as the "second" mark. If the second mark ever ships, the tool and the brand collide. One more reason to take "second" off this page.
- Strong: the menu bar and tray table (actual-size chip beside a 96 px pixel enlargement, per platform, per state) is the most convincing block on the page. Keep it exactly.

## Global faults (across sections)

1. Missing middle level in the hierarchy. h2 is 76 px; the next level (h3) is 12 px bold grey. Sub-sections that are whole chapters ("tools", "capsule", "Mac", "second", "lost", "menu bar and tray", "the name", "the whole family") are labelled at the smallest size on the page, so long sections (icons, marks) read as one endless scroll. Fix: sub-section titles at 28 / 32 bold ink (`.t-title`), 64 px above; keep 12 to 13 px only for table heads and state labels.
2. Caption type is inconsistent. Explanatory text uses two faces and six sizes depending on the section: `.why` Geologica 400 19 px; `.mk-note` Geologica 400 16; `.mk-lost` and wordmark captions Geologica 400 14; `.t-note` and `.rules` platform 15; sign, tool and motion notes platform 13; table sub-captions Geologica 400 12. Geologica 400 is not in the system's scale and the system gives sentences to the platform face. Fix: every sentence in `--text`. `.why` 20 / 28 grey, notes 15 / 20, meta 13 / 18. Delete 12, 14, 16 and 19.
3. Casing of sentences is inconsistent: grey notes in icons and marks run lowercase across full stops ("a disc, as on every recorder. red, because red is you."); rules rows, `.why` and closing notes use sentence case. Fix: sentence case for every sentence; lowercase stays for the app's labels.
4. Bold lead-in + grey continuation pattern ends with a stop, a comma or nothing, at random (icons rules, colour rules, type rules). Fix: no punctuation after the bold lead-in, sentence case after.
5. Sub-section spacing drifts: `.sc-sub` 96, `.ic-h` 88, `.mk-h` 96. Section spacing 128 is consistent. Fix: 96 everywhere.
6. Prose volume. The page has roughly 120 lines of grey explanatory text, most of it in icons (8 sign notes, 28 tool notes, four paragraphs) and marks. The owner wants very little prose. The single biggest cut: delete the grey sign notes and two-thirds of the tool notes (list above).

## What I could not check

- Motion and interaction: tiles are static. I could not see the hero record interaction, the springs, the 300 ms claims, hover, focus or the "again" demos running.
- Phone tiles were outside my lens; I did not open them.
- The footer (`parts/95-end.html`) is not in any tile I was given.
- Contrast numbers were not re-measured; I trusted the swatch labels.
- Increase Contrast and Reduce Motion modes were not rendered.
- Whether Geologica actually loaded in the shots: the single-storey "a" is visible, so I assume it did.
