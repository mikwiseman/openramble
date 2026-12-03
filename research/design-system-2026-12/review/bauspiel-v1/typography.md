# Bauspiel v1, typography and copy review

I read the system paragraph and every sheet prompt in `gen/bauspiel.py`, and I looked at the 13 sheets named in the brief (01, 02, 10, 11, 12, 13, 21, 23, 24, 27, 28, 31, 40). I judged the rules and the copy, and I did not judge the letterforms that the image generator drew. Where I quote a string from a sheet I did not open as an image, I mark it "prompt". The facts I checked are listed under "Evidence" at the end.

## Findings, most important first

### 1. The dictated words are set in a face that cannot spell them

- **Where.** The type sentence in the system paragraph, the "type" group on sheet 01, and every sheet that shows dictated words (11, 12, 23, 24, 31, 40).
- **Wrong.** The rule sets the person's words in the same geometric face as the labels, in regular weight. I tested the Google Fonts build of Jost against the 25 dictation languages. Jost has no Greek letters, no Ukrainian і ї є ґ, no Serbian or Macedonian letters, no Hebrew and no № sign. A Greek or Hebrew take will be drawn in a fallback face from the first letter to the last, and a Ukrainian take will mix two faces inside single words. A Futura style regular is also a weak face for long reading, because o, c, e, d, b, p and q are built from one circle and the x-height is low.
- **Why.** The words are the content of the product, and the README promises 25 languages and Hebrew. The HIG asks for custom fonts that are legible in every condition and names the system fonts as the faces "designed for optimized legibility". The iPhone app that ships today sets the words in the system serif through Dynamic Type text styles, so v1 would remove full script coverage and text scaling that people already have.
- **Fix.** Set every sentence the person said in the platform's own text face, which is SF Pro on Apple platforms, Segoe UI Variable on Windows and the desktop font on Linux. Use weight 400 with the capitals as stored, and never change the case. The system face covers Greek, all Cyrillic and Hebrew, and it follows Dynamic Type and Bold Text with no extra code. Give each paragraph its natural direction, so a Hebrew take is right aligned while the interface stays left to right. Move the app's explanations and all numbers to the system face too, because a geometric regular beside a system regular looks like a mistake, not a pairing. If you want the words to keep the serif they have today, the cost is a third face on screen whenever a system menu is open, and a bundled serif on Windows and Linux.

### 2. The label face is not chosen yet, and Jost has a known Cyrillic problem

- **Where.** The system paragraph ("a round geometric sans-serif like Futura"), sheet 01 ("Jost, bold and regular"), sheet 31 (the Russian board) and every drawn label.
- **Wrong.** The system paragraph, the foundations board and the drawn sheets each point to a different face. The paragraph asks for something like Futura, the board names Jost, and the image generator drew a wide bold with a large x-height that is closer to Montserrat than to either. Jost has long ascenders and a lower x-height than the drawn face, so I expect the same labels set in Jost to look lighter and about one size smaller than the sheets Mik approved. The only specialist review of Jost's Cyrillic that I found (type.today, February 2021) calls it "an explicit failure" and lists faults in и, у, к, б, ф, з, д, л, ю and ч. The review is almost six years old, so somebody has to check the current build.
- **Why.** Half of the interface is Russian, and the approval so far rests on letterforms that no font file produces.
- **Fix.** Before anything else is specified, set the strings of sheets 10, 21, 28 and 31 in the font files, in English and Russian, at 11, 13, 17, 28 and 40 pt. Compare Jost 700, Geologica 700 and Montserrat 700 beside the approved sheets, and ask a native Cyrillic reader with type training to judge the Russian. Require an open licence, a weight axis that reaches 800, tabular figures and full Cyrillic. Start with Geologica, because it is the only one of the three that covers Ukrainian and Greek. I have not reviewed its Cyrillic drawing, so the test decides.

### 3. The system has no type scale

- **Where.** The "type" group on sheet 01 and every prompt.
- **Wrong.** Sizes exist only as adjectives such as "very large", "small", "large and comfortable" and "largest". No prompt gives a point size, a line height, a tracking value or a line length. The foundations board shows three sample lines and the largest is the dictated sentence, so the board defines no title size. The drawings differ as a result. For example, the day heading "today" is a bold grey line of about 24 pt on sheet 11 and a regular grey line of about 13 pt on sheet 23.
- **Why.** The HIG gives a default and a minimum size for each platform "for both custom and system fonts" (17 and 11 pt on iPhone, 13 and 10 pt on Mac). It also asks that the hierarchy stays the same when people change the text size. Neither can be checked without numbers.
- **Fix.** Adopt the scale below. Sizes are in points, written as size over line height.

