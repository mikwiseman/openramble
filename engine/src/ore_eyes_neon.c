// ore_eyes_neon.c - ARM64 NEON kernels for ore_eyes.
//
// Baseline ARMv8.0 NEON FP32 functions carry no extra target attributes.
// FP16 / FHM functions carry ORE_EYES_FP16 (`target("fp16,fp16fml")`) and
// DotProd functions carry ORE_EYES_DOTPROD (`target("dotprod")`) so the whole
// engine compiles cleanly with a single baseline flag set on macOS 14, iOS 17,
// Linux/Android armv8-a, and SwiftPM.
#include "ore_eyes_internal.h"

#if ORE_ARM64

#include <arm_neon.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>

// ============================================================================
// Baseline ARMv8.0 NEON FP32 kernels
// ============================================================================

void ore_eyes_neon_pack_w_f32(const float * src, float * dst, int N, int K) {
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

static void neon_gemm_f32_strip8(const float * A, const float * wp0, const float * b, float * Y,
                                 int M, int N, int K, int n, int relu, const float * res_add) {
    const float32x4_t vzero = vdupq_n_f32(0.0f);
    const float32x4_t b0    = vld1q_f32(b + n);
    const float32x4_t b1    = vld1q_f32(b + n + 4);
    int               m     = 0;

    for (; m + 4 <= M; m += 4) {
        const float * a0  = A + (size_t) (m + 0) * (size_t) K;
        const float * a1  = A + (size_t) (m + 1) * (size_t) K;
        const float * a2  = A + (size_t) (m + 2) * (size_t) K;
        const float * a3  = A + (size_t) (m + 3) * (size_t) K;
        float *       y0  = Y + (size_t) (m + 0) * (size_t) N;
        float *       y1  = Y + (size_t) (m + 1) * (size_t) N;
        float *       y2  = Y + (size_t) (m + 2) * (size_t) N;
        float *       y3  = Y + (size_t) (m + 3) * (size_t) N;
        const float * wp  = wp0;
        float32x4_t   c00 = b0, c01 = b1, c10 = b0, c11 = b1;
        float32x4_t   c20 = b0, c21 = b1, c30 = b0, c31 = b1;
        int           k   = 0;
        for (; k + 4 <= K; k += 4) {
            const float32x4_t va0 = vld1q_f32(a0 + k), va1 = vld1q_f32(a1 + k);
            const float32x4_t va2 = vld1q_f32(a2 + k), va3 = vld1q_f32(a3 + k);
#define ORE_STEP_K(IDX)                                                                         \
    do {                                                                                        \
        const float32x4_t w0 = vld1q_f32(wp), w1 = vld1q_f32(wp + 4);                           \
        wp += 8;                                                                                \
        c00 = vfmaq_laneq_f32(c00, w0, va0, IDX); c01 = vfmaq_laneq_f32(c01, w1, va0, IDX);     \
        c10 = vfmaq_laneq_f32(c10, w0, va1, IDX); c11 = vfmaq_laneq_f32(c11, w1, va1, IDX);     \
        c20 = vfmaq_laneq_f32(c20, w0, va2, IDX); c21 = vfmaq_laneq_f32(c21, w1, va2, IDX);     \
        c30 = vfmaq_laneq_f32(c30, w0, va3, IDX); c31 = vfmaq_laneq_f32(c31, w1, va3, IDX);     \
    } while (0)
            ORE_STEP_K(0); ORE_STEP_K(1); ORE_STEP_K(2); ORE_STEP_K(3);
#undef ORE_STEP_K
        }
        for (; k < K; ++k) {
            const float32x4_t w0 = vld1q_f32(wp), w1 = vld1q_f32(wp + 4);
            wp += 8;
            c00 = vfmaq_n_f32(c00, w0, a0[k]); c01 = vfmaq_n_f32(c01, w1, a0[k]);
            c10 = vfmaq_n_f32(c10, w0, a1[k]); c11 = vfmaq_n_f32(c11, w1, a1[k]);
            c20 = vfmaq_n_f32(c20, w0, a2[k]); c21 = vfmaq_n_f32(c21, w1, a2[k]);
            c30 = vfmaq_n_f32(c30, w0, a3[k]); c31 = vfmaq_n_f32(c31, w1, a3[k]);
        }
        if (relu) {
            c00 = vmaxq_f32(c00, vzero); c01 = vmaxq_f32(c01, vzero);
            c10 = vmaxq_f32(c10, vzero); c11 = vmaxq_f32(c11, vzero);
            c20 = vmaxq_f32(c20, vzero); c21 = vmaxq_f32(c21, vzero);
            c30 = vmaxq_f32(c30, vzero); c31 = vmaxq_f32(c31, vzero);
        }
        if (n + 8 <= N) {
            if (res_add) {
                c00 = vaddq_f32(c00, vld1q_f32(res_add + (size_t) (m + 0) * (size_t) N + n));
                c01 = vaddq_f32(c01, vld1q_f32(res_add + (size_t) (m + 0) * (size_t) N + n + 4));
                c10 = vaddq_f32(c10, vld1q_f32(res_add + (size_t) (m + 1) * (size_t) N + n));
                c11 = vaddq_f32(c11, vld1q_f32(res_add + (size_t) (m + 1) * (size_t) N + n + 4));
                c20 = vaddq_f32(c20, vld1q_f32(res_add + (size_t) (m + 2) * (size_t) N + n));
                c21 = vaddq_f32(c21, vld1q_f32(res_add + (size_t) (m + 2) * (size_t) N + n + 4));
                c30 = vaddq_f32(c30, vld1q_f32(res_add + (size_t) (m + 3) * (size_t) N + n));
                c31 = vaddq_f32(c31, vld1q_f32(res_add + (size_t) (m + 3) * (size_t) N + n + 4));
            }
            vst1q_f32(y0 + n, c00); vst1q_f32(y0 + n + 4, c01);
            vst1q_f32(y1 + n, c10); vst1q_f32(y1 + n + 4, c11);
            vst1q_f32(y2 + n, c20); vst1q_f32(y2 + n + 4, c21);
            vst1q_f32(y3 + n, c30); vst1q_f32(y3 + n + 4, c31);
        } else {
            float t0[8], t1[8], t2[8], t3[8];
            vst1q_f32(t0, c00); vst1q_f32(t0 + 4, c01); vst1q_f32(t1, c10); vst1q_f32(t1 + 4, c11);
            vst1q_f32(t2, c20); vst1q_f32(t2 + 4, c21); vst1q_f32(t3, c30); vst1q_f32(t3 + 4, c31);
            for (int r = 0; r < N - n; ++r) {
                y0[n + r] = t0[r] + (res_add ? res_add[(size_t) (m + 0) * (size_t) N + n + r] : 0.0f);
                y1[n + r] = t1[r] + (res_add ? res_add[(size_t) (m + 1) * (size_t) N + n + r] : 0.0f);
                y2[n + r] = t2[r] + (res_add ? res_add[(size_t) (m + 2) * (size_t) N + n + r] : 0.0f);
                y3[n + r] = t3[r] + (res_add ? res_add[(size_t) (m + 3) * (size_t) N + n + r] : 0.0f);
            }
        }
    }
    for (; m < M; ++m) {
        const float * a0  = A + (size_t) m * (size_t) K;
        float *       y0  = Y + (size_t) m * (size_t) N;
        const float * wp  = wp0;
        float32x4_t   c00 = b0, c01 = b1;
        int           k   = 0;
        for (; k + 4 <= K; k += 4) {
            const float32x4_t va = vld1q_f32(a0 + k);
            c00 = vfmaq_laneq_f32(c00, vld1q_f32(wp +  0), va, 0); c01 = vfmaq_laneq_f32(c01, vld1q_f32(wp +  4), va, 0);
            c00 = vfmaq_laneq_f32(c00, vld1q_f32(wp +  8), va, 1); c01 = vfmaq_laneq_f32(c01, vld1q_f32(wp + 12), va, 1);
            c00 = vfmaq_laneq_f32(c00, vld1q_f32(wp + 16), va, 2); c01 = vfmaq_laneq_f32(c01, vld1q_f32(wp + 20), va, 2);
            c00 = vfmaq_laneq_f32(c00, vld1q_f32(wp + 24), va, 3); c01 = vfmaq_laneq_f32(c01, vld1q_f32(wp + 28), va, 3);
            wp += 32;
        }
        for (; k < K; ++k) {
            c00 = vfmaq_n_f32(c00, vld1q_f32(wp), a0[k]);
            c01 = vfmaq_n_f32(c01, vld1q_f32(wp + 4), a0[k]);
            wp += 8;
        }
        if (relu) { c00 = vmaxq_f32(c00, vzero); c01 = vmaxq_f32(c01, vzero); }
        if (n + 8 <= N) {
            if (res_add) {
                c00 = vaddq_f32(c00, vld1q_f32(res_add + (size_t) m * (size_t) N + n));
                c01 = vaddq_f32(c01, vld1q_f32(res_add + (size_t) m * (size_t) N + n + 4));
            }
            vst1q_f32(y0 + n, c00); vst1q_f32(y0 + n + 4, c01);
        } else {
            float t0[8];
            vst1q_f32(t0, c00); vst1q_f32(t0 + 4, c01);
            for (int r = 0; r < N - n; ++r) {
                y0[n + r] = t0[r] + (res_add ? res_add[(size_t) m * (size_t) N + n + r] : 0.0f);
            }
        }
    }
}

void ore_eyes_neon_gemm_f32(const float * A, const float * Wp, const float * b, float * Y,
                            int M, int N, int K, int relu, const float * res_add) {
    const int Np = (N + 7) & ~7;
    for (int n = 0; n < Np; n += 8) {
        neon_gemm_f32_strip8(A, Wp + (size_t) n * (size_t) K, b, Y, M, N, K, n, relu, res_add);
    }
}

void ore_eyes_neon_gemm_f32_s8g32(const float * A, const uint8_t * W_s8g32, const float * b, float * Y,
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
                neon_gemm_f32_strip8(A, scratch_w + (size_t) s * (size_t) Kp * 8u, b, Y,
                                     M, N, K, n + s * 8, relu, res_add);
            }
        }
    }
    if (n < Np) {
        ore_eyes_unpack_s8g32_strip_f32_packed8(wp, scratch_w, 16, Kp);
        for (int s = 0; s < 2; ++s) {
            if (n + s * 8 < N) {
                neon_gemm_f32_strip8(A, scratch_w + (size_t) s * (size_t) Kp * 8u, b, Y,
                                     M, N, K, n + s * 8, relu, res_add);
            }
        }
    }
}

