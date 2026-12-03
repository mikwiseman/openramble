# Bauspiel v2: signs, icons and the mark

Reviewer lens: icon and identity. Bar: Apple Design Award. Owner's test: "stylish, solid, easy to understand, like why is this and not other".

Looked at: shots/crit icons-light/dark/phone, marks-light/dark/phone, scenes-light-01/02; icons/make.py, marks/make.py; icons/svg (all 56 rendered with rsvg-convert at 240 px, 16 px and 14 px), marks/png menu bar glyphs composited on light and dark bars at true 1x and 2x. Scratch renders live in the session scratchpad, not in the repo.

## Verdict

The sign set is close: record, stop, needs you, play, pause, delete, share, search, download, file, folder, device, info, settings and keep read at once and look like one family at 24 and 32. Five tools fail a first-time reader (key, export, words, meeting at 16, camera at 16), the family is not "the same grey", and listening is drawn three different ways. The mark is not yet ownable: its outline is a plain filled triangle, which is the system's own warning sign, and inside it sits a bar chart. At menu bar size, ready and needs you are the same picture.

## The 12 faults, ranked

1. **Ready looks like needs you.** marks-light-03, mac and windows rows; my composite at true 2x and 1x. Ready (one colour) is a filled triangle with a light vertical in the middle; needs you is a filled triangle with a light vertical in the middle. All four states share one outline; only the inside changes, by 2 to 4 pixels. On a light menu bar even the colour version of needs you is an ink triangle with a 2 px yellow "!" (make.py `glyph`: `body=None if light`), so the one state that must jump out does not. The page dropped "the columns on a base" because "in one colour it is the warning sign"; the winner has the same flaw in every one colour use (clear and tinted icons, one colour lockup, menu bar). Fix: give ready an outline the warning sign does not have (see the mark, below: the tall column through the point). Draw needs you as the sign itself on every bar: the yellow triangle with its 1 px ink edge, also on light bars.

2. **Listening has three drawings.** The sign is five solid columns on a ground line (icons-light-01). The capsule and the iPhone listening screen use a stacked-block meter, a symmetric red hatch (scenes-light-01 and 02). The menu bar uses the tall column through the triangle's point. The sign's own caption says "one drawing, so you learn it once", and the stacked blocks are the idea the marks page dropped because "below 60 px the gaps fill in", which is exactly what happens in the 24 px capsule. Fix: the capsule meter is the sign's five 4 unit columns with live heights; delete the stacked meter.

3. **Copy and meeting are the same picture at 16 px.** icons-light-02 band; true 16 render. Both are two rectangles offset down and right with a 2 unit gap (copy: blocks 4,3 11x13 and 9,8 11x13; meeting: 2,3 12x9 and 10,9 12x9). The meeting tails (4 by 4.5 units, about 3 px at 16) melt into antialiasing. Fix: a 16 px meeting drawing with 3 x 3 px tails pointing outward (left bubble's tail at bottom left, right bubble's at bottom right), and offset the bubbles mostly sideways (second bubble at x 9, y 7) so the pair reads as a conversation, not a stack of pages.

4. **The family is not "the same grey when you squint".** Ink coverage at 24 units (rsvg, alpha-weighted): open 10.6%, back/forward 13.7%, edit 15.4%, close 18.2%, snippets 20%, keep 20.6%, download 21% ... paste 39.4%, file 39.8%, device 40.3%, export 41.8%, words 42.2%, done 47.7%, folder 49.3%. That is a 3.5 times spread among tools; in a toolbar folder, export, words and device are black blobs next to a light close and edit. Fix: aim for 25 to 40%. Folder: 18 wide (3 to 21) with a 2 unit cut between tab and body, giving a front flap (about 38%). Words and export: open them up (see 6 and 7). Back and forward: head 9 wide and 16 tall (from 7 by 14). Edit: body 6 units thick (from 5). Leave open light; it is a pop-up indicator.

