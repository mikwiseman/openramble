# ORE Evaluation Board (2026-12)

Measured on `arm64 / macOS 27.0.1` (Apple M4 Pro, 24 GB) with ABBA interleaved rounds (`r1` forward, `r2` reversed), `/usr/bin/time -l`, exact `scorecard.py` normalization + `jiwer 4.0.0`, paired bootstrap 95% CI (2,000 resamples).

## 0. Mac Real-Take Ground Truth (`SupportLogs`, 2026-12-02..08)

Real takes on Mik's Mac are the ground truth for Mac latency, not idle `asr-bench`.

| Cohort | Takes | Engine p50 | Engine p90 | Freeze p50 | Key-up -> Text p50 | Key-up -> Paste p50 |
|---|---:|---:|---:|---:|---:|---:|
| Pre-ORE (`transcribe.cpp` Metal, 6-10 s non-streamed) | 18 | 126 ms | 152 ms | — | — | — |
| ORE Metal before Step 2 fix (6-10 s non-streamed) | 87 | 148 ms | 225 ms | — | — | — |
| ORE Metal before Step 2 fix (all takes) | 588 | 134 ms | 272 ms (p95) | 50 ms | 187 ms | 215 ms |

## 1. Same-Weights Rival Board — Base Parakeet v3 (`fleurs200`, 200 clips, 34.3 min, ABBA)

| Runtime | Weights | p50 / p95 / p99 (ms) | Speed (xRT) | EN WER | RU WER | Pooled WER (Δ vs ORE v3, 95% CI) | Lost words | Peak Footprint / RSS | Disk | Load |
|---|---|---:|---:|---:|---:|---|---:|---:|---:|---:|
| ORE Metal (Q8_0) | Base Parakeet v3 (Q8_0) | 52.8 / 102.9 / 133.6 | 174.3x | 5.57% | 5.95% | **5.75%** (baseline) | 0 | 238 / 62 MB | 740 MB | 0.05 s |
| ORE CPU 4t (Q8_0) | Base Parakeet v3 (Q8_0) | 255.9 / 446.3 / 593.4 | 37.5x | 5.57% | 6.06% | **5.80%** (+0.05 pp [-0.05, +0.17]) | 0 | 188 / 927 MB | 740 MB | 0.00 s |
| transcribe.cpp Metal (Q8_0) | Base Parakeet v3 (Q8_0) | 100.2 / 172.4 / 252.2 | 94.3x | 5.57% | 5.95% | **5.75%** (+0.00 pp [+0.00, +0.00]) | 0 | 323 / 299 MB | 740 MB | 1.21 s |
| transcribe.cpp CPU 4t (Q8_0) | Base Parakeet v3 (Q8_0) | 415.5 / 802.5 / 1094.2 | 22.7x | 5.52% | 6.06% | **5.77%** (+0.02 pp [-0.10, +0.15]) | 0 | 686 / 1464 MB | 740 MB | 0.20 s |
| FluidAudio CoreML (ANE) | Base Parakeet v3 (CoreML) | 59.6 / 122.8 / 148.6 | 155.6x | 6.08% | 7.44% | **6.72%** (+0.97 pp [+0.40, +1.58]) | 9 | 59 / 109 MB* | 483 MB | 0.21 s |
| sherpa-onnx CPU 4t (int8) | Base Parakeet v3 (ONNX int8) | 278.6 / 512.9 / 818.1 | 33.9x | 7.62% | 8.77% | **8.16%** (+2.41 pp [+1.52, +3.34]) | 13 | 2196 / 2212 MB | 670 MB | 0.93 s |
| parakeet-mlx GPU (bf16) | Base Parakeet v3 (MLX bf16) | 161.9 / 356.1 / 580.7 | 55.8x | 5.89% | 6.38% | **6.12%** (+0.37 pp [-0.03, +0.77]) | 0 | 18335 / 841 MB | 2508 MB | 0.51 s |

_* CoreML Neural Engine keeps model weights outside process memory; reported footprint excludes the ANE model._

