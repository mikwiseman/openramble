#!/usr/bin/env python3
"""Ten Bauhaus design-system directions for OpenRamble.

Writes one brief per direction into ../briefs. Each brief holds five image
prompts (foundations, components, iPhone, Mac desktop, Mac windows) that a
Codex session passes to its image generator unchanged.
"""
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent

TAKES = [
    ("9:32", "Send it to Ana by noon."),
    ("11:05", "The release notes are in the shared folder."),
    ("12:40", "Remind me to call the bank at four."),
    ("12:51", "The deploy passed. Let's ship the menu bar fix on Monday."),
]
HERO = TAKES[-1][1]

D = []

D.append(dict(
    slug="01-primar", name="Primär", case="lower",
    idea="Three shapes, three colours, three states.",
    ground="paper white #FAF8F3", frame="black",
    system=(
        "Bauhaus primary system. Paper white #FAF8F3 ground, ink black #111111 text, and exactly three signal "
        "colours, each bound to one shape and one meaning: red circle #E1251B = listening, blue square #1F3FBF = "
        "writing, yellow triangle #F6C400 = needs attention. No other colours, no gradients, no shadows, no glass. "
        "Typeface: a geometric sans-serif in the spirit of Futura (perfectly round 'o', single-storey 'a'), "
        "interface labels in lowercase, medium weight; dictated words set larger in the same face, regular weight. "
        "Square corners everywhere; the only curves are perfect circles. 1 pt black hairlines divide lists. "
        "Strict grid, wide margins, asymmetric left-aligned layout."),
    swatches=[("paper", "#FAF8F3"), ("ink", "#111111"), ("red", "#E1251B"), ("blue", "#1F3FBF"), ("yellow", "#F6C400")],
    st_ready="a small black circle outline",
    st_listening="a solid red circle",
    st_writing="a solid blue square",
    st_pasted="a solid black circle",
    st_attention="a solid yellow triangle",
    record="a solid red circle about 76 pt wide, perfectly flat, with no icon and no ring",
    voice=("a horizontal row of nine solid red circles, centre-aligned on one line, their diameters swelling toward "
           "the middle like a voice level (tiny, small, medium, large, largest, large, medium, small, tiny)"),
    stop="a solid red square about 64 pt, flat (the circle has become a square)",
    discard="a small black cross drawn with two thin lines",
    row=("the time in small grey figures in a narrow left column, the words in black to its right, "
         "a 1 pt black hairline under each row"),
    more="three tiny black dots in a row", back="a thin black left arrow",
    play=("a small solid black triangle pointing right, followed by a 1.5 pt black line whose played "
          "portion is thicker"),
    actions="plain black lowercase words, each with a 1.5 pt black underline",
    capsule=("a sharp-cornered white rectangle with a 1.5 pt black outline, about 300×52 pt, containing a solid red "
             "circle at left, a row of seven small red level circles of varying size, and the timer '0:07' in black "
             "at right"),
    glyph="a tiny solid black circle",
    icon=("a rounded-square app icon in paper white with a red circle, a blue square and a yellow triangle composed "
          "tightly and asymmetrically"),
    buttons=("primary = solid black sharp-cornered rectangle with white lowercase label; secondary = white "
             "sharp-cornered rectangle with a 1.5 pt black outline and black label; quiet = black lowercase word "
             "with a 1.5 pt underline"),
    toggle="a sharp rectangular outlined track with a solid black square knob at the right (on)",
    segmented="adjoining sharp rectangles with 1.5 pt black outlines; the selected one is solid black with white text",
    slider="a 1.5 pt black line with a solid black circle handle",
    field="grey placeholder text sitting on a single 1.5 pt black bottom rule",
    keycap="a small square with a 1.5 pt black outline containing 'fn'",
    wallpaper="flat warm light grey #E6E3DC",
    window=("The window is flat paper white with a 1.5 pt black outline and sharp corners; sidebar and content are "
            "separated by a 1 pt black vertical line; no shadows."),
    record_mac="a solid red circle about 44 pt",
))

D.append(dict(
    slug="02-dessau", name="Dessau", case="upper",
    idea="The building: white wall, steel frame, glass.",
    ground="light concrete white #F3F3F1", frame="black",
    system=(
        "Inspired by the Bauhaus building in Dessau: white rendered walls, a black steel frame, a glass curtain "
        "wall. Pure white #FFFFFF surfaces; thin black steel lines #141414 (1.5 pt) divide every screen into a grid "
        "of rectangular panes like window mullions; floating controls are panes of pale blue-grey glass #DDE6EA "
        "with soft reflections and nearly square corners (4 pt); one accent only, the red of the building's doors "
        "#D2281E, used only for recording. Typeface: a narrow condensed grotesque sans-serif in UPPERCASE with wide "
        "tracking for titles and labels (architectural lettering), and a neutral grotesque in sentence case for "
        "dictated words and explanations. Everything is rectangular and aligned to the mullion grid; no circles, "
        "no rounded buttons, no gradients."),
    swatches=[("wall", "#FFFFFF"), ("steel", "#141414"), ("glass", "#DDE6EA"), ("concrete", "#BFBFBA"), ("door", "#D2281E")],
    st_ready="an empty square pane with a thin black frame",
    st_listening="the square pane filled solid red",
    st_writing="the square pane split by a vertical black mullion, one half pale glass blue-grey",
    st_pasted="the square pane filled solid black",
    st_attention="the square pane crossed by one thick black diagonal line",
    record=("a solid red square pane about 72 pt with sharp corners, set in a thin black frame at the centre of a "
            "bottom strip that is divided by vertical black mullion lines"),
    voice=("a curtain wall: one wide rectangle divided by thin black mullions into about fourteen tall narrow "
           "panes; each pane is filled from the bottom with solid red to a different height, following the voice, "
           "the rest of each pane pale glass blue-grey"),
    stop="the same framed square pane, now solid black with a smaller red square inside",
    discard="a small framed square pane with a thin black cross",
    row=("each dictation sits in its own rectangular pane bounded by thin black lines: the time in small condensed "
         "uppercase figures at the top-left of the pane, the words below in a neutral grotesque"),
    more="a small framed square with three short horizontal lines", back="a small framed square with a thin left arrow",
    play=("a small framed square pane with a black triangle, followed by a long narrow framed pane as a track, "
          "partly filled black"),
    actions="two adjoining framed panes with condensed uppercase labels",
    capsule=("a pane of pale blue-grey translucent glass with nearly square corners (4 pt) and a thin black steel "
             "frame, about 320×52 pt, with soft reflections; inside: a small solid red square at left, a miniature "
             "curtain-wall level meter of ten narrow panes partly filled red, and '0:07' in condensed figures at right"),
    glyph="a tiny square divided into four panes by thin black lines, one pane solid black",
    icon="a rounded-square app icon: a white wall with a black 3×3 window grid, one pane solid red",
    buttons=("primary = solid black sharp rectangle with white condensed uppercase label; secondary = pale glass "
             "pane with a thin black frame and black uppercase label; quiet = uppercase label with a thin black "
             "underline"),
    toggle=("a rectangular track framed in black and split into two panes like a sliding window; the right pane is "
            "solid black (on)"),
    segmented="adjoining framed panes with uppercase labels; the selected pane is solid black with white text",
    slider="a thin black line with a small solid black rectangular handle",
    field="a framed pane with a grey uppercase placeholder",
    keycap="a small framed square pane containing 'FN'",
    wallpaper="flat light concrete grey #D9D9D5",
    window=("The window is pure white with a thin black frame and nearly square corners; sidebar and content are "
            "separated by a black mullion line, and the sidebar rows are divided into panes by thin black "
            "horizontal lines."),
    record_mac="a solid red square pane about 40 pt in a thin black frame",
))

