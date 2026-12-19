"""Unit tests for the private 30-minute real-cafe benchmark harness (`places_cafe_bench.py`)."""
from __future__ import annotations

import json
import stat
import subprocess
import sys
import tempfile
import unittest
import wave
from pathlib import Path

HERE = Path(__file__).resolve().parent.parent
if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))

import places_cafe_bench as pcb  # noqa: E402


def _write_silence_wav(path: Path, seconds: float = 1.0) -> None:
    frames = int(round(seconds * 16000))
    with wave.open(str(path), "wb") as fh:
        fh.setnchannels(1)
        fh.setsampwidth(2)
        fh.setframerate(16000)
        fh.writeframes(b"\x00\x00" * frames)


class PlacesCafeBenchTests(unittest.TestCase):
    def test_wer_and_normalization_match_scorecard_rules(self) -> None:
        self.assertEqual(pcb.norm_text("Привет, ёжик! Pull-request."), "привет ежик pull request")
        self.assertEqual(pcb.wer_counts_one("он пришёл домой", "он пришел домой"), (0, 3, 0, 0, 0))
        # 1 substitution, 1 deletion, 1 insertion
        self.assertEqual(pcb.wer_counts_one("one two three four", "one too four five"), (3, 4, 1, 1, 1))
        self.assertEqual(pcb.wer_counts_one("", "bystander chat"), (2, 0, 0, 0, 2))
        self.assertEqual(pcb.invented_word_count("[BLANK_AUDIO] hello world"), 2)

    def test_prompts_and_dry_run_recording(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            prompts_out = tmp_path / "prompts.json"
            rc = pcb.main(["prompts", "--out", str(prompts_out)])
            self.assertEqual(rc, 0)
            deck = json.loads(prompts_out.read_text(encoding="utf-8"))
            self.assertEqual(deck["count"], len(pcb.CAFE_PROMPTS))
            self.assertEqual(set(deck["blocks"]), set(pcb.BLOCKS))

            wav1 = tmp_path / "src1.wav"
            wav2 = tmp_path / "src2.wav"
            _write_silence_wav(wav1, 1.5)
            _write_silence_wav(wav2, 2.0)

            root = tmp_path / "places"
            rc = pcb.main(
                [
                    "record",
                    "--place",
                    "test-cafe",
                    "--root",
                    str(root),
                    "--block",
                    "enroll",
                    "--count",
                    "2",
                    "--dry-run",
                    str(wav1),
                    str(wav2),
                    "--non-interactive",
                ]
            )
            self.assertEqual(rc, 0)
            place_dir = root / "test-cafe"
            takes = pcb.load_takes(place_dir)
            self.assertEqual([t["id"] for t in takes], ["enroll-01", "enroll-02"])
            self.assertEqual(takes[0]["seconds"], 1.5)
            self.assertEqual(takes[1]["seconds"], 2.0)

    def test_score_off_on_both_and_strict_privacy_contract(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            place_dir = tmp_path / "private-cafe"
            place_dir.mkdir()

            model = tmp_path / "openramble-voice-v5.2-Q8_0.gguf"
            model.write_bytes(b"fake-gguf-bytes")
            spk = tmp_path / "weight.bin"
            spk.write_bytes(b"fake-speaker-weights")

            takes_spec = [
                {
                    "id": "enroll-01",
                    "block": "enroll",
                    "language": "en",
                    "is_pause": False,
                    "reference": "PRIVATEENROLLTOKEN alpha beta",
                    "seconds": 2.0,
                },
                {
                    "id": "solo-en-01",
                    "block": "solo_cafe",
                    "language": "en",
                    "is_pause": False,
                    "reference": "SECRETOWNERTOKEN ship today",
                    "seconds": 3.0,
                },
                {
                    "id": "talkover-ru-01",
                    "block": "talk_over",
                    "language": "ru",
                    "is_pause": False,
                    "reference": "СЕКРЕТНЫЙТОКЕН встреча завтра",
                    "seconds": 3.0,
                },
                {
                    "id": "pause-01",
                    "block": "cafe_pause",
                    "language": "none",
                    "is_pause": True,
                    "reference": "",
                    "seconds": 15.0,
                },
            ]
            for item in takes_spec:
                _write_silence_wav(place_dir / f"{item['id']}.wav", item["seconds"])
                (place_dir / f"{item['id']}.json").write_text(
                    json.dumps(item, ensure_ascii=False), encoding="utf-8"
                )

            mock_ore = tmp_path / "mock-ore-cli"
            mock_ore.write_text(
                """#!/usr/bin/env python3
import sys
from pathlib import Path

args = sys.argv[1:]
clip = Path(args[2]).stem
has_owner = "--owner-wav" in args

if clip == "solo-en-01":
    print("SECRETOWNERTOKEN ship today")
elif clip == "talkover-ru-01":
    if has_owner:
        print("СЕКРЕТНЫЙТОКЕН встреча завтра")
    else:
        print("СЕКРЕТНЫЙТОКЕН встреча завтра BYSTANDERLEAK")
elif clip == "pause-01":
    if has_owner:
        print("")
    else:
        print("PAUSEWORDONE PAUSEWORDTWO PAUSEWORDTHREE")
else:
    print("PRIVATEENROLLTOKEN alpha beta")
""",
                encoding="utf-8",
            )
            mock_ore.chmod(mock_ore.stat().st_mode | stat.S_IXUSR)

            out_json = tmp_path / "aggregate_report.json"
            proc = subprocess.run(
                [
                    sys.executable,
                    str(HERE / "places_cafe_bench.py"),
                    "score",
                    "--dir",
                    str(place_dir),
                    "--model",
                    str(model),
                    "--ore-cli",
                    str(mock_ore),
                    "--speaker-weights",
                    str(spk),
                    "--profile",
                    "both",
                    "--out",
                    str(out_json),
                ],
                capture_output=True,
                text=True,
                check=True,
            )

            report_text = out_json.read_text(encoding="utf-8")
            report = json.loads(report_text)

            # OFF speech: 1 insertion / 6 ref words = 16.67% WER; OFF pause: 3 / 0.25 min = 12.0 wpm
            self.assertEqual(report["profiles"]["off"]["speech_overall"]["errors"], 1)
            self.assertEqual(report["profiles"]["off"]["speech_overall"]["ref_words"], 6)
            self.assertEqual(report["profiles"]["off"]["speech_overall"]["wer_pct"], 16.67)
            self.assertEqual(report["profiles"]["off"]["pause_overall"]["invented_words"], 3)
            self.assertEqual(report["profiles"]["off"]["pause_overall"]["pause_wpm"], 12.0)

            # ON speech: 0% WER; ON pause: 0.0 wpm
            self.assertEqual(report["profiles"]["on"]["speech_overall"]["errors"], 0)
            self.assertEqual(report["profiles"]["on"]["speech_overall"]["wer_pct"], 0.0)
            self.assertEqual(report["profiles"]["on"]["pause_overall"]["invented_words"], 0)
            self.assertEqual(report["profiles"]["on"]["pause_overall"]["pause_wpm"], 0.0)

            # Exact deltas
            self.assertEqual(report["delta_on_minus_off"]["speech_wer_pp"], -16.67)
            self.assertEqual(report["delta_on_minus_off"]["pause_wpm"], -12.0)

            # Strict privacy assertion: zero sentinel words in stdout OR aggregate JSON
            for secret in (
                "SECRETOWNERTOKEN",
                "СЕКРЕТНЫЙТОКЕН",
                "PRIVATEENROLLTOKEN",
                "BYSTANDERLEAK",
                "PAUSEWORDONE",
            ):
                self.assertNotIn(secret, proc.stdout)
                self.assertNotIn(secret, report_text)

            # Private per-take outputs stay strictly inside `<place_dir>/out/`
            self.assertTrue((place_dir / "out" / "private_off.jsonl").is_file())
            self.assertTrue((place_dir / "out" / "private_on.jsonl").is_file())


if __name__ == "__main__":
    unittest.main()
