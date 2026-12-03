#!/usr/bin/env python3
"""Ten Bauhaus design-system directions for OpenRamble, second pass.

Writes one brief per direction into ../briefs. Each brief holds six image
prompts (foundations, components, iPhone, Mac desktop, Mac windows, icons)
that a Codex session passes to its image generator unchanged.

What the second pass fixed in every direction (the first pass is kept in
directions_v1.py and out-v1/):
- one mark per system that changes shape through the five states, and the
  same mark is the menu bar glyph, the capsule mark and the record control;
- the accent colour appears only while the microphone is live;
- the operating system's own parts (windows, menu bar, toolbar buttons, the
  floating capsule) stay standard; the system lives in the content;
- the listening screen shows the words as they arrive;
- a second palette row, two type weights, readable greys, lists newest first.
"""
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent

TAKES = [
    ("12:51", "The deploy passed. Let's ship the menu bar fix on Monday."),
    ("12:40", "Remind me to call the bank at four."),
    ("11:05", "The release notes are in the shared folder."),
    ("9:32", "Send it to Ana by noon."),
]
HERO = TAKES[0][1]
LIVE = "The deploy passed. Let's ship the menu bar"
STATES = ["ready", "listening", "writing", "pasted", "attention"]

GLASS = ("the operating system's neutral Liquid Glass (clear, faintly frosted, softly refracting what is behind it, "
         "a fine bright rim, a soft shadow, no tint, no outline)")
DEFAULTS = dict(
    more="a small round button of clear system Liquid Glass holding three small dots in a row",
    back="a small round button of clear system Liquid Glass holding a left chevron",
    discard="a round button of clear system Liquid Glass about 56 pt holding a thin diagonal cross (an X)",
    time="a round button of clear system Liquid Glass about 56 pt showing the running time '0:07'",
    panes=("each pane is a small line icon above its label (a gear, a tick in a circle, a book, a lowercase 'i' in "
           "a circle), drawn in the system's icon style"),
    listen_page="",
    modes=("light", "dark"),
)

D = []

D.append(dict(
    slug="01-primar", name="Primär", case="sentence",
    idea="Three shapes, three colours, three states.",
    ground="paper white #FAF8F3", frame="ink black",
    system=(
        "Bauhaus primary system, after the pairing Kandinsky taught in 1923: yellow triangle, red square, blue "
        "circle. Paper white #FAF8F3 ground, ink #111111 text, grey #6B6963 for secondary text. Exactly three "
        "colours, each bound to one shape and one state and used nowhere else: red square #E1251B = listening, blue "
        "circle #1F3FBF = writing, yellow triangle #F6C400 with a thin ink outline = needs attention. Everything "
        "else is ink on paper. Flat: no gradients and no shadows. Typeface: a geometric sans-serif like Futura "
        "(perfectly round 'o', single-storey 'a') in two weights only, regular and medium, never light, sentence "
        "case. 1 pt ink hairlines divide lists. Strict grid, wide margins, flush-left asymmetric layout."),
    face="Jost, regular and medium",
    swatches=[("paper", "#FAF8F3"), ("ink", "#111111"), ("grey", "#6B6963"), ("red", "#E1251B"),
              ("blue", "#1F3FBF"), ("yellow", "#F6C400")],
    swatches_alt=[("ground", "#121212"), ("paper", "#F3F0E8"), ("grey", "#A09D96"), ("red", "#FF4B3A"),
                  ("blue", "#5B7CFF"), ("yellow", "#FFD21F")],
    marks=dict(
        ready="an ink ring: a circle outline with a thick stroke, empty inside",
        listening="a solid red square with sharp corners",
        writing="a solid blue circle",
        pasted="a short, thick, solid ink horizontal bar",
        attention="a solid yellow triangle pointing up with a thin ink outline"),
    glyphs=dict(ready="a ring", listening="a solid square", writing="a solid disc",
                pasted="a short thick horizontal bar", attention="a solid triangle pointing up"),
    capsule=dict(
        listening="a small solid red square, a row of seven tiny red squares of different sizes as a live level, and '0:07'",
        writing="a small solid blue circle and the word 'Writing…'",
        pasted="a short thick ink bar and the word 'Pasted'",
        attention="a small yellow triangle with an ink outline and the words 'No microphone'"),
    ready="an ink ring about 84 pt wide with a 4 pt stroke, empty inside, flat",
    stop="a solid red square about 72 pt with sharp corners, flat",
    ready_mac="an ink ring about 40 pt with a 3 pt stroke",
    voice=("one large solid red square in the centre whose size follows the voice, with two thin red square "
           "outlines around it like echoes, each a little larger than the last"),
    row=("the time in small grey figures in a narrow left column, the words in ink to its right, a 1 pt ink "
         "hairline under each row"),
    selected="it is set in medium weight and marked by a 3 pt ink bar at its left edge",
    play=("a small solid ink triangle pointing right, then a 1.5 pt ink line whose played part is thicker, with a "
          "short vertical ink bar as the handle"),
    buttons=("primary = solid ink sharp-cornered rectangle with a paper-white label; secondary = paper-white "
             "sharp-cornered rectangle with a 1.5 pt ink outline and ink label; quiet = an ink word in medium "
             "weight with no outline, no fill and no underline"),
    toggle=("off = an outlined rectangular track with a solid ink square knob at the left; on = the track filled "
            "solid ink with a paper-white square knob at the right"),
    segmented="adjoining sharp rectangles with 1.5 pt ink outlines; the selected one is solid ink with paper-white text",
    field="grey placeholder text on a single 1.5 pt ink bottom rule",
    popup="the value in ink followed by a small pair of up and down chevrons, on a 1 pt ink bottom rule",
    keycap="a small square with a 1.5 pt ink outline containing 'fn'",
    wallpaper="flat warm light grey #E6E3DC",
    window_note="Window content is flat paper white #FAF8F3.",
    icon_kept="paper white, with the triangle solid ink and its nine bars cut out in paper white with square ends",
    icon_new=("a paper-white icon almost filled by one solid red square with sharp corners, holding nine "
              "paper-white vertical level bars of different heights with square ends"),
    glyph_kept="a tiny solid black triangle with three square-ended bars cut out of it",
    icon_set="1.5 pt ink lines with square ends and sharp corners, built from circles, squares, triangles and straight lines",
))