D.append(dict(
    slug="03-universal", name="universal", case="lower",
    idea="Type is the interface. No icons, one case.",
    ground="warm paper #F2EDE1", frame="black",
    system=(
        "Inspired by Herbert Bayer's 1925 universal alphabet and the Bauhaus 'new typography': type is the whole "
        "interface. A single-case geometric sans-serif built from perfect circles and straight strokes; interface "
        "text has no capital letters anywhere (the person's dictated sentences keep their normal capitals). Type is "
        "set very large and flush-left. No icons at all: every control is a word. Thick solid black horizontal bars "
        "(about 10 pt) structure the page, and one red bar #D92B1C is reserved for recording. Warm paper ground "
        "#F2EDE1, ink black #0E0E0E, grey #8C8A84 for secondary text. No shadows, no gradients, no glass, no "
        "rounded corners. Strong asymmetry: a narrow left margin column for small labels and times, large text to "
        "its right."),
    swatches=[("paper", "#F2EDE1"), ("ink", "#0E0E0E"), ("red", "#D92B1C"), ("grey", "#8C8A84")],
    st_ready="a short thick black bar",
    st_listening="a long thick red bar",
    st_writing="three short thick black bars stacked like lines of text",
    st_pasted="a long thin black rule",
    st_attention="a thick black bar followed by a small black square, like an exclamation mark lying on its side",
    record=("the single word 'speak' set large in black lowercase, sitting directly on a thick red horizontal bar "
            "(about 12 pt tall) that spans the full width of the screen"),
    voice=("a very thick red horizontal bar that starts at the left edge and has grown about two-thirds of the way "
           "across the screen, with the word 'listening' set very large in black lowercase above it"),
    stop="the single word 'done' set large in black lowercase on a thick black bar that spans the full width",
    discard="the small grey lowercase word 'discard'",
    row=("the time in small grey figures in a narrow left margin column; the words set large in black, flush-left, "
         "to its right; a thin 1 pt black rule between dictations"),
    more="the small lowercase word 'more'", back="the small lowercase word 'back'",
    play="the lowercase word 'play' followed by a thick grey bar whose played portion is black",
    actions="lowercase words in black, each sitting on a thick black underline bar",
    capsule=("a solid black sharp-cornered rectangular bar, about 320×48 pt, with the white lowercase word "
             "'listening' at left and '0:07' at right, and directly beneath it a thick red bar that has grown to "
             "two-thirds of its width"),
    glyph="a tiny bold geometric lowercase 'r' sitting on a short thick bar",
    icon="a rounded-square app icon in warm paper with a large black geometric lowercase 'r' sitting on a thick red bar",
    buttons=("primary = white lowercase word on a solid black sharp-cornered bar; secondary = black lowercase word "
             "sitting on a thick black underline bar; quiet = grey lowercase word"),
    toggle=("the two words 'on' and 'off' side by side: 'on' in black with a thick bar under it, 'off' in grey "
            "with no bar"),
    segmented="lowercase words in a row with a thick black bar under the selected one",
    slider="a thick grey bar whose filled portion is black, with no handle",
    field="grey lowercase placeholder text above a thick black underline bar",
    keycap="a small sharp square with a 2 pt black outline containing 'fn'",
    wallpaper="flat warm grey-beige #DDD6C7",
    window=("The window is flat warm paper #F2EDE1 with sharp corners and a 1.5 pt black outline; a thick black "
            "vertical bar separates sidebar and content; there are no icons anywhere."),
    record_mac="the white lowercase word 'record' on a red sharp-cornered bar",
))

D.append(dict(
    slug="04-homage", name="Homage", case="sentence",
    idea="Albers' nested squares. Colour as feeling.",
    ground="warm linen grey #E9E4DA", frame="ink #1C1B19",
    system=(
        "Inspired by Josef Albers' 'Homage to the Square': colour as feeling, nested squares. Warm linen-grey "
        "ground #E9E4DA. Every signal is a set of three or four flat nested squares, each sitting low inside the "
        "previous one (weighted to the bottom like Albers, not centred), in matte colour: ochre #E0A526, orange "
        "#E8662A, cadmium red #C92F23, deep maroon #6E1F1C, and a cool family of pale grey #C9C8C2, grey-blue "
        "#7F92A3 and deep blue #2E4057. Ink #1C1B19 for text. No outlines, no shadows, no gradients, no glass: only "
        "flat fields of colour meeting edge to edge. Typeface: a light, quiet grotesque sans-serif in light weight, "
        "sentence case, generous spacing. Square corners only, no circles."),
    swatches=[("linen", "#E9E4DA"), ("ochre", "#E0A526"), ("orange", "#E8662A"), ("cadmium", "#C92F23"),
              ("maroon", "#6E1F1C"), ("grey-blue", "#7F92A3"), ("deep blue", "#2E4057"), ("ink", "#1C1B19")],
    st_ready="three nested squares in pale greys",
    st_listening="three nested squares: ochre, orange, cadmium red innermost",
    st_writing="three nested squares: pale grey, grey-blue, deep blue innermost",
    st_pasted="nested squares whose innermost square is ink black",
    st_attention="a maroon square with a bright ochre square nested inside",
    record=("three flat nested squares sitting low inside one another: outer ochre about 84 pt, middle orange, "
            "inner cadmium red; no outlines"),
    voice=("one large composition of four flat nested squares filling most of the screen width: maroon outermost, "
           "then cadmium red, then orange, with an ochre centre, each sitting low inside the previous one, the "
           "inner squares swollen as if breathing with the voice"),
    stop="nested squares with a maroon outer square and an ink black inner square",
    discard="a small flat darker-linen square with a thin ink cross",
    row=("a small nested-square mark (about 22 pt, two or three flat squares in warm yellows, oranges or reds, "
         "different for each dictation) at the left, the words in ink beside it, the time small and grey at the "
         "right; no divider lines, only space"),
    more="a small flat darker-linen square with three tiny ink dots",
    back="a small flat darker-linen square with a thin left chevron",
    play=("a small flat maroon square with a linen-coloured triangle, followed by a flat bar track in darker linen "
          "whose played portion is orange"),
    actions="flat darker-linen rectangles #DDD6C8 with ink labels",
    capsule=("a flat sharp-cornered rectangle in light linen #F3EFE7, about 300×56 pt, with no outline and a soft "
             "neutral shadow, containing a small nested-square mark (ochre, orange, red), the word 'Listening' in "
             "ink and '0:07' in grey"),
    glyph="two tiny nested square outlines, the inner one sitting low",
    icon="a rounded-square app icon filled with three nested squares: ochre, orange and cadmium red",
    buttons=("primary = solid maroon sharp rectangle with linen-coloured label; secondary = solid darker-linen "
             "#DDD6C8 rectangle with ink label; quiet = ink text only"),
    toggle="a flat rectangular orange track with a flat square linen-coloured knob at the right (on)",
    segmented="flat adjoining rectangles in darker linen; the selected one is lighter #F3EFE7",
    slider="a flat darker-linen bar with an orange filled portion and a flat square maroon handle",
    field="a flat lighter rectangle #F3EFE7 with grey placeholder",
    keycap="a small flat lighter square nested inside a slightly larger darker square, containing 'fn'",
    wallpaper="flat muted grey-blue #7F92A3",
    window=("The window is flat linen #E9E4DA with sharp corners and no outline; the sidebar is a slightly darker "
            "flat field #DDD6C8; the selected row is a lighter flat field; there are no lines anywhere, only "
            "fields of colour."),
    record_mac="three small nested squares, ochre, orange and red, about 44 pt",
))

