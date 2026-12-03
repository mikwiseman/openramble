#!/usr/bin/env python3
"""Bauspiel, the chosen system: the 1923 building blocks crossed with Primär's
bound shapes and colours, drawn over every real screen of every platform.

Writes ../briefs/bauspiel.md. Each sheet is one image prompt that a Codex
session passes to its image generator unchanged (see run.sh).

The one idea: the signs are the ones everybody already knows (record, stop,
play, the three dots, the tick, the warning triangle), made into blocks, and
each colour has one meaning.
"""
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent

HERO = "The deploy passed. Let's ship the menu bar fix on Monday."
LIVE = "The deploy passed. Let's ship the menu bar"

SYSTEM = (
    "Bauspiel: a design system after Alma Siedhoff-Buscher's 1923 Bauhaus building-blocks toy, crossed with the "
    "Bauhaus primary shapes. Everything is made from a small kit of flat solid blocks (circle, square, triangle, "
    "half-disc, slab, column) with a tiny 3 pt corner radius, no outlines, no gradients and no shadows, standing on "
    "a strict grid. The signs are the ones everybody already knows, made into blocks, and each colour has one "
    "meaning. Red #E03A26 is the person's voice: a red circle means record, a red square means stop, and while the "
    "person speaks, red blocks stack into a little skyline that follows the voice. Blue #2456C8 means the app is "
    "working: three blue dots in a row mean writing, and blue blocks fill a progress bar. Green #2F8F5B means done: "
    "a green square block with a white tick. Yellow #F4C21C means the app needs the person: a yellow triangle with a "
    "thin ink edge and an ink exclamation mark. Everything else is ink #161616 on warm white #FBFAF6, with grey "
    "#6B6962 for secondary text and soft grey #F1EEE6 for quiet blocks. Only the record block has depth: a slightly "
    "darker red rim along its lower edge, like a toy block that can be pushed. Typeface: a round geometric "
    "sans-serif like Futura: bold lowercase for interface labels and titles; regular weight for explanations and "
    "for the sentences a person dictated, which keep their normal capitals and are never bold. Names and units keep "
    "their capitals. Joyful but disciplined: few pieces and a lot of white space.")

RECORD = ("the record block: a solid red circle about 84 pt with a slightly darker red rim along its lower edge, "
          "like a toy block that can be pushed, with nothing printed on it")
STOP = "the stop block: a solid red square about 72 pt with the same slightly darker red rim along its lower edge"
SKYLINE = ("a skyline of solid red blocks standing on one baseline: columns of different heights following the "
           "voice, each column built from stacked red rectangles with small gaps, two of them topped with a red "
           "half-disc or a red triangle, like a tidy toy city")
MARK = ("three block columns standing on one baseline: a short red column, a tall blue column with a yellow "
        "triangle as its roof, and a medium green column")
MARK_INK = ("three solid black columns on one baseline, short, tall and medium, the tall one with a small triangle "
            "as its roof")
BUTTONS = ("primary = solid ink block (3 pt radius) with a white bold lowercase label; secondary = soft grey block "
           "#F1EEE6 with an ink bold lowercase label; quiet = a bold lowercase ink word alone")
TOGGLE = ("off = a soft grey rectangular track with a white square block knob at the left; on = an ink track with "
          "the white square block knob at the right")
SEGMENTED = "blocks side by side with 4 pt gaps; the selected block is ink with white text, the others soft grey"
FIELD = "a soft grey block with grey placeholder text"
POPUP = "a soft grey block holding the value in ink and a small pair of up and down chevrons"
KEYCAP = "a white block with a thin ink outline and a slightly thicker bottom edge, containing bold 'fn'"
ROW = ("plain text: the words in ink, regular weight, and the time small and grey at the right; no blocks beside "
       "them and no dividers, only generous space")
PLAYER = ("a small solid ink triangle pointing right, then the take's own skyline as the track: a long row of small "
          "block columns of different heights, the played part ink and the rest soft grey")
GLASS = ("the operating system's neutral Liquid Glass (clear, faintly frosted, softly refracting what is behind it, "
         "a fine bright rim, a soft shadow, no tint, no outline)")
CAPS = dict(
    listening="a tiny skyline of seven red block columns of different heights and the time '0:07'",
    writing="three small blue dots in a row and the word 'writing…'",
    pasted="a small green square block with a white tick and the word 'pasted'",
    attention="a small yellow triangle with an ink edge and an ink exclamation mark, and the words 'no microphone'")

BOARD = ("A flat, front-on graphic page like a world-class brand guideline, on a warm white #FBFAF6 background, with "
         "generous margins, a clear grid and a lot of empty space. No photography, no perspective, no mock devices.")
LABELS = "each with a small group label in grey lowercase, regular weight, never bold"
TAIL = ("All text crisp and spelled exactly as written. Extremely minimal, with generous empty space. Add nothing "
        "that is not described: no extra icons, panels, avatars, charts, logos or decoration.")
TYPE_RULE = ("Type rule: interface labels are bold lowercase; the sentences a person dictated are regular weight "
             "with their normal capitals, never bold.")

S = []  # (name, section, caption, prompt)


def sheet(name, section, caption, body):
    S.append((name, section, caption, body.strip() + "\n\n" + TAIL))


sheet("01-foundations", "The system", "Signs, colour, type", f"""
Design system board, landscape 3:2: the 'foundations' page for the dictation app OpenRamble (hold a key, speak, release, and your words are typed for you), design system 'Bauspiel'. {BOARD}

Visual language (apply exactly): {SYSTEM}

The board contains only these four groups, {LABELS}:
1. Title, top-left: 'Bauspiel' set very large in bold; under it the small line 'The signs you already know, as building blocks.'
2. 'the signs': seven signs drawn large in one row, each with a one-word label beneath. 'record': a solid red circle with a slightly darker red rim along its lower edge. 'stop': a solid red square with the same darker lower rim. 'listening': five red rectangular blocks of different heights standing side by side on one baseline, a little skyline. 'writing': three blue dots in a row. 'done': a green square block holding a white tick. 'attention': a yellow triangle pointing up with a thin ink edge and an ink exclamation mark inside. 'play': a solid ink triangle pointing right.
3. 'colour': two rows of flat swatches; under each swatch its name, its hex code and its meaning. Row 'light': 'white' #FBFAF6 'the page'; 'ink' #161616 'everything else'; 'grey' #6B6962 'quiet text'; 'red' #E03A26 'your voice'; 'blue' #2456C8 'working'; 'green' #2F8F5B 'done'; 'yellow' #F4C21C 'needs you'. Row 'dark': 'ground' #161616; 'white' #FBFAF6; 'grey' #A5A29A; 'red' #F0503A; 'blue' #4C7BEA; 'green' #45AE74; 'yellow' #F7CD3A.
4. 'type': the small line 'Jost, bold and regular'; a large bold 'Aa'; then three lines, each at its own size: the small label 'today', the interface line 'hold a key. speak.' in bold, and, largest, in regular weight, the dictated line '{HERO}'
""")