void ore_eyes_neon_dw2_f32(const float * xp, const float * w, const float * b, float * y,
                           int H, int W, int C, int K) {
    const int Wp = W + K - 1;
    if (K == 5 && (C & 3) == 0) {
        for (int c = 0; c < C; c += 4) {
            const float32x4_t vb = vld1q_f32(b + c);
            float32x4_t       vw[25];
            for (int k = 0; k < 25; ++k) vw[k] = vld1q_f32(w + (size_t) k * (size_t) C + c);
            for (int ho = 0; ho < H; ++ho) {
                int wo = 0;
                for (; wo + 4 <= W; wo += 4) {
                    float32x4_t s0 = vb, s1 = vb, s2 = vb, s3 = vb;
                    for (int ki = 0; ki < 5; ++ki) {
                        const float *       xr = xp + ((size_t) (ho + ki) * (size_t) Wp + (size_t) wo) * (size_t) C + c;
                        const float32x4_t   x0 = vld1q_f32(xr),           x1 = vld1q_f32(xr + C);
                        const float32x4_t   x2 = vld1q_f32(xr + 2 * C),   x3 = vld1q_f32(xr + 3 * C);
                        const float32x4_t   x4 = vld1q_f32(xr + 4 * C),   x5 = vld1q_f32(xr + 5 * C);
                        const float32x4_t   x6 = vld1q_f32(xr + 6 * C),   x7 = vld1q_f32(xr + 7 * C);
                        const float32x4_t * wk = &vw[ki * 5];
                        s0 = vfmaq_f32(s0, x0, wk[0]); s1 = vfmaq_f32(s1, x1, wk[0]); s2 = vfmaq_f32(s2, x2, wk[0]); s3 = vfmaq_f32(s3, x3, wk[0]);
                        s0 = vfmaq_f32(s0, x1, wk[1]); s1 = vfmaq_f32(s1, x2, wk[1]); s2 = vfmaq_f32(s2, x3, wk[1]); s3 = vfmaq_f32(s3, x4, wk[1]);
                        s0 = vfmaq_f32(s0, x2, wk[2]); s1 = vfmaq_f32(s1, x3, wk[2]); s2 = vfmaq_f32(s2, x4, wk[2]); s3 = vfmaq_f32(s3, x5, wk[2]);
                        s0 = vfmaq_f32(s0, x3, wk[3]); s1 = vfmaq_f32(s1, x4, wk[3]); s2 = vfmaq_f32(s2, x5, wk[3]); s3 = vfmaq_f32(s3, x6, wk[3]);
                        s0 = vfmaq_f32(s0, x4, wk[4]); s1 = vfmaq_f32(s1, x5, wk[4]); s2 = vfmaq_f32(s2, x6, wk[4]); s3 = vfmaq_f32(s3, x7, wk[4]);
                    }
                    float * yo = y + ((size_t) ho * (size_t) W + (size_t) wo) * (size_t) C + c;
                    vst1q_f32(yo, s0); vst1q_f32(yo + C, s1); vst1q_f32(yo + 2 * C, s2); vst1q_f32(yo + 3 * C, s3);
                }
                for (; wo < W; ++wo) {
                    float32x4_t s0 = vb;
                    for (int ki = 0; ki < 5; ++ki) {
                        const float * xr = xp + ((size_t) (ho + ki) * (size_t) Wp + (size_t) wo) * (size_t) C + c;
                        for (int kj = 0; kj < 5; ++kj) s0 = vfmaq_f32(s0, vld1q_f32(xr + (size_t) kj * (size_t) C), vw[ki * 5 + kj]);
                    }
                    vst1q_f32(y + ((size_t) ho * (size_t) W + (size_t) wo) * (size_t) C + c, s0);
                }
            }
        }
        return;
    }
    if (K == 3 && (C & 3) == 0) {
        for (int c = 0; c < C; c += 4) {
            const float32x4_t vb = vld1q_f32(b + c);
            float32x4_t       vw[9];
            for (int k = 0; k < 9; ++k) vw[k] = vld1q_f32(w + (size_t) k * (size_t) C + c);
            for (int ho = 0; ho < H; ++ho) {
                int wo = 0;
                for (; wo + 4 <= W; wo += 4) {
                    float32x4_t s0 = vb, s1 = vb, s2 = vb, s3 = vb;
                    for (int ki = 0; ki < 3; ++ki) {
                        const float *       xr = xp + ((size_t) (ho + ki) * (size_t) Wp + (size_t) wo) * (size_t) C + c;
                        const float32x4_t   x0 = vld1q_f32(xr),         x1 = vld1q_f32(xr + C);
                        const float32x4_t   x2 = vld1q_f32(xr + 2 * C), x3 = vld1q_f32(xr + 3 * C);
                        const float32x4_t   x4 = vld1q_f32(xr + 4 * C), x5 = vld1q_f32(xr + 5 * C);
                        const float32x4_t * wk = &vw[ki * 3];
                        s0 = vfmaq_f32(s0, x0, wk[0]); s1 = vfmaq_f32(s1, x1, wk[0]); s2 = vfmaq_f32(s2, x2, wk[0]); s3 = vfmaq_f32(s3, x3, wk[0]);
                        s0 = vfmaq_f32(s0, x1, wk[1]); s1 = vfmaq_f32(s1, x2, wk[1]); s2 = vfmaq_f32(s2, x3, wk[1]); s3 = vfmaq_f32(s3, x4, wk[1]);
                        s0 = vfmaq_f32(s0, x2, wk[2]); s1 = vfmaq_f32(s1, x3, wk[2]); s2 = vfmaq_f32(s2, x4, wk[2]); s3 = vfmaq_f32(s3, x5, wk[2]);
                    }
                    float * yo = y + ((size_t) ho * (size_t) W + (size_t) wo) * (size_t) C + c;
                    vst1q_f32(yo, s0); vst1q_f32(yo + C, s1); vst1q_f32(yo + 2 * C, s2); vst1q_f32(yo + 3 * C, s3);
                }
                for (; wo < W; ++wo) {
                    float32x4_t s0 = vb;
                    for (int ki = 0; ki < 3; ++ki) {
                        const float * xr = xp + ((size_t) (ho + ki) * (size_t) Wp + (size_t) wo) * (size_t) C + c;
                        for (int kj = 0; kj < 3; ++kj) s0 = vfmaq_f32(s0, vld1q_f32(xr + (size_t) kj * (size_t) C), vw[ki * 3 + kj]);
                    }
                    vst1q_f32(y + ((size_t) ho * (size_t) W + (size_t) wo) * (size_t) C + c, s0);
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
                    int           c  = 0;
                    for (; c + 4 <= C; c += 4)
                        vst1q_f32(yo + c, vfmaq_f32(vld1q_f32(yo + c), vld1q_f32(xi + c), vld1q_f32(wk + c)));
                    for (; c < C; ++c) yo[c] += xi[c] * wk[c];
                }
            }
        }
    }
}

void ore_eyes_neon_dw2_valid_f32(const float * x, const float * w, const float * b, float * y,
                                 int H, int W, int C, int K) {
    (void) H; (void) W;
    const int KK = K * K;
    int       c  = 0;
    for (; c + 8 <= C; c += 8) {
        float32x4_t s0 = vld1q_f32(b + c), s1 = vld1q_f32(b + c + 4);
        for (int k = 0; k < KK; ++k) {
            const float * xi = x + (size_t) k * (size_t) C + c;
            const float * wk = w + (size_t) k * (size_t) C + c;
            s0 = vfmaq_f32(s0, vld1q_f32(xi), vld1q_f32(wk));
            s1 = vfmaq_f32(s1, vld1q_f32(xi + 4), vld1q_f32(wk + 4));
        }
        vst1q_f32(y + c, s0); vst1q_f32(y + c + 4, s1);
    }
    for (; c < C; ++c) {
        float s = b[c];
        for (int k = 0; k < KK; ++k) s += x[(size_t) k * (size_t) C + c] * w[(size_t) k * (size_t) C + c];
        y[c] = s;
    }
}

void ore_eyes_neon_dw1_temporal_f32(const float * ring, int t0, int cnt, int produced, int ring_mask,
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
                vst1q_f32(yo + d, vfmaq_f32(vld1q_f32(yo + d), vld1q_f32(xi + d), vld1q_f32(wk + d)));
            }
            for (; d < D; ++d) yo[d] += xi[d] * wk[d];
        }
    }
}

void ore_eyes_neon_add_f32(const float * a, const float * b, float * out, int n) {
    int d = 0;
    for (; d + 4 <= n; d += 4) vst1q_f32(out + d, vaddq_f32(vld1q_f32(a + d), vld1q_f32(b + d)));
    for (; d < n; ++d) out[d] = a[d] + b[d];
}

const ore_eyes_f32_ops ore_eyes_ops_neon_f32 = {
    "neon_f32",
    ore_eyes_neon_pack_w_f32,
    ore_eyes_neon_gemm_f32,
    ore_eyes_neon_gemm_f32_s8g32,
    ore_eyes_neon_dw2_f32,
    ore_eyes_neon_dw2_valid_f32,
    ore_eyes_neon_dw1_temporal_f32,
};

// ============================================================================
// ARM64 FP16 + FHM kernels (ORE_EYES_FP16 = target("fp16,fp16fml"))
// Called ONLY when runtime CPU detection confirms FEAT_FP16 && FEAT_FHM!
// ============================================================================

#if ORE_EYES_HAS_FP16

