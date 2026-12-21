"""Comprehensive offline unit tests for OpenRamble v4 Frontier Model Suite (Track 7).

Verifies BOTH passing invariants and explicit failure detection on every single direction:
  - D1: Nano <45 MB disk & <50 MB iOS keyboard RAM budget + NumPy & optional PyTorch KD
  - D2: Unified Voice v6 recipe (yodas2_el / golos blocklist, RU+EN café ratio, near-field
        1–4 kHz roll-off physics, whisper calibration & pre-recognition gain norm, code-switch,
        FiLM+FDDT curriculum, lock-off empty weight >= 6.0)
  - D3: Multi-head adapters (Semantic EOU, Affect-Inline <= 18 MB, 4-speaker Overlap Diar)
  - D4: Personal Accent LoRA (~3.8 MB FP16 / ~2 MB Q8, approval gate, privacy, rollback guard)
  - D5: Global language packs (0..8191 immutable, Greek v2 no yodas2_el), AST `<|ast:en|>`,
        Studio 2B spec, Tiny <25 MB offline TTS companion contract
  - D6: Automated Pre-Ship Frontier Gate (WER+bootstrap CI, stray Greek/Cyrillic script gate,
        code-switch Latin preservation, Voice Lock blank-rate/leak, whisper delta, Nano budget)
"""
from __future__ import annotations

import importlib.util
import sys
import unittest
from dataclasses import replace
from pathlib import Path

import numpy as np

V4_DIR = Path(__file__).resolve().parents[1]
if str(V4_DIR) not in sys.path:
    sys.path.insert(0, str(V4_DIR))

import distill_nano
import eval_frontier_gate
import global_packs_and_specs
import multihead_adapters
import personal_lora
import recipe_v6_unified


# ===========================================================================
# D1: OpenRamble Nano (<45 MB) Budget & Offline Knowledge Distillation
# ===========================================================================

