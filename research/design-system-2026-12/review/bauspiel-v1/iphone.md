# Bauspiel v1, iPhone review

I reviewed the image sheets 01, 02 and 10 to 16 on 3 December 2026, and I used sheets 03 and 04 for the Dynamic Island row and the press motion. I read the prompts in `gen/bauspiel.py` to separate the design from drawing errors. I read the iPhone sources at commit 70049dc8 to check how Discard, the keyboard and the writing state behave today.

## Verdict

At rest, the record block is the thing to press. It is the only colour on Home, it is the largest shape, and it sits under the thumb. The design is weakest from the moment the thumb touches the block. The press, a hold, silence, Discard and the surfaces outside the app are either not drawn or drawn in a way that iOS does not allow.

The two ideas that could win an award are "the voice builds red blocks" and "the words are the timeline". The parts that still look like any other app are the welcome chips, the settings sheet, the keyboard key, and the skyline when it behaves like a plain level meter.

## Findings, most important first

### 1. A hold on the record block starts recording too late

- **Where.** Sheet 10 "ready", sheet 11 "home", and sheet 04 row "the block".
- **What is wrong.** The block is drawn as an object that goes down when it is pushed, and sheet 04 shows the frames "press", "listen" and "let go". The Mac app teaches "hold a key, speak, let go". On the iPhone, sheet 10 says "Tap the button and talk", and the shipping app starts recording when the finger lifts. A person who holds the block, speaks and lets go starts the recording after the sentence is over.
- **Why it is a problem.** The first press is the first impression of the app, and the gesture that the shape suggests is the gesture that loses the sentence.
- **Fix.** Start listening when the finger touches the block. A short tap keeps listening until the stop block is pressed, and a hold longer than 0.4 seconds stops when the finger lifts.

### 2. The push is drawn at rest and is not specified under the thumb

- **Where.** Sheets 02, 04 and 11, the record block and the two glass buttons beside it.
- **What is wrong.** The darker rim shows depth only while nobody touches the block. During a press the thumb covers the whole 84 pt block, so nobody can see the 120 ms movement on sheet 04. The two glass buttons get the system's own response to touch, so the buttons beside the block will feel more physical than the block.
- **Why it is a problem.** The owner's complaint about the previous version was that the record control did not look like something you push. The rim answers how the block looks, and how the block feels is still open.
- **Fix.** Add the press to the system as four parts:
  - The red face moves down by the full height of the rim as soon as the finger lands.
  - The two glass buttons move 6 pt apart and come back.
  - The first red block of the skyline appears above the thumb.
  - One firm haptic plays before the microphone opens, because iOS turns haptics off by default while an app records.

### 3. The skyline does not yet tell the truth about the microphone

- **Where.** Sheet 11 "listening" and sheet 16 "listening".
- **What is wrong.** Both sheets show the skyline only while the person speaks. No sheet shows the moment before the microphone is live, and no sheet shows a live microphone in a silent room. The triangle and the half-discs sit on different columns on the two sheets, so they are decoration and carry no information.
- **Why it is a problem.** In the first second the person has one question, which is whether the phone hears them. Red is promised to mean "your voice", so red that does not follow the voice breaks the promise of the system.
- **Fix.** Draw and specify the missing states, and give the roof one meaning:
  - Before the microphone delivers sound, the row of base blocks is soft grey.
  - While the microphone is live, every column keeps one red block, so silence is a flat red row.
  - While the person speaks, the height of each column comes only from the measured level, and a roof appears only on a column that reaches full height.
  - If the row stays flat for 3 seconds after the start, the yellow sign appears with "no sound yet. check the microphone."

### 4. Discard takes one tap, has no way back and sits where Search was

