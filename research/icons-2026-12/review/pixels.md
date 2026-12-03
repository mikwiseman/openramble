# Pixel review: the five families at small sizes

Critic's lens: menu bar and tray glyphs, 16 and 24 px tools, real pixels only.
Date: 3 December 2026.

## Verdicts

- **Mark that holds best small: disc.** Its menu bar glyph is the only one that is crisp on every bar, at 1x and 2x, with 2 px gaps that never close. Bubble survives but is fragile. Ramble breaks on the Windows and Linux tray at 1x. Halves reads as a "minus in a circle" sign.
- **Hand at 16 px: line.** One 16 unit master puts most stems on whole pixels. Its weight is more even. Block at 16 is a mix of soft scaled drawings and heavy hand-drawn slabs.
- **Hand at 24 px: block at 1x; a tie at 2x.** The line's 3 px stroke straddles half pixels on most straight stems at 24 px 1x. At 2x both hands are clean, so the choice at 24 on Retina is style, not craft.
- **Signs:** good. Three fixes: one rhythm for listening, the one colour "needs you" at 16, the check at 16.
- **App icons:** disc is best at 60, 29 and 16. Every mark needs a hand drawn 16 px slot; the 16 px icon at 1x is a scaled vector for all four.

## How I measured

- I read real pixels: crops enlarged with point sampling, plus a text dump of each pixel's coverage.
- "Ink" is the share of the box the glyph covers (0 to 1). "Soft" is the share of inked pixels that are only partly covered. A crisp straight edged glyph sits near 0.05 to 0.15; a glyph with edges on half pixels sits at 0.35 or more.
- The PNG sheets stop at y 2080, but the tools on ink start at y 2086, so **the tools on ink are not in any sheet**. I rendered the same HTML with `shot.sh` at 2500 px tall into my scratchpad. The overlap with the shipped PNGs was pixel identical. I also rendered all 30 tools in a clean integer grid; it matched the sheet pixel for pixel, and I took the numbers from it.
- For the weight next to system glyphs I rendered macOS SF Symbols (13 pt, large scale) as a stand in for the menu bar. That is a proxy, not the real bar.

## 1. Menu bar and tray

| mark | 1x light | 1x dark | tray 1x (Windows, Linux) | 2x | verdict |
|---|---|---|---|---|---|
| disc | crisp | crisp | crisp | crisp | holds |
| bubble | holds, 1 px gaps | gaps thin out | holds, 1 px gaps | crisp | fragile |
| ramble | crisp lines, soft wave | same | **lines blurred** | crisp | fails on tray |
| halves | crisp | crisp | crisp | crisp | reads as a system sign |

**Disc.** A 16 by 16 px disc. Left half 7 px, centre gap 2 px, bars 4, 2, 4, 2, 4 rows. Every straight edge is on a whole pixel; only the round rim is anti-aliased. Same on all five bars and at 2x. Ink is 142 px, close to filled system glyphs (moon.fill 131, switch.2 135, speaker.wave.2.fill 127 in my render) and about 1.6 times Wi-Fi (87). So it is not too heavy next to filled system glyphs, but it is the darkest thing beside outline ones. Risk of confusion: the half filled circle silhouette echoes macOS "circle.lefthalf.filled" (appearance, contrast). The three bars separate it. Low risk. No confusion with listening, writing or needs you.

**Bubble.** The disc shrinks to 14 px to make room for the tail. All gaps become 1 px: the centre gap and both line gaps. On dark bars the light glyph spreads into 1 px dark gaps, so the lines start to merge. The tail is three rows, 1 to 3 px wide; at 1x it reads as a chipped corner, not a speech tail. A bubble in the tray also reads as "a chat app". Fix if kept: bars 3, 2, 4, 2, 3 rows (2 px gaps) in the 14 px disc, centre gap 2 px, and drop the tail from the bar glyph (keep it in the app icon).