ORE_EYES_FP16
void ore_eyes_neon_f32_to_f16(const float * src, uint16_t * dst_u16, int n) {
    float16_t * dst = (float16_t *) dst_u16;
    int         i   = 0;
    for (; i + 8 <= n; i += 8) {
        vst1q_f16(dst + i, vcombine_f16(vcvt_f16_f32(vld1q_f32(src + i)),
                                        vcvt_f16_f32(vld1q_f32(src + i + 4))));
    }
    for (; i < n; ++i) dst[i] = (float16_t) src[i];
}

ORE_EYES_FP16
void ore_eyes_neon_pack_s10(const float * src, uint8_t * dst, int N, int K) {
    float *         scales = (float *) dst;
    uint8_t *       qdst   = dst + (size_t) N * sizeof(float);
    uint16_t        buf4[4];
    int             bpos = 0;
    const int32x4_t vmin = vdupq_n_s32(-511), vmax = vdupq_n_s32(511), voff = vdupq_n_s32(512);

    for (int n = 0; n < N; ++n) {
        const float * row = src + (size_t) n * (size_t) K;
        float32x4_t   vmx = vdupq_n_f32(0.0f);
        int           k   = 0;
        for (; k + 4 <= K; k += 4) vmx = vmaxq_f32(vmx, vabsq_f32(vld1q_f32(row + k)));
        float mx = vmaxvq_f32(vmx);
        for (; k < K; ++k) { const float a = fabsf(row[k]); if (a > mx) mx = a; }
        const float       sc   = mx > 0.0f ? mx / 511.0f : 1.0f;
        const float       isc  = mx > 0.0f ? 511.0f / mx : 0.0f;
        scales[n]              = sc;
        const float32x4_t visc = vdupq_n_f32(isc);
        k                      = 0;
        if (bpos == 0) {
            for (; k + 4 <= K; k += 4) {
                const int32x4_t q  = vaddq_s32(vminq_s32(vmaxq_s32(vcvtnq_s32_f32(vmulq_f32(vld1q_f32(row + k), visc)), vmin), vmax), voff);
                const uint32_t  q0 = (uint32_t) vgetq_lane_s32(q, 0), q1 = (uint32_t) vgetq_lane_s32(q, 1);
                const uint32_t  q2 = (uint32_t) vgetq_lane_s32(q, 2), q3 = (uint32_t) vgetq_lane_s32(q, 3);
                qdst[0] = (uint8_t) (q0 & 0xFFu);
                qdst[1] = (uint8_t) ((q0 >> 8) | ((q1 & 0x3Fu) << 2));
                qdst[2] = (uint8_t) ((q1 >> 6) | ((q2 & 0x0Fu) << 4));
                qdst[3] = (uint8_t) ((q2 >> 4) | ((q3 & 0x03u) << 6));
                qdst[4] = (uint8_t) (q3 >> 2);
                qdst += 5;
            }
        }
        for (; k < K; ++k) {
            long q = llround((double) (row[k] * isc));
            if (q < -511) q = -511;
            if (q > 511) q = 511;
            buf4[bpos++] = (uint16_t) (q + 512);
            if (bpos == 4) {
                qdst[0] = (uint8_t) (buf4[0] & 0xFFu);
                qdst[1] = (uint8_t) ((buf4[0] >> 8) | ((buf4[1] & 0x3Fu) << 2));
                qdst[2] = (uint8_t) ((buf4[1] >> 6) | ((buf4[2] & 0x0Fu) << 4));
                qdst[3] = (uint8_t) ((buf4[2] >> 4) | ((buf4[3] & 0x03u) << 6));
                qdst[4] = (uint8_t) (buf4[3] >> 2);
                qdst += 5;
                bpos = 0;
            }
        }
    }
    if (bpos > 0) {
        while (bpos < 4) buf4[bpos++] = 512;
        qdst[0] = (uint8_t) (buf4[0] & 0xFFu);
        qdst[1] = (uint8_t) ((buf4[0] >> 8) | ((buf4[1] & 0x3Fu) << 2));
        qdst[2] = (uint8_t) ((buf4[1] >> 6) | ((buf4[2] & 0x0Fu) << 4));
        qdst[3] = (uint8_t) ((buf4[2] >> 4) | ((buf4[3] & 0x03u) << 6));
        qdst[4] = (uint8_t) (buf4[3] >> 2);
    }
}

ORE_EYES_FP16
void ore_eyes_neon_pack_s8g32_sme(const float * src, uint8_t * dst, int N, int K, int Np, int Kp) {
    const int       ng   = Kp / 32;
    const int32x4_t vmin = vdupq_n_s32(-127), vmax = vdupq_n_s32(127);
    int8_t          qrow[32][32];
    for (int n0 = 0; n0 < Np; n0 += 32) {
        const int nr = (n0 + 32 <= Np) ? 32 : 16;
        for (int g = 0; g < ng; ++g) {
            const int   k0     = g * 32;
            float16_t * sc_dst = (float16_t *) dst;
            dst += (size_t) nr * 2u;
            const int full32 = (k0 + 32 <= K);
            for (int r = 0; r < nr; ++r) {
                const int rn = n0 + r;
                if (rn < N && full32) {
                    const float * p  = src + (size_t) rn * (size_t) K + k0;
                    const float32x4_t m0 = vmaxq_f32(vabsq_f32(vld1q_f32(p)),      vabsq_f32(vld1q_f32(p + 4)));
                    const float32x4_t m1 = vmaxq_f32(vabsq_f32(vld1q_f32(p + 8)),  vabsq_f32(vld1q_f32(p + 12)));
                    const float32x4_t m2 = vmaxq_f32(vabsq_f32(vld1q_f32(p + 16)), vabsq_f32(vld1q_f32(p + 20)));
                    const float32x4_t m3 = vmaxq_f32(vabsq_f32(vld1q_f32(p + 24)), vabsq_f32(vld1q_f32(p + 28)));
                    const float       mx = vmaxvq_f32(vmaxq_f32(vmaxq_f32(m0, m1), vmaxq_f32(m2, m3)));
                    const float16_t   sc_h = (mx > 0.0f) ? (float16_t) (mx / 127.0f) : (float16_t) 0.0f;
                    sc_dst[r]              = sc_h;
                    const float       sc_f = (float) sc_h;
                    const float32x4_t visc = vdupq_n_f32(sc_f > 0.0f ? (1.0f / sc_f) : 0.0f);
                    for (int j = 0; j < 32; j += 16) {
                        const int16x4_t a0 = vmovn_s32(vminq_s32(vmaxq_s32(vcvtnq_s32_f32(vmulq_f32(vld1q_f32(p + j + 0),  visc)), vmin), vmax));
                        const int16x4_t a1 = vmovn_s32(vminq_s32(vmaxq_s32(vcvtnq_s32_f32(vmulq_f32(vld1q_f32(p + j + 4),  visc)), vmin), vmax));
                        const int16x4_t a2 = vmovn_s32(vminq_s32(vmaxq_s32(vcvtnq_s32_f32(vmulq_f32(vld1q_f32(p + j + 8),  visc)), vmin), vmax));
                        const int16x4_t a3 = vmovn_s32(vminq_s32(vmaxq_s32(vcvtnq_s32_f32(vmulq_f32(vld1q_f32(p + j + 12), visc)), vmin), vmax));
                        const int8x8_t  b0 = vmovn_s16(vcombine_s16(a0, a1));
                        const int8x8_t  b1 = vmovn_s16(vcombine_s16(a2, a3));
                        vst1q_s8(&qrow[r][j], vcombine_s8(b0, b1));
                    }
                } else {
                    float mx = 0.0f;
                    if (rn < N) {
                        const int k1 = (k0 + 32 < K) ? (k0 + 32) : K;
                        for (int k = k0; k < k1; ++k) {
                            const float a = fabsf(src[(size_t) rn * (size_t) K + (size_t) k]);
                            if (a > mx) mx = a;
                        }
                    }
                    const float16_t sc_h = (mx > 0.0f) ? (float16_t) (mx / 127.0f) : (float16_t) 0.0f;
                    sc_dst[r]            = sc_h;
                    const float sc_f     = (float) sc_h;
                    const float isc      = (sc_f > 0.0f) ? (1.0f / sc_f) : 0.0f;
                    for (int j = 0; j < 32; ++j) {
                        long qv = 0;
                        if (rn < N && k0 + j < K) {
                            qv = llround((double) (src[(size_t) rn * (size_t) K + (size_t) (k0 + j)] * isc));
                            if (qv < -127) qv = -127;
                            if (qv > 127) qv = 127;
                        }
                        qrow[r][j] = (int8_t) qv;
                    }
                }
            }
            uint16_t * qdst16 = (uint16_t *) dst;
            dst += (size_t) nr * 32u;
            for (int kp = 0; kp < 16; ++kp) {
                for (int r = 0; r < nr; ++r) {
                    uint16_t pair;
                    memcpy(&pair, &qrow[r][kp * 2], 2);
                    *qdst16++ = pair;
                }
            }
        }
    }
}