sheet("02-components", "The system", "Components", f"""
Design system board, landscape 3:2: the 'components' page for the dictation app OpenRamble, design system 'Bauspiel'. {BOARD}

Visual language (apply exactly): {SYSTEM}

The board contains only these seven groups, {LABELS}:
1. Small title, top-left: 'Bauspiel' in bold and under it the line 'components'.
2. 'buttons': three buttons in a row labelled 'continue', 'copy', 'later'. Styles: {BUTTONS}.
3. 'record': the record controls in two states. 'ready': {RECORD}. 'listening': three controls in one row: at the left a round button of clear system Liquid Glass about 56 pt holding a thin ink diagonal cross (an X); in the centre, larger, {STOP}; at the right a round button of clear system Liquid Glass about 56 pt showing the running time '0:07'.
4. 'controls': a toggle shown twice, off and on ({TOGGLE}); a three-way switcher 'all', 'dictations', 'recordings' with 'all' selected ({SEGMENTED}); a search field with the placeholder 'search what you said' ({FIELD}); a pop-up menu showing 'automatic' ({POPUP}); a key cap ({KEYCAP}).
5. 'progress': a row of ten small square blocks, the first four blue and the other six soft grey, and beside it the small text '213 of 486 MB'.
6. 'row and player': one dictation row with the words 'Remind me to call the bank at four.' and the time '12:40' ({ROW}); under it the player with the time '0:06': {PLAYER}.
7. 'capsule': the small floating capsule that appears on the desktop while dictating, shown four times in one column. Each is a capsule of {GLASS}, about 260×44 pt, with a one-word caption beside it. 'listening' holds {CAPS['listening']}. 'writing' holds {CAPS['writing']}. 'pasted' holds {CAPS['pasted']}. 'attention' holds {CAPS['attention']}.
""")


# ---------------------------------------------------------------- shared parts for the applied sheets

DARK = ("Dark palette (apply exactly): ground #161616, text warm white #FBFAF6, secondary text grey #A5A29A, quiet "
        "blocks #2A2926, red #F0503A, blue #4C7BEA, green #45AE74, yellow #F7CD3A. Primary buttons become warm white "
        "blocks with ink labels.")
PHONE = ("Each screen sits in a minimal iPhone outline (a thin ink line, large corner radius, a small Dynamic Island "
         "pill at the top, a status bar showing '9:41', a thin home indicator bar at the very bottom).")
IOS_RULE = ("Platform rule: the iPhone's own parts stay standard: round toolbar buttons, bars and menus are clear, "
            "neutral, untinted Liquid Glass. The design system lives in the content.")
QUIET_RULE = ("Colour rule: on a quiet screen the record block is the only coloured thing; everything else is ink, "
              "grey and soft grey.")
READY_ROW = ("At the bottom centre, above the home indicator, one row of three controls: at the left a round button "
             "of clear system Liquid Glass about 54 pt holding a small ink magnifying glass; in the centre, larger, "
             "the record block (a solid red circle about 84 pt with a slightly darker red rim along its lower edge, "
             "nothing printed on it); at the right a round button of clear system Liquid Glass about 54 pt holding "
             "three small ink dots in a row.")
LIVE_ROW = ("At the bottom, one row of three controls: at the left a round button of clear system Liquid Glass about "
            "56 pt holding a thin ink diagonal cross (an X); in the centre, larger, the stop block (a solid red "
            "square about 72 pt with a slightly darker red rim along its lower edge); at the right a round button of "
            "clear system Liquid Glass about 56 pt showing the running time '0:07'.")
TAKE_ROW = ("Take style: a small grey line with the time and the length, and under it the words in ink, regular "
            "weight, never bold; at the right edge of each take a small soft grey square block holding a tiny ink "
            "copy icon (two overlapping squares); no dividers, generous space between takes.")
T1 = "'9:32 · 0:03' 'Send it to Ana by noon.'"
T2 = "'11:05 · 0:04' 'The release notes are in the shared folder.'"
T3 = "'12:40 · 0:04' 'Remind me to call the bank at four.'"
T4 = f"'12:51 · 0:06' '{HERO}'"
GLASS_BAR = ("a bar of clear system Liquid Glass holding five small ink icons in a row")
MAC_RULE = ("Platform rule: the operating system's own parts stay standard and neutral. The menu bar is the real "
            "macOS menu bar, translucent, set in the system font San Francisco. Windows are standard macOS windows: "
            "large rounded corners, a soft shadow, the usual red, yellow and green traffic-light buttons at the "
            "top-left. Menus are the system's own menus. The floating capsule is " + GLASS + ". The design system "
            "lives in the content: inside a window every label is bold lowercase in the round geometric typeface.")
WALL = "a calm, flat, warm grey-beige wallpaper #D9D4C8 with nothing on it"
GLYPH = ("the OpenRamble menu bar glyph, tiny, flat and solid black: three block columns on one baseline, short, "
         "tall and medium, the tall one with a small triangle as its roof")
CAP = "a capsule of clear system Liquid Glass about 250×44 pt"
YOU = "'you' in bold lowercase beside a small red square block"
OTHERS = "'others' in bold lowercase beside a small ink square block"


def phones(captions, title):
    caps = ", ".join(f"'{c}'" for c in captions)
    return (f"UI design presentation, landscape 3:2: three iPhone screens side by side for the dictation app "
            f"OpenRamble, in the 'Bauspiel' design system: {title}. Flat, front-on, no perspective, no hands, no "
            f"photography. {PHONE} Sheet background: warm white #FBFAF6. Under each phone a small caption in grey "
            f"lowercase: {caps}.\n\nVisual language (apply exactly): {SYSTEM}\n\n{TYPE_RULE}\n\n{IOS_RULE}")


def board(title, line):
    return (f"Design system board, landscape 3:2: the '{line}' page for the dictation app OpenRamble, design system "
            f"'Bauspiel'. {BOARD}\n\nVisual language (apply exactly): {SYSTEM}\n\nSmall title, top-left: '{title}' "
            f"in bold and under it the line '{line}' in grey.")


