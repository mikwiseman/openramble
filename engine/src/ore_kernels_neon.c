// ore_kernels_neon.c - arm64 kernels (NEON with the dot-product extension,
// which every arm64 core since 2018 has).
#include "ore_kernels.h"

#if ORE_ARM64

#include <arm_neon.h>

#if defined(_MSC_VER)
#define ORE_DOTPROD
#elif defined(__clang__)
#define ORE_DOTPROD __attribute__((target("dotprod")))
#else
#define ORE_DOTPROD __attribute__((target("+dotprod")))
#endif

// Frame f of block tb, columns [4 * k4, 4 * k4 + 4).
ORE_INLINE int8_t * qcell(const ore_qact * a, int tb, int k4, int f) {
    return a->q + (((size_t) tb * (size_t) (a->n / 4) + (size_t) k4) * ORE_FB + (size_t) f) * 4;
}

// ---- quantize ---------------------------------------------------------------

static void quantize_q8k_neon(const float * x, size_t xstride, int tb0, int tb1, ore_qact * out) {
    const int nb = out->nb;
    for (int tb = tb0; tb < tb1; ++tb) {
        for (int f = 0; f < ORE_FB; ++f) {
            const int     t   = tb * ORE_FB + f;
            const float * row = x + (size_t) t * xstride;
            for (int b = 0; b < nb; ++b) {
                int8_t  tmp[256];
                int32_t sums[8] = { 0 };
                float   d       = 0.0f;
                float   mx      = 0.0f;
                if (t < out->rows) {
                    const float * p   = row + b * 256;
                    float32x4_t   mx0 = vld1q_f32(p), mx1 = vld1q_f32(p + 4);
                    float32x4_t   mn0 = mx0, mn1 = mx1;
                    for (int j = 8; j < 256; j += 8) {
                        const float32x4_t a = vld1q_f32(p + j), c = vld1q_f32(p + j + 4);
                        mx0 = vmaxq_f32(mx0, a);
                        mn0 = vminq_f32(mn0, a);
                        mx1 = vmaxq_f32(mx1, c);
                        mn1 = vminq_f32(mn1, c);
                    }
                    const float vmax = vmaxvq_f32(vmaxq_f32(mx0, mx1));
                    const float vmin = vminvq_f32(vminq_f32(mn0, mn1));
                    mx               = (-vmin > vmax) ? vmin : vmax;
                }
                if (mx != 0.0f) {
                    const float * p      = row + b * 256;
                    const float   iscale = -127.f / mx;
                    for (int g = 0; g < 8; ++g) {
                        const float * pg = p + g * 32;
                        int8x16_t     qv[2];
                        for (int h = 0; h < 2; ++h) {
                            const int32x4_t i0 = vcvtnq_s32_f32(vmulq_n_f32(vld1q_f32(pg + h * 16), iscale));
                            const int32x4_t i1 = vcvtnq_s32_f32(vmulq_n_f32(vld1q_f32(pg + h * 16 + 4), iscale));
                            const int32x4_t i2 = vcvtnq_s32_f32(vmulq_n_f32(vld1q_f32(pg + h * 16 + 8), iscale));
                            const int32x4_t i3 = vcvtnq_s32_f32(vmulq_n_f32(vld1q_f32(pg + h * 16 + 12), iscale));
                            const int16x8_t s0 = vcombine_s16(vqmovn_s32(i0), vqmovn_s32(i1));
                            const int16x8_t s1 = vcombine_s16(vqmovn_s32(i2), vqmovn_s32(i3));
                            qv[h]              = vcombine_s8(vqmovn_s16(s0), vqmovn_s16(s1));
                            vst1q_s8(tmp + g * 32 + h * 16, qv[h]);
                        }
                        sums[g] = vaddvq_s16(vaddq_s16(vpaddlq_s8(qv[0]), vpaddlq_s8(qv[1])));
                    }
                    d = 1.0f / iscale;
                } else {
                    memset(tmp, 0, sizeof tmp);
                }
                int8_t * dst = qcell(out, tb, b * 64, f);
                for (int c = 0; c < 64; ++c) memcpy(dst + (size_t) c * 64, tmp + 4 * c, 4);
                out->d[((size_t) tb * nb + b) * ORE_FB + f] = d;
                for (int g = 0; g < 8; ++g) out->gs[(((size_t) tb * nb + b) * 8 + g) * ORE_FB + f] = sums[g];
            }
        }
    }
}

static void quantize_q80_neon(const float * x, size_t xstride, int tb0, int tb1, ore_qact * out) {
    const int nb = out->nb;
    for (int tb = tb0; tb < tb1; ++tb) {
        for (int f = 0; f < ORE_FB; ++f) {
            const int     t   = tb * ORE_FB + f;
            const float * row = x + (size_t) t * xstride;
            for (int b = 0; b < nb; ++b) {
                int8_t tmp[32];
                float  d = 0.0f;
                if (t < out->rows) {
                    const float * p = row + b * 32;
                    float32x4_t   v[8];
                    float32x4_t   am = vdupq_n_f32(0.0f);
                    for (int j = 0; j < 8; ++j) {
                        v[j] = vld1q_f32(p + 4 * j);
                        am   = vmaxq_f32(am, vabsq_f32(v[j]));
                    }
                    const float amax = vmaxvq_f32(am);
                    const float dd   = amax / 127.0f;
                    const float id   = dd != 0.0f ? 1.0f / dd : 0.0f;
                    d                = vgetq_lane_f32(vcvt_f32_f16(vcvt_f16_f32(vdupq_n_f32(dd))), 0);
                    for (int h = 0; h < 2; ++h) {
                        const int32x4_t i0 = vcvtnq_s32_f32(vmulq_n_f32(v[h * 4 + 0], id));
                        const int32x4_t i1 = vcvtnq_s32_f32(vmulq_n_f32(v[h * 4 + 1], id));
                        const int32x4_t i2 = vcvtnq_s32_f32(vmulq_n_f32(v[h * 4 + 2], id));
                        const int32x4_t i3 = vcvtnq_s32_f32(vmulq_n_f32(v[h * 4 + 3], id));
                        const int16x8_t s0 = vcombine_s16(vqmovn_s32(i0), vqmovn_s32(i1));
                        const int16x8_t s1 = vcombine_s16(vqmovn_s32(i2), vqmovn_s32(i3));
                        vst1q_s8(tmp + h * 16, vcombine_s8(vqmovn_s16(s0), vqmovn_s16(s1)));
                    }
                } else {
                    memset(tmp, 0, sizeof tmp);
                }
                int8_t * dst = qcell(out, tb, b * 8, f);
                for (int c = 0; c < 8; ++c) memcpy(dst + (size_t) c * 64, tmp + 4 * c, 4);
                out->d[((size_t) tb * nb + b) * ORE_FB + f] = d;
            }
        }
    }
}

// ---- Q4_K product -----------------------------------------------------------

// One 16-frame block against two weight rows, in vectors of four frames (one
// function per number of vectors, so the last block of a clip does no more
// than it must). Four 4-bit weights are read straight from the model file,
// widened to bytes in a general register, broadcast, and dotted with four
// columns of every frame, so each lane of the accumulator is one frame's sum;
// the group scale is applied once per group, and nothing is ever added across
// a register. Every register has its own named variable, because GCC keeps
// small arrays of vectors in memory.
ORE_DOTPROD
static void q4k_block_neon_1(const uint8_t * w0, const uint8_t * w1, const ore_q4k_hdr * h0,
        const ore_q4k_hdr * h1, int nb, const int8_t * A, const int32_t * G, const float * D, float * o0,
        float * o1) {
    float32x4_t s00 = vdupq_n_f32(0.0f);
    float32x4_t s10 = vdupq_n_f32(0.0f);
    for (int b = 0; b < nb; ++b) {
        const uint8_t * q0 = w0 + (size_t) b * ORE_Q4K_BYTES + 16;
        const uint8_t * q1 = w1 + (size_t) b * ORE_Q4K_BYTES + 16;
        int32x4_t S00 = vdupq_n_s32(0);
        int32x4_t S10 = vdupq_n_s32(0);
        int32x4_t M00 = vdupq_n_s32(0);
        int32x4_t M10 = vdupq_n_s32(0);
        for (int g = 0; g < 8; ++g) {
            int32x4_t a00 = vdupq_n_s32(0);
            int32x4_t a10 = vdupq_n_s32(0);
            // Groups 2j and 2j + 1 are the low and high halves of the same 32 bytes.
            const uint8_t * p0 = q0 + (g >> 1) * 32;
            const uint8_t * p1 = q1 + (g >> 1) * 32;
            const int       sh = (g & 1) * 4;
            const int8_t *  Ag = A + ((size_t) b * 64 + (size_t) g * 8) * 64;
            for (int c = 0; c < 8; ++c) {
                uint32_t v0, v1;
                memcpy(&v0, p0 + 4 * c, 4);
                memcpy(&v1, p1 + 4 * c, 4);
                const int8x16_t wb0 = vreinterpretq_s8_u32(vdupq_n_u32(((v0 >> sh) & 0x0f0f0f0fu)));
                const int8x16_t wb1 = vreinterpretq_s8_u32(vdupq_n_u32(((v1 >> sh) & 0x0f0f0f0fu)));
                const int8x16_t x0 = vld1q_s8(Ag + c * 64);
                a00 = vdotq_s32(a00, wb0, x0);
                a10 = vdotq_s32(a10, wb1, x0);
            }
            const int32x4_t sc0 = vdupq_n_s32((int32_t) h0[b].sm[g]);
            const int32x4_t mn0 = vdupq_n_s32((int32_t) h0[b].sm[8 + g]);
            const int32x4_t sc1 = vdupq_n_s32((int32_t) h1[b].sm[g]);
            const int32x4_t mn1 = vdupq_n_s32((int32_t) h1[b].sm[8 + g]);
            const int32_t * Gg = G + ((size_t) b * 8 + g) * ORE_FB;
            const int32x4_t g0 = vld1q_s32(Gg);
            S00 = vmlaq_s32(S00, a00, sc0);
            M00 = vmlaq_s32(M00, g0, mn0);
            S10 = vmlaq_s32(S10, a10, sc1);
            M10 = vmlaq_s32(M10, g0, mn1);
        }
        const float * Db = D + (size_t) b * ORE_FB;
        const float32x4_t dx0 = vld1q_f32(Db);
        s00 = vfmsq_f32(s00, vmulq_n_f32(dx0, h0[b].dmin), vcvtq_f32_s32(M00));
        s00 = vfmaq_f32(s00, vmulq_n_f32(dx0, h0[b].d), vcvtq_f32_s32(S00));
        s10 = vfmsq_f32(s10, vmulq_n_f32(dx0, h1[b].dmin), vcvtq_f32_s32(M10));
        s10 = vfmaq_f32(s10, vmulq_n_f32(dx0, h1[b].d), vcvtq_f32_s32(S10));
    }
    vst1q_f32(o0, s00);
    vst1q_f32(o1, s10);
}

