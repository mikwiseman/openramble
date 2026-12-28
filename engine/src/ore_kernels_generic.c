// ore_kernels_generic.c - the kernels in plain C. This file is the definition
// of what every other table must compute; it is also what runs on a processor
// none of the others covers.
#include "ore_kernels.h"

#include <math.h>
#include <stdlib.h>

#if defined(_WIN32)
#include <malloc.h>
#endif

void * ore_alloc(size_t bytes) {
    if (bytes == 0) bytes = 64;
    bytes = (bytes + 63) & ~(size_t) 63;
#if defined(_WIN32)
    void * p = _aligned_malloc(bytes, 64);
#else
    void * p = NULL;
    if (posix_memalign(&p, 64, bytes) != 0) p = NULL;
#endif
    if (p) memset(p, 0, bytes);
    return p;
}

void ore_free(void * p) {
#if defined(_WIN32)
    _aligned_free(p);
#else
    free(p);
#endif
}

int ore_qact_reserve(ore_qact * a, int rows, int n, int block) {
    const int    ntb     = ore_frame_blocks(rows);
    const int    nb      = n / block;
    const size_t q_bytes = (size_t) ntb * (size_t) n * ORE_FB;
    const size_t d_bytes = (size_t) ntb * (size_t) nb * ORE_FB * sizeof(float);
    const size_t g_bytes = block == ORE_Q4K_BLOCK ? (size_t) ntb * (size_t) nb * 8 * ORE_FB * sizeof(int32_t) : 0;
    const size_t s_bytes = block == ORE_Q4K_BLOCK ? (size_t) ntb * (size_t) nb * 16 * 32 * sizeof(int16_t) : 0;
    const size_t need    = q_bytes + d_bytes + g_bytes + s_bytes + 64;
    if (need > a->cap) {
        ore_free(a->mem);
        a->mem = ore_alloc(need);
        a->cap = a->mem ? need : 0;
        if (!a->mem) return 0;
    }
    a->rows = rows;
    a->n    = n;
    a->nb   = nb;
    a->ntb  = ntb;
    a->q    = (int8_t *) a->mem;
    a->d    = (float *) ((uint8_t *) a->mem + q_bytes);
    a->gs   = g_bytes ? (int32_t *) ((uint8_t *) a->mem + q_bytes + d_bytes) : NULL;
    a->q3s  = s_bytes ? (int16_t *) ((uint8_t *) a->mem + q_bytes + d_bytes + g_bytes) : NULL;
    return 1;
}

void ore_qact_free(ore_qact * a) {
    ore_free(a->mem);
    memset(a, 0, sizeof(*a));
}

void ore_pack16(const float * x, size_t xstride, int rows, int n, int tb0, int tb1, float * xp) {
    for (int tb = tb0; tb < tb1; ++tb) {
        float * blk = xp + (size_t) tb * n * ORE_FB;
        for (int f = 0; f < ORE_FB; ++f) {
            const int t = tb * ORE_FB + f;
            if (t < rows) {
                const float * xr = x + (size_t) t * xstride;
                for (int k = 0; k < n; ++k) blk[(size_t) k * ORE_FB + f] = xr[k];
            } else {
                for (int k = 0; k < n; ++k) blk[(size_t) k * ORE_FB + f] = 0.0f;
            }
        }
    }
}

// Round to nearest, ties to even, for |v| < 2^22 (the trick ggml uses).
ORE_INLINE int nearest_even(float v) {
    float   s = v + 12582912.f;
    int32_t i;
    memcpy(&i, &s, 4);
    return (i & 0x007fffff) - 0x00400000;
}

// Where frame f of block tb keeps columns [4 * k4, 4 * k4 + 4).
ORE_INLINE int8_t * qcell(const ore_qact * a, int tb, int k4, int f) {
    return a->q + (((size_t) tb * (size_t) (a->n / 4) + (size_t) k4) * ORE_FB + (size_t) f) * 4;
}

// ---- quantize ---------------------------------------------------------------

// ggml's Q8_K: per 256 values, the value of largest magnitude maps to -127.
static void quantize_q8k_generic(const float * x, size_t xstride, int tb0, int tb1, ore_qact * out) {
    const int nb = out->nb;
    for (int tb = tb0; tb < tb1; ++tb) {
        for (int f = 0; f < ORE_FB; ++f) {
            const int     t   = tb * ORE_FB + f;
            const float * row = x + (size_t) t * xstride;
            for (int b = 0; b < nb; ++b) {
                int8_t    tmp[256];
                int32_t   sums[8] = { 0 };
                float     d       = 0.0f;
                memset(tmp, 0, sizeof tmp);
                if (t < out->rows) {
                    const float * p    = row + b * 256;
                    float         vmax = p[0], vmin = p[0];
                    for (int j = 1; j < 256; ++j) {
                        if (p[j] > vmax) vmax = p[j];
                        if (p[j] < vmin) vmin = p[j];
                    }
                    const float mx = (-vmin > vmax) ? vmin : vmax;
                    if (mx != 0.0f) {
                        const float iscale = -127.f / mx;
                        for (int j = 0; j < 256; ++j) {
                            int v = nearest_even(iscale * p[j]);
                            if (v > 127) v = 127;
                            tmp[j] = (int8_t) v;
                            sums[j / 32] += v;
                        }
                        d = 1.0f / iscale;
                    }
                }
                for (int c = 0; c < 64; ++c) memcpy(qcell(out, tb, b * 64 + c, f), tmp + 4 * c, 4);
                out->d[((size_t) tb * nb + b) * ORE_FB + f] = d;
                for (int g = 0; g < 8; ++g) out->gs[(((size_t) tb * nb + b) * 8 + g) * ORE_FB + f] = sums[g];
            }
        }
    }
}

