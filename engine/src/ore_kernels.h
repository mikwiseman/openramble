// ore_kernels.h - the arithmetic the engine spends its time in.
//
// The encoder is matrix products of one shape: a weight matrix against every
// frame of the clip. A general tensor library multiplies one weight row by one
// frame at a time. These kernels put the frames in the vector lanes instead:
// activations are stored in blocks of 16 frames, interleaved four columns at a
// time, so one instruction multiplies four weights by 8 or 16 frames and the
// results land one frame per lane. Nothing is ever summed across a register.
//
// One table of function pointers per instruction set, chosen once at start
// from what the processor reports. Every table computes the same integers and
// accumulates floats in the same order, so a clip gives the same bits whichever
// table runs it, on any processor with fused multiply-add (every x86 with
// AVX2, every arm64). The "sse" table, for older x86 processors, has no fused
// multiply-add and can differ from the others in the last bits.
#ifndef ORE_KERNELS_H
#define ORE_KERNELS_H

#include "ore_base.h"

#define ORE_FB 16  // frames per block

// Number of 16-frame blocks that hold `rows` frames.
ORE_INLINE int ore_frame_blocks(int rows) { return (rows + ORE_FB - 1) / ORE_FB; }

// Activations quantized to int8 for a Q4_K or Q8_0 product.
//   q : [ntb][n / 4][16 frames][4 columns]  (64 bytes per group of 4 columns)
//   d : [ntb][nb][16 frames]                 scale of each scale-block
//   gs: [ntb][nb][8][16 frames]              Q4_K only: sum of each 32 columns
// Scale-blocks are 256 columns for Q4_K (ggml's Q8_K) and 32 for Q8_0. Lanes
// past the last frame are zero.
typedef struct {
    int       rows;  // valid frames
    int       n;     // columns: a multiple of 256 (Q4_K) or 32 (Q8_0)
    int       nb;    // scale-blocks per frame
    int       ntb;   // 16-frame blocks
    int8_t *  q;
    float *   d;
    int32_t * gs;
    int16_t * q3s;   // Q8_K only: [ntb][nb*16][32 int16] = 4 * pair sums per 16 cols
    size_t    cap;
    void *    mem;
} ore_qact;

// Makes room for rows x n with scale-blocks of `block` columns (256 or 32).
// Returns 0 when out of memory.
int  ore_qact_reserve(ore_qact * a, int rows, int n, int block);
void ore_qact_free(ore_qact * a);

