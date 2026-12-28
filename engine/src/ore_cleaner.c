// ore_cleaner.c - target-speaker voice cleaner (WeSep BSRNN + ECAPA-TDNN).
//
// Plain C11, compiled for baseline x86-64/ARM64 outside ore_kernels_*.c.
// Uses Apple Silicon Metal GPU (ore_cleaner_metal.m) on macOS arm64, Accelerate
// cblas_sgemm on macOS CPU fallback, and portable C loops elsewhere.
#include "ore_cleaner_internal.h"

#include <limits.h>
#include <math.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#if defined(__ARM_NEON) && defined(__aarch64__)
#include <arm_neon.h>
#define ORE_CLEANER_NEON 1
#else
#define ORE_CLEANER_NEON 0
#endif

#if defined(_WIN32)
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>
#else
#include <fcntl.h>
#include <pthread.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>
#endif

#if defined(__APPLE__) && !ORE_IOS
#include <Availability.h>
#if defined(__MAC_OS_X_VERSION_MIN_REQUIRED) && __MAC_OS_X_VERSION_MIN_REQUIRED >= 130300
#define ACCELERATE_NEW_LAPACK
#endif
#include <Accelerate/Accelerate.h>
#define ORE_CLEANER_USE_ACCELERATE 1
#else
#define ORE_CLEANER_USE_ACCELERATE 0
#endif

// Test suites may override these macros before including ore_cleaner.c to
// verify allocation failure recovery and leak-free cleanup.
#ifndef ORE_CLEANER_MALLOC
#define ORE_CLEANER_MALLOC(sz) malloc(sz)
#endif
#ifndef ORE_CLEANER_CALLOC
#define ORE_CLEANER_CALLOC(n, sz) calloc(n, sz)
#endif
#ifndef ORE_CLEANER_REALLOC
#define ORE_CLEANER_REALLOC(p, sz) realloc(p, sz)
#endif
#ifndef ORE_CLEANER_FREE
#define ORE_CLEANER_FREE(p) free(p)
#endif

static const float  CL_EPS = 1.1920929e-07f;
static const double CL_PI  = 3.14159265358979323846;

static const ore_cleaner_shape CL_REAL_SHAPE = {
    32,   /* bands */
    128,  /* width_dim */
    256,  /* hidden */
    6,    /* layers */
    512,  /* mask */
    192,  /* owner_dim */
    512,  /* wide */
    128,  /* squeeze */
};

// ---- arithmetic helpers ----------------------------------------------------

#if ORE_DESKTOP_X86
enum {
    CL_ROW_TILE     = 64,
    CL_ACROSS_CHUNK = 32,
};

static inline size_t cl_align64(size_t n) {
    return (n + 63u) & ~(size_t) 63u;
}

static inline int cl_can_q8(int k, int n) {
    return k >= 64 && (k % 32) == 0 && (n % 16) == 0;
}

// c[m, n] += a[m, k] * b[k, n], or = when fresh.
static void cl_multiply_k(
    const ore_kernels * krn,
    int                 m,
    int                 n,
    int                 k,
    const float *       a,
    int                 la,
    const float *       b,
    float *             c,
    int                 lc,
    int                 fresh) {
    if (m <= 0 || n <= 0) return;
    if (k <= 0) {
        if (fresh) {
            for (int i = 0; i < m; ++i) {
                memset(c + (size_t) i * (size_t) lc, 0, (size_t) n * sizeof(float));
            }
        }
        return;
    }
#if ORE_CLEANER_USE_ACCELERATE
    (void) krn;
    cblas_sgemm(
        CblasRowMajor, CblasNoTrans, CblasNoTrans,
        m, n, k,
        1.0f, a, la, b, n,
        fresh ? 0.0f : 1.0f, c, lc);
#else
    krn->sgemm_nn(m, n, k, a, la, b, c, lc, fresh);
#endif
}

static inline void cl_gemm_maybe_q8(
    const ore_kernels * krn,
    int                 m,
    int                 n,
    int                 k,
    const float *       a,
    int                 la,
    const float *       b_f32,
    const cl_q8_mat *   b_q8,
    float *             c,
    int                 lc,
    int                 fresh,
    uint8_t *           aq_buf,
    float *             ascale_buf) {
    if (b_q8 && b_q8->q && aq_buf && ascale_buf) {
        krn->q8_gemm(m, n, k, a, la, b_q8->q, b_q8->scale, b_q8->sum, c, lc, fresh, aq_buf, ascale_buf);
    } else {
        cl_multiply_k(krn, m, n, k, a, la, b_f32, c, lc, fresh);
    }
}
#else  // ORE_DESKTOP_X86
// c[m, n] += a[m, k] * b[k, n], or = when fresh.
static void cl_multiply(
    int           m,
    int           n,
    int           k,
    const float * a,
    int           la,
    const float * b,
    float *       c,
    int           lc,
    int           fresh) {
    if (m <= 0 || n <= 0) return;
    if (k <= 0) {
        if (fresh) {
            for (int i = 0; i < m; ++i) {
                memset(c + (size_t) i * (size_t) lc, 0, (size_t) n * sizeof(float));
            }
        }
        return;
    }
#if ORE_CLEANER_USE_ACCELERATE
    cblas_sgemm(
        CblasRowMajor, CblasNoTrans, CblasNoTrans,
        m, n, k,
        1.0f, a, la, b, n,
        fresh ? 0.0f : 1.0f, c, lc);
#else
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
            for (int l = 0; l < n; ++l) {
                y[l] += p * u[l] + q * v[l] + r * w[l] + s * x[l];
            }
        }
        for (; j < k; ++j) {
            const float   p = a[(size_t) i * (size_t) la + (size_t) j];
            const float * u = b + (size_t) j * (size_t) n;
            for (int l = 0; l < n; ++l) y[l] += p * u[l];
        }
    }
#endif
}
#endif  // ORE_DESKTOP_X86

// 2^(x / ln 2), relative error under 2e-7 on [-87, 87], NaN-safe and UBSan-clean.
static inline float cl_quick_exp(float x) {
    if (!(x >= -87.0f)) x = -87.0f;
    else if (x > 87.0f) x = 87.0f;
    const float z = x * 1.44269504f;
    const float k = floorf(z + 0.5f);
    const float r = (x - k * 0.693359375f) + k * 2.12194440e-4f;
    const float p = 1.0f + r * (1.0f + r * (0.5f + r * (1.6666667e-1f + r * (4.1666663e-2f + r * (8.3333310e-3f + r * 1.3888990e-3f)))));
    const uint32_t bits = (uint32_t) ((int32_t) k + 127) << 23;
    float scale;
    memcpy(&scale, &bits, sizeof(scale));
    return p * scale;
}

static inline float cl_quick_tanh(float x) {
    if (!(x >= -9.0f)) x = -9.0f;
    else if (x > 9.0f) x = 9.0f;
    const float e = cl_quick_exp(2.0f * x);
    return (e - 1.0f) / (e + 1.0f);
}

static inline float cl_quick_sigmoid(float x) {
    return 1.0f / (1.0f + cl_quick_exp(-x));
}

#if ORE_CLEANER_NEON
static inline float32x4_t cl_quick_exp4(float32x4_t x) {
    const float32x4_t lo = vdupq_n_f32(-87.0f), hi = vdupq_n_f32(87.0f);
    x = vbslq_f32(vcgeq_f32(x, lo), x, lo);
    x = vminq_f32(x, hi);
    const float32x4_t z = vmulq_f32(x, vdupq_n_f32(1.44269504f));
    const float32x4_t k = vrndmq_f32(vaddq_f32(z, vdupq_n_f32(0.5f)));
    const float32x4_t r = vaddq_f32(vsubq_f32(x, vmulq_f32(k, vdupq_n_f32(0.693359375f))),
                                    vmulq_f32(k, vdupq_n_f32(2.12194440e-4f)));
    float32x4_t p = vdupq_n_f32(1.3888990e-3f);
    p = vaddq_f32(vdupq_n_f32(8.3333310e-3f), vmulq_f32(r, p));
    p = vaddq_f32(vdupq_n_f32(4.1666663e-2f), vmulq_f32(r, p));
    p = vaddq_f32(vdupq_n_f32(1.6666667e-1f), vmulq_f32(r, p));
    p = vaddq_f32(vdupq_n_f32(0.5f),          vmulq_f32(r, p));
    p = vaddq_f32(vdupq_n_f32(1.0f),          vmulq_f32(r, p));
    p = vaddq_f32(vdupq_n_f32(1.0f),          vmulq_f32(r, p));
    const uint32x4_t bits = vshlq_n_u32(vreinterpretq_u32_s32(vaddq_s32(vcvtq_s32_f32(k), vdupq_n_s32(127))), 23);
    return vmulq_f32(p, vreinterpretq_f32_u32(bits));
}

static inline float32x4_t cl_rcp4(float32x4_t a) {
    float32x4_t r = vrecpeq_f32(a);
    r = vmulq_f32(r, vrecpsq_f32(a, r));
    r = vmulq_f32(r, vrecpsq_f32(a, r));
    return r;
}

static inline float32x4_t cl_quick_sigmoid4(float32x4_t x) {
    return cl_rcp4(vaddq_f32(vdupq_n_f32(1.0f), cl_quick_exp4(vnegq_f32(x))));
}

static inline float32x4_t cl_quick_tanh4(float32x4_t x) {
    const float32x4_t lo = vdupq_n_f32(-9.0f), hi = vdupq_n_f32(9.0f), one = vdupq_n_f32(1.0f);
    x = vbslq_f32(vcgeq_f32(x, lo), x, lo);
    x = vminq_f32(x, hi);
    const float32x4_t e = cl_quick_exp4(vaddq_f32(x, x));
    return vmulq_f32(vsubq_f32(e, one), cl_rcp4(vaddq_f32(e, one)));
}
#endif

static void cl_fft(
    float *       re,
    float *       im,
    const float * tw_c,
    const float * tw_s,
    int           inverse) {
    for (int i = 1, j = 0; i < CL_WIN; ++i) {
        int b = CL_WIN >> 1;
        for (; j & b; b >>= 1) j ^= b;
        j ^= b;
        if (i < j) {
            float t = re[i]; re[i] = re[j]; re[j] = t;
            t = im[i]; im[i] = im[j]; im[j] = t;
        }
    }
    for (int l = 2; l <= CL_WIN; l <<= 1) {
        const int stride = CL_WIN / l;
        for (int k = 0; k < l / 2; ++k) {
            const float c = tw_c[k * stride];
            const float s = inverse ? tw_s[k * stride] : -tw_s[k * stride];
            for (int i = k; i < CL_WIN; i += l) {
                const int   j = i + l / 2;
                const float x = re[j] * c - im[j] * s;
                const float y = re[j] * s + im[j] * c;
                re[j] = re[i] - x;
                im[j] = im[i] - y;
                re[i] += x;
                im[i] += y;
            }
        }
    }
}

// ---- normalization & RNN ---------------------------------------------------

static void cl_scale_of(
    cl_running * seen,
    double       sum,
    double       squares,
    double       count,
    double       kept_sum,
    double       kept_squares,
    double       kept_count,
    float *      mean,
    float *      inv_std) {
    const double n = seen->count + count;
    if (!(n > 0.0)) {
        *mean    = 0.0f;
        *inv_std = 1.0f / sqrtf(CL_EPS);
        return;
    }
    const double m = (seen->sum + sum) / n;
    const double v = (seen->squares + squares) / n - m * m;
    *mean          = (float) m;
    *inv_std       = 1.0f / sqrtf((float) (v > 0.0 ? v : 0.0) + CL_EPS);
    seen->count   += kept_count;
    seen->sum     += kept_sum;
    seen->squares += kept_squares;
}

#if ORE_DESKTOP_X86
typedef struct {
    const float *          x;
    float *                n_buf;
    const cl_rnn_weights * w;
    int                    width_dim;
    int                    steps;
    int                    batch;
    int                    keep;
    cl_running *           seen;
} cl_rnn_norm_ctx;

static void cl_rnn_norm_job(void * arg, int b0, int b1, int thr) {
    (void) thr;
    cl_rnn_norm_ctx * ctx       = (cl_rnn_norm_ctx *) arg;
    const int         width_dim = ctx->width_dim;
    const int         steps     = ctx->steps;
    const int         batch     = ctx->batch;
    const int         keep      = ctx->keep;
    for (int b = b0; b < b1; ++b) {
        double     m = 0.0, v = 0.0, km = 0.0, kv = 0.0;
        cl_running none = { 0.0, 0.0, 0.0 };
        float      mean = 0.0f, k = 1.0f;
        for (int s = 0; s < steps; ++s) {
            if (s == keep) {
                km = m;
                kv = v;
            }
            const float * p = ctx->x + ((size_t) s * (size_t) batch + (size_t) b) * (size_t) width_dim;
            float         a = 0.0f, q = 0.0f;
            for (int i = 0; i < width_dim; ++i) {
                a += p[i];
                q += p[i] * p[i];
            }
            m += (double) a;
            v += (double) q;
        }
        if (keep >= steps) {
            km = m;
            kv = v;
        }
        cl_scale_of(
            ctx->seen ? ctx->seen + b : &none,
            m, v, (double) steps * (double) width_dim,
            km, kv, (double) keep * (double) width_dim,
            &mean, &k);
        const float * ORE_RESTRICT sc = ctx->w->scale;
        const float * ORE_RESTRICT sh = ctx->w->shift;
        for (int s = 0; s < steps; ++s) {
            const float * ORE_RESTRICT p = ctx->x + ((size_t) s * (size_t) batch + (size_t) b) * (size_t) width_dim;
            float * ORE_RESTRICT       q = ctx->n_buf + ((size_t) s * (size_t) batch + (size_t) b) * (size_t) width_dim;
            for (int i = 0; i < width_dim; ++i) {
                q[i] = (p[i] - mean) * k * sc[i] + sh[i];
            }
        }
    }
}

typedef struct {
    const ore_kernels *    krn;
    const float *          x;
    float *                y;
    const cl_rnn_weights * w;
    int                    width_dim;
    int                    hidden;
    int                    steps;
    int                    batch;
    int                    parts;
    int                    keep;
    int                    b_max;
    int                    tile_rows;
    int                    max_k;
    float *                state_h;
    float *                state_c;
    uint8_t *              thr_mem;
    size_t                 thr_stride;
} cl_rnn_half_ctx;

