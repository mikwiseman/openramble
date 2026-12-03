# Icon family review, 3 December 2026

Reviewer role: design systems lead, independent critic. I judged the five sheets in `out/` from crops at 2x and at true 1x pixels. I also rendered the sheet HTML myself, because every PNG stops just after the "tools, 24 and 16" heading on ink, so the tools on ink are missing from all five PNGs.

## Verdicts

- **Most coherent family:** disc + block. The mark, the six signs and the block tools are all built from the same pieces, which are a disc, a slab, a triangle, a 2 unit gap and a cut. The red half of the mark is the same shape and colour as the record sign, so the mark and the most important button are visibly related.
- **Ranking of the five sheets:** disc + block first, halves + block second, ramble + line third, disc + line fourth, bubble + line last.
- **Hand to ship:** block. The line hand sits a little better beside small bold labels, but it puts a second drawing style next to the solid signs and the solid mark.
- **Family to ship:** disc + block, after the eight fixes listed at the end. Seven tools would be misread by a stranger today, and the block hand has an uneven weight that shows when you squint.

## 1. One family

### disc + block

The parts share one grammar. The mark is a red half disc and three ink slabs cut by a circle, with gaps between them. The signs are a disc, a rounded square, bars, dots, a disc with a cut tick and a triangle. The block tools are solid slabs with 2 unit gaps (copy, folder, camera, export) and cuts (keyboard keys, the export shaft, the gear hole). The done sign (a disc with the tick cut out) uses the same cut that the tools use.

The family breaks in four places.

- **Rings and frames.** Search, history, info and screen recording are drawn as 3 unit rings and frames, so they are line drawings inside a block hand. They are about half as dark as the slabs when you squint (numbers in section 3). Info and history should be solid discs with the "i" and the clock hands cut out, the same way done is a solid disc with the tick cut out.
- **Arrows.** The block hand has three different arrows. Back and forward have a 5 unit shaft and a wide head. Share and download have a 3 unit shaft. Export has a cut shaft and a head standing apart. One arrow with one shaft width and one head shape should serve all five.
- **Corners.** The mark's slabs have a corner radius of 12 on the 1024 canvas, which is about half a unit at 24. The kit rule ("a sixth of the short side") would give about 25 on 1024. At app icon size the mark looks cut with a knife while the stop sign and the tools look rounded. Round the mark by the kit rule.
- **The small mark.** The mark beside the name at 24 and 16 px is the 1024 drawing scaled down. Its gaps land on half pixels and turn grey, so at 16 px the three slabs become a smudge. The menu bar drawing of the same mark has whole pixel 2 unit gaps and is sharp. Any in-app mark at 32 px or smaller should use the pixel drawing.

### disc + line

The mark and the signs are solid and the tools are outlines, so the family has two hands. I rendered a recorder toolbar (record, stop, play, pause, delete, export, more) in both hands to check. With the line hand, a solid red record dot and a solid red stop square sit next to an outlined play triangle and two thin pause strokes, and the bar reads as two sets. The line hand also breaks its own rule. The rule says a shape that can hold a 2 unit hole is drawn as an outline, but the microphone capsule, the speaker, the gear and the quote marks are all big enough for the hole and are drawn solid.

### bubble + line

The bubble mark has the disc's problems with the line hand plus two of its own. The tail is the only sharp, acute point in a family of rounded blocks, and it makes the red half lopsided. The meeting tool is two speech bubbles, so the app's own symbol appears again as a tool with a different meaning. At 16 px the tail adds a smudge to the left side.

### ramble + line

The ramble mark is drawn with 2 unit strokes in the menu bar, which is the same weight as the line hand, so the mark and the tools agree with each other. The signs are solid and do not agree with either. The wave also gives a third picture of the voice, since the record sign shows the voice as a disc and the listening sign shows it as bars. At the menu bar size the mark reads as a "fog" or "text alignment" glyph. At 16 px as an app icon it is unreadable. The small round notches where the half rings meet look like mistakes at large sizes and disappear at small sizes.

### halves + block

The halves mark is two solid half discs, which are kit pieces, so it matches the block hand and the record sign. It is the strongest silhouette of the four at 16 px. It says nothing about words, though. The ink half disc reads as a bowl, not as written text, and at 16 px the gap goes grey and the two halves merge into an "S" shape.

### Pairings without a sheet

- **bubble + block** would fix the solid against outline clash, but the meeting tool collision and the sharp tail remain. It is worse than disc + block in every respect except that strangers read "speech" from it faster.
- **halves + line** would combine a solid mark with an outline hand, which is the disc + line problem again.
- **ramble + block** would need the wave rebuilt from solid half discs. The result would be the halves mark repeated four times, and it would be busier than either mark alone.

Disc + block remains the most coherent pairing.

## 2. First-time reader

I covered the names and read each picture. "Reads right" means a stranger names the action or something close enough that the label only confirms it.

### Block hand (disc + block sheet)