typedef struct ore_kernels {
    const char * name;

    // x: frames of n floats, `xstride` floats apart. Fills 16-frame blocks
    // [tb0, tb1) of `out`, which ore_qact_reserve sized.
    void (*quantize_q8k)(const float * x, size_t xstride, int tb0, int tb1, ore_qact * out);
    void (*quantize_q80)(const float * x, size_t xstride, int tb0, int tb1, ore_qact * out);

    // y[t * ystride + r] = sum_k W[r][k] * x[t][k] for r in [r0, r1), all t.
    // W is rows of n_in Q4_K values (n_in / 256 blocks of 144 bytes each).
    void (*gemm_q4k)(const uint8_t * w, int n_in, int r0, int r1, const ore_qact * x, float * y, size_t ystride);
    // The same for Q8_0 weights (n_in / 32 blocks of 34 bytes per row).
    void (*gemm_q80)(const uint8_t * w, int n_in, int r0, int r1, const ore_qact * x, float * y, size_t ystride);

    // y[t * ystride + r] = sum_k W[r][k] * x[t][k], r in [r0, r1), t in
    // [0, rows), summed in order of k with fused multiply-add. W row r starts
    // at w + r * wstride elements and is contiguous in k; `w_is_f16` selects
    // half or single precision. The frames come packed by ore_pack16:
    // xp[(tb * n_in + k) * 16 + f]. `scratch` holds 6 * n_in floats.
    void (*gemm_f32)(const void * w, int w_is_f16, size_t wstride, int n_in, int r0, int r1, const float * xp,
                     int rows, float * y, size_t ystride, float * scratch);

    // The element-wise steps. Sums run in 16 lanes (element i in lane i % 16)
    // that are added pairwise at the end, so the result does not depend on
    // the register width.

    // y = gamma * (x - mean) / sqrt(var + eps) + beta over n values.
    void (*layer_norm)(const float * x, float * y, int n, const float * gamma, const float * beta, float eps);
    // x[i] = x[i] / (1 + exp(-x[i]))
    void (*silu)(float * x, size_t n);
    // out[i] = a[i] * (1 / (1 + exp(-b[i])))
    void (*glu)(const float * a, const float * b, float * out, size_t n);
    // s = softmax(s) over n values, in place.
    void (*softmax)(float * s, int n);
    // log(sum_i exp(v[i])), without the values more than 14 below the largest.
    // Texts are judged by it, so every table gives the bits of the plain loop:
    // what is added has no bit below 2^-44, so up to a sum of 512 a double holds
    // all of it in any order, and beyond that the plain loop itself is asked.
    float (*log_sum_exp)(const float * v, int n);
    // One frame of a depthwise convolution followed by the folded batch norm
    // and SiLU: acc[c] = sum_j w[j * n + c] * taps[j][c] in order of j (a NULL
    // tap is a frame outside the clip and counts as zero);
    // out[c] = silu(acc[c] * scale[c] + bias[c]).
    void (*dwconv_bn_silu)(const float * const * taps, const float * w, int k, int n, const float * scale,
                           const float * bias, float * out);
    // The same accumulation with only a bias: out[c] = acc[c] + bias[c].
    void (*dwconv_bias)(const float * const * taps, const float * w, int k, int n, const float * bias, float * out);
    // y[r] = sum_k w[r * cols + k] * x[k] for one vector, fused, in the 16
    // lanes above.
    void (*gemv_f32)(const float * w, int rows, int cols, const float * x, float * y);
    // Same for Q8_0 weights (cols a multiple of 32) against an activation
    // vector already quantized to Q8_0 (xq[cols], xd[cols/32]).
    void (*gemv_q80)(const uint8_t * w, int rows, int cols, const int8_t * xq, const float * xd, float * y);
    // Multi-vector Q8_0 GEMV for 1..N quantized activation vectors against the
    // same weight matrix `w` (rows x cols, cols a multiple of 32). Loads each
    // 32-byte weight block and f16 scale once and dots against up to 4 vectors
    // in registers. Matches `gemv_q80` bit-for-bit on FMA tables.
    void (*gemv_q80_nvec)(const uint8_t * w, int rows, int cols, int n_vec, const int8_t * const * xq,
                          const float * const * xd, float * const * y);
    // Q3_K weights as Q8_0 ones, exactly: 256 x blocks values, 110 bytes a
    // block in, 272 out.
    void (*q3k_to_q80)(const uint8_t * w, size_t blocks, uint8_t * out);
    // Direct fused Q3_K matrix product against Q8_K activations (`x->q3s` filled).
    void (*gemm_q3k)(const uint8_t * w, int n_in, int r0, int r1, const ore_qact * x, float * y, size_t ystride);
    // Direct fused Q3_K and Q4_K single-vector products against Q8_K activations.
    void (*gemv_q3k)(const uint8_t * w, int rows, int cols, const int8_t * xq, const float * xd, float * y);
    void (*gemv_q4k)(const uint8_t * w, int rows, int cols, const int8_t * xq, const float * xd, const int32_t * xgs,
                     float * y);
    // x[i] = 1 / (1 + exp(-x[i]))
    void (*sigmoid)(float * x, size_t n);
    // y[i] = x[i] * g[i] / sqrt(mean(x^2) + eps), 16-lane double sum.
    void (*rms_norm)(const float * x, float * y, int n, const float * g, double eps);
    // Multi-frame depthwise convolutions over rows t in [t0, t1) of T frames.
    void (*dwconv_bias_rows)(const float * x, size_t xstride, const float * w, const float * bias, int T, int t0,
                             int t1, int k, int n, float * out, size_t ostride);
    void (*dwconv_bn_silu_rows)(const float * x, size_t xstride, const float * w, const float * scale,
                                const float * bias, int T, int t0, int t1, int k, int n, float * out, size_t ostride);
    // Single-head scaled dot-product attention over T frames of head width hd:
    // O[tq] = sum_tk softmax_tk((Q[tq] . K[tk]) * scale) * V[tk].
    // `scratch` holds at least (2 * T * hd + 16 * T + 16 * hd + 6 * hd) floats.
    void (*attend_f32)(const float * q, size_t qstride, const float * k_mat, size_t kstride, const float * v,
                       size_t vstride, float * o, size_t ostride, int T, int hd, float scale, float * scratch);
    // Pack 16-frame blocks [tb0, tb1) for gemm_f32.
    void (*pack16)(const float * x, size_t xstride, int rows, int n, int tb0, int tb1, float * xp);
    // Direct Q6_K against Q8_0 activation vector / quantized activation matrix (exact block/group order).
    void (*gemv_q6k)(const uint8_t * w, int r0, int r1, int n_in, const int8_t * xq, const float * xd, float * y);
    void (*gemm_q6k)(const uint8_t * w, int n_in, int r0, int r1, const ore_qact * x, float * y, size_t ystride);
    // Row-major C[m, n] = (fresh ? 0 : C) + A[m, k] * B[k, n].
    void (*sgemm_nn)(int m, int n, int k, const float * a, int la, const float * b, float * c, int lc, int fresh);
    // Packed INT8 weight pre-pack and GEMM for cleaner (`k % 32 == 0`, `n % 16 == 0`).
    void (*q8_pack_b)(const float * b, int k, int n, int8_t * bq, float * bscale, int32_t * bsum);
    void (*q8_gemm)(int m, int n, int k, const float * a, int la, const int8_t * bq, const float * bscale,
                    const int32_t * bsum, float * c, int lc, int fresh, uint8_t * aq_buf, float * ascale_buf);
    // Vectorized element-wise helpers for cleaner, scribe, and speaker.
    void (*lstm_gates)(float * h, float * c, const float * g, const float * bias, int n);
    void (*tanh_bias)(float * x, const float * b, int rows, int width);
    void (*silu_mul)(float * a, const float * b, size_t n);
    void (*add_scaled)(float * x, const float * y, float scale, size_t n);
    void (*rope_neox)(float * q, const float * cs, int head);
    int  (*argmax_f32)(const float * v, int n);
    void (*conv_epilogue)(const float * y_tmp, const float * bias, const float * skip, float * dst, int rows,
                          int outputs, int relu);
    void (*fddt_proj4)(const void * w, int is_f16, const float f[4], const float * bias, float * out, int n,
                       int do_tanh);
    // Low-rank add-on (LoRA) kernels:
    //   lora_down:   z[t * rank + j] = scale * dot(f16(a[j * n_in ..]), x[t * xstride ..]) for t in [t0, t1).
    //   lora_up_add: y[t * ystride + r] += dot(f16(b[r * rank ..]), z[t * rank ..]) for r in [r0, r1), t in [0, rows).
    void (*lora_down)(const uint16_t * a, int rank, int n_in, float scale, const float * x, size_t xstride,
                      int t0, int t1, float * z);
    void (*lora_up_add)(const uint16_t * b, int r0, int r1, int rank, const float * z, int rows,
                        float * y, size_t ystride);
} ore_kernels;

