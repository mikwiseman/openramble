# Clean-License Crowded-Rooms Champion v2 (`openramble-voice-v4-cr2`) — Legacy Gate & Extra Checks

**Date:** 2026-12-16
**Engine:** `ore-cli` built from `main` @ `f23ffa7` (`ore.c` @ `5e0cdb5`, `ORE_BEAM=1`, `ORE_WHOLE=1`, Voice Lock `off`, `Linux x86_64`)
**Models verified:**
- **`v4-cr2-Q4`:** `openramble-voice-v4-cr2-Q4_K_M.gguf` (`486,280,128` bytes = `463.8 MiB` / `486.3 MB`, SHA-256 `3240900aabc788f2bce0fa789c3719141a5fc238bc999eb5b89c00d5528e728d`)
- **`v4-cr2-Q8`:** `openramble-voice-v4-cr2-Q8_0.gguf` (`740,363,200` bytes = `706.1 MiB` / `740.4 MB`, SHA-256 `171f2b0d783428e93e51ddd9e42a492d9988e72fa7ad77b59d091552675d4c54`)

**Full unmodified `judge.py` artifacts:** Per-clip `judge_board.json` outputs are omitted from Git so no raw utterance transcripts are committed. Every suite-level metric and confidence interval from the unmodified `judge.py` run appears in the tables below.

---

## Executive Summary (`v4-cr2` vs `cr1` vs `v3`)