ORE_EYES_FP16
void ore_eyes_neon_unpack_s8g32_strip(const uint8_t * src, uint16_t * dst_u16, int n_rows, int Kp) {
    float16_t * dst = (float16_t *) dst_u16;
    const int   ng  = Kp / 32;
    if (n_rows == 32) {
        for (int g = 0; g < ng; ++g) {
            const float16_t * sc = (const float16_t *) src;
            src += 64;
            const float16x8_t sa  = vld1q_f16(sc),      sb  = vld1q_f16(sc + 8);
            const float16x8_t scv = vld1q_f16(sc + 16), sd  = vld1q_f16(sc + 24);
            const float16x8_t s0  = vzip1q_f16(sa, sa),   s1 = vzip2q_f16(sa, sa);
            const float16x8_t s2  = vzip1q_f16(sb, sb),   s3 = vzip2q_f16(sb, sb);
            const float16x8_t s4  = vzip1q_f16(scv, scv), s5 = vzip2q_f16(scv, scv);
            const float16x8_t s6  = vzip1q_f16(sd, sd),   s7 = vzip2q_f16(sd, sd);
            const int8_t *    q   = (const int8_t *) src;
            src += 1024;
            for (int kp = 0; kp < 16; ++kp) {
                const int8x16_t q0 = vld1q_s8(q),      q1 = vld1q_s8(q + 16);
                const int8x16_t q2 = vld1q_s8(q + 32), q3 = vld1q_s8(q + 48);
                q += 64;
                vst1q_f16(dst + 0,  vmulq_f16(vcvtq_f16_s16(vmovl_s8(vget_low_s8(q0))),  s0));
                vst1q_f16(dst + 8,  vmulq_f16(vcvtq_f16_s16(vmovl_high_s8(q0)),          s1));
                vst1q_f16(dst + 16, vmulq_f16(vcvtq_f16_s16(vmovl_s8(vget_low_s8(q1))),  s2));
                vst1q_f16(dst + 24, vmulq_f16(vcvtq_f16_s16(vmovl_high_s8(q1)),          s3));
                vst1q_f16(dst + 32, vmulq_f16(vcvtq_f16_s16(vmovl_s8(vget_low_s8(q2))),  s4));
                vst1q_f16(dst + 40, vmulq_f16(vcvtq_f16_s16(vmovl_high_s8(q2)),          s5));
                vst1q_f16(dst + 48, vmulq_f16(vcvtq_f16_s16(vmovl_s8(vget_low_s8(q3))),  s6));
                vst1q_f16(dst + 56, vmulq_f16(vcvtq_f16_s16(vmovl_high_s8(q3)),          s7));
                dst += 64;
            }
        }
    } else {
        for (int g = 0; g < ng; ++g) {
            const float16_t * sc = (const float16_t *) src;
            src += 32;
            const float16x8_t sa = vld1q_f16(sc),      sb = vld1q_f16(sc + 8);
            const float16x8_t s0 = vzip1q_f16(sa, sa), s1 = vzip2q_f16(sa, sa);
            const float16x8_t s2 = vzip1q_f16(sb, sb), s3 = vzip2q_f16(sb, sb);
            const int8_t *    q  = (const int8_t *) src;
            src += 512;
            for (int kp = 0; kp < 16; ++kp) {
                const int8x16_t q0 = vld1q_s8(q), q1 = vld1q_s8(q + 16);
                q += 32;
                vst1q_f16(dst + 0,  vmulq_f16(vcvtq_f16_s16(vmovl_s8(vget_low_s8(q0))), s0));
                vst1q_f16(dst + 8,  vmulq_f16(vcvtq_f16_s16(vmovl_high_s8(q0)),         s1));
                vst1q_f16(dst + 16, vmulq_f16(vcvtq_f16_s16(vmovl_s8(vget_low_s8(q1))), s2));
                vst1q_f16(dst + 24, vmulq_f16(vcvtq_f16_s16(vmovl_high_s8(q1)),         s3));
                dst += 32;
            }
        }
    }
}

ORE_EYES_FP16
void ore_eyes_neon_unpack_s10_to_f16_sme(const uint8_t * src, uint16_t * dst_u16, int N, int K, int Np, int Kp) {
    float16_t *     dst    = (float16_t *) dst_u16;
    const float *   scales = (const float *) src;
    const uint8_t * qsrc   = src + (size_t) N * sizeof(float);
    memset(dst, 0, (size_t) Np * (size_t) Kp * sizeof(float16_t));

    if ((K & 3) == 0) {
        const int quads_per_row = K >> 2;
        for (int r = 0; r < N; ++r) {
            const int         n_blk    = r & ~31;
            const int         r_in     = r - n_blk;
            const size_t      k_stride = (n_blk + 32 <= Np) ? 64u : 32u;
            float16_t *       dp       = dst + (size_t) n_blk * (size_t) Kp + (size_t) r_in * 2u;
            const float32x4_t vsc      = vdupq_n_f32(scales[r]);
            for (int q = 0; q < quads_per_row; ++q) {
                const uint8_t * p = qsrc;
                qsrc += 5;
                int32_t v[4];
                v[0] = (int32_t) (p[0] | ((uint16_t) (p[1] & 0x03u) << 8)) - 512;
                v[1] = (int32_t) ((p[1] >> 2) | ((uint16_t) (p[2] & 0x0Fu) << 6)) - 512;
                v[2] = (int32_t) ((p[2] >> 4) | ((uint16_t) (p[3] & 0x3Fu) << 4)) - 512;
                v[3] = (int32_t) ((p[3] >> 6) | ((uint16_t) p[4] << 2)) - 512;
                const float16x4_t h = vcvt_f16_f32(vmulq_f32(vcvtq_f32_s32(vld1q_s32(v)), vsc));
                dp[0]            = vget_lane_f16(h, 0);
                dp[1]            = vget_lane_f16(h, 1);
                dp[k_stride + 0] = vget_lane_f16(h, 2);
                dp[k_stride + 1] = vget_lane_f16(h, 3);
                dp += 2u * k_stride;
            }
        }
        return;
    }

    const size_t nvals = (size_t) N * (size_t) K;
    size_t       idx   = 0;
    int          r     = 0;
    int          k     = 0;
    while (idx < nvals) {
        const uint8_t * p = qsrc;
        qsrc += 5;
        const int vs[4] = {
            (int) (p[0] | ((uint16_t) (p[1] & 0x03u) << 8)) - 512,
            (int) ((p[1] >> 2) | ((uint16_t) (p[2] & 0x0Fu) << 6)) - 512,
            (int) ((p[2] >> 4) | ((uint16_t) (p[3] & 0x3Fu) << 4)) - 512,
            (int) ((p[3] >> 6) | ((uint16_t) p[4] << 2)) - 512
        };
        for (int j = 0; j < 4 && idx < nvals; ++j, ++idx) {
            const int    n_blk    = r & ~31;
            const int    r_in     = r - n_blk;
            const size_t k_stride = (n_blk + 32 <= Np) ? 64u : 32u;
            const size_t pos      = (size_t) n_blk * (size_t) Kp + (size_t) (k >> 1) * k_stride +
                                    (size_t) r_in * 2u + (size_t) (k & 1);
            dst[pos] = (float16_t) ((float) vs[j] * scales[r]);
            if (++k == K) { k = 0; ++r; }
        }
    }
}

ORE_EYES_FP16
void ore_eyes_neon_pack_w_f16_sme(const float * src, uint16_t * dst_u16, int N, int K, int Np, int Kp) {
    float16_t * dst = (float16_t *) dst_u16;
    int         n   = 0;
    for (; n + 32 <= Np; n += 32) {
        for (int k = 0; k < Kp; k += 2) {
            for (int r = 0; r < 16; ++r) {
                const int rn = n + r;
                *dst++ = (rn < N && k < K)     ? (float16_t) src[(size_t) rn * (size_t) K + (size_t) k]     : (float16_t) 0;
                *dst++ = (rn < N && k + 1 < K) ? (float16_t) src[(size_t) rn * (size_t) K + (size_t) k + 1] : (float16_t) 0;
            }
            for (int r = 0; r < 16; ++r) {
                const int rn = n + 16 + r;
                *dst++ = (rn < N && k < K)     ? (float16_t) src[(size_t) rn * (size_t) K + (size_t) k]     : (float16_t) 0;
                *dst++ = (rn < N && k + 1 < K) ? (float16_t) src[(size_t) rn * (size_t) K + (size_t) k + 1] : (float16_t) 0;
            }
        }
    }
    if (n < Np) {
        for (int k = 0; k < Kp; k += 2) {
            for (int r = 0; r < 16; ++r) {
                const int rn = n + r;
                *dst++ = (rn < N && k < K)     ? (float16_t) src[(size_t) rn * (size_t) K + (size_t) k]     : (float16_t) 0;
                *dst++ = (rn < N && k + 1 < K) ? (float16_t) src[(size_t) rn * (size_t) K + (size_t) k + 1] : (float16_t) 0;
            }
        }
    }
}

ORE_EYES_FP16
static inline void neon_f16_store_row(float * Y_f32, float16_t * Y_f16, int N, int n,
                                      float32x4_t c0, float32x4_t c1, float32x4_t c2, float32x4_t c3,
                                      int relu, const float16_t * res_f16, const float * res_f32) {
    const float32x4_t vz = vdupq_n_f32(0.0f);
    if (relu) {
        c0 = vmaxq_f32(c0, vz); c1 = vmaxq_f32(c1, vz);
        c2 = vmaxq_f32(c2, vz); c3 = vmaxq_f32(c3, vz);
    }
    if (n + 16 <= N) {
        if (res_f16) {
            const float16x8_t r0 = vld1q_f16(res_f16 + n), r1 = vld1q_f16(res_f16 + n + 8);
            c0 = vaddq_f32(c0, vcvt_f32_f16(vget_low_f16(r0)));
            c1 = vaddq_f32(c1, vcvt_f32_f16(vget_high_f16(r0)));
            c2 = vaddq_f32(c2, vcvt_f32_f16(vget_low_f16(r1)));
            c3 = vaddq_f32(c3, vcvt_f32_f16(vget_high_f16(r1)));
        } else if (res_f32) {
            c0 = vaddq_f32(c0, vld1q_f32(res_f32 + n));
            c1 = vaddq_f32(c1, vld1q_f32(res_f32 + n + 4));
            c2 = vaddq_f32(c2, vld1q_f32(res_f32 + n + 8));
            c3 = vaddq_f32(c3, vld1q_f32(res_f32 + n + 12));
        }
        if (Y_f32) {
            vst1q_f32(Y_f32 + n, c0);      vst1q_f32(Y_f32 + n + 4, c1);
            vst1q_f32(Y_f32 + n + 8, c2);  vst1q_f32(Y_f32 + n + 12, c3);
        }
        if (Y_f16) {
            vst1q_f16(Y_f16 + n,     vcombine_f16(vcvt_f16_f32(c0), vcvt_f16_f32(c1)));
            vst1q_f16(Y_f16 + n + 8, vcombine_f16(vcvt_f16_f32(c2), vcvt_f16_f32(c3)));
        }
    } else {
        float tmp[16];
        vst1q_f32(tmp, c0); vst1q_f32(tmp + 4, c1); vst1q_f32(tmp + 8, c2); vst1q_f32(tmp + 12, c3);
        for (int r = 0; r < N - n; ++r) {
            float v = tmp[r];
            if (res_f16) v += (float) res_f16[n + r];
            else if (res_f32) v += res_f32[n + r];
            if (Y_f32) Y_f32[n + r] = v;
            if (Y_f16) Y_f16[n + r] = (float16_t) v;
        }
    }
}