def mac(what):
    return (f"UI design presentation, landscape 3:2: {what} for the dictation app OpenRamble in the 'Bauspiel' "
            f"design system. Flat, front-on screenshot style, no perspective, no laptop hardware.\n\nVisual language "
            f"(apply exactly, inside window content): {SYSTEM}\n\n{TYPE_RULE}\n\n{MAC_RULE}")


# ---------------------------------------------------------------- the system

sheet("03-states", "The system", "One sign for each state, on every surface", f"""
{board('Bauspiel', 'five states, one sign each')}

The board is one tidy table with five columns and four rows and a lot of space. Column headings along the top, bold lowercase: 'ready', 'listening', 'writing', 'done', 'needs you'. Row labels at the left in grey lowercase: 'sign', 'capsule', 'menu bar', 'iPhone'.
Row 'sign', drawn large: under 'ready' a solid red circle with a slightly darker red rim along its lower edge; under 'listening' five red rectangular blocks of different heights standing side by side on one baseline; under 'writing' three blue dots in a row; under 'done' a green square block holding a white tick; under 'needs you' a yellow triangle pointing up with a thin ink edge and an ink exclamation mark.
Row 'capsule', each a small capsule of clear system Liquid Glass: under 'ready' no capsule, only the small grey word 'hidden'; under 'listening' a capsule holding a tiny red skyline and '0:07'; under 'writing' a capsule holding three small blue dots and 'writing…'; under 'done' a capsule holding a small green tick block and 'pasted'; under 'needs you' a capsule holding a small yellow triangle and 'no microphone'.
Row 'menu bar', each a small flat solid black glyph of three block columns on one baseline (short, tall with a small triangle roof, medium): under 'ready' the glyph alone; under 'listening' the glyph with a small red dot at its top-right corner; under 'writing' the glyph with a small blue dot at its top-right corner; under 'done' the glyph alone; under 'needs you' the glyph with a small yellow triangle at its top-right corner.
Row 'iPhone', each a solid black pill like the Dynamic Island: under 'ready' an empty black pill; under 'listening' a black pill holding a tiny red skyline at the left and '0:07' in white at the right; under 'writing' a black pill holding three small blue dots and the white word 'writing'; under 'done' a black pill holding a small green tick block and the white word 'copied'; under 'needs you' a black pill holding a small yellow triangle and the white words 'not written'.
""")

sheet("04-motion", "The system", "Speaking builds, silence packs away", f"""
{board('Bauspiel', 'motion')}

Under the title one large bold line: 'speaking builds. silence packs away.'

Then two rows of frames, like a storyboard, with a lot of space, {LABELS}.
Row 'the block', six frames in a row, numbered 1 to 6 in small grey numerals, each with a one-word caption beneath:
1 'rest': a solid red circle with a slightly darker red rim along its lower edge.
2 'press': the same red circle pushed down: no rim, sitting a little lower.
3 'listen': a red square, and beside it five red rectangular blocks rising from one baseline to different heights.
4 'let go': three blue dots in a row.
5 'done': a green square block holding a white tick.
6 'away': a small soft grey square block.
Row 'the key', three frames, each with a one-word caption beneath:
'up': a key cap, a white block with a thin ink outline and a thicker bottom edge, containing '⌘'.
'held': the same key cap pushed down, with no thicker bottom edge, and above it five red rectangular blocks of different heights on one baseline.
'released': the key cap up again, and above it three blue dots in a row.

At the bottom-right two small grey lines: 'press 120 ms' and 'settle 150 ms'.
""")

sheet("05-materials", "The system", "The same blocks in each platform's own material", f"""
{board('Bauspiel', 'one capsule, each platform its own material')}

The board shows the same listening capsule five times in one column, large, each with a grey caption at its left, spelled with exactly these capitals ('Mac', 'iPhone', 'Windows', 'Linux', 'terminal'), and each sitting on a small rectangular patch of that platform's background. In every one the content is the same: a small solid red circle, then a tiny skyline of nine red block columns of different heights, then the time '0:07'.
'Mac': a fully rounded capsule of clear Liquid Glass with a fine bright rim and a soft shadow, on a patch of soft blurred warm wallpaper.
'iPhone': a solid black fully rounded pill, the Dynamic Island, with the time in white, on a patch of plain warm white.
'Windows': a rounded rectangle with 8 pt corners of pale frosted translucent material with a very thin grey border and a soft shadow, on a patch of soft blurred blue wallpaper.
'Linux': a flat solid white rounded rectangle with 12 pt corners and a thin grey border, no blur and no shadow, on a patch of plain dark grey.
'terminal': a dark rectangle with one line of monospaced text: '■■■■□□□□□□ 42%  meeting.m4a', the four filled squares blue and the rest of the line light grey.
""")

sheet("06-icons", "The system", "App icon, menu bar and interface icons", f"""
{board('Bauspiel', 'icons')}

The mark OpenRamble uses today is a solid black triangle pointing up with a row of white vertical bars of different heights cut out of its lower part, on a white rounded square.

Layout: the left half holds the two app icons and, under them, the menu bar glyphs. The right half holds the interface icons. Only these three groups, {LABELS}:
1. 'app icon': two large app icons side by side, both rounded squares of the same size with the smooth continuous corners of an iPhone app icon, each with a one-word caption beneath, and beside each a tiny copy of the same icon about one-sixth of its size. Flat filled shapes only, no highlights, glows or shadows inside the icons. 'new': on warm white #FBFAF6, {MARK}. 'kept': on warm white #FBFAF6, today's mark rebuilt from blocks: a solid ink triangle pointing up and, standing inside it on its baseline, five white block columns of different heights.
2. 'menu bar': four tiny flat glyphs about 18 pt high in one row, each with a one-word caption beneath. 'ready': {MARK_INK}. 'listening': the same black glyph with a small red dot at its top-right corner. 'needs you': the same black glyph with a small yellow triangle at its top-right corner. 'kept': a solid black triangle pointing up with five small white bars inside.
3. 'interface': twelve icons in a tidy grid of four columns and three rows, all the same size, each with its one-word label beneath, built from the same solid blocks, thick and simple, in this order: 'record' a red circle; 'stop' a red square; 'play' an ink triangle pointing right; 'pause' two ink upright bars; 'done' a green square with a white tick; 'attention' a yellow triangle with an ink edge and an ink exclamation mark; 'copy' two overlapping squares, the back one grey and the front one ink; 'delete' an ink bin made of a slab lid on a square body; 'search' a thick ink ring with a short slab handle; 'settings' a thick ink ring with eight small square teeth; 'microphone' an ink upright column with a round top on a small slab foot; 'screen' an ink slab rectangle on a small foot.
""")

# ---------------------------------------------------------------- iPhone

