// ore_eyes_i8mm.c - ARM64 I8MM (USMMLA u8*s8 -> s32) kernels with per-function
// target("i8mm") attributes so no per-file compiler flags are needed.
// Called ONLY when runtime CPU detection confirms FEAT_I8MM == 1.
#include "ore_eyes_internal.h"

#if ORE_EYES_HAS_I8MM

#include <arm_neon.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>

void ore_eyes_i8mm_pack_w(const float * src, int8_t * dst, float * sc_out, int32_t * sum_out, int N, int K) {
    const int Kp  = (K + 7) & ~7;
    const int Np  = (N + 1) & ~1;
    int8_t *  tmp = (int8_t *) calloc((size_t) Np * (size_t) Kp, 1);
    if (!tmp) return;
    for (int n = 0; n < N; ++n) {
        const float * wn = src + (size_t) n * (size_t) K;
        float         mx = 0.0f;
        for (int k = 0; k < K; ++k) {
            const float a = fabsf(wn[k]);
            if (a > mx) mx = a;
        }
        sc_out[n]         = mx > 0.0f ? mx / 127.0f : 1.0f;
        const float isc   = mx > 0.0f ? 127.0f / mx : 0.0f;
        int32_t     s     = 0;
        for (int k = 0; k < K; ++k) {
            long q = llround((double) (wn[k] * isc));
            if (q < -127) q = -127;
            if (q > 127) q = 127;
            tmp[(size_t) n * (size_t) Kp + (size_t) k] = (int8_t) q;
            s += (int32_t) q;
        }
        sum_out[n] = s;
    }
    int8_t * d = dst;
    for (int n = 0; n < Np; n += 2) {
        const int8_t * r0 = tmp + (size_t) n * (size_t) Kp;
        const int8_t * r1 = tmp + (size_t) (n + 1) * (size_t) Kp;
        for (int k = 0; k < Kp; k += 8) {
            memcpy(d, r0 + k, 8); d += 8;
            memcpy(d, r1 + k, 8); d += 8;
        }
    }
    free(tmp);
}