// ggml's Q8_0: per 32 values, scale = max|x| / 127 kept in half precision.
static void quantize_q80_generic(const float * x, size_t xstride, int tb0, int tb1, ore_qact * out) {
    const int nb = out->nb;
    for (int tb = tb0; tb < tb1; ++tb) {
        for (int f = 0; f < ORE_FB; ++f) {
            const int     t   = tb * ORE_FB + f;
            const float * row = x + (size_t) t * xstride;
            for (int b = 0; b < nb; ++b) {
                int8_t tmp[32];
                float  d = 0.0f;
                memset(tmp, 0, sizeof tmp);
                if (t < out->rows) {
                    const float * p    = row + b * 32;
                    float         amax = 0.0f;
                    for (int j = 0; j < 32; ++j) {
                        const float a = fabsf(p[j]);
                        if (a > amax) amax = a;
                    }
                    const float dd = amax / 127.0f;
                    const float id = dd != 0.0f ? 1.0f / dd : 0.0f;
                    d              = ore_f16_to_f32(ore_f32_to_f16(dd));
                    for (int j = 0; j < 32; ++j) tmp[j] = (int8_t) nearest_even(p[j] * id);
                }
                for (int c = 0; c < 8; ++c) memcpy(qcell(out, tb, b * 8 + c, f), tmp + 4 * c, 4);
                out->d[((size_t) tb * nb + b) * ORE_FB + f] = d;
            }
        }
    }
}

// ---- Q4_K product -----------------------------------------------------------

// For each weight row and each frame, block by block:
//   M = sum_g mins[g] * (sum of the frame's values in group g)
//   S = sum_g scales[g] * sum_i q4[g][i] * q8[g][i]
//   sum = fma(-(dx * dmin), M, sum);  sum = fma(dx * d, S, sum)
// which is the order ggml's arm64 kernel uses, so the result is the same bits.
static void gemm_q4k_generic(const uint8_t * w, int n_in, int r0, int r1, const ore_qact * x, float * y,
                             size_t ystride) {
    const int    nb = n_in / 256;
    const size_t rb = (size_t) nb * ORE_Q4K_BYTES;
    for (int r = r0; r < r1; ++r) {
        const uint8_t * wr = w + (size_t) r * rb;
        ore_q4k_hdr     h[ORE_Q4K_MAX_BLOCKS];
        ore_q4k_decode_row(wr, nb, h);
        for (int t = 0; t < x->rows; ++t) {
            const int tb = t / ORE_FB, f = t % ORE_FB;
            float     sum = 0.0f;
            for (int b = 0; b < nb; ++b) {
                const uint8_t * qs = wr + (size_t) b * ORE_Q4K_BYTES + 16;
                int32_t         M = 0, S = 0;
                for (int g = 0; g < 8; ++g) {
                    M += (int32_t) h[b].sm[8 + g] * x->gs[(((size_t) tb * nb + b) * 8 + g) * ORE_FB + f];
                    // Groups 2j and 2j + 1 are the low and high halves of the
                    // same 32 bytes.
                    const uint8_t * u     = qs + (g >> 1) * 32;
                    const int       shift = (g & 1) * 4;
                    int32_t         dot   = 0;
                    for (int c = 0; c < 8; ++c) {
                        const int8_t * a = qcell(x, tb, b * 64 + g * 8 + c, f);
                        for (int i = 0; i < 4; ++i) dot += (int32_t) ((u[4 * c + i] >> shift) & 0x0f) * a[i];
                    }
                    S += (int32_t) h[b].sm[g] * dot;
                }
                const float dx = x->d[((size_t) tb * nb + b) * ORE_FB + f];
                sum            = ore_fmaf(-(dx * h[b].dmin), (float) M, sum);
                sum            = ore_fmaf(dx * h[b].d, (float) S, sum);
            }
            y[(size_t) t * ystride + r] = sum;
        }
    }
}

// ---- Q8_0 product -----------------------------------------------------------

// Per 32 columns: the exact integer dot product, converted and multiplied by
// the product of the two scales, accumulated in column order.
static void gemm_q80_generic(const uint8_t * w, int n_in, int r0, int r1, const ore_qact * x, float * y,
                             size_t ystride) {
    const int    nb = n_in / 32;
    const size_t rb = (size_t) nb * ORE_Q80_BYTES;
    for (int r = r0; r < r1; ++r) {
        const uint8_t * wr = w + (size_t) r * rb;
        for (int t = 0; t < x->rows; ++t) {
            const int tb = t / ORE_FB, f = t % ORE_FB;
            float     sum = 0.0f;
            for (int b = 0; b < nb; ++b) {
                const uint8_t * blk = wr + (size_t) b * ORE_Q80_BYTES;
                const int8_t *  qw  = (const int8_t *) blk + 2;
                int32_t         dot = 0;
                for (int c = 0; c < 8; ++c) {
                    const int8_t * a = qcell(x, tb, b * 8 + c, f);
                    dot += qw[4 * c] * a[0] + qw[4 * c + 1] * a[1] + qw[4 * c + 2] * a[2] + qw[4 * c + 3] * a[3];
                }
                const float s = ore_f16_to_f32(ore_rd16(blk)) * x->d[((size_t) tb * nb + b) * ORE_FB + f];
                sum           = ore_fmaf((float) dot, s, sum);
            }
            y[(size_t) t * ystride + r] = sum;
        }
    }
}

// ---- float product ----------------------------------------------------------

static void gemm_f32_generic(const void * w, int w_is_f16, size_t wstride, int n_in, int r0, int r1,
                             const float * xp, int rows, float * y, size_t ystride, float * scratch) {
    for (int r = r0; r < r1; ++r) {
        const float * wr;
        if (w_is_f16) {
            const uint16_t * h = (const uint16_t *) w + (size_t) r * wstride;
            for (int k = 0; k < n_in; ++k) scratch[k] = ore_f16_to_f32(h[k]);
            wr = scratch;
        } else {
            wr = (const float *) w + (size_t) r * wstride;
        }
        for (int t = 0; t < rows; ++t) {
            const float * col = xp + (size_t) (t / ORE_FB) * n_in * ORE_FB + (t % ORE_FB);
            float         sum = 0.0f;
            for (int k = 0; k < n_in; ++k) sum = ore_fmaf(wr[k], col[(size_t) k * ORE_FB], sum);
            y[(size_t) t * ystride + r] = sum;
        }
    }
}

