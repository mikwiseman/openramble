import importlib.util
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / "check-long-functions.py"
spec = importlib.util.spec_from_file_location("check_long_functions", SCRIPT)
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)


def measured(text):
    return {f.name: (f.lines, f.awaits) for f in module.functions(text)}


class LongFunctions(unittest.TestCase):
    def test_lines_and_awaits_are_counted(self):
        self.assertEqual(
            measured("struct A {\n    func one() async {\n        await a()\n        await b(await c())\n    }\n    let d = 1\n}\n"),
            {"one": (4, 3)},
        )

    def test_a_function_inside_counts_for_itself(self):
        text = (
            "    private func outer() async -> Int? {\n"
            "        func inner() async {\n"
            "            await a()\n"
            "        }\n"
            "        await inner()\n"
            "    }\n"
        )
        self.assertEqual(measured(text), {"inner": (3, 1), "outer": (3, 1)})

    def test_a_closing_brace_of_a_block_ends_nothing(self):
        text = "    func one() async {\n        if a {\n            await b()\n        }\n        await c()\n    }\n"
        self.assertEqual(measured(text), {"one": (6, 2)})

    def test_a_head_over_several_lines(self):
        text = "    static func one(\n        a: Int\n    ) async {\n        await b()\n    }\n    func two() {\n    }\n"
        self.assertEqual(measured(text), {"one": (5, 1), "two": (2, 0)})

    def test_protocols_and_one_line_bodies(self):
        text = "protocol P {\n    func one() async\n    func two() async\n}\nfunc three() async { await a() }\nfunc four() async {\n    await b()\n}\n"
        self.assertEqual(measured(text)["three"], (1, 1))
        self.assertEqual(measured(text)["four"], (3, 1))

    def test_comments_wait_for_nothing(self):
        self.assertEqual(measured("func one() async {\n    // await a()\n}\n"), {"one": (3, 0)})

    def test_the_function_of_0_71_was_too_long(self):
        body = "".join("    let a%d = 0\n" % i for i in range(1766)) + "    await b()\n" * 207
        (only,) = module.functions("func finalize() async {\n" + body + "}\n")
        self.assertGreater(only.work, module.LIMIT)


if __name__ == "__main__":
    unittest.main()
