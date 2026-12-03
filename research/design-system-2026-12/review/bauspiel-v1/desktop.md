# Bauspiel v1, desktop review

I read the fifteen sheets named in the brief and the prompts in `gen/bauspiel.py`. Where a sheet changes how the shipped app behaves, I checked the shipped code and say so. I judged the design and ignored drawing errors. Contrast figures are WCAG contrast ratios that I computed from the hex values in the system paragraph. Quotes from Apple, Microsoft and GNOME come from the pages listed at the end.

## Positions on the questions asked

- **Peripheral feedback.** The listening capsule gives enough feedback at the edge of vision, because a red shape that moves with the voice can be read without looking at it. The states after release ask for too much attention (finding 1), the glass is not safe over every background (finding 6), and the skyline needs one fixed form and a motion rule (finding 12).
- **Words waiting.** The structure is clear and correct. It has a reason, the words, one action on the dictation key and a way out. Four details make it unsafe as drawn (finding 4).
- **Typeface.** Bold lowercase Jost looks intended at 17 pt and larger. At control size, beside system menus, it looks unfinished. Jost should stop where finding 3 says.
- **Controls.** Settings uses the system's controls. The only custom things a person presses are the record block, the stop block, key caps and block buttons inside the app's own pages (finding 2).
- **Transcript.** The layout drawn does not hold for 30 minutes of text. Red for "you" is the right colour and the wrong mark, because a red square is the system's stop sign (finding 9).
- **Library.** The list and detail hierarchy is right. The sheets leave out the toolbar, selection, keyboard and seven states (finding 8).
- **Windows and Linux.** Both sheets are the Mac design in another frame (findings 10 and 11, and the two paragraphs after the findings).
- **The moment that could win an award.** On a desktop the person pushes a physical key and never touches the record block. The prompt for sheet 04 already describes a key cap that goes down while red blocks rise above it, and no Mac sheet uses it. In Welcome step 1 the drawn key cap should go down when the person presses the physical key, and red blocks should stack in whole steps while the person speaks. On release the blocks should leave as the words arrive at the cursor. The first minute would then teach the whole product without a sentence of text, and the same red blocks would appear in the capsule on every take. No other dictation app has that moment, and only a keyboard can give it.
- **Still generic.** Settings, the three numbered steps of Welcome, the empty state with three grey shapes and a paragraph, the Library layout, the Windows and Linux windows, and the three button styles. Each of them would look the same in another app after a change of font.

## Findings, most important first

### 1. The block shows blue words and green words on every take

**Where.** 21-mac-block ("writing", "pasted"), the capsule column in 02-components, the capsule and the blue dot on the menu bar glyph in 30-mac-dark, the take block in 41-linux.

**Wrong.** The sheets give every take three coloured stages at the top of the screen. The red skyline is followed by three blue dots with the bold words "writing it down…", and then by a green tick with "pasted into Notes". The shipped block does the opposite on purpose. It shows no words during a take and no colour after release, because nine takes in ten finish within half a second. The comments in `OverlayContent.swift` and `MenuBarStatus.swift` record both decisions, and the second one says a blue dot in the menu bar was removed because nobody could read it.

**Why.** A person dictates many times an hour while looking at the text cursor. Bold words that change twice within one second, 24 pt under the menu bar, draw the eyes away from the cursor on every take. The words arriving at the cursor already confirm the paste.

**Fix.** Write the shipped timing rule into the states sheet. After release the block shows no colour and no words for the first half second, then the blue dots, and a word only when the wait is long. Green appears only when the result is not visible at the cursor, which means "kept in history" and a paste that follows waiting words. The menu bar glyph gets no blue badge.

### 2. Block controls replace the system's controls in Settings, the sidebar and the screen sheet

**Where.** Every row in 28-mac-settings, the switcher and search field in the sidebars of 23, 24, 29 and 30, the pop-up and toggles in 26-mac-screen, and "controls" in 02-components.

**Wrong.** Settings and the sidebar are drawn with custom toggles, switchers, pop-ups and fields. The shipped Library already uses the system's segmented picker and search field. The drawn controls have these faults:

- An ink track for "on" has no meaning on a Mac, where "on" is the person's accent colour. In dark mode "on" would be a white track, so the two modes disagree. In the off state the white knob on the soft grey track is 1.16 to 1.
- The pop-up shows "right command" in bold lowercase Jost, and the menu it opens is a system menu in San Francisco. The two typefaces meet inside one click.
- The system paragraph says that only the record block has depth and can be pushed. Flat blocks with no depth then act as switches and buttons, so the controls sheet breaks the rule that tells a person what can be pressed.
- No block control has a focus ring, keyboard behaviour, a hover state or an appearance for Increase Contrast.
- The Settings windows have no title and a lit zoom button. Apple asks for a title that names the visible pane, a toolbar that "always indicates the active toolbar button", and dimmed minimize and zoom buttons.
- The dictionary list has no selection and no way to edit or remove a row.

**Why.** Settings is the window where people expect the Mac's own behaviour. A person can move between controls with Tab and toggle with Space. Typing selects a value in a pop-up, and VoiceOver reads each role and value. Each custom control has to rebuild all of that behaviour. Apple also says that "standard components from system frameworks pick up the appearance and behavior of this material automatically", so system controls get the macOS 26 look with no work.

**Fix.** Adopt one rule, which is that blocks show state and system controls take input. Settings becomes a grouped form with system switches, pop-up buttons and text fields, and the dictionary becomes a system table with add and remove buttons. The block kit stays in Settings in two places, which are the pane icons, drawn as template symbols, and the key caps in the shortcut recorder.

### 3. The custom typeface runs into sizes and places where it looks unfinished

**Where.** All Mac window sheets, which are 23, 24, 26, 27, 28, 29 and 30.

**Wrong.** The Mac rule in the prompts says that every label inside a window is bold lowercase Jost and that dictated sentences are regular Jost. Jost therefore runs down to 11 pt captions, pop-up values, placeholders and sidebar rows, and it sets a 32 minute transcript. San Francisco appears in the same window's title bar, menus, tooltips, alerts and file dialogs.

**Why.**

- Jost covers Latin and Cyrillic. The app writes Hebrew, so a person's own words cannot be set in Jost in every language, and a mixed line would show two typefaces.
- The Mac's default text size is 13 pt. A geometric typeface with no optical sizes is weakest at 11 to 13 pt, and many desktop Macs drive an external display at one pixel per point.
- The mix shows at three places. A pop-up is Jost when closed and San Francisco when open. A sidebar of system glass is filled with text that is not the system's. A window title in San Francisco sits above a heading in Jost.

**Fix.** On the desktop, use Jost only for the app's own short statements at 17 pt and larger, and set everything else in San Francisco. Use tabular figures for every clock so the digits don't shift.

Jost is used for:

- the state word on the block and on the record bar
- the headlines in Welcome, in empty states and on the drop target
- the labels on block buttons in those same places

San Francisco is used for:

- all words a person said or typed, which are dictations, transcripts, titles and dictionary entries
- all text at 13 pt and smaller
- every label inside a surface or control that the system draws, which are the menu bar, menus, title bar, toolbar, sidebar, search field, Settings, sheets, alerts and tooltips

### 4. The "words waiting" panel has a clear structure and four unsafe details

**Where.** 21-mac-block, "words waiting".

**Wrong.**

- The key cap on the button shows "⌘" alone. On a Mac that sign means either Command key, and the left one is the everyday modifier. The cap has to name the side.
- The instruction "No text field. Click one, then tap right ⌘." is the line the person must read, and it is the smallest and greyest line. Grey #6B6962 on clear glass falls below 4.5 to 1 over any mid-tone window.
- The panel is 384 pt wide and stays until the person acts. It sits in the centre, 24 pt under the menu bar. A browser's address field and many search fields are in that place, so the panel can cover the text field it asks the person to click.
- The sheet draws one case. The shipped logic in `WaitingWords.swift` has more cases, e.g., typing is protected and the key copies, "Copied. Press ⌘V to paste.", and "This dictation couldn't be saved to History."

**Why.** The panel is the last place where the person's words exist when a paste fails. A wrong key, an unread instruction or a covered text field can each end in lost words or a paste into the wrong place.

