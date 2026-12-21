#!/usr/bin/env python3
"""Build native and web assets from the Reed Solid and Reed Line drawings."""
import json
from pathlib import Path
import shutil
import xml.etree.ElementTree as ET

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
APPS = ROOT / "apps"
RES = APPS / "android/app/src/main/res"
TOKENS = json.loads((HERE.parent / "tokens.json").read_text())["colour"]
INFO = {"author": "xcode", "version": 1}

# Canonical tool names -> drawing stem under design/icons/signs/ (solid)
# and design/icons/signs/line/ (line).
TOOLS = {
    "back": "back", "camera": "camera", "close": "close", "copy": "copy",
    "delete": "trash", "device": "device", "download": "download", "edit": "edit",
    "export": "external", "eye": "eye", "eye-off": "eye-off", "file": "note",
    "folder": "folder", "forward": "right", "history": "history", "info": "info",
    "keep": "pin", "key": "keyboard", "meeting": "people", "microphone": "mic",
    "more": "more", "open": "down", "paste": "paste", "pause": "pause",
    "play": "play", "screen": "screen", "search": "search", "settings": "sliders",
    "share": "share", "snippets": "snippets", "sound": "speaker",
    "voice-lock": "voice-lock", "voice-lock-open": "voice-lock-open",
    "words": "book",
}

MIRRORED = {"back", "right", "undo", "return", "backspace", "arrow-left", "arrow-right"}

# Per-platform icon exports (only icons actually drawn by each client).
# Format: (line_names, solid_24_names, solid_16_names)
MAC_TOOLS = """
    access advance again alert app archive arrow-down arrow-right back bolt
    call camera camera-off captions chat check checklist clear close code copy
    delete device download ear edit export eye eye-off file film find folder
    forward globe headphones help history info keep key meeting mic-off
    microphone more open paste pause play plus power record return rewind
    screen search send settings share shield snippets sort sound space spark
    sync terminal text touch undo unlock user verified voice voice-lock
    voice-lock-open wand words
""".split()

MAC_SOLID = """
    alert check clear close copy download eye eye-off history meeting
    microphone pause play record screen settings shield user verified voice
    voice-lock voice-lock-open
""".split()

IOS_LINE = """
    action arrow-left arrow-right backspace check close copy delete device
    download edit export eye eye-off file folder forward globe history info
    key list lock mail meeting microphone more pause phone play qr return
    search settings share snippets sound spark switch text undo voice
    voice-lock voice-lock-open words
""".split()

IOS_SOLID_24 = """
    action backspace check close copy delete device download edit export eye
    eye-off file folder forward globe history info key list lock mail meeting
    microphone more pause phone play qr return search settings share snippets
    sound spark switch text undo voice voice-lock voice-lock-open words
""".split()

IOS_SOLID_16 = """
    arrow-left arrow-right check close forward history lock microphone
    voice-lock voice-lock-open
""".split()

ANDROID_LINE = """
    back check close copy delete device download edit eye eye-off file folder
    forward globe history info key lock meeting microphone more pause play
    record search settings share snippets sound spark unlock voice voice-lock
    voice-lock-open words
""".split()

ANDROID_SOLID_24 = """
    backspace check close copy delete forward globe history lock microphone
    record return undo unlock voice voice-lock voice-lock-open
""".split()

ANDROID_SOLID_16 = """
    close forward voice-lock voice-lock-open
""".split()

DESKTOP_LINE = """
    back check close copy delete device download edit eye eye-off folder
    forward globe history info key meeting microphone more paste record
    search settings share snippets voice voice-lock voice-lock-open words
""".split()

DESKTOP_SOLID_24 = """
    history microphone settings voice-lock voice-lock-open
""".split()

DESKTOP_SOLID_16 = """
    back close copy delete device download eye eye-off folder forward globe
    history info key meeting microphone paste record search settings snippets
    voice-lock voice-lock-open words
""".split()

STATES = {
    "sky": "mark-listening",
    "dots": "mark-writing",
    "need": "alert",
    "done": "check",
    "rec": "record",
    "stop": "stop",
}


def source_for(tool_name):
    return TOOLS.get(tool_name, tool_name)


def drawing(source, size, cut="solid"):
    if cut == "line":
        path = HERE / "signs/line" / (source + ".svg")
    else:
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