- **Where.** Sheet 11 "listening" and sheet 02 "record, listening".
- **What is wrong.** The left glass button is Search at rest and Discard while listening, in the same place. In the shipping app one tap throws the take away. To many people the X sign means "close", so a first-time user can press it and expect the take to be kept. The timer on the right has the same glass circle as a button and does nothing when it is pressed.
- **Why it is a problem.** One slip next to the stop block can lose a dictation of three minutes. The row also teaches that a glass circle is a button in one place and a label in another.
- **Fix.** Keep the audio for 5 seconds after Discard and show a glass pill "discarded" with the button "undo" in the place of the "copied" pill. Set the timer as plain numerals without glass.

### 5. The keyboard is the daily path and has the least design

- **Where.** Sheet 14 "keyboard".
- **What is wrong.** iOS gives a keyboard no microphone, with or without Full Access, so the speak key has to open the app, and the person has to come back afterwards. The shipping keyboard also needs "Allow Full Access" before it can open the app, and iOS explains that switch with a warning about everything the person types. The sheet draws only the keyboard at rest. The key is a white slab with a small flat red dot and the words "speak with OpenRamble", so the record sign is at its weakest in the place where it is used most.
- **Why it is a problem.** Dictating into other apps is the main job of a dictation app on a phone. The Full Access warning is also the moment where an app that promises "100% on-device" can lose a person's trust.
- **Fix.** Make the key the record block with its rim and the single word "speak", and draw the states that the sheet leaves out:
  - Full Access is off. The keyboard shows the yellow sign, one sentence that says nothing typed leaves the iPhone, and the button "open settings".
  - The app was opened from the keyboard. The listening page has one line that says how to go back.
  - The person is back. The keyboard shows three blue dots, then the green tick with "inserted", and the "undo" key stays available.

### 6. The Lock Screen and the Dynamic Island show a moving skyline that iOS will not draw

- **Where.** Sheet 14 "lock screen" and "in another app", and sheet 03 row "iPhone".
- **What is wrong.** A Live Activity ignores the app's own animation, limits each animation to two seconds and does not animate on the Always-On display. The small skyline therefore can't follow the voice, and it will stand still while it looks like a meter. The Lock Screen control shows a red record circle while the card above it says "listening", and iOS tints a control only while it is on. The island is drawn as one wide bar, which is neither the compact form around the camera nor the expanded form. The Action button and the Control Center control are not drawn.
- **Why it is a problem.** A still picture of a meter tells the person that the phone hears them when the picture shows nothing. The Action button is also the only physical button the app can have, so it answers the owner's complaint more directly than a drawing can.
- **Fix.** Use the fixed five-column sign on every system surface and let the running time be the only moving part. Then draw the forms that iOS asks for:
  - Compact. The sign is on the left of the camera and the time is on the right.
  - Minimal. The sign stands alone.
  - Expanded and Lock Screen. The card holds the sign, the word "listening", the time and one stop square.
  - Control. The symbol is an untinted circle when idle and a red square while listening.
  - Action button. The hint reads "Hold for dictation".

  On the black island, use the dark palette. The light blue measures 3.2 to 1 on black, and the dark blue measures 5.3 to 1.

### 7. While listening, the words come second, and at Stop they disappear and come back

- **Where.** Sheet 11 "listening" and "written".
- **What is wrong.** The skyline takes the upper half of the page and the words get two lines under it, and there is no rule for a take of two minutes. At Stop the list returns and the same words appear again, smaller and in another place. The blue "writing" sign never appears inside the iPhone app, although the shipping app shows "Writing…" with a percentage on long takes. Sheets 11 and 16 also draw the list from the top of the page, although the brief puts the newest take at the bottom, close to the controls.
- **Why it is a problem.** The person watches the words to check what the phone heard, so the words are the focus of the listening page. A jump at Stop also breaks the link between what the person said and what the app saved.
- **Fix.** Treat the live words as the new row from the first word. The words sit directly above the controls at the size of a row and grow upward, and the skyline sits above them and shrinks to a strip two blocks high when the words need the room. At Stop the words stay where they are, the list fades in above them, and three blue dots stand in the caption line until the text is final.

