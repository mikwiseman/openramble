# Bauspiel v1 review: icons, signs and marks

Reviewed on 3 December 2026. I read sheets 01, 02, 03, 05, 06, 11, 12, 14, 20, 21, 22, 24, 25, 28, 40 and 41, the current icon, and the prompts in `gen/bauspiel.py`.

## Verdict

The five state signs are the best part of Bauspiel, because a person can tell ready, listening, writing, done and needs you apart by outline alone. The marks around the five signs are weaker, for the following reasons:

- The new app icon shows a bar chart in the four colours that Google uses.
- The menu bar glyph tells its state only by the colour of a dot.
- The interface icons are drawn in two different styles.

I recommend rebuilding the current triangle on the block kit and using it as the one glyph on every platform. I also recommend reducing the custom icon set to eight signs.

## How I judged

I judged the design and treated the drawings as approximations. The contrast figures are WCAG contrast ratios that I computed from the hex codes in the palette. The figures for red and green colour blindness come from the Machado 2009 simulation at full strength. I did not render any icon at a small size, so every statement about 16 px is arithmetic on pixels and still needs a check on a screen.

## Findings, most important first

### 1. The new app icon shows a bar chart, and it breaks the colour rule

**Where.** Sheet 06, app icon "new", and the `MARK` text in the prompts.

**What is wrong.** Three columns of different heights on one baseline are the usual drawing of a bar chart, and no part of the mark refers to a voice or to written words. Red, blue, yellow and green on a white tile are also the colours of Google's app icons, so on a Home Screen the icon will look like a member of that family. The system says each colour has one meaning, but in the icon yellow is a roof and blue and green are decoration. A person therefore learns the wrong meaning for three colours from the icon. In one colour the columns have nearly the same tone. The relative luminance is 0.19 for red, 0.11 for blue and 0.21 for green, and red against green is 1.08:1. In the clear and tinted appearances a person will therefore see three bars of one tone under a lighter arrow. At 16 px the columns are 4 px wide with 2 px gaps, so they fill the whole width. The 4 px roof and its column then form an arrow that points up.

**Principle.** Apple's guidance for app icons asks for one idea expressed "in a simple, unique way with a minimal number of shapes". The same page says an icon must stay "visible, legible, and recognizable, regardless of its appearance variant".

**Fix.** Do not ship the three coloured columns. Use the rebuilt triangle from finding 2, at the sizes given in the construction specification.

### 2. The kept triangle is the better mark, but it has to be rebuilt

**Where.** Sheet 06, app icon "kept" and menu bar "kept", and `current-icon.png`.

**What is wrong.** The current mark has eight bars and the redrawn mark has five. Five bars and four gaps inside a 16 px triangle leave about 1 px for each bar. The five bars are also nearly symmetrical, so they look like a histogram. In one colour, a triangle with thin upright marks inside it is close to the warning triangle, and Bauspiel now uses a warning triangle for "needs you".

**Principle.** Apple asks designers to "avoid extremely thin line weights" in app icons. GNOME asks for "2px strokes for the main features" of a 16 px icon and says to avoid 1 px strokes.

**Fix.** Cut three columns into the triangle, in the order short, tall and medium. Each column is two modules wide and each gap is one module wide. The columns stand on a base that is two modules thick. Fill the columns with red in the app icon and leave them open wherever the mark is shown in one colour. Make the likeness to the warning triangle deliberate, as finding 4 describes.

### 3. At 16 px the three column glyph looks like a signal strength icon

**Where.** Sheet 06 "menu bar", and the glyph in sheets 20, 22, 40 and 41.

**What is wrong.** Three bars on one baseline, placed beside the Wi-Fi and battery icons, are the usual drawing of signal strength. The drawings on sheets 40 and 41 show bars that rise from left to right, and a small version of the design will be read the same way. The roof on the tall column turns it into an arrow, so the glyph can also be read as "upload" or "growth". Three columns of 4 px and two gaps of 2 px use all 16 px, so no corner is free for a badge.

**Principle.** Microsoft's guidance for the notification area says to "prefer icons with unique outlines over square or rectangular shaped icons". Apple's guidance says a menu bar icon is defined by black and clear areas only, so the outline has to do the work.