## 2. 5-Second Idle Cadence Board — Real-Take GPU/ANE Wakeup (`cadence5s`, 10 clips, 5 s idle between takes, ABBA)

| Runtime | Weights | p50 / p95 / p99 (ms) | Speed (xRT) | EN WER | RU WER | Pooled WER (Δ vs ORE v3, 95% CI) | Lost words | Peak Footprint / RSS | Disk | Load |
|---|---|---:|---:|---:|---:|---|---:|---:|---:|---:|
| ORE Metal (Q8_0) | Base Parakeet v3 (Q8_0) | 56.6 / 86.7 / 88.4 | 149.1x | 5.26% | 5.13% | **5.20%** (baseline) | 0 | 195 / 50 MB | 740 MB | 0.04 s |
| FluidAudio CoreML (ANE) | Base Parakeet v3 (CoreML) | 75.8 / 232.2 / 350.7 | 85.3x | 4.21% | 5.13% | **4.62%** (-0.58 pp [-1.72, +0.00]) | 0 | 46 / 90 MB* | 483 MB | 0.17 s |
| parakeet-mlx GPU (bf16) | Base Parakeet v3 (MLX bf16) | 143.7 / 503.8 / 627.1 | 47.4x | 5.26% | 6.41% | **5.78%** (+0.58 pp [+0.00, +2.08]) | 0 | 4202 / 832 MB | 2508 MB | 0.56 s |

_* CoreML Neural Engine keeps model weights outside process memory; reported footprint excludes the ANE model._

## 3. Product Reference Row — Different Weights (`fleurs200`, clearly separated from same-weights engine comparison)

| Runtime | Weights | p50 / p95 / p99 (ms) | Speed (xRT) | EN WER | RU WER | Pooled WER (Δ vs ORE v3, 95% CI) | Lost words | Peak Footprint / RSS | Disk | Load |
|---|---|---:|---:|---:|---:|---|---:|---:|---:|---:|
| ORE Metal (Voice v3 Q4_K_M — shipped) | OpenRamble Voice v3 (Q4_K_M) | 52.6 / 84.7 / 117.2 | 185.1x | 5.71% | 5.47% | **5.60%** (-0.15 pp [-0.69, +0.38]) | 0 | 235 / 60 MB | 486 MB | 0.07 s |
| ORE Metal (Voice v4 flagship Q8_0) | OpenRamble Voice v4 flagship-b6 (Q8_0) | 52.3 / 89.6 / 120.7 | 183.8x | 5.61% | 4.94% | **5.30%** (-0.45 pp [-0.98, +0.10]) | 0 | 238 / 63 MB | 740 MB | 0.12 s |
| TheStage Whisper Turbo (Metal Q8_0) | TheStage Whisper Large-v3 Turbo (Q8_0) | 723.4 / 951.3 / 1114.5 | 13.7x | 5.43% | 4.41% | **4.95%** (-0.80 pp [-1.58, -0.02]) | 0 | 256 / 213 MB | 886 MB | 0.22 s |

## 4. Product Reference Row — 5-Second Idle Cadence (`cadence5s`)

| Runtime | Weights | p50 / p95 / p99 (ms) | Speed (xRT) | EN WER | RU WER | Pooled WER (Δ vs ORE v3, 95% CI) | Lost words | Peak Footprint / RSS | Disk | Load |
|---|---|---:|---:|---:|---:|---|---:|---:|---:|---:|
| ORE Metal (Voice v3 Q4_K_M — shipped) | OpenRamble Voice v3 (Q4_K_M) | 56.7 / 85.3 / 89.2 | 150.8x | 5.26% | 3.85% | **4.62%** (-0.58 pp [-1.91, +0.00]) | 0 | 193 / 48 MB | 486 MB | 0.04 s |
| ORE Metal (Voice v4 flagship Q8_0) | OpenRamble Voice v4 flagship-b6 (Q8_0) | 57.5 / 78.5 / 81.9 | 151.0x | 6.32% | 5.13% | **5.78%** (+0.58 pp [+0.00, +1.80]) | 0 | 194 / 48 MB | 740 MB | 0.05 s |

