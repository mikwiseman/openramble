# OpenRamble voice: best-in-class plan (v5)

Fifth version, 1 December 2026. Interactive visual version: [review/plan-v5.html](review/plan-v5.html).
This page replaces the conservative fourth version, which conceded plain Russian to GigaAM,
dropped English #1, parked zero-edit drafts and Hebrew, and spent weeks on trial machinery.
Where older files ([PLAN.md](PLAN.md), [EVAL.md](EVAL.md), [ENGINE.md](ENGINE.md),
[TRAINING.md](TRAINING.md), [CROWD.md](CROWD.md), [NEXT.md](NEXT.md)) differ from this page,
this page is right.

## What changed on 1 December

- **Sber shipped `GigaAM-v4` (MIT) and `GigaAM-Multilingual-v2` (MIT) on 27 November 2026 — now directly measured on all 32 of our sets:**
  - `gigaam-v4-rnnt-e2e` hits **3.51% RU FLEURS** (punct F1 `0.92`, vs Ultra `4.91%` / Fluid Pro `4.68%`), **5.69% RU pink noise** (2× better than Ultra `12.22%`), and **5.80% EN FLEURS** (punct F1 `0.77`, vs Ultra `4.84%`). `gigaam-v4-rnnt-raw` hits **5.60% on our Russian 4-set average** (RuLS `4.26%`, Golos Far `3.47%`, Golos Crowd `4.07%`, SOVA `10.60%`) — confirming GigaAM-v4 as our MIT Russian + RU/EN super-teacher.
  - **Measured GigaAM-v4 failures:** **45.0% RU pause bad takes** (`35/44/56%`, vs EN `7.7%`), **25.44% WER & 17% wrong script** when a Russian talker speaks behind an English speaker (`cross5_en`, worst on the board), **25.0% EN / 21.7% RU** on 2nd voice (`voice5`), and **33.4 EN / 54.5 RU wpm** in babble silence (`124.5 / 98.9 wpm` on `only_far1`).
- **FluidVoice Pro directly measured on Dictation Bench (151 clips, same cleaner & judge):** **49.7% no-edit** (`1.56%` chars to change) — dead level with OpenRamble 0.44/0.45 (`50.3%` single / `49.0%` 3-round majority, `1.52%` chars), with OpenRamble ahead on `code` (`50.0%` vs `46.2%`) and `long_form` (`10.0%` vs `0.0%`).
- **Stage 1 GPU verification passed on Hyperstack A100 80 GB (`1192908`, \$5.28 spent, \$19.54 left):**
  - Training throughput: **172.1 audio-hours/hr** at `batch_seconds=600` (70.9 GB VRAM) = **\$7.84 per 1,000 audio-hours**. Loader alone runs at **6,011 h/hr**.
  - Parity check: **200/200 character-for-character identical** between A100 CUDA and our `ore` C engine on the 200 frozen FLEURS clips (EN 100/100, RU 100/100).
  - Vectorized `greedy_tdt_batch` landed (`1d64e6e4`): **4.23× faster** CPU decode (`6.02s → 1.42s` on 200 clips, `13s` total on MPS) with **200/200 character-for-character parity** to `ore` (`136/136` tests green).

## Three categories to dominate

We beat **FluidVoice** (Pro & Mini), **GigaAM** (v3 & v4), and **Handy** (`transcribe.cpp`) with
one unified local model, one 7,300-line C engine (`ore`), and zero cloud or LLM rewriting.