static void cl_rnn_half_job(void * arg, int j0, int j1, int thr) {
    cl_rnn_half_ctx * ctx  = (cl_rnn_half_ctx *) arg;
    const int         W    = ctx->width_dim;
    const int         Hdim = ctx->hidden;
    const int         G    = 4 * Hdim;
    const int         steps = ctx->steps;
    const int         batch = ctx->batch;

    uint8_t * base   = ctx->thr_mem + (size_t) thr * ctx->thr_stride;
    size_t    off    = 0;
    float *   h      = (float *) (base + off); off += cl_align64((size_t) ctx->b_max * (size_t) Hdim * sizeof(float));
    float *   c      = (float *) (base + off); off += cl_align64((size_t) ctx->b_max * (size_t) Hdim * sizeof(float));
    float *   x_tile = (float *) (base + off); off += cl_align64((size_t) ctx->tile_rows * (size_t) W * sizeof(float));
    float *   g_tile = (float *) (base + off); off += cl_align64((size_t) ctx->tile_rows * (size_t) G * sizeof(float));
    float *   ascale = (float *) (base + off); off += cl_align64((size_t) ctx->tile_rows * sizeof(float));
    uint8_t * aq     = base + off;

    for (int idx = j0; idx < j1; ++idx) {
        const int back = idx / ctx->parts;
        const int p    = idx % ctx->parts;
        const int from = (batch * p) / ctx->parts;
        const int to   = (batch * (p + 1)) / ctx->parts;
        const int B    = to - from;
        if (B <= 0) continue;

        const size_t state_elems = (size_t) B * (size_t) Hdim;
        const size_t bytes       = state_elems * sizeof(float);
        const int    has_s       = (!back && ctx->state_h && ctx->state_c);
        if (has_s) {
            memcpy(h, ctx->state_h + (size_t) from * (size_t) Hdim, bytes);
            memcpy(c, ctx->state_c + (size_t) from * (size_t) Hdim, bytes);
        } else {
            memset(h, 0, bytes);
            memset(c, 0, bytes);
        }

        int tile = ctx->tile_rows / B;
        if (tile < 1) tile = 1;
        if (tile > steps) tile = steps;
        const int contig = (from == 0 && B == batch && !back);
        const float * bias = ctx->w->bias[back];

        for (int s0 = 0; s0 < steps; s0 += tile) {
            const int     ns = ORE_MIN(tile, steps - s0);
            const float * xp;
            if (contig) {
                xp = ctx->x + (size_t) s0 * (size_t) batch * (size_t) W;
            } else {
                for (int u = 0; u < ns; ++u) {
                    const int t = back ? (steps - 1 - (s0 + u)) : (s0 + u);
                    memcpy(x_tile + (size_t) u * (size_t) B * (size_t) W,
                           ctx->x + ((size_t) t * (size_t) batch + (size_t) from) * (size_t) W,
                           (size_t) B * (size_t) W * sizeof(float));
                }
                xp = x_tile;
            }
            cl_gemm_maybe_q8(ctx->krn, ns * B, G, W, xp, W,
                             ctx->w->in[back], &ctx->w->in_q8[back],
                             g_tile, G, 1, aq, ascale);

            for (int u = 0; u < ns; ++u) {
                const int s  = s0 + u;
                const int t  = back ? (steps - 1 - s) : s;
                float *   gs = g_tile + (size_t) u * (size_t) B * (size_t) G;
                cl_gemm_maybe_q8(ctx->krn, B, G, Hdim, h, Hdim,
                                 ctx->w->rec[back], &ctx->w->rec_q8[back],
                                 gs, G, 0, aq, ascale);
                for (int b = 0; b < B; ++b) {
                    float * H = h + (size_t) b * (size_t) Hdim;
                    float * C = c + (size_t) b * (size_t) Hdim;
                    ctx->krn->lstm_gates(H, C, gs + (size_t) b * (size_t) G, bias, Hdim);
                    memcpy(
                        ctx->y + ((size_t) t * (size_t) batch + (size_t) (from + b)) * (size_t) (2 * Hdim)
                            + (size_t) back * (size_t) Hdim,
                        H,
                        (size_t) Hdim * sizeof(float));
                }
                if (has_s && s == ctx->keep - 1) {
                    memcpy(ctx->state_h + (size_t) from * (size_t) Hdim, h, bytes);
                    memcpy(ctx->state_c + (size_t) from * (size_t) Hdim, c, bytes);
                }
            }
        }
    }
}

typedef struct {
    const ore_kernels *    krn;
    const cl_rnn_weights * w;
    float *                x;
    float *                n_buf;
    const float *          y_buf;
    int                    width_dim;
    int                    hidden;
    uint8_t *              thr_mem;
    size_t                 thr_stride;
} cl_rnn_proj_ctx;

static void cl_rnn_proj_job(void * arg, int r0, int r1, int thr) {
    cl_rnn_proj_ctx *          ctx    = (cl_rnn_proj_ctx *) arg;
    const int                  W      = ctx->width_dim;
    const int                  H2     = 2 * ctx->hidden;
    uint8_t *                  base   = ctx->thr_mem + (size_t) thr * ctx->thr_stride;
    float *                    ascale = (float *) base;
    uint8_t *                  aq     = base + cl_align64((size_t) CL_ROW_TILE * sizeof(float));
    const float * ORE_RESTRICT pb     = ctx->w->proj_bias;

    for (int s0 = r0; s0 < r1; s0 += CL_ROW_TILE) {
        const int nr = ORE_MIN(CL_ROW_TILE, r1 - s0);
        cl_gemm_maybe_q8(ctx->krn, nr, W, H2,
                         ctx->y_buf + (size_t) s0 * (size_t) H2, H2,
                         ctx->w->proj, &ctx->w->proj_q8,
                         ctx->n_buf + (size_t) s0 * (size_t) W, W, 1, aq, ascale);
        for (int r = s0; r < s0 + nr; ++r) {
            float * ORE_RESTRICT       p = ctx->x + (size_t) r * (size_t) W;
            const float * ORE_RESTRICT q = ctx->n_buf + (size_t) r * (size_t) W;
            for (int i = 0; i < W; ++i) p[i] += q[i] + pb[i];
        }
    }
}

static int cl_rnn(
    const ore_kernels *    krn,
    ore_pool *             pool,
    const cl_rnn_weights * w,
    int                    width_dim,
    int                    hidden,
    float *                x,
    int                    steps,
    int                    batch,
    float *                n_buf,
    float *                y_buf,
    int                    keep,
    cl_running *           seen,
    float *                state_h,
    float *                state_c,
    uint8_t *              thr_mem,
    size_t                 thr_stride,
    int                    b_max,
    int                    tile_rows,
    int                    max_k) {
    const size_t rows = (size_t) steps * (size_t) batch;
    if (rows > (size_t) INT_MAX) return 0;

    const int nthr = pool ? ore_pool_threads(pool) : 1;

    cl_rnn_norm_ctx nctx = { x, n_buf, w, width_dim, steps, batch, keep, seen };
    const int       ngrain = batch >= 4 * nthr ? (batch + 4 * nthr - 1) / (4 * nthr) : 1;
    ore_parallel_for(pool, batch, ngrain, cl_rnn_norm_job, &nctx);

    int parts;
    if (batch <= b_max) {
        parts = (nthr > 1 && batch > 1) ? ((nthr + 1) / 2) : 1;
        if (parts > batch) parts = batch;
    } else {
        parts = (batch + b_max - 1) / b_max;
        const int min_parts = (nthr > 1) ? ((nthr + 1) / 2) : 1;
        if (parts < min_parts) parts = ORE_MIN(min_parts, batch);
    }

    cl_rnn_half_ctx hctx = {
        krn, n_buf, y_buf, w, width_dim, hidden, steps, batch, parts, keep,
        b_max, tile_rows, max_k, state_h, state_c, thr_mem, thr_stride
    };
    ore_parallel_for(pool, 2 * parts, 1, cl_rnn_half_job, &hctx);

    cl_rnn_proj_ctx pctx = { krn, w, x, n_buf, y_buf, width_dim, hidden, thr_mem, thr_stride };
    ore_parallel_for(pool, (int) rows, CL_ROW_TILE, cl_rnn_proj_job, &pctx);
    return 1;
}
#else  // ORE_DESKTOP_X86
typedef struct {
    const float *          x;
    float *                y;
    const cl_rnn_weights * w;
    int                    width_dim;
    int                    hidden;
    int                    steps;
    int                    batch;
    int                    from;
    int                    to;
    int                    back;
    int                    keep;
    float *                state_h;  /* [batch][hidden] when !back, else NULL */
    float *                state_c;  /* [batch][hidden] when !back, else NULL */
    int                    failed;
} cl_half;

static void cl_run_half_work(cl_half * a) {
    const int    B    = a->to - a->from;
    const int    W    = a->width_dim;
    const int    Hdim = a->hidden;
    const int    G    = 4 * Hdim;
    if (B <= 0) return;

    const size_t state_elems = (size_t) B * (size_t) Hdim;
    const size_t gate_elems  = (size_t) B * (size_t) G;
    float *      h           = (float *) ORE_CLEANER_CALLOC(state_elems * 2u, sizeof(float));
    float *      g           = (float *) ORE_CLEANER_MALLOC(gate_elems * sizeof(float));
    if (!h || !g) {
        ORE_CLEANER_FREE(h);
        ORE_CLEANER_FREE(g);
        a->failed = 1;
        return;
    }
    float *      c     = h + state_elems;
    const size_t bytes = state_elems * sizeof(float);
    const int    has_s = (!a->back && a->state_h && a->state_c);
    if (has_s) {
        memcpy(h, a->state_h + (size_t) a->from * (size_t) Hdim, bytes);
        memcpy(c, a->state_c + (size_t) a->from * (size_t) Hdim, bytes);
    }

    for (int s = 0; s < a->steps; ++s) {
        const int t = a->back ? a->steps - 1 - s : s;
        cl_multiply(
            B, G, W,
            a->x + ((size_t) t * (size_t) a->batch + (size_t) a->from) * (size_t) W, W,
            a->w->in[a->back], g, G, 1);
        cl_multiply(B, G, Hdim, h, Hdim, a->w->rec[a->back], g, G, 0);
        for (int b = 0; b < B; ++b) {
            float * ORE_RESTRICT       H = h + (size_t) b * (size_t) Hdim;
            float * ORE_RESTRICT       C = c + (size_t) b * (size_t) Hdim;
            const float * ORE_RESTRICT q = g + (size_t) b * (size_t) G;
            const float * ORE_RESTRICT e = a->w->bias[a->back];
            int i = 0;
#if ORE_CLEANER_NEON
            for (; i + 4 <= Hdim; i += 4) {
                const float32x4_t in_g   = cl_quick_sigmoid4(vaddq_f32(vld1q_f32(q + i), vld1q_f32(e + i)));
                const float32x4_t keep_g = cl_quick_sigmoid4(vaddq_f32(vld1q_f32(q + Hdim + i), vld1q_f32(e + Hdim + i)));
                const float32x4_t cell_g = cl_quick_tanh4(vaddq_f32(vld1q_f32(q + 2 * Hdim + i), vld1q_f32(e + 2 * Hdim + i)));
                const float32x4_t out_g  = cl_quick_sigmoid4(vaddq_f32(vld1q_f32(q + 3 * Hdim + i), vld1q_f32(e + 3 * Hdim + i)));
                const float32x4_t cn     = vaddq_f32(vmulq_f32(keep_g, vld1q_f32(C + i)), vmulq_f32(in_g, cell_g));
                vst1q_f32(C + i, cn);
                vst1q_f32(H + i, vmulq_f32(out_g, cl_quick_tanh4(cn)));
            }
#endif
            for (; i < Hdim; ++i) {
                const float in_g   = cl_quick_sigmoid(q[i] + e[i]);
                const float keep_g = cl_quick_sigmoid(q[Hdim + i] + e[Hdim + i]);
                const float cell_g = cl_quick_tanh(q[2 * Hdim + i] + e[2 * Hdim + i]);
                const float out_g  = cl_quick_sigmoid(q[3 * Hdim + i] + e[3 * Hdim + i]);
                C[i]               = keep_g * C[i] + in_g * cell_g;
                H[i]               = out_g * cl_quick_tanh(C[i]);
            }
            memcpy(
                a->y + ((size_t) t * (size_t) a->batch + (size_t) (a->from + b)) * (size_t) (2 * Hdim)
                    + (size_t) a->back * (size_t) Hdim,
                H,
                (size_t) Hdim * sizeof(float));
        }
        if (has_s && s == a->keep - 1) {
            memcpy(a->state_h + (size_t) a->from * (size_t) Hdim, h, bytes);
            memcpy(a->state_c + (size_t) a->from * (size_t) Hdim, c, bytes);
        }
    }

    ORE_CLEANER_FREE(h);
    ORE_CLEANER_FREE(g);
}

#if defined(_WIN32)
static DWORD WINAPI cl_half_thread(LPVOID arg) {
    cl_run_half_work((cl_half *) arg);
    return 0;
}
#else
static void * cl_half_thread(void * arg) {
    cl_run_half_work((cl_half *) arg);
    return NULL;
}
#endif