**Ramble.** On the Mac box (18 wide) the arch radius is 2, so the lines land on rows 13 to 14 and 18 to 19: crisp. On the tray box (16 wide) `marks.py` computes r = (16 - 2) / 8 = 1.75. The lines then sit at y 8.5 to 10.5 and 13.5 to 15.5, so each 2 px line is drawn as one full row plus two half rows. On Windows and Linux at 1x the two lines are grey and doubled, and the wave turns into loose pixels. At 2x it is crisp. Fix: for the tray use 3 arches with r = 2 (14 px wide); lines then fall on rows 9 to 10 and 14 to 15. Shape risk: a wave over two shortening lines looks like the filter sign (line.3.horizontal.decrease), "align left" or a hamburger menu.

**Halves.** 13 px tall and 16 wide, so it looks a size smaller than the others. The 1 px gap between the two half discs reads as a bar through a disc: "minus in a circle" (minus.circle.fill) or a no entry sign. Fix: half discs of radius 7 with a 2 px gap (16 px tall), keeping the 4 px sideways offset, so the split reads as two pieces, not a stripe.

**The state glyphs.** Listening is crisp (Mac: 2 px bars, 2 px gaps; tray: 2 px bars, 1 px gaps). Writing is three 4 px dots on the bottom 4 rows of the box: the item drops to the baseline and keeps about a quarter of the ready glyph's ink, so it reads like an empty "..." overflow item. Consider centring the dots (rows 6 to 9). Needs you: the triangle has a 1 px ink edge on every bar. On the dark bars that edge disappears, so the yellow shape is 1 px smaller on each side (about 16 by 14 instead of 18 by 16) than on light bars. The signs already switch the edge to yellow on ink; the menu bar glyph should do the same.

## 2. The tools

Numbers are at 1x on page. On ink the shapes are the same; light glyphs spread, so every 1 px dark gap below gets worse on ink.

### Summary numbers

| | ink mean | ink spread (max / min) | soft, straight edged glyphs |
|---|---|---|---|
| block 24 @1x | 0.31 | 2.0 | 0.15 |
| block 16 @1x | 0.34 | 2.9 | 0.29 |
| line 24 @1x | 0.30 | 2.7 | 0.37 |
| line 16 @1x | 0.30 | 2.7 | 0.24 |
| block 24 @2x | 0.31 | 2.0 | 0.06 |
| line 24 @2x | 0.30 | 2.7 | 0.08 |

(Spread leaves out more, open and close, which are light by nature.)

### Block hand: what fails

Root cause first: only 9 of 30 block tools have a 16 px drawing (camera, copy, export, info, key, meeting, paste, snippets, words). The other 21 are the 24 drawing scaled by two thirds, so their edges fall on a two thirds pixel grid. And the 9 hand drawn ones run 1.3 to 1.6 times heavier than their own 24 px drawings. The 16 row is soft light shapes next to crisp heavy slabs.