sheet("10-iphone-setup", "iPhone", "First launch: welcome, the one download, ready", f"""
{phones(['welcome', 'downloading', 'ready'], 'the first launch')}

{QUIET_RULE}

Screen 1, welcome: a very large bold title on two lines, 'your words,' and 'written here.' Under it three small soft grey chips in a row: '100% on-device', 'works offline', '25 languages'. Lower, a small bold label 'first, the voice model' and the grey line '486 MB. Downloaded once.' At the bottom a wide primary button 'download' (solid ink block, white bold label). Nothing else.

Screen 2, downloading: the bold title 'first, the voice model'. Under it a row of ten square blocks, the first four blue and the other six soft grey; under the blocks the text '213 MB of 486 MB'; then the grey line 'You can leave the app. The download carries on.' At the bottom a wide secondary button 'cancel' (soft grey block, ink bold label). Nothing else.

Screen 3, ready: an empty home. In the middle three small soft grey blocks resting on one baseline: a circle, a square and a triangle. Under them the bold line 'say anything.' and the grey text 'Tap the button and talk. Your words appear here as you say them.' Under it the quiet bold word 'feature guide'. {READY_ROW} Nothing else.

No tab bars, and no app name or logo heading on any screen.
""")

sheet("11-iphone-dictate", "iPhone", "Dictating: home, listening, written", f"""
{phones(['home', 'listening', 'written'], 'one dictation from start to finish')}

{QUIET_RULE}

Screen 1, home: a small grey day heading 'today'. Below it three takes, the oldest at the top and the newest at the bottom, close to the controls: {T1}; {T2}; {T3}. {TAKE_ROW} {READY_ROW} Nothing else.

Screen 2, listening: the list is gone and the page is cleared for the voice alone. In the upper half: {SKYLINE}. Under it, the words heard so far, set at the size of dictated words: '{LIVE}', with the last two words in grey because they are still being heard. {LIVE_ROW} Nothing else.

Screen 3, written: the home list again, now with four takes, the oldest at the top: {T1}; {T2}; {T3}; and the new one at the bottom, {T4}. {TAKE_ROW} Just above the controls, centred, a small pill of clear system Liquid Glass holding a small green square block with a white tick and the bold word 'copied'. {READY_ROW} Nothing else.

No tab bars, and no app name or logo heading on any screen.
""")

sheet("12-iphone-take", "iPhone", "One take: read it, play it, transform it", f"""
{phones(['take', 'playing', 'transform'], 'one take opened')}

Screen 1, take: in the top-left corner a small round button of clear system Liquid Glass holding a left chevron; in the top-right corner a small glass button with the word 'edit'. A small grey line 'Wednesday, 12:51' and under it a second grey line '0:06 · 11 words'. Then the words set large and comfortable in ink, regular weight: '{HERO}' At the bottom, above the home indicator, {GLASS_BAR}: a triangle pointing right, two overlapping squares, a square with an arrow pointing up, a four-pointed spark, and three dots. Nothing else.

Screen 2, playing: the same screen while the take plays. The same two grey lines. The same sentence at the same size, but the words already spoken, 'The deploy passed. Let's ship', are in ink and the rest, 'the menu bar fix on Monday.', are in light grey. In the bottom glass bar the first icon is now two upright bars (pause); the other four are unchanged. No scrubber, no slider and no waveform: the words are the timeline. Nothing else.

Screen 3, transform: the same take, with a menu of clear system Liquid Glass open above the bottom bar. The menu is the iPhone's own menu, set in the system font San Francisco, and lists six rows: 'Clean Up', 'Make Concise', 'Bullet Points', 'Short Email', 'Translate to English', 'Summarize'. Nothing else.

No tab bars, and no app name or logo heading on any screen.
""")

sheet("13-iphone-find", "iPhone", "Search, your words, settings", f"""
{phones(['search', 'words & snippets', 'settings'], 'finding and tuning')}

Controls: toggle: {TOGGLE}. Switcher: {SEGMENTED}. Field: {FIELD}. Buttons: {BUTTONS}.

Screen 1, search: the home list filtered to two takes. A small grey day heading 'yesterday' with the take '16:20 · 0:05' 'See you on Monday at ten.'; then a small grey day heading 'today' with the take {T4}. In both takes the word 'Monday' sits on a small solid ink block and is white; all other words are ink on the page. At the bottom, above the home indicator, a wide search field of clear system Liquid Glass holding a small magnifying glass and the typed word 'monday', and beside it a round glass button holding an X. Nothing else.

Screen 2, words and snippets: in the top-left corner a small round glass button holding a left chevron. The bold title 'words & snippets'. A two-way switcher 'words' and 'snippets' with 'words' selected. Two fields, one under the other, with the placeholders 'a word, written your way' and 'heard as (if it comes out differently)'. A primary button 'add'. Below, a list of three words, each with a grey line under it: 'OpenRamble' with 'heard as open ramble'; 'JSON' with 'heard as jason'; 'Ana' with 'heard as anna'. Nothing else.

Screen 3, settings: a sheet with a small grab handle at the top. The bold title 'OpenRamble', the grey line 'version 1.1' and a small soft grey chip '100% on-device'. Then five rows, label at the left and control at the right: 'copy each take' with a toggle, on; 'words & snippets' with a small grey chevron; 'dictation keyboard' with the small bold words 'set up'; 'index takes in Spotlight' with a toggle, off; 'voice model' with the grey text 'OpenRamble Voice v2'. At the bottom the quiet bold words 'feature guide'. Nothing else.

No tab bars on any screen.
""")

sheet("14-iphone-outside", "iPhone", "Outside the app: Lock Screen, Dynamic Island, keyboard", f"""
{phones(['lock screen', 'in another app', 'keyboard'], 'OpenRamble outside its own app')}

Screen 1, lock screen: a calm, flat, dark slate wallpaper with nothing on it. The large white clock '9:41' and above it the small white date 'Wednesday 2 December'. Near the bottom, one Live Activity card of dark system glass with rounded corners: at its left a tiny skyline of seven red block columns of different heights; then the bold white word 'listening' and under it the small grey time '0:07'; at its right a solid red square block (stop). In the bottom-left corner of the screen a small round button of dark glass holding a small solid red circle. Nothing else.

Screen 2, in another app: a plain notes page with a title 'Friday plan' and three lines of grey text, in the system font. At the top the Dynamic Island is expanded into a wide solid black rounded shape holding: at the left three small blue dots in a row, in the middle the bold white word 'writing', at the right the small grey text '11 words'. Nothing else.

Screen 3, keyboard: a plain message page with one empty text field near the middle and a blinking ink cursor in it. The lower third of the screen is the OpenRamble keyboard on a soft grey ground: at its top a row of two soft white chips holding recent takes, 'Send it to Ana by noon.' and 'Remind me to call the bank…'; under it one wide white key block holding a small solid red circle and the bold words 'speak with OpenRamble'; under it a bottom row of five small white key blocks: a globe, 'undo', a wide 'space', a return arrow, and a delete arrow. Nothing else.
""")

