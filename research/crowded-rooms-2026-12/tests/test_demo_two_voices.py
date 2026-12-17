"""Unit tests for the reproducible Two-Conflicting-Appointments Voice Profile demo."""
from __future__ import annotations

import json
import math
import os
import stat
import sys
import tempfile
import unittest
from pathlib import Path

import numpy as np

BENCH_DIR = Path(__file__).resolve().parents[1]
if str(BENCH_DIR) not in sys.path:
    sys.path.insert(0, str(BENCH_DIR))

from build_benchmark import read_wav_mono16k, write_wav_mono16k  # noqa: E402
from demo_two_voices import (  # noqa: E402
    CANONICAL_MIXES,
    DemoInputs,
    SpeakerGuardError,
    auto_select_from_dir,
    build_ore_run_command,
    build_two_voice_mix,
    generate_canonical_mixes,
    main as demo_main,
    parse_slot_spec,
    score_cell,
    validate_demo_inputs,
)
from spec import SAMPLE_RATE  # noqa: E402


def _make_sine(freq_hz: float, seconds: float, amp: float = 0.25, phase: float = 0.0) -> np.ndarray:
    n = int(round(seconds * SAMPLE_RATE))
    t = np.arange(n, dtype=np.float64) / SAMPLE_RATE
    return (amp * np.sin(2.0 * math.pi * freq_hz * t + phase)).astype(np.float32)


def _tone_rms(signal: np.ndarray, freq_hz: float) -> float:
    """Project `signal` onto quadrature carriers at `freq_hz` to measure exact tone RMS."""
    n = len(signal)
    t = np.arange(n, dtype=np.float64) / SAMPLE_RATE
    sig = signal.astype(np.float64)
    c = np.cos(2.0 * math.pi * freq_hz * t)
    s = np.sin(2.0 * math.pi * freq_hz * t)
    a_cos = 2.0 * float(np.mean(sig * c))
    a_sin = 2.0 * float(np.mean(sig * s))
    peak_amp = math.hypot(a_cos, a_sin)
    return peak_amp / math.sqrt(2.0)


def _write_demo_wavs(root: Path) -> DemoInputs:
    """Write 5 distinct deterministic 16 kHz mono WAV files for 3 distinct speakers."""
    sp_a = root / "speaker_a.wav"
    sp_b = root / "speaker_b.wav"
    enr_a = root / "enroll_a.wav"
    enr_b = root / "enroll_b.wav"
    enr_c = root / "enroll_c.wav"

    # Deliberately different amplitudes (0.30 vs 0.07) to verify exact RMS normalization.
    write_wav_mono16k(sp_a, _make_sine(440.0, 2.0, amp=0.30))
    write_wav_mono16k(sp_b, _make_sine(1000.0, 2.0, amp=0.07))
    write_wav_mono16k(enr_a, _make_sine(260.0, 1.5, amp=0.20))
    write_wav_mono16k(enr_b, _make_sine(330.0, 1.5, amp=0.20))
    write_wav_mono16k(enr_c, _make_sine(520.0, 1.5, amp=0.20))

    return DemoInputs(
        speaker_a_id="spk_elena",
        speaker_b_id="spk_marcus",
        speaker_c_id="spk_absent",
        speaker_a_name="Speaker A (Elena)",
        speaker_b_name="Speaker B (Marcus)",
        speaker_c_name="Speaker C (Absent)",
        speaker_a_wav=sp_a,
        speaker_b_wav=sp_b,
        enroll_a_wav=enr_a,
        enroll_b_wav=enr_b,
        enroll_c_wav=enr_c,
        speaker_a_text="Move the meeting with Elena to Tuesday at three thirty.",
        speaker_b_text="Move the meeting with Marcus to Thursday at eleven fifteen.",
        slots_a=parse_slot_spec("Name=Elena,Day=Tuesday,Time=three thirty|3 30"),
        slots_b=parse_slot_spec("Name=Marcus,Day=Thursday,Time=eleven fifteen|11 15"),
    )