D.append(dict(
    slug="05-punkt-linie", name="Punkt · Linie", case="sentence",
    idea="Silence is a point. A voice is a line.",
    ground="pure white #FFFFFF", frame="thin black",
    system=(
        "Inspired by Kandinsky's 'Point and Line to Plane' and Paul Klee's 'a line is a dot that went for a walk'. "
        "The sparsest possible interface: pure white #FFFFFF, black #000000 hairlines (1 pt), and a single red "
        "point #E8291C that exists only while recording. Silence is a point; a voice is a line; text is a plane. "
        "No fills, no boxes, no cards, no shadows, no glass, and no icons other than points and lines. Typeface: a "
        "light, elegant contemporary grotesque sans-serif in light weight (like Helvetica Neue Light), small grey "
        "labels, dictated words in black at a comfortable large size with open leading. Enormous white space."),
    swatches=[("white", "#FFFFFF"), ("black", "#000000"), ("red point", "#E8291C"), ("grey", "#8E8E8E"), ("hairline", "#D9D9D9")],
    st_ready="a solid black point",
    st_listening="a solid red point with a thin wavering line leaving it",
    st_writing="three short thin horizontal lines stacked",
    st_pasted="a short straight thin line ending in a solid black point",
    st_attention="a thin circle outline with a short vertical line inside",
    record="a solid black point about 22 pt inside a thin 1 pt black circle outline about 72 pt",
    voice=("a single continuous thin black line (1.5 pt) that begins at a solid red point at the left and wanders "
           "across the full width of the screen in calm, fluid curves with a few small loops and soft waves, like "
           "Paul Klee taking a line for a walk, its swings following the voice"),
    stop="a solid red point about 22 pt inside a thin black circle outline about 72 pt",
    discard="a small thin cross made of two hairlines",
    row=("a small solid black point at the left margin, then the words in black; the time in small light grey at "
         "the far right; no dividers and no boxes, only generous space between rows"),
    more="three tiny points in a row", back="a thin hairline left arrow",
    play=("a small thin triangle outline, followed by a hairline with a solid black point marking the position"),
    actions="plain black words, each with a hairline underline",
    capsule=("a white pill with a 1 pt black outline, about 280×44 pt, containing a solid red point at left, a "
             "short wandering thin line as a live level, and '0:07' in light grey at right"),
    glyph="a tiny solid point with a short curved line leaving it",
    icon=("a rounded-square white app icon with one solid black point and a single thin black line leaving it in a "
          "calm curve"),
    buttons=("primary = solid black pill with white label; secondary = white pill with a 1 pt black outline and "
             "black label; quiet = black word with a hairline underline"),
    toggle="a short hairline with a solid black point at its right end (on)",
    segmented=("words in a row with generous space between them; the selected word is black with a hairline "
               "under it, the others grey"),
    slider="a hairline with a solid black point as the handle",
    field="grey placeholder text on a single hairline",
    keycap="a small rounded square with a 1 pt outline containing 'fn'",
    wallpaper="flat very light grey #EFEFEF",
    window=("The window is pure white with a hairline grey outline, 12 pt corner radius and a very soft shadow; "
            "sidebar and content are separated by one hairline; no fills and no boxes."),
    record_mac="a solid black point inside a thin circle outline, about 40 pt",
))

D.append(dict(
    slug="06-lichtspiel", name="Lichtspiel", case="sentence",
    idea="Moholy-Nagy's light. Glass, overlap, glow.",
    ground="near-black #0B0B0C", frame="dim grey #3A3A3D",
    system=(
        "Inspired by László Moholy-Nagy's light experiments and photograms: transparency, overlap, light. A dark "
        "interface: near-black ground #0B0B0C, text in soft white #F5F5F2, secondary text dim grey #8A8A8E. The "
        "signature is translucent discs of pure coloured light, red #FF3B2F, blue #2F6BFF and yellow #FFD21F, that "
        "overlap so their intersections mix into new colours (magenta, green, orange, near white), softly luminous "
        "like projected light. Floating controls are true clear glass (Apple Liquid Glass): transparent discs and "
        "capsules that refract what is behind them, with fine bright rims. Typeface: a neutral grotesque sans-serif "
        "in regular weight, sentence case, crisp. Circles and capsules only; no outlined boxes."),
    swatches=[("black", "#0B0B0C"), ("white", "#F5F5F2"), ("red light", "#FF3B2F"), ("blue light", "#2F6BFF"),
              ("yellow light", "#FFD21F"), ("dim", "#8A8A8E")],
    st_ready="a clear glass disc with a fine bright rim",
    st_listening="a translucent red disc of light overlapping a clear glass disc",
    st_writing="translucent blue and yellow discs overlapping, their intersection glowing green-white",
    st_pasted="a solid soft-white disc",
    st_attention="a translucent yellow disc of light",
    record=("a clear glass disc about 76 pt (transparent, fine bright rim, soft refraction) with a translucent red "
            "disc of light inside it, slightly off-centre"),
    voice=("three large translucent discs of coloured light, red, blue and yellow, overlapping in the centre of "
           "the screen like a photogram; where two overlap the colours mix (magenta, green, orange) and where all "
           "three overlap it glows near white; soft luminous edges"),
    stop="a clear glass disc about 76 pt with a small soft-white rounded square inside",
    discard="a small clear glass disc with a thin white cross",
    row=("the words in soft white, the time in small dim grey at the right; rows separated by space and a very "
         "faint hairline #2A2A2D"),
    more="a small clear glass disc with three tiny white dots", back="a small clear glass disc with a thin white chevron",
    play=("a small clear glass disc with a white triangle, followed by a thin dim line whose played portion is "
          "bright white"),
    actions="clear glass capsules with white labels",
    capsule=("a clear Liquid Glass capsule (transparent, refracting the wallpaper behind it, fine bright rim), "
             "about 300×48 pt, containing a small red disc of light, three tiny overlapping coloured discs as a "
             "level, and '0:07' in soft white"),
    glyph="two tiny overlapping circle outlines",
    icon="a rounded-square black app icon with three overlapping translucent discs of red, blue and yellow light",
    buttons=("primary = solid soft-white capsule with black label; secondary = clear glass capsule with white "
             "label; quiet = white text only"),
    toggle="a glass capsule track tinted with blue light and a white disc knob at the right (on)",
    segmented=("one long clear glass capsule containing the words; the selected word sits on a brighter frosted "
               "glass capsule"),
    slider="a thin dim line with a white filled portion and a clear glass disc handle",
    field="a clear glass capsule with dim grey placeholder",
    keycap="a small clear glass rounded square containing 'fn' in white",
    wallpaper=("a dark photogram-like wallpaper: near-black with a few very large, soft, translucent discs of red, "
               "blue and yellow light overlapping"),
    window=("The window is near-black #111113 with 16 pt corner radius and a faint bright hairline edge; the "
            "sidebar is slightly lighter translucent dark glass; one large faint disc of blue light glows softly "
            "behind the content."),
    record_mac="a clear glass disc with a red disc of light inside, about 40 pt",
))