class TestDistillNano(unittest.TestCase):
    def test_default_nano_spec_meets_disk_and_ios_keyboard_ram_ceilings(self) -> None:
        report = distill_nano.calculate_nano_budget()
        self.assertTrue(report.passes_all, f"unexpected failures: {report.reasons}")
        self.assertTrue(report.passes_disk_budget)
        self.assertTrue(report.passes_ram_budget)
        # ~38M parameter class (35M..42M)
        self.assertGreater(report.total_params, 35_000_000)
        self.assertLess(report.total_params, 42_000_000)
        # Strict <45 MiB disk and <50 MiB peak RSS at 10s, 20s, and 30s
        self.assertLess(report.disk_mb, 45.0)
        for sec in (10, 20, 30):
            self.assertIn(sec, report.ram_by_duration)
            self.assertLess(report.ram_by_duration[sec]["peak_total_rss_mb"], 50.0)
            self.assertLess(report.ram_by_duration[sec]["dirty_working_mb"], 25.0)
        # RAM grows monotonically with audio duration
        self.assertLess(
            report.ram_by_duration[10]["dirty_working_bytes"],
            report.ram_by_duration[20]["dirty_working_bytes"],
        )
        self.assertLess(
            report.ram_by_duration[20]["dirty_working_bytes"],
            report.ram_by_duration[30]["dirty_working_bytes"],
        )

    def test_over_budget_nano_config_fails_budget_gate(self) -> None:
        bloated = distill_nano.NanoFastConformerSpec(
            n_layers=24, d_model=512, d_ff=2048, n_heads=8
        )
        report = distill_nano.calculate_nano_budget(bloated)
        self.assertFalse(report.passes_all)
        self.assertFalse(report.passes_disk_budget)
        self.assertFalse(report.passes_ram_budget)
        self.assertGreaterEqual(report.disk_mb, 45.0)
        self.assertGreaterEqual(report.ram_by_duration[30]["peak_total_rss_mb"], 50.0)

    def test_non_q8_decoder_expansion_exceeds_ios_keyboard_ram_guard(self) -> None:
        # ore_model.c expands non-Q8_0 decoder matrices to FP32 heap RAM; budget calculator must catch it
        bad_dec = distill_nano.NanoFastConformerSpec(decoder_quant="q4_k")
        report = distill_nano.calculate_nano_budget(bad_dec)
        self.assertTrue(report.passes_disk_budget)
        self.assertFalse(report.passes_ram_budget)
        self.assertFalse(report.passes_all)

    def test_pure_numpy_distillation_step_reduces_loss(self) -> None:
        rng = np.random.default_rng(123)
        n_frames, d_in, d_student, d_teacher, n_tok, n_dur = 24, 32, 16, 48, 32, 5
        x = rng.standard_normal((n_frames, d_in)).astype(np.float32)
        t_hid = rng.standard_normal((n_frames, d_teacher)).astype(np.float32)
        t_tok = rng.standard_normal((n_frames, n_tok)).astype(np.float32) * 2.0
        t_dur = rng.standard_normal((n_frames, n_dur)).astype(np.float32) * 2.0
        y_tok = np.argmax(t_tok, axis=-1).astype(np.int64)

        history = distill_nano.run_distillation_step(
            x, t_hid, t_tok, t_dur, y_tok,
            d_student=d_student, steps=20, lr=0.15, seed=7, prefer_torch=False,
        )
        self.assertEqual(len(history), 20)
        self.assertEqual(history[0].backend, "numpy")
        self.assertLess(history[-1].total_loss, history[0].total_loss * 0.75)
        self.assertLess(history[-1].encoder_mse_loss, history[0].encoder_mse_loss)
        self.assertLess(history[-1].token_kl_loss, history[0].token_kl_loss)
        self.assertLess(history[-1].duration_kl_loss, history[0].duration_kl_loss)

    @unittest.skipUnless(importlib.util.find_spec("torch") is not None, "torch not installed")
    def test_torch_distillation_backend_reduces_loss(self) -> None:
        rng = np.random.default_rng(99)
        x = rng.standard_normal((16, 24)).astype(np.float32)
        t_hid = rng.standard_normal((16, 32)).astype(np.float32)
        t_tok = rng.standard_normal((16, 20)).astype(np.float32)
        t_dur = rng.standard_normal((16, 5)).astype(np.float32)
        y_tok = np.argmax(t_tok, axis=-1).astype(np.int64)

        history = distill_nano.run_distillation_step(
            x, t_hid, t_tok, t_dur, y_tok,
            d_student=16, steps=15, lr=0.15, seed=7, prefer_torch=True,
        )
        self.assertEqual(history[0].backend, "torch")
        self.assertLess(history[-1].total_loss, history[0].total_loss * 0.80)


# ===========================================================================
# D2: Unified Voice v6 Training Recipe, Physics, Whisper & Batch Sampler
# ===========================================================================

