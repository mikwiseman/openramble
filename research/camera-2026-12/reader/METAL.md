# FLARE Lip Reader on Apple Silicon Metal

Analysis of `lips.c` (FLARE Large, Q8_0) against `engine/src/ore_metal.m` and
`engine/src/ore_metal_shaders.h`, with exact multiply-accumulate (MAC) counts
for **1 second of film (`T = 25` frames at 25 fps, 96 x 96 grey cropped to 88 x 88)**.

## 1. Operation Count for 1 Second of Film (`T = 25`)

Every GEMM MAC is `M * K * N` (1 MAC = 2 FLOPs). Dimensions for FLARE Large:
`C = [96, 192, 384, 768]`, `S = [22, 11, 6, 3]`, `K = [7, 7, 5, 3]`,
`D = 768`, `FF = 3072`, `LAYERS = 18`, `HEADS = 12`, `KV = 2`, `HD = 64`,
`DEC = 6`, `DHEADS = 4`.

### Visual front end (`see`, run twice: `face` + `lip`)

| Substep (per eye, `T = 25`) | Shape (`M x K x N` or spatial) | MACs (one eye) | MACs (both eyes) |
|---|---|---:|---:|
| 3D stem (`5 x 4 x 4`, F32) | `12,100 x 80 x 96` | 92.93 M | 185.86 M |
| Stage 0 dwconv `7x7` (x2) | `12,100 x 49 x 96 x 2` | 113.84 M | 227.67 M |
| Stage 0 `pwconv1` + `pwconv2` (x2, Q8_0) | `12,100 x 96 x 384 x 4` | 1,784.22 M | 3,568.44 M |
| Stage 1 `down.1` (Q8_0) | `3,025 x 384 x 192` | 223.03 M | 446.05 M |
| Stage 1 dwconv `7x7` (x2) | `3,025 x 49 x 192 x 2` | 56.92 M | 113.84 M |
| Stage 1 `pwconv1` + `pwconv2` (x2, Q8_0) | `3,025 x 192 x 768 x 4` | 1,784.22 M | 3,568.44 M |
| Stage 2 `down.2` (Q8_0) | `900 x 768 x 384` | 265.42 M | 530.84 M |
| Stage 2 dwconv `5x5` (x2) | `900 x 25 x 384 x 2` | 17.28 M | 34.56 M |
| Stage 2 `pwconv1` + `pwconv2` (x2, Q8_0) | `900 x 384 x 1536 x 4` | 2,123.37 M | 4,246.73 M |
| Stage 3 `down.3` (Q8_0) | `225 x 1536 x 768` | 265.42 M | 530.84 M |
| Stage 3 dwconv `3x3` (x2) | `225 x 9 x 768 x 2` | 3.11 M | 6.22 M |
| Stage 3 `pwconv1` + `pwconv2` (x2, Q8_0) | `225 x 768 x 3072 x 4` | 2,123.37 M | 4,246.73 M |
| `proj` (Q8_0) | `25 x 768 x 768` | 14.75 M | 29.49 M |
| **Visual front end subtotal** | | **8.868 G** | **17.736 G** |

### Join, Conformer encoder, and decoder cross-KV (`T = 25`)

| Stage | Details | MACs / 1 s | GFLOPs / 1 s | Share of `lips_look` |
|---|---|---:|---:|---:|
| **Visual front end (`face` + `lip`)** | **17.17 G Q8_0 GEMM + 0.19 G stem + 0.38 G 2D dwconv** | **17.736 G** | **35.47** | **68.8%** |
| Join (`post_extract_proj`, Q8_0) | `25 x 2304 x 768` | 0.044 G | 0.09 | 0.2% |
| Conformer encoder (18 layers) | per layer: `2 x 3 x 25 x 768 x 3072` FFN + `QKVO` + `c1/c2` + attn + `k=15` dwconv | 7.808 G | 15.62 | 30.3% |
| Decoder cross-KV (6 layers) | `12 x 25 x 768 x 768` | 0.177 G | 0.35 | 0.7% |
| **Total `lips_look` (1 s, `T = 25`)** | **97.7% of all MACs are Q8_0 GEMMs** | **25.765 G** | **51.53** | **100.0%** |

At 10 s (`T = 250`), self-attention scales as `T^2`: `18 * 2 * 12 * 250^2 * 64 = 1.728 G` MACs across the 10 s clip (~0.17 G MACs/s), so the visual front end remains ~68% of total encoder arithmetic.

### Decoder autoregressive steps (`ore_lips_next`)

Each single call (`M = 1`, 6 layers + LM head):
- 6 layers (`self` QKVO + `cross` QO + `fc1`/`fc2`): `6 * (6 * 768^2 + 2 * 768 * 3072) = 49.55 M` MACs
- LM head (`vocab * 768`, e.g. `vocab = 1000..4096`): `0.77 M - 3.15 M` MACs
- Total: **~51 M MACs (~51 MB weight reads)** per step — memory-bandwidth bound, not compute bound; `simdgroup_matrix` `BM = 32` tiles in `ore_metal_shaders.h` would waste 31/32 lanes at `M = 1`, so CPU NEON (`gemv_q80`) or a dedicated `M = 1` Metal GEMV is preferable.

