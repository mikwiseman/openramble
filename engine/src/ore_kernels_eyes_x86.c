// ore_kernels_eyes_x86.c - Runtime-dispatched x86-64 SSE2 floor and AVX2+FMA kernels
// for ore_eyes (adapted from pieces/bt-x86 with function-level target attributes
// and zero per-file compiler flags).
//
// Plugs directly into `ore_eyes_x86_ops_pick()` using the shared packed-8
// [Np/8, K, 8] FP32 weight layout (zero-malloc unpack from `.e1`).
// - `ore_eyes_ops_x86_sse2`: baseline x86-64 floor (0 AVX instructions).
// - `ore_eyes_ops_x86_avx2`: 6x16 + 4/2/1 FMA microkernel + 16-wide AVX2
//   depthwise convs, annotated with `target("avx2,fma")` and chosen at runtime
//   only after CPUID + XGETBV confirm AVX2 + FMA + OS YMM state saving.
#include "ore_eyes_internal.h"

#if ORE_X86

#include <immintrin.h>
#include <string.h>

static void x86_pack_w_8(const float * src, float * dst, int N, int K) {
    int n = 0;
    for (; n + 8 <= N; n += 8) {
        for (int k = 0; k < K; ++k) {
            for (int r = 0; r < 8; ++r) *dst++ = src[(size_t) (n + r) * (size_t) K + (size_t) k];
        }
    }
    const int rem = N - n;
    if (rem > 0) {
        for (int k = 0; k < K; ++k) {
            for (int r = 0; r < rem; ++r) *dst++ = src[(size_t) (n + r) * (size_t) K + (size_t) k];
            for (int r = rem; r < 8; ++r) *dst++ = 0.0f;
        }
    }
}

// ============================================================================
// Baseline x86-64 SSE2 floor kernels (0 AVX/FMA instructions)
// ============================================================================

static inline void sse2_store8(float * dst, const float * res, __m128 c0, __m128 c1,
                               int rem_n, int relu) {
    if (relu) {
        const __m128 z = _mm_setzero_ps();
        c0 = _mm_max_ps(c0, z);
        c1 = _mm_max_ps(c1, z);
    }
    if (rem_n >= 8) {
        if (res) {
            c0 = _mm_add_ps(c0, _mm_loadu_ps(res));
            c1 = _mm_add_ps(c1, _mm_loadu_ps(res + 4));
        }
        _mm_storeu_ps(dst, c0);
        _mm_storeu_ps(dst + 4, c1);
    } else {
        float tmp[8];
        _mm_storeu_ps(tmp, c0);
        _mm_storeu_ps(tmp + 4, c1);
        for (int r = 0; r < rem_n; ++r) {
            dst[r] = tmp[r] + (res ? res[r] : 0.0f);
        }
    }
}