class OutputTracker:
    def __init__(self):
        self.macos = set()
        self.ios = set()
        self.android_light = set()
        self.android_dark = set()
        self.desktop = set()

    def write(self, name, source, size, cut="solid", role=None, platforms=()):
        asset = f"{name}-16" if size == 16 else name
        svg = drawing(source, size, cut=cut)
        web = svg.replace("currentColor", f'var(--{role},{TOKENS[role]["light"]})') if role else svg

        if "desktop" in platforms:
            filename = asset + ".svg"
            (APPS / "desktop/ui/icons" / filename).write_text(web)
            self.desktop.add(filename)

        files, images = {}, []
        for theme, suffix in (("light", ""), ("dark", "-dark"), ("lightContrast", "-contrast"),
                              ("darkContrast", "-dark-contrast")):
            palette = TOKENS[role] if role else {"light": "#000000"}
            if theme not in palette:
                continue
            rendered = svg.replace("currentColor", palette[theme])
            filename = asset + suffix + ".svg"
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
                xml_name = "bs_" + asset.replace("-", "_") + ".xml"
                folder = RES / ("drawable-night" if theme == "dark" else "drawable")
                (folder / xml_name).write_text(android(rendered, source in MIRRORED))
                if theme == "dark":
                    self.android_dark.add(xml_name)
                else:
                    self.android_light.add(xml_name)

        props = {"preserves-vector-representation": True, "template-rendering-intent": "original" if role else "template"}
        for platform in ("macos", "ios"):
            if platform not in platforms:
                continue
            imageset = asset + ".imageset"
            folder = APPS / platform / "OpenRamble/Assets.xcassets/Bauspiel" / imageset
            folder.mkdir(exist_ok=True)
            for old in folder.glob(asset + "*.svg"):
                if old.name not in files:
                    old.unlink()
            for filename, rendered in files.items():
                (folder / filename).write_text(rendered)
            data = {"images": images, "info": INFO, "properties": props}
            (folder / "Contents.json").write_text(json.dumps(data, indent=2) + "\n")
            if platform == "macos":
                self.macos.add(imageset)
            else:
                self.ios.add(imageset)

    def prune(self):
        for platform, keep in (("macos", self.macos), ("ios", self.ios)):
            base = APPS / platform / "OpenRamble/Assets.xcassets/Bauspiel"
            for item in list(base.iterdir()):
                if item.name.endswith(".imageset") and item.name not in keep:
                    shutil.rmtree(item)
        for folder, keep in ((RES / "drawable", self.android_light), (RES / "drawable-night", self.android_dark)):
            if not folder.exists():
                continue
            for item in list(folder.glob("bs_*.xml")):
                if item.name not in keep:
                    item.unlink()
        desktop_dir = APPS / "desktop/ui/icons"
        for item in list(desktop_dir.glob("*.svg")):
            if item.name not in self.desktop:
                item.unlink()


def build():
    out = OutputTracker()

    # Brand mark
    out.write("brand", "mark-ready", 24, platforms=("macos", "ios", "android", "desktop"))

    # macOS: line cut for every tool (16 & 24), solid cut for chips/state/overlays
    for tool in MAC_TOOLS:
        src = source_for(tool)
        for size in (16, 24):
            out.write("il-" + tool, src, size, cut="line", platforms=("macos",))
    for tool in MAC_SOLID:
        src = source_for(tool)
        for size in (16, 24):
            out.write("ic-" + tool, src, size, cut="solid", platforms=("macos",))

    # iOS: line cut (24) for toolbars/settings/lists, solid cut for tabs/chips/keyboard
    for tool in IOS_LINE:
        out.write("il-" + tool, source_for(tool), 24, cut="line", platforms=("ios",))
    for tool in IOS_SOLID_24:
        out.write("ic-" + tool, source_for(tool), 24, cut="solid", platforms=("ios",))
    for tool in IOS_SOLID_16:
        out.write("ic-" + tool, source_for(tool), 16, cut="solid", platforms=("ios",))

    # Android: line cut (24dp), solid cut (24dp + compact 16dp)
    for tool in ANDROID_LINE:
        out.write("il-" + tool, source_for(tool), 24, cut="line", platforms=("android",))
    for tool in ANDROID_SOLID_24:
        out.write("ic-" + tool, source_for(tool), 24, cut="solid", platforms=("android",))
    for tool in ANDROID_SOLID_16:
        out.write("ic-" + tool, source_for(tool), 16, cut="solid", platforms=("android",))

    # Desktop: line cut (24 & 16), solid cut (24 for selected rail & chips, 16 for compact)
    for tool in DESKTOP_LINE:
        src = source_for(tool)
        for size in (16, 24):
            out.write("il-" + tool, src, size, cut="line", platforms=("desktop",))
    for tool in DESKTOP_SOLID_24:
        out.write("ic-" + tool, source_for(tool), 24, cut="solid", platforms=("desktop",))
    for tool in DESKTOP_SOLID_16:
        out.write("ic-" + tool, source_for(tool), 16, cut="solid", platforms=("desktop",))

    # State signs (only where actually used)
    for name, src in STATES.items():
        role = "live" if name in ("sky", "stop") else "ink"
        for size in (16, 24):
            out.write("sg-" + name, src, size, role=role, platforms=("macos", "ios"))
            out.write("sg-" + name + "-mono", src, size, platforms=("macos", "ios"))
        out.write("sg-" + name, src, 24, role=role, platforms=("android",))
    out.write("sg-done", STATES["done"], 16, role="ink", platforms=("android", "desktop"))
    out.write("sg-done", STATES["done"], 24, role="ink", platforms=("desktop",))
    out.write("sg-need", STATES["need"], 24, role="ink", platforms=("desktop",))
    out.write("sg-dots-mono", STATES["dots"], 24, platforms=("desktop",))
    out.write("sg-rec", STATES["rec"], 24, role="ink", platforms=("desktop",))
    out.write("sg-stop", STATES["stop"], 24, role="live", platforms=("desktop",))

    out.prune()
    print(
        f"Built assets: macos={len(out.macos)} ios={len(out.ios)} "
        f"android={len(out.android_light)}+{len(out.android_dark)} desktop={len(out.desktop)}"
    )


if __name__ == "__main__":
    build()