ORE_DOTPROD
static void q4k_block_neon_2(const uint8_t * w0, const uint8_t * w1, const ore_q4k_hdr * h0,
        const ore_q4k_hdr * h1, int nb, const int8_t * A, const int32_t * G, const float * D, float * o0,
        float * o1) {
    float32x4_t s00 = vdupq_n_f32(0.0f), s01 = vdupq_n_f32(0.0f);
    float32x4_t s10 = vdupq_n_f32(0.0f), s11 = vdupq_n_f32(0.0f);
    for (int b = 0; b < nb; ++b) {
        const uint8_t * q0 = w0 + (size_t) b * ORE_Q4K_BYTES + 16;
        const uint8_t * q1 = w1 + (size_t) b * ORE_Q4K_BYTES + 16;
        int32x4_t S00 = vdupq_n_s32(0), S01 = vdupq_n_s32(0);
        int32x4_t S10 = vdupq_n_s32(0), S11 = vdupq_n_s32(0);
        int32x4_t M00 = vdupq_n_s32(0), M01 = vdupq_n_s32(0);
        int32x4_t M10 = vdupq_n_s32(0), M11 = vdupq_n_s32(0);
        for (int g = 0; g < 8; ++g) {
            int32x4_t a00 = vdupq_n_s32(0), a01 = vdupq_n_s32(0);
            int32x4_t a10 = vdupq_n_s32(0), a11 = vdupq_n_s32(0);
            // Groups 2j and 2j + 1 are the low and high halves of the same 32 bytes.
            const uint8_t * p0 = q0 + (g >> 1) * 32;
            const uint8_t * p1 = q1 + (g >> 1) * 32;
            const int       sh = (g & 1) * 4;
            const int8_t *  Ag = A + ((size_t) b * 64 + (size_t) g * 8) * 64;
            for (int c = 0; c < 8; ++c) {
                uint32_t v0, v1;
                memcpy(&v0, p0 + 4 * c, 4);
                memcpy(&v1, p1 + 4 * c, 4);
                const int8x16_t wb0 = vreinterpretq_s8_u32(vdupq_n_u32(((v0 >> sh) & 0x0f0f0f0fu)));
                const int8x16_t wb1 = vreinterpretq_s8_u32(vdupq_n_u32(((v1 >> sh) & 0x0f0f0f0fu)));
                const int8x16_t x0 = vld1q_s8(Ag + c * 64);
                a00 = vdotq_s32(a00, wb0, x0);
                a10 = vdotq_s32(a10, wb1, x0);
                const int8x16_t x1 = vld1q_s8(Ag + c * 64 + 16);
                a01 = vdotq_s32(a01, wb0, x1);
                a11 = vdotq_s32(a11, wb1, x1);
            }
            const int32x4_t sc0 = vdupq_n_s32((int32_t) h0[b].sm[g]);
            const int32x4_t mn0 = vdupq_n_s32((int32_t) h0[b].sm[8 + g]);
            const int32x4_t sc1 = vdupq_n_s32((int32_t) h1[b].sm[g]);
            const int32x4_t mn1 = vdupq_n_s32((int32_t) h1[b].sm[8 + g]);
            const int32_t * Gg = G + ((size_t) b * 8 + g) * ORE_FB;
            const int32x4_t g0 = vld1q_s32(Gg);
            S00 = vmlaq_s32(S00, a00, sc0);
            M00 = vmlaq_s32(M00, g0, mn0);
            S10 = vmlaq_s32(S10, a10, sc1);
            M10 = vmlaq_s32(M10, g0, mn1);
            const int32x4_t g1 = vld1q_s32(Gg + 4);
            S01 = vmlaq_s32(S01, a01, sc0);
            M01 = vmlaq_s32(M01, g1, mn0);
            S11 = vmlaq_s32(S11, a11, sc1);
            M11 = vmlaq_s32(M11, g1, mn1);
        }
        const float * Db = D + (size_t) b * ORE_FB;
        const float32x4_t dx0 = vld1q_f32(Db);
        s00 = vfmsq_f32(s00, vmulq_n_f32(dx0, h0[b].dmin), vcvtq_f32_s32(M00));
        s00 = vfmaq_f32(s00, vmulq_n_f32(dx0, h0[b].d), vcvtq_f32_s32(S00));
        s10 = vfmsq_f32(s10, vmulq_n_f32(dx0, h1[b].dmin), vcvtq_f32_s32(M10));
        s10 = vfmaq_f32(s10, vmulq_n_f32(dx0, h1[b].d), vcvtq_f32_s32(S10));
        const float32x4_t dx1 = vld1q_f32(Db + 4);
        s01 = vfmsq_f32(s01, vmulq_n_f32(dx1, h0[b].dmin), vcvtq_f32_s32(M01));
        s01 = vfmaq_f32(s01, vmulq_n_f32(dx1, h0[b].d), vcvtq_f32_s32(S01));
        s11 = vfmsq_f32(s11, vmulq_n_f32(dx1, h1[b].dmin), vcvtq_f32_s32(M11));
        s11 = vfmaq_f32(s11, vmulq_n_f32(dx1, h1[b].d), vcvtq_f32_s32(S11));
    }
    vst1q_f32(o0, s00);
    vst1q_f32(o1, s10);
    vst1q_f32(o0 + 4, s01);
    vst1q_f32(o1 + 4, s11);
}

ORE_DOTPROD
static void q4k_block_neon_3(const uint8_t * w0, const uint8_t * w1, const ore_q4k_hdr * h0,
        const ore_q4k_hdr * h1, int nb, const int8_t * A, const int32_t * G, const float * D, float * o0,
        float * o1) {
    float32x4_t s00 = vdupq_n_f32(0.0f), s01 = vdupq_n_f32(0.0f), s02 = vdupq_n_f32(0.0f);
    float32x4_t s10 = vdupq_n_f32(0.0f), s11 = vdupq_n_f32(0.0f), s12 = vdupq_n_f32(0.0f);
    for (int b = 0; b < nb; ++b) {
        const uint8_t * q0 = w0 + (size_t) b * ORE_Q4K_BYTES + 16;
        const uint8_t * q1 = w1 + (size_t) b * ORE_Q4K_BYTES + 16;
        int32x4_t S00 = vdupq_n_s32(0), S01 = vdupq_n_s32(0), S02 = vdupq_n_s32(0);
        int32x4_t S10 = vdupq_n_s32(0), S11 = vdupq_n_s32(0), S12 = vdupq_n_s32(0);
        int32x4_t M00 = vdupq_n_s32(0), M01 = vdupq_n_s32(0), M02 = vdupq_n_s32(0);
        int32x4_t M10 = vdupq_n_s32(0), M11 = vdupq_n_s32(0), M12 = vdupq_n_s32(0);
        for (int g = 0; g < 8; ++g) {
            int32x4_t a00 = vdupq_n_s32(0), a01 = vdupq_n_s32(0), a02 = vdupq_n_s32(0);
            int32x4_t a10 = vdupq_n_s32(0), a11 = vdupq_n_s32(0), a12 = vdupq_n_s32(0);
            // Groups 2j and 2j + 1 are the low and high halves of the same 32 bytes.
            const uint8_t * p0 = q0 + (g >> 1) * 32;
            const uint8_t * p1 = q1 + (g >> 1) * 32;
            const int       sh = (g & 1) * 4;
            const int8_t *  Ag = A + ((size_t) b * 64 + (size_t) g * 8) * 64;
            for (int c = 0; c < 8; ++c) {
                uint32_t v0, v1;
                memcpy(&v0, p0 + 4 * c, 4);
                memcpy(&v1, p1 + 4 * c, 4);
                const int8x16_t wb0 = vreinterpretq_s8_u32(vdupq_n_u32(((v0 >> sh) & 0x0f0f0f0fu)));
                const int8x16_t wb1 = vreinterpretq_s8_u32(vdupq_n_u32(((v1 >> sh) & 0x0f0f0f0fu)));
                const int8x16_t x0 = vld1q_s8(Ag + c * 64);
                a00 = vdotq_s32(a00, wb0, x0);
                a10 = vdotq_s32(a10, wb1, x0);
                const int8x16_t x1 = vld1q_s8(Ag + c * 64 + 16);
                a01 = vdotq_s32(a01, wb0, x1);
                a11 = vdotq_s32(a11, wb1, x1);
                const int8x16_t x2 = vld1q_s8(Ag + c * 64 + 32);
                a02 = vdotq_s32(a02, wb0, x2);
                a12 = vdotq_s32(a12, wb1, x2);
            }
            const int32x4_t sc0 = vdupq_n_s32((int32_t) h0[b].sm[g]);
            const int32x4_t mn0 = vdupq_n_s32((int32_t) h0[b].sm[8 + g]);
            const int32x4_t sc1 = vdupq_n_s32((int32_t) h1[b].sm[g]);
            const int32x4_t mn1 = vdupq_n_s32((int32_t) h1[b].sm[8 + g]);
            const int32_t * Gg = G + ((size_t) b * 8 + g) * ORE_FB;
            const int32x4_t g0 = vld1q_s32(Gg);
            S00 = vmlaq_s32(S00, a00, sc0);
            M00 = vmlaq_s32(M00, g0, mn0);
            S10 = vmlaq_s32(S10, a10, sc1);
            M10 = vmlaq_s32(M10, g0, mn1);
            const int32x4_t g1 = vld1q_s32(Gg + 4);
            S01 = vmlaq_s32(S01, a01, sc0);
            M01 = vmlaq_s32(M01, g1, mn0);
            S11 = vmlaq_s32(S11, a11, sc1);
            M11 = vmlaq_s32(M11, g1, mn1);
            const int32x4_t g2 = vld1q_s32(Gg + 8);
            S02 = vmlaq_s32(S02, a02, sc0);
            M02 = vmlaq_s32(M02, g2, mn0);
            S12 = vmlaq_s32(S12, a12, sc1);
            M12 = vmlaq_s32(M12, g2, mn1);
        }
        const float * Db = D + (size_t) b * ORE_FB;
        const float32x4_t dx0 = vld1q_f32(Db);
        s00 = vfmsq_f32(s00, vmulq_n_f32(dx0, h0[b].dmin), vcvtq_f32_s32(M00));
        s00 = vfmaq_f32(s00, vmulq_n_f32(dx0, h0[b].d), vcvtq_f32_s32(S00));
        s10 = vfmsq_f32(s10, vmulq_n_f32(dx0, h1[b].dmin), vcvtq_f32_s32(M10));
        s10 = vfmaq_f32(s10, vmulq_n_f32(dx0, h1[b].d), vcvtq_f32_s32(S10));
        const float32x4_t dx1 = vld1q_f32(Db + 4);
        s01 = vfmsq_f32(s01, vmulq_n_f32(dx1, h0[b].dmin), vcvtq_f32_s32(M01));
        s01 = vfmaq_f32(s01, vmulq_n_f32(dx1, h0[b].d), vcvtq_f32_s32(S01));
        s11 = vfmsq_f32(s11, vmulq_n_f32(dx1, h1[b].dmin), vcvtq_f32_s32(M11));
        s11 = vfmaq_f32(s11, vmulq_n_f32(dx1, h1[b].d), vcvtq_f32_s32(S11));
        const float32x4_t dx2 = vld1q_f32(Db + 8);
        s02 = vfmsq_f32(s02, vmulq_n_f32(dx2, h0[b].dmin), vcvtq_f32_s32(M02));
        s02 = vfmaq_f32(s02, vmulq_n_f32(dx2, h0[b].d), vcvtq_f32_s32(S02));
        s12 = vfmsq_f32(s12, vmulq_n_f32(dx2, h1[b].dmin), vcvtq_f32_s32(M12));
        s12 = vfmaq_f32(s12, vmulq_n_f32(dx2, h1[b].d), vcvtq_f32_s32(S12));
    }
    vst1q_f32(o0, s00);
    vst1q_f32(o1, s10);
    vst1q_f32(o0 + 4, s01);
    vst1q_f32(o1 + 4, s11);
    vst1q_f32(o0 + 8, s02);
    vst1q_f32(o1 + 8, s12);
}

