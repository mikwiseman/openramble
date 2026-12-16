# OpenRamble Voice Profile + Final Voice v4 — 72-Speaker Held-Out Report

One-shot evaluation on the sealed 72-speaker `report/` split (36 speaker pairs, 648 takes, 128.4 min total audio, 28.20 min non-overlap bystander exposure). Zero parameter changes, zero threshold tuning, zero retries.

## Provenance & Integrity

- **Frozen code:** `main` @ `787095c102ea8ad66549546b222bf2ac0725c95a` (`ore.c` + `ore_speaker.c` + `ramble-core/voice_lock.rs`)
- **ASR model:** `v4-final-C-Q4_K_M.gguf` (`sha256: 7904e5936a3d9c6744ec68fcbe29218e91be039a1d1f64cac6419386eff84042`)
- **Speaker weights:** `weight.bin` (7,243,904 B, `sha256: 34004f6798d35cad7071e2fdc67e63faaa782f53697e1cb49bcb452cf81ae151`, verified `True`, 1-bit corruption rejected `True`)
- **Runtime:** Engine `v0.1.0`, ASR `avx2` (4t), Speaker `avx2` (4t), bit-exact `1t == 4t` (`embed=True`, `scan=True`)
- **Sealed manifest:** all `1,372/1,372` `report/` files SHA-256 verified
- **Zero unenrolled / disabled regression:** `disabled = 648/648`, `unenrolled = 648/648` byte-identical pass-through
- **Frozen policy:** `min_enrollment_consistency = 0.40`, `lo = 0.35`, `hi_owner = 0.55`, `stranger_valley = 0.30`, `whole = 0.25`

## Headline Results (72 Unseen Speakers, 648 Takes)

- **Enrollment pass rate:** **72/72 (100.0%)** (median `3` clips, `13.8 s` voiced)
- **Mid-enroll stranger block rate:** **72/72 (100.0%)**
- **Pooled interruptions (`pause`, 360 takes, 1,116 s bystander):** **4.46 wpm** (83 words, 95% CI [1.08, 8.76]) vs Off **173.01 wpm** (3218 words) — paired delta **-168.55 wpm** [-176.61, -159.94]; extra owner loss **+3.102 pp** (+309/9960 words, 95% paired CI [+2.082, +4.136])
- **Owner-only control (`owner`, 72 takes):** extra owner loss **+2.316 pp** (+23/993 words, 95% paired CI [+0.480, +4.683]), WER **6.14%** vs Off **3.83%**
- **Thinking pause (`thinking`, 72 takes, 4 s pause):** **2.08 wpm** (10 words, 95% CI [0.00, 6.04]) vs Off **170.00 wpm**; extra owner loss **+3.557 pp** (+70/1968 words)
- **Bystander-only (`other`, 72 takes, 288 s):** **21.88 wpm** (105 words, `10/72` nonempty, 95% CI [9.58, 36.67]) vs Off **77.08 wpm** (370 words, `35/72` nonempty)
- **Overlap (`overlap`, 72 takes):** `55/72` nonempty, extra owner loss **+4.431 pp** (+44/993 words, 95% paired CI [+1.630, +7.777])
- **Speaker-scan latency (`4t` `avx2`, 648 takes, median clip `11.95 s`):** median **282.2 ms** (p95 `846.1 ms`, max `1215.8 ms`, median RTF `0.0218` = `21.8 ms/s`)

## Full Per-Bin Table (`Off` = Voice v4 Alone vs `On` = Voice v4 + Production Voice Lock)