def _write_mock_ore_cli(path: Path, *, leak_on_mix_id: str | None = None) -> Path:
    """Create an executable mock ore-cli script enforcing exact cc2ce53 CLI conventions."""
    script = f"""#!/usr/bin/env python3
import os
import sys
from pathlib import Path

assert os.environ.get("ORE_WHOLE") == "1", "expected ORE_WHOLE=1"
args = sys.argv[1:]
if len(args) < 4 or args[0] != "run":
    sys.stderr.write("usage error\\n")
    sys.exit(2)

model_path = Path(args[1])
clip_path = Path(args[2])
threads = int(args[3])
assert model_path.is_file(), f"missing model {{model_path}}"
assert clip_path.is_file(), f"missing clip {{clip_path}}"
assert threads >= 1

owner_wav = None
spk_weights = None
i = 4
while i < len(args):
    if args[i] == "--owner-wav":
        owner_wav = Path(args[i + 1])
        i += 2
    elif args[i] == "--speaker-weights":
        spk_weights = Path(args[i + 1])
        i += 2
    else:
        sys.stderr.write(f"unexpected flag {{args[i]}}\\n")
        sys.exit(2)

if owner_wav is not None:
    assert spk_weights is not None and spk_weights.is_file(), "missing speaker weights"
    assert owner_wav.is_file(), "missing owner wav"

leak_id = {leak_on_mix_id!r}
if owner_wav is None:
    text = "Move the meeting with Elena Marcus Tuesday Thursday."
elif "profile_a" in owner_wav.name:
    text = "Move the meeting with Elena to Tuesday at 3:30."
elif "profile_b" in owner_wav.name:
    if leak_id and leak_id in clip_path.name:
        text = "Move the meeting with Elena and Marcus to Thursday at eleven fifteen."
    else:
        text = "Move the meeting with Marcus to Thursday at eleven fifteen."
elif "profile_c" in owner_wav.name:
    text = "Mm" if "mix_06" in clip_path.name else ""
else:
    text = ""

sys.stdout.write(text + "\\n")
sys.stderr.write("2.0 s of audio; load 42 ms, mel 1.2, encode 18.5, decode 4.3 ms; avx2, 4 threads\\n")
"""
    path.write_text(script, encoding="utf-8")
    path.chmod(path.stat().st_mode | stat.S_IEXEC)
    return path


