# ore: OpenRamble's C and Metal speech recognition engine

`ore` turns 16 kHz speech into text with NVIDIA Parakeet TDT and OpenRamble Voice GGUF models. It is written in plain C11 with zero external runtime dependencies, runs on x86-64 and ARM64 CPUs across macOS, Windows, Linux, iOS, and Android, and uses a native Metal backend on Apple silicon.

Because `ore` is built specifically for the FastConformer TDT architecture, it carries no tensor framework, no graph interpreter, and no extra models.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="../docs/images/numbers/engine-night.svg">
  <img alt="Time for ten seconds of speech on a Mac with an M4 Pro, with the same speech model. Ramble 53 milliseconds, FluidAudio 60, transcribe.cpp 100, parakeet-mlx 162." src="../docs/images/numbers/engine.svg" width="100%">
</picture>

<sub>Ten seconds of speech on a Mac with an M4 Pro, with the same speech model in every engine.</sub>

## Benchmarks (identical Parakeet v3 weights)

All rivals below ran the exact same base Parakeet TDT 0.6B v3 weights on the same 200 English and Russian FLEURS clips (34.3 minutes of audio) in ABBA interleaved rounds under `/usr/bin/time` with exact paired bootstrap 95% confidence intervals. Full tables, scripts, and 6,767-clip accuracy gates live in [`research/ore-bench-2026-12/BOARD.md`](../research/ore-bench-2026-12/BOARD.md).

### macOS M4 Pro (200 clips, 34.3 min, ABBA)

| Runtime | p50 / p95 / p99 (ms) | Speed | Pooled WER (Δ vs ORE) | Lost words | Peak Footprint / RSS | Load |
|---|---:|---:|---|---:|---:|---:|
| **ORE Metal (`Q8_0`)** | **52.8 / 102.9 / 133.6** | **174.3×** | **5.75%** (baseline) | **0** | **238 / 62 MB** | **0.05 s** |
| FluidAudio CoreML (ANE) | 59.6 / 122.8 / 148.6 | 155.6× | 6.72% (`+0.97 pp`) | 9 | 59 / 109 MB\* | 0.21 s |
| `transcribe.cpp` Metal (`Q8_0`) | 100.2 / 172.4 / 252.2 | 94.3× | 5.75% (`+0.00 pp`) | 0 | 323 / 299 MB | 1.21 s |
| `parakeet-mlx` GPU (`bf16`) | 161.9 / 356.1 / 580.7 | 55.8× | 6.12% (`+0.37 pp`) | 0 | 18,335 / 841 MB | 0.51 s |
| **ORE CPU 4t (`Q8_0`)** | **255.9 / 446.3 / 593.4** | **37.5×** | **5.80%** (`+0.05 pp`) | **0** | **188 / 927 MB** | **0.00 s** |
| `sherpa-onnx` CPU 4t (`int8`) | 278.6 / 512.9 / 818.1 | 33.9× | 8.16% (`+2.41 pp`) | 13 | 2,196 / 2,212 MB | 0.93 s |
| `transcribe.cpp` CPU 4t (`Q8_0`) | 415.5 / 802.5 / 1094.2 | 22.7× | 5.77% (`+0.02 pp`) | 0 | 686 / 1,464 MB | 0.20 s |

_\* CoreML Neural Engine keeps model weights outside process memory. On 5 second idle cadence between takes, ORE Metal with `ore_session_prewarm_gpu()` holds p95 at **86.7 ms** versus **232.2 ms** for FluidAudio CoreML (`2.7×` tighter tail) and **503.8 ms** for `parakeet-mlx` (`5.8×` tighter tail)._

### Linux x86-64 (dedicated 4-core Intel Xeon Sapphire Rapids, 200 clips, ABBA)