ORE_EYES_FP16
static void neon_f16_strip16(const float16_t * A, const float16_t * wp0, int w_kstride,
                             const float * b, float * Y_f32, float16_t * Y_f16,
                             int M, int N, int K, int n, int relu,
                             const float16_t * res_f16, const float * res_f32) {
    int               m  = 0;
    const float32x4_t b0 = vld1q_f32(b + n),     b1 = vld1q_f32(b + n + 4);
    const float32x4_t b2 = vld1q_f32(b + n + 8), b3 = vld1q_f32(b + n + 12);

    for (; m + 4 <= M; m += 4) {
        const float16_t * a0 = A + (size_t) (m + 0) * (size_t) K;
        const float16_t * a1 = A + (size_t) (m + 1) * (size_t) K;
        const float16_t * a2 = A + (size_t) (m + 2) * (size_t) K;
        const float16_t * a3 = A + (size_t) (m + 3) * (size_t) K;
        const float16_t * wp = wp0;
        float32x4_t c00 = b0, c01 = b1, c02 = b2, c03 = b3;
        float32x4_t c10 = b0, c11 = b1, c12 = b2, c13 = b3;
        float32x4_t c20 = b0, c21 = b1, c22 = b2, c23 = b3;
        float32x4_t c30 = b0, c31 = b1, c32 = b2, c33 = b3;

        int k = 0;
        for (; k + 8 <= K; k += 8) {
            const float16x8_t va0 = vld1q_f16(a0 + k), va1 = vld1q_f16(a1 + k);
            const float16x8_t va2 = vld1q_f16(a2 + k), va3 = vld1q_f16(a3 + k);
#define ORE_FHM_PAIR(L0, L1)                                                                       \
    do {                                                                                           \
        const float16x8x2_t wa = vld2q_f16(wp);                                                    \
        const float16x8x2_t wb = vld2q_f16(wp + 16);                                               \
        wp += w_kstride;                                                                           \
        c00 = vfmlalq_laneq_low_f16(c00, wa.val[0], va0, L0); c01 = vfmlalq_laneq_high_f16(c01, wa.val[0], va0, L0); \
        c02 = vfmlalq_laneq_low_f16(c02, wb.val[0], va0, L0); c03 = vfmlalq_laneq_high_f16(c03, wb.val[0], va0, L0); \
        c10 = vfmlalq_laneq_low_f16(c10, wa.val[0], va1, L0); c11 = vfmlalq_laneq_high_f16(c11, wa.val[0], va1, L0); \
        c12 = vfmlalq_laneq_low_f16(c12, wb.val[0], va1, L0); c13 = vfmlalq_laneq_high_f16(c13, wb.val[0], va1, L0); \
        c20 = vfmlalq_laneq_low_f16(c20, wa.val[0], va2, L0); c21 = vfmlalq_laneq_high_f16(c21, wa.val[0], va2, L0); \
        c22 = vfmlalq_laneq_low_f16(c22, wb.val[0], va2, L0); c23 = vfmlalq_laneq_high_f16(c23, wb.val[0], va2, L0); \
        c30 = vfmlalq_laneq_low_f16(c30, wa.val[0], va3, L0); c31 = vfmlalq_laneq_high_f16(c31, wa.val[0], va3, L0); \
        c32 = vfmlalq_laneq_low_f16(c32, wb.val[0], va3, L0); c33 = vfmlalq_laneq_high_f16(c33, wb.val[0], va3, L0); \
        c00 = vfmlalq_laneq_low_f16(c00, wa.val[1], va0, L1); c01 = vfmlalq_laneq_high_f16(c01, wa.val[1], va0, L1); \
        c02 = vfmlalq_laneq_low_f16(c02, wb.val[1], va0, L1); c03 = vfmlalq_laneq_high_f16(c03, wb.val[1], va0, L1); \
        c10 = vfmlalq_laneq_low_f16(c10, wa.val[1], va1, L1); c11 = vfmlalq_laneq_high_f16(c11, wa.val[1], va1, L1); \
        c12 = vfmlalq_laneq_low_f16(c12, wb.val[1], va1, L1); c13 = vfmlalq_laneq_high_f16(c13, wb.val[1], va1, L1); \
        c20 = vfmlalq_laneq_low_f16(c20, wa.val[1], va2, L1); c21 = vfmlalq_laneq_high_f16(c21, wa.val[1], va2, L1); \
        c22 = vfmlalq_laneq_low_f16(c22, wb.val[1], va2, L1); c23 = vfmlalq_laneq_high_f16(c23, wb.val[1], va2, L1); \
        c30 = vfmlalq_laneq_low_f16(c30, wa.val[1], va3, L1); c31 = vfmlalq_laneq_high_f16(c31, wa.val[1], va3, L1); \
        c32 = vfmlalq_laneq_low_f16(c32, wb.val[1], va3, L1); c33 = vfmlalq_laneq_high_f16(c33, wb.val[1], va3, L1); \
    } while (0)
            ORE_FHM_PAIR(0, 1); ORE_FHM_PAIR(2, 3); ORE_FHM_PAIR(4, 5); ORE_FHM_PAIR(6, 7);
#undef ORE_FHM_PAIR
        }
        for (; k < K; k += 2) {
            const float16x8x2_t wa = vld2q_f16(wp), wb = vld2q_f16(wp + 16);
            wp += w_kstride;
            const float16x8_t s0_0 = vdupq_n_f16(a0[k]), s1_0 = vdupq_n_f16(a1[k]);
            const float16x8_t s2_0 = vdupq_n_f16(a2[k]), s3_0 = vdupq_n_f16(a3[k]);
            c00 = vfmlalq_low_f16(c00, wa.val[0], s0_0); c01 = vfmlalq_high_f16(c01, wa.val[0], s0_0);
            c02 = vfmlalq_low_f16(c02, wb.val[0], s0_0); c03 = vfmlalq_high_f16(c03, wb.val[0], s0_0);
            c10 = vfmlalq_low_f16(c10, wa.val[0], s1_0); c11 = vfmlalq_high_f16(c11, wa.val[0], s1_0);
            c12 = vfmlalq_low_f16(c12, wb.val[0], s1_0); c13 = vfmlalq_high_f16(c13, wb.val[0], s1_0);
            c20 = vfmlalq_low_f16(c20, wa.val[0], s2_0); c21 = vfmlalq_high_f16(c21, wa.val[0], s2_0);
            c22 = vfmlalq_low_f16(c22, wb.val[0], s2_0); c23 = vfmlalq_high_f16(c23, wb.val[0], s2_0);
            c30 = vfmlalq_low_f16(c30, wa.val[0], s3_0); c31 = vfmlalq_high_f16(c31, wa.val[0], s3_0);
            c32 = vfmlalq_low_f16(c32, wb.val[0], s3_0); c33 = vfmlalq_high_f16(c33, wb.val[0], s3_0);
            if (k + 1 < K) {
                const float16x8_t s0_1 = vdupq_n_f16(a0[k + 1]), s1_1 = vdupq_n_f16(a1[k + 1]);
                const float16x8_t s2_1 = vdupq_n_f16(a2[k + 1]), s3_1 = vdupq_n_f16(a3[k + 1]);
                c00 = vfmlalq_low_f16(c00, wa.val[1], s0_1); c01 = vfmlalq_high_f16(c01, wa.val[1], s0_1);
                c02 = vfmlalq_low_f16(c02, wb.val[1], s0_1); c03 = vfmlalq_high_f16(c03, wb.val[1], s0_1);
                c10 = vfmlalq_low_f16(c10, wa.val[1], s1_1); c11 = vfmlalq_high_f16(c11, wa.val[1], s1_1);
                c12 = vfmlalq_low_f16(c12, wb.val[1], s1_1); c13 = vfmlalq_high_f16(c13, wb.val[1], s1_1);
                c20 = vfmlalq_low_f16(c20, wa.val[1], s2_1); c21 = vfmlalq_high_f16(c21, wa.val[1], s2_1);
                c22 = vfmlalq_low_f16(c22, wb.val[1], s2_1); c23 = vfmlalq_high_f16(c23, wb.val[1], s2_1);
                c30 = vfmlalq_low_f16(c30, wa.val[1], s3_1); c31 = vfmlalq_high_f16(c31, wa.val[1], s3_1);
                c32 = vfmlalq_low_f16(c32, wb.val[1], s3_1); c33 = vfmlalq_high_f16(c33, wb.val[1], s3_1);
            }
        }
        neon_f16_store_row(Y_f32 ? Y_f32 + (size_t) (m + 0) * (size_t) N : NULL, Y_f16 ? Y_f16 + (size_t) (m + 0) * (size_t) N : NULL, N, n, c00, c01, c02, c03, relu, res_f16 ? res_f16 + (size_t) (m + 0) * (size_t) N : NULL, res_f32 ? res_f32 + (size_t) (m + 0) * (size_t) N : NULL);
        neon_f16_store_row(Y_f32 ? Y_f32 + (size_t) (m + 1) * (size_t) N : NULL, Y_f16 ? Y_f16 + (size_t) (m + 1) * (size_t) N : NULL, N, n, c10, c11, c12, c13, relu, res_f16 ? res_f16 + (size_t) (m + 1) * (size_t) N : NULL, res_f32 ? res_f32 + (size_t) (m + 1) * (size_t) N : NULL);
        neon_f16_store_row(Y_f32 ? Y_f32 + (size_t) (m + 2) * (size_t) N : NULL, Y_f16 ? Y_f16 + (size_t) (m + 2) * (size_t) N : NULL, N, n, c20, c21, c22, c23, relu, res_f16 ? res_f16 + (size_t) (m + 2) * (size_t) N : NULL, res_f32 ? res_f32 + (size_t) (m + 2) * (size_t) N : NULL);
        neon_f16_store_row(Y_f32 ? Y_f32 + (size_t) (m + 3) * (size_t) N : NULL, Y_f16 ? Y_f16 + (size_t) (m + 3) * (size_t) N : NULL, N, n, c30, c31, c32, c33, relu, res_f16 ? res_f16 + (size_t) (m + 3) * (size_t) N : NULL, res_f32 ? res_f32 + (size_t) (m + 3) * (size_t) N : NULL);
    }
    for (; m < M; ++m) {
        const float16_t * a0  = A + (size_t) m * (size_t) K;
        const float16_t * wp  = wp0;
        float32x4_t       c00 = b0, c01 = b1, c02 = b2, c03 = b3;
        int               k   = 0;
        for (; k + 8 <= K; k += 8) {
            const float16x8_t va0 = vld1q_f16(a0 + k);
#define ORE_FHM_P1(L0, L1)                                                                      \
    do {                                                                                        \
        const float16x8x2_t wa = vld2q_f16(wp), wb = vld2q_f16(wp + 16);                        \
        wp += w_kstride;                                                                        \
        c00 = vfmlalq_laneq_low_f16(c00, wa.val[0], va0, L0); c01 = vfmlalq_laneq_high_f16(c01, wa.val[0], va0, L0); \
        c02 = vfmlalq_laneq_low_f16(c02, wb.val[0], va0, L0); c03 = vfmlalq_laneq_high_f16(c03, wb.val[0], va0, L0); \
        c00 = vfmlalq_laneq_low_f16(c00, wa.val[1], va0, L1); c01 = vfmlalq_laneq_high_f16(c01, wa.val[1], va0, L1); \
        c02 = vfmlalq_laneq_low_f16(c02, wb.val[1], va0, L1); c03 = vfmlalq_laneq_high_f16(c03, wb.val[1], va0, L1); \
    } while (0)
            ORE_FHM_P1(0, 1); ORE_FHM_P1(2, 3); ORE_FHM_P1(4, 5); ORE_FHM_P1(6, 7);
#undef ORE_FHM_P1
        }
        for (; k < K; k += 2) {
            const float16x8x2_t wa = vld2q_f16(wp), wb = vld2q_f16(wp + 16);
            wp += w_kstride;
            const float16x8_t s0 = vdupq_n_f16(a0[k]);
            c00 = vfmlalq_low_f16(c00, wa.val[0], s0); c01 = vfmlalq_high_f16(c01, wa.val[0], s0);
            c02 = vfmlalq_low_f16(c02, wb.val[0], s0); c03 = vfmlalq_high_f16(c03, wb.val[0], s0);
            if (k + 1 < K) {
                const float16x8_t s1 = vdupq_n_f16(a0[k + 1]);
                c00 = vfmlalq_low_f16(c00, wa.val[1], s1); c01 = vfmlalq_high_f16(c01, wa.val[1], s1);
                c02 = vfmlalq_low_f16(c02, wb.val[1], s1); c03 = vfmlalq_high_f16(c03, wb.val[1], s1);
            }
        }
        neon_f16_store_row(Y_f32 ? Y_f32 + (size_t) m * (size_t) N : NULL, Y_f16 ? Y_f16 + (size_t) m * (size_t) N : NULL, N, n, c00, c01, c02, c03, relu, res_f16 ? res_f16 + (size_t) m * (size_t) N : NULL, res_f32 ? res_f32 + (size_t) m * (size_t) N : NULL);
    }
}