**Fix.** Use the triangle as the glyph on every platform. On a 16 px grid the triangle is 16 px wide and 14 px tall. The three cut columns are 2 px wide with 1 px gaps, and they stand on a 2 px base. Their heights are 2, 5 and 3 px. The thinnest wall of the triangle is about 1 px, beside the top of the third column. The top right corner of the 16 px square stays empty, and a 5 px dot fits there with 1.5 px of clearance.

### 4. The menu bar and tray glyph shows state only through the colour of a dot

**Where.** Sheet 03, row "menu bar", sheet 06 "menu bar", and sheets 20, 40 and 41.

**What is wrong.** Listening is a red dot and writing is a blue dot, so the two states have the same shape. A template image is an image where macOS keeps the shape and ignores the colours, and it is the standard form for a menu bar icon. As a template the two dots are identical. A person with red and green colour blindness has the same problem on every platform. The yellow triangle badge is about 5 px wide, where a triangle and a dot look the same, and yellow on a light menu bar has a contrast of only 1.60:1. The prompt for sheet 41 gives no dark value for the blue dot on the black GNOME bar. The light palette blue has 3.24:1 against black, and the dark palette blue has 5.33:1. macOS also shows its own orange dot whenever an app uses the microphone, so a red dot beside the glyph repeats the system's signal in a second colour.

**Principle.** WCAG success criterion 1.4.1 says colour must not be the only way to tell two states apart. Microsoft says to "use icon variations or overlays to indicate status" and warns against changing status too often.

**Fix.** Keep the triangle constant and change what is cut into it. Add colour only where the platform keeps it.

- **Ready.** The triangle with three cut columns.
- **Listening or recording.** The same triangle and a solid dot 5 px wide in the empty top right corner. Where colour is kept, the dot is #E03A26 on a light bar and #F0503A on a dark bar.
- **Writing, or transcribing a file.** The three columns are replaced by three cut dots, each 2 px wide, on the base row.
- **Done.** No sign. The glyph returns to ready, and the capsule shows the tick.
- **Needs you.** The columns are replaced by a cut exclamation mark with a stem 2 px wide and 4 px tall, a 1 px gap and a 2 px dot. The glyph is then the standard warning triangle.

On Windows the tray needs an ink drawing for a light taskbar and a warm white drawing for a dark taskbar. The GNOME top bar is black in both styles, so GNOME needs the warm white drawing. A GNOME desktop without the AppIndicator extension has no tray, so on that desktop the capsule has to show every state alone.

### 5. The red circle has three meanings and no form in one colour

**Where.** Sheets 01 and 03 (ready), sheets 05, 20, 21 and 40 (inside the listening capsule), sheets 02 and 03 (listening capsule without it), sheet 25 (paused bar) and sheet 14 (Lock Screen control).

**What is wrong.** On iPhone the red circle is a button that starts a take, so it is shown while the app is not recording. In the Mac capsule the same circle is shown while the app is recording. In the paused bar it means "continue". Sheets 02 and 03 draw the listening capsule without the circle, so the system has two versions of one capsule. The circle in the capsule also carries the darker lower rim, which the system reserves for a block that can be pushed. The system text says only the record block has depth, but the `STOP` text gives the stop block the same rim. Sheet 06 then draws stop flat, and sheet 01 draws it with a rim. A solid disc also means "record" only while it is red. As far as I know, iOS draws the symbol of a Lock Screen or Control Center control in a single colour that the system chooses, and a plain white disc in a glass circle has no meaning. The same happens in tinted widgets and in StandBy at night. Please confirm the Lock Screen control on a device.

**Principle.** The system's own rule is one sign for one meaning. A sign that looks as if it can be pressed should also be a control that can be pressed.

**Fix.** The red circle means "start" and nothing else. The listening state is the skyline alone, so remove the circle from every listening capsule. The rim appears only on the record and stop blocks that a person can press, at 44 pt or larger. The rim is one fourteenth of the block's height, which is 6 pt on the 84 pt record block, and it is 0 while the block is pressed. For one colour, draw record as a disc 12 units wide inside a ring that is 20 units wide and 2 units thick, on the 24 unit canvas.

### 6. Stop, done and "you" are all small squares

**Where.** Sheets 01 and 03 (stop and done), sheet 14 (stop in the Live Activity), sheet 24 ("you"), sheets 21 and 40 (done as a status), and sheet 28 (the "setup" pane icon).

**What is wrong.** The square outline is used for three signs:

- A red square means stop.
- A green square with a tick means done.
- A small red square marks every turn spoken by "you".