D.append(dict(
    slug="07-werkstatt", name="Werkstatt", case="upper",
    idea="The metal workshop. One object you want to touch.",
    ground="ivory #F4F1EA", frame="ebony #1A1A1A",
    system=(
        "Inspired by the Bauhaus metal workshop: Marianne Brandt's teapots, Wilhelm Wagenfeld's table lamp, Marcel "
        "Breuer's tubular steel. The app is a quiet flat page with a few beautifully made physical objects on it. "
        "Ivory paper ground #F4F1EA, ebony black #1A1A1A text, brushed nickel (soft metallic grey #D9DBDD to "
        "#A9ADB1) and milky opal glass for controls, and a warm lamp glow #FFD9A0 for the listening state. The "
        "objects are rendered with restrained, precise realism (soft studio light, subtle reflections, a gentle "
        "contact shadow) and are built only from hemispheres, cylinders, discs and tubes; everything else is "
        "perfectly flat. Typeface: small, widely tracked UPPERCASE sans-serif labels like engraving on metal, and a "
        "clean grotesque in sentence case for dictated words and explanations."),
    swatches=[("ivory", "#F4F1EA"), ("ebony", "#1A1A1A"), ("nickel", "#B9BDC1"), ("opal", "#FBFAF5"),
              ("lamp glow", "#FFD9A0"), ("signal", "#D5301F")],
    st_ready="an unlit milky opal glass dome in a polished nickel ring, seen from above",
    st_listening="the same dome glowing warm from within",
    st_writing="the dome in cool white with a thin nickel arc partly around it",
    st_pasted="a small ebony disc",
    st_attention="the dome with a small signal-red dot at its centre",
    record=("one physical object seen from directly above: a milky opal glass dome about 72 pt sitting in a "
            "polished nickel ring, rendered with restrained realism (soft studio light, a gentle highlight, a "
            "small contact shadow)"),
    voice=("the opal glass dome, large, glowing warm from within (its #FFD9A0 light spilling softly onto the ivory "
           "page), and beneath it a row of eleven slim polished nickel rods of different heights following the "
           "voice, standing on a thin nickel rail"),
    stop="the glowing opal dome in its nickel ring, shown pressed down",
    discard="a small ebony disc with a thin ivory cross",
    row=("flat and quiet: the words in ebony, the time in small tracked grey figures; rows separated by a very "
         "thin nickel line with rounded ends"),
    more="a small nickel disc with three tiny engraved dots", back="a small nickel disc with an engraved chevron",
    play=("a small ebony disc with an ivory triangle, followed by a slim nickel tube rail with an ebony ball "
          "marking the position"),
    actions="brushed nickel pills with small engraved uppercase labels",
    capsule=("a brushed nickel capsule with fully rounded tube ends, about 300×48 pt, with a small opal dome "
             "glowing warm at its left, seven slim rods as a level, and '0:07' engraved in black"),
    glyph="a tiny circle with a smaller concentric circle inside",
    icon="a rounded-square ivory app icon with the opal glass dome in its nickel ring seen from above",
    buttons=("primary = ebony black pill with ivory tracked-uppercase label; secondary = brushed nickel pill with "
             "engraved black uppercase label; quiet = tracked uppercase label only"),
    toggle="a nickel capsule track with a round opal knob at the right, glowing faintly warm (on)",
    segmented="a brushed nickel plate with the selected segment in ebony with ivory text",
    slider="a slim nickel tube rail with an ebony ball handle",
    field="a flat, slightly inset ivory field with a thin nickel line beneath",
    keycap="a small brushed nickel key with engraved 'FN'",
    wallpaper="flat warm grey #CFCBC2",
    window=("The window is flat ivory #F4F1EA with 14 pt corner radius and a soft shadow; sidebar and content are "
            "separated by a slim nickel line; everything is flat except the few metal and glass objects."),
    record_mac="the opal glass dome in its nickel ring, about 44 pt",
))