D.append(dict(
    slug="02-dessau", name="Dessau", case="sentence", caps=True,
    idea="The building. A pane of glass for every state.",
    ground="broken white #F1EFE9", frame="anthracite",
    system=(
        "After the Bauhaus building in Dessau (Walter Gropius, 1926): broken-white rendered walls, a grey plinth "
        "band, an anthracite steel curtain wall, pale glass, and red on the entrance doors alone. Wall #F1EFE9 "
        "ground, anthracite #2D2F33 for text and frames, grey #6C6D69 for secondary text, glass #C9D6DC, door red "
        "#C8281E used only while the microphone is live. No pure white and no pure black. The page is a calm wall "
        "with no boxes around things; the grid of mullions appears only where the voice lives. One module: the "
        "pane, a rectangle taller than it is wide (2:3) with a 1.5 pt anthracite frame. Typeface: a plain "
        "engineering grotesque like DIN, regular and medium, sentence case; only the title and section labels are "
        "small, widely tracked UPPERCASE. Rectangles only, flat, no gradients, no shadows."),
    face="DIN, regular and medium",
    swatches=[("wall", "#F1EFE9"), ("anthracite", "#2D2F33"), ("grey", "#6C6D69"), ("band", "#A8A9A4"),
              ("glass", "#C9D6DC"), ("door", "#C8281E")],
    swatches_alt=[("night", "#1E2023"), ("frame", "#E6DFCF"), ("grey", "#9A9B96"), ("lit pane", "#F2E3B3"),
                  ("glass", "#3A444B"), ("door", "#E0453A")],
    marks=dict(
        ready="an empty pane: a tall rectangle with an anthracite frame and nothing inside",
        listening="the pane filled with door red from the bottom up to two-thirds of its height",
        writing="the pane split by one vertical mullion, its left half filled solid anthracite",
        pasted="the pane filled solid anthracite",
        attention="the pane crossed by one thick anthracite diagonal from lower left to upper right"),
    glyphs=dict(ready="an empty framed tall rectangle", listening="the tall rectangle filled from the bottom to two-thirds",
                writing="the tall rectangle with its left half filled", pasted="a solid tall rectangle",
                attention="the framed tall rectangle crossed by one thick diagonal"),
    capsule=dict(
        listening=("a small pane filled red from the bottom to two-thirds, a miniature curtain wall of eight tiny "
                   "panes filled to different heights in anthracite as a live level, and '0:07'"),
        writing="a small pane with its left half filled anthracite and the word 'Writing…'",
        pasted="a small solid anthracite pane and the word 'Pasted'",
        attention="a small pane crossed by a thick diagonal and the words 'No microphone'"),
    ready="an empty pane about 56×84 pt with a 2 pt anthracite frame",
    stop="the same pane filled with door red from the bottom up to two-thirds of its height",
    ready_mac="an empty pane about 28×42 pt with a 1.5 pt anthracite frame",
    voice=("a curtain wall: one row of fourteen tall narrow panes divided by thin anthracite mullions; each pane is "
           "filled from the bottom with pale glass blue-grey to a different height, following the voice; only the "
           "newest pane, at the right end, is filled with door red"),
    row=("the time in small grey figures above the words, the words in anthracite; rows are separated by space and "
         "one 1 pt grey line; no boxes"),
    selected="it is set in medium weight and marked by a 3 pt anthracite bar at its left edge",
    play=("a small solid anthracite triangle, then one long narrow framed pane as the track, filled anthracite up "
          "to the playing position"),
    buttons=("primary = solid anthracite sharp-cornered rectangle with a broken-white label; secondary = "
             "broken-white sharp-cornered rectangle with a 1.5 pt anthracite frame and anthracite label; quiet = an "
             "anthracite word in medium weight with no frame"),
    toggle=("a sliding window: off = a framed rectangular track with a solid anthracite rectangular knob at the "
            "left and the rest empty; on = the track filled pale glass with the knob at the right"),
    segmented=("words in a row with no frames; the selected word is in medium weight with a 3 pt anthracite bar "
               "under it, the others grey"),
    field="grey placeholder text on a single 1.5 pt anthracite bottom rule",
    popup="the value in anthracite followed by a small pair of up and down chevrons, on a 1 pt anthracite bottom rule",
    keycap="a small framed pane containing 'fn'",
    wallpaper="flat light concrete grey #D5D4CE",
    window_note="Window content is flat broken white #F1EFE9.",
    icon_kept=("a broken-white wall, with the triangle solid anthracite like a gable and its nine bars cut out as "
               "tall narrow panes of pale glass, the tallest pane door red"),
    icon_new=("a broken-white wall holding one row of five tall narrow panes with thick anthracite frames, each "
              "filled from the bottom to a different height in pale glass, the tallest filled door red"),
    glyph_kept="a tiny solid black triangle with three narrow vertical slits cut out of it",
    icon_set="thin straight anthracite lines and rectangles with square ends, as few curves as possible",
))

D.append(dict(
    slug="03-universal", name="universal", case="lower", sub_lower=True,
    idea="Type is the interface. The words are the picture.",
    motto="why write big, if one cannot speak big?",
    ground="warm paper #F2EDE1", frame="ink black",
    system=(
        "After Herbert Bayer's 1925 universal alphabet: type is the whole interface, and there are no icons. One "
        "monoline geometric sans-serif built from circles and straight strokes of constant weight, plain, with no "
        "decorative letterforms: medium for interface words, which are all lowercase; regular for the sentences a "
        "person dictated, which keep their capitals. Names and units keep their capitals too. Three type sizes "
        "only. Every control is a word. One bar per screen, and it belongs to the voice: it sits under the word "
        "that names the state, a thin ink rule at rest and a thick red bar #D92B1C only while the microphone is "
        "live. Buttons, tabs and fields never have bars. Warm paper #F2EDE1, ink #0E0E0E, grey #6B6963. Flush "
        "left, with a narrow left column for times and small labels. Flat: no gradients, no shadows, no rounded "
        "corners."),
    face="universal, regular and medium",
    swatches=[("paper", "#F2EDE1"), ("ink", "#0E0E0E"), ("grey", "#6B6963"), ("red", "#D92B1C")],
    swatches_alt=[("ground", "#0E0E0E"), ("paper", "#F2EDE1"), ("grey", "#A19E96"), ("red", "#FF4A36")],
    marks=dict(
        ready="a bold geometric lowercase letter 'r' on its own",
        listening="the letter 'r' sitting on a thick red bar",
        writing="the letter 'r' followed by three dots, 'r…'",
        pasted="the letter 'r' followed by a full stop, 'r.'",
        attention="the letter 'r' followed by an exclamation mark, 'r!'"),
    glyphs=dict(ready="a bold lowercase 'r'", listening="the 'r' on a thick bar", writing="'r…'", pasted="'r.'",
                attention="'r!'"),
    capsule=dict(
        listening="the word 'listening' in ink with a short thick red bar under it, and '0:07'",
        writing="the word 'writing…' in ink",
        pasted="the word 'pasted.' in ink",
        attention="the words 'no microphone!' in ink"),
    ready=("the single word 'speak' set large in ink, sitting on a thin 1.5 pt ink rule that spans the width of "
           "the screen"),
    stop="the single word 'done' set large in ink, sitting on a thick red bar (about 12 pt tall) that spans the width",
    ready_mac="the word 'speak' in ink medium on a thin ink rule",
    discard="the small grey word 'discard'",
    time="the running time '0:07' in ink figures",
    voice=(f"no picture at all: the words themselves, as they arrive, set very large in ink, regular weight, flush "
           f"left, filling the upper half of the screen: '{LIVE}', with the last two words in grey because they "
           f"are still being heard"),
    live=False,
    row=("the time in small grey figures in a narrow left column; the words in ink, regular weight, flush left, to "
         "its right; a thin 1 pt ink rule between dictations"),
    selected="it is set in medium weight, the others in regular",
    more="a small capsule button of clear system Liquid Glass holding the lowercase word 'more'",
    back="a small capsule button of clear system Liquid Glass holding the lowercase word 'back'",
    play="the lowercase word 'play', then a thin grey line whose played part is ink",
    buttons=("primary = a paper-coloured lowercase word on a solid ink sharp-cornered rectangle; secondary = an "
             "ink lowercase word inside a sharp-cornered rectangle with a 1.5 pt ink outline; quiet = an ink "
             "lowercase word alone"),
    toggle=("the two words 'off' and 'on' side by side: the active word in ink medium, the other in grey regular; "
            "off = 'off' is ink; on = 'on' is ink"),
    segmented="lowercase words in a row with no bars and no frames; the selected word is ink medium, the others grey",
    field="grey lowercase placeholder text with a thin ink text cursor before it, and nothing else",
    popup="the value in ink followed by a small pair of up and down chevrons",
    keycap="a small sharp square with a 1.5 pt ink outline containing 'fn'",
    wallpaper="flat warm grey-beige #DDD6C7",
    window_note="Window content is flat warm paper #F2EDE1. There are no icons anywhere.",
    panes="each pane is a lowercase word only, with no icon",
    steps=dict(done="the bold letter 'r' followed by a full stop, 'r.', in ink",
               now="the bold letter 'r' alone, in ink",
               next="the bold letter 'r' alone, with no full stop after it, in light grey"),
    icon_kept="warm paper, with the triangle solid ink and its nine bars cut out in warm paper with square ends",
    icon_new="warm paper holding one large bold ink geometric lowercase 'r' that sits on a thick red bar",
    glyph_kept="a tiny solid black triangle with three square-ended bars cut out of it",
    words=("This system has no interface icons: every control is a word. Show the twelve controls as large "
           "lowercase ink words in a tidy grid of three columns and four rows, in this order: 'speak', 'done', "
           "'pasted.', 'attention!', 'play', 'pause', 'copy', 'delete', 'search', 'settings', 'microphone', "
           "'screen'. Only 'done' sits on a thick red bar; 'speak' sits on a thin ink rule; no other word has a "
           "bar."),
))

