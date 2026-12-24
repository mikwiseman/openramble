"""Check the paint actually sent to every platform, including contrast overrides."""
import json
from pathlib import Path
import unittest
import re
import xml.etree.ElementTree as ET

TOKENS = json.loads((Path(__file__).resolve().parents[2] / "design/tokens.json").read_text())


def parse_rgba(value):
    if value.startswith("#"):
        r, g, b = bytes.fromhex(value[1:])
        return r, g, b, 1.0
    m = re.fullmatch(r"rgba?\(\s*([0-9]+)\s*,\s*([0-9]+)\s*,\s*([0-9]+)\s*(?:,\s*([0-9.]+)\s*)?\)", value.strip())
    assert m, f"unsupported colour {value}"
    return int(m[1]), int(m[2]), int(m[3]), float(m[4]) if m[4] is not None else 1.0


def blend(fg, bg):
    fr, fg_, fb, fa = fg
    br, bg_, bb, _ = bg
    return (fr * fa + br * (1 - fa), fg_ * fa + bg_ * (1 - fa), fb * fa + bb * (1 - fa), 1.0)


def luminance(value):
    rgb = parse_rgba(value)[:3] if isinstance(value, str) else value[:3]
    linear = (x / 255 / 12.92 if x / 255 <= .04045 else ((x / 255 + .055) / 1.055) ** 2.4 for x in rgb)
    return sum(c * weight for c, weight in zip(linear, (.2126, .7152, .0722)))