D.append(dict(
    slug="08-gewebe", name="Gewebe", case="sentence",
    idea="The weaving workshop. Speech is thread.",
    ground="natural linen #EFE9DC", frame="charcoal #24221F",
    system=(
        "Inspired by the Bauhaus weaving workshop of Anni Albers and Gunta Stölzl. Speech is thread: every "
        "dictation becomes a woven band whose length is its duration and whose stripe pattern comes from the "
        "voice. Natural linen ground #EFE9DC, charcoal #24221F text, yarn colours ochre #C9962B, rust #B5482A, "
        "indigo #2B3A67, undyed #D8CFBD and black. Weaving is drawn as a flat, precise graphic (fine weft stripes "
        "crossing thin warp lines), minimal like a contemporary textile diagram, never a photo of fabric. No "
        "shadows, no gradients, no glass. Typeface: a sturdy monoline grotesque sans-serif in medium weight, "
        "sentence case. Rectangles only; no circles."),
    swatches=[("linen", "#EFE9DC"), ("charcoal", "#24221F"), ("ochre", "#C9962B"), ("rust", "#B5482A"),
              ("indigo", "#2B3A67"), ("undyed", "#D8CFBD")],
    st_ready="a small rectangle of bare thin vertical warp lines",
    st_listening="the warp lines crossed by rust weft stripes",
    st_writing="the warp lines crossed by indigo weft stripes",
    st_pasted="a small finished band of charcoal stripes",
    st_attention="a small band with one bright ochre stripe",
    record=("a solid rust rectangle about 96×44 pt (the shuttle) with sharp corners and a few thin charcoal "
            "vertical warp lines rising a short way above it"),
    voice=("a woven band growing in the middle of the screen: about twenty-four thin vertical charcoal warp lines "
           "across the width, crossed by horizontal weft stripes of different thicknesses in rust, ochre, indigo "
           "and black that build up from the bottom, their thickness following the voice; the top is unfinished, "
           "showing bare warp lines"),
    stop="a solid charcoal rectangle about 96×44 pt with sharp corners",
    discard="a small outlined square with a thin diagonal cross inside, an X shape, never a plus sign",
    row=("at the left a short woven band about 16 pt tall (a different length for each dictation, each a unique "
         "pattern of thin vertical stripes in ochre, rust, indigo and black), the words in charcoal beside it, the "
         "time small and grey; a thin charcoal hairline between rows"),
    more="three short horizontal lines", back="a thin left arrow",
    play=("a small charcoal triangle, followed by the dictation's woven band stretched long as a track, its "
          "unplayed part pale"),
    actions="linen rectangles with thin charcoal outlines and charcoal labels",
    capsule=("a sharp-cornered linen rectangle with a thin charcoal outline, about 300×52 pt, containing a small "
             "band being woven (warp lines with rust and ochre stripes) and '0:07'"),
    glyph="three tiny horizontal lines crossed by two vertical lines",
    icon=("a rounded-square linen app icon with a simple woven pattern: vertical charcoal warp lines crossed by "
          "three horizontal stripes in rust, ochre and indigo"),
    buttons=("primary = solid charcoal sharp rectangle with linen-coloured label; secondary = linen rectangle with "
             "a thin charcoal outline; quiet = charcoal word with a dashed, stitched underline"),
    toggle="a rectangular outlined track with a solid rust rectangular knob at the right (on)",
    segmented="adjoining outlined rectangles; the selected one is solid indigo with linen-coloured text",
    slider="a thin line whose filled portion is a narrow striped band, with a small charcoal rectangular handle",
    field="an outlined rectangle with grey placeholder",
    keycap="a small outlined square containing 'fn'",
    wallpaper="flat undyed beige #D8CFBD",
    window=("The window is flat linen #EFE9DC with sharp corners and a thin charcoal outline; sidebar and content "
            "are separated by one thin charcoal line."),
    record_mac="a solid rust rectangle about 64×32 pt",
))

D.append(dict(
    slug="09-gerat", name="Gerät", case="lower",
    idea="Ulm and Braun. An instrument, not an app.",
    ground="matte off-white #EDEBE4", frame="graphite #2B2B2B",
    system=(
        "Inspired by the Ulm School of Design and Braun, by Dieter Rams and Hans Gugelot, the Bauhaus's direct "
        "heirs: an instrument, not an app. Less, but better. Matte off-white body #EDEBE4, light grey panels "
        "#D6D4CC, graphite #2B2B2B text, one signal-orange control #F25C1F, and a tiny green pilot light #2E9E5B "
        "for ready. The signature is a speaker-grille dot matrix: a precise grid of small round holes whose dots "
        "fill dark to show the voice. Controls look like precisely moulded matte plastic with very soft, shallow "
        "shadows (barely raised), round knobs and buttons, and a small 6 pt radius on panels. Typeface: an "
        "Akzidenz-Grotesk or Helvetica-like sans-serif, small lowercase labels printed in graphite, tabular "
        "figures. Strict grid, perfect alignment, calm."),
    swatches=[("body", "#EDEBE4"), ("panel", "#D6D4CC"), ("graphite", "#2B2B2B"), ("signal", "#F25C1F"),
              ("pilot", "#2E9E5B"), ("label", "#8B8982")],
    st_ready="a tiny green pilot dot",
    st_todo="a small empty grey ring, meaning not done yet (never green)",
    st_listening="an orange dot beside a small dot matrix with some dots filled",
    st_writing="a row of three graphite dots, the middle one larger",
    st_pasted="a single graphite dot",
    st_attention="an orange ring",
    record=("a round matte signal-orange button about 72 pt, very slightly raised with a soft shallow shadow, "
            "with no icon"),
    voice=("a speaker-grille dot matrix: a precise rectangular grid of small round holes (about 28 columns by 11 "
           "rows) on a light grey panel; the holes are filled solid graphite in columns of different heights, "
           "mirrored around the centre row, forming a live voice level across the grid"),
    stop=("the round orange button shown pressed in (flush, with a darker inner shadow) and a small graphite "
          "square printed on it"),
    discard="a small round matte grey button with a thin graphite cross",
    row=("the words in graphite, the time in small grey tabular figures at the right, a fine grey hairline under "
         "each row"),
    more="three tiny graphite dots", back="a thin graphite chevron",
    play=("a small round matte grey button with a graphite triangle, followed by a thin groove with a graphite "
          "filled portion and a small round knob"),
    actions="matte light-grey rounded rectangles (6 pt radius) with lowercase graphite labels",
    capsule=("a small matte off-white panel with 10 pt corner radius and a soft shallow shadow, about 300×52 pt, "
             "containing a tiny orange dot, a miniature dot-matrix level (five rows of small dots, some filled "
             "graphite), and '0:07' in tabular figures"),
    glyph="a tiny 3×3 grid of dots",
    icon=("a rounded-square matte off-white app icon with a circular dot-matrix speaker grille and one orange dot "
          "at the lower right"),
    buttons=("primary = matte graphite rounded rectangle (6 pt radius) with off-white lowercase label; secondary = "
             "matte light-grey rounded rectangle with graphite lowercase label; quiet = lowercase graphite label "
             "only"),
    toggle=("a small matte slide switch: a recessed grey track with a round off-white knob at the right and a "
            "tiny green dot showing (on)"),
    segmented="a recessed light-grey track with the selected segment as a slightly raised off-white piece",
    slider="a thin recessed groove with a round matte knob bearing a tiny orange index dot",
    field="a slightly recessed light panel with grey lowercase placeholder",
    keycap="a small matte off-white key, slightly raised, printed 'fn'",
    wallpaper="flat light warm grey #D6D4CC",
    window=("The window is matte off-white #EDEBE4 with 10 pt corner radius and a soft shallow shadow, like the "
            "face of a precisely moulded device; the sidebar is a light-grey panel #E2E0D8; fine grey hairlines; "
            "labels are small and lowercase."),
    record_mac="a round matte orange button about 40 pt",
))