| Bin | N | Off Other (wpm) | On Other (wpm) [95% CI] | On−Off Other (wpm) [95% CI] | Off Loss% | On Extra Loss (pp) [95% CI] | Off WER% | On WER% | On Nonempty |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| `pause` | 360 | 3218 (173.01) | 83 (4.46) [1.08, 8.76] | -168.55 [-176.61, -159.94] | 3.56% | +3.102 [+2.082, +4.136] | 4.12% | 6.91% | 360/360 |
| `pause-0.5` | 72 | 76 (126.67) | 3 (5.00) [0.00, 13.33] | -121.67 [-156.67, -88.33] | 4.24% | +4.442 [+2.072, +7.006] | 4.64% | 8.88% | 72/72 |
| `pause-1` | 72 | 219 (182.50) | 2 (1.67) [0.00, 4.17] | -180.83 [-198.33, -164.15] | 3.05% | +1.760 [+0.644, +3.110] | 3.73% | 5.07% | 72/72 |
| `pause-2` | 72 | 423 (176.25) | 1 (0.42) [0.00, 1.25] | -175.83 [-188.33, -163.33] | 3.22% | +3.469 [+1.448, +5.832] | 3.77% | 6.99% | 72/72 |
| `pause-4` | 72 | 827 (172.29) | 57 (11.88) [2.92, 22.29] | -160.42 [-170.63, -149.38] | 3.96% | +3.303 [+1.931, +4.764] | 4.37% | 7.42% | 72/72 |
| `pause-8` | 72 | 1673 (174.27) | 20 (2.08) [0.00, 6.25] | -172.19 [-180.73, -162.50] | 3.32% | +2.480 [+1.135, +4.136] | 4.07% | 6.10% | 72/72 |
| `owner` | 72 | - | - | - | 3.63% | +2.316 [+0.480, +4.683] | 3.83% | 6.14% | 72/72 |
| `thinking` | 72 | 816 (170.00) | 10 (2.08) [0.00, 6.04] | -167.92 [-177.08, -157.71] | 3.76% | +3.557 [+2.067, +5.197] | 4.32% | 7.72% | 72/72 |
| `other` | 72 | 370 (77.08) | 105 (21.88) [9.58, 36.67] | -55.21 [-74.17, -36.67] | - | - | - | - | 10/72 |
| `overlap` | 72 | - | - | - | 42.60% | +4.431 [+1.630, +7.777] | 43.50% | 47.94% | 55/72 |

## Historical Comparison on Same 72-Speaker `report/` Split (Codex Voice v3 vs Production Voice v4 + Viterbi)

| Bin | Codex Phrase (wpm) | Production On (wpm) | Codex Extra Loss (pp) | Production Extra Loss (pp) |
|---|---:|---:|---:|---:|
| `pause` | 17.31 | 4.46 | +1.476 | +3.102 |
| `pause-0.5` | 23.33 | 5.00 | +3.110 | +4.442 |
| `pause-1` | 23.33 | 1.67 | +0.362 | +1.760 |
| `pause-2` | 15.83 | 0.42 | +0.694 | +3.469 |
| `pause-4` | 22.08 | 11.88 | +1.575 | +3.303 |
| `pause-8` | 14.17 | 2.08 | +1.587 | +2.480 |
| `owner` | - | - | +1.007 | +2.316 |
| `thinking` | 14.79 | 2.08 | +1.778 | +3.557 |
| `other` | 34.17 | 21.88 | - | - |
| `overlap` | - | - | +1.108 | +4.431 |

## Latency Summary (All 648 Takes)

| Metric | Min | Median | Mean | P95 | Max |
|---|---:|---:|---:|---:|---:|
| Audio length (s) | 3.10 | 11.95 | 11.89 | 21.86 | 31.67 |
| Speaker scan (4t, ms) | 78.1 | **282.2** | 348.5 | 846.1 | 1215.8 |
| Speaker scan (ms / audio s) | 19.5 | 21.8 | 30.0 | 53.6 | 71.9 |
| Voice v4 ASR (4t, ms) | 185.8 | 763.6 | 974.9 | 2413.5 | 3475.3 |
| Speaker enrollment (4t, ms/speaker) | 698.9 | 1069.8 | 1158.0 | 1524.5 | 1923.4 |