On sheet 28 an ink square with a tick is also the icon of the "setup" pane, which is a fourth use of the outline. Red and green also have almost the same luminance, 0.19 and 0.21, so they differ by 1.08:1, and by 1.16:1 in the simulation of deuteranopia. The white tick is then the only difference, and at 16 pt the tick is about 2 pt thick. A filled square with a white tick is also the drawing of a checked checkbox on macOS, Windows and GNOME. On sheet 40 the line "installed and ready" looks like a checkbox that a person could clear.

**Principle.** WCAG 1.4.1 applies again. A status sign should also not look like a control that a person can change.

**Fix.** The square belongs to stop only. Draw done as a thick green tick with no container, made of two slabs 3 units thick with arms of 7 and 13 units. Mark "you" with a red column 4 pt wide and as tall as the capital letters of the name, and mark "others" with an ink column. The two columns repeat the two skylines of the recording bar.

### 7. Two icon styles are mixed, and the icon list does not match the screens

**Where.** Sheet 06 "interface", compared with sheets 12, 14, 24, 25 and 28.

**What is wrong.** Sheet 06 defines solid block icons, but the screens use thin outlined icons in the system bars. The glass bar on sheet 12 has a solid play sign and a solid spark beside an outlined copy icon and an outlined share icon. The settings toolbar on sheet 28 has a solid gear, a solid tick square, an outlined book and a solid info circle. The list on sheet 06 also does not match the screens. Microphone, screen and delete are on sheet 06, and I found no screen that uses them. Camera, share, transform, more, back, skip 15 seconds, globe, return and backspace are used on screens and are not defined. On sheet 14 a plain left arrow stands for backspace, and people know a left arrow as "back". On sheet 24 the text "15" with an arrow stands for skipping 15 seconds, and it is not the sign people know for that action.

**Principle.** Apple says all interface icons in an app "need to use a consistent size, level of detail, stroke thickness (or weight), and perspective". Apple also says to "use the same icons as the system to represent actions such as Copy, Share, and Delete, wherever they appear". GNOME gives the same advice for search, menu, back and share. Bauspiel's own platform rule says that the parts of the operating system stay standard.

**Fix.** Split the icons into two groups.

- **Signs.** Eight custom solid block signs, which are record, stop, play, pause, listening, writing, done and needs you, and the brand glyph. Colour appears only in this group.
- **Tools.** Every other action uses the platform's own symbol in ink. On Apple platforms the HIG table of standard icons gives `document.on.document` for copy, `trash` for delete, `magnifyingglass` for search, `square.and.arrow.up` for share, `ellipsis` for more and `pencil` for rename. Use `gobackward.15`, `goforward.15` and `delete.left` for the skip and backspace keys. Use Segoe Fluent Icons on Windows and the Adwaita symbolic icons on GNOME.

Export the eight signs as custom SF Symbols, so that they align with text and follow the weight of the label beside them.

### 8. The icons have no keylines, no optical corrections and a radius that does not scale

**Where.** Sheet 06 "interface", and the "3 pt corner radius" rule in the system text.

**What is wrong.** A keyline is a guide shape on the drawing grid that keeps icons of different outlines at the same apparent size. Every icon on sheet 06 fills the same outer box, so the stop square looks larger than the record circle. The play triangle is centred by its box, and it looks shifted to the left because most of its area is on the left. The pause bars are taller and heavier than play. The ring of the search icon is thinner than the ring of the gear. A fixed radius of 3 pt is 4% of the 72 pt stop block, but it is more than half the width of a 4 pt skyline column, which would make the column fully round. The skyline columns in the drawings have nearly square corners, so the drawings already ignore the rule.

**Principle.** Apple says to adjust an icon's dimensions according to its visual weight, and to add padding so that an icon is centred by eye. Material's system icon grid uses a 24 unit canvas, a 20 unit live area, an 18 unit square and a 20 unit circle for the same reason.

**Fix.** Adopt the grid, keylines, thickness and radius rule in the construction specification. Move play 2 units toward its point. Draw pause as two bars 5 units wide and 16 units tall with a 4 unit gap.

### 9. The copy icon is the Windows sign for "restore down"

**Where.** Sheet 06 "copy", the take rows on sheet 11, and the glass bar on sheet 12.