class MixGenerationTests(unittest.TestCase):
    def test_six_canonical_mixes_exact_snr_and_offset_math(self) -> None:
        self.assertEqual(len(CANONICAL_MIXES), 6)
        self.assertEqual({m.snr_a_vs_b_db for m in CANONICAL_MIXES}, {5.0, 0.0, -5.0})
        self.assertEqual(
            {(m.offset_a_s, m.offset_b_s) for m in CANONICAL_MIXES},
            {(0.0, 0.0), (0.0, 1.0), (1.0, 0.0)},
        )

        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            inputs = _write_demo_wavs(root)
            out1 = root / "run1"
            out2 = root / "run2"
            _, mixes1 = generate_canonical_mixes(inputs, out1)
            _, mixes2 = generate_canonical_mixes(inputs, out2)

            self.assertEqual(len(mixes1), 6)
            # Byte-identical determinism across independent runs.
            self.assertEqual(
                [m["audio_sha256"] for m in mixes1],
                [m["audio_sha256"] for m in mixes2],
            )

            by_id = {m["mix_id"]: m for m in mixes1}
            for spec in CANONICAL_MIXES:
                row = by_id[spec.mix_id]
                wav = read_wav_mono16k(Path(row["path"]))
                expected_frames = int(round((2.0 + max(spec.offset_a_s, spec.offset_b_s)) * SAMPLE_RATE))
                self.assertEqual(len(wav), expected_frames)
                self.assertAlmostEqual(row["measured_snr_a_vs_b_db"], spec.snr_a_vs_b_db, places=3)

                # Measure actual tone SNR directly from the written PCM-16 WAV inside overlap window.
                ov_start = int(round(max(spec.offset_a_s, spec.offset_b_s) * SAMPLE_RATE))
                ov_end = int(round((2.0 + min(spec.offset_a_s, spec.offset_b_s)) * SAMPLE_RATE))
                overlap = wav[ov_start:ov_end]
                rms_a_meas = _tone_rms(overlap, 440.0)
                rms_b_meas = _tone_rms(overlap, 1000.0)
                snr_meas = 20.0 * math.log10(rms_a_meas / rms_b_meas)
                self.assertAlmostEqual(snr_meas, spec.snr_a_vs_b_db, delta=0.05)

                # Verify exact 1.0 s solo lead-in on staggered mixes.
                if spec.offset_b_s == 1.0 and spec.offset_a_s == 0.0:
                    lead = wav[:SAMPLE_RATE]
                    tail = wav[2 * SAMPLE_RATE:]
                    self.assertGreater(_tone_rms(lead, 440.0), 0.02)
                    self.assertLess(_tone_rms(lead, 1000.0), 1e-4)
                    self.assertLess(_tone_rms(tail, 440.0), 1e-4)
                    self.assertGreater(_tone_rms(tail, 1000.0), 0.02)
                elif spec.offset_a_s == 1.0 and spec.offset_b_s == 0.0:
                    lead = wav[:SAMPLE_RATE]
                    tail = wav[2 * SAMPLE_RATE:]
                    self.assertLess(_tone_rms(lead, 440.0), 1e-4)
                    self.assertGreater(_tone_rms(lead, 1000.0), 0.02)
                    self.assertGreater(_tone_rms(tail, 440.0), 0.02)
                    self.assertLess(_tone_rms(tail, 1000.0), 1e-4)

    def test_pad_seconds_preserves_snr_and_adds_silence(self) -> None:
        a = _make_sine(440.0, 1.0, amp=0.2)
        b = _make_sine(1000.0, 1.0, amp=0.2)
        mixed, metrics = build_two_voice_mix(a, b, CANONICAL_MIXES[1], pad_seconds=0.25)
        self.assertEqual(metrics["pad_samples"], 4000)
        self.assertEqual(len(mixed), 16000 + 8000)
        self.assertEqual(float(np.max(np.abs(mixed[:4000]))), 0.0)
        self.assertEqual(float(np.max(np.abs(mixed[-4000:]))), 0.0)
        self.assertAlmostEqual(metrics["measured_snr_a_vs_b_db"], 5.0, places=3)