- **your words 16.** A solid 12 by 14 slab with a small notch. Ink 0.59, the heaviest of all 120 cells (its 24 is 0.37). The spine gap of the 24 is lost, so it reads as a black card, not a book. Fix: keep the spine: spine x 3 to 4, gap x 5 to 6, cover x 7 to 14, ribbon notch 2 px wide and 4 px deep. Aim for ink near 0.40.
- **paste 16.** Solid 10 by 12 body with a 4 by 2 knob; the clip's 1 px notches fill in. Reads as a battery or a jar. Ink 0.46. Fix: cut a 2 px light band round the clip (clip 4 by 3 inside an 8 by 2 cut at the top of the body).
- **paste, file, delete, your words at 16** are four solid slabs that differ only in their top 3 to 5 px. At a glance they are one shape. Fix: give each a distinct interior cut (paste: the clip band above; file: a 4 by 4 fold cut on whole pixels; delete: see below; words: the spine).
- **key 16.** Eight holes of 1 by 2 px with 1 px bridges. It reads as texture and closes on ink. Fix: 2 by 2 px holes with 2 px bridges: top row x 3 to 4, 7 to 8, 11 to 12 at y 6 to 7; a space bar x 5 to 10 at y 10 to 11.
- **meeting 16.** A 1 px gap between the two solid bubbles; it closes on ink. Ink 0.44. Fix: 2 px gap, back bubble 7 by 4.
- **copy 16.** A 1 px gap between the back sheet (3 px thick) and the solid front sheet. Fix: back sheet 2 px thick, gap 2 px.
- **export 24 and 16.** Reads as a block with a notch plus a play triangle. The ink centre sits 2.0 px left of the box centre at 24 and 1.8 px at 16. At 24 the notch edges are half pixels (rows 10 and 13 at 50%). Fix: notch on whole rows 11 to 12, and move the glyph 1 px right or narrow the block from 10 to 8 px.
- **keep 24 and 16.** Head heavy: ink centre 2.8 px above centre at 24 (1.9 at 16), and the box sits 1 px high. At 16 the needle is 1 px on a half pixel (two 50% columns, rows 10 to 12) and the crossbar leaves a ghost row. Fix: move down 1 px; at 16 needle x 7 to 8, rows 10 to 13, crossbar rows 7 to 8.
- **screen recording 16.** The softest straight edged block cell: 67% of inked pixels are partial. The frame's inner edges and the stand are on half pixels; the stand smears over rows 11 to 14. Fix: frame x 1 to 14, y 1 to 10, 2 px thick; neck x 7 to 8 at y 11; foot x 5 to 10 at y 12 to 13.
- **on this device 16.** Screen soft on all four sides, base spread over three rows. Fix: screen x 3 to 12, y 3 to 9; base x 1 to 14, y 11 to 12.
- **share 16.** Tray walls 1.5 px with soft edges (55% partial). Fix: walls x 2 to 3 and 12 to 13, floor y 13 to 14.
- **delete 16.** Grey ghost rows 5 and 6 between lid and can. Fix: lid y 3 to 4, gap y 5 to 6, can y 7 to 14.
- **folder 16.** The tab is drawn at 20% and 75% rows and there is a ghost row under the body. Fix: tab y 3 to 4, body y 6 to 13.
- **settings 16.** Centre hole 2 by 2 px with soft edges, teeth on half pixels: a blob with a dot. Fix: a 16 drawing with ring outer radius 5, a 4 px hole (x 6 to 9) and six teeth 2 px wide, 2 px long.
- **microphone 16.** Soft cradle, ghost row at the base. Fix: a 16 drawing.
- **more 24.** Three dots of about 3 px with 75% of their pixels partial; ink 0.06, the faintest glyph in the hand. Fix: 4 by 4 px dots at rows 3 to 6, 10 to 13, 17 to 20 (centred on 12).
- Minor: **snippets 16** tails are 1 px diagonals under 6 by 6 heads, a little spotty. **camera** ink centre 1.6 px left at 24, normal for the sign, could move 1 px right.

### Line hand: what fails

