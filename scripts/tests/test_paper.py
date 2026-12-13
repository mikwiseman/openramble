"""Check the paint actually sent to every platform, including contrast overrides."""
import json
from pathlib import Path
import unittest

TOKENS = json.loads((Path(__file__).resolve().parents[2] / "design/tokens.json").read_text())


def luminance(value):
    rgb = (x / 255 for x in bytes.fromhex(value[1:]))
    linear = (x / 12.92 if x <= .04045 else ((x + .055) / 1.055) ** 2.4 for x in rgb)
    return sum(c * weight for c, weight in zip(linear, (.2126, .7152, .0722)))


class PaperTests(unittest.TestCase):
    def test_contrast(self):
        for theme in ("light", "dark", "lightContrast", "darkContrast"):
            def check(fg, bg, minimum=4.5):
                def paint(name):
                    role = TOKENS["colour"][name]
                    return luminance(role.get(theme, role[theme.removesuffix("Contrast")]))

                lo, hi = sorted((paint(fg), paint(bg)))
                self.assertGreaterEqual((hi + .05) / (lo + .05), minimum, f"{theme} {fg} on {bg}")

            for surface in ("page", "card", "soft"):
                for label in ("ink", "secondary", "caption", "grey"):
                    check(label, surface)
                check("live", surface, 3)
                check("edge", surface, 3)
            for surface in ("soft2", "soft3"):
                check("secondary", surface)
            for fill in ("ink", "ink2", "ink3"):
                check("onInk", fill)
            check("danger", "dangerTint")
            check("onYellow", "yellow")
            check("ink", "keyFace")
            check("onKeyEdge", "keyEdge")

    def test_press_and_release_stay_within_control(self):
        motion = TOKENS["motion"]
        self.assertLessEqual(motion["durations"]["press"]["ms"], 120)
        for curve in ("pressIn", "spring"):
            for value in motion["curves"][curve]["value"]:
                self.assertTrue(0 <= value <= 1, f"{curve} overshoots at {value}")

    def test_phone_capture_keeps_target(self):
        phone = TOKENS["size"]["iphone"]
        self.assertGreaterEqual(phone["target"], 44)
        self.assertEqual((phone["record"], phone["recordFace"]), (84, 64))


if __name__ == "__main__":
    unittest.main()