D.append(dict(
    slug="10-bauspiel", name="Bauspiel", case="lower",
    idea="The 1923 building blocks. Play, in few pieces.",
    ground="warm white #FBFAF6", frame="ink #161616",
    system=(
        "Inspired by Alma Siedhoff-Buscher's 1923 Bauhaus building-blocks toy: the interface is a small set of "
        "solid lacquered blocks. Warm white ground #FBFAF6, ink #161616, and block colours red #E03A26, blue "
        "#2456C8, yellow #F4C21C and green #2F8F5B, plus soft grey #F1EEE6 and black blocks. Blocks are flat solid "
        "shapes (rectangles, squares, half-circles, quarter-circles, triangles) with a tiny 3 pt corner radius, "
        "fitting together edge to edge with 4 pt gaps like a tidy toy set. Joyful but disciplined: few pieces and "
        "a lot of white space. No gradients, no glass, no outlines. Typeface: a friendly bold geometric sans-serif "
        "(round, like Futura Bold) for lowercase interface labels only. The sentences a person dictated are never "
        "bold: they are set in the thin book weight of the same face (like Futura Book), in sentence case with "
        "capitals, clearly lighter than every label."),
    swatches=[("white", "#FBFAF6"), ("ink", "#161616"), ("red", "#E03A26"), ("blue", "#2456C8"),
              ("yellow", "#F4C21C"), ("green", "#2F8F5B"), ("soft", "#F1EEE6")],
    st_ready="a black half-circle block",
    st_listening="a red circle block",
    st_writing="a blue square block",
    st_pasted="a green square block",
    st_attention="a yellow triangle block",
    record="a solid red circular block about 76 pt, flat lacquer colour",
    voice=("a little skyline built of solid blocks standing on one baseline across the screen: about nine columns "
           "of different heights following the voice, each column made of stacked rectangles and squares in red, "
           "blue, yellow and black, a few topped with a half-circle or a triangle, like a tidy toy city"),
    stop="a solid red square block about 68 pt",
    discard="a small soft-grey square block with a thin ink cross",
    row=("each dictation is its own soft block (a #F1EEE6 rectangle with 3 pt radius) holding the words in ink "
         "and the time small and grey; at its left a small solid block of a different shape and colour for each "
         "(red half-circle, blue square, yellow triangle, black quarter-circle); 4 pt gaps between blocks"),
    more="three tiny square blocks", back="a small soft block with a bold left chevron",
    play=("a blue square block with a white triangle, followed by a row of small rectangular blocks as progress, "
          "the played ones blue and the rest soft grey"),
    actions="soft blocks #F1EEE6 with bold lowercase ink labels",
    capsule=("a solid black rectangular block with 3 pt corner radius, about 300×52 pt, containing a red circle "
             "block, a tiny skyline of coloured blocks as a level, and '0:07' in white"),
    glyph="a tiny half-circle sitting on a rectangle",
    icon=("a rounded-square warm-white app icon with three blocks stacked like a toy: a red half-circle on a blue "
          "square, beside a yellow triangle"),
    buttons=("primary = solid black block (3 pt radius) with white bold lowercase label; secondary = soft block "
             "#F1EEE6 with ink bold lowercase label; quiet = bold lowercase ink label only"),
    toggle="a rectangular soft-block track with a square green block knob at the right (on)",
    segmented=("blocks side by side with 4 pt gaps; the selected block is black with white text, the others soft "
               "grey"),
    slider="a row of ten small rectangular blocks, the first six blue and the rest soft grey",
    field="a soft block with grey placeholder",
    keycap="a chunky white block with a thin ink outline and a slightly thicker bottom edge, containing bold 'fn'",
    wallpaper="flat yellow #F4C21C",
    window=("The window is warm white #FBFAF6 with 6 pt corner radius and a very subtle shadow; the sidebar is "
            "separated only by space; rows are soft blocks; the selected row is a black block with white text."),
    record_mac="a red circular block about 44 pt",
))


# The icons page. Every direction answers the same question twice: keep the mark
# the apps carry today (a triangle holding a voice level), or draw a new one.
MARK_TODAY = ("a solid triangle pointing up, with a row of nine vertical bars of different heights cut out of its "
              "lower half like a voice level meter (short, medium, tall, medium, short, tall, tallest, tall, short)")
ICON_NAMES = ["record", "stop", "play", "copy", "share", "delete", "search", "settings", "microphone", "screen",
              "done", "attention"]
ICONS = {
    "01-primar": dict(
        kept=("paper white, with the triangle solid ink black and its nine bars cut out in paper white with square "
              "ends; nothing else"),
        new=("a rounded-square app icon in paper white holding three flat shapes that sit close together: a red "
             "circle at the upper left, a blue square at the upper right, and a yellow triangle pointing up, "
             "centred below them"),
        glyph_kept="a tiny solid black triangle with three square-ended bars cut out of it",
        set=("flat pictograms built only from circles, squares, triangles and straight 1.5 pt black lines with "
             "square ends and sharp corners. Record is a solid red circle; stop is a solid red square; play is a "
             "solid black triangle pointing right; attention is a solid yellow triangle; done is a solid black "
             "circle. The other seven are black line drawings"),
    ),
    "02-dessau": dict(
        kept=("a white wall, with the triangle solid steel black like a gable and its nine bars cut out as tall "
              "narrow window panes of pale blue-grey glass, one pane solid red"),
        new=("a rounded-square app icon: a white wall with a black 3×3 window grid, the centre pane solid red and "
             "the other eight panes white"),
        glyph_new="a tiny square divided into four panes by thin black lines, the upper-left pane solid black",
        glyph_kept="a tiny solid black triangle with three narrow vertical slits cut out of it",
        set=("each icon sits inside its own small square pane with a thin black steel frame, and is drawn with "
             "thin straight black lines and rectangles only, no curves. Record is the pane filled solid red; stop "
             "is the pane filled solid black with a small red square inside; attention is the pane crossed by one "
             "thick black diagonal"),
    ),
    "03-universal": dict(
        kept=("warm paper, with the triangle solid ink black, its nine bars cut out in warm paper with square "
              "ends, sitting on a thick red bar that spans the icon"),
        glyph_kept="a tiny solid black triangle sitting on a short thick bar",
        words=("This system has no interface icons: every control is a word. Show the twelve controls as large "
               "lowercase words, each sitting on a thick black underline bar, in a tidy grid of three columns and "
               "four rows, in this order: 'speak', 'done', 'play', 'copy', 'share', 'discard', 'search', "
               "'settings', 'microphone', 'screen', 'pasted', 'attention'. Only the bar under 'speak' is red."),
    ),
    "04-homage": dict(
        kept=("a flat ochre field, with the triangle flat maroon, sitting low in the field, and its nine bars cut "
              "out in orange with square ends; no outlines"),
        glyph_kept="a tiny solid black triangle with three square-ended bars cut out of it",
        set=("each icon is a small flat darker-linen square #DDD6C8 with no outline, holding one simple flat ink "
             "shape or thin ink line drawing that sits low inside it; square corners only, no circles. Record is "
             "three nested squares in ochre, orange and cadmium red; stop is a maroon square with an ink black "
             "square nested inside; attention is a maroon square with a bright ochre square nested inside"),
    ),
    "05-punkt-linie": dict(
        kept=("pure white, with the triangle drawn as one black outline of even medium weight and its nine bars as "
              "nine black vertical lines of the same weight standing on its base; no fills"),
        new=("a rounded-square pure white app icon: one solid black point at the lower left and a single black "
             "line of even medium weight that leaves it and crosses the icon in one calm rising curve with a "
             "single loop; bold enough to stay clear when the icon is tiny"),
        glyph_kept="a tiny triangle outline with three short vertical lines inside",
        set=("drawn only with 1.25 pt black hairlines with round ends and small solid black points, open and airy, "
             "with no fills and no boxes. Record is a solid black point inside a thin circle outline; stop is a "
             "solid red point inside a thin circle outline; attention is a thin circle outline with a short "
             "vertical line inside"),
    ),
    "06-lichtspiel": dict(
        kept=("near-black, with the triangle as a pane of clear glass with a fine bright rim and its nine bars as "
              "rounded bars of glowing light inside it, in red, blue and yellow"),
        glyph_kept="a tiny triangle outline with three short rounded vertical bars inside",
        set=("thin soft-white line drawings (1.5 pt, round ends), each centred on its own small clear glass disc "
             "with a fine bright rim. Record is a translucent red disc of light inside the glass disc; stop is a "
             "small soft-white rounded square inside the glass disc; attention is a translucent yellow disc of "
             "light"),
    ),
    "07-werkstatt": dict(
        kept=("ivory, with the triangle as a matte ebony plate seen from directly above and its nine bars as slim "
              "polished nickel rods with rounded ends inlaid in it, with soft studio light and a gentle contact "
              "shadow"),
        glyph_kept="a tiny solid black triangle with three rounded bars cut out of it",
        set=("each icon is engraved as a fine black line drawing (1.25 pt, round ends) on its own small round "
             "brushed nickel disc with a gentle contact shadow. Record is the unlit opal glass dome in its nickel "
             "ring; stop is the same dome glowing warm; attention is the dome with a small signal-red dot at its "
             "centre"),
    ),
    "08-gewebe": dict(
        kept=("natural linen, with the triangle solid charcoal and its nine bars as vertical woven stripes with "
              "square ends in rust, ochre and indigo"),
        glyph_kept="a tiny solid black triangle with three square-ended bars cut out of it",
        set=("drawn with thin straight charcoal lines (1.5 pt, square ends) and small solid rectangles only, like "
             "stitches on a grid, with no curves and no circles. Record is a solid rust rectangle; stop is a solid "
             "charcoal rectangle; attention is a small band with one bright ochre stripe"),
    ),
    "09-gerat": dict(
        kept=("matte off-white, with the triangle printed solid graphite and its nine bars as rounded slots in the "
              "off-white body colour, the tallest slot signal orange"),
        glyph_kept="a tiny solid black triangle with three rounded bars cut out of it",
        set=("fine graphite line pictograms (1.5 pt, round ends) built from circles and straight lines, like the "
             "symbols printed on a Braun device, each on its own small round matte light-grey button that is very "
             "slightly raised. Record is a round matte signal-orange button with no symbol; stop is the orange "
             "button with a small graphite square printed on it; attention is an orange ring"),
    ),
    "10-bauspiel": dict(
        kept=("warm white, with the triangle as one solid black block and its nine bars as small lacquered blocks "
              "of different heights standing in a row inside it, in red, blue and yellow"),
        glyph_kept="a tiny solid black triangle with three square-ended bars cut out of it",
        set=("each icon is built from two or three small solid lacquered blocks (rectangles, squares, "
             "half-circles, quarter-circles, triangles) in ink black, fitting edge to edge with small gaps, with "
             "no lines and no outlines. Record is a red circle block; stop is a red square block; done is a green "
             "square block; attention is a yellow triangle block"),
    ),
}