static void sse2_gemm_strip8(const float * ORE_RESTRICT A, const float * ORE_RESTRICT wp0,
                             const float * ORE_RESTRICT b, float * ORE_RESTRICT Y,
                             int M, int N, int K, int n, int relu,
                             const float * ORE_RESTRICT res_add) {
    const int    rem_n = (n + 8 <= N) ? 8 : (N - n);
    const __m128 b0    = _mm_loadu_ps(b + n);
    const __m128 b1    = _mm_loadu_ps(b + n + 4);
    int          m     = 0;

    for (; m + 4 <= M; m += 4) {
        const float * a0  = A + (size_t) (m + 0) * (size_t) K;
        const float * a1  = A + (size_t) (m + 1) * (size_t) K;
        const float * a2  = A + (size_t) (m + 2) * (size_t) K;
        const float * a3  = A + (size_t) (m + 3) * (size_t) K;
        __m128        c00 = b0, c01 = b1, c10 = b0, c11 = b1;
        __m128        c20 = b0, c21 = b1, c30 = b0, c31 = b1;
        const float * wp  = wp0;
        for (int k = 0; k < K; ++k) {
            const __m128 w0 = _mm_loadu_ps(wp);
            const __m128 w1 = _mm_loadu_ps(wp + 4);
            const __m128 x0 = _mm_set1_ps(a0[k]), x1 = _mm_set1_ps(a1[k]);
            const __m128 x2 = _mm_set1_ps(a2[k]), x3 = _mm_set1_ps(a3[k]);
            c00 = _mm_add_ps(c00, _mm_mul_ps(x0, w0)); c01 = _mm_add_ps(c01, _mm_mul_ps(x0, w1));
            c10 = _mm_add_ps(c10, _mm_mul_ps(x1, w0)); c11 = _mm_add_ps(c11, _mm_mul_ps(x1, w1));
            c20 = _mm_add_ps(c20, _mm_mul_ps(x2, w0)); c21 = _mm_add_ps(c21, _mm_mul_ps(x2, w1));
            c30 = _mm_add_ps(c30, _mm_mul_ps(x3, w0)); c31 = _mm_add_ps(c31, _mm_mul_ps(x3, w1));
            wp += 8;
        }
        sse2_store8(Y + (size_t) (m + 0) * (size_t) N + n, res_add ? res_add + (size_t) (m + 0) * (size_t) N + n : NULL, c00, c01, rem_n, relu);
        sse2_store8(Y + (size_t) (m + 1) * (size_t) N + n, res_add ? res_add + (size_t) (m + 1) * (size_t) N + n : NULL, c10, c11, rem_n, relu);
        sse2_store8(Y + (size_t) (m + 2) * (size_t) N + n, res_add ? res_add + (size_t) (m + 2) * (size_t) N + n : NULL, c20, c21, rem_n, relu);
        sse2_store8(Y + (size_t) (m + 3) * (size_t) N + n, res_add ? res_add + (size_t) (m + 3) * (size_t) N + n : NULL, c30, c31, rem_n, relu);
    }
    for (; m < M; ++m) {
        const float * a0  = A + (size_t) m * (size_t) K;
        __m128        c00 = b0, c01 = b1;
        const float * wp  = wp0;
        for (int k = 0; k < K; ++k) {
            const __m128 x0 = _mm_set1_ps(a0[k]);
            c00 = _mm_add_ps(c00, _mm_mul_ps(x0, _mm_loadu_ps(wp)));
            c01 = _mm_add_ps(c01, _mm_mul_ps(x0, _mm_loadu_ps(wp + 4)));
            wp += 8;
        }
        sse2_store8(Y + (size_t) m * (size_t) N + n, res_add ? res_add + (size_t) m * (size_t) N + n : NULL, c00, c01, rem_n, relu);
    }
}

static void sse2_gemm(const float * A, const float * Wp, const float * b, float * Y,
                      int M, int N, int K, int relu, const float * res_add) {
    const int Np = (N + 7) & ~7;
    for (int n = 0; n < Np; n += 8) {
        sse2_gemm_strip8(A, Wp + (size_t) n * (size_t) K, b, Y, M, N, K, n, relu, res_add);
    }
}

static void sse2_gemm_s8g32(const float * A, const uint8_t * W_s8g32, const float * b, float * Y,
                            int M, int N, int K, int Np, int Kp, int relu, const float * res_add,
                            float * scratch_w) {
    const uint8_t * wp   = W_s8g32;
    const size_t    sb32 = ore_eyes_s8g32_strip_bytes(32, Kp);
    int             n    = 0;
    for (; n + 32 <= Np; n += 32) {
        ore_eyes_unpack_s8g32_strip_f32_packed8(wp, scratch_w, 32, Kp);
        wp += sb32;
        for (int s = 0; s < 4; ++s) {
            if (n + s * 8 < N) {
                sse2_gemm_strip8(A, scratch_w + (size_t) s * (size_t) Kp * 8u, b, Y,
                                 M, N, K, n + s * 8, relu, res_add);
            }
        }
    }
    if (n < Np) {
        ore_eyes_unpack_s8g32_strip_f32_packed8(wp, scratch_w, 16, Kp);
        for (int s = 0; s < 2; ++s) {
            if (n + s * 8 < N) {
                sse2_gemm_strip8(A, scratch_w + (size_t) s * (size_t) Kp * 8u, b, Y,
                                 M, N, K, n + s * 8, relu, res_add);
            }
        }
    }
}

