// ore_eyes_generic.c - Portable plain-C kernels for Intel Macs, x86-64
// Windows/Linux, WebAssembly, and ARMv8 processors without optional extensions.
//
// Right first, quick second:
// - `ore_eyes_ops_generic`: cache-blocked 4x8 FP32 microkernel with [Np/8, K, 8]
//   packed weights, 4-pixel-reusing depthwise conv, and streaming s8_g32 strip
//   dequantization from `.e1` compact caches. Auto-vectorizes cleanly with
//   baseline SSE2 on x86-64 and baseline NEON on ARM64 without extra flags.
// - `ore_eyes_ops_generic_naive`: textbook row-major fallback kept for
//   benchmark comparison against the blocked design.
// - `ore_eyes_x86_ops_pick()`: single clean hook where a separate engineer
//   plugs in fast x86-64 AVX2 / AVX-512 kernels without touching ore_eyes.c.
#include "ore_eyes_internal.h"

#include <string.h>

// ---- Portable s8_g32 -> packed-8 FP32 strip unpacker ------------------------

void ore_eyes_unpack_s8g32_strip_f32_packed8(const uint8_t * src, float * dst, int n_rows, int Kp) {
    // s8_g32 strip layout: for each group g in [0, Kp/32):
    //   uint16_t sc[n_rows] (IEEE binary16)
    //   int8_t   q[16][n_rows * 2]: for kp=0..15, r=0..n_rows-1: 2 int8s for (k=g*32+2*kp, k+1)
    // Output packed-8 layout: for each 8-row sub-strip s in [0, n_rows/8):
    //   dst_sub[k * 8 + r_in_8] for k in [0, Kp).
    const int ng    = Kp / 32;
    const int nsubs = n_rows / 8;
    float     sc_f32[32];

    for (int g = 0; g < ng; ++g) {
        for (int r = 0; r < n_rows; ++r) {
            sc_f32[r] = ore_f16_to_f32(ore_rd16(src + (size_t) r * 2u));
        }
        src += (size_t) n_rows * 2u;
        const int8_t * q = (const int8_t *) src;
        src += (size_t) n_rows * 32u;

        for (int kp = 0; kp < 16; ++kp) {
            const int      k0   = g * 32 + kp * 2;
            const int8_t * qrow = q + (size_t) kp * (size_t) n_rows * 2u;
            for (int s = 0; s < nsubs; ++s) {
                float * d0 = dst + ((size_t) s * (size_t) Kp + (size_t) k0) * 8u;
                float * d1 = d0 + 8;
                const int rbase = s * 8;
                for (int r = 0; r < 8; ++r) {
                    const float sc = sc_f32[rbase + r];
                    d0[r] = (float) qrow[(rbase + r) * 2 + 0] * sc;
                    d1[r] = (float) qrow[(rbase + r) * 2 + 1] * sc;
                }
            }
        }
    }
}

// ---- Blocked 4x8 portable C kernels -----------------------------------------

static void generic_pack_w(const float * src, float * dst, int N, int K) {
    int n = 0;
    for (; n + 8 <= N; n += 8) {
        for (int k = 0; k < K; ++k) {
            for (int r = 0; r < 8; ++r) {
                *dst++ = src[(size_t) (n + r) * (size_t) K + (size_t) k];
            }
        }
    }
    const int rem = N - n;
    if (rem > 0) {
        for (int k = 0; k < K; ++k) {
            for (int r = 0; r < rem; ++r) {
                *dst++ = src[(size_t) (n + r) * (size_t) K + (size_t) k];
            }
            for (int r = rem; r < 8; ++r) {
                *dst++ = 0.0f;
            }
        }
    }
}