D.append(dict(
    slug="04-homage", name="Homage", case="sentence",
    idea="Albers' squares. The surround tells the state.",
    ground="warm linen grey #E9E4DA", frame="ink #1C1B19",
    system=(
        "After Josef Albers' 'Homage to the Square', drawn with his exact scheme: a square 10 units wide holds "
        "squares of 8, 6 and 4 units that are never concentric and never touch an edge. Each inner square floats "
        "low inside the one around it, and the surrounding colour shows on all four of its sides: a narrow band "
        "below, a band twice as wide at each side, and a band three times as wide above. Flat matte colour, edges meeting with no outlines, no shadows, no "
        "gradients. Four layouts exist (10-8-6-4, 10-6-4, 10-8-4, 10-8-6) and the layout names the state. The "
        "innermost square is always ochre #E0A526: it is the voice, and the squares around it change. Linen ground "
        "#E9E4DA, darker linen #D2CABA, ink #1C1B19, grey #6B675F; a warm family of orange #E8662A, cadmium red "
        "#C92F23 and maroon #6E1F1C used only while the microphone is live; a cool family of grey-blue #7F92A3 and "
        "deep blue #2E4057. Typeface: a quiet neutral grotesque like Helvetica, regular and medium only, sentence "
        "case. Square corners only, no circles."),
    face="Helvetica, regular and medium",
    swatches=[("linen", "#E9E4DA"), ("ink", "#1C1B19"), ("grey", "#6B675F"), ("ochre", "#E0A526"),
              ("orange", "#E8662A"), ("cadmium", "#C92F23"), ("maroon", "#6E1F1C"), ("deep blue", "#2E4057")],
    swatches_alt=[("ground", "#1F1D1A"), ("linen", "#E9E4DA"), ("grey", "#A39E94"), ("ochre", "#EBB33A"),
                  ("cadmium", "#E0483A")],
    marks=dict(
        ready="a flat pale grey #C9C8C2 square holding only one small flat ochre square that sits low inside it (every inner square floats low with the colour around it showing on all four sides, narrowest below; none touches an edge)",
        listening=("four flat nested squares, each sitting low inside the last: maroon outermost, then cadmium "
                   "red, then orange, with the small ochre square innermost (every inner square floats low with the colour around it showing on all four sides, narrowest below; none touches an edge)"),
        writing="three flat nested squares sitting low: deep blue outermost, then grey-blue, with the small ochre square innermost (every inner square floats low with the colour around it showing on all four sides, narrowest below; none touches an edge)",
        pasted="three flat nested squares sitting low: ink outermost, then darker linen, with the small ochre square innermost (every inner square floats low with the colour around it showing on all four sides, narrowest below; none touches an edge)",
        attention="three flat nested squares sitting low: ink outermost, then cadmium red, with a large ochre square innermost (every inner square floats low with the colour around it showing on all four sides, narrowest below; none touches an edge)"),
    glyphs=dict(
        ready="a thin square outline with a small solid square floating low inside, not touching the outline",
        listening="a solid square holding two nested clear square rings",
        writing="a thin square outline with a medium solid square sitting low inside",
        pasted="a solid square with one small clear square sitting low inside",
        attention="a solid square with one large clear square sitting low inside"),
    capsule=dict(
        listening=("a small listening mark (maroon, red, orange and ochre nested squares), a row of five tiny "
                   "ochre squares of different sizes as a live level, and '0:07'"),
        writing="a small writing mark (deep blue, grey-blue and ochre nested squares) and the word 'Writing…'",
        pasted="a small pasted mark (ink, linen and ochre nested squares) and the word 'Pasted'",
        attention="a small attention mark (ink, red and a large ochre square) and the words 'No microphone'"),
    ready="the ready mark about 84 pt: a flat pale grey square with the small ochre square sitting low inside it (every inner square floats low with the colour around it showing on all four sides, narrowest below; none touches an edge)",
    stop=("the listening mark about 84 pt: maroon, cadmium red, orange and ochre squares nested low inside one "
          "another, flat, no outlines (every inner square floats low with the colour around it showing on all four sides, narrowest below; none touches an edge)"),
    ready_mac="the ready mark about 40 pt: a pale grey square with the small ochre square sitting low inside",
    voice=("one large Homage almost as wide as the screen: a maroon square holding a cadmium red square, an orange "
           "square and an ochre centre, each sitting low inside the last with margins 1 below, 2 beside, 3 above; "
           "the inner squares look swollen, as if breathing with the voice (every inner square floats low with the colour around it showing on all four sides, narrowest below; none touches an edge)"),
    row=("the words in ink and the time small and grey at the right; no marks and no divider lines, only generous "
         "space between rows"),
    selected="it sits on a lighter flat field #F3EFE7",
    play="a small solid ink triangle, then a flat darker-linen bar whose played part is ochre",
    buttons=("primary = solid ink sharp-cornered rectangle with a linen-coloured label; secondary = flat "
             "darker-linen #D2CABA sharp-cornered rectangle with an ink label; quiet = an ink word in medium "
             "weight alone"),
    toggle=("off = a flat darker-linen rectangular track with a flat square linen knob at the left; on = an ink "
            "track with the square linen knob at the right"),
    segmented="flat adjoining darker-linen rectangles with no outlines; the selected one is a lighter field #F3EFE7",
    field="a flat lighter rectangle #F3EFE7 with grey placeholder text",
    popup="a flat darker-linen rectangle holding the value in ink and a small pair of up and down chevrons",
    keycap="a small flat lighter square sitting low inside a slightly larger darker-linen square, containing 'fn'",
    wallpaper="flat muted grey-blue #7F92A3",
    window_note="Window content is flat linen #E9E4DA with no lines anywhere, only fields of colour.",
    icon_kept=("a flat ochre field, with the triangle flat maroon sitting low in the field and its nine bars cut "
               "out in orange with square ends; no outlines"),
    icon_new=("the listening mark filling the whole icon in exact proportions: a maroon field holding cadmium "
              "red, orange and ochre squares, each sitting low inside the last (every inner square floats low with the colour around it showing on all four sides, narrowest below; none touches an edge)"),
    glyph_kept="a tiny solid black triangle with three square-ended bars cut out of it",
    icon_set="thin ink lines of one weight with square ends and sharp corners",
))

D.append(dict(
    slug="05-punkt-linie", name="Punkt · Linie", case="sentence",
    idea="Silence is a point. A voice is a line.",
    ground="pure white #FFFFFF", frame="thin black",
    system=(
        "After Kandinsky's 'Point and Line to Plane' and Paul Klee's active line on a walk. One mark that changes: "
        "at rest it is a point; speaking pulls the point into a line that walks across the page; on release the "
        "line straightens into the baseline under the words, and the point comes to rest at its end like a full "
        "stop. The line is never a waveform and never a zigzag: it is one continuous walk with calm curves and an "
        "occasional loop, its width following the pitch of the voice and its length the time. White #FFFFFF, black "
        "#000000, grey #6E6E6E, hairline #D9D9D9, and a single red point #E8291C that exists only while the "
        "microphone is live. No fills, no boxes, no cards, no shadows. Typeface: a contemporary grotesque like "
        "Univers, regular and medium only, never light, sentence case; dictated words large with open leading. "
        "Enormous white space."),
    face="Univers, regular and medium",
    swatches=[("white", "#FFFFFF"), ("black", "#000000"), ("grey", "#6E6E6E"), ("hairline", "#D9D9D9"),
              ("live point", "#E8291C")],
    swatches_alt=[("ground", "#000000"), ("white", "#FFFFFF"), ("grey", "#9A9A9A"), ("hairline", "#2A2A2A"),
                  ("live point", "#FF4A36")],
    marks=dict(
        ready="one solid black point",
        listening=("a small solid black point from which a black line walks to the right in one calm curve with a "
                   "single loop, ending in a solid red point"),
        writing="a row of four short black dashes followed by a solid black point",
        pasted="a straight horizontal black line that ends, at its right, in a solid black point",
        attention="a short vertical black line above a solid black point, an exclamation mark"),
    glyphs=dict(ready="a solid point", listening="a point with a short curved line that makes one loop",
                writing="three short dashes and a point", pasted="a straight line ending in a point",
                attention="an exclamation mark"),
    capsule=dict(
        listening="a short black line walking in a small curve with one loop, ending in a solid red point, and '0:07'",
        writing="three short dashes with a solid black point and the word 'Writing…'",
        pasted="a short straight line ending in a solid black point and the word 'Pasted'",
        attention="a small black exclamation mark and the words 'No microphone'"),
    ready="a round button of clear system Liquid Glass about 84 pt holding one solid black point about 22 pt",
    stop="the same round glass button holding one short, thick red horizontal line with round ends",
    ready_mac="a round button of clear system Liquid Glass about 40 pt holding a solid black point",
    voice=("one continuous black line that starts at a small solid black point at the left and walks across the "
           "full width of the screen in calm, fluid curves with two small loops, like Paul Klee taking a line for "
           "a walk; its thickness varies gently between thin and medium; it ends at the right in one solid red "
           "point. It is not a waveform and not a zigzag"),
    row=("the words in black and the time in small grey figures at the far right; no bullets, no dividers and no "
         "boxes, only generous space between rows"),
    selected="it is set in medium weight with a short vertical black line at its left margin",
    play="a small solid black triangle, then a hairline with a solid black point marking the playing position",
    buttons=("primary = solid black pill with a white label; secondary = white pill with a 1 pt black outline and "
             "black label; quiet = a black word in medium weight alone, with no underline"),
    toggle=("a short hairline: off = a hollow point (a thin circle outline) at its left end; on = a solid black "
            "point at its right end"),
    segmented=("words in a row with generous space between them; the selected word is black, medium weight, with "
               "a small solid point before it; the others are grey"),
    field="grey placeholder text on a single hairline",
    popup="the value in black followed by a small pair of up and down chevrons, on a single hairline",
    keycap="a small rounded square with a 1 pt black outline containing 'fn'",
    wallpaper="flat very light grey #EFEFEF",
    window_note="Window content is pure white with no fills and no boxes.",
    steps=dict(done="a solid black point", now="a hollow point: a black circle outline, empty inside",
               next="a hollow point in light grey"),
    icon_kept=("pure white, exactly as it is today: the triangle solid black and its nine bars cut out in white "
               "with square ends"),
    icon_new=("a black icon with one solid white point at the lower left and a single heavy white line that leaves "
              "it and crosses the icon in one calm rising curve with a single loop"),
    glyph_kept="a tiny solid black triangle with three square-ended bars cut out of it",
    icon_set="1.5 pt black lines with round ends, open and airy, no fills and no boxes",
))