5. **Key reads as a robot face.** icons-light-02, 32 px and 16 px. Three square holes over a centred bar are two eyes, a third eye and a mouth. Fix: a keyboard needs rows: two staggered rows of 2 x 2 unit key cuts (four keys on top, three below shifted half a pitch) and a space bar 10 units wide, or one keycap drawn with its skirt (an 18 x 12 block with a 12 x 8 cap cut 2 units inside it, the cap's lower edge 1 unit higher than its upper margin). The face reading comes from three keys in one row over a mouth, so whichever drawing wins, kill that pattern.

6. **Export says "sign in" or "next page".** A portrait page with an arrow cut inside it: the arrow never leaves the page, so nothing is exported; at 16 px the arrow is a nick in a black block. Fix: page 4 to 14 wide; the shaft is cut across the page and the head stands outside it as ink, x 15 to 22, 2 unit gap from the page edge. Then it says "out of the page", and coverage drops to about 30%.

7. **Your words (book) fails at 16 and steals library's convention.** At 16 the spine cut leaves three vertical bars: a barcode or books on a shelf. And a book is the universal sign for a library, while library here is a clock, so people will tap the book to find their takes. Fix: rename library to history (its own caption says "past takes are your history"), or swap the drawings. Give words a 16 px drawing without the spine cut: the cover 12 x 14 px with a 3 px ribbon notch.

8. **Done reads as a ticked checkbox, a control.** In the iPhone "kept" row (scenes-light-01) the 11 px green box next to a copy button looks like a box you could untick, against the rule "never a button unless record or stop". It is also the heaviest sign: 18 unit block, 47.7% ink, against stop 33% and record 35%; in the one colour row it is visibly the biggest. Fix: cut the tick through a green disc 16 units across, the success sign people know from every system; it then weighs what record weighs and cannot be mistaken for a checkbox. Second best: keep the block but 14 units, like stop.

9. **Camera and snippets lose their key part at 16.** Camera: the lens cone is 5 x 10 units with rounding, a 1 to 2 px nub at 16, so the icon is a black block with a speck (and its centroid sits 2 units left). Fix: cone from (16, 12) to (22, 6) and (22, 18), as tall as the body; body 2 to 14 wide. Snippets: the tails taper to a point and vanish, leaving two blobs that read as map pins or notes; the pair also sits high (box centre at y 10.75, centroid at 9.2). Fix: tails 3 units at the root ending in a 1 unit flat, and move the pair down 1.25 units.

10. **"More" contradicts itself.** The platform note says the system's own symbol stays for more on iPhone and Mac. Apple's more is the horizontal ellipsis, which is the writing sign. Yet the iPhone scenes draw our vertical dots. And on Windows, Fluent's more is horizontal too, so "more stands up" fights both desktop conventions. Fix: use our vertical more everywhere we draw a button and strike "more" from the system-symbol list. The writing and more drawings themselves are distinct: blue, big and lying on the line against ink, small, standing and boxed.

11. **The 16 px rule is applied to 4 tools out of the 9 that need it, and two 16 px drawings sit on half pixels.** Own 16 px drawings exist only for copy, paste, key and info. Words, export, camera, meeting and snippets clog (see 3, 6, 7, 9). rec-16 is a disc of 11 centred at 8, so its edges land on 2.5 and 13.5 and render soft (pink fringe). need-16 runs from y 0.5 to 14.5, so its ink edge is a grey smear; at 14 px the "!" merges into one dark bar, close to the ready mark. Fix: draw 16 px versions of those five; rec-16 a disc of 12 (2 to 14) or 10; need-16 from y 1 to 15 with a 2 px bar, a 1 px gap and a 2 px dot snapped to whole pixels.

12. **Wordmark: the mark sits short and loose.** marks-light-04, 1x pixels: the apex is at y 106, the ascenders of b and l at 100, the base on the baseline at 197. A point has to overshoot the ascender line, not stop 6% under it, so the mark looks smaller than the letters. The gap from the base corner to the o is 36 px, but the slope opens it to about 55 px at x-height, nearly 5 times the letter gaps. The red columns are about 13 px wide against Geologica's 22 px stems, so the inside of the mark looks lighter than the type. Fix: scale the mark about 8% so the apex rises about 2% above the ascender line, and close the gap to about a third of the x-height. Baseline alignment itself is right.

### Smaller faults

- Signs ignore the grid's own keylines: the grid shows circle 20 and square 18, but record is 16 and stop 14 while done is 18. Either say the solid signs use an inner keyline (16 and 14) or align them.
- Listening, five columns on a ground line, reads as a bar chart or signal bars when it is still. Motion will carry it in the capsule; in a static place (docs, settings) it is a chart. If it stays static anywhere, centre the columns on a middle line, as a waveform.
- Mac menu bar, writing in colour on a light bar: 2 x 2 px dots in dark-palette blue on ink. The contrast number passes (4.6:1), but at that size the dots almost vanish; the one colour version (light dots) reads better.
- Windows tray at 1x: 1 px ink walls between the 2 px column cuts, under the system's own 2 px minimum.
- "Open" is the name of a pop-up indicator; people will read "open" as open a file. Call it "menu" or "choose".
- Paste at 16 px is a block with a nub: a battery or a jar. It survives because it sits next to copy, but a 2 px cut line across the board below the clip would help.
- The second, unlabelled row of each menu bar state (dark bar) has no "dark" label, on desktop or phone.
- Clear and tinted icons: Apple's rule makes the columns the bright layer, so in those four looks the picture is a bright bar chart in a faint triangle. The analytics reading is strongest exactly there.

## Icons one by one (first-time reader, no caption)

| icon | reads? | note |
| --- | --- | --- |
| search | yes | conventional |
| copy | yes | 16 px drawing good |
| paste | mostly | battery or jar at 16 |
| share | yes | the iOS sign |
| delete | yes | "red is only your voice" is a great rule |
| more | yes, in a button | very light (6.5%), fine inside a button |
| close | yes | |
| back, forward | yes | light (13.7%) |
| open | as a pop-up arrow, yes | the name misleads |
| settings | yes | |
| microphone | yes | heavy cradle, fine |
| sound out | yes | |
| key | no | robot face |
| your words | weak | barcode at 16; a book means library |
| snippets | mostly | tails vanish, sits high; collides with the runner-up mark |
| library | as history, yes | a clock says history, not library |
| meeting | at 24 yes, at 16 no | same as copy at 16 |
| screen recording | yes | the disc inside reads as "record" at 24, as a dot at 16 |
| camera | at 24 yes, at 16 no | lens cone too small |
| file | yes | |
| folder | yes | heaviest tool (49%) |
| download | yes | |
| export | no | reads as sign in or next page |
| keep | yes | |
| edit | yes | light |
| on this device | yes | a laptop |
| info | yes | |

## Signs

- Record, stop, play, pause: right. Play is centred by weight (centroid on 12), pause bars centred.
- Writing against more: distinct in drawing (colour, size, direction, button). The platform note breaks it (fault 10).
- Needs you: clean at 24 and up; the real warning sign, which is right for this meaning. It is wrong as the mark's outline (fault 1). At 16 it sits on half pixels; at 14 the "!" fuses (fault 11).
- Done: readable at 16 and 14 (the tick survives in the 16 px drawing), but it reads as a checkbox (fault 8).

## The mark

What it is: an equilateral ink triangle, base 19 modules, with red columns of 4, 9 and 6 modules rising from the ground line.

Is it ownable? Not yet. Its outline is a plain filled triangle. That outline is the most famous warning sign in the world, the app's own "needs you" sign, and close to a well-known developer platform's mark; inside it sits a rising bar chart, the stock picture of analytics and finance. At 29 and 16 px the red columns still show (the snapping and the optical boost work, and it holds better at 16 than the quotes), but what you see first at every size is a black warning triangle. Dark, clear and tinted all hold technically; in clear and tinted the bars become the bright layer and the analytics reading gets stronger.

Menu bar states at true size: writing (dots low) is distinct. Listening (column through the point) is distinct at 2x, weak at 1x on Windows (a 1 px notch). Ready and needs you are not distinct in one colour, and on a light bar not distinct in colour either.

Is the runner-up stronger? The quotes have the clearest meaning, but they are generic (the stock quote, testimonial and blockquote icon), they duplicate the snippets tool, their tails taper to nothing at 32 and 16, and they carry no state. They are safer, not stronger.

The one change: let the tall centre column rise through the point in the mark itself, at every size, by about 3 of the 24 grid units (about 2 modules on the 36 module canvas). The page already draws this picture for listening, and it is the most alive image in the section: your voice breaking out of the shape. It gives the outline something no warning sign, chart or other triangle has; it makes ready and needs you different outlines in the menu bar; and it survives 16 px as a notch through the apex. Listening then shows by colour (red columns), and in strict one colour by all three columns reaching full height.

## Wordmark

Baseline: right. Weight: the triangle's mass matches Geologica Bold, the red columns are thinner than its stems. Spacing and apex: see fault 12. Of the alternatives on the page, the record disc as the o and the block-built letters were right to drop.

## Prose to cut

- Icons intro, sentence 3: "The tools are ink, and each says why it is not the usual drawing." Most of them are the usual drawing. Cut.
- Rule: "the same grey when you squint. A solid disc becomes a ring to weigh the same." The family fails it (fault 4). Fix the weights or cut the claim.
- The third caption line under every sign ("a disc, as on every recorder. red, because red is you.", "the same block, squared. it never moves under your finger.", "centred by its weight, so it does not lean left.", "two bars, kept slim so pause weighs what play weighs.", "the warning triangle. it stands on ink, so it shows on white.", "three dots, as when a friend is typing. they sit on the line.", "a tick cut through the block: nothing is printed on green.", "columns of your voice. one drawing, so you learn it once."). Keep name and meaning only. "The same block, squared" is also wrong: record is a disc.
- Writing and more: keep the bold line "writing lies down, more stands up." and cut the two sentences after it; the picture shows them.
- Tool captions: cut all 28 why-lines. If any stay, keep only the five that depart from the usual drawing (key, words, library, export, camera), one short clause each.
- "hands-free: no icon. The word wins. A padlock would say secure. While a hands-free take runs, the capsule shows the red stop block, the one thing to press." becomes "hands-free: no icon. The word wins."
- "on each platform." paragraph: cut to one sentence, and remove "more" from the list (fault 10).
- Marks intro: keep the first sentence; cut "The same mark sits in the menu bar and shows what the app is doing."
- "second" paragraph: becomes "Two red quotation marks: what you said, written down."
- Menu bar paragraph: becomes "One picture per state. Done goes back to ready." The table shows the rest.

## Keep

1. The colour rule: red is only your voice (delete stays ink), each sign one fixed colour and meaning. It is the most ownable idea in the system.
2. The tall column breaking through the point: the most alive picture on the page. Promote it to the mark.
3. The craft: one generator, eight kit pieces, 3 unit parts and 2 unit gaps, true-pixel menu bar and tray glyphs per platform, size ladders on page and on ink. About twenty of the 28 tools read instantly and sit together as one family.

## What I could not check

- The live page in a browser: I reviewed screenshots plus my own rsvg renders, and rsvg antialiases differently from Chrome and from Core Graphics.
- A real macOS menu bar (translucency, wallpaper tint, the system's template rendering) and Windows at 125% and 150% scaling.
- Motion: the writing dots and the live meter animated.
- iOS 26 clear and tinted icons rendered by the system itself, not the page's simulation.
- Geologica's real font metrics: I measured pixels in the 1x screenshot.
- Any trademark search; the similarity to an existing developer platform's triangle is from memory, with no web.