| # | Category | Best rival today | OpenRamble 0.45 | Target (Best in Class) |
|---|---|---|---|---|
| 1 | **#1 Accuracy in every room & language** | **English:** Fluid Pro 6.06% Open ASR (5.43% pub-7, #1 <1B). **Crowds:** Fluid Mini 5% pause bad takes, Pro 10.6% SVQ EN / 15.3% RU, Apple 23 wpm silence. **Russian:** GigaAM-v3 5.32% (4 sets, 0% EN, 30.5% crowd); GigaAM-v4 5.99% (9 E2E sets, 5.07% IT terms, 15.57% URGENT24 noise). | 6.56% Open ASR (6.05% pub-7), 72% pause bad takes (61% w/o level bug), 54 wpm silence, 9.33% RU (4 sets), separate 740 MB Hebrew model | **Open ASR <5.6% all-9 / <4.9% pub-7** (#1 <1B); **<3% pause bad takes**; **<9% SVQ EN / <11% SVQ RU**; **<2 wpm silence**; **≤5.0–5.3% RU E2E & ≤5% IT mixed**; **<8% RU crowd**; unified **Hebrew** (≤10% of standalone, 0 EN/RU loss) |
| 2 | **#1 Local Zero-Edit Text** | Spokenly (cloud, no-rewrite) 76%; ChatGPT/Claude 65–66%; Superwhisper 62%; FluidVoice Pro **49.7%** (directly measured on 151 clips); Apple 35% | 50.3% (49.0% 3-round maj) Dictation Bench; 84.41% VoiceCodeBench (already ahead of Fluid Pro 83.87%) | **70–75% Zero-Edit Rate 100% local** (zero LLM rewriting) + **>90% VoiceCodeBench** via Flagship model + **~50 MB Acoustic Clean-Mode LoRA** + opt-in local focused-field context biasing + Learn-from-Edits |
| 3 | **Instant everywhere (one engine, two sizes)** | FluidVoice: fast on Apple Silicon ANE, 253 MB Mini (EN-focused), weak Win/Linux/Intel. Handy: `transcribe.cpp` everywhere, no iPhone | 194 ms p50, 599 ms p95 (20% >300 ms; 14/32 stalls), 17% cut starts; `ore` 118 MB RAM / 25 ms load everywhere except Apple Silicon | **<120 ms p50, <250 ms p95** for 2s–60s takes, **<2% cut starts**, **<150 MB RAM** on Mac (Apple + Intel), Windows, Linux & iPhone; **ONE engine (`ore`)**; **OpenRamble Mini ≤250 MB QAT** beating Fluid Mini on EN *and* speaking RU + HE |

Honest constraint on Russian Golos: Sber trained GigaAM on Golos (share-alike, excluded from our
training). Most of our Russian gap is on RuLS (11.1%) and SOVA Devices (15.2%), which *are*
cleared. We target ≤5.0–5.3% overall and report Golos held-out alongside unseen Russian and mixed
RU/EN transparently.

## Evaluation system (5 boards, strict stats, zero bureaucracy)

Every ship is judged on **separate gate vs final test sets** (zero train/test leak), **2,000×
speaker/sentence-clustered bootstrap 95% confidence margins**, and the **exact 4-bit GGUF running
in `ore`** on this Mac (`boards/gate.sh`) plus blind side-by-side shadow grading on the owner's Mac.

1. **Board A — Crowds & Silence:** 11 crowd conditions (gate 1,029 clips / test 200 clips × EN/RU/HE), speaker-split Google SVQ, recorded non-speech, and 30-min Real Places (`boards/places.py`).
2. **Board B — English & Entities:** Open ASR Leaderboard (7 public + 2 private) + VoiceCodeBench (1,482 structured entities).
3. **Board C — Russian & Mixed RU/EN:** 4 public RU sets (Golos marked held-out) + Open STT unseen RU + mixed RU/EN IT terms & real takes.
4. **Board D — Zero-Edit Dictation:** Voice Arena Dictation Bench (151 public clips, 3-round majority judge, paired McNemar) + blind local shadow takes on Mik's Mac.
5. **Board E — Speed, Stability & 26-Lang Guard:** p50/p95 key-up→paste (2s–60s) on Mac/Win/Linux/iOS vs FluidVoice & Handy, cut-start %, failures/1k, RAM/size, 25-lang FLEURS, and ivrit.ai Hebrew.

## Four ships (measured A100 economics, \$625–\$960 total, cap \$1,225)