D.append(dict(
    slug="06-lichtspiel", name="Lichtspiel", case="sentence",
    idea="Moholy-Nagy's light. Black, white, grey, and one red light.",
    ground="near-black #0B0B0C", frame="dim grey #3A3A3D",
    system=(
        "After László Moholy-Nagy's photograms and his 1930 film of the Light Prop, 'Ein Lichtspiel: schwarz weiss "
        "grau'. A world of black, white and grey: near-black ground #0B0B0C, soft white text #F5F5F2, grey #9A9A9E "
        "for secondary text. Behind the content drift soft photogram shadows, off-centre: translucent grey discs, "
        "a perforated grid of small holes, thin rods and rings, overlapping with soft edges, like objects laid on "
        "photographic paper. Never neon, never rainbow, no coloured overlaps, no glow effects. Colour is a single "
        "light with one meaning: warm red #FF4A36, lit only while the microphone is live. Typeface: the system "
        "grotesque, SF Pro, regular and medium, sentence case, crisp. Discs, rings and capsules; no outlined "
        "boxes."),
    face="SF Pro, regular and medium",
    modes=("dark", "light"),
    swatches=[("black", "#0B0B0C"), ("white", "#F5F5F2"), ("grey", "#9A9A9E"), ("shadow", "#2A2A2D"),
              ("live light", "#FF4A36")],
    swatches_alt=[("paper", "#F2F1EC"), ("ink", "#151517"), ("grey", "#6B6B6F"), ("shadow", "#D5D4CF"),
                  ("live light", "#E2371F")],
    marks=dict(
        ready="a thin soft-white ring",
        listening="the thin white ring with a solid red disc inside it",
        writing="two soft-white discs that overlap, the overlap brighter",
        pasted="one solid soft-white disc",
        attention="a soft-white disc with a round bite taken out of its upper right, a crescent"),
    glyphs=dict(ready="a thin ring", listening="a ring with a solid disc inside", writing="two overlapping ring outlines",
                pasted="a solid disc", attention="a crescent"),
    capsule=dict(
        listening="a small solid red disc inside a thin ring, three small grey discs of different sizes as a live level, and '0:07'",
        writing="two small overlapping discs and the word 'Writing…'",
        pasted="a small solid disc and the word 'Pasted'",
        attention="a small crescent and the words 'No microphone'"),
    ready="a round button of clear system Liquid Glass about 84 pt holding a thin soft-white ring",
    stop="the same round glass button holding one solid red disc of light, flat, with no glow",
    ready_mac="a round button of clear system Liquid Glass about 40 pt holding a thin soft-white ring",
    voice=("a photogram: two large soft translucent grey discs, one perforated grid of small holes and two thin "
           "rods, overlapping off-centre in black, white and grey, and among them one solid red disc of light "
           "whose size follows the voice"),
    row=("the words in soft white and the time in small grey figures at the right; rows separated by space and a "
         "very faint hairline #2A2A2D"),
    selected="it sits on a slightly lighter rounded field #1E1E21",
    play="a small soft-white triangle, then a thin dim line whose played part is bright white, with a small white disc handle",
    buttons=("primary = solid soft-white capsule with a black label; secondary = dark grey capsule #26262A with a "
             "white label; quiet = a white word in medium weight alone"),
    toggle=("off = a dark grey capsule track with a grey disc knob at the left; on = a soft-white capsule track "
            "with a black disc knob at the right"),
    segmented="one dark grey capsule holding the words; the selected word sits on a lighter grey capsule",
    field="a dark grey capsule #1E1E21 with grey placeholder text",
    popup="a dark grey capsule holding the value in white and a small pair of up and down chevrons",
    keycap="a small dark grey rounded square containing 'fn' in white",
    wallpaper=("a dark photogram: near-black with a few very large, soft, translucent grey discs and one perforated "
               "grid overlapping, in black, white and grey only"),
    window_note=("Both windows use the system's dark appearance: near-black content #111113 and, where there is a "
                 "sidebar, dark translucent glass. One large, faint grey photogram disc sits behind the content."),
    icon_kept=("near-black, with the triangle solid soft white and its nine bars cut out in black with round ends, "
               "the tallest bar red"),
    icon_new="black, holding one soft-white disc overlapped off-centre by one red disc of light; flat, no glow",
    glyph_kept="a tiny solid black triangle with three round-ended bars cut out of it",
    icon_set="1.5 pt soft-white lines with round ends on the near-black ground",
))

