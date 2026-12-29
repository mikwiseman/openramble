"""Draws the numbers on GitHub as reeds: one reed is one word, and a wrong word has fallen.

    python3 docs/numbers/draw.py     (needs fontTools)

It writes docs/images/numbers, light and dark. A picture on GitHub may load no font, so its words are outlines.
The numbers stand in numbers.json, and only there. Run it again when one of them changes.
"""

import json
import math
import random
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
COUNT = {3: "three", 7: "seven", 8: "eight", 9: "nine", 10: "ten"}
LEFT, RIGHT = 6, 22  # room at both ends of a row: the reeds lean to the right, and none is cut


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


def reed(x, foot, height, lean, wide, ear):
    """One reed, wide at the foot and thin at the tip, bent by `lean` radians like the ones in the app."""
    at = lambda angle, part: (x + math.sin(angle) * height * part, foot - math.cos(angle) * height * part)
    (bx, by), (tx, ty) = at(lean * 0.22, 0.56), at(lean, 1)
    half = wide / 2
    s = short
    path = (f"M{s(x - half)} {s(foot)}Q{s(bx - half * .8)} {s(by)} {s(tx - .3)} {s(ty)}h.6"
            f"Q{s(bx + half * .8)} {s(by)} {s(x + half)} {s(foot)}Z")
    if ear:
        head = math.atan2(ty - by, tx - bx)
        long, thick = 7.2, wide * 0.95
        cx, cy = tx - math.cos(head) * long * .6, ty - math.sin(head) * long * .6
        ax, ay = math.cos(head) * long, math.sin(head) * long
        # A curve reaches half as far as the point that pulls it.
        px, py = -math.sin(head) * thick * 2, math.cos(head) * thick * 2
        path += (f"M{s(cx - ax)} {s(cy - ay)}Q{s(cx + px)} {s(cy + py)} {s(cx + ax)} {s(cy + ay)}"
                 f"Q{s(cx - px)} {s(cy - py)} {s(cx - ax)} {s(cy - ay)}Z")
    return path


def spread(some, of, dice):
    """`some` places out of `of`: one in each equal part, so that they are neither in step nor in a heap."""
    if some > of / 2:
        return set(range(of)) - spread(of - some, of, dice)
    part = of / some if some else 0
    return {min(of - 1, int((index + dice.uniform(.15, .85)) * part)) for index in range(some)}


def row(foot, tall, places, standing, fallen, seed, look="ink"):
    """A row of reeds on its ground. Every place holds a reed that stands, one that has fallen, or none."""
    dice = random.Random(seed)
    step = (WIDTH - LEFT - RIGHT) / places
    wide = min(3.6, step * .44)
    ink, red = [], []
    for place in range(places):
        x = LEFT + step * (place + .5)
        high, lean, ear = tall * dice.uniform(.62, 1), dice.uniform(.02, .3), dice.random() < .13
        if place in fallen:
            red.append(reed(x, foot, min(46, tall * .6), dice.uniform(.95, 1.15), wide * 1.15, False))
        elif place in standing:
            ink.append(reed(x, foot, high, lean, wide, ear))
    ground = f'<path class="ground" d="M0 {short(foot + .5)}H{WIDTH}"/>'
    return ground + (f'<path class="{look}" d="{"".join(ink)}"/>' if ink else "") + (f'<path class="red" d="{"".join(red)}"/>' if red else "")


def picture(name, title, height, parts):
    for look, end in (("light", ""), ("dark", "-night")):
        colour = {key: TOKENS["colour"][key][look] for key in ("ink", "secondary", "divider")}
        style = (f'.ink{{fill:{colour["ink"]}}}.soft{{fill:{colour["secondary"]}}}.red{{fill:{TOKENS["brand"]["dot"][look]}}}'
                 f'.ground{{stroke:{colour["divider"]}}}')
        (OUT / f"{name}{end}.svg").write_text(
            f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {WIDTH} {height}" width="{WIDTH}" height="{height}" role="img">\n'
            f"<!-- Made by docs/numbers/draw.py -->\n<title>{title}</title>\n<style>{style}</style>\n" + "\n".join(parts) + "\n</svg>\n",
            encoding="utf-8")


def pair(name, test):
    """Ramble and the best of the others, and between them the one model that can follow a voice, too."""
    minute = test.get("unit") == "words a minute"
    figures = [("Ramble", test["ramble"]), (f"Best of {COUNT[test['others']]} others", test["other"])]
    if "cocktail" in test:
        figures[0] = (f"Ramble, {NUMBERS['cocktail']['ramble-size']}", test["ramble"])
        figures.insert(1, (f"{NUMBERS['cocktail']['name']}, {NUMBERS['cocktail']['size']}", test["cocktail"]))
    small = max(value for _, value in figures) < 10 and round(figures[0][1]) + 1 >= round(figures[-1][1])
    places = round(max(value for _, value in figures)) if minute else 100
    unit = "of their words a minute" if minute else "of 100 words wrong"
    tall = 40 if minute else 84
    parts, top = [], 0
    for index, (who, value) in enumerate(figures):
        shown = f"{value:.1f}" if small else str(round(value))
        baseline = top + 58
        after, (start, _) = words(unit, WIDTH - 2, baseline, 30, 500, look="ink", end=True)
        number, _ = words(shown, start - 10, baseline, 74, 500, -0.045, end=True)
        parts += [words(who, 2, baseline, 30, 500, look="ink" if index == 0 else "soft")[0], number, after]
        many, seed = round(value), f"{name}{(index > 0) + (0 < index < len(figures) - 1)}"  # The best of the others keeps its own reeds.
        fallen = set(range(many)) if minute else spread(many, 100, random.Random(seed))
        assert len(fallen) == many, (name, who)
        foot = baseline + 26 + tall
        parts.append(row(foot, tall, places, set() if minute else set(range(100)), fallen, seed))
        top = foot + 30
    line = "Each stroke is one of their words that got into your text." if minute else NUMBERS["one-word"]
    parts.append(words(line, 2, top + 26, 25, 400, -0.01, "soft")[0])
    best = figures.pop()
    title = f"{figures[0][0]}: {figures[0][1]:.1f} {unit}. " + "".join(f"{who}: {value:.1f}. " for who, value in figures[1:]) + f"{best[0]}, {test['who']}: {best[1]:.1f}."
    picture(name, title, top + 36, parts)


def engine():
    """How long four engines need for the same speech: one reed is one millisecond."""
    rows = NUMBERS["engine"]["rows"]
    places = round(max(value for _, value in rows))
    parts, top = [], 0
    for index, (who, value) in enumerate(rows):
        baseline, look = top + 46, "ink" if index == 0 else "soft"
        after, (start, _) = words("ms", WIDTH - 2, baseline, 26, 500, look=look, end=True)
        parts += [words(who, 2, baseline, 28, 500, look=look)[0], after,
                  words(str(round(value)), start - 9, baseline, 50, 500, -0.045, look, end=True)[0]]
        foot = baseline + 18 + 46
        parts.append(row(foot, 46, places, set(range(round(value))), set(), f"engine{index}", look))
        top = foot + 14
    parts.append(words("Each stroke is one millisecond.", 2, top + 30, 25, 400, -0.01, "soft")[0])
    picture("engine", ". ".join(f"{who}: {value:.0f} milliseconds" for who, value in rows) + ".", top + 40, parts)


OUT.mkdir(parents=True, exist_ok=True)
for name, test in NUMBERS["tests"].items():
    if test.get("drawn"):
        pair(name, test)
engine()
