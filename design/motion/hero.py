"""The headline of the README's picture as outlines, because a picture on GitHub may load no font.

    python3 design/motion/hero.py > design/motion/hero-words.svg     (needs fontTools)

hero.mjs puts them into docs/images. Run it only when the words change.
"""

import sys
from pathlib import Path

from fontTools.pens.svgPathPen import SVGPathPen
from fontTools.pens.transformPen import TransformPen
from fontTools.ttLib import TTFont
from fontTools.varLib.instancer import instantiateVariableFont

FONT = Path(__file__).parents[1] / "fonts/Onest.ttf"
# words, weight, size, letter spacing in em, middle, baseline, class
LINES = [
    ("Ramble", 500, 26, 0, 619, 48, "ink"),
    ("Think out loud.", 500, 76, -0.035, 600, 138, "ink"),
    ("Even in a noisy room.", 400, 34, -0.015, 600, 192, "soft"),
]


def outline(words, weight, size, spacing, middle, baseline, name):
    font = instantiateVariableFont(TTFont(FONT), {"wght": weight})
    glyphs, names = font.getGlyphSet(), font.getBestCmap()
    scale = size / font["head"].unitsPerEm
    steps = [glyphs[names[ord(letter)]].width * scale + spacing * size for letter in words]
    x = middle - (sum(steps) - spacing * size) / 2
    pen = SVGPathPen(glyphs, ntos=lambda number: f"{number:.1f}".rstrip("0").rstrip("."))
    for letter, step in zip(words, steps):
        glyphs[names[ord(letter)]].draw(TransformPen(pen, (scale, 0, 0, -scale, x, baseline)))
        x += step
    return f'<path class="{name}" d="{pen.getCommands()}"/>'


sys.stdout.write("\n".join(outline(*line) for line in LINES) + "\n")