static int cl_rnn(
    const cl_rnn_weights * w,
    int                    width_dim,
    int                    hidden,
    float *                x,
    int                    steps,
    int                    batch,
    float *                n_buf,
    float *                y_buf,
    int                    threads,
    int                    keep,
    cl_running *           seen,
    float *                state_h,
    float *                state_c) {
    const size_t rows = (size_t) steps * (size_t) batch;
    if (rows > (size_t) INT_MAX) return 0;

    for (int b = 0; b < batch; ++b) {
        double     m = 0.0, v = 0.0, km = 0.0, kv = 0.0;
        cl_running none = { 0.0, 0.0, 0.0 };
        float      mean = 0.0f, k = 1.0f;
        for (int s = 0; s < steps; ++s) {
            if (s == keep) {
                km = m;
                kv = v;
            }
            const float * p = x + ((size_t) s * (size_t) batch + (size_t) b) * (size_t) width_dim;
            float         a = 0.0f, q = 0.0f;
            for (int i = 0; i < width_dim; ++i) {
                a += p[i];
                q += p[i] * p[i];
            }
            m += (double) a;
            v += (double) q;
        }
        if (keep >= steps) {
            km = m;
            kv = v;
        }
        cl_scale_of(
            seen ? seen + b : &none,
            m, v, (double) steps * (double) width_dim,
            km, kv, (double) keep * (double) width_dim,
            &mean, &k);
        for (int s = 0; s < steps; ++s) {
            const float * ORE_RESTRICT p = x + ((size_t) s * (size_t) batch + (size_t) b) * (size_t) width_dim;
            float * ORE_RESTRICT       q = n_buf + ((size_t) s * (size_t) batch + (size_t) b) * (size_t) width_dim;
            for (int i = 0; i < width_dim; ++i) {
                q[i] = (p[i] - mean) * k * w->scale[i] + w->shift[i];
            }
        }
    }

    if (threads < 1) threads = 1;
    if (threads > CL_MAX_THREADS) threads = CL_MAX_THREADS;
    int parts = (threads > 2 && batch > 1) ? (threads / 2) : 1;
    if (parts > batch) parts = batch;
    if (parts > CL_MAX_THREADS / 2) parts = CL_MAX_THREADS / 2;

    cl_half job[CL_MAX_THREADS];
    int     jobs = 0;
    for (int d = 0; d < 2; ++d) {
        for (int p = 0; p < parts; ++p) {
            const int from = (batch * p) / parts;
            const int to   = (batch * (p + 1)) / parts;
            if (to <= from) continue;
            job[jobs].x         = n_buf;
            job[jobs].y         = y_buf;
            job[jobs].w         = w;
            job[jobs].width_dim = width_dim;
            job[jobs].hidden    = hidden;
            job[jobs].steps     = steps;
            job[jobs].batch     = batch;
            job[jobs].from      = from;
            job[jobs].to        = to;
            job[jobs].back      = d;
            job[jobs].keep      = keep;
            job[jobs].state_h   = state_h;
            job[jobs].state_c   = state_c;
            job[jobs].failed    = 0;
            ++jobs;
        }
    }

    if (threads < 2 || jobs <= 1) {
        for (int i = 0; i < jobs; ++i) cl_run_half_work(job + i);
    } else {
#if defined(_WIN32)
        HANDLE handles[CL_MAX_THREADS];
        int    spawned[CL_MAX_THREADS];
        for (int i = 1; i < jobs; ++i) {
            handles[i] = CreateThread(NULL, 0, cl_half_thread, job + i, 0, NULL);
            spawned[i] = handles[i] != NULL;
        }
        cl_run_half_work(job);
        for (int i = 1; i < jobs; ++i) {
            if (spawned[i]) {
                WaitForSingleObject(handles[i], INFINITE);
                CloseHandle(handles[i]);
            } else {
                cl_run_half_work(job + i);
            }
        }
#else
        pthread_t ids[CL_MAX_THREADS];
        int       spawned[CL_MAX_THREADS];
        for (int i = 1; i < jobs; ++i) {
            spawned[i] = (pthread_create(ids + i, NULL, cl_half_thread, job + i) == 0);
        }
        cl_run_half_work(job);
        for (int i = 1; i < jobs; ++i) {
            if (spawned[i]) {
                pthread_join(ids[i], NULL);
            } else {
                cl_run_half_work(job + i);
            }
        }
#endif
    }

    for (int i = 0; i < jobs; ++i) {
        if (job[i].failed) return 0;
    }

    cl_multiply((int) rows, width_dim, 2 * hidden, y_buf, 2 * hidden, w->proj, n_buf, width_dim, 1);
    for (size_t r = 0; r < rows; ++r) {
        float * ORE_RESTRICT       p = x + r * (size_t) width_dim;
        const float * ORE_RESTRICT q = n_buf + r * (size_t) width_dim;
        for (int i = 0; i < width_dim; ++i) p[i] += q[i] + w->proj_bias[i];
    }
    return 1;
}
#endif  // ORE_DESKTOP_X86

static void cl_norm_block(
    const float * scale,
    const float * shift,
    float *       x,
    int           rows,
    int           width,
    int           keep,
    cl_running *  seen) {
    double       m = 0.0, v = 0.0, km = 0.0, kv = 0.0;
    const size_t n    = (size_t) rows * (size_t) width;
    const size_t kept = (size_t) keep * (size_t) width;
    for (size_t i = 0; i < n; ++i) {
        if (i == kept) {
            km = m;
            kv = v;
        }
        m += (double) x[i];
        v += (double) x[i] * (double) x[i];
    }
    if (kept >= n) {
        km = m;
        kv = v;
    }
    float mean = 0.0f, k = 1.0f;
    cl_scale_of(seen, m, v, (double) n, km, kv, (double) kept, &mean, &k);
    for (int r = 0; r < rows; ++r) {
        float * p = x + (size_t) r * (size_t) width;
        for (int i = 0; i < width; ++i) {
            p[i] = (p[i] - mean) * k * scale[i] + shift[i];
        }
    }
}

static void cl_add_bias(float * x, const float * b, int rows, int width, int bend) {
    for (int r = 0; r < rows; ++r) {
        float * p = x + (size_t) r * (size_t) width;
        if (bend) {
            for (int i = 0; i < width; ++i) p[i] = cl_quick_tanh(p[i] + b[i]);
        } else {
            for (int i = 0; i < width; ++i) p[i] += b[i];
        }
    }
}

// ---- weight file reader (CLEANER1 / CLEANER8) ------------------------------

typedef struct {
    const uint8_t * at;
    const uint8_t * end;
    float *         to;
    size_t          left;
    size_t          floats;
    size_t          total_floats;
    size_t          bytes;
    int             small;
    int             dry;
    int             validate;
    int             bad;
#if ORE_DESKTOP_X86
    const ore_kernels * krn;
    uint8_t *           q8_base;
    size_t              q8_off;
    size_t              q8_max_floats;
    float *             q8_tmp;
    int                 q8_skip_f32;
#endif
#if ORE_CLEANER_METAL
    float *             owner_to;
#endif
} cl_reader;

static int cl_unpack_tensor(const uint8_t * at, size_t k, int packed, float * dst) {
    if (!packed) {
        if (dst) {
            memcpy(dst, at, k * 4u);
            for (size_t i = 0; i < k; ++i) {
                if (!isfinite(dst[i])) return 0;
            }
        } else {
            for (size_t i = 0; i < k; ++i) {
                float v;
                memcpy(&v, at + i * 4u, 4u);
                if (!isfinite(v)) return 0;
            }
        }
        return 1;
    }
    const uint8_t * p = at;
    for (size_t i = 0; i < k; i += 32u) {
        float scale;
        memcpy(&scale, p, 4u);
        p += 4u;
        if (!isfinite(scale) || fabsf(scale) > 1e35f) return 0;
        const size_t n = (i + 32u < k) ? 32u : (k - i);
        if (dst) {
            for (size_t j = 0; j < n; ++j) {
                int8_t q;
                memcpy(&q, p + j, 1u);
                dst[i + j] = scale * (float) q;
            }
        }
        p += n;
    }
    return 1;
}

static const float * cl_take_into(cl_reader * r, size_t k, float * override_dst) {
    const int    packed = r->small && k >= 4096u;
    const size_t groups = (k + 31u) / 32u;
    const size_t bytes  = packed ? groups * 4u + k : k * 4u;
    if (r->dry) {
        r->floats       += k;
        r->total_floats += k;
        r->bytes        += bytes;
        return NULL;
    }
    if (r->bad || (size_t) (r->end - r->at) < bytes) {
        r->bad = 1;
        return NULL;
    }
    if (override_dst) {
        if (!cl_unpack_tensor(r->at, k, packed, override_dst)) {
            r->bad = 1;
            return NULL;
        }
        r->at += bytes;
        return override_dst;
    }
    if (r->validate) {
        if (!cl_unpack_tensor(r->at, k, packed, NULL)) {
            r->bad = 1;
            return NULL;
        }
        r->at += bytes;
        return NULL;
    }
    if (k > r->left) {
        r->bad = 1;
        return NULL;
    }
    float * x = r->to;
    r->to    += k;
    r->left  -= k;
    if (!cl_unpack_tensor(r->at, k, packed, x)) {
        r->bad = 1;
        return NULL;
    }
    r->at += bytes;
    return x;
}

static const float * cl_take(cl_reader * r, size_t k) {
    return cl_take_into(r, k, NULL);
}

#if ORE_DESKTOP_X86
static const float * cl_take_q8(cl_reader * r, int rows, int cols, cl_q8_mat * q8) {
    const size_t k = (size_t) rows * (size_t) cols;
    if (!r->q8_skip_f32 || !cl_can_q8(rows, cols)) {
        return cl_take(r, k);
    }
    const int    packed  = r->small && k >= 4096u;
    const size_t groups  = (k + 31u) / 32u;
    const size_t bytes   = packed ? groups * 4u + k : k * 4u;
    const size_t q_bytes = cl_align64(k);
    const size_t s_bytes = cl_align64((size_t) cols * sizeof(float));
    const size_t m_bytes = cl_align64((size_t) cols * sizeof(int32_t));
    if (r->dry) {
        r->total_floats += k;
        r->bytes        += bytes;
        r->q8_off       += q_bytes + s_bytes + m_bytes;
        if (k > r->q8_max_floats) r->q8_max_floats = k;
        return NULL;
    }
    if (r->bad || (size_t) (r->end - r->at) < bytes) {
        r->bad = 1;
        return NULL;
    }
    if (r->validate) {
        if (!cl_unpack_tensor(r->at, k, packed, NULL)) {
            r->bad = 1;
            return NULL;
        }
        r->at += bytes;
        return NULL;
    }
    if (!r->q8_tmp || !r->q8_base || !r->krn || !cl_unpack_tensor(r->at, k, packed, r->q8_tmp)) {
        r->bad = 1;
        return NULL;
    }
    q8->q     = (int8_t *) (r->q8_base + r->q8_off);
    q8->scale = (float *) (r->q8_base + r->q8_off + q_bytes);
    q8->sum   = (int32_t *) (r->q8_base + r->q8_off + q_bytes + s_bytes);
    q8->k     = rows;
    q8->n     = cols;
    r->krn->q8_pack_b(r->q8_tmp, rows, cols, q8->q, q8->scale, q8->sum);
    r->q8_off += q_bytes + s_bytes + m_bytes;
    r->at     += bytes;
    return NULL;
}
#endif  // ORE_DESKTOP_X86

static cl_step cl_take_step(cl_reader * r, size_t from, size_t to, int norm) {
    cl_step s;
    s.w     = cl_take(r, from * to);
    s.b     = cl_take(r, to);
    s.scale = norm ? cl_take(r, to) : NULL;
    s.shift = norm ? cl_take(r, to) : NULL;
    return s;
}

static void cl_walk_separator(ore_cleaner * c, cl_reader * r) {
    const ore_cleaner_shape * sh = &c->sh;
    const size_t              W  = (size_t) sh->width_dim;
    const size_t              H  = (size_t) sh->hidden;
    const size_t              M  = (size_t) sh->mask;
    const size_t              O  = (size_t) sh->owner_dim;

    for (int i = 0; i < sh->bands; ++i) {
        cl_band_in * b = c->in + i;
        const size_t w = 2u * (size_t) c->width[i];
        b->scale       = cl_take(r, w);
        b->shift       = cl_take(r, w);
        b->w           = cl_take(r, w * W);
        b->b           = cl_take(r, W);
    }
#if ORE_CLEANER_METAL
    c->owner_w = cl_take_into(r, O * W, r->owner_to);
    c->owner_b = cl_take_into(r, W, r->owner_to ? (r->owner_to + O * W) : NULL);
#else
    c->owner_w = cl_take(r, O * W);
    c->owner_b = cl_take(r, W);
#endif

    for (int l = 0; l < sh->layers; ++l) {
        for (int k = 0; k < 2; ++k) {
            cl_rnn_weights * w = k ? c->across + l : c->time + l;
            w->scale           = cl_take(r, W);
            w->shift           = cl_take(r, W);
            for (int d = 0; d < 2; ++d) {
#if ORE_DESKTOP_X86
                w->in[d]   = cl_take_q8(r, sh->width_dim, 4 * sh->hidden, &w->in_q8[d]);
                w->rec[d]  = cl_take_q8(r, sh->hidden, 4 * sh->hidden, &w->rec_q8[d]);
#else
                w->in[d]   = cl_take(r, W * 4u * H);
                w->rec[d]  = cl_take(r, H * 4u * H);
#endif
                w->bias[d] = cl_take(r, 4u * H);
            }
#if ORE_DESKTOP_X86
            w->proj      = cl_take_q8(r, 2 * sh->hidden, sh->width_dim, &w->proj_q8);
#else
            w->proj      = cl_take(r, 2u * H * W);
#endif
            w->proj_bias = cl_take(r, W);
        }
    }

    for (int i = 0; i < sh->bands; ++i) {
        cl_band_out * o = c->out + i;
        const size_t  w = 4u * (size_t) c->width[i];
        o->scale        = cl_take(r, W);
        o->shift        = cl_take(r, W);
#if ORE_DESKTOP_X86
        o->w1           = cl_take_q8(r, sh->width_dim, sh->mask, &o->w1_q8);
#else
        o->w1           = cl_take(r, W * M);
#endif
        o->b1           = cl_take(r, M);
#if ORE_DESKTOP_X86
        o->w2           = cl_take_q8(r, sh->mask, sh->mask, &o->w2_q8);
#else
        o->w2           = cl_take(r, M * M);
#endif
        o->b2           = cl_take(r, M);
        o->w3           = cl_take(r, M * w);
        o->b3           = cl_take(r, w);
    }
}

static void cl_walk_voice(ore_cleaner * c, cl_reader * r) {
    const ore_cleaner_shape * sh     = &c->sh;
    const size_t              wide   = (size_t) sh->wide;
    const size_t              narrow = wide / (size_t) CL_PARTS;
    const size_t              sq     = (size_t) sh->squeeze;
    const size_t              tall   = 3u * wide;
    const size_t              O      = (size_t) sh->owner_dim;
    cl_voice_net *            v      = &c->voice;

    v->window = cl_take(r, CL_FRAME);
    v->mel    = cl_take(r, (size_t) CL_BINS * (size_t) CL_MEL);
    v->first  = cl_take_step(r, 5u * (size_t) CL_MEL, wide, 1);
    for (int i = 0; i < 3; ++i) {
        cl_voice_block * k = v->block + i;
        k->in              = cl_take_step(r, wide, wide, 1);
        for (int j = 0; j < CL_PARTS - 1; ++j) {
            k->part[j] = cl_take_step(r, 3u * narrow, narrow, 1);
        }
        k->out = cl_take_step(r, wide, wide, 1);
        k->w1  = cl_take(r, wide * sq);
        k->b1  = cl_take(r, sq);
        k->w2  = cl_take(r, sq * wide);
        k->b2  = cl_take(r, wide);
    }
    v->all    = cl_take_step(r, tall, tall, 0);
    v->w1     = cl_take(r, 3u * tall * sq);
    v->b1     = cl_take(r, sq);
    v->w2     = cl_take(r, sq * tall);
    v->b2     = cl_take(r, tall);
    v->scale  = cl_take(r, 2u * tall);
    v->shift  = cl_take(r, 2u * tall);
    v->last_w = cl_take(r, 2u * tall * O);
    v->last_b = cl_take(r, O);
}

static int cl_valid_shape(const ore_cleaner_shape * sh) {
    if (!sh) return 0;
    if (sh->bands < 1 || sh->bands > CL_MAX_BANDS) return 0;
    if (sh->width_dim < 1 || sh->width_dim > 512) return 0;
    if (sh->hidden < 1 || sh->hidden > 1024) return 0;
    if (sh->layers < 1 || sh->layers > CL_MAX_LAYERS) return 0;
    if (sh->mask < 1 || sh->mask > 2048) return 0;
    if (sh->owner_dim < 1 || sh->owner_dim > 512) return 0;
    if (sh->wide < CL_PARTS || sh->wide > 2048 || (sh->wide % CL_PARTS) != 0) return 0;
    if (sh->squeeze < 1 || sh->squeeze > 512) return 0;
    return 1;
}