ORE_DOTPROD
static void q4k_block_neon_4(const uint8_t * w0, const uint8_t * w1, const ore_q4k_hdr * h0,
        const ore_q4k_hdr * h1, int nb, const int8_t * A, const int32_t * G, const float * D, float * o0,
        float * o1) {
    float32x4_t s00 = vdupq_n_f32(0.0f), s01 = vdupq_n_f32(0.0f), s02 = vdupq_n_f32(0.0f), s03 = vdupq_n_f32(0.0f);
    float32x4_t s10 = vdupq_n_f32(0.0f), s11 = vdupq_n_f32(0.0f), s12 = vdupq_n_f32(0.0f), s13 = vdupq_n_f32(0.0f);
    for (int b = 0; b < nb; ++b) {
        const uint8_t * q0 = w0 + (size_t) b * ORE_Q4K_BYTES + 16;
        const uint8_t * q1 = w1 + (size_t) b * ORE_Q4K_BYTES + 16;
        int32x4_t S00 = vdupq_n_s32(0), S01 = vdupq_n_s32(0), S02 = vdupq_n_s32(0), S03 = vdupq_n_s32(0);
        int32x4_t S10 = vdupq_n_s32(0), S11 = vdupq_n_s32(0), S12 = vdupq_n_s32(0), S13 = vdupq_n_s32(0);
        int32x4_t M00 = vdupq_n_s32(0), M01 = vdupq_n_s32(0), M02 = vdupq_n_s32(0), M03 = vdupq_n_s32(0);
        int32x4_t M10 = vdupq_n_s32(0), M11 = vdupq_n_s32(0), M12 = vdupq_n_s32(0), M13 = vdupq_n_s32(0);
        for (int g = 0; g < 8; ++g) {
            int32x4_t a00 = vdupq_n_s32(0), a01 = vdupq_n_s32(0), a02 = vdupq_n_s32(0), a03 = vdupq_n_s32(0);
            int32x4_t a10 = vdupq_n_s32(0), a11 = vdupq_n_s32(0), a12 = vdupq_n_s32(0), a13 = vdupq_n_s32(0);
            // Groups 2j and 2j + 1 are the low and high halves of the same 32 bytes.
            const uint8_t * p0 = q0 + (g >> 1) * 32;
            const uint8_t * p1 = q1 + (g >> 1) * 32;
            const int       sh = (g & 1) * 4;
            const int8_t *  Ag = A + ((size_t) b * 64 + (size_t) g * 8) * 64;
            for (int c = 0; c < 8; ++c) {
                uint32_t v0, v1;
                memcpy(&v0, p0 + 4 * c, 4);
                memcpy(&v1, p1 + 4 * c, 4);
                const int8x16_t wb0 = vreinterpretq_s8_u32(vdupq_n_u32(((v0 >> sh) & 0x0f0f0f0fu)));
                const int8x16_t wb1 = vreinterpretq_s8_u32(vdupq_n_u32(((v1 >> sh) & 0x0f0f0f0fu)));
                const int8x16_t x0 = vld1q_s8(Ag + c * 64);
                a00 = vdotq_s32(a00, wb0, x0);
                a10 = vdotq_s32(a10, wb1, x0);
                const int8x16_t x1 = vld1q_s8(Ag + c * 64 + 16);
                a01 = vdotq_s32(a01, wb0, x1);
                a11 = vdotq_s32(a11, wb1, x1);
                const int8x16_t x2 = vld1q_s8(Ag + c * 64 + 32);
                a02 = vdotq_s32(a02, wb0, x2);
                a12 = vdotq_s32(a12, wb1, x2);
                const int8x16_t x3 = vld1q_s8(Ag + c * 64 + 48);
                a03 = vdotq_s32(a03, wb0, x3);
                a13 = vdotq_s32(a13, wb1, x3);
            }
            const int32x4_t sc0 = vdupq_n_s32((int32_t) h0[b].sm[g]);
            const int32x4_t mn0 = vdupq_n_s32((int32_t) h0[b].sm[8 + g]);
            const int32x4_t sc1 = vdupq_n_s32((int32_t) h1[b].sm[g]);
            const int32x4_t mn1 = vdupq_n_s32((int32_t) h1[b].sm[8 + g]);
            const int32_t * Gg = G + ((size_t) b * 8 + g) * ORE_FB;
            const int32x4_t g0 = vld1q_s32(Gg);
            S00 = vmlaq_s32(S00, a00, sc0);
            M00 = vmlaq_s32(M00, g0, mn0);
            S10 = vmlaq_s32(S10, a10, sc1);
            M10 = vmlaq_s32(M10, g0, mn1);
            const int32x4_t g1 = vld1q_s32(Gg + 4);
            S01 = vmlaq_s32(S01, a01, sc0);
            M01 = vmlaq_s32(M01, g1, mn0);
            S11 = vmlaq_s32(S11, a11, sc1);
            M11 = vmlaq_s32(M11, g1, mn1);
            const int32x4_t g2 = vld1q_s32(Gg + 8);
            S02 = vmlaq_s32(S02, a02, sc0);
            M02 = vmlaq_s32(M02, g2, mn0);
            S12 = vmlaq_s32(S12, a12, sc1);
            M12 = vmlaq_s32(M12, g2, mn1);
            const int32x4_t g3 = vld1q_s32(Gg + 12);
            S03 = vmlaq_s32(S03, a03, sc0);
            M03 = vmlaq_s32(M03, g3, mn0);
            S13 = vmlaq_s32(S13, a13, sc1);
            M13 = vmlaq_s32(M13, g3, mn1);
        }
        const float * Db = D + (size_t) b * ORE_FB;
        const float32x4_t dx0 = vld1q_f32(Db);
        s00 = vfmsq_f32(s00, vmulq_n_f32(dx0, h0[b].dmin), vcvtq_f32_s32(M00));
        s00 = vfmaq_f32(s00, vmulq_n_f32(dx0, h0[b].d), vcvtq_f32_s32(S00));
        s10 = vfmsq_f32(s10, vmulq_n_f32(dx0, h1[b].dmin), vcvtq_f32_s32(M10));
        s10 = vfmaq_f32(s10, vmulq_n_f32(dx0, h1[b].d), vcvtq_f32_s32(S10));
        const float32x4_t dx1 = vld1q_f32(Db + 4);
        s01 = vfmsq_f32(s01, vmulq_n_f32(dx1, h0[b].dmin), vcvtq_f32_s32(M01));
        s01 = vfmaq_f32(s01, vmulq_n_f32(dx1, h0[b].d), vcvtq_f32_s32(S01));
        s11 = vfmsq_f32(s11, vmulq_n_f32(dx1, h1[b].dmin), vcvtq_f32_s32(M11));
        s11 = vfmaq_f32(s11, vmulq_n_f32(dx1, h1[b].d), vcvtq_f32_s32(S11));
        const float32x4_t dx2 = vld1q_f32(Db + 8);
        s02 = vfmsq_f32(s02, vmulq_n_f32(dx2, h0[b].dmin), vcvtq_f32_s32(M02));
        s02 = vfmaq_f32(s02, vmulq_n_f32(dx2, h0[b].d), vcvtq_f32_s32(S02));
        s12 = vfmsq_f32(s12, vmulq_n_f32(dx2, h1[b].dmin), vcvtq_f32_s32(M12));
        s12 = vfmaq_f32(s12, vmulq_n_f32(dx2, h1[b].d), vcvtq_f32_s32(S12));
        const float32x4_t dx3 = vld1q_f32(Db + 12);
        s03 = vfmsq_f32(s03, vmulq_n_f32(dx3, h0[b].dmin), vcvtq_f32_s32(M03));
        s03 = vfmaq_f32(s03, vmulq_n_f32(dx3, h0[b].d), vcvtq_f32_s32(S03));
        s13 = vfmsq_f32(s13, vmulq_n_f32(dx3, h1[b].dmin), vcvtq_f32_s32(M13));
        s13 = vfmaq_f32(s13, vmulq_n_f32(dx3, h1[b].d), vcvtq_f32_s32(S13));
    }
    vst1q_f32(o0, s00);
    vst1q_f32(o1, s10);
    vst1q_f32(o0 + 4, s01);
    vst1q_f32(o1 + 4, s11);
    vst1q_f32(o0 + 8, s02);
    vst1q_f32(o1 + 8, s12);
    vst1q_f32(o0 + 12, s03);
    vst1q_f32(o1 + 12, s13);
}

ORE_DOTPROD
static void gemm_q4k_neon(const uint8_t * w, int n_in, int r0, int r1, const ore_qact * x, float * y, size_t ystride) {
    const int    nb = n_in / 256;
    const size_t rb = (size_t) nb * ORE_Q4K_BYTES;
    const size_t n4 = (size_t) n_in / 4;
    for (int r = r0; r < r1; r += 2) {
        const int       pair = r + 1 < r1;
        const uint8_t * w0   = w + (size_t) r * rb;
        const uint8_t * w1   = pair ? w0 + rb : w0;
        ore_q4k_hdr     h0[ORE_Q4K_MAX_BLOCKS], h1[ORE_Q4K_MAX_BLOCKS];
        ore_q4k_decode_row(w0, nb, h0);
        ore_q4k_decode_row(w1, nb, h1);
        for (int tb = 0; tb < x->ntb; ++tb) {
            const int       valid = ORE_MIN(ORE_FB, x->rows - tb * ORE_FB);
            const int8_t *  A     = x->q + (size_t) tb * n4 * 64;
            const int32_t * G     = x->gs + (size_t) tb * nb * 8 * ORE_FB;
            const float *   D     = x->d + (size_t) tb * nb * ORE_FB;
            float           o0[16], o1[16];
            switch ((valid + 3) / 4) {
                case 1: q4k_block_neon_1(w0, w1, h0, h1, nb, A, G, D, o0, o1); break;
                case 2: q4k_block_neon_2(w0, w1, h0, h1, nb, A, G, D, o0, o1); break;
                case 3: q4k_block_neon_3(w0, w1, h0, h1, nb, A, G, D, o0, o1); break;
                default: q4k_block_neon_4(w0, w1, h0, h1, nb, A, G, D, o0, o1); break;
            }
            float * yr = y + (size_t) tb * ORE_FB * ystride + r;
            for (int f = 0; f < valid; ++f) {
                yr[(size_t) f * ystride] = o0[f];
                if (pair) yr[(size_t) f * ystride + 1] = o1[f];
            }
        }
    }
}

// ---- Q8_0 product -----------------------------------------------------------

// Two weight rows against a block of 16 frames. Four 8-bit weights are read
// from the model file and broadcast; each lane of the sum is one frame.
ORE_DOTPROD
static void gemm_q80_neon(const uint8_t * w, int n_in, int r0, int r1, const ore_qact * x, float * y, size_t ystride) {
    const int    nb = n_in / 32;
    const size_t rb = (size_t) nb * ORE_Q80_BYTES;
    const size_t n4 = (size_t) n_in / 4;
    for (int r = r0; r < r1; r += 2) {
        const int       pair = r + 1 < r1;
        const uint8_t * w0   = w + (size_t) r * rb;
        const uint8_t * w1   = pair ? w0 + rb : w0;
        for (int tb = 0; tb < x->ntb; ++tb) {
            const int      valid = ORE_MIN(ORE_FB, x->rows - tb * ORE_FB);
            const int8_t * A     = x->q + (size_t) tb * n4 * 64;
            const float *  D     = x->d + (size_t) tb * nb * ORE_FB;
            float32x4_t s00 = vdupq_n_f32(0.0f), s01 = vdupq_n_f32(0.0f), s02 = vdupq_n_f32(0.0f), s03 = vdupq_n_f32(0.0f);
            float32x4_t s10 = vdupq_n_f32(0.0f), s11 = vdupq_n_f32(0.0f), s12 = vdupq_n_f32(0.0f), s13 = vdupq_n_f32(0.0f);
            for (int b = 0; b < nb; ++b) {
                const uint8_t * k0 = w0 + (size_t) b * ORE_Q80_BYTES;
                const uint8_t * k1 = w1 + (size_t) b * ORE_Q80_BYTES;
                int32x4_t a00 = vdupq_n_s32(0), a01 = vdupq_n_s32(0), a02 = vdupq_n_s32(0), a03 = vdupq_n_s32(0);
                int32x4_t a10 = vdupq_n_s32(0), a11 = vdupq_n_s32(0), a12 = vdupq_n_s32(0), a13 = vdupq_n_s32(0);
                for (int c = 0; c < 8; ++c) {
                    const int8_t * Ac = A + ((size_t) b * 8 + c) * 64;
                    uint32_t       v0, v1;
                    memcpy(&v0, k0 + 2 + 4 * c, 4);
                    memcpy(&v1, k1 + 2 + 4 * c, 4);
                    const int8x16_t wb0 = vreinterpretq_s8_u32(vdupq_n_u32(v0));
                    const int8x16_t wb1 = vreinterpretq_s8_u32(vdupq_n_u32(v1));
                    const int8x16_t x0 = vld1q_s8(Ac);
                    a00 = vdotq_s32(a00, wb0, x0);
                    a10 = vdotq_s32(a10, wb1, x0);
                    const int8x16_t x1 = vld1q_s8(Ac + 16);
                    a01 = vdotq_s32(a01, wb0, x1);
                    a11 = vdotq_s32(a11, wb1, x1);
                    const int8x16_t x2 = vld1q_s8(Ac + 32);
                    a02 = vdotq_s32(a02, wb0, x2);
                    a12 = vdotq_s32(a12, wb1, x2);
                    const int8x16_t x3 = vld1q_s8(Ac + 48);
                    a03 = vdotq_s32(a03, wb0, x3);
                    a13 = vdotq_s32(a13, wb1, x3);
                }
                const float   dw0 = ore_f16_to_f32(ore_rd16(k0)), dw1 = ore_f16_to_f32(ore_rd16(k1));
                const float * Db  = D + (size_t) b * ORE_FB;
                const float32x4_t dx0 = vld1q_f32(Db);
                s00 = vfmaq_f32(s00, vcvtq_f32_s32(a00), vmulq_n_f32(dx0, dw0));
                s10 = vfmaq_f32(s10, vcvtq_f32_s32(a10), vmulq_n_f32(dx0, dw1));
                const float32x4_t dx1 = vld1q_f32(Db + 4);
                s01 = vfmaq_f32(s01, vcvtq_f32_s32(a01), vmulq_n_f32(dx1, dw0));
                s11 = vfmaq_f32(s11, vcvtq_f32_s32(a11), vmulq_n_f32(dx1, dw1));
                const float32x4_t dx2 = vld1q_f32(Db + 8);
                s02 = vfmaq_f32(s02, vcvtq_f32_s32(a02), vmulq_n_f32(dx2, dw0));
                s12 = vfmaq_f32(s12, vcvtq_f32_s32(a12), vmulq_n_f32(dx2, dw1));
                const float32x4_t dx3 = vld1q_f32(Db + 12);
                s03 = vfmaq_f32(s03, vcvtq_f32_s32(a03), vmulq_n_f32(dx3, dw0));
                s13 = vfmaq_f32(s13, vcvtq_f32_s32(a13), vmulq_n_f32(dx3, dw1));
            }
            float o0[16], o1[16];
            vst1q_f32(o0, s00);
            vst1q_f32(o1, s10);
            vst1q_f32(o0 + 4, s01);
            vst1q_f32(o1 + 4, s11);
            vst1q_f32(o0 + 8, s02);
            vst1q_f32(o1 + 8, s12);
            vst1q_f32(o0 + 12, s03);
            vst1q_f32(o1 + 12, s13);
            float * yr = y + (size_t) tb * ORE_FB * ystride + r;
            for (int f = 0; f < valid; ++f) {
                yr[(size_t) f * ystride] = o0[f];
                if (pair) yr[(size_t) f * ystride + 1] = o1[f];
            }
        }
    }
}