D.append(dict(
    slug="07-werkstatt", name="Werkstatt", case="sentence",
    idea="The metal workshop. One lamp, lit while you speak.",
    ground="ivory #F4F1EA", frame="ebony #1A1A1A",
    system=(
        "After the Bauhaus metal workshop and the 1924 table lamp by Carl Jakob Jucker and Wilhelm Wagenfeld: an "
        "opal glass shade, nickel-plated metal, clear glass. The lamp is the only rendered object in the whole "
        "interface: its milky opal glass dome in a satin nickel ring, seen from directly above, drawn with "
        "restrained realism (soft studio light, satin not chrome, a gentle contact shadow). It is unlit at rest "
        "and lit warm from within while the microphone is live, and while it listens the page dims to dusk "
        "#1B1A18. Everything else is perfectly flat: ivory #F4F1EA ground, ebony #1A1A1A text, grey #6A665E, amber "
        "#E8A33D for the lit state in flat marks. No metal buttons, no engraved lettering, no other objects. "
        "Typeface: a clean, warm grotesque like Avenir Next, regular and medium, sentence case."),
    face="Avenir Next, regular and medium",
    swatches=[("ivory", "#F4F1EA"), ("ebony", "#1A1A1A"), ("grey", "#6A665E"), ("nickel", "#B9BDC1"),
              ("opal", "#FBFAF5"), ("lit", "#E8A33D")],
    swatches_alt=[("dusk", "#1B1A18"), ("ivory", "#F4F1EA"), ("grey", "#A7A298"), ("nickel", "#8E9296"),
                  ("lit", "#F2B552")],
    marks=dict(
        ready="two concentric ebony circle outlines, flat",
        listening="a solid amber disc inside an ebony ring, flat",
        writing="an ebony ring with one short, thicker arc riding on it, flat",
        pasted="one solid ebony disc, flat",
        attention="an ebony ring with a small solid dot sitting on its rim at the upper right, flat"),
    glyphs=dict(ready="two concentric circle outlines", listening="a solid disc inside a ring",
                writing="a ring with one short thick arc on it", pasted="a solid disc",
                attention="a ring with a small dot on its rim"),
    capsule=dict(
        listening="a small amber disc inside an ebony ring, a row of seven small ebony discs of different sizes as a live level, and '0:07'",
        writing="a small ring with a short thick arc on it and the word 'Writing…'",
        pasted="a small solid ebony disc and the word 'Pasted'",
        attention="a small ring with a dot on its rim and the words 'No microphone'"),
    ready=("the lamp, about 84 pt: an unlit milky opal glass dome in a satin nickel ring, seen from directly "
           "above, with a soft contact shadow"),
    stop="the same lamp lit warm from within, its light spilling softly onto the page around it",
    ready_mac="the unlit lamp, about 40 pt: an opal glass dome in a satin nickel ring seen from above",
    listen_page=" On this screen the page is dimmed to dusk #1B1A18 and all text is ivory.",
    voice=("the lamp, large, lit warm from within, seen from directly above; around it a pool of warm light on the "
           "dark page that grows and shrinks with the voice"),
    row=("the words in ebony and the time in small grey figures at the right; rows separated by one thin 1 pt "
         "line #D9D5CC"),
    selected="it sits on a soft, slightly darker ivory rounded field #E9E5DB",
    play="a small solid ebony triangle, then a thin ebony line with a small solid ebony disc as the handle",
    buttons=("primary = flat ebony pill with an ivory label; secondary = flat ivory pill with a 1.5 pt ebony "
             "outline and ebony label; quiet = an ebony word in medium weight alone"),
    toggle=("off = a flat outlined capsule track with a solid ebony disc knob at the left; on = a solid ebony "
            "capsule track with an ivory disc knob at the right"),
    segmented="one flat outlined capsule holding the words; the selected word sits in a solid ebony capsule with ivory text",
    field="a flat outlined capsule with grey placeholder text",
    popup="a flat outlined capsule holding the value in ebony and a small pair of up and down chevrons",
    keycap="a small flat rounded square with a 1.5 pt ebony outline containing 'fn'",
    wallpaper="flat warm grey #CFCBC2",
    window_note="Window content is flat ivory #F4F1EA. The lamp is the only object that is not flat.",
    icon_kept=("ivory, with the triangle solid ebony and its nine bars cut out in ivory with round ends, the "
               "tallest bar amber"),
    icon_new=("a dark ebony tile holding the lit lamp seen from above, drawn in flat layers: a nickel-grey ring, "
              "a warm cream disc inside it, and a wide soft amber disc behind; no highlights"),
    glyph_kept="a tiny solid black triangle with three round-ended bars cut out of it",
    icon_set="1.5 pt ebony lines with round ends and soft corners",
))

D.append(dict(
    slug="08-gewebe", name="Gewebe", case="sentence",
    idea="The weaving workshop. Every dictation is a woven strip.",
    ground="natural linen #EFE9DC", frame="charcoal #24221F",
    system=(
        "After the Bauhaus weaving workshop of Anni Albers and Gunta Stölzl, drawn the way weavers write: as a "
        "weaving draft on squared paper, where a filled square is a raised warp thread. Every dictation is a strip "
        "of draft, a band of small squares four rows high that grows from left to right while the person speaks; "
        "its length is the duration. The same strip is the live level, the mark under each row and the playback "
        "track. Threads: linen #EFE9DC ground, charcoal #24221F, undyed #D8CFBD, yellow ochre #C9962B, grey "
        "#6A655C for secondary text, and rust #B5482A for the live column only. Flat and precise like a textile "
        "diagram on faint squared paper; never a photo of fabric and never printed stripes. Typeface: a sturdy "
        "monoline grotesque, regular and medium, sentence case. Squares and rectangles only; no shadows, no "
        "gradients."),
    face="Söhne, regular and medium",
    swatches=[("linen", "#EFE9DC"), ("charcoal", "#24221F"), ("grey", "#6A655C"), ("undyed", "#D8CFBD"),
              ("ochre", "#C9962B"), ("live", "#B5482A")],
    swatches_alt=[("ground", "#1F1D1A"), ("linen", "#EFE9DC"), ("grey", "#A39C8E"), ("undyed", "#3A362F"),
                  ("ochre", "#D9A63A"), ("live", "#D0603C")],
    marks=dict(
        ready="an empty 4×4 grid of squares drawn with thin charcoal lines, like squared paper",
        listening=("the 4×4 grid with its two left columns filled in a charcoal checker pattern, its third column "
                   "filled rust, and its last column still empty"),
        writing="the 4×4 grid with four charcoal squares stepping in one diagonal from lower left to upper right, a twill",
        pasted="the 4×4 grid filled as a full charcoal checkerboard, a plain weave",
        attention="the 4×4 checkerboard with one whole column left empty, a broken thread"),
    glyphs=dict(ready="an empty 4×4 grid", listening="a 4×4 grid with the left three columns partly filled",
                writing="a 4×4 grid with one filled diagonal", pasted="a 4×4 checkerboard",
                attention="a 4×4 checkerboard with one empty column"),
    capsule=dict(
        listening="a short strip of draft four rows high that is growing to the right, its newest column rust, and '0:07'",
        writing="a small 4×4 grid with a twill diagonal and the word 'Writing…'",
        pasted="a small 4×4 checkerboard and the word 'Pasted'",
        attention="a small 4×4 checkerboard with one empty column and the words 'No microphone'"),
    ready="a boat shuttle: one long flat charcoal shape with pointed ends, about 120×40 pt",
    stop="the same boat shuttle shape in rust",
    ready_mac="a small flat charcoal boat shuttle shape with pointed ends, about 64×22 pt",
    voice=("a strip of weaving draft across the full width of the screen on faint squared paper, eight rows high: "
           "small squares filled charcoal and ochre in a twill-like pattern that has grown from the left to about "
           "two-thirds of the width; the newest column is rust; the last third is still empty squared paper"),
    row=("the words in charcoal across the full width with the time small and grey at the right; under the words a "
         "thin strip of draft four rows high whose length shows how long the dictation was (a different length "
         "and pattern for each); generous space between rows and no divider lines"),
    selected="it sits on a flat undyed field #D8CFBD",
    play=("a small solid charcoal triangle, then the dictation's own strip of draft stretched long as the track: "
          "the played part charcoal, the rest undyed"),
    buttons=("primary = solid charcoal sharp-cornered rectangle with a linen-coloured label; secondary = linen "
             "sharp-cornered rectangle with a 1.5 pt charcoal outline and charcoal label; quiet = a charcoal word "
             "in medium weight alone"),
    toggle=("off = an outlined rectangular track with a solid charcoal square knob at the left; on = a solid "
            "charcoal track with a linen square knob at the right"),
    segmented="adjoining outlined rectangles; the selected one is solid charcoal with linen-coloured text",
    field="an outlined rectangle with grey placeholder text",
    popup="an outlined rectangle holding the value in charcoal and a small pair of up and down chevrons",
    keycap="a small outlined square containing 'fn'",
    wallpaper="flat undyed beige #D8CFBD",
    window_note="Window content is flat linen #EFE9DC.",
    icon_kept=("natural linen, with the triangle solid charcoal and its nine bars cut out in linen with square "
               "ends, the tallest bar rust"),
    icon_new=("a bold 5×5 weaving draft filling the icon: a linen ground, large charcoal squares forming one twill "
              "diagonal from lower left to upper right, and a single rust square"),
    glyph_kept="a tiny solid black triangle with three square-ended bars cut out of it",
    icon_set="1.5 pt charcoal lines with square ends and sharp corners, like stitches on a grid",
))