static void sse2_dw2(const float * xp, const float * w, const float * b, float * y,
                     int H, int W, int C, int K) {
    const int Wp = W + K - 1;
    for (int ho = 0; ho < H; ++ho) {
        for (int wo = 0; wo < W; ++wo) {
            float * yo = y + ((size_t) ho * (size_t) W + (size_t) wo) * (size_t) C;
            int     c  = 0;
            for (; c + 8 <= C; c += 8) {
                __m128 s0 = _mm_loadu_ps(b + c);
                __m128 s1 = _mm_loadu_ps(b + c + 4);
                for (int ki = 0; ki < K; ++ki) {
                    const float * xr = xp + ((size_t) (ho + ki) * (size_t) Wp + (size_t) wo) * (size_t) C + c;
                    const float * wr = w + ((size_t) ki * (size_t) K) * (size_t) C + c;
                    for (int kj = 0; kj < K; ++kj) {
                        const float * xs = xr + (size_t) kj * (size_t) C;
                        const float * ws = wr + (size_t) kj * (size_t) C;
                        s0 = _mm_add_ps(s0, _mm_mul_ps(_mm_loadu_ps(xs),     _mm_loadu_ps(ws)));
                        s1 = _mm_add_ps(s1, _mm_mul_ps(_mm_loadu_ps(xs + 4), _mm_loadu_ps(ws + 4)));
                    }
                }
                _mm_storeu_ps(yo + c,     s0);
                _mm_storeu_ps(yo + c + 4, s1);
            }
            for (; c < C; ++c) {
                float s = b[c];
                for (int ki = 0; ki < K; ++ki) {
                    for (int kj = 0; kj < K; ++kj) {
                        s += xp[((size_t) (ho + ki) * (size_t) Wp + (size_t) (wo + kj)) * (size_t) C + c] *
                             w[((size_t) ki * (size_t) K + (size_t) kj) * (size_t) C + c];
                    }
                }
                yo[c] = s;
            }
        }
    }
}

static void sse2_dw2_valid(const float * x, const float * w, const float * b, float * y,
                           int H, int W, int C, int K) {
    (void) H; (void) W;
    const int KK = K * K;
    int       c  = 0;
    for (; c + 8 <= C; c += 8) {
        __m128 s0 = _mm_loadu_ps(b + c), s1 = _mm_loadu_ps(b + c + 4);
        for (int k = 0; k < KK; ++k) {
            const float * xi = x + (size_t) k * (size_t) C + c;
            const float * wk = w + (size_t) k * (size_t) C + c;
            s0 = _mm_add_ps(s0, _mm_mul_ps(_mm_loadu_ps(xi),     _mm_loadu_ps(wk)));
            s1 = _mm_add_ps(s1, _mm_mul_ps(_mm_loadu_ps(xi + 4), _mm_loadu_ps(wk + 4)));
        }
        _mm_storeu_ps(y + c, s0);
        _mm_storeu_ps(y + c + 4, s1);
    }
    for (; c < C; ++c) {
        float s = b[c];
        for (int k = 0; k < KK; ++k) s += x[(size_t) k * (size_t) C + c] * w[(size_t) k * (size_t) C + c];
        y[c] = s;
    }
}