**What is wrong.** Two overlapping squares are the sign on a Windows title bar for restoring a window, and Safari uses two overlapping squares for tabs. Apple's standard copy symbol shows two documents. On sheet 06 the back square is grey. In one colour, in dark mode or in a disabled state the grey square disappears or merges with the front square. At 16 px two filled squares that are offset by 4 px form one notched shape. Sheets 11 and 12 draw copy as outlines, so the system has three versions of one icon.

**Principle.** Finding 7 applies. A sign that people know for another action is worse than no icon.

**Fix.** Use the platform's copy symbol in system bars. If the take rows need a block version, draw two upright pages, each 10 units wide and 13 units tall. The front page sits 5 units to the right of the back page and 5 units below it. Cut a 2 unit gap around the front page, and draw both pages in ink.

### 10. The microphone looks like a joystick, and the product does not need it

**Where.** Sheet 06 "microphone" and "screen".

**What is wrong.** A column with a round top on a foot is the outline of a joystick or a gear lever. People recognise a microphone by its rounded body and the curved holder under it, and the icon has neither. I found no screen that uses the microphone icon or the screen icon. The custom search, settings and delete icons repeat symbols that every platform already provides.

**Principle.** Every custom icon has to be used somewhere, because each one must be drawn and maintained on three platforms.

**Fix.** Remove microphone, screen, search, settings, delete and copy from the custom set, and use the platform symbols. If a block microphone is needed later, draw a fully rounded body 8 units wide and 11 units tall, a half ring under it that is 18 units wide and 3 units thick with a 2 unit gap, and a foot 10 units wide and 3 units thick.

### 11. The writing dots and the "more" dots are the same sign

**Where.** Sheet 03 "writing", sheet 14 (Dynamic Island), and the "more" buttons on sheets 11, 12 and 24.

**What is wrong.** Three dots in a row mean "writing" when they are blue and "more" when they are ink. On iPhone the "more" button and the blue dots in the Dynamic Island can be on screen together. Blue against ink is only 2.79:1, so at a small size the two signs are hard to tell apart, and in one colour they are identical. The light palette blue also has only 3.24:1 on the black Dynamic Island, which is the weakest contrast of the four state colours.

**Principle.** One sign should have one meaning, and WCAG 1.4.11 asks for 3:1 between a graphic and its ground.

**Fix.** Keep three dots for writing, because people know them as the typing sign in message apps. Draw the writing dots 6 units wide with 2 unit gaps, so the row is 22 units wide and uses 1 unit of the margin on each side. Place the dots on the baseline of the label beside them and light them in turn. Always show "more" as the platform symbol inside a button. Use the dark palette blue #4C7BEA on black and dark grounds.

### 12. The skyline has no drawing rule

**Where.** Sheets 01 and 03 (five columns), sheet 25 (six), sheets 05 and 40 (nine), sheet 20 (about twenty), and sheet 11 (seven with roofs).

**What is wrong.** The number of columns, their width, their gap and their height steps change on every sheet, so the main sign of the system has no fixed form. On sheet 25 the skyline for "others" is ink and the pause sign beside it is two ink bars, so pause looks like two more columns. The roofs on sheet 11 are pleasant at that size, but the prompt asks for two roofs on any skyline, and at a small size they are noise.

**Principle.** A sign that appears on every surface needs one construction, so that people learn it once.

**Fix.** Use one module. A column is 4 units wide and a gap is 2 units wide. Heights go from 3 to 18 units in steps of 3. Use three columns in a square slot, five in the Dynamic Island and in a Live Activity, nine in a capsule, and seven at full size, where each column is built from stacked squares. Draw the skyline of "others" in grey #6B6962, and keep 12 pt between a skyline and the pause sign. Allow one roof, only at full size, on the tallest column.

### 13. The warning triangle depends on an edge that is not defined

**Where.** Sheets 01, 02, 03 and 21.

**What is wrong.** Yellow #F4C21C has a contrast of 1.60:1 on warm white and 1.44:1 on soft grey, so on a light ground the sign is visible only through its "thin ink edge". The system gives no width for the edge, and an edge thinner than 1 pt will break up on a 16 pt sign. Sheet 21 also uses the same warning sign for a blocked microphone and for the hint "No text field. Click one".

**Principle.** WCAG 1.4.11 asks for 3:1 for a graphic that a person needs in order to understand the state.

**Fix.** On the 24 unit canvas the edge is 1.5 units thick and lies inside the outline. The exclamation mark has a stem 3 units wide and 7 units tall, a 2 unit gap and a 3 unit dot. On black and dark grounds leave the edge out, because yellow on ink has 10.84:1. Below 14 pt, and in one colour, use a solid triangle with the exclamation mark cut out. Show a hint as text without the triangle.

