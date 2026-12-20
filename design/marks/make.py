#!/usr/bin/env python3
"""Reed app artwork, menu bar images and system tray images.

The Apple projects consume Paper.icon directly. Run on a Mac with Xcode,
Pillow and rsvg-convert to refresh the other clients from the same artwork.
"""
from io import BytesIO
import json
from pathlib import Path
import subprocess
import tempfile
import xml.etree.ElementTree as ET

from PIL import Image

HERE = Path(__file__).resolve().parent
APPS = HERE.parents[1] / "apps"
DOCUMENT = HERE.parent / "Paper.icon"
PALETTE = json.loads((HERE.parent / "tokens.json").read_text())["colour"]
MAC = APPS / "macos/OpenRamble/Assets.xcassets/Marks"
DESKTOP = APPS / "desktop/src-tauri/icons"
ANDROID = APPS / "android/app/src/main/res"


def render(document, width):
    png = subprocess.check_output(["rsvg-convert", "-w", str(width)], input=document.encode())
    return Image.open(BytesIO(png)).convert("RGBA")


def menu_and_tray():
    states = (
        ("ready", "mark-ready.svg", False),
        ("turning-on", "mark-turning-on.svg", False),
        ("listening", "mark-listening.svg", True),
        ("recording", "mark-recording.svg", True),
        ("writing", "mark-writing.svg", False),
        ("needs", "mark-needs-you.svg", False),
    )
    for state, filename, live_red in states:
        svg = (HERE / "states" / filename).read_text()

        def artwork(look):
            colour = PALETTE["live"][look] if live_red else PALETTE["ink"][look]
            return svg.replace("currentColor", colour).replace(
                'fill="red"', f'fill="{PALETTE["live"][look]}"')

        for scale in (1, 2):
            def menu(name, suffix, source):
                image = Image.new("RGBA", (18 * scale, 16 * scale))
                image.alpha_composite(render(source, 16 * scale), (scale, 0))
                image.save(MAC / f"{name}.imageset/{name}{suffix}@{scale}x.png")

            if not live_red:
                menu("menubar-" + state, "", svg.replace("currentColor", "#000000"))
            else:
                for look, suffix in (("light", ""), ("dark", "-dark")):
                    menu("menubar-" + state, suffix, artwork(look))
        for look in ("light", "dark"):
            for px in (16, 20, 24, 32):
                render(artwork(look), px).save(DESKTOP / f"tray/{state}-{px}-{look}.png")

    (DESKTOP / "openramble-symbolic.svg").write_text(
        (HERE / "states/mark-ready.svg").read_text()
    )


def vector(path, width, body):
    path.write_text(
        '<vector xmlns:android="http://schemas.android.com/apk/res/android"\n'
        f'    android:width="{width}dp" android:height="{width}dp"\n'
        f'    android:viewportWidth="{width}" android:viewportHeight="{width}">\n'
        f'    {body}\n</vector>\n'
    )


def launcher_layers():
    return [ET.parse(DOCUMENT / f"Assets/{name}.svg").getroot()[0].attrib
            for name in ("reed", "dot")]


def android():
    drawable = ANDROID / "drawable"
    # Center the art cleanly inside Android's 66dp adaptive safe circle.
    for variant in ("foreground", "monochrome"):
        shapes = []
        for layer in launcher_layers():
            color = layer["fill"] if variant == "foreground" else "#000000"
            shapes.append(f'        <path android:pathData="{layer["d"]}" android:fillColor="{color}"/>')
        vector(drawable / f"ic_launcher_{variant}.xml", 108,
               '<group android:translateX="23.31" android:translateY="25.33" '
               'android:scaleX="0.056" android:scaleY="0.056">\n'
               + "\n".join(shapes) + '\n    </group>')
    (ANDROID / "values/ic_launcher_background.xml").write_text(
        '<?xml version="1.0" encoding="utf-8"?>\n<resources>\n'
        '    <color name="ic_launcher_background">#FFCD29</color>\n</resources>\n')
    paths = ET.parse(HERE / "states/mark-ready.svg").getroot()
    def contour(p):
        if p.tag.endswith("circle"):
            x, y, r = (float(p.attrib[k]) for k in ("cx", "cy", "r"))
            return f"M{x-r:g} {y:g}a{r:g} {r:g} 0 1 0 {2*r:g} 0a{r:g} {r:g} 0 1 0 {-2*r:g} 0Z"
        return p.attrib["d"]
    strokes = "\n".join(f'        <path android:pathData="{contour(p)}" android:fillColor="#FFFFFFFF"/>'
                        for p in paths)
    vector(drawable / "ic_stat_openramble.xml", 24,
           '<group android:translateX="4" android:translateY="4">\n' + strokes + "\n    </group>")


def export_icons():
    xcode = Path(subprocess.check_output(["xcode-select", "-p"], text=True).strip()).parent
    tool = xcode / "Applications/Icon Composer.app/Contents/Executables/ictool"
    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp) / "app.png"
        subprocess.run([tool, DOCUMENT, "--export-image", "--output-file", path,
                        "--platform", "iOS", "--rendition", "Default",
                        "--width", "1024", "--height", "1024", "--scale", "1"], check=True)
        tile = Image.open(path).convert("RGBA")

    def scaled(px):
        return tile.resize((px, px), Image.Resampling.LANCZOS)

    scaled(32).save(DESKTOP / "32x32.png")
    scaled(128).save(DESKTOP / "128x128.png")
    scaled(256).save(DESKTOP / "128x128@2x.png")
    scaled(512).save(DESKTOP / "icon.png")
    scaled(32).save(DESKTOP / "tray.png")
    scaled(256).save(DESKTOP / "icon.ico", sizes=[(px, px) for px in (16, 24, 32, 48, 64, 256)])
    # Play masks a full square. The plugin supplies its own rounded contour.
    background = json.loads((DOCUMENT / "icon.json").read_text())["fill-specializations"][0]["value"]
    top, bottom = [srgb_hex(stop) for stop in background["linear-gradient"]]
    tide = ET.parse(DOCUMENT / "Assets/tide.svg").getroot()[0].attrib["d"]
    paths = "\n".join(f'  <path d="{layer["d"]}" fill="{layer["fill"]}"/>' for layer in launcher_layers())

    def logo(radius):
        return f'''<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">
  <defs>
    <linearGradient id="gold" x2="0" y2="1">
      <stop stop-color="{top}"/>
      <stop offset="1" stop-color="{bottom}"/>
    </linearGradient>
  </defs>
  <clipPath id="tile"><rect width="1024" height="1024" rx="{radius}"/></clipPath>
  <rect width="1024" height="1024" rx="{radius}" fill="url(#gold)"/>
  <path d="{tide}" fill="white" opacity=".14" clip-path="url(#tile)"/>
{paths}
</svg>
'''

    (APPS.parent / "plugins/openramble/assets/logo.svg").write_text(logo(232))
    render(logo(0), 512).convert("RGB").save(APPS / "android/store/play-icon-512.png")


def srgb_hex(stop):
    channels = stop.removeprefix("srgb:").split(",")[:3]
    return "#" + "".join(f"{round(float(channel) * 255):02X}" for channel in channels)


if __name__ == "__main__":
    menu_and_tray()
    android()
    export_icons()