class TestRecipeV6Unified(unittest.TestCase):
    def test_default_recipe_validates_and_samples_en_ru_cafe_and_lock_off(self) -> None:
        manifest = recipe_v6_unified.generate_training_manifest(n_preview_items=200, seed=42)
        self.assertTrue(manifest["validation"]["valid"])
        cafe = manifest["sampler_preview"]["real_cafe_by_language"]
        self.assertGreaterEqual(cafe.get("en", 0), 10)
        self.assertGreaterEqual(cafe.get("ru", 0), 10)
        self.assertGreater(manifest["sampler_preview"]["whisper_items"], 0)
        self.assertGreater(manifest["sampler_preview"]["lock_off_empty_items"], 0)

    def test_yodas2_el_inclusion_is_unconditionally_rejected(self) -> None:
        base = recipe_v6_unified.UnifiedV6Recipe()
        bad_sources = (
            recipe_v6_unified.SourceSpec("yodas2_el", "el", 0.04, "replay_eu"),
            recipe_v6_unified.SourceSpec("granary_en_hq", "en", 0.18, "clean"),
        ) + base.sources[1:]
        bad = replace(base, sources=bad_sources)
        with self.assertRaises(recipe_v6_unified.RecipeValidationError) as ctx:
            recipe_v6_unified.validate_recipe(bad)
        self.assertIn("yodas2_el", str(ctx.exception))

    def test_golos_excluded_by_default_pending_licence(self) -> None:
        base = recipe_v6_unified.UnifiedV6Recipe()
        bad_sources = (
            recipe_v6_unified.SourceSpec("golos_crowd", "ru", 0.06, "clean"),
            recipe_v6_unified.SourceSpec("granary_en_hq", "en", 0.16, "clean"),
        ) + base.sources[1:]
        bad = replace(base, sources=bad_sources)
        with self.assertRaises(recipe_v6_unified.RecipeValidationError) as ctx:
            recipe_v6_unified.validate_recipe(bad)
        self.assertIn("golos", str(ctx.exception))

    def test_zero_ru_cafe_bug_is_rejected(self) -> None:
        base = recipe_v6_unified.UnifiedV6Recipe()
        # Replace ru_real_room_cafe share into granary_en_hq -> 0 RU real_cafe!
        broken = []
        for s in base.sources:
            if s.name == "ru_real_room_cafe":
                continue
            if s.name == "granary_en_hq":
                broken.append(replace(s, share=s.share + 0.08))
            else:
                broken.append(s)
        bad = replace(base, sources=tuple(broken))
        with self.assertRaises(recipe_v6_unified.RecipeValidationError) as ctx:
            recipe_v6_unified.validate_recipe(bad)
        self.assertIn("Russian real_cafe", str(ctx.exception))

    def test_low_lock_off_empty_weight_voice51_regression_is_rejected(self) -> None:
        base = recipe_v6_unified.UnifiedV6Recipe()
        bad = replace(base, lock_off_empty_weight=0.5)
        with self.assertRaises(recipe_v6_unified.RecipeValidationError) as ctx:
            recipe_v6_unified.validate_recipe(bad)
        self.assertIn("lock_off_empty_weight", str(ctx.exception))

    def test_nearfield_physics_attenuates_1_to_4khz_far_field_energy(self) -> None:
        sr = 16000
        t = np.arange(sr, dtype=np.float64) / sr
        # Equal-amplitude 300 Hz (low) + 3200 Hz (high) test tone
        sig = (0.3 * np.sin(2 * np.pi * 300.0 * t) + 0.3 * np.sin(2 * np.pi * 3200.0 * t)).astype(np.float32)
        far = recipe_v6_unified.apply_farfield_rolloff_and_rir(
            sig, sample_rate=sr, rolloff_hz_low=1000.0, rolloff_hz_high=4000.0, rolloff_db=12.0, seed=5
        )
        spec_in = np.abs(np.fft.rfft(sig))
        spec_out = np.abs(np.fft.rfft(far))
        freqs = np.fft.rfftfreq(sig.size, d=1.0 / sr)
        low_idx = int(np.argmin(np.abs(freqs - 300.0)))
        high_idx = int(np.argmin(np.abs(freqs - 3200.0)))
        in_ratio = spec_in[high_idx] / max(spec_in[low_idx], 1e-6)
        out_ratio = spec_out[high_idx] / max(spec_out[low_idx], 1e-6)
        self.assertLess(out_ratio, in_ratio * 0.65)

    def test_whisper_augmentation_floor_and_pre_rec_gain_normalization(self) -> None:
        sr = 16000
        t = np.arange(sr, dtype=np.float32) / sr
        normal = (0.15 * np.sin(2 * np.pi * 440.0 * t)).astype(np.float32)
        whisper, meta = recipe_v6_unified.apply_whisper_augmentation(normal, gain_db=-30.0)
        self.assertGreaterEqual(meta["output_dbfs"], -58.1)
        self.assertLess(meta["output_dbfs"], meta["input_dbfs"] - 20.0)

        restored, applied_db = recipe_v6_unified.normalize_quiet_audio(whisper)
        self.assertGreater(applied_db, 15.0)
        self.assertGreater(recipe_v6_unified.rms_dbfs(restored), -28.0)

        # Pure digital silence must NOT be amplified
        silence = np.zeros(sr, dtype=np.float32)
        sil_out, sil_gain = recipe_v6_unified.normalize_quiet_audio(silence)
        self.assertEqual(sil_gain, 0.0)
        self.assertEqual(float(np.max(np.abs(sil_out))), 0.0)

    def test_code_switch_label_validator(self) -> None:
        self.assertTrue(
            recipe_v6_unified.validate_code_switch_sample(
                "Запусти git rebase на main перед релизом",
                required_latin_terms=["git", "rebase", "main"],
            )
        )
        # Transliterated Cyrillic corruption must fail
        self.assertFalse(
            recipe_v6_unified.validate_code_switch_sample(
                "Запусти гит рибейз на мейн перед релизом",
                required_latin_terms=["git", "rebase", "main"],
            )
        )


