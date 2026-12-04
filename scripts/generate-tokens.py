#!/usr/bin/env python3
"""Writes the shared visual tokens into every platform.

macOS and the iPhone read Swift constants and the desktop app reads CSS custom
properties, so the same numbers have to exist more than once in the built
products. Typing them twice is what makes them drift; generating them means a
change to design/tokens.json reaches every platform, and check.sh fails if one
file no longer matches.

The Mac and the iPhone get the same names with their own values: a Mac view
asks for `Bauspiel.Size.control` and gets 28, an iPhone view gets 44.
"""
from __future__ import annotations

import json
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
TOKENS = ROOT / "design" / "tokens.json"
MAC_SWIFT = ROOT / "apps/macos/OpenRamble/UI/GlassTokens.swift"
IOS_SWIFT = ROOT / "apps/ios/OpenRamble/UI/GlassTokens.swift"
CSS = ROOT / "apps/desktop/ui/tokens.css"
ANDROID_KT = ROOT / "apps/android/app/src/main/java/com/waiwai/openramble/ui/theme/BauspielTokens.kt"

BANNER = "Generated from design/tokens.json by scripts/generate-tokens.py. Do not edit."

# The iPhone's Dynamic Type sizes at the default setting. A text-face role is the
# system font at its text style, so its size must be that style's own.
IOS_TEXT_STYLE_SIZE = {
    "largeTitle": 34, "title": 28, "title2": 22, "title3": 20, "headline": 17, "body": 17,
    "callout": 16, "subheadline": 15, "footnote": 13, "caption": 12, "caption2": 11,
}


def number(value: float) -> str:
    """Whole numbers without a trailing .0, so the output reads like a value."""
    value = round(float(value), 4)
    return str(int(value)) if value.is_integer() else repr(value)


def entries(group: dict) -> list[tuple[str, dict | float | list]]:
    return [(k, v) for k, v in group.items() if not k.startswith("$")]


def comment(value) -> str:
    text = value.get("$comment", "") if isinstance(value, dict) else ""
    return " ".join(text) if isinstance(text, list) else text


def kebab(name: str) -> str:
    """camelCase and digits to kebab-case: redRim -> red-rim, soft2 -> soft-2."""
    return re.sub(r"(?<=[a-z])(?=[A-Z0-9])", "-", name).lower()


def hex_literal(colour: str) -> str:
    return "0x" + colour.lstrip("#").upper()


def doc(text: str, indent: str) -> str:
    if not text:
        return ""
    text = text[0].upper() + text[1:]
    if not text.endswith((".", ":", "?")):
        text += "."
    return f"{indent}/// {text}\n"


# ------------------------------------------------------------------ Swift