sheet("15-iphone-wrong", "iPhone", "When something goes wrong, yellow says what to do", f"""
{phones(['no microphone', 'not written', 'download stopped'], 'three things that can go wrong')}

Colour rule: yellow appears only where the app needs the person, always as the yellow triangle with a thin ink edge and an ink exclamation mark, and always beside one button that fixes it. Buttons: {BUTTONS}.

Screen 1, no microphone: the home list with two takes, {T2}; {T3}. {TAKE_ROW} Just above the controls a wide pill of clear system Liquid Glass holding a small yellow triangle, the words 'OpenRamble can't hear you.' and a small primary button 'allow'. At the bottom centre one row of three controls: a round glass button holding a magnifying glass; in the centre the record block, but switched off: a solid soft grey circle about 84 pt with no red at all; a round glass button holding three dots. Nothing else.

Screen 2, not written: the home list with three takes, the oldest at the top: {T2}; {T3}; and at the bottom a take whose small grey line is '12:51 · 0:06' and whose words are replaced by a small yellow triangle, the ink words 'not written.' and, beside them, a small secondary button 'try again'. {TAKE_ROW} {READY_ROW} Nothing else.

Screen 3, download stopped: the bold title 'first, the voice model'. A row of ten square blocks, the first four blue and the other six soft grey. Under it a small yellow triangle and the ink words 'The download stopped.' and under that the grey line '213 MB of 486 MB are kept.' At the bottom a wide primary button 'try again'. Nothing else.

No tab bars, and no app name or logo heading on any screen.
""")

sheet("16-iphone-dark", "iPhone", "Dark mode", f"""
{phones(['home', 'listening', 'take'], 'dark mode')}

{DARK} Every screen is dark: the page is #161616 and the phone outline is a thin grey line. Sheet background: #0E0E0E.

Screen 1, home: a small grey day heading 'today'. Below it three takes, the oldest at the top: {T1}; {T2}; {T3}. {TAKE_ROW} In dark mode the words are warm white and the small copy blocks are #2A2926. {READY_ROW} The glass buttons are dark glass with white icons; the record block is red #F0503A. Nothing else.

Screen 2, listening: the page is cleared for the voice alone. In the upper half: {SKYLINE}, in red #F0503A. Under it the words heard so far in warm white: '{LIVE}', with the last two words in grey. {LIVE_ROW} The glass buttons are dark glass with white marks. Nothing else.

Screen 3, take: in the top-left corner a small round dark glass button holding a left chevron. A small grey line 'Wednesday, 12:51' and under it '0:06 · 11 words'. The words set large in warm white, regular weight: '{HERO}' At the bottom a bar of dark system glass holding five small white icons in a row: a triangle pointing right, two overlapping squares, a square with an arrow pointing up, a four-pointed spark, and three dots. Nothing else.

No tab bars, and no app name or logo heading on any screen.
""")

# ---------------------------------------------------------------- Mac

sheet("20-mac-dictate", "Mac", "Dictating into any app", f"""
{mac('a macOS desktop while the person dictates into another app,')}

Wallpaper: {WALL}.

1. The menu bar along the very top: at the left the Apple logo and 'Notes  File  Edit  Format  View  Window  Help'; at the right the clock 'Wed 2 Dec  12:51' and, just before it, {GLYPH}, with a small red dot at its top-right corner.

2. Floating just below the menu bar at the top centre: the dictation capsule while listening, {CAP}, holding, from left to right, a small solid red circle, a skyline of about twenty small red block columns of different heights on one baseline, and the time '0:07'.

3. Centred below, one standard window (about 60% of the canvas width) titled 'Notes', set in the system font because it is another app: a plain white note with the bold heading 'Friday plan', two lines of ordinary text, 'Standup moved to ten.' and 'Ana sends the notes.', and under them an empty line with a blinking text cursor where the dictated words will be typed.

Nothing else on the desktop: no Dock and no other windows.
""")

sheet("21-mac-block", "Mac", "The dictation block in every state", f"""
{board('Bauspiel', 'the dictation block, every state')}

The board shows the small floating block that appears on the desktop while dictating, eight times, in two columns of four, each with a grey lowercase caption at its left. Seven are the same size, {CAP}; the last is a larger panel. Text inside a capsule is bold lowercase.
'getting ready': a small soft grey circle and the words 'getting ready…'
'listening': a small solid red circle, a skyline of small red block columns of different heights, and the time '0:07'.
'hands-free': a small solid red padlock (a red square with a red half-ring on top), a skyline of small red block columns, and the time '0:42'.
'writing': three small blue dots in a row and the words 'writing it down…'
'pasted': a small green square block with a white tick and the words 'pasted into Notes'.
'kept': a small green square block with a white tick and the words 'kept in history'.
'needs you': a small yellow triangle with an ink edge and an ink exclamation mark, and the words 'no microphone'.
'words waiting': a larger panel of the same glass with softly rounded corners, about 384 pt wide and three lines tall, holding: first line, a small yellow triangle and the grey words 'No text field. Click one, then tap right ⌘.'; second line, the waiting words in ink, regular weight, with normal capitals: 'Send it to Ana by noon.'; third line, a primary button (solid ink block) holding a small white key cap '⌘' and the white bold word 'pastes', and beside it the quiet bold word 'later'.
""")

sheet("22-mac-menu", "Mac", "The menu bar", f"""
{mac('a close view of the top-right corner of a macOS desktop with the OpenRamble menu open,')}

Wallpaper: {WALL}.

The menu bar runs along the top; this close view shows only its right part: a Wi-Fi icon, a battery icon, {GLYPH}, highlighted because its menu is open, and the clock 'Wed 2 Dec  12:51'.

Under the glyph hangs the open menu, large enough to read easily: the system's own menu of translucent glass with rounded corners, set in the system font San Francisco, with these rows from top to bottom:
'Ready — hold Right ⌘ and speak' in grey, as a status line that cannot be clicked.
A thin separator.
Three recent takes: 'The deploy passed. Let's ship the menu…' with the shortcut '⌃⌘V' at the right; 'Remind me to call the bank at four.'; 'The release notes are in the shared folder.'
A thin separator.
'Start Recording' with a small solid red circle before it and the shortcut '⌃⌘R' at the right; 'Record Screen…' with the shortcut '⌃⇧⌘R'.
A thin separator.
'Library…'; 'Settings…'.
A thin separator.
'Quit OpenRamble'.

The small red circle is the only colour in the menu. Nothing else on the desktop.
""")