typedef struct {
    const uint8_t * base;
    size_t          size;
#if defined(_WIN32)
    HANDLE          file;
    HANDLE          mapping;
#endif
} cl_mapped_file;

static int cl_map_file(cl_mapped_file * m, const char * path) {
    memset(m, 0, sizeof(*m));
    if (!path || path[0] == '\0') return 0;
#if defined(_WIN32)
    m->file  = INVALID_HANDLE_VALUE;
    int wlen = MultiByteToWideChar(CP_UTF8, 0, path, -1, NULL, 0);
    if (wlen <= 0) return 0;
    wchar_t * w = (wchar_t *) ORE_CLEANER_MALLOC(sizeof(wchar_t) * (size_t) wlen);
    if (!w) return 0;
    MultiByteToWideChar(CP_UTF8, 0, path, -1, w, wlen);
    m->file = CreateFileW(w, GENERIC_READ, FILE_SHARE_READ, NULL, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, NULL);
    ORE_CLEANER_FREE(w);
    if (m->file == INVALID_HANDLE_VALUE) return 0;
    LARGE_INTEGER sz;
    if (!GetFileSizeEx(m->file, &sz) || sz.QuadPart <= 0) {
        CloseHandle(m->file);
        m->file = INVALID_HANDLE_VALUE;
        return 0;
    }
#if SIZE_MAX < UINT64_MAX
    if ((uint64_t) sz.QuadPart > (uint64_t) SIZE_MAX) {
        CloseHandle(m->file);
        m->file = INVALID_HANDLE_VALUE;
        return 0;
    }
#endif
    m->mapping = CreateFileMappingW(m->file, NULL, PAGE_READONLY, 0, 0, NULL);
    if (!m->mapping) {
        CloseHandle(m->file);
        m->file = INVALID_HANDLE_VALUE;
        return 0;
    }
    m->base = (const uint8_t *) MapViewOfFile(m->mapping, FILE_MAP_READ, 0, 0, 0);
    if (!m->base) {
        CloseHandle(m->mapping);
        CloseHandle(m->file);
        m->mapping = NULL;
        m->file    = INVALID_HANDLE_VALUE;
        return 0;
    }
    m->size = (size_t) sz.QuadPart;
    return 1;
#else
    const int fd = open(path, O_RDONLY);
    if (fd < 0) return 0;
    struct stat st;
    if (fstat(fd, &st) != 0 || !S_ISREG(st.st_mode) || st.st_size <= 0) {
        close(fd);
        return 0;
    }
#if SIZE_MAX < UINT64_MAX
    if ((uint64_t) st.st_size > (uint64_t) SIZE_MAX) {
        close(fd);
        return 0;
    }
#endif
    void * p = mmap(NULL, (size_t) st.st_size, PROT_READ, MAP_PRIVATE, fd, 0);
    close(fd);
    if (p == MAP_FAILED) return 0;
    m->base = (const uint8_t *) p;
    m->size = (size_t) st.st_size;
    return 1;
#endif
}

static void cl_unmap_file(cl_mapped_file * m) {
#if defined(_WIN32)
    if (m->base) UnmapViewOfFile(m->base);
    if (m->mapping) CloseHandle(m->mapping);
    if (m->file && m->file != INVALID_HANDLE_VALUE) CloseHandle(m->file);
#else
    if (m->base) munmap((void *) m->base, m->size);
#endif
    memset(m, 0, sizeof(*m));
}

static ore_cleaner * cl_open_bytes(const uint8_t * bytes, size_t size, const ore_cleaner_shape * sh) {
    if (!bytes || !cl_valid_shape(sh)) return NULL;
    const size_t header_bytes = 8u + 4u + (size_t) sh->bands * 4u;
    if (size < header_bytes) return NULL;

    int small = 0;
    if (memcmp(bytes, "CLEANER1", 8u) == 0) {
        small = 0;
    } else if (memcmp(bytes, "CLEANER8", 8u) == 0) {
        small = 1;
    } else {
        return NULL;
    }

    int32_t n = 0;
    memcpy(&n, bytes + 8u, 4u);
    if (n <= 0) return NULL;

    ore_cleaner * c = (ore_cleaner *) ORE_CLEANER_CALLOC(1u, sizeof(*c));
    if (!c) return NULL;
    c->sh = *sh;
#if ORE_DESKTOP_X86
    c->k  = ore_kernels_pick();
#endif  // ORE_DESKTOP_X86

    int bins = 0;
    for (int i = 0; i < sh->bands; ++i) {
        int32_t bw = 0;
        memcpy(&bw, bytes + 12u + (size_t) i * 4u, 4u);
        if (bw <= 0 || bw > CL_BINS || bins > CL_BINS - bw) {
            ore_cleaner_close(c);
            return NULL;
        }
        c->width[i] = (int) bw;
        if (c->width[i] > c->max_width) c->max_width = c->width[i];
        bins += (int) bw;
    }
    if (bins != CL_BINS) {
        ore_cleaner_close(c);
        return NULL;
    }

    // Dry-run layout walk to validate exact float and byte counts before allocating.
    const size_t payload_bytes = size - header_bytes;
    cl_reader    dry;
    memset(&dry, 0, sizeof(dry));
    dry.small = small;
    dry.dry   = 1;
#if ORE_DESKTOP_X86
    dry.q8_skip_f32 = small;
#endif
    cl_walk_separator(c, &dry);
    const size_t sep_floats     = dry.total_floats;
    const size_t sep_f32_floats = dry.floats;
    const size_t sep_bytes      = dry.bytes;
#if ORE_DESKTOP_X86
    const size_t q8_bytes      = dry.q8_off;
    const size_t q8_max_floats = dry.q8_max_floats;
#endif
    cl_walk_voice(c, &dry);
    const size_t all_floats   = dry.total_floats;
    const size_t all_bytes    = dry.bytes;
    const size_t voice_floats = all_floats - sep_floats;
    const size_t voice_bytes  = all_bytes - sep_bytes;

    int has_voice = 0;
    if ((size_t) n == sep_floats && payload_bytes == sep_bytes) {
        has_voice = 0;
    } else if ((size_t) n == all_floats && payload_bytes == all_bytes) {
        has_voice = 1;
    } else {
        ore_cleaner_close(c);
        return NULL;
    }

    if ((size_t) n > SIZE_MAX / sizeof(float)) {
        ore_cleaner_close(c);
        return NULL;
    }

    // Keep enrollment-only ECAPA-TDNN voice weights in compact packed form and
    // unpack transiently inside ore_cleaner_owner() after validating up front.
    if (has_voice) {
        cl_reader vchk;
        memset(&vchk, 0, sizeof(vchk));
        vchk.at       = bytes + header_bytes + sep_bytes;
        vchk.end      = bytes + size;
        vchk.small    = small;
        vchk.validate = 1;
        cl_walk_voice(c, &vchk);
        if (vchk.bad || vchk.at != vchk.end) {
            ore_cleaner_close(c);
            return NULL;
        }
        c->voice_raw = (uint8_t *) ORE_CLEANER_MALLOC(voice_bytes);
        if (!c->voice_raw) {
            ore_cleaner_close(c);
            return NULL;
        }
        memcpy(c->voice_raw, bytes + header_bytes + sep_bytes, voice_bytes);
        c->voice_bytes  = voice_bytes;
        c->voice_floats = voice_floats;
        c->voice_small  = small;
        c->has_voice    = 1;
    }

    const uint8_t * sep_start = bytes + header_bytes;
    const uint8_t * sep_end   = sep_start + sep_bytes;

#if ORE_CLEANER_METAL
    if (small && ore_cleaner_metal_supported(c)) {
        const size_t owner_floats = ((size_t) sh->owner_dim + 1u) * (size_t) sh->width_dim;
        c->owner_mem = (float *) ORE_CLEANER_MALLOC(owner_floats * sizeof(float));
        if (!c->owner_mem) {
            ore_cleaner_close(c);
            return NULL;
        }
        cl_reader schk;
        memset(&schk, 0, sizeof(schk));
        schk.at       = sep_start;
        schk.end      = sep_end;
        schk.small    = small;
        schk.validate = 1;
        schk.owner_to = c->owner_mem;
        cl_walk_separator(c, &schk);
        if (schk.bad || schk.at != sep_end) {
            ore_cleaner_close(c);
            return NULL;
        }
        c->sep_raw = (uint8_t *) ORE_CLEANER_MALLOC(sep_bytes);
        if (!c->sep_raw) {
            ore_cleaner_close(c);
            return NULL;
        }
        memcpy(c->sep_raw, sep_start, sep_bytes);
        c->sep_bytes  = sep_bytes;
        c->sep_floats = sep_floats;
        c->sep_small  = small;
    } else
#endif
    {
        if (sep_f32_floats > 0u) {
            c->data = (float *) ORE_CLEANER_MALLOC(sep_f32_floats * sizeof(float));
            if (!c->data) {
                ore_cleaner_close(c);
                return NULL;
            }
        }

        cl_reader r;
        memset(&r, 0, sizeof(r));
        r.at    = sep_start;
        r.end   = sep_end;
        r.to    = c->data;
        r.left  = sep_f32_floats;
        r.small = small;
#if ORE_DESKTOP_X86
        float * q8_tmp = NULL;
        if (small && q8_bytes > 0u) {
            c->q8_mem = (uint8_t *) ORE_CLEANER_MALLOC(q8_bytes);
            q8_tmp    = (float *) ORE_CLEANER_MALLOC(q8_max_floats * sizeof(float));
            if (!c->q8_mem || !q8_tmp) {
                ORE_CLEANER_FREE(q8_tmp);
                ore_cleaner_close(c);
                return NULL;
            }
            r.krn         = c->k;
            r.q8_base     = c->q8_mem;
            r.q8_tmp      = q8_tmp;
            r.q8_skip_f32 = 1;
        }
#endif
        cl_walk_separator(c, &r);
#if ORE_DESKTOP_X86
        ORE_CLEANER_FREE(q8_tmp);
#endif
        if (r.bad || r.left != 0u || r.at != sep_end) {
            ore_cleaner_close(c);
            return NULL;
        }
    }

    for (int k = 0; k < CL_WIN / 2; ++k) {
        const double a = 2.0 * CL_PI * (double) k / (double) CL_WIN;
        c->tw_c[k]     = (float) cos(a);
        c->tw_s[k]     = (float) sin(a);
    }
    return c;
}

#if ORE_CLEANER_METAL
int ore_cleaner_unpack_sep_for_metal(const ore_cleaner * c, ore_cleaner * dst) {
    if (!c || !dst || !c->sep_raw || c->sep_floats == 0u) return 0;
    memset(dst, 0, sizeof(*dst));
    dst->sh        = c->sh;
    dst->max_width = c->max_width;
    memcpy(dst->width, c->width, sizeof(dst->width));
    dst->data = (float *) malloc(c->sep_floats * sizeof(float));
    if (!dst->data) return 0;
    cl_reader r;
    memset(&r, 0, sizeof(r));
    r.at    = c->sep_raw;
    r.end   = c->sep_raw + c->sep_bytes;
    r.to    = dst->data;
    r.left  = c->sep_floats;
    r.small = c->sep_small;
    cl_walk_separator(dst, &r);
    if (r.bad || r.left != 0u || r.at != r.end) {
        free(dst->data);
        dst->data = NULL;
        return 0;
    }
    return 1;
}

void ore_cleaner_free_sep_for_metal(ore_cleaner * dst) {
    if (!dst) return;
    free(dst->data);
    dst->data = NULL;
}
#endif

ore_cleaner * ore_cleaner_test_open(const char * path, const ore_cleaner_shape * shape) {
    cl_mapped_file mapped;
    if (!cl_map_file(&mapped, path)) return NULL;
    ore_cleaner * c = cl_open_bytes(mapped.base, mapped.size, shape);
    cl_unmap_file(&mapped);
    return c;
}

ore_cleaner * ore_cleaner_open(const char * path) {
    return ore_cleaner_test_open(path, &CL_REAL_SHAPE);
}

void ore_cleaner_close(ore_cleaner * c) {
    if (!c) return;
    ORE_CLEANER_FREE(c->voice_raw);
#if ORE_CLEANER_METAL
    if (c->metal) ore_cleaner_metal_release(c->metal);
    ORE_CLEANER_FREE(c->sep_raw);
    ORE_CLEANER_FREE(c->owner_mem);
#endif
#if ORE_DESKTOP_X86
    ORE_CLEANER_FREE(c->q8_mem);
    ORE_CLEANER_FREE(c->data);
    ORE_CLEANER_FREE(c);
}

// ---- owner voice encoder (ECAPA-TDNN) --------------------------------------

static void cl_over_time(
    const ore_kernels * krn,
    const cl_step *     k,
    const float *       x,
    int                 T,
    int                 from,
    int                 stride,
    int                 to,
    int                 reach,
    int                 apart,
    float *             y,
    int                 y_stride,
    float *             room) {
    const int wide = reach * from;
    for (int t = 0; t < T; ++t) {
        for (int r = 0; r < reach; ++r) {
            const int s = t + (r - reach / 2) * apart;
            float *   q = room + (size_t) t * (size_t) wide + (size_t) r * (size_t) from;
            if (s < 0 || s >= T) {
                memset(q, 0, (size_t) from * sizeof(float));
            } else {
                memcpy(q, x + (size_t) s * (size_t) stride, (size_t) from * sizeof(float));
            }
        }
    }
    cl_multiply_k(krn, T, to, wide, room, wide, k->w, y, y_stride, 1);
    for (int t = 0; t < T; ++t) {
        float * q = y + (size_t) t * (size_t) y_stride;
        for (int i = 0; i < to; ++i) {
            const float v = q[i] + k->b[i];
            const float p = v > 0.0f ? v : 0.0f;
            q[i]          = k->scale ? p * k->scale[i] + k->shift[i] : p;
        }
    }
}
#else  // ORE_DESKTOP_X86
    ORE_CLEANER_FREE(c->data);
    ORE_CLEANER_FREE(c);
}

// ---- owner voice encoder (ECAPA-TDNN) --------------------------------------