### 8. With the microphone off, the largest control does nothing and the button promises the wrong thing

- **Where.** Sheet 15 "no microphone".
- **What is wrong.** The largest control on the page is a flat grey disc with no stated behaviour, and people will press it. The button says "allow", but after a refusal iOS does not ask again, so the button can only open the Settings app. "OpenRamble can't hear you." describes what the person notices, and it names neither the cause nor the next step.
- **Why it is a problem.** A person who pressed "Don't Allow" by mistake needs the exact way back. A control that ignores a press also makes the app look broken.
- **Fix.** Keep the grey block pressable, so that a press moves the pill once and moves VoiceOver to it. Change the text to "the microphone is off for OpenRamble." and the button to "open settings". Show the pill only after a refusal, so that the first press of the red block brings the system's own question.

### 9. Contrast, large text and reduced motion are not drawn

- **Where.** Sheets 01 and 02 for colour and controls, and sheets 11, 12 and 13 in use.
- **What is wrong.** A soft grey block on the page measures 1.11 to 1, and the white knob of the "off" toggle measures 1.16 to 1 on its track. The copy blocks, the secondary buttons, the fields and the "off" toggle therefore have no edge that a person with low vision can see. The dark quiet block measures only 1.24 to 1 on the dark ground. Words that are still being heard and words that are not yet played measure about 2.4 to 1. No sheet shows the largest text sizes, where the 84 pt block, the two-line titles and the timer have to share the page differently. No sheet shows the skyline with Reduce Motion on, and a large red area that changes many times a second needs a limit in every mode.
- **Why it is a problem.** Apple's 2026 Inclusivity winner was praised because it "supports Dynamic Type, Increased Contrast, and Differentiate Without Color". Bauspiel already passes the third test, because every state has its own shape, and it has no answer yet for the first two.
- **Fix.** Add one sheet with three screens:
  - Home at the largest text size.
  - Listening with Reduce Motion, where blocks appear and disappear in place and a column changes at most three times a second.
  - The Increase Contrast set, where quiet blocks get a 1.5 pt ink edge.

  In every mode, set unsettled words and unplayed words in the grey #6B6962, which measures 5.3 to 1.

### 10. On the empty page the record block is the last thing a person sees

- **Where.** Sheet 10 "ready".
- **What is wrong.** The eye meets the three grey shapes first, then the large title, then a paragraph, then the bold words "feature guide", and reaches the red block last. The grey shapes have no meaning, and at 1.11 to 1 many people will not see them at all. The sentence "Tap the button and talk" sits about 250 pt above the button it names. The three steps of the walkthrough that the shipping app shows before the empty page are not drawn.
- **Why it is a problem.** On the first run the person should see one thing to do. The system's own rule also says that the record block is the only colour on a quiet screen, and the empty page is the quietest screen in the app.
- **Fix.** Remove the grey shapes and the guide link from the page, and move the guide into the More menu. Set "say anything." and one grey line at the bottom of the page, directly above the block, in the place where the first take will appear.

### 11. Several failures have no screen, and "not written" does not say that the recording is safe

- **Where.** Sheet 15, all three screens.
- **What is wrong.** The sheet covers three failures. The app can also meet a take with no words in it, a microphone that a phone call is using, too little storage for the 486 MB model, a download on a mobile connection, and a phone without Apple Intelligence. The "not written" row does not say whether the recording survived, and the row still shows a copy block when there is nothing to copy.
- **Why it is a problem.** After a failed take the person's first fear is that the recording is gone. The sheet's own rule also says that yellow always comes with one button that fixes the problem, and nobody can check the rule for cases that are not drawn.
- **Fix.** Change the failed row to "not written. the recording is kept." with the button "try again", and remove the copy block from the row. Add a second sheet for the missing failures in the pattern of "download stopped", which says what happened, says what is kept and offers one button.