D.append(dict(
    slug="09-gerat", name="Gerät", case="lower",
    idea="Ulm and Braun. A grille of holes that tells the state.",
    ground="matte off-white #EDEBE4", frame="graphite #2B2B2B",
    system=(
        "After the Ulm School and Braun: Hans Gugelot, Dieter Rams and Dietrich Lubs, the T3 radio's field of "
        "holes and the ET66 calculator's one colour per function. Printed flat, like a Braun front panel: no "
        "neumorphic shadows and no raised panels. Off-white #EDEBE4, graphite #2B2B2B, label grey #6F6D66, "
        "hairline #CFCDC5. The display is the grille: a rectangular field of small round holes whose pattern of "
        "filled holes tells the state, the same in the menu bar (5×5), the capsule and the listening screen. One "
        "colour per function: blood orange #F25C1F only while the microphone is live; leaf green #2E9E5B only as "
        "the tiny pilot dot that means ready. Only the record key has relief: one round key, very slightly raised. "
        "Typeface: a grotesque like Akzidenz-Grotesk, regular and medium, small lowercase labels, tabular figures; "
        "names and units keep their capitals. Strict grid, perfect alignment, calm."),
    face="Akzidenz-Grotesk, regular and medium",
    swatches=[("body", "#EDEBE4"), ("graphite", "#2B2B2B"), ("label", "#6F6D66"), ("hairline", "#CFCDC5"),
              ("live", "#F25C1F"), ("pilot", "#2E9E5B")],
    swatches_alt=[("body", "#1C1C1B"), ("print", "#EDEBE4"), ("label", "#A19F97"), ("hairline", "#353533"),
                  ("live", "#FF6A2B"), ("pilot", "#3FBF74")],
    marks=dict(
        ready="a 5×5 grille of small light-grey holes with only the centre hole filled, in leaf green",
        listening=("the 5×5 grille with holes filled blood orange in columns of 1, 3, 5, 3 and 1, centred on the "
                   "middle row, a level"),
        writing="the 5×5 grille with three holes filled graphite in the middle row",
        pasted="the 5×5 grille with holes filled graphite in the shape of a tick",
        attention="the 5×5 grille with holes filled graphite in the shape of an exclamation mark"),
    glyphs=dict(ready="a single dot", listening="dots in columns of 1, 3, 5, 3 and 1", writing="three dots in a row",
                pasted="a tick made of dots", attention="a column of three dots, then a gap, then one dot below: an exclamation mark made of dots"),
    capsule=dict(
        listening="a small 5×5 grille with orange dots in columns of 1, 3, 5, 3 and 1, and '0:07' in tabular figures",
        writing="a small 5×5 grille with three graphite dots in the middle row and the word 'writing…'",
        pasted="a small 5×5 grille showing a tick in graphite dots and the word 'pasted'",
        attention="a small 5×5 grille showing an exclamation mark in graphite dots and the words 'no microphone'"),
    ready="one round matte graphite key about 84 pt, very slightly raised with a small soft shadow, with no symbol on it",
    stop="the same round key in blood orange",
    ready_mac="one round matte graphite key about 40 pt, very slightly raised",
    discard="a thin graphite diagonal cross (an X) printed inside a thin printed ring about 56 pt, flat",
    time="the running time '0:07' printed in graphite tabular figures, flat, with no ring",
    voice=("the grille: a rectangular field of small round holes, 29 columns by 11 rows, printed flat on the "
           "off-white page; holes are filled blood orange in columns of different heights centred on the middle "
           "row, a live level across the field; the unfilled holes are light grey"),
    row=("the words in graphite and the time in small grey tabular figures at the right, with one fine hairline "
         "under each row"),
    selected="it sits on a flat light-grey field #E2E0D8 with 6 pt corner radius",
    play=("a small solid graphite triangle, then a thin graphite line whose played part is thicker, with a small "
          "solid graphite disc as the handle"),
    buttons=("primary = flat graphite rounded rectangle (6 pt radius) with an off-white lowercase label; "
             "secondary = flat off-white rounded rectangle with a 1 pt graphite outline and graphite lowercase "
             "label; quiet = a graphite lowercase word alone"),
    toggle=("off = a thin outlined capsule track with a solid graphite disc knob at the left; on = a solid "
            "graphite capsule track with an off-white disc knob at the right"),
    segmented=("one thin outlined rounded rectangle divided into segments; the selected segment is solid graphite "
               "with off-white text"),
    field="a thin outlined rounded rectangle with grey lowercase placeholder text",
    popup="a thin outlined rounded rectangle holding the value in graphite and a small pair of up and down chevrons",
    keycap="a small flat key with a 1 pt graphite outline and 4 pt radius, printed 'fn'",
    wallpaper="flat light warm grey #D6D4CC",
    window_note="Window content is flat matte off-white #EDEBE4 with fine grey hairlines.",
    icon_kept=("matte off-white, with the triangle printed solid graphite and its nine bars cut out as round-ended "
               "slots in off-white, the tallest slot blood orange"),
    icon_new=("matte off-white holding a coarse 5×5 grille of large round graphite dots in columns of 1, 3, 5, 3 "
              "and 1, with the single top dot of the middle column blood orange"),
    glyph_kept="a tiny solid black triangle with three round-ended bars cut out of it",
    icon_set=("fine 1.5 pt graphite lines with round ends, built from circles and straight lines like the symbols "
              "printed on a Braun device"),
))

D.append(dict(
    slug="10-bauspiel", name="Bauspiel", case="lower",
    idea="The 1923 building blocks. Speaking builds; silence packs away.",
    ground="warm white #FBFAF6", frame="ink #161616",
    system=(
        "After Alma Siedhoff-Buscher's 1923 Bauhaus building-blocks toy: 22 painted wooden pieces in red, yellow, "
        "blue, green and white that pack into one closed block. Every block means something or it is not there: at "
        "rest the pieces are packed away, and speaking stacks them into a skyline. Warm white #FBFAF6, ink "
        "#161616, grey #6B6962, soft grey #F1EEE6; red #E03A26 only while the microphone is live, blue #2456C8 for "
        "writing, green #2F8F5B for done, yellow #F4C21C for attention. Blocks are flat solid shapes (rectangles, "
        "squares, half-discs, triangles) with a tiny 3 pt corner radius, no outlines, no gradients, no shadows. "
        "Joyful but disciplined: few pieces and a lot of white space. Typeface: a round geometric sans-serif like "
        "Futura: bold lowercase for interface labels; book weight for explanations and for the sentences a person "
        "dictated, which keep their capitals. Names and units keep their capitals."),
    face="Futura, bold and book",
    swatches=[("white", "#FBFAF6"), ("ink", "#161616"), ("grey", "#6B6962"), ("red", "#E03A26"),
              ("blue", "#2456C8"), ("green", "#2F8F5B"), ("yellow", "#F4C21C")],
    swatches_alt=[("ground", "#161616"), ("white", "#FBFAF6"), ("grey", "#A5A29A"), ("red", "#F0503A"),
                  ("blue", "#4C7BEA"), ("green", "#45AE74"), ("yellow", "#F7CD3A")],
    marks=dict(
        ready="one ink half-disc block with its flat side up, like the hull of the toy ship",
        listening="three red rectangular blocks of different heights standing side by side on one baseline (short, tall, medium), a skyline",
        writing="three blue square blocks in a row",
        pasted="one green slab: a wide, flat rectangular block",
        attention="one yellow triangle block pointing up with a thin ink edge"),
    glyphs=dict(ready="a half-disc with its flat side up", listening="three columns of different heights",
                writing="three squares in a row", pasted="one wide flat slab", attention="a triangle pointing up"),
    capsule=dict(
        listening="three small red columns of different heights, a tiny skyline of seven ink blocks as a live level, and '0:07'",
        writing="three small blue squares in a row and the word 'writing…'",
        pasted="one small green slab and the word 'pasted'",
        attention="one small yellow triangle with an ink edge and the words 'no microphone'"),
    ready="one ink half-disc block about 96 pt wide with its flat side up, flat colour",
    stop="three red rectangular blocks of different heights standing side by side on one baseline, about 84 pt wide",
    ready_mac="one ink half-disc block about 44 pt wide with its flat side up",
    voice=("a skyline of solid blocks standing on one baseline across the screen: about eleven columns of "
           "different heights following the voice, in red and ink only, two of them topped with a half-disc or a "
           "triangle, like a tidy toy city"),
    row=("plain text: the words in ink, book weight, and the time small and grey at the right; no blocks beside "
         "them and no dividers, only generous space"),
    selected="it sits on one soft grey block #F1EEE6 with 3 pt radius",
    play="a small solid ink triangle, then one continuous soft-grey bar whose played part is ink",
    buttons=("primary = solid ink block (3 pt radius) with a white bold lowercase label; secondary = soft grey "
             "block #F1EEE6 with an ink bold lowercase label; quiet = a bold lowercase ink word alone"),
    toggle=("off = a soft grey rectangular track with a white square block knob at the left; on = an ink track "
            "with the white square block knob at the right"),
    segmented="blocks side by side with 4 pt gaps; the selected block is ink with white text, the others soft grey",
    field="a soft grey block with grey placeholder text",
    popup="a soft grey block holding the value in ink and a small pair of up and down chevrons",
    keycap="a white block with a thin ink outline and a slightly thicker bottom edge, containing bold 'fn'",
    wallpaper="flat warm grey #DAD6CC",
    window_note="Window content is flat warm white #FBFAF6.",
    icon_kept=("warm white, with the triangle one solid ink block and its nine bars as small flat blocks of "
               "different heights standing in a row inside it, in red, blue and yellow"),
    icon_new=("warm white holding three flat block columns on one baseline: a short red column, a tall blue column "
              "topped by a yellow triangle, and a medium green column"),
    glyph_kept="a tiny solid black triangle with three square-ended bars cut out of it",
    icon_set="simple 2 pt ink line pictograms with slightly rounded ends, friendly and plain, not built from blocks",
))