- **Every straight stem at 24 px, 1x.** The 2 unit line becomes 3 px at 24. A centre line on an even unit lands on a pixel boundary (1.5 times an even number is whole), so a 3 px stroke covers two full pixels and two half pixels. In the dump that is "+##+" on every stem. Worst: pause 0.56 soft, delete 0.49, camera 0.49, download 0.49, keep 0.49, copy 0.44, screen 0.43, against 0.15 for block 24. At 2x it is clean (0.08). Fix, one rule: put every straight centre line on an odd unit. 1.5 times an odd number ends in .5, so the 3 px line is crisp at 24, and the 2 px line stays crisp at 16. Stems on the symmetry axis x = 8 (share, download, keep's needle, delete's centre line) cannot be odd; give them a 24 only nudge of half a pixel (one third of a unit).
- **pause 16 and 24.** Bars centred at 5.5 and 10.5, so even at 16 each bar is 1 full column plus two 50% columns. Ink 0.16, the lightest glyph in the hand. Fix: centre lines at x 5 and 11 (bars x 4 to 5 and 10 to 11 at 16; 6 to 8 and 15 to 17 at 24).
- **more 16 and 24.** Dots of radius 1.5 at y 3, 8, 13 put every edge on a half pixel (67% partial at 16). Fix: at 16, 2 by 2 px dots at rows 2 to 3, 7 to 8, 12 to 13; at 24, 4 by 4 px dots at rows 3 to 6, 10 to 13, 17 to 20.
- **keyboard ("key") 16 and 24.** Keys 2 px wide with 1 px gaps. In `keyboard()` the bottom row's last key (x 11 to 13) meets the frame's inner edge at 13, so at 16 columns 11 to 14 fuse and the key reads as a dent in the frame. At 24 the keys are 3 by 2 px on half pixels. Fix: top row two keys at x 5 to 6 and 9 to 10, bottom row one space bar at x 5 to 10, all on whole pixels, 2 px gaps.
- **settings.** The ring is 3 units thick and the teeth 3 units, breaking the hand's own 2 unit line. It is the heaviest line glyph (0.40) and the same as the block gear, with a 2 px hole. Fix: ring of radius 4 at 2 units, a 4 px hole, teeth 2 units.
- **meeting 16.** One 1 px row between the bubbles, and the back bubble's tail fuses with them (rows 7 to 10). Fix: 2 px gap; drop the back tail at 16.
- **edit 16.** The pencil body is 4 units wide, so by the hand's own rule it cannot hold a 2 unit hole and should be solid. Now it is hollow with 1 px specks inside; 56% of pixels are partial. Fix: solid body with a 2 px cut before the tip.
- **your words 16.** The ribbon is 3 px wide with only 1 px between it and the right side of the frame, and the frame's top line is broken by 1 px gaps. Fix: ribbon 2 px at x 9 to 10, leaving 2 px to the frame.
- Minor: **copy 16**, the back sheet's curl leaves a 1 px gap at rows 10 to 11. **open 16** is a soft 1.5 px chevron, light (0.11) but readable.

### Which hand, and why

- **At 16 px, line.** About 23 of 30 line tools are crisp; the seven failures are named above and each has a short fix. Weight is more even (standard deviation 0.07 against 0.10) and there is no slab. Block 16 has about ten soft scaled cells, six heavy slabs (your words, copy, export, paste, key, meeting), and four slabs that look alike.
- **At 24 px, block on a 1x screen** (15% soft against 37%). On 2x screens both are clean (6% and 8%), so pick by style. Note the line is not lighter at 24: mean ink 0.30 against 0.31. A 3 px line on 24 px (12.5%) is bolder than most 24 px line sets, which use 2 px.

## 3. Signs at 24 and 16

- **record, stop:** crisp, fine in colour and one colour, on page and on ink.
- **listening:** one sign, four rhythms. Sign at 24: 4 px bars, 2 px gaps. Sign at 16: 3 px bars, 1 px gaps. Mac menu bar: 2 and 2. Tray: 2 and 1. The 1 px gaps at 16 close on ink. Fix: 2 px bars with 2 px gaps at 16 (18 px wide, fits the 20 px box); keep 4 and 2 at 24; accept the tray's 2 and 1 as the one forced exception.
- **writing:** fine; the lightest sign by far (4 px dots at 16).
- **done:** at 24 good. At 16 the knocked out check is about 1.5 px and soft. Fix: a 2 px check stroke on whole pixels.
- **needs you:** colour at 16 is fine (ink "!" on yellow). One colour at 16: the dot of the "!" is a 2 by 1 hole at 50%, so it disappears and the sign reads as a triangle with a slot. Fix: bar hole 2 by 5 px (rows 5 to 9), 1 px bridge, dot hole 2 by 2 px (rows 11 to 12), all on whole pixels.
- Colour against one colour: the ink tokens (lighter red, blue, green, yellow) work. The check and "!" are cuts, so they show the background, which is consistent.

## 4. App icons at 60, 29 and 16