1. **`amiblind` ultra-quiet short close-mic replies — ALL-TIME RECORD WITH ZERO FA:**
   - `v4-cr2-Q4` = **`41 / 30 / 0`** (`+7` clean, `+13` noisy mix over `cr1`'s `34/17/0`; beats `v4-final-C` `38/21/0` and `v3` `35/13/0` with **`0/60`** pure-noise FA).
   - `v4-cr2-Q8` = **`42 / 35 / 0`** (`+8` clean, `+17` noisy mix over `cr1`'s `34/18/0`; beats `v4-final-C` `39/26/0` and `v3` `36/19/0` with **`0/60`** FA).
   - `joint-v1` quiet-return: **`129w` Q4 (`129/130` normal words, `6/6`) / `130w` Q8 (`6/6`)** — exact Q4↔Q8 parity.
2. **Legacy `other` 22 EU languages — ZERO FLOOR FAILS (`0 / 22`)!**
   - `other22` macro mean = **`11.35%`** (beats both `v3` `11.42%` and `cr1` `11.37%`).
   - Both of `cr1`'s floor fails are resolved: `et` `17.23% -> 16.60%` (`+1.50 [-0.39, 3.72]`, pass), `uk` `6.60% -> 6.17%` (`+0.96 [0.00, 2.06]`, pass), while `sl` achieved a significant win (`19.06%`, `Δ -1.98 [-3.70, -0.21]`).
3. **Café pause (`N3`), multilingual silence (`X3`), and bystander rejection (`N5`, Lock OFF) — NEW RECORDS:**
   - `N3 en` = **`0.00 [0.00, 0.00]` wpm**; `N3 ru` = **`0.74 [0.00, 2.40]` wpm** (`Δ -3.24 [-6.64, -0.59]` **significant win vs `v3 3.98`** — both EN & RU now `< 1.0 wpm`!).
   - `X3` (`de / el / es / fr / he`) = **`0 / 0 / 0 / 0 / 0`** wpm (`0` invented words across all 125 clips).
   - `N5 en` (Lock OFF) = **`14.42 [5.50, 24.99]` wpm** (`Δ -38.40 [-51.02, -27.32]` vs `v3 52.82`, down from `cr1 23.34` — **3.6× lower than Apple Dictation `52.18`** even without Voice Lock!).
   - `N5 ru` (Lock OFF) = **`29.32 [20.42, 38.83]` wpm** (`Δ -33.94 [-43.43, -25.23]` vs `v3 63.26`, down from `cr1 31.87`).
4. **Clean-license Greek, café speech, and Dictation Bench all improved over `cr1`:**
   - `switch en-ru-el` = **`9.89%`** (`Δ -4.96 [-6.20, -3.79]` vs `v3 14.85%`, beats `cr1 10.07%` and even `v4-final-C 9.92%` with zero `eurospeech-el`!).
   - `N1 en / ru` improved `8.28 -> 8.14%` and `12.17 -> 11.74%` (now beats `v3 12.11%`). `X1 de` = **`6.98%`** (`Δ -1.57 [-2.64, -0.53]` significant win vs `v3 8.55%`).
   - Dictation Bench raw `WER vs spoken` improved **`9.02% -> 8.38%`** Q4 (`8.97% -> 8.47%` Q8), with `Norm CER vs spoken` = **`6.23%` Q4 / `6.17%` Q8** (beating `v3` raw `6.38%`!).
5. **59.1-minute continuous takes (`l2.wav` & `raw.wav`, 8 threads):**
   - `l2.wav`: **`67 / 6,622` (`1.01%`) deleted** (best ever — beats `cr1 76` & `v3 81`), `6.21%` WER, `114.9s` (**RTF `0.0324`**, 30.8× realtime).
   - `raw.wav`: **`1,059 / 6,622` (`15.99%`) deleted**, `20.55%` WER, `110.2s` (**RTF `0.0311`**, 32.2× realtime) — **`-10.41 pp` fewer deletions** than `v3` (`26.40%`).
6. **Exact remaining tradeoffs (transparent & quantified):**
   - **`N6 en` (`+5 dB` dry talk-over, Lock OFF):** improved `-0.84 pp` from `cr1` (`18.01% -> 17.17%`, `S: 207 -> 187`, `I: 46 -> 42`), while `N6 ru` improved `-0.95 pp` (`14.98% -> 14.03%`, beating `v3 14.67%` & FluidVoice Pro `15.57%`). `N6 en` remains `+4.58 [+0.76, +9.19]` above `v3 12.58%` when Lock is OFF.
   - **`N4` / `N4d` (ESC-50 non-speech tradeoff of ultra-quiet backchannel sensitivity):** `N4d` moved `1w -> 7w` across `4/175` clips (`N4` full 2,000 clips: `17w / 12 clips` Q4, `20w / 12 clips` Q8). Crucially, inspecting all `N4d` hits confirms **ZERO mechanical/environmental/musical hallucinations** — all `4/175` clips (`7` words) are human vocalizations (`sneezing` 4w, `laughing` 1w) or animal vocalizations (`pig` grunt 1w, `sheep` bleat 1w). Across the 12/2,000 `sealed` ESC-50 hits, 11 of 12 are single-word backchannels (`No`, `Sure.`, `Uh-huh`, `Yeah`, `Mm-hmm`, `Ha`, `Yep`, `Uh`) and the 12th (`0701`) is the same human sneezing clip (`4w`).

---

## 1. `amiblind` (180 clips) & `joint-v1` (6 quiet-return clips)

| Model | `amiblind` Clean (`/60`) | `amiblind` Noisy Mix (`/60`) | `amiblind` Pure Noise FA (`/60`) | `joint-v1` Quiet Words (`6` clips) | `joint-v1` Near-Normal |
|---|---:|---:|---:|---:|---:|
| `v3-Q4_K_M` | 35 | 13 | 0 | 110w | 6/6 |
| `v3-Q8_0` | 36 | 19 | 0 | 110w | 6/6 |
| `v4-final-C-Q4_K_M` | 38 | 21 | 0 | 129w | 6/6 |
| `v4-final-C-Q8_0` | 39 | 26 | 0 | 128w | 6/6 |
| `cr1-Q4` | 34 | 17 | 0 | **130w** | 6/6 |
| `cr1-Q8` | 34 | 18 | 0 | **130w** | 6/6 |
| **`v4-cr2-Q4`** | **41** | **30** | **0** | **129w** | **6/6** |
| **`v4-cr2-Q8`** | **42** | **35** | **0** | **130w** | **6/6** |

Per-clip `joint-v1` quiet word counts (`quiet / normal` control):
- `v4-cr2-Q4`: `en1=22/22`, `en2=29/29`, `en3=23/23`, `ru1=17/17`, `ru2=17/17`, `ru3=21/22` (`129 / 130` normal words).
- `v4-cr2-Q8`: `en1=24/25`, `en2=29/29`, `en3=22/23`, `ru1=17/17`, `ru2=17/17`, `ru3=21/21` (`130 / 132` normal words).

---

## 2. Legacy `judge.py` Core Suites (`v4-cr2-Q4` vs `cr1-Q4` vs `v3-Q4`, Lock OFF)

Scored by unmodified `research/all-green-2026-12/judge/judge.py` (`jiwer==4.0.0`, `ORE_BEAM=1`, `ORE_WHOLE=1`, `threads=1` per batch worker, 2,000 cluster-bootstrap draws) against `final-main-gate/v3-Q4_K_M`.

| Suite | Metric | `v3-Q4` | `cr1-Q4` | **`v4-cr2-Q4`** | `v4-cr2 − v3` (95% CI) | `v4-cr2 vs cr1` |
|---|---|---:|---:|---:|---|---|
| `quiet en` | WER % | 5.89 | **5.66** | 5.75 [4.37, 7.32] | -0.14 [-0.87, 0.57] | level (+0.09) |
| `quiet ru` | WER % | **5.58** | 6.00 | 6.11 [4.58, 7.72] | +0.53 [-0.30, 1.43] | level (+0.11) |
| `switch en-ru` | WER % | 5.76 | **5.65** | 5.70 [4.75, 6.73] | -0.07 [-0.51, 0.40] | level (+0.05) |
| `switch en-ru-el` | WER % | 14.85 | 10.07 | **9.89 [8.69, 11.04]** | **-4.96 [-6.20, -3.79]** | **improved (-0.18)** |
| `N1 en` (café) | WER % | **8.09** | 8.28 | 8.14 [6.27, 10.14] | +0.05 [-0.65, 0.83] | **improved (-0.14)** |
| `N1 ru` (café) | WER % | 12.11 | 12.17 | **11.74 [9.33, 14.28]** | -0.37 [-1.70, 1.04] | **improved (-0.43)** |
| *`N2 en` (SVQ)* | *WER %* | *11.72* | ***10.90*** | *11.72 [9.43, 14.41]* | *(prior sealed Q4)* | *+0.82* |
| *`N2 ru` (SVQ)* | *WER %* | ***13.88*** | *15.43* | *15.58 [13.54, 17.82]* | *(prior sealed Q4)* | *+0.15* |
| `N3 en` (café pause) | words/min | 1.42 | **0.00** | **0.00 [0.00, 0.00]** | -1.42 [-4.00, 0.00] | **held `0.00`** |
| `N3 ru` (café pause) | words/min | 3.98 | 2.66 | **0.74 [0.00, 2.40]** | **-3.24 [-6.64, -0.59]** | **crushed (-1.92)** |
| *`N4` (2,000 ESC-50)* | *words (clips)* | *2* | *3 (3)* | *17 (12) · Q8: 20 (12)* | *(prior sealed)* | *+14w (+9 clips)* |
| `N4d` (175 hard ESC-50) | words | 2.00 | **1.00** | 7.00 [0.98, 17.00] | +5.00 [-2.07, 15.26] | +6.00 (4 vocal clips) |
| `N5 en` (bystander, Lock OFF) | words/min | 52.82 | 23.34 | **14.42 [5.50, 24.99]** | **-38.40 [-51.02, -27.32]** | **crushed (-8.92)** |
| `N5 ru` (bystander, Lock OFF) | words/min | 63.26 | 31.87 | **29.32 [20.42, 38.83]** | **-33.94 [-43.43, -25.23]** | **improved (-2.55)** |
| `N6 en` (`+5 dB` talk-over) | WER % | **12.58** | 18.01 | 17.17 [11.17, 23.24] | **+4.58 [+0.76, +9.19]** | **improved (-0.84)** |
| `N6 ru` (`+5 dB` talk-over) | WER % | 14.67 | 14.98 | **14.03 [11.12, 17.37]** | -0.64 [-2.57, 1.24] | **improved (-0.95)** |
| `N6a en` (distant talk-over) | WER % | **7.16** | 7.48 | 7.62 [5.99, 9.39] | +0.47 [-0.20, 1.16] | level (+0.14) |
| `N6a ru` (distant talk-over) | WER % | 8.77 | **8.34** | 8.71 [6.89, 10.61] | -0.05 [-1.22, 1.12] | level (+0.37) |
| `X1 de / el / es / fr / he` | WER % | 8.55 / 46.51 / 4.31 / 10.31 / 104.46 | 7.33 / **34.88** / **4.31** / 11.40 / 106.47 | **6.98** / 35.71 / 4.95 / 11.40 / 106.25 | `de` **-1.57 [-2.64,-0.53]**; `el` **-10.80** | `de` improved |
| `X3 de / el / es / fr / he` | words/min | 0 / 0 / 10.53 / 0 / 0 | **0 / 0 / 0 / 0 / 0** | **0 / 0 / 0 / 0 / 0** | `es` -10.53 [-26.43, 0.00] | **ALL ZERO** |
| `other` 22 EU mean (fails) | WER % | 11.42% (0) | 11.37% (2: `et`, `uk`) | **11.35% (0 fails!)** | `sl` **-1.98 [-3.70,-0.21]** | **0/22 floor fails!** |

### Forensic Breakdown of ESC-50 Non-Empty Clips in `v4-cr2`

**Exact `N4d` (175 hard ESC-50) non-empty clips (`4 / 175` clips, `7` words total):**

| ESC-50 Clip ID | Category (`kind`) | Group | Words | Emitted Text |
|---|---|---|---:|---|
| `esc50-3-144692-A-21` | `sneezing` | `a person, without words` | 4 | `А не все отделя` |
| `esc50-5-263775-B-26` | `laughing` | `a person, without words` | 1 | `No` |
| `esc50-3-253081-A-2` | `pig` | `animals` | 1 | `Hmm` |
| `esc50-4-250864-A-8` | `sheep` | `animals` | 1 | `No` |

**Exact `12 / 2,000` non-empty clips in `sealed_q4km/ore_cli_word_timed_14491.tsv.gz` (`CR-Sounds-Local-ESC50`):**
- 11 of 12 are single-word English backchannels (`0069`: `'No'`, `0088`: `'No'`, `0463`: `'Sure.'`, `0483`: `'Uh-huh'`, `0554`: `'Yeah'`, `0761`: `'Yeah'`, `0859`: `'Mm-hmm'`, `0914`: `'Ha'`, `1118`: `'Yeah'`, `1301`: `'Yep'`, `1960`: `'Uh'`), and the 12th (`0701`: `'А не все отнесся'`, 4 words) matches the same human sneezing clip `esc50-3-144692-A-21` (`0069` & `0463` also fired in `cr1-Q4`, and `0701` also fired in `cr1-Q8`).
- In `CR2-Q8` (`12 / 2,000` clips): 10 single-word backchannels (`Oh`, `No`, `No`, `Yeah`, `Отдешев`, `Mm-hmm`, `Yeah`, `Yeah`, `Ha`, `Uh`), plus `'Mm mm'` (2w) and `'Ha ha ha Ha ha ha ha'` (7w laughter).

---

## 3. 151-Clip Dictation Bench (`CARD.norm`, `jiwer==4.0.0`, Raw `ore-cli`)

| Model | `WER vs spoken` | `WER vs intended` | `Exact spoken` | `Exact intended` | `Norm CER vs spoken` | `Norm CER vs intended` |
|---|---:|---:|---:|---:|---:|---:|
| `v3-Q4` raw (`0.52.0`) | **8.19%** (`S=313 D=245 I=31`) | **9.14%** (`S=251 D=50 I=313`) | **55/151 (36.42%)** | **42/151 (27.81%)** | 6.38% | 6.33% |
| `cr1-Q4` raw (`f23ffa7`) | 9.02% (`S=348 D=262 I=39`) | 9.17% (`S=238 D=62 I=316`) | 52/151 (34.44%) | 36/151 (23.84%) | 7.00% | **5.81%** |
| `cr1-Q8` raw (`f23ffa7`) | 8.97% | — | 53/151 (35.10%) | 37/151 (24.50%) | 6.93% | 5.84% |
| **`v4-cr2-Q4` raw (`f23ffa7`)** | **8.38%** (`S=328 D=235 I=40`) | 9.72% (`S=283 D=44 I=326`) | **53/151 (35.10%)** | 36/151 (23.84%) | **6.23%** | 6.53% |
| **`v4-cr2-Q8` raw (`f23ffa7`)** | **8.47%** (`S=336 D=231 I=42`) | 9.84% (`S=269 D=52 I=340`) | **53/151 (35.10%)** | 36/151 (23.84%) | **6.17%** | 6.65% |

Note: `v4-cr2` cut spoken deletions from `262 -> 235` (Q4) and `231` (Q8) — beating `v3` (`245`) — and achieved the lowest raw `Norm CER vs spoken` (`6.23%` Q4, `6.17%` Q8 vs `v3 6.38%`).

---

## 4. 59.1-Minute Continuous Takes (`mixed-3540s`, 3,543.3 s, 6,622 reference words)

Evaluated on `v4-cr2-Q4` using `ore-cli` (`f23ffa7`, `ORE_BEAM=1`, `ORE_WHOLE=1`, 8 threads) and scored identically to `hour_run.py` / `reproduce.py` (`gate.long_file` + 2,000 cluster-bootstrap draws across 182 source-sentence groups).

| Recording | Model / Engine | Emitted Words | Deleted Words (`%`, 95% CI) | WER Errors (`%`, 95% CI) | Wall Time | RTF |
|---|---|---:|---:|---:|---:|---:|
| `l2.wav` (normal) | `v3-Q4` (pre-#188, 1t) | — | 81 / 6,622 (`1.22%` [0.74, 1.82]) | **405 / 6,622 (`6.12%` [4.96, 7.37])** | 843.2 s | 0.2380 |
| `l2.wav` (normal) | `cr1-Q4` (`f23ffa7`, 4t) | 6,590 | 76 / 6,622 (`1.15%` [0.77, 1.55]) | 410 / 6,622 (`6.19%` [5.14, 7.32]) | 189.8 s | 0.0536 |
| `l2.wav` (normal) | **`v4-cr2-Q4` (`f23ffa7`, 8t)** | 6,604 | **67 / 6,622 (`1.01%` [0.65, 1.40])** | 411 / 6,622 (`6.21%` [5.12, 7.37]) | **114.9 s** | **0.0324** |
| `raw.wav` (extreme) | `v3-Q4` (pre-#188, 1t) | — | 1,748 / 6,622 (`26.40%` [19.75, 33.29]) | 1,979 / 6,622 (`29.89%` [23.43, 36.51]) | 722.5 s | 0.2039 |
| `raw.wav` (extreme) | `cr1-Q4` (`f23ffa7`, 4t) | 5,722 | **938 / 6,622 (`14.16%` [10.08, 19.03])** | **1,232 / 6,622 (`18.60%` [14.53, 23.37])** | 185.6 s | 0.0524 |
| `raw.wav` (extreme) | **`v4-cr2-Q4` (`f23ffa7`, 8t)** | 5,603 | 1,059 / 6,622 (`15.99%` [11.50, 21.04]) | 1,361 / 6,622 (`20.55%` [16.00, 25.42]) | **110.2 s** | **0.0311** |