### 14. The red padlock for hands free says "secure", not "still listening"

**Where.** Sheet 21, "hands-free".

**What is wrong.** A padlock is the sign for something locked or protected. In an app whose main promise is privacy, a person will read a padlock beside the skyline as "this recording is protected". Browsers also use a red padlock to warn about a connection.

**Principle.** A known sign keeps its known meaning, and the system says it uses only signs that people already know.

**Fix.** Show the red stop square in place of the padlock. Hands free is the mode in which the person has to stop the take, so the stop sign tells them what to do, and the system needs one icon less.

## App icon answers and my pick

**The new mark.** It does not say dictation. People will see a bar chart, a toy, or a Google app. It is not distinctive beside other apps, because white tiles with red, blue, yellow and green marks are common. In the dark appearance the blue column has 2.79:1 against ink unless the dark palette is used. In the clear and tinted appearances the three columns have one tone. At 16 px it is three bars and an arrow.

**The kept triangle.** It is one closed shape that is already drawn in one colour, and people who use the app today know it. Its weak points are the fine bars and the likeness to a warning sign, and the fix in finding 2 removes both.

**Concepts from the same block kit.**

1. **Triangle with the skyline inside.** One ink triangle block with three columns cut into it above a base slab, in the order short, tall and medium, filled red in the default and dark appearances and left open in one colour.
2. **Quotation blocks.** Two red circles, each with a small red triangle as its tail, which together form a pair of quotation marks, the written sign for spoken words.
3. **Sentence with a red full stop.** A long ink slab and a short ink slab on one baseline, followed by a red circle as the full stop.
4. **Voice at the cursor.** A tall thin ink column as the text cursor, with a red circle beside its foot.
5. **Columns repaired.** The three columns of the new mark in ink, without the roof, with only the short column in red.

**My pick is concept 1.** The triangle is one closed outline, so people can recognise it at 16 px and in one colour. The triangle also encloses the columns, and enclosed columns no longer look like a chart. The mark follows the colour rule, because the block is ink and the voice is red. People who already have the app keep the mark they know. The same drawing serves as the app icon, the menu bar glyph and the tray glyph, and the triangle can show each state inside it. Concept 2 has the clearest meaning and is my second choice, but it gives up the known mark and has no place inside it to show state.

## Construction specification

### Grids and units

- **Signs.** Draw on a 24 unit canvas with a 20 unit live area and 2 units of margin. Snap every edge to 1 unit, and radii to 0.5 unit.
- **Brand glyph for the menu bar and tray.** Draw on a 16 px grid, because every platform shows it at 16 px or at 20, 24 or 32 px.
- **App icon.** Draw on a 1024 px canvas with a module of 32 px.

### Keylines for the signs

- Circle 20 units wide.
- Square 18 units.
- Tall block 16 units wide and 20 units tall.
- Wide block 20 units wide and 16 units tall.
- Triangle with a base of 20 units and a height of 18 units.

### Thickness, gaps and radius

- Every member that is not a whole block is 3 units thick. The members are rings, stems, handles, the tick and the exclamation mark.
- The smallest gap between two blocks is 2 units, and the smallest cut is 2 units wide.
- On the 16 px grid a member is 2 px and a gap is 1 px.
- The corner radius is the short side of the block divided by 6, rounded to 0.5 unit and never more than 3 pt. An 18 unit square has a radius of 3 units, and a 4 unit column has a radius of 0.5 unit. Triangle corners have a radius of 1 unit.

### Optical corrections

- Play spans 6 to 22 units from the left and 3 to 21 units from the top, which is 2 units to the right of the centred position.
- A triangle that points up has 2 units above its point and 4 units under its base.
- Pause is two bars 5 units wide and 16 units tall with a 4 unit gap.
- The tick has arms of 7 and 13 units. Centre the tick and the exclamation mark by eye.
- The rim is drawn only on record and stop blocks of 44 pt or more. Its height is one fourteenth of the block.

### Colour

- Each sign uses one colour, and every sign must also work in one colour alone.
- Use the dark palette on black and dark grounds, which include the Dynamic Island, the GNOME top bar and a dark taskbar.

### Brand glyph