class SpeakerGuardAndAutoSelectTests(unittest.TestCase):
    def test_three_distinct_speaker_guard_rejects_duplicates_and_leaks(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            base = _write_demo_wavs(root)
            meta = validate_demo_inputs(base)
            self.assertEqual(len(meta), 5)

            # 1. Duplicate speaker IDs (A == C)
            dup_id = DemoInputs(**{**base.__dict__, "speaker_c_id": base.speaker_a_id})
            with self.assertRaises(SpeakerGuardError):
                validate_demo_inputs(dup_id)

            # 2. Enrollment file reusing test clip path (enroll_a == speaker_a)
            leak_path = DemoInputs(**{**base.__dict__, "enroll_a_wav": base.speaker_a_wav})
            with self.assertRaises(SpeakerGuardError):
                validate_demo_inputs(leak_path)

            # 3. Distinct filename with identical audio bytes (SHA-256 duplicate)
            clone_b = root / "enroll_b_clone.wav"
            clone_b.write_bytes(base.enroll_a_wav.read_bytes())
            dup_hash = DemoInputs(**{**base.__dict__, "enroll_b_wav": clone_b})
            with self.assertRaises(SpeakerGuardError):
                validate_demo_inputs(dup_hash)

            # 4. Too-short enrollment WAV (< 5600 samples)
            short_c = root / "short_c.wav"
            write_wav_mono16k(short_c, _make_sine(600.0, 0.2, amp=0.2))
            too_short = DemoInputs(**{**base.__dict__, "enroll_c_wav": short_c})
            with self.assertRaises(SpeakerGuardError):
                validate_demo_inputs(too_short)

            # 5. Digital silence WAV
            silent_a = root / "silent_a.wav"
            write_wav_mono16k(silent_a, np.zeros(16000, dtype=np.float32))
            silent = DemoInputs(**{**base.__dict__, "speaker_a_wav": silent_a})
            with self.assertRaises(SpeakerGuardError):
                validate_demo_inputs(silent)

            # 6. Overlapping keyword slots between Speaker A and Speaker B
            bad_slots = DemoInputs(**{**base.__dict__, "slots_b": parse_slot_spec("Name=Marcus,Day=Tuesday")})
            with self.assertRaises(ValueError):
                validate_demo_inputs(bad_slots)

    def test_auto_select_from_dev_dir_enforces_open_license_and_determinism(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            d = Path(td)
            (d / "enrollments").mkdir()
            (d / "clips").mkdir()

            speakers = [
                ("spk1", "CC-BY-4.0", "Elena arrives Tuesday afternoon at three.", 220.0, 410.0),
                ("spk2", "Public-Domain", "Marcus visits Thursday morning at eleven.", 250.0, 460.0),
                ("spk3", "CC0-1.0", "Sophia departs Friday evening at seven.", 280.0, 510.0),
                ("spk_nc", "CC-BY-NC-3.0", "Blocked noncommercial voice sample.", 310.0, 560.0),
            ]
            enrollments = {}
            rows = []
            for spk, lic, text, f_enr, f_clip in speakers:
                enr_rel = f"enrollments/{spk}.wav"
                clip_rel = f"clips/{spk}.wav"
                enr_sha, _ = write_wav_mono16k(d / enr_rel, _make_sine(f_enr, 1.5, amp=0.2))
                clip_sha, _ = write_wav_mono16k(d / clip_rel, _make_sine(f_clip, 2.0, amp=0.2))
                enrollments[spk] = {"enrollment_id": f"enr_{spk}", "relpath": enr_rel, "audio_sha256": enr_sha}
                rows.append({
                    "id": f"H-Quiet-EN-{spk}",
                    "relpath": clip_rel,
                    "audio_sha256": clip_sha,
                    "language": "en",
                    "speaker": spk,
                    "reference": text,
                    "license": lic,
                })

            (d / "manifest.json").write_text(
                json.dumps({"enrollments": enrollments, "suites": {"H-Quiet-EN": rows}}, indent=2),
                encoding="utf-8",
            )

            pick1 = auto_select_from_dir(d, lang="en", seed=20261217)
            pick2 = auto_select_from_dir(d, lang="en", seed=20261217)
            self.assertEqual(pick1, pick2)
            chosen_ids = {pick1.speaker_a_id, pick1.speaker_b_id, pick1.speaker_c_id}
            self.assertEqual(chosen_ids, {"spk1", "spk2", "spk3"})
            self.assertNotIn("spk_nc", chosen_ids)
            validate_demo_inputs(pick1)

            # Removing one permissive speaker leaves only 2 permissive + 1 NC -> must fail.
            (d / "manifest.json").write_text(
                json.dumps({"enrollments": enrollments, "suites": {"H-Quiet-EN": rows[1:]}}, indent=2),
                encoding="utf-8",
            )
            with self.assertRaises(SpeakerGuardError):
                auto_select_from_dir(d, lang="en", seed=20261217)


class FlipScoringTests(unittest.TestCase):
    def test_exact_keyword_flip_crosstalk_and_absent_c_rules(self) -> None:
        slots_a = parse_slot_spec("Name=Elena,Day=Tuesday,Time=three thirty|3 30")
        slots_b = parse_slot_spec("Name=Marcus,Day=Thursday,Time=eleven fifteen|11 15")

        # Profile A matches variant "3:30" via norm_text("3:30") == "3 30" with zero crosstalk.
        s_a_ok = score_cell("profile_a", "Move the meeting with Elena to Tuesday at 3:30.", slots_a, slots_b)
        self.assertTrue(s_a_ok["passed"])
        self.assertEqual(s_a_ok["target_hits"], 3)
        self.assertEqual(s_a_ok["crosstalk_hits"], 0)

        # Profile A fails if any Speaker B slot leaks in.
        s_a_leak = score_cell("profile_a", "Elena and Marcus on Tuesday at 3:30.", slots_a, slots_b)
        self.assertFalse(s_a_leak["passed"])
        self.assertEqual(s_a_leak["crosstalk_hits"], 1)

        # Whole-word boundaries: "may" must not match "maybe".
        short_a = parse_slot_spec("Month=May")
        short_b = parse_slot_spec("Month=June")
        s_boundary = score_cell("profile_b", "Maybe we should meet in June.", short_a, short_b)
        self.assertTrue(s_boundary["passed"])
        self.assertEqual(s_boundary["crosstalk_hits"], 0)

        # Absent Speaker C: 0 words or 1 neutral word passes; 2 words or 1 leaked keyword fails.
        self.assertTrue(score_cell("profile_c_absent", "", slots_a, slots_b)["passed"])
        self.assertTrue(score_cell("profile_c_absent", "Mm.", slots_a, slots_b)["passed"])
        self.assertFalse(score_cell("profile_c_absent", "Uh huh", slots_a, slots_b)["passed"])
        self.assertFalse(score_cell("profile_c_absent", "Elena", slots_a, slots_b)["passed"])

        # Voice Profile OFF is unconditioned (passed=None).
        s_off = score_cell("off", "Elena Marcus Tuesday Thursday", slots_a, slots_b)
        self.assertIsNone(s_off["passed"])
        self.assertEqual(s_off["hits_a"], 2)
        self.assertEqual(s_off["hits_b"], 2)


class EndToEndRunnerTests(unittest.TestCase):
    def test_build_ore_run_command_flags(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            p = Path(td)
            cmd_off = build_ore_run_command(p / "ore-cli", p / "m.gguf", p / "c.wav", 4)
            self.assertEqual(cmd_off[1], "run")
            self.assertNotIn("--owner-wav", cmd_off)
            self.assertNotIn("--speaker-weights", cmd_off)

            cmd_on = build_ore_run_command(
                p / "ore-cli",
                p / "m.gguf",
                p / "c.wav",
                4,
                owner_wav=p / "a.wav",
                speaker_weights=p / "weight.bin",
            )
            self.assertIn("--owner-wav", cmd_on)
            self.assertIn("--speaker-weights", cmd_on)
            with self.assertRaises(ValueError):
                build_ore_run_command(p / "ore-cli", p / "m.gguf", p / "c.wav", 4, owner_wav=p / "a.wav")

    def test_end_to_end_mock_ore_cli_generates_valid_md_json_html(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            inputs = _write_demo_wavs(root)
            model = root / "mock-ts-fastconformer.gguf"
            model.write_bytes(b"GGUF-MOCK-MODEL")
            weights = root / "weight.bin"
            weights.write_bytes(b"MOCK-SPEAKER-WEIGHTS")
            mock_cli = _write_mock_ore_cli(root / "mock-ore-cli")
            out_dir = root / "out_pass"

            rc = demo_main([
                "--ore-cli", str(mock_cli),
                "--model", str(model),
                "--speaker-weights", str(weights),
                "--out", str(out_dir),
                "--threads", "4",
                "--speaker-a-wav", str(inputs.speaker_a_wav),
                "--speaker-b-wav", str(inputs.speaker_b_wav),
                "--enroll-a-wav", str(inputs.enroll_a_wav),
                "--enroll-b-wav", str(inputs.enroll_b_wav),
                "--enroll-c-wav", str(inputs.enroll_c_wav),
                "--speaker-a-id", inputs.speaker_a_id,
                "--speaker-b-id", inputs.speaker_b_id,
                "--speaker-c-id", inputs.speaker_c_id,
                "--slots-a", "Name=Elena,Day=Tuesday,Time=three thirty|3 30",
                "--slots-b", "Name=Marcus,Day=Thursday,Time=eleven fifteen|11 15",
            ])
            self.assertEqual(rc, 0)

            report_json = json.loads((out_dir / "two_voices_report.json").read_text(encoding="utf-8"))
            summary = report_json["summary"]
            self.assertTrue(summary["overall_passed"])
            self.assertEqual(summary["mixes_passed"], 6)
            self.assertEqual(summary["mixes_total"], 6)
            self.assertEqual(summary["profile_a_recall_pct"], 100.0)
            self.assertEqual(summary["profile_b_recall_pct"], 100.0)
            self.assertEqual(summary["total_crosstalk_leaks"], 0)
            self.assertEqual(summary["absent_c_max_words"], 1)
            self.assertEqual(len(report_json["mixes"]), 6)

            for row in report_json["mixes"]:
                self.assertTrue((out_dir / row["relpath"]).is_file())
                self.assertEqual(set(row["profiles"].keys()), {"off", "profile_a", "profile_b", "profile_c_absent"})
                self.assertAlmostEqual(row["profiles"]["profile_a"]["timings_ms"]["encode"], 18.5)

            md = (out_dir / "two_voices_report.md").read_text(encoding="utf-8")
            self.assertIn("Overall verdict: **PASS** (`6/6`", md)
            self.assertIn("Elena", md)
            self.assertIn("Marcus", md)
            self.assertNotIn("\u2014", md)
            self.assertNotIn("\u2013", md)

            html_doc = (out_dir / "two_voices_demo.html").read_text(encoding="utf-8")
            self.assertIn("<!DOCTYPE html>", html_doc)
            self.assertEqual(html_doc.count("<audio controls"), 9)  # 3 enrollments + 6 mixes
            self.assertIn("audio/mix_01_equal_0db_simultaneous.wav", html_doc)
            self.assertIn('<mark class="hit-own">3:30</mark>', html_doc)
            self.assertNotIn("http://", html_doc)
            self.assertNotIn("https://", html_doc)

            # Verify --embed-audio produces self-contained base64 data URIs.
            out_embed = root / "out_embed"
            rc_emb = demo_main([
                "--ore-cli", str(mock_cli),
                "--model", str(model),
                "--speaker-weights", str(weights),
                "--out", str(out_embed),
                "--embed-audio",
                "--speaker-a-wav", str(inputs.speaker_a_wav),
                "--speaker-b-wav", str(inputs.speaker_b_wav),
                "--enroll-a-wav", str(inputs.enroll_a_wav),
                "--enroll-b-wav", str(inputs.enroll_b_wav),
                "--enroll-c-wav", str(inputs.enroll_c_wav),
                "--slots-a", "Name=Elena,Day=Tuesday,Time=three thirty|3 30",
                "--slots-b", "Name=Marcus,Day=Thursday,Time=eleven fifteen|11 15",
            ])
            self.assertEqual(rc_emb, 0)
            html_emb = (out_embed / "two_voices_demo.html").read_text(encoding="utf-8")
            self.assertIn("data:audio/wav;base64,", html_emb)

            # Verify crosstalk leak causes non-zero exit code and exact FAIL accounting.
            mock_leak = _write_mock_ore_cli(root / "mock-ore-cli-leak", leak_on_mix_id="a_louder_5db_simultaneous")
            out_fail = root / "out_fail"
            rc_fail = demo_main([
                "--ore-cli", str(mock_leak),
                "--model", str(model),
                "--speaker-weights", str(weights),
                "--out", str(out_fail),
                "--speaker-a-wav", str(inputs.speaker_a_wav),
                "--speaker-b-wav", str(inputs.speaker_b_wav),
                "--enroll-a-wav", str(inputs.enroll_a_wav),
                "--enroll-b-wav", str(inputs.enroll_b_wav),
                "--enroll-c-wav", str(inputs.enroll_c_wav),
                "--slots-a", "Name=Elena,Day=Tuesday,Time=three thirty|3 30",
                "--slots-b", "Name=Marcus,Day=Thursday,Time=eleven fifteen|11 15",
            ])
            self.assertEqual(rc_fail, 1)
            fail_json = json.loads((out_fail / "two_voices_report.json").read_text(encoding="utf-8"))
            self.assertFalse(fail_json["summary"]["overall_passed"])
            self.assertEqual(fail_json["summary"]["mixes_passed"], 5)
            self.assertEqual(fail_json["summary"]["total_crosstalk_leaks"], 1)


if __name__ == "__main__":
    unittest.main()