// ---- element-wise steps -------------------------------------------------------

// Sixteen running sums, added pairwise: (l + l+8), then (l + l+4), (l + l+2),
// and the last two.
ORE_INLINE float sum16(const float * s) {
    float t8[8], t4[4];
    for (int i = 0; i < 8; ++i) t8[i] = s[i] + s[i + 8];
    for (int i = 0; i < 4; ++i) t4[i] = t8[i] + t8[i + 4];
    return (t4[0] + t4[2]) + (t4[1] + t4[3]);
}

static void layer_norm_generic(const float * x, float * y, int n, const float * gamma, const float * beta, float eps) {
    float s[16] = { 0 };
    for (int i = 0; i < n; ++i) s[i & 15] = s[i & 15] + x[i];
    const float mean = sum16(s) / (float) n;
    float       v[16] = { 0 };
    for (int i = 0; i < n; ++i) {
        const float d = x[i] - mean;
        v[i & 15]     = ore_fmaf(d, d, v[i & 15]);
    }
    const float var   = sum16(v) / (float) n;
    const float scale = 1.0f / sqrtf(var + eps);
    for (int i = 0; i < n; ++i) {
        const float d = x[i] - mean;
        const float t = (d * scale) * gamma[i];
        y[i]          = t + beta[i];
    }
}

static void silu_generic(float * x, size_t n) {
    for (size_t i = 0; i < n; ++i) x[i] = x[i] / (1.0f + ore_expf(0.0f - x[i]));
}

static void glu_generic(const float * a, const float * b, float * out, size_t n) {
    for (size_t i = 0; i < n; ++i) out[i] = a[i] * (1.0f / (1.0f + ore_expf(0.0f - b[i])));
}

static void softmax_generic(float * s, int n) {
    float mx = s[0];
    for (int i = 1; i < n; ++i) {
        if (s[i] > mx) mx = s[i];
    }
    float acc[16] = { 0 };
    for (int i = 0; i < n; ++i) {
        s[i]        = ore_expf(s[i] - mx);
        acc[i & 15] = acc[i & 15] + s[i];
    }
    const float inv = 1.0f / sum16(acc);
    for (int i = 0; i < n; ++i) s[i] = s[i] * inv;
}

static float log_sum_exp_generic(const float * v, int n) {
    float mx = v[0];
    for (int i = 1; i < n; ++i) {
        if (v[i] > mx) mx = v[i];
    }
    double sum = 0.0;
    for (int i = 0; i < n; ++i) {
        const float d = v[i] - mx;
        if (d > -14.0f) sum += (double) ore_expf(d);
    }
    return mx + (float) log(sum);
}

static void dwconv_bn_silu_generic(const float * const * taps, const float * w, int k, int n, const float * scale,
                                   const float * bias, float * out) {
    for (int c = 0; c < n; ++c) {
        float acc = 0.0f;
        for (int j = 0; j < k; ++j) {
            if (taps[j]) acc = ore_fmaf(w[(size_t) j * n + c], taps[j][c], acc);
        }
        const float t = acc * scale[c];
        const float u = t + bias[c];
        out[c]        = u / (1.0f + ore_expf(0.0f - u));
    }
}

static void dwconv_bias_generic(const float * const * taps, const float * w, int k, int n, const float * bias,
                                float * out) {
    for (int c = 0; c < n; ++c) {
        float acc = 0.0f;
        for (int j = 0; j < k; ++j) {
            if (taps[j]) acc = ore_fmaf(w[(size_t) j * n + c], taps[j][c], acc);
        }
        out[c] = acc + bias[c];
    }
}

static void gemv_f32_generic(const float * w, int rows, int cols, const float * x, float * y) {
    for (int r = 0; r < rows; ++r) {
        const float * wr    = w + (size_t) r * cols;
        float         a[16] = { 0 };
        for (int k = 0; k < cols; ++k) a[k & 15] = ore_fmaf(wr[k], x[k], a[k & 15]);
        y[r] = sum16(a);
    }
}

static void gemv_q80_generic(const uint8_t * w, int rows, int cols, const int8_t * xq, const float * xd, float * y) {
    const int nb = cols / ORE_Q80_BLOCK;
    for (int r = 0; r < rows; ++r) {
        const uint8_t * wr  = w + (size_t) r * (size_t) nb * ORE_Q80_BYTES;
        float           acc = 0.0f;
        for (int b = 0; b < nb; ++b) {
            const uint8_t * blk  = wr + (size_t) b * ORE_Q80_BYTES;
            const float     d    = ore_f16_to_f32(ore_rd16(blk)) * xd[b];
            const int8_t *  qs   = (const int8_t *) (blk + 2);
            const int8_t *  xb   = xq + (size_t) b * 32;
            int32_t         isum = 0;
            for (int k = 0; k < 32; ++k) isum += (int32_t) qs[k] * (int32_t) xb[k];
            acc = ore_fmaf(d, (float) isum, acc);
        }
        y[r] = acc;
    }
}

static void gemv_q80_nvec_generic(const uint8_t * w, int rows, int cols, int n_vec, const int8_t * const * xq,
                                  const float * const * xd, float * const * y) {
    if (n_vec <= 0 || rows <= 0) return;
    if (n_vec == 1) {
        gemv_q80_generic(w, rows, cols, xq[0], xd[0], y[0]);
        return;
    }
    const int    nb      = cols / ORE_Q80_BLOCK;
    const size_t rstride = (size_t) nb * ORE_Q80_BYTES;
    for (int v0 = 0; v0 < n_vec; v0 += 4) {
        const int nv = ORE_MIN(4, n_vec - v0);
        for (int r = 0; r < rows; ++r) {
            const uint8_t * wr     = w + (size_t) r * rstride;
            float           acc[4] = { 0.0f, 0.0f, 0.0f, 0.0f };
            for (int b = 0; b < nb; ++b) {
                const uint8_t * blk = wr + (size_t) b * ORE_Q80_BYTES;
                const float     dw  = ore_f16_to_f32(ore_rd16(blk));
                const int8_t *  qs  = (const int8_t *) (blk + 2);
                for (int vi = 0; vi < nv; ++vi) {
                    const float    d    = dw * xd[v0 + vi][b];
                    const int8_t * xb   = xq[v0 + vi] + (size_t) b * 32;
                    int32_t        isum = 0;
                    for (int k = 0; k < 32; ++k) isum += (int32_t) qs[k] * (int32_t) xb[k];
                    acc[vi] = ore_fmaf(d, (float) isum, acc[vi]);
                }
            }
            for (int vi = 0; vi < nv; ++vi) y[v0 + vi][r] = acc[vi];
        }
    }
}