### 12. Playback makes the text pale and hides the position and the tap on a word

- **Where.** Sheet 12 "playing".
- **What is wrong.** When Play starts, nearly all of the text changes to a grey of about 2.4 to 1, so playing a take makes the take harder to read. Nothing shows how far the playback is or how much is left, and a take of five minutes needs both. Nothing tells the person that a tap on a word plays from that word, and VoiceOver has no way to do the same.
- **Why it is a problem.** "The words are the timeline" is the most original idea on the iPhone, and people who never find the tap on a word will not notice the idea.
- **Fix.** Set the unplayed words in #6B6962 and mark the word being spoken with a small ink block under it. During playback, change the caption line to the elapsed time and the total time, and give VoiceOver an adjustable control that moves by sentence.

### 13. The welcome and the download give the best place on the screen to the wrong things

- **Where.** Sheet 10 "welcome" and "downloading".
- **What is wrong.** The three chips look like the system's soft grey buttons, and they carry claims that many apps make. On the download screen the widest control, in the place that is easiest to reach, is "cancel". Each of the ten blocks stands for about 49 MB, so on a slow connection the row does not change for half a minute and the download looks stuck. Nothing asks before 486 MB go over a mobile connection, and neither screen shows the red block.
- **Why it is a problem.** The download is the longest wait in the product, and it comes before the person has seen what the app does.
- **Fix.** Replace the chips with one grey sentence, "Works offline. Nothing leaves this iPhone." Make "cancel" a quiet word, fill the current block gradually, and add one line with the time that is left.

### 14. One take can appear in two typefaces, and no rule says which type a glass control uses

- **Where.** Sheet 12 "transform", sheet 11 "written" and sheet 13 "search".
- **What is wrong.** Jost's published language support is Latin and Cyrillic, and the app writes 25 languages. A take that contains a letter Jost lacks will switch to the system font in the middle of a sentence. Sheet 12 shows "edit" in bold lowercase Jost inside a system glass button, directly above a system menu in San Francisco with capitals.
- **Why it is a problem.** The dictated words are the largest text on every screen, so a mixed line is the first flaw a careful reader sees.
- **Fix.** Add a rule for each case. A take is set in one typeface, which is Jost when Jost has every letter of the take and the system font otherwise. Everything that iOS draws uses the system font with its capitals, and everything that the app draws uses bold lowercase Jost.

### 15. Transform is drawn only up to the menu

- **Where.** Sheet 12 "transform".
- **What is wrong.** The sheet shows the six choices and nothing after a choice. It does not show the wait, the place where the new text goes, how the new text differs in look from the person's own words, or how the person gets the original back.
- **Why it is a problem.** The system tells the person's voice from the app's voice by weight and case, and a rewritten text belongs to neither. A rewrite that replaces the words with no way back is also the same risk as Discard.
- **Fix.** Draw the screen after a choice. Three blue dots stand under the unchanged words while the phone works. The new text then appears under a small grey label with the name of the choice, and the quiet word "original" brings back the person's own words.

### 16. The copy block takes width from every sentence

- **Where.** Sheets 11, 15 and 16, the take rows.
- **What is wrong.** The block stands beside the words, so every sentence loses about 60 pt of width and wraps one line earlier. The right edge of Home becomes a column of identical grey squares. The shipping app already copies each new take, so the block serves only older takes, and a tap on it is confirmed by a pill at the far end of the page.
- **Why it is a problem.** On Home the words are the content, and one control repeated on every row is the largest group of shapes on the page that is not content.
- **Fix.** Move the block up to the caption line at the right edge and let the words use the full width. Confirm a tap in place by showing the green tick block there for one second.

### 17. Settings and Words rebuild controls that the iPhone already has