def swift(tokens: dict, platform: str) -> str:
    mac = platform == "mac"
    kit, native, colour_type = ("AppKit", "NSPalette", "NSColor") if mac else ("UIKit", "UIPalette", "UIColor")
    out: list[str] = []
    w = out.append

    w(f"""import {kit}
import SwiftUI

/// Bauspiel: the visual language OpenRamble speaks on the {"Mac" if mac else "iPhone"}, the
/// {"iPhone" if mac else "Mac"}, Windows and Linux.
///
/// {BANNER}
///
/// The names are the same on every Apple platform and the values are this
/// platform's own: `Bauspiel.Size.control` is {tokens["size"][platform]["control"]} here.
enum Bauspiel {{
""")

    # grid
    w(doc(comment(tokens["grid"]), "    "))
    w(f"    static let grid: CGFloat = {number(tokens['grid']['value'])}\n\n")

    # colour
    w("""    /// One colour, one meaning: red is your voice, blue the app is working, green
    /// done, yellow the app needs you; they only ever fill a sign, and nothing is
    /// printed on red, green or blue. Everything else is ink. Each colour follows
    /// light, dark and Increase Contrast by itself.
    enum Palette {
""")
    for name, c in entries(tokens["colour"]):
        w(doc(comment(c), "        "))
        w(f"        static let {name} = Color({'nsColor' if mac else 'uiColor'}: {native}.{name})\n")
    w("    }\n\n")

    w(f"""    /// The same colours as `{colour_type}`, for drawing outside SwiftUI.
    enum {native} {{
""")
    for name, c in entries(tokens["colour"]):
        args = [hex_literal(c["light"]), f"dark: {hex_literal(c['dark'])}"]
        if "lightContrast" in c:
            args.append(f"lightContrast: {hex_literal(c['lightContrast'])}")
        if "darkContrast" in c:
            args.append(f"darkContrast: {hex_literal(c['darkContrast'])}")
        w(f"        static var {name}: {colour_type} {{ swatch({', '.join(args)}) }}\n")
    if mac:
        w("""
        private static func swatch(
            _ light: UInt32, dark: UInt32, lightContrast: UInt32? = nil, darkContrast: UInt32? = nil
        ) -> NSColor {
            NSColor(name: nil) { appearance in
                let names: [NSAppearance.Name] = [
                    .aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua,
                ]
                switch appearance.bestMatch(from: names) {
                case .darkAqua?: return rgb(dark)
                case .accessibilityHighContrastAqua?: return rgb(lightContrast ?? light)
                case .accessibilityHighContrastDarkAqua?: return rgb(darkContrast ?? dark)
                default: return rgb(light)
                }
            }
        }
""")
    else:
        w("""
        private static func swatch(
            _ light: UInt32, dark: UInt32, lightContrast: UInt32? = nil, darkContrast: UInt32? = nil
        ) -> UIColor {
            UIColor { traits in
                let contrast = traits.accessibilityContrast == .high
                if traits.userInterfaceStyle == .dark {
                    return rgb(contrast ? darkContrast ?? dark : dark)
                }
                return rgb(contrast ? lightContrast ?? light : light)
            }
        }
""")
    w(f"""
        private static func rgb(_ hex: UInt32) -> {colour_type} {{
            {colour_type}(
                {"srgbRed" if mac else "red"}: CGFloat((hex >> 16) & 0xFF) / 255,
                green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255,
                alpha: 1
            )
        }}
    }}

""")

    # radius
    w(f"    /// {tokens['radius']['$comment']}\n    enum Radius {{\n")
    for name, r in entries(tokens["radius"]):
        w(doc(comment(r), "        "))
        w(f"        static let {name}: CGFloat = {number(r['value'])}\n")
    w("    }\n\n")

    # line
    w(f"    /// {tokens['line']['$comment']}\n    enum Line {{\n")
    for name, l in entries(tokens["line"]):
        w(doc(comment(l), "        "))
        w(f"        static let {name}: CGFloat = {number(l['value'])}\n")
    w("    }\n\n")

    # size
    w(f"""    /// Points. A block is {tokens["size"][platform]["control"]} tall here. The record block's rim is 7% of
    /// the block, at least 2, and it is how far the block travels; stop is the
    /// same block squared at 6/7 the size.
    enum Size {{
""")
    for name, value in entries(tokens["size"][platform]):
        w(f"        static let {name}: CGFloat = {number(value)}\n")
    w("    }\n\n")

    # type
    faces = tokens["type"]["faces"]
    label = faces["label"]
    # A platform may set its words in the label face's own family: one family for the whole app.
    text = None if mac else faces["text"].get("iphone")
    text_faces = "" if text is None else f"""        /// {text["family"]} Light, the text face: one family for the app's words and the person's.
        static let textFace = "{text["postscript"]}"
        /// {text["family"]} Medium: the text face when Bold Text is on.
        static let textFaceBoldText = "{text["postscriptBoldText"]}"
"""
    intro = """    /// Two faces. The label face is the app talking: short, bold, lowercase
    /// labels and titles. The text face is the platform's own, for the person's
    /// words, the app's sentences and small facts.
""" if text is None else """    /// One family in two voices. The label face is the app talking: short,
    /// bold, lowercase labels and titles. The text face is the same family in
    /// Light, for the person's words, the app's sentences and small facts.
"""
    w(intro)
    w(f"""    enum Typography {{
        /// {label["family"]} Bold, the label face.
        static let labelFace = "{label["postscript"]}"
        /// {label["family"]} ExtraBold: the label face when Bold Text is on.
        static let labelFaceBoldText = "{label["postscriptBoldText"]}"
{text_faces}
        struct Role: Sendable {{
            enum Face: Sendable {{ case label, text }}

            let face: Face
            /// Points.
            let size: CGFloat
            /// Points, baseline to baseline.
            let lineHeight: CGFloat
            /// Letter spacing as a fraction of the size: `.tracking(size * tracking)`.
            let tracking: CGFloat
            /// Figures stand in columns, so a running number never shakes.
            let tabular: Bool
""")
    if not mac:
        w("""            /// The Dynamic Type style the role scales with.
            let textStyle: Font.TextStyle
""")
    if mac:
        body = """
            /// The font. `boldText` is `legibilityWeight == .bold`.
            func font(boldText: Bool = false) -> Font {
                let font: Font = switch face {
                case .label: .custom(boldText ? Typography.labelFaceBoldText : Typography.labelFace, size: size)
                case .text: .system(size: size)
                }
                return tabular ? font.monospacedDigit() : font
            }
"""
    else:
        body = """
            /// The font, scaled with Dynamic Type. `boldText` is
            /// `legibilityWeight == .bold`: the label face turns ExtraBold, and the
            /// text face BOLD_TEXT.
            func font(boldText: Bool = false) -> Font {
                let font: Font = switch face {
                case .label:
                    .custom(
                        boldText ? Typography.labelFaceBoldText : Typography.labelFace,
                        size: size, relativeTo: textStyle
                    )
                case .text:TEXT_CASE
                }
                return tabular ? font.monospacedDigit() : font
            }
""".replace("TEXT_CASE", " .system(textStyle)" if text is None else """
                    .custom(
                        boldText ? Typography.textFaceBoldText : Typography.textFace,
                        size: size, relativeTo: textStyle
                    )""").replace("BOLD_TEXT", "follows Bold Text by itself" if text is None else "turns Medium")
    w(body)
    w("        }\n\n")
    key = "mac" if mac else "iphone"
    for name, role in entries(tokens["type"]["roles"]):
        size, line, tracking = role[key]
        if not mac and role["face"] == "text" and IOS_TEXT_STYLE_SIZE[role["textStyle"]] != size:
            raise SystemExit(f"type role {name}: the iPhone's {role['textStyle']} is "
                             f"{IOS_TEXT_STYLE_SIZE[role['textStyle']]}, not {size}")
        args = [f"face: .{role['face']}", f"size: {number(size)}", f"lineHeight: {number(line)}",
                f"tracking: {number(tracking)}", f"tabular: {'true' if role.get('tabular') else 'false'}"]
        if not mac:
            args.append(f"textStyle: .{role['textStyle']}")
        w(doc(comment(role), "        "))
        w(f"        static let {name} = Role({', '.join(args)})\n")
    w("    }\n\n")

    # motion
    motion = tokens["motion"]
    curves = {k: v["value"] for k, v in entries(motion["curves"])}
    w("""    /// Short and physical: no single move is longer than 300 ms. Under Reduce
    /// Motion nothing travels: a press swaps the face to the rim colour, shapes
    /// cross-fade in `Seconds.crossFade`, and the writing dots pulse in place.
    enum Motion {
""")
    for name, d in entries(motion["durations"]):
        if "curve" not in d:
            continue
        c = curves[d["curve"]]
        w(doc(comment(d), "        "))
        w(f"        static let {name} = Animation.timingCurve("
          f"{', '.join(number(x) for x in c)}, duration: {number(d['ms'] / 1000)})\n")
    w("\n        /// Every duration, in seconds, for timers and for animations built by hand.\n")
    w("        enum Seconds {\n")
    for name, d in entries(motion["durations"]):
        w(f"            static let {name}: TimeInterval = {number(d['ms'] / 1000)}\n")
    w("        }\n\n")
    for group in ("distances", "scales"):
        for name, v in entries(motion[group]):
            w(doc(comment(v), "        "))
            w(f"        static let {name}: CGFloat = {number(v['value'])}\n")
    w("    }\n}\n")
    return "".join(out)