// ---- Q3_K rows as Q8_0 ones ------------------------------------------------------

#define Q3K_HALF(s) (int8_t) (4 * (s)), (int8_t) (3 * (s)), (int8_t) (2 * (s)), (int8_t) (s), 0, (int8_t) - (s), \
                    (int8_t) (-2 * (s)), (int8_t) (-3 * (s))
#define Q3K_1(s) { Q3K_HALF(s), Q3K_HALF(s) }
#define Q3K_4(s) Q3K_1(s), Q3K_1((s) + 1), Q3K_1((s) + 2), Q3K_1((s) + 3)
#define Q3K_16(s) Q3K_4(s), Q3K_4((s) + 4), Q3K_4((s) + 8), Q3K_4((s) + 12)

const int8_t ore_q3k_values[64][16] = { Q3K_16(-32), Q3K_16(-16), Q3K_16(0), Q3K_16(16) };

static void q3k_to_q80_generic(const uint8_t * w, size_t blocks, uint8_t * out) {
    for (; blocks > 0; --blocks, w += ORE_Q3K_BYTES) {
        const uint16_t d = ore_q3k_scale(w);
        uint8_t        sc[16];
        ore_q3k_scales(w, sc);
        for (int i = 0; i < 8; ++i, out += ORE_Q80_BYTES) {
            const uint8_t * low = w + 32 + (i >> 2) * 32;
            memcpy(out, &d, 2);
            for (int k = 0; k < 32; ++k) {
                const int bits = ((low[k] >> (2 * (i & 3))) & 3) | (((w[k] >> i) & 1) << 2);
                out[2 + k]     = (uint8_t) ore_q3k_values[sc[2 * i + (k >> 4)]][bits];
            }
        }
    }
}

void ore_quantize_vec_q8k(const float * x, int n, int8_t * xq, float * xd, int32_t * xgs) {
    const int nb = n / 256;
    for (int b = 0; b < nb; ++b) {
        const float * p    = x + (size_t) b * 256;
        int8_t *      dst  = xq + (size_t) b * 256;
        float         vmax = p[0], vmin = p[0];
        for (int j = 1; j < 256; ++j) {
            if (p[j] > vmax) vmax = p[j];
            if (p[j] < vmin) vmin = p[j];
        }
        const float mx = (-vmin > vmax) ? vmin : vmax;
        if (mx != 0.0f) {
            const float iscale = -127.f / mx;
            for (int g = 0; g < 8; ++g) {
                int32_t s = 0;
                for (int j = 0; j < 32; ++j) {
                    int v = nearest_even(iscale * p[g * 32 + j]);
                    if (v > 127) v = 127;
                    dst[g * 32 + j] = (int8_t) v;
                    s += v;
                }
                if (xgs) xgs[b * 8 + g] = s;
            }
            xd[b] = 1.0f / iscale;
        } else {
            memset(dst, 0, 256);
            xd[b] = 0.0f;
            if (xgs) memset(xgs + b * 8, 0, 8 * sizeof(int32_t));
        }
    }
}

void ore_gemm_q3k_generic(const uint8_t * w, int n_in, int r0, int r1, const ore_qact * x, float * y, size_t ystride) {
    const int    nb = n_in / 256;
    const size_t rb = (size_t) nb * ORE_Q3K_BYTES;
    for (int r = r0; r < r1; ++r) {
        const uint8_t * wr = w + (size_t) r * rb;
        for (int t = 0; t < x->rows; ++t) {
            const int tb = t / ORE_FB, f = t % ORE_FB;
            float     sum = 0.0f;
            for (int b = 0; b < nb; ++b) {
                const uint8_t * blk = wr + (size_t) b * ORE_Q3K_BYTES;
                const float     dw  = ore_f16_to_f32(ore_q3k_scale(blk));
                uint8_t         sc[16];
                ore_q3k_scales(blk, sc);
                int32_t S = 0;
                for (int i = 0; i < 8; ++i) {
                    const uint8_t * low = blk + 32 + (i >> 2) * 32;
                    for (int h = 0; h < 2; ++h) {
                        const int g = 2 * i + h;
                        int32_t   dot = 0;
                        for (int c = 0; c < 4; ++c) {
                            const int8_t * a = qcell(x, tb, b * 64 + i * 8 + h * 4 + c, f);
                            for (int j = 0; j < 4; ++j) {
                                const int k    = h * 16 + c * 4 + j;
                                const int bits = ((low[k] >> (2 * (i & 3))) & 3) | (((blk[k] >> i) & 1) << 2);
                                dot += (bits - 4) * (int32_t) a[j];
                            }
                        }
                        S += (32 - (int32_t) sc[g]) * dot;
                    }
                }
                const float dx = x->d[((size_t) tb * nb + b) * ORE_FB + f];
                sum            = ore_fmaf((float) S, dx * dw, sum);
            }
            y[(size_t) t * ystride + r] = sum;
        }
    }
}