// Quantize one float vector of `n` (multiple of 256) elements to Q8_K, matching
// `quantize_q8k` bit-for-bit. `xgs` (may be NULL) receives 8 sums per 256 cols.
void ore_quantize_vec_q8k(const float * x, int n, int8_t * xq, float * xd, int32_t * xgs);

// Reference fallbacks shared by non-AVX2 kernel tables.
void ore_gemm_q3k_generic(const uint8_t * w, int n_in, int r0, int r1, const ore_qact * x, float * y, size_t ystride);
void ore_gemv_q3k_generic(const uint8_t * w, int rows, int cols, const int8_t * xq, const float * xd, float * y);
void ore_gemv_q4k_generic(const uint8_t * w, int rows, int cols, const int8_t * xq, const float * xd,
                          const int32_t * xgs, float * y);
void ore_gemv_q6k_generic(const uint8_t * w, int r0, int r1, int n_in, const int8_t * xq, const float * xd, float * y);
void ore_gemm_q6k_generic(const uint8_t * w, int n_in, int r0, int r1, const ore_qact * x, float * y, size_t ystride);
void ore_sgemm_nn_generic(int m, int n, int k, const float * a, int la, const float * b, float * c, int lc, int fresh);
void ore_q8_pack_b_generic(const float * b, int k, int n, int8_t * bq, float * bscale, int32_t * bsum);
void ore_q8_gemm_generic(int m, int n, int k, const float * a, int la, const int8_t * bq, const float * bscale,
                         const int32_t * bsum, float * c, int lc, int fresh, uint8_t * aq_buf, float * ascale_buf);
void ore_lstm_gates_generic(float * h, float * c, const float * g, const float * bias, int n);
void ore_tanh_bias_generic(float * x, const float * b, int rows, int width);
void ore_silu_mul_generic(float * a, const float * b, size_t n);
void ore_add_scaled_generic(float * x, const float * y, float scale, size_t n);
void ore_rope_neox_generic(float * q, const float * cs, int head);
int  ore_argmax_f32_generic(const float * v, int n);
void ore_conv_epilogue_generic(const float * y_tmp, const float * bias, const float * skip, float * dst, int rows,
                               int outputs, int relu);