| Runtime (CPU 4t) | p50 / p95 / p99 (ms) | Speed | Pooled WER | Lost words | Peak RSS | Disk | Load |
|---|---:|---:|---:|---:|---:|---:|---:|
| **ORE (`Q8_0, pw=Q8_0`)** | **817.7 / 1426.7 / 1951.3** | **11.5×** | **5.77%** | **0** | **770 MB** | **669 MB** | **0.01 s** |
| ORE (`Q8_0, pw=F16`) | 840.5 / 1553.0 / 2093.3 | 11.2× | 5.80% | 0 | 838 MB | 740 MB | 0.01 s |
| `sherpa-onnx` (`int8`) | 928.4 / 1675.5 / 2457.7 | 10.2× | 8.01% | 13 | 1,097 MB | 670 MB | 3.54 s |
| `transcribe.cpp` (`Q8_0`) | 1161.7 / 2192.7 / 2923.7 | 8.1× | 5.77% | 0 | 1,316 MB | 740 MB | 0.47 s |

### Cross-platform CPU matrix (CI `engine-bench.yml`, 8 s clip, 4 threads, `Q4_K_M`)

Every platform below produced the identical SHA-256 output checksum `b8fecc52e7b04045`:

| Platform | ORE idle | `transcribe.cpp` idle | Speedup | Under 100% CPU load (ORE 4t vs `tcpp` 4t) |
|---|---:|---:|---:|---|
| **Windows x86_64** (AMD EPYC) | **346 ms** | 707 ms | **2.0×** | **589 ms** vs 18,931 ms (**32×**) |
| **Linux arm64** (Neoverse-N2) | **480 ms** | 1,404 ms | **2.9×** | **1,414 ms** vs 10,219 ms (**7.2×**) |
| **Apple M1** (CPU only) | **596 ms** | 1,254 ms | **2.1×** | **1,245 ms** vs 18,307 ms (**14.7×**) |
| **Intel Mac** (Core i7-8700B) | **778 ms** | 1,931 ms | **2.5×** | **1,775 ms** vs 39,577 ms (**22×**) |
| **Linux x86_64** (Intel Xeon) | **565 ms** | 634 ms | **1.1×** | **1,473 ms** vs 4,434 ms (**3.0×**) |

## Using `ore` in C

```c
#include "ore.h"

ore_model *   model   = ore_model_open("openramble-voice-v5.2-Q8_0.gguf", NULL);
ore_session * session = ore_session_open(model, 0);   // 0 picks default threads

// Optional: wake Metal GPU asynchronously during mic handoff
ore_session_prewarm_gpu(session);

if (ore_run(session, samples, n_samples) == ORE_OK) {
    puts(ore_text(session));
}

ore_session_close(session);
ore_model_close(model);
```

[`include/ore.h`](include/ore.h) is the entire public API. It also exposes word timestamps, per-token confidences, custom vocabulary boosting (`ore_session_set_vocabulary`), the forms a person taught and that stay as heard (`ore_session_set_taught`), the languages a person writes in (`ore_session_set_languages`), stage timings (`ore_last_timings`), and an abort callback.

## Building

The sources in `src/` compile directly with nothing to configure:

- **CMake** (static library, CLI, tests):
  `cmake -S engine -B build && cmake --build build --parallel && ctest --test-dir build`
- **Swift:** [`Package.swift`](Package.swift) exposes the `ORE` module directly.
- **Rust:** compile `src/*.c` via the `cc` crate (see `core/ramble-engine`). On MSVC, pass `/arch:AVX2` to `ore_kernels_avx2.c`; every other compiler reads target attributes from source.

## Runtime kernel dispatch

One binary runs on every processor of its architecture. When a session opens, `ore` queries CPU capabilities and selects the fastest kernel table:

| Kernel set | Processors |
|---|---|
| `metal` | Apple silicon Macs and iPhones (GPU encoder + fused CPU decoder) |
| `neon` | ARM64 with dot-product instructions (Apple silicon, ARM servers, Android, Windows on ARM) |
| `avx512` | x86-64 with AVX-512 VNNI (AMD Zen 4+, Intel Ice Lake+; Zen 4 uses `avx512+avx2` for float GEMM) |
| `avx2` | x86-64 with AVX2 and FMA (Intel Haswell 2013+, AMD Excavator 2015+) |
| `sse` | x86-64 with SSSE3 and SSE4.1 (2008+) |
| `generic` | Any other 64-bit processor, in plain C |

## Quantizing 1×1 pointwise convolutions (`tools/quantize_pw.py`)

Standard `transcribe-quantize` skips the 48 `enc.blocks.*.conv.pointwise{1,2}.weight` tensors (`dims[0] == 1`), leaving 151 MB in F16. Both `ore` CPU and Metal execute `Q8_0` pointwise convolutions natively:

```bash
python3 engine/tools/quantize_pw.py in.gguf out.gguf --type q8_0
```

Quantizing `pw1`/`pw2` to `Q8_0` shrinks every model file by **70.8 MB**, cuts RAM by **52 to 68 MB**, speeds up CPU inference, and passed **14/14 measures** across 6,767 clips (22.1 hours) with zero regressions.

## Tools and offline guarantee

- `ore-cli run|time|dump MODEL CLIP.wav|LIST.txt [THREADS]` runs, times, or batch-dumps transcripts. `--no-marks` leaves out the pass that gives English and Russian without commas and full stops their marks back ([`research/marks-2026-12`](../research/marks-2026-12/README.md)). `--spelling Packages/LocalASR/Sources/LocalASR/Resources/spelling.bin` writes English words in a Russian sentence the way people type them, as every app does ([`research/spelling-2026-12`](../research/spelling-2026-12/README.md)).
- `ore-cli scribe MODEL CLIP.wav|LIST.txt [--cpu]` writes clips down with the network of `ore_scribe.h`.
- `kbench MODEL` benchmarks individual kernels against generic C.
- `team-bench VOICE CLIP.wav… [--ear EAR] [--third EAR]` (macOS, Linux) shows what it costs to have more than one model read the same take: how long a person waits when the models run one by one, side by side or ahead of the key, what they hold in memory and, on Apple silicon, the energy. It prints no words. `scripts/team-on-a-mac.sh` builds and runs it in a folder of its own.
- [`include/ore_ear.h`](include/ore_ear.h) reads a clip of up to a minute with a second network, a Zapformer transducer from a GGUF of its own (`zapformer-rnnt`). It is a trial for Russian on Apple silicon Macs; a program that never opens one computes what it did before. `test_ear` checks it without its model file.
- [`include/ore_scribe.h`](include/ore_scribe.h) reads a clip of up to 35 seconds with a third network, Cohere's kind of Conformer with a decoder that writes the words, from the 3-bit GGUF (`cohere_v2`) transcribe.cpp also reads. It is a trial for English beside the recognizer. `test_scribe` checks it without its model file.
- `selftest` verifies every kernel set, quantizer, mel frontend, thread pool, and decoder invariant without a model file.
- `scripts/check-symbols.sh [--allow-metal] libore.a` fails if `libore.a` imports any system symbol beyond memory, math, one read-only `mmap`, a clock, and threads.

## Long audio and limits

- **Long audio:** Models carrying the Parakeet Ultra VAD head (OpenRamble Voice v3/v4) automatically segment clips of any length at pauses (a 1-hour continuous file finishes in 19.5 seconds on M4 Pro Metal, 99.4% words preserved, bounded memory). Base Parakeet v3 without a VAD head accepts clips up to 30 s.
- **What `ore` does not do:** No Windows/Linux GPU backend (CPU SIMD only; Apple silicon uses Metal), and no token-by-token partial streaming (live streaming uses pause segmentation in `core/ramble-core`).

MIT License. See [`NOTICE.md`](NOTICE.md) for upstream attributions.