static void sse2_dw1_temporal(const float * ring, int t0, int cnt, int produced, int ring_mask,
                              const float * dw, const float * db, float * y, int D) {
    for (int j = 0; j < cnt; ++j) {
        const int t  = t0 + j;
        float *   yo = y + (size_t) j * (size_t) D;
        memcpy(yo, db, (size_t) D * sizeof(float));
        for (int k = 0; k < 9; ++k) {
            const int tt = t + k - 4;
            if (tt < 0 || tt >= produced) continue;
            const float * xi = ring + (size_t) (tt & ring_mask) * (size_t) D;
            const float * wk = dw + (size_t) k * (size_t) D;
            int           d  = 0;
            for (; d + 4 <= D; d += 4) {
                __m128 v = _mm_loadu_ps(yo + d);
                v        = _mm_add_ps(v, _mm_mul_ps(_mm_loadu_ps(xi + d), _mm_loadu_ps(wk + d)));
                _mm_storeu_ps(yo + d, v);
            }
            for (; d < D; ++d) yo[d] += xi[d] * wk[d];
        }
    }
}

const ore_eyes_f32_ops ore_eyes_ops_x86_sse2 = {
    "x86_sse2",
    x86_pack_w_8,
    sse2_gemm,
    sse2_gemm_s8g32,
    sse2_dw2,
    sse2_dw2_valid,
    sse2_dw1_temporal,
};

// ============================================================================
// AVX2 + FMA hot kernels (function-level target("avx2,fma"), zero per-file flags)
// ============================================================================

#if !defined(_MSC_VER) || defined(__AVX2__)

#if defined(_MSC_VER)
#define ORE_EYES_AVX2
#else
#define ORE_EYES_AVX2 __attribute__((target("avx2,fma")))
#endif

ORE_EYES_AVX2
static inline void avx2_store16_full(float * dst, const float * res, __m256 c0, __m256 c1, int relu) {
    if (relu) {
        const __m256 z = _mm256_setzero_ps();
        c0 = _mm256_max_ps(c0, z);
        c1 = _mm256_max_ps(c1, z);
    }
    if (res) {
        c0 = _mm256_add_ps(c0, _mm256_loadu_ps(res));
        c1 = _mm256_add_ps(c1, _mm256_loadu_ps(res + 8));
    }
    _mm256_storeu_ps(dst, c0);
    _mm256_storeu_ps(dst + 8, c1);
}

ORE_EYES_AVX2
static inline void avx2_store16_partial(float * dst, const float * res, __m256 c0, __m256 c1,
                                        int rem_n, int relu) {
    if (relu) {
        const __m256 z = _mm256_setzero_ps();
        c0 = _mm256_max_ps(c0, z);
        c1 = _mm256_max_ps(c1, z);
    }
    float tmp[16];
    _mm256_storeu_ps(tmp, c0);
    _mm256_storeu_ps(tmp + 8, c1);
    for (int r = 0; r < rem_n; ++r) {
        dst[r] = tmp[r] + (res ? res[r] : 0.0f);
    }
}