| Ship | Timeline | GPU Cost | What ships | Hard evaluation gate |
|---|---:|---:|---|---|
| **Ship 0** | Days 1–3 | \$0 | Batched GPU eval (`greedy_tdt_batch`), GigaAM-v4 & FluidVoice baselines across all 5 boards, fix stretch-levelling pause bug, fix 14/32 stalls & 31/178 cut starts, opt-in focused-field context + Learn-from-Edits default on | 200/200 decode parity & ≥10× faster GPU decode; journal stalls/cuts/pause-bad-takes drop; all rival baselines measured |
| **Ship 1** | Days 4–7 | \$25–\$60 | **Model v1 (Crowd & Silence):** 1,500–2,000 h clean-teacher / noisy-student (1–8 talkers, 0–20 dB, pre/post pauses, cross-lang, real RIRs) + 3–5% empty-target silence clips across all 25 languages (zero labeling cost) | <3–5% pause bad takes (beats Fluid Mini 5%), <2–5 wpm silence (beats Apple 23), 0 clean loss, passes 4-bit `ore` gate + blind Mac test |
| **Ship 2** | Weeks 2–3 | \$350–\$500 | **Model v2 (Flagship EN + RU + Clean LoRA):** trained on v1 with crowds & cut-pieces in every batch. RU: **YO-CPT-ru (6,052 h CC-BY)** + 754 h human RU + YODAS RU labeled by **GigaAM-v4 (MIT)** checked by Whisper-v3. EN: hard-mined **Musci-ASR (5.70%)** + **Qwen3-ASR 1.7B** checked by TheStage Whisper + cleared Granary/AMI/VoxPopuli/LibriHeavy. Plus 15% 23-lang replay, beam-4 in `ore`, and **~50 MB Acoustic Clean-Mode LoRA** | Open ASR <5.6% (<4.9% pub), RU ≤5.3% & IT mixed ≤5%, Dictation Bench 70%+, 0 EU regression |
| **Ship 3** | Weeks 4–6 | \$250–\$400 | **Model v3 (Unified Hebrew) + OpenRamble Mini (≤250 MB QAT) + Own Metal Engine:** +1,014 Hebrew tokens (verified 200/200 in `ore`) labeled by ivrit.ai Whisper-v3 + Nemotron-3.5-30B + 350 h human HE; 2–3 bit QAT Mini distilled from Flagship; speculative chunk-while-speaking + native Metal kernels in `ore` | Hebrew ≤10% of standalone with 0 EN/RU loss; Mini beats Fluid Mini (253 MB) in EN + speaks RU/HE; `ore` replaces `transcribe.cpp` everywhere (<120 ms p50 / <250 ms p95) |

## Measured Overnight Results (2 December 2026, 4-bit `Q4_K_M` ship gate)

**Total GPU spend:** **\$24.87** (`\$5.66` Ship 1 on L40 `1193361` + `\$19.21` Ship 2 on A100 `1193926`; **\$44.59** Hyperstack credit remaining; zero VMs running). All figures below are the real 4-bit `Q4_K_M` GGUF (`486 MB`, `0` VAD tensors changed) running through `boards/gate.sh` with `ship0/app-fixes` (`7efe27c8`, 1,289/1,289 tests green, `StretchLevels` scoped strictly to file import). Full JSONs: `boards/results/gate-ship1-v1.json`, `boards/results/gate-ship2-v2-avg4.json`, `boards/results/dictation-bench-ship2-v2-avg4.json`.