static void generic_gemm_strip8(const float * ORE_RESTRICT A, const float * ORE_RESTRICT wp0,
                                const float * ORE_RESTRICT b, float * ORE_RESTRICT Y,
                                int M, int N, int K, int n, int relu,
                                const float * ORE_RESTRICT res_add) {
    const int rem_n = (n + 8 <= N) ? 8 : (N - n);
    int       m     = 0;

    for (; m + 4 <= M; m += 4) {
        const float * a0 = A + (size_t) (m + 0) * (size_t) K;
        const float * a1 = A + (size_t) (m + 1) * (size_t) K;
        const float * a2 = A + (size_t) (m + 2) * (size_t) K;
        const float * a3 = A + (size_t) (m + 3) * (size_t) K;
        float c0[8], c1[8], c2[8], c3[8];
        for (int r = 0; r < 8; ++r) {
            const float bv = b[n + r];
            c0[r] = bv; c1[r] = bv; c2[r] = bv; c3[r] = bv;
        }
        const float * wp = wp0;
        for (int k = 0; k < K; ++k) {
            const float x0 = a0[k], x1 = a1[k], x2 = a2[k], x3 = a3[k];
            for (int r = 0; r < 8; ++r) {
                const float w = wp[r];
                c0[r] += x0 * w;
                c1[r] += x1 * w;
                c2[r] += x2 * w;
                c3[r] += x3 * w;
            }
            wp += 8;
        }
        if (relu) {
            for (int r = 0; r < 8; ++r) {
                if (c0[r] < 0.0f) c0[r] = 0.0f;
                if (c1[r] < 0.0f) c1[r] = 0.0f;
                if (c2[r] < 0.0f) c2[r] = 0.0f;
                if (c3[r] < 0.0f) c3[r] = 0.0f;
            }
        }
        float * y0 = Y + (size_t) (m + 0) * (size_t) N + n;
        float * y1 = Y + (size_t) (m + 1) * (size_t) N + n;
        float * y2 = Y + (size_t) (m + 2) * (size_t) N + n;
        float * y3 = Y + (size_t) (m + 3) * (size_t) N + n;
        if (res_add) {
            const float * r0 = res_add + (size_t) (m + 0) * (size_t) N + n;
            const float * r1 = res_add + (size_t) (m + 1) * (size_t) N + n;
            const float * r2 = res_add + (size_t) (m + 2) * (size_t) N + n;
            const float * r3 = res_add + (size_t) (m + 3) * (size_t) N + n;
            for (int r = 0; r < rem_n; ++r) {
                y0[r] = c0[r] + r0[r];
                y1[r] = c1[r] + r1[r];
                y2[r] = c2[r] + r2[r];
                y3[r] = c3[r] + r3[r];
            }
        } else {
            for (int r = 0; r < rem_n; ++r) {
                y0[r] = c0[r]; y1[r] = c1[r]; y2[r] = c2[r]; y3[r] = c3[r];
            }
        }
    }

    for (; m < M; ++m) {
        const float * a0 = A + (size_t) m * (size_t) K;
        float c0[8];
        for (int r = 0; r < 8; ++r) c0[r] = b[n + r];
        const float * wp = wp0;
        for (int k = 0; k < K; ++k) {
            const float x0 = a0[k];
            for (int r = 0; r < 8; ++r) c0[r] += x0 * wp[r];
            wp += 8;
        }
        if (relu) {
            for (int r = 0; r < 8; ++r) if (c0[r] < 0.0f) c0[r] = 0.0f;
        }
        float * y0 = Y + (size_t) m * (size_t) N + n;
        if (res_add) {
            const float * r0 = res_add + (size_t) m * (size_t) N + n;
            for (int r = 0; r < rem_n; ++r) y0[r] = c0[r] + r0[r];
        } else {
            for (int r = 0; r < rem_n; ++r) y0[r] = c0[r];
        }
    }
}

static void generic_gemm(const float * A, const float * Wp, const float * b, float * Y,
                         int M, int N, int K, int relu, const float * res_add) {
    const int Np = (N + 7) & ~7;
    for (int n = 0; n < Np; n += 8) {
        generic_gemm_strip8(A, Wp + (size_t) n * (size_t) K, b, Y, M, N, K, n, relu, res_add);
    }
}

static void generic_gemm_s8g32(const float * A, const uint8_t * W_s8g32, const float * b, float * Y,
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
                generic_gemm_strip8(A, scratch_w + (size_t) s * (size_t) Kp * 8u, b, Y,
                                    M, N, K, n + s * 8, relu, res_add);
            }
        }
    }
    if (n < Np) {
        ore_eyes_unpack_s8g32_strip_f32_packed8(wp, scratch_w, 16, Kp);
        for (int s = 0; s < 2; ++s) {
            if (n + s * 8 < N) {
                generic_gemm_strip8(A, scratch_w + (size_t) s * (size_t) Kp * 8u, b, Y,
                                    M, N, K, n + s * 8, relu, res_add);
            }
        }
    }
}

