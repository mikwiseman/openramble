#!/usr/bin/env python3
"""Geologica Bauspiel: Bauspiel's label face, as two static fonts.

Geologica is a variable font with four axes. Bauspiel uses one place in it:
weight 700 (800 when the person turns on Bold Text), the round forms on
(CRSV 1: the single-storey a, built like the blocks, a circle and a bar), no
sharpness (SHRP 0) and upright (slnt 0). Static instances of exactly that are
smaller, render the same in every text engine, and need no variation settings
in any app. The source is shipped as two subsets, Latin and Cyrillic, so each
weight is instanced from both and merged into one file.

The family is renamed "Geologica Bauspiel" so it can never clash with a
Geologica the person has installed. The Open Font License allows modified
versions under the same licence; Geologica declares no Reserved Font Name.

    python3 design/fonts/make.py SOURCE_DIR OFL_TXT

SOURCE_DIR holds geologica-var-latin.woff2 and geologica-var-cyrillic.woff2
(Geologica 1.010, from the Google Fonts subsets); OFL_TXT is any copy of the
SIL Open Font License 1.1 text, whose body is used under Geologica's own
copyright line. Writes design/fonts/*.ttf and OFL.txt, the desktop UI's WOFF2
files and their OFL.txt, and licenses/Geologica-OFL.txt. Needs fontTools with
brotli.
"""
from __future__ import annotations

import copy
import pathlib
import sys
import tempfile

from fontTools import subset
from fontTools.merge import Merger
from fontTools.ttLib import TTFont
from fontTools.varLib import instancer

HERE = pathlib.Path(__file__).resolve().parent
ROOT = HERE.parent.parent
DESKTOP = ROOT / "apps/desktop/ui/fonts"
LICENSE = ROOT / "licenses/Geologica-OFL.txt"

FAMILY = "Geologica Bauspiel"
POSTSCRIPT = "GeologicaBauspiel"
VERSION = "1.010"
COPYRIGHT = "Copyright 2020 The Geologica Project Authors (https://github.com/googlefonts/geologica)"
OFL_DESCRIPTION = ("This Font Software is licensed under the SIL Open Font License, Version 1.1. "
                   "This license is available with a FAQ at: https://openfontlicense.org")
OFL_URL = "https://openfontlicense.org"
SUBSETS = ("geologica-var-latin.woff2", "geologica-var-cyrillic.woff2")
STYLES = {700: "Bold", 800: "ExtraBold"}
PLACE = {"CRSV": 1, "SHRP": 0, "slnt": 0}


def round_forms(font: TTFont) -> dict[str, str]:
    """The round forms are a required substitution (rvrn) in the variable font.

    Instancing keeps them as a substitution, and a text engine may skip rvrn in
    a static font, so each character is pointed straight at its round glyph,
    and the old glyph takes the round drawing too in case a later substitution
    lands on it. Returns what was replaced."""
    gsub = font["GSUB"].table
    mapping: dict[str, str] = {}
    for record in gsub.FeatureList.FeatureRecord:
        if record.FeatureTag != "rvrn":
            continue
        for index in record.Feature.LookupListIndex:
            for table in gsub.LookupList.Lookup[index].SubTable:
                table = getattr(table, "ExtSubTable", table)
                mapping.update(getattr(table, "mapping", None) or {})
    glyf, hmtx = font["glyf"], font["hmtx"]
    for plain, round_ in mapping.items():
        glyf[plain] = copy.deepcopy(glyf[round_])
        hmtx[plain] = hmtx[round_]
    for table in font["cmap"].tables:
        table.cmap = {code: mapping.get(name, name) for code, name in table.cmap.items()}
    return mapping


def instance(path: pathlib.Path, weight: int) -> tuple[TTFont, dict[str, str]]:
    font = TTFont(path)
    font.flavor = None
    static = instancer.instantiateVariableFont(font, {"wght": weight, **PLACE})
    return static, round_forms(static)