static void cl_over_time(
    const cl_step * k,
    const float *   x,
    int             T,
    int             from,
    int             stride,
    int             to,
    int             reach,
    int             apart,
    float *         y,
    int             y_stride,
    float *         room) {
    const int wide = reach * from;
    for (int t = 0; t < T; ++t) {
        for (int r = 0; r < reach; ++r) {
            const int s = t + (r - reach / 2) * apart;
            float *   q = room + (size_t) t * (size_t) wide + (size_t) r * (size_t) from;
            if (s < 0 || s >= T) {
                memset(q, 0, (size_t) from * sizeof(float));
            } else {
                memcpy(q, x + (size_t) s * (size_t) stride, (size_t) from * sizeof(float));
            }
        }
    }
    cl_multiply(T, to, wide, room, wide, k->w, y, y_stride, 1);
    for (int t = 0; t < T; ++t) {
        float * q = y + (size_t) t * (size_t) y_stride;
        for (int i = 0; i < to; ++i) {
            const float v = q[i] + k->b[i];
            const float p = v > 0.0f ? v : 0.0f;
            q[i]          = k->scale ? p * k->scale[i] + k->shift[i] : p;
        }
    }
}
#endif  // ORE_DESKTOP_X86

ore_status ore_cleaner_owner(
    const ore_cleaner * c,
    const float *       sample,
    int                 n_samples,
    float *             out_owner) {
    if (!c || !c->has_voice || !c->voice_raw || !sample || !out_owner || n_samples < ORE_CLEANER_MIN_OWNER) {
        return ORE_ERR_INVALID;
    }
    const int n = n_samples > CL_SAMPLE_MAX ? CL_SAMPLE_MAX : n_samples;
    for (int i = 0; i < n; ++i) {
        if (!isfinite(sample[i])) return ORE_ERR_INVALID;
    }

    const int wide   = c->sh.wide;
    const int narrow = wide / CL_PARTS;
    const int sq     = c->sh.squeeze;
    const int tall   = 3 * wide;
    const int O      = c->sh.owner_dim;
    const int T      = (n - CL_FRAME) / 160 + 1;
    if (T < 2) return ORE_ERR_INVALID;

    const int room_cols = ORE_MAX(3 * tall, 5 * CL_MEL);

    float *  vdata  = (float *) ORE_CLEANER_MALLOC(c->voice_floats * sizeof(float));
    float *  x      = (float *) ORE_CLEANER_MALLOC((size_t) T * (size_t) wide * sizeof(float));
    float *  y      = (float *) ORE_CLEANER_MALLOC((size_t) T * (size_t) wide * sizeof(float));
    float *  z      = (float *) ORE_CLEANER_MALLOC((size_t) T * (size_t) wide * sizeof(float));
    float *  all    = (float *) ORE_CLEANER_MALLOC((size_t) T * (size_t) tall * sizeof(float));
    float *  tall_b = (float *) ORE_CLEANER_MALLOC((size_t) T * (size_t) tall * sizeof(float));
    float *  weight = (float *) ORE_CLEANER_MALLOC((size_t) T * (size_t) tall * sizeof(float));
    float *  room   = (float *) ORE_CLEANER_MALLOC((size_t) T * (size_t) room_cols * sizeof(float));
    float *  mel    = (float *) ORE_CLEANER_MALLOC((size_t) T * (size_t) CL_MEL * sizeof(float));
    float *  few_t  = (float *) ORE_CLEANER_MALLOC((size_t) T * (size_t) sq * sizeof(float));
    double * sum    = (double *) ORE_CLEANER_CALLOC((size_t) tall * 2u, sizeof(double));
    float *  se_sum = (float *) ORE_CLEANER_MALLOC((size_t) (wide * 2 + sq) * sizeof(float));

    if (!vdata || !x || !y || !z || !all || !tall_b || !weight || !room || !mel || !few_t || !sum || !se_sum) {
        ORE_CLEANER_FREE(vdata);
        ORE_CLEANER_FREE(x);
        ORE_CLEANER_FREE(y);
        ORE_CLEANER_FREE(z);
        ORE_CLEANER_FREE(all);
        ORE_CLEANER_FREE(tall_b);
        ORE_CLEANER_FREE(weight);
        ORE_CLEANER_FREE(room);
        ORE_CLEANER_FREE(mel);
        ORE_CLEANER_FREE(few_t);
        ORE_CLEANER_FREE(sum);
        ORE_CLEANER_FREE(se_sum);
        return ORE_ERR_MEMORY;
    }

    ore_cleaner vc;
    memset(&vc, 0, sizeof(vc));
    vc.sh = c->sh;
    memcpy(vc.width, c->width, sizeof(vc.width));
    cl_reader vr;
    memset(&vr, 0, sizeof(vr));
    vr.at    = c->voice_raw;
    vr.end   = c->voice_raw + c->voice_bytes;
    vr.to    = vdata;
    vr.left  = c->voice_floats;
    vr.small = c->voice_small;
    cl_walk_voice(&vc, &vr);
    const cl_voice_net * v = &vc.voice;

    float * se_gate = se_sum + wide;
    float * se_few  = se_gate + wide;

    float mean[CL_MEL];
    memset(mean, 0, sizeof(mean));
    for (int t = 0; t < T; ++t) {
        float         r[CL_WIN];
        float         m[CL_WIN];
        memset(r, 0, sizeof(r));
        memset(m, 0, sizeof(m));
        const float * s     = sample + (size_t) t * 160u;
        float         level = 0.0f;
        for (int i = 0; i < CL_FRAME; ++i) level += s[i];
        level /= (float) CL_FRAME;
        for (int i = 0; i < CL_FRAME; ++i) {
            const float prev = s[i ? i - 1 : 0] - level;
            r[i]             = ((s[i] - level) - 0.97f * prev) * v->window[i];
        }
        cl_fft(r, m, c->tw_c, c->tw_s, 0);
        float power[CL_BINS];
        for (int i = 0; i < CL_BINS; ++i) power[i] = r[i] * r[i] + m[i] * m[i];
        float * q = mel + (size_t) t * (size_t) CL_MEL;
#if ORE_DESKTOP_X86
        cl_multiply_k(c->k, 1, CL_MEL, CL_BINS, power, CL_BINS, v->mel, q, CL_MEL, 1);
        for (int i = 0; i < CL_MEL; ++i) {
            q[i]     = logf(q[i] > CL_EPS ? q[i] : CL_EPS);
            mean[i] += q[i] / (float) T;
        }
    }
    for (int t = 0; t < T; ++t) {
        for (int i = 0; i < CL_MEL; ++i) mel[(size_t) t * (size_t) CL_MEL + (size_t) i] -= mean[i];
    }

    cl_over_time(c->k, &v->first, mel, T, CL_MEL, CL_MEL, wide, 5, 1, x, wide, room);
    for (int l = 0; l < 3; ++l) {
        const cl_voice_block * k = v->block + l;
        cl_over_time(c->k, &k->in, x, T, wide, wide, wide, 1, 1, y, wide, room);
        for (int j = 0; j < CL_PARTS - 1; ++j) {
            float * a = y + (size_t) j * (size_t) narrow;
            if (j) {
                for (int t = 0; t < T; ++t) {
                    for (int i = 0; i < narrow; ++i) {
                        a[(size_t) t * (size_t) wide + (size_t) i] +=
                            z[(size_t) t * (size_t) wide + (size_t) (j - 1) * (size_t) narrow + (size_t) i];
                    }
                }
            }
            cl_over_time(c->k, k->part + j, a, T, narrow, wide, narrow, 3, l + 2, z + (size_t) j * (size_t) narrow, wide, room);
        }
        for (int t = 0; t < T; ++t) {
            memcpy(
                z + (size_t) t * (size_t) wide + (size_t) (CL_PARTS - 1) * (size_t) narrow,
                y + (size_t) t * (size_t) wide + (size_t) (CL_PARTS - 1) * (size_t) narrow,
                (size_t) narrow * sizeof(float));
        }
        cl_over_time(c->k, &k->out, z, T, wide, wide, wide, 1, 1, y, wide, room);

        memset(se_sum, 0, (size_t) wide * sizeof(float));
        for (int t = 0; t < T; ++t) {
            for (int i = 0; i < wide; ++i) se_sum[i] += y[(size_t) t * (size_t) wide + (size_t) i] / (float) T;
        }
        cl_multiply_k(c->k, 1, sq, wide, se_sum, wide, k->w1, se_few, sq, 1);
        for (int i = 0; i < sq; ++i) {
            se_few[i] += k->b1[i];
            if (se_few[i] < 0.0f) se_few[i] = 0.0f;
        }
        cl_multiply_k(c->k, 1, wide, sq, se_few, sq, k->w2, se_gate, wide, 1);
        for (int i = 0; i < wide; ++i) se_gate[i] = cl_quick_sigmoid(se_gate[i] + k->b2[i]);

        for (int t = 0; t < T; ++t) {
            for (int i = 0; i < wide; ++i) {
                x[(size_t) t * (size_t) wide + (size_t) i] +=
                    y[(size_t) t * (size_t) wide + (size_t) i] * se_gate[i];
                all[(size_t) t * (size_t) tall + (size_t) l * (size_t) wide + (size_t) i] =
                    x[(size_t) t * (size_t) wide + (size_t) i];
            }
        }
    }

    cl_over_time(c->k, &v->all, all, T, tall, tall, tall, 1, 1, tall_b, tall, room);
#else  // ORE_DESKTOP_X86
        cl_multiply(1, CL_MEL, CL_BINS, power, CL_BINS, v->mel, q, CL_MEL, 1);
        for (int i = 0; i < CL_MEL; ++i) {
            q[i]     = logf(q[i] > CL_EPS ? q[i] : CL_EPS);
            mean[i] += q[i] / (float) T;
        }
    }
    for (int t = 0; t < T; ++t) {
        for (int i = 0; i < CL_MEL; ++i) mel[(size_t) t * (size_t) CL_MEL + (size_t) i] -= mean[i];
    }

    cl_over_time(&v->first, mel, T, CL_MEL, CL_MEL, wide, 5, 1, x, wide, room);
    for (int l = 0; l < 3; ++l) {
        const cl_voice_block * k = v->block + l;
        cl_over_time(&k->in, x, T, wide, wide, wide, 1, 1, y, wide, room);
        for (int j = 0; j < CL_PARTS - 1; ++j) {
            float * a = y + (size_t) j * (size_t) narrow;
            if (j) {
                for (int t = 0; t < T; ++t) {
                    for (int i = 0; i < narrow; ++i) {
                        a[(size_t) t * (size_t) wide + (size_t) i] +=
                            z[(size_t) t * (size_t) wide + (size_t) (j - 1) * (size_t) narrow + (size_t) i];
                    }
                }
            }
            cl_over_time(k->part + j, a, T, narrow, wide, narrow, 3, l + 2, z + (size_t) j * (size_t) narrow, wide, room);
        }
        for (int t = 0; t < T; ++t) {
            memcpy(
                z + (size_t) t * (size_t) wide + (size_t) (CL_PARTS - 1) * (size_t) narrow,
                y + (size_t) t * (size_t) wide + (size_t) (CL_PARTS - 1) * (size_t) narrow,
                (size_t) narrow * sizeof(float));
        }
        cl_over_time(&k->out, z, T, wide, wide, wide, 1, 1, y, wide, room);

        memset(se_sum, 0, (size_t) wide * sizeof(float));
        for (int t = 0; t < T; ++t) {
            for (int i = 0; i < wide; ++i) se_sum[i] += y[(size_t) t * (size_t) wide + (size_t) i] / (float) T;
        }
        cl_multiply(1, sq, wide, se_sum, wide, k->w1, se_few, sq, 1);
        for (int i = 0; i < sq; ++i) {
            se_few[i] += k->b1[i];
            if (se_few[i] < 0.0f) se_few[i] = 0.0f;
        }
        cl_multiply(1, wide, sq, se_few, sq, k->w2, se_gate, wide, 1);
        for (int i = 0; i < wide; ++i) se_gate[i] = cl_quick_sigmoid(se_gate[i] + k->b2[i]);

        for (int t = 0; t < T; ++t) {
            for (int i = 0; i < wide; ++i) {
                x[(size_t) t * (size_t) wide + (size_t) i] +=
                    y[(size_t) t * (size_t) wide + (size_t) i] * se_gate[i];
                all[(size_t) t * (size_t) tall + (size_t) l * (size_t) wide + (size_t) i] =
                    x[(size_t) t * (size_t) wide + (size_t) i];
            }
        }
    }

    cl_over_time(&v->all, all, T, tall, tall, tall, 1, 1, tall_b, tall, room);
#endif  // ORE_DESKTOP_X86

    double * squares = sum + tall;
    for (int t = 0; t < T; ++t) {
        for (int i = 0; i < tall; ++i) {
            const double q = (double) tall_b[(size_t) t * (size_t) tall + (size_t) i];
            sum[i]     += q;
            squares[i] += q * q;
        }
    }
    for (int t = 0; t < T; ++t) {
        float * q = room + (size_t) t * (size_t) (3 * tall);
        memcpy(q, tall_b + (size_t) t * (size_t) tall, (size_t) tall * sizeof(float));
        for (int i = 0; i < tall; ++i) {
            q[tall + i] = (float) (sum[i] / (double) T);
            double var  = (squares[i] - sum[i] * sum[i] / (double) T) / (double) (T - 1);
            if (!(var > 0.0)) var = 0.0;
            q[2 * tall + i] = (float) sqrt(var + 1e-7);
        }
    }
#if ORE_DESKTOP_X86
    cl_multiply_k(c->k, T, sq, 3 * tall, room, 3 * tall, v->w1, few_t, sq, 1);
    c->k->tanh_bias(few_t, v->b1, T, sq);
    cl_multiply_k(c->k, T, tall, sq, few_t, sq, v->w2, weight, tall, 1);
#else  // ORE_DESKTOP_X86
    cl_multiply(T, sq, 3 * tall, room, 3 * tall, v->w1, few_t, sq, 1);
    cl_add_bias(few_t, v->b1, T, sq, 1);
    cl_multiply(T, tall, sq, few_t, sq, v->w2, weight, tall, 1);
#endif  // ORE_DESKTOP_X86
    cl_add_bias(weight, v->b2, T, tall, 0);

    float * both = room;
    for (int i = 0; i < tall; ++i) {
        float top = -1e30f;
        for (int t = 0; t < T; ++t) {
            const float wv = weight[(size_t) t * (size_t) tall + (size_t) i];
            if (wv > top) top = wv;
        }
        double total = 0.0, m = 0.0, q = 0.0;
        for (int t = 0; t < T; ++t) {
            const double wv = exp((double) weight[(size_t) t * (size_t) tall + (size_t) i] - (double) top);
            const double a  = (double) tall_b[(size_t) t * (size_t) tall + (size_t) i];
            total += wv;
            m     += wv * a;
            q     += wv * a * a;
        }
        if (!(total > 0.0)) total = 1.0;
        m /= total;
        q = q / total - m * m;
        both[i]        = (float) m;
        both[tall + i] = (float) sqrt(q > 1e-7 ? q : 1e-7);
    }
    for (int i = 0; i < 2 * tall; ++i) both[i] = both[i] * v->scale[i] + v->shift[i];