# ===========================================================================
# D3: Multi-Head Adapters (Semantic EOU, Affect-Inline, Overlap Diarization)
# ===========================================================================

class TestMultiheadAdapters(unittest.TestCase):
    def test_semantic_eou_head_probabilities_and_schema(self) -> None:
        head = multihead_adapters.SemanticEouHead(multihead_adapters.SemanticEouConfig(d_model=64, hidden=32))
        frames = np.random.default_rng(1).standard_normal((25, 64)).astype(np.float32)
        pred = head.forward(frames, trailing_pause_s=0.85, trailing_energy_drop=0.6)
        self.assertAlmostEqual(pred.p_end_of_turn + pred.p_thinking_pause, 1.0, places=5)
        self.assertGreaterEqual(pred.p_end_of_turn, 0.0)
        self.assertLessEqual(pred.p_end_of_turn, 1.0)
        meta, tensors = head.gguf_schema()
        self.assertTrue(meta["openramble.heads.eou.enabled"])
        self.assertTrue(all(t.name.startswith("eou.") for t in tensors))

    def test_affect_inline_head_forward_and_18mb_budget_guard(self) -> None:
        # Full Parakeet Ultra d_model=1024 config stays well under +18 MiB ceiling
        full_head = multihead_adapters.AffectInlineHead()
        self.assertLessEqual(full_head.total_gguf_bytes(), multihead_adapters.AFFECT_HEAD_MAX_BYTES)

        frames = np.random.default_rng(2).standard_normal((20, 1024)).astype(np.float32)
        pred = full_head.forward(frames)
        self.assertGreaterEqual(pred.valence, -1.0)
        self.assertLessEqual(pred.valence, 1.0)
        self.assertGreaterEqual(pred.arousal, 0.0)
        self.assertLessEqual(pred.arousal, 1.0)
        self.assertEqual(pred.frame_burst_probs.shape, (20, 5))
        self.assertAlmostEqual(sum(pred.utterance_burst_probs.values()), 1.0, places=5)
        self.assertIn(pred.dominant_burst, multihead_adapters.AFFECT_BURST_LABELS)

        # Oversized Affect head (>18 MiB) must raise ValueError
        with self.assertRaises(ValueError):
            multihead_adapters.AffectInlineHead(
                multihead_adapters.AffectInlineConfig(d_model=1024, hidden=2048, n_layers=4, dtype="F32")
            )

    def test_overlap_diarization_head_detects_simultaneous_talkers(self) -> None:
        head = multihead_adapters.OverlapDiarizationHead(
            multihead_adapters.OverlapDiarizationConfig(d_model=64, hidden=32, n_layers=1)
        )
        frames = np.random.default_rng(3).standard_normal((30, 64)).astype(np.float32)
        activity = head.forward(frames)
        self.assertEqual(activity.shape, (30, 4))
        self.assertTrue(np.all((activity >= 0.0) & (activity <= 1.0)))

        # Synthetic 3-speaker simultaneous overlap matrix check
        syn = np.zeros((10, 4), dtype=np.float32)
        syn[2:5, 0] = 0.9
        syn[2:5, 1] = 0.8
        syn[6:8, 0] = 0.9
        syn[6:8, 2] = 0.85
        syn[6:8, 3] = 0.75
        segs = head.extract_overlap_segments(syn, threshold=0.5, frame_ms=80)
        self.assertEqual(len(segs), 2)
        self.assertEqual(segs[0].active_speakers, (0, 1))
        self.assertEqual((segs[0].start_ms, segs[0].end_ms), (160, 400))
        self.assertEqual(segs[1].active_speakers, (0, 2, 3))

    def test_combined_gguf_schema_unique_and_within_budget(self) -> None:
        schema = multihead_adapters.export_combined_heads_gguf_schema()
        self.assertEqual(schema["metadata"]["openramble.heads.schema_version"], 1)
        self.assertLessEqual(schema["size_summary"]["affect_mb"], 18.0)
        names = [t["name"] for t in schema["tensors"]]
        self.assertEqual(len(names), len(set(names)))