# ------------------------------------------------------------------ CSS

def css(tokens: dict) -> str:
    out: list[str] = []
    w = out.append
    colours = entries(tokens["colour"])
    label = tokens["type"]["faces"]["label"]

    w(f"""/* {BANNER}
 *
 * Bauspiel: the visual language OpenRamble speaks on Windows, Linux, the Mac
 * and the iPhone. Colours, radii and the press timings keep the names of the
 * specification's system.css, so its components port as they are written.
 * Sizes are Windows' by default; a root with the class `is-linux` takes Linux's.
 */

/* The label face: Geologica with its round forms on, Bold and, for heavier
   labels, ExtraBold. Bundled with the app; nothing is fetched. */
@font-face {{
  font-family: "{label["family"]}";
  src: url("fonts/{label["postscript"]}.woff2") format("woff2");
  font-weight: {label["weight"]};
  font-style: normal;
  font-display: block;
}}
@font-face {{
  font-family: "{label["family"]}";
  src: url("fonts/{label["postscriptBoldText"]}.woff2") format("woff2");
  font-weight: {label["boldTextWeight"]};
  font-style: normal;
  font-display: block;
}}

:root {{
  /* colour, light. One colour, one meaning: red your voice, blue working,
     green done, yellow needs you. They only ever fill a sign. */
""")
    for name, c in colours:
        w(f"  --{kebab(name)}: {c['light']};\n")
    w("  /* Increase Contrast swaps these in */\n")
    for name, c in colours:
        if "lightContrast" in c:
            w(f"  --{kebab(name)}-hc: {c['lightContrast']};\n")

    w("\n  /* radius, by the block's short side */\n")
    for name, r in entries(tokens["radius"]):
        w(f"  --{r['css']}: {number(r['value'])}px;\n")
    w(f"\n  --grid: {number(tokens['grid']['value'])}px;\n")

    w("\n  /* lines */\n")
    for name, l in entries(tokens["line"]):
        w(f"  --line-{kebab(name)}: {number(l['value'])}px;\n")

    w("\n  /* faces */\n")
    for face in ("label", "text"):
        f = tokens["type"]["faces"][face]
        w(f"  --{f['css']}: {f['stack']};\n")

    w("\n  /* type: `font: var(--t-label)` and `letter-spacing: var(--t-label-tracking)`.\n"
      "     rem, so text follows the system's text size. */\n")
    for name, role in entries(tokens["type"]["roles"]):
        size, line, tracking = role["desktop"]
        face = tokens["type"]["faces"][role["face"]]
        w(f"  --{role['css']}: {face['weight']} {number(size / 16)}rem/{number(line / size)} var(--{face['css']});\n")
        w(f"  --{role['css']}-tracking: {number(tracking)}em;\n")

    w("\n  /* size, Windows */\n")
    for name, value in entries(tokens["size"]["windows"]):
        w(f"  --size-{kebab(name)}: {number(value)}px;\n")

    motion = tokens["motion"]
    w("\n  /* motion */\n")
    for name, c in entries(motion["curves"]):
        w(f"  --{c['css']}: cubic-bezier({', '.join(number(x) for x in c['value'])});\n")
    for name, d in entries(motion["durations"]):
        w(f"  --{d['css']}: {number(d['ms'])}ms;\n")
    for group in ("distances", "scales"):
        for name, v in entries(motion[group]):
            unit = "px" if group == "distances" else ""
            w(f"  --{kebab(name)}: {number(v['value'])}{unit};\n")

    w("}\n")

    linux = [(n, v) for n, v in entries(tokens["size"]["linux"]) if tokens["size"]["windows"][n] != v]
    w("\n/* size, Linux: only what differs from Windows */\n:root.is-linux {\n")
    for name, value in linux:
        w(f"  --size-{kebab(name)}: {number(value)}px;\n")
    w("}\n")

    w("\n@media (prefers-color-scheme: dark) {\n  :root {\n")
    for name, c in colours:
        w(f"    --{kebab(name)}: {c['dark']};\n")
    for name, c in colours:
        if "darkContrast" in c:
            w(f"    --{kebab(name)}-hc: {c['darkContrast']};\n")
    w("  }\n}\n")

    w("\n/* Increase Contrast: the same meanings, darker in light and brighter in dark.\n"
      "   Every soft block also gains a var(--line-contrast-edge) edge in var(--edge). */\n"
      "@media (prefers-contrast: more) {\n  :root {\n")
    for name, c in colours:
        if "lightContrast" in c:
            w(f"    --{kebab(name)}: var(--{kebab(name)}-hc);\n")
    w("  }\n}\n")

    return "".join(out)