void ore_gemv_q3k_generic(const uint8_t * w, int rows, int cols, const int8_t * xq, const float * xd, float * y) {
    const int    nb = cols / 256;
    const size_t rb = (size_t) nb * ORE_Q3K_BYTES;
    for (int r = 0; r < rows; ++r) {
        const uint8_t * wr  = w + (size_t) r * rb;
        float           acc = 0.0f;
        for (int b = 0; b < nb; ++b) {
            const uint8_t * blk = wr + (size_t) b * ORE_Q3K_BYTES;
            const float     dw  = ore_f16_to_f32(ore_q3k_scale(blk));
            uint8_t         sc[16];
            ore_q3k_scales(blk, sc);
            const int8_t * xb = xq + (size_t) b * 256;
            int32_t        S  = 0;
            for (int i = 0; i < 8; ++i) {
                const uint8_t * low = blk + 32 + (i >> 2) * 32;
                for (int h = 0; h < 2; ++h) {
                    int32_t dot = 0;
                    for (int k = h * 16; k < h * 16 + 16; ++k) {
                        const int bits = ((low[k] >> (2 * (i & 3))) & 3) | (((blk[k] >> i) & 1) << 2);
                        dot += (bits - 4) * (int32_t) xb[i * 32 + k];
                    }
                    S += (32 - (int32_t) sc[2 * i + h]) * dot;
                }
            }
            acc = ore_fmaf((float) S, xd[b] * dw, acc);
        }
        y[r] = acc;
    }
}

void ore_gemv_q4k_generic(const uint8_t * w, int rows, int cols, const int8_t * xq, const float * xd,
                          const int32_t * xgs, float * y) {
    const int    nb = cols / 256;
    const size_t rb = (size_t) nb * ORE_Q4K_BYTES;
    for (int r = 0; r < rows; ++r) {
        const uint8_t * wr = w + (size_t) r * rb;
        ore_q4k_hdr     h[ORE_Q4K_MAX_BLOCKS];
        ore_q4k_decode_row(wr, nb, h);
        float sum = 0.0f;
        for (int b = 0; b < nb; ++b) {
            const uint8_t * qs = wr + (size_t) b * ORE_Q4K_BYTES + 16;
            const int8_t *  xb = xq + (size_t) b * 256;
            int32_t         M = 0, S = 0;
            for (int g = 0; g < 8; ++g) {
                M += (int32_t) h[b].sm[8 + g] * xgs[b * 8 + g];
                const uint8_t * u     = qs + (g >> 1) * 32;
                const int       shift = (g & 1) * 4;
                int32_t         dot   = 0;
                for (int i = 0; i < 32; ++i) dot += (int32_t) ((u[i] >> shift) & 0x0f) * xb[g * 32 + i];
                S += (int32_t) h[b].sm[g] * dot;
            }
            const float dx = xd[b];
            sum            = ore_fmaf(-(dx * h[b].dmin), (float) M, sum);
            sum            = ore_fmaf(dx * h[b].d, (float) S, sum);
        }
        y[r] = sum;
    }
}

void ore_sigmoid_generic(float * x, size_t n) {
    for (size_t i = 0; i < n; ++i) x[i] = 1.0f / (1.0f + ore_expf(0.0f - x[i]));
}

void ore_rms_norm_generic(const float * x, float * y, int n, const float * g, double eps) {
    float a[16] = { 0 };
    int   i     = 0;
    for (; i + 16 <= n; i += 16) {
        for (int j = 0; j < 16; ++j) a[j] = ore_fmaf(x[i + j], x[i + j], a[j]);
    }
    for (; i < n; ++i) a[i & 15] = ore_fmaf(x[i], x[i], a[i & 15]);
    double sum = 0.0;
    for (int j = 0; j < 16; ++j) sum += a[j];
    const float f = (float) (1.0 / sqrt(sum / n + eps));
    if (g) {
        for (i = 0; i < n; ++i) y[i] = (x[i] * f) * g[i];
    } else {
        for (i = 0; i < n; ++i) y[i] = x[i] * f;
    }
}

void ore_dwconv_bias_rows_generic(const float * x, size_t xstride, const float * w, const float * bias, int T, int t0,
                                  int t1, int k, int n, float * out, size_t ostride) {
    const int half = (k - 1) / 2;
    for (int t = t0; t < t1; ++t) {
        const float * taps[64];
        for (int j = 0; j < k; ++j) {
            const int u = t + j - half;
            taps[j]     = (u >= 0 && u < T) ? x + (size_t) u * xstride : NULL;
        }
        dwconv_bias_generic(taps, w, k, n, bias, out + (size_t) t * ostride);
    }
}

void ore_dwconv_bn_silu_rows_generic(const float * x, size_t xstride, const float * w, const float * scale,
                                     const float * bias, int T, int t0, int t1, int k, int n, float * out,
                                     size_t ostride) {
    const int half = (k - 1) / 2;
    for (int t = t0; t < t1; ++t) {
        const float * taps[64];
        for (int j = 0; j < k; ++j) {
            const int u = t + j - half;
            taps[j]     = (u >= 0 && u < T) ? x + (size_t) u * xstride : NULL;
        }
        dwconv_bn_silu_generic(taps, w, k, n, scale, bias, out + (size_t) t * ostride);
    }
}

void ore_attend_f32_generic(const float * q, size_t qstride, const float * k_mat, size_t kstride, const float * v,
                            size_t vstride, float * o, size_t ostride, int T, int hd, float scale, float * scratch) {
    float * scores = scratch;
    for (int tq = 0; tq < T; ++tq) {
        const float * qt = q + (size_t) tq * qstride;
        for (int tk = 0; tk < T; ++tk) {
            const float * kt  = k_mat + (size_t) tk * kstride;
            float         sum = 0.0f;
            for (int c = 0; c < hd; ++c) sum = ore_fmaf(kt[c], qt[c], sum);
            scores[tk] = sum * scale;
        }
        softmax_generic(scores, T);
        float * ot = o + (size_t) tq * ostride;
        for (int c = 0; c < hd; ++c) {
            float sum = 0.0f;
            for (int tk = 0; tk < T; ++tk) sum = ore_fmaf(v[(size_t) tk * vstride + c], scores[tk], sum);
            ot[c] = sum;
        }
    }
}