// ---- float product ----------------------------------------------------------

// Six weight rows against a block of sixteen frames: each weight is broadcast
// and multiplied into four vectors of frames, so every output accumulates in
// order of k. Twenty-four independent sums keep all the multiply-add units
// busy.
#define ORE_F32_ROWS 6
static void gemm_f32_neon(const void * w, int w_is_f16, size_t wstride, int n_in, int r0, int r1, const float * xp,
                          int rows, float * y, size_t ystride, float * scratch) {
    const int ntb = ore_frame_blocks(rows);
    for (int r = r0; r < r1; r += ORE_F32_ROWS) {
        const int     nr = ORE_MIN(ORE_F32_ROWS, r1 - r);
        const float * wr[ORE_F32_ROWS];
        for (int i = 0; i < ORE_F32_ROWS; ++i) {
            const int ri = r + ORE_MIN(i, nr - 1);
            if (w_is_f16) {
                const uint16_t * h   = (const uint16_t *) w + (size_t) ri * wstride;
                float *          dst = scratch + (size_t) i * n_in;
                int              k   = 0;
                for (; k + 4 <= n_in; k += 4) {
                    vst1q_f32(dst + k, vcvt_f32_f16(vreinterpret_f16_u16(vld1_u16(h + k))));
                }
                for (; k < n_in; ++k) dst[k] = ore_f16_to_f32(h[k]);
                wr[i] = dst;
            } else {
                wr[i] = (const float *) w + (size_t) ri * wstride;
            }
        }
        const float * w0 = wr[0], *w1 = wr[1], *w2 = wr[2], *w3 = wr[3], *w4 = wr[4], *w5 = wr[5];
        for (int tb = 0; tb < ntb; ++tb) {
            const float * xb = xp + (size_t) tb * n_in * ORE_FB;
            float32x4_t c00 = vdupq_n_f32(0.0f), c01 = vdupq_n_f32(0.0f), c02 = vdupq_n_f32(0.0f), c03 = vdupq_n_f32(0.0f);
            float32x4_t c10 = vdupq_n_f32(0.0f), c11 = vdupq_n_f32(0.0f), c12 = vdupq_n_f32(0.0f), c13 = vdupq_n_f32(0.0f);
            float32x4_t c20 = vdupq_n_f32(0.0f), c21 = vdupq_n_f32(0.0f), c22 = vdupq_n_f32(0.0f), c23 = vdupq_n_f32(0.0f);
            float32x4_t c30 = vdupq_n_f32(0.0f), c31 = vdupq_n_f32(0.0f), c32 = vdupq_n_f32(0.0f), c33 = vdupq_n_f32(0.0f);
            float32x4_t c40 = vdupq_n_f32(0.0f), c41 = vdupq_n_f32(0.0f), c42 = vdupq_n_f32(0.0f), c43 = vdupq_n_f32(0.0f);
            float32x4_t c50 = vdupq_n_f32(0.0f), c51 = vdupq_n_f32(0.0f), c52 = vdupq_n_f32(0.0f), c53 = vdupq_n_f32(0.0f);
            for (int k = 0; k < n_in; ++k) {
                const float * xk = xb + (size_t) k * ORE_FB;
                const float32x4_t x0 = vld1q_f32(xk);
                const float32x4_t x1 = vld1q_f32(xk + 4);
                const float32x4_t x2 = vld1q_f32(xk + 8);
                const float32x4_t x3 = vld1q_f32(xk + 12);
                const float32x4_t v0 = vld1q_dup_f32(w0 + k);
                c00 = vfmaq_f32(c00, v0, x0);
                c01 = vfmaq_f32(c01, v0, x1);
                c02 = vfmaq_f32(c02, v0, x2);
                c03 = vfmaq_f32(c03, v0, x3);
                const float32x4_t v1 = vld1q_dup_f32(w1 + k);
                c10 = vfmaq_f32(c10, v1, x0);
                c11 = vfmaq_f32(c11, v1, x1);
                c12 = vfmaq_f32(c12, v1, x2);
                c13 = vfmaq_f32(c13, v1, x3);
                const float32x4_t v2 = vld1q_dup_f32(w2 + k);
                c20 = vfmaq_f32(c20, v2, x0);
                c21 = vfmaq_f32(c21, v2, x1);
                c22 = vfmaq_f32(c22, v2, x2);
                c23 = vfmaq_f32(c23, v2, x3);
                const float32x4_t v3 = vld1q_dup_f32(w3 + k);
                c30 = vfmaq_f32(c30, v3, x0);
                c31 = vfmaq_f32(c31, v3, x1);
                c32 = vfmaq_f32(c32, v3, x2);
                c33 = vfmaq_f32(c33, v3, x3);
                const float32x4_t v4 = vld1q_dup_f32(w4 + k);
                c40 = vfmaq_f32(c40, v4, x0);
                c41 = vfmaq_f32(c41, v4, x1);
                c42 = vfmaq_f32(c42, v4, x2);
                c43 = vfmaq_f32(c43, v4, x3);
                const float32x4_t v5 = vld1q_dup_f32(w5 + k);
                c50 = vfmaq_f32(c50, v5, x0);
                c51 = vfmaq_f32(c51, v5, x1);
                c52 = vfmaq_f32(c52, v5, x2);
                c53 = vfmaq_f32(c53, v5, x3);
            }
            const int valid = ORE_MIN(ORE_FB, rows - tb * ORE_FB);
            float     out[6][16];
            vst1q_f32(out[0], c00);
            vst1q_f32(out[0] + 4, c01);
            vst1q_f32(out[0] + 8, c02);
            vst1q_f32(out[0] + 12, c03);
            vst1q_f32(out[1], c10);
            vst1q_f32(out[1] + 4, c11);
            vst1q_f32(out[1] + 8, c12);
            vst1q_f32(out[1] + 12, c13);
            vst1q_f32(out[2], c20);
            vst1q_f32(out[2] + 4, c21);
            vst1q_f32(out[2] + 8, c22);
            vst1q_f32(out[2] + 12, c23);
            vst1q_f32(out[3], c30);
            vst1q_f32(out[3] + 4, c31);
            vst1q_f32(out[3] + 8, c32);
            vst1q_f32(out[3] + 12, c33);
            vst1q_f32(out[4], c40);
            vst1q_f32(out[4] + 4, c41);
            vst1q_f32(out[4] + 8, c42);
            vst1q_f32(out[4] + 12, c43);
            vst1q_f32(out[5], c50);
            vst1q_f32(out[5] + 4, c51);
            vst1q_f32(out[5] + 8, c52);
            vst1q_f32(out[5] + 12, c53);
            for (int i = 0; i < nr; ++i) {
                float * yr = y + (size_t) tb * ORE_FB * ystride + r + i;
                for (int f = 0; f < valid; ++f) yr[(size_t) f * ystride] = out[i][f];
            }
        }
    }
}

// ---- element-wise steps -------------------------------------------------------

// exp, four at a time: ore_expf's operations (see ore_base.h).
ORE_INLINE float32x4_t vexp(float32x4_t x) {
    const float32x4_t r = vdupq_n_f32(0x1.8p23f);
    const float32x4_t z = vfmaq_f32(r, x, vdupq_n_f32(0x1.715476p+0f));
    const float32x4_t n = vsubq_f32(z, r);
    const float32x4_t b =
        vfmsq_f32(vfmsq_f32(x, n, vdupq_n_f32(0x1.62e4p-1f)), n, vdupq_n_f32(0x1.7f7d1cp-20f));
    const uint32x4_t  e = vshlq_n_u32(vreinterpretq_u32_f32(z), 23);
    const float32x4_t k = vreinterpretq_f32_u32(vaddq_u32(e, vreinterpretq_u32_f32(vdupq_n_f32(1))));
    const uint32x4_t  c = vcagtq_f32(n, vdupq_n_f32(126));
    const float32x4_t u = vmulq_f32(b, b);
    const float32x4_t j = vfmaq_f32(vmulq_f32(vdupq_n_f32(0x1.ffffecp-1f), b),
                                    vfmaq_f32(vfmaq_f32(vdupq_n_f32(0x1.fffdb6p-2f), vdupq_n_f32(0x1.555e66p-3f), b),
                                              vfmaq_f32(vdupq_n_f32(0x1.573e2ep-5f), vdupq_n_f32(0x1.0e4020p-7f), b), u),
                                    u);
    if (!vmaxvq_u32(c)) return vfmaq_f32(k, j, k);
    const uint32x4_t  d  = vandq_u32(vclezq_f32(n), vdupq_n_u32(0x82000000));
    const float32x4_t s1 = vreinterpretq_f32_u32(vaddq_u32(d, vdupq_n_u32(0x7f000000)));
    const float32x4_t s2 = vreinterpretq_f32_u32(vsubq_u32(e, d));
    return vbslq_f32(vcagtq_f32(n, vdupq_n_f32(192)), vmulq_f32(s1, s1),
                     vbslq_f32(c, vmulq_f32(vfmaq_f32(s2, s2, j), s1), vfmaq_f32(k, j, k)));
}

ORE_INLINE float32x4_t vsilu(float32x4_t x) {
    return vdivq_f32(x, vaddq_f32(vdupq_n_f32(1.0f), vexp(vsubq_f32(vdupq_n_f32(0.0f), x))));
}

// Lanes 0-3, 4-7, 8-11, 12-15 -> the pairwise sum the reference defines.
ORE_INLINE float sum16v(float32x4_t a, float32x4_t b, float32x4_t c, float32x4_t d) {
    const float32x4_t t4 = vaddq_f32(vaddq_f32(a, c), vaddq_f32(b, d));  // (l + l+8) then (l + l+4)
    const float32x2_t t2 = vadd_f32(vget_low_f32(t4), vget_high_f32(t4));
    return vget_lane_f32(t2, 0) + vget_lane_f32(t2, 1);
}