static void generic_dw2(const float * xp, const float * w, const float * b, float * y,
                        int H, int W, int C, int K) {
    const int Wp = W + K - 1;
    if (K == 5) {
        for (int ho = 0; ho < H; ++ho) {
            int wo = 0;
            for (; wo + 4 <= W; wo += 4) {
                float * y0 = y + ((size_t) ho * (size_t) W + (size_t) wo) * (size_t) C;
                float * y1 = y0 + C;
                float * y2 = y1 + C;
                float * y3 = y2 + C;
                memcpy(y0, b, (size_t) C * sizeof(float));
                memcpy(y1, b, (size_t) C * sizeof(float));
                memcpy(y2, b, (size_t) C * sizeof(float));
                memcpy(y3, b, (size_t) C * sizeof(float));
                for (int ki = 0; ki < 5; ++ki) {
                    const float * xr = xp + ((size_t) (ho + ki) * (size_t) Wp + (size_t) wo) * (size_t) C;
                    const float * wr = w + (size_t) (ki * 5) * (size_t) C;
                    for (int kj = 0; kj < 5; ++kj) {
                        const float * wk = wr + (size_t) kj * (size_t) C;
                        const float * x0 = xr + (size_t) (kj + 0) * (size_t) C;
                        const float * x1 = xr + (size_t) (kj + 1) * (size_t) C;
                        const float * x2 = xr + (size_t) (kj + 2) * (size_t) C;
                        const float * x3 = xr + (size_t) (kj + 3) * (size_t) C;
                        for (int c = 0; c < C; ++c) {
                            const float wv = wk[c];
                            y0[c] += x0[c] * wv;
                            y1[c] += x1[c] * wv;
                            y2[c] += x2[c] * wv;
                            y3[c] += x3[c] * wv;
                        }
                    }
                }
            }
            for (; wo < W; ++wo) {
                float * yo = y + ((size_t) ho * (size_t) W + (size_t) wo) * (size_t) C;
                memcpy(yo, b, (size_t) C * sizeof(float));
                for (int ki = 0; ki < 5; ++ki) {
                    for (int kj = 0; kj < 5; ++kj) {
                        const float * xi = xp + ((size_t) (ho + ki) * (size_t) Wp + (size_t) (wo + kj)) * (size_t) C;
                        const float * wk = w + (size_t) (ki * 5 + kj) * (size_t) C;
                        for (int c = 0; c < C; ++c) yo[c] += xi[c] * wk[c];
                    }
                }
            }
        }
        return;
    }
    for (int ho = 0; ho < H; ++ho) {
        for (int wo = 0; wo < W; ++wo) {
            float * yo = y + ((size_t) ho * (size_t) W + (size_t) wo) * (size_t) C;
            memcpy(yo, b, (size_t) C * sizeof(float));
            for (int ki = 0; ki < K; ++ki) {
                for (int kj = 0; kj < K; ++kj) {
                    const float * xi = xp + ((size_t) (ho + ki) * (size_t) Wp + (size_t) (wo + kj)) * (size_t) C;
                    const float * wk = w + ((size_t) ki * (size_t) K + (size_t) kj) * (size_t) C;
                    for (int c = 0; c < C; ++c) yo[c] += xi[c] * wk[c];
                }
            }
        }
    }
}

static void generic_dw2_valid(const float * x, const float * w, const float * b, float * y,
                              int H, int W, int C, int K) {
    (void) H; (void) W;
    const int KK = K * K;
    memcpy(y, b, (size_t) C * sizeof(float));
    for (int k = 0; k < KK; ++k) {
        const float * xi = x + (size_t) k * (size_t) C;
        const float * wk = w + (size_t) k * (size_t) C;
        for (int c = 0; c < C; ++c) y[c] += xi[c] * wk[c];
    }
}

static void generic_dw1_temporal(const float * ring, int t0, int cnt, int produced, int ring_mask,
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
            for (int d = 0; d < D; ++d) yo[d] += xi[d] * wk[d];
        }
    }
}

const ore_eyes_f32_ops ore_eyes_ops_generic = {
    "generic",
    generic_pack_w,
    generic_gemm,
    generic_gemm_s8g32,
    generic_dw2,
    generic_dw2_valid,
    generic_dw1_temporal,
};

// ---- Naive unblocked portable C kernels (design comparison reference) -------

static void naive_pack_w(const float * src, float * dst, int N, int K) {
    memcpy(dst, src, (size_t) N * (size_t) K * sizeof(float));
}

static void naive_gemm(const float * A, const float * W, const float * b, float * Y,
                       int M, int N, int K, int relu, const float * res_add) {
    for (int m = 0; m < M; ++m) {
        const float * am = A + (size_t) m * (size_t) K;
        float *       ym = Y + (size_t) m * (size_t) N;
        for (int n = 0; n < N; ++n) {
            const float * wn  = W + (size_t) n * (size_t) K;
            float         acc = b[n];
            for (int k = 0; k < K; ++k) acc += am[k] * wn[k];
            if (relu && acc < 0.0f) acc = 0.0f;
            if (res_add) acc += res_add[(size_t) m * (size_t) N + (size_t) n];
            ym[n] = acc;
        }
    }
}

static void naive_dw2(const float * xp, const float * w, const float * b, float * y,
                      int H, int W, int C, int K) {
    const int Wp = W + K - 1;
    for (int ho = 0; ho < H; ++ho) {
        for (int wo = 0; wo < W; ++wo) {
            float * yo = y + ((size_t) ho * (size_t) W + (size_t) wo) * (size_t) C;
            for (int c = 0; c < C; ++c) yo[c] = b[c];
            for (int ki = 0; ki < K; ++ki) {
                for (int kj = 0; kj < K; ++kj) {
                    const float * xi = xp + ((size_t) (ho + ki) * (size_t) Wp + (size_t) (wo + kj)) * (size_t) C;
                    const float * wk = w + ((size_t) ki * (size_t) K + (size_t) kj) * (size_t) C;
                    for (int c = 0; c < C; ++c) yo[c] += xi[c] * wk[c];
                }
            }
        }
    }
}

const ore_eyes_f32_ops ore_eyes_ops_generic_naive = {
    "generic_naive",
    naive_pack_w,
    naive_gemm,
    generic_gemm_s8g32,
    naive_dw2,
    generic_dw2_valid,
    generic_dw1_temporal,
};