ORE_EYES_FP16
void ore_eyes_neon_gemm_f16(const uint16_t * A_u16, const uint16_t * Wp_u16, const float * b,
                            float * Y_f32, uint16_t * Y_f16_u16,
                            int M, int N, int K, int Np, int Kp, int relu,
                            const uint16_t * res_f16_u16, const float * res_f32) {
    const float16_t * A       = (const float16_t *) A_u16;
    const float16_t * wp      = (const float16_t *) Wp_u16;
    float16_t *       Y_f16   = (float16_t *) Y_f16_u16;
    const float16_t * res_f16 = (const float16_t *) res_f16_u16;
    int               n       = 0;
    for (; n + 32 <= Np; n += 32) {
        neon_f16_strip16(A, wp,      64, b, Y_f32, Y_f16, M, N, K, n,      relu, res_f16, res_f32);
        neon_f16_strip16(A, wp + 32, 64, b, Y_f32, Y_f16, M, N, K, n + 16, relu, res_f16, res_f32);
        wp += (size_t) 32 * (size_t) Kp;
    }
    if (n < Np) {
        neon_f16_strip16(A, wp, 32, b, Y_f32, Y_f16, M, N, K, n, relu, res_f16, res_f32);
    }
}

ORE_EYES_FP16
void ore_eyes_neon_gemm_f16_s8g32(const uint16_t * A_u16, const uint8_t * W_s8g32, const float * b,
                                  float * Y_f32, uint16_t * Y_f16_u16,
                                  int M, int N, int K, int Np, int Kp, int relu,
                                  const float * res_f32, uint16_t * scratch_Bp_u16) {
    const float16_t * A          = (const float16_t *) A_u16;
    float16_t *       Y_f16      = (float16_t *) Y_f16_u16;
    float16_t *       scratch_Bp = (float16_t *) scratch_Bp_u16;
    const uint8_t *   wp         = W_s8g32;
    const size_t      sb32       = ore_eyes_s8g32_strip_bytes(32, Kp);
    int               n          = 0;
    for (; n + 32 <= Np; n += 32) {
        ore_eyes_neon_unpack_s8g32_strip(wp, scratch_Bp_u16, 32, Kp);
        wp += sb32;
        neon_f16_strip16(A, scratch_Bp,      64, b, Y_f32, Y_f16, M, N, K, n,      relu, NULL, res_f32);
        neon_f16_strip16(A, scratch_Bp + 32, 64, b, Y_f32, Y_f16, M, N, K, n + 16, relu, NULL, res_f32);
    }
    if (n < Np) {
        ore_eyes_neon_unpack_s8g32_strip(wp, scratch_Bp_u16, 16, Kp);
        neon_f16_strip16(A, scratch_Bp, 32, b, Y_f32, Y_f16, M, N, K, n, relu, NULL, res_f32);
    }
}