# ===========================================================================
# D4: Overnight Private On-Device Accent LoRA (`m-personal-lora`)
# ===========================================================================

class TestPersonalLora(unittest.TestCase):
    def test_full_24layer_rank8_lora_budget_matches_3_8mb_fp16_and_2mb_q8(self) -> None:
        spec = personal_lora.PersonalLoraSpec()
        budget = spec.budget_report()
        self.assertTrue(budget["within_budget"])
        self.assertEqual(budget["total_params"], 24 * 5 * 2 * 8 * 1024)
        self.assertAlmostEqual(budget["fp16_mib"], 3.75, places=2)
        self.assertAlmostEqual(budget["q8_0_mib"], 1.992, places=2)

    def test_zero_init_identity_local_training_and_private_export(self) -> None:
        spec = personal_lora.PersonalLoraSpec(n_layers=2, d_model=32, rank=8)
        adapter = personal_lora.PersonalLoraAdapter(spec, seed=5)
        rng = np.random.default_rng(10)
        x = rng.standard_normal((12, 32)).astype(np.float32)

        # B is zero-initialized -> exact identity before any training step
        np.testing.assert_allclose(adapter.forward_residual(x), x, atol=1e-6)

        secret_phrase = "OpenRamble private correction phrase"
        target = x + 0.25 * rng.standard_normal((12, 32)).astype(np.float32)
        take = personal_lora.CorrectedTake(
            take_id="take-001",
            audio_features=x,
            target_features=target,
            raw_transcript="open ramble private",
            user_corrected_text=secret_phrase,
            user_approved=True,
        )

        # Unapproved take must be refused
        unapproved = replace(take, user_approved=False)
        with self.assertRaises(PermissionError):
            adapter.train_step([unapproved])

        # Overnight run commits when held-out WER does not regress
        result = personal_lora.run_overnight_personal_lora(
            adapter,
            [take],
            evaluate_held_out=lambda _a: (0.045, 0),
            steps=12,
            lr=0.1,
            export_format="q8_0",
        )
        self.assertEqual(result.status, "COMMITTED")
        self.assertLess(result.final_loss, result.initial_loss)
        self.assertIsNotNone(result.artifact)
        assert result.artifact is not None
        self.assertEqual(result.artifact.size_bytes, spec.q8_0_bytes)
        # Exported payload must never embed raw user transcript bytes
        self.assertNotIn(secret_phrase.encode("utf-8"), result.artifact.payload_bytes)

    def test_automatic_rollback_when_held_out_clean_wer_regresses(self) -> None:
        spec = personal_lora.PersonalLoraSpec(n_layers=2, d_model=32, rank=8)
        adapter = personal_lora.PersonalLoraAdapter(spec, seed=11)
        rng = np.random.default_rng(12)
        x = rng.standard_normal((10, 32)).astype(np.float32)
        y = x + 0.3
        take = personal_lora.CorrectedTake("take-002", x, y, "raw", "corrected text", True)

        before = adapter.clone_state()
        call_count = {"n": 0}

        def regressing_eval(_a: personal_lora.PersonalLoraAdapter) -> tuple[float, int]:
            call_count["n"] += 1
            # Baseline 4.8%, candidate regressed to 5.9% (+1.1 pp > 0.2 pp guard)
            return (0.048, 0) if call_count["n"] == 1 else (0.059, 0)

        res = personal_lora.run_overnight_personal_lora(
            adapter, [take], evaluate_held_out=regressing_eval, steps=6, lr=0.05
        )
        self.assertEqual(res.status, "ROLLED_BACK")
        self.assertIsNone(res.artifact)
        self.assertIn("regressed", res.rollback_reason or "")
        # Verify exact bit-for-bit restoration of pre-run weights
        for key in before:
            np.testing.assert_array_equal(adapter.weights[key][0], before[key][0])
            np.testing.assert_array_equal(adapter.weights[key][1], before[key][1])


