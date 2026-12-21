# OpenRamble v4 Frontier Model Suite (`research/voice-2026-11/v4-frontier/`)

Offline-verified model specifications, distillation steps, training recipes, multi-head GGUF
schemas, private on-device LoRA adaptation, global expansion specs, and automated pre-ship gates.

All code in this directory runs 100% locally on CPU (pure Python + NumPy, optional PyTorch
mirror) with zero network access and zero cloud GPU spend.

## Directions (`D1`–`D6`)

| Dir | Track IDs | Script | Model / Artifact Budget | Mandatory Pass Gates |
|---|---|---|---|---|
| **D1** | `m-nano-45mb` | [`distill_nano.py`](distill_nano.py) | 12L FastConformer, `d_model=256`, 4 heads, `sub_ch=128`, **37.26M** params; **29.56 MiB** GGUF (`Q4_K` enc + zero-copy `Q8_0` dec); peak RSS **39.21 / 43.53 / 48.33 MiB** at 10s / 20s / 30s (**<45 MiB** disk & **<50 MiB** iOS keyboard ceiling) | `disk_mb < 45.0`, `peak_total_rss_mb(10s/20s/30s) < 50.0`, encoder MSE + TDT logit KL loss monotonically decreasing |
| **D2** | `m-voice-lock`, `m-nfo-kd`, `m-whisper`, `m-code-switch` | [`recipe_v6_unified.py`](recipe_v6_unified.py) | Parakeet Ultra 0.6B (~41 GB VRAM on 1x L40S / H200); FiLM `256-d` (rank 64) + 80 ms FDDT `4-d`; NFO-KD weight `0.35` | `yodas2_el` unconditionally blocked; `golos` blocked pending licence; EN & RU real-room café both `>= 4%` and balanced `<= 2x`; `lock_off_empty_weight >= 6.0`; whisper `-20..-35 dB` floor-checked; RU-EN code-switch `>= 5%` |
| **D3** | `m-semantic-eou`, `m-affect-inline`, `m-overlap-diar` | [`multihead_adapters.py`](multihead_adapters.py) | Shared encoder 80 ms stream `[T, 1024]`: EOU (**0.41 MiB**), Affect-Inline (**5.04 MiB**, hard ceiling **<= 18 MiB**), 4-speaker Sortformer/DiCoW Diarization (**2.51 MiB**); combined **7.96 MiB** | `ore_heads.h` GGUF schema uniqueness & shape checks; Affect head `<= 18 MiB`; bounded `p_end_of_turn` / valence `[-1,1]` / arousal `[0,1]` / `[T, 4]` overlap matrix |
| **D4** | `m-personal-lora` | [`personal_lora.py`](personal_lora.py) | 24L × 5 attn projections (`q,k,v,out,pos`), rank 8 = **1.97M** params; **3.75 MiB** FP16 / **1.99 MiB** `Q8_0` export | Trains only on `user_approved=True` local takes; zero transcripts in exported bytes; automatic rollback if held-out clean WER regresses `> +0.2 pp` or stray scripts rise |
| **D5** | `m-lang-packs`, `m-ast-translate`, `m-studio-2b`, `m-tiny-tts` | [`global_packs_and_specs.py`](global_packs_and_specs.py) | Additive packs (base `0..8191` frozen); `<\|ast:en\|>` task token; Studio 2B (**2.03B** params, **1,105.8 MiB** `Q4_K`, desktop `>= 16 GB` RAM); Tiny TTS (**18.0 MiB**, `<25 MiB` ceiling, **35 ms** TTFA) | Base 25-EU IDs `0..8191` bit-identical; `yodas2_el` rejected in `greek_v2`; AST prompt/target validation; Tiny TTS strictly offline & `<25 MiB` |
| **D6** | Automated Pre-Ship Gate | [`eval_frontier_gate.py`](eval_frontier_gate.py) | Pure Python + NumPy evaluation gate + unit suite | Clean WER 95% grouped bootstrap CI; **0 stray-script chars**; code-switch Latin preservation `>= 95%`; Voice Lock blank rate `>= 95%` & stranger leak `<= 2.0 wpm`; Whisper delta `<= +3.5 pp`; Nano `<45 MiB` disk & `<50 MiB` RAM |

## Dec 21 Model Audit Invariants Enforced in Code

1. **No `yodas2_el` / mandatory wrong-alphabet gate**: `yodas2_el` introduced stray Greek glyphs in
   accented English. Both `recipe_v6_unified.py` and `global_packs_and_specs.py` reject `yodas2_el`,
   and `eval_frontier_gate.py` fails any candidate emitting stray-script characters (`max=0`).
2. **Whisper loudness & gain normalization**: A `-30 dB` drop previously degraded WER from
   `8.57% -> 30.56%`. `recipe_v6_unified.py` couples `-20..-35 dB` floor-guarded augmentation with
   pre-recognition gain normalization (`normalize_quiet_audio`), and `eval_frontier_gate.py` gates
   the quiet-speech WER delta (`<= +3.5 pp`).
3. **High lock-off empty reward weight (`>= 6.0`)**: Dropping lock-off silence weight to `0.5` in
   Voice 5.1 caused 2,203 stray Russian insertions vs Voice 3's 212. `validate_recipe()` enforces
   `lock_off_empty_weight >= 6.0` globally and on every curriculum stage.
4. **Licence hygiene**: `golos*` stays excluded by default pending legal sign-off; MIT-licensed
   GigaAM (`gigaam-v3-rnnt`) is permitted as an optional Russian teacher.
5. **EN + RU real-room café parity**: Fixes the 0-RU-café sampler bug by validating both English
   and Russian real-room café shares (`>= 4%` each, imbalance `<= 2.0x`) and verifying actual
   sampled batches.

## Local Offline Verification

```bash
# Full unit suite (verifies both passing configs and every failure/regression guard)
python3 -m unittest discover -s research/voice-2026-11/v4-frontier/tests -v

# Standalone Nano budget calculator
python3 research/voice-2026-11/v4-frontier/distill_nano.py

# Standalone Frontier Gate self-check
python3 research/voice-2026-11/v4-frontier/eval_frontier_gate.py --self-check
```