**Fix.** Redraw the panel with the reason as the first line in ink at 13 pt, the words under it limited to three lines, and a key cap that reads "right ⌘". Let the person drag the panel away from the place it opens. Draw every shipped case on the sheet. Write the two shipped privacy rules on the sheet as well, which are that the panel is hidden from screen sharing while it shows words and that VoiceOver never reads the words aloud.

### 5. The capsule suggests a click that it cannot take in the listening, hands-free and "needs you" states

**Where.** 21-mac-block, "listening", "hands-free" and "needs you".

**Wrong.**

- The listening capsule leads with the record block, drawn with its rim. The capsule lets clicks pass through to the app below, so the one object in the system that says "push me" cannot be pushed there.
- Hands-free is a red padlock. Most people know a padlock as "secure" or "locked out", and a red padlock as a security warning. The capsule also does not say how to stop, and the key is no longer held.
- "needs you" shows the yellow triangle and "no microphone" with nothing to press. The prompt for iPhone sheet 15 states the rule that yellow always sits beside one button that fixes the problem.

**Why.** Hands-free is the one state in which the microphone stays open after the person lets go of the key, so a missing way to stop is a privacy problem. A warning with no action sends the person to search the menu bar.

**Fix.** In the listening capsule, replace the record block with a plain red dot that has no rim. In hands-free, show the system's red stop square with a small "right ⌘" key cap beside it, and let the capsule take a click on the square. Make the whole "needs you" capsule one button that opens the fix.

### 6. Clear glass and red blocks fail on many backgrounds

**Where.** The GLASS constant in the prompts ("clear, faintly frosted … no tint"), 20-mac-dictate, 21-mac-block, 05-materials and 25-mac-record-bar.

**Wrong.** The capsule is specified as clear Liquid Glass, and it floats over other apps' windows, which are pages of text, photos and dark editors. The red blocks and the grey words do not adapt to what is behind them. Red #E03A26 is 4.2 to 1 on white, 3.0 to 1 on the beige wallpaper in the sheets, 3.8 to 1 on a dark editor and about 1 to 1 on mid-grey or on anything red or orange. Sheet 30 also draws a dark capsule for dark mode, and glass takes its tone from the window behind it as well as from the mode.

**Why.** Apple says to "only use clear Liquid Glass for components that appear over visually rich backgrounds" such as photos and video, and to use the regular variant "when background content might create legibility issues". The capsule is the only feedback during dictation, so a person must be able to read it over any window.

**Fix.** Specify the regular variant for the capsule, the waiting panel and the record bar. Add one sheet that shows the capsule over white text, a dark editor, a photo and a red page, in light and in dark. When the person has turned on Reduce Transparency or Increase Contrast, the capsule becomes the solid block from the Linux row of 05-materials with a 1 pt ink edge.

### 7. Bold lowercase is used for labels, titles, values and buttons at once

**Where.** 28-mac-settings ("import…", "export…", row labels, pop-up values), 23-mac-library ("recognize again", "keep"), 24-mac-meeting (title), 27-mac-onboarding ("back", "continue"), 02-components.

**Wrong.**

- The quiet button is defined as a bold lowercase ink word alone, and every label is also a bold lowercase ink word. In 28, "import…" and "export…" look the same as "learn from your edits", which cannot be clicked.
- "keep" in 23 switches between two states, and a bare word cannot show which state is current.
- The system lowercases or bolds words that belong to the person or to the Mac. Examples are the recording title "weekly sync", which is "Weekly sync" in the sidebar, the dictionary phrase "open ramble" in bold, and the key name "right command".
- 02-components draws no hover, pressed, keyboard focus, disabled or default button state. In step 2 of 27 the "continue" button looks enabled while the download runs and no permission is granted.

**Why.** On a desktop a person learns what can be clicked from weight and from the change under the pointer. If every label has the weight of a button and no state is drawn, the person has to try each word.

**Fix.** Reserve bold for two uses, which are a headline and a thing the person can press. Words the person typed keep their capitals and regular weight everywhere, and "keep" becomes a control with a visible on state. Draw these states for every block that can be pressed:

- hover, as a soft grey block behind the word
- pressed, as the block moved down 1 pt, which is what the record block does
- keyboard focus, as the system's focus ring
- disabled, as 30 percent ink

### 8. The Library sheets drop the toolbar, selection and keyboard

**Where.** 23-mac-library, 24-mac-meeting, 29-mac-empty-drop and 30-mac-dark.

**Wrong.** The list and detail hierarchy is right, and Voice Memos on the Mac uses the same one. The sheets leave out parts that the shipped window has.

- The shipped window has a title, a toolbar with Import, Show in Finder, Copy and Delete, selection of several rows, a context menu and the Delete key. None of them is drawn.
- "copy" moves into the page, the rare action "recognize again" gets the same weight, and the More menu of a recording is a custom round button.
- The record bar is the largest object and the only colour in a window that people use for reading, and recording a meeting is the secondary action on a Mac.
- No sheet shows a row selected while the window is not in front, several rows selected, search results with the matched word marked, a search with no results, a recording that is still being transcribed in the detail pane, a failed transcription, or a dictation longer than the pane.

**Why.** Apple asks to "make every toolbar item available as a command in the menu bar", because people hide and change toolbars. People also use a Library with the keyboard, with arrows to move, Space to play, Command-C to copy and Command-F to search. Whoever writes the code will invent every state that the system does not draw.

**Fix.** Add one sheet for the Library's structure with the system toolbar and the title "Library". The toolbar holds Import, Show in Finder, Copy, Delete and a More menu that contains "Recognize Again", and the same commands appear under File, Edit and View with their shortcuts. Draw the seven missing states on the same sheet, and keep the record bar at 44 pt with the red circle and one word.

### 9. The transcript layout does not hold for 30 minutes, and the red square is the stop sign

**Where.** 24-mac-meeting, content pane.

**Wrong.**

- The mark for "you" is a small red square, and in this system a red square means stop. A 32 minute meeting has about a hundred turns by "you", so the page would carry about a hundred stop signs, and red would stop being the one colour on a quiet screen.
- Each turn has its own header line with a block, a bold name and a time, above one sentence. Four turns fill the pane. A 32 minute meeting is about 4,500 words, so the person would scroll through dozens of screens that are half headers.
- The timestamps can be clicked and nothing shows it, and the sentence being played is not marked.
- The label "others" is correct and should stay, because the app separates the microphone from the Mac's audio and does not identify people.

**Why.** People open a transcript to find one decision, and they scan by speaker and by time. Line length, density and a visible playback position decide whether the search takes seconds or minutes.

**Fix.** Set the transcript in two columns. A narrow left column holds the speaker and the time once for each run of turns by the same side, and the right column holds the text in San Francisco at 15 pt with about 70 characters to a line. Mark "you" with a thin red vertical bar beside the name and give "others" no mark. Show the sentence being played in ink and the rest in grey, as the prompt for iPhone sheet 12 describes.

### 10. On Windows, the sheet is the Mac design in a Windows frame

**Where.** 40-windows, all of it.

**Wrong.**

- The take block sits at the bottom right above the taskbar. Windows shows its own notifications in that corner, and the tray overflow, quick settings and the calendar open there.
- The tray glyph carries the state as a red dot at its top right. Windows keeps most tray icons in the overflow, where nobody sees them, and Microsoft's guidance places a status overlay at the bottom right of an icon.
- The window repeats "OpenRamble" as a large headline under a title bar that already says it, and it uses the ink toggle, bare bold words as buttons, flat fields and Jost at every size.
- "start when I log in" uses "log in", and Windows says "sign in".

**Why.** A Windows user reads these parts as a web page inside a window, and reads a block in the notification corner as a notification.

**Fix.** Move the block to the bottom centre, 12 px above the taskbar, on Acrylic with 8 px corners, and never depend on the tray icon for state. Build the window from the Fluent parts described in the Windows paragraph below.

### 11. On Linux, stock GNOME has no tray, and an app cannot count on a floating block

**Where.** 41-linux, which shows the glyph in the top bar, the take block, the app window and the terminal.

**Wrong.**