# ===========================================================================
# D5: Global Language Packs, AST `<|ast:en|>`, Studio 2B, Tiny TTS
# ===========================================================================

class TestGlobalPacksAndSpecs(unittest.TestCase):
    def test_modular_language_packs_preserve_base_eu25_ids_0_to_8191(self) -> None:
        base = global_packs_and_specs.build_base_eu25_vocab()
        packs = list(global_packs_and_specs.default_language_packs().values())
        layout = global_packs_and_specs.extend_vocabulary_with_packs(base, packs)

        self.assertEqual(layout.base_size, 8192)
        self.assertEqual(list(layout.id_to_piece[:8192]), base)
        self.assertEqual(layout.blank_id, layout.total_pieces)
        self.assertEqual(len(layout.duration_ids), 5)
        self.assertEqual(layout.duration_ids[0], layout.blank_id + 1)
        for pid in ("greek_v2", "hebrew_v2", "cjk", "arabic", "hinglish"):
            start, end = layout.pack_ranges[pid]
            self.assertGreaterEqual(start, 8192)
            self.assertGreater(end, start)

        plan = global_packs_and_specs.build_weight_row_transfer_plan(layout)
        self.assertEqual(plan["copy_base_piece_rows"], (0, 8192))
        self.assertEqual(plan["copy_blank_row"], {"from": 8192, "to": layout.blank_id})

    def test_language_pack_rejects_yodas2_el_and_base_collisions(self) -> None:
        base = global_packs_and_specs.build_base_eu25_vocab()
        bad_greek = global_packs_and_specs.LanguagePackSpec(
            pack_id="greek_bad",
            languages=("el",),
            pieces=("▁τεστ",),
            source_datasets=("yodas2_el",),
        )
        with self.assertRaises(ValueError):
            global_packs_and_specs.extend_vocabulary_with_packs(base, [bad_greek])

        colliding = global_packs_and_specs.LanguagePackSpec(
            pack_id="collide",
            languages=("el",),
            pieces=(base[42],),
            source_datasets=("fleurs_el_train",),
        )
        with self.assertRaises(ValueError):
            global_packs_and_specs.extend_vocabulary_with_packs(base, [colliding])

    def test_ast_direct_translation_formatter(self) -> None:
        sample = global_packs_and_specs.AstSample(
            audio_id="ru-ast-001",
            source_lang="ru",
            target_lang="en",
            source_transcript="Отправь коммит в репозиторий",
            target_translation="Push the commit to the repository",
            duration_s=2.4,
        )
        row = global_packs_and_specs.format_ast_training_example(sample, include_asr_aux=True)
        self.assertEqual(row["task_token"], "<|ast:en|>")
        self.assertTrue(row["target_text"].startswith("<|ast:en|> "))
        self.assertTrue(row["aux_asr_target"].startswith("<|asr|> "))

    def test_studio_2b_and_tiny_tts_contracts(self) -> None:
        studio = global_packs_and_specs.Studio2BDistillConfig().estimate_size()
        self.assertTrue(studio["desktop_only"])
        self.assertGreater(studio["total_params_b"], 1.5)
        self.assertLess(studio["total_params_b"], 2.5)
        self.assertGreaterEqual(studio["min_host_ram_gb"], 16)

        tts_synth = global_packs_and_specs.SyntheticTinyTtsReference()
        self.assertIsInstance(tts_synth, global_packs_and_specs.TinyTtsCompanion)
        self.assertLess(tts_synth.spec.total_disk_mb, 25.0)
        audio = tts_synth.synthesize("Sent to Claude Code.", language="en")
        self.assertEqual(audio.sample_rate, 24000)
        self.assertLessEqual(audio.ttfa_ms, 60.0)
        self.assertTrue(np.all(np.isfinite(audio.pcm)))
        self.assertLessEqual(float(np.max(np.abs(audio.pcm))), 1.0)
        self.assertGreater(float(np.max(np.abs(audio.pcm))), 0.05)

        # Over-25 MB or online TTS specs must fail validation
        with self.assertRaises(ValueError):
            global_packs_and_specs.TinyTtsSpec(acoustic_model_bytes=20 * 1024 * 1024).validate()
        with self.assertRaises(ValueError):
            global_packs_and_specs.TinyTtsSpec(network_required=True).validate()


