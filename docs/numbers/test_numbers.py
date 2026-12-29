"""A number that Ramble shows in public is the one that was measured: docs/numbers/numbers.json, the results, the README and docs/benchmarks.md agree."""
import json
from pathlib import Path
import re
import unittest

ROOT = Path(__file__).resolve().parents[2]
NUMBERS = json.loads((ROOT / "docs/numbers/numbers.json").read_text(encoding="utf-8"))
PICTURES = ROOT / "docs/images/numbers"


def read(path):
    return (ROOT / path).read_text(encoding="utf-8")


def line(path, start):
    return next(row for row in read(path).splitlines() if re.match(rf"\| (\*\*)?`?{re.escape(start)}\b", row))


def shown(value):
    return str(round(value))


def measured(value):
    """As a page of results writes it: with two decimals, or as the number came."""
    return rf"(?<![\d.])({re.escape(f'{value:.2f}')}|{re.escape(str(value))})(?![\d.]*\d)"


class NumbersTests(unittest.TestCase):
    def test_every_number_stands_in_its_results(self):
        for name, test in NUMBERS["tests"].items():
            with self.subTest(test=name):
                self.assertRegex(line(test["from"], test["row"]), measured(test["ramble"]))
                self.assertRegex(line(test.get("other-from", test["from"]), test["row"]), measured(test["other"]))
                if "cocktail" in test:
                    self.assertRegex(line(test["from"], test["row"]), measured(test["cocktail"]))
        board = read(NUMBERS["engine"]["from"])
        for _, milliseconds in NUMBERS["engine"]["rows"]:
            self.assertRegex(board, rf"(?<![\d.]){milliseconds}(?![\d])")

    def test_no_other_model_in_the_same_line_is_better_than_the_one_named_best(self):
        """The columns after Ramble's own two or four are the other models; its older versions stand among them, last."""
        for name, test in NUMBERS["tests"].items():
            with self.subTest(test=name):
                head = next(row for row in read(test["from"]).splitlines() if row.startswith("| Suite") and row.count("|") == line(test["from"], test["row"]).count("|"))
                cells = zip(head.split("|"), line(test["from"], test["row"]).split("|"))
                others = [float(cell) for title, cell in cells
                          if re.search(r"Cohere|TheStage|Whisper|Parakeet|Qwen|GigaAM|Cocktail", title) and re.fullmatch(r"\s*[\d.]+\s*", cell)]
                self.assertGreaterEqual(len(others), 3)
                if "cocktail" in test:  # It has a row of its own beside the best of the rest.
                    others.remove(test["cocktail"])
                self.assertLessEqual(test["other"], min(others) + 0.005)

    def test_no_model_in_the_table_of_all_others_is_better_either(self):
        matrix = "research/crowded-rooms-2026-12/results/rivals-9-sealed-matrix.md"
        head = [cell.strip() for cell in next(row for row in read(matrix).splitlines() if row.startswith("| Suite")).split("|")]
        looked = 0
        for name, test in NUMBERS["tests"].items():
            if not re.search(rf"^\| `{test['row']}`", read(matrix), re.M):
                continue  # The meeting room and the music are tests of their own, with fewer models.
            with self.subTest(test=name):
                cells = [cell.strip(" *") for cell in line(matrix, test["row"]).split("|")]
                others = [float(cell) for title, cell in zip(head, cells) if re.fullmatch(r"PK-.*|Wh-.*|TheWh|Qwen3|Cohere2", title)]
                self.assertEqual(len(others), 7)
                self.assertLessEqual(test["other"], min(others) + 0.005)
                looked += 1
        self.assertGreaterEqual(looked, 10)

    def test_the_readme_and_the_page_of_tests_show_these_numbers(self):
        readme, page = read("README.md"), read("docs/benchmarks.md")
        tables = readme.replace("**", "")
        for name, title in (("talk-over", "Somebody talks over you"), ("pause", "You stop to think, and others keep talking"),
                            ("meeting-room", "Two people talk at once in a meeting room"), ("english-spanish", "You mix English and Spanish"),
                            ("english-russian", "You mix English and Russian"), ("talk-over-russian", "Somebody talks over you in Russian"),
                            ("silent", "You say nothing, and somebody near you talks"), ("silent-russian", "The same, when both of you speak Russian"),
                            ("silent-cafe", "You say nothing in a loud café")):
            test = NUMBERS["tests"][name]
            voice = shown(test["cocktail"]) if "cocktail" in test else "–"
            self.assertIn(f"| {title} | {shown(test['ramble'])} | {voice} | {shown(test['other'])} |", tables, name)
        for text in (readme, page):
            self.assertIn(NUMBERS["cocktail"]["size"], text)
        cafe, quiet = NUMBERS["tests"]["cafe"], NUMBERS["tests"]["quiet"]
        self.assertIn(f"gets {shown(cafe['other'])} words of 100 wrong, and Ramble {shown(cafe['ramble'])}", readme)
        self.assertIn(f"{quiet['other']:.1f} and {quiet['ramble']:.1f}", readme)
        languages = page.split("### You mix two languages")[1].split("\n### ")[0]
        for name, title in (("english-spanish", "English and Spanish"), ("english-russian", "English and Russian"), ("english-german", "English and German"),
                            ("english-french", "English and French"), ("english-russian-greek", "English, Russian and Greek")):
            ours, others = re.search(rf"\| {title} \| \*\*([\d.]+)\*\* \| ([\d.]+), ", languages).groups()
            self.assertAlmostEqual(float(ours), NUMBERS["tests"][name]["ramble"], delta=0.0501, msg=name)
            self.assertAlmostEqual(float(others), NUMBERS["tests"][name]["other"], delta=0.0501 if "." in others else 0.5, msg=name)
        sounds = NUMBERS["tests"]["sounds"]
        self.assertIn(f"writes {shown(sounds['ramble'])} words for 100 recordings, and the best of the others, {sounds['who']}, writes {shown(sounds['other'])}.", page)
        for text in (readme, page):
            for _, milliseconds in NUMBERS["engine"]["rows"]:
                self.assertRegex(text, rf"(?<!\d){round(milliseconds)}(?!\d)")

    def test_apple_stands_beside_ramble_with_the_better_of_its_two_models(self):
        apple = NUMBERS["apple"]
        results, page = read(apple["from"]), read("docs/benchmarks.md")
        table = page.split("## Apple's speech models")[1].split("\n## ")[0]
        for name, row in apple["tests"].items():
            with self.subTest(test=name):
                test = NUMBERS["tests"][name]
                cells = [cell.strip() for cell in next(x for x in results.splitlines() if x.startswith(f"| `{test['row']}`")).split("|")]
                models = {who: float(cell) for who, cell in (("DictationTranscriber", cells[2]), ("SpeechTranscriber", cells[4])) if cell}
                self.assertEqual(row["apple"], min(models.values()))
                self.assertEqual(row["apple"], models[row["who"]])
                self.assertEqual([float(cell) for cell in cells[6:9]], [row["apple"], test["ramble"], row["off"]])
                self.assertRegex(line(test["from"], test["row"]), measured(row["off"]))
                self.assertLessEqual(test["other"], row["apple"])  # Apple's models are among the others.
                write = lambda value: f"{value:.1f}" if value < 10 and row["apple"] < 10 else shown(value)
                self.assertRegex(table, rf"\| (\*\*)?{re.escape(write(test['ramble']))}(\*\*)? \| {re.escape(write(row['off']))} \| {re.escape(write(row['apple']))} \|")
        self.assertIn("This isn't the microphone key", table)
        readme = read("README.md")
        self.assertIn(f"the better of the two gets {shown(apple['tests']['talk-over']['apple'])} words of 100 wrong. In a quiet room it's {apple['tests']['quiet']['apple']:.1f}.", readme)

    def test_the_pictures_are_drawn_from_these_numbers(self):
        drawn = {name for name, test in NUMBERS["tests"].items() if test.get("drawn")} | {"engine"}
        self.assertEqual({path.name for path in PICTURES.iterdir()}, {f"{name}{look}.svg" for name in drawn for look in ("", "-night")})
        for name in drawn - {"engine"}:
            test = NUMBERS["tests"][name]
            for look in ("", "-night"):
                picture = (PICTURES / f"{name}{look}.svg").read_text(encoding="utf-8")
                title = re.search(r"<title>(.*)</title>", picture)[1]
                strokes = [red.count("M") for red in re.findall(r'<path class="red" d="([^"]*)"', picture)]
                figures = [test["ramble"], *([test["cocktail"]] if "cocktail" in test else []), test["other"]]
                self.assertEqual(strokes, [round(figure) for figure in figures], name)
                self.assertIn(f"{test['ramble']:.1f} ", title)
                self.assertIn(f"{test['who']}: {test['other']:.1f}.", title)
                self.assertEqual(f"{NUMBERS['cocktail']['name']}, {NUMBERS['cocktail']['size']}: {test.get('cocktail', 0):.1f}." in title, "cocktail" in test)


if __name__ == "__main__":
    unittest.main()