void ore_gemv_q6k_generic(const uint8_t * w, int r0, int r1, int n_in, const int8_t * xq, const float * xd, float * y) {
    const size_t nb = (size_t) n_in / ORE_Q6K_BLOCK;
    for (int r = r0; r < r1; ++r) {
        const uint8_t * blk = w + (size_t) r * nb * ORE_Q6K_BYTES;
        float           acc = 0.0f;
        for (size_t kb = 0; kb < nb; ++kb, blk += ORE_Q6K_BYTES) {
            const float    d   = ore_f16_to_f32(ore_rd16(blk + 208));
            const int8_t * sc  = (const int8_t *) (blk + 192);
            const int8_t * xp  = xq + kb * ORE_Q6K_BLOCK;
            const float *  xdp = xd + kb * 8;
            for (int g = 0; g < 8; ++g) {
                const int       half_idx = g >> 2, k_idx = g & 3;
                const uint8_t * ql  = blk + half_idx * 64 + (k_idx & 1) * 32;
                const uint8_t * qh  = blk + 128 + half_idx * 32;
                const int       lsh = (k_idx >> 1) * 4, hsh = k_idx * 2;
                const int8_t *  xg  = xp + g * 32;
                int32_t         s0  = 0, s1 = 0;
                for (int j = 0; j < 16; ++j) {
                    const int q0 = (((ql[j] >> lsh) & 15) | (((qh[j] >> hsh) & 3) << 4)) - 32;
                    const int q1 = (((ql[j + 16] >> lsh) & 15) | (((qh[j + 16] >> hsh) & 3) << 4)) - 32;
                    s0 += q0 * (int32_t) xg[j];
                    s1 += q1 * (int32_t) xg[j + 16];
                }
                acc += d * xdp[g] * (float) ((int32_t) sc[2 * g] * s0 + (int32_t) sc[2 * g + 1] * s1);
            }
        }
        y[r] = acc;
    }
}

void ore_gemm_q6k_generic(const uint8_t * w, int n_in, int r0, int r1, const ore_qact * x, float * y, size_t ystride) {
    const size_t nb   = (size_t) n_in / ORE_Q6K_BLOCK;
    const size_t q_tb = (size_t) (n_in / 4) * ORE_FB * 4;
    const size_t d_tb = (size_t) x->nb * ORE_FB;
    for (int r = r0; r < r1; ++r) {
        const uint8_t * row_blk = w + (size_t) r * nb * ORE_Q6K_BYTES;
        for (int tb = 0; tb < x->ntb; ++tb) {
            const int       fmax = ORE_MIN(ORE_FB, x->rows - tb * ORE_FB);
            const int8_t *  qtb  = x->q + (size_t) tb * q_tb;
            const float *   dtb  = x->d + (size_t) tb * d_tb;
            float           acc[ORE_FB] = { 0 };
            const uint8_t * blk         = row_blk;
            for (size_t kb = 0; kb < nb; ++kb, blk += ORE_Q6K_BYTES) {
                const float    d  = ore_f16_to_f32(ore_rd16(blk + 208));
                const int8_t * sc = (const int8_t *) (blk + 192);
                for (int g = 0; g < 8; ++g) {
                    const int       half_idx = g >> 2, k_idx = g & 3;
                    const uint8_t * ql  = blk + half_idx * 64 + (k_idx & 1) * 32;
                    const uint8_t * qh  = blk + 128 + half_idx * 32;
                    const int       lsh = (k_idx >> 1) * 4, hsh = k_idx * 2;
                    int8_t          qw[32];
                    for (int j = 0; j < 32; ++j) {
                        qw[j] = (int8_t) ((((ql[j] >> lsh) & 15) | (((qh[j] >> hsh) & 3) << 4)) - 32);
                    }
                    const size_t   b80 = kb * 8 + (size_t) g;
                    const float *  df  = dtb + b80 * ORE_FB;
                    const int8_t * qg  = qtb + b80 * 8 * ORE_FB * 4;
                    const int32_t  s0w = sc[2 * g], s1w = sc[2 * g + 1];
                    for (int f = 0; f < fmax; ++f) {
                        int32_t a0 = 0, a1 = 0;
                        for (int c4 = 0; c4 < 4; ++c4) {
                            const int8_t * xf = qg + (size_t) c4 * ORE_FB * 4 + f * 4;
                            const int8_t * wf = qw + c4 * 4;
                            a0 += (int32_t) wf[0] * xf[0] + (int32_t) wf[1] * xf[1] +
                                  (int32_t) wf[2] * xf[2] + (int32_t) wf[3] * xf[3];
                        }
                        for (int c4 = 4; c4 < 8; ++c4) {
                            const int8_t * xf = qg + (size_t) c4 * ORE_FB * 4 + f * 4;
                            const int8_t * wf = qw + c4 * 4;
                            a1 += (int32_t) wf[0] * xf[0] + (int32_t) wf[1] * xf[1] +
                                  (int32_t) wf[2] * xf[2] + (int32_t) wf[3] * xf[3];
                        }
                        acc[f] += d * df[f] * (float) (s0w * a0 + s1w * a1);
                    }
                }
            }
            for (int f = 0; f < fmax; ++f) y[(size_t) (tb * ORE_FB + f) * ystride + r] = acc[f];
        }
    }
}

void ore_sgemm_nn_generic(int m, int n, int k, const float * a, int la, const float * b, float * c, int lc, int fresh) {
    if (m <= 0 || n <= 0) return;
    if (k <= 0) {
        if (fresh) {
            for (int i = 0; i < m; ++i) memset(c + (size_t) i * (size_t) lc, 0, (size_t) n * sizeof(float));
        }
        return;
    }
    for (int i = 0; i < m; ++i) {
        float * ORE_RESTRICT y = c + (size_t) i * (size_t) lc;
        if (fresh) memset(y, 0, (size_t) n * sizeof(float));
        int j = 0;
        for (; j + 4 <= k; j += 4) {
            const float   p = a[(size_t) i * (size_t) la + (size_t) j];
            const float   q = a[(size_t) i * (size_t) la + (size_t) j + 1];
            const float   r = a[(size_t) i * (size_t) la + (size_t) j + 2];
            const float   s = a[(size_t) i * (size_t) la + (size_t) j + 3];
            const float * u = b + (size_t) j * (size_t) n;
            const float * v = u + (size_t) n;
            const float * w = v + (size_t) n;
            const float * x = w + (size_t) n;
            for (int l = 0; l < n; ++l) y[l] += p * u[l] + q * v[l] + r * w[l] + s * x[l];
        }
        for (; j < k; ++j) {
            const float   p = a[(size_t) i * (size_t) la + (size_t) j];
            const float * u = b + (size_t) j * (size_t) n;
            for (int l = 0; l < n; ++l) y[l] += p * u[l];
        }
    }
}

