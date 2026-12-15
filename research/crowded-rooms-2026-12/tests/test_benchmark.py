#!/usr/bin/env python3
"""Unit tests for the Sealed Crowded-Rooms Open Benchmark."""
from __future__ import annotations

import json
import sys
import tempfile
import unittest
from pathlib import Path

import numpy as np

BENCH_DIR = Path(__file__).resolve().parents[1]
if str(BENCH_DIR) not in sys.path:
    sys.path.insert(0, str(BENCH_DIR))

import build_benchmark as bb  # noqa: E402
import replay_rivals as rr  # noqa: E402
import score_benchmark as sb  # noqa: E402
import spec  # noqa: E402


def _make_tone_wav(path: Path, freq_hz: float, seconds: float, amp: float = 0.25) -> tuple[str, int]:
    n = int(seconds * spec.SAMPLE_RATE)
    t = np.arange(n, dtype=np.float64) / spec.SAMPLE_RATE
    # Broadband-ish multi-harmonic synthetic waveform so RMS is stable and distinct per clip.
    wav = amp * (0.6 * np.sin(2.0 * np.pi * freq_hz * t) + 0.4 * np.sin(2.0 * np.pi * (freq_hz * 1.7) * t))
    return bb.write_wav_mono16k(path, wav.astype(np.float32))


def _make_rir_wav(path: Path, seed: int) -> tuple[str, int]:
    rng = np.random.default_rng(seed)
    n = int(0.15 * spec.SAMPLE_RATE)
    env = 10.0 ** (-3.0 * np.arange(n, dtype=np.float64) / n)
    rir = (rng.standard_normal(n) * env * 0.2).astype(np.float32)
    rir[0] = 0.8
    return bb.write_wav_mono16k(path, rir)


