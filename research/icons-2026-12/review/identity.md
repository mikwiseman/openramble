# Identity review of the four marks

This review judges each mark as an identity and as an app icon. I read the five sheets in `out/` at 2x and at true 1x pixels, December 3, 2026. I cropped into the large icon, the six looks, the 60, 29 and 16 px sizes, the iPhone row, the Dock, the taskbars, the Linux bar, the menu bar rows and the lockups of every sheet. Numbers are on the 1024 canvas used in `marks.py` unless they end in px.

## Ranking

1. **Disc, with the block tools.** The disc wins. It is the only mark that is simple, ownable and well drawn at once. Its red half is half of the red record sign, so the mark belongs to the sign system. Its weakness is meaning, because a stranger sees a split disc and not words.
2. **Bubble.** The bubble is second, and only as the fallback if a test shows that strangers miss "voice" in the disc. It says "speech" fastest, but it says "chat app" just as fast, and its tail is badly joined.
3. **Halves.** Drop the halves as the app icon. It has the strongest small silhouette of the four, but it means nothing without a caption, and in dark mode it reads as a Pokéball split open.
4. **Ramble.** Drop the ramble first. A red wavy line over lines of text is the spelling error mark of every text editor. For a dictation app whose job is correct words, no first reading could be worse.

## What a stranger sees in one second

### Disc

- **Good.** A red half and a half made of lines, read left to right, suggests that something turns into lines. After a person has seen the red record disc in the app, the mark reads as "recorded, then written".
- **Bad.** The bands are three equal slabs, 176 high with 40 gaps, so bar to gap is 4.4 to 1. At that ratio they read as slices of a disc or a pie chart, not as lines of text.
- **Bad in one colour.** In the menu bar and the tray, a half filled circle is the system sign for contrast and appearance (`circle.lefthalf.filled`). A disc with a stem and three bars on the right is also close to the Elementor logo, an "E" built from bars inside a circle. I know that logo from memory and did not run a trademark search.
- **Weak.** Beside the word "openramble", the disc can read as a capital "E".
- **Ownable.** Mostly yes, if the Elementor check is clear. The construction, a whole red half against a sliced ink half, is specific.
- **Says "speak and it is written".** Partly. The colour code carries the meaning, and the slices do not.

### Bubble

- **Good.** A comic speech balloon is the known sign for spoken words written down. With lines inside, the meaning is the most direct of the four.
- **Bad.** A speech bubble is the sign of chat apps, e.g., Messages, WhatsApp, Signal, Messenger and Intercom. On an iPhone home screen people will file it as a messenger.
- **Bad in one colour.** The menu bar glyph is the system `text.bubble` sign, which means comments.
- **Bad.** A round bubble with its tail at the lower left is also the shape of the Discourse logo.
- **Ownable.** Weakly. Speech bubbles are the most crowded shape in software icons.

### Ramble

- **Good.** It draws the name literally, a rambling line that becomes straight lines.
- **Bad.** A red squiggle with text lines is the spelling error mark. It also reads as the approximately equal sign, as the haze or fog weather glyph, and at large size as a worm or a moustache.
- **Bad in one colour.** The wave over two bars reads as a hamburger menu or the "align left" text glyph. In the lockup it sits where a website puts its menu button.
- **Ownable.** No. Many transcription apps already show a wave turning into text.

### Halves

- **Good.** It is bold, calm and the most Bauhaus of the four.
- **Bad.** People will see a sunrise and its reflection, a bowl and its lid, or a letter "S".
- **Bad in dark mode.** A red top half and a white bottom half with a dark band between them is a Pokéball split open. It is also a round Indonesia or Monaco flag.
- **Bad in one colour.** At tray size it reads as a tilde or as a minus in a circle, which is the sign for remove.
- **Ownable.** No. Two offset half discs are a stock Bauhaus poster element.
- **Says "speak and it is written".** No. The step along is not visible as time, and the two halves are the same size, so nothing shows that one became the other.

## Sizes, looks and the menu bar

| | 60 px | 29 px | 16 px | dark, clear, tinted | menu bar and tray, one colour |
|---|---|---|---|---|---|
| Disc | Good, gaps 2.3 px | Soft, gaps 1.1 px | Fails, gaps 0.6 px and the ink half turns into grey hatching, but the red left half still reads | All hold. In tinted light the words drop to 36% tan, so the mark is mostly a brown half disc | Crisp, with 2 px gaps on whole pixels. It is heavy, a solid 16 px shape |
| Bubble | Good | Tail about 2 px, holds | Tail about 1 px, reads as a nub or a rendering error | All hold | Tail survives. Reads as the comment glyph |
| Ramble | Fair | The holes in the wave fill in and the wave becomes a red strip | A red smudge over two bars | Lines fade in tinted and clear, so the wave dominates | Jagged wave. Reads as a menu button |
| Halves | Best | Best | Still two clear halves | All hold. Dark reads as a Pokéball | Crisp. Reads as a tilde or a minus in a circle |