- **Where.** Sheet 13 "words & snippets" and "settings".
- **What is wrong.** The toggle with the square knob and the block switcher replace the iPhone's own toggle and segmented control, although the platform rule says the iPhone's parts stay standard. A custom toggle also has to rebuild dragging, haptics, the On/Off Labels setting and right-to-left layout. Both screens use dividers, which the row rule excludes. The settings sheet opens with the product name and the version as its largest text.
- **Why it is a problem.** Settings is the screen people visit least, so custom controls cost the most and show the least there. Apple praised its 2026 Interaction winner for Liquid Glass integration and easy onboarding, and custom copies of system controls work against both.
- **Fix.** Build both screens from the system's list, toggle and segmented control with an ink tint, and keep Jost for the titles. Title the sheet "settings" and move the version to the last line.

### 18. The Share extension, an opened audio file and a search without results are not drawn

- **Where.** No sheet.
- **What is wrong.** The shipping app turns a voice message shared from a chat app into text, and no sheet shows the share card. No sheet shows an audio file opened from the More menu with its progress, and no sheet shows a search that finds nothing.
- **Why it is a problem.** For many people a shared voice message will be the first use of the app. The share card is also the only place besides the download where the blue progress blocks would appear on the iPhone.
- **Fix.** Add one sheet with three screens:
  - The share card with ten progress blocks, followed by the text and a "copy" button.
  - An opened file in the list with three blue dots and a percentage.
  - The search page with the line "not in your takes."

## Moments of delight

1. **Stop packs the blocks away.** When the stop block is pressed, every red column drops to one block and the row slides into the stop block while it turns back into the circle, and the words stay where they are and become the new row. I would build the award entry on this moment, because one movement of 400 ms shows the whole idea that speaking builds and silence packs away.

2. **The first take waits for the model.** While the model downloads, the record block is already on the page and the skyline already follows the voice, because the level meter needs no model. The app keeps the person's first sentence and writes it when the download ends, so the first thing the app does is finish a sentence the person has already said.

3. **A block follows the voice through the words.** During playback a small ink block sits under the word being spoken and steps from word to word in time with the recording, and a tap on any word moves the block there. The block shows in the first second that the words are the timeline, and with Reduce Motion on it changes place without the step animation.

## Keep

1. Every state has its own shape as well as its own colour (circle, square, columns, three dots, tick, triangle), so the signs work without colour and at the size of the Dynamic Island.
2. The record block is the only colour on a quiet screen and the only shape with depth, and the stop block inherits both.
3. Settled words and spoken words are ink and words still to come are grey, in live dictation and in playback alike, with no scrubber.
4. A search match is an ink block with white text, and the search field sits at the bottom, by the thumb.
5. The Lock Screen card shows the state, the time and one stop control, and it never shows the dictated words.

## Sources

- [Apple, Human Interface Guidelines, Live Activities](https://developer.apple.com/design/human-interface-guidelines/live-activities)
- [Apple, ActivityKit, Displaying live data with Live Activities](https://developer.apple.com/documentation/activitykit/displaying-live-data-with-live-activities)
- [Apple, Human Interface Guidelines, Controls](https://developer.apple.com/design/human-interface-guidelines/controls)
- [Apple, UIKit, Configuring open access for a custom keyboard](https://developer.apple.com/documentation/uikit/configuring-open-access-for-a-custom-keyboard)
- [Apple Design Awards 2026](https://developer.apple.com/design/awards/)
- [Jost language support as listed by Fontsource](https://fontsource.org/fonts/jost/about)
- The behaviour of the shipping iPhone app comes from `apps/ios` at commit 70049dc8, in `RecordControls.swift`, `HomeView.swift` and `KeyboardViewController.swift`.
- The contrast ratios are computed with the WCAG formula from the hex values in `gen/bauspiel.py`.
- The statement that iOS turns haptics off while an app records rests on developer reports about the `allowHapticsAndSystemSoundsDuringRecording` setting, and I did not read Apple's own page for it.