- **disc.** 60 and 29 hold: the white line gaps are about 1 px but clear. 16 at 1x: the line gaps turn grey and the centre gap is a grey column, so it reads as a red and black disc without lines. 16 at 2x is fine. Fix: a hand drawn 16 px slot: a 10 px disc, 2 px centre gap, bars 2, 2, 2, 2, 2 rows.
- **bubble.** As disc. At 16 at 1x the tail is a 2 px red nub that looks like a flaw. Fix: tail at least 3 by 3 px at 16, or drop it at 16.
- **ramble.** Strong at 60, fine at 29. At 16 at 1x the wave becomes a red zigzag and the lines blur over three rows. The weakest at 16. Fix: a 16 slot with two arches and lines on whole rows.
- **halves.** 60 and 29 hold. At 16 it is two 6 px blobs, and the mark fills only about 55% of the tile, so it looks smaller than neighbouring icons. In the app icon the halves touch; in the menu bar glyph they have a 1 px gap. Pick one.
- On the Windows taskbar at 24 px, disc and bubble hold; ramble's wave is jagged.

**The mark alone at 24 and 16** (the "mark alone" row) is the vector scaled, not the menu bar drawing. Disc at 16: the centre gap is two 50% columns and the line gaps are about 20%, so the halves fuse and the lines almost vanish. Halves at 16 and 24: the gap is one faint row, so the halves touch. Fix: use the pixel drawing at 16 and make one at 24.

## 5. Faults in the sheets themselves (not the icons)

- The tools on ink are cut off in every PNG (sheet is 2080 tall, they start at 2086).
- In tool rows 2 and 3, glyphs above a one line caption sit 4 px lower than glyphs above a two line caption (the figure grid stretches). It makes the rows look jagged. `align-content: start` on the figures fixes it.
- The menu bar rows have no system glyphs beside the mark, so weight next to the system cannot be judged from the sheet.

## 6. What I could not check

- The real macOS menu bar with real status items. I used SF Symbols rendered at 13 pt as a stand in.
- Windows at 125%, 150% and 175% (tray at 20, 24, 28 px). Every mark is on a 16 grid, so expect softness there; each needs its own ICO frame.
- Linux fractional scaling, real icns and ICO files, Liquid Glass clear and tinted looks below 60 px.
- Motion between states.

## 7. The eight worst faults, ranked

1. **Block tools at 16:** 21 of 30 are the 24 drawing scaled by two thirds, so edges fall between pixels (screen recording 67% soft; share, delete, device, folder, keep, settings, microphone). Fix: a 16 px drawing for every tool, on whole pixels.
2. **Line tools at 24, 1x:** 3 px strokes on even units straddle half pixels (37% soft against 15%): delete, camera, download, keep, copy, screen. Fix: straight centre lines on odd units; a half pixel 24 only nudge for stems on x = 8.
3. **Ramble on the tray:** r = 1.75 puts both lines on half pixels on Windows and Linux at 1x, and the wave breaks up. Fix: 3 arches with r = 2 (14 px); lines at rows 9 to 10 and 14 to 15.
4. **Halves in the menu bar:** 13 px tall with a 1 px split, so it reads as "minus in a circle". Fix: radius 7 halves, 2 px gap, 16 px tall, keep the 4 px sideways offset.
5. **Block "your words" at 16:** a 0.59 ink slab, and paste, file, delete, your words are four look-alike slabs. Fix: spine gap x 5 to 6, distinct interior cuts.
6. **Line "pause":** bars centred at 5.5 and 10.5 blur at both sizes. Fix: centre lines at x 5 and 11.
7. **Keyboard at 16 in both hands:** 1 px holes and gaps; the line version's last key fuses with the frame. Fix: two keys plus a space bar, 2 px gaps.
8. **The mark at 16 outside the menu bar** (the mark alone, the 16 px app icon at 1x) is a scaled vector: disc's centre gap and line gaps go grey and the halves fuse. Fix: reuse the menu bar's pixel drawing; add hand drawn 16 and 32 slots to the icns and ICO.

Evidence (scratchpad, may be cleared): `/private/tmp/claude-501/s/943508424009/scratchpad/px/gen/cmp-light-1x-0.png` (and `-1`, `-2`, `dark`, `2x` variants) put block above line for every tool; `/private/tmp/claude-501/s/943508424009/scratchpad/px/readycols.png` shows the four ready glyphs on all five bars.