static void layer_norm_neon(const float * x, float * y, int n, const float * gamma, const float * beta, float eps) {
    float32x4_t s0 = vdupq_n_f32(0), s1 = s0, s2 = s0, s3 = s0;
    int         i = 0;
    for (; i + 16 <= n; i += 16) {
        s0 = vaddq_f32(s0, vld1q_f32(x + i));
        s1 = vaddq_f32(s1, vld1q_f32(x + i + 4));
        s2 = vaddq_f32(s2, vld1q_f32(x + i + 8));
        s3 = vaddq_f32(s3, vld1q_f32(x + i + 12));
    }
    float tail[16] = { 0 };
    for (int j = 0; i + j < n; ++j) tail[j] = x[i + j];
    s0 = vaddq_f32(s0, vld1q_f32(tail));
    s1 = vaddq_f32(s1, vld1q_f32(tail + 4));
    s2 = vaddq_f32(s2, vld1q_f32(tail + 8));
    s3 = vaddq_f32(s3, vld1q_f32(tail + 12));
    const float       mean = sum16v(s0, s1, s2, s3) / (float) n;
    const float32x4_t vm   = vdupq_n_f32(mean);
    float32x4_t       v0 = vdupq_n_f32(0), v1 = v0, v2 = v0, v3 = v0;
    for (i = 0; i + 16 <= n; i += 16) {
        const float32x4_t d0 = vsubq_f32(vld1q_f32(x + i), vm), d1 = vsubq_f32(vld1q_f32(x + i + 4), vm);
        const float32x4_t d2 = vsubq_f32(vld1q_f32(x + i + 8), vm), d3 = vsubq_f32(vld1q_f32(x + i + 12), vm);
        v0 = vfmaq_f32(v0, d0, d0);
        v1 = vfmaq_f32(v1, d1, d1);
        v2 = vfmaq_f32(v2, d2, d2);
        v3 = vfmaq_f32(v3, d3, d3);
    }
    float vt[16] = { 0 };
    for (int j = 0; i + j < n; ++j) {
        const float d = x[i + j] - mean;
        vt[j]         = d;
    }
    {
        // d * d + 0 fused is d * d rounded once, which is what the lanes hold
        const float32x4_t d0 = vld1q_f32(vt), d1 = vld1q_f32(vt + 4), d2 = vld1q_f32(vt + 8), d3 = vld1q_f32(vt + 12);
        v0 = vfmaq_f32(v0, d0, d0);
        v1 = vfmaq_f32(v1, d1, d1);
        v2 = vfmaq_f32(v2, d2, d2);
        v3 = vfmaq_f32(v3, d3, d3);
    }
    const float       var   = sum16v(v0, v1, v2, v3) / (float) n;
    const float       scale = 1.0f / sqrtf(var + eps);
    const float32x4_t vs    = vdupq_n_f32(scale);
    for (i = 0; i + 4 <= n; i += 4) {
        const float32x4_t d = vsubq_f32(vld1q_f32(x + i), vm);
        vst1q_f32(y + i, vaddq_f32(vmulq_f32(vmulq_f32(d, vs), vld1q_f32(gamma + i)), vld1q_f32(beta + i)));
    }
    for (; i < n; ++i) {
        const float d = x[i] - mean;
        const float t = (d * scale) * gamma[i];
        y[i]          = t + beta[i];
    }
}

static void silu_neon(float * x, size_t n) {
    size_t i = 0;
    for (; i + 4 <= n; i += 4) vst1q_f32(x + i, vsilu(vld1q_f32(x + i)));
    for (; i < n; ++i) x[i] = x[i] / (1.0f + ore_expf(0.0f - x[i]));
}

static void glu_neon(const float * a, const float * b, float * out, size_t n) {
    size_t            i    = 0;
    const float32x4_t one  = vdupq_n_f32(1.0f);
    const float32x4_t zero = vdupq_n_f32(0.0f);
    for (; i + 4 <= n; i += 4) {
        const float32x4_t sig = vdivq_f32(one, vaddq_f32(one, vexp(vsubq_f32(zero, vld1q_f32(b + i)))));
        vst1q_f32(out + i, vmulq_f32(vld1q_f32(a + i), sig));
    }
    for (; i < n; ++i) out[i] = a[i] * (1.0f / (1.0f + ore_expf(0.0f - b[i])));
}

static void softmax_neon(float * s, int n) {
    float mx = s[0];
    int   i  = 0;
    if (n >= 4) {
        float32x4_t m = vld1q_f32(s);
        for (i = 4; i + 4 <= n; i += 4) m = vmaxq_f32(m, vld1q_f32(s + i));
        mx = vmaxvq_f32(m);
    }
    for (; i < n; ++i) {
        if (s[i] > mx) mx = s[i];
    }
    const float32x4_t vmx = vdupq_n_f32(mx);
    float32x4_t       a0 = vdupq_n_f32(0), a1 = a0, a2 = a0, a3 = a0;
    for (i = 0; i + 16 <= n; i += 16) {
        const float32x4_t e0 = vexp(vsubq_f32(vld1q_f32(s + i), vmx));
        const float32x4_t e1 = vexp(vsubq_f32(vld1q_f32(s + i + 4), vmx));
        const float32x4_t e2 = vexp(vsubq_f32(vld1q_f32(s + i + 8), vmx));
        const float32x4_t e3 = vexp(vsubq_f32(vld1q_f32(s + i + 12), vmx));
        vst1q_f32(s + i, e0);
        vst1q_f32(s + i + 4, e1);
        vst1q_f32(s + i + 8, e2);
        vst1q_f32(s + i + 12, e3);
        a0 = vaddq_f32(a0, e0);
        a1 = vaddq_f32(a1, e1);
        a2 = vaddq_f32(a2, e2);
        a3 = vaddq_f32(a3, e3);
    }
    float tail[16] = { 0 };
    for (int j = 0; i + j < n; ++j) {
        s[i + j] = ore_expf(s[i + j] - mx);
        tail[j]  = s[i + j];
    }
    a0 = vaddq_f32(a0, vld1q_f32(tail));
    a1 = vaddq_f32(a1, vld1q_f32(tail + 4));
    a2 = vaddq_f32(a2, vld1q_f32(tail + 8));
    a3 = vaddq_f32(a3, vld1q_f32(tail + 12));
    const float       inv  = 1.0f / sum16v(a0, a1, a2, a3);
    const float32x4_t vinv = vdupq_n_f32(inv);
    for (i = 0; i + 4 <= n; i += 4) vst1q_f32(s + i, vmulq_f32(vld1q_f32(s + i), vinv));
    for (; i < n; ++i) s[i] = s[i] * inv;
}

static float log_sum_exp_neon(const float * v, int n) {
    float32x4_t top = vdupq_n_f32(v[0]);
    int         i   = 0;
    for (; i + 4 <= n; i += 4) {
        // Only what is larger, so what is not a number is passed over as in the plain loop.
        const float32x4_t x = vld1q_f32(v + i);
        top                 = vbslq_f32(vcgtq_f32(x, top), x, top);
    }
    float mx = vmaxvq_f32(top);
    for (; i < n; ++i) {
        if (v[i] > mx) mx = v[i];
    }
    const float32x4_t most = vdupq_n_f32(mx), least = vdupq_n_f32(-14.0f);
    float64x2_t       s0 = vdupq_n_f64(0), s1 = s0;
    for (i = 0; i + 4 <= n; i += 4) {
        const float32x4_t d     = vsubq_f32(vld1q_f32(v + i), most);
        const uint32x4_t  count = vcgtq_f32(d, least);
        if (vmaxvq_u32(count) == 0) continue;
        const float32x4_t near = vreinterpretq_f32_u32(vandq_u32(count, vreinterpretq_u32_f32(d)));
        const float32x4_t e    = vreinterpretq_f32_u32(vandq_u32(count, vreinterpretq_u32_f32(vexp(near))));
        s0                     = vaddq_f64(s0, vcvt_f64_f32(vget_low_f32(e)));
        s1                     = vaddq_f64(s1, vcvt_high_f64_f32(e));
    }
    double sum = vaddvq_f64(vaddq_f64(s0, s1));
    for (; i < n; ++i) {
        const float d = v[i] - mx;
        if (d > -14.0f) sum += (double) ore_expf(d);
    }
    return sum < 512.0 ? mx + (float) log(sum) : ore_kernels_generic.log_sum_exp(v, n);
}

static void dwconv_bn_silu_neon(const float * const * taps, const float * w, int k, int n, const float * scale,
                                const float * bias, float * out) {
    int c = 0;
    for (; c + 4 <= n; c += 4) {
        float32x4_t acc = vdupq_n_f32(0.0f);
        for (int j = 0; j < k; ++j) {
            if (taps[j]) acc = vfmaq_f32(acc, vld1q_f32(w + (size_t) j * n + c), vld1q_f32(taps[j] + c));
        }
        const float32x4_t u = vaddq_f32(vmulq_f32(acc, vld1q_f32(scale + c)), vld1q_f32(bias + c));
        vst1q_f32(out + c, vsilu(u));
    }
    for (; c < n; ++c) {
        float acc = 0.0f;
        for (int j = 0; j < k; ++j) {
            if (taps[j]) acc = fmaf(w[(size_t) j * n + c], taps[j][c], acc);
        }
        const float t = acc * scale[c];
        const float u = t + bias[c];
        out[c]        = u / (1.0f + ore_expf(0.0f - u));
    }
}

static void dwconv_bias_neon(const float * const * taps, const float * w, int k, int n, const float * bias,
                             float * out) {
    int c = 0;
    for (; c + 4 <= n; c += 4) {
        float32x4_t acc = vdupq_n_f32(0.0f);
        for (int j = 0; j < k; ++j) {
            if (taps[j]) acc = vfmaq_f32(acc, vld1q_f32(w + (size_t) j * n + c), vld1q_f32(taps[j] + c));
        }
        vst1q_f32(out + c, vaddq_f32(acc, vld1q_f32(bias + c)));
    }
    for (; c < n; ++c) {
        float acc = 0.0f;
        for (int j = 0; j < k; ++j) {
            if (taps[j]) acc = fmaf(w[(size_t) j * n + c], taps[j][c], acc);
        }
        out[c] = acc + bias[c];
    }
}

// Four rows at a time, so sixteen sums run side by side; each row is summed
// exactly as the reference sums it.
static void gemv_f32_neon(const float * w, int rows, int cols, const float * x, float * y) {
    const int full = cols & ~15;
    float     tx[16] = { 0 };
    for (int j = 0; full + j < cols; ++j) tx[j] = x[full + j];
    for (int r = 0; r < rows; r += 4) {
        const int     nr = ORE_MIN(4, rows - r);
        const float * w0 = w + (size_t) r * cols;
        const float * w1 = w + (size_t) (r + ORE_MIN(1, nr - 1)) * cols;
        const float * w2 = w + (size_t) (r + ORE_MIN(2, nr - 1)) * cols;
        const float * w3 = w + (size_t) (r + ORE_MIN(3, nr - 1)) * cols;
        float32x4_t   a00 = vdupq_n_f32(0), a01 = a00, a02 = a00, a03 = a00;
        float32x4_t   a10 = a00, a11 = a00, a12 = a00, a13 = a00;
        float32x4_t   a20 = a00, a21 = a00, a22 = a00, a23 = a00;
        float32x4_t   a30 = a00, a31 = a00, a32 = a00, a33 = a00;
#define ORE_GEMV_STEP(W0, W1, W2, W3, X)                                                            \
    {                                                                                               \
        const float32x4_t x0 = vld1q_f32(X), x1 = vld1q_f32(X + 4), x2 = vld1q_f32(X + 8), x3 = vld1q_f32(X + 12); \
        a00 = vfmaq_f32(a00, vld1q_f32(W0), x0);                                                    \
        a01 = vfmaq_f32(a01, vld1q_f32(W0 + 4), x1);                                                \
        a02 = vfmaq_f32(a02, vld1q_f32(W0 + 8), x2);                                                \
        a03 = vfmaq_f32(a03, vld1q_f32(W0 + 12), x3);                                               \
        a10 = vfmaq_f32(a10, vld1q_f32(W1), x0);                                                    \
        a11 = vfmaq_f32(a11, vld1q_f32(W1 + 4), x1);                                                \
        a12 = vfmaq_f32(a12, vld1q_f32(W1 + 8), x2);                                                \
        a13 = vfmaq_f32(a13, vld1q_f32(W1 + 12), x3);                                               \
        a20 = vfmaq_f32(a20, vld1q_f32(W2), x0);                                                    \
        a21 = vfmaq_f32(a21, vld1q_f32(W2 + 4), x1);                                                \
        a22 = vfmaq_f32(a22, vld1q_f32(W2 + 8), x2);                                                \
        a23 = vfmaq_f32(a23, vld1q_f32(W2 + 12), x3);                                               \
        a30 = vfmaq_f32(a30, vld1q_f32(W3), x0);                                                    \
        a31 = vfmaq_f32(a31, vld1q_f32(W3 + 4), x1);                                                \
        a32 = vfmaq_f32(a32, vld1q_f32(W3 + 8), x2);                                                \
        a33 = vfmaq_f32(a33, vld1q_f32(W3 + 12), x3);                                               \
    }
        for (int k = 0; k < full; k += 16) ORE_GEMV_STEP(w0 + k, w1 + k, w2 + k, w3 + k, x + k)
        if (full < cols) {
            float t0[16] = { 0 }, t1[16] = { 0 }, t2[16] = { 0 }, t3[16] = { 0 };
            for (int j = 0; full + j < cols; ++j) {
                t0[j] = w0[full + j];
                t1[j] = w1[full + j];
                t2[j] = w2[full + j];
                t3[j] = w3[full + j];
            }
            ORE_GEMV_STEP(t0, t1, t2, t3, tx)
        }
#undef ORE_GEMV_STEP
        y[r] = sum16v(a00, a01, a02, a03);
        if (nr > 1) y[r + 1] = sum16v(a10, a11, a12, a13);
        if (nr > 2) y[r + 2] = sum16v(a20, a21, a22, a23);
        if (nr > 3) y[r + 3] = sum16v(a30, a31, a32, a33);
    }
}