void ore_q8_pack_b_generic(const float * b, int k, int n, int8_t * bq, float * bscale, int32_t * bsum) {
    const int k4 = k / 4;
    for (int j = 0; j < n; ++j) {
        float mx = 0.0f;
        for (int i = 0; i < k; ++i) {
            const float a = fabsf(b[(size_t) i * (size_t) n + (size_t) j]);
            if (a > mx) mx = a;
        }
        const float sc   = mx / 127.0f;
        const float isc  = sc > 0.0f ? 1.0f / sc : 0.0f;
        bscale[j]        = sc;
        int32_t col_sum  = 0;
        const int p      = j / 16;
        const int lane   = j & 15;
        int8_t *  panel  = bq + (size_t) p * (size_t) k4 * 64u + (size_t) lane * 4u;
        for (int c4 = 0; c4 < k4; ++c4) {
            for (int t = 0; t < 4; ++t) {
                int v = nearest_even(b[(size_t) (c4 * 4 + t) * (size_t) n + (size_t) j] * isc);
                if (v > 127) v = 127;
                else if (v < -127) v = -127;
                panel[(size_t) c4 * 64u + (size_t) t] = (int8_t) v;
                col_sum += v;
            }
        }
        bsum[j] = col_sum;
    }
}

void ore_q8_gemm_generic(int m, int n, int k, const float * a, int la, const int8_t * bq, const float * bscale,
                         const int32_t * bsum, float * c, int lc, int fresh, uint8_t * aq_buf, float * ascale_buf) {
    const int k4 = k / 4;
    for (int i = 0; i < m; ++i) {
        const float * row = a + (size_t) i * (size_t) la;
        float         mx  = 0.0f;
        for (int l = 0; l < k; ++l) {
            const float av = fabsf(row[l]);
            if (av > mx) mx = av;
        }
        const float sc  = mx / 63.0f;
        const float isc = sc > 0.0f ? 1.0f / sc : 0.0f;
        ascale_buf[i]   = sc;
        uint8_t * aq    = aq_buf + (size_t) i * (size_t) k;
        for (int l = 0; l < k; ++l) {
            int v = nearest_even(row[l] * isc);
            if (v > 63) v = 63;
            else if (v < -63) v = -63;
            aq[l] = (uint8_t) (v + 64);
        }
    }
    for (int i = 0; i < m; ++i) {
        const uint8_t * aq = aq_buf + (size_t) i * (size_t) k;
        const float     as = ascale_buf[i];
        float *         y  = c + (size_t) i * (size_t) lc;
        for (int j = 0; j < n; ++j) {
            const int      p     = j / 16;
            const int      lane  = j & 15;
            const int8_t * panel = bq + (size_t) p * (size_t) k4 * 64u + (size_t) lane * 4u;
            int32_t        dot   = 0;
            for (int c4 = 0; c4 < k4; ++c4) {
                const int8_t * bp = panel + (size_t) c4 * 64u;
                const uint8_t * ap = aq + (size_t) c4 * 4u;
                dot += (int32_t) ap[0] * bp[0] + (int32_t) ap[1] * bp[1] +
                       (int32_t) ap[2] * bp[2] + (int32_t) ap[3] * bp[3];
            }
            const float val = (float) (dot - 64 * bsum[j]) * (as * bscale[j]);
            y[j]            = fresh ? val : (y[j] + val);
        }
    }
}

void ore_lstm_gates_generic(float * h, float * c, const float * g, const float * bias, int n) {
    for (int i = 0; i < n; ++i) {
        const float in_g   = 1.0f / (1.0f + ore_expf(-(g[i] + bias[i])));
        const float keep_g = 1.0f / (1.0f + ore_expf(-(g[n + i] + bias[n + i])));
        float       x      = g[2 * n + i] + bias[2 * n + i];
        if (x < -9.0f) x = -9.0f;
        else if (x > 9.0f) x = 9.0f;
        const float e1     = ore_expf(2.0f * x);
        const float cell_g = (e1 - 1.0f) / (e1 + 1.0f);
        const float out_g  = 1.0f / (1.0f + ore_expf(-(g[3 * n + i] + bias[3 * n + i])));
        const float cn     = keep_g * c[i] + in_g * cell_g;
        c[i]               = cn;
        float cx           = cn;
        if (cx < -9.0f) cx = -9.0f;
        else if (cx > 9.0f) cx = 9.0f;
        const float e2 = ore_expf(2.0f * cx);
        h[i]           = out_g * ((e2 - 1.0f) / (e2 + 1.0f));
    }
}

void ore_tanh_bias_generic(float * x, const float * b, int rows, int width) {
    for (int r = 0; r < rows; ++r) {
        float * p = x + (size_t) r * (size_t) width;
        for (int i = 0; i < width; ++i) {
            float v = p[i] + b[i];
            if (v < -9.0f) v = -9.0f;
            else if (v > 9.0f) v = 9.0f;
            const float e = ore_expf(2.0f * v);
            p[i]          = (e - 1.0f) / (e + 1.0f);
        }
    }
}

void ore_silu_mul_generic(float * a, const float * b, size_t n) {
    for (size_t i = 0; i < n; ++i) {
        a[i] = (a[i] / (1.0f + ore_expf(0.0f - a[i]))) * b[i];
    }
}

void ore_add_scaled_generic(float * x, const float * y, float scale, size_t n) {
    for (size_t i = 0; i < n; ++i) x[i] += scale * y[i];
}