def labeller(case):
    """Interface labels follow the direction's case; dictated words never change."""
    def lab(s):
        return s.lower() if case == "lower" else s.upper() if case == "upper" else s

    def sub(s):
        return s.lower() if case == "lower" else s
    return lab, sub


COMMON_TAIL = ("All text crisp and spelled exactly as written. Extremely minimal, with generous empty space. "
               "Add nothing that is not described: no extra icons, panels, avatars, charts, logos or decoration.")


def sheets(d):
    lab, sub = labeller(d["case"])
    name = d["name"]
    swatches = "; ".join(f"'{lab(n)}' {h}" for n, h in d["swatches"])
    takes = "; ".join(f"'{t}' at {tm}" for tm, t in TAKES)
    out = []

    out.append(("1-foundations", f"""Design system board, landscape 3:2: the 'foundations' page for the dictation app OpenRamble (hold a key, speak, release, and your words are typed for you), design direction '{name}'. A flat, front-on graphic page like a world-class brand guideline, on a {d['ground']} background, with generous margins, a clear grid and a lot of empty space. No photography of rooms or desks, no perspective, no mock devices.

Visual language (apply exactly): {d['system']}

The board contains only these five groups, each with a tiny group label in the system typeface:
1. Title, top-left: '{name}' set very large; under it the small line '{lab('OpenRamble design system')}'.
2. '{lab('Colour')}': a row of flat swatches, each with its name and hex code beneath: {swatches}.
3. '{lab('Type')}': a large 'Aa', the display line '{sub('Hold a key. Speak.')}', and the line '{HERO}' at the size used for dictated words.
4. '{lab('States')}': five marks in one row, each with a one-word label beneath. '{lab('ready')}': {d['st_ready']}. '{lab('listening')}': {d['st_listening']}. '{lab('writing')}': {d['st_writing']}. '{lab('pasted')}': {d['st_pasted']}. '{lab('attention')}': {d['st_attention']}.
5. '{lab('Icon')}': the app icon shown large ({d['icon']}), and beside it the tiny menu bar glyph ({d['glyph']}).

{COMMON_TAIL}"""))

    out.append(("2-components", f"""Design system board, landscape 3:2: the 'components' page for the dictation app OpenRamble, design direction '{name}'. A flat, front-on graphic page like a world-class brand guideline, on a {d['ground']} background, with generous margins, a clear grid and a lot of empty space. No perspective, no mock devices.

Visual language (apply exactly): {d['system']}

The board contains only these six groups, each with a tiny group label in the system typeface:
1. Small title, top-left: '{name}' and the line '{lab('Components')}'.
2. '{lab('Buttons')}': three buttons in a row labelled '{lab('Continue')}', '{lab('Copy')}', '{lab('Later')}'. Styles: {d['buttons']}.
3. '{lab('Record')}': the record control in two states side by side, labelled '{lab('ready')}' and '{lab('listening')}'. Ready: {d['record']}. Listening: {d['stop']}.
4. '{lab('Controls')}': a toggle ({d['toggle']}); a three-way switcher with '{lab('All')}', '{lab('Dictations')}', '{lab('Recordings')}' ({d['segmented']}); a slider ({d['slider']}); a text field with the placeholder '{lab('Search what you said')}' ({d['field']}); a key cap ({d['keycap']}).
5. '{lab('Row')}': one dictation row with the words 'Remind me to call the bank at four.' and the time '12:40'. Row style: {d['row']}.
6. '{lab('Capsule')}': the floating dictation capsule used on the Mac: {d['capsule']}.

{COMMON_TAIL}"""))

    out.append(("3-iphone", f"""UI design presentation, landscape 3:2: three iPhone screens side by side for the dictation app OpenRamble, in the '{name}' design system. Flat, front-on, no perspective, no hands, no photography. Each screen sits in a minimal iPhone outline (a {d['frame']} line, large corner radius, a small Dynamic Island pill at the top, a status bar showing '9:41'). Sheet background: {d['ground']}. Under each phone a small caption in the system typeface: '{lab('home')}', '{lab('listening')}', '{lab('take')}'.

Visual language (apply exactly): {d['system']}

Screen 1, {lab('home')}: a small day heading '{lab('Today')}'. Below it a list of four dictations with their times, in this order: {takes}. Row style: {d['row']}. In the top-right corner a small 'more' control: {d['more']}. At the bottom centre the record control: {d['record']}. Nothing else.

Screen 2, {lab('listening')}: the list is gone and the page is cleared for the voice alone. In the centre: {d['voice']}. The timer '0:07'. At the bottom centre the stop control: {d['stop']}. To its left a small discard control: {d['discard']}. Nothing else.

Screen 3, {lab('take')}: one dictation opened. A small date line '{sub('Wednesday 2 December, 12:51')}'. The words set large and comfortable: '{HERO}' Below them a play control with the time '0:06': {d['play']}. Two actions, '{lab('Copy')}' and '{lab('Share')}': {d['actions']}. In the top-left corner a small back control: {d['back']}. Nothing else.

{COMMON_TAIL} No tab bars, and no app name or logo heading on any screen."""))

    out.append(("4-mac-desktop", f"""UI design presentation, landscape 3:2: a macOS desktop for the dictation app OpenRamble in the '{name}' design system. Flat, front-on screenshot style, no perspective, no laptop hardware. Wallpaper: {d['wallpaper']}. A slim menu bar runs along the very top: at left the Apple logo and 'OpenRamble  File  Edit  View  Window  Help'; at right the clock 'Wed 2 Dec  12:51' and, just before it, the OpenRamble menu bar glyph ({d['glyph']}).

Visual language (apply exactly): {d['system']}

1. Floating near the top centre of the screen, just below the menu bar: the dictation capsule in its listening state. {d['capsule']}.

2. Centred below it, one large app window (about 72% of the canvas width) with three small traffic-light dots at its top-left and the title '{lab('Library')}'. {d['window']}
Left sidebar (about 32% of the window): a search field with the placeholder '{lab('Search what you said')}' ({d['field']}); a three-way switcher '{lab('All')}', '{lab('Dictations')}', '{lab('Recordings')}' with '{lab('All')}' selected ({d['segmented']}); a small heading '{lab('Today')}'; then four dictations with times, newest first: 'The deploy passed. Let's ship the menu bar fix on Monday.' 12:51; 'Remind me to call the bank at four.' 12:40; 'The release notes are in the shared folder.' 11:05; 'Send it to Ana by noon.' 9:32. The first is selected. Row style: {d['row']}.
Right pane: a small date line '{sub('Wednesday 2 December 2026, 12:51')}'; the selected dictation set large: '{HERO}'; under it two buttons: '{lab('Copy')}' in the secondary style and '{lab('Keep')}' in the quiet style, which never has a filled background. At the bottom of the right pane a record bar: the small label '{sub('Records you and the other side')}', a secondary button '{lab('Record Screen')}', and the record control ({d['record_mac']}).
Button styles: {d['buttons']}.

{COMMON_TAIL}"""))

    out.append(("5-mac-windows", f"""UI design presentation, landscape 3:2: two macOS windows side by side on a {d['ground']} background for the dictation app OpenRamble in the '{name}' design system. Flat, front-on, no perspective. Each window has three small traffic-light dots at its top-left.

Visual language (apply exactly): {d['system']}
Window style: {d['window']} These two windows have no sidebar and no decorative panel: each is one plain surface.
Button styles: {d['buttons']}.

Left window, onboarding (about 42% of the canvas width): a large title '{lab('Set up OpenRamble')}' and the subtitle '{sub('One download, two permissions. Speech never leaves this Mac.')}' Then three rows, each with a state mark at the left ({d.get('st_todo', d['st_ready'])}), a title, one line of explanation, and a secondary button at the right:
'{lab('Speech model')}', '{sub('Downloaded once. After that it works offline.')}', button '{lab('Download 486 MB')}'.
'{lab('Microphone')}', '{sub('Hears your voice while you dictate.')}', button '{lab('Grant')}'.
'{lab('Accessibility')}', '{sub('Types the finished text at your cursor.')}', button '{lab('Grant')}'.
At the bottom: a quiet button '{lab('Back')}' at left, three small page indicators in the middle with the second one active, and a primary button '{lab('Continue')}' at right.

Right window, settings (about 50% of the canvas width): at the top a four-way switcher '{lab('General')}', '{lab('Setup')}', '{lab('Dictionary')}', '{lab('About')}' with '{lab('General')}' selected ({d['segmented']}). Below it six rows, label at left and value at right:
'{lab('Dictation key')}': the word '{lab('Hold')}' followed by a key cap ({d['keycap']}).
'{lab('Microphone')}': 'MacBook Pro Microphone'.
'{lab('Language')}': '{lab('Automatic')}'.
'{lab('Start at login')}': a toggle ({d['toggle']}).
'{lab('Keep history')}': a slider with the value '{sub('30 days')}' ({d['slider']}).
'{lab('Updates')}': a secondary button '{lab('Check Now')}'.

{COMMON_TAIL}"""))

    ic = ICONS[d["slug"]]
    if "words" in ic:
        interface = ic["words"]
    else:
        names = ", ".join(f"'{lab(n)}'" for n in ICON_NAMES)
        interface = (f"twelve interface icons in a tidy grid of four columns and three rows, all drawn at the same "
                     f"size and weight, each with its one-word label beneath, in this order: {names}. Icon style: "
                     f"{ic['set']}.")
    out.append(("6-icons", f"""Design system board, landscape 3:2: the 'icons' page for the dictation app OpenRamble, design direction '{name}'. A flat, front-on graphic page like a world-class brand guideline, on a {d['ground']} background, with generous margins, a clear grid and a lot of empty space. No perspective, no mock devices, no phones.

Visual language (apply exactly): {d['system']}

The mark OpenRamble uses today is {MARK_TODAY}.

Layout: the left half holds the title, the two app icons and, under them, the menu bar glyphs. The right half holds the interface group. The board contains only these four groups, each with a tiny group label in the system typeface:
1. Title, top-left: '{name}'; under it the line '{lab('Icons')}' in small type, much smaller than the title.
2. '{lab('App icon')}': two large app icons side by side, both rounded squares of the same size with the smooth continuous corners of an iPhone app icon, each with a one-word caption beneath. '{lab('kept')}': today's mark redrawn in this system, on {ic['kept']}. '{lab('new')}': {ic.get('new', d['icon'])}. Both must stay clear when the icon is tiny.
3. '{lab('Menu bar')}': the two menu bar glyphs, each a single flat solid black shape about 18 pt high, with a one-word caption beneath. '{lab('kept')}': {ic['glyph_kept']}. '{lab('new')}': {ic.get('glyph_new', d['glyph'])}.
4. '{lab('Interface')}': {interface}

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