def build(source: pathlib.Path, weight: int) -> TTFont:
    style = STYLES[weight]
    with tempfile.TemporaryDirectory() as tmp:
        paths, stamps = [], None
        for name in SUBSETS:
            font, replaced = instance(source / name, weight)
            if "a" in font.getBestCmap().values() or "uni0430" in font.getBestCmap().values():
                raise SystemExit(f"{name}: the round a did not replace the plain one")
            if not replaced:
                raise SystemExit(f"{name}: no round forms found at CRSV 1")
            stamps = stamps or (font["head"].created, font["head"].modified)
            path = pathlib.Path(tmp) / name.replace(".woff2", ".ttf")
            font.save(path)
            paths.append(str(path))
        font = Merger().merge(paths)

    # The merge keeps both subsets' copies of the shared glyphs (space, digits,
    # punctuation); keep only what a character or a substitution reaches.
    options = subset.Options()
    options.layout_features = ["*"]
    options.name_IDs = ["*"]
    options.name_languages = ["*"]
    options.notdef_outline = True
    options.glyph_names = True
    options.recalc_timestamp = False
    subsetter = subset.Subsetter(options)
    subsetter.populate(unicodes=font.getBestCmap().keys())
    subsetter.subset(font)

    for tag in ("STAT", "fvar", "avar", "gvar", "HVAR", "MVAR", "cvar"):
        if tag in font:
            del font[tag]

    # Names: Bold is the family's bold; ExtraBold stands alone as a regular, so
    # each picks by name and by weight in every app.
    bold = style == "Bold"
    ps = f"{POSTSCRIPT}-{style}"
    names = {
        0: COPYRIGHT,
        1: FAMILY if bold else f"{FAMILY} {style}",
        2: "Bold" if bold else "Regular",
        3: f"{VERSION};OPENRAMBLE;{ps}",
        4: f"{FAMILY} {style}",
        5: f"Version {VERSION}; static wght {weight} CRSV 1 SHRP 0 slnt 0, Latin and Cyrillic",
        6: ps,
        13: OFL_DESCRIPTION,
        14: OFL_URL,
    }
    if not bold:
        names.update({16: FAMILY, 17: style})
    table = font["name"]
    table.names = []
    for name_id, value in names.items():
        table.setName(value, name_id, 3, 1, 0x409)

    os2 = font["OS/2"]
    os2.usWeightClass = weight
    os2.fsSelection = (os2.fsSelection & ~0b1100001) | (1 << 5 if bold else 1 << 6)
    font["head"].macStyle = 1 if bold else 0
    font["head"].created, font["head"].modified = stamps
    font["post"].italicAngle = 0
    font.recalcTimestamp = False
    return font


def main() -> int:
    if len(sys.argv) != 3:
        print(__doc__.split("\n\n")[-2], file=sys.stderr)
        return 2
    source, ofl = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2])
    body = ofl.read_text().split("\n", 1)[1]           # everything after the original copyright line
    if "SIL OPEN FONT LICENSE Version 1.1" not in body:
        raise SystemExit(f"{ofl} is not the Open Font License 1.1")
    licence = COPYRIGHT + "\n" + body

    DESKTOP.mkdir(parents=True, exist_ok=True)
    for weight, style in STYLES.items():
        font = build(source, weight)
        ttf = HERE / f"{POSTSCRIPT}-{style}.ttf"
        font.save(ttf)
        font.flavor = "woff2"
        font.save(DESKTOP / f"{POSTSCRIPT}-{style}.woff2")
        print(f"wrote {ttf.relative_to(ROOT)} and its WOFF2 ({len(font.getGlyphOrder())} glyphs)")
    for path in (HERE / "OFL.txt", DESKTOP / "OFL.txt", LICENSE):
        path.write_text(licence)
        print(f"wrote {path.relative_to(ROOT)}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