- **16 px.** The triangle is 16 px wide and 14 px tall. The three cut columns are 2 px wide with 1 px gaps, on a 2 px base, with heights of 2, 5 and 3 px.
- **20 and 24 px.** Draw each size again on its own pixel grid. Keep columns and gaps at whole pixels and keep at least 1 px of triangle wall beside every column.
- **32 px.** Double the 16 px drawing.
- Draw the four states from finding 4 at each size, in ink and in warm white.

### App icon

- The triangle has a base of 608 px and a height of 527 px, with a corner radius of 24 px. The base edge is at 752 px from the top, and the triangle is centred from left to right.
- The columns are 64 px wide with 32 px gaps, and they stand 64 px above the base edge. Their heights are 96, 224 and 160 px, and their radius is 8 px.
- The thinnest wall of the triangle is 40 px, beside the top of the third column.
- Use three flat layers in Icon Composer, which are the ground, the triangle and the columns. Do not draw a rim, a shadow or a highlight, because the system adds its own.
- **Default.** Ground #FBFAF6, triangle #161616, columns #E03A26, which have 4.14:1 against the triangle.
- **Dark.** Ground #161616, triangle #FBFAF6, columns #E03A26, which have 4.19:1 against the triangle.
- **Clear and tinted.** The columns are open cuts.
- The corners of the triangle are 387 px from the centre, so the mark also fits inside the circular mask of watchOS and visionOS.
- On Windows and Linux keep the warm white tile behind the triangle, because an ink triangle on a transparent ground disappears on a dark taskbar.

### Sizes to draw

- **App icon.** One Icon Composer file at 1024 px. A Windows `.ico` with 16, 20, 24, 32, 48 and 256 px, where the four smallest sizes are drawn again on the pixel grid. Linux PNG files at 16, 24, 32, 48, 64, 128, 256 and 512 px, one scalable SVG and one 16 px symbolic SVG.
- **Brand glyph.** 16, 20, 24 and 32 px, for four states, in ink and in warm white. One vector file for the macOS template image at 16 pt.
- **Signs.** One vector drawing on the 24 unit canvas for each of the eight signs, a 16 px drawing for each sign that appears in a capsule or a bar, and a custom SF Symbol for each sign in the regular and bold weights.

## Keep list

1. **The five state signs.** A circle, a row of columns, a row of dots, a tick and a triangle have five different outlines, so the states can be told apart without colour.
2. **The colour rule.** Each colour has one meaning, ink is used for everything else, and the record block is the only coloured thing on a quiet screen. Drawing delete in ink is correct under the rule, because red means the voice.
3. **The red skyline.** The skyline is used for listening, for the player track and, at full size on sheet 11, as stacked squares that follow the voice.
4. **The platform rule.** The same signs sit inside each platform's own capsule, bars and menus, as sheet 05 shows.
5. **The record block that can be pressed.** The lower rim that flattens on press is the only depth in the system, and it belongs on the control that starts a take.

## Sources

- Apple, Human Interface Guidelines, App icons (changed 28 October 2026): https://developer.apple.com/design/human-interface-guidelines/app-icons
- Apple, Human Interface Guidelines, Icons, with the table of standard icons: https://developer.apple.com/design/human-interface-guidelines/icons
- Apple, Human Interface Guidelines, SF Symbols: https://developer.apple.com/design/human-interface-guidelines/sf-symbols
- Apple, Human Interface Guidelines, The menu bar, section "Menu bar extras": https://developer.apple.com/design/human-interface-guidelines/the-menu-bar
- Bjango, Designing macOS menu bar extras (22 pt working area, 16 pt glyph, template images): https://bjango.com/articles/designingmenubarextras/
- Microsoft, Notification Area guidelines (written for Windows 7, with the rules for outlines, overlays and status colours): https://learn.microsoft.com/en-us/windows/win32/uxguide/winenv-notification
- Microsoft, Construct your Windows app's icon (tray sizes of 16, 20, 24 and 32 px, light and dark variants): https://learn.microsoft.com/en-us/windows/apps/design/iconography/app-icon-construction
- GNOME, Human Interface Guidelines, UI icons (16 px, 2 px strokes, one colour): https://developer.gnome.org/hig/guidelines/ui-icons.html
- Material Design, System icons (24 unit grid, 20 unit live area, keyline shapes): https://m2.material.io/design/iconography/system-icons.html
- W3C, WCAG 2.2, success criteria 1.4.1 Use of Color and 1.4.11 Non-text Contrast: https://www.w3.org/TR/WCAG22/