ORE_EYES_FP16
void ore_eyes_neon_dw2_f16(const uint16_t * xp_u16, const uint16_t * w_u16, const uint16_t * b_u16,
                           uint16_t * y_u16, int H, int W, int C, int K) {
    const float16_t * xp = (const float16_t *) xp_u16;
    const float16_t * w  = (const float16_t *) w_u16;
    const float16_t * b  = (const float16_t *) b_u16;
    float16_t *       y  = (float16_t *) y_u16;
    const int         Wp = W + K - 1;

    if (K == 5 && (C & 15) == 0) {
        for (int ho = 0; ho < H; ++ho) {
            for (int c = 0; c < C; c += 16) {
                const float16x8_t b0 = vld1q_f16(b + c), b1 = vld1q_f16(b + c + 8);
                int               wo = 0;
                for (; wo + 4 <= W; wo += 4) {
                    float16x8_t s00 = b0, s01 = b1, s10 = b0, s11 = b1;
                    float16x8_t s20 = b0, s21 = b1, s30 = b0, s31 = b1;
                    for (int ki = 0; ki < 5; ++ki) {
                        const float16_t * xr = xp + ((size_t) (ho + ki) * (size_t) Wp + (size_t) wo) * (size_t) C + c;
                        const float16_t * wr = w + (size_t) (ki * 5) * (size_t) C + c;
                        float16x8_t x0a = vld1q_f16(xr),           x0b = vld1q_f16(xr + 8);
                        float16x8_t x1a = vld1q_f16(xr + C),       x1b = vld1q_f16(xr + C + 8);
                        float16x8_t x2a = vld1q_f16(xr + 2 * C),   x2b = vld1q_f16(xr + 2 * C + 8);
                        float16x8_t x3a = vld1q_f16(xr + 3 * C),   x3b = vld1q_f16(xr + 3 * C + 8);
                        float16x8_t wa  = vld1q_f16(wr),           wb  = vld1q_f16(wr + 8);
                        s00 = vfmaq_f16(s00, x0a, wa); s01 = vfmaq_f16(s01, x0b, wb);
                        s10 = vfmaq_f16(s10, x1a, wa); s11 = vfmaq_f16(s11, x1b, wb);
                        s20 = vfmaq_f16(s20, x2a, wa); s21 = vfmaq_f16(s21, x2b, wb);
                        s30 = vfmaq_f16(s30, x3a, wa); s31 = vfmaq_f16(s31, x3b, wb);
                        const float16x8_t x4a = vld1q_f16(xr + 4 * C), x4b = vld1q_f16(xr + 4 * C + 8);
                        wa = vld1q_f16(wr + C); wb = vld1q_f16(wr + C + 8);
                        s00 = vfmaq_f16(s00, x1a, wa); s01 = vfmaq_f16(s01, x1b, wb);
                        s10 = vfmaq_f16(s10, x2a, wa); s11 = vfmaq_f16(s11, x2b, wb);
                        s20 = vfmaq_f16(s20, x3a, wa); s21 = vfmaq_f16(s21, x3b, wb);
                        s30 = vfmaq_f16(s30, x4a, wa); s31 = vfmaq_f16(s31, x4b, wb);
                        x0a = vld1q_f16(xr + 5 * C); x0b = vld1q_f16(xr + 5 * C + 8);
                        wa = vld1q_f16(wr + 2 * C); wb = vld1q_f16(wr + 2 * C + 8);
                        s00 = vfmaq_f16(s00, x2a, wa); s01 = vfmaq_f16(s01, x2b, wb);
                        s10 = vfmaq_f16(s10, x3a, wa); s11 = vfmaq_f16(s11, x3b, wb);
                        s20 = vfmaq_f16(s20, x4a, wa); s21 = vfmaq_f16(s21, x4b, wb);
                        s30 = vfmaq_f16(s30, x0a, wa); s31 = vfmaq_f16(s31, x0b, wb);
                        x1a = vld1q_f16(xr + 6 * C); x1b = vld1q_f16(xr + 6 * C + 8);
                        wa = vld1q_f16(wr + 3 * C); wb = vld1q_f16(wr + 3 * C + 8);
                        s00 = vfmaq_f16(s00, x3a, wa); s01 = vfmaq_f16(s01, x3b, wb);
                        s10 = vfmaq_f16(s10, x4a, wa); s11 = vfmaq_f16(s11, x4b, wb);
                        s20 = vfmaq_f16(s20, x0a, wa); s21 = vfmaq_f16(s21, x0b, wb);
                        s30 = vfmaq_f16(s30, x1a, wa); s31 = vfmaq_f16(s31, x1b, wb);
                        x2a = vld1q_f16(xr + 7 * C); x2b = vld1q_f16(xr + 7 * C + 8);
                        wa = vld1q_f16(wr + 4 * C); wb = vld1q_f16(wr + 4 * C + 8);
                        s00 = vfmaq_f16(s00, x4a, wa); s01 = vfmaq_f16(s01, x4b, wb);
                        s10 = vfmaq_f16(s10, x0a, wa); s11 = vfmaq_f16(s11, x0b, wb);
                        s20 = vfmaq_f16(s20, x1a, wa); s21 = vfmaq_f16(s21, x1b, wb);
                        s30 = vfmaq_f16(s30, x2a, wa); s31 = vfmaq_f16(s31, x2b, wb);
                    }
                    float16_t * yo = y + ((size_t) ho * (size_t) W + (size_t) wo) * (size_t) C + c;
                    vst1q_f16(yo,         s00); vst1q_f16(yo + 8,         s01);
                    vst1q_f16(yo + C,     s10); vst1q_f16(yo + C + 8,     s11);
                    vst1q_f16(yo + 2 * C, s20); vst1q_f16(yo + 2 * C + 8, s21);
                    vst1q_f16(yo + 3 * C, s30); vst1q_f16(yo + 3 * C + 8, s31);
                }
                for (; wo < W; ++wo) {
                    float16x8_t s0 = b0, s1 = b1;
                    for (int ki = 0; ki < 5; ++ki) {
                        const float16_t * xr = xp + ((size_t) (ho + ki) * (size_t) Wp + (size_t) wo) * (size_t) C + c;
                        const float16_t * wr = w + (size_t) (ki * 5) * (size_t) C + c;
                        for (int kj = 0; kj < 5; ++kj) {
                            s0 = vfmaq_f16(s0, vld1q_f16(xr + (size_t) kj * (size_t) C),     vld1q_f16(wr + (size_t) kj * (size_t) C));
                            s1 = vfmaq_f16(s1, vld1q_f16(xr + (size_t) kj * (size_t) C + 8), vld1q_f16(wr + (size_t) kj * (size_t) C + 8));
                        }
                    }
                    float16_t * yo = y + ((size_t) ho * (size_t) W + (size_t) wo) * (size_t) C + c;
                    vst1q_f16(yo, s0); vst1q_f16(yo + 8, s1);
                }
            }
        }
        return;
    }
    if (K == 5 && (C & 7) == 0) {
        for (int c = 0; c < C; c += 8) {
            const float16x8_t vb = vld1q_f16(b + c);
            float16x8_t       vw[25];
            for (int k = 0; k < 25; ++k) vw[k] = vld1q_f16(w + (size_t) k * (size_t) C + c);
            for (int ho = 0; ho < H; ++ho) {
                int wo = 0;
                for (; wo + 4 <= W; wo += 4) {
                    float16x8_t s0 = vb, s1 = vb, s2 = vb, s3 = vb;
                    for (int ki = 0; ki < 5; ++ki) {
                        const float16_t *   xr = xp + ((size_t) (ho + ki) * (size_t) Wp + (size_t) wo) * (size_t) C + c;
                        const float16x8_t   x0 = vld1q_f16(xr),         x1 = vld1q_f16(xr + C);
                        const float16x8_t   x2 = vld1q_f16(xr + 2 * C), x3 = vld1q_f16(xr + 3 * C);
                        const float16x8_t   x4 = vld1q_f16(xr + 4 * C), x5 = vld1q_f16(xr + 5 * C);
                        const float16x8_t   x6 = vld1q_f16(xr + 6 * C), x7 = vld1q_f16(xr + 7 * C);
                        const float16x8_t * wk = &vw[ki * 5];
                        s0 = vfmaq_f16(s0, x0, wk[0]); s1 = vfmaq_f16(s1, x1, wk[0]); s2 = vfmaq_f16(s2, x2, wk[0]); s3 = vfmaq_f16(s3, x3, wk[0]);
                        s0 = vfmaq_f16(s0, x1, wk[1]); s1 = vfmaq_f16(s1, x2, wk[1]); s2 = vfmaq_f16(s2, x3, wk[1]); s3 = vfmaq_f16(s3, x4, wk[1]);
                        s0 = vfmaq_f16(s0, x2, wk[2]); s1 = vfmaq_f16(s1, x3, wk[2]); s2 = vfmaq_f16(s2, x4, wk[2]); s3 = vfmaq_f16(s3, x5, wk[2]);
                        s0 = vfmaq_f16(s0, x3, wk[3]); s1 = vfmaq_f16(s1, x4, wk[3]); s2 = vfmaq_f16(s2, x5, wk[3]); s3 = vfmaq_f16(s3, x6, wk[3]);
                        s0 = vfmaq_f16(s0, x4, wk[4]); s1 = vfmaq_f16(s1, x5, wk[4]); s2 = vfmaq_f16(s2, x6, wk[4]); s3 = vfmaq_f16(s3, x7, wk[4]);
                    }
                    float16_t * yo = y + ((size_t) ho * (size_t) W + (size_t) wo) * (size_t) C + c;
                    vst1q_f16(yo, s0); vst1q_f16(yo + C, s1); vst1q_f16(yo + 2 * C, s2); vst1q_f16(yo + 3 * C, s3);
                }
                for (; wo < W; ++wo) {
                    float16x8_t s0 = vb;
                    for (int ki = 0; ki < 5; ++ki) {
                        const float16_t * xr = xp + ((size_t) (ho + ki) * (size_t) Wp + (size_t) wo) * (size_t) C + c;
                        for (int kj = 0; kj < 5; ++kj) s0 = vfmaq_f16(s0, vld1q_f16(xr + (size_t) kj * (size_t) C), vw[ki * 5 + kj]);
                    }
                    vst1q_f16(y + ((size_t) ho * (size_t) W + (size_t) wo) * (size_t) C + c, s0);
                }
            }
        }
        return;
    }
    if (K == 3 && (C & 7) == 0) {
        for (int c = 0; c < C; c += 8) {
            const float16x8_t vb = vld1q_f16(b + c);
            float16x8_t       vw[9];
            for (int k = 0; k < 9; ++k) vw[k] = vld1q_f16(w + (size_t) k * (size_t) C + c);
            for (int ho = 0; ho < H; ++ho) {
                int wo = 0;
                for (; wo + 4 <= W; wo += 4) {
                    float16x8_t s0 = vb, s1 = vb, s2 = vb, s3 = vb;
                    for (int ki = 0; ki < 3; ++ki) {
                        const float16_t *   xr = xp + ((size_t) (ho + ki) * (size_t) Wp + (size_t) wo) * (size_t) C + c;
                        const float16x8_t   x0 = vld1q_f16(xr),         x1 = vld1q_f16(xr + C);
                        const float16x8_t   x2 = vld1q_f16(xr + 2 * C), x3 = vld1q_f16(xr + 3 * C);
                        const float16x8_t   x4 = vld1q_f16(xr + 4 * C), x5 = vld1q_f16(xr + 5 * C);
                        const float16x8_t * wk = &vw[ki * 3];
                        s0 = vfmaq_f16(s0, x0, wk[0]); s1 = vfmaq_f16(s1, x1, wk[0]); s2 = vfmaq_f16(s2, x2, wk[0]); s3 = vfmaq_f16(s3, x3, wk[0]);
                        s0 = vfmaq_f16(s0, x1, wk[1]); s1 = vfmaq_f16(s1, x2, wk[1]); s2 = vfmaq_f16(s2, x3, wk[1]); s3 = vfmaq_f16(s3, x4, wk[1]);
                        s0 = vfmaq_f16(s0, x2, wk[2]); s1 = vfmaq_f16(s1, x3, wk[2]); s2 = vfmaq_f16(s2, x4, wk[2]); s3 = vfmaq_f16(s3, x5, wk[2]);
                    }
                    float16_t * yo = y + ((size_t) ho * (size_t) W + (size_t) wo) * (size_t) C + c;
                    vst1q_f16(yo, s0); vst1q_f16(yo + C, s1); vst1q_f16(yo + 2 * C, s2); vst1q_f16(yo + 3 * C, s3);
                }
                for (; wo < W; ++wo) {
                    float16x8_t s0 = vb;
                    for (int ki = 0; ki < 3; ++ki) {
                        const float16_t * xr = xp + ((size_t) (ho + ki) * (size_t) Wp + (size_t) wo) * (size_t) C + c;
                        for (int kj = 0; kj < 3; ++kj) s0 = vfmaq_f16(s0, vld1q_f16(xr + (size_t) kj * (size_t) C), vw[ki * 3 + kj]);
                    }
                    vst1q_f16(y + ((size_t) ho * (size_t) W + (size_t) wo) * (size_t) C + c, s0);
                }
            }
        }
        return;
    }
    for (int ho = 0; ho < H; ++ho) {
        for (int wo = 0; wo < W; ++wo) {
            float16_t * yo = y + ((size_t) ho * (size_t) W + (size_t) wo) * (size_t) C;
            memcpy(yo, b, (size_t) C * sizeof(float16_t));
            for (int ki = 0; ki < K; ++ki) {
                for (int kj = 0; kj < K; ++kj) {
                    const float16_t * xi = xp + ((size_t) (ho + ki) * (size_t) Wp + (size_t) (wo + kj)) * (size_t) C;
                    const float16_t * wk = w + ((size_t) ki * (size_t) K + (size_t) kj) * (size_t) C;
                    int               c  = 0;
                    for (; c + 8 <= C; c += 8)
                        vst1q_f16(yo + c, vfmaq_f16(vld1q_f16(yo + c), vld1q_f16(xi + c), vld1q_f16(wk + c)));
                    for (; c < C; ++c) yo[c] = (float16_t) ((float) yo[c] + (float) xi[c] * (float) wk[c]);
                }
            }
        }
    }
}