- The sheet puts the glyph with a blue dot in the GNOME top bar. GNOME has not shown app status icons by default since version 3.26, and its guidance says they "should be avoided if possible".
- The take block floats at the top right. Under GNOME's Wayland session an app has had no standard way to place its own window or to keep it above other windows, so the block may not appear where the sheet shows it. I did not test what the shipped block does there.
- The block is solid white on a dark desktop, so it ignores a person's dark style.
- The window uses a large repeated title, lowercase bold headings and a custom grey "stop" button. GNOME's guidelines ask for the system font, header capitalization for headings and buttons, and boxed lists for settings.
- The terminal's blue #2456C8 is 2.7 to 1 on a near-black ground.

**Why.** On the Linux desktops that most people run, two of the three status surfaces in the sheet do not exist as drawn.

**Fix.** Design GNOME without a tray and without a guaranteed floating block. The app window is the main surface, a system notification carries "needs you", and the block follows the desktop's light or dark style where the compositor lets the app show it. The Linux paragraph below gives the parts.

### 12. The skyline is drawn in two forms, and one of them is an ordinary level meter

**Where.** 20-mac-dictate (about twenty thin columns), 21-mac-block (five wide columns), 02-components (seven) and 05-materials (nine).

**Wrong.** At 44 pt high, twenty thin columns look like the level meter of any audio app, and five to nine wide columns look like blocks. The sheets don't choose. The stacked pieces, gaps and roofs in the SKYLINE prompt cannot be drawn in a column 4 pt wide, and no sheet says how the columns move.

**Why.** The skyline is the sign that carries the system's idea in the place people see most. Twenty red columns that move at the screen's refresh rate are also the strongest kind of motion at the edge of vision.

**Fix.** Set the capsule skyline to nine columns, each 8 pt wide and built from whole blocks 4 pt high, so a column is 0 to 6 blocks. Update it about 12 times a second in whole blocks with no easing, and draw silence as a flat row of single blocks. Keep roofs and half-discs for skylines 120 pt high and larger.

### 13. The menu bar glyph reads as a chart, and two of its badges cannot be read

**Where.** The right side of the menu bar in 20, 22, 23, 26 and 30.

**Wrong.**

- At 18 pt the three columns with a triangle roof read as a bar chart with an upward arrow. The menu bar already holds system monitors and audio meters that look similar.
- The yellow triangle badge would be about 6 pt wide, so an exclamation mark cannot be drawn in it, and yellow on a light menu bar is 1.3 to 1.
- The red dot sits at the top right of the glyph. macOS shows its own orange dot in the menu bar while the microphone is live. The shipped app uses a red dot for recording and an orange bar for attention so that neither can be taken for the system's dot.
- Apple says to "avoid relying on the presence of menu bar extras", because the system hides them when space is short.

**Why.** The glyph is the app's permanent presence on a Mac. If people take it for a chart tool or cannot read its badge, the menu bar tells them nothing.

**Fix.** Replace the triangle roof with a half-disc on the tall column, so the shape no longer forms an arrow, and check the result at 16 pt beside other menu bar icons. Keep two badges, which are the red dot and one attention shape with a different outline. Show every attention state a second time on the block.

### 14. No sheet shows a window or a bar at another size

**Where.** 23-mac-library, 24-mac-meeting and 25-mac-record-bar.

**Wrong.** Every window is drawn at one size. The recording bar in 25 holds a word, a clock, two labelled meters, pause and stop, which is about 600 pt, and the shipped detail pane can be 440 pt wide. In a full screen window the transcript and the large sentence have no maximum line length. The paused bar in 25 still says "recording".

**Why.** People resize Mac windows all the time, and a bar that does not fit is clipped or pushes the layout.

**Fix.** Draw each bar at three widths. At 440 pt the recording bar is the clock, two meters without labels, pause and stop. Limit text to about 70 characters a line and centre the column in wide windows. The paused bar says "paused".

### 15. Soft grey on warm white is 1.11 to 1

**Where.** 02-components and every window sheet, in secondary buttons, fields, unselected segments, the unplayed part of the player, the rest of the progress bar and the selected row. In 30-mac-dark the same blocks are #2A2926 on #161616, which is 1.24 to 1, and the selected segment is a white block.