void ore_fddt_proj4_generic(const void * w, int is_f16, const float f[4], const float * bias, float * out, int n,
                            int do_tanh);
void ore_lora_down_generic(const uint16_t * a, int rank, int n_in, float scale, const float * x, size_t xstride,
                           int t0, int t1, float * z);
void ore_lora_up_add_generic(const uint16_t * b, int r0, int r1, int rank, const float * z, int rows,
                             float * y, size_t ystride);
void ore_sigmoid_generic(float * x, size_t n);
void ore_rms_norm_generic(const float * x, float * y, int n, const float * g, double eps);
void ore_dwconv_bias_rows_generic(const float * x, size_t xstride, const float * w, const float * bias, int T, int t0,
                                  int t1, int k, int n, float * out, size_t ostride);
void ore_dwconv_bn_silu_rows_generic(const float * x, size_t xstride, const float * w, const float * scale,
                                     const float * bias, int T, int t0, int t1, int k, int n, float * out,
                                     size_t ostride);
void ore_attend_f32_generic(const float * q, size_t qstride, const float * k_mat, size_t kstride, const float * v,
                            size_t vstride, float * o, size_t ostride, int T, int hd, float scale, float * scratch);

// For a Q3_K group's scale (0..63): the eight values its weights can have, by
// their two low bits and the top one, as integers for a Q8_0 scale of -d.
// Twice, for instructions that look up 16 bytes.
extern const int8_t ore_q3k_values[64][16];

// The sixteen 6-bit scales of a Q3_K block, unpacked four at a time.
ORE_INLINE void ore_q3k_scales(const uint8_t * blk, uint8_t sc[16]) {
    uint32_t u0, u1, u2;
    memcpy(&u0, blk + 96, 4);
    memcpy(&u1, blk + 100, 4);
    memcpy(&u2, blk + 104, 4);
    const uint32_t m4 = 0x0f0f0f0fu, m2 = 0x03030303u;
    const uint32_t w0 = (u0 & m4) | ((u2 & m2) << 4);
    const uint32_t w1 = (u1 & m4) | (((u2 >> 2) & m2) << 4);
    const uint32_t w2 = ((u0 >> 4) & m4) | (((u2 >> 4) & m2) << 4);
    const uint32_t w3 = ((u1 >> 4) & m4) | (((u2 >> 6) & m2) << 4);
    memcpy(sc, &w0, 4);
    memcpy(sc + 4, &w1, 4);
    memcpy(sc + 8, &w2, 4);
    memcpy(sc + 12, &w3, 4);
}

// The scale of the Q8_0 blocks a Q3_K block becomes.
ORE_INLINE uint16_t ore_q3k_scale(const uint8_t * blk) { return ore_rd16(blk + 108) ^ 0x8000u; }

// xp[(tb * n + k) * 16 + f] = x[(tb * 16 + f) * xstride + k], zero past `rows`.
// xp holds ore_frame_blocks(rows) * n * 16 floats. Packs blocks [tb0, tb1).
void ore_pack16(const float * x, size_t xstride, int rows, int n, int tb0, int tb1, float * xp);

#define ORE_GENERIC_EXTRAS \
    ore_gemv_q6k_generic, ore_gemm_q6k_generic, ore_sgemm_nn_generic, ore_q8_pack_b_generic, ore_q8_gemm_generic, \
    ore_lstm_gates_generic, ore_tanh_bias_generic, ore_silu_mul_generic, ore_add_scaled_generic, \
    ore_rope_neox_generic, ore_argmax_f32_generic, ore_conv_epilogue_generic, ore_fddt_proj4_generic

// The best table this processor can run.
const ore_kernels * ore_kernels_pick(void);
#if ORE_DESKTOP_X86 && defined(ORE_SEPARATE_HELPERS)
const ore_kernels * ore_voice_kernels(void);
#else
#define ore_voice_kernels ore_kernels_pick
#endif
// A table by name ("generic", "neon", "avx512", "avx512+avx2", "avx2", "sse"), or NULL when
// this build or this processor does not have it.
const ore_kernels * ore_kernels_named(const char * name);

extern const ore_kernels ore_kernels_generic;
#if ORE_ARM64
extern const ore_kernels ore_kernels_neon;
#endif
#if ORE_X86
extern const ore_kernels ore_kernels_avx512;
extern const ore_kernels ore_kernels_avx512_f256;
extern const ore_kernels ore_kernels_avxvnni;
extern const ore_kernels ore_kernels_avx2;
#endif
#if ORE_X86 || ORE_WASM
extern const ore_kernels ore_kernels_sse;
#endif

#endif  // ORE_KERNELS_H