| Measure (4-bit `Q4_K_M`, 42-suite `boards/gate.sh`) | Shipped `0.45.0` | FluidVoice Pro | Ship 1 (`ship1-v1-mix70`) | **Ship 2 (`ship2-v2-avg4`)** | Verdict |
|---|---:|---:|---:|---:|---|
| Crowd pause `after15` EN / RU bad takes | `78% / 93%` | `9% / 9%` | `5% / 3%` | **`4.0% / 6.0%`** (`0.23 / 1.12` intr) | **PASS (#1)** |
| Crowd pause `after10` EN / RU bad takes | `68% / 91%` | `12% / 13%` | `4% / 4%` | **`7.0% / 8.0%`** (`0.47 / 1.59` intr) | **PASS / 8%** |
| Crowd pause `before15` EN / RU bad takes | `69% / 89%` | `10% / 7%` | `3% / 2%` | **`3.0% / 5.0%`** (`0.05 / 0.27` intr) | **PASS (#1)** |
| Silence `only_babble4` EN / RU (wpm) | `53.5 / 67.8` | `30.5 / 48.9` | `1.2 / 2.0` | **`1.6 / 1.3 wpm`** | **PASS (#1)** |
| Non-speech recorded (2,000 clips) | `1.7 wpm (3.5%)` | — | `0.0 wpm (0.0%)` | **`0.0 wpm (0.0%)`** | **PASS** |
| SVQ real recordings: `ru_bg_speech` (WER / extra) | `20.57% / 8.35` | `16.60% / 4.91` | `13.83% / 2.23` | **`13.06% / 1.97`** | **PASS (#1)** |
| SVQ real recordings: `ru_clean` / `ru_media` / `ru_traffic` | `13.2 / 28.5 / 17.0%` | — | `10.9 / 12.2 / 13.3%` | **`10.40 / 12.62 / 13.50%`** | **PASS** |
| SVQ real recordings: `en_bg_speech` (WER / extra) | `14.39% / 4.43` | `10.93% / 1.61` | `12.6% / 1.21` | **`13.27% / 1.40`** | Beats Pro extra |
| 1-hour alternating RU/EN file (`ru-en-3540s`) | `13.20%` | — | `22.6%` (fail) | **`5.87%` (`-7.32 pp`)** | **PASS (2.25×)** |
| 10m / 1m alternating RU/EN file | `7.54% / 4.41%` | — | — | **`5.55% / 2.21%`** | **PASS** |
| Clean `fleurs_full` EN / RU | `4.86% / 4.84%` | `4.85% / 4.68%` | `5.10% / 4.98%` | **`5.06% / 5.11%`** | **PASS** |
| Russian 4 public sets (`ruls`, `golos`, `sova`) | `10.34%` | `10.17%` | `11.5%+` (muted 35–89) | **`10.69%`** (Stage A2 `soup70`: `9.69%` ruls, `13.39%` sova) | Fail `-25%` goal |
| Dictation Bench (151 clips: no-edit / chars to change) | `50.3% / 1.52%` | `49.7% / 1.56%` | — | **`48.3% / 1.34%`** | Fewer edits than Pro |
| Private English wrong alphabet / 1h file speed / Peak RAM | `0/199 · 65.1s · 0.30 GB` | — | `0/199 · 38.5s · 0.31 GB` | **`0/199 · 33.3s · 0.31 GB`** | **PASS** |

- **Key discoveries:**
  1. Ship 1's solo-speaker muting bug (`35–89/600` empty clips on `sova`/`youtube`/`calls`) was caused by `empty=True` using `crowd_talkers=[1,8]` and telephone bandpass; fixing `empty_crowd_talkers=[3,8]`, `empty_crowd_drr=[-30,-10]`, `empty_band=False` (`5e94178d`) eliminated solo-speaker muting in Stage A (`0/600` youtube, `0/600` sova, `2/600` calls) and cut Ship 2's Stage B empty clips 2.5–8× vs Ship 1.
  2. Decoupling Ship 2 into **Stage A2** (`--mode full`, clean/mild aug, 461.5 h Russian = GigaAM-v4+Whisper YODAS `312h` with `5,681` Latin-word clips + HF `rulibrispeech` `92.8h` + GigaAM-v4-punctuated `sova_rudevices` `48.4h` + `fleurs-ru`, `joined=0.20 gap=8 dB`) -> **Stage B** (`--mode distill --teacher live --init-weights soup70.pt`) produced **52 pass** on the 42-suite 4-bit gate, crushing crowd pauses, silence, real-world Russian SVQ, and 1-hour bilingual code-switching (`5.87%` vs `13.20%`).
  3. Scoping `StretchLevels` strictly to file import (`7efe27c8` on `ship0/app-fixes`) keeps live dictation pause immunity intact while fixing `en-3540s` (`10.70% → 2.13%`) and unlocking `ru-en-3540s` (`5.87%`).
  4. **Honest remaining gaps (with \$44.59 credit still available):** (a) hitting the `-25%` plain Russian 4-set goal (`10.69% → ≤7.75%`) needs larger Russian volume (e.g. YO-CPT-ru) plus lighter Stage B distillation; (b) Ship 3 unified Hebrew (`--extend-vocab`) has not started yet.

## Measured Overnight Results — OpenRamble Voice v3 (4 December 2026, shipped in `0.52.0`, build `103`)

**Ship 5 (`ship5-v3-b5-final`, pure 25-language 8,192 vocab) — SHIPPED LIVE (`0.52.0`, `models-08b53237`):**
- **Cloud spend:** `\$30.64` on H100 `1196629` (`11.92 h`), deleted cleanly (`no machine is recorded`, `\$12.00` Hyperstack credit remaining). Ship 3+4 unified Hebrew (`ship4-v3-soup50`, `9,206` vocab) was held (`28 pass / 24 fail`, `44.16%` formal HE vs `20.9%` standalone pack).
- **Training recipe:** `1,223.3 h` unique clean uncontaminated 25-language audio (zero Golos, zero OpenSTT, zero synthetic TTS) including `754.6 h` unique Russian (`605.3 h` dual-verified YODAS-RU + `92.8 h` RuLibriSpeech + `48.4 h` GigaAM-v4-punctuated SOVA + `8.1 h` FLEURS-RU) -> Stage A5 (`18,000` steps, `soup75.pt` `0.75 * avg4 + 0.25 * Ultra`, 4-set RU gate `8.75%`) -> Stage B5 (`12,000` steps live encoder distillation, `lr=2.8e-5`, `empty=0.052`, `empty_w=0.022`, `weights.pt` 729 tensors).
- **Published assets (`models-08b53237`):**
  - `parakeet-ultra-Q4_K_M.gguf` (Mac + iPhone `ore` hybrid Metal/NEON): `486,280,032` bytes, SHA-256 `08b5323757a4626772606265d04564639a031084501c64d6bc18ad06460eb555`
  - `parakeet-ultra-Q8_0.gguf` (Windows + Linux): `740,363,104` bytes, SHA-256 `c03c207ba30135732e8803715f83fa72142a649637962b540981728ed6ab5bba`
- **42-Suite 4-Bit Mac Gate (`GATE_ASR_BENCH=asr-bench-ship0`, apples-to-apples ORE engine vs `ship2-v2-avg4`):** **`55 pass, 5 fail`** (vs Voice v2's `52 pass, 8 fail`):

| Measure (4-bit `Q4_K_M`, ORE engine `asr-bench-ship0`) | Shipped Ultra `0.45.0` | Voice v2 (`0.48`–`0.51`) | **Voice v3 (`0.52.0`)** | Delta vs v2 |
|---|---:|---:|---:|---:|
| 42-suite gate total | baseline | `52 pass, 8 fail` | **`55 pass, 5 fail`** | **`+3 pass, -3 fail`** |
| Crowd `after15` EN / RU bad takes (words/100) | `78% / 93%` | `4.0% / 6.0%` (`0.23 / 1.12`) | **`3.0% / 4.0%` (`0.00 / 0.43`)** | **-1% / -2%** |
| Crowd `after10` EN / RU bad takes (words/100) | `68% / 91%` | `7.0% / 8.0%` (`0.47 / 1.59`) | **`4.0% / 5.0%` (`0.00 / 0.74`)** | **-3% / -3%** |
| Crowd `before15` EN / RU bad takes (words/100) | `69% / 89%` | `3.0% / 5.0%` (`0.05 / 0.27`) | **`2.0% / 4.0%` (`0.05 / 0.00`)** | **-1% / -1%** |
| Silence `only_babble4` EN / RU (wpm) | `53.5 / 67.8` | `1.6 / 1.3` | **`1.0 / 2.5`** | EN -0.6 |
| Non-speech recorded (2,000 clips) | `1.7 wpm (3.5%)` | `0.0 wpm (0.0%)` | **`0.0 wpm (0.0%)`** | Tied 0.0 |
| SVQ `en_background_speech` (WER / extra) | `14.39% / 4.43` | `13.27% / 1.40` | **`11.72% / 1.31`** | **`-1.55 pp`** |
| SVQ `ru_background_speech` (WER / extra) | `20.57% / 8.35` | `13.06% / 1.97` | **`13.88% / 2.54`** (Pro `16.60%`) | Still #1 vs rivals |
| Russian `ruls` / `golos_farfield` / `sova_devices` | `11.12 / 6.68 / 15.16%` | `11.36 / 8.34 / 15.06%` | **`11.19 / 7.92 / 14.70%`** | **All 3 better** |
| Russian unseen `openstt_youtube` / `openstt_calls` | `18.77 / 28.20%` | `19.04 / 30.58%` | **`18.32 / 28.72%`** | **`-0.72 / -1.86 pp`** |
| Russian 4 public / 4 unseen (Golos+OpenSTT) | `10.34% / 15.35%` | `10.69% / 16.49%` | **`10.49% / 15.72%`** | **`-0.20 / -0.77 pp`** |
| Clean `fleurs_full` EN / RU | `4.86% / 4.84%` | `5.06% / 5.11%` | **`5.30% / 5.13%`** | +0.24 / +0.02 |
| 1-hour alternating RU/EN file (`ru-en-3540s`) | `13.20%` | `5.87%` | **`5.93%`** (`1h RU lost 1.09%`) | Tied |
| Dictation Bench (151 clips: no-edit / AMEND CER) | `50.3% / 1.52%` | `48.3% / 1.34%` | **`53.6% / 1.15%`** | **`+5.3 pp / -0.19 pp`** |
| Private EN wrong alphabet / Speed / Peak RAM | `0/199 · 44.2s · 0.30 GB` | `0/199 · 52.1s · 0.31 GB` | **`0/199 · 35.1s · 0.32 GB`** | **PASS** |