**Wrong.** The blocks that say "a control is here" or "this much is left" differ from the page by 1.11 to 1. On an office display with low contrast the progress bar is four blue blocks with no end, and the player has no visible length. In dark mode the brightest object in the window is the "all" filter.

**Why.** The system has no outlines, shadows or gradients, so the contrast of a fill is the only signal it has.

**Fix.** Darken the quiet block to about #DDD8CC in light (1.36 to 1) and lighten it to about #3A3936 in dark (1.57 to 1). Add a 1 pt edge when Increase Contrast is on. In dark mode use the quiet block for the selected segment and warm white for its text only.

### 16. The menu mixes rows with and without an image and mislabels two items

**Where.** 22-mac-menu.

**Wrong.**

- "Start Recording" is the only row with an image, so its title is indented and "Record Screen…" under it is not.
- "Library…" has an ellipsis. An ellipsis means the command needs more input before it acts, and opening a window needs none.
- The three recent takes have no heading, and only the first has a shortcut, so the person cannot tell whether a click pastes or copies.
- The sheet shows the ready state only. During a recording the first command has to be "Stop Recording".

**Why.** The menu is the one surface that belongs fully to the system, so Mac users notice small errors there first.

**Fix.** Give every command in the recording group and the window group a block icon as a template image, with the red circle as the only coloured one, or give none of them an image. Rename the item to "Library". Add the section heading "Paste Recent" above the takes, and draw the menu during a recording.

### 17. Ten blocks show progress in steps of ten percent

**Where.** 27-mac-onboarding (speech model), 29-mac-empty-drop (the file row), 41-linux and 02-components.

**Wrong.** Ten whole blocks change once for each ten percent. A 486 MB download on a slow connection, or a two hour file, can show the same picture for minutes.

**Why.** People read a bar that does not move as a stopped job, and they quit apps that look stopped.

**Fix.** Fill the current block from left to right in blue while its ten percent completes, and keep the number beside the bar. In the terminal, write progress to standard error in the terminal's own blue, and print plain text with no colour when the output goes to a file or another program.

### 18. The screen recording sheet adds a second sign for record

**Where.** 26-mac-screen.

**Wrong.**

- The prompt adds a red block button with the word "record" for this sheet only. Everywhere else, record is a red circle.
- The sheet is drawn as a separate window with traffic lights. A sheet is attached to its window and has none.
- The recording bar gives its widest place to the words "recording screen". The person needs the clock and the stop block.
- On a Mac, people stop a screen recording from the menu bar, and the sheet does not show the glyph as a stop control.

**Why.** One sign for each meaning is the system's main promise, and the first exception weakens it.

**Fix.** Make the default button an ink block that holds the small red circle and the word "record". Shorten the bar to the clock, camera, pause and stop. While the screen is being recorded, a click on the menu bar glyph stops the recording.

## What native means on Windows

On Windows, native means Fluent parts, the system's typeface and the system's own places for things. The window uses Mica as its background with the title bar as part of it, Segoe UI Variable in sentence case, and the person's accent colour. Settings are cards on one scrolling page, and each card has a label on the left and a standard toggle switch, combo box or button on the right, with the words "On" or "Off" beside each toggle. Buttons have 4 px corners, a fill on hover and the system focus rectangle, and every control works with Tab, Space and access keys. The app also has to read correctly in the contrast themes, where Windows replaces every colour. The circle, square, dots, tick and triangle must then carry each state by shape alone, and the block signs already do. Microsoft reserves Acrylic for "transient, light-dismiss surfaces" and uses Mica for long-lived windows, so the take block is Acrylic with 8 px corners and a 1 px edge, placed at the bottom centre above the taskbar. The tray icon is a 16 px glyph drawn for light and dark taskbars, with a tooltip that gives the state in words. A left click on it opens the window, and a right click opens the system menu with "Open OpenRamble" in bold, "Settings" and "Exit". The shipped tray shows the menu on a left click and names the last item "Quit OpenRamble". The blocks keep their place in the content, as the key cap for Right Ctrl, the green tick for the installed model, the blue progress blocks and the red skyline in the take block.

## What native means on Linux

