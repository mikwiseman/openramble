#!/usr/bin/env python3
"""Build native and web assets from the Reed drawings and meter poses."""
import json
from pathlib import Path
import xml.etree.ElementTree as ET

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
APPS = ROOT / "apps"
RES = APPS / "android/app/src/main/res"
TOKENS = json.loads((HERE.parent / "tokens.json").read_text())["colour"]
INFO = {"author": "xcode", "version": 1}
# Keep the resource identifiers already used in UI code and localization.
TOOLS = {
    "back": "back", "camera": "camera", "close": "close", "copy": "copy",
    "delete": "trash", "device": "device", "download": "download", "edit": "edit",
    "export": "external", "file": "note", "folder": "folder", "forward": "right",
    "history": "clock", "info": "info", "keep": "pin", "key": "keyboard",
    "meeting": "people", "microphone": "mic", "more": "more", "open": "down",
    "paste": "paste", "pause": "pause", "play": "play", "screen": "screen",
    "search": "search", "settings": "sliders", "share": "share", "snippets": "snippets",
    "sound": "speaker", "words": "book",
}
# Additional tools only ship in the clients that use them.
EXTRA = {
    "macos": """
        access advance again alert app archive arrow-down arrow-left arrow-right bolt
        call camera-off captions chat check checklist circle clear code ear film find
        globe headphones help mic-off phone plus power record return
        rewind send shield sort space spark sync terminal text touch undo unlock user
        verified voice wand
    """.split(),
    "ios": """
        action arrow-left arrow-right backspace check globe list lock mail phone qr
        return spark switch text undo voice
    """.split(),
    "android": ["backspace", "globe", "return", "undo"],
}
STATES = {"sky": "mark-listening", "dots": "mark-writing", "need": "alert",
          "done": "check", "rec": "record", "stop": "stop"}


def drawing(source, size):
    path = (HERE.parent / "marks/states" if source.startswith("mark-") else HERE / "signs") / (source + ".svg")
    compact = path.parent / "compact" / path.name
    if size == 16 and compact.exists():
        path = compact
    svg = path.read_text().strip()
    width = svg.split('width="')[1].split('"')[0]
    return svg.replace(f'width="{width}" height="{width}"', f'width="{size}" height="{size}"') + "\n"


def path_data(node):
    """The signs use just three primitives. Android accepts paths directly."""
    if node.tag.endswith("path"):
        return node.attrib["d"]
    a = {key: float(value) for key, value in node.attrib.items()
         if key in ("cx", "cy", "r", "x", "y", "width", "height", "rx")}
    if node.tag.endswith("circle"):
        x, y, radius = a["cx"], a["cy"], a["r"]
        return (f"M{x-radius} {y}a{radius} {radius} 0 1 0 {2*radius} 0"
                f"a{radius} {radius} 0 1 0 {-2*radius} 0Z")
    if not node.tag.endswith("rect"):
        raise ValueError(node.tag)
    r = a.get("rx", 0)
    x, y, w, h = a["x"], a["y"], a["width"], a["height"]
    return (f"M{x+r} {y}H{x+w-r}a{r} {r} 0 0 1 {r} {r}V{y+h-r}"
            f"a{r} {r} 0 0 1 {-r} {r}H{x+r}a{r} {r} 0 0 1 {-r} {-r}"
            f"V{y+r}a{r} {r} 0 0 1 {r} {-r}Z")


def android(svg, mirror):
    root = ET.fromstring(svg)
    size = root.attrib["height"]
    dim = root.attrib["viewBox"].split()[-1]
    flip = ' android:autoMirrored="true"' if mirror else ""
    lines = ['<vector xmlns:android="http://schemas.android.com/apk/res/android"',
             f'    android:width="{size}dp" android:height="{size}dp"',
             f'    android:viewportWidth="{dim}" android:viewportHeight="{dim}"{flip}>']
    for node in root:
        style = {**root.attrib, **node.attrib}
        line = f'    <path android:pathData="{path_data(node)}"'
        if style.get("fill-rule") == "evenodd":
            line += ' android:fillType="evenOdd"'
        if style.get("fill", "none") != "none":
            line += f' android:fillColor="{style["fill"]}"'
            if "opacity" in node.attrib:
                line += f' android:fillAlpha="{node.attrib["opacity"]}"'
        if style.get("stroke", "none") != "none":
            line += (f' android:strokeColor="{style["stroke"]}" android:strokeWidth="{style["stroke-width"]}"'
                     ' android:strokeLineCap="round" android:strokeLineJoin="round"')
        lines.append(line + "/>")
    return "\n".join(lines) + "\n</vector>\n"


def write(name, source, size, role=None, platforms=("macos", "ios", "android", "desktop")):
    if size == 16:
        name += "-16"
    svg = drawing(source, size)
    if role:
        web = svg.replace("currentColor", f'var(--{role},{TOKENS[role]["light"]})')
    else:
        web = svg
    if "desktop" in platforms:
        (APPS / "desktop/ui/icons" / (name + ".svg")).write_text(web)
    files, images = {}, []
    for theme, suffix in (("light", ""), ("dark", "-dark"), ("lightContrast", "-contrast"),
                          ("darkContrast", "-dark-contrast")):
        palette = TOKENS[role] if role else {"light": "#000000"}
        if theme not in palette:
            continue
        rendered = svg.replace("currentColor", palette[theme])
        filename = name + suffix + ".svg"
        files[filename] = rendered
        appearances = []
        if theme.startswith("dark"):
            appearances.append({"appearance": "luminosity", "value": "dark"})
        if theme.endswith("Contrast"):
            appearances.append({"appearance": "contrast", "value": "high"})
        entry = {"filename": filename, "idiom": "universal"}
        if appearances:
            entry = {"appearances": appearances, **entry}
        images.append(entry)
        if "android" in platforms and theme in ("light", "dark"):
            folder = RES / ("drawable-night" if theme == "dark" else "drawable")
            file = folder / ("bs_" + name.replace("-", "_") + ".xml")
            file.write_text(android(rendered, source in ("back", "right", "undo", "return", "backspace")))
    props = {"preserves-vector-representation": True, "template-rendering-intent": "original" if role else "template"}
    for platform in ("macos", "ios"):
        if platform not in platforms:
            continue
        folder = APPS / platform / "OpenRamble/Assets.xcassets/Bauspiel" / (name + ".imageset")
        folder.mkdir(exist_ok=True)
        for old in folder.glob(name + "*.svg"):
            if old.name not in files:
                old.unlink()
        for filename, rendered in files.items():
            (folder / filename).write_text(rendered)
        data = {"images": images, "info": INFO, "properties": props}
        (folder / "Contents.json").write_text(json.dumps(data, indent=2) + "\n")


if __name__ == "__main__":
    write("brand", "mark-ready", 24)
    for size in (16, 24):
        for name, source in TOOLS.items():
            write("ic-" + name, source, size)
        for platform, sources in EXTRA.items():
            for source in sources:
                write("ic-" + source, source, size, platforms=(platform,))
        for name, source in STATES.items():
            write("sg-" + name, source, size, "live" if name in ("sky", "stop") else "ink")
            write("sg-" + name + "-mono", source, size)
