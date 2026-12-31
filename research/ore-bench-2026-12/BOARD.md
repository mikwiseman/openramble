# ORE Evaluation Board (2026-12)

[The same numbers as a picture](../../docs/benchmarks.md#speed)

End-to-end benchmark and accuracy ledger for OpenRamble's C/Metal speech recognition engine (`engine/`).
Headline metrics per platform: **(1) real-take / key-up latency (p50, p95, p99)**, **(2) WER vs reference with paired bootstrap 95% CI + lost words**, **(3) peak physical footprint & RSS**. Everything else is a Pass/Fail gate.

All rival comparisons run **identical base Parakeet v3 weights** (`ABBA` interleaved rounds: `r1` forward, `r2` reversed, exact `scorecard.py` normalization + `jiwer 4.0.0`, 2,000-resample paired bootstrap). Different-weights product models are kept strictly separated in Section 5.

---

## 0. Mac Real-Take Ground Truth (`SupportLogs`) & Step 2 Gap Fix

Real takes on Mik's Mac (`~/Library/Application Support/OpenRamble/SupportLogs`, 2026-12-02..08) are the ground truth for Mac latency, not idle `asr-bench`:

| Cohort | Takes | Engine p50 | Engine p90/p95 | Freeze p50 | Key-up → Text p50 | Key-up → Paste p50 |
|---|---:|---:|---:|---:|---:|---:|
| Pre-ORE (`transcribe.cpp` Metal, 6–10 s non-streamed) | 18 | 126 ms | 152 ms (p90) | — | — | — |
| ORE Metal before Step 2 fix (6–10 s non-streamed) | 87 | 148 ms | 225 ms (p90) | — | — | — |
| ORE Metal before Step 2 fix (all takes) | 588 | 134 ms | 272 ms (p95) | 50 ms | 187 ms | 215 ms |

**Root causes verified & fixed in `adf0269f`:**
1. **IOGPU power-domain wakeup (13–40 ms after 5 s GPU idle):** added thread-safe `ore_session_prewarm_gpu()`, triggered at key-up during the 45–50 ms microphone freeze.
2. **macOS App Nap on `LSUIElement` (`PRIO_DARWIN_BG` causing 113 ms CPU decode):** held `ProcessInfo.beginActivity([.userInitiated, .latencyCritical])` while dictating, raised Apple worker QoS to `QOS_CLASS_USER_INTERACTIVE`.
3. **Decoder overhead:** fused LSTM `wx`+`wh` into `gemv_mat_pair` and skipped `<-20.0f` tail logits in `confidence()` (`-22.7%` decode, `0/40` FLEURS token diffs, max confidence diff `2e-6`).
4. **Telemetry:** forwarded `mel_ms`, `encode_ms`, `decode_ms` into `DictationLogFile.Recognition` so future `SupportLogs` break out every stage automatically.

**Controlled ABBA verification (8.76 s real speech, 5 s idle + 45 ms freeze):**
- Quiet Mac: `ore_run` median **`94.0 → 64.0 ms` (`-32%`)**, key-up → text **`142.9 → 109.8 ms`**.
- Busy Mac (12 saturated CPU threads): `ore_run` median **`114.8 → 82.8 ms` (`-28%`)**, `encode` **`80.8 → 50.2 ms`**.

---

## 1. macOS M4 Pro — Same-Weights Rival Board (`fleurs200`, 200 clips, 34.3 min, ABBA)

Measured on `arm64 / macOS 27.0.1` (Apple M4 Pro, 24 GB) under `/usr/bin/time -l`.

| Runtime | Weights | p50 / p95 / p99 (ms) | Speed (×RT) | EN WER | RU WER | Pooled WER (Δ vs ORE v3, 95% CI) | Lost words | Peak Footprint / RSS | Disk | Load |
|---|---|---:|---:|---:|---:|---|---:|---:|---:|---:|
| **ORE Metal (`Q8_0`)** | Base Parakeet v3 (`Q8_0`) | **52.8 / 102.9 / 133.6** | **174.3×** | **5.57%** | **5.95%** | **5.75%** (baseline) | **0** | 238 / 62 MB† | 740 MB | **0.05 s** |
| FluidAudio CoreML (ANE) | Base Parakeet v3 (CoreML) | 59.6 / 122.8 / 148.6 | 155.6× | 6.08% | 7.44% | **6.72%** (`+0.97 pp [+0.40, +1.58]`) | 9 | 59 / 109 MB\* | 483 MB | 0.21 s |
| `transcribe.cpp` Metal (`Q8_0`) | Base Parakeet v3 (`Q8_0`) | 100.2 / 172.4 / 252.2 | 94.3× | 5.57% | 5.95% | **5.75%** (`+0.00 pp [+0.00, +0.00]`) | 0 | 323 / 299 MB | 740 MB | 1.21 s |
| `parakeet-mlx` GPU (`bf16`) | Base Parakeet v3 (`bf16`) | 161.9 / 356.1 / 580.7 | 55.8× | 5.89% | 6.38% | **6.12%** (`+0.37 pp [-0.03, +0.77]`) | 0 | 18,335 / 841 MB | 2,508 MB | 0.51 s |
| **ORE CPU 4t (`Q8_0`)** | Base Parakeet v3 (`Q8_0`) | **255.9 / 446.3 / 593.4** | **37.5×** | **5.57%** | **6.06%** | **5.80%** (`+0.05 pp [-0.05, +0.17]`) | **0** | **188 / 927 MB** | 740 MB | **0.00 s** |
| `sherpa-onnx` CPU 4t (`int8`) | Base Parakeet v3 (ONNX `int8`) | 278.6 / 512.9 / 818.1 | 33.9× | 7.62% | 8.77% | **8.16%** (`+2.41 pp [+1.52, +3.34]`) | 13 | 2,196 / 2,212 MB | 670 MB | 0.93 s |
| `transcribe.cpp` CPU 4t (`Q8_0`) | Base Parakeet v3 (`Q8_0`) | 415.5 / 802.5 / 1094.2 | 22.7× | 5.52% | 6.06% | **5.77%** (`+0.02 pp [-0.10, +0.15]`) | 0 | 686 / 1,464 MB | 740 MB | 0.20 s |

_\* CoreML ANE keeps model weights outside process memory; reported footprint excludes ANE weights._

_† Too low, don't quote it (found on 31 December 2026). The model was mapped `MAP_PRIVATE`, so macOS gave the graphics chip its own copy of every page of the weights, and neither the footprint nor the RSS showed it. The engine maps the file `MAP_SHARED` since then, which makes no copy. These rows have to be measured again. We haven't checked whether the other GPU rows leave out memory in the same way._

---

## 2. macOS M4 Pro — 5-Second Idle Cadence (`cadence5s`, Real GPU/ANE Wakeup, ABBA)

10 clips separated by 5 s idle pauses between takes (measuring real hardware power-down wakeup).

| Runtime | p50 / p95 / p99 (ms) | Speed (×RT) | Pooled WER | Lost words | Peak Footprint / RSS |
|---|---:|---:|---:|---:|---:|
| **ORE Metal (`Q8_0` + prewarm)** | **56.6 / 86.7 / 88.4** | **149.1×** | **5.20%** | **0** | 195 / 50 MB† |
| FluidAudio CoreML (ANE) | 75.8 / 232.2 / 350.7 | 85.3× | 4.62% | 0 | 46 / 90 MB\* |
| `parakeet-mlx` GPU (`bf16`) | 143.7 / 503.8 / 627.1 | 47.4× | 5.78% | 0 | 4,202 / 832 MB |

ORE Metal cuts p95/p99 idle-cadence tail latency by **2.7×–4.0× vs FluidAudio ANE** and **5.8×–7.1× vs `parakeet-mlx`**.

---

## 3. Linux x86-64 — Dedicated Xeon Same-Weights Rival & `pw1/pw2` Board (`fleurs200`, ABBA)

Measured on a dedicated 4-vCPU Intel Xeon Sapphire Rapids VM (Ubuntu 24.04, 8 GB RAM, AVX-512/AVX2, `/usr/bin/time -v`; VM terminated after collection — see [`linux_board.json`](linux_board.json)).

| Runtime (Linux x86-64, 4t) | p50 / p95 / p99 (ms) | Speed (×RT) | EN WER | RU WER | Pooled WER (Δ vs ORE `pw=F16`, 95% CI) | Lost words | Peak RSS | Disk | Load |
|---|---:|---:|---:|---:|---|---:|---:|---:|---:|
| **ORE x86_64 (`Q8_0, pw=Q8_0`)** | **817.7 / 1426.7 / 1951.3** | **11.5×** | **5.57%** | **6.00%** | **5.77%** (`-0.02 pp [-0.13, +0.08]`) | **0** | **770 MB** | **669 MB** | **0.01 s** |
| ORE x86_64 (`Q8_0, pw=F16`) | 840.5 / 1553.0 / 2093.3 | 11.2× | 5.57% | 6.06% | **5.80%** (baseline) | 0 | 838 MB | 740 MB | 0.01 s |
| ORE x86_64 (`Q8_0, pw=Q4_K`) | 833.0 / 1537.1 / 2214.2 | 11.5× | 5.61% | 6.06% | **5.82%** (`+0.02 pp [-0.21, +0.26]`) | 0 | 735 MB | 631 MB | 0.01 s |
| `sherpa-onnx` x86_64 (`int8`) | 928.4 / 1675.5 / 2457.7 | 10.2× | 7.62% | 8.45% | **8.01%** (`+2.21 pp [+1.30, +3.13]`) | 13 | 1,097 MB | 670 MB | 3.54 s |
| `transcribe.cpp` x86_64 (`Q8_0`) | 1161.7 / 2192.7 / 2923.7 | 8.1× | 5.52% | 6.06% | **5.77%** (`-0.02 pp [-0.13, +0.08]`) | 0 | 1,316 MB | 740 MB | 0.47 s |

On Linux x86-64, ORE (`pw=Q8_0`) is **1.42× faster than `transcribe.cpp`** (`-546 MB` RSS, 47× faster load) and **1.14× faster than `sherpa-onnx`** (`-2.24 pp` better WER, `0` vs `13` lost words, `-327 MB` RSS, 354× faster load).

---

## 4. Cross-Platform CI Matrix (`engine-bench.yml`, Run `48185375520`)

All 9 jobs passed green on `feat/ore-sota` (`460d90b1`), including `selftest`, `check-symbols.sh`, `check-desktop-portability.sh`, and QEMU pre-AVX2 emulation (`Opteron_G1`, `Nehalem`, `IvyBridge`). **Every single architecture produced the identical SHA-256 output checksum `b8fecc52e7b04045`** (see [`ci_engine_bench.json`](ci_engine_bench.json)).

8 s clip, 4 threads CPU median (ms):

| Platform (CI Runner) | ORE `Q4_K_M` | `tcpp` `Q4_K_M` | Speedup | ORE `Q8_0` | `tcpp` `Q8_0` | Under Full CPU Load (ORE 4t vs `tcpp` 4t / 1t) | Load (ORE vs `tcpp`) |
|---|---:|---:|---:|---:|---:|---|---:|
| **Windows x86_64** (AMD EPYC 9V45, AVX-512) | **346 ms** | 707 ms | **2.04×** | **374 ms** | 729 ms (**1.95×**) | **589 ms** vs 18,931 ms (**32×**) / 2,280 ms (3.9×) | **3 ms** vs 214 ms |
| **Windows x86_64 (`v0.42.1` AVX2)** | **317 ms** | 681 ms | **2.15×** | **364 ms** | 797 ms (**2.19×**) | **631 ms** vs 22,170 ms (**35×**) / 2,243 ms (3.6×) | **3 ms** vs 205 ms |
| **Linux x86_64** (Intel Xeon 8573C, AVX-512) | **565 ms** | 634 ms | **1.12×** | **705 ms** | 1,038 ms (**1.47×**) | **1,473 ms** vs 4,434 ms (3.0×) / 2,257 ms (1.5×) | **5 ms** vs 337 ms |
| **Linux arm64** (ARM Neoverse-N2, NEON) | **480 ms** | 1,404 ms | **2.93×** | **492 ms** | 1,317 ms (**2.68×**) | **1,414 ms** vs 10,219 ms (7.2×) / 7,773 ms (5.5×) | **3 ms** vs 240 ms |
| **Apple silicon (M1 runner, CPU)** | **596 ms** | 1,254 ms | **2.10×** | — | — | **1,245 ms** vs 18,307 ms (**14.7×**) / 4,832 ms (3.9×) | **6 ms** vs 132 ms |
| **Intel Mac (as shipped, i7-8700B)** | **778 ms** | 1,931 ms | **2.48×** | — | — | **1,775 ms** vs 39,577 ms (**22.3×**) / 5,418 ms (3.1×) | **19 ms** vs 423 ms |

---

## 5. Product Reference Row — Different Weights (`fleurs200` & `cadence5s`, M4 Pro Metal)

Clearly separated from the same-weights engine comparison above:

| Runtime & Model | `fleurs200` p50/p95/p99 (ms) | ×RT | EN WER | RU WER | Pooled WER | `cadence5s` p50/p95 (ms) | Footprint / RSS | Disk |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| ORE Metal + Voice v3 `Q4_K_M` (shipped) | 52.6 / 84.7 / 117.2 | 185.1× | 5.71% | 5.47% | **5.60%** | 56.7 / 85.3 | 235 / 60 MB† | 486 MB (415 MB w/ `pw=Q8_0`) |
| ORE Metal + Voice v4 `flagship-b6 Q8_0` | 52.3 / 89.6 / 120.7 | 183.8× | 5.61% | **4.94%** | **5.30%** | 57.5 / 78.5 | 238 / 63 MB† | 740 MB (669 MB w/ `pw=Q8_0`) |
| TheStage Whisper Turbo (`Q8_0`) | 723.4 / 951.3 / 1114.5 | 13.7× | 5.43% | 4.41% | **4.95%** | — | 256 / 213 MB | 886 MB |

---

## 6. Step 4 — Live Pause-Segmented Streaming (`ramble-core`, Desktop, Android)

Ported macOS `SpeechSegmenter` + short-tail merge directly into `core/ramble-core/src/segmenter.rs` (14 unit tests) and wired both `apps/desktop` (Windows/Linux) and `apps/android` (JNI, also replacing 28 s hard cuts with quietest-frame cuts).

10 realistic 3-sentence takes (median `33.3 s`, `0.85 s` natural pauses) comparing whole-take key-up wait vs live-segmented tail-only key-up wait:

| Platform (CPU 4t) | Whole Take p50 / p95 | Live Streamed Tail p50 / p95 | Key-up Speedup (p50) | Words Preserved | Artifact |
|---|---:|---:|---:|---:|---|
| Linux x86-64 Xeon (`Q8_0`, raw FLEURS levels) | 3,068 / 3,744 ms | **1,232 / 2,733 ms** | **2.49×** (up to 7.4×) | 575 / 596\* | [`linux_stream_proof.json`](linux_stream_proof.json) |
| ARM64 NEON (`Q8_0 pw=Q8_0`, single-mic `-12 dBFS`) | 847 / 1,228 ms | **337 / 661 ms** | **2.51×** | **594 / 595 (99.83%)** | [`mac_neon_stream_proof.json`](mac_neon_stream_proof.json) |

_\* Raw un-normalized FLEURS splices mixed `-1 dBFS` and `-48 dBFS` recordings across sentences, causing the fixed `0.02` peak threshold to see `-48 dBFS` speech as silence; when matched to a single microphone level (`-12 dBFS`), word preservation is `99.83%` (`594/595`)._

---

## 7. Step 5 (`pw1/pw2` Quantization) & Step 6 (`beam=4`) — Full 6,767-Clip Paired WER Gates

All 4 configs evaluated on identical `Voice v4 flagship-b6 Q8_0` weights across **6,767 clips = 22.1 hours of speech each (88.4 hours total)** using `feat/ore-sota`'s `ore-cli` (which includes `12c09850` onset fix and `670de512` Greek final sigma).

| Measure (paired bootstrap 95% CI) | Base (`pw=F16, b=1`) | **Step 5a: `pw=Q8_0`** (`-70.8 MB`) | Step 5b: `pw=Q4_K` (`-108.5 MB`) | Step 6: `beam=4` (`12×` slower dec) |
|---|---:|---|---|---|
| EN Quiet (FLEURS 647) | 5.42% | **5.37%** (`-0.05 [-0.11, +0.01]` tie) | 5.76% (`+0.34 [-0.09, +0.94]` tie) | 6.55% (**`+1.13 [+0.13, +2.42]` WORSE**) |
| RU Quiet (FLEURS 775) | 4.99% | **4.99%** (`+0.00 [-0.03, +0.03]` tie) | 5.20% (**`+0.21 [+0.08, +0.33]` WORSE**) | 4.97% (`-0.03 [-0.16, +0.11]` tie) |
| EN Over 1 voice (-5 dB, 100) | 15.90% | **15.90%** (`+0.00 [+0.00, +0.00]` tie) | 16.14% (`+0.23 [+0.00, +0.49]` tie) | 18.01% (**`+2.10 [+0.05, +5.21]` WORSE**) |
| RU Over 1 voice (-5 dB, 100) | 13.97% | **14.08%** (`+0.11 [+0.00, +0.27]` tie) | 13.50% (`-0.48 [-1.02, -0.05]` better) | 13.76% (`-0.21 [-0.94, +0.52]` tie) |
| EN Over 1 voice (`far1_5`, 1029) | 8.39% | **8.42%** (`+0.03 [+0.00, +0.08]` tie) | 8.07% (`-0.32 [-0.96, +0.15]` tie) | 10.09% (**`+1.70 [+0.52, +3.09]` WORSE**) |
| RU Over 1 voice (`far1_5`, 1029) | 7.90% | **7.93%** (`+0.03 [-0.03, +0.08]` tie) | 8.41% (**`+0.50 [+0.25, +0.84]` WORSE**) | 7.85% (`-0.05 [-0.31, +0.26]` tie) |
| EN 4-voice crowd (`babble4_5`, 1029) | 8.81% | **8.66%** (`-0.15 [-0.49, +0.04]` tie) | 8.77% (`-0.04 [-0.63, +0.52]` tie) | 11.16% (**`+2.35 [+0.98, +3.87]` WORSE**) |
| RU 4-voice crowd (`babble4_5`, 1029) | 11.67% | **11.73%** (`+0.06 [-0.03, +0.15]` tie) | 12.08% (**`+0.42 [+0.15, +0.68]` WORSE**) | 11.69% (`+0.03 [-0.53, +0.62]` tie) |
| EN Think 1 voice (wpm, 1029) | 16.07 | **16.06** (`-0.01 [-0.04, +0.00]` tie) | 15.03 (`-1.05` better) | 8.70 (`-7.37` better) |
| RU Think 1 voice (wpm, 1029) | 33.48 | **33.50** (`+0.02 [+0.00, +0.05]` tie) | 32.33 (`-1.15` better) | 24.67 (`-8.81` better) |
| EN Think 4 voices (wpm, 1029) | 3.43 | **3.43** (`+0.00 [+0.00, +0.00]` tie) | 2.70 (`-0.74` better) | 0.54 (`-2.89` better) |
| RU Think 4 voices (wpm, 1029) | 2.80 | **2.79** (`-0.01 [-0.03, +0.00]` tie) | 2.33 (`-0.47` better) | 0.71 (`-2.09` better) |
| EN After10 bad (%, 1029) | 6.97% | **6.97%** (`+0.00 [+0.00, +0.00]` tie) | 6.32% (`-0.65` tie) | 8.93% (`+1.96 [-0.22, +4.36]` tie) |
| RU After10 bad (%, 1029) | 5.26% | **5.26%** (`+0.00 [-0.53, +0.53]` tie) | 5.09% (`-0.18` tie) | 4.56% (`-0.70 [-2.11, +0.53]` tie) |
| **Verdict** | baseline | **SHIP (14/14 pass)** — wired in `ultra.py` | **REJECT** (3 RU regressions) | **REJECT** (all 4 EN speech rooms WORSE) |

- **Speed/RAM of `pw=Q8_0`:** `-70.8 MB` disk (`486 → 415 MB` on `Q4_K_M`, `740 → 669 MB` on `Q8_0`), `-52 MB` RSS (`+9%` speed) on ARM64 2t CPU, `-68 MB` RSS (`-8.1%` p95) on Xeon x86-64 4t CPU.
- **Why `beam=4` failed:** unnormalized TDT beam search charges every `dur=0` emitted token an extra negative log-prob on the same frame relative to multi-frame blank skips, biasing toward English speech deletions (which simultaneously increased EN WER `+1.13 to +2.35 pp` and lowered Think-silence wpm). Beam speed work is dropped per the plan.

Artifacts: [`gate_pw_q8.json`](gate_pw_q8.json), [`gate_pw_q4k.json`](gate_pw_q4k.json), [`gate_beam4.json`](gate_beam4.json).

---

## 8. Pass/Fail Gates (`gates.py` & Repo Surface Checks)

| Gate | Base Parakeet v3 (`pw=Q8_0`) | Shipped Voice v3 (`Q4_K_M pw=Q8_0`) | Voice v4 `flagship-b6` (`Q8_0 pw=Q8_0`) |
|---|---|---|---|
| **Short (≤1.8 s) & quiet (`-24 dBFS`) onset + silence** | **PASS** (`10/10` `-12 dBFS`, `10/10` `-24 dBFS`, `0` sil words) | `8/10`, `8/10`, `0` sil words\* | `6/10`, `5/10`, `0` sil words\* |
| **Dictionary boost (50 OOV terms on `fleurs200`)** | **PASS** (`0` FPs, `0/200` changed, `+0.000 pp`) | **PASS** (`3` FPs = `0.075%`, `+0.05 pp`) | **PASS** (`2` FPs = `0.05%` on OOV proper nouns, `+0.025 pp`) |
| **1-Hour long-form (`3,604.7 s`, 331 clips)** | N/A (base v3 has no VAD head) | **PASS** (`26.15 s` = `137.8×` RT, `99.28%` words, `5.80%` WER, `445 MB` RSS†) | **PASS** (`19.52 s` = `184.7×` RT, `99.38%` words, `5.56%` WER, `467 MB` RSS† incl. `220 MB` WAV PCM) |
| **Kernel parity (`NEON` vs `generic` / `Metal`)** | **10/10** NEON=generic, 9/10 Metal=NEON | **10/10** NEON=generic, 9/10 Metal=NEON (`3.52%` all) | **10/10** NEON=generic, **10/10** Metal=NEON (`3.02%` all) |
| **Security & Repo Gates** | `selftest` (Mac/Linux/Win), `check-symbols.sh`, `check-desktop-portability.sh`, `check-network-surface.sh`, `check-diagnostics-surface.sh`, `./scripts/check.sh` (1,364+ tests), Rust workspace + Android unit tests: **ALL PASS** | | |

_\* Important finding for `ore voice v4`: Voice v3 (`8/10`) and especially `Voice v4 flagship-b6` (`6/10`, identical on `pw=F16` and `pw=Q8_0`) drop some hard-cut 1.8 s snippets with no trailing silence due to aggressive silence-suppression training, whereas base Parakeet v3 scores `10/10`. Worth auditing short real 1–2 s dictations on `flagship-b6` before final v4 release._

Artifacts: [`passfail_gates.json`](passfail_gates.json), [`passfail_gates_base_v3.json`](passfail_gates_base_v3.json), [`passfail_gates_voice_v3.json`](passfail_gates_voice_v3.json).

---

## 9. Still Unmeasured (Requires Physical Devices From Mik)

- **Physical iPhone + iOS Keyboard Extension Jetsam memory ceiling** (especially with `pw=Q8_0` saving `52+ MB` RSS and `71 MB` disk).
- **Real consumer Windows laptop** (real audio driver latency + battery/thermal throttling; CI measured datacenter AMD EPYC 9V45).
- **Physical M1 Mac Metal real-take `SupportLogs`** (CI `macos-15` M1 runner measures CPU-only without a Metal GPU).