On Linux, native means GNOME's patterns first, because GNOME is the default desktop of Ubuntu and Fedora, and it means not depending on parts that only some desktops have. The window follows the person's light or dark style and accent colour and uses the system font, which is Adwaita Sans on current GNOME, at the system's sizes. Headings, buttons and switch labels use header capitalization, so the sheet's labels become "Speech Model" and "Stop". Settings are boxed lists, which are rounded groups of rows under a group heading. Each row has a title, an optional subtitle and one control at the right, and a click anywhere on the row triggers its control. The header bar holds the window title and the close button, and nothing repeats the title under it. Stock GNOME has no tray, so the app has to work fully without one. Closing the window leaves dictation running, and opening the app again shows the window. A "needs you" state arrives as a system notification with one action button. Where a tray exists, as on KDE or with Ubuntu's extension, the icon is a symbolic glyph in one colour that the desktop recolours, and the first line of its menu gives the state. The design also needs a stated fallback for a session where the floating block cannot be placed. The fallback should cover "needs you" first, because a missed listening block does no harm and a missed failure loses words. In the terminal, native means plain text on standard output, progress on standard error, the terminal's own palette colours, no colour when NO_COLOR is set or the output is not a terminal, and ASCII characters in place of the block characters when the locale is not UTF-8.

## Keep

1. **One colour and one shape for each meaning.** The circle, square, dots, tick and triangle survive greyscale, the Windows contrast themes and a terminal. The live meters in the recording bar, with "you" in red and "others" in ink, are the best use of the rule on the desktop.
2. **The system's parts stay the system's.** The menu bar, the menu in 22 and the window frames are in the system font with title capitals, and 05-materials gives each platform its own material for the same content.
3. **The key cap block.** It is the one block that matches an object the person touches on a desktop, and it works in Welcome step 1, in the shortcut row of Settings and on the waiting panel.
4. **Each take's own skyline as its player track.** The played part is ink and the rest is grey, so it needs no legend. No other app has it.
5. **The structure of "words waiting" and of Welcome step 3.** The panel gives a reason, the words, one action and a way out. Step 3 has the person dictate one sentence and see it land with a green tick.

## Sources

- [Apple Human Interface Guidelines, Materials](https://developer.apple.com/design/human-interface-guidelines/materials)
- [Apple Human Interface Guidelines, Toggles](https://developer.apple.com/design/human-interface-guidelines/toggles)
- [Apple Human Interface Guidelines, Typography](https://developer.apple.com/design/human-interface-guidelines/typography)
- [Apple Human Interface Guidelines, The menu bar](https://developer.apple.com/design/human-interface-guidelines/the-menu-bar)
- [Apple Human Interface Guidelines, Settings](https://developer.apple.com/design/human-interface-guidelines/settings)
- [Apple Human Interface Guidelines, Sidebars](https://developer.apple.com/design/human-interface-guidelines/sidebars)
- [Apple Human Interface Guidelines, Search fields](https://developer.apple.com/design/human-interface-guidelines/search-fields)
- [Apple Human Interface Guidelines, Toolbars](https://developer.apple.com/design/human-interface-guidelines/toolbars)
- [Microsoft Learn, Materials used in Windows apps](https://learn.microsoft.com/en-us/windows/apps/design/signature-experiences/materials)
- [Microsoft Learn, Typography in Windows](https://learn.microsoft.com/en-us/windows/apps/design/signature-experiences/typography)
- [Microsoft Learn, Notification Area](https://learn.microsoft.com/en-us/windows/win32/uxguide/winenv-notification)
- [GNOME Human Interface Guidelines, Typography](https://developer.gnome.org/hig/guidelines/typography.html)
- [GNOME Human Interface Guidelines, Writing style](https://developer.gnome.org/hig/guidelines/writing-style.html)
- [GNOME Human Interface Guidelines, Boxed lists](https://developer.gnome.org/hig/patterns/containers/boxed-lists.html)
- [GNOME, Status icon guidance for applications](https://wiki.gnome.org/Initiatives/StatusIconMigration/Guidelines)
- [GNOME Discourse, on keeping a window above others under Wayland](https://discourse.gnome.org/t/any-way-to-set-window-always-on-top-programmatically/31579)