# ------------------------------------------------------------------ Kotlin (Android)

def kotlin_color(hex_str: str) -> str:
    return "Color(0xFF" + hex_str.lstrip("#").upper() + ")"


def kotlin(tokens: dict) -> str:
    out: list[str] = []
    w = out.append
    colours = entries(tokens["colour"])
    motion = tokens["motion"]
    curves = {k: v["value"] for k, v in entries(motion["curves"])}

    w(f"""package com.waiwai.openramble.ui.theme

import androidx.compose.animation.core.CubicBezierEasing
import androidx.compose.animation.core.Easing
import androidx.compose.runtime.Immutable
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.TextUnit
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

/**
 * Bauspiel: the visual language OpenRamble speaks on Android, iPhone, Mac, Windows and Linux.
 *
 * {BANNER}
 */
@Immutable
data class BauspielPalette(
""")
    for name, _ in colours:
        w(f"    val {name}: Color,\n")
    w(")\n\nobject Bauspiel {\n")

    w(f"    val grid: Dp = {number(tokens['grid']['value'])}.dp\n\n")

    for variant, label in (
        ("light", "LightPalette"),
        ("dark", "DarkPalette"),
        ("lightContrast", "LightContrastPalette"),
        ("darkContrast", "DarkContrastPalette"),
    ):
        fallback = "dark" if variant.startswith("dark") else "light"
        w(f"    val {label} = BauspielPalette(\n")
        for name, c in colours:
            hex_val = c.get(variant) or c[fallback]
            w(f"        {name} = {kotlin_color(hex_val)},\n")
        w("    )\n\n")

    w("    object Radius {\n")
    for name, r in entries(tokens["radius"]):
        w(f"        val {name}: Dp = {number(r['value'])}.dp\n")
    w("    }\n\n")

    w("    object Line {\n")
    for name, l in entries(tokens["line"]):
        w(f"        val {name}: Dp = {number(l['value'])}.dp\n")
    w("    }\n\n")

    w("    object Size {\n")
    for name, value in entries(tokens["size"]["iphone"]):
        w(f"        val {name}: Dp = {number(value)}.dp\n")
    w("    }\n\n")

    w("""    object Typography {
        enum class Face { Label, Text }

        @Immutable
        data class Role(
            val face: Face,
            val size: TextUnit,
            val lineHeight: TextUnit,
            val trackingRatio: Float,
            val tabular: Boolean,
        )

""")
    for name, role in entries(tokens["type"]["roles"]):
        size, line, tracking = role["iphone"]
        face_enum = "Face.Label" if role["face"] == "label" else "Face.Text"
        tab = "true" if role.get("tabular") else "false"
        w(
            f"        val {name} = Role({face_enum}, {number(size)}.sp, {number(line)}.sp, "
            f"{number(tracking)}f, {tab})\n"
        )
    w("    }\n\n")

    w("    object Motion {\n")
    w("        object Curves {\n")
    for name, val in curves.items():
        args = ", ".join(f"{number(x)}f" for x in val)
        w(f"            val {name}: Easing = CubicBezierEasing({args})\n")
    w("        }\n\n")
    w("        object Ms {\n")
    for name, d in entries(motion["durations"]):
        w(f"            const val {name}: Int = {int(d['ms'])}\n")
    w("        }\n\n")
    for name, v in entries(motion["distances"]):
        w(f"        val {name}: Dp = {number(v['value'])}.dp\n")
    for name, v in entries(motion["scales"]):
        w(f"        const val {name}: Float = {number(v['value'])}f\n")
    w("    }\n}\n")
    return "".join(out)


def main() -> int:
    tokens = json.loads(TOKENS.read_text())
    check = "--check" in sys.argv
    stale = []

    for path, rendered in (
        (MAC_SWIFT, swift(tokens, "mac")),
        (IOS_SWIFT, swift(tokens, "iphone")),
        (CSS, css(tokens)),
        (ANDROID_KT, kotlin(tokens)),
    ):
        current = path.read_text() if path.exists() else None
        if current == rendered:
            continue
        if check:
            stale.append(path.relative_to(ROOT))
        else:
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(rendered)
            print(f"wrote {path.relative_to(ROOT)}")

    if stale:
        print("These no longer match design/tokens.json:", file=sys.stderr)
        for path in stale:
            print(f"  {path}", file=sys.stderr)
        print("Run scripts/generate-tokens.py to bring them back.", file=sys.stderr)
        return 1
    if check:
        print("Every platform matches design/tokens.json.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