ORE_DOTPROD
static void gemv_q80_neon(const uint8_t * w, int rows, int cols, const int8_t * xq, const float * xd, float * y) {
    const int    nb      = cols / ORE_Q80_BLOCK;
    const size_t rstride = (size_t) nb * ORE_Q80_BYTES;
    for (int r = 0; r < rows; r += 4) {
        const int       nr   = ORE_MIN(4, rows - r);
        const uint8_t * w0   = w + (size_t) r * rstride;
        const uint8_t * w1   = w + (size_t) (r + ORE_MIN(1, nr - 1)) * rstride;
        const uint8_t * w2   = w + (size_t) (r + ORE_MIN(2, nr - 1)) * rstride;
        const uint8_t * w3   = w + (size_t) (r + ORE_MIN(3, nr - 1)) * rstride;
        float           acc0 = 0.0f, acc1 = 0.0f, acc2 = 0.0f, acc3 = 0.0f;
        for (int b = 0; b < nb; ++b) {
            const int8x16_t x0 = vld1q_s8(xq + (size_t) b * 32);
            const int8x16_t x1 = vld1q_s8(xq + (size_t) b * 32 + 16);
            const float     dx = xd[b];
            const size_t    bo = (size_t) b * ORE_Q80_BYTES;
#define ORE_SDOT_ROW(W, ACC)                                                              \
    do {                                                                                  \
        const uint8_t * blk = (W) + bo;                                                   \
        const float     d   = ore_f16_to_f32(ore_rd16(blk)) * dx;                         \
        int32x4_t       s   = vdotq_s32(vdupq_n_s32(0), vld1q_s8((const int8_t *) (blk + 2)), x0); \
        s                   = vdotq_s32(s, vld1q_s8((const int8_t *) (blk + 18)), x1);    \
        (ACC)               = fmaf(d, (float) vaddvq_s32(s), (ACC));                      \
    } while (0)
            ORE_SDOT_ROW(w0, acc0);
            ORE_SDOT_ROW(w1, acc1);
            ORE_SDOT_ROW(w2, acc2);
            ORE_SDOT_ROW(w3, acc3);
#undef ORE_SDOT_ROW
        }
        y[r] = acc0;
        if (nr > 1) y[r + 1] = acc1;
        if (nr > 2) y[r + 2] = acc2;
        if (nr > 3) y[r + 3] = acc3;
    }
}

ORE_DOTPROD
static void gemv_q80_nvec_neon(const uint8_t * w, int rows, int cols, int n_vec, const int8_t * const * xq,
                               const float * const * xd, float * const * y) {
    if (n_vec <= 0 || rows <= 0) return;
    if (n_vec == 1) {
        gemv_q80_neon(w, rows, cols, xq[0], xd[0], y[0]);
        return;
    }
    const int    nb      = cols / ORE_Q80_BLOCK;
    const size_t rstride = (size_t) nb * ORE_Q80_BYTES;
    for (int v0 = 0; v0 < n_vec; v0 += 4) {
        const int nv = ORE_MIN(4, n_vec - v0);
        if (nv == 1) {
            gemv_q80_neon(w, rows, cols, xq[v0], xd[v0], y[v0]);
            continue;
        }
        const int8_t * xq0 = xq[v0];
        const int8_t * xq1 = xq[v0 + 1];
        const int8_t * xq2 = nv > 2 ? xq[v0 + 2] : xq0;
        const int8_t * xq3 = nv > 3 ? xq[v0 + 3] : xq0;
        const float *  xd0 = xd[v0];
        const float *  xd1 = xd[v0 + 1];
        const float *  xd2 = nv > 2 ? xd[v0 + 2] : xd0;
        const float *  xd3 = nv > 3 ? xd[v0 + 3] : xd0;
        float *        y0  = y[v0];
        float *        y1  = y[v0 + 1];
        float *        y2  = nv > 2 ? y[v0 + 2] : NULL;
        float *        y3  = nv > 3 ? y[v0 + 3] : NULL;
        for (int r = 0; r < rows; r += 4) {
            const int       nr   = ORE_MIN(4, rows - r);
            const uint8_t * w0   = w + (size_t) r * rstride;
            const uint8_t * w1   = w + (size_t) (r + ORE_MIN(1, nr - 1)) * rstride;
            const uint8_t * w2   = w + (size_t) (r + ORE_MIN(2, nr - 1)) * rstride;
            const uint8_t * w3   = w + (size_t) (r + ORE_MIN(3, nr - 1)) * rstride;
            float32x4_t     acc0 = vdupq_n_f32(0.0f);
            float32x4_t     acc1 = vdupq_n_f32(0.0f);
            float32x4_t     acc2 = vdupq_n_f32(0.0f);
            float32x4_t     acc3 = vdupq_n_f32(0.0f);
            const int32x4_t z0   = vdupq_n_s32(0);
            for (int b = 0; b < nb; ++b) {
                const size_t    xo    = (size_t) b * 32;
                const size_t    bo    = (size_t) b * ORE_Q80_BYTES;
                const int8x16_t x0_lo = vld1q_s8(xq0 + xo);
                const int8x16_t x0_hi = vld1q_s8(xq0 + xo + 16);
                const int8x16_t x1_lo = vld1q_s8(xq1 + xo);
                const int8x16_t x1_hi = vld1q_s8(xq1 + xo + 16);
                const int8x16_t x2_lo = vld1q_s8(xq2 + xo);
                const int8x16_t x2_hi = vld1q_s8(xq2 + xo + 16);
                const int8x16_t x3_lo = vld1q_s8(xq3 + xo);
                const int8x16_t x3_hi = vld1q_s8(xq3 + xo + 16);
                const float     dxa[4] = { xd0[b], xd1[b], xd2[b], xd3[b] };
                const float32x4_t dx4  = vld1q_f32(dxa);
#define ORE_SDOT_ROW4(W, ACC)                                                        \
    do {                                                                             \
        const uint8_t * blk = (W) + bo;                                              \
        const float     dw  = ore_f16_to_f32(ore_rd16(blk));                         \
        const int8x16_t wlo = vld1q_s8((const int8_t *) (blk + 2));                  \
        const int8x16_t whi = vld1q_s8((const int8_t *) (blk + 18));                 \
        int32x4_t       s0  = vdotq_s32(vdotq_s32(z0, wlo, x0_lo), whi, x0_hi);      \
        int32x4_t       s1  = vdotq_s32(vdotq_s32(z0, wlo, x1_lo), whi, x1_hi);      \
        int32x4_t       s2  = vdotq_s32(vdotq_s32(z0, wlo, x2_lo), whi, x2_hi);      \
        int32x4_t       s3  = vdotq_s32(vdotq_s32(z0, wlo, x3_lo), whi, x3_hi);      \
        const int32x4_t s4  = vpaddq_s32(vpaddq_s32(s0, s1), vpaddq_s32(s2, s3));    \
        const float32x4_t d4 = vmulq_n_f32(dx4, dw);                                 \
        (ACC)               = vfmaq_f32((ACC), d4, vcvtq_f32_s32(s4));               \
    } while (0)
                ORE_SDOT_ROW4(w0, acc0);
                ORE_SDOT_ROW4(w1, acc1);
                ORE_SDOT_ROW4(w2, acc2);
                ORE_SDOT_ROW4(w3, acc3);
#undef ORE_SDOT_ROW4
            }
            float o[4][4];
            vst1q_f32(o[0], acc0);
            vst1q_f32(o[1], acc1);
            vst1q_f32(o[2], acc2);
            vst1q_f32(o[3], acc3);
            for (int i = 0; i < nr; ++i) {
                y0[r + i] = o[i][0];
                y1[r + i] = o[i][1];
                if (y2) y2[r + i] = o[i][2];
                if (y3) y3[r + i] = o[i][3];
            }
        }
    }
}

// Per-row symmetric int8 hint GEMM with per-frame int8 activations (CPU-D).
// Accumulates directly into x[(hint_t0 + t) * xstride + r] with a single unbroken
// vdotq_s32 loop across all D columns and one FMA per output element.
ORE_DOTPROD
void ore_hint_i8_q8_add_neon(const int8_t * w, const float * row_scales, float layer_scale, int dim, int r0, int r1,
                             const int8_t * eq, const float * es, int rows, float * x, size_t xstride) {
    const int    d4  = (dim + 3) / 4;
    const int    ntb = ore_frame_blocks(rows);
    const size_t n4  = (size_t) d4;
    for (int r = r0; r < r1; r += 2) {
        const int      pair = r + 1 < r1;
        const int8_t * w0   = w + (size_t) r * (size_t) dim;
        const int8_t * w1   = pair ? w0 + (size_t) dim : w0;
        const float    s0   = layer_scale * row_scales[r];
        const float    s1   = pair ? (layer_scale * row_scales[r + 1]) : 0.0f;
        for (int tb = 0; tb < ntb; ++tb) {
            const int      valid = ORE_MIN(ORE_FB, rows - tb * ORE_FB);
            const int8_t * A     = eq + (size_t) tb * n4 * 64u;
            const float *  E     = es + (size_t) tb * ORE_FB;
            int32x4_t a00 = vdupq_n_s32(0), a01 = vdupq_n_s32(0), a02 = vdupq_n_s32(0), a03 = vdupq_n_s32(0);
            int32x4_t a10 = vdupq_n_s32(0), a11 = vdupq_n_s32(0), a12 = vdupq_n_s32(0), a13 = vdupq_n_s32(0);
            const int full_c = dim / 4;
            for (int c = 0; c < full_c; ++c) {
                const int8_t * Ac = A + (size_t) c * 64u;
                uint32_t       v0, v1;
                memcpy(&v0, w0 + 4 * c, 4);
                memcpy(&v1, w1 + 4 * c, 4);
                const int8x16_t wb0 = vreinterpretq_s8_u32(vdupq_n_u32(v0));
                const int8x16_t wb1 = vreinterpretq_s8_u32(vdupq_n_u32(v1));
                const int8x16_t x0  = vld1q_s8(Ac);
                a00 = vdotq_s32(a00, wb0, x0);
                a10 = vdotq_s32(a10, wb1, x0);
                const int8x16_t x1  = vld1q_s8(Ac + 16);
                a01 = vdotq_s32(a01, wb0, x1);
                a11 = vdotq_s32(a11, wb1, x1);
                const int8x16_t x2  = vld1q_s8(Ac + 32);
                a02 = vdotq_s32(a02, wb0, x2);
                a12 = vdotq_s32(a12, wb1, x2);
                const int8x16_t x3  = vld1q_s8(Ac + 48);
                a03 = vdotq_s32(a03, wb0, x3);
                a13 = vdotq_s32(a13, wb1, x3);
            }
            if (full_c < d4) {
                int8_t         t0[4] = { 0, 0, 0, 0 }, t1[4] = { 0, 0, 0, 0 };
                const int      rem   = dim - 4 * full_c;
                for (int j = 0; j < rem; ++j) {
                    t0[j] = w0[4 * full_c + j];
                    t1[j] = w1[4 * full_c + j];
                }
                const int8_t * Ac = A + (size_t) full_c * 64u;
                uint32_t       v0, v1;
                memcpy(&v0, t0, 4);
                memcpy(&v1, t1, 4);
                const int8x16_t wb0 = vreinterpretq_s8_u32(vdupq_n_u32(v0));
                const int8x16_t wb1 = vreinterpretq_s8_u32(vdupq_n_u32(v1));
                a00 = vdotq_s32(a00, wb0, vld1q_s8(Ac));
                a10 = vdotq_s32(a10, wb1, vld1q_s8(Ac));
                a01 = vdotq_s32(a01, wb0, vld1q_s8(Ac + 16));
                a11 = vdotq_s32(a11, wb1, vld1q_s8(Ac + 16));
                a02 = vdotq_s32(a02, wb0, vld1q_s8(Ac + 32));
                a12 = vdotq_s32(a12, wb1, vld1q_s8(Ac + 32));
                a03 = vdotq_s32(a03, wb0, vld1q_s8(Ac + 48));
                a13 = vdotq_s32(a13, wb1, vld1q_s8(Ac + 48));
            }
            float o0[16], o1[16];
            const float32x4_t e0 = vld1q_f32(E);
            const float32x4_t e1 = vld1q_f32(E + 4);
            const float32x4_t e2 = vld1q_f32(E + 8);
            const float32x4_t e3 = vld1q_f32(E + 12);
            vst1q_f32(o0,      vmulq_f32(vcvtq_f32_s32(a00), vmulq_n_f32(e0, s0)));
            vst1q_f32(o0 + 4,  vmulq_f32(vcvtq_f32_s32(a01), vmulq_n_f32(e1, s0)));
            vst1q_f32(o0 + 8,  vmulq_f32(vcvtq_f32_s32(a02), vmulq_n_f32(e2, s0)));
            vst1q_f32(o0 + 12, vmulq_f32(vcvtq_f32_s32(a03), vmulq_n_f32(e3, s0)));
            if (pair) {
                vst1q_f32(o1,      vmulq_f32(vcvtq_f32_s32(a10), vmulq_n_f32(e0, s1)));
                vst1q_f32(o1 + 4,  vmulq_f32(vcvtq_f32_s32(a11), vmulq_n_f32(e1, s1)));
                vst1q_f32(o1 + 8,  vmulq_f32(vcvtq_f32_s32(a12), vmulq_n_f32(e2, s1)));
                vst1q_f32(o1 + 12, vmulq_f32(vcvtq_f32_s32(a13), vmulq_n_f32(e3, s1)));
            }
            float * xr = x + (size_t) tb * ORE_FB * xstride + r;
            for (int f = 0; f < valid; ++f) {
                xr[(size_t) f * xstride] += o0[f];
                if (pair) xr[(size_t) f * xstride + 1] += o1[f];
            }
        }
    }
}