#if ORE_DESKTOP_X86
    cl_multiply_k(c->k, 1, O, 2 * tall, both, 2 * tall, v->last_w, out_owner, O, 1);
#else  // ORE_DESKTOP_X86
    cl_multiply(1, O, 2 * tall, both, 2 * tall, v->last_w, out_owner, O, 1);
#endif  // ORE_DESKTOP_X86
    for (int i = 0; i < O; ++i) out_owner[i] += v->last_b[i];

    ORE_CLEANER_FREE(vdata);
    ORE_CLEANER_FREE(x);
    ORE_CLEANER_FREE(y);
    ORE_CLEANER_FREE(z);
    ORE_CLEANER_FREE(all);
    ORE_CLEANER_FREE(tall_b);
    ORE_CLEANER_FREE(weight);
    ORE_CLEANER_FREE(room);
    ORE_CLEANER_FREE(mel);
    ORE_CLEANER_FREE(few_t);
    ORE_CLEANER_FREE(sum);
    ORE_CLEANER_FREE(se_sum);
    return ORE_OK;
}

// ---- streaming & whole-take cleaner ----------------------------------------

static inline int cl_aborted(const ore_cleaner_take * t) {
    return t && t->abort_fn && t->abort_fn(t->abort_user) != 0;
}

static int cl_grow_floats(float ** ptr, int * cap, int need, int stride, int exact) {
    if (need <= *cap) return 1;
    int next = need;
    if (!exact && *cap > 0) {
        next = *cap;
        while (next < need) {
            if (next > INT_MAX / 2) {
                next = need;
                break;
            }
            next *= 2;
        }
    }
    if (stride <= 0 || (size_t) next > SIZE_MAX / ((size_t) stride * sizeof(float))) return 0;
    float * p = (float *) ORE_CLEANER_REALLOC(*ptr, (size_t) next * (size_t) stride * sizeof(float));
    if (!p) return 0;
    *ptr = p;
    *cap = next;
    return 1;
}

ore_cleaner_take * ore_cleaner_begin(
    const ore_cleaner * c,
    const float *       owner,
    float               piece_seconds,
    float               after_seconds,
    int                 threads) {
    if (!c || !owner) return NULL;
    if (!isfinite(piece_seconds) || !isfinite(after_seconds)) return NULL;
    if (piece_seconds < 0.0f || after_seconds < 0.0f) return NULL;
    if (piece_seconds > 3600.0f || after_seconds > 3600.0f) return NULL;
    for (int i = 0; i < c->sh.owner_dim; ++i) {
        if (!isfinite(owner[i])) return NULL;
    }

    ore_cleaner_take * t = (ore_cleaner_take *) ORE_CLEANER_CALLOC(1u, sizeof(*t));
    if (!t) return NULL;
    t->c = c;
    if (threads < 1) threads = 1;
    if (threads > CL_MAX_THREADS) threads = CL_MAX_THREADS;
    t->threads     = threads;
    t->gpu_enabled = 1;

    const float frames_per_sec = (float) ORE_CLEANER_SAMPLE_RATE / (float) CL_HOP;
    t->piece                   = (int) (piece_seconds * frames_per_sec);
    if (piece_seconds > 0.0f && t->piece < 1) t->piece = 1;
    t->after = t->piece > 0 ? (int) (after_seconds * frames_per_sec) : 0;

    const size_t bands  = (size_t) c->sh.bands;
    const size_t layers = (size_t) c->sh.layers;
    const size_t hidden = (size_t) c->sh.hidden;
    const size_t width  = (size_t) c->sh.width_dim;

    t->who       = (float *) ORE_CLEANER_MALLOC(width * sizeof(float));
    t->in_seen   = (cl_running *) ORE_CLEANER_CALLOC(bands, sizeof(cl_running));
    t->time_seen = (cl_running *) ORE_CLEANER_CALLOC(layers * bands, sizeof(cl_running));
    t->out_seen  = (cl_running *) ORE_CLEANER_CALLOC(bands, sizeof(cl_running));
    t->state_h   = (float *) ORE_CLEANER_CALLOC(layers * bands * hidden, sizeof(float));
    t->state_c   = (float *) ORE_CLEANER_CALLOC(layers * bands * hidden, sizeof(float));
    if (!t->who || !t->in_seen || !t->time_seen || !t->out_seen || !t->state_h || !t->state_c) {
        ore_cleaner_forget(t);
        return NULL;
    }

    for (int i = 0; i < CL_WIN; ++i) {
        t->win[i] = 0.5f - 0.5f * (float) cos(2.0 * CL_PI * (double) i / (double) CL_WIN);
    }
#if ORE_DESKTOP_X86
    cl_multiply_k(c->k, 1, c->sh.width_dim, c->sh.owner_dim, owner, c->sh.owner_dim, c->owner_w, t->who, c->sh.width_dim, 1);
    for (int i = 0; i < c->sh.width_dim; ++i) t->who[i] += c->owner_b[i];
    if (t->threads > 1) {
        t->pool = ore_pool_new(t->threads);
    }
    return t;
}

void ore_cleaner_forget(ore_cleaner_take * t) {
    if (!t) return;
    ore_pool_free(t->pool);
    ORE_CLEANER_FREE(t->who);
    ORE_CLEANER_FREE(t->sound);
    ORE_CLEANER_FREE(t->re);
    ORE_CLEANER_FREE(t->im);
    ORE_CLEANER_FREE(t->out_buf);
    ORE_CLEANER_FREE(t->in_seen);
    ORE_CLEANER_FREE(t->time_seen);
    ORE_CLEANER_FREE(t->out_seen);
    ORE_CLEANER_FREE(t->state_h);
    ORE_CLEANER_FREE(t->state_c);
    ORE_CLEANER_FREE(t);
}
#else  // ORE_DESKTOP_X86
    cl_multiply(1, c->sh.width_dim, c->sh.owner_dim, owner, c->sh.owner_dim, c->owner_w, t->who, c->sh.width_dim, 1);
    for (int i = 0; i < c->sh.width_dim; ++i) t->who[i] += c->owner_b[i];
#if ORE_CLEANER_METAL
    // While the microphone opens this costs nobody anything. At the first piece
    // it would, and in a short take that is after the key.
    ore_cleaner_metal_prepare(c);
#endif
    return t;
}

void ore_cleaner_forget(ore_cleaner_take * t) {
    if (!t) return;
    ORE_CLEANER_FREE(t->who);
    ORE_CLEANER_FREE(t->sound);
    ORE_CLEANER_FREE(t->re);
    ORE_CLEANER_FREE(t->im);
    ORE_CLEANER_FREE(t->out_buf);
    ORE_CLEANER_FREE(t->in_seen);
    ORE_CLEANER_FREE(t->time_seen);
    ORE_CLEANER_FREE(t->out_seen);
    ORE_CLEANER_FREE(t->state_h);
    ORE_CLEANER_FREE(t->state_c);
    ORE_CLEANER_FREE(t);
}
#endif  // ORE_DESKTOP_X86

int ore_cleaner_heard(const ore_cleaner_take * t) {
    return t ? t->total_n : 0;
}

int ore_cleaner_so_far(const ore_cleaner_take * t, int from, float * out, int n_samples) {
    if (!t || t->failed != ORE_OK || from < 0 || from >= t->out_len || n_samples <= 0) return 0;
    const int n = ORE_MIN(t->out_len - from, n_samples);
    if (out) memcpy(out, t->out_buf + from, (size_t) n * sizeof(float));
    return n;
}

void ore_cleaner_set_abort(ore_cleaner_take * t, int (*callback)(void * user), void * user) {
    if (!t) return;
    t->abort_fn   = callback;
    t->abort_user = user;
}

void ore_cleaner_set_threads(ore_cleaner_take * t, int threads) {
    if (!t) return;
    if (threads < 1) threads = 1;
    if (threads > CL_MAX_THREADS) threads = CL_MAX_THREADS;
    if (threads == t->threads) return;
    t->threads = threads;
#if ORE_DESKTOP_X86
    ore_pool_free(t->pool);
    t->pool = threads > 1 ? ore_pool_new(threads) : NULL;
#endif
}

void ore_cleaner_set_gpu_enabled(ore_cleaner_take * t, int enabled) {
    if (t) t->gpu_enabled = enabled != 0;
}

int ore_cleaner_uses_gpu(const ore_cleaner_take * t) {
    if (!t || !t->gpu_enabled) return 0;
#if ORE_CLEANER_METAL
    return t->used_gpu || ore_cleaner_metal_supported(t->c);
#else
    return 0;
#endif
}

static int cl_listen(ore_cleaner_take * t, int until, int is_finish) {
    if (until <= t->frames) return 1;
    const int need_local = until - t->done;
    if (need_local > t->frame_cap) {
        int next_cap = need_local;
        if (!is_finish && t->frame_cap > 0) {
            next_cap = t->frame_cap;
            while (next_cap < need_local) {
                if (next_cap > INT_MAX / 2) {
                    next_cap = need_local;
                    break;
                }
                next_cap *= 2;
            }
        }
        if ((size_t) next_cap > SIZE_MAX / ((size_t) CL_BINS * sizeof(float))) return 0;
        const size_t bytes = (size_t) next_cap * (size_t) CL_BINS * sizeof(float);
        float *      re    = (float *) ORE_CLEANER_REALLOC(t->re, bytes);
        if (!re) return 0;
        t->re = re;
        float * im = (float *) ORE_CLEANER_REALLOC(t->im, bytes);
        if (!im) return 0;
        t->im        = im;
        t->frame_cap = next_cap;
    }

    if (!t->top_set) {
        // Use the exact samples needed by the first piece when streaming so
        // chunk boundaries never alter the scaling factor.
        int scan_end = t->total_n;
        if (!is_finish && t->piece > 0) {
            const int piece_end = (until - 1) * CL_HOP + CL_WIN / 2 + 1;
            if (piece_end < scan_end) scan_end = piece_end;
        }
        t->top = 1e-6f;
        for (int i = 0; i < scan_end; ++i) {
            const float a = fabsf(t->sound[i - t->sound_base]);
            if (a > t->top) t->top = a;
        }
        t->top_set = 1;
    }

    for (; t->frames < until; ++t->frames) {
        float r[CL_WIN];
        float m[CL_WIN];
        memset(m, 0, sizeof(m));
        for (int i = 0; i < CL_WIN; ++i) {
            int k = t->frames * CL_HOP + i - CL_WIN / 2;
            if (k < 0) k = -k;
            if (k >= t->total_n) k = 2 * (t->total_n - 1) - k;
            if (k < t->sound_base) k = t->sound_base;
            if (k >= t->total_n) k = t->total_n - 1;
            r[i] = t->sound[k - t->sound_base] / t->top * t->win[i];
        }
        cl_fft(r, m, t->c->tw_c, t->c->tw_s, 0);
        const size_t local = (size_t) (t->frames - t->done) * (size_t) CL_BINS;
        memcpy(t->re + local, r, (size_t) CL_BINS * sizeof(float));
        memcpy(t->im + local, m, (size_t) CL_BINS * sizeof(float));
    }

    // Drop consumed input samples beyond one full window behind the next frame.
    if (!is_finish && t->frames * CL_HOP > CL_WIN) {
        const int keep_from = t->frames * CL_HOP - CL_WIN;
        if (keep_from > t->sound_base) {
            const int drop = keep_from - t->sound_base;
            if (drop < t->sound_len) {
                memmove(t->sound, t->sound + drop, (size_t) (t->sound_len - drop) * sizeof(float));
                t->sound_len  -= drop;
                t->sound_base += drop;
            }
        }
    }
    return 1;
}

static void cl_synth_frame(
    ore_cleaner_take * t,
    const float *      re_frame,
    const float *      im_frame,
    float *            direct_out,
    int                direct_cap) {
    float r[CL_WIN];
    float m[CL_WIN];
    memcpy(r, re_frame, (size_t) CL_BINS * sizeof(float));
    memcpy(m, im_frame, (size_t) CL_BINS * sizeof(float));
    m[0]          = 0.0f;
    m[CL_WIN / 2] = 0.0f;
    for (int i = 1; i < CL_WIN / 2; ++i) {
        r[CL_WIN - i] = r[i];
        m[CL_WIN - i] = -m[i];
    }
    cl_fft(r, m, t->c->tw_c, t->c->tw_s, 1);

    const float inv_win = 1.0f / (float) CL_WIN;
    for (int i = 0; i < CL_WIN; ++i) {
        t->ola_sum[i] += r[i] * inv_win * t->win[i];
        t->ola_w[i]   += t->win[i] * t->win[i];
    }

    for (int i = 0; i < CL_HOP; ++i) {
        const int pos = t->ola_frame * CL_HOP + i;
        if (pos >= CL_WIN / 2) {
            const int   out_idx = pos - CL_WIN / 2;
            const float w       = t->ola_w[i] > 1e-11f ? t->ola_w[i] : 1.0f;
            const float sample  = t->ola_sum[i] / w * t->top;
            if (direct_out) {
                if (out_idx < direct_cap) direct_out[out_idx] = sample;
            } else if (out_idx < t->out_cap) {
                t->out_buf[out_idx] = sample;
                if (out_idx + 1 > t->out_len) t->out_len = out_idx + 1;
            }
        }
    }

    memmove(t->ola_sum, t->ola_sum + CL_HOP, (size_t) (CL_WIN - CL_HOP) * sizeof(float));
    memmove(t->ola_w, t->ola_w + CL_HOP, (size_t) (CL_WIN - CL_HOP) * sizeof(float));
    memset(t->ola_sum + (CL_WIN - CL_HOP), 0, (size_t) CL_HOP * sizeof(float));
    memset(t->ola_w + (CL_WIN - CL_HOP), 0, (size_t) CL_HOP * sizeof(float));
    t->ola_frame += 1;
}

#if ORE_DESKTOP_X86
typedef struct {
    const ore_cleaner * c;
    ore_cleaner_take *  t;
    const float *       re;
    const float *       im;
    float *             x;
    const int *         band_off;
    int                 T;
    int                 keep;
    uint8_t *           thr_mem;
    size_t              thr_stride;
} cl_band_in_ctx;