# ===========================================================================
# D6: Automated Pre-Ship Frontier Evaluation Gate (`eval_frontier_gate.py`)
# ===========================================================================

class TestEvalFrontierGate(unittest.TestCase):
    def _passing_inputs(self) -> dict:
        clean = [
            eval_frontier_gate.EvalClip(
                f"en-{i}", "en",
                "Open the terminal and run the local test suite",
                "Open the terminal and run the local test suite",
                group=f"spk{i}",
            )
            for i in range(6)
        ] + [
            eval_frontier_gate.EvalClip(
                f"ru-{i}", "ru",
                "Модель работает локально без интернета",
                "Модель работает локально без интернета",
                group=f"ruspk{i}",
            )
            for i in range(4)
        ]
        cs = [
            eval_frontier_gate.EvalClip(
                "cs-1", "ru-en",
                "Открой pull request в ветку main через git",
                "Открой pull request в ветку main через git",
                group="cs1",
                expected_latin_terms=("pull", "request", "main", "git"),
            ),
            eval_frontier_gate.EvalClip(
                "cs-2", "ru-en",
                "Собери GGUF файл для FastConformer и PyTorch",
                "Собери GGUF файл для FastConformer и PyTorch",
                group="cs2",
                expected_latin_terms=("GGUF", "FastConformer", "PyTorch"),
            ),
        ]
        stranger = [
            eval_frontier_gate.EvalClip(f"vl-{i}", "ru", "", "", group=f"cafe{i}", duration_s=15.0)
            for i in range(20)
        ]
        whisper = list(clean[:6])
        return {
            "clean_clips": clean,
            "code_switch_clips": cs,
            "stranger_clips": stranger,
            "whisper_clips": whisper,
            "bootstrap_draws": 200,
        }

    def test_frontier_gate_passes_on_compliant_candidate(self) -> None:
        report = eval_frontier_gate.evaluate_frontier_gate(**self._passing_inputs())
        self.assertTrue(report.passed, f"unexpected failures: {report.failures}")
        self.assertEqual(report.verdict, "PASS")
        self.assertEqual(report.gates["wrong_alphabet"]["stray_script_chars"], 0)
        self.assertEqual(report.gates["code_switch"]["preservation_score"], 1.0)
        self.assertEqual(report.gates["voice_lock"]["blank_rate"], 1.0)
        self.assertEqual(report.gates["voice_lock"]["stranger_leak_wpm"], 0.0)
        self.assertTrue(report.gates["nano_resource_budget"]["passed"])

    def test_stray_greek_in_english_fails_wrong_alphabet_gate(self) -> None:
        inputs = self._passing_inputs()
        # Simulates the yodas2_el Dec 21 regression: Greek letters leaked into accented English
        inputs["clean_clips"][0] = eval_frontier_gate.EvalClip(
            "en-0", "en",
            "Open the terminal and run the local test suite",
            "Open the τερμιναλ and run the local test suite",
            group="spk0",
        )
        report = eval_frontier_gate.evaluate_frontier_gate(**inputs)
        self.assertFalse(report.passed)
        self.assertIn("wrong_alphabet", report.failures)
        self.assertGreater(report.gates["wrong_alphabet"]["by_script"].get("GREEK", 0), 0)

    def test_stray_cyrillic_in_english_fails_wrong_alphabet_gate(self) -> None:
        inputs = self._passing_inputs()
        inputs["clean_clips"][1] = eval_frontier_gate.EvalClip(
            "en-1", "en",
            "Open the terminal and run the local test suite",
            "Open the терминал and run the local test suite",
            group="spk1",
        )
        report = eval_frontier_gate.evaluate_frontier_gate(**inputs)
        self.assertFalse(report.passed)
        self.assertIn("wrong_alphabet", report.failures)
        self.assertGreater(report.gates["wrong_alphabet"]["by_script"].get("CYRILLIC", 0), 0)

    def test_broken_code_switching_transliteration_fails_gate(self) -> None:
        inputs = self._passing_inputs()
        inputs["code_switch_clips"][0] = eval_frontier_gate.EvalClip(
            "cs-1", "ru-en",
            "Открой pull request в ветку main через git",
            "Открой пулл реквест в ветку мейн через гит",
            group="cs1",
            expected_latin_terms=("pull", "request", "main", "git"),
        )
        report = eval_frontier_gate.evaluate_frontier_gate(**inputs)
        self.assertFalse(report.passed)
        self.assertIn("code_switch", report.failures)
        self.assertLess(report.gates["code_switch"]["preservation_score"], 0.95)

    def test_voice_lock_stranger_leak_regression_fails_gate(self) -> None:
        inputs = self._passing_inputs()
        # Simulate Voice 5.1 style leakage into stranger-only café clips
        for i in range(4):
            inputs["stranger_clips"][i] = eval_frontier_gate.EvalClip(
                f"vl-{i}", "ru", "", "да конечно привет как дела сегодня", group=f"cafe{i}", duration_s=15.0
            )
        report = eval_frontier_gate.evaluate_frontier_gate(**inputs)
        self.assertFalse(report.passed)
        self.assertIn("voice_lock", report.failures)
        self.assertLess(report.gates["voice_lock"]["blank_rate"], 0.95)
        self.assertGreater(report.gates["voice_lock"]["stranger_leak_wpm"], 2.0)

    def test_whisper_30db_wer_blowup_fails_gate(self) -> None:
        inputs = self._passing_inputs()
        # Simulate Dec 21 -30 dB WER blowup (8.57% -> 30.56%)
        inputs["whisper_clips"] = [
            eval_frontier_gate.EvalClip(
                f"w-{i}", "en",
                "Open the terminal and run the local test suite",
                "Open terminal run local suite" if i % 2 == 0 else "the local test",
                group=f"spk{i}",
            )
            for i in range(6)
        ]
        report = eval_frontier_gate.evaluate_frontier_gate(**inputs)
        self.assertFalse(report.passed)
        self.assertIn("whisper_quiet_speech", report.failures)
        self.assertGreater(report.gates["whisper_quiet_speech"]["wer_delta"], 0.035)

    def test_over_budget_nano_spec_fails_frontier_gate(self) -> None:
        inputs = self._passing_inputs()
        inputs["nano_spec"] = distill_nano.NanoFastConformerSpec(n_layers=24, d_model=512, d_ff=2048, n_heads=8)
        report = eval_frontier_gate.evaluate_frontier_gate(**inputs)
        self.assertFalse(report.passed)
        self.assertIn("nano_resource_budget", report.failures)

    def test_grouped_bootstrap_wer_ci_bounds_and_determinism(self) -> None:
        clips = [
            eval_frontier_gate.EvalClip("c1", "en", "one two three four", "one two three four", group="g1"),
            eval_frontier_gate.EvalClip("c2", "en", "one two three four", "one five three four", group="g2"),
            eval_frontier_gate.EvalClip("c3", "en", "one two three four", "one five six four", group="g3"),
            eval_frontier_gate.EvalClip("c4", "en", "one two three four", "one two three four", group="g4"),
        ]
        r1 = eval_frontier_gate.compute_wer_with_ci(clips, draws=400, seed=77)
        r2 = eval_frontier_gate.compute_wer_with_ci(clips, draws=400, seed=77)
        self.assertEqual(r1, r2)
        self.assertEqual(r1.n_groups, 4)
        self.assertLessEqual(r1.ci_low, r1.wer)
        self.assertLessEqual(r1.wer, r1.ci_high)
        self.assertGreater(r1.ci_high, r1.ci_low)

    def test_whisper_normalized_delta_reported_when_provided(self) -> None:
        inputs = self._passing_inputs()
        inputs["normalized_whisper_clips"] = list(inputs["clean_clips"][:6])
        report = eval_frontier_gate.evaluate_frontier_gate(**inputs)
        self.assertTrue(report.passed)
        self.assertIn("normalized_wer_delta", report.gates["whisper_quiet_speech"])
        self.assertEqual(report.gates["whisper_quiet_speech"]["normalized_wer_delta"], 0.0)


if __name__ == "__main__":
    unittest.main()