| Role | Face and weight | iPhone | Mac | Dynamic Type style |
|---|---|---|---|---|
| display title | label face 700, tracking -2% | 40/42 | 28/32 | largeTitle |
| title | label face 700, tracking -1% | 28/32 | 22/26 | title1 |
| heading | label face 700 | 20/24 | 15/20 | title3 |
| label, button | label face 700 on iPhone, 600 on Mac | 17/22 | 13/16 | headline |
| small label | label face 600, tracking +2% | 13/18 | 11/14 | footnote |
| words, opened take up to 140 characters | system 400 | 28/36 | 24/32 | title1 |
| words, live and medium takes | system 400 | 20/28 | 17/24 | title3 |
| words, long takes and transcripts | system 400 | 17/26 | 15/23 | body |
| note (the app's sentences) | system 400, grey | 15/20 | 12/16 | subheadline |
| meta (times, sizes, counts) | system 400, grey, tabular | 13/18 | 11/14 | footnote |
| timer | system 600, tabular | 17 | 13 | headline |

Windows and Linux use the Mac values plus 1, and nothing goes under 12 px. List rows use the long-take size with the platform's body line height (17/22 and 13/16).

### 4. Larger text and Bold Text are not designed

- **Where.** The iPhone sheets 10 to 13, the capsule on sheets 02 and 21 (about 250 to 260 by 44 pt), sheet 31 (about 280 by 44 pt) and sheet 40.
- **Wrong.** No sheet shows a larger text size. Several layouts only work at the default size, e.g., the take row with a copy block beside the words, and the settings row with a label at the left and a value at the right. The capsule has a fixed size, and the Russian sheet already widens it to 280 pt to fit "вставлено в Заметки". A longer app name such as "pasted into Visual Studio Code" will not fit either width. The rule "dictated words are never bold" also conflicts with the Bold Text setting, because weight is the only thing that separates labels from words in v1.
- **Why.** The HIG says custom fonts must implement Dynamic Type and Bold Text, and it asks for stacked layouts at large sizes. WCAG 1.4.4 requires text that can grow to 200%. Windows has a text size setting that goes to 225%.
- **Fix.** Scale every role with its Dynamic Type style from the table in finding 3, and let the display title stop at 60 pt. From the first accessibility size up, stack the take row (words, then meta, then the copy block), put each settings control under its label, and let the chips wrap. With Bold Text on, raise labels from 700 to 800 and words from 400 to 600, so that face and case still separate them. Keep the capsule 44 pt high on Mac and let its width follow the content between 120 and 420 pt. The state word never truncates, and a long app name truncates in the middle. On Windows and Linux, size text in rem and test at 225%.

### 5. The transcript layout was tested with four short lines

- **Where.** The content pane of sheet 24.
- **Wrong.** The sheet shows four turns of one sentence each, so it never shows a paragraph. The text column is as wide as the pane. I estimate about 90 characters a line in the drawn window and more than 120 when the window fills a laptop screen. Each turn spends a full line on a block, a bold name and a time. At the drawn rate of one turn every five or six seconds, a 32 minute meeting has more than 300 bold headers, and the eye lands on "you" and "others" instead of the sentences.
- **Why.** WCAG 1.4.8 sets at most 80 characters a line, line spacing of at least 1.5 and extra space between paragraphs. The HIG recommends loose leading "in wide columns or long passages".
- **Fix.** Use two columns inside the pane. The left column is 72 pt wide and holds the 10 pt colour block, the name in the label face 600 at 11 pt, and the time under it in the system face at 11 pt, grey and tabular. The text column is at most 34 em wide (510 pt at 15 pt, about 66 to 72 characters), set in the system face 400 at 15/23 on Mac and 17/26 on iPhone, left aligned. Join the sentences of one speaker into one paragraph until the speaker changes or pauses. Put 12 pt between paragraphs of one speaker and 20 pt at a change of speaker. Redraw the sheet with three minutes of an actual transcript before anyone approves it.

### 6. The case rule has no place for text the app did not write

- **Where.** Sheet 24 (one recording is "Weekly sync" in the sidebar and "weekly sync" as the title), the vocabulary lists on sheets 13, 28 and 40, the pop-up values on sheet 28, the "edit" button on sheet 12, and the product name as a title on sheets 13 and 40.
- **Wrong.** The rule has two classes, bold lowercase labels and regular dictated sentences. A third kind of text has no class. It is text that the person or the operating system supplied and that sits where a label would sit, e.g., recording titles, vocabulary entries, file names, app names, microphone names and language names. The app cannot lowercase such text safely, because it cannot know which words are names ("q4 plan with ana"). The sheets disagree as a result. Vocabulary entries are bold with capitals on sheet 13, bold lowercase beside regular on sheet 28, and all regular on sheet 40. The platform rule says the system's parts stay standard, yet "edit" is drawn in the label face inside a system toolbar button, next to a system menu in title case.
- **Why.** Every string needs exactly one class, or each developer and translator will decide differently. The HIG warns that inconsistent type makes an interface "feel internally inconsistent or poorly designed".
- **Fix.** Give every string one of four roles:
  - **Label.** Text the app wrote that names a thing or an action, at most four words. Label face, bold, lowercase. Names, acronyms, units and the pronoun "I" keep their capitals.
  - **Words.** Anything the person said or typed, including recording titles and vocabulary entries, and any name the system supplied. System face, weight 400 (600 when it is a title), written exactly as stored.
  - **Note.** A sentence the app wrote. System face, 400, grey, sentence case.
  - **Meta.** Times, sizes, counts and kinds. System face, 400, grey, tabular figures, lowercase, no full stop.

  Text inside parts that the system draws (menus, toolbars, alerts, window titles) follows the system, so the toolbar button reads "Edit" in SF or becomes an icon. The label face starts inside the content and in the capsule that the app draws.

### 7. Almost everything is bold, so bold no longer marks anything

- **Where.** Both windows of sheet 28, the settings screen of sheet 13 and the controls on sheet 02.
- **Wrong.** In the general pane the setting names, the pop-up values, the segment labels, the pane tabs and the key caps are all the same bold at almost the same size. The row "dictation key" has a bold name and a bold value ("right command") side by side. Some labels are whole clauses, e.g., "add a space after each dictation" is six words of bold lowercase. A lowercase clause has no capital to show where it starts, so long bold labels are the hardest strings on the screen to scan.
- **Why.** The HIG asks you to "adjust font weight, size, and color as needed to emphasize important information". Emphasis only works when most of the text is not emphasized.
- **Fix.** Allow one bold element in a row, which is the name of the setting. Set values, pop-up contents and field text in the system face at 400. Keep labels to four words, e.g., "space after each take" and "show takes in Spotlight". Use weight 600 instead of 700 below 15 pt.

### 8. Numbers have no rule

- **Where.** The timers on sheets 02, 11, 21, 24 and 40, the meta lines on sheets 11, 12, 13 and 24, the date lines on sheets 12 and 23, and the download sizes on sheets 02, 10 and 27.
- **Wrong.** No rule names the figures. In a geometric face the 1 is narrow and the 0 is wide, so a running timer changes width every second and moves the red blocks beside it. Jost has tabular figures, but somebody has to switch them on. Clock time and length are written in the same form and placed side by side, so in "9:32 · 0:03" and "11:20 · 32:10" nothing says which number is which. Dates are written in three ways ("Wednesday, 12:51", "Wednesday 2 December 2026, 12:51", "02/12/2026"), all fixed to British order and the 24 hour clock. Sizes are written "213 MB of 486 MB", "213 of 486 MB" and "0.31 GB of 0.74 GB" (prompt 41), and progress is "42 percent" (prompt 29) and "42%" (prompt 41).
- **Why.** A timer that changes width looks like flicker, and a person in the United States expects "12:51 PM".
- **Fix.** Set every number that ticks or sits in a column in the system face with tabular figures. Give the timer weight 600 and a slot as wide as "88:88", right aligned. Write lengths with a unit ("3 s", "32 min", "1 h 5 min") and keep the m:ss form for a running timer and the player position. The meta line then reads "9:32 · 3 s". Take dates and clock times from the system formatter for the person's region. Write sizes as "213 of 486 MB" and progress as "42%" on every platform.

### 9. The Russian board hides the problems of Russian

- **Where.** Sheet 31.
- **Wrong.** The Russian headline has 41 characters and the English one has 26, which is 58% more. The headline fits only because the board is as wide as three onboarding windows. The sheet widens the capsule to 280 pt without saying so. The record button is "записать" and the writing state is "записываю…", which share one root, so the state after the key is released reads as "I am recording". Russian lowercase has few letters that rise above or drop below the line, so long bold lowercase words such as "копировать" and "продолжить" have nearly flat outlines and are harder to tell apart than English labels. No rule stops a line from breaking after a one letter preposition, as in "вставлено в / Заметки".
- **Why.** Russian is one of the two interface languages. Russian typesetting ties a preposition to the next word with a non-breaking space (type.today manual on spaces).
- **Fix.** Write the Russian copy as copy, not as a translation. Use "зажмите, скажите, отпустите." (28 characters) for the headline and "пишу" for the writing state. Every label slot must hold a string 60% longer than the English one or wrap to two lines, and a title over 28 characters steps down one size. Put a non-breaking space after every preposition and conjunction of one or two letters. Draw sheets 10, 13, 27 and 28 in Russian with the chosen font file.

### 10. One thing has several names

- **Where.** Across the sheets, as listed below.
- **Wrong.** The same concept has a different word on each platform:

| Concept | Words used now | Use one |
|---|---|---|
| personal vocabulary | "words & snippets" (13), "dictionary" and "replacements" (28), "your terms" (40) | "your words" |
| its two fields | "a word, written your way" and "heard as (if it comes out differently)" (13), "spoken phrase" and "final spelling" (28), "heard as" and "written as" (40) | "heard as" and "written as" |
| the model | "voice model" (10, 13), "speech model" (27, 40) | "voice model" |
| one dictation | "take" (13, 28), "dictation" (23, 28, 40) | "take" |
| where takes are kept | "Library" (23), "history" (21, 28) | "library" |
| the floating indicator | "capsule" (02), "dictation block" (21), "dictation panel" (28), "take block" (40) | "capsule" |
| the writing state | "writing…" (02), "writing it down…" (21), "writing" (prompts 03, 14) | "writing" |
| permission button | "grant" (27), "allow" (prompt 15) | "allow" |
| run recognition again | "recognize again" (23), "try again" (prompt 15) | "write again" |
| the computer | "this Mac" (27), "this machine" (40) | "this Mac", "this PC", "this computer" |
| the other speakers | "the other side" (23), "others" (24) | "others" |
| end a download | "cancel" (10), "stop" (prompt 41) | "cancel", because "stop" is the red square |

- **Why.** A person who learns a word on iPhone has to find the same word on Mac. One word for one thing is also the plain language rule that the rest of the copy follows.
- **Fix.** Adopt the right column as a glossary, in English and Russian, and check every string against it. Replace the three engineer's words that remain. "index takes in Spotlight" becomes "show takes in Spotlight", "interface language" becomes "app language", and "start when I log in" becomes "start at login".

### 11. Punctuation has no rule

- **Where.** Titles and states on sheets 02, 10, 13, 21, 27 and 40.
- **Wrong.** Some titles end with a full stop ("your words, written here.", "say anything.") and some do not ("first, the voice model", "set up OpenRamble"). Some states end with one ("installed and ready.", and "not written." in prompt 15) and some do not ("pasted", "kept in history"). The ellipsis in "writing…" repeats the three blue dots that stand next to it, and the same mark also means "opens a dialog" in "import…". The app's strings contain three dashes ("done — dictation works", and in prompts 22 and 29), and on sheet 27 the green tick already says "done". The "&" in "words & snippets" is the only one, and every other string says "and". Apostrophes are drawn straight on some sheets and curved on others.
- **Why.** In a bold geometric face every mark is wide and heavy, so readers notice each one. Inconsistent marks look careless.
- **Fix.** Adopt these rules:
  - A title ends with a full stop only when it is a full command or statement with a verb ("say anything."). Names of things and states never end with one ("first, the voice model", "installed", "not written").
  - States carry no ellipsis, so the capsule shows three blue dots and "writing". The ellipsis (the single character U+2026) is used only on an action that opens a dialog.
  - The app's own strings have no dashes. Write "dictation works", "Ready. Hold right ⌘ and speak." and "transcribing, 42%".
  - Write "and", never "&".
  - The app's own strings use the typographic apostrophe U+2019. Dictated text is shown exactly as the model wrote it.

### 12. Grey words, text on red and placeholder instructions fail contrast

- **Where.** The live words on sheet 11, the playing screen on sheet 12, the red text button on sheet 31 (and prompt 26), and the fields on sheet 13.
- **Wrong.** The words still being heard and the words not yet played are "grey" or "light grey" with no value. As drawn they are near #A5A29A on #FBFAF6, which is 2.4 to 1, and on the playing screen half of the take stays in that grey. White on the red #E03A26 is 4.19 to 1 and ink on the red is 4.13 to 1, so no text colour reaches 4.5 to 1 on red. A 13 pt bold "record" label on a red block on Mac fails, and in dark mode white on #F0503A is 3.40 to 1. The placeholder "heard as (if it comes out differently)" is an instruction that disappears when the person types.
- **Why.** WCAG 1.4.3 requires 4.5 to 1 for text and 3 to 1 for text of 14 pt bold or larger, and it covers placeholder text. WCAG 3.3.2 requires instructions that stay visible.
- **Fix.** Use the grey token for words not yet heard or played (#6B6962 on light at 5.26 to 1, #A5A29A on dark at 7.10 to 1), and use no lighter grey for any text. Put no text on red, as the record block already has "nothing printed on it". If a red text button stays, set its label at 15 pt bold or larger, or darken the block to #CF311F (4.89 to 1). Put the instruction above the field as a meta line and keep placeholders to three words.

### 13. The smallest text is set in the weakest way

- **Where.** The chips on sheet 10, the version line and chip on sheet 13, the pane tabs and the grey note on sheet 28, the segment labels on sheet 23, and all of sheet 40 on a typical Windows screen.
- **Wrong.** The smallest text in the system is grey, regular and geometric at about 11 to 12 pt, e.g., "100% on-device" and "Hold to talk. Double-press for hands-free." A geometric face with a low x-height looks about one point smaller than the system face at the same size. A bold geometric at 11 to 12 px on a screen with one pixel per point fills in the openings of a, e and s, and many Windows and Linux screens are of that kind.
- **Why.** The HIG minimums are 11 pt on iPhone and 10 pt on Mac, and the HIG says to "aim for larger" with a custom font. Microsoft's guidance is 12 px at the least, with semibold instead of bold.
- **Fix.** Never set the label face under 13 pt on iPhone, 11 pt on Mac or 12 px on Windows and Linux. Use weight 600 and tracking of +2% below 15 pt. Notes and meta are in the system face under finding 6. Test the three smallest roles on a 96 dpi Windows screen and on GNOME before the face is final.

### 14. Key names and key symbols are written five ways

- **Where.** Sheet 21 ("tap right ⌘", the button "⌘ pastes"), sheet 27 ("hold right ⌘ and say something."), sheet 28 ("right command", the key caps, the arrows), sheet 40 ("Hold Right Ctrl", the key cap "right ctrl") and prompt 22 ("hold Right ⌘").
- **Wrong.** One key is written "right ⌘", "Right ⌘", "right command", "Right Ctrl" and "right ctrl". The symbols ⌘, ⌃, ⇧ and → are missing from Jost, Montserrat, Geologica and Manrope, so inside a bold label a fallback font will draw them at regular weight. The button "⌘ pastes" is a statement about a key and not a command.
- **Why.** The HIG says a button label should start with a verb. A thin symbol inside a bold title looks broken.
- **Fix.** Write the side in lowercase and the key as its own legend, "right ⌘" on Mac and "right Ctrl" on Windows and Linux, in labels, notes and pop-up values alike. Draw ⌘, ⌃, ⌥, ⇧, → and ← as icons. On Apple platforms use SF Symbols at the weight of the text beside them, and on Windows and Linux add the six glyphs to the block icon set. Label the button "paste" and show the key cap after the word as a hint.

### 15. The search match turns the person's word bold

- **Where.** The search screen of sheet 13.
- **Wrong.** The matched word is white on a solid ink block, and it is drawn bold. Bold breaks the rule that dictated words are never bold, and it changes the width of the word, so the line can wrap again while the person types the query. The block also takes in the full stop after "Monday." An ink block with white bold text is the sign for a primary button and a selected segment, so the match looks like something to press.
- **Why.** In this system each sign has one meaning, and text should not move while a person reads it.
- **Fix.** Keep the ink block, which has a contrast of 17.3 to 1. Keep the word in the system face at 400, so its width does not change. Give the block 2 pt of padding at each side and the 3 pt radius, and leave trailing punctuation outside it.

## Keep

- **One case rule on every platform.** Lowercase labels avoid the three different conventions of Mac, Windows and GNOME, and lowercase suits a system named after the Bauhaus, which printed in lowercase from 1925. Keep it, with the exceptions written down as in finding 6.
- **The person's words look different from the app's text.** The words are never bold and never change case. The idea is right, and a second face makes it stronger.
- **The system's own parts keep the system's type.** Menus, the menu bar and title bars stay in SF and Segoe. Keep the boundary and apply it to toolbar buttons too.
- **The words are the timeline.** The playing screen on sheet 12 and the live words on sheet 11 use ink and grey text instead of a scrubber. Keep both, with the grey from finding 12.
- **The copy is short and concrete.** "say anything.", "hold a key, speak, let go.", "One download, two permissions." and "search what you said" are the plainest possible words, and states are one word ("pasted", "copied").

## Recommendation

1. Use two faces. A round geometric sans is the label face, used only for the app's labels and titles, bold and lowercase. Everything else (the person's words, the app's sentences, numbers and names from the system) is in the platform's own text face, which is SF Pro, Segoe UI Variable or the Linux desktop font.
2. Choose the label face by a test with font files in English and Russian. Start with Geologica, then Montserrat, and accept Jost only if a native Cyrillic reviewer passes it. Use weight 700 from 15 pt up, 600 below, and 800 with Bold Text, with tracking of -2% from 28 pt up and +2% below 13 pt.
3. In the system face use weight 400 for words and notes, 600 for the timer and for titles the person wrote, and tabular figures for every number.
4. iPhone scale, size over line height: display 40/42, title 28/32, heading 20/24, label 17/22, small label 13/18, words 28/36, 20/28 and 17/26, note 15/20, meta 13/18.
5. Mac scale: display 28/32, title 22/26, heading 15/20, label 13/16, small label 11/14, words 24/32, 17/24 and 15/23, note 12/16, meta 11/14. Windows and Linux use the Mac values plus 1 and never go under 12.
6. Map every role to a Dynamic Type style, keep the reading column at 34 em or less, and use no text lighter than #6B6962 on light or #A5A29A on dark.

## Evidence

- **Script coverage.** I read the coverage lists that Google Fonts publishes for Jost, Montserrat, Geologica and Manrope and tested sample letters for each language. Jost lacks Greek, Hebrew, the Ukrainian letters ґ є і ї, the Serbian and Macedonian letters, №, the arrows and the key symbols. Montserrat lacks Greek and Hebrew. Geologica and Manrope lack only Hebrew, the arrows and the key symbols.
- **Contrast.** I computed the ratios with the WCAG formula from the hex values in the system paragraph. Grey #6B6962 on #FBFAF6 is 5.26, grey on #F1EEE6 is 4.74, #A5A29A on #FBFAF6 is 2.44, #A5A29A on #161616 is 7.10, white on #E03A26 is 4.19, ink on #E03A26 is 4.13, white on #F0503A is 3.40, and white on #CF311F is 4.89.
- **The shipping app.** `apps/ios/OpenRamble/UI/Theme.swift` sets the words with `Font.system(.title3, design: .serif)`, and `apps/macos/OpenRamble/UI/Blocks.swift` uses the system serif at regular weight.
- **Line lengths and header counts in finding 5** are my estimates from the drawn proportions, not measurements.

## Sources

- Apple, Human Interface Guidelines, Typography: https://developer.apple.com/design/human-interface-guidelines/typography
- W3C, Understanding WCAG 2.2, Contrast (Minimum) 1.4.3: https://www.w3.org/WAI/WCAG22/Understanding/contrast-minimum
- W3C, Understanding WCAG 2.2, Visual Presentation 1.4.8: https://www.w3.org/WAI/WCAG22/Understanding/visual-presentation
- type.today, "Cyrillic on Google Fonts: Geometric Sans" (11 February 2021): https://type.today/en/journal/geo
- type.today, manual on spaces in Russian typesetting: https://type.today/en/journal/spaces
- Jost source and feature list: https://github.com/indestructible-type/Jost
- Google Fonts metadata for Jost: https://github.com/google/fonts/tree/main/ofl/jost
- Microsoft, Typography in Windows: https://learn.microsoft.com/en-us/windows/apps/design/style/typography