ORE_EYES_FP16
void ore_eyes_neon_dw2_valid_f16(const uint16_t * x_u16, const uint16_t * w_u16, const uint16_t * b_u16,
                                 float * y, int H, int W, int C, int K) {
    (void) H; (void) W;
    const float16_t * x  = (const float16_t *) x_u16;
    const float16_t * w  = (const float16_t *) w_u16;
    const float16_t * b  = (const float16_t *) b_u16;
    const int         KK = K * K;
    int               c  = 0;
    for (; c + 8 <= C; c += 8) {
        float32x4_t s0 = vcvt_f32_f16(vld1_f16(b + c));
        float32x4_t s1 = vcvt_f32_f16(vld1_f16(b + c + 4));
        for (int k = 0; k < KK; ++k) {
            const float16x8_t vx = vld1q_f16(x + (size_t) k * (size_t) C + c);
            const float16x8_t vw = vld1q_f16(w + (size_t) k * (size_t) C + c);
            s0 = vfmlalq_low_f16(s0, vx, vw);
            s1 = vfmlalq_high_f16(s1, vx, vw);
        }
        vst1q_f32(y + c, s0); vst1q_f32(y + c + 4, s1);
    }
    for (; c < C; ++c) {
        float s = (float) b[c];
        for (int k = 0; k < KK; ++k) s += (float) x[(size_t) k * (size_t) C + c] * (float) w[(size_t) k * (size_t) C + c];
        y[c] = s;
    }
}

ORE_EYES_FP16
void ore_eyes_neon_px_to_patches_f16(const uint8_t * px, uint16_t * dst_u16) {
    float16_t *       dst_22x22x16 = (float16_t *) dst_u16;
    const float32x4_t vscale       = vdupq_n_f32(1.0f / (255.0f * 0.165f));
    const float32x4_t vbias        = vdupq_n_f32(-0.421f / 0.165f);
    for (int r = 0; r < 22; ++r) {
        const uint8_t * r0      = px + (size_t) (r * 4 + 0) * 88u;
        const uint8_t * r1      = px + (size_t) (r * 4 + 1) * 88u;
        const uint8_t * r2      = px + (size_t) (r * 4 + 2) * 88u;
        const uint8_t * r3      = px + (size_t) (r * 4 + 3) * 88u;
        float16_t *     row_dst = dst_22x22x16 + (size_t) r * 22u * 16u;
        for (int c = 0; c + 2 <= 22; c += 2) {
            const uint16x8_t  u0   = vmovl_u8(vld1_u8(r0 + c * 4));
            const uint16x8_t  u1   = vmovl_u8(vld1_u8(r1 + c * 4));
            const uint16x8_t  u2   = vmovl_u8(vld1_u8(r2 + c * 4));
            const uint16x8_t  u3   = vmovl_u8(vld1_u8(r3 + c * 4));
            const float16x4_t p0_0 = vcvt_f16_f32(vfmaq_f32(vbias, vcvtq_f32_u32(vmovl_u16(vget_low_u16(u0))), vscale));
            const float16x4_t p1_0 = vcvt_f16_f32(vfmaq_f32(vbias, vcvtq_f32_u32(vmovl_high_u16(u0)),          vscale));
            const float16x4_t p0_1 = vcvt_f16_f32(vfmaq_f32(vbias, vcvtq_f32_u32(vmovl_u16(vget_low_u16(u1))), vscale));
            const float16x4_t p1_1 = vcvt_f16_f32(vfmaq_f32(vbias, vcvtq_f32_u32(vmovl_high_u16(u1)),          vscale));
            const float16x4_t p0_2 = vcvt_f16_f32(vfmaq_f32(vbias, vcvtq_f32_u32(vmovl_u16(vget_low_u16(u2))), vscale));
            const float16x4_t p1_2 = vcvt_f16_f32(vfmaq_f32(vbias, vcvtq_f32_u32(vmovl_high_u16(u2)),          vscale));
            const float16x4_t p0_3 = vcvt_f16_f32(vfmaq_f32(vbias, vcvtq_f32_u32(vmovl_u16(vget_low_u16(u3))), vscale));
            const float16x4_t p1_3 = vcvt_f16_f32(vfmaq_f32(vbias, vcvtq_f32_u32(vmovl_high_u16(u3)),          vscale));
            float16_t *       d0   = row_dst + (size_t) c * 16u;
            float16_t *       d1   = d0 + 16;
            vst1q_f16(d0,     vcombine_f16(p0_0, p0_1));
            vst1q_f16(d0 + 8, vcombine_f16(p0_2, p0_3));
            vst1q_f16(d1,     vcombine_f16(p1_0, p1_1));
            vst1q_f16(d1 + 8, vcombine_f16(p1_2, p1_3));
        }
    }
}

#endif  // ORE_EYES_HAS_FP16

// ============================================================================
// ARM64 DotProd INT8 kernel (ORE_EYES_DOTPROD = target("dotprod"))
// ============================================================================

#if ORE_EYES_HAS_DOTPROD

ORE_EYES_DOTPROD
void ore_eyes_neon_gemm_i8_u8(const float * A, const int8_t * W, const float * w_sc, const int32_t * w_sum,
                              const float * b, float * Y, int M, int N, int K,
                              int relu_in, int relu_out, const float * res_add,
                              uint8_t * scratch_buf, size_t scratch_bytes) {
    (void) w_sum; (void) relu_in;
    const int    Kp       = (K + 15) & ~15;
    const size_t sz_aq    = ((size_t) M * (size_t) Kp + 63u) & ~(size_t) 63u;
    const size_t sz_f     = ((size_t) M * sizeof(float) + 63u) & ~(size_t) 63u;
    const size_t need     = sz_aq + sz_f;
    uint8_t *    owned    = NULL;
    uint8_t *    base_buf = scratch_buf;
    if (!base_buf || scratch_bytes < need) {
        owned    = (uint8_t *) malloc(need);
        base_buf = owned;
        if (!base_buf) return;
    }
    int8_t * Aq  = (int8_t *) base_buf;
    float *  asc = (float *) (base_buf + sz_aq);

    for (int m = 0; m < M; ++m) {
        const float * am = A + (size_t) m * (size_t) K;
        float         mx = 0.0f;
        for (int k = 0; k < K; ++k) {
            const float a = fabsf(am[k]);
            if (a > mx) mx = a;
        }
        asc[m]           = mx > 0.0f ? mx / 127.0f : 0.0f;
        const float isc  = mx > 0.0f ? 127.0f / mx : 0.0f;
        int8_t *    dst  = Aq + (size_t) m * (size_t) Kp;
        for (int k = 0; k < K; ++k) {
            long q = llround((double) (am[k] * isc));
            if (q < -127) q = -127;
            if (q > 127) q = 127;
            dst[k] = (int8_t) q;
        }
        for (int k = K; k < Kp; ++k) dst[k] = 0;
    }
    for (int m = 0; m < M; ++m) {
        const int8_t * am = Aq + (size_t) m * (size_t) Kp;
        float *        ym = Y + (size_t) m * (size_t) N;
        const float    as = asc[m];
        int            n  = 0;
        for (; n + 4 <= N; n += 4) {
            const int8_t * w0 = W + (size_t) (n + 0) * (size_t) Kp;
            const int8_t * w1 = W + (size_t) (n + 1) * (size_t) Kp;
            const int8_t * w2 = W + (size_t) (n + 2) * (size_t) Kp;
            const int8_t * w3 = W + (size_t) (n + 3) * (size_t) Kp;
            int32x4_t      s0 = vdupq_n_s32(0), s1 = s0, s2 = s0, s3 = s0;
            for (int k = 0; k < Kp; k += 16) {
                const int8x16_t va = vld1q_s8(am + k);
                s0 = vdotq_s32(s0, va, vld1q_s8(w0 + k));
                s1 = vdotq_s32(s1, va, vld1q_s8(w1 + k));
                s2 = vdotq_s32(s2, va, vld1q_s8(w2 + k));
                s3 = vdotq_s32(s3, va, vld1q_s8(w3 + k));
            }
            const int32_t d[4] = { vaddvq_s32(s0), vaddvq_s32(s1), vaddvq_s32(s2), vaddvq_s32(s3) };
            for (int r = 0; r < 4; ++r) {
                float v = b[n + r] + (float) d[r] * as * w_sc[n + r];
                if (relu_out && v < 0.0f) v = 0.0f;
                if (res_add) v += res_add[(size_t) m * (size_t) N + (size_t) (n + r)];
                ym[n + r] = v;
            }
        }
        for (; n < N; ++n) {
            const int8_t * wn = W + (size_t) n * (size_t) Kp;
            int32x4_t      s0 = vdupq_n_s32(0);
            for (int k = 0; k < Kp; k += 16) s0 = vdotq_s32(s0, vld1q_s8(am + k), vld1q_s8(wn + k));
            float v = b[n] + (float) vaddvq_s32(s0) * as * w_sc[n];
            if (relu_out && v < 0.0f) v = 0.0f;
            if (res_add) v += res_add[(size_t) m * (size_t) N + (size_t) n];
            ym[n] = v;
        }
    }
    free(owned);
}

#endif  // ORE_EYES_HAS_DOTPROD

#endif  // ORE_ARM64