ORE_EYES_I8MM
void ore_eyes_i8mm_gemm_u8_s8(const float * A, const int8_t * Wp, const float * w_sc, const int32_t * w_sum,
                              const float * b, float * Y, int M, int N, int K,
                              int relu_in, int relu_out, const float * res_add,
                              uint8_t * scratch_buf, size_t scratch_bytes) {
    const int    Kp       = (K + 7) & ~7;
    const int    Mp       = (M + 1) & ~1;
    const int    Np       = (N + 1) & ~1;
    const size_t sz_aq    = ((size_t) Mp * (size_t) Kp + 63u) & ~(size_t) 63u;
    const size_t sz_ap    = sz_aq;
    const size_t sz_f     = ((size_t) Mp * sizeof(float) + 63u) & ~(size_t) 63u;
    const size_t need     = sz_aq + sz_ap + 2u * sz_f;
    uint8_t *    owned    = NULL;
    uint8_t *    base_buf = scratch_buf;
    if (!base_buf || scratch_bytes < need) {
        owned    = (uint8_t *) malloc(need);
        base_buf = owned;
        if (!base_buf) return;
    }
    uint8_t * Aq  = base_buf;
    uint8_t * Ap  = Aq + sz_aq;
    float *   asc = (float *) (Ap + sz_ap);
    float *   azp = (float *) ((uint8_t *) asc + sz_f);
    memset(Aq, 0, (size_t) Mp * (size_t) Kp);
    memset(asc, 0, (size_t) Mp * sizeof(float));
    memset(azp, 0, (size_t) Mp * sizeof(float));

    for (int m = 0; m < M; ++m) {
        const float * am = A + (size_t) m * (size_t) K;
        float         mn = relu_in ? 0.0f : am[0], mx = am[0];
        for (int k = 0; k < K; ++k) {
            if (am[k] < mn) mn = am[k];
            if (am[k] > mx) mx = am[k];
        }
        const float rng = mx - mn;
        asc[m]          = rng > 0.0f ? rng / 255.0f : 0.0f;
        azp[m]          = mn;
        const float ias = rng > 0.0f ? 255.0f / rng : 0.0f;
        uint8_t *   dst = Aq + (size_t) m * (size_t) Kp;
        for (int k = 0; k < K; ++k) {
            long q = llround((double) ((am[k] - mn) * ias));
            if (q < 0) q = 0;
            if (q > 255) q = 255;
            dst[k] = (uint8_t) q;
        }
    }

    for (int m = 0; m < Mp; m += 2) {
        const uint8_t * r0 = Aq + (size_t) m * (size_t) Kp;
        const uint8_t * r1 = Aq + (size_t) (m + 1) * (size_t) Kp;
        uint8_t *       d  = Ap + (size_t) m * (size_t) Kp;
        for (int k = 0; k < Kp; k += 8) {
            memcpy(d, r0 + k, 8); d += 8;
            memcpy(d, r1 + k, 8); d += 8;
        }
    }

    int m = 0;
    for (; m + 4 <= Mp; m += 4) {
        const uint8_t * ap0 = Ap + (size_t) (m + 0) * (size_t) Kp;
        const uint8_t * ap1 = Ap + (size_t) (m + 2) * (size_t) Kp;
        int             n   = 0;
        for (; n + 8 <= Np; n += 8) {
            const int8_t * w0 = Wp + (size_t) (n + 0) * (size_t) Kp;
            const int8_t * w1 = Wp + (size_t) (n + 2) * (size_t) Kp;
            const int8_t * w2 = Wp + (size_t) (n + 4) * (size_t) Kp;
            const int8_t * w3 = Wp + (size_t) (n + 6) * (size_t) Kp;
            int32x4_t c00 = vdupq_n_s32(0), c01 = c00, c02 = c00, c03 = c00;
            int32x4_t c10 = c00, c11 = c00, c12 = c00, c13 = c00;
            for (int k = 0; k < Kp * 2; k += 16) {
                const uint8x16_t va0 = vld1q_u8(ap0 + k), va1 = vld1q_u8(ap1 + k);
                const int8x16_t  vb0 = vld1q_s8(w0 + k),  vb1 = vld1q_s8(w1 + k);
                const int8x16_t  vb2 = vld1q_s8(w2 + k),  vb3 = vld1q_s8(w3 + k);
                c00 = vusmmlaq_s32(c00, va0, vb0); c01 = vusmmlaq_s32(c01, va0, vb1);
                c02 = vusmmlaq_s32(c02, va0, vb2); c03 = vusmmlaq_s32(c03, va0, vb3);
                c10 = vusmmlaq_s32(c10, va1, vb0); c11 = vusmmlaq_s32(c11, va1, vb1);
                c12 = vusmmlaq_s32(c12, va1, vb2); c13 = vusmmlaq_s32(c13, va1, vb3);
            }
            int32_t t0[4][4], t1[4][4];
            vst1q_s32(t0[0], c00); vst1q_s32(t0[1], c01); vst1q_s32(t0[2], c02); vst1q_s32(t0[3], c03);
            vst1q_s32(t1[0], c10); vst1q_s32(t1[1], c11); vst1q_s32(t1[2], c12); vst1q_s32(t1[3], c13);
            for (int r = 0; r < 4; ++r) {
                const int mr = m + r;
                if (mr >= M) break;
                const int32_t (*tp)[4] = (r < 2) ? t0 : t1;
                const int      sub     = (r & 1) * 2;
                float *        ym      = Y + (size_t) mr * (size_t) N;
                for (int g = 0; g < 4; ++g) {
                    for (int j = 0; j < 2; ++j) {
                        const int nj = n + g * 2 + j;
                        if (nj >= N) break;
                        float v = b[nj] + w_sc[nj] * (asc[mr] * (float) tp[g][sub + j] + azp[mr] * (float) w_sum[nj]);
                        if (relu_out && v < 0.0f) v = 0.0f;
                        if (res_add) v += res_add[(size_t) mr * (size_t) N + (size_t) nj];
                        ym[nj] = v;
                    }
                }
            }
        }
        for (; n < Np; n += 2) {
            const int8_t * w0  = Wp + (size_t) n * (size_t) Kp;
            int32x4_t      c00 = vdupq_n_s32(0), c10 = c00;
            for (int k = 0; k < Kp * 2; k += 16) {
                const int8x16_t vb0 = vld1q_s8(w0 + k);
                c00 = vusmmlaq_s32(c00, vld1q_u8(ap0 + k), vb0);
                c10 = vusmmlaq_s32(c10, vld1q_u8(ap1 + k), vb0);
            }
            int32_t d0[4], d1[4];
            vst1q_s32(d0, c00); vst1q_s32(d1, c10);
            for (int r = 0; r < 4; ++r) {
                const int mr = m + r;
                if (mr >= M) break;
                const int32_t * dp  = (r < 2) ? d0 : d1;
                const int       sub = (r & 1) * 2;
                for (int j = 0; j < 2 && n + j < N; ++j) {
                    const int nj = n + j;
                    float     v  = b[nj] + w_sc[nj] * (asc[mr] * (float) dp[sub + j] + azp[mr] * (float) w_sum[nj]);
                    if (relu_out && v < 0.0f) v = 0.0f;
                    if (res_add) v += res_add[(size_t) mr * (size_t) N + (size_t) nj];
                    Y[(size_t) mr * (size_t) N + (size_t) nj] = v;
                }
            }
        }
    }
    for (; m < Mp; m += 2) {
        const uint8_t * ap0 = Ap + (size_t) m * (size_t) Kp;
        for (int n = 0; n < Np; n += 2) {
            const int8_t * w0  = Wp + (size_t) n * (size_t) Kp;
            int32x4_t      c00 = vdupq_n_s32(0);
            for (int k = 0; k < Kp * 2; k += 16) c00 = vusmmlaq_s32(c00, vld1q_u8(ap0 + k), vld1q_s8(w0 + k));
            int32_t d0[4];
            vst1q_s32(d0, c00);
            for (int r = 0; r < 2 && m + r < M; ++r) {
                const int mr = m + r;
                for (int j = 0; j < 2 && n + j < N; ++j) {
                    const int nj = n + j;
                    float     v  = b[nj] + w_sc[nj] * (asc[mr] * (float) d0[r * 2 + j] + azp[mr] * (float) w_sum[nj]);
                    if (relu_out && v < 0.0f) v = 0.0f;
                    if (res_add) v += res_add[(size_t) mr * (size_t) N + (size_t) nj];
                    Y[(size_t) mr * (size_t) N + (size_t) nj] = v;
                }
            }
        }
    }
    free(owned);
}

#endif  // ORE_EYES_HAS_I8MM