static void cl_band_in_job(void * arg, int k0, int k1, int thr) {
    cl_band_in_ctx *    ctx   = (cl_band_in_ctx *) arg;
    const ore_cleaner * c     = ctx->c;
    const int           bands = c->sh.bands;
    const int           W     = c->sh.width_dim;
    const int           T     = ctx->T;
    const int           keep  = ctx->keep;
    uint8_t *           base  = ctx->thr_mem + (size_t) thr * ctx->thr_stride;
    float *             a_t   = (float *) base;
    float *             b_t   = (float *) (base + cl_align64((size_t) CL_ROW_TILE * (size_t) (2 * c->max_width) * sizeof(float)));

    for (int k = k0; k < k1; ++k) {
        const int    at = ctx->band_off[k];
        const int    w  = c->width[k];
        const int    w2 = 2 * w;
        double       m = 0.0, v = 0.0, km = 0.0, kv = 0.0;
        for (int s = 0; s < T; ++s) {
            if (s == keep) {
                km = m;
                kv = v;
            }
            const float * rp = ctx->re + (size_t) s * (size_t) CL_BINS + (size_t) at;
            const float * ip = ctx->im + (size_t) s * (size_t) CL_BINS + (size_t) at;
            for (int i = 0; i < w; ++i) {
                const double rv = (double) rp[i];
                m += rv;
                v += rv * rv;
            }
            for (int i = 0; i < w; ++i) {
                const double iv = (double) ip[i];
                m += iv;
                v += iv * iv;
            }
        }
        if (keep >= T) {
            km = m;
            kv = v;
        }
        float mean = 0.0f, inv = 1.0f;
        cl_scale_of(ctx->t->in_seen + k,
                    m, v, (double) ((size_t) T * (size_t) w2),
                    km, kv, (double) ((size_t) keep * (size_t) w2),
                    &mean, &inv);
        const float * sc = c->in[k].scale;
        const float * sh = c->in[k].shift;
        const float * bi = c->in[k].b;
        const float * wh = ctx->t->who;
        for (int s0 = 0; s0 < T; s0 += CL_ROW_TILE) {
            const int ns = ORE_MIN(CL_ROW_TILE, T - s0);
            for (int s = 0; s < ns; ++s) {
                const float * rp = ctx->re + (size_t) (s0 + s) * (size_t) CL_BINS + (size_t) at;
                const float * ip = ctx->im + (size_t) (s0 + s) * (size_t) CL_BINS + (size_t) at;
                float *       ap = a_t + (size_t) s * (size_t) w2;
                for (int i = 0; i < w; ++i) ap[i] = (rp[i] - mean) * inv * sc[i] + sh[i];
                for (int i = 0; i < w; ++i) ap[w + i] = (ip[i] - mean) * inv * sc[w + i] + sh[w + i];
            }
            cl_multiply_k(c->k, ns, W, w2, a_t, w2, c->in[k].w, b_t, W, 1);
            for (int s = 0; s < ns; ++s) {
                float *       xp = ctx->x + ((size_t) (s0 + s) * (size_t) bands + (size_t) k) * (size_t) W;
                const float * bp = b_t + (size_t) s * (size_t) W;
                for (int i = 0; i < W; ++i) xp[i] = (bp[i] + bi[i]) * wh[i];
            }
        }
    }
}

typedef struct {
    const float * src;
    float *       dst;
    int           T;
    int           bands;
    int           W;
    int           to_bt;
} cl_transpose_ctx;

static void cl_transpose_job(void * arg, int s0, int s1, int thr) {
    (void) thr;
    cl_transpose_ctx * ctx   = (cl_transpose_ctx *) arg;
    const int          T     = ctx->T;
    const int          bands = ctx->bands;
    const int          W     = ctx->W;
    const size_t       wb    = (size_t) W * sizeof(float);
    if (ctx->to_bt) {
        for (int s = s0; s < s1; ++s) {
            for (int k = 0; k < bands; ++k) {
                memcpy(ctx->dst + ((size_t) k * (size_t) T + (size_t) s) * (size_t) W,
                       ctx->src + ((size_t) s * (size_t) bands + (size_t) k) * (size_t) W,
                       wb);
            }
        }
    } else {
        for (int s = s0; s < s1; ++s) {
            for (int k = 0; k < bands; ++k) {
                memcpy(ctx->dst + ((size_t) s * (size_t) bands + (size_t) k) * (size_t) W,
                       ctx->src + ((size_t) k * (size_t) T + (size_t) s) * (size_t) W,
                       wb);
            }
        }
    }
}

typedef struct {
    const ore_cleaner * c;
    ore_cleaner_take *  t;
    float *             re;
    float *             im;
    float *             u;
    const int *         band_off;
    int                 T;
    int                 keep;
    int                 a_col;
    int                 b_col;
    uint8_t *           thr_mem;
    size_t              thr_stride;
} cl_band_out_ctx;

static void cl_band_out_job(void * arg, int k0, int k1, int thr) {
    cl_band_out_ctx *   ctx  = (cl_band_out_ctx *) arg;
    const ore_cleaner * c    = ctx->c;
    const int           W    = c->sh.width_dim;
    const int           M    = c->sh.mask;
    const int           T    = ctx->T;
    const int           keep = ctx->keep;

    uint8_t * base   = ctx->thr_mem + (size_t) thr * ctx->thr_stride;
    size_t    off    = 0;
    float *   a_t    = (float *) (base + off); off += cl_align64((size_t) CL_ROW_TILE * (size_t) ctx->a_col * sizeof(float));
    float *   b_t    = (float *) (base + off); off += cl_align64((size_t) CL_ROW_TILE * (size_t) ctx->b_col * sizeof(float));
    float *   ascale = (float *) (base + off); off += cl_align64((size_t) CL_ROW_TILE * sizeof(float));
    uint8_t * aq     = base + off;

    for (int k = k0; k < k1; ++k) {
        const cl_band_out * o  = c->out + k;
        const int           w  = c->width[k];
        const int           at = ctx->band_off[k];
        float *             e  = ctx->u + (size_t) k * (size_t) T * (size_t) W;
        cl_norm_block(o->scale, o->shift, e, T, W, keep, ctx->t->out_seen + k);
        for (int s0 = 0; s0 < keep; s0 += CL_ROW_TILE) {
            const int ns = ORE_MIN(CL_ROW_TILE, keep - s0);
            cl_gemm_maybe_q8(c->k, ns, M, W, e + (size_t) s0 * (size_t) W, W, o->w1, &o->w1_q8, a_t, M, 1, aq, ascale);
            c->k->tanh_bias(a_t, o->b1, ns, M);
            cl_gemm_maybe_q8(c->k, ns, M, M, a_t, M, o->w2, &o->w2_q8, b_t, M, 1, aq, ascale);
            c->k->tanh_bias(b_t, o->b2, ns, M);
            cl_multiply_k(c->k, ns, 4 * w, M, b_t, M, o->w3, a_t, 4 * w, 1);
            cl_add_bias(a_t, o->b3, ns, 4 * w, 0);
            for (int s = 0; s < ns; ++s) {
                const float * q  = a_t + (size_t) s * (size_t) (4 * w);
                float *       rp = ctx->re + (size_t) (s0 + s) * (size_t) CL_BINS + (size_t) at;
                float *       ip = ctx->im + (size_t) (s0 + s) * (size_t) CL_BINS + (size_t) at;
                for (int i = 0; i < w; ++i) {
                    const float mr = q[i] * cl_quick_sigmoid(q[2 * w + i]);
                    const float mi = q[w + i] * cl_quick_sigmoid(q[3 * w + i]);
                    const float p  = rp[i] * mr - ip[i] * mi;
                    const float v  = rp[i] * mi + ip[i] * mr;
                    rp[i]          = p;
                    ip[i]          = v;
                }
            }
        }
    }
}

