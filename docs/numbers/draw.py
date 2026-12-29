"""Draws the numbers on GitHub as plain bars: one bar for each model, its number where the bar ends, Ramble's in ink.

    python3 docs/numbers/draw.py     (needs fontTools)

It writes docs/images/numbers, light and dark. A picture on GitHub may load no font, so its words are outlines.
The numbers stand in numbers.json, and only there. Run it again when one of them changes. ramble.is draws the same
bars, in apps/web/src/app/ww/ramble of the website's repository.
"""

import json
from functools import cache
from pathlib import Path

from fontTools.pens.svgPathPen import SVGPathPen
from fontTools.pens.transformPen import TransformPen
from fontTools.ttLib import TTFont
from fontTools.varLib.instancer import instantiateVariableFont

HERE = Path(__file__).parent
ROOT = HERE.parents[1]
OUT = ROOT / "docs/images/numbers"
TOKENS = json.loads((ROOT / "design/tokens.json").read_text(encoding="utf-8"))
NUMBERS = json.loads((HERE / "numbers.json").read_text(encoding="utf-8"))
WIDTH = 1000
START, ROOM = 346, 92  # where every bar begins, and the room that the number of the longest one needs
THICK, STEP = 30, 64
OTHERS = {"light": "#CBD0D8", "dark": "#464A52"}  # --others on ramble.is


@cache
def font(weight):
    made = instantiateVariableFont(TTFont(ROOT / "design/fonts/Onest.ttf"), {"wght": weight})
    return made.getGlyphSet(), made.getBestCmap(), made["head"].unitsPerEm


def words(text, x, baseline, size, weight=500, spacing=-0.02, look="ink", end=False):
    """The text as one outline, and where it ends. With `end`, x is its right edge."""
    glyphs, names, units = font(weight)
    scale = size / units
    steps = [glyphs[names[ord(letter)]].width * scale + spacing * size for letter in text]
    long = sum(steps) - spacing * size
    x = start = x - long if end else x
    pen = SVGPathPen(glyphs, ntos=lambda number: f"{number:.1f}".rstrip("0").rstrip("."))
    for letter, step in zip(text, steps):
        glyphs[names[ord(letter)]].draw(TransformPen(pen, (scale, 0, 0, -scale, x, baseline)))
        x += step
    return f'<path class="{look}" d="{pen.getCommands()}"/>', (start, start + long)


def short(number):
    return f"{number:.1f}".rstrip("0").rstrip(".").replace("-0.", "-.") or "0"


def bar(baseline, long, look):
    """A bar from the common line: square where it begins, round where it ends."""
    end, top, r = short(START + max(long, 6)), short(baseline - THICK / 2), 5
    return (f'<path class="{look}" d="M{START} {top}H{short(float(end) - r)}q{r} 0 {r} {r}v{THICK - 2 * r}q0 {r} -{r} {r}H{START}Z"/>')


def picture(name, counted, rows, exact=False):
    """`rows` are names and numbers, Ramble's first. The line above them says what a bar counts and that a short one is better."""
    longest = max(value for _, value in rows)
    line, (_, after) = words(f"{counted}.", 2, 32, 28, 500)
    parts = [line, words(NUMBERS["better"], after + 12, 32, 28, 400, -0.01, "soft")[0]]
    top = 64
    for index, (who, value) in enumerate(rows):
        look, middle = "ink" if index == 0 else "soft", top + STEP * (index + .5)
        long = (WIDTH - START - ROOM) * value / longest
        parts += [words(who, 2, middle + 10.5, 30, 500 if index == 0 else 400, -0.015, look)[0],
                  bar(middle, long, "ink" if index == 0 else "bar"),
                  words(f"{value:.1f}" if exact else str(round(value)), START + max(long, 6) + 14, middle + 14, 40, 500, -0.035, look)[0]]
    height = top + STEP * len(rows) + 8
    parts.append(f'<path class="line" d="M{START} {top}V{height - 8}"/>')
    title = f"{counted}. " + ". ".join(f"{who}: {value:.1f}" for who, value in rows) + "."
    for look, end in (("light", ""), ("dark", "-night")):
        colour = {key: TOKENS["colour"][key][look] for key in ("ink", "secondary", "edge")}
        style = (f'.ink{{fill:{colour["ink"]}}}.soft{{fill:{colour["secondary"]}}}.bar{{fill:{OTHERS[look]}}}'
                 f'.line{{stroke:{colour["edge"]}}}')
        (OUT / f"{name}{end}.svg").write_text(
            f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {WIDTH} {height}" width="{WIDTH}" height="{height}" role="img">\n'
            f"<!-- Made by docs/numbers/draw.py -->\n<title>{title}</title>\n<style>{style}</style>\n" + "\n".join(parts) + "\n</svg>\n",
            encoding="utf-8")


OUT.mkdir(parents=True, exist_ok=True)
for name, test in NUMBERS["tests"].items():
    if "bars" in test:
        rows = [("Ramble", test["ramble"]), *((who, value) for who, _, value in test["bars"])]
        minute = test.get("unit") == "words a minute"
        picture(name, "Strangers' words in your text each minute" if minute else "Wrong words out of 100", rows, exact=max(value for _, value in rows) < 10)
picture("engine", "Milliseconds for ten seconds of speech", NUMBERS["engine"]["rows"])