# The mark the apps carry today, which every icons page redraws once.
MARK_TODAY = ("a solid triangle pointing up, with a row of nine vertical bars of different heights cut out of its "
              "lower half like a voice level meter (short, medium, tall, medium, short, tall, tallest, tall, short)")
ICON_NAMES = ["record", "stop", "done", "attention", "play", "pause", "copy", "delete", "search", "settings",
              "microphone", "screen"]
KEEP_CAPITALS = ["OpenRamble", "Mac", "MB", "iPhone"]


def lower_keep(s):
    """Lowercase a label, but leave names and units as they are written."""
    out = s.lower()
    for k in KEEP_CAPITALS:
        out = re.sub(rf"\b{re.escape(k.lower())}\b", k, out)
    return out


def labeller(d):
    """lab: interface labels. cap: board and section labels. sub: explanations. Dictated words never change."""
    lower = d["case"] == "lower"

    def lab(s):
        return lower_keep(s) if lower else s

    def cap(s):
        return s.upper() if d.get("caps") else lab(s)

    def sub(s):
        return lower_keep(s) if d.get("sub_lower") else s
    return lab, cap, sub


TYPE_RULE = ("Type rule: the sentences a person dictated are always set in the lighter of the system's two weights, "
             "never bold; only labels, titles and buttons use the heavier weight.")
COMMON_TAIL = ("All text crisp and spelled exactly as written. Extremely minimal, with generous empty space. "
               "Add nothing that is not described: no extra icons, panels, avatars, charts, logos or decoration.")