sheet("23-mac-library", "Mac", "Library: everything you said", f"""
{mac('the Library window on a macOS desktop,')}

Wallpaper: {WALL}. Controls: switcher: {SEGMENTED}. Field: {FIELD}. Buttons: {BUTTONS}.

1. The menu bar along the very top: at the left the Apple logo and 'OpenRamble  File  Edit  View  Window  Help'; at the right {GLYPH} and the clock 'Wed 2 Dec  12:51'.

2. One large window (about 78% of the canvas width) with a full-height sidebar of translucent system glass.
Sidebar (about 32% of the window): a three-way switcher 'all', 'dictations', 'recordings' with 'all' selected; a search field with the placeholder 'search what you said'; a small grey heading 'today'; then four rows, newest first, each one line of words in ink, regular weight, with its time small and grey at the right: '{HERO}' 12:51; 'Remind me to call the bank at four.' 12:40; 'Weekly sync' 11:20, with the small grey word 'meeting' under it; 'Send it to Ana by noon.' 9:32. The first row is selected: it sits on a soft grey block.
Content pane: a small grey date line 'Wednesday 2 December 2026, 12:51'; the selected dictation set large in ink, regular weight: '{HERO}'; under it the player with the time '0:06': {PLAYER}; under the player three buttons in a row: 'copy' in the secondary style, and 'recognize again' and 'keep' in the quiet style.
At the bottom of the content pane, centred, the record bar: a capsule of clear system Liquid Glass holding a small solid red circle with a slightly darker red rim along its lower edge, the bold word 'record', and the grey words 'Records you and the other side'.

The red circle is the only colour in the window. Nothing else: no Dock.
""")

sheet("24-mac-meeting", "Mac", "A recording: who said what", f"""
{mac('the Library window showing a finished meeting recording,')}

Wallpaper: {WALL}. Controls: switcher: {SEGMENTED}. Field: {FIELD}.

Colour rule: red is the person's own voice, so 'you' is red and everybody else is ink.

One large window (about 82% of the canvas width) with a full-height sidebar of translucent system glass.
Sidebar (about 30% of the window): a three-way switcher 'all', 'dictations', 'recordings' with 'recordings' selected; a search field with the placeholder 'search what you said'; a small grey heading 'today'; then three rows, each a title in ink with a small grey line under it: 'Weekly sync' with 'meeting · 32:10'; 'Voice note' with 'voice note · 1:45'; 'Demo walkthrough' with 'screen recording · 4:02'. The first row is selected: it sits on a soft grey block.
Content pane, top: the bold title 'weekly sync', a small grey line 'Wednesday 2 December 2026, 11:20 · 32:10', and at the far right a small round soft grey button holding three ink dots.
Content pane, middle: the transcript as four short turns with generous space. Each turn has a header (a speaker name and a small grey time) and under it one sentence in ink, regular weight:
{YOU}, '0:04': 'Let's start with the release.'
{OTHERS}, '0:09': 'The build is green on all three platforms.'
{YOU}, '0:15': 'Good. Then we ship on Monday.'
{OTHERS}, '0:21': 'I will write the notes today.'
Content pane, bottom: the transport in one row: a small ink '15' with a backward arrow, a solid ink triangle pointing right, a small ink '15' with a forward arrow, the time '0:15', then a long skyline track (a row of many small block columns of different heights, the played part ink and the rest soft grey), then the duration '32:10'.

Nothing else: no Dock.
""")

sheet("25-mac-record-bar", "Mac", "Recording: the bar, the screen controls, the camera", f"""
{board('Bauspiel', 'recording')}

The board shows five things, large, in one column with a lot of space, each with a grey lowercase caption at its left. The first four are capsules of clear system Liquid Glass about 44 pt tall; text inside is bold lowercase.
'ready': a capsule holding a small solid red circle with a slightly darker red rim along its lower edge, the bold word 'record', and the grey words 'Records you and the other side'.
'recording': a wider capsule holding, from left to right: the bold word 'recording'; the time '12:04'; the small grey word 'you' and a tiny skyline of six red block columns; the small grey word 'others' and a tiny skyline of six ink block columns; two small ink upright bars (pause); and a solid red square block with a slightly darker red rim along its lower edge (stop).
'paused': the same capsule, but both skylines are flat rows of small soft grey blocks, the time '12:04' is grey, and instead of the two bars there is a small solid red circle (continue).
'recording the screen': a capsule holding the bold words 'recording screen', the time '0:42', a small ink camera icon, two small ink upright bars (pause), and a solid red square block (stop).
'camera': a circle about 120 pt across, the camera bubble, filled with soft grey and holding a simple darker grey silhouette of a head and shoulders.
""")

sheet("26-mac-screen", "Mac", "Recording the screen", f"""
{mac('two views side by side about recording the screen,')}

Controls: toggle: {TOGGLE}. Pop-up: {POPUP}. Buttons: {BUTTONS}. One more button style appears here only: the record button, a solid red block with the white bold label 'record'.

Left view (about 42% of the canvas width), on a warm white background: one standard macOS sheet window. The bold title 'screen recording' and the grey line 'Choose what to include.' Then four rows, label at the left and control at the right: 'display' with a pop-up showing 'Built-in Display'; 'camera' with a toggle, on; 'microphone' with a toggle, on; 'Mac audio' with a toggle, off. Under the rows a small preview stage: a soft grey rounded rectangle holding, in its lower-left corner, a small circle with a simple grey silhouette of a head and shoulders. At the bottom-right two buttons: 'cancel' in the secondary style and the red record button 'record'.

Right view (about 52% of the canvas width): a macOS desktop being recorded. Wallpaper: {WALL}. Its menu bar at the top shows at the right {GLYPH} with a small red dot at its top-right corner, and the clock. In the middle one plain window titled 'Slides' showing a big heading 'Q4 plan'. In the lower-left corner the camera bubble: a circle about 110 pt across holding a simple grey silhouette of a head and shoulders. At the bottom centre the recording capsule of clear system Liquid Glass holding the bold words 'recording screen', the time '0:42', a small ink camera icon, two small ink upright bars, and a solid red square block.

Nothing else: no Dock.
""")