// Per-row symmetric int8 hint GEMM with group-32 Q8_0 activations (CPU-C5).
// Uses NEON vdotq_s32 on 64-byte-aligned contiguous int8 weights with zero
// per-block weight-scale loads and direct accumulation into x (no temp y buffer).
ORE_DOTPROD
void ore_hint_i8_q80_add_neon(const int8_t * w, const float * row_scales, float layer_scale, int dim, int r0, int r1,
                              const ore_qact * xq, float * x, size_t xstride) {
    const int    nb  = dim / 32;
    const size_t n4  = (size_t) dim / 4u;
    for (int r = r0; r < r1; r += 2) {
        const int      pair = r + 1 < r1;
        const int8_t * w0   = w + (size_t) r * (size_t) dim;
        const int8_t * w1   = pair ? w0 + (size_t) dim : w0;
        const float    rs0  = layer_scale * row_scales[r];
        const float    rs1  = pair ? (layer_scale * row_scales[r + 1]) : 0.0f;
        for (int tb = 0; tb < xq->ntb; ++tb) {
            const int      valid = ORE_MIN(ORE_FB, xq->rows - tb * ORE_FB);
            const int8_t * A     = xq->q + (size_t) tb * n4 * 64u;
            const float *  D     = xq->d + (size_t) tb * (size_t) nb * ORE_FB;
            float32x4_t s00 = vdupq_n_f32(0.0f), s01 = vdupq_n_f32(0.0f), s02 = vdupq_n_f32(0.0f), s03 = vdupq_n_f32(0.0f);
            float32x4_t s10 = vdupq_n_f32(0.0f), s11 = vdupq_n_f32(0.0f), s12 = vdupq_n_f32(0.0f), s13 = vdupq_n_f32(0.0f);
            for (int b = 0; b < nb; ++b) {
                const int8_t * k0 = w0 + (size_t) b * 32u;
                const int8_t * k1 = w1 + (size_t) b * 32u;
                int32x4_t a00 = vdupq_n_s32(0), a01 = vdupq_n_s32(0), a02 = vdupq_n_s32(0), a03 = vdupq_n_s32(0);
                int32x4_t a10 = vdupq_n_s32(0), a11 = vdupq_n_s32(0), a12 = vdupq_n_s32(0), a13 = vdupq_n_s32(0);
                for (int c = 0; c < 8; ++c) {
                    const int8_t * Ac = A + ((size_t) b * 8u + (size_t) c) * 64u;
                    uint32_t       v0, v1;
                    memcpy(&v0, k0 + 4 * c, 4);
                    memcpy(&v1, k1 + 4 * c, 4);
                    const int8x16_t wb0 = vreinterpretq_s8_u32(vdupq_n_u32(v0));
                    const int8x16_t wb1 = vreinterpretq_s8_u32(vdupq_n_u32(v1));
                    const int8x16_t x0  = vld1q_s8(Ac);
                    a00 = vdotq_s32(a00, wb0, x0);
                    a10 = vdotq_s32(a10, wb1, x0);
                    const int8x16_t x1  = vld1q_s8(Ac + 16);
                    a01 = vdotq_s32(a01, wb0, x1);
                    a11 = vdotq_s32(a11, wb1, x1);
                    const int8x16_t x2  = vld1q_s8(Ac + 32);
                    a02 = vdotq_s32(a02, wb0, x2);
                    a12 = vdotq_s32(a12, wb1, x2);
                    const int8x16_t x3  = vld1q_s8(Ac + 48);
                    a03 = vdotq_s32(a03, wb0, x3);
                    a13 = vdotq_s32(a13, wb1, x3);
                }
                const float * Db = D + (size_t) b * ORE_FB;
                const float32x4_t dx0 = vld1q_f32(Db);
                s00 = vfmaq_f32(s00, vcvtq_f32_s32(a00), dx0);
                s10 = vfmaq_f32(s10, vcvtq_f32_s32(a10), dx0);
                const float32x4_t dx1 = vld1q_f32(Db + 4);
                s01 = vfmaq_f32(s01, vcvtq_f32_s32(a01), dx1);
                s11 = vfmaq_f32(s11, vcvtq_f32_s32(a11), dx1);
                const float32x4_t dx2 = vld1q_f32(Db + 8);
                s02 = vfmaq_f32(s02, vcvtq_f32_s32(a02), dx2);
                s12 = vfmaq_f32(s12, vcvtq_f32_s32(a12), dx2);
                const float32x4_t dx3 = vld1q_f32(Db + 12);
                s03 = vfmaq_f32(s03, vcvtq_f32_s32(a03), dx3);
                s13 = vfmaq_f32(s13, vcvtq_f32_s32(a13), dx3);
            }
            float o0[16], o1[16];
            vst1q_f32(o0,      vmulq_n_f32(s00, rs0));
            vst1q_f32(o0 + 4,  vmulq_n_f32(s01, rs0));
            vst1q_f32(o0 + 8,  vmulq_n_f32(s02, rs0));
            vst1q_f32(o0 + 12, vmulq_n_f32(s03, rs0));
            if (pair) {
                vst1q_f32(o1,      vmulq_n_f32(s10, rs1));
                vst1q_f32(o1 + 4,  vmulq_n_f32(s11, rs1));
                vst1q_f32(o1 + 8,  vmulq_n_f32(s12, rs1));
                vst1q_f32(o1 + 12, vmulq_n_f32(s13, rs1));
            }
            float * xr = x + (size_t) tb * ORE_FB * xstride + r;
            for (int f = 0; f < valid; ++f) {
                xr[(size_t) f * xstride] += o0[f];
                if (pair) xr[(size_t) f * xstride + 1] += o1[f];
            }
        }
    }
}

// ---- Q3_K rows as Q8_0 ones ------------------------------------------------------

static void q3k_to_q80_neon(const uint8_t * w, size_t blocks, uint8_t * out) {
    const uint8x16_t three = vdupq_n_u8(3), four = vdupq_n_u8(4);
    for (; blocks > 0; --blocks, w += ORE_Q3K_BYTES) {
        const uint16_t d = ore_q3k_scale(w);
        uint8_t        sc[16];
        ore_q3k_scales(w, sc);
        for (int i = 0; i < 8; ++i, out += ORE_Q80_BYTES) {
            const int8x16_t  by  = vdupq_n_s8((int8_t) (-2 * (i & 3)));
            const uint8x16_t one = vdupq_n_u8((uint8_t) (1 << i));
            memcpy(out, &d, 2);
            for (int h = 0; h < 2; ++h) {
                const uint8x16_t a = vandq_u8(vshlq_u8(vld1q_u8(w + 32 + (i >> 2) * 32 + h * 16), by), three);
                const uint8x16_t b = vandq_u8(vtstq_u8(vld1q_u8(w + h * 16), one), four);
                vst1q_s8((int8_t *) out + 2 + h * 16, vqtbl1q_s8(vld1q_s8(ore_q3k_values[sc[2 * i + h]]), vorrq_u8(a, b)));
            }
        }
    }
}

// ---- Low-rank add-on (LoRA) FP16 kernels ------------------------------------