The small sizes on the sheets are the exact large vectors scaled down. `marks.py` says the chosen mark gets its own pixel drawings below 200 px, so the disc failure at 16 px is expected and fixable.

## Drawing quality

### Disc

The disc is the cleanest drawing. It is 608 across, which is 59% of the tile. The seam between voice and words is 40 (3.9%), the three bands are 176 high with 40 gaps, and corners are rounded by 12. The mass centre sits 1.6% left of the tile centre because the ink half loses area to the gaps (red covers 12.5% of the tile and ink 10.4%). Black is darker than red, so the two halves look balanced. Nothing here needs fixing for the large icon.

### Bubble

The bubble shrinks the disc to 576 (56%) and lifts it 36 to make room for the tail. The tail has two faults.

- The lower edge of the tail runs into the circle about 40 before the seam, so a short, nearly flat piece of arc sits between the tail and the seam. At large sizes it shows as a small shelf. Fix it by running the tail's lower edge straight to the seam's bottom corner at (492, 763).
- The concave corner where the tail's upper edge leaves the disc is sharp, while every outer corner is rounded by 12 to 14. Fix it with a fillet of about 24.

The red half with its tail also hangs 81 below the ink half, so the bottom edge of the mark is uneven.

### Ramble

The wave has a centreline radius of 64 and a stroke of 96, so its inner radius is only 16. Every join is pinched into a tiny round hole 32 across. The flat ends are cut on the midline and look trimmed rather than drawn. The wave is 224 tall against bars 96 tall, so the red part dominates and the written part looks like an afterthought.

### Halves

The halves are clean primitives with exact point symmetry, and the mass centre is on the tile centre. Each half is 464 across (45%), and the mark is 696 wide by 508 tall, so it is wide and short in the tile. The voice and the words have the same size and weight, so the mark has no hierarchy.

## Does the tools hand match the mark

Disc with block tools and halves with block tools are drawn by the same hand, because the marks and the tools are solid shapes with small radii and even cuts. Disc with line tools and bubble with line tools are not, because the marks are solid masses and the tools are 2 px outlines, and the line set itself mixes solid parts (settings gear, microphone, quotes) into outlines. Ramble with line tools is the best match for the line hand, because the ramble is a stroke of about 9% of its box and the tools use 2 px on 24, about 8%.

## The three most valuable changes to the disc

1. **Open the line gaps so the ink half reads as lines of writing.** Raise the two horizontal gaps from 40 to 72 (3.9% to 7% of the tile), which takes each band from 176 to about 155. Keep the seam between voice and words at 48. Bar to gap goes from 4.4 to 1 to about 2.2 to 1, which is closer to how lines of text look. At 29 px the line gaps grow from 1.1 px to 2 px. The wider gaps also move the one colour glyph away from the contrast sign and the Elementor "E".
2. **End the bottom line short.** Stop the bottom band at x = 700, about 60% of the way from the seam to the rim, with a straight end rounded by 12. A short last line is the clearest sign of a written paragraph that fits inside a disc, and the notch makes the silhouette more ownable. The risk is that the notch reads as a bite. Show the pure disc and the short last line to ten strangers for five seconds each before deciding.
3. **Draw the small sizes by hand.** Use these rules:
   - At 16 px (Finder lists, Windows small icons, Linux 16), draw the disc 11 px across, which is 69% of the tile instead of 59%. Use 5 px of red, a 1 px seam and 5 px of ink split into two bands with a 1 px gap, every edge on a whole pixel.
   - At 29 to 32 px, keep three bands with 2 px line gaps and a 1 px seam, every straight edge on a whole pixel.
   - In the menu bar, keep the 2 px gaps, and test a 14 pt disc against the current 16 pt next to real system glyphs, because the solid 16 pt half disc is the heaviest object in the bar.

One more point for Mik to decide. On Windows and Linux the mark sits on a white rounded tile, which looks like a ported iPhone icon on a dark taskbar. The bare disc without a tile may fit those platforms better.

## What I could not check

- I could not see real Liquid Glass rendering from Icon Composer, e.g., specular edges along 40 unit gaps and layer depth. The sheets fake the clear and tinted looks with flat opacity.
- The iPhone row, the Dock and the taskbars use blank placeholder tiles, so I could not judge the icon next to Messages, WhatsApp or busy Dock icons.
- I could not see the glyph in a real macOS menu bar next to system glyphs. The contrast sign confusion is my inference.
- I did not run a trademark search. The Elementor and Discourse resemblances come from memory.
- I did not check fractional scaling on Windows and GNOME (125% and 150%) or Windows high contrast themes.
- Every stranger reading above is my own. A five second test with ten people per mark would confirm or reject them.
- I did not judge motion.