def _write_jsonl(path: Path, rows: list[dict]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text("\n".join(json.dumps(r, ensure_ascii=False) for r in rows) + "\n", encoding="utf-8")


def _stage_synthetic_pools(root: Path, prefix: str, spk_offset: int = 0) -> dict:
    """Create tiny valid 16 kHz WAV source pools for EN, RU, EL, ES, DE, FR, noise, RIRs, and ESC50."""
    wav_dir = root / f"raw_{prefix}"
    inv_dir = root / f"inv_{prefix}"
    cfg: dict = {"speech": {}, "noise": [], "rirs": [], "local_esc50": []}

    lang_phrases = {
        "en": [
            "the quick brown fox jumps over the lazy dog",
            "coffee shops are noisy when everyone speaks together",
            "please send the quarterly report before noon",
            "yes sure",
            "sounds good",
            "we should meet downstairs by the entrance",
        ],
        "ru": [
            "в кафе шумно когда вокруг разговаривают люди",
            "пришли пожалуйста итоговый отчет до обеда",
            "хорошо договорились",
            "да конечно",
            "мы встретимся внизу у главного входа",
            "сегодня отличная погода для долгой прогулки",
        ],
        "el": ["καλημερα σε ολους", "ευχαριστω πολυ για τη βοηθεια"],
        "es": ["buenos dias a todos", "nos vemos en la oficina"],
        "de": ["guten morgen zusammen", "wir treffen uns im buro"],
        "fr": ["bonjour tout le monde", "nous sommes au cafe"],
    }

    for lang, phrases in lang_phrases.items():
        rows = []
        n_spks = 6 if lang in ("en", "ru") else 2
        utts_per_spk = 5 if lang in ("en", "ru") else 3
        for si in range(n_spks):
            spk = f"{prefix}-{lang}-spk{si + spk_offset}"
            for ui in range(utts_per_spk):
                cid = f"{prefix}-{lang}-s{si + spk_offset}-u{ui}"
                wp = wav_dir / lang / f"{cid}.wav"
                h, _ = _make_tone_wav(wp, 180.0 + 17.0 * si + 5.0 * ui, 0.85 if ui < 3 else 0.55)
                base_phrase = phrases[(si * utts_per_spk + ui) % len(phrases)]
                # Unique sentence per utterance so cross-split sentence checks stay clean.
                text = f"{base_phrase} {prefix} token{si + spk_offset}x{ui}"
                rows.append({
                    "id": cid,
                    "path": str(wp),
                    "text": text,
                    "language": lang,
                    "speaker": spk,
                    "recording": f"rec-{cid}",
                    "source": f"synth_{lang}",
                    "license": "CC-BY-4.0" if lang != "ru" else "CC0-1.0",
                    "audio_sha256": h,
                })
        jp = inv_dir / f"speech_{lang}.jsonl"
        _write_jsonl(jp, rows)
        cfg["speech"][lang] = [str(jp)]

    noise_rows = []
    for ni in range(6):
        cid = f"{prefix}-noise-{ni + spk_offset}"
        wp = wav_dir / "noise" / f"{cid}.wav"
        h, _ = _make_tone_wav(wp, 95.0 + 13.0 * ni + 2.5 * spk_offset, 1.2, amp=0.15)
        noise_rows.append({
            "id": cid,
            "path": str(wp),
            "recording": f"musan-rec-{prefix}-{ni + spk_offset}",
            "source": "musan",
            "license": "CC-BY-4.0",
            "audio_sha256": h,
        })
    np_jsonl = inv_dir / "noise.jsonl"
    _write_jsonl(np_jsonl, noise_rows)
    cfg["noise"] = [str(np_jsonl)]

    rir_rows = []
    for ri in range(3):
        cid = f"{prefix}-rir-{ri + spk_offset}"
        wp = wav_dir / "rir" / f"{cid}.wav"
        h, _ = _make_rir_wav(wp, 100 + spk_offset * 10 + ri)
        rir_rows.append({
            "id": cid,
            "path": str(wp),
            "room": f"room-{prefix}-{ri + spk_offset}",
            "source": "rirs_noises",
            "license": "Apache-2.0",
            "audio_sha256": h,
        })
    rp_jsonl = inv_dir / "rirs.jsonl"
    _write_jsonl(rp_jsonl, rir_rows)
    cfg["rirs"] = [str(rp_jsonl)]

    esc_rows = []
    for ei in range(3):
        cid = f"{prefix}-esc50-{ei}"
        wp = wav_dir / "esc50" / f"{cid}.wav"
        h, _ = _make_tone_wav(wp, 320.0 + 25.0 * ei, 0.8, amp=0.2)
        esc_rows.append({
            "id": cid,
            "path": str(wp),
            "recording": f"esc50-src-{ei}",
            "source": "esc50",
            "license": "CC-BY-NC-3.0",
            "audio_sha256": h,
        })
    ep_jsonl = inv_dir / "esc50.jsonl"
    _write_jsonl(ep_jsonl, esc_rows)
    cfg["local_esc50"] = [str(ep_jsonl)]
    return cfg


class SpecTests(unittest.TestCase):
    def test_headline_counts_at_least_500(self) -> None:
        for name in spec.HEADLINE_SUITE_NAMES:
            s = spec.SUITE_BY_NAME[name]
            self.assertGreaterEqual(s.sealed_clips, 500, f"{name} must have >= 500 sealed clips")
            self.assertGreaterEqual(s.dev_clips, 160, f"{name} must have >= 160 dev clips")

    def test_license_firewall(self) -> None:
        for lic in ("CC-BY-4.0", "CC0-1.0", "Public-Domain", "US-PD", "Apache-2.0", "CDLA-Permissive-1.0"):
            spec.validate_open_license(lic)
        for bad in ("CC-BY-NC-3.0", "CC-BY-SA-4.0", "CC-BY-ND-4.0", ""):
            with self.assertRaises(ValueError):
                spec.validate_open_license(bad)
        spec.validate_open_license("CC-BY-NC-3.0", allow_local_nc=True)

    def test_declared_rivals_complete(self) -> None:
        self.assertGreaterEqual(len(spec.DECLARED_RIVALS), 9)
        for must_have in (
            "openai/whisper-large-v3",
            "openai/whisper-large-v3-turbo",
            "TheStageAI/thewhisper-large-v3-turbo",
            "nvidia/parakeet-tdt-0.6b-v3",
            "moondream/parakeet-ultra",
            "Qwen/Qwen3-ASR-1.7B",
            "CohereLabs/cohere-transcribe",
            "openramble-voice-v3",
            "openramble-voice-v4",
        ):
            self.assertIn(must_have, spec.DECLARED_RIVALS)


class BuildBenchmarkTests(unittest.TestCase):
    def test_deterministic_build_verify_and_tamper_detection(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            cfg = _stage_synthetic_pools(root, "sealed", spk_offset=0)
            scale = {
                "CR-Cafe-EN": 4, "CR-Cafe-RU": 4, "CR-TalkOver-EN": 2, "CR-Pause-EN": 2,
                "CR-Bystander-EN": 2, "CR-Ramble-Pause-EN": 3, "CR-Sounds-Open": 3,
                "CR-Short-Quiet": 6, "H-Quiet-EN": 2, "H-Switch-EN-RU": 2,
                "H-Switch-EN-ES": 2, "CR-Sounds-Local-ESC50": 2,
            }
            suites = list(scale.keys())
            out1 = root / "out1"
            out2 = root / "out2"
            b1 = bb.BenchmarkBuilder(
                config=cfg, split="sealed", out_dir=out1, exclusions=bb.ExclusionSet(),
                include_local_esc50=True, scale_counts=scale,
            )
            m1 = b1.build_all(suites)
            b2 = bb.BenchmarkBuilder(
                config=cfg, split="sealed", out_dir=out2, exclusions=bb.ExclusionSet(),
                include_local_esc50=True, scale_counts=scale,
            )
            b2.build_all(suites)

            # Bit-identical determinism across runs.
            self.assertEqual((out1 / "SHA256SUMS.txt").read_text(), (out2 / "SHA256SUMS.txt").read_text())
            self.assertEqual((out1 / "manifest.json").read_text(), (out2 / "manifest.json").read_text())
            self.assertEqual((out1 / "manifest.public.json").read_text(), (out2 / "manifest.public.json").read_text())

            # Public manifest strips references and local-only ESC-50.
            pub = json.loads((out1 / "manifest.public.json").read_text())
            self.assertNotIn("CR-Sounds-Local-ESC50", pub["suites"])
            self.assertIn("CR-Sounds-Local-ESC50", m1["suites"])

            # Verify CR-Ramble-Pause structure & enrollment binding.
            rp_rows = m1["suites"]["CR-Ramble-Pause-EN"]
            self.assertEqual(len(rp_rows), 3)
            for r in rp_rows:
                self.assertGreaterEqual(r["pause_seconds"], 2.0)
                self.assertLessEqual(r["pause_seconds"], 5.0)
                self.assertIn("enrollment_sha256", r)
                self.assertEqual(len(r["owner_segments"]), 2)

            # Verify clean output passes and single-byte tamper fails.
            ver = bb.verify_output(out1)
            self.assertGreater(ver["verified_files"], 10)
            sample_wav = out1 / rp_rows[0]["relpath"]
            raw = bytearray(sample_wav.read_bytes())
            raw[-1] ^= 0xFF
            sample_wav.write_bytes(bytes(raw))
            with self.assertRaises(ValueError):
                bb.verify_output(out1)

    def test_disjointness_catches_speaker_sentence_and_cross_split_leaks(self) -> None:
        base_owner = [{"id": "o1", "speaker": "spkA", "text": "Ёлка стоит у окна", "recording": "r1"}]
        base_byst = [{"id": "b1", "speaker": "spkB", "text": "Второй человек говорит", "recording": "r2"}]
        base_enr = [{"id": "e1", "speaker": "spkA", "text": "Фраза для профиля", "recording": "r3"}]
        base_noise = [{"id": "n1", "recording": "musan-1"}]
        base_rir = [{"id": "rir1", "room": "room-1"}]

        # Clean case passes.
        cert = bb.verify_disjointness(
            exclusions=bb.ExclusionSet(),
            owner_clips=base_owner,
            bystander_clips=base_byst,
            enrollment_clips=base_enr,
            noise_clips=base_noise,
            rir_clips=base_rir,
        )
        self.assertEqual(cert["owner_speakers"], 1)

        # 1. Speaker overlap with training exclusions -> DisjointnessError.
        ex_spk = bb.ExclusionSet(speakers={"spkA"})
        with self.assertRaises(bb.DisjointnessError):
            bb.verify_disjointness(
                exclusions=ex_spk, owner_clips=base_owner, bystander_clips=base_byst,
                enrollment_clips=base_enr, noise_clips=base_noise, rir_clips=base_rir,
            )

        # 2. Normalized sentence overlap (ё -> е, case/punct) -> DisjointnessError.
        ex_sent = bb.ExclusionSet(sentences={bb.norm_text("елка стоит у окна!")})
        with self.assertRaises(bb.DisjointnessError):
            bb.verify_disjointness(
                exclusions=ex_sent, owner_clips=base_owner, bystander_clips=base_byst,
                enrollment_clips=base_enr, noise_clips=base_noise, rir_clips=base_rir,
            )

        # 3. Owner vs bystander speaker collision -> DisjointnessError.
        bad_byst = [{"id": "b1", "speaker": "spkA", "text": "другая фраза", "recording": "r2"}]
        with self.assertRaises(bb.DisjointnessError):
            bb.verify_disjointness(
                exclusions=bb.ExclusionSet(), owner_clips=base_owner, bystander_clips=bad_byst,
                enrollment_clips=base_enr, noise_clips=base_noise, rir_clips=base_rir,
            )

        # 4. Enrollment utterance leaked into test owner clips -> DisjointnessError.
        bad_enr = [{"id": "o1", "speaker": "spkA", "text": "другая фраза", "recording": "r3"}]
        with self.assertRaises(bb.DisjointnessError):
            bb.verify_disjointness(
                exclusions=bb.ExclusionSet(), owner_clips=base_owner, bystander_clips=base_byst,
                enrollment_clips=bad_enr, noise_clips=base_noise, rir_clips=base_rir,
            )

        # 5. Cross-split (dev -> sealed) RIR room leak -> DisjointnessError.
        other = bb.ExclusionSet(rir_rooms={"room-1"})
        with self.assertRaises(bb.DisjointnessError):
            bb.verify_disjointness(
                exclusions=bb.ExclusionSet(), owner_clips=base_owner, bystander_clips=base_byst,
                enrollment_clips=base_enr, noise_clips=base_noise, rir_clips=base_rir,
                other_split=other,
            )

    def test_license_firewall_rejects_nc_in_open_pool(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            p = root / "bad_noise.jsonl"
            _write_jsonl(p, [{"id": "esc1", "path": "/tmp/x.wav", "license": "CC-BY-NC-3.0"}])
            with self.assertRaises(bb.LicenseError):
                bb.load_jsonl_pool(p)

            # OpenSLR 28 real_rirs_isotropic_noises must be hard-rejected even if tagged Apache-2.0.
            bad_rir = root / "bad_rir.jsonl"
            _write_jsonl(bad_rir, [{
                "id": "rir-real-1",
                "path": "/mnt/v4data/RIRS_NOISES/real_rirs_isotropic_noises/RVB2014_type1_rir.wav",
                "license": "Apache-2.0",
            }])
            with self.assertRaises(bb.LicenseError):
                bb.load_jsonl_pool(bad_rir)

    def test_musan_music_license_filter_drops_cc_by_sa_keeps_cc_by_and_noise(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            # Per-track LICENSE in musan/music/jamendo/
            jam_dir = root / "musan" / "music" / "jamendo"
            jam_dir.mkdir(parents=True)
            (jam_dir / "LICENSE").write_text(
                "music-jamendo-0001  http://creativecommons.org/licenses/by/3.0/\n"
                "music-jamendo-0002  http://creativecommons.org/licenses/by-sa/3.0/\n"
                "music-jamendo-0003  http://creativecommons.org/licenses/by-nc/3.0/\n"
                "music-jamendo-0004  Public Domain\n",
                encoding="utf-8",
            )
            # Folder-level CC-BY-SA LICENSE in musan/music/fma/
            fma_dir = root / "musan" / "music" / "fma"
            fma_dir.mkdir(parents=True)
            (fma_dir / "LICENSE").write_text("All tracks in this folder are CC-BY-SA-4.0\n", encoding="utf-8")
            # musan/noise/ should stay untouched
            noise_dir = root / "musan" / "noise" / "free-sound"
            noise_dir.mkdir(parents=True)
            (noise_dir / "LICENSE").write_text("FreeSound CC-BY / PD\n", encoding="utf-8")

            inv = root / "musan_all.jsonl"
            _write_jsonl(inv, [
                {"id": "j1", "path": str(jam_dir / "music-jamendo-0001.wav"), "source": "musan_music", "license": "CC-BY-4.0"},
                {"id": "j2", "path": str(jam_dir / "music-jamendo-0002.wav"), "source": "musan_music", "license": "CC-BY-4.0"},
                {"id": "j3", "path": str(jam_dir / "music-jamendo-0003.wav"), "source": "musan_music", "license": "CC-BY-4.0"},
                {"id": "j4", "path": str(jam_dir / "music-jamendo-0004.wav"), "source": "musan_music", "license": "CC-BY-4.0"},
                {"id": "f1", "path": str(fma_dir / "music-fma-0001.wav"), "source": "musan_music", "license": "CC-BY-4.0"},
                {"id": "n1", "path": str(noise_dir / "noise-free-sound-0001.wav"), "source": "musan_noise", "license": "CC-BY-4.0"},
            ])
            kept = bb.load_jsonl_pool(inv)
            kept_ids = [r["id"] for r in kept]
            self.assertEqual(sorted(kept_ids), ["j1", "j4", "n1"])

    def test_dev_and_sealed_cross_check_end_to_end(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            cfg_dev = _stage_synthetic_pools(root, "dev", spk_offset=0)
            cfg_sealed = _stage_synthetic_pools(root, "sealed", spk_offset=100)
            scale = {"CR-Cafe-EN": 2, "CR-Ramble-Pause-EN": 2, "CR-Sounds-Open": 2}

            dev_out = root / "dev"
            bb.BenchmarkBuilder(
                config=cfg_dev, split="dev", out_dir=dev_out, exclusions=bb.ExclusionSet(), scale_counts=scale
            ).build_all(list(scale))

            # Disjoint sealed build passes cross-check against dev/manifest.json.
            dev_ex = bb.ExclusionSet.from_paths([dev_out / "manifest.json"])
            sealed_out = root / "sealed"
            bb.BenchmarkBuilder(
                config=cfg_sealed, split="sealed", out_dir=sealed_out, exclusions=bb.ExclusionSet(),
                other_split=dev_ex, scale_counts=scale,
            ).build_all(list(scale))
            self.assertEqual(bb.verify_output(sealed_out)["total_clips"], 6)

            # Leaking dev config into sealed with --cross-check MUST fail hard!
            with self.assertRaises(bb.DisjointnessError):
                bb.BenchmarkBuilder(
                    config=cfg_dev, split="sealed", out_dir=root / "sealed_bad",
                    exclusions=bb.ExclusionSet(), other_split=dev_ex, scale_counts=scale,
                ).build_all(list(scale))


class ScoreBenchmarkTests(unittest.TestCase):
    def _dummy_manifest(self) -> dict:
        cafe = [
            {
                "id": f"cafe-{i}", "suite": "CR-Cafe-EN", "audio_sha256": f"{i:064x}",
                "seconds": 5.0, "speaker": f"spk-{i % 10}",
                "reference": "hello world please send the report today",
                "background": [{"text": "coffee machine steaming loudly"}],
            }
            for i in range(40)
        ]
        ramble = [
            {
                "id": f"rp-{i}", "suite": "CR-Ramble-Pause-EN", "audio_sha256": f"{100 + i:064x}",
                "seconds": 10.0, "speaker": f"spk-{i % 10}",
                "reference": "first sentence here second sentence there",
                "pause_start_s": 3.0, "pause_end_s": 7.0, "pause_seconds": 4.0,
                "background": [{"text": "bystander talking about lunch menu"}],
            }
            for i in range(20)
        ]
        short = [
            {"id": f"sq-c-{i}", "suite": "CR-Short-Quiet", "subsuite": "clean_reply",
             "audio_sha256": f"{200 + i:064x}", "seconds": 1.5, "speaker": f"spk-{i}", "reference": "yes sure"}
            for i in range(10)
        ] + [
            {"id": f"sq-n-{i}", "suite": "CR-Short-Quiet", "subsuite": "noisy_reply",
             "audio_sha256": f"{300 + i:064x}", "seconds": 1.5, "speaker": f"spk-{i}", "reference": "sounds good"}
            for i in range(10)
        ] + [
            {"id": f"sq-s-{i}", "suite": "CR-Short-Quiet", "subsuite": "silence",
             "audio_sha256": f"{400 + i:064x}", "seconds": 2.5, "recording": f"rec-{i}", "reference": ""}
            for i in range(10)
        ]
        svq = [
            {"id": f"svq-{i}", "suite": "H-RealRoom-SVQ-EN", "audio_sha256": f"{500 + i:064x}",
             "seconds": 4.0, "speaker": f"svq-{i % 5}", "reference": "what is the weather"}
            for i in range(10)
        ]
        return {
            "schema": spec.SCHEMA_VERSION,
            "split": "sealed",
            "suites": {
                "CR-Cafe-EN": cafe,
                "CR-Ramble-Pause-EN": ramble,
                "CR-Short-Quiet": short,
                "H-RealRoom-SVQ-EN": svq,
            },
        }

    def test_ramble_pause_timestamped_and_text_leak_scoring(self) -> None:
        man = self._dummy_manifest()
        clips = man["suites"]["CR-Ramble-Pause-EN"]
        # Candidate: perfect owner text, 0 words in pause.
        cand = {
            c["id"]: {
                "id": c["id"], "audio_sha256": c["audio_sha256"], "status": "ok", "exit_code": 0,
                "text": c["reference"],
                "words": [
                    {"word": "first", "start_s": 0.5, "end_s": 1.0},
                    {"word": "second", "start_s": 7.5, "end_s": 8.0},
                ],
            }
            for c in clips
        }
        # Rival: leaks 2 timestamped words right inside [3.0, 7.0] pause window!
        rival = {
            c["id"]: {
                "id": c["id"], "audio_sha256": c["audio_sha256"], "status": "ok", "exit_code": 0,
                "text": c["reference"] + " bystander lunch",
                "words": [
                    {"word": "first", "start_s": 0.5, "end_s": 1.0},
                    {"word": "bystander", "start_s": 4.0, "end_s": 4.6},
                    {"word": "lunch", "start_s": 5.0, "end_s": 5.5},
                    {"word": "second", "start_s": 7.5, "end_s": 8.0},
                ],
            }
            for c in clips
        }
        board = sb.evaluate_board(
            man, "cand", cand, {"rival_a": rival},
            declared_rivals=("rival_a",), suites=["CR-Ramble-Pause-EN"], draws=400,
        )
        row = board["rows"][0]
        self.assertEqual(row["rank_status"], "first")
        self.assertEqual(row["candidate"]["value"], 0.0)
        self.assertEqual(row["candidate"]["secondary"]["pause_leak_wpm"], 0.0)
        self.assertEqual(row["candidate"]["secondary"]["pause_leak_mode"], ["timestamped"])
        # Rival leaked 2 words per 4.0s pause = 30.0 wpm!
        self.assertAlmostEqual(row["rivals"]["rival_a"]["pause_leak_paired"]["diff"], -30.0, places=2)
        self.assertEqual(row["rivals"]["rival_a"]["pause_leak_paired"]["status"], "better")

    def test_strict_first_blocks_on_missing_rival_and_checks_ci(self) -> None:
        man = self._dummy_manifest()
        clips = man["suites"]["CR-Cafe-EN"]
        cand = {
            c["id"]: {"id": c["id"], "audio_sha256": c["audio_sha256"], "status": "ok", "text": c["reference"]}
            for c in clips
        }
        worse_rival = {
            c["id"]: {"id": c["id"], "audio_sha256": c["audio_sha256"], "status": "ok", "text": "hello world wrong"}
            for c in clips
        }
        # Missing rival_b MUST block "first"!
        blocked = sb.evaluate_board(
            man, "cand", cand, {"rival_a": worse_rival},
            declared_rivals=("rival_a", "rival_b"), suites=["CR-Cafe-EN"], draws=400,
        )
        self.assertTrue(blocked["rows"][0]["rank_status"].startswith("blocked"))

        # Both declared rivals present and worse -> "first"!
        first = sb.evaluate_board(
            man, "cand", cand, {"rival_a": worse_rival, "rival_b": worse_rival},
            declared_rivals=("rival_a", "rival_b"), suites=["CR-Cafe-EN"], draws=400,
        )
        self.assertEqual(first["rows"][0]["rank_status"], "first")

        # Identical rival -> "level" (CI touches 0).
        level = sb.evaluate_board(
            man, "cand", cand, {"rival_a": cand},
            declared_rivals=("rival_a",), suites=["CR-Cafe-EN"], draws=400,
        )
        self.assertEqual(level["rows"][0]["rank_status"], "level")

    def test_short_quiet_and_svq_voice_lock_exclusion(self) -> None:
        man = self._dummy_manifest()
        short_clips = man["suites"]["CR-Short-Quiet"]
        svq_clips = man["suites"]["H-RealRoom-SVQ-EN"]
        preds = {}
        for c in short_clips:
            txt = c["reference"] if c["subsuite"] != "silence" else ""
            preds[c["id"]] = {"id": c["id"], "audio_sha256": c["audio_sha256"], "status": "ok", "text": txt}
        for c in svq_clips:
            preds[c["id"]] = {"id": c["id"], "audio_sha256": c["audio_sha256"], "status": "ok", "text": c["reference"]}

        board = sb.evaluate_board(
            man, "cand", preds, {"r1": preds},
            declared_rivals=("r1",), lock_mode="on",
            suites=["CR-Short-Quiet", "H-RealRoom-SVQ-EN"], draws=200,
        )
        sq = board["rows"][0]["candidate"]
        self.assertEqual(sq["value"], 100.0)
        self.assertEqual(sq["secondary"]["silence"]["false_accepts"], 0)
        svq_row = board["rows"][1]
        self.assertEqual(svq_row["rank_status"], "excluded_voice_lock_pilot")

    def test_validation_rejects_hash_mismatch_and_failed_rows(self) -> None:
        man = self._dummy_manifest()
        clips = man["suites"]["CR-Cafe-EN"][:3]
        good = {
            c["id"]: {"id": c["id"], "audio_sha256": c["audio_sha256"], "status": "ok", "exit_code": 0, "text": "ok"}
            for c in clips
        }
        self.assertEqual(len(sb.validate_predictions(clips, good)), 3)

        bad_hash = {k: dict(v) for k, v in good.items()}
        bad_hash[clips[0]["id"]]["audio_sha256"] = "f" * 64
        with self.assertRaises(ValueError):
            sb.validate_predictions(clips, bad_hash)

        bad_text = {k: dict(v) for k, v in good.items()}
        bad_text[clips[0]["id"]]["text"] = "FAILED"
        with self.assertRaises(ValueError):
            sb.validate_predictions(clips, bad_text)

        bad_exit = {k: dict(v) for k, v in good.items()}
        bad_exit[clips[0]["id"]]["exit_code"] = 1
        with self.assertRaises(ValueError):
            sb.validate_predictions(clips, bad_exit)

    def test_wpm_sounds_yo_normalization_and_markdown(self) -> None:
        self.assertEqual(sb.norm("Ёлка, привет!"), "елка привет")
        self.assertEqual(sb.invented_word_count("[BLANK_AUDIO] [MUSIC]"), 0)
        self.assertEqual(sb.invented_word_count("[MUSIC] hello world"), 2)

        man = {
            "schema": spec.SCHEMA_VERSION,
            "split": "sealed",
            "suites": {
                "CR-Pause-RU": [
                    {"id": f"p-{i}", "suite": "CR-Pause-RU", "audio_sha256": f"{600 + i:064x}",
                     "seconds": 10.0, "recording": f"r-{i}", "reference": ""}
                    for i in range(6)
                ],
                "CR-Sounds-Open": [
                    {"id": f"s-{i}", "suite": "CR-Sounds-Open", "audio_sha256": f"{700 + i:064x}",
                     "seconds": 5.0, "recording": f"m-{i}", "reference": ""}
                    for i in range(6)
                ],
            },
        }
        cand = {c["id"]: {"id": c["id"], "audio_sha256": c["audio_sha256"], "status": "ok", "text": "[BLANK_AUDIO]"}
                for rows in man["suites"].values() for c in rows}
        rival = {c["id"]: {"id": c["id"], "audio_sha256": c["audio_sha256"], "status": "ok", "text": "привет мир"}
                 for rows in man["suites"].values() for c in rows}
        board = sb.evaluate_board(
            man, "cand", cand, {"r1": rival}, declared_rivals=("r1",), draws=200
        )
        self.assertEqual(board["rows"][0]["candidate"]["value"], 0.0)
        self.assertEqual(board["rows"][0]["rank_status"], "first")
        self.assertEqual(board["rows"][1]["candidate"]["total_words"], 0)
        self.assertEqual(board["rows"][1]["rank_status"], "first")
        md = sb.render_markdown(board)
        self.assertIn("`CR-Pause-RU`", md)
        self.assertIn("`CR-Sounds-Open`", md)
        self.assertIn("**first**", md)


class ReplayRivalsTests(unittest.TestCase):
    def test_sharding_resume_merge_and_backend_detection(self) -> None:
        clips = [{"id": f"c-{i}", "audio_sha256": f"{i:064x}"} for i in range(25)]
        seen = []
        for s in range(8):
            part = rr.select_shard(clips, s, 8)
            seen.extend(c["id"] for c in part)
        self.assertEqual(len(seen), 25)
        self.assertEqual(len(set(seen)), 25)

        for model_id, expected in (
            ("openai/whisper-large-v3", "whisper"),
            ("openai/whisper-large-v3-turbo", "whisper"),
            ("TheStageAI/thewhisper-large-v3-turbo", "whisper"),
            ("nvidia/parakeet-tdt-0.6b-v3", "parakeet"),
            ("moondream/parakeet-ultra", "parakeet"),
            ("Qwen/Qwen3-ASR-1.7B", "qwen3_asr"),
            ("CohereLabs/cohere-transcribe", "cohere"),
            ("openramble-voice-v4", "ore_cli"),
        ):
            self.assertEqual(rr.detect_backend(model_id, None), expected)

        with tempfile.TemporaryDirectory() as td:
            d = Path(td)
            s0 = d / "s0.jsonl"
            s1 = d / "s1.jsonl"
            _write_jsonl(s0, [{"id": "c-0", "audio_sha256": "0" * 64, "status": "ok", "text": "hi"}])
            _write_jsonl(s1, [{"id": "c-1", "audio_sha256": "1" * 64, "status": "ok", "text": "yo"}])
            done = rr.load_completed_ids(s0)
            self.assertEqual(done, {"c-0": "0" * 64})
            merged = d / "merged.jsonl"
            n = rr.merge_shards([s0, s1], merged)
            self.assertEqual(n, 2)


if __name__ == "__main__":
    unittest.main()