sheet("27-mac-onboarding", "Mac", "Welcome: three steps", f"""
{mac('three macOS windows side by side, the three steps of the welcome,')}

Background: warm white #FBFAF6. Under each window a small caption in grey lowercase: 'step 1', 'step 2', 'step 3'. All three are standard macOS windows of the same size, a little taller than wide, each one plain surface with no sidebar. Buttons: {BUTTONS}.

Every window has, at its top centre, the same row of three small square step blocks: a finished step is a green square with a white tick, the current step is a solid ink square with a white numeral, a step to come is a soft grey square with a grey numeral.

Window 1 (steps: ink '1', grey '2', grey '3'): the large bold title 'hold a key, speak, let go.' and the grey line 'The words appear at your cursor, in any app.' In the middle one large key cap: a white block with a thin ink outline and a thicker bottom edge, containing a large '⌘' and the small word 'right'. At the bottom-right a primary button 'continue'.

Window 2 (steps: green tick, ink '2', grey '3'): the large bold title 'set up OpenRamble' and the grey line 'One download, two permissions. Speech never leaves this Mac.' Then three rows, each a bold lowercase name with one grey line under it and something at its right:
'speech model', 'Downloading. 213 of 486 MB.', and at its right a row of ten small square blocks, four blue and six soft grey.
'microphone', 'Hears your voice while you dictate.', and at its right a secondary button 'grant'.
'accessibility', 'Types the finished text at your cursor.', in grey, with nothing at its right.
At the bottom-left the quiet word 'back'; at the bottom-right a primary button 'continue'.

Window 3 (steps: green tick, green tick, ink '3'): the large bold title 'hold right ⌘ and say something.' In the middle a soft grey block, a try-out field, holding the dictated sentence in ink, regular weight: '{HERO}' Under it a small green square block with a white tick and the bold words 'done — dictation works'. At the bottom-right a primary button 'finish'.
""")

sheet("28-mac-settings", "Mac", "Settings: general and dictionary", f"""
{mac('two macOS settings windows side by side,')}

Background: warm white #FBFAF6. Under each window a small caption in grey lowercase: 'general', 'dictionary'. Both are standard macOS settings windows with, at the top, a centred row of four panes, 'general', 'setup', 'dictionary', 'about', each a small ink icon above its bold lowercase label (a gear, a tick in a square, a book, a lowercase 'i' in a circle); the selected pane sits on a soft grey block.
Controls: toggle: {TOGGLE}. Switcher: {SEGMENTED}. Pop-up: {POPUP}. Field: {FIELD}. Buttons: {BUTTONS}. Key cap: a small white block with a thin ink outline and a slightly thicker bottom edge.

Left window, 'general' selected. Seven rows, label at the left and control at the right:
'dictation key': a pop-up showing 'right command'; under the label the small grey line 'Hold to talk. Double-press for hands-free.'
'microphone': a pop-up showing 'system default'.
'paste last take': three small key caps '⌃', '⌘', 'V'.
'add a space after each dictation': a toggle, on.
'dictation panel': a two-way switcher 'top' and 'bottom' with 'top' selected.
'history keeps': a pop-up showing 'last 20'.
'interface language': a pop-up showing 'English'.

Right window, 'dictionary' selected. The bold heading 'replacements'. Then a row of two fields with the placeholders 'spoken phrase' and 'final spelling', a small ink arrow pointing right between them, and a secondary button 'add'. Then three rows, each with words at the left, a small grey arrow pointing right, and words at the right: 'open ramble' → 'OpenRamble'; 'jason' → 'JSON'; 'sequel' → 'SQL'. Then one row 'learn from your edits' with a toggle, on. At the bottom-left two quiet words: 'import…' and 'export…'.
""")

sheet("29-mac-empty-drop", "Mac", "An empty Library, and dropping a file", f"""
{mac('two Library windows side by side,')}

Background: warm white #FBFAF6. Under each window a small caption in grey lowercase: 'nothing yet', 'dropping a file'. Both are standard macOS windows of the same size with a narrow sidebar of translucent system glass holding a three-way switcher 'all', 'dictations', 'recordings' with 'all' selected ({SEGMENTED}) and a search field with the placeholder 'search what you said' ({FIELD}).

Left window, nothing yet: the sidebar list is empty. In the middle of the content pane three small soft grey blocks resting on one baseline: a circle, a square and a triangle. Under them the bold line 'nothing said yet' and the grey text 'Hold your dictation key to dictate, press the red button to record, or drop an audio file here. Everything stays on this Mac.' At the bottom of the content pane, centred, the record bar: a capsule of clear system Liquid Glass holding a small solid red circle with a slightly darker red rim along its lower edge and the bold word 'record'. The red circle is the only colour in this window.

Right window, dropping a file: the sidebar list has one row, 'interview.m4a', and under it a row of ten tiny square blocks, the first four blue and the other six soft grey, and the small grey text 'transcribing — 42 percent'. The content pane is covered by one large soft grey block with rounded corners; in its middle a solid blue square block holding a white arrow pointing down, under it the bold line 'drop to transcribe' and the grey text 'The file is copied into your Library. Nothing leaves this Mac.' Blue is the only colour in this window.
""")

sheet("30-mac-dark", "Mac", "Dark mode", f"""
{mac('a macOS desktop in dark mode with the Library window,')}

{DARK}

Wallpaper: a calm, flat, very dark warm grey #1F1E1C with nothing on it.

1. The dark menu bar along the very top: at the left the Apple logo and 'OpenRamble  File  Edit  View  Window  Help' in white; at the right the OpenRamble glyph in white (three block columns on one baseline, short, tall with a small triangle roof, medium) with a small blue dot at its top-right corner, and the clock 'Wed 2 Dec  12:51'.

2. Floating just below the menu bar at the top centre: the dictation capsule of dark system Liquid Glass, about 250×44 pt, holding three small blue dots in a row and the bold white words 'writing it down…'

3. One large dark window (about 74% of the canvas width), a standard macOS window in dark mode with a full-height sidebar of dark translucent glass.
Sidebar: a three-way switcher 'all', 'dictations', 'recordings' with 'all' selected (the selected block is warm white with ink text, the others #2A2926 with white text); a search field, a #2A2926 block with the grey placeholder 'search what you said'; a small grey heading 'today'; then three rows, each one line in warm white, regular weight, with its time small and grey at the right: '{HERO}' 12:51; 'Remind me to call the bank at four.' 12:40; 'Send it to Ana by noon.' 9:32. The first row sits on a #2A2926 block.
Content pane, ground #161616: a small grey date line 'Wednesday 2 December 2026, 12:51'; the selected dictation set large in warm white, regular weight: '{HERO}'; under it the player with the time '0:06': a small solid warm white triangle pointing right, then a row of small block columns of different heights, the played part warm white and the rest #2A2926; under it the button 'copy' (a #2A2926 block with a white bold label) and the quiet white bold word 'keep'.
At the bottom of the content pane, centred, the record bar: a capsule of dark glass holding a small solid red circle #F0503A and the bold white word 'record'.

Nothing else: no Dock.
""")