#define ORE_AVX2_FMA_ROW(R, C0, C1)                  \
    do {                                             \
        const __m256 va = _mm256_broadcast_ss(a##R + k); \
        C0 = _mm256_fmadd_ps(va, vb0, C0);           \
        C1 = _mm256_fmadd_ps(va, vb1, C1);           \
    } while (0)

ORE_EYES_AVX2
static void avx2_gemm_strip16(const float * ORE_RESTRICT A,
                              const float * ORE_RESTRICT wp0, const float * ORE_RESTRICT wp1,
                              const float * ORE_RESTRICT b, float * ORE_RESTRICT Y,
                              int M, int N, int K, int n, int relu,
                              const float * ORE_RESTRICT res_add) {
    const int    rem_n = (n + 16 <= N) ? 16 : (N - n);
    const __m256 b0    = _mm256_loadu_ps(b + n);
    const __m256 b1    = (wp1 != NULL) ? _mm256_loadu_ps(b + n + 8) : _mm256_setzero_ps();
    int          m     = 0;

    if (rem_n == 16) {
        for (; m + 6 <= M; m += 6) {
            const float * a0  = A + (size_t) (m + 0) * (size_t) K;
            const float * a1  = A + (size_t) (m + 1) * (size_t) K;
            const float * a2  = A + (size_t) (m + 2) * (size_t) K;
            const float * a3  = A + (size_t) (m + 3) * (size_t) K;
            const float * a4  = A + (size_t) (m + 4) * (size_t) K;
            const float * a5  = A + (size_t) (m + 5) * (size_t) K;
            __m256        c00 = b0, c01 = b1, c10 = b0, c11 = b1, c20 = b0, c21 = b1;
            __m256        c30 = b0, c31 = b1, c40 = b0, c41 = b1, c50 = b0, c51 = b1;
            const float * p0  = wp0, * p1 = wp1;
            for (int k = 0; k < K; ++k) {
                const __m256 vb0 = _mm256_loadu_ps(p0);
                const __m256 vb1 = _mm256_loadu_ps(p1);
                ORE_AVX2_FMA_ROW(0, c00, c01); ORE_AVX2_FMA_ROW(1, c10, c11);
                ORE_AVX2_FMA_ROW(2, c20, c21); ORE_AVX2_FMA_ROW(3, c30, c31);
                ORE_AVX2_FMA_ROW(4, c40, c41); ORE_AVX2_FMA_ROW(5, c50, c51);
                p0 += 8; p1 += 8;
            }
            avx2_store16_full(Y + (size_t) (m + 0) * (size_t) N + n, res_add ? res_add + (size_t) (m + 0) * (size_t) N + n : NULL, c00, c01, relu);
            avx2_store16_full(Y + (size_t) (m + 1) * (size_t) N + n, res_add ? res_add + (size_t) (m + 1) * (size_t) N + n : NULL, c10, c11, relu);
            avx2_store16_full(Y + (size_t) (m + 2) * (size_t) N + n, res_add ? res_add + (size_t) (m + 2) * (size_t) N + n : NULL, c20, c21, relu);
            avx2_store16_full(Y + (size_t) (m + 3) * (size_t) N + n, res_add ? res_add + (size_t) (m + 3) * (size_t) N + n : NULL, c30, c31, relu);
            avx2_store16_full(Y + (size_t) (m + 4) * (size_t) N + n, res_add ? res_add + (size_t) (m + 4) * (size_t) N + n : NULL, c40, c41, relu);
            avx2_store16_full(Y + (size_t) (m + 5) * (size_t) N + n, res_add ? res_add + (size_t) (m + 5) * (size_t) N + n : NULL, c50, c51, relu);
        }
        if (m + 4 <= M) {
            const float * a0  = A + (size_t) (m + 0) * (size_t) K;
            const float * a1  = A + (size_t) (m + 1) * (size_t) K;
            const float * a2  = A + (size_t) (m + 2) * (size_t) K;
            const float * a3  = A + (size_t) (m + 3) * (size_t) K;
            __m256        c00 = b0, c01 = b1, c10 = b0, c11 = b1, c20 = b0, c21 = b1, c30 = b0, c31 = b1;
            const float * p0  = wp0, * p1 = wp1;
            for (int k = 0; k < K; ++k) {
                const __m256 vb0 = _mm256_loadu_ps(p0);
                const __m256 vb1 = _mm256_loadu_ps(p1);
                ORE_AVX2_FMA_ROW(0, c00, c01); ORE_AVX2_FMA_ROW(1, c10, c11);
                ORE_AVX2_FMA_ROW(2, c20, c21); ORE_AVX2_FMA_ROW(3, c30, c31);
                p0 += 8; p1 += 8;
            }
            avx2_store16_full(Y + (size_t) (m + 0) * (size_t) N + n, res_add ? res_add + (size_t) (m + 0) * (size_t) N + n : NULL, c00, c01, relu);
            avx2_store16_full(Y + (size_t) (m + 1) * (size_t) N + n, res_add ? res_add + (size_t) (m + 1) * (size_t) N + n : NULL, c10, c11, relu);
            avx2_store16_full(Y + (size_t) (m + 2) * (size_t) N + n, res_add ? res_add + (size_t) (m + 2) * (size_t) N + n : NULL, c20, c21, relu);
            avx2_store16_full(Y + (size_t) (m + 3) * (size_t) N + n, res_add ? res_add + (size_t) (m + 3) * (size_t) N + n : NULL, c30, c31, relu);
            m += 4;
        }
        if (m + 2 <= M) {
            const float * a0  = A + (size_t) (m + 0) * (size_t) K;
            const float * a1  = A + (size_t) (m + 1) * (size_t) K;
            __m256        c00 = b0, c01 = b1, c10 = b0, c11 = b1;
            const float * p0  = wp0, * p1 = wp1;
            for (int k = 0; k < K; ++k) {
                const __m256 vb0 = _mm256_loadu_ps(p0);
                const __m256 vb1 = _mm256_loadu_ps(p1);
                ORE_AVX2_FMA_ROW(0, c00, c01); ORE_AVX2_FMA_ROW(1, c10, c11);
                p0 += 8; p1 += 8;
            }
            avx2_store16_full(Y + (size_t) (m + 0) * (size_t) N + n, res_add ? res_add + (size_t) (m + 0) * (size_t) N + n : NULL, c00, c01, relu);
            avx2_store16_full(Y + (size_t) (m + 1) * (size_t) N + n, res_add ? res_add + (size_t) (m + 1) * (size_t) N + n : NULL, c10, c11, relu);
            m += 2;
        }
        if (m < M) {
            const float * a0  = A + (size_t) m * (size_t) K;
            __m256        c00 = b0, c01 = b1;
            const float * p0  = wp0, * p1 = wp1;
            for (int k = 0; k < K; ++k) {
                const __m256 vb0 = _mm256_loadu_ps(p0);
                const __m256 vb1 = _mm256_loadu_ps(p1);
                ORE_AVX2_FMA_ROW(0, c00, c01);
                p0 += 8; p1 += 8;
            }
            avx2_store16_full(Y + (size_t) m * (size_t) N + n, res_add ? res_add + (size_t) m * (size_t) N + n : NULL, c00, c01, relu);
        }
        return;
    }

    // Partial trailing width (< 16 cols)
    for (; m < M; ++m) {
        const float * a0  = A + (size_t) m * (size_t) K;
        __m256        c00 = b0, c01 = b1;
        const float * p0  = wp0, * p1 = wp1;
        for (int k = 0; k < K; ++k) {
            const __m256 va = _mm256_broadcast_ss(a0 + k);
            c00 = _mm256_fmadd_ps(va, _mm256_loadu_ps(p0), c00);
            p0 += 8;
            if (p1) {
                c01 = _mm256_fmadd_ps(va, _mm256_loadu_ps(p1), c01);
                p1 += 8;
            }
        }
        avx2_store16_partial(Y + (size_t) m * (size_t) N + n, res_add ? res_add + (size_t) m * (size_t) N + n : NULL,
                             c00, c01, rem_n, relu);
    }
}

#undef ORE_AVX2_FMA_ROW

ORE_EYES_AVX2
static void avx2_gemm(const float * A, const float * Wp, const float * b, float * Y,
                      int M, int N, int K, int relu, const float * res_add) {
    const int Np8 = (N + 7) & ~7;
    int       n   = 0;
    for (; n + 16 <= Np8; n += 16) {
        avx2_gemm_strip16(A, Wp + (size_t) n * (size_t) K, Wp + (size_t) (n + 8) * (size_t) K,
                          b, Y, M, N, K, n, relu, res_add);
    }
    if (n < Np8) {
        avx2_gemm_strip16(A, Wp + (size_t) n * (size_t) K, NULL, b, Y, M, N, K, n, relu, res_add);
    }
}

ORE_EYES_AVX2
static void avx2_gemm_s8g32(const float * A, const uint8_t * W_s8g32, const float * b, float * Y,
                            int M, int N, int K, int Np, int Kp, int relu, const float * res_add,
                            float * scratch_w) {
    const uint8_t * wp   = W_s8g32;
    const size_t    sb32 = ore_eyes_s8g32_strip_bytes(32, Kp);
    int             n    = 0;
    for (; n + 32 <= Np; n += 32) {
        ore_eyes_unpack_s8g32_strip_f32_packed8(wp, scratch_w, 32, Kp);
        wp += sb32;
        if (n < N) {
            avx2_gemm_strip16(A, scratch_w + (size_t) 0 * (size_t) Kp * 8u,
                              scratch_w + (size_t) 1 * (size_t) Kp * 8u, b, Y, M, N, K, n, relu, res_add);
        }
        if (n + 16 < N) {
            avx2_gemm_strip16(A, scratch_w + (size_t) 2 * (size_t) Kp * 8u,
                              scratch_w + (size_t) 3 * (size_t) Kp * 8u, b, Y, M, N, K, n + 16, relu, res_add);
        }
    }
    if (n < Np) {
        ore_eyes_unpack_s8g32_strip_f32_packed8(wp, scratch_w, 16, Kp);
        if (n < N) {
            avx2_gemm_strip16(A, scratch_w + (size_t) 0 * (size_t) Kp * 8u,
                              scratch_w + (size_t) 1 * (size_t) Kp * 8u, b, Y, M, N, K, n, relu, res_add);
        }
    }
}

ORE_EYES_AVX2
static void avx2_dw2(const float * xp, const float * w, const float * b, float * y,
                     int H, int W, int C, int K) {
    const int Wp = W + K - 1;
    for (int ho = 0; ho < H; ++ho) {
        for (int wo = 0; wo < W; ++wo) {
            float * yo = y + ((size_t) ho * (size_t) W + (size_t) wo) * (size_t) C;
            int     c  = 0;
            for (; c + 16 <= C; c += 16) {
                __m256 a0 = _mm256_loadu_ps(b + c);
                __m256 a1 = _mm256_loadu_ps(b + c + 8);
                for (int ki = 0; ki < K; ++ki) {
                    const float * xr = xp + ((size_t) (ho + ki) * (size_t) Wp + (size_t) wo) * (size_t) C + c;
                    const float * wr = w + ((size_t) ki * (size_t) K) * (size_t) C + c;
                    for (int kj = 0; kj < K; ++kj) {
                        const float * xs = xr + (size_t) kj * (size_t) C;
                        const float * ws = wr + (size_t) kj * (size_t) C;
                        a0 = _mm256_fmadd_ps(_mm256_loadu_ps(xs),     _mm256_loadu_ps(ws),     a0);
                        a1 = _mm256_fmadd_ps(_mm256_loadu_ps(xs + 8), _mm256_loadu_ps(ws + 8), a1);
                    }
                }
                _mm256_storeu_ps(yo + c,     a0);
                _mm256_storeu_ps(yo + c + 8, a1);
            }
            for (; c + 8 <= C; c += 8) {
                __m256 a0 = _mm256_loadu_ps(b + c);
                for (int ki = 0; ki < K; ++ki) {
                    const float * xr = xp + ((size_t) (ho + ki) * (size_t) Wp + (size_t) wo) * (size_t) C + c;
                    const float * wr = w + ((size_t) ki * (size_t) K) * (size_t) C + c;
                    for (int kj = 0; kj < K; ++kj) {
                        a0 = _mm256_fmadd_ps(_mm256_loadu_ps(xr + (size_t) kj * (size_t) C),
                                             _mm256_loadu_ps(wr + (size_t) kj * (size_t) C), a0);
                    }
                }
                _mm256_storeu_ps(yo + c, a0);
            }
            for (; c < C; ++c) {
                float s = b[c];
                for (int ki = 0; ki < K; ++ki) {
                    for (int kj = 0; kj < K; ++kj) {
                        s += xp[((size_t) (ho + ki) * (size_t) Wp + (size_t) (wo + kj)) * (size_t) C + c] *
                             w[((size_t) ki * (size_t) K + (size_t) kj) * (size_t) C + c];
                    }
                }
                yo[c] = s;
            }
        }
    }
}

ORE_EYES_AVX2
static void avx2_dw2_valid(const float * x, const float * w, const float * b, float * y,
                           int H, int W, int C, int K) {
    (void) H; (void) W;
    const int KK = K * K;
    int       c  = 0;
    for (; c + 16 <= C; c += 16) {
        __m256 a0 = _mm256_loadu_ps(b + c), a1 = _mm256_loadu_ps(b + c + 8);
        for (int k = 0; k < KK; ++k) {
            const float * xi = x + (size_t) k * (size_t) C + c;
            const float * wk = w + (size_t) k * (size_t) C + c;
            a0 = _mm256_fmadd_ps(_mm256_loadu_ps(xi),     _mm256_loadu_ps(wk),     a0);
            a1 = _mm256_fmadd_ps(_mm256_loadu_ps(xi + 8), _mm256_loadu_ps(wk + 8), a1);
        }
        _mm256_storeu_ps(y + c, a0);
        _mm256_storeu_ps(y + c + 8, a1);
    }
    for (; c < C; ++c) {
        float s = b[c];
        for (int k = 0; k < KK; ++k) s += x[(size_t) k * (size_t) C + c] * w[(size_t) k * (size_t) C + c];
        y[c] = s;
    }
}

ORE_EYES_AVX2
static void avx2_dw1_temporal(const float * ring, int t0, int cnt, int produced, int ring_mask,
                              const float * dw, const float * db, float * y, int D) {
    for (int j = 0; j < cnt; ++j) {
        const int t  = t0 + j;
        float *   yo = y + (size_t) j * (size_t) D;
        memcpy(yo, db, (size_t) D * sizeof(float));
        for (int k = 0; k < 9; ++k) {
            const int tt = t + k - 4;
            if (tt < 0 || tt >= produced) continue;
            const float * xi = ring + (size_t) (tt & ring_mask) * (size_t) D;
            const float * wk = dw + (size_t) k * (size_t) D;
            int           d  = 0;
            for (; d + 16 <= D; d += 16) {
                _mm256_storeu_ps(yo + d,     _mm256_fmadd_ps(_mm256_loadu_ps(xi + d),     _mm256_loadu_ps(wk + d),     _mm256_loadu_ps(yo + d)));
                _mm256_storeu_ps(yo + d + 8, _mm256_fmadd_ps(_mm256_loadu_ps(xi + d + 8), _mm256_loadu_ps(wk + d + 8), _mm256_loadu_ps(yo + d + 8)));
            }
            for (; d + 8 <= D; d += 8) {
                _mm256_storeu_ps(yo + d, _mm256_fmadd_ps(_mm256_loadu_ps(xi + d), _mm256_loadu_ps(wk + d), _mm256_loadu_ps(yo + d)));
            }
            for (; d < D; ++d) yo[d] += xi[d] * wk[d];
        }
    }
}

const ore_eyes_f32_ops ore_eyes_ops_x86_avx2 = {
    "x86_avx2",
    x86_pack_w_8,
    avx2_gemm,
    avx2_gemm_s8g32,
    avx2_dw2,
    avx2_dw2_valid,
    avx2_dw1_temporal,
};

#endif  // !defined(_MSC_VER) || defined(__AVX2__)

#endif  // ORE_X86