class PaperTests(unittest.TestCase):
    def test_contrast(self):
        for theme in ("light", "dark", "lightContrast", "darkContrast"):
            def rgba(name):
                role = TOKENS["colour"][name]
                return parse_rgba(role.get(theme, role[theme.removesuffix("Contrast")]))

            def check(fg, bg, minimum=4.5):
                lo, hi = sorted((luminance(rgba(fg)), luminance(bg if isinstance(bg, tuple) else rgba(bg))))
                self.assertGreaterEqual((hi + .05) / (lo + .05), minimum, f"{theme} {fg} on {bg}")

            for surface in ("page", "card", "soft", "ground", "sheet", "raised"):
                for label in ("ink", "secondary", "caption", "grey"):
                    check(label, surface)
                check("live", surface, 3)
                check("edge", surface, 3)
            for surface in ("soft2", "soft3"):
                check("secondary", surface)
            for base in ("ground", "sheet", "raised"):
                for overlay in ("well", "wellHi"):
                    composited = blend(rgba(overlay), rgba(base))
                    check("ink", composited)
                    check("secondary", composited)
                    check("live", composited, 3)
            for fill in ("ink", "ink2", "ink3"):
                check("onInk", fill)
            check("danger", "dangerTint")
            check("ink", "keyFace")
            check("onKeyEdge", "keyEdge")

    def test_press_and_release_stay_within_control(self):
        motion = TOKENS["motion"]
        self.assertLessEqual(motion["durations"]["press"]["ms"], 120)
        for curve in ("pressIn", "spring"):
            for value in motion["curves"][curve]["value"]:
                self.assertTrue(0 <= value <= 1, f"{curve} overshoots at {value}")

    def test_android_setup_copy(self):
        res = Path(__file__).resolve().parents[2] / "apps/android/app/src/main/res"
        def strings(path):
            return {v.get("name"): v.text for v in ET.parse(path).findall("string")
                    if v.get("translatable") != "false"}

        base = strings(res / "values/strings.xml")
        for path in sorted(res.glob("values*/strings.xml")):
            with self.subTest(locale=path.parent.name):
                words = strings(path)
                self.assertEqual(words.keys(), base.keys())
                for key, text in words.items():
                    self.assertTrue(text and text.strip(), key)
                    fmt = r"%[0-9]+\$[sd]"
                    self.assertEqual(sorted(re.findall(fmt, text)), sorted(re.findall(fmt, base[key])), key)
                # The wording and number of Android prompts differ between devices, so no
                # text about the keyboard names one of its buttons.
                for key, text in words.items():
                    if "keyboard" in key:
                        self.assertNotRegex(text, r"\bOK\b", key)

    def test_phone_capture_keeps_target(self):
        phone = TOKENS["size"]["iphone"]
        self.assertGreaterEqual(phone["target"], 44)
        self.assertEqual((phone["record"], phone["recordFace"]), (84, 64))

    def test_icon_cuts_and_new_signs_ship_everywhere(self):
        root = Path(__file__).resolve().parents[2]
        line_dir = root / "design/icons/signs/line"
        solid_dir = root / "design/icons/signs"
        self.assertEqual(len(list(line_dir.glob("*.svg"))), 102)
        for sign in ("voice-lock", "voice-lock-open", "eye", "eye-off", "history"):
            self.assertTrue((line_dir / f"{sign}.svg").exists(), f"missing line/{sign}.svg")
            self.assertTrue((solid_dir / f"{sign}.svg").exists(), f"missing solid {sign}.svg")

        # Mac ships line & solid cuts without the retired colour menu bar variants.
        mac_bauspiel = root / "apps/macos/OpenRamble/Assets.xcassets/Bauspiel"
        self.assertTrue((mac_bauspiel / "il-voice-lock.imageset").is_dir())
        self.assertTrue((mac_bauspiel / "ic-voice-lock-16.imageset").is_dir())
        self.assertTrue((mac_bauspiel / "il-eye.imageset").is_dir())
        self.assertFalse((root / "apps/macos/OpenRamble/Assets.xcassets/Marks/menubar-needs-colour.imageset").exists())
        self.assertFalse((root / "apps/macos/OpenRamble/Assets.xcassets/Marks/menubar-writing-colour.imageset").exists())

        # iOS ships line & solid cuts without unused mono state signs.
        ios_bauspiel = root / "apps/ios/OpenRamble/Assets.xcassets/Bauspiel"
        self.assertTrue((ios_bauspiel / "il-settings.imageset").is_dir())
        self.assertTrue((ios_bauspiel / "ic-voice-lock.imageset").is_dir())
        self.assertFalse((ios_bauspiel / "sg-done-mono.imageset").exists())

        # Android ships lock/unlock/voice plus both cuts of the new signs.
        android_res = root / "apps/android/app/src/main/res/drawable"
        for name in (
            "bs_ic_lock.xml", "bs_ic_unlock.xml", "bs_ic_voice.xml",
            "bs_ic_voice_lock.xml", "bs_il_voice_lock.xml",
            "bs_il_eye.xml", "bs_il_eye_off.xml", "bs_il_history.xml",
            "bs_ic_history.xml", "bs_il_microphone.xml", "bs_ic_microphone.xml",
        ):
            self.assertTrue((android_res / name).exists(), f"missing android {name}")

        # Desktop ships what its window and the floating block draw.
        desktop_icons = root / "apps/desktop/ui/icons"
        for name in (
            "il-home.svg", "il-words.svg", "il-settings.svg", "il-search.svg", "il-eye.svg", "il-eye-off.svg",
            "ic-play.svg", "ic-pause.svg", "ic-flag.svg", "sg-done.svg", "sg-need.svg",
        ):
            self.assertTrue((desktop_icons / name).exists(), f"missing desktop {name}")

    def test_six_status_marks_and_platform_app_icons(self):
        root = Path(__file__).resolve().parents[2]
        # Six distinct status marks on Mac and Desktop.
        mac_marks = root / "apps/macos/OpenRamble/Assets.xcassets/Marks"
        for name in ("ready", "turning-on", "listening", "recording", "writing", "needs"):
            self.assertTrue((mac_marks / f"menubar-{name}.imageset").is_dir(), f"missing mac menubar-{name}")
        tray_dir = root / "apps/desktop/src-tauri/icons/tray"
        for name in ("ready", "turning-on", "listening", "recording", "writing", "needs"):
            for px in (16, 20, 24, 32):
                for bar in ("light", "dark"):
                    self.assertTrue((tray_dir / f"{name}-{px}-{bar}.png").exists(), f"missing tray {name}-{px}-{bar}")

        # Linux hicolor PNGs, 16 px symbolic SVG, and multi-size Windows .ico.
        desktop_app_icons = root / "apps/desktop/src-tauri/icons"
        for name in ("32x32.png", "128x128.png", "128x128@2x.png", "icon.png", "icon.ico", "openramble-symbolic.svg"):
            self.assertTrue((desktop_app_icons / name).exists(), f"missing desktop icon {name}")

        # Android ships adaptive + monochrome vectors and drops legacy PNGs (minSdk 29).
        android_res = root / "apps/android/app/src/main/res"
        self.assertTrue((android_res / "drawable/ic_launcher_foreground.xml").exists())
        self.assertTrue((android_res / "drawable/ic_launcher_monochrome.xml").exists())
        for density in ("mdpi", "hdpi", "xhdpi", "xxhdpi", "xxxhdpi"):
            self.assertFalse((android_res / f"mipmap-{density}/ic_launcher.png").exists())
            self.assertFalse((android_res / f"mipmap-{density}/ic_launcher_round.png").exists())


if __name__ == "__main__":
    unittest.main()