def sheets(d):
    d = {**DEFAULTS, **d}
    lab, cap, sub = labeller(d)
    name = d["name"]
    m, g, c = d["marks"], d["glyphs"], d["capsule"]
    light, dark = d["modes"]
    sw = "; ".join(f"'{lab(n)}' {h}" for n, h in d["swatches"])
    sw_alt = "; ".join(f"'{lab(n)}' {h}" for n, h in d["swatches_alt"])
    takes = "; ".join(f"'{t}' at {tm}" for tm, t in TAKES)
    marks = " ".join(f"'{lab(s)}': {m[s]}." for s in STATES)
    glyphs = "; ".join(f"{s}: {g[s]}" for s in STATES)
    steps = d.get("steps") or dict(done=m["pasted"], now=m["ready"], next=f"the very same shape as the current step's mark ({m['ready']}), only drawn in light grey")
    out = []

    out.append(("1-foundations", f"""Design system board, landscape 3:2: the 'foundations' page for the dictation app OpenRamble (hold a key, speak, release, and your words are typed for you), design direction '{name}'. A flat, front-on graphic page like a world-class brand guideline, on a {d['ground']} background, with generous margins, a clear grid and a lot of empty space. No photography of rooms or desks, no perspective, no mock devices.

Visual language (apply exactly): {d['system']}

The board contains only these five groups, each with a small group label in grey, regular weight, never bold:
1. Title, top-left: '{name}' set very large; under it the small line '{sub(d.get('motto', d['idea']))}'
2. '{cap('Colour')}': two rows of flat swatches, each swatch with its name and hex code beneath. Row '{lab(light)}': {sw}. Row '{lab(dark)}': {sw_alt}.
3. '{cap('Type')}': the small line '{d['face']}'; a large 'Aa'; then three lines, each at its own size: the small label '{cap('Today')}', the interface line '{lab('Hold a key. Speak.')}', and, largest, in the lighter weight, the dictated line '{HERO}'
4. '{cap('The mark')}': one mark in its five states, drawn large in one row, each with a one-word label beneath. {marks}
5. '{cap('Menu bar')}': the same five states in the same order, each as one tiny flat solid black shape about 18 pt high, with no labels; they must be told apart by outline alone. {glyphs}.

{COMMON_TAIL}"""))

    out.append(("2-components", f"""Design system board, landscape 3:2: the 'components' page for the dictation app OpenRamble, design direction '{name}'. A flat, front-on graphic page like a world-class brand guideline, on a {d['ground']} background, with generous margins, a clear grid and a lot of empty space. No perspective, no mock devices.

Visual language (apply exactly): {d['system']}

The board contains only these six groups, each with a small group label in grey, regular weight, never bold:
1. Small title, top-left: '{name}' and under it the line '{cap('Components')}'.
2. '{cap('Buttons')}': three buttons in a row labelled '{lab('Continue')}', '{lab('Copy')}', '{lab('Later')}'. Styles: {d['buttons']}.
3. '{cap('Record')}': the record controls in two states. '{lab('ready')}': {d['ready']}. '{lab('listening')}': three controls in one row: at the left the discard control ({d['discard']}); in the centre, larger, the stop control ({d['stop']}); at the right {d['time']}.
4. '{cap('Controls')}': a toggle shown twice, off and on ({d['toggle']}); a three-way switcher '{lab('All')}', '{lab('Dictations')}', '{lab('Recordings')}' with '{lab('All')}' selected ({d['segmented']}); a search field with the placeholder '{lab('Search what you said')}' ({d['field']}); a pop-up menu showing '{lab('Automatic')}' ({d['popup']}); a key cap ({d['keycap']}).
5. '{cap('Row')}': one dictation row with the words 'Remind me to call the bank at four.' and the time '12:40'. Row style: {d['row']}.
6. '{cap('Capsule')}': the small floating capsule that appears on the Mac while dictating, shown four times in one column. Each is a capsule of {GLASS}, about 260×44 pt, with a one-word caption beside it. '{lab('listening')}' holds {c['listening']}. '{lab('writing')}' holds {c['writing']}. '{lab('pasted')}' holds {c['pasted']}. '{lab('attention')}' holds {c['attention']}.

{COMMON_TAIL}"""))

    if d.get("live", True):
        words = (f" Under it, the words heard so far, set at the size of dictated words: '{LIVE}', with the last "
                 f"two words in grey because they are still being heard.")
    else:
        words = ""
    out.append(("3-iphone", f"""UI design presentation, landscape 3:2: three iPhone screens side by side for the dictation app OpenRamble, in the '{name}' design system. Flat, front-on, no perspective, no hands, no photography. Each screen sits in a minimal iPhone outline (a thin {d['frame']} line, large corner radius, a small Dynamic Island pill at the top, a status bar showing '9:41', a thin home indicator bar at the very bottom). Sheet background: {d['ground']}. Under each phone a small caption in the system typeface: '{lab('home')}', '{lab('listening')}', '{lab('take')}'.

Visual language (apply exactly): {d['system']}

{TYPE_RULE}

Platform rule: the buttons in the top corners of a screen are the iPhone's own toolbar buttons of clear Liquid Glass, neutral and untinted. The design system lives in the content.

Screen 1, {lab('home')}: a small day heading '{cap('Today')}'. Below it a list of four dictations with their times, newest first: {takes}. Row style: {d['row']}. In the top-right corner: {d['more']}. At the bottom centre, above the home indicator, the ready control: {d['ready']}. Nothing else.

Screen 2, {lab('listening')}: the list is gone and the page is cleared for the voice alone.{d['listen_page']} In the upper half: {d['voice']}.{words} At the bottom, three controls in one row: at the left the discard control ({d['discard']}); in the centre, larger, the stop control ({d['stop']}); at the right {d['time']}. Nothing else.

Screen 3, {lab('take')}: one dictation opened. In the top-left corner: {d['back']}. A small date line '{sub('Wednesday 2 December, 12:51')}'. The words set large and comfortable: '{HERO}' Below them the player with the time '0:06': {d['play']}. Then two actions side by side: '{lab('Copy')}' as a secondary button and '{lab('Delete')}' as a quiet button. Button styles: {d['buttons']}. Nothing else.

{COMMON_TAIL} No tab bars, and no app name or logo heading on any screen."""))

    out.append(("4-mac-desktop", f"""UI design presentation, landscape 3:2: a macOS desktop for the dictation app OpenRamble in the '{name}' design system. Flat, front-on screenshot style, no perspective, no laptop hardware. Wallpaper: {d['wallpaper']}.

Visual language (apply exactly, inside the window's content): {d['system']}

{TYPE_RULE}

Platform rule: the operating system's own parts stay standard and neutral. The menu bar is the real macOS menu bar, translucent, set in the system font San Francisco. The window is a standard macOS window: large rounded corners, a soft shadow, the usual red, yellow and green traffic-light buttons at its top-left, and a full-height sidebar of translucent system glass. The floating capsule is {GLASS}. The design system lives in the content: type, colour, the mark, rows and buttons. {d['window_note']}

1. The menu bar along the very top: at the left the Apple logo and 'OpenRamble  File  Edit  View  Window  Help'; at the right the clock 'Wed 2 Dec  12:51' and, just before it, the OpenRamble menu bar glyph in its listening state, tiny, flat and solid black: {g['listening']}.

2. Floating just below the menu bar at the top centre: the dictation capsule while listening, about 280×44 pt, holding {c['listening']}.

3. Centred below it, one large window (about 72% of the canvas width) titled '{lab('Library')}'.
Sidebar (about 32% of the window): a search field with the placeholder '{lab('Search what you said')}' ({d['field']}); a three-way switcher '{lab('All')}', '{lab('Dictations')}', '{lab('Recordings')}' with '{lab('All')}' selected ({d['segmented']}); a small heading '{cap('Today')}'; then four dictations with their times, newest first: {takes}. The first is selected: {d['selected']}. Row style: {d['row']}.
Content pane: a small date line '{sub('Wednesday 2 December 2026, 12:51')}'; the selected dictation set large: '{HERO}'; under it two buttons: '{lab('Copy')}' in the secondary style and '{lab('Keep')}' in the quiet style. At the bottom of the pane a record bar: the small label '{sub('Records you and the other side')}', a secondary button '{lab('Record Screen')}', and the ready control, small ({d['ready_mac']}).
Button styles: {d['buttons']}.

{COMMON_TAIL}"""))

    out.append(("5-mac-windows", f"""UI design presentation, landscape 3:2: two macOS windows side by side on a {d['ground']} background for the dictation app OpenRamble in the '{name}' design system. Flat, front-on, no perspective.

Visual language (apply exactly, inside each window's content): {d['system']}

Platform rule: both are standard macOS windows with large rounded corners, a soft shadow and the usual red, yellow and green traffic-light buttons at the top-left. Neither has a sidebar or a decorative panel: each is one plain surface. {d['window_note']}
Button styles: {d['buttons']}.

Left window, onboarding (about 42% of the canvas width): a large title '{lab('Set up OpenRamble')}' and the subtitle '{sub('One download, two permissions. Speech never leaves this Mac.')}' Then three rows, each with a state mark at its left, a title and one line of explanation:
'{lab('Speech model')}', '{sub('486 MB. Downloaded once, then it works offline.')}' This step is done: its mark is {steps['done']}, and at its right is the small grey word '{lab('Done')}' with no button.
'{lab('Microphone')}', '{sub('Hears your voice while you dictate.')}' This is the current step: its mark is {steps['now']}, and at its right is a secondary button '{lab('Grant')}'.
'{lab('Accessibility')}', '{sub('Types the finished text at your cursor.')}' This step is still to come: its mark is {steps['next']}, its text is grey, and it has no button.
At the bottom: a quiet button '{lab('Back')}' at the left, the small grey text '{lab('Step 2 of 3')}' in the middle, and a primary button '{lab('Continue')}' at the right.

Right window, settings (about 50% of the canvas width): a standard macOS settings window. At its top a toolbar of four panes in a centred row, '{lab('General')}', '{lab('Setup')}', '{lab('Dictionary')}', '{lab('About')}', with '{lab('General')}' selected by a soft rounded highlight; {d['panes']}. Below it six rows, label at the left and control at the right:
'{lab('Dictation key')}': the word '{lab('Hold')}' followed by a key cap ({d['keycap']}).
'{lab('Microphone')}': a pop-up menu showing 'MacBook Pro Microphone' ({d['popup']}).
'{lab('Language')}': a pop-up menu showing '{lab('Automatic')}'.
'{lab('Start at login')}': a toggle, on ({d['toggle']}).
'{lab('Keep history')}': a pop-up menu showing '{lab('30 days')}'.
'{lab('Updates')}': a secondary button '{lab('Check Now')}'.

{COMMON_TAIL}"""))

    if "words" in d:
        interface = d["words"]
    else:
        names = ", ".join(f"'{lab(n)}'" for n in ICON_NAMES)
        interface = (f"twelve icons in a tidy grid of four columns and three rows, all at the same size, each with "
                     f"its one-word label beneath, in this order: {names}. The first four are the system's own "
                     f"marks: record is {m['ready']}; stop is {m['listening']}; done is {m['pasted']}; attention "
                     f"is {m['attention']}. The other eight are line pictograms with familiar shapes (a triangle "
                     f"pointing right; two vertical bars; two overlapping rounded rectangles; a bin; a magnifying "
                     f"glass; a gear; a microphone; a display on a stand), all drawn with one stroke weight: "
                     f"{d['icon_set']}.")
    new_glyphs = "; ".join(f"'{lab(s)}': {g[s]}" for s in STATES)
    out.append(("6-icons", f"""Design system board, landscape 3:2: the 'icons' page for the dictation app OpenRamble, design direction '{name}'. A flat, front-on graphic page like a world-class brand guideline, on a {d['ground']} background, with generous margins, a clear grid and a lot of empty space. No perspective, no mock devices, no phones.

Visual language (apply exactly): {d['system']}

The mark OpenRamble uses today is {MARK_TODAY}.

Layout: the left half holds the title, the two app icons and, under them, the menu bar glyphs. The right half holds the interface group. The board contains only these four groups, each with a small group label in grey, regular weight, never bold:
1. Title, top-left: '{name}'; under it the line '{cap('Icons')}' in small type, much smaller than the title.
2. '{cap('App icon')}': two large app icons side by side, both rounded squares of the same size with the smooth continuous corners of an iPhone app icon, each with a one-word caption beneath, and beside each a tiny copy of the same icon, about one-sixth of its size, to show that it stays clear when small. Flat filled shapes only: no highlights, no glows and no shadows inside the icons. '{lab('kept')}': today's mark redrawn in this system, on {d['icon_kept']}. '{lab('new')}': {d['icon_new']}.
3. '{cap('Menu bar')}': six tiny flat shapes about 18 pt high in one row, each with a one-word caption beneath; all six are solid black and nothing else, with no colour and no grey, even where the large mark has colour. First '{lab('kept')}': {d['glyph_kept']}. Then the new mark in its five states: {new_glyphs}.
4. '{cap('Interface')}': {interface}

{COMMON_TAIL}"""))
    return out


def main():
    briefs = ROOT / "briefs"
    briefs.mkdir(exist_ok=True)
    for d in D:
        parts = [f"# {d['name']}\n"]
        for fname, prompt in sheets(d):
            parts.append(f"=== SHEET {fname}.png ===\n{prompt}\n=== END SHEET ===\n")
        (briefs / f"{d['slug']}.md").write_text("\n".join(parts))
    print(len(D), "briefs written to", briefs)


if __name__ == "__main__":
    main()