#endif  // ORE_DESKTOP_X86
static ore_status cl_clean(ore_cleaner_take * t, int keep, int T, float * direct_out, int direct_cap) {
    if (keep <= 0 || T <= 0 || keep > T) return ORE_ERR_INVALID;
    if (cl_aborted(t)) return ORE_ERR_ABORTED;
    const ore_cleaner * c      = t->c;
    const int           bands  = c->sh.bands;
    const int           W      = c->sh.width_dim;
    const int           H      = c->sh.hidden;
    const int           layers = c->sh.layers;
    const int           M      = c->sh.mask;

    if ((size_t) T > SIZE_MAX / (size_t) bands) return ORE_ERR_MEMORY;
    const size_t cells = (size_t) T * (size_t) bands;
    const int    a_col = ORE_MAX(M, 4 * c->max_width);
    const int    b_col = ORE_MAX(W, M);

    if (cells > SIZE_MAX / ((size_t) (2 * H) * sizeof(float))) return ORE_ERR_MEMORY;
    if (cells > SIZE_MAX / ((size_t) W * sizeof(float))) return ORE_ERR_MEMORY;
    if ((size_t) T > SIZE_MAX / ((size_t) a_col * sizeof(float))) return ORE_ERR_MEMORY;
    if ((size_t) T > SIZE_MAX / ((size_t) b_col * sizeof(float))) return ORE_ERR_MEMORY;

    // Reserve output buffer before mutating streaming state if emitting to out_buf.
    if (!direct_out) {
        const int need_out = (t->ola_frame + keep) * CL_HOP - CL_WIN / 2;
        if (need_out > 0 && !cl_grow_floats(&t->out_buf, &t->out_cap, need_out, 1, 0)) {
            return ORE_ERR_MEMORY;
        }
    }

    // When an abort callback is installed, snapshot mutable streaming state so
    // an abort rolls back cleanly and the take can be resumed once abort clears.
    uint8_t *    snap          = NULL;
    const size_t sz_in_seen    = (size_t) bands * sizeof(cl_running);
    const size_t sz_time_seen  = (size_t) layers * (size_t) bands * sizeof(cl_running);
    const size_t sz_out_seen   = (size_t) bands * sizeof(cl_running);
    const size_t sz_state      = (size_t) layers * (size_t) bands * (size_t) H * sizeof(float);
    const size_t sz_spec       = (size_t) keep * (size_t) CL_BINS * sizeof(float);
    if (t->abort_fn) {
        const size_t snap_bytes = sz_in_seen + sz_time_seen + sz_out_seen + 2u * sz_state + 2u * sz_spec;
        snap = (uint8_t *) ORE_CLEANER_MALLOC(snap_bytes);
        if (!snap) return ORE_ERR_MEMORY;
        uint8_t * sp = snap;
        memcpy(sp, t->in_seen,   sz_in_seen);   sp += sz_in_seen;
        memcpy(sp, t->time_seen, sz_time_seen); sp += sz_time_seen;
        memcpy(sp, t->out_seen,  sz_out_seen);  sp += sz_out_seen;
        memcpy(sp, t->state_h,   sz_state);     sp += sz_state;
        memcpy(sp, t->state_c,   sz_state);     sp += sz_state;
        memcpy(sp, t->re,        sz_spec);      sp += sz_spec;
        memcpy(sp, t->im,        sz_spec);
    }

    int gpu_done = 0;
#if ORE_CLEANER_METAL
    if (t->gpu_enabled && ore_cleaner_metal_supported(c)) {
        const int g_rc = ore_cleaner_metal_clean(t, keep, T);
        if (g_rc == 1) {
            t->used_gpu = 1;
            gpu_done    = 1;
        } else if (g_rc == 0) {
            if (snap) {
                const uint8_t * sp = snap;
                memcpy(t->in_seen,   sp, sz_in_seen);   sp += sz_in_seen;
                memcpy(t->time_seen, sp, sz_time_seen); sp += sz_time_seen;
                memcpy(t->out_seen,  sp, sz_out_seen);  sp += sz_out_seen;
                memcpy(t->state_h,   sp, sz_state);     sp += sz_state;
                memcpy(t->state_c,   sp, sz_state);     sp += sz_state;
                memcpy(t->re,        sp, sz_spec);      sp += sz_spec;
                memcpy(t->im,        sp, sz_spec);
                ORE_CLEANER_FREE(snap);
            }
            return ORE_ERR_ABORTED;
        }
    }
#endif

    float * re = t->re;
    float * im = t->im;

    if (!gpu_done) {
#if ORE_DESKTOP_X86
        const int    nthr      = t->pool ? ore_pool_threads(t->pool) : 1;
        const int    b_max     = ORE_MAX(bands, CL_ACROSS_CHUNK);
        const int    tile_rows = ORE_MAX(CL_ROW_TILE, b_max);
        const int    max_k     = ORE_MAX(W, ORE_MAX(2 * H, M));
        const size_t in_bytes  = cl_align64((size_t) CL_ROW_TILE * (size_t) (2 * c->max_width) * sizeof(float))
                               + cl_align64((size_t) CL_ROW_TILE * (size_t) W * sizeof(float));
        const size_t rnn_bytes = cl_align64((size_t) b_max * (size_t) H * sizeof(float)) * 2u
                               + cl_align64((size_t) tile_rows * (size_t) W * sizeof(float))
                               + cl_align64((size_t) tile_rows * (size_t) (4 * H) * sizeof(float))
                               + cl_align64((size_t) tile_rows * sizeof(float))
                               + cl_align64((size_t) tile_rows * (size_t) max_k);
        const size_t out_bytes = cl_align64((size_t) CL_ROW_TILE * (size_t) a_col * sizeof(float))
                               + cl_align64((size_t) CL_ROW_TILE * (size_t) b_col * sizeof(float))
                               + cl_align64((size_t) CL_ROW_TILE * sizeof(float))
                               + cl_align64((size_t) CL_ROW_TILE * (size_t) max_k);
        size_t thr_stride = in_bytes;
        if (rnn_bytes > thr_stride) thr_stride = rnn_bytes;
        if (out_bytes > thr_stride) thr_stride = out_bytes;

        float *   x       = (float *) ORE_CLEANER_MALLOC(cells * (size_t) W * sizeof(float));
        float *   z       = (float *) ORE_CLEANER_MALLOC(cells * (size_t) W * sizeof(float));
        float *   u       = (float *) ORE_CLEANER_MALLOC(cells * (size_t) W * sizeof(float));
        float *   y       = (float *) ORE_CLEANER_MALLOC(cells * (size_t) (2 * H) * sizeof(float));
        uint8_t * thr_mem = (uint8_t *) ORE_CLEANER_MALLOC((size_t) nthr * thr_stride);

        ore_status st = (x && z && u && y && thr_mem) ? ORE_OK : ORE_ERR_MEMORY;

        int band_off[CL_MAX_BANDS];
        for (int k = 0, at = 0; k < bands; at += c->width[k++]) band_off[k] = at;

        if (st == ORE_OK) {
            cl_band_in_ctx ictx = { c, t, re, im, x, band_off, T, keep, thr_mem, thr_stride };
            ore_parallel_for(t->pool, bands, 1, cl_band_in_job, &ictx);
        }

        const int tgrain = T >= 4 * nthr ? (T + 4 * nthr - 1) / (4 * nthr) : 1;
        for (int l = 0; st == ORE_OK && l < layers; ++l) {
            if (cl_aborted(t)) { st = ORE_ERR_ABORTED; break; }
            const size_t st_off = (size_t) l * (size_t) bands * (size_t) H;
            if (!cl_rnn(
                    c->k, t->pool, c->time + l, W, H, x, T, bands, z, y, keep,
                    t->time_seen + (size_t) l * (size_t) bands,
                    t->state_h + st_off, t->state_c + st_off,
                    thr_mem, thr_stride, b_max, tile_rows, max_k)) {
                st = ORE_ERR_MEMORY;
                break;
            }
            if (cl_aborted(t)) { st = ORE_ERR_ABORTED; break; }
            cl_transpose_ctx tr1 = { x, u, T, bands, W, 1 };
            ore_parallel_for(t->pool, T, tgrain, cl_transpose_job, &tr1);

            if (!cl_rnn(
                    c->k, t->pool, c->across + l, W, H, u, bands, T, z, y, bands,
                    NULL, NULL, NULL,
                    thr_mem, thr_stride, b_max, tile_rows, max_k)) {
                st = ORE_ERR_MEMORY;
                break;
            }
            if (l + 1 < layers) {
                cl_transpose_ctx tr2 = { u, x, T, bands, W, 0 };
                ore_parallel_for(t->pool, T, tgrain, cl_transpose_job, &tr2);
            }
        }

        if (st == ORE_OK) {
            if (cl_aborted(t)) {
                st = ORE_ERR_ABORTED;
            } else {
                cl_band_out_ctx octx = { c, t, re, im, u, band_off, T, keep, a_col, b_col, thr_mem, thr_stride };
                ore_parallel_for(t->pool, bands, 1, cl_band_out_job, &octx);
            }
        }

        ORE_CLEANER_FREE(x);
        ORE_CLEANER_FREE(z);
        ORE_CLEANER_FREE(u);
        ORE_CLEANER_FREE(y);
        ORE_CLEANER_FREE(thr_mem);
#else  // ORE_DESKTOP_X86
        const ore_cleaner * cpu_c = c;
#if ORE_CLEANER_METAL
        ore_cleaner tmp_sep;
        float *     tmp_sep_data = NULL;
        if (!c->data && c->sep_raw) {
            memset(&tmp_sep, 0, sizeof(tmp_sep));
            tmp_sep.sh        = c->sh;
            tmp_sep.max_width = c->max_width;
            memcpy(tmp_sep.width, c->width, sizeof(tmp_sep.width));
            tmp_sep_data = (float *) ORE_CLEANER_MALLOC(c->sep_floats * sizeof(float));
            if (!tmp_sep_data) return ORE_ERR_MEMORY;
            cl_reader sr;
            memset(&sr, 0, sizeof(sr));
            sr.at    = c->sep_raw;
            sr.end   = c->sep_raw + c->sep_bytes;
            sr.to    = tmp_sep_data;
            sr.left  = c->sep_floats;
            sr.small = c->sep_small;
            cl_walk_separator(&tmp_sep, &sr);
            if (sr.bad || sr.left != 0u || sr.at != sr.end) {
                ORE_CLEANER_FREE(tmp_sep_data);
                return ORE_ERR_INVALID;
            }
            cpu_c = &tmp_sep;
        }
#endif
        float * x = (float *) ORE_CLEANER_MALLOC(cells * (size_t) W * sizeof(float));
        float * z = (float *) ORE_CLEANER_MALLOC(cells * (size_t) W * sizeof(float));
        float * u = (float *) ORE_CLEANER_MALLOC(cells * (size_t) W * sizeof(float));
        float * y = (float *) ORE_CLEANER_MALLOC(cells * (size_t) (2 * H) * sizeof(float));
        float * a = (float *) ORE_CLEANER_MALLOC((size_t) T * (size_t) a_col * sizeof(float));
        float * b = (float *) ORE_CLEANER_MALLOC((size_t) T * (size_t) b_col * sizeof(float));

        ore_status st = (x && z && u && y && a && b) ? ORE_OK : ORE_ERR_MEMORY;

        for (int k = 0, at = 0; st == ORE_OK && k < bands; at += cpu_c->width[k++]) {
            const int w = cpu_c->width[k];
            for (int s = 0; s < T; ++s) {
                for (int i = 0; i < w; ++i) {
                    a[(size_t) s * (size_t) (2 * w) + (size_t) i]             = re[(size_t) s * (size_t) CL_BINS + (size_t) (at + i)];
                    a[(size_t) s * (size_t) (2 * w) + (size_t) w + (size_t) i] = im[(size_t) s * (size_t) CL_BINS + (size_t) (at + i)];
                }
            }
            cl_norm_block(cpu_c->in[k].scale, cpu_c->in[k].shift, a, T, 2 * w, keep, t->in_seen + k);
            cl_multiply(T, W, 2 * w, a, 2 * w, cpu_c->in[k].w, b, W, 1);
            for (int s = 0; s < T; ++s) {
                for (int i = 0; i < W; ++i) {
                    x[((size_t) s * (size_t) bands + (size_t) k) * (size_t) W + (size_t) i] =
                        (b[(size_t) s * (size_t) W + (size_t) i] + cpu_c->in[k].b[i]) * t->who[i];
                }
            }
        }

        for (int l = 0; st == ORE_OK && l < layers; ++l) {
            if (cl_aborted(t)) { st = ORE_ERR_ABORTED; break; }
            const size_t st_off = (size_t) l * (size_t) bands * (size_t) H;
            if (!cl_rnn(
                    cpu_c->time + l, W, H, x, T, bands, z, y, t->threads, keep,
                    t->time_seen + (size_t) l * (size_t) bands,
                    t->state_h + st_off, t->state_c + st_off)) {
                st = ORE_ERR_MEMORY;
                break;
            }
            if (cl_aborted(t)) { st = ORE_ERR_ABORTED; break; }
            for (int s = 0; s < T; ++s) {
                for (int k = 0; k < bands; ++k) {
                    memcpy(
                        u + ((size_t) k * (size_t) T + (size_t) s) * (size_t) W,
                        x + ((size_t) s * (size_t) bands + (size_t) k) * (size_t) W,
                        (size_t) W * sizeof(float));
                }
            }
            if (!cl_rnn(cpu_c->across + l, W, H, u, bands, T, z, y, t->threads, bands, NULL, NULL, NULL)) {
                st = ORE_ERR_MEMORY;
                break;
            }
            if (l + 1 < layers) {
                for (int s = 0; s < T; ++s) {
                    for (int k = 0; k < bands; ++k) {
                        memcpy(
                            x + ((size_t) s * (size_t) bands + (size_t) k) * (size_t) W,
                            u + ((size_t) k * (size_t) T + (size_t) s) * (size_t) W,
                            (size_t) W * sizeof(float));
                    }
                }
            }
        }

        for (int k = 0, at = 0; st == ORE_OK && k < bands; at += cpu_c->width[k++]) {
            if (cl_aborted(t)) { st = ORE_ERR_ABORTED; break; }
            const cl_band_out * o = cpu_c->out + k;
            const int           w = cpu_c->width[k];
            float *             e = z;
            memcpy(e, u + (size_t) k * (size_t) T * (size_t) W, (size_t) T * (size_t) W * sizeof(float));
            cl_norm_block(o->scale, o->shift, e, T, W, keep, t->out_seen + k);
            cl_multiply(keep, M, W, e, W, o->w1, a, M, 1);
            cl_add_bias(a, o->b1, keep, M, 1);
            cl_multiply(keep, M, M, a, M, o->w2, b, M, 1);
            cl_add_bias(b, o->b2, keep, M, 1);
            cl_multiply(keep, 4 * w, M, b, M, o->w3, a, 4 * w, 1);
            cl_add_bias(a, o->b3, keep, 4 * w, 0);
            for (int s = 0; s < keep; ++s) {
                const float * q = a + (size_t) s * (size_t) (4 * w);
                for (int i = 0; i < w; ++i) {
                    const float mr = q[i] * cl_quick_sigmoid(q[2 * w + i]);
                    const float mi = q[w + i] * cl_quick_sigmoid(q[3 * w + i]);
                    float *     r  = re + (size_t) s * (size_t) CL_BINS + (size_t) (at + i);
                    float *     m  = im + (size_t) s * (size_t) CL_BINS + (size_t) (at + i);
                    const float p  = *r * mr - *m * mi;
                    const float v  = *r * mi + *m * mr;
                    *r             = p;
                    *m             = v;
                }
            }
        }

        ORE_CLEANER_FREE(x);
        ORE_CLEANER_FREE(z);
        ORE_CLEANER_FREE(u);
        ORE_CLEANER_FREE(y);
        ORE_CLEANER_FREE(a);
        ORE_CLEANER_FREE(b);
#if ORE_CLEANER_METAL
        ORE_CLEANER_FREE(tmp_sep_data);
#endif
#endif  // ORE_DESKTOP_X86
        if (st != ORE_OK) {
            if (snap) {
                if (st == ORE_ERR_ABORTED) {
                    const uint8_t * sp = snap;
                    memcpy(t->in_seen,   sp, sz_in_seen);   sp += sz_in_seen;
                    memcpy(t->time_seen, sp, sz_time_seen); sp += sz_time_seen;
                    memcpy(t->out_seen,  sp, sz_out_seen);  sp += sz_out_seen;
                    memcpy(t->state_h,   sp, sz_state);     sp += sz_state;
                    memcpy(t->state_c,   sp, sz_state);     sp += sz_state;
                    memcpy(t->re,        sp, sz_spec);      sp += sz_spec;
                    memcpy(t->im,        sp, sz_spec);
                }
                ORE_CLEANER_FREE(snap);
            }
            return st;
        }
    }
    ORE_CLEANER_FREE(snap);

    for (int s = 0; s < keep; ++s) {
        cl_synth_frame(t, re + (size_t) s * (size_t) CL_BINS, im + (size_t) s * (size_t) CL_BINS, direct_out, direct_cap);
    }
    const int rem = t->frames - (t->done + keep);
    if (rem > 0) {
        memmove(t->re, t->re + (size_t) keep * (size_t) CL_BINS, (size_t) rem * (size_t) CL_BINS * sizeof(float));
        memmove(t->im, t->im + (size_t) keep * (size_t) CL_BINS, (size_t) rem * (size_t) CL_BINS * sizeof(float));
    }
    t->done += keep;
    return ORE_OK;
}

ore_status ore_cleaner_hear(ore_cleaner_take * t, const float * sound, int n_samples) {
    if (!t || t->finished || n_samples < 0) return ORE_ERR_INVALID;
    if (t->failed != ORE_OK) return t->failed;
    if (n_samples > 0) {
        if (!sound) return ORE_ERR_INVALID;
        if (n_samples > CL_MAX_TAKE - t->total_n) {
            t->failed = ORE_ERR_INVALID;
            return ORE_ERR_INVALID;
        }
        for (int i = 0; i < n_samples; ++i) {
            if (!isfinite(sound[i])) {
                t->failed = ORE_ERR_INVALID;
                return ORE_ERR_INVALID;
            }
        }

        if (!cl_grow_floats(&t->sound, &t->sound_cap, t->sound_len + n_samples, 1, 0)) {
            t->failed = ORE_ERR_MEMORY;
            return ORE_ERR_MEMORY;
        }
        memcpy(t->sound + t->sound_len, sound, (size_t) n_samples * sizeof(float));
        t->sound_len += n_samples;
        t->total_n   += n_samples;
    }

    while (t->piece > 0 && t->total_n >= CL_WIN) {
        const int T     = t->piece + t->after;
        const int until = t->done + T;
        if ((int64_t) (until - 1) * (int64_t) CL_HOP + (int64_t) (CL_WIN / 2) > (int64_t) (t->total_n - 1)) {
            break;
        }
        if (!cl_listen(t, until, 0)) {
            t->failed = ORE_ERR_MEMORY;
            return ORE_ERR_MEMORY;
        }
        const ore_status cst = cl_clean(t, t->piece, T, NULL, 0);
        if (cst != ORE_OK) {
            // Abort rolls back cl_clean state cleanly so clearing abort lets
            // the caller resume without losing previously cleaned audio.
            if (cst != ORE_ERR_ABORTED) t->failed = cst;
            return cst;
        }
    }
    return ORE_OK;
}

ore_status ore_cleaner_finish(ore_cleaner_take * t, float * out) {
    if (!t || !out || t->finished) return ORE_ERR_INVALID;
    t->finished = 1;
    if (t->failed != ORE_OK) return t->failed;
    const int n = t->total_n;
    if (n < ORE_CLEANER_MIN_SAMPLES) return ORE_ERR_INVALID;

    // Drain any full streaming pieces deferred by a prior resumed abort so
    // piece boundaries stay identical to an uninterrupted streaming take.
    while (t->piece > 0 && t->total_n >= CL_WIN) {
        const int piece_T = t->piece + t->after;
        const int until   = t->done + piece_T;
        if ((int64_t) (until - 1) * (int64_t) CL_HOP + (int64_t) (CL_WIN / 2) > (int64_t) (t->total_n - 1)) {
            break;
        }
        if (!cl_listen(t, until, 0)) {
            t->failed = ORE_ERR_MEMORY;
            return ORE_ERR_MEMORY;
        }
        const ore_status cst = cl_clean(t, t->piece, piece_T, NULL, 0);
        if (cst != ORE_OK) {
            t->failed = cst;
            return cst;
        }
    }

    const int T = n / CL_HOP + 1;
    if (t->out_len > 0) {
        memcpy(out, t->out_buf, (size_t) ORE_MIN(t->out_len, n) * sizeof(float));
    }
    if (!cl_listen(t, T, 1)) {
        t->failed = ORE_ERR_MEMORY;
        return ORE_ERR_MEMORY;
    }
    if (T > t->done) {
        const ore_status cst = cl_clean(t, T - t->done, T - t->done, out, n);
        if (cst != ORE_OK) {
            t->failed = cst;
            return cst;
        }
    }
    for (int i = 0; i < CL_WIN - CL_HOP; ++i) {
        const int pos = t->ola_frame * CL_HOP + i;
        if (pos >= CL_WIN / 2) {
            const int out_idx = pos - CL_WIN / 2;
            if (out_idx < n) {
                const float w = t->ola_w[i] > 1e-11f ? t->ola_w[i] : 1.0f;
                out[out_idx]  = t->ola_sum[i] / w * t->top;
            }
        }
    }
    return ORE_OK;
}

ore_status ore_cleaner_run(
    const ore_cleaner * c,
    const float *       sound,
    int                 n_samples,
    const float *       owner,
    float *             out,
    int                 threads) {
    if (!c || !sound || !owner || !out || n_samples < ORE_CLEANER_MIN_SAMPLES) {
        return ORE_ERR_INVALID;
    }
    ore_cleaner_take * t = ore_cleaner_begin(c, owner, 0.0f, 0.0f, threads);
    if (!t) return ORE_ERR_MEMORY;
    ore_status st = ore_cleaner_hear(t, sound, n_samples);
    if (st == ORE_OK) st = ore_cleaner_finish(t, out);
    ore_cleaner_forget(t);
    return st;
}