static void lora_down_neon(const uint16_t * a, int rank, int n_in, float scale, const float * x, size_t xstride,
                           int t0, int t1, float * z) {
    int t = t0;
    for (; t + 4 <= t1; t += 4) {
        const float * x0 = x + (size_t) (t + 0) * xstride;
        const float * x1 = x + (size_t) (t + 1) * xstride;
        const float * x2 = x + (size_t) (t + 2) * xstride;
        const float * x3 = x + (size_t) (t + 3) * xstride;
        float *       z0 = z + (size_t) (t + 0) * (size_t) rank;
        float *       z1 = z + (size_t) (t + 1) * (size_t) rank;
        float *       z2 = z + (size_t) (t + 2) * (size_t) rank;
        float *       z3 = z + (size_t) (t + 3) * (size_t) rank;
        int           j  = 0;
        for (; j + 4 <= rank; j += 4) {
            const uint16_t * a0 = a + (size_t) (j + 0) * (size_t) n_in;
            const uint16_t * a1 = a + (size_t) (j + 1) * (size_t) n_in;
            const uint16_t * a2 = a + (size_t) (j + 2) * (size_t) n_in;
            const uint16_t * a3 = a + (size_t) (j + 3) * (size_t) n_in;
            float32x4_t c00 = vdupq_n_f32(0.0f), c01 = vdupq_n_f32(0.0f), c02 = vdupq_n_f32(0.0f), c03 = vdupq_n_f32(0.0f);
            float32x4_t c10 = vdupq_n_f32(0.0f), c11 = vdupq_n_f32(0.0f), c12 = vdupq_n_f32(0.0f), c13 = vdupq_n_f32(0.0f);
            float32x4_t c20 = vdupq_n_f32(0.0f), c21 = vdupq_n_f32(0.0f), c22 = vdupq_n_f32(0.0f), c23 = vdupq_n_f32(0.0f);
            float32x4_t c30 = vdupq_n_f32(0.0f), c31 = vdupq_n_f32(0.0f), c32 = vdupq_n_f32(0.0f), c33 = vdupq_n_f32(0.0f);
            int k = 0;
            for (; k + 4 <= n_in; k += 4) {
                const float32x4_t vx0 = vld1q_f32(x0 + k);
                const float32x4_t vx1 = vld1q_f32(x1 + k);
                const float32x4_t vx2 = vld1q_f32(x2 + k);
                const float32x4_t vx3 = vld1q_f32(x3 + k);
                const float32x4_t va0 = vcvt_f32_f16(vreinterpret_f16_u16(vld1_u16(a0 + k)));
                const float32x4_t va1 = vcvt_f32_f16(vreinterpret_f16_u16(vld1_u16(a1 + k)));
                const float32x4_t va2 = vcvt_f32_f16(vreinterpret_f16_u16(vld1_u16(a2 + k)));
                const float32x4_t va3 = vcvt_f32_f16(vreinterpret_f16_u16(vld1_u16(a3 + k)));
                c00 = vfmaq_f32(c00, va0, vx0); c01 = vfmaq_f32(c01, va1, vx0);
                c02 = vfmaq_f32(c02, va2, vx0); c03 = vfmaq_f32(c03, va3, vx0);
                c10 = vfmaq_f32(c10, va0, vx1); c11 = vfmaq_f32(c11, va1, vx1);
                c12 = vfmaq_f32(c12, va2, vx1); c13 = vfmaq_f32(c13, va3, vx1);
                c20 = vfmaq_f32(c20, va0, vx2); c21 = vfmaq_f32(c21, va1, vx2);
                c22 = vfmaq_f32(c22, va2, vx2); c23 = vfmaq_f32(c23, va3, vx2);
                c30 = vfmaq_f32(c30, va0, vx3); c31 = vfmaq_f32(c31, va1, vx3);
                c32 = vfmaq_f32(c32, va2, vx3); c33 = vfmaq_f32(c33, va3, vx3);
            }
            float s00 = vaddvq_f32(c00), s01 = vaddvq_f32(c01), s02 = vaddvq_f32(c02), s03 = vaddvq_f32(c03);
            float s10 = vaddvq_f32(c10), s11 = vaddvq_f32(c11), s12 = vaddvq_f32(c12), s13 = vaddvq_f32(c13);
            float s20 = vaddvq_f32(c20), s21 = vaddvq_f32(c21), s22 = vaddvq_f32(c22), s23 = vaddvq_f32(c23);
            float s30 = vaddvq_f32(c30), s31 = vaddvq_f32(c31), s32 = vaddvq_f32(c32), s33 = vaddvq_f32(c33);
            for (; k < n_in; ++k) {
                const float fa0 = ore_f16_to_f32(a0[k]), fa1 = ore_f16_to_f32(a1[k]);
                const float fa2 = ore_f16_to_f32(a2[k]), fa3 = ore_f16_to_f32(a3[k]);
                s00 = ore_fmaf(fa0, x0[k], s00); s01 = ore_fmaf(fa1, x0[k], s01);
                s02 = ore_fmaf(fa2, x0[k], s02); s03 = ore_fmaf(fa3, x0[k], s03);
                s10 = ore_fmaf(fa0, x1[k], s10); s11 = ore_fmaf(fa1, x1[k], s11);
                s12 = ore_fmaf(fa2, x1[k], s12); s13 = ore_fmaf(fa3, x1[k], s13);
                s20 = ore_fmaf(fa0, x2[k], s20); s21 = ore_fmaf(fa1, x2[k], s21);
                s22 = ore_fmaf(fa2, x2[k], s22); s23 = ore_fmaf(fa3, x2[k], s23);
                s30 = ore_fmaf(fa0, x3[k], s30); s31 = ore_fmaf(fa1, x3[k], s31);
                s32 = ore_fmaf(fa2, x3[k], s32); s33 = ore_fmaf(fa3, x3[k], s33);
            }
            z0[j + 0] = s00 * scale; z0[j + 1] = s01 * scale; z0[j + 2] = s02 * scale; z0[j + 3] = s03 * scale;
            z1[j + 0] = s10 * scale; z1[j + 1] = s11 * scale; z1[j + 2] = s12 * scale; z1[j + 3] = s13 * scale;
            z2[j + 0] = s20 * scale; z2[j + 1] = s21 * scale; z2[j + 2] = s22 * scale; z2[j + 3] = s23 * scale;
            z3[j + 0] = s30 * scale; z3[j + 1] = s31 * scale; z3[j + 2] = s32 * scale; z3[j + 3] = s33 * scale;
        }
        for (; j < rank; ++j) {
            const uint16_t * a0 = a + (size_t) j * (size_t) n_in;
            float32x4_t c0 = vdupq_n_f32(0.0f), c1 = vdupq_n_f32(0.0f), c2 = vdupq_n_f32(0.0f), c3 = vdupq_n_f32(0.0f);
            int k = 0;
            for (; k + 4 <= n_in; k += 4) {
                const float32x4_t va = vcvt_f32_f16(vreinterpret_f16_u16(vld1_u16(a0 + k)));
                c0 = vfmaq_f32(c0, va, vld1q_f32(x0 + k));
                c1 = vfmaq_f32(c1, va, vld1q_f32(x1 + k));
                c2 = vfmaq_f32(c2, va, vld1q_f32(x2 + k));
                c3 = vfmaq_f32(c3, va, vld1q_f32(x3 + k));
            }
            float s0 = vaddvq_f32(c0), s1 = vaddvq_f32(c1), s2 = vaddvq_f32(c2), s3 = vaddvq_f32(c3);
            for (; k < n_in; ++k) {
                const float fa = ore_f16_to_f32(a0[k]);
                s0 = ore_fmaf(fa, x0[k], s0); s1 = ore_fmaf(fa, x1[k], s1);
                s2 = ore_fmaf(fa, x2[k], s2); s3 = ore_fmaf(fa, x3[k], s3);
            }
            z0[j] = s0 * scale; z1[j] = s1 * scale; z2[j] = s2 * scale; z3[j] = s3 * scale;
        }
    }
    for (; t < t1; ++t) {
        const float * xt = x + (size_t) t * xstride;
        float *       zt = z + (size_t) t * (size_t) rank;
        int           j  = 0;
        for (; j + 4 <= rank; j += 4) {
            const uint16_t * a0 = a + (size_t) (j + 0) * (size_t) n_in;
            const uint16_t * a1 = a + (size_t) (j + 1) * (size_t) n_in;
            const uint16_t * a2 = a + (size_t) (j + 2) * (size_t) n_in;
            const uint16_t * a3 = a + (size_t) (j + 3) * (size_t) n_in;
            float32x4_t c0 = vdupq_n_f32(0.0f), c1 = vdupq_n_f32(0.0f), c2 = vdupq_n_f32(0.0f), c3 = vdupq_n_f32(0.0f);
            int k = 0;
            for (; k + 4 <= n_in; k += 4) {
                const float32x4_t vx = vld1q_f32(xt + k);
                c0 = vfmaq_f32(c0, vcvt_f32_f16(vreinterpret_f16_u16(vld1_u16(a0 + k))), vx);
                c1 = vfmaq_f32(c1, vcvt_f32_f16(vreinterpret_f16_u16(vld1_u16(a1 + k))), vx);
                c2 = vfmaq_f32(c2, vcvt_f32_f16(vreinterpret_f16_u16(vld1_u16(a2 + k))), vx);
                c3 = vfmaq_f32(c3, vcvt_f32_f16(vreinterpret_f16_u16(vld1_u16(a3 + k))), vx);
            }
            float s0 = vaddvq_f32(c0), s1 = vaddvq_f32(c1), s2 = vaddvq_f32(c2), s3 = vaddvq_f32(c3);
            for (; k < n_in; ++k) {
                const float xk = xt[k];
                s0 = ore_fmaf(ore_f16_to_f32(a0[k]), xk, s0);
                s1 = ore_fmaf(ore_f16_to_f32(a1[k]), xk, s1);
                s2 = ore_fmaf(ore_f16_to_f32(a2[k]), xk, s2);
                s3 = ore_fmaf(ore_f16_to_f32(a3[k]), xk, s3);
            }
            zt[j + 0] = s0 * scale; zt[j + 1] = s1 * scale; zt[j + 2] = s2 * scale; zt[j + 3] = s3 * scale;
        }
        for (; j < rank; ++j) {
            const uint16_t * a0 = a + (size_t) j * (size_t) n_in;
            float32x4_t      c0 = vdupq_n_f32(0.0f);
            int              k  = 0;
            for (; k + 4 <= n_in; k += 4) {
                c0 = vfmaq_f32(c0, vcvt_f32_f16(vreinterpret_f16_u16(vld1_u16(a0 + k))), vld1q_f32(xt + k));
            }
            float s0 = vaddvq_f32(c0);
            for (; k < n_in; ++k) s0 = ore_fmaf(ore_f16_to_f32(a0[k]), xt[k], s0);
            zt[j] = s0 * scale;
        }
    }
}

static void lora_up_add_neon(const uint16_t * b, int r0, int r1, int rank, const float * z, int rows,
                             float * y, size_t ystride) {
    for (int j0 = 0; j0 < rank; j0 += 64) {
        const int jn = ORE_MIN(64, rank - j0);
        int       r  = r0;
        for (; r + 8 <= r1; r += 8) {
            float bt[64][8];
            for (int i = 0; i < 8; ++i) {
                const uint16_t * brh = b + (size_t) (r + i) * (size_t) rank + (size_t) j0;
                float            tmp[64];
                int              j = 0;
                for (; j + 4 <= jn; j += 4) {
                    vst1q_f32(tmp + j, vcvt_f32_f16(vreinterpret_f16_u16(vld1_u16(brh + j))));
                }
                for (; j < jn; ++j) tmp[j] = ore_f16_to_f32(brh[j]);
                for (j = 0; j < jn; ++j) bt[j][i] = tmp[j];
            }
            int t = 0;
            for (; t + 4 <= rows; t += 4) {
                float *       y0 = y + (size_t) (t + 0) * ystride + (size_t) r;
                float *       y1 = y + (size_t) (t + 1) * ystride + (size_t) r;
                float *       y2 = y + (size_t) (t + 2) * ystride + (size_t) r;
                float *       y3 = y + (size_t) (t + 3) * ystride + (size_t) r;
                const float * z0 = z + (size_t) (t + 0) * (size_t) rank + (size_t) j0;
                const float * z1 = z + (size_t) (t + 1) * (size_t) rank + (size_t) j0;
                const float * z2 = z + (size_t) (t + 2) * (size_t) rank + (size_t) j0;
                const float * z3 = z + (size_t) (t + 3) * (size_t) rank + (size_t) j0;
                float32x4_t   a0 = vld1q_f32(y0), b0 = vld1q_f32(y0 + 4);
                float32x4_t   a1 = vld1q_f32(y1), b1 = vld1q_f32(y1 + 4);
                float32x4_t   a2 = vld1q_f32(y2), b2 = vld1q_f32(y2 + 4);
                float32x4_t   a3 = vld1q_f32(y3), b3 = vld1q_f32(y3 + 4);
                for (int j = 0; j < jn; ++j) {
                    const float32x4_t bva = vld1q_f32(bt[j]);
                    const float32x4_t bvb = vld1q_f32(bt[j] + 4);
                    a0 = vfmaq_n_f32(a0, bva, z0[j]); b0 = vfmaq_n_f32(b0, bvb, z0[j]);
                    a1 = vfmaq_n_f32(a1, bva, z1[j]); b1 = vfmaq_n_f32(b1, bvb, z1[j]);
                    a2 = vfmaq_n_f32(a2, bva, z2[j]); b2 = vfmaq_n_f32(b2, bvb, z2[j]);
                    a3 = vfmaq_n_f32(a3, bva, z3[j]); b3 = vfmaq_n_f32(b3, bvb, z3[j]);
                }
                vst1q_f32(y0, a0); vst1q_f32(y0 + 4, b0);
                vst1q_f32(y1, a1); vst1q_f32(y1 + 4, b1);
                vst1q_f32(y2, a2); vst1q_f32(y2 + 4, b2);
                vst1q_f32(y3, a3); vst1q_f32(y3 + 4, b3);
            }
            for (; t < rows; ++t) {
                float *       yt = y + (size_t) t * ystride + (size_t) r;
                const float * zt = z + (size_t) t * (size_t) rank + (size_t) j0;
                float32x4_t   a0 = vld1q_f32(yt), b0 = vld1q_f32(yt + 4);
                for (int j = 0; j < jn; ++j) {
                    a0 = vfmaq_n_f32(a0, vld1q_f32(bt[j]), zt[j]);
                    b0 = vfmaq_n_f32(b0, vld1q_f32(bt[j] + 4), zt[j]);
                }
                vst1q_f32(yt, a0); vst1q_f32(yt + 4, b0);
            }
        }
        for (; r < r1; ++r) {
            const uint16_t * brh = b + (size_t) r * (size_t) rank + (size_t) j0;
            float            br[64];
            int              j = 0;
            for (; j + 4 <= jn; j += 4) {
                vst1q_f32(br + j, vcvt_f32_f16(vreinterpret_f16_u16(vld1_u16(brh + j))));
            }
            for (; j < jn; ++j) br[j] = ore_f16_to_f32(brh[j]);
            for (int t = 0; t < rows; ++t) {
                const float * zt  = z + (size_t) t * (size_t) rank + (size_t) j0;
                float         acc = y[(size_t) t * ystride + (size_t) r];
                for (j = 0; j < jn; ++j) acc = ore_fmaf(br[j], zt[j], acc);
                y[(size_t) t * ystride + (size_t) r] = acc;
            }
        }
    }
}

const ore_kernels ore_kernels_neon = {
    "neon",        quantize_q8k_neon, quantize_q80_neon, gemm_q4k_neon, gemm_q80_neon, gemm_f32_neon,
    layer_norm_neon, silu_neon,       glu_neon,          softmax_neon,  log_sum_exp_neon, dwconv_bn_silu_neon, dwconv_bias_neon,
    gemv_f32_neon, gemv_q80_neon,     gemv_q80_nvec_neon, q3k_to_q80_neon, ore_gemm_q3k_generic, ore_gemv_q3k_generic,
    ore_gemv_q4k_generic, ore_sigmoid_generic, ore_rms_norm_generic, ore_dwconv_bias_rows_generic,
    ore_dwconv_bn_silu_rows_generic, ore_attend_f32_generic, ore_pack16,
    ORE_GENERIC_EXTRAS,
    lora_down_neon, lora_up_add_neon,
};

#endif  // ORE_ARM64