sheet("31-russian", "Mac", "The same system in Russian", f"""
{board('Bauspiel', 'русский')}

Everything on this board except the title 'Bauspiel' is in Russian, in the same round geometric typeface, which has Cyrillic letters. Spell every Russian word exactly as written. Only these four groups, with a lot of space, {LABELS}:
1. One very large bold lowercase line across the top of the board: 'удерживайте клавишу, говорите, отпустите.'
2. 'кнопки': four buttons in a row. 'записать': a solid red block with a white bold label. 'продолжить': a solid ink block with a white bold label. 'копировать': a soft grey block with an ink bold label. 'позже': a bold ink word alone.
3. 'блок': four capsules of clear system Liquid Glass in one column, each about 280×44 pt, text bold lowercase. The first holds a small solid red circle, a tiny skyline of seven red block columns and the time '0:07'. The second holds three small blue dots and the word 'записываю…' The third holds a small green square block with a white tick and the words 'вставлено в Заметки'. The fourth holds a small yellow triangle with an ink edge and an ink exclamation mark, and the words 'не вставлено'.
4. 'текст': one dictated sentence in ink, regular weight, with its normal capitals: 'Сборка прошла. Выпускаем исправление в понедельник.' and under it, small and grey, '12:51'.
""")

# ---------------------------------------------------------------- Windows and Linux

sheet("40-windows", "Windows and Linux", "Windows: the tray, the block, the one window", f"""
UI design presentation, landscape 3:2: a Windows 11 desktop for the dictation app OpenRamble in the 'Bauspiel' design system. Flat, front-on screenshot style, no perspective, no hardware.

Visual language (apply exactly, inside window content): {SYSTEM}

{TYPE_RULE}

Platform rule: the operating system's own parts stay standard and neutral: the Windows 11 taskbar, the window's title bar with its minimise, maximise and close buttons at the top-right, and the pale frosted window material. The design system lives in the content. Controls: toggle: {TOGGLE}. Field: {FIELD}. Buttons: {BUTTONS}.

Wallpaper: a calm, flat, soft blue-grey #C9D3DC with nothing on it.

1. The taskbar along the very bottom: a centred row of four plain generic square app icons in grey; at the far right a small up-chevron, the OpenRamble tray glyph (three tiny solid black block columns on one baseline, the tall one with a small triangle roof) with a small red dot at its top-right corner, and the clock '12:51' above the date '02/12/2026'.

2. Floating at the bottom-right, just above the taskbar: the take block, a rounded rectangle with 8 pt corners of pale frosted material with a very thin grey border, about 220×44 pt, holding a small solid red circle, a tiny skyline of nine red block columns of different heights, and the time '0:07'.

3. Centred, one window (about 50% of the canvas width, a little wider than tall) with a standard Windows title bar reading 'OpenRamble'. Content, top to bottom, with generous space:
The bold title 'OpenRamble' and the grey line 'Local dictation. Nothing you say leaves this machine.'
A small grey heading 'dictating': the line 'Hold Right Ctrl, speak, and release it.' with a key cap (a white block with a thin ink outline and a thicker bottom edge) containing 'right ctrl'; under it the row 'start when I log in' with a toggle, on.
A small grey heading 'speech model': a small green square block with a white tick and the words 'installed and ready.'
A small grey heading 'your terms': two fields side by side with the placeholders 'heard as' and 'written as' and a secondary button 'add'; under them one row: 'jason' then a small grey arrow then 'JSON', with the quiet word 'remove' at the right.
A small grey heading 'recent dictations': one row with the grey time '12:51', the words '{HERO}' in ink, regular weight, and the quiet word 'copy' at the right; under it the small grey line 'Kept on this machine only.'
""")

sheet("41-linux", "Windows and Linux", "Linux: the desktop app and the terminal", f"""
UI design presentation, landscape 3:2: a Linux GNOME desktop for the dictation app OpenRamble in the 'Bauspiel' design system. Flat, front-on screenshot style, no perspective, no hardware.

Visual language (apply exactly, inside window content): {SYSTEM}

{TYPE_RULE}

Platform rule: the operating system's own parts stay standard and neutral: the dark GNOME top bar, and the window's plain header bar with its title centred and one round close button at the right. On Linux nothing is translucent: surfaces are flat and solid. The design system lives in the content. Buttons: {BUTTONS}.

Wallpaper: a calm, flat, dark slate #2E3440 with nothing on it.

1. The top bar along the very top, solid black with white text: at the left 'Activities'; in the centre 'Wed 2 Dec  12:51'; at the right the OpenRamble tray glyph in white (three tiny block columns on one baseline, the tall one with a small triangle roof) with a small blue dot at its top-right corner, then small network, sound and power icons.

2. Floating at the top-right, just under the top bar: the take block, a flat solid white rounded rectangle with 12 pt corners and a thin grey border, about 240×44 pt, holding three small blue dots in a row and the bold words 'writing it down…'

3. At the left, one app window (about 44% of the canvas width) with a header bar reading 'OpenRamble', on a solid warm white ground. Content, top to bottom:
The bold title 'OpenRamble' and the grey line 'Local dictation. Nothing you say leaves this machine.'
A small grey heading 'dictating': the line 'Hold Right Ctrl, speak, and release it.'
A small grey heading 'speech model': a row of ten square blocks, the first four blue and the other six soft grey; under it the text '0.31 GB of 0.74 GB'; and a secondary button 'stop'.
A small grey heading 'recent dictations': the grey line 'Nothing yet.'

4. At the right, lower, one terminal window (about 42% of the canvas width) with a header bar reading 'Terminal': a solid near-black ground with light grey monospaced text, exactly these four lines:
'$ openramble notes.m4a'
'The deploy passed. Let's ship the menu bar fix on Monday.'
'$ openramble meeting.m4a'
'■■■■□□□□□□ 42%'
In the last line the four filled squares are blue and the six empty squares are grey.
""")


def main():
    briefs = ROOT / "briefs"
    briefs.mkdir(exist_ok=True)
    parts = ["# Bauspiel\n"]
    for name, _, _, prompt in S:
        parts.append(f"=== SHEET {name}.png ===\n{prompt}\n=== END SHEET ===\n")
    (briefs / "bauspiel.md").write_text("\n".join(parts))
    print(len(S), "sheets written to", briefs / "bauspiel.md", [len(p.split()) for *_, p in S])


if __name__ == "__main__":
    main()