---

## 2. What Can Reuse `ore_metal.m` / `ore_metal_shaders.h` vs What Is Missing

| `lips.c` step | Existing `ore_metal_shaders.h` kernel | Status / what is missing |
|---|---|---|
| Zero-copy mmap weight buffer (`MTLBuffer`) | `ore_metal.m` / `ore_ear_metal.m` pattern | Reused directly (`newBufferWithBytesNoCopy`). |
| ConvNeXt `down.1..3`, `pwconv2`, `proj`, `join`, cross-KV (`ck`/`cv`) | `gemm_q80` with `EPI_BIAS_F32` (4) | **Reused directly** (all `K, N` multiples of 32). |
| ConvNeXt `pwconv1` + GELU | `gemm_q80` | **Missing epilogue:** added `EPI_GELU_HALF` (9) under `#ifdef ORE_LIPS` (Abramowitz & Stegun GELU, matching `lips.c`). |
| ConvNeXt 3D stem (`K = 80`) + `stem_norm` | None (`gemm_f32` requires `K % 32 == 0`) | **Missing:** implemented `lips_stem_ln` (fuses 88x88 crop, `(px/255-0.421)/0.165`, 5x4x4 stem, LayerNorm `1e-6`). |
| ConvNeXt 2D depthwise conv (`7x7`, `5x5`, `3x3`) + LayerNorm | None (`pre_dw` is stride-2 3x3 only) | **Missing:** implemented `lips_dwconv2d_ln` (coalesced simdgroup 2D dwconv + bias + LayerNorm `1e-6` -> FP16). |
| ConvNeXt `gamma` residual | None | **Missing:** implemented `lips_gamma_add` (`x += gamma * y`). |
| ConvNeXt downsample LayerNorm (`1e-6`) + 2x2 gather (with `pad` at stage 2) | None | **Missing:** implemented `lips_downsample_ln_gather` (disjoint 1-to-1 partition, fused LN + gather -> FP16). |
| ConvNeXt 3x3 average pool + LayerNorm (`1e-5`) | None | **Missing:** implemented `lips_pool_ln` -> FP16. |
| Conformer FFN `gate_proj`, `up_proj`, `down_proj` | `gemm_q80` (`EPI_SILU_HALF`, `EPI_HALF`, `EPI_ADD_HALF_F32`) | Reusable directly once Conformer moves to Metal; needs small elementwise `b *= c` kernel for SwiGLU. |
| Conformer `q/k/v/o`, `c1/c2` | `gemm_q80` (`EPI_HALF`, `EPI_ADD_F32`) | Reusable directly. |
| Conformer GLU (`c1` -> `a`) | `glu_f16` | Reusable directly. |
| Conformer RMSNorm (`eps = 1e-6`) | Similar to `ear_norm` in `ore_ear_shaders.h` | **Missing for Conformer:** small simdgroup RMSNorm kernel (FP32->FP16 and in-place FP32). |
| Conformer RoPE (base `1e6`, half-split) + GQA (12 Q / 2 KV, `hd = 64`) | None (`rel_pos_attn` uses Shaw rel-pos; `ear_turn` is interleaved base `1e4`) | **Missing for Conformer:** half-split RoPE + GQA online-softmax attention kernel. |
| Conformer 1D dwconv (`k = 15`) + RMSNorm + SiLU | None (`dwconv_bn_silu_f16` folds BatchNorm, not RMSNorm) | **Missing for Conformer:** 15-tap 1D dwconv -> RMSNorm -> SiLU kernel. |
| Decoder (`ore_lips_next`, `M = 1`) | None (tiled `BM = 32` GEMM underutilizes GPU at `M = 1`) | Keep on CPU or add dedicated `M = 1` Q8_0 GEMV kernel later. |

---

## 3. First Part Built: Metal ConvNeXt Visual Front End (`ore_lips_metal.m`)

The ConvNeXt visual front ends (`face` + `lip`) account for **68.8%** of all
`lips_look` operations (17.74 G MACs / 35.47 GFLOPs per second of film), and
every Q8_0 matrix inside them has large `M` (`225` to `12,100` rows per second),
saturating Apple Silicon's `simdgroup_matrix` units.

`engine/src/ore_lips_metal.m` + `engine/src/ore_lips_shaders.h` implement the
complete ConvNeXt front end (`ore_lips_metal_see`) in chunks of 16 frames
(~13.6 MB private GPU scratch for FLARE Large), with automatic fallback to
`see_cpu()` whenever Metal is unavailable, disabled (`ore_lips_set_gpu_enabled(s, 0)`),
or fails at runtime. Combined with `ore_lips_begin` / `ore_lips_feed`, the
front end can run incrementally while the user holds the dictation key, leaving
only the 30.3% Conformer encoder (next Metal step) + decoder after key release.
