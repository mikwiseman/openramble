"""ru-mixed-gate on small label folders made here: which clips enter the gate, what it writes, and
how a model is scored on it. No model runs and no real audio is read.

    python3 label/test_mixed_gate.py
"""
from __future__ import annotations

import json
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

import mixed_gate  # noqa: E402


def rows(items) -> str:
    return "".join(json.dumps(item, ensure_ascii=False) + "\n" for item in items)


class Gate(unittest.TestCase):
    def test_the_words_all_three_models_wrote(self):
        self.assertEqual(mixed_gate.shared_words("Пиши в WhatsApp или в Telegram.", "Пиши в WhatsApp или в телеграм.",
                                                 "Пиши в WhatsApp или в Telegram."), ["WhatsApp"])
        self.assertEqual(mixed_gate.shared_words("Через Wi-Fi.", "Через Wi-Fi.", "Через Wi-Fi."), ["Wi", "Fi"])
        self.assertEqual(mixed_gate.shared_words("Витамин C и iPhone.", "Витамин C и iPhone.", "Витамин C и iPhone."), ["iPhone"])
        self.assertEqual(mixed_gate.shared_words("Сайт lastpass.com", "Сайт lastpass.com", "Сайт lastpass.com"), [])
        self.assertEqual(mixed_gate.shared_words("Google и Google.", "Google.", "Google и Google."), ["Google"])

    def test_scoring_counts_the_words_kept_in_latin_letters(self):
        gate = [{"id": "a", "english": ["WhatsApp", "iPhone"]}, {"id": "b", "english": ["Google"]}, {"id": "c", "english": ["Wi", "Fi"]}]
        texts = {"a": "Пиши в whatsapp с айфона.", "b": "Открой Google.", "c": "Через вай фай."}
        result = mixed_gate.score(gate, texts)
        self.assertEqual((result["english_words"], result["kept_in_latin_letters"]), (5, 2))
        self.assertAlmostEqual(result["share_kept"], 0.4)
        self.assertAlmostEqual(result["clips_that_kept_all"], 1 / 3)
        self.assertEqual(mixed_gate.score(gate, {"b": "Открой гугл."})["clips_missing"], 2)

    def test_build_writes_the_gate_the_held_out_videos_and_the_clip_list(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            labels = root / "labels"
            labels.mkdir()
            (root / "a.wav").write_bytes(b"RIFF")
            clip = lambda name, video, plain, e2e: {  # noqa: E731
                "id": name, "path": str(root / "a.wav"), "duration": 4.0, "plain": plain, "e2e": e2e,
                "original_audio_id": video, "file": "yodas-granary/data/ru100/ast/00000000.parquet"}
            (labels / "labels.jsonl").write_text(rows([
                clip("ru100_1", "Yvideo1", "пиши в ватсап", "Пиши в WhatsApp."),
                clip("ru100_2", "Yvideo1", "открой гугл", "Открой Google."),
                clip("ru100_3", "Yvideo2", "это был хороший день", "Это был хороший день."),
                clip("ru100_4", "Yvideo3", "зайди в телеграм", "Зайди в Telegram.")]))
            (labels / "ultra.jsonl").write_text(rows([
                {"id": "ru100_1", "text": "Пиши в WhatsApp."}, {"id": "ru100_2", "text": "Открой Google."},
                {"id": "ru100_3", "text": "Это был хороший день."}, {"id": "ru100_4", "text": "Зайди в телеграм."}]))
            (labels / "check.jsonl").write_text(rows([
                {"id": "ru100_1", "text": "Пиши в WhatsApp."}, {"id": "ru100_2", "text": "Открой Google."},
                {"id": "ru100_3", "text": "Это был хороший день."}, {"id": "ru100_4", "text": "Зайди в Telegram."}]))
            summary = mixed_gate.build([labels], 10, root / "sets", root / "held" / "videos.txt", root / "gates" / "clips.jsonl")
            gate = json.loads((root / "sets" / "ru-mixed-gate.json").read_text())
            self.assertEqual([c["id"] for c in gate], ["ru100_1", "ru100_2"])      # Telegram has two votes of three
            self.assertEqual(gate[0]["english"], ["WhatsApp"])
            self.assertEqual(gate[0]["reference"], "Пиши в WhatsApp.")
            self.assertEqual({"language", "path", "reference", "id"} - set(gate[0]), set())
            self.assertTrue(Path(gate[0]["path"]).exists())
            held = (root / "held" / "videos.txt").read_text().splitlines()
            self.assertEqual([line for line in held if not line.startswith("#")], ["Yvideo1"])
            listed = [json.loads(line) for line in (root / "gates" / "clips.jsonl").read_text().splitlines()]
            self.assertEqual(listed[1], {"id": "ru100_2", "video": "Yvideo1", "english": ["Google"],
                                         "file": "yodas-granary/data/ru100/ast/00000000.parquet"})
            self.assertEqual((summary["gate_clips"], summary["videos"], summary["english_words"]), (2, 1, 2))
            one = mixed_gate.build([labels], 1, root / "sets", root / "held" / "videos.txt", root / "gates" / "clips.jsonl")
            self.assertEqual(one["gate_clips"], 1)


if __name__ == "__main__":
    unittest.main(verbosity=2)