| Tool | What a stranger says | Verdict |
|---|---|---|
| search | search | reads right |
| copy | copy, duplicate | reads right |
| paste | **battery** (a slab with a small nub centred on top is the vertical battery glyph, strongest at 16 px) | misread |
| share | share | reads right |
| delete | trash | reads right |
| more | more | reads right |
| close | close | reads right |
| back, forward | back, forward | reads right |
| open | dropdown | reads right if "open" means expand. It is the same solid triangle as play, turned, so a list row with both is confusing. |
| play, pause | play, pause | reads right |
| settings | settings | reads right |
| microphone | microphone | reads right |
| sound out | volume, speaker | reads right |
| key | keyboard | acceptable. It means "the keyboard key setting" with one step of thought. |
| your words | **bookmarks**, saved, reading list (the ribbon wins over the book) | misread |
| snippets | **quote**, quotation marks | misread, though the leap from "quote" to "saved phrase" is short |
| history | clock, time, alarm | weak. A clock without the turning arrow reads as time, not as past items. |
| meeting | **chat**, messages, comments | misread |
| screen recording | **monitor**, display, webcam (the dot reads as a lens) | misread, and easily confused with "on this device" |
| camera | video camera | reads right |
| file, folder, download | file, folder, download | reads right |
| export | **log out**, sign out, exit (a door with an arrow leaving it, which is the standard sign out icon) | misread |
| keep | pin | reads right |
| edit | edit | reads right |
| on this device | **laptop, computer** | weak. It says "device", not "stays on the device", and on iPhone it shows the wrong device. It also looks like screen recording. |
| info | info | reads right |

### Line hand (disc + line sheet)

The line hand has the same misreads as the block hand for snippets, history, screen recording, export and on this device. It differs in these tools.

| Tool | What a stranger says | Verdict |
|---|---|---|
| paste | clipboard at 24, **battery** at 16 | misread at 16 |
| play | play, but an outlined play looks disabled next to the solid record sign | weak |
| pause | pause, but the strokes sit on half pixels and turn grey at 16 | weak |
| key | **calendar**, grid, film strip, ticket (two rows of three dots in a box, no space bar) | misread |
| your words | **bookmark** (the solid ribbon is the darkest part) | misread |
| meeting | **chat** at 24, an unreadable smudge at 16 | misread |
| export | **log out**, the exact Material "logout" glyph | misread |

### How to redraw the misread tools

- **export.** Use the file shape (the page with the folded corner) and send a 3 unit arrow out through its right edge. The folded corner tells the reader "a document leaves", where a plain slab says "a door".
- **meeting.** Draw two people. Each person is a disc head over a half disc for the shoulders, and the back person stands 2 units behind the front one, separated by the gap. Two people is the sign strangers know for a meeting, and it does not repeat a speech bubble.
- **screen recording.** Keep the screen and put the record sign in it, which is a ring with a dot, in the lower right corner and cut clear of the frame by the 2 unit gap. The Mac's own screen recording controls use a record ring on a screen, so Mac users already know the sign.
- **on this device.** Draw the device of the platform, a laptop on Mac and PC and a phone on iPhone. Remove the stand so it can never be mistaken for screen recording.
- **paste.** Make the clip about half the board's width, three units tall, and let it straddle the top edge with the gap cut around it. A clip that wide is a clipboard and cannot be read as a battery terminal.
- **your words.** Remove the ribbon. Keep the spine cut and add a small title plate cut across the cover. A closed book with a title reads as a dictionary, and the ribbon is what makes people say "bookmark".
- **snippets.** Put the two quote marks on a card, as a solid rounded block with the marks cut out. The card says "a saved phrase", while loose quote marks say "insert quotation marks". If the label is always shown, the current drawing can stay.
- **history.** Open the ring at about ten o'clock and add a small triangle head that turns backwards, which is the history sign used by most browsers.
- **open.** Use a 3 unit chevron in both hands so that it never matches play. Check what "open" does in the app. If it opens a file or a recording, it needs a different picture.
- **key, line hand only.** Use the block layout of four keys, three keys and a space bar. The space bar is what makes it a keyboard.

## 3. Weight and rhythm

I measured how dark each 24 px tool looks when blurred, on the 2x sheet, with a blur of 6 px (a squint). The value is the darkest point after the blur, where 1.0 is solid ink. Average ink is almost the same in both hands (0.24 of the box for block and 0.23 for line), but the block hand gathers its ink into slabs, which show as dark spots.

- **Block, darkest:** paste 0.88, file 0.87, on this device 0.85, delete 0.84, copy 0.83, camera 0.83, folder 0.82, play 0.81.
- **Block, lightest:** history 0.45, info 0.47, search 0.49, screen recording 0.51, pause 0.55, share 0.55.
- **Line, darkest:** microphone 0.75, meeting 0.73, sound out 0.69, settings 0.66, snippets 0.66.
- **Line, lightest:** pause 0.38, folder 0.42, open 0.42, history 0.44.

