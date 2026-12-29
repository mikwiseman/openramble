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


def said(test):
    """What a picture says to somebody who can't see it."""
    rows = [("Ramble", test["ramble"]), *((who, value) for who, _, value in test["bars"])]
    exact = max(value for _, value in rows) < 10
    counted = "Strangers' words in your text each minute" if "unit" in test else "Wrong words out of 100"
    return f"{counted}: " + ", ".join(f"{who} {value:.1f}" if exact else f"{who} {shown(value)}" for who, value in rows) + "."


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
        for name, test in NUMBERS["tests"].items():
            if "bars" in test:
                self.assertIn(f'<img alt="{said(test)}" src="images/numbers/{name}.svg"', page)
        for name in ("talk-over", "silent-cafe", "english-spanish"):
            self.assertIn(f'<img alt="{said(NUMBERS["tests"][name])}" src="docs/images/numbers/{name}.svg"', readme)
        tests, voice = NUMBERS["tests"], NUMBERS["cocktail"]
        self.assertIn(f"takes {voice['size']} on your disk. Ramble's takes {voice['ramble-size']}.", readme)
        self.assertIn(f"{voice['size']} large", page)
        cafe, quiet, russian = tests["cafe"], tests["quiet"], tests["talk-over-russian"]
        self.assertIn(f"gets {shown(cafe['other'])} words of 100 wrong, and Ramble {shown(cafe['ramble'])}. In a quiet room it's {quiet['other']:.1f} and {quiet['ramble']:.1f}.", readme)
        self.assertIn(f"Ramble gets {shown(russian['ramble'])} words of 100 wrong. It beats all ten others, and the best of them gets {shown(russian['other'])} wrong.", readme)
        self.assertEqual(russian["others"], 10)
        self.assertIn(f"GigaAM gets {shown(tests['cafe-russian']['other'])} wrong in the café and Ramble {shown(tests['cafe-russian']['ramble'])}, and in a quiet room it's {tests['quiet-russian']['other']:.1f} and 5.1.", readme)
        # Eleven others, and three of them stand in the picture.
        self.assertEqual(tests["silent-cafe"]["others"] + 1 - len(tests["silent-cafe"]["bars"]), 8)
        self.assertIn("Ramble also beats the eight models that aren't shown here.", readme)
        for other in ("english-spanish", "english-russian", "english-german", "english-french", "silent-cafe", "talk-over-russian"):
            self.assertLess(tests[other]["ramble"], tests[other]["other"])  # "Ramble wins", "Ramble beats".
        self.assertGreater(tests["talk-over"]["other"] / tests["talk-over"]["ramble"], 4)
        languages = page.split("### You switch between two languages")[1].split("\n### ")[0]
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

    def test_every_bar_is_the_number_in_the_results(self):
        """The best of the others is always shown, they stand from the best to the worst, and of two models of a company the better one."""
        for name, test in NUMBERS["tests"].items():
            if "bars" not in test:
                continue
            with self.subTest(test=name):
                columns = {}
                for path in {test["from"], NUMBERS["apple"]["from"]}:
                    for row in read(path).splitlines():
                        if row.startswith("| Suite"):
                            head = [cell.strip().removesuffix(" (Profile OFF)") for cell in row.split("|")]
                        elif re.match(rf"\| `{re.escape(test['row'])}`", row):
                            columns |= {title: float(cell) for title, cell in zip(head, row.split("|")) if re.fullmatch(r"\s*[\d.]+\s*", cell)}
                for who, column, value in test["bars"]:
                    self.assertEqual(value, columns[column], who)
                    sisters = {"OpenAI Whisper": "Whisper turbo|Whisper large-v3|Whisper-v3-turbo", "Nvidia Parakeet": "Parakeet v3|Parakeet Ultra",
                               "GigaAM": "GigaAM v4|GigaAM Multilingual v2", "Apple's speech model": "DictationTranscriber|SpeechTranscriber"}.get(who, re.escape(column))
                    self.assertEqual(value, min(columns[title] for title in columns if re.fullmatch(sisters, title)), who)
                values = [value for *_, value in test["bars"]]
                self.assertEqual(values, sorted(values))
                self.assertIn(test["other"], values)
                self.assertEqual("cocktail" in test and test["cocktail"] in values, "cocktail" in test)

    def test_the_pictures_are_drawn_from_these_numbers(self):
        rows = {name: [("Ramble", test["ramble"]), *((who, value) for who, _, value in test["bars"])] for name, test in NUMBERS["tests"].items() if "bars" in test}
        rows["engine"] = NUMBERS["engine"]["rows"]
        self.assertEqual({path.name for path in PICTURES.iterdir()}, {f"{name}{look}.svg" for name in rows for look in ("", "-night")})
        for name, bars in rows.items():
            for look in ("", "-night"):
                with self.subTest(picture=name + look):
                    picture = (PICTURES / f"{name}{look}.svg").read_text(encoding="utf-8")
                    self.assertIn(". ".join(f"{who}: {value:.1f}" for who, value in bars) + ".</title>", picture)
                    # A bar runs from the common line to where its round end begins, five short of its length.
                    start = float(re.search(r'class="line" d="M(\d+) ', picture)[1])
                    long = [float(end) + 5 - start for end in re.findall(rf"M{start:.0f} [\d.]+H([\d.]+)q5 0", picture)]
                    self.assertEqual(len(long), len(bars))
                    most = max(value for _, value in bars)
                    for (who, value), length in zip(bars, long):
                        self.assertAlmostEqual(length / max(long), value / most, delta=0.001, msg=who)


if __name__ == "__main__":
    unittest.main()