void ore_rope_neox_generic(float * q, const float * cs, int head) {
    const int     h = head / 2;
    const float * s = cs + h;
    for (int i = 0; i < h; ++i) {
        const float a = q[i], b = q[h + i];
        q[i]     = a * cs[i] - b * s[i];
        q[h + i] = b * cs[i] + a * s[i];
    }
}

int ore_argmax_f32_generic(const float * v, int n) {
    int best = 0;
    for (int i = 1; i < n; ++i) {
        if (v[i] > v[best]) best = i;
    }
    return best;
}

void ore_conv_epilogue_generic(const float * y_tmp, const float * bias, const float * skip, float * dst, int rows,
                               int outputs, int relu) {
    for (int r = 0; r < rows; ++r) {
        const float * tr = y_tmp + (size_t) r * (size_t) outputs;
        float *       yr = dst + (size_t) r * (size_t) outputs;
        const float * sr = skip ? (skip + (size_t) r * (size_t) outputs) : NULL;
        if (sr) {
            if (relu) {
                for (int o = 0; o < outputs; ++o) {
                    const float val = tr[o] + bias[o] + sr[o];
                    yr[o]           = val > 0.0f ? val : 0.0f;
                }
            } else {
                for (int o = 0; o < outputs; ++o) yr[o] = tr[o] + bias[o] + sr[o];
            }
        } else {
            if (relu) {
                for (int o = 0; o < outputs; ++o) {
                    const float val = tr[o] + bias[o];
                    yr[o]           = val > 0.0f ? val : 0.0f;
                }
            } else {
                for (int o = 0; o < outputs; ++o) yr[o] = tr[o] + bias[o];
            }
        }
    }
}

void ore_fddt_proj4_generic(const void * w, int is_f16, const float f[4], const float * bias, float * out, int n,
                            int do_tanh) {
    const float f0 = f[0], f1 = f[1], f2 = f[2], f3 = f[3];
    for (int i = 0; i < n; ++i) {
        float w0, w1, w2, w3;
        if (is_f16) {
            const uint16_t * wr = (const uint16_t *) w + (size_t) i * 4u;
            w0                  = ore_f16_to_f32(wr[0]);
            w1                  = ore_f16_to_f32(wr[1]);
            w2                  = ore_f16_to_f32(wr[2]);
            w3                  = ore_f16_to_f32(wr[3]);
        } else {
            const float * wr = (const float *) w + (size_t) i * 4u;
            w0               = wr[0];
            w1               = wr[1];
            w2               = wr[2];
            w3               = wr[3];
        }
        float v = (w0 * f0 + w1 * f1) + (w2 * f2 + w3 * f3);
        if (bias) v += bias[i];
        if (do_tanh) {
            const float ax = fabsf(v);
            const float e  = ore_expf(-2.0f * ax);
            const float t  = (1.0f - e) / (1.0f + e);
            v              = v < 0.0f ? -t : t;
        }
        out[i] = v;
    }
}

void ore_lora_down_generic(const uint16_t * a, int rank, int n_in, float scale, const float * x, size_t xstride,
                           int t0, int t1, float * z) {
    for (int t = t0; t < t1; ++t) {
        const float * xt = x + (size_t) t * xstride;
        float *       zt = z + (size_t) t * (size_t) rank;
        for (int j = 0; j < rank; ++j) {
            const uint16_t * ar = a + (size_t) j * (size_t) n_in;
            float            s0 = 0.0f, s1 = 0.0f, s2 = 0.0f, s3 = 0.0f;
            int              k  = 0;
            for (; k + 4 <= n_in; k += 4) {
                s0 = ore_fmaf(ore_f16_to_f32(ar[k + 0]), xt[k + 0], s0);
                s1 = ore_fmaf(ore_f16_to_f32(ar[k + 1]), xt[k + 1], s1);
                s2 = ore_fmaf(ore_f16_to_f32(ar[k + 2]), xt[k + 2], s2);
                s3 = ore_fmaf(ore_f16_to_f32(ar[k + 3]), xt[k + 3], s3);
            }
            float sum = (s0 + s1) + (s2 + s3);
            for (; k < n_in; ++k) sum = ore_fmaf(ore_f16_to_f32(ar[k]), xt[k], sum);
            zt[j] = sum * scale;
        }
    }
}

void ore_lora_up_add_generic(const uint16_t * b, int r0, int r1, int rank, const float * z, int rows,
                             float * y, size_t ystride) {
    for (int j0 = 0; j0 < rank; j0 += 64) {
        const int jn = ORE_MIN(64, rank - j0);
        for (int r = r0; r < r1; ++r) {
            const uint16_t * brh = b + (size_t) r * (size_t) rank + (size_t) j0;
            float            br[64];
            for (int j = 0; j < jn; ++j) br[j] = ore_f16_to_f32(brh[j]);
            for (int t = 0; t < rows; ++t) {
                const float * zt  = z + (size_t) t * (size_t) rank + (size_t) j0;
                float         acc = y[(size_t) t * ystride + (size_t) r];
                for (int j = 0; j < jn; ++j) acc = ore_fmaf(br[j], zt[j], acc);
                y[(size_t) t * ystride + (size_t) r] = acc;
            }
        }
    }
}

const ore_kernels ore_kernels_generic = {
    "generic",          quantize_q8k_generic, quantize_q80_generic, gemm_q4k_generic, gemm_q80_generic,
    gemm_f32_generic,   layer_norm_generic,   silu_generic,         glu_generic,      softmax_generic,
    log_sum_exp_generic,
    dwconv_bn_silu_generic, dwconv_bias_generic, gemv_f32_generic, gemv_q80_generic, gemv_q80_nvec_generic,
    q3k_to_q80_generic, ore_gemm_q3k_generic, ore_gemv_q3k_generic, ore_gemv_q4k_generic, ore_sigmoid_generic,
    ore_rms_norm_generic, ore_dwconv_bias_rows_generic, ore_dwconv_bn_silu_rows_generic, ore_attend_f32_generic,
    ore_pack16,
    ORE_GENERIC_EXTRAS,
    ore_lora_down_generic, ore_lora_up_add_generic,
};
