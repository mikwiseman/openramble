"""Contract tests for the private inference cache."""
import tempfile
import unittest
from pathlib import Path

from decode import decode, parse_dump


class DecodeTests(unittest.TestCase):
    def test_silence_is_different_from_failure(self):
        rows = [Path("/a.wav")]
        self.assertEqual(parse_dump("a.wav\t\t\t\n", rows), [""])
        for bad in ["", "b.wav\t\t\t\n", "a.wav\tFAILED\n", "a.wav\tUNREADABLE\n",
                    "a.wav\tbad\n", "a.wav\t\t\t\na.wav\t\t\t\n"]:
            with self.subTest(bad=bad), self.assertRaises(ValueError):
                parse_dump(bad, rows)

    def test_cache_identity(self):
        with tempfile.TemporaryDirectory() as d:
            root = Path(d)
            engine, model = root / "engine", root / "model"
            engine.write_text('#!/bin/sh\nwhile read -r p; do printf "%s\\tword\\t\\t\\n" "${p##*/}"; done < "$3"\n')
            engine.chmod(0o700)
            model.write_text("model")
            audio = root / "a.wav"
            audio.write_text("content")
            rows = [{"id": "a", "path": str(audio)}]

            def run(beam=1):
                output, record = decode(rows, engine, model, root / "cache", beam)
                self.assertEqual(output[0]["text"], "word")
                return record["decoded"]

            self.assertEqual(run(), 1)
            self.assertEqual(run(), 0)
            audio.write_text("other")
            self.assertEqual(run(), 1)
            model.write_text("new model")
            self.assertEqual(run(), 1)
            engine.write_text(engine.read_text() + "\n")
            self.assertEqual(run(), 1)
            self.assertEqual(run(2), 1)

    def test_hebrew_pack_routes_only_hebrew_and_preserves_input_order(self):
        from decode import sha
        with tempfile.TemporaryDirectory() as work:
            root = Path(work)
            engine, main, hebrew = root / "cli", root / "main", root / "pack"
            engine.write_text('#!/bin/sh\nwhile read -r p; do printf "%s\\t%s\\t\\t\\n" "${p##*/}" "${2##*/}"; done < "$3"\n')
            engine.chmod(0o700)
            main.write_text("default")
            hebrew.write_text("hebrew")
            wav = root / "a.wav"
            wav.write_text("sample")
            rows = [dict(id=str(n), path=str(wav), language=lang) for n, lang in enumerate(("de", "he", "el"))]
            output, report = decode(rows, engine, main, root / "cache", hebrew_model=hebrew)
            self.assertEqual([r["text"] for r in output], ["main", "pack", "main"])
            self.assertEqual(report["hebrew_model"], sha(hebrew))
            self.assertEqual(report["decoded"], 2)
            plain, _ = decode(rows, engine, main, root / "cache")
            self.assertEqual([r["text"] for r in plain], ["main"] * 3)