The block hand spans 0.45 to 0.88. Its light tools are exactly the ring and frame drawings, so the uneven weight and the grammar break from section 1 have the same cause and the same fix. If info and history become solid discs with cuts, and screen recording becomes a solid screen with a cut record ring, the block hand evens out. The line hand spans 0.38 to 0.75, and its dark tools are exactly the solid pieces that break its own rule.

**Next to bold lowercase labels.** I set each tool beside its name in Geologica bold, at 16 px with 13 px labels and at 24 px with 17 px labels. At 16 px the line hand's 2 px stroke equals the stem of the bold label, so the icon and the word look like one weight. The block tools at 16 px are darker than the words, and the slab tools (paste, delete, file, folder) look heavier than their names. At 24 px both hands sit well beside 17 px bold, and the block hand's mass matches the mass of the bold word.

**Next to the solid coloured signs.** The block hand belongs with the signs. Record, stop, play, pause and delete read as one row of toy blocks. The line hand needs the signs to be treated as badges on an outline interface, which is how most apps work and is not what Bauspiel promises.

**Signs and menu bar.**

- The writing dots sit on the baseline. In the menu bar and tray they look as if they have dropped, because the mark and the triangle are centred. Centre the dots in the menu bar and tray drawings.
- The ready mark is the heaviest menu bar state and the writing dots are the lightest, so the item jumps in weight between states. Centred, slightly larger dots would reduce the jump.
- "Needs you" is the only sign with an outline. It needs the ink edge, because the yellow on the page is too pale to show the triangle's shape, so keep it. The one colour versions of all six signs hold their meaning by shape alone, so the signs survive without colour.

**16 px pixels.** At true 1x, these tools have edges on half pixels and look grey or soft:

- In the block hand, the screen recording frame and base, the download base bar, the left edge of file, and the gear teeth.
- In the line hand, both pause strokes.

Draw these on whole pixels at 16, as the hand already does for copy, paste, key and the other tools with their own 16 px drawings.

## 4. What to ship

Ship the block hand. The mark and all six signs are solid shapes separated by a 2 unit gap, and the block hand is the only hand built from the same pieces, so a recorder toolbar reads as one set. The line hand matches small bold labels slightly better, but it is a familiar outline set that splits every toolbar into two styles, and even with its own fixes the mark and the signs would stay in another hand.

I would ship the complete family **disc + block**, after the fixes below.

## Fixes in order of importance

1. **export.** Redraw it as the file shape with an arrow leaving through its edge. Today it reads as "sign out".
2. **meeting.** Draw two people (disc heads, half disc shoulders). Today it reads as "chat" and repeats the speech bubble motif.
3. **Rings to cut discs.** Make info and history solid discs with the "i" and the hands cut out, like done, and thicken the search ring to 4 units. This evens the squint and joins these tools to the sign grammar.
4. **Screen recording and on this device.** Put a record ring in the screen. Draw the device per platform with no stand, so the two tools stop looking alike and iPhone shows a phone.
5. **paste.** Use a wide clip that straddles the top edge. Today it reads as a battery, worst at 16 px.
6. **One arrow.** Give back, forward, share, download and export the same shaft (3 units) and the same head. Make open a 3 unit chevron so it never matches play.
7. **Small sizes.** Draw screen recording, download, file and settings on whole pixels at 16. Use the pixel drawing of the mark for every in-app mark at 32 px or smaller, because the scaled 1024 drawing turns the gaps grey.
8. **your words.** Remove the ribbon and add a title plate cut. Today it reads as "bookmarks".

Smaller fixes, after the eight above:

- Put the snippets quote marks on a cut card.
- Add the backwards arrowhead to history.
- Round the mark's slabs by the kit rule (about 25 on 1024).
- Centre the writing dots in the menu bar and tray.
- Show only the bare mark, with no cream squircle tile, on Windows and Linux, where app icons do not sit on a shared tile shape.

## What I could not check

- The tools on ink are missing from all five PNGs, because the screenshot height of 2080 px cuts the sheet. I rendered `sheet-disc-block.html` and `sheet-disc-line.html` myself to see them. The tools look right on ink, and white tools look slightly bolder there, as expected.
- I saw no real app screens, so I could not judge the tools in Liquid Glass toolbars, in selected, disabled or accent colour states, or in iOS widgets and Control Center.
- The "first-time reader" readings are my own judgment. I did not test with people who had never seen the app.
- The sheets label the tools in the system font. I made my own small test strip with Geologica bold labels, and I did not see the labels as the apps will set them.
- I could not check Windows and GNOME scaling at 125 and 150 percent, real menu bars on hardware, or mirrored arrows for Hebrew.
- The app icon looks were flat renders. I could not judge the icon with the glass highlights that Icon Composer adds.
- I judged the pairings that have no sheet (bubble + block, halves + line, ramble + block) by comparing parts across sheets, not from renders.
- One layout note about the sheets themselves. The "sound out" icon sits higher than its row because its two line caption pushes it up. The fault is in the sheet layout, not in the icon.
