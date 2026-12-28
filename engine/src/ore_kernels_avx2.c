// ore_kernels_avx2.c - x86-64 kernels for AVX2 + FMA + F16C (Intel from
// Haswell, 2013; AMD from Excavator and Zen), and at the end a second table
// for processors that also have AVX-512 with VNNI. Compiled for those
// instruction sets by function attributes, so the rest of the library stays
// runnable on any x86-64; a table is only picked when the processor reports
// what it needs.
#include "ore_kernels.h"

#if ORE_X86

#include <immintrin.h>

#if defined(_MSC_VER)
#define ORE_AVX2
#else
#define ORE_AVX2 __attribute__((target("avx2,fma,f16c")))
#endif

ORE_AVX2 ORE_INLINE float f16_avx2(uint16_t h) {
    return _mm_cvtss_f32(_mm_cvtph_ps(_mm_cvtsi32_si128((int) h)));
}

// Fast 32-bit word Q3_K scale unpack: returns 16 signed bytes (32 - sc[0..15]).
ORE_AVX2 ORE_INLINE __m128i q3k_scales_32sub_xmm(const uint8_t * blk) {
    uint32_t u0, u1, u2;
    memcpy(&u0, blk + 96, 4);
    memcpy(&u1, blk + 100, 4);
    memcpy(&u2, blk + 104, 4);
    const uint32_t m4 = 0x0f0f0f0fu, m2 = 0x03030303u;
    const uint32_t w0 = (u0 & m4) | ((u2 & m2) << 4);
    const uint32_t w1 = (u1 & m4) | (((u2 >> 2) & m2) << 4);
    const uint32_t w2 = ((u0 >> 4) & m4) | (((u2 >> 4) & m2) << 4);
    const uint32_t w3 = ((u1 >> 4) & m4) | (((u2 >> 6) & m2) << 4);
    return _mm_sub_epi8(_mm_set1_epi8(32), _mm_setr_epi32((int) w0, (int) w1, (int) w2, (int) w3));
}

ORE_AVX2
static void q4k_decode_row_avx2(const uint8_t * row, int nb, ore_q4k_hdr * h) {
    for (int b = 0; b < nb; ++b) {
        const uint8_t * blk = row + (size_t) b * ORE_Q4K_BYTES;
        uint32_t        u[4];
        memcpy(u, blk + 4, 12);
        u[3]               = ((u[2] >> 4) & 0x0f0f0f0fu) | (((u[1] >> 6) & 0x03030303u) << 4);
        const uint32_t low = u[1] & 0x3f3f3f3fu;
        u[1]               = (u[2] & 0x0f0f0f0fu) | (((u[0] >> 6) & 0x03030303u) << 4);
        u[2]               = low;
        u[0] &= 0x3f3f3f3fu;
        memcpy(h[b].sm, u, 16);
        h[b].d    = f16_avx2(ore_rd16(blk));
        h[b].dmin = f16_avx2(ore_rd16(blk + 2));
    }
}

// Frame f of block tb, columns [4 * k4, 4 * k4 + 4).
ORE_INLINE int8_t * qcell(const ore_qact * a, int tb, int k4, int f) {
    return a->q + (((size_t) tb * (size_t) (a->n / 4) + (size_t) k4) * ORE_FB + (size_t) f) * 4;
}

ORE_AVX2 ORE_INLINE float hmax256(__m256 v) {
    __m128 m = _mm_max_ps(_mm256_castps256_ps128(v), _mm256_extractf128_ps(v, 1));
    m        = _mm_max_ps(m, _mm_movehl_ps(m, m));
    m        = _mm_max_ss(m, _mm_shuffle_ps(m, m, 1));
    return _mm_cvtss_f32(m);
}
ORE_AVX2 ORE_INLINE float hmin256(__m256 v) {
    __m128 m = _mm_min_ps(_mm256_castps256_ps128(v), _mm256_extractf128_ps(v, 1));
    m        = _mm_min_ps(m, _mm_movehl_ps(m, m));
    m        = _mm_min_ss(m, _mm_shuffle_ps(m, m, 1));
    return _mm_cvtss_f32(m);
}

// 32 floats * scale -> 32 int8, rounded to nearest even, in order.
ORE_AVX2 ORE_INLINE __m256i round32(const float * p, __m256 vs) {
    const __m256i i0  = _mm256_cvtps_epi32(_mm256_mul_ps(_mm256_loadu_ps(p), vs));
    const __m256i i1  = _mm256_cvtps_epi32(_mm256_mul_ps(_mm256_loadu_ps(p + 8), vs));
    const __m256i i2  = _mm256_cvtps_epi32(_mm256_mul_ps(_mm256_loadu_ps(p + 16), vs));
    const __m256i i3  = _mm256_cvtps_epi32(_mm256_mul_ps(_mm256_loadu_ps(p + 24), vs));
    const __m256i s01 = _mm256_packs_epi32(i0, i1);
    const __m256i s23 = _mm256_packs_epi32(i2, i3);
    const __m256i b   = _mm256_packs_epi16(s01, s23);
    return _mm256_permutevar8x32_epi32(b, _mm256_setr_epi32(0, 4, 1, 5, 2, 6, 3, 7));
}

// ---- quantize ---------------------------------------------------------------

ORE_AVX2
static void quantize_q8k_avx2(const float * x, size_t xstride, int tb0, int tb1, ore_qact * out) {
    const int nb = out->nb;
    for (int tb = tb0; tb < tb1; ++tb) {
        for (int f = 0; f < ORE_FB; ++f) {
            const int     t   = tb * ORE_FB + f;
            const float * row = x + (size_t) t * xstride;
            for (int b = 0; b < nb; ++b) {
                int8_t  tmp[256];
                int32_t sums[8] = { 0 };
                float   d       = 0.0f;
                float   m       = 0.0f;
                if (t < out->rows) {
                    const float * p  = row + b * 256;
                    __m256        mx = _mm256_loadu_ps(p), mn = mx;
                    for (int j = 8; j < 256; j += 8) {
                        const __m256 v = _mm256_loadu_ps(p + j);
                        mx             = _mm256_max_ps(mx, v);
                        mn             = _mm256_min_ps(mn, v);
                    }
                    const float vmax = hmax256(mx), vmin = hmin256(mn);
                    m                = (-vmin > vmax) ? vmin : vmax;
                }
                if (m != 0.0f) {
                    const float * p      = row + b * 256;
                    const float   iscale = -127.f / m;
                    const __m256  vs     = _mm256_set1_ps(iscale);
                    for (int g = 0; g < 8; ++g) {
                        const __m256i qv = round32(p + g * 32, vs);
                        _mm256_storeu_si256((__m256i *) (tmp + g * 32), qv);
                        const __m256i p16 = _mm256_maddubs_epi16(_mm256_set1_epi8(1), qv);
                        const __m256i p32 = _mm256_madd_epi16(p16, _mm256_set1_epi16(1));
                        __m128i s = _mm_add_epi32(_mm256_castsi256_si128(p32), _mm256_extracti128_si256(p32, 1));
                        s         = _mm_add_epi32(s, _mm_shuffle_epi32(s, 0x4e));
                        s         = _mm_add_epi32(s, _mm_shuffle_epi32(s, 0xb1));
                        sums[g]   = _mm_cvtsi128_si32(s);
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
        if (out->q3s) {
            const __m256i ones8  = _mm256_set1_epi8(1);
            const size_t  n4     = (size_t) out->n / 4;
            const int8_t * A     = out->q + (size_t) tb * n4 * 64;
            const int     has_hi = (out->rows - tb * ORE_FB) > 8;
            int16_t *     q3s    = out->q3s + (size_t) tb * (size_t) nb * 16 * 32;
            for (int g = 0; g < nb * 16; ++g) {
                const int8_t * Ag = A + (size_t) g * 4 * 64;
                __m256i        s0 = _mm256_maddubs_epi16(ones8, _mm256_loadu_si256((const __m256i *) Ag));
                s0 = _mm256_add_epi16(s0, _mm256_maddubs_epi16(ones8, _mm256_loadu_si256((const __m256i *) (Ag + 64))));
                s0 = _mm256_add_epi16(s0, _mm256_maddubs_epi16(ones8, _mm256_loadu_si256((const __m256i *) (Ag + 128))));
                s0 = _mm256_add_epi16(s0, _mm256_maddubs_epi16(ones8, _mm256_loadu_si256((const __m256i *) (Ag + 192))));
                _mm256_storeu_si256((__m256i *) (q3s + (size_t) g * 32), _mm256_slli_epi16(s0, 2));
                if (has_hi) {
                    __m256i s1 = _mm256_maddubs_epi16(ones8, _mm256_loadu_si256((const __m256i *) (Ag + 32)));
                    s1 = _mm256_add_epi16(s1, _mm256_maddubs_epi16(ones8, _mm256_loadu_si256((const __m256i *) (Ag + 96))));
                    s1 = _mm256_add_epi16(s1, _mm256_maddubs_epi16(ones8, _mm256_loadu_si256((const __m256i *) (Ag + 160))));
                    s1 = _mm256_add_epi16(s1, _mm256_maddubs_epi16(ones8, _mm256_loadu_si256((const __m256i *) (Ag + 224))));
                    _mm256_storeu_si256((__m256i *) (q3s + (size_t) g * 32 + 16), _mm256_slli_epi16(s1, 2));
                }
            }
        }
    }
}

ORE_AVX2
static void quantize_q80_avx2(const float * x, size_t xstride, int tb0, int tb1, ore_qact * out) {
    const int    nb      = out->nb;
    const __m256 absmask = _mm256_castsi256_ps(_mm256_set1_epi32(0x7fffffff));
    for (int tb = tb0; tb < tb1; ++tb) {
        for (int f = 0; f < ORE_FB; ++f) {
            const int     t   = tb * ORE_FB + f;
            const float * row = x + (size_t) t * xstride;
            for (int b = 0; b < nb; ++b) {
                int8_t tmp[32];
                float  d = 0.0f;
                if (t < out->rows) {
                    const float * p  = row + b * 32;
                    __m256        am = _mm256_and_ps(_mm256_loadu_ps(p), absmask);
                    am               = _mm256_max_ps(am, _mm256_and_ps(_mm256_loadu_ps(p + 8), absmask));
                    am               = _mm256_max_ps(am, _mm256_and_ps(_mm256_loadu_ps(p + 16), absmask));
                    am               = _mm256_max_ps(am, _mm256_and_ps(_mm256_loadu_ps(p + 24), absmask));
                    const float amax = hmax256(am);
                    const float dd   = amax / 127.0f;
                    const float id   = dd != 0.0f ? 1.0f / dd : 0.0f;
                    d = _mm_cvtss_f32(_mm_cvtph_ps(_mm_cvtps_ph(_mm_set_ss(dd), _MM_FROUND_TO_NEAREST_INT)));
                    _mm256_storeu_si256((__m256i *) tmp, round32(p, _mm256_set1_ps(id)));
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

// De-spilled 2x16 Q4_K kernel with L1-unpacked nibbles: nibbles for two weight
// rows are expanded once into L1 (one byte per weight, 0..15) and reused across
// all 16-frame blocks; separating the S and M loops keeps register pressure <=
// 12 YMM registers so nothing spills in the inner loop.
ORE_AVX2
static void q4k_unpack_nibbles_avx2(const uint8_t * wr, int nb, uint8_t * qout) {
    const __m256i m0f = _mm256_set1_epi8(0x0f);
    for (int b = 0; b < nb; ++b) {
        const uint8_t * qs  = wr + (size_t) b * ORE_Q4K_BYTES + 16;
        uint8_t *       dst = qout + (size_t) b * 256;
        for (int j = 0; j < 4; ++j) {
            const __m256i v = _mm256_loadu_si256((const __m256i *) (qs + j * 32));
            _mm256_storeu_si256((__m256i *) (dst + (2 * j) * 32), _mm256_and_si256(v, m0f));
            _mm256_storeu_si256((__m256i *) (dst + (2 * j + 1) * 32), _mm256_and_si256(_mm256_srli_epi16(v, 4), m0f));
        }
    }
}

#if ORE_DESKTOP_X86
ORE_NOINLINE ORE_AVX2
static void q4k_3x8_avx2(const uint32_t * q0, const uint32_t * q1, const uint32_t * q2,
                         const ore_q4k_hdr * h0, const ore_q4k_hdr * h1, const ore_q4k_hdr * h2,
                         int nb, const int8_t * A, const int32_t * G, const float * D,
                         float * o0, float * o1, float * o2) {
    __m256 s0 = _mm256_setzero_ps(), s1 = s0, s2 = s0;
    for (int b = 0; b < nb; ++b) {
        __m256i S0 = _mm256_setzero_si256(), S1 = S0, S2 = S0;
#if defined(__GNUC__) && !defined(__clang__)
#pragma GCC unroll 1
#endif
        for (int g = 0; g < 8; ++g) {
            const int      c0 = b * 64 + g * 8;
            const int8_t * Ag = A + (size_t) c0 * 64;
            __m256i        x0 = _mm256_loadu_si256((const __m256i *) Ag);
            __m256i        a0 = _mm256_maddubs_epi16(_mm256_set1_epi32((int) q0[c0]), x0);
            __m256i        a1 = _mm256_maddubs_epi16(_mm256_set1_epi32((int) q1[c0]), x0);
            __m256i        a2 = _mm256_maddubs_epi16(_mm256_set1_epi32((int) q2[c0]), x0);
#if defined(__GNUC__) && !defined(__clang__)
#pragma GCC unroll 1
#endif
            for (int c = 1; c < 8; ++c) {
                x0 = _mm256_loadu_si256((const __m256i *) (Ag + c * 64));
                a0 = _mm256_add_epi16(a0, _mm256_maddubs_epi16(_mm256_set1_epi32((int) q0[c0 + c]), x0));
                a1 = _mm256_add_epi16(a1, _mm256_maddubs_epi16(_mm256_set1_epi32((int) q1[c0 + c]), x0));
                a2 = _mm256_add_epi16(a2, _mm256_maddubs_epi16(_mm256_set1_epi32((int) q2[c0 + c]), x0));
            }
            S0 = _mm256_add_epi32(S0, _mm256_madd_epi16(a0, _mm256_set1_epi32((int) h0[b].sm[g] * 0x10001)));
            S1 = _mm256_add_epi32(S1, _mm256_madd_epi16(a1, _mm256_set1_epi32((int) h1[b].sm[g] * 0x10001)));
            S2 = _mm256_add_epi32(S2, _mm256_madd_epi16(a2, _mm256_set1_epi32((int) h2[b].sm[g] * 0x10001)));
        }
        __m256i M0 = _mm256_setzero_si256(), M1 = M0, M2 = M0;
        for (int g = 0; g < 8; ++g) {
            const __m256i g0 = _mm256_loadu_si256((const __m256i *) (G + ((size_t) b * 8 + g) * ORE_FB));
            M0 = _mm256_add_epi32(M0, _mm256_madd_epi16(g0, _mm256_set1_epi32((int) h0[b].sm[8 + g])));
            M1 = _mm256_add_epi32(M1, _mm256_madd_epi16(g0, _mm256_set1_epi32((int) h1[b].sm[8 + g])));
            M2 = _mm256_add_epi32(M2, _mm256_madd_epi16(g0, _mm256_set1_epi32((int) h2[b].sm[8 + g])));
        }
        const __m256 dx = _mm256_loadu_ps(D + (size_t) b * ORE_FB);
        s0 = _mm256_fnmadd_ps(_mm256_mul_ps(dx, _mm256_set1_ps(h0[b].dmin)), _mm256_cvtepi32_ps(M0), s0);
        s0 = _mm256_fmadd_ps(_mm256_mul_ps(dx, _mm256_set1_ps(h0[b].d)), _mm256_cvtepi32_ps(S0), s0);
        s1 = _mm256_fnmadd_ps(_mm256_mul_ps(dx, _mm256_set1_ps(h1[b].dmin)), _mm256_cvtepi32_ps(M1), s1);
        s1 = _mm256_fmadd_ps(_mm256_mul_ps(dx, _mm256_set1_ps(h1[b].d)), _mm256_cvtepi32_ps(S1), s1);
        s2 = _mm256_fnmadd_ps(_mm256_mul_ps(dx, _mm256_set1_ps(h2[b].dmin)), _mm256_cvtepi32_ps(M2), s2);
        s2 = _mm256_fmadd_ps(_mm256_mul_ps(dx, _mm256_set1_ps(h2[b].d)), _mm256_cvtepi32_ps(S2), s2);
    }
    _mm256_storeu_ps(o0, s0);
    _mm256_storeu_ps(o1, s1);
    _mm256_storeu_ps(o2, s2);
}

// 3x16 Q4_K kernel: 5 loads per 6 vpmaddubsw (0.83 loads/op vs 1.00 for 2x16
// and 1.25 for 4x8), zero spills in the inner c loop, bit-exact to generic.
ORE_NOINLINE ORE_AVX2
static void q4k_3x16_avx2(const uint32_t * q0, const uint32_t * q1, const uint32_t * q2,
                          const ore_q4k_hdr * h0, const ore_q4k_hdr * h1, const ore_q4k_hdr * h2,
                          int nb, const int8_t * A, const int32_t * G, const float * D,
                          float * o0, float * o1, float * o2) {
    memset(o0, 0, 16 * sizeof(float));
    memset(o1, 0, 16 * sizeof(float));
    memset(o2, 0, 16 * sizeof(float));
    for (int b = 0; b < nb; ++b) {
        __m256i S00 = _mm256_setzero_si256(), S01 = S00, S10 = S00, S11 = S00, S20 = S00, S21 = S00;
#if defined(__GNUC__) && !defined(__clang__)
#pragma GCC unroll 1
#endif
        for (int g = 0; g < 8; ++g) {
            const int      c0 = b * 64 + g * 8;
            const int8_t * Ag = A + (size_t) c0 * 64;
            __m256i        x0 = _mm256_loadu_si256((const __m256i *) Ag);
            __m256i        x1 = _mm256_loadu_si256((const __m256i *) (Ag + 32));
            __m256i        w;
            w = _mm256_set1_epi32((int) q0[c0]); __m256i a00 = _mm256_maddubs_epi16(w, x0), a01 = _mm256_maddubs_epi16(w, x1);
            w = _mm256_set1_epi32((int) q1[c0]); __m256i a10 = _mm256_maddubs_epi16(w, x0), a11 = _mm256_maddubs_epi16(w, x1);
            w = _mm256_set1_epi32((int) q2[c0]); __m256i a20 = _mm256_maddubs_epi16(w, x0), a21 = _mm256_maddubs_epi16(w, x1);
#if defined(__GNUC__) && !defined(__clang__)
#pragma GCC unroll 1
#endif
            for (int c = 1; c < 8; ++c) {
                x0 = _mm256_loadu_si256((const __m256i *) (Ag + c * 64));
                x1 = _mm256_loadu_si256((const __m256i *) (Ag + c * 64 + 32));
                w  = _mm256_set1_epi32((int) q0[c0 + c]);
                a00 = _mm256_add_epi16(a00, _mm256_maddubs_epi16(w, x0));
                a01 = _mm256_add_epi16(a01, _mm256_maddubs_epi16(w, x1));
                w  = _mm256_set1_epi32((int) q1[c0 + c]);
                a10 = _mm256_add_epi16(a10, _mm256_maddubs_epi16(w, x0));
                a11 = _mm256_add_epi16(a11, _mm256_maddubs_epi16(w, x1));
                w  = _mm256_set1_epi32((int) q2[c0 + c]);
                a20 = _mm256_add_epi16(a20, _mm256_maddubs_epi16(w, x0));
                a21 = _mm256_add_epi16(a21, _mm256_maddubs_epi16(w, x1));
            }
            __m256i k;
            k = _mm256_set1_epi32((int) h0[b].sm[g] * 0x10001);
            S00 = _mm256_add_epi32(S00, _mm256_madd_epi16(a00, k));
            S01 = _mm256_add_epi32(S01, _mm256_madd_epi16(a01, k));
            k = _mm256_set1_epi32((int) h1[b].sm[g] * 0x10001);
            S10 = _mm256_add_epi32(S10, _mm256_madd_epi16(a10, k));
            S11 = _mm256_add_epi32(S11, _mm256_madd_epi16(a11, k));
            k = _mm256_set1_epi32((int) h2[b].sm[g] * 0x10001);
            S20 = _mm256_add_epi32(S20, _mm256_madd_epi16(a20, k));
            S21 = _mm256_add_epi32(S21, _mm256_madd_epi16(a21, k));
        }
        __m256i M00 = _mm256_setzero_si256(), M01 = M00, M10 = M00, M11 = M00, M20 = M00, M21 = M00;
#if defined(__GNUC__) && !defined(__clang__)
#pragma GCC unroll 1
#endif
        for (int g = 0; g < 8; ++g) {
            const int32_t * Gg = G + ((size_t) b * 8 + g) * ORE_FB;
            const __m256i   g0 = _mm256_loadu_si256((const __m256i *) Gg);
            const __m256i   g1 = _mm256_loadu_si256((const __m256i *) (Gg + 8));
            __m256i         k;
            k = _mm256_set1_epi32((int) h0[b].sm[8 + g]);
            M00 = _mm256_add_epi32(M00, _mm256_madd_epi16(g0, k));
            M01 = _mm256_add_epi32(M01, _mm256_madd_epi16(g1, k));
            k = _mm256_set1_epi32((int) h1[b].sm[8 + g]);
            M10 = _mm256_add_epi32(M10, _mm256_madd_epi16(g0, k));
            M11 = _mm256_add_epi32(M11, _mm256_madd_epi16(g1, k));
            k = _mm256_set1_epi32((int) h2[b].sm[8 + g]);
            M20 = _mm256_add_epi32(M20, _mm256_madd_epi16(g0, k));
            M21 = _mm256_add_epi32(M21, _mm256_madd_epi16(g1, k));
        }
        const float * Db  = D + (size_t) b * ORE_FB;
        const __m256  dx0 = _mm256_loadu_ps(Db), dx1 = _mm256_loadu_ps(Db + 8);
        __m256        dm, dd, r;
        dm = _mm256_set1_ps(h0[b].dmin); dd = _mm256_set1_ps(h0[b].d);
        r  = _mm256_fnmadd_ps(_mm256_mul_ps(dx0, dm), _mm256_cvtepi32_ps(M00), _mm256_loadu_ps(o0));
        _mm256_storeu_ps(o0,     _mm256_fmadd_ps(_mm256_mul_ps(dx0, dd), _mm256_cvtepi32_ps(S00), r));
        r  = _mm256_fnmadd_ps(_mm256_mul_ps(dx1, dm), _mm256_cvtepi32_ps(M01), _mm256_loadu_ps(o0 + 8));
        _mm256_storeu_ps(o0 + 8, _mm256_fmadd_ps(_mm256_mul_ps(dx1, dd), _mm256_cvtepi32_ps(S01), r));
        dm = _mm256_set1_ps(h1[b].dmin); dd = _mm256_set1_ps(h1[b].d);
        r  = _mm256_fnmadd_ps(_mm256_mul_ps(dx0, dm), _mm256_cvtepi32_ps(M10), _mm256_loadu_ps(o1));
        _mm256_storeu_ps(o1,     _mm256_fmadd_ps(_mm256_mul_ps(dx0, dd), _mm256_cvtepi32_ps(S10), r));
        r  = _mm256_fnmadd_ps(_mm256_mul_ps(dx1, dm), _mm256_cvtepi32_ps(M11), _mm256_loadu_ps(o1 + 8));
        _mm256_storeu_ps(o1 + 8, _mm256_fmadd_ps(_mm256_mul_ps(dx1, dd), _mm256_cvtepi32_ps(S11), r));
        dm = _mm256_set1_ps(h2[b].dmin); dd = _mm256_set1_ps(h2[b].d);
        r  = _mm256_fnmadd_ps(_mm256_mul_ps(dx0, dm), _mm256_cvtepi32_ps(M20), _mm256_loadu_ps(o2));
        _mm256_storeu_ps(o2,     _mm256_fmadd_ps(_mm256_mul_ps(dx0, dd), _mm256_cvtepi32_ps(S20), r));
        r  = _mm256_fnmadd_ps(_mm256_mul_ps(dx1, dm), _mm256_cvtepi32_ps(M21), _mm256_loadu_ps(o2 + 8));
        _mm256_storeu_ps(o2 + 8, _mm256_fmadd_ps(_mm256_mul_ps(dx1, dd), _mm256_cvtepi32_ps(S21), r));
    }
}

ORE_AVX2
static void gemm_q4k_avx2(const uint8_t * w, int n_in, int r0, int r1, const ore_qact * x, float * y, size_t ystride) {
    const int    nb = n_in / 256;
    const size_t rb = (size_t) nb * ORE_Q4K_BYTES;
    const size_t n4 = (size_t) n_in / 4;
    uint8_t      qbuf[3][ORE_Q4K_MAX_COLS];
    ore_q4k_hdr  hb[3][ORE_Q4K_MAX_BLOCKS];
    for (int r = r0; r < r1; r += 3) {
        const int nr = ORE_MIN(3, r1 - r);
        for (int i = 0; i < 3; ++i) {
            const uint8_t * wi = w + (size_t) (r + ORE_MIN(i, nr - 1)) * rb;
            q4k_decode_row_avx2(wi, nb, hb[i]);
            q4k_unpack_nibbles_avx2(wi, nb, qbuf[i]);
        }
        const uint32_t * q0 = (const uint32_t *) qbuf[0];
        const uint32_t * q1 = (const uint32_t *) qbuf[1];
        const uint32_t * q2 = (const uint32_t *) qbuf[2];
        for (int tb = 0; tb < x->ntb; ++tb) {
            const int       valid = ORE_MIN(ORE_FB, x->rows - tb * ORE_FB);
            const int8_t *  A     = x->q + (size_t) tb * n4 * 64;
            const int32_t * G     = x->gs + (size_t) tb * nb * 8 * ORE_FB;
            const float *   D     = x->d + (size_t) tb * nb * ORE_FB;
            float           o[3][16];
            if (valid > 8) {
                q4k_3x16_avx2(q0, q1, q2, hb[0], hb[1], hb[2], nb, A, G, D, o[0], o[1], o[2]);
            } else {
                q4k_3x8_avx2(q0, q1, q2, hb[0], hb[1], hb[2], nb, A, G, D, o[0], o[1], o[2]);
            }
            float * yr = y + (size_t) tb * ORE_FB * ystride + r;
            for (int f = 0; f < valid; ++f) {
                float * yf = yr + (size_t) f * ystride;
                yf[0]      = o[0][f];
                if (nr > 1) yf[1] = o[1][f];
                if (nr > 2) yf[2] = o[2][f];
            }
        }
    }
}
#else  // ORE_DESKTOP_X86
ORE_NOINLINE ORE_AVX2
static void q4k_block_avx2_1(const uint32_t * q0, const uint32_t * q1, const ore_q4k_hdr * h0, const ore_q4k_hdr * h1,
                             int nb, const int8_t * A, const int32_t * G, const float * D, float * o0, float * o1) {
    __m256 s00 = _mm256_setzero_ps();
    __m256 s10 = _mm256_setzero_ps();
    for (int b = 0; b < nb; ++b) {
        __m256i S00 = _mm256_setzero_si256();
        __m256i S10 = _mm256_setzero_si256();
        for (int g = 0; g < 8; ++g) {
            const int      c0  = b * 64 + g * 8;
            const int8_t * Ag  = A + (size_t) c0 * 64;
            __m256i        a00 = _mm256_setzero_si256();
            __m256i        a10 = _mm256_setzero_si256();
            for (int c = 0; c < 8; ++c) {
                const __m256i x0 = _mm256_loadu_si256((const __m256i *) (Ag + c * 64));
                a00 = _mm256_add_epi16(a00, _mm256_maddubs_epi16(_mm256_set1_epi32((int) q0[c0 + c]), x0));
                a10 = _mm256_add_epi16(a10, _mm256_maddubs_epi16(_mm256_set1_epi32((int) q1[c0 + c]), x0));
            }
            const __m256i sc0 = _mm256_set1_epi32((int) h0[b].sm[g] * 0x10001);
            const __m256i sc1 = _mm256_set1_epi32((int) h1[b].sm[g] * 0x10001);
            S00 = _mm256_add_epi32(S00, _mm256_madd_epi16(a00, sc0));
            S10 = _mm256_add_epi32(S10, _mm256_madd_epi16(a10, sc1));
        }
        __m256i M00 = _mm256_setzero_si256();
        __m256i M10 = _mm256_setzero_si256();
        for (int g = 0; g < 8; ++g) {
            const __m256i g0 = _mm256_loadu_si256((const __m256i *) (G + ((size_t) b * 8 + g) * ORE_FB));
            M00 = _mm256_add_epi32(M00, _mm256_madd_epi16(g0, _mm256_set1_epi32((int) h0[b].sm[8 + g])));
            M10 = _mm256_add_epi32(M10, _mm256_madd_epi16(g0, _mm256_set1_epi32((int) h1[b].sm[8 + g])));
        }
        const __m256 dx0 = _mm256_loadu_ps(D + (size_t) b * ORE_FB);
        s00 = _mm256_fnmadd_ps(_mm256_mul_ps(dx0, _mm256_set1_ps(h0[b].dmin)), _mm256_cvtepi32_ps(M00), s00);
        s00 = _mm256_fmadd_ps(_mm256_mul_ps(dx0, _mm256_set1_ps(h0[b].d)), _mm256_cvtepi32_ps(S00), s00);
        s10 = _mm256_fnmadd_ps(_mm256_mul_ps(dx0, _mm256_set1_ps(h1[b].dmin)), _mm256_cvtepi32_ps(M10), s10);
        s10 = _mm256_fmadd_ps(_mm256_mul_ps(dx0, _mm256_set1_ps(h1[b].d)), _mm256_cvtepi32_ps(S10), s10);
    }
    _mm256_storeu_ps(o0, s00);
    _mm256_storeu_ps(o1, s10);
}

ORE_NOINLINE ORE_AVX2
static void q4k_block_avx2_2(const uint32_t * q0, const uint32_t * q1, const ore_q4k_hdr * h0, const ore_q4k_hdr * h1,
                             int nb, const int8_t * A, const int32_t * G, const float * D, float * o0, float * o1) {
    memset(o0, 0, 16 * sizeof(float));
    memset(o1, 0, 16 * sizeof(float));
    for (int b = 0; b < nb; ++b) {
        __m256i S00 = _mm256_setzero_si256(), S01 = S00;
        __m256i S10 = _mm256_setzero_si256(), S11 = S10;
#if defined(__GNUC__) && !defined(__clang__)
#pragma GCC unroll 1
#endif
        for (int g = 0; g < 8; ++g) {
            const int      c0  = b * 64 + g * 8;
            const int8_t * Ag  = A + (size_t) c0 * 64;
            __m256i        wb0 = _mm256_set1_epi32((int) q0[c0]);
            __m256i        wb1 = _mm256_set1_epi32((int) q1[c0]);
            __m256i        x0  = _mm256_loadu_si256((const __m256i *) Ag);
            __m256i        x1  = _mm256_loadu_si256((const __m256i *) (Ag + 32));
            __m256i        a00 = _mm256_maddubs_epi16(wb0, x0);
            __m256i        a10 = _mm256_maddubs_epi16(wb1, x0);
            __m256i        a01 = _mm256_maddubs_epi16(wb0, x1);
            __m256i        a11 = _mm256_maddubs_epi16(wb1, x1);
#if defined(__GNUC__) && !defined(__clang__)
#pragma GCC unroll 1
#endif
            for (int c = 1; c < 8; ++c) {
                wb0 = _mm256_set1_epi32((int) q0[c0 + c]);
                wb1 = _mm256_set1_epi32((int) q1[c0 + c]);
                x0  = _mm256_loadu_si256((const __m256i *) (Ag + c * 64));
                x1  = _mm256_loadu_si256((const __m256i *) (Ag + c * 64 + 32));
                a00 = _mm256_add_epi16(a00, _mm256_maddubs_epi16(wb0, x0));
                a10 = _mm256_add_epi16(a10, _mm256_maddubs_epi16(wb1, x0));
                a01 = _mm256_add_epi16(a01, _mm256_maddubs_epi16(wb0, x1));
                a11 = _mm256_add_epi16(a11, _mm256_maddubs_epi16(wb1, x1));
            }
            const __m256i sc0 = _mm256_set1_epi32((int) h0[b].sm[g] * 0x10001);
            const __m256i sc1 = _mm256_set1_epi32((int) h1[b].sm[g] * 0x10001);
            S00 = _mm256_add_epi32(S00, _mm256_madd_epi16(a00, sc0));
            S10 = _mm256_add_epi32(S10, _mm256_madd_epi16(a10, sc1));
            S01 = _mm256_add_epi32(S01, _mm256_madd_epi16(a01, sc0));
            S11 = _mm256_add_epi32(S11, _mm256_madd_epi16(a11, sc1));
        }
        __m256i M00 = _mm256_setzero_si256(), M01 = M00;
        __m256i M10 = _mm256_setzero_si256(), M11 = M10;
#if defined(__GNUC__) && !defined(__clang__)
#pragma GCC unroll 1
#endif
        for (int g = 0; g < 8; ++g) {
            const int32_t * Gg  = G + ((size_t) b * 8 + g) * ORE_FB;
            const __m256i   g0  = _mm256_loadu_si256((const __m256i *) Gg);
            const __m256i   g1  = _mm256_loadu_si256((const __m256i *) (Gg + 8));
            const __m256i   mn0 = _mm256_set1_epi32((int) h0[b].sm[8 + g]);
            const __m256i   mn1 = _mm256_set1_epi32((int) h1[b].sm[8 + g]);
            M00 = _mm256_add_epi32(M00, _mm256_madd_epi16(g0, mn0));
            M10 = _mm256_add_epi32(M10, _mm256_madd_epi16(g0, mn1));
            M01 = _mm256_add_epi32(M01, _mm256_madd_epi16(g1, mn0));
            M11 = _mm256_add_epi32(M11, _mm256_madd_epi16(g1, mn1));
        }
        const float * Db  = D + (size_t) b * ORE_FB;
        const __m256  dx0 = _mm256_loadu_ps(Db);
        const __m256  dx1 = _mm256_loadu_ps(Db + 8);
        __m256        r;
        r = _mm256_fnmadd_ps(_mm256_mul_ps(dx0, _mm256_set1_ps(h0[b].dmin)), _mm256_cvtepi32_ps(M00), _mm256_loadu_ps(o0));
        _mm256_storeu_ps(o0, _mm256_fmadd_ps(_mm256_mul_ps(dx0, _mm256_set1_ps(h0[b].d)), _mm256_cvtepi32_ps(S00), r));
        r = _mm256_fnmadd_ps(_mm256_mul_ps(dx0, _mm256_set1_ps(h1[b].dmin)), _mm256_cvtepi32_ps(M10), _mm256_loadu_ps(o1));
        _mm256_storeu_ps(o1, _mm256_fmadd_ps(_mm256_mul_ps(dx0, _mm256_set1_ps(h1[b].d)), _mm256_cvtepi32_ps(S10), r));
        r = _mm256_fnmadd_ps(_mm256_mul_ps(dx1, _mm256_set1_ps(h0[b].dmin)), _mm256_cvtepi32_ps(M01), _mm256_loadu_ps(o0 + 8));
        _mm256_storeu_ps(o0 + 8, _mm256_fmadd_ps(_mm256_mul_ps(dx1, _mm256_set1_ps(h0[b].d)), _mm256_cvtepi32_ps(S01), r));
        r = _mm256_fnmadd_ps(_mm256_mul_ps(dx1, _mm256_set1_ps(h1[b].dmin)), _mm256_cvtepi32_ps(M11), _mm256_loadu_ps(o1 + 8));
        _mm256_storeu_ps(o1 + 8, _mm256_fmadd_ps(_mm256_mul_ps(dx1, _mm256_set1_ps(h1[b].d)), _mm256_cvtepi32_ps(S11), r));
    }
}

ORE_AVX2
static void gemm_q4k_avx2(const uint8_t * w, int n_in, int r0, int r1, const ore_qact * x, float * y, size_t ystride) {
    const int    nb = n_in / 256;
    const size_t rb = (size_t) nb * ORE_Q4K_BYTES;
    const size_t n4 = (size_t) n_in / 4;
    uint8_t      qbuf[2][ORE_Q4K_MAX_COLS];
    for (int r = r0; r < r1; r += 2) {
        const int       pair = r + 1 < r1;
        const uint8_t * w0   = w + (size_t) r * rb;
        const uint8_t * w1   = pair ? w0 + rb : w0;
        ore_q4k_hdr     h0[ORE_Q4K_MAX_BLOCKS], h1[ORE_Q4K_MAX_BLOCKS];
        q4k_decode_row_avx2(w0, nb, h0);
        q4k_decode_row_avx2(w1, nb, h1);
        q4k_unpack_nibbles_avx2(w0, nb, qbuf[0]);
        q4k_unpack_nibbles_avx2(w1, nb, qbuf[1]);
        const uint32_t * q0 = (const uint32_t *) qbuf[0];
        const uint32_t * q1 = (const uint32_t *) qbuf[1];
        for (int tb = 0; tb < x->ntb; ++tb) {
            const int       valid = ORE_MIN(ORE_FB, x->rows - tb * ORE_FB);
            const int8_t *  A     = x->q + (size_t) tb * n4 * 64;
            const int32_t * G     = x->gs + (size_t) tb * nb * 8 * ORE_FB;
            const float *   D     = x->d + (size_t) tb * nb * ORE_FB;
            float           o0[16], o1[16];
            if (valid > 8) {
                q4k_block_avx2_2(q0, q1, h0, h1, nb, A, G, D, o0, o1);
            } else {
                q4k_block_avx2_1(q0, q1, h0, h1, nb, A, G, D, o0, o1);
            }
            float * yr = y + (size_t) tb * ORE_FB * ystride + r;
            for (int f = 0; f < valid; ++f) {
                yr[(size_t) f * ystride] = o0[f];
                if (pair) yr[(size_t) f * ystride + 1] = o1[f];
            }
        }
    }
}
#endif  // ORE_DESKTOP_X86

// ---- Q8_0 product -----------------------------------------------------------

// Two weight rows against a block of 16 frames (or 1 vector of 8 frames when
// valid <= 8), with F16C scales decoded once per row pair. Kept in separate
// noinline helpers so the inner loop never spills YMM registers.
ORE_NOINLINE ORE_AVX2
static void q80_block_avx2_1(const uint8_t * w0, const uint8_t * w1, const float * df0, const float * df1, int nb,
                             const int8_t * A, const float * D, float * o0, float * o1) {
    const __m256i ones = _mm256_set1_epi16(1);
    __m256        s00 = _mm256_setzero_ps(), s10 = _mm256_setzero_ps();
    for (int b = 0; b < nb; ++b) {
        const uint8_t * k0  = w0 + (size_t) b * ORE_Q80_BYTES;
        const uint8_t * k1  = w1 + (size_t) b * ORE_Q80_BYTES;
        __m256i         a00 = _mm256_setzero_si256(), a10 = _mm256_setzero_si256();
        for (int c = 0; c < 8; ++c) {
            const int8_t * Ac = A + ((size_t) b * 8 + c) * 64;
            const __m256i  x0 = _mm256_loadu_si256((const __m256i *) Ac);
            uint32_t       v;
            memcpy(&v, k0 + 2 + 4 * c, 4);
            const __m256i wb0 = _mm256_set1_epi32((int) v);
            a00 = _mm256_add_epi32(a00, _mm256_madd_epi16(_mm256_maddubs_epi16(_mm256_abs_epi8(wb0), _mm256_sign_epi8(x0, wb0)), ones));
            memcpy(&v, k1 + 2 + 4 * c, 4);
            const __m256i wb1 = _mm256_set1_epi32((int) v);
            a10 = _mm256_add_epi32(a10, _mm256_madd_epi16(_mm256_maddubs_epi16(_mm256_abs_epi8(wb1), _mm256_sign_epi8(x0, wb1)), ones));
        }
        const float  dw0 = df0 ? df0[b] : f16_avx2(ore_rd16(k0));
        const float  dw1 = df1 ? df1[b] : f16_avx2(ore_rd16(k1));
        const __m256 dx0 = _mm256_loadu_ps(D + (size_t) b * ORE_FB);
        s00 = _mm256_fmadd_ps(_mm256_cvtepi32_ps(a00), _mm256_mul_ps(dx0, _mm256_set1_ps(dw0)), s00);
        s10 = _mm256_fmadd_ps(_mm256_cvtepi32_ps(a10), _mm256_mul_ps(dx0, _mm256_set1_ps(dw1)), s10);
    }
    _mm256_storeu_ps(o0, s00);
    _mm256_storeu_ps(o1, s10);
}

ORE_NOINLINE ORE_AVX2
static void q80_block_avx2_2(const uint8_t * w0, const uint8_t * w1, const float * df0, const float * df1, int nb,
                             const int8_t * A, const float * D, float * o0, float * o1) {
    const __m256i ones = _mm256_set1_epi16(1);
    __m256        s00 = _mm256_setzero_ps(), s01 = _mm256_setzero_ps();
    __m256        s10 = _mm256_setzero_ps(), s11 = _mm256_setzero_ps();
    for (int b = 0; b < nb; ++b) {
        const uint8_t * k0  = w0 + (size_t) b * ORE_Q80_BYTES;
        const uint8_t * k1  = w1 + (size_t) b * ORE_Q80_BYTES;
        __m256i         a00 = _mm256_setzero_si256(), a01 = _mm256_setzero_si256();
        __m256i         a10 = _mm256_setzero_si256(), a11 = _mm256_setzero_si256();
#if defined(__GNUC__) && !defined(__clang__)
#pragma GCC unroll 1
#endif
        for (int c = 0; c < 8; ++c) {
            const int8_t * Ac = A + ((size_t) b * 8 + c) * 64;
            const __m256i  x0 = _mm256_loadu_si256((const __m256i *) Ac);
            const __m256i  x1 = _mm256_loadu_si256((const __m256i *) (Ac + 32));
            uint32_t       v;
            __m256i        wb, wa;
            memcpy(&v, k0 + 2 + 4 * c, 4);
            wb  = _mm256_set1_epi32((int) v);
            wa  = _mm256_abs_epi8(wb);
            a00 = _mm256_add_epi32(a00, _mm256_madd_epi16(_mm256_maddubs_epi16(wa, _mm256_sign_epi8(x0, wb)), ones));
            a01 = _mm256_add_epi32(a01, _mm256_madd_epi16(_mm256_maddubs_epi16(wa, _mm256_sign_epi8(x1, wb)), ones));
            memcpy(&v, k1 + 2 + 4 * c, 4);
            wb  = _mm256_set1_epi32((int) v);
            wa  = _mm256_abs_epi8(wb);
            a10 = _mm256_add_epi32(a10, _mm256_madd_epi16(_mm256_maddubs_epi16(wa, _mm256_sign_epi8(x0, wb)), ones));
            a11 = _mm256_add_epi32(a11, _mm256_madd_epi16(_mm256_maddubs_epi16(wa, _mm256_sign_epi8(x1, wb)), ones));
        }
        const float   dw0 = df0 ? df0[b] : f16_avx2(ore_rd16(k0));
        const float   dw1 = df1 ? df1[b] : f16_avx2(ore_rd16(k1));
        const float * Db  = D + (size_t) b * ORE_FB;
        const __m256  dx0 = _mm256_loadu_ps(Db);
        s00 = _mm256_fmadd_ps(_mm256_cvtepi32_ps(a00), _mm256_mul_ps(dx0, _mm256_set1_ps(dw0)), s00);
        s10 = _mm256_fmadd_ps(_mm256_cvtepi32_ps(a10), _mm256_mul_ps(dx0, _mm256_set1_ps(dw1)), s10);
        const __m256 dx1 = _mm256_loadu_ps(Db + 8);
        s01 = _mm256_fmadd_ps(_mm256_cvtepi32_ps(a01), _mm256_mul_ps(dx1, _mm256_set1_ps(dw0)), s01);
        s11 = _mm256_fmadd_ps(_mm256_cvtepi32_ps(a11), _mm256_mul_ps(dx1, _mm256_set1_ps(dw1)), s11);
    }
    _mm256_storeu_ps(o0, s00);
    _mm256_storeu_ps(o1, s10);
    _mm256_storeu_ps(o0 + 8, s01);
    _mm256_storeu_ps(o1 + 8, s11);
}

ORE_AVX2
static void gemm_q80_avx2(const uint8_t * w, int n_in, int r0, int r1, const ore_qact * x, float * y, size_t ystride) {
    const int    nb     = n_in / 32;
    const size_t rb     = (size_t) nb * ORE_Q80_BYTES;
    const size_t n4     = (size_t) n_in / 4;
    const int    cached = nb <= ORE_Q4K_MAX_COLS / 32;
    float        df0[ORE_Q4K_MAX_COLS / 32], df1[ORE_Q4K_MAX_COLS / 32];
    for (int r = r0; r < r1; r += 2) {
        const int       pair = r + 1 < r1;
        const uint8_t * w0   = w + (size_t) r * rb;
        const uint8_t * w1   = pair ? w0 + rb : w0;
        if (cached) {
            for (int b = 0; b < nb; ++b) {
                df0[b] = f16_avx2(ore_rd16(w0 + (size_t) b * ORE_Q80_BYTES));
                df1[b] = f16_avx2(ore_rd16(w1 + (size_t) b * ORE_Q80_BYTES));
            }
        }
        for (int tb = 0; tb < x->ntb; ++tb) {
            const int      valid = ORE_MIN(ORE_FB, x->rows - tb * ORE_FB);
            const int8_t * A     = x->q + (size_t) tb * n4 * 64;
            const float *  D     = x->d + (size_t) tb * nb * ORE_FB;
            float          o0[16], o1[16];
            if (valid > 8) {
                q80_block_avx2_2(w0, w1, cached ? df0 : NULL, cached ? df1 : NULL, nb, A, D, o0, o1);
            } else {
                q80_block_avx2_1(w0, w1, cached ? df0 : NULL, cached ? df1 : NULL, nb, A, D, o0, o1);
            }
            float * yr = y + (size_t) tb * ORE_FB * ystride + r;
            for (int f = 0; f < valid; ++f) {
                yr[(size_t) f * ystride] = o0[f];
                if (pair) yr[(size_t) f * ystride + 1] = o1[f];
            }
        }
    }
}

// ---- float product ----------------------------------------------------------

// Six weight rows against a block of 16 frames (two vectors of eight): each
// weight is broadcast and multiplied into the frame vectors, so every output
// accumulates in order of k. Twelve independent sums keep both multiply-add
// units busy.
#define ORE_F32_ROWS 6
ORE_AVX2
static void gemm_f32_avx2(const void * w, int w_is_f16, size_t wstride, int n_in, int r0, int r1, const float * xp,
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
                for (; k + 8 <= n_in; k += 8) {
                    _mm256_storeu_ps(dst + k, _mm256_cvtph_ps(_mm_loadu_si128((const __m128i *) (h + k))));
                }
                for (; k < n_in; ++k) dst[k] = ore_f16_to_f32(h[k]);
                wr[i] = dst;
            } else {
                wr[i] = (const float *) w + (size_t) ri * wstride;
            }
        }
        const float * w0 = wr[0], *w1 = wr[1], *w2 = wr[2], *w3 = wr[3], *w4 = wr[4], *w5 = wr[5];
        for (int tb = 0; tb < ntb; ++tb) {
            const int     valid = ORE_MIN(ORE_FB, rows - tb * ORE_FB);
            const float * xb    = xp + (size_t) tb * n_in * ORE_FB;
            float         out[6][16];
            if (valid > 8) {
                __m256 c00 = _mm256_setzero_ps(), c01 = _mm256_setzero_ps();
                __m256 c10 = _mm256_setzero_ps(), c11 = _mm256_setzero_ps();
                __m256 c20 = _mm256_setzero_ps(), c21 = _mm256_setzero_ps();
                __m256 c30 = _mm256_setzero_ps(), c31 = _mm256_setzero_ps();
                __m256 c40 = _mm256_setzero_ps(), c41 = _mm256_setzero_ps();
                __m256 c50 = _mm256_setzero_ps(), c51 = _mm256_setzero_ps();
                for (int k = 0; k < n_in; ++k) {
                    const float * xk = xb + (size_t) k * ORE_FB;
                    const __m256  x0 = _mm256_loadu_ps(xk);
                    const __m256  x1 = _mm256_loadu_ps(xk + 8);
                    const __m256  v0 = _mm256_broadcast_ss(w0 + k);
                    c00 = _mm256_fmadd_ps(v0, x0, c00);
                    c01 = _mm256_fmadd_ps(v0, x1, c01);
                    const __m256 v1 = _mm256_broadcast_ss(w1 + k);
                    c10 = _mm256_fmadd_ps(v1, x0, c10);
                    c11 = _mm256_fmadd_ps(v1, x1, c11);
                    const __m256 v2 = _mm256_broadcast_ss(w2 + k);
                    c20 = _mm256_fmadd_ps(v2, x0, c20);
                    c21 = _mm256_fmadd_ps(v2, x1, c21);
                    const __m256 v3 = _mm256_broadcast_ss(w3 + k);
                    c30 = _mm256_fmadd_ps(v3, x0, c30);
                    c31 = _mm256_fmadd_ps(v3, x1, c31);
                    const __m256 v4 = _mm256_broadcast_ss(w4 + k);
                    c40 = _mm256_fmadd_ps(v4, x0, c40);
                    c41 = _mm256_fmadd_ps(v4, x1, c41);
                    const __m256 v5 = _mm256_broadcast_ss(w5 + k);
                    c50 = _mm256_fmadd_ps(v5, x0, c50);
                    c51 = _mm256_fmadd_ps(v5, x1, c51);
                }
                _mm256_storeu_ps(out[0], c00);
                _mm256_storeu_ps(out[0] + 8, c01);
                _mm256_storeu_ps(out[1], c10);
                _mm256_storeu_ps(out[1] + 8, c11);
                _mm256_storeu_ps(out[2], c20);
                _mm256_storeu_ps(out[2] + 8, c21);
                _mm256_storeu_ps(out[3], c30);
                _mm256_storeu_ps(out[3] + 8, c31);
                _mm256_storeu_ps(out[4], c40);
                _mm256_storeu_ps(out[4] + 8, c41);
                _mm256_storeu_ps(out[5], c50);
                _mm256_storeu_ps(out[5] + 8, c51);
            } else {
                __m256 c00 = _mm256_setzero_ps(), c10 = c00, c20 = c00, c30 = c00, c40 = c00, c50 = c00;
                for (int k = 0; k < n_in; ++k) {
                    const __m256 x0 = _mm256_loadu_ps(xb + (size_t) k * ORE_FB);
                    c00 = _mm256_fmadd_ps(_mm256_broadcast_ss(w0 + k), x0, c00);
                    c10 = _mm256_fmadd_ps(_mm256_broadcast_ss(w1 + k), x0, c10);
                    c20 = _mm256_fmadd_ps(_mm256_broadcast_ss(w2 + k), x0, c20);
                    c30 = _mm256_fmadd_ps(_mm256_broadcast_ss(w3 + k), x0, c30);
                    c40 = _mm256_fmadd_ps(_mm256_broadcast_ss(w4 + k), x0, c40);
                    c50 = _mm256_fmadd_ps(_mm256_broadcast_ss(w5 + k), x0, c50);
                }
                _mm256_storeu_ps(out[0], c00);
                _mm256_storeu_ps(out[1], c10);
                _mm256_storeu_ps(out[2], c20);
                _mm256_storeu_ps(out[3], c30);
                _mm256_storeu_ps(out[4], c40);
                _mm256_storeu_ps(out[5], c50);
            }
            for (int i = 0; i < nr; ++i) {
                float * yr = y + (size_t) tb * ORE_FB * ystride + r + i;
                for (int f = 0; f < valid; ++f) yr[(size_t) f * ystride] = out[i][f];
            }
        }
    }
}

// ---- element-wise steps -------------------------------------------------------

// exp, eight at a time: ore_expf's operations (see ore_base.h).
ORE_AVX2 ORE_INLINE __m256 vexp(__m256 x) {
    const __m256  r = _mm256_set1_ps(0x1.8p23f);
    const __m256  z = _mm256_fmadd_ps(x, _mm256_set1_ps(0x1.715476p+0f), r);
    const __m256  n = _mm256_sub_ps(z, r);
    const __m256  b = _mm256_fnmadd_ps(n, _mm256_set1_ps(0x1.7f7d1cp-20f),
                                       _mm256_fnmadd_ps(n, _mm256_set1_ps(0x1.62e4p-1f), x));
    const __m256i e = _mm256_slli_epi32(_mm256_castps_si256(z), 23);
    const __m256  k = _mm256_castsi256_ps(_mm256_add_epi32(e, _mm256_castps_si256(_mm256_set1_ps(1))));
    const __m256  an = _mm256_andnot_ps(_mm256_set1_ps(-0.f), n);
    const __m256  c  = _mm256_cmp_ps(an, _mm256_set1_ps(126), _CMP_GT_OQ);
    const __m256  u  = _mm256_mul_ps(b, b);
    const __m256  j  = _mm256_fmadd_ps(
        _mm256_fmadd_ps(_mm256_fmadd_ps(_mm256_set1_ps(0x1.0e4020p-7f), b, _mm256_set1_ps(0x1.573e2ep-5f)), u,
                        _mm256_fmadd_ps(_mm256_set1_ps(0x1.555e66p-3f), b, _mm256_set1_ps(0x1.fffdb6p-2f))),
        u, _mm256_mul_ps(_mm256_set1_ps(0x1.ffffecp-1f), b));
    if (!_mm256_movemask_ps(c)) return _mm256_fmadd_ps(j, k, k);
    const __m256i g  = _mm256_and_si256(_mm256_castps_si256(_mm256_cmp_ps(n, _mm256_setzero_ps(), _CMP_LE_OQ)),
                                        _mm256_set1_epi32((int) 0x82000000u));
    const __m256  s1 = _mm256_castsi256_ps(_mm256_add_epi32(g, _mm256_set1_epi32(0x7f000000)));
    const __m256  s2 = _mm256_castsi256_ps(_mm256_sub_epi32(e, g));
    const __m256  d  = _mm256_cmp_ps(an, _mm256_set1_ps(192), _CMP_GT_OQ);
    return _mm256_blendv_ps(
        _mm256_blendv_ps(_mm256_fmadd_ps(j, k, k), _mm256_mul_ps(_mm256_fmadd_ps(s2, j, s2), s1), c),
        _mm256_mul_ps(s1, s1), d);
}

ORE_AVX2 ORE_INLINE __m256 vsilu(__m256 x) {
    return _mm256_div_ps(x, _mm256_add_ps(_mm256_set1_ps(1.0f), vexp(_mm256_sub_ps(_mm256_setzero_ps(), x))));
}

// Lanes 0-7 and 8-15 -> the pairwise sum the reference defines.
ORE_AVX2 ORE_INLINE float sum16v(__m256 a, __m256 b) {
    const __m256 t8 = _mm256_add_ps(a, b);                                                  // l + l+8
    const __m128 t4 = _mm_add_ps(_mm256_castps256_ps128(t8), _mm256_extractf128_ps(t8, 1));  // l + l+4
    const __m128 t2 = _mm_add_ps(t4, _mm_movehl_ps(t4, t4));                                 // l + l+2
    return _mm_cvtss_f32(_mm_add_ss(t2, _mm_shuffle_ps(t2, t2, 1)));
}

ORE_AVX2
static void layer_norm_avx2(const float * x, float * y, int n, const float * gamma, const float * beta, float eps) {
    __m256 s0 = _mm256_setzero_ps(), s1 = s0;
    int    i = 0;
    for (; i + 16 <= n; i += 16) {
        s0 = _mm256_add_ps(s0, _mm256_loadu_ps(x + i));
        s1 = _mm256_add_ps(s1, _mm256_loadu_ps(x + i + 8));
    }
    float tail[16] = { 0 };
    for (int j = 0; i + j < n; ++j) tail[j] = x[i + j];
    s0 = _mm256_add_ps(s0, _mm256_loadu_ps(tail));
    s1 = _mm256_add_ps(s1, _mm256_loadu_ps(tail + 8));
    const float  mean = sum16v(s0, s1) / (float) n;
    const __m256 vm   = _mm256_set1_ps(mean);
    __m256       v0 = _mm256_setzero_ps(), v1 = v0;
    for (i = 0; i + 16 <= n; i += 16) {
        const __m256 d0 = _mm256_sub_ps(_mm256_loadu_ps(x + i), vm);
        const __m256 d1 = _mm256_sub_ps(_mm256_loadu_ps(x + i + 8), vm);
        v0              = _mm256_fmadd_ps(d0, d0, v0);
        v1              = _mm256_fmadd_ps(d1, d1, v1);
    }
    float vt[16] = { 0 };
    for (int j = 0; i + j < n; ++j) vt[j] = x[i + j] - mean;
    {
        const __m256 d0 = _mm256_loadu_ps(vt), d1 = _mm256_loadu_ps(vt + 8);
        v0              = _mm256_fmadd_ps(d0, d0, v0);
        v1              = _mm256_fmadd_ps(d1, d1, v1);
    }
    const float  var   = sum16v(v0, v1) / (float) n;
    const float  scale = 1.0f / sqrtf(var + eps);
    const __m256 vs    = _mm256_set1_ps(scale);
    for (i = 0; i + 8 <= n; i += 8) {
        const __m256 d = _mm256_sub_ps(_mm256_loadu_ps(x + i), vm);
        _mm256_storeu_ps(
            y + i, _mm256_add_ps(_mm256_mul_ps(_mm256_mul_ps(d, vs), _mm256_loadu_ps(gamma + i)), _mm256_loadu_ps(beta + i)));
    }
    for (; i < n; ++i) {
        const float d = x[i] - mean;
        const float t = (d * scale) * gamma[i];
        y[i]          = t + beta[i];
    }
}

ORE_AVX2
static void silu_avx2(float * x, size_t n) {
    size_t i = 0;
    for (; i + 8 <= n; i += 8) _mm256_storeu_ps(x + i, vsilu(_mm256_loadu_ps(x + i)));
    for (; i < n; ++i) x[i] = x[i] / (1.0f + ore_expf(0.0f - x[i]));
}

ORE_AVX2
static void glu_avx2(const float * a, const float * b, float * out, size_t n) {
    size_t       i   = 0;
    const __m256 one = _mm256_set1_ps(1.0f);
    for (; i + 8 <= n; i += 8) {
        const __m256 e = vexp(_mm256_sub_ps(_mm256_setzero_ps(), _mm256_loadu_ps(b + i)));
        _mm256_storeu_ps(out + i, _mm256_mul_ps(_mm256_loadu_ps(a + i), _mm256_div_ps(one, _mm256_add_ps(one, e))));
    }
    for (; i < n; ++i) out[i] = a[i] * (1.0f / (1.0f + ore_expf(0.0f - b[i])));
}

ORE_AVX2
static void softmax_avx2(float * s, int n) {
    float mx = s[0];
    int   i  = 0;
    if (n >= 8) {
        __m256 m = _mm256_loadu_ps(s);
        for (i = 8; i + 8 <= n; i += 8) m = _mm256_max_ps(m, _mm256_loadu_ps(s + i));
        mx = hmax256(m);
    }
    for (; i < n; ++i) {
        if (s[i] > mx) mx = s[i];
    }
    const __m256 vmx = _mm256_set1_ps(mx);
    __m256       a0 = _mm256_setzero_ps(), a1 = a0;
    for (i = 0; i + 16 <= n; i += 16) {
        const __m256 e0 = vexp(_mm256_sub_ps(_mm256_loadu_ps(s + i), vmx));
        const __m256 e1 = vexp(_mm256_sub_ps(_mm256_loadu_ps(s + i + 8), vmx));
        _mm256_storeu_ps(s + i, e0);
        _mm256_storeu_ps(s + i + 8, e1);
        a0 = _mm256_add_ps(a0, e0);
        a1 = _mm256_add_ps(a1, e1);
    }
    float tail[16] = { 0 };
    for (int j = 0; i + j < n; ++j) {
        s[i + j] = ore_expf(s[i + j] - mx);
        tail[j]  = s[i + j];
    }
    a0 = _mm256_add_ps(a0, _mm256_loadu_ps(tail));
    a1 = _mm256_add_ps(a1, _mm256_loadu_ps(tail + 8));
    const float  inv  = 1.0f / sum16v(a0, a1);
    const __m256 vinv = _mm256_set1_ps(inv);
    for (i = 0; i + 8 <= n; i += 8) _mm256_storeu_ps(s + i, _mm256_mul_ps(_mm256_loadu_ps(s + i), vinv));
    for (; i < n; ++i) s[i] = s[i] * inv;
}

ORE_AVX2
static float log_sum_exp_avx2(const float * v, int n) {
    // The largest so far comes second: maxps gives that one back when the other
    // is not a number, as the plain loop does.
    __m256 top = _mm256_set1_ps(v[0]);
    int    i   = 0;
    for (; i + 8 <= n; i += 8) top = _mm256_max_ps(_mm256_loadu_ps(v + i), top);
    float mx = hmax256(top);
    for (; i < n; ++i) {
        if (v[i] > mx) mx = v[i];
    }
    const __m256 most = _mm256_set1_ps(mx), least = _mm256_set1_ps(-14.0f);
    __m256d      s0 = _mm256_setzero_pd(), s1 = s0;
    for (i = 0; i + 8 <= n; i += 8) {
        const __m256 d     = _mm256_sub_ps(_mm256_loadu_ps(v + i), most);
        const __m256 count = _mm256_cmp_ps(d, least, _CMP_GT_OQ);
        if (_mm256_testz_ps(count, count)) continue;
        const __m256 e = _mm256_and_ps(count, vexp(_mm256_and_ps(count, d)));
        s0             = _mm256_add_pd(s0, _mm256_cvtps_pd(_mm256_castps256_ps128(e)));
        s1             = _mm256_add_pd(s1, _mm256_cvtps_pd(_mm256_extractf128_ps(e, 1)));
    }
    double lane[4], sum = 0.0;
    _mm256_storeu_pd(lane, _mm256_add_pd(s0, s1));
    for (; i < n; ++i) {
        const float d = v[i] - mx;
        if (d > -14.0f) sum += (double) ore_expf(d);
    }
    sum += (lane[0] + lane[1]) + (lane[2] + lane[3]);
    return sum < 512.0 ? mx + (float) log(sum) : ore_kernels_generic.log_sum_exp(v, n);
}

ORE_AVX2
static void dwconv_bn_silu_avx2(const float * const * taps, const float * w, int k, int n, const float * scale,
                                const float * bias, float * out) {
    const float * pt[64];
    const float * pw[64];
    int           m = 0;
    for (int j = 0; j < k && m < 64; ++j) {
        if (taps[j]) {
            pt[m] = taps[j];
            pw[m] = w + (size_t) j * n;
            ++m;
        }
    }
    int c = 0;
    for (; c + 32 <= n; c += 32) {
        __m256 a0 = _mm256_setzero_ps(), a1 = a0, a2 = a0, a3 = a0;
        for (int j = 0; j < m; ++j) {
            const float * wj = pw[j] + c;
            const float * tj = pt[j] + c;
            a0 = _mm256_fmadd_ps(_mm256_loadu_ps(wj), _mm256_loadu_ps(tj), a0);
            a1 = _mm256_fmadd_ps(_mm256_loadu_ps(wj + 8), _mm256_loadu_ps(tj + 8), a1);
            a2 = _mm256_fmadd_ps(_mm256_loadu_ps(wj + 16), _mm256_loadu_ps(tj + 16), a2);
            a3 = _mm256_fmadd_ps(_mm256_loadu_ps(wj + 24), _mm256_loadu_ps(tj + 24), a3);
        }
        _mm256_storeu_ps(out + c,      vsilu(_mm256_add_ps(_mm256_mul_ps(a0, _mm256_loadu_ps(scale + c)),      _mm256_loadu_ps(bias + c))));
        _mm256_storeu_ps(out + c + 8,  vsilu(_mm256_add_ps(_mm256_mul_ps(a1, _mm256_loadu_ps(scale + c + 8)),  _mm256_loadu_ps(bias + c + 8))));
        _mm256_storeu_ps(out + c + 16, vsilu(_mm256_add_ps(_mm256_mul_ps(a2, _mm256_loadu_ps(scale + c + 16)), _mm256_loadu_ps(bias + c + 16))));
        _mm256_storeu_ps(out + c + 24, vsilu(_mm256_add_ps(_mm256_mul_ps(a3, _mm256_loadu_ps(scale + c + 24)), _mm256_loadu_ps(bias + c + 24))));
    }
    for (; c + 8 <= n; c += 8) {
        __m256 acc = _mm256_setzero_ps();
        for (int j = 0; j < m; ++j) acc = _mm256_fmadd_ps(_mm256_loadu_ps(pw[j] + c), _mm256_loadu_ps(pt[j] + c), acc);
        const __m256 u = _mm256_add_ps(_mm256_mul_ps(acc, _mm256_loadu_ps(scale + c)), _mm256_loadu_ps(bias + c));
        _mm256_storeu_ps(out + c, vsilu(u));
    }
    for (; c < n; ++c) {
        float acc = 0.0f;
        for (int j = 0; j < m; ++j) acc = fmaf(pw[j][c], pt[j][c], acc);
        const float t = acc * scale[c];
        const float u = t + bias[c];
        out[c]        = u / (1.0f + ore_expf(0.0f - u));
    }
}

ORE_AVX2
static void dwconv_bias_avx2(const float * const * taps, const float * w, int k, int n, const float * bias,
                             float * out) {
    const float * pt[64];
    const float * pw[64];
    int           m = 0;
    for (int j = 0; j < k && m < 64; ++j) {
        if (taps[j]) {
            pt[m] = taps[j];
            pw[m] = w + (size_t) j * n;
            ++m;
        }
    }
    int c = 0;
    for (; c + 32 <= n; c += 32) {
        __m256 a0 = _mm256_setzero_ps(), a1 = a0, a2 = a0, a3 = a0;
        for (int j = 0; j < m; ++j) {
            const float * wj = pw[j] + c;
            const float * tj = pt[j] + c;
            a0 = _mm256_fmadd_ps(_mm256_loadu_ps(wj), _mm256_loadu_ps(tj), a0);
            a1 = _mm256_fmadd_ps(_mm256_loadu_ps(wj + 8), _mm256_loadu_ps(tj + 8), a1);
            a2 = _mm256_fmadd_ps(_mm256_loadu_ps(wj + 16), _mm256_loadu_ps(tj + 16), a2);
            a3 = _mm256_fmadd_ps(_mm256_loadu_ps(wj + 24), _mm256_loadu_ps(tj + 24), a3);
        }
        _mm256_storeu_ps(out + c,      _mm256_add_ps(a0, _mm256_loadu_ps(bias + c)));
        _mm256_storeu_ps(out + c + 8,  _mm256_add_ps(a1, _mm256_loadu_ps(bias + c + 8)));
        _mm256_storeu_ps(out + c + 16, _mm256_add_ps(a2, _mm256_loadu_ps(bias + c + 16)));
        _mm256_storeu_ps(out + c + 24, _mm256_add_ps(a3, _mm256_loadu_ps(bias + c + 24)));
    }
    for (; c + 8 <= n; c += 8) {
        __m256 acc = _mm256_setzero_ps();
        for (int j = 0; j < m; ++j) acc = _mm256_fmadd_ps(_mm256_loadu_ps(pw[j] + c), _mm256_loadu_ps(pt[j] + c), acc);
        _mm256_storeu_ps(out + c, _mm256_add_ps(acc, _mm256_loadu_ps(bias + c)));
    }
    for (; c < n; ++c) {
        float acc = 0.0f;
        for (int j = 0; j < m; ++j) acc = fmaf(pw[j][c], pt[j][c], acc);
        out[c] = acc + bias[c];
    }
}

// Four rows at a time, so eight sums run side by side; each row is summed
// exactly as the reference sums it.
ORE_AVX2
static void gemv_f32_avx2(const float * w, int rows, int cols, const float * x, float * y) {
    const int full = cols & ~15;
    float     tx[16] = { 0 };
    for (int j = 0; full + j < cols; ++j) tx[j] = x[full + j];
    for (int r = 0; r < rows; r += 4) {
        const int     nr = ORE_MIN(4, rows - r);
        const float * w0 = w + (size_t) r * cols;
        const float * w1 = w + (size_t) (r + ORE_MIN(1, nr - 1)) * cols;
        const float * w2 = w + (size_t) (r + ORE_MIN(2, nr - 1)) * cols;
        const float * w3 = w + (size_t) (r + ORE_MIN(3, nr - 1)) * cols;
        __m256        a00 = _mm256_setzero_ps(), a01 = a00, a10 = a00, a11 = a00;
        __m256        a20 = a00, a21 = a00, a30 = a00, a31 = a00;
#define ORE_GEMV_STEP(W0, W1, W2, W3, X)                                   \
    {                                                                      \
        const __m256 x0 = _mm256_loadu_ps(X), x1 = _mm256_loadu_ps(X + 8); \
        a00 = _mm256_fmadd_ps(_mm256_loadu_ps(W0), x0, a00);               \
        a01 = _mm256_fmadd_ps(_mm256_loadu_ps(W0 + 8), x1, a01);           \
        a10 = _mm256_fmadd_ps(_mm256_loadu_ps(W1), x0, a10);               \
        a11 = _mm256_fmadd_ps(_mm256_loadu_ps(W1 + 8), x1, a11);           \
        a20 = _mm256_fmadd_ps(_mm256_loadu_ps(W2), x0, a20);               \
        a21 = _mm256_fmadd_ps(_mm256_loadu_ps(W2 + 8), x1, a21);           \
        a30 = _mm256_fmadd_ps(_mm256_loadu_ps(W3), x0, a30);               \
        a31 = _mm256_fmadd_ps(_mm256_loadu_ps(W3 + 8), x1, a31);           \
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
        y[r] = sum16v(a00, a01);
        if (nr > 1) y[r + 1] = sum16v(a10, a11);
        if (nr > 2) y[r + 2] = sum16v(a20, a21);
        if (nr > 3) y[r + 3] = sum16v(a30, a31);
    }
}

ORE_AVX2
static void gemv_q80_avx2(const uint8_t * w, int rows, int cols, const int8_t * xq, const float * xd, float * y) {
    const int     nb      = cols / ORE_Q80_BLOCK;
    const size_t  rstride = (size_t) nb * ORE_Q80_BYTES;
    const __m256i ones    = _mm256_set1_epi16(1);
    for (int r = 0; r < rows; r += 4) {
        const int       nr  = ORE_MIN(4, rows - r);
        const uint8_t * w0  = w + (size_t) r * rstride;
        const uint8_t * w1  = w + (size_t) (r + ORE_MIN(1, nr - 1)) * rstride;
        const uint8_t * w2  = w + (size_t) (r + ORE_MIN(2, nr - 1)) * rstride;
        const uint8_t * w3  = w + (size_t) (r + ORE_MIN(3, nr - 1)) * rstride;
        __m128          acc = _mm_setzero_ps();
        for (int b = 0; b < nb; ++b) {
            const __m256i   xv = _mm256_loadu_si256((const __m256i *) (xq + (size_t) b * 32));
            const size_t    bo = (size_t) b * ORE_Q80_BYTES;
            const uint8_t * b0 = w0 + bo, * b1 = w1 + bo, * b2 = w2 + bo, * b3 = w3 + bo;
            const __m256i   v0 = _mm256_loadu_si256((const __m256i *) (b0 + 2));
            const __m256i   v1 = _mm256_loadu_si256((const __m256i *) (b1 + 2));
            const __m256i   v2 = _mm256_loadu_si256((const __m256i *) (b2 + 2));
            const __m256i   v3 = _mm256_loadu_si256((const __m256i *) (b3 + 2));
            const __m256i   p0 = _mm256_madd_epi16(_mm256_maddubs_epi16(_mm256_abs_epi8(v0), _mm256_sign_epi8(xv, v0)), ones);
            const __m256i   p1 = _mm256_madd_epi16(_mm256_maddubs_epi16(_mm256_abs_epi8(v1), _mm256_sign_epi8(xv, v1)), ones);
            const __m256i   p2 = _mm256_madd_epi16(_mm256_maddubs_epi16(_mm256_abs_epi8(v2), _mm256_sign_epi8(xv, v2)), ones);
            const __m256i   p3 = _mm256_madd_epi16(_mm256_maddubs_epi16(_mm256_abs_epi8(v3), _mm256_sign_epi8(xv, v3)), ones);
            const __m256i   h01   = _mm256_hadd_epi32(p0, p1);
            const __m256i   h23   = _mm256_hadd_epi32(p2, p3);
            const __m256i   h0123 = _mm256_hadd_epi32(h01, h23);
            const __m128i   s4    = _mm_add_epi32(_mm256_castsi256_si128(h0123), _mm256_extracti128_si256(h0123, 1));
            const __m128i   hf    = _mm_setr_epi16((short) ore_rd16(b0), (short) ore_rd16(b1),
                                                   (short) ore_rd16(b2), (short) ore_rd16(b3), 0, 0, 0, 0);
            const __m128    dw    = _mm_mul_ps(_mm_cvtph_ps(hf), _mm_set1_ps(xd[b]));
            acc                   = _mm_fmadd_ps(dw, _mm_cvtepi32_ps(s4), acc);
        }
        float out[4];
        _mm_storeu_ps(out, acc);
        y[r] = out[0];
        if (nr > 1) y[r + 1] = out[1];
        if (nr > 2) y[r + 2] = out[2];
        if (nr > 3) y[r + 3] = out[3];
    }
}

ORE_AVX2
static void gemv_q80_nvec_avx2(const uint8_t * w, int rows, int cols, int n_vec, const int8_t * const * xq,
                               const float * const * xd, float * const * y) {
    if (n_vec <= 0 || rows <= 0) return;
    if (n_vec == 1) {
        gemv_q80_avx2(w, rows, cols, xq[0], xd[0], y[0]);
        return;
    }
    const int     nb      = cols / ORE_Q80_BLOCK;
    const size_t  rstride = (size_t) nb * ORE_Q80_BYTES;
    const __m256i ones    = _mm256_set1_epi16(1);
    for (int v0 = 0; v0 < n_vec; v0 += 4) {
        const int nv = ORE_MIN(4, n_vec - v0);
        if (nv == 1) {
            gemv_q80_avx2(w, rows, cols, xq[v0], xd[v0], y[v0]);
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
            __m128          acc0 = _mm_setzero_ps();
            __m128          acc1 = _mm_setzero_ps();
            __m128          acc2 = _mm_setzero_ps();
            __m128          acc3 = _mm_setzero_ps();
            for (int b = 0; b < nb; ++b) {
                const size_t  xo  = (size_t) b * 32;
                const size_t  bo  = (size_t) b * ORE_Q80_BYTES;
                const __m256i xv0 = _mm256_loadu_si256((const __m256i *) (xq0 + xo));
                const __m256i xv1 = _mm256_loadu_si256((const __m256i *) (xq1 + xo));
                const __m256i xv2 = _mm256_loadu_si256((const __m256i *) (xq2 + xo));
                const __m256i xv3 = _mm256_loadu_si256((const __m256i *) (xq3 + xo));
                const __m128  dx4 = _mm_set_ps(xd3[b], xd2[b], xd1[b], xd0[b]);
#define ORE_AVX2_Q80_ROW4(W, ACC)                                                                           \
    do {                                                                                                    \
        const uint8_t * blk  = (W) + bo;                                                                    \
        const float     dw   = f16_avx2(ore_rd16(blk));                                                     \
        const __m256i   wv   = _mm256_loadu_si256((const __m256i *) (blk + 2));                             \
        const __m256i   aw   = _mm256_abs_epi8(wv);                                                         \
        const __m256i   p0   = _mm256_madd_epi16(_mm256_maddubs_epi16(aw, _mm256_sign_epi8(xv0, wv)), ones); \
        const __m256i   p1   = _mm256_madd_epi16(_mm256_maddubs_epi16(aw, _mm256_sign_epi8(xv1, wv)), ones); \
        const __m256i   p2   = _mm256_madd_epi16(_mm256_maddubs_epi16(aw, _mm256_sign_epi8(xv2, wv)), ones); \
        const __m256i   p3   = _mm256_madd_epi16(_mm256_maddubs_epi16(aw, _mm256_sign_epi8(xv3, wv)), ones); \
        const __m256i   p01  = _mm256_hadd_epi32(p0, p1);                                                   \
        const __m256i   p23  = _mm256_hadd_epi32(p2, p3);                                                   \
        const __m256i   s0123 = _mm256_hadd_epi32(p01, p23);                                                \
        const __m128i   s4   = _mm_add_epi32(_mm256_castsi256_si128(s0123), _mm256_extracti128_si256(s0123, 1)); \
        const __m128    d4   = _mm_mul_ps(_mm_set1_ps(dw), dx4);                                            \
        (ACC)                = _mm_fmadd_ps(d4, _mm_cvtepi32_ps(s4), (ACC));                                \
    } while (0)
                ORE_AVX2_Q80_ROW4(w0, acc0);
                ORE_AVX2_Q80_ROW4(w1, acc1);
                ORE_AVX2_Q80_ROW4(w2, acc2);
                ORE_AVX2_Q80_ROW4(w3, acc3);
#undef ORE_AVX2_Q80_ROW4
            }
            float o[4][4];
            _mm_storeu_ps(o[0], acc0);
            _mm_storeu_ps(o[1], acc1);
            _mm_storeu_ps(o[2], acc2);
            _mm_storeu_ps(o[3], acc3);
            for (int i = 0; i < nr; ++i) {
                y0[r + i] = o[i][0];
                y1[r + i] = o[i][1];
                if (y2) y2[r + i] = o[i][2];
                if (y3) y3[r + i] = o[i][3];
            }
        }
    }
}

// ---- Q3_K rows as Q8_0 ones ------------------------------------------------------

// 32 weights are one bit and two bits of 32 bytes each, and the two halves of a
// register look up in the values of two groups.
ORE_AVX2
static void q3k_to_q80_avx2(const uint8_t * w, size_t blocks, uint8_t * out) {
    const __m256i three = _mm256_set1_epi8(3), four = _mm256_set1_epi8(4);
    for (; blocks > 0; --blocks, w += ORE_Q3K_BYTES) {
        const uint16_t d   = ore_q3k_scale(w);
        const __m256i  top = _mm256_loadu_si256((const __m256i *) w);
        uint8_t        sc[16];
        ore_q3k_scales(w, sc);
        for (int i = 0; i < 8; ++i, out += ORE_Q80_BYTES) {
            const __m256i low = _mm256_loadu_si256((const __m256i *) (w + 32 + (i >> 2) * 32));
            const __m256i one = _mm256_set1_epi8((char) (1 << i));
            const __m256i a   = _mm256_and_si256(_mm256_srl_epi16(low, _mm_cvtsi32_si128(2 * (i & 3))), three);
            const __m256i b   = _mm256_and_si256(_mm256_cmpeq_epi8(_mm256_and_si256(top, one), one), four);
            const __m256i v   = _mm256_inserti128_si256(
                _mm256_castsi128_si256(_mm_loadu_si128((const __m128i *) ore_q3k_values[sc[2 * i]])),
                _mm_loadu_si128((const __m128i *) ore_q3k_values[sc[2 * i + 1]]), 1);
            memcpy(out, &d, 2);
            _mm256_storeu_si256((__m256i *) (out + 2), _mm256_shuffle_epi8(v, _mm256_or_si256(a, b)));
        }
    }
}

// ---- direct Q3_K product (Q8_K activations) ---------------------------------

ORE_AVX2
static void q3k_unpack_row_avx2(const uint8_t * w, int nb, uint8_t * qout, int16_t * scout, float * dout) {
    const __m256i three = _mm256_set1_epi8(3), four = _mm256_set1_epi8(4);
    for (int b = 0; b < nb; ++b, w += ORE_Q3K_BYTES, qout += 256, scout += 16) {
        dout[b] = f16_avx2(ore_q3k_scale(w));
        _mm256_storeu_si256((__m256i *) scout, _mm256_cvtepi8_epi16(q3k_scales_32sub_xmm(w)));
        __m256i t = _mm256_loadu_si256((const __m256i *) w);
        __m256i l = _mm256_loadu_si256((const __m256i *) (w + 32));
        for (int i = 0; i < 4; ++i) {
            _mm256_storeu_si256((__m256i *) (qout + i * 32),
                                _mm256_or_si256(_mm256_and_si256(l, three),
                                                _mm256_and_si256(_mm256_slli_epi16(t, 2), four)));
            l = _mm256_srli_epi16(l, 2);
            t = _mm256_srli_epi16(t, 1);
        }
        l = _mm256_loadu_si256((const __m256i *) (w + 64));
        for (int i = 4; i < 8; ++i) {
            _mm256_storeu_si256((__m256i *) (qout + i * 32),
                                _mm256_or_si256(_mm256_and_si256(l, three),
                                                _mm256_and_si256(_mm256_slli_epi16(t, 2), four)));
            l = _mm256_srli_epi16(l, 2);
            t = _mm256_srli_epi16(t, 1);
        }
    }
}

#if ORE_DESKTOP_X86
ORE_NOINLINE ORE_AVX2
static void q3k_3x8_avx2(const uint32_t * q0, const uint32_t * q1, const uint32_t * q2,
                         const int16_t * sc0, const int16_t * sc1, const int16_t * sc2,
                         const float * d0, const float * d1, const float * d2,
                         int nb, const int8_t * A, const int16_t * SX, const float * D,
                         float * o0, float * o1, float * o2) {
    __m256 s0 = _mm256_setzero_ps(), s1 = s0, s2 = s0;
    for (int b = 0; b < nb; ++b) {
        __m256i S0 = _mm256_setzero_si256(), S1 = S0, S2 = S0;
#if defined(__GNUC__) && !defined(__clang__)
#pragma GCC unroll 1
#endif
        for (int g = 0; g < 16; ++g) {
            const int      c0 = b * 64 + g * 4;
            const int8_t * Ag = A + (size_t) c0 * 64;
            __m256i        x0 = _mm256_loadu_si256((const __m256i *) Ag);
            __m256i        a0 = _mm256_maddubs_epi16(_mm256_set1_epi32((int) q0[c0]), x0);
            __m256i        a1 = _mm256_maddubs_epi16(_mm256_set1_epi32((int) q1[c0]), x0);
            __m256i        a2 = _mm256_maddubs_epi16(_mm256_set1_epi32((int) q2[c0]), x0);
#if defined(__GNUC__) && !defined(__clang__)
#pragma GCC unroll 1
#endif
            for (int c = 1; c < 4; ++c) {
                x0 = _mm256_loadu_si256((const __m256i *) (Ag + c * 64));
                a0 = _mm256_add_epi16(a0, _mm256_maddubs_epi16(_mm256_set1_epi32((int) q0[c0 + c]), x0));
                a1 = _mm256_add_epi16(a1, _mm256_maddubs_epi16(_mm256_set1_epi32((int) q1[c0 + c]), x0));
                a2 = _mm256_add_epi16(a2, _mm256_maddubs_epi16(_mm256_set1_epi32((int) q2[c0 + c]), x0));
            }
            const __m256i sx = _mm256_loadu_si256((const __m256i *) (SX + (size_t) (b * 16 + g) * 32));
            S0 = _mm256_add_epi32(S0, _mm256_madd_epi16(_mm256_sub_epi16(a0, sx), _mm256_set1_epi16(sc0[b * 16 + g])));
            S1 = _mm256_add_epi32(S1, _mm256_madd_epi16(_mm256_sub_epi16(a1, sx), _mm256_set1_epi16(sc1[b * 16 + g])));
            S2 = _mm256_add_epi32(S2, _mm256_madd_epi16(_mm256_sub_epi16(a2, sx), _mm256_set1_epi16(sc2[b * 16 + g])));
        }
        const __m256 dx = _mm256_loadu_ps(D + (size_t) b * ORE_FB);
        s0 = _mm256_fmadd_ps(_mm256_cvtepi32_ps(S0), _mm256_mul_ps(dx, _mm256_set1_ps(d0[b])), s0);
        s1 = _mm256_fmadd_ps(_mm256_cvtepi32_ps(S1), _mm256_mul_ps(dx, _mm256_set1_ps(d1[b])), s1);
        s2 = _mm256_fmadd_ps(_mm256_cvtepi32_ps(S2), _mm256_mul_ps(dx, _mm256_set1_ps(d2[b])), s2);
    }
    _mm256_storeu_ps(o0, s0);
    _mm256_storeu_ps(o1, s1);
    _mm256_storeu_ps(o2, s2);
}

// 3x16 Q3_K kernel: 5 loads per 6 vpmaddubsw (0.83 loads/op vs 1.00 for 2x16),
// zero spills inside the inner c loop, bit-exact to generic.
ORE_NOINLINE ORE_AVX2
static void q3k_3x16_avx2(const uint32_t * q0, const uint32_t * q1, const uint32_t * q2,
                          const int16_t * sc0, const int16_t * sc1, const int16_t * sc2,
                          const float * d0, const float * d1, const float * d2,
                          int nb, const int8_t * A, const int16_t * SX, const float * D,
                          float * o0, float * o1, float * o2) {
    memset(o0, 0, 16 * sizeof(float));
    memset(o1, 0, 16 * sizeof(float));
    memset(o2, 0, 16 * sizeof(float));
    for (int b = 0; b < nb; ++b) {
        __m256i S00 = _mm256_setzero_si256(), S01 = S00, S10 = S00, S11 = S00, S20 = S00, S21 = S00;
#if defined(__GNUC__) && !defined(__clang__)
#pragma GCC unroll 1
#endif
        for (int g = 0; g < 16; ++g) {
            const int      c0 = b * 64 + g * 4;
            const int8_t * Ag = A + (size_t) c0 * 64;
            __m256i        x0 = _mm256_loadu_si256((const __m256i *) Ag);
            __m256i        x1 = _mm256_loadu_si256((const __m256i *) (Ag + 32));
            __m256i        w;
            w = _mm256_set1_epi32((int) q0[c0]); __m256i a00 = _mm256_maddubs_epi16(w, x0), a01 = _mm256_maddubs_epi16(w, x1);
            w = _mm256_set1_epi32((int) q1[c0]); __m256i a10 = _mm256_maddubs_epi16(w, x0), a11 = _mm256_maddubs_epi16(w, x1);
            w = _mm256_set1_epi32((int) q2[c0]); __m256i a20 = _mm256_maddubs_epi16(w, x0), a21 = _mm256_maddubs_epi16(w, x1);
#if defined(__GNUC__) && !defined(__clang__)
#pragma GCC unroll 1
#endif
            for (int c = 1; c < 4; ++c) {
                x0 = _mm256_loadu_si256((const __m256i *) (Ag + c * 64));
                x1 = _mm256_loadu_si256((const __m256i *) (Ag + c * 64 + 32));
                w  = _mm256_set1_epi32((int) q0[c0 + c]);
                a00 = _mm256_add_epi16(a00, _mm256_maddubs_epi16(w, x0));
                a01 = _mm256_add_epi16(a01, _mm256_maddubs_epi16(w, x1));
                w  = _mm256_set1_epi32((int) q1[c0 + c]);
                a10 = _mm256_add_epi16(a10, _mm256_maddubs_epi16(w, x0));
                a11 = _mm256_add_epi16(a11, _mm256_maddubs_epi16(w, x1));
                w  = _mm256_set1_epi32((int) q2[c0 + c]);
                a20 = _mm256_add_epi16(a20, _mm256_maddubs_epi16(w, x0));
                a21 = _mm256_add_epi16(a21, _mm256_maddubs_epi16(w, x1));
            }
            const __m256i sx0 = _mm256_loadu_si256((const __m256i *) (SX + (size_t) (b * 16 + g) * 32));
            const __m256i sx1 = _mm256_loadu_si256((const __m256i *) (SX + (size_t) (b * 16 + g) * 32 + 16));
            __m256i       k;
            k = _mm256_set1_epi16(sc0[b * 16 + g]);
            S00 = _mm256_add_epi32(S00, _mm256_madd_epi16(_mm256_sub_epi16(a00, sx0), k));
            S01 = _mm256_add_epi32(S01, _mm256_madd_epi16(_mm256_sub_epi16(a01, sx1), k));
            k = _mm256_set1_epi16(sc1[b * 16 + g]);
            S10 = _mm256_add_epi32(S10, _mm256_madd_epi16(_mm256_sub_epi16(a10, sx0), k));
            S11 = _mm256_add_epi32(S11, _mm256_madd_epi16(_mm256_sub_epi16(a11, sx1), k));
            k = _mm256_set1_epi16(sc2[b * 16 + g]);
            S20 = _mm256_add_epi32(S20, _mm256_madd_epi16(_mm256_sub_epi16(a20, sx0), k));
            S21 = _mm256_add_epi32(S21, _mm256_madd_epi16(_mm256_sub_epi16(a21, sx1), k));
        }
        const float * Db  = D + (size_t) b * ORE_FB;
        const __m256  dx0 = _mm256_loadu_ps(Db), dx1 = _mm256_loadu_ps(Db + 8);
        __m256        fd;
        fd = _mm256_set1_ps(d0[b]);
        _mm256_storeu_ps(o0,     _mm256_fmadd_ps(_mm256_cvtepi32_ps(S00), _mm256_mul_ps(dx0, fd), _mm256_loadu_ps(o0)));
        _mm256_storeu_ps(o0 + 8, _mm256_fmadd_ps(_mm256_cvtepi32_ps(S01), _mm256_mul_ps(dx1, fd), _mm256_loadu_ps(o0 + 8)));
        fd = _mm256_set1_ps(d1[b]);
        _mm256_storeu_ps(o1,     _mm256_fmadd_ps(_mm256_cvtepi32_ps(S10), _mm256_mul_ps(dx0, fd), _mm256_loadu_ps(o1)));
        _mm256_storeu_ps(o1 + 8, _mm256_fmadd_ps(_mm256_cvtepi32_ps(S11), _mm256_mul_ps(dx1, fd), _mm256_loadu_ps(o1 + 8)));
        fd = _mm256_set1_ps(d2[b]);
        _mm256_storeu_ps(o2,     _mm256_fmadd_ps(_mm256_cvtepi32_ps(S20), _mm256_mul_ps(dx0, fd), _mm256_loadu_ps(o2)));
        _mm256_storeu_ps(o2 + 8, _mm256_fmadd_ps(_mm256_cvtepi32_ps(S21), _mm256_mul_ps(dx1, fd), _mm256_loadu_ps(o2 + 8)));
    }
}

ORE_AVX2
static void gemm_q3k_avx2(const uint8_t * w, int n_in, int r0, int r1, const ore_qact * x, float * y, size_t ystride) {
    const int nb = n_in / 256;
    if (nb > ORE_Q4K_MAX_BLOCKS || !x->q3s) {
        ore_gemm_q3k_generic(w, n_in, r0, r1, x, y, ystride);
        return;
    }
    const size_t rb = (size_t) nb * ORE_Q3K_BYTES;
    const size_t n4 = (size_t) n_in / 4;
    uint8_t      qbuf[3][ORE_Q4K_MAX_COLS];
    int16_t      scbuf[3][ORE_Q4K_MAX_BLOCKS * 16];
    float        dbuf[3][ORE_Q4K_MAX_BLOCKS];
    for (int r = r0; r < r1; r += 3) {
        const int nr = ORE_MIN(3, r1 - r);
        for (int i = 0; i < 3; ++i) {
            q3k_unpack_row_avx2(w + (size_t) (r + ORE_MIN(i, nr - 1)) * rb, nb, qbuf[i], scbuf[i], dbuf[i]);
        }
        const uint32_t * q0 = (const uint32_t *) qbuf[0], * q1 = (const uint32_t *) qbuf[1], * q2 = (const uint32_t *) qbuf[2];
        for (int tb = 0; tb < x->ntb; ++tb) {
            const int       valid = ORE_MIN(ORE_FB, x->rows - tb * ORE_FB);
            const int8_t *  A     = x->q + (size_t) tb * n4 * 64;
            const float *   D     = x->d + (size_t) tb * nb * ORE_FB;
            const int16_t * SX    = x->q3s + (size_t) tb * (size_t) nb * 16 * 32;
            float           o[3][16];
            if (valid > 8) {
                q3k_3x16_avx2(q0, q1, q2, scbuf[0], scbuf[1], scbuf[2],
                              dbuf[0], dbuf[1], dbuf[2], nb, A, SX, D, o[0], o[1], o[2]);
            } else {
                q3k_3x8_avx2(q0, q1, q2, scbuf[0], scbuf[1], scbuf[2],
                             dbuf[0], dbuf[1], dbuf[2], nb, A, SX, D, o[0], o[1], o[2]);
            }
            float * yr = y + (size_t) tb * ORE_FB * ystride + r;
            for (int f = 0; f < valid; ++f) {
                float * yf = yr + (size_t) f * ystride;
                yf[0]      = o[0][f];
                if (nr > 1) yf[1] = o[1][f];
                if (nr > 2) yf[2] = o[2][f];
            }
        }
    }
}

ORE_AVX2
static void gemv_q3k_avx2(const uint8_t * w, int rows, int cols, const int8_t * xq, const float * xd, float * y) {
    const int nb = cols / 256;
    if (nb > ORE_Q4K_MAX_BLOCKS) {
        ore_gemv_q3k_generic(w, rows, cols, xq, xd, y);
        return;
    }
    static const uint8_t shuf_tbl[8][16] = {
        { 0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 1, 1, 1, 1 },
        { 2, 2, 2, 2, 2, 2, 2, 2, 3, 3, 3, 3, 3, 3, 3, 3 },
        { 4, 4, 4, 4, 4, 4, 4, 4, 5, 5, 5, 5, 5, 5, 5, 5 },
        { 6, 6, 6, 6, 6, 6, 6, 6, 7, 7, 7, 7, 7, 7, 7, 7 },
        { 8, 8, 8, 8, 8, 8, 8, 8, 9, 9, 9, 9, 9, 9, 9, 9 },
        { 10, 10, 10, 10, 10, 10, 10, 10, 11, 11, 11, 11, 11, 11, 11, 11 },
        { 12, 12, 12, 12, 12, 12, 12, 12, 13, 13, 13, 13, 13, 13, 13, 13 },
        { 14, 14, 14, 14, 14, 14, 14, 14, 15, 15, 15, 15, 15, 15, 15, 15 },
    };
    const size_t  rstride = (size_t) nb * ORE_Q3K_BYTES;
    const __m256i three = _mm256_set1_epi8(3), four = _mm256_set1_epi8(4);
    const __m256i ones8 = _mm256_set1_epi8(1), ones16 = _mm256_set1_epi16(1);
    int16_t       sx4_i16[ORE_Q4K_MAX_BLOCKS * 16];
    for (int i = 0; i < nb * 8; ++i) {
        const __m256i xv  = _mm256_loadu_si256((const __m256i *) (xq + (size_t) i * 32));
        const __m256i p32 = _mm256_madd_epi16(_mm256_maddubs_epi16(ones8, xv), ones16);
        __m128i       lo  = _mm256_castsi256_si128(p32);
        __m128i       hi  = _mm256_extracti128_si256(p32, 1);
        lo                = _mm_add_epi32(lo, _mm_srli_si128(lo, 8));
        lo                = _mm_add_epi32(lo, _mm_srli_si128(lo, 4));
        hi                = _mm_add_epi32(hi, _mm_srli_si128(hi, 8));
        hi                = _mm_add_epi32(hi, _mm_srli_si128(hi, 4));
        sx4_i16[2 * i]     = (int16_t) (_mm_cvtsi128_si32(lo) * 4);
        sx4_i16[2 * i + 1] = (int16_t) (_mm_cvtsi128_si32(hi) * 4);
    }
    for (int r = 0; r < rows; r += 4) {
        const int       nr  = ORE_MIN(4, rows - r);
        const uint8_t * w0  = w + (size_t) r * rstride;
        const uint8_t * w1  = w + (size_t) (r + ORE_MIN(1, nr - 1)) * rstride;
        const uint8_t * w2  = w + (size_t) (r + ORE_MIN(2, nr - 1)) * rstride;
        const uint8_t * w3  = w + (size_t) (r + ORE_MIN(3, nr - 1)) * rstride;
        __m128          acc = _mm_setzero_ps();
        for (int b = 0; b < nb; ++b) {
            const size_t    bo   = (size_t) b * ORE_Q3K_BYTES;
            const uint8_t * b0   = w0 + bo, * b1 = w1 + bo, * b2 = w2 + bo, * b3 = w3 + bo;
            const __m128i   sc0b = q3k_scales_32sub_xmm(b0);
            const __m128i   sc1b = q3k_scales_32sub_xmm(b1);
            const __m128i   sc2b = q3k_scales_32sub_xmm(b2);
            const __m128i   sc3b = q3k_scales_32sub_xmm(b3);
            const __m256i   sxv  = _mm256_loadu_si256((const __m256i *) (sx4_i16 + b * 16));
            const __m256i   zero = _mm256_setzero_si256();
            __m256i         sum0 = _mm256_sub_epi32(zero, _mm256_madd_epi16(sxv, _mm256_cvtepi8_epi16(sc0b)));
            __m256i         sum1 = _mm256_sub_epi32(zero, _mm256_madd_epi16(sxv, _mm256_cvtepi8_epi16(sc1b)));
            __m256i         sum2 = _mm256_sub_epi32(zero, _mm256_madd_epi16(sxv, _mm256_cvtepi8_epi16(sc2b)));
            __m256i         sum3 = _mm256_sub_epi32(zero, _mm256_madd_epi16(sxv, _mm256_cvtepi8_epi16(sc3b)));
            __m256i         t0 = _mm256_loadu_si256((const __m256i *) b0);
            __m256i         t1 = _mm256_loadu_si256((const __m256i *) b1);
            __m256i         t2 = _mm256_loadu_si256((const __m256i *) b2);
            __m256i         t3 = _mm256_loadu_si256((const __m256i *) b3);
            for (int half = 0; half < 2; ++half) {
                __m256i l0 = _mm256_loadu_si256((const __m256i *) (b0 + 32 + half * 32));
                __m256i l1 = _mm256_loadu_si256((const __m256i *) (b1 + 32 + half * 32));
                __m256i l2 = _mm256_loadu_si256((const __m256i *) (b2 + 32 + half * 32));
                __m256i l3 = _mm256_loadu_si256((const __m256i *) (b3 + 32 + half * 32));
                for (int j = 0; j < 4; ++j) {
                    const int     i   = half * 4 + j;
                    const __m256i xv  = _mm256_loadu_si256((const __m256i *) (xq + ((size_t) b * 8 + i) * 32));
                    const __m128i shf = _mm_loadu_si128((const __m128i *) shuf_tbl[i]);
                    __m256i       q;
                    q    = _mm256_or_si256(_mm256_and_si256(l0, three), _mm256_and_si256(_mm256_slli_epi16(t0, 2), four));
                    sum0 = _mm256_add_epi32(sum0, _mm256_madd_epi16(_mm256_maddubs_epi16(q, xv), _mm256_cvtepi8_epi16(_mm_shuffle_epi8(sc0b, shf))));
                    q    = _mm256_or_si256(_mm256_and_si256(l1, three), _mm256_and_si256(_mm256_slli_epi16(t1, 2), four));
                    sum1 = _mm256_add_epi32(sum1, _mm256_madd_epi16(_mm256_maddubs_epi16(q, xv), _mm256_cvtepi8_epi16(_mm_shuffle_epi8(sc1b, shf))));
                    q    = _mm256_or_si256(_mm256_and_si256(l2, three), _mm256_and_si256(_mm256_slli_epi16(t2, 2), four));
                    sum2 = _mm256_add_epi32(sum2, _mm256_madd_epi16(_mm256_maddubs_epi16(q, xv), _mm256_cvtepi8_epi16(_mm_shuffle_epi8(sc2b, shf))));
                    q    = _mm256_or_si256(_mm256_and_si256(l3, three), _mm256_and_si256(_mm256_slli_epi16(t3, 2), four));
                    sum3 = _mm256_add_epi32(sum3, _mm256_madd_epi16(_mm256_maddubs_epi16(q, xv), _mm256_cvtepi8_epi16(_mm_shuffle_epi8(sc3b, shf))));
                    l0 = _mm256_srli_epi16(l0, 2); l1 = _mm256_srli_epi16(l1, 2);
                    l2 = _mm256_srli_epi16(l2, 2); l3 = _mm256_srli_epi16(l3, 2);
                    t0 = _mm256_srli_epi16(t0, 1); t1 = _mm256_srli_epi16(t1, 1);
                    t2 = _mm256_srli_epi16(t2, 1); t3 = _mm256_srli_epi16(t3, 1);
                }
            }
            const __m256i p01   = _mm256_hadd_epi32(sum0, sum1);
            const __m256i p23   = _mm256_hadd_epi32(sum2, sum3);
            const __m256i p0123 = _mm256_hadd_epi32(p01, p23);
            const __m128i s4    = _mm_add_epi32(_mm256_castsi256_si128(p0123), _mm256_extracti128_si256(p0123, 1));
            const __m128i hf    = _mm_setr_epi16((short) ore_q3k_scale(b0), (short) ore_q3k_scale(b1),
                                                 (short) ore_q3k_scale(b2), (short) ore_q3k_scale(b3), 0, 0, 0, 0);
            const __m128  dw    = _mm_mul_ps(_mm_set1_ps(xd[b]), _mm_cvtph_ps(hf));
            acc                 = _mm_fmadd_ps(_mm_cvtepi32_ps(s4), dw, acc);
        }
        float out[4];
        _mm_storeu_ps(out, acc);
        y[r] = out[0];
        if (nr > 1) y[r + 1] = out[1];
        if (nr > 2) y[r + 2] = out[2];
        if (nr > 3) y[r + 3] = out[3];
    }
}

ORE_AVX2
static void gemv_q4k_avx2(const uint8_t * w, int rows, int cols, const int8_t * xq, const float * xd,
                          const int32_t * xgs, float * y) {
    const int nb = cols / 256;
    if (nb > ORE_Q4K_MAX_BLOCKS) {
        ore_gemv_q4k_generic(w, rows, cols, xq, xd, xgs, y);
        return;
    }
    const size_t  rstride = (size_t) nb * ORE_Q4K_BYTES;
    const __m256i m0f     = _mm256_set1_epi8(0x0f);
    int16_t       gs16[ORE_Q4K_MAX_BLOCKS * 8];
    for (int i = 0; i < nb * 8; ++i) gs16[i] = (int16_t) xgs[i];
    for (int r = 0; r < rows; r += 4) {
        const int       nr = ORE_MIN(4, rows - r);
        const uint8_t * w0 = w + (size_t) r * rstride;
        const uint8_t * w1 = w + (size_t) (r + ORE_MIN(1, nr - 1)) * rstride;
        const uint8_t * w2 = w + (size_t) (r + ORE_MIN(2, nr - 1)) * rstride;
        const uint8_t * w3 = w + (size_t) (r + ORE_MIN(3, nr - 1)) * rstride;
        ore_q4k_hdr     hb[4][ORE_Q4K_MAX_BLOCKS];
        q4k_decode_row_avx2(w0, nb, hb[0]);
        q4k_decode_row_avx2(w1, nb, hb[1]);
        q4k_decode_row_avx2(w2, nb, hb[2]);
        q4k_decode_row_avx2(w3, nb, hb[3]);
        __m128 acc = _mm_setzero_ps();
        for (int b = 0; b < nb; ++b) {
            const size_t    bo   = (size_t) b * ORE_Q4K_BYTES + 16;
            const uint8_t * qs0  = w0 + bo, * qs1 = w1 + bo, * qs2 = w2 + bo, * qs3 = w3 + bo;
            __m256i         sum0 = _mm256_setzero_si256(), sum1 = sum0, sum2 = sum0, sum3 = sum0;
            for (int j = 0; j < 4; ++j) {
                const __m256i x0 = _mm256_loadu_si256((const __m256i *) (xq + ((size_t) b * 8 + 2 * j) * 32));
                const __m256i x1 = _mm256_loadu_si256((const __m256i *) (xq + ((size_t) b * 8 + 2 * j + 1) * 32));
                __m256i       v;
                v    = _mm256_loadu_si256((const __m256i *) (qs0 + j * 32));
                sum0 = _mm256_add_epi32(sum0, _mm256_madd_epi16(_mm256_maddubs_epi16(_mm256_and_si256(v, m0f), x0), _mm256_set1_epi16((int16_t) hb[0][b].sm[2 * j])));
                sum0 = _mm256_add_epi32(sum0, _mm256_madd_epi16(_mm256_maddubs_epi16(_mm256_and_si256(_mm256_srli_epi16(v, 4), m0f), x1), _mm256_set1_epi16((int16_t) hb[0][b].sm[2 * j + 1])));
                v    = _mm256_loadu_si256((const __m256i *) (qs1 + j * 32));
                sum1 = _mm256_add_epi32(sum1, _mm256_madd_epi16(_mm256_maddubs_epi16(_mm256_and_si256(v, m0f), x0), _mm256_set1_epi16((int16_t) hb[1][b].sm[2 * j])));
                sum1 = _mm256_add_epi32(sum1, _mm256_madd_epi16(_mm256_maddubs_epi16(_mm256_and_si256(_mm256_srli_epi16(v, 4), m0f), x1), _mm256_set1_epi16((int16_t) hb[1][b].sm[2 * j + 1])));
                v    = _mm256_loadu_si256((const __m256i *) (qs2 + j * 32));
                sum2 = _mm256_add_epi32(sum2, _mm256_madd_epi16(_mm256_maddubs_epi16(_mm256_and_si256(v, m0f), x0), _mm256_set1_epi16((int16_t) hb[2][b].sm[2 * j])));
                sum2 = _mm256_add_epi32(sum2, _mm256_madd_epi16(_mm256_maddubs_epi16(_mm256_and_si256(_mm256_srli_epi16(v, 4), m0f), x1), _mm256_set1_epi16((int16_t) hb[2][b].sm[2 * j + 1])));
                v    = _mm256_loadu_si256((const __m256i *) (qs3 + j * 32));
                sum3 = _mm256_add_epi32(sum3, _mm256_madd_epi16(_mm256_maddubs_epi16(_mm256_and_si256(v, m0f), x0), _mm256_set1_epi16((int16_t) hb[3][b].sm[2 * j])));
                sum3 = _mm256_add_epi32(sum3, _mm256_madd_epi16(_mm256_maddubs_epi16(_mm256_and_si256(_mm256_srli_epi16(v, 4), m0f), x1), _mm256_set1_epi16((int16_t) hb[3][b].sm[2 * j + 1])));
            }
            const __m256i p01   = _mm256_hadd_epi32(sum0, sum1);
            const __m256i p23   = _mm256_hadd_epi32(sum2, sum3);
            const __m256i p0123 = _mm256_hadd_epi32(p01, p23);
            const __m128i s4    = _mm_add_epi32(_mm256_castsi256_si128(p0123), _mm256_extracti128_si256(p0123, 1));
            const __m128i gv    = _mm_loadu_si128((const __m128i *) (gs16 + b * 8));
            const __m128i m0v   = _mm_madd_epi16(_mm_cvtepu8_epi16(_mm_loadl_epi64((const __m128i *) (hb[0][b].sm + 8))), gv);
            const __m128i m1v   = _mm_madd_epi16(_mm_cvtepu8_epi16(_mm_loadl_epi64((const __m128i *) (hb[1][b].sm + 8))), gv);
            const __m128i m2v   = _mm_madd_epi16(_mm_cvtepu8_epi16(_mm_loadl_epi64((const __m128i *) (hb[2][b].sm + 8))), gv);
            const __m128i m3v   = _mm_madd_epi16(_mm_cvtepu8_epi16(_mm_loadl_epi64((const __m128i *) (hb[3][b].sm + 8))), gv);
            const __m128i m4    = _mm_hadd_epi32(_mm_hadd_epi32(m0v, m1v), _mm_hadd_epi32(m2v, m3v));
            const __m128  vdx   = _mm_set1_ps(xd[b]);
            const __m128  vdmin = _mm_setr_ps(hb[0][b].dmin, hb[1][b].dmin, hb[2][b].dmin, hb[3][b].dmin);
            const __m128  vd    = _mm_setr_ps(hb[0][b].d, hb[1][b].d, hb[2][b].d, hb[3][b].d);
            acc                 = _mm_fnmadd_ps(_mm_mul_ps(vdx, vdmin), _mm_cvtepi32_ps(m4), acc);
            acc                 = _mm_fmadd_ps(_mm_mul_ps(vdx, vd), _mm_cvtepi32_ps(s4), acc);
        }
        float out[4];
        _mm_storeu_ps(out, acc);
        y[r] = out[0];
        if (nr > 1) y[r + 1] = out[1];
        if (nr > 2) y[r + 2] = out[2];
        if (nr > 3) y[r + 3] = out[3];
    }
}
#else  // ORE_DESKTOP_X86
ORE_NOINLINE ORE_AVX2
static void q3k_block_avx2_1(const uint32_t * q0, const uint32_t * q1, const int16_t * sc0, const int16_t * sc1,
                             const float * d0, const float * d1, int nb, const int8_t * A, const int16_t * SX,
                             const float * D, float * o0, float * o1) {
    __m256 s00 = _mm256_setzero_ps(), s10 = _mm256_setzero_ps();
    for (int b = 0; b < nb; ++b) {
        __m256i S00 = _mm256_setzero_si256(), S10 = _mm256_setzero_si256();
        for (int g = 0; g < 16; ++g) {
            const int      c0  = b * 64 + g * 4;
            const int8_t * Ag  = A + (size_t) c0 * 64;
            __m256i        x0  = _mm256_loadu_si256((const __m256i *) Ag);
            __m256i        a00 = _mm256_maddubs_epi16(_mm256_set1_epi32((int) q0[c0]), x0);
            __m256i        a10 = _mm256_maddubs_epi16(_mm256_set1_epi32((int) q1[c0]), x0);
            for (int c = 1; c < 4; ++c) {
                x0  = _mm256_loadu_si256((const __m256i *) (Ag + c * 64));
                a00 = _mm256_add_epi16(a00, _mm256_maddubs_epi16(_mm256_set1_epi32((int) q0[c0 + c]), x0));
                a10 = _mm256_add_epi16(a10, _mm256_maddubs_epi16(_mm256_set1_epi32((int) q1[c0 + c]), x0));
            }
            const __m256i sx0 = _mm256_loadu_si256((const __m256i *) (SX + (size_t) (b * 16 + g) * 32));
            S00 = _mm256_add_epi32(S00, _mm256_madd_epi16(_mm256_sub_epi16(a00, sx0), _mm256_set1_epi16(sc0[b * 16 + g])));
            S10 = _mm256_add_epi32(S10, _mm256_madd_epi16(_mm256_sub_epi16(a10, sx0), _mm256_set1_epi16(sc1[b * 16 + g])));
        }
        const __m256 dx0 = _mm256_loadu_ps(D + (size_t) b * ORE_FB);
        s00 = _mm256_fmadd_ps(_mm256_cvtepi32_ps(S00), _mm256_mul_ps(dx0, _mm256_set1_ps(d0[b])), s00);
        s10 = _mm256_fmadd_ps(_mm256_cvtepi32_ps(S10), _mm256_mul_ps(dx0, _mm256_set1_ps(d1[b])), s10);
    }
    _mm256_storeu_ps(o0, s00);
    _mm256_storeu_ps(o1, s10);
}

ORE_NOINLINE ORE_AVX2
static void q3k_block_avx2_2(const uint32_t * q0, const uint32_t * q1, const int16_t * sc0, const int16_t * sc1,
                             const float * d0, const float * d1, int nb, const int8_t * A, const int16_t * SX,
                             const float * D, float * o0, float * o1) {
    memset(o0, 0, 16 * sizeof(float));
    memset(o1, 0, 16 * sizeof(float));
    for (int b = 0; b < nb; ++b) {
        __m256i S00 = _mm256_setzero_si256(), S01 = S00, S10 = S00, S11 = S00;
        for (int g = 0; g < 16; ++g) {
            const int      c0  = b * 64 + g * 4;
            const int8_t * Ag  = A + (size_t) c0 * 64;
            __m256i        wb0 = _mm256_set1_epi32((int) q0[c0]);
            __m256i        wb1 = _mm256_set1_epi32((int) q1[c0]);
            __m256i        x0  = _mm256_loadu_si256((const __m256i *) Ag);
            __m256i        x1  = _mm256_loadu_si256((const __m256i *) (Ag + 32));
            __m256i        a00 = _mm256_maddubs_epi16(wb0, x0);
            __m256i        a10 = _mm256_maddubs_epi16(wb1, x0);
            __m256i        a01 = _mm256_maddubs_epi16(wb0, x1);
            __m256i        a11 = _mm256_maddubs_epi16(wb1, x1);
            for (int c = 1; c < 4; ++c) {
                wb0 = _mm256_set1_epi32((int) q0[c0 + c]);
                wb1 = _mm256_set1_epi32((int) q1[c0 + c]);
                x0  = _mm256_loadu_si256((const __m256i *) (Ag + c * 64));
                x1  = _mm256_loadu_si256((const __m256i *) (Ag + c * 64 + 32));
                a00 = _mm256_add_epi16(a00, _mm256_maddubs_epi16(wb0, x0));
                a10 = _mm256_add_epi16(a10, _mm256_maddubs_epi16(wb1, x0));
                a01 = _mm256_add_epi16(a01, _mm256_maddubs_epi16(wb0, x1));
                a11 = _mm256_add_epi16(a11, _mm256_maddubs_epi16(wb1, x1));
            }
            const __m256i sx0 = _mm256_loadu_si256((const __m256i *) (SX + (size_t) (b * 16 + g) * 32));
            const __m256i sx1 = _mm256_loadu_si256((const __m256i *) (SX + (size_t) (b * 16 + g) * 32 + 16));
            const __m256i k0  = _mm256_set1_epi16(sc0[b * 16 + g]);
            const __m256i k1  = _mm256_set1_epi16(sc1[b * 16 + g]);
            S00 = _mm256_add_epi32(S00, _mm256_madd_epi16(_mm256_sub_epi16(a00, sx0), k0));
            S10 = _mm256_add_epi32(S10, _mm256_madd_epi16(_mm256_sub_epi16(a10, sx0), k1));
            S01 = _mm256_add_epi32(S01, _mm256_madd_epi16(_mm256_sub_epi16(a01, sx1), k0));
            S11 = _mm256_add_epi32(S11, _mm256_madd_epi16(_mm256_sub_epi16(a11, sx1), k1));
        }
        const float * Db  = D + (size_t) b * ORE_FB;
        const __m256  dx0 = _mm256_loadu_ps(Db), dx1 = _mm256_loadu_ps(Db + 8);
        const __m256  fd0 = _mm256_set1_ps(d0[b]), fd1 = _mm256_set1_ps(d1[b]);
        _mm256_storeu_ps(o0,     _mm256_fmadd_ps(_mm256_cvtepi32_ps(S00), _mm256_mul_ps(dx0, fd0), _mm256_loadu_ps(o0)));
        _mm256_storeu_ps(o1,     _mm256_fmadd_ps(_mm256_cvtepi32_ps(S10), _mm256_mul_ps(dx0, fd1), _mm256_loadu_ps(o1)));
        _mm256_storeu_ps(o0 + 8, _mm256_fmadd_ps(_mm256_cvtepi32_ps(S01), _mm256_mul_ps(dx1, fd0), _mm256_loadu_ps(o0 + 8)));
        _mm256_storeu_ps(o1 + 8, _mm256_fmadd_ps(_mm256_cvtepi32_ps(S11), _mm256_mul_ps(dx1, fd1), _mm256_loadu_ps(o1 + 8)));
    }
}

ORE_AVX2
static void gemm_q3k_avx2(const uint8_t * w, int n_in, int r0, int r1, const ore_qact * x, float * y, size_t ystride) {
    const int nb = n_in / 256;
    if (nb > ORE_Q4K_MAX_BLOCKS || !x->q3s) {
        ore_gemm_q3k_generic(w, n_in, r0, r1, x, y, ystride);
        return;
    }
    const size_t rb = (size_t) nb * ORE_Q3K_BYTES;
    const size_t n4 = (size_t) n_in / 4;
    uint8_t      qbuf[2][ORE_Q4K_MAX_COLS];
    int16_t      scbuf[2][ORE_Q4K_MAX_BLOCKS * 16];
    float        dbuf[2][ORE_Q4K_MAX_BLOCKS];
    for (int r = r0; r < r1; r += 2) {
        const int pair = r + 1 < r1;
        q3k_unpack_row_avx2(w + (size_t) r * rb, nb, qbuf[0], scbuf[0], dbuf[0]);
        q3k_unpack_row_avx2(w + (size_t) (pair ? r + 1 : r) * rb, nb, qbuf[1], scbuf[1], dbuf[1]);
        const uint32_t * q0 = (const uint32_t *) qbuf[0];
        const uint32_t * q1 = (const uint32_t *) qbuf[1];
        for (int tb = 0; tb < x->ntb; ++tb) {
            const int       valid = ORE_MIN(ORE_FB, x->rows - tb * ORE_FB);
            const int8_t *  A     = x->q + (size_t) tb * n4 * 64;
            const float *   D     = x->d + (size_t) tb * nb * ORE_FB;
            const int16_t * SX    = x->q3s + (size_t) tb * (size_t) nb * 16 * 32;
            float           o0[16], o1[16];
            if (valid > 8) {
                q3k_block_avx2_2(q0, q1, scbuf[0], scbuf[1], dbuf[0], dbuf[1], nb, A, SX, D, o0, o1);
            } else {
                q3k_block_avx2_1(q0, q1, scbuf[0], scbuf[1], dbuf[0], dbuf[1], nb, A, SX, D, o0, o1);
            }
            float * yr = y + (size_t) tb * ORE_FB * ystride + r;
            for (int f = 0; f < valid; ++f) {
                yr[(size_t) f * ystride] = o0[f];
                if (pair) yr[(size_t) f * ystride + 1] = o1[f];
            }
        }
    }
}

ORE_AVX2
static void gemv_q3k_avx2(const uint8_t * w, int rows, int cols, const int8_t * xq, const float * xd, float * y) {
    const int nb = cols / 256;
    if (nb > ORE_Q4K_MAX_BLOCKS) {
        ore_gemv_q3k_generic(w, rows, cols, xq, xd, y);
        return;
    }
    const size_t  rstride = (size_t) nb * ORE_Q3K_BYTES;
    const __m256i three = _mm256_set1_epi8(3), four = _mm256_set1_epi8(4);
    const __m256i ones8 = _mm256_set1_epi8(1), ones16 = _mm256_set1_epi16(1);
    int16_t       sx4_i16[ORE_Q4K_MAX_BLOCKS * 16];
    for (int i = 0; i < nb * 8; ++i) {
        const __m256i xv  = _mm256_loadu_si256((const __m256i *) (xq + (size_t) i * 32));
        const __m256i p32 = _mm256_madd_epi16(_mm256_maddubs_epi16(ones8, xv), ones16);
        __m128i       lo  = _mm256_castsi256_si128(p32);
        __m128i       hi  = _mm256_extracti128_si256(p32, 1);
        lo = _mm_add_epi32(lo, _mm_srli_si128(lo, 8));
        lo = _mm_add_epi32(lo, _mm_srli_si128(lo, 4));
        hi = _mm_add_epi32(hi, _mm_srli_si128(hi, 8));
        hi = _mm_add_epi32(hi, _mm_srli_si128(hi, 4));
        sx4_i16[2 * i]     = (int16_t) (_mm_cvtsi128_si32(lo) * 4);
        sx4_i16[2 * i + 1] = (int16_t) (_mm_cvtsi128_si32(hi) * 4);
    }
    for (int r = 0; r < rows; r += 2) {
        const int       pair = r + 1 < rows;
        const uint8_t * w0   = w + (size_t) r * rstride;
        const uint8_t * w1   = pair ? w0 + rstride : w0;
        float           acc0 = 0.0f, acc1 = 0.0f;
        for (int b = 0; b < nb; ++b) {
            const uint8_t * b0   = w0 + (size_t) b * ORE_Q3K_BYTES;
            const uint8_t * b1   = w1 + (size_t) b * ORE_Q3K_BYTES;
            const __m256i   sc0v = _mm256_cvtepi8_epi16(q3k_scales_32sub_xmm(b0));
            const __m256i   sc1v = _mm256_cvtepi8_epi16(q3k_scales_32sub_xmm(b1));
            const __m256i   sxv  = _mm256_loadu_si256((const __m256i *) (sx4_i16 + b * 16));
            __m256i         sum0 = _mm256_sub_epi32(_mm256_setzero_si256(), _mm256_madd_epi16(sxv, sc0v));
            __m256i         sum1 = _mm256_sub_epi32(_mm256_setzero_si256(), _mm256_madd_epi16(sxv, sc1v));
            int16_t         sc0[16], sc1[16];
            _mm256_storeu_si256((__m256i *) sc0, sc0v);
            _mm256_storeu_si256((__m256i *) sc1, sc1v);
            __m256i t0 = _mm256_loadu_si256((const __m256i *) b0);
            __m256i t1 = _mm256_loadu_si256((const __m256i *) b1);
            for (int half = 0; half < 2; ++half) {
                __m256i l0 = _mm256_loadu_si256((const __m256i *) (b0 + 32 + half * 32));
                __m256i l1 = _mm256_loadu_si256((const __m256i *) (b1 + 32 + half * 32));
                for (int j = 0; j < 4; ++j) {
                    const int     i  = half * 4 + j;
                    const __m256i xv = _mm256_loadu_si256((const __m256i *) (xq + ((size_t) b * 8 + i) * 32));
                    const __m256i q0 = _mm256_or_si256(_mm256_and_si256(l0, three),
                                                       _mm256_and_si256(_mm256_slli_epi16(t0, 2), four));
                    const __m256i q1 = _mm256_or_si256(_mm256_and_si256(l1, three),
                                                       _mm256_and_si256(_mm256_slli_epi16(t1, 2), four));
                    const __m256i s0 = _mm256_set_m128i(_mm_set1_epi16(sc0[2 * i + 1]), _mm_set1_epi16(sc0[2 * i]));
                    const __m256i s1 = _mm256_set_m128i(_mm_set1_epi16(sc1[2 * i + 1]), _mm_set1_epi16(sc1[2 * i]));
                    sum0 = _mm256_add_epi32(sum0, _mm256_madd_epi16(_mm256_maddubs_epi16(q0, xv), s0));
                    sum1 = _mm256_add_epi32(sum1, _mm256_madd_epi16(_mm256_maddubs_epi16(q1, xv), s1));
                    l0 = _mm256_srli_epi16(l0, 2);
                    l1 = _mm256_srli_epi16(l1, 2);
                    t0 = _mm256_srli_epi16(t0, 1);
                    t1 = _mm256_srli_epi16(t1, 1);
                }
            }
            const __m256i p01 = _mm256_hadd_epi32(sum0, sum1);
            const __m128i p2  = _mm_add_epi32(_mm256_castsi256_si128(p01), _mm256_extracti128_si256(p01, 1));
            const __m128i p1  = _mm_hadd_epi32(p2, p2);
            const float   dx  = xd[b];
            acc0 = fmaf((float) _mm_cvtsi128_si32(p1), dx * f16_avx2(ore_q3k_scale(b0)), acc0);
            acc1 = fmaf((float) _mm_extract_epi32(p1, 1), dx * f16_avx2(ore_q3k_scale(b1)), acc1);
        }
        y[r] = acc0;
        if (pair) y[r + 1] = acc1;
    }
}

ORE_AVX2
static void gemv_q4k_avx2(const uint8_t * w, int rows, int cols, const int8_t * xq, const float * xd,
                          const int32_t * xgs, float * y) {
    const int nb = cols / 256;
    if (nb > ORE_Q4K_MAX_BLOCKS) {
        ore_gemv_q4k_generic(w, rows, cols, xq, xd, xgs, y);
        return;
    }
    const size_t  rstride = (size_t) nb * ORE_Q4K_BYTES;
    const __m256i m0f     = _mm256_set1_epi8(0x0f);
    int16_t       gs16[ORE_Q4K_MAX_BLOCKS * 8];
    for (int i = 0; i < nb * 8; ++i) gs16[i] = (int16_t) xgs[i];
    for (int r = 0; r < rows; r += 2) {
        const int       pair = r + 1 < rows;
        const uint8_t * w0   = w + (size_t) r * rstride;
        const uint8_t * w1   = pair ? w0 + rstride : w0;
        ore_q4k_hdr     h0[ORE_Q4K_MAX_BLOCKS], h1[ORE_Q4K_MAX_BLOCKS];
        q4k_decode_row_avx2(w0, nb, h0);
        q4k_decode_row_avx2(w1, nb, h1);
        float acc0 = 0.0f, acc1 = 0.0f;
        for (int b = 0; b < nb; ++b) {
            const uint8_t * qs0  = w0 + (size_t) b * ORE_Q4K_BYTES + 16;
            const uint8_t * qs1  = w1 + (size_t) b * ORE_Q4K_BYTES + 16;
            __m256i         sum0 = _mm256_setzero_si256();
            __m256i         sum1 = _mm256_setzero_si256();
            for (int j = 0; j < 4; ++j) {
                const __m256i v0  = _mm256_loadu_si256((const __m256i *) (qs0 + j * 32));
                const __m256i v1  = _mm256_loadu_si256((const __m256i *) (qs1 + j * 32));
                const __m256i x0  = _mm256_loadu_si256((const __m256i *) (xq + ((size_t) b * 8 + 2 * j) * 32));
                const __m256i x1  = _mm256_loadu_si256((const __m256i *) (xq + ((size_t) b * 8 + 2 * j + 1) * 32));
                const __m256i s0a = _mm256_set1_epi16((int16_t) h0[b].sm[2 * j]);
                const __m256i s0b = _mm256_set1_epi16((int16_t) h0[b].sm[2 * j + 1]);
                const __m256i s1a = _mm256_set1_epi16((int16_t) h1[b].sm[2 * j]);
                const __m256i s1b = _mm256_set1_epi16((int16_t) h1[b].sm[2 * j + 1]);
                sum0 = _mm256_add_epi32(sum0, _mm256_madd_epi16(_mm256_maddubs_epi16(_mm256_and_si256(v0, m0f), x0), s0a));
                sum0 = _mm256_add_epi32(sum0, _mm256_madd_epi16(_mm256_maddubs_epi16(_mm256_and_si256(_mm256_srli_epi16(v0, 4), m0f), x1), s0b));
                sum1 = _mm256_add_epi32(sum1, _mm256_madd_epi16(_mm256_maddubs_epi16(_mm256_and_si256(v1, m0f), x0), s1a));
                sum1 = _mm256_add_epi32(sum1, _mm256_madd_epi16(_mm256_maddubs_epi16(_mm256_and_si256(_mm256_srli_epi16(v1, 4), m0f), x1), s1b));
            }
            const __m256i p01 = _mm256_hadd_epi32(sum0, sum1);
            const __m128i p2  = _mm_add_epi32(_mm256_castsi256_si128(p01), _mm256_extracti128_si256(p01, 1));
            const __m128i p1  = _mm_hadd_epi32(p2, p2);
            const __m128i gv  = _mm_loadu_si128((const __m128i *) (gs16 + b * 8));
            const __m128i m0v = _mm_madd_epi16(_mm_cvtepu8_epi16(_mm_loadl_epi64((const __m128i *) (h0[b].sm + 8))), gv);
            const __m128i m1v = _mm_madd_epi16(_mm_cvtepu8_epi16(_mm_loadl_epi64((const __m128i *) (h1[b].sm + 8))), gv);
            const __m128i m01 = _mm_hadd_epi32(_mm_hadd_epi32(m0v, m1v), _mm_setzero_si128());
            const float   dx  = xd[b];
            acc0 = fmaf(-(dx * h0[b].dmin), (float) _mm_cvtsi128_si32(m01), acc0);
            acc0 = fmaf(dx * h0[b].d, (float) _mm_cvtsi128_si32(p1), acc0);
            acc1 = fmaf(-(dx * h1[b].dmin), (float) _mm_extract_epi32(m01, 1), acc1);
            acc1 = fmaf(dx * h1[b].d, (float) _mm_extract_epi32(p1, 1), acc1);
        }
        y[r] = acc0;
        if (pair) y[r + 1] = acc1;
    }
}
#endif  // ORE_DESKTOP_X86

// ---- sigmoid, rms_norm, multi-frame dwconv, attention, pack16 ---------------

ORE_AVX2
static void sigmoid_avx2(float * x, size_t n) {
    const __m256 one  = _mm256_set1_ps(1.0f);
    const __m256 zero = _mm256_setzero_ps();
    size_t       i    = 0;
    for (; i + 8 <= n; i += 8) {
        const __m256 v = _mm256_loadu_ps(x + i);
        _mm256_storeu_ps(x + i, _mm256_div_ps(one, _mm256_add_ps(one, vexp(_mm256_sub_ps(zero, v)))));
    }
    for (; i < n; ++i) x[i] = 1.0f / (1.0f + ore_expf(0.0f - x[i]));
}

ORE_AVX2
static void rms_norm_avx2(const float * x, float * y, int n, const float * g, double eps) {
    __m256 s0 = _mm256_setzero_ps(), s1 = s0;
    int    i = 0;
    for (; i + 16 <= n; i += 16) {
        const __m256 v0 = _mm256_loadu_ps(x + i);
        const __m256 v1 = _mm256_loadu_ps(x + i + 8);
        s0              = _mm256_fmadd_ps(v0, v0, s0);
        s1              = _mm256_fmadd_ps(v1, v1, s1);
    }
    float a[16];
    _mm256_storeu_ps(a, s0);
    _mm256_storeu_ps(a + 8, s1);
    for (; i < n; ++i) a[i & 15] = fmaf(x[i], x[i], a[i & 15]);
    double sum = 0.0;
    for (int j = 0; j < 16; ++j) sum += a[j];
    const float  f  = (float) (1.0 / sqrt(sum / n + eps));
    const __m256 vf = _mm256_set1_ps(f);
    i               = 0;
    if (g) {
        for (; i + 8 <= n; i += 8) {
            _mm256_storeu_ps(y + i, _mm256_mul_ps(_mm256_mul_ps(_mm256_loadu_ps(x + i), vf), _mm256_loadu_ps(g + i)));
        }
        for (; i < n; ++i) y[i] = (x[i] * f) * g[i];
    } else {
        for (; i + 8 <= n; i += 8) _mm256_storeu_ps(y + i, _mm256_mul_ps(_mm256_loadu_ps(x + i), vf));
        for (; i < n; ++i) y[i] = x[i] * f;
    }
}

ORE_AVX2
static void dwconv_bias_rows_avx2(const float * x, size_t xstride, const float * w, const float * bias, int T, int t0,
                                  int t1, int k, int n, float * out, size_t ostride) {
    const int half = (k - 1) / 2;
    const int tail = k - 1 - half;
    int       t    = t0;
    while (t < t1 && t < half) {
        const float * taps[64];
        for (int j = 0; j < k; ++j) {
            const int u = t + j - half;
            taps[j]     = (u >= 0 && u < T) ? x + (size_t) u * xstride : NULL;
        }
        dwconv_bias_avx2(taps, w, k, n, bias, out + (size_t) t * ostride);
        ++t;
    }
    const int inner_end = ORE_MIN(t1, T - tail);
    for (; t + 4 <= inner_end; t += 4) {
        float * o0 = out + (size_t) t * ostride;
        float * o1 = o0 + ostride;
        float * o2 = o1 + ostride;
        float * o3 = o2 + ostride;
        int     c  = 0;
        for (; c + 16 <= n; c += 16) {
            __m256 a00 = _mm256_setzero_ps(), a01 = a00, a10 = a00, a11 = a00;
            __m256 a20 = a00, a21 = a00, a30 = a00, a31 = a00;
            for (int j = 0; j < k; ++j) {
                const float * wj = w + (size_t) j * n + c;
                const __m256  w0 = _mm256_loadu_ps(wj), w1 = _mm256_loadu_ps(wj + 8);
                const float * x0 = x + (size_t) (t + j - half) * xstride + c;
                a00 = _mm256_fmadd_ps(w0, _mm256_loadu_ps(x0), a00);
                a01 = _mm256_fmadd_ps(w1, _mm256_loadu_ps(x0 + 8), a01);
                x0 += xstride;
                a10 = _mm256_fmadd_ps(w0, _mm256_loadu_ps(x0), a10);
                a11 = _mm256_fmadd_ps(w1, _mm256_loadu_ps(x0 + 8), a11);
                x0 += xstride;
                a20 = _mm256_fmadd_ps(w0, _mm256_loadu_ps(x0), a20);
                a21 = _mm256_fmadd_ps(w1, _mm256_loadu_ps(x0 + 8), a21);
                x0 += xstride;
                a30 = _mm256_fmadd_ps(w0, _mm256_loadu_ps(x0), a30);
                a31 = _mm256_fmadd_ps(w1, _mm256_loadu_ps(x0 + 8), a31);
            }
            const __m256 b0 = _mm256_loadu_ps(bias + c), b1 = _mm256_loadu_ps(bias + c + 8);
            _mm256_storeu_ps(o0 + c, _mm256_add_ps(a00, b0));
            _mm256_storeu_ps(o0 + c + 8, _mm256_add_ps(a01, b1));
            _mm256_storeu_ps(o1 + c, _mm256_add_ps(a10, b0));
            _mm256_storeu_ps(o1 + c + 8, _mm256_add_ps(a11, b1));
            _mm256_storeu_ps(o2 + c, _mm256_add_ps(a20, b0));
            _mm256_storeu_ps(o2 + c + 8, _mm256_add_ps(a21, b1));
            _mm256_storeu_ps(o3 + c, _mm256_add_ps(a30, b0));
            _mm256_storeu_ps(o3 + c + 8, _mm256_add_ps(a31, b1));
        }
        for (; c < n; ++c) {
            float s0 = 0.0f, s1 = 0.0f, s2 = 0.0f, s3 = 0.0f;
            for (int j = 0; j < k; ++j) {
                const float   wj = w[(size_t) j * n + c];
                const float * x0 = x + (size_t) (t + j - half) * xstride + c;
                s0 = fmaf(wj, x0[0], s0);
                s1 = fmaf(wj, x0[xstride], s1);
                s2 = fmaf(wj, x0[2 * xstride], s2);
                s3 = fmaf(wj, x0[3 * xstride], s3);
            }
            o0[c] = s0 + bias[c];
            o1[c] = s1 + bias[c];
            o2[c] = s2 + bias[c];
            o3[c] = s3 + bias[c];
        }
    }
    for (; t < t1; ++t) {
        const float * taps[64];
        for (int j = 0; j < k; ++j) {
            const int u = t + j - half;
            taps[j]     = (u >= 0 && u < T) ? x + (size_t) u * xstride : NULL;
        }
        dwconv_bias_avx2(taps, w, k, n, bias, out + (size_t) t * ostride);
    }
}

ORE_AVX2
static void dwconv_bn_silu_rows_avx2(const float * x, size_t xstride, const float * w, const float * scale,
                                     const float * bias, int T, int t0, int t1, int k, int n, float * out,
                                     size_t ostride) {
    const int half = (k - 1) / 2;
    const int tail = k - 1 - half;
    int       t    = t0;
    while (t < t1 && t < half) {
        const float * taps[64];
        for (int j = 0; j < k; ++j) {
            const int u = t + j - half;
            taps[j]     = (u >= 0 && u < T) ? x + (size_t) u * xstride : NULL;
        }
        dwconv_bn_silu_avx2(taps, w, k, n, scale, bias, out + (size_t) t * ostride);
        ++t;
    }
    const int inner_end = ORE_MIN(t1, T - tail);
    for (; t + 4 <= inner_end; t += 4) {
        float * o0 = out + (size_t) t * ostride;
        float * o1 = o0 + ostride;
        float * o2 = o1 + ostride;
        float * o3 = o2 + ostride;
        int     c  = 0;
        for (; c + 16 <= n; c += 16) {
            __m256 a00 = _mm256_setzero_ps(), a01 = a00, a10 = a00, a11 = a00;
            __m256 a20 = a00, a21 = a00, a30 = a00, a31 = a00;
            for (int j = 0; j < k; ++j) {
                const float * wj = w + (size_t) j * n + c;
                const __m256  w0 = _mm256_loadu_ps(wj), w1 = _mm256_loadu_ps(wj + 8);
                const float * x0 = x + (size_t) (t + j - half) * xstride + c;
                a00 = _mm256_fmadd_ps(w0, _mm256_loadu_ps(x0), a00);
                a01 = _mm256_fmadd_ps(w1, _mm256_loadu_ps(x0 + 8), a01);
                x0 += xstride;
                a10 = _mm256_fmadd_ps(w0, _mm256_loadu_ps(x0), a10);
                a11 = _mm256_fmadd_ps(w1, _mm256_loadu_ps(x0 + 8), a11);
                x0 += xstride;
                a20 = _mm256_fmadd_ps(w0, _mm256_loadu_ps(x0), a20);
                a21 = _mm256_fmadd_ps(w1, _mm256_loadu_ps(x0 + 8), a21);
                x0 += xstride;
                a30 = _mm256_fmadd_ps(w0, _mm256_loadu_ps(x0), a30);
                a31 = _mm256_fmadd_ps(w1, _mm256_loadu_ps(x0 + 8), a31);
            }
            const __m256 s0 = _mm256_loadu_ps(scale + c), s1 = _mm256_loadu_ps(scale + c + 8);
            const __m256 b0 = _mm256_loadu_ps(bias + c), b1 = _mm256_loadu_ps(bias + c + 8);
            _mm256_storeu_ps(o0 + c,     vsilu(_mm256_add_ps(_mm256_mul_ps(a00, s0), b0)));
            _mm256_storeu_ps(o0 + c + 8, vsilu(_mm256_add_ps(_mm256_mul_ps(a01, s1), b1)));
            _mm256_storeu_ps(o1 + c,     vsilu(_mm256_add_ps(_mm256_mul_ps(a10, s0), b0)));
            _mm256_storeu_ps(o1 + c + 8, vsilu(_mm256_add_ps(_mm256_mul_ps(a11, s1), b1)));
            _mm256_storeu_ps(o2 + c,     vsilu(_mm256_add_ps(_mm256_mul_ps(a20, s0), b0)));
            _mm256_storeu_ps(o2 + c + 8, vsilu(_mm256_add_ps(_mm256_mul_ps(a21, s1), b1)));
            _mm256_storeu_ps(o3 + c,     vsilu(_mm256_add_ps(_mm256_mul_ps(a30, s0), b0)));
            _mm256_storeu_ps(o3 + c + 8, vsilu(_mm256_add_ps(_mm256_mul_ps(a31, s1), b1)));
        }
        for (; c < n; ++c) {
            float s0 = 0.0f, s1 = 0.0f, s2 = 0.0f, s3 = 0.0f;
            for (int j = 0; j < k; ++j) {
                const float   wj = w[(size_t) j * n + c];
                const float * x0 = x + (size_t) (t + j - half) * xstride + c;
                s0 = fmaf(wj, x0[0], s0);
                s1 = fmaf(wj, x0[xstride], s1);
                s2 = fmaf(wj, x0[2 * xstride], s2);
                s3 = fmaf(wj, x0[3 * xstride], s3);
            }
            const float sc = scale[c], bi = bias[c];
            const float u0 = s0 * sc + bi, u1 = s1 * sc + bi, u2 = s2 * sc + bi, u3 = s3 * sc + bi;
            o0[c] = u0 / (1.0f + ore_expf(0.0f - u0));
            o1[c] = u1 / (1.0f + ore_expf(0.0f - u1));
            o2[c] = u2 / (1.0f + ore_expf(0.0f - u2));
            o3[c] = u3 / (1.0f + ore_expf(0.0f - u3));
        }
    }
    for (; t < t1; ++t) {
        const float * taps[64];
        for (int j = 0; j < k; ++j) {
            const int u = t + j - half;
            taps[j]     = (u >= 0 && u < T) ? x + (size_t) u * xstride : NULL;
        }
        dwconv_bn_silu_avx2(taps, w, k, n, scale, bias, out + (size_t) t * ostride);
    }
}

ORE_AVX2
static void pack16_avx2(const float * x, size_t xstride, int rows, int n, int tb0, int tb1, float * xp) {
    static const float zeros[8] = { 0 };
    for (int tb = tb0; tb < tb1; ++tb) {
        float * blk = xp + (size_t) tb * (size_t) n * ORE_FB;
        for (int half = 0; half < 2; ++half) {
            const int     t0 = tb * ORE_FB + half * 8;
            const float * r0 = t0 + 0 < rows ? x + (size_t) (t0 + 0) * xstride : NULL;
            const float * r1 = t0 + 1 < rows ? x + (size_t) (t0 + 1) * xstride : NULL;
            const float * r2 = t0 + 2 < rows ? x + (size_t) (t0 + 2) * xstride : NULL;
            const float * r3 = t0 + 3 < rows ? x + (size_t) (t0 + 3) * xstride : NULL;
            const float * r4 = t0 + 4 < rows ? x + (size_t) (t0 + 4) * xstride : NULL;
            const float * r5 = t0 + 5 < rows ? x + (size_t) (t0 + 5) * xstride : NULL;
            const float * r6 = t0 + 6 < rows ? x + (size_t) (t0 + 6) * xstride : NULL;
            const float * r7 = t0 + 7 < rows ? x + (size_t) (t0 + 7) * xstride : NULL;
            int           k  = 0;
            for (; k + 8 <= n; k += 8) {
                const __m256 v0  = r0 ? _mm256_loadu_ps(r0 + k) : _mm256_loadu_ps(zeros);
                const __m256 v1  = r1 ? _mm256_loadu_ps(r1 + k) : _mm256_loadu_ps(zeros);
                const __m256 v2  = r2 ? _mm256_loadu_ps(r2 + k) : _mm256_loadu_ps(zeros);
                const __m256 v3  = r3 ? _mm256_loadu_ps(r3 + k) : _mm256_loadu_ps(zeros);
                const __m256 v4  = r4 ? _mm256_loadu_ps(r4 + k) : _mm256_loadu_ps(zeros);
                const __m256 v5  = r5 ? _mm256_loadu_ps(r5 + k) : _mm256_loadu_ps(zeros);
                const __m256 v6  = r6 ? _mm256_loadu_ps(r6 + k) : _mm256_loadu_ps(zeros);
                const __m256 v7  = r7 ? _mm256_loadu_ps(r7 + k) : _mm256_loadu_ps(zeros);
                const __m256 t00 = _mm256_unpacklo_ps(v0, v1);
                const __m256 t01 = _mm256_unpackhi_ps(v0, v1);
                const __m256 t02 = _mm256_unpacklo_ps(v2, v3);
                const __m256 t03 = _mm256_unpackhi_ps(v2, v3);
                const __m256 t04 = _mm256_unpacklo_ps(v4, v5);
                const __m256 t05 = _mm256_unpackhi_ps(v4, v5);
                const __m256 t06 = _mm256_unpacklo_ps(v6, v7);
                const __m256 t07 = _mm256_unpackhi_ps(v6, v7);
                const __m256 s0  = _mm256_shuffle_ps(t00, t02, _MM_SHUFFLE(1, 0, 1, 0));
                const __m256 s1  = _mm256_shuffle_ps(t00, t02, _MM_SHUFFLE(3, 2, 3, 2));
                const __m256 s2  = _mm256_shuffle_ps(t01, t03, _MM_SHUFFLE(1, 0, 1, 0));
                const __m256 s3  = _mm256_shuffle_ps(t01, t03, _MM_SHUFFLE(3, 2, 3, 2));
                const __m256 s4  = _mm256_shuffle_ps(t04, t06, _MM_SHUFFLE(1, 0, 1, 0));
                const __m256 s5  = _mm256_shuffle_ps(t04, t06, _MM_SHUFFLE(3, 2, 3, 2));
                const __m256 s6  = _mm256_shuffle_ps(t05, t07, _MM_SHUFFLE(1, 0, 1, 0));
                const __m256 s7  = _mm256_shuffle_ps(t05, t07, _MM_SHUFFLE(3, 2, 3, 2));
                float *      dst = blk + (size_t) k * ORE_FB + half * 8;
                _mm256_storeu_ps(dst + 0 * ORE_FB, _mm256_permute2f128_ps(s0, s4, 0x20));
                _mm256_storeu_ps(dst + 1 * ORE_FB, _mm256_permute2f128_ps(s1, s5, 0x20));
                _mm256_storeu_ps(dst + 2 * ORE_FB, _mm256_permute2f128_ps(s2, s6, 0x20));
                _mm256_storeu_ps(dst + 3 * ORE_FB, _mm256_permute2f128_ps(s3, s7, 0x20));
                _mm256_storeu_ps(dst + 4 * ORE_FB, _mm256_permute2f128_ps(s0, s4, 0x31));
                _mm256_storeu_ps(dst + 5 * ORE_FB, _mm256_permute2f128_ps(s1, s5, 0x31));
                _mm256_storeu_ps(dst + 6 * ORE_FB, _mm256_permute2f128_ps(s2, s6, 0x31));
                _mm256_storeu_ps(dst + 7 * ORE_FB, _mm256_permute2f128_ps(s3, s7, 0x31));
            }
            for (; k < n; ++k) {
                float * dst = blk + (size_t) k * ORE_FB + half * 8;
                dst[0]      = r0 ? r0[k] : 0.0f;
                dst[1]      = r1 ? r1[k] : 0.0f;
                dst[2]      = r2 ? r2[k] : 0.0f;
                dst[3]      = r3 ? r3[k] : 0.0f;
                dst[4]      = r4 ? r4[k] : 0.0f;
                dst[5]      = r5 ? r5[k] : 0.0f;
                dst[6]      = r6 ? r6[k] : 0.0f;
                dst[7]      = r7 ? r7[k] : 0.0f;
            }
        }
    }
}

// Compact L1-tiled scaled dot-product attention: copies strided K and V into
// dense T x hd buffers (avoiding 4K-aliasing on wide QKV strides), processes
// 16 queries at a time, and computes P * V with 6 queries x 16 channels.
ORE_AVX2
static void attend_f32_avx2(const float * q, size_t qstride, const float * k_mat, size_t kstride, const float * v,
                            size_t vstride, float * o, size_t ostride, int T, int hd, float scale, float * scratch) {
    float * Kc     = scratch;
    float * Vc     = Kc + (size_t) T * (size_t) hd;
    float * scores = Vc + (size_t) T * (size_t) hd;
    float * qpack  = scores + (size_t) 16 * (size_t) T;
    float * fscr   = qpack + (size_t) 16 * (size_t) hd;
    for (int t = 0; t < T; ++t) {
        memcpy(Kc + (size_t) t * (size_t) hd, k_mat + (size_t) t * kstride, (size_t) hd * sizeof(float));
        memcpy(Vc + (size_t) t * (size_t) hd, v + (size_t) t * vstride, (size_t) hd * sizeof(float));
    }
    const __m256 vscale = _mm256_set1_ps(scale);
    for (int t0 = 0; t0 < T; t0 += 16) {
        const int nq = ORE_MIN(16, T - t0);
        pack16_avx2(q + (size_t) t0 * qstride, qstride, nq, hd, 0, 1, qpack);
        gemm_f32_avx2(Kc, 0, (size_t) hd, hd, 0, T, qpack, nq, scores, (size_t) T, fscr);
        for (int iq = 0; iq < nq; ++iq) {
            float * row = scores + (size_t) iq * (size_t) T;
            int     i   = 0;
            for (; i + 8 <= T; i += 8) _mm256_storeu_ps(row + i, _mm256_mul_ps(_mm256_loadu_ps(row + i), vscale));
            for (; i < T; ++i) row[i] *= scale;
            softmax_avx2(row, T);
        }
        for (int iq = 0; iq < nq; iq += 6) {
            const int     m  = ORE_MIN(6, nq - iq);
            const float * p0 = scores + (size_t) iq * (size_t) T;
            const float * p1 = scores + (size_t) (iq + ORE_MIN(1, m - 1)) * (size_t) T;
            const float * p2 = scores + (size_t) (iq + ORE_MIN(2, m - 1)) * (size_t) T;
            const float * p3 = scores + (size_t) (iq + ORE_MIN(3, m - 1)) * (size_t) T;
            const float * p4 = scores + (size_t) (iq + ORE_MIN(4, m - 1)) * (size_t) T;
            const float * p5 = scores + (size_t) (iq + ORE_MIN(5, m - 1)) * (size_t) T;
            float *       o0 = o + (size_t) (t0 + iq) * ostride;
            float *       o1 = o + (size_t) (t0 + iq + ORE_MIN(1, m - 1)) * ostride;
            float *       o2 = o + (size_t) (t0 + iq + ORE_MIN(2, m - 1)) * ostride;
            float *       o3 = o + (size_t) (t0 + iq + ORE_MIN(3, m - 1)) * ostride;
            float *       o4 = o + (size_t) (t0 + iq + ORE_MIN(4, m - 1)) * ostride;
            float *       o5 = o + (size_t) (t0 + iq + ORE_MIN(5, m - 1)) * ostride;
            int           c  = 0;
            for (; c + 16 <= hd; c += 16) {
                __m256 a00 = _mm256_setzero_ps(), a01 = a00, a10 = a00, a11 = a00;
                __m256 a20 = a00, a21 = a00, a30 = a00, a31 = a00, a40 = a00, a41 = a00, a50 = a00, a51 = a00;
                for (int tk = 0; tk < T; ++tk) {
                    const float * vk = Vc + (size_t) tk * (size_t) hd + c;
                    const __m256  v0 = _mm256_loadu_ps(vk), v1 = _mm256_loadu_ps(vk + 8);
                    __m256        w;
                    w = _mm256_broadcast_ss(p0 + tk); a00 = _mm256_fmadd_ps(w, v0, a00); a01 = _mm256_fmadd_ps(w, v1, a01);
                    w = _mm256_broadcast_ss(p1 + tk); a10 = _mm256_fmadd_ps(w, v0, a10); a11 = _mm256_fmadd_ps(w, v1, a11);
                    w = _mm256_broadcast_ss(p2 + tk); a20 = _mm256_fmadd_ps(w, v0, a20); a21 = _mm256_fmadd_ps(w, v1, a21);
                    w = _mm256_broadcast_ss(p3 + tk); a30 = _mm256_fmadd_ps(w, v0, a30); a31 = _mm256_fmadd_ps(w, v1, a31);
                    w = _mm256_broadcast_ss(p4 + tk); a40 = _mm256_fmadd_ps(w, v0, a40); a41 = _mm256_fmadd_ps(w, v1, a41);
                    w = _mm256_broadcast_ss(p5 + tk); a50 = _mm256_fmadd_ps(w, v0, a50); a51 = _mm256_fmadd_ps(w, v1, a51);
                }
                _mm256_storeu_ps(o0 + c, a00); _mm256_storeu_ps(o0 + c + 8, a01);
                if (m > 1) { _mm256_storeu_ps(o1 + c, a10); _mm256_storeu_ps(o1 + c + 8, a11); }
                if (m > 2) { _mm256_storeu_ps(o2 + c, a20); _mm256_storeu_ps(o2 + c + 8, a21); }
                if (m > 3) { _mm256_storeu_ps(o3 + c, a30); _mm256_storeu_ps(o3 + c + 8, a31); }
                if (m > 4) { _mm256_storeu_ps(o4 + c, a40); _mm256_storeu_ps(o4 + c + 8, a41); }
                if (m > 5) { _mm256_storeu_ps(o5 + c, a50); _mm256_storeu_ps(o5 + c + 8, a51); }
            }
            for (; c + 8 <= hd; c += 8) {
                __m256 a0 = _mm256_setzero_ps(), a1 = a0, a2 = a0, a3 = a0, a4 = a0, a5 = a0;
                for (int tk = 0; tk < T; ++tk) {
                    const __m256 v0 = _mm256_loadu_ps(Vc + (size_t) tk * (size_t) hd + c);
                    a0 = _mm256_fmadd_ps(_mm256_broadcast_ss(p0 + tk), v0, a0);
                    a1 = _mm256_fmadd_ps(_mm256_broadcast_ss(p1 + tk), v0, a1);
                    a2 = _mm256_fmadd_ps(_mm256_broadcast_ss(p2 + tk), v0, a2);
                    a3 = _mm256_fmadd_ps(_mm256_broadcast_ss(p3 + tk), v0, a3);
                    a4 = _mm256_fmadd_ps(_mm256_broadcast_ss(p4 + tk), v0, a4);
                    a5 = _mm256_fmadd_ps(_mm256_broadcast_ss(p5 + tk), v0, a5);
                }
                _mm256_storeu_ps(o0 + c, a0);
                if (m > 1) _mm256_storeu_ps(o1 + c, a1);
                if (m > 2) _mm256_storeu_ps(o2 + c, a2);
                if (m > 3) _mm256_storeu_ps(o3 + c, a3);
                if (m > 4) _mm256_storeu_ps(o4 + c, a4);
                if (m > 5) _mm256_storeu_ps(o5 + c, a5);
            }
            for (; c < hd; ++c) {
                float a0 = 0.0f, a1 = 0.0f, a2 = 0.0f, a3 = 0.0f, a4 = 0.0f, a5 = 0.0f;
                for (int tk = 0; tk < T; ++tk) {
                    const float vv = Vc[(size_t) tk * (size_t) hd + c];
                    a0 = fmaf(p0[tk], vv, a0);
                    a1 = fmaf(p1[tk], vv, a1);
                    a2 = fmaf(p2[tk], vv, a2);
                    a3 = fmaf(p3[tk], vv, a3);
                    a4 = fmaf(p4[tk], vv, a4);
                    a5 = fmaf(p5[tk], vv, a5);
                }
                o0[c] = a0;
                if (m > 1) o1[c] = a1;
                if (m > 2) o2[c] = a2;
                if (m > 3) o3[c] = a3;
                if (m > 4) o4[c] = a4;
                if (m > 5) o5[c] = a5;
            }
        }
    }
}

// ---- Low-rank add-on (LoRA) FP16 kernels (AVX2 + FMA + F16C) ----------------

ORE_AVX2 ORE_INLINE float lora_hsum256(__m256 v) {
    __m128 lo = _mm256_castps256_ps128(v);
    __m128 hi = _mm256_extractf128_ps(v, 1);
    __m128 s  = _mm_add_ps(lo, hi);
    s         = _mm_add_ps(s, _mm_movehl_ps(s, s));
    s         = _mm_add_ss(s, _mm_shuffle_ps(s, s, 1));
    return _mm_cvtss_f32(s);
}

ORE_AVX2
static void lora_down_avx2(const uint16_t * a, int rank, int n_in, float scale, const float * x, size_t xstride,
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
        for (; j + 2 <= rank; j += 2) {
            const uint16_t * a0 = a + (size_t) (j + 0) * (size_t) n_in;
            const uint16_t * a1 = a + (size_t) (j + 1) * (size_t) n_in;
            __m256 c00 = _mm256_setzero_ps(), c01 = _mm256_setzero_ps();
            __m256 c10 = _mm256_setzero_ps(), c11 = _mm256_setzero_ps();
            __m256 c20 = _mm256_setzero_ps(), c21 = _mm256_setzero_ps();
            __m256 c30 = _mm256_setzero_ps(), c31 = _mm256_setzero_ps();
            int k = 0;
            for (; k + 8 <= n_in; k += 8) {
                const __m256 va0 = _mm256_cvtph_ps(_mm_loadu_si128((const __m128i *) (a0 + k)));
                const __m256 va1 = _mm256_cvtph_ps(_mm_loadu_si128((const __m128i *) (a1 + k)));
                const __m256 vx0 = _mm256_loadu_ps(x0 + k);
                c00              = _mm256_fmadd_ps(va0, vx0, c00);
                c01              = _mm256_fmadd_ps(va1, vx0, c01);
                const __m256 vx1 = _mm256_loadu_ps(x1 + k);
                c10              = _mm256_fmadd_ps(va0, vx1, c10);
                c11              = _mm256_fmadd_ps(va1, vx1, c11);
                const __m256 vx2 = _mm256_loadu_ps(x2 + k);
                c20              = _mm256_fmadd_ps(va0, vx2, c20);
                c21              = _mm256_fmadd_ps(va1, vx2, c21);
                const __m256 vx3 = _mm256_loadu_ps(x3 + k);
                c30              = _mm256_fmadd_ps(va0, vx3, c30);
                c31              = _mm256_fmadd_ps(va1, vx3, c31);
            }
            float s00 = lora_hsum256(c00), s01 = lora_hsum256(c01);
            float s10 = lora_hsum256(c10), s11 = lora_hsum256(c11);
            float s20 = lora_hsum256(c20), s21 = lora_hsum256(c21);
            float s30 = lora_hsum256(c30), s31 = lora_hsum256(c31);
            for (; k < n_in; ++k) {
                const float fa0 = f16_avx2(a0[k]), fa1 = f16_avx2(a1[k]);
                s00 = ore_fmaf(fa0, x0[k], s00); s01 = ore_fmaf(fa1, x0[k], s01);
                s10 = ore_fmaf(fa0, x1[k], s10); s11 = ore_fmaf(fa1, x1[k], s11);
                s20 = ore_fmaf(fa0, x2[k], s20); s21 = ore_fmaf(fa1, x2[k], s21);
                s30 = ore_fmaf(fa0, x3[k], s30); s31 = ore_fmaf(fa1, x3[k], s31);
            }
            z0[j + 0] = s00 * scale; z0[j + 1] = s01 * scale;
            z1[j + 0] = s10 * scale; z1[j + 1] = s11 * scale;
            z2[j + 0] = s20 * scale; z2[j + 1] = s21 * scale;
            z3[j + 0] = s30 * scale; z3[j + 1] = s31 * scale;
        }
        for (; j < rank; ++j) {
            const uint16_t * a0 = a + (size_t) j * (size_t) n_in;
            __m256 c0 = _mm256_setzero_ps(), c1 = _mm256_setzero_ps();
            __m256 c2 = _mm256_setzero_ps(), c3 = _mm256_setzero_ps();
            int k = 0;
            for (; k + 8 <= n_in; k += 8) {
                const __m256 va = _mm256_cvtph_ps(_mm_loadu_si128((const __m128i *) (a0 + k)));
                c0 = _mm256_fmadd_ps(va, _mm256_loadu_ps(x0 + k), c0);
                c1 = _mm256_fmadd_ps(va, _mm256_loadu_ps(x1 + k), c1);
                c2 = _mm256_fmadd_ps(va, _mm256_loadu_ps(x2 + k), c2);
                c3 = _mm256_fmadd_ps(va, _mm256_loadu_ps(x3 + k), c3);
            }
            float s0 = lora_hsum256(c0), s1 = lora_hsum256(c1), s2 = lora_hsum256(c2), s3 = lora_hsum256(c3);
            for (; k < n_in; ++k) {
                const float fa = f16_avx2(a0[k]);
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
            __m256 c0 = _mm256_setzero_ps(), c1 = _mm256_setzero_ps();
            __m256 c2 = _mm256_setzero_ps(), c3 = _mm256_setzero_ps();
            int k = 0;
            for (; k + 8 <= n_in; k += 8) {
                const __m256 vx = _mm256_loadu_ps(xt + k);
                c0 = _mm256_fmadd_ps(_mm256_cvtph_ps(_mm_loadu_si128((const __m128i *) (a0 + k))), vx, c0);
                c1 = _mm256_fmadd_ps(_mm256_cvtph_ps(_mm_loadu_si128((const __m128i *) (a1 + k))), vx, c1);
                c2 = _mm256_fmadd_ps(_mm256_cvtph_ps(_mm_loadu_si128((const __m128i *) (a2 + k))), vx, c2);
                c3 = _mm256_fmadd_ps(_mm256_cvtph_ps(_mm_loadu_si128((const __m128i *) (a3 + k))), vx, c3);
            }
            float s0 = lora_hsum256(c0), s1 = lora_hsum256(c1), s2 = lora_hsum256(c2), s3 = lora_hsum256(c3);
            for (; k < n_in; ++k) {
                const float xk = xt[k];
                s0 = ore_fmaf(f16_avx2(a0[k]), xk, s0);
                s1 = ore_fmaf(f16_avx2(a1[k]), xk, s1);
                s2 = ore_fmaf(f16_avx2(a2[k]), xk, s2);
                s3 = ore_fmaf(f16_avx2(a3[k]), xk, s3);
            }
            zt[j + 0] = s0 * scale; zt[j + 1] = s1 * scale; zt[j + 2] = s2 * scale; zt[j + 3] = s3 * scale;
        }
        for (; j < rank; ++j) {
            const uint16_t * a0 = a + (size_t) j * (size_t) n_in;
            __m256           c0 = _mm256_setzero_ps();
            int              k  = 0;
            for (; k + 8 <= n_in; k += 8) {
                c0 = _mm256_fmadd_ps(_mm256_cvtph_ps(_mm_loadu_si128((const __m128i *) (a0 + k))),
                                     _mm256_loadu_ps(xt + k), c0);
            }
            float s0 = lora_hsum256(c0);
            for (; k < n_in; ++k) s0 = ore_fmaf(f16_avx2(a0[k]), xt[k], s0);
            zt[j] = s0 * scale;
        }
    }
}

ORE_AVX2
static void lora_up_add_avx2(const uint16_t * b, int r0, int r1, int rank, const float * z, int rows,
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
                for (; j + 8 <= jn; j += 8) {
                    _mm256_storeu_ps(tmp + j, _mm256_cvtph_ps(_mm_loadu_si128((const __m128i *) (brh + j))));
                }
                for (; j < jn; ++j) tmp[j] = f16_avx2(brh[j]);
                for (j = 0; j < jn; ++j) bt[j][i] = tmp[j];
            }
            int t = 0;
            for (; t + 4 <= rows; t += 4) {
                float *       y0  = y + (size_t) (t + 0) * ystride + (size_t) r;
                float *       y1  = y + (size_t) (t + 1) * ystride + (size_t) r;
                float *       y2  = y + (size_t) (t + 2) * ystride + (size_t) r;
                float *       y3  = y + (size_t) (t + 3) * ystride + (size_t) r;
                const float * z0  = z + (size_t) (t + 0) * (size_t) rank + (size_t) j0;
                const float * z1  = z + (size_t) (t + 1) * (size_t) rank + (size_t) j0;
                const float * z2  = z + (size_t) (t + 2) * (size_t) rank + (size_t) j0;
                const float * z3  = z + (size_t) (t + 3) * (size_t) rank + (size_t) j0;
                __m256        vy0 = _mm256_loadu_ps(y0);
                __m256        vy1 = _mm256_loadu_ps(y1);
                __m256        vy2 = _mm256_loadu_ps(y2);
                __m256        vy3 = _mm256_loadu_ps(y3);
                for (int j = 0; j < jn; ++j) {
                    const __m256 bv = _mm256_loadu_ps(bt[j]);
                    vy0             = _mm256_fmadd_ps(_mm256_broadcast_ss(z0 + j), bv, vy0);
                    vy1             = _mm256_fmadd_ps(_mm256_broadcast_ss(z1 + j), bv, vy1);
                    vy2             = _mm256_fmadd_ps(_mm256_broadcast_ss(z2 + j), bv, vy2);
                    vy3             = _mm256_fmadd_ps(_mm256_broadcast_ss(z3 + j), bv, vy3);
                }
                _mm256_storeu_ps(y0, vy0);
                _mm256_storeu_ps(y1, vy1);
                _mm256_storeu_ps(y2, vy2);
                _mm256_storeu_ps(y3, vy3);
            }
            for (; t < rows; ++t) {
                float *       yt  = y + (size_t) t * ystride + (size_t) r;
                const float * zt  = z + (size_t) t * (size_t) rank + (size_t) j0;
                __m256        vyt = _mm256_loadu_ps(yt);
                for (int j = 0; j < jn; ++j) {
                    vyt = _mm256_fmadd_ps(_mm256_broadcast_ss(zt + j), _mm256_loadu_ps(bt[j]), vyt);
                }
                _mm256_storeu_ps(yt, vyt);
            }
        }
        for (; r < r1; ++r) {
            const uint16_t * brh = b + (size_t) r * (size_t) rank + (size_t) j0;
            float            br[64];
            int              j = 0;
            for (; j + 8 <= jn; j += 8) {
                _mm256_storeu_ps(br + j, _mm256_cvtph_ps(_mm_loadu_si128((const __m128i *) (brh + j))));
            }
            for (; j < jn; ++j) br[j] = f16_avx2(brh[j]);
            for (int t = 0; t < rows; ++t) {
                const float * zt  = z + (size_t) t * (size_t) rank + (size_t) j0;
                float         acc = y[(size_t) t * ystride + (size_t) r];
                for (j = 0; j < jn; ++j) acc = ore_fmaf(br[j], zt[j], acc);
                y[(size_t) t * ystride + (size_t) r] = acc;
            }
        }
    }
}

#if ORE_DESKTOP_X86
// ---- Q6_K direct product (Q8_0 activations, bit-exact to generic) ----------

// Unpacks 32 Q6_K weights of group `g` (0..7) as UNSIGNED 0..63 (signed + 32).
ORE_AVX2 ORE_INLINE __m256i q6k_unpack_g_u6(const uint8_t * blk, int g, __m256i m0f, __m256i m03) {
    const int       half_idx = g >> 2, k_idx = g & 3;
    const uint8_t * ql  = blk + half_idx * 64 + (k_idx & 1) * 32;
    const uint8_t * qh  = blk + 128 + half_idx * 32;
    const int       lsh = (k_idx >> 1) * 4, hsh = k_idx * 2;
    __m256i         qlv = _mm256_loadu_si256((const __m256i *) ql);
    __m256i         qhv = _mm256_loadu_si256((const __m256i *) qh);
    if (lsh) qlv = _mm256_srli_epi16(qlv, 4);
    if (hsh) qhv = _mm256_srli_epi16(qhv, hsh);
    return _mm256_or_si256(_mm256_and_si256(qlv, m0f), _mm256_slli_epi16(_mm256_and_si256(qhv, m03), 4));
}

ORE_AVX2
static void gemv_q6k_avx2(const uint8_t * w, int r0, int r1, int n_in, const int8_t * xq, const float * xd, float * y) {
    const int nb = n_in / ORE_Q6K_BLOCK;
    if (nb > ORE_Q4K_MAX_BLOCKS) {
        ore_gemv_q6k_generic(w, r0, r1, n_in, xq, xd, y);
        return;
    }
    const size_t  rstride = (size_t) nb * ORE_Q6K_BYTES;
    const __m256i m0f     = _mm256_set1_epi8(0x0f);
    const __m256i m03     = _mm256_set1_epi8(0x03);
    const __m256i ones8   = _mm256_set1_epi8(1);
    const __m256i ones16  = _mm256_set1_epi16(1);

    // Precompute 32 * sum of each 16-element half of xq so unsigned q (0..63) needs no abs/sign.
    int32_t sx32[ORE_Q4K_MAX_BLOCKS * 16];
    for (int i = 0; i < nb * 8; ++i) {
        const __m256i xv  = _mm256_loadu_si256((const __m256i *) (xq + (size_t) i * 32));
        const __m256i p32 = _mm256_madd_epi16(_mm256_maddubs_epi16(ones8, xv), ones16);
        __m128i       lo  = _mm256_castsi256_si128(p32);
        __m128i       hi  = _mm256_extracti128_si256(p32, 1);
        lo                = _mm_add_epi32(lo, _mm_srli_si128(lo, 8));
        lo                = _mm_add_epi32(lo, _mm_srli_si128(lo, 4));
        hi                = _mm_add_epi32(hi, _mm_srli_si128(hi, 8));
        hi                = _mm_add_epi32(hi, _mm_srli_si128(hi, 4));
        sx32[2 * i]       = _mm_cvtsi128_si32(lo) * 32;
        sx32[2 * i + 1]   = _mm_cvtsi128_si32(hi) * 32;
    }

    for (int r = r0; r < r1; r += 4) {
        const int       nr  = ORE_MIN(4, r1 - r);
        const uint8_t * w0  = w + (size_t) r * rstride;
        const uint8_t * w1  = w + (size_t) (r + ORE_MIN(1, nr - 1)) * rstride;
        const uint8_t * w2  = w + (size_t) (r + ORE_MIN(2, nr - 1)) * rstride;
        const uint8_t * w3  = w + (size_t) (r + ORE_MIN(3, nr - 1)) * rstride;
        __m128          acc = _mm_setzero_ps();
        for (int kb = 0; kb < nb; ++kb) {
            const size_t    bo = (size_t) kb * ORE_Q6K_BYTES;
            const uint8_t * b0 = w0 + bo, *b1 = w1 + bo, *b2 = w2 + bo, *b3 = w3 + bo;
            const __m128i   hf = _mm_setr_epi16((short) ore_rd16(b0 + 208), (short) ore_rd16(b1 + 208),
                                                (short) ore_rd16(b2 + 208), (short) ore_rd16(b3 + 208), 0, 0, 0, 0);
            const __m128    vd = _mm_cvtph_ps(hf);
            const int8_t *  s0 = (const int8_t *) (b0 + 192);
            const int8_t *  s1 = (const int8_t *) (b1 + 192);
            const int8_t *  s2 = (const int8_t *) (b2 + 192);
            const int8_t *  s3 = (const int8_t *) (b3 + 192);
            const float *   xdp = xd + (size_t) kb * 8;
            for (int g = 0; g < 8; ++g) {
                const __m256i xv = _mm256_loadu_si256((const __m256i *) (xq + ((size_t) kb * 8 + g) * 32));
                const __m256i q0 = q6k_unpack_g_u6(b0, g, m0f, m03);
                const __m256i q1 = q6k_unpack_g_u6(b1, g, m0f, m03);
                const __m256i q2 = q6k_unpack_g_u6(b2, g, m0f, m03);
                const __m256i q3 = q6k_unpack_g_u6(b3, g, m0f, m03);
                const __m256i p0 = _mm256_madd_epi16(_mm256_maddubs_epi16(q0, xv), ones16);
                const __m256i p1 = _mm256_madd_epi16(_mm256_maddubs_epi16(q1, xv), ones16);
                const __m256i p2 = _mm256_madd_epi16(_mm256_maddubs_epi16(q2, xv), ones16);
                const __m256i p3 = _mm256_madd_epi16(_mm256_maddubs_epi16(q3, xv), ones16);
                // Reduce each 128-bit lane independently: low lane = 16-elem half 0, high lane = half 1.
                const __m256i h01   = _mm256_hadd_epi32(p0, p1);
                const __m256i h23   = _mm256_hadd_epi32(p2, p3);
                const __m256i h0123 = _mm256_hadd_epi32(h01, h23);
                const __m128i lo4   = _mm_sub_epi32(_mm256_castsi256_si128(h0123),
                                                    _mm_set1_epi32(sx32[kb * 16 + 2 * g]));
                const __m128i hi4   = _mm_sub_epi32(_mm256_extracti128_si256(h0123, 1),
                                                    _mm_set1_epi32(sx32[kb * 16 + 2 * g + 1]));
                const __m128i sc_lo = _mm_setr_epi32(s0[2 * g], s1[2 * g], s2[2 * g], s3[2 * g]);
                const __m128i sc_hi = _mm_setr_epi32(s0[2 * g + 1], s1[2 * g + 1], s2[2 * g + 1], s3[2 * g + 1]);
                const __m128i dot4  = _mm_add_epi32(_mm_mullo_epi32(sc_lo, lo4), _mm_mullo_epi32(sc_hi, hi4));
                const __m128  scale = _mm_mul_ps(vd, _mm_set1_ps(xdp[g]));
                acc                 = _mm_add_ps(acc, _mm_mul_ps(scale, _mm_cvtepi32_ps(dot4)));
            }
        }
        float out[4];
        _mm_storeu_ps(out, acc);
        y[r] = out[0];
        if (nr > 1) y[r + 1] = out[1];
        if (nr > 2) y[r + 2] = out[2];
        if (nr > 3) y[r + 3] = out[3];
    }
}

ORE_AVX2
static void gemm_q6k_avx2(const uint8_t * w, int n_in, int r0, int r1, const ore_qact * x, float * y, size_t ystride) {
    const int nb = n_in / ORE_Q6K_BLOCK;
    if (nb > ORE_Q4K_MAX_BLOCKS) {
        ore_gemm_q6k_generic(w, n_in, r0, r1, x, y, ystride);
        return;
    }
    const size_t  rstride = (size_t) nb * ORE_Q6K_BYTES;
    const size_t  q_tb    = (size_t) (n_in / 4) * ORE_FB * 4;
    const size_t  d_tb    = (size_t) x->nb * ORE_FB;
    const __m256i m0f     = _mm256_set1_epi8(0x0f);
    const __m256i m03     = _mm256_set1_epi8(0x03);
    const __m256i ones8   = _mm256_set1_epi8(1);
    const __m256i ones16  = _mm256_set1_epi16(1);

    for (int tb = 0; tb < x->ntb; ++tb) {
        const int      fmax = ORE_MIN(ORE_FB, x->rows - tb * ORE_FB);
        const int8_t * qtb  = x->q + (size_t) tb * q_tb;
        const float *  dtb  = x->d + (size_t) tb * d_tb;

        // Precompute 32 * sum_16(x) per (16-col group, frame) for this tb once across all [r0, r1).
        int32_t sx32[ORE_Q4K_MAX_BLOCKS * 16][16];
        for (int b16 = 0; b16 < nb * 16; ++b16) {
            const int8_t * Ag = qtb + (size_t) b16 * 4 * 64;
            __m256i        s0 = _mm256_maddubs_epi16(ones8, _mm256_loadu_si256((const __m256i *) Ag));
            s0 = _mm256_add_epi16(s0, _mm256_maddubs_epi16(ones8, _mm256_loadu_si256((const __m256i *) (Ag + 64))));
            s0 = _mm256_add_epi16(s0, _mm256_maddubs_epi16(ones8, _mm256_loadu_si256((const __m256i *) (Ag + 128))));
            s0 = _mm256_add_epi16(s0, _mm256_maddubs_epi16(ones8, _mm256_loadu_si256((const __m256i *) (Ag + 192))));
            _mm256_storeu_si256((__m256i *) sx32[b16], _mm256_slli_epi32(_mm256_madd_epi16(s0, ones16), 5));
            if (fmax > 8) {
                __m256i s1 = _mm256_maddubs_epi16(ones8, _mm256_loadu_si256((const __m256i *) (Ag + 32)));
                s1 = _mm256_add_epi16(s1, _mm256_maddubs_epi16(ones8, _mm256_loadu_si256((const __m256i *) (Ag + 96))));
                s1 = _mm256_add_epi16(s1, _mm256_maddubs_epi16(ones8, _mm256_loadu_si256((const __m256i *) (Ag + 160))));
                s1 = _mm256_add_epi16(s1, _mm256_maddubs_epi16(ones8, _mm256_loadu_si256((const __m256i *) (Ag + 224))));
                _mm256_storeu_si256((__m256i *) (sx32[b16] + 8), _mm256_slli_epi32(_mm256_madd_epi16(s1, ones16), 5));
            }
        }

        for (int r = r0; r < r1; r += 2) {
            const int       pair = r + 1 < r1;
            const uint8_t * w0   = w + (size_t) r * rstride;
            const uint8_t * w1   = pair ? w0 + rstride : w0;
            __m256          c00 = _mm256_setzero_ps(), c01 = c00, c10 = c00, c11 = c00;
            for (int kb = 0; kb < nb; ++kb) {
                const uint8_t * b0  = w0 + (size_t) kb * ORE_Q6K_BYTES;
                const uint8_t * b1  = w1 + (size_t) kb * ORE_Q6K_BYTES;
                const __m256    vd0 = _mm256_set1_ps(f16_avx2(ore_rd16(b0 + 208)));
                const __m256    vd1 = _mm256_set1_ps(f16_avx2(ore_rd16(b1 + 208)));
                const int8_t *  s0  = (const int8_t *) (b0 + 192);
                const int8_t *  s1  = (const int8_t *) (b1 + 192);
                for (int g = 0; g < 8; ++g) {
                    uint32_t qw0[8], qw1[8];
                    _mm256_storeu_si256((__m256i *) qw0, q6k_unpack_g_u6(b0, g, m0f, m03));
                    _mm256_storeu_si256((__m256i *) qw1, q6k_unpack_g_u6(b1, g, m0f, m03));
                    const size_t   b80 = (size_t) kb * 8 + (size_t) g;
                    const int8_t * qg  = qtb + b80 * 8 * 64;
                    const float *  df  = dtb + b80 * ORE_FB;
                    const __m256i  v0a = _mm256_set1_epi32(s0[2 * g]), v0b = _mm256_set1_epi32(s0[2 * g + 1]);
                    const __m256i  v1a = _mm256_set1_epi32(s1[2 * g]), v1b = _mm256_set1_epi32(s1[2 * g + 1]);
                    const __m256i  sx0a = _mm256_loadu_si256((const __m256i *) sx32[kb * 16 + 2 * g]);
                    const __m256i  sx0b = _mm256_loadu_si256((const __m256i *) sx32[kb * 16 + 2 * g + 1]);
                    // Low 8 frames
                    __m256i a0a = _mm256_setzero_si256(), a1a = a0a, a0b = a0a, a1b = a0a;
                    for (int c4 = 0; c4 < 4; ++c4) {
                        const __m256i x0 = _mm256_loadu_si256((const __m256i *) (qg + c4 * 64));
                        a0a = _mm256_add_epi32(a0a, _mm256_madd_epi16(_mm256_maddubs_epi16(_mm256_set1_epi32((int) qw0[c4]), x0), ones16));
                        a1a = _mm256_add_epi32(a1a, _mm256_madd_epi16(_mm256_maddubs_epi16(_mm256_set1_epi32((int) qw1[c4]), x0), ones16));
                    }
                    for (int c4 = 4; c4 < 8; ++c4) {
                        const __m256i x0 = _mm256_loadu_si256((const __m256i *) (qg + c4 * 64));
                        a0b = _mm256_add_epi32(a0b, _mm256_madd_epi16(_mm256_maddubs_epi16(_mm256_set1_epi32((int) qw0[c4]), x0), ones16));
                        a1b = _mm256_add_epi32(a1b, _mm256_madd_epi16(_mm256_maddubs_epi16(_mm256_set1_epi32((int) qw1[c4]), x0), ones16));
                    }
                    const __m256i d00 = _mm256_add_epi32(_mm256_mullo_epi32(v0a, _mm256_sub_epi32(a0a, sx0a)),
                                                         _mm256_mullo_epi32(v0b, _mm256_sub_epi32(a0b, sx0b)));
                    const __m256i d10 = _mm256_add_epi32(_mm256_mullo_epi32(v1a, _mm256_sub_epi32(a1a, sx0a)),
                                                         _mm256_mullo_epi32(v1b, _mm256_sub_epi32(a1b, sx0b)));
                    const __m256  df0 = _mm256_loadu_ps(df);
                    c00 = _mm256_add_ps(c00, _mm256_mul_ps(_mm256_mul_ps(vd0, df0), _mm256_cvtepi32_ps(d00)));
                    c10 = _mm256_add_ps(c10, _mm256_mul_ps(_mm256_mul_ps(vd1, df0), _mm256_cvtepi32_ps(d10)));
                    if (fmax > 8) {
                        const __m256i sx1a = _mm256_loadu_si256((const __m256i *) (sx32[kb * 16 + 2 * g] + 8));
                        const __m256i sx1b = _mm256_loadu_si256((const __m256i *) (sx32[kb * 16 + 2 * g + 1] + 8));
                        __m256i       b0a = _mm256_setzero_si256(), b1a = b0a, b0b = b0a, b1b = b0a;
                        for (int c4 = 0; c4 < 4; ++c4) {
                            const __m256i x1 = _mm256_loadu_si256((const __m256i *) (qg + c4 * 64 + 32));
                            b0a = _mm256_add_epi32(b0a, _mm256_madd_epi16(_mm256_maddubs_epi16(_mm256_set1_epi32((int) qw0[c4]), x1), ones16));
                            b1a = _mm256_add_epi32(b1a, _mm256_madd_epi16(_mm256_maddubs_epi16(_mm256_set1_epi32((int) qw1[c4]), x1), ones16));
                        }
                        for (int c4 = 4; c4 < 8; ++c4) {
                            const __m256i x1 = _mm256_loadu_si256((const __m256i *) (qg + c4 * 64 + 32));
                            b0b = _mm256_add_epi32(b0b, _mm256_madd_epi16(_mm256_maddubs_epi16(_mm256_set1_epi32((int) qw0[c4]), x1), ones16));
                            b1b = _mm256_add_epi32(b1b, _mm256_madd_epi16(_mm256_maddubs_epi16(_mm256_set1_epi32((int) qw1[c4]), x1), ones16));
                        }
                        const __m256i d01 = _mm256_add_epi32(_mm256_mullo_epi32(v0a, _mm256_sub_epi32(b0a, sx1a)),
                                                             _mm256_mullo_epi32(v0b, _mm256_sub_epi32(b0b, sx1b)));
                        const __m256i d11 = _mm256_add_epi32(_mm256_mullo_epi32(v1a, _mm256_sub_epi32(b1a, sx1a)),
                                                             _mm256_mullo_epi32(v1b, _mm256_sub_epi32(b1b, sx1b)));
                        const __m256  df1 = _mm256_loadu_ps(df + 8);
                        c01 = _mm256_add_ps(c01, _mm256_mul_ps(_mm256_mul_ps(vd0, df1), _mm256_cvtepi32_ps(d01)));
                        c11 = _mm256_add_ps(c11, _mm256_mul_ps(_mm256_mul_ps(vd1, df1), _mm256_cvtepi32_ps(d11)));
                    }
                }
            }
            float o0[16], o1[16];
            _mm256_storeu_ps(o0, c00);
            _mm256_storeu_ps(o1, c10);
            if (fmax > 8) {
                _mm256_storeu_ps(o0 + 8, c01);
                _mm256_storeu_ps(o1 + 8, c11);
            }
            float * yr = y + (size_t) tb * ORE_FB * ystride + r;
            for (int f = 0; f < fmax; ++f) {
                yr[(size_t) f * ystride] = o0[f];
                if (pair) yr[(size_t) f * ystride + 1] = o1[f];
            }
        }
    }
}

// ---- Row-major SGEMM (6x16 L1-tiled AVX2+FMA) ------------------------------

ORE_NOINLINE ORE_AVX2
static void sgemm_6x16_avx2(int nr, int kc, const float * a, int la, const float * bp, float * c, int lc, int fresh) {
    const float * a0 = a;
    const float * a1 = a + (size_t) ORE_MIN(1, nr - 1) * la;
    const float * a2 = a + (size_t) ORE_MIN(2, nr - 1) * la;
    const float * a3 = a + (size_t) ORE_MIN(3, nr - 1) * la;
    const float * a4 = a + (size_t) ORE_MIN(4, nr - 1) * la;
    const float * a5 = a + (size_t) ORE_MIN(5, nr - 1) * la;
    __m256        c00, c01, c10, c11, c20, c21, c30, c31, c40, c41, c50, c51;
    if (fresh) {
        c00 = _mm256_setzero_ps(); c01 = c00; c10 = c00; c11 = c00; c20 = c00; c21 = c00;
        c30 = c00; c31 = c00; c40 = c00; c41 = c00; c50 = c00; c51 = c00;
    } else {
        c00 = _mm256_loadu_ps(c); c01 = _mm256_loadu_ps(c + 8);
        c10 = nr > 1 ? _mm256_loadu_ps(c + 1 * lc) : _mm256_setzero_ps();
        c11 = nr > 1 ? _mm256_loadu_ps(c + 1 * lc + 8) : _mm256_setzero_ps();
        c20 = nr > 2 ? _mm256_loadu_ps(c + 2 * lc) : _mm256_setzero_ps();
        c21 = nr > 2 ? _mm256_loadu_ps(c + 2 * lc + 8) : _mm256_setzero_ps();
        c30 = nr > 3 ? _mm256_loadu_ps(c + 3 * lc) : _mm256_setzero_ps();
        c31 = nr > 3 ? _mm256_loadu_ps(c + 3 * lc + 8) : _mm256_setzero_ps();
        c40 = nr > 4 ? _mm256_loadu_ps(c + 4 * lc) : _mm256_setzero_ps();
        c41 = nr > 4 ? _mm256_loadu_ps(c + 4 * lc + 8) : _mm256_setzero_ps();
        c50 = nr > 5 ? _mm256_loadu_ps(c + 5 * lc) : _mm256_setzero_ps();
        c51 = nr > 5 ? _mm256_loadu_ps(c + 5 * lc + 8) : _mm256_setzero_ps();
    }
    for (int k = 0; k < kc; ++k) {
        const __m256 b0 = _mm256_loadu_ps(bp + (size_t) k * 16);
        const __m256 b1 = _mm256_loadu_ps(bp + (size_t) k * 16 + 8);
        __m256       v;
        v = _mm256_broadcast_ss(a0 + k); c00 = _mm256_fmadd_ps(v, b0, c00); c01 = _mm256_fmadd_ps(v, b1, c01);
        v = _mm256_broadcast_ss(a1 + k); c10 = _mm256_fmadd_ps(v, b0, c10); c11 = _mm256_fmadd_ps(v, b1, c11);
        v = _mm256_broadcast_ss(a2 + k); c20 = _mm256_fmadd_ps(v, b0, c20); c21 = _mm256_fmadd_ps(v, b1, c21);
        v = _mm256_broadcast_ss(a3 + k); c30 = _mm256_fmadd_ps(v, b0, c30); c31 = _mm256_fmadd_ps(v, b1, c31);
        v = _mm256_broadcast_ss(a4 + k); c40 = _mm256_fmadd_ps(v, b0, c40); c41 = _mm256_fmadd_ps(v, b1, c41);
        v = _mm256_broadcast_ss(a5 + k); c50 = _mm256_fmadd_ps(v, b0, c50); c51 = _mm256_fmadd_ps(v, b1, c51);
    }
    _mm256_storeu_ps(c, c00); _mm256_storeu_ps(c + 8, c01);
    if (nr > 1) { _mm256_storeu_ps(c + 1 * lc, c10); _mm256_storeu_ps(c + 1 * lc + 8, c11); }
    if (nr > 2) { _mm256_storeu_ps(c + 2 * lc, c20); _mm256_storeu_ps(c + 2 * lc + 8, c21); }
    if (nr > 3) { _mm256_storeu_ps(c + 3 * lc, c30); _mm256_storeu_ps(c + 3 * lc + 8, c31); }
    if (nr > 4) { _mm256_storeu_ps(c + 4 * lc, c40); _mm256_storeu_ps(c + 4 * lc + 8, c41); }
    if (nr > 5) { _mm256_storeu_ps(c + 5 * lc, c50); _mm256_storeu_ps(c + 5 * lc + 8, c51); }
}

ORE_AVX2
static void sgemm_nn_avx2(int m, int n, int k, const float * a, int la, const float * b, float * c, int lc, int fresh) {
    if (m <= 0 || n <= 0) return;
    if (k <= 0) {
        if (fresh) {
            for (int i = 0; i < m; ++i) memset(c + (size_t) i * (size_t) lc, 0, (size_t) n * sizeof(float));
        }
        return;
    }
    if (m < 4 || n < 16) {
        for (int i = 0; i < m; ++i) {
            float * y = c + (size_t) i * (size_t) lc;
            if (fresh) memset(y, 0, (size_t) n * sizeof(float));
            const float * ai = a + (size_t) i * (size_t) la;
            for (int l = 0; l < k; ++l) {
                const __m256  va = _mm256_set1_ps(ai[l]);
                const float * bl = b + (size_t) l * (size_t) n;
                int           j  = 0;
                for (; j + 16 <= n; j += 16) {
                    _mm256_storeu_ps(y + j, _mm256_fmadd_ps(va, _mm256_loadu_ps(bl + j), _mm256_loadu_ps(y + j)));
                    _mm256_storeu_ps(y + j + 8,
                                     _mm256_fmadd_ps(va, _mm256_loadu_ps(bl + j + 8), _mm256_loadu_ps(y + j + 8)));
                }
                for (; j + 8 <= n; j += 8) {
                    _mm256_storeu_ps(y + j, _mm256_fmadd_ps(va, _mm256_loadu_ps(bl + j), _mm256_loadu_ps(y + j)));
                }
                for (; j < n; ++j) y[j] = fmaf(ai[l], bl[j], y[j]);
            }
        }
        return;
    }
    enum { KC = 128 };
    float bp[KC * 16];
    const int n16 = n & ~15;
    for (int k0 = 0; k0 < k; k0 += KC) {
        const int kc = ORE_MIN(KC, k - k0);
        const int fr = fresh && (k0 == 0);
        for (int j0 = 0; j0 < n16; j0 += 16) {
            for (int l = 0; l < kc; ++l) {
                const float * src = b + (size_t) (k0 + l) * (size_t) n + j0;
                _mm256_storeu_ps(bp + (size_t) l * 16, _mm256_loadu_ps(src));
                _mm256_storeu_ps(bp + (size_t) l * 16 + 8, _mm256_loadu_ps(src + 8));
            }
            for (int i0 = 0; i0 < m; i0 += 6) {
                const int nr = ORE_MIN(6, m - i0);
                sgemm_6x16_avx2(nr, kc, a + (size_t) i0 * (size_t) la + k0, la, bp,
                                c + (size_t) i0 * (size_t) lc + j0, lc, fr);
            }
        }
        if (n16 < n) {
            for (int i = 0; i < m; ++i) {
                float * y = c + (size_t) i * (size_t) lc + n16;
                if (fr) memset(y, 0, (size_t) (n - n16) * sizeof(float));
                const float * ai = a + (size_t) i * (size_t) la + k0;
                for (int l = 0; l < kc; ++l) {
                    const float * bl = b + (size_t) (k0 + l) * (size_t) n + n16;
                    for (int j = 0; j < n - n16; ++j) y[j] = fmaf(ai[l], bl[j], y[j]);
                }
            }
        }
    }
}

// ---- Packed INT8 weight pre-pack & GEMM (u7 x s8 on AVX2, u8 x s8 on VNNI) -

ORE_AVX2
static void q8_pack_b_avx2(const float * b, int k, int n, int8_t * bq, float * bscale, int32_t * bsum) {
    ore_q8_pack_b_generic(b, k, n, bq, bscale, bsum);
}

ORE_NOINLINE ORE_AVX2
static void q8_quantize_rows_u7_avx2(const float * ORE_RESTRICT a, int la, int m, int k, uint8_t * ORE_RESTRICT aq_buf,
                                     float * ORE_RESTRICT ascale_buf) {
    const __m256  absmask = _mm256_castsi256_ps(_mm256_set1_epi32(0x7fffffff));
    const __m256i v63     = _mm256_set1_epi8(63);
    const __m256i vm63    = _mm256_set1_epi8(-63);
    const __m256i v64     = _mm256_set1_epi8(64);
    for (int i = 0; i < m; ++i) {
        const float * row = a + (size_t) i * (size_t) la;
        __m256        am  = _mm256_setzero_ps();
        for (int l = 0; l < k; l += 32) {
            am = _mm256_max_ps(am, _mm256_and_ps(_mm256_loadu_ps(row + l), absmask));
            am = _mm256_max_ps(am, _mm256_and_ps(_mm256_loadu_ps(row + l + 8), absmask));
            am = _mm256_max_ps(am, _mm256_and_ps(_mm256_loadu_ps(row + l + 16), absmask));
            am = _mm256_max_ps(am, _mm256_and_ps(_mm256_loadu_ps(row + l + 24), absmask));
        }
        const float amax = hmax256(am);
        const float sc   = amax / 63.0f;
        const float isc  = sc > 0.0f ? 1.0f / sc : 0.0f;
        ascale_buf[i]    = sc;
        const __m256 vs  = _mm256_set1_ps(isc);
        uint8_t *    dst = aq_buf + (size_t) i * (size_t) k;
        for (int l = 0; l < k; l += 32) {
            __m256i q = round32(row + l, vs);
            q         = _mm256_max_epi8(vm63, _mm256_min_epi8(v63, q));
            _mm256_storeu_si256((__m256i *) (dst + l), _mm256_add_epi8(q, v64));
        }
    }
}

ORE_NOINLINE ORE_AVX2
static void q8_4x16_avx2(int nr, int k4, const uint32_t * ORE_RESTRICT a0, const uint32_t * ORE_RESTRICT a1,
                         const uint32_t * ORE_RESTRICT a2, const uint32_t * ORE_RESTRICT a3,
                         const int8_t * ORE_RESTRICT bp, const float * ORE_RESTRICT as, const float * ORE_RESTRICT bs,
                         const int32_t * ORE_RESTRICT bsum, float * ORE_RESTRICT c, int lc, int fresh) {
    const __m256i ones = _mm256_set1_epi16(1);
    __m256i       c00 = _mm256_setzero_si256(), c01 = c00, c10 = c00, c11 = c00;
    __m256i       c20 = c00, c21 = c00, c30 = c00, c31 = c00;
    // u7 ([1..127]) x s8 ([-127..127]): max |u0*s0 + u1*s1| = 2*127*127 = 32258 < 32767 (zero saturation).
    // 8 accumulators + 2 B regs + ones + 2 temps = 13 YMMs -> zero stack spills.
#if defined(__GNUC__) && !defined(__clang__)
#pragma GCC unroll 1
#endif
    for (int l = 0; l < k4; ++l) {
        const __m256i b0 = _mm256_loadu_si256((const __m256i *) (bp + (size_t) l * 64));
        const __m256i b1 = _mm256_loadu_si256((const __m256i *) (bp + (size_t) l * 64 + 32));
        __m256i       va;
        va  = _mm256_set1_epi32((int) a0[l]);
        c00 = _mm256_add_epi32(c00, _mm256_madd_epi16(_mm256_maddubs_epi16(va, b0), ones));
        c01 = _mm256_add_epi32(c01, _mm256_madd_epi16(_mm256_maddubs_epi16(va, b1), ones));
        va  = _mm256_set1_epi32((int) a1[l]);
        c10 = _mm256_add_epi32(c10, _mm256_madd_epi16(_mm256_maddubs_epi16(va, b0), ones));
        c11 = _mm256_add_epi32(c11, _mm256_madd_epi16(_mm256_maddubs_epi16(va, b1), ones));
        va  = _mm256_set1_epi32((int) a2[l]);
        c20 = _mm256_add_epi32(c20, _mm256_madd_epi16(_mm256_maddubs_epi16(va, b0), ones));
        c21 = _mm256_add_epi32(c21, _mm256_madd_epi16(_mm256_maddubs_epi16(va, b1), ones));
        va  = _mm256_set1_epi32((int) a3[l]);
        c30 = _mm256_add_epi32(c30, _mm256_madd_epi16(_mm256_maddubs_epi16(va, b0), ones));
        c31 = _mm256_add_epi32(c31, _mm256_madd_epi16(_mm256_maddubs_epi16(va, b1), ones));
    }
    const __m256i off0 = _mm256_slli_epi32(_mm256_loadu_si256((const __m256i *) bsum), 6);
    const __m256i off1 = _mm256_slli_epi32(_mm256_loadu_si256((const __m256i *) (bsum + 8)), 6);
    const __m256  bs0  = _mm256_loadu_ps(bs);
    const __m256  bs1  = _mm256_loadu_ps(bs + 8);
#define ORE_Q8_STORE(ROW, C0, C1)                                                                  \
    do {                                                                                           \
        const __m256 vas = _mm256_set1_ps(as[ROW]);                                                \
        const __m256 v0  = _mm256_mul_ps(_mm256_cvtepi32_ps(_mm256_sub_epi32((C0), off0)),         \
                                         _mm256_mul_ps(vas, bs0));                                 \
        const __m256 v1  = _mm256_mul_ps(_mm256_cvtepi32_ps(_mm256_sub_epi32((C1), off1)),         \
                                         _mm256_mul_ps(vas, bs1));                                 \
        float *      dst = c + (size_t) (ROW) * (size_t) lc;                                       \
        if (fresh) {                                                                               \
            _mm256_storeu_ps(dst, v0);                                                             \
            _mm256_storeu_ps(dst + 8, v1);                                                         \
        } else {                                                                                   \
            _mm256_storeu_ps(dst, _mm256_add_ps(_mm256_loadu_ps(dst), v0));                        \
            _mm256_storeu_ps(dst + 8, _mm256_add_ps(_mm256_loadu_ps(dst + 8), v1));                \
        }                                                                                          \
    } while (0)
    ORE_Q8_STORE(0, c00, c01);
    if (nr > 1) ORE_Q8_STORE(1, c10, c11);
    if (nr > 2) ORE_Q8_STORE(2, c20, c21);
    if (nr > 3) ORE_Q8_STORE(3, c30, c31);
#undef ORE_Q8_STORE
}

ORE_AVX2
static void q8_gemm_avx2(int m, int n, int k, const float * a, int la, const int8_t * bq, const float * bscale,
                         const int32_t * bsum, float * c, int lc, int fresh, uint8_t * aq_buf, float * ascale_buf) {
    if (m <= 0 || n <= 0 || k <= 0) return;
    q8_quantize_rows_u7_avx2(a, la, m, k, aq_buf, ascale_buf);
    const int k4 = k / 4;
    for (int mc = 0; mc < m; mc += 32) {
        const int m_end = ORE_MIN(mc + 32, m);
        for (int j0 = 0; j0 < n; j0 += 16) {
            const int8_t * bp = bq + (size_t) (j0 / 16) * (size_t) k4 * 64u;
            for (int i0 = mc; i0 < m_end; i0 += 4) {
                const int        nr = ORE_MIN(4, m_end - i0);
                const uint32_t * a0 = (const uint32_t *) (aq_buf + (size_t) i0 * (size_t) k);
                const uint32_t * a1 = (const uint32_t *) (aq_buf + (size_t) (i0 + ORE_MIN(1, nr - 1)) * (size_t) k);
                const uint32_t * a2 = (const uint32_t *) (aq_buf + (size_t) (i0 + ORE_MIN(2, nr - 1)) * (size_t) k);
                const uint32_t * a3 = (const uint32_t *) (aq_buf + (size_t) (i0 + ORE_MIN(3, nr - 1)) * (size_t) k);
                q8_4x16_avx2(nr, k4, a0, a1, a2, a3, bp, ascale_buf + i0, bscale + j0, bsum + j0,
                             c + (size_t) i0 * (size_t) lc + j0, lc, fresh);
            }
        }
    }
}

// ---- Vectorized element-wise helpers ---------------------------------------

ORE_AVX2 ORE_INLINE __m256 vtanh_clamped(__m256 x) {
    const __m256 lo  = _mm256_set1_ps(-9.0f);
    const __m256 hi  = _mm256_set1_ps(9.0f);
    const __m256 one = _mm256_set1_ps(1.0f);
    x                = _mm256_max_ps(lo, _mm256_min_ps(hi, x));
    const __m256 e   = vexp(_mm256_add_ps(x, x));
    return _mm256_div_ps(_mm256_sub_ps(e, one), _mm256_add_ps(e, one));
}

ORE_AVX2 ORE_INLINE __m256 vsigmoid_v(__m256 x) {
    const __m256 one = _mm256_set1_ps(1.0f);
    return _mm256_div_ps(one, _mm256_add_ps(one, vexp(_mm256_sub_ps(_mm256_setzero_ps(), x))));
}

ORE_AVX2
static void lstm_gates_avx2(float * h, float * c, const float * g, const float * bias, int n) {
    int i = 0;
    for (; i + 8 <= n; i += 8) {
        const __m256 ig = vsigmoid_v(_mm256_add_ps(_mm256_loadu_ps(g + i), _mm256_loadu_ps(bias + i)));
        const __m256 fg = vsigmoid_v(_mm256_add_ps(_mm256_loadu_ps(g + n + i), _mm256_loadu_ps(bias + n + i)));
        const __m256 cg = vtanh_clamped(_mm256_add_ps(_mm256_loadu_ps(g + 2 * n + i), _mm256_loadu_ps(bias + 2 * n + i)));
        const __m256 og = vsigmoid_v(_mm256_add_ps(_mm256_loadu_ps(g + 3 * n + i), _mm256_loadu_ps(bias + 3 * n + i)));
        const __m256 cn = _mm256_fmadd_ps(fg, _mm256_loadu_ps(c + i), _mm256_mul_ps(ig, cg));
        _mm256_storeu_ps(c + i, cn);
        _mm256_storeu_ps(h + i, _mm256_mul_ps(og, vtanh_clamped(cn)));
    }
    for (; i < n; ++i) {
        const float ig = 1.0f / (1.0f + ore_expf(-(g[i] + bias[i])));
        const float fg = 1.0f / (1.0f + ore_expf(-(g[n + i] + bias[n + i])));
        float       x  = g[2 * n + i] + bias[2 * n + i];
        if (x < -9.0f) x = -9.0f;
        else if (x > 9.0f) x = 9.0f;
        const float e1 = ore_expf(2.0f * x);
        const float cg = (e1 - 1.0f) / (e1 + 1.0f);
        const float og = 1.0f / (1.0f + ore_expf(-(g[3 * n + i] + bias[3 * n + i])));
        const float cn = fg * c[i] + ig * cg;
        c[i]           = cn;
        float y        = cn;
        if (y < -9.0f) y = -9.0f;
        else if (y > 9.0f) y = 9.0f;
        const float e2 = ore_expf(2.0f * y);
        h[i]           = og * ((e2 - 1.0f) / (e2 + 1.0f));
    }
}

ORE_AVX2
static void tanh_bias_avx2(float * x, const float * b, int rows, int width) {
    for (int r = 0; r < rows; ++r) {
        float * p = x + (size_t) r * (size_t) width;
        int     i = 0;
        for (; i + 8 <= width; i += 8) {
            _mm256_storeu_ps(p + i, vtanh_clamped(_mm256_add_ps(_mm256_loadu_ps(p + i), _mm256_loadu_ps(b + i))));
        }
        for (; i < width; ++i) {
            float v = p[i] + b[i];
            if (v < -9.0f) v = -9.0f;
            else if (v > 9.0f) v = 9.0f;
            const float e = ore_expf(2.0f * v);
            p[i]          = (e - 1.0f) / (e + 1.0f);
        }
    }
}

ORE_AVX2
static void silu_mul_avx2(float * a, const float * b, size_t n) {
    size_t i = 0;
    for (; i + 8 <= n; i += 8) {
        _mm256_storeu_ps(a + i, _mm256_mul_ps(vsilu(_mm256_loadu_ps(a + i)), _mm256_loadu_ps(b + i)));
    }
    for (; i < n; ++i) a[i] = (a[i] / (1.0f + ore_expf(0.0f - a[i]))) * b[i];
}

ORE_AVX2
static void add_scaled_avx2(float * x, const float * y, float scale, size_t n) {
    size_t i = 0;
    if (scale == 1.0f) {
        for (; i + 8 <= n; i += 8) _mm256_storeu_ps(x + i, _mm256_add_ps(_mm256_loadu_ps(x + i), _mm256_loadu_ps(y + i)));
        for (; i < n; ++i) x[i] += y[i];
        return;
    }
    const __m256 vs = _mm256_set1_ps(scale);
    for (; i + 8 <= n; i += 8) {
        // Explicit mul + add (no FMA) to match `x[i] += scale * y[i]` bit-for-bit.
        _mm256_storeu_ps(x + i, _mm256_add_ps(_mm256_loadu_ps(x + i), _mm256_mul_ps(vs, _mm256_loadu_ps(y + i))));
    }
    for (; i < n; ++i) x[i] += scale * y[i];
}

ORE_AVX2
static void rope_neox_avx2(float * q, const float * cs, int head) {
    const int     h = head / 2;
    const float * s = cs + h;
    int           i = 0;
    for (; i + 8 <= h; i += 8) {
        const __m256 a  = _mm256_loadu_ps(q + i);
        const __m256 b  = _mm256_loadu_ps(q + h + i);
        const __m256 vc = _mm256_loadu_ps(cs + i);
        const __m256 vs = _mm256_loadu_ps(s + i);
        // Explicit mul + sub/add (no FMA) to match `turn()` bit-for-bit.
        _mm256_storeu_ps(q + i, _mm256_sub_ps(_mm256_mul_ps(a, vc), _mm256_mul_ps(b, vs)));
        _mm256_storeu_ps(q + h + i, _mm256_add_ps(_mm256_mul_ps(b, vc), _mm256_mul_ps(a, vs)));
    }
    for (; i < h; ++i) {
        const float a = q[i], b = q[h + i];
        q[i]     = a * cs[i] - b * s[i];
        q[h + i] = b * cs[i] + a * s[i];
    }
}

ORE_AVX2
static int argmax_f32_avx2(const float * v, int n) {
    if (n < 16) return ore_argmax_f32_generic(v, n);
    __m256  maxv = _mm256_loadu_ps(v);
    __m256i maxi = _mm256_setr_epi32(0, 1, 2, 3, 4, 5, 6, 7);
    __m256i idx  = maxi;
    const __m256i step = _mm256_set1_epi32(8);
    int           i    = 8;
    for (; i + 8 <= n; i += 8) {
        idx              = _mm256_add_epi32(idx, step);
        const __m256 cur = _mm256_loadu_ps(v + i);
        const __m256 gt  = _mm256_cmp_ps(cur, maxv, _CMP_GT_OQ);
        maxv             = _mm256_blendv_ps(maxv, cur, gt);
        maxi             = _mm256_blendv_epi8(maxi, idx, _mm256_castps_si256(gt));
    }
    float   vals[8];
    int32_t ids[8];
    _mm256_storeu_ps(vals, maxv);
    _mm256_storeu_si256((__m256i *) ids, maxi);
    int   best  = ids[0];
    float bestv = vals[0];
    for (int j = 1; j < 8; ++j) {
        if (vals[j] > bestv || (vals[j] == bestv && ids[j] < best)) {
            bestv = vals[j];
            best  = ids[j];
        }
    }
    for (; i < n; ++i) {
        if (v[i] > bestv) {
            bestv = v[i];
            best  = i;
        }
    }
    return best;
}

ORE_AVX2
static void conv_epilogue_avx2(const float * y_tmp, const float * bias, const float * skip, float * dst, int rows,
                               int outputs, int relu) {
    const __m256 zero = _mm256_setzero_ps();
    for (int r = 0; r < rows; ++r) {
        const float * tr = y_tmp + (size_t) r * (size_t) outputs;
        float *       yr = dst + (size_t) r * (size_t) outputs;
        const float * sr = skip ? (skip + (size_t) r * (size_t) outputs) : NULL;
        int           o  = 0;
        if (sr) {
            if (relu) {
                for (; o + 8 <= outputs; o += 8) {
                    __m256 v = _mm256_add_ps(_mm256_add_ps(_mm256_loadu_ps(tr + o), _mm256_loadu_ps(bias + o)),
                                             _mm256_loadu_ps(sr + o));
                    _mm256_storeu_ps(yr + o, _mm256_max_ps(v, zero));
                }
                for (; o < outputs; ++o) {
                    const float val = tr[o] + bias[o] + sr[o];
                    yr[o]           = val > 0.0f ? val : 0.0f;
                }
            } else {
                for (; o + 8 <= outputs; o += 8) {
                    __m256 v = _mm256_add_ps(_mm256_add_ps(_mm256_loadu_ps(tr + o), _mm256_loadu_ps(bias + o)),
                                             _mm256_loadu_ps(sr + o));
                    _mm256_storeu_ps(yr + o, v);
                }
                for (; o < outputs; ++o) yr[o] = tr[o] + bias[o] + sr[o];
            }
        } else {
            if (relu) {
                for (; o + 8 <= outputs; o += 8) {
                    __m256 v = _mm256_add_ps(_mm256_loadu_ps(tr + o), _mm256_loadu_ps(bias + o));
                    _mm256_storeu_ps(yr + o, _mm256_max_ps(v, zero));
                }
                for (; o < outputs; ++o) {
                    const float val = tr[o] + bias[o];
                    yr[o]           = val > 0.0f ? val : 0.0f;
                }
            } else {
                for (; o + 8 <= outputs; o += 8) {
                    _mm256_storeu_ps(yr + o, _mm256_add_ps(_mm256_loadu_ps(tr + o), _mm256_loadu_ps(bias + o)));
                }
                for (; o < outputs; ++o) yr[o] = tr[o] + bias[o];
            }
        }
    }
}

ORE_AVX2
static void fddt_proj4_avx2(const void * w, int is_f16, const float f[4], const float * bias, float * out, int n,
                            int do_tanh) {
    const __m256 vf   = _mm256_setr_ps(f[0], f[1], f[2], f[3], f[0], f[1], f[2], f[3]);
    const __m256 sgn  = _mm256_set1_ps(-0.0f);
    const __m256 m2   = _mm256_set1_ps(-2.0f);
    const __m256 one  = _mm256_set1_ps(1.0f);
    const __m256 zero = _mm256_setzero_ps();
    int          i    = 0;
    for (; i + 8 <= n; i += 8) {
        __m256 r01, r23, r45, r67;
        if (is_f16) {
            const uint16_t * wh = (const uint16_t *) w + (size_t) i * 4u;
            r01                 = _mm256_cvtph_ps(_mm_loadu_si128((const __m128i *) (wh + 0)));
            r23                 = _mm256_cvtph_ps(_mm_loadu_si128((const __m128i *) (wh + 8)));
            r45                 = _mm256_cvtph_ps(_mm_loadu_si128((const __m128i *) (wh + 16)));
            r67                 = _mm256_cvtph_ps(_mm_loadu_si128((const __m128i *) (wh + 24)));
        } else {
            const float * wf = (const float *) w + (size_t) i * 4u;
            r01              = _mm256_loadu_ps(wf + 0);
            r23              = _mm256_loadu_ps(wf + 8);
            r45              = _mm256_loadu_ps(wf + 16);
            r67              = _mm256_loadu_ps(wf + 24);
        }
        const __m256 p0 = _mm256_hadd_ps(_mm256_mul_ps(r01, vf), _mm256_mul_ps(r23, vf));
        const __m256 p1 = _mm256_hadd_ps(_mm256_mul_ps(r45, vf), _mm256_mul_ps(r67, vf));
        const __m256 q  = _mm256_hadd_ps(p0, p1);
        const __m128 lo = _mm256_castps256_ps128(q);
        const __m128 hi = _mm256_extractf128_ps(q, 1);
        __m256       v  = _mm256_set_m128(_mm_unpackhi_ps(lo, hi), _mm_unpacklo_ps(lo, hi));
        if (bias) v = _mm256_add_ps(v, _mm256_loadu_ps(bias + i));
        if (do_tanh) {
            const __m256 ax  = _mm256_andnot_ps(sgn, v);
            const __m256 e   = vexp(_mm256_mul_ps(m2, ax));
            const __m256 t   = _mm256_div_ps(_mm256_sub_ps(one, e), _mm256_add_ps(one, e));
            const __m256 neg = _mm256_cmp_ps(v, zero, _CMP_LT_OQ);
            v                = _mm256_blendv_ps(t, _mm256_xor_ps(t, sgn), neg);
        }
        _mm256_storeu_ps(out + i, v);
    }
    if (i < n) {
        const uint8_t * wt = (const uint8_t *) w + (size_t) i * (is_f16 ? 8u : 16u);
        ore_fddt_proj4_generic(wt, is_f16, f, bias ? bias + i : NULL, out + i, n - i, do_tanh);
    }
}

const ore_kernels ore_kernels_avx2 = {
    "avx2",
    quantize_q8k_avx2,
    quantize_q80_avx2,
    gemm_q4k_avx2,
    gemm_q80_avx2,
    gemm_f32_avx2,
    layer_norm_avx2,
    silu_avx2,
    glu_avx2,
    softmax_avx2,
    log_sum_exp_avx2,
    dwconv_bn_silu_avx2,
    dwconv_bias_avx2,
    gemv_f32_avx2,
    gemv_q80_avx2,
    gemv_q80_nvec_avx2,
    q3k_to_q80_avx2,
    gemm_q3k_avx2,
    gemv_q3k_avx2,
    gemv_q4k_avx2,
    sigmoid_avx2,
    rms_norm_avx2,
    dwconv_bias_rows_avx2,
    dwconv_bn_silu_rows_avx2,
    attend_f32_avx2,
    pack16_avx2,
    gemv_q6k_avx2,
    gemm_q6k_avx2,
    sgemm_nn_avx2,
    q8_pack_b_avx2,
    q8_gemm_avx2,
    lstm_gates_avx2,
    tanh_bias_avx2,
    silu_mul_avx2,
    add_scaled_avx2,
    rope_neox_avx2,
    argmax_f32_avx2,
    conv_epilogue_avx2,
    fddt_proj4_avx2,
    lora_down_avx2,
    lora_up_add_avx2,
};

ORE_NOINLINE ORE_AVX2
static void q8_quantize_rows_u8_avx2(const float * a, int la, int m, int k, uint8_t * aq_buf, float * ascale_buf) {
    const __m256  absmask = _mm256_castsi256_ps(_mm256_set1_epi32(0x7fffffff));
    const __m256i v127    = _mm256_set1_epi8(127);
    const __m256i vm127   = _mm256_set1_epi8(-127);
    const __m256i v128    = _mm256_set1_epi8((char) 128);
    for (int i = 0; i < m; ++i) {
        const float * row = a + (size_t) i * (size_t) la;
        __m256        am  = _mm256_setzero_ps();
        for (int l = 0; l < k; l += 32) {
            am = _mm256_max_ps(am, _mm256_and_ps(_mm256_loadu_ps(row + l), absmask));
            am = _mm256_max_ps(am, _mm256_and_ps(_mm256_loadu_ps(row + l + 8), absmask));
            am = _mm256_max_ps(am, _mm256_and_ps(_mm256_loadu_ps(row + l + 16), absmask));
            am = _mm256_max_ps(am, _mm256_and_ps(_mm256_loadu_ps(row + l + 24), absmask));
        }
        const float amax = hmax256(am);
        const float sc   = amax / 127.0f;
        const float isc  = sc > 0.0f ? 1.0f / sc : 0.0f;
        ascale_buf[i]    = sc;
        const __m256 vs  = _mm256_set1_ps(isc);
        uint8_t *    dst = aq_buf + (size_t) i * (size_t) k;
        for (int l = 0; l < k; l += 32) {
            __m256i q = round32(row + l, vs);
            q         = _mm256_max_epi8(vm127, _mm256_min_epi8(v127, q));
            _mm256_storeu_si256((__m256i *) (dst + l), _mm256_add_epi8(q, v128));
        }
    }
}

// ---- AVX-VNNI (256-bit VEX vpdpbusd: Intel Alder Lake+ / modern laptops) ----

#if defined(_MSC_VER)
#if _MSC_VER >= 1930
#define ORE_HAS_AVXVNNI 1
#define ORE_AVXVNNI
#else
#define ORE_HAS_AVXVNNI 0
#endif
#else
#define ORE_HAS_AVXVNNI 1
#define ORE_AVXVNNI __attribute__((target("avx2,fma,f16c,avxvnni")))
#endif

#if ORE_HAS_AVXVNNI

ORE_NOINLINE ORE_AVXVNNI
static void q8_4x16_avxvnni(int nr, int k4, const uint32_t * a0, const uint32_t * a1, const uint32_t * a2,
                            const uint32_t * a3, const int8_t * bp, const float * as, const float * bs,
                            const int32_t * bsum, float * c, int lc, int fresh) {
    __m256i c00 = _mm256_setzero_si256(), c01 = c00, c10 = c00, c11 = c00;
    __m256i c20 = c00, c21 = c00, c30 = c00, c31 = c00;
    for (int l = 0; l < k4; ++l) {
        const __m256i b0 = _mm256_loadu_si256((const __m256i *) (bp + (size_t) l * 64));
        const __m256i b1 = _mm256_loadu_si256((const __m256i *) (bp + (size_t) l * 64 + 32));
        __m256i       v;
        v = _mm256_set1_epi32((int) a0[l]); c00 = _mm256_dpbusd_avx_epi32(c00, v, b0); c01 = _mm256_dpbusd_avx_epi32(c01, v, b1);
        v = _mm256_set1_epi32((int) a1[l]); c10 = _mm256_dpbusd_avx_epi32(c10, v, b0); c11 = _mm256_dpbusd_avx_epi32(c11, v, b1);
        v = _mm256_set1_epi32((int) a2[l]); c20 = _mm256_dpbusd_avx_epi32(c20, v, b0); c21 = _mm256_dpbusd_avx_epi32(c21, v, b1);
        v = _mm256_set1_epi32((int) a3[l]); c30 = _mm256_dpbusd_avx_epi32(c30, v, b0); c31 = _mm256_dpbusd_avx_epi32(c31, v, b1);
    }
    const __m256i off0 = _mm256_slli_epi32(_mm256_loadu_si256((const __m256i *) bsum), 7);
    const __m256i off1 = _mm256_slli_epi32(_mm256_loadu_si256((const __m256i *) (bsum + 8)), 7);
    const __m256  bs0  = _mm256_loadu_ps(bs);
    const __m256  bs1  = _mm256_loadu_ps(bs + 8);
#define ORE_Q8V_STORE(ROW, C0, C1)                                                                 \
    do {                                                                                           \
        const __m256 vas = _mm256_set1_ps(as[ROW]);                                                \
        const __m256 v0  = _mm256_mul_ps(_mm256_cvtepi32_ps(_mm256_sub_epi32((C0), off0)),         \
                                         _mm256_mul_ps(vas, bs0));                                 \
        const __m256 v1  = _mm256_mul_ps(_mm256_cvtepi32_ps(_mm256_sub_epi32((C1), off1)),         \
                                         _mm256_mul_ps(vas, bs1));                                 \
        float *      dst = c + (size_t) (ROW) * (size_t) lc;                                       \
        if (fresh) {                                                                               \
            _mm256_storeu_ps(dst, v0);                                                             \
            _mm256_storeu_ps(dst + 8, v1);                                                         \
        } else {                                                                                   \
            _mm256_storeu_ps(dst, _mm256_add_ps(_mm256_loadu_ps(dst), v0));                        \
            _mm256_storeu_ps(dst + 8, _mm256_add_ps(_mm256_loadu_ps(dst + 8), v1));                \
        }                                                                                          \
    } while (0)
    ORE_Q8V_STORE(0, c00, c01);
    if (nr > 1) ORE_Q8V_STORE(1, c10, c11);
    if (nr > 2) ORE_Q8V_STORE(2, c20, c21);
    if (nr > 3) ORE_Q8V_STORE(3, c30, c31);
#undef ORE_Q8V_STORE
}

ORE_AVXVNNI
static void q8_gemm_avxvnni(int m, int n, int k, const float * a, int la, const int8_t * bq, const float * bscale,
                            const int32_t * bsum, float * c, int lc, int fresh, uint8_t * aq_buf, float * ascale_buf) {
    if (m <= 0 || n <= 0 || k <= 0) return;
    q8_quantize_rows_u8_avx2(a, la, m, k, aq_buf, ascale_buf);
    const int k4 = k / 4;
    for (int mc = 0; mc < m; mc += 32) {
        const int m_end = ORE_MIN(mc + 32, m);
        for (int j0 = 0; j0 < n; j0 += 16) {
            const int8_t * bp = bq + (size_t) (j0 / 16) * (size_t) k4 * 64u;
            for (int i0 = mc; i0 < m_end; i0 += 4) {
                const int        nr = ORE_MIN(4, m_end - i0);
                const uint32_t * a0 = (const uint32_t *) (aq_buf + (size_t) i0 * (size_t) k);
                const uint32_t * a1 = (const uint32_t *) (aq_buf + (size_t) (i0 + ORE_MIN(1, nr - 1)) * (size_t) k);
                const uint32_t * a2 = (const uint32_t *) (aq_buf + (size_t) (i0 + ORE_MIN(2, nr - 1)) * (size_t) k);
                const uint32_t * a3 = (const uint32_t *) (aq_buf + (size_t) (i0 + ORE_MIN(3, nr - 1)) * (size_t) k);
                q8_4x16_avxvnni(nr, k4, a0, a1, a2, a3, bp, ascale_buf + i0, bscale + j0, bsum + j0,
                                c + (size_t) i0 * (size_t) lc + j0, lc, fresh);
            }
        }
    }
}

ORE_AVXVNNI
static void gemm_q80_avxvnni(const uint8_t * w, int n_in, int r0, int r1, const ore_qact * x, float * y,
                             size_t ystride) {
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
            __m256         s00 = _mm256_setzero_ps(), s01 = s00, s10 = s00, s11 = s00;
            for (int b = 0; b < nb; ++b) {
                const uint8_t * k0  = w0 + (size_t) b * ORE_Q80_BYTES;
                const uint8_t * k1  = w1 + (size_t) b * ORE_Q80_BYTES;
                __m256i         a00 = _mm256_setzero_si256(), a01 = a00, a10 = a00, a11 = a00;
                for (int c = 0; c < 8; ++c) {
                    const int8_t * Ac = A + ((size_t) b * 8 + c) * 64;
                    const __m256i  x0 = _mm256_loadu_si256((const __m256i *) Ac);
                    uint32_t       v;
                    __m256i        wb, wa;
                    memcpy(&v, k0 + 2 + 4 * c, 4);
                    wb  = _mm256_set1_epi32((int) v);
                    wa  = _mm256_abs_epi8(wb);
                    a00 = _mm256_dpbusd_avx_epi32(a00, wa, _mm256_sign_epi8(x0, wb));
                    if (valid > 8) {
                        const __m256i x1 = _mm256_loadu_si256((const __m256i *) (Ac + 32));
                        a01              = _mm256_dpbusd_avx_epi32(a01, wa, _mm256_sign_epi8(x1, wb));
                    }
                    memcpy(&v, k1 + 2 + 4 * c, 4);
                    wb  = _mm256_set1_epi32((int) v);
                    wa  = _mm256_abs_epi8(wb);
                    a10 = _mm256_dpbusd_avx_epi32(a10, wa, _mm256_sign_epi8(x0, wb));
                    if (valid > 8) {
                        const __m256i x1 = _mm256_loadu_si256((const __m256i *) (Ac + 32));
                        a11              = _mm256_dpbusd_avx_epi32(a11, wa, _mm256_sign_epi8(x1, wb));
                    }
                }
                const float   dw0 = f16_avx2(ore_rd16(k0)), dw1 = f16_avx2(ore_rd16(k1));
                const float * Db  = D + (size_t) b * ORE_FB;
                const __m256  dx0 = _mm256_loadu_ps(Db);
                s00 = _mm256_fmadd_ps(_mm256_cvtepi32_ps(a00), _mm256_mul_ps(dx0, _mm256_set1_ps(dw0)), s00);
                s10 = _mm256_fmadd_ps(_mm256_cvtepi32_ps(a10), _mm256_mul_ps(dx0, _mm256_set1_ps(dw1)), s10);
                if (valid > 8) {
                    const __m256 dx1 = _mm256_loadu_ps(Db + 8);
                    s01 = _mm256_fmadd_ps(_mm256_cvtepi32_ps(a01), _mm256_mul_ps(dx1, _mm256_set1_ps(dw0)), s01);
                    s11 = _mm256_fmadd_ps(_mm256_cvtepi32_ps(a11), _mm256_mul_ps(dx1, _mm256_set1_ps(dw1)), s11);
                }
            }
            float o0[16], o1[16];
            _mm256_storeu_ps(o0, s00);
            _mm256_storeu_ps(o1, s10);
            if (valid > 8) {
                _mm256_storeu_ps(o0 + 8, s01);
                _mm256_storeu_ps(o1 + 8, s11);
            }
            float * yr = y + (size_t) tb * ORE_FB * ystride + r;
            for (int f = 0; f < valid; ++f) {
                yr[(size_t) f * ystride] = o0[f];
                if (pair) yr[(size_t) f * ystride + 1] = o1[f];
            }
        }
    }
}

ORE_AVXVNNI
static void gemm_q4k_avxvnni(const uint8_t * w, int n_in, int r0, int r1, const ore_qact * x, float * y,
                             size_t ystride) {
    const int    nb = n_in / 256;
    const size_t rb = (size_t) nb * ORE_Q4K_BYTES;
    const size_t n4 = (size_t) n_in / 4;
    uint8_t      qbuf[2][ORE_Q4K_MAX_COLS];
    for (int r = r0; r < r1; r += 2) {
        const int       pair = r + 1 < r1;
        const uint8_t * w0   = w + (size_t) r * rb;
        const uint8_t * w1   = pair ? w0 + rb : w0;
        ore_q4k_hdr     h0[ORE_Q4K_MAX_BLOCKS], h1[ORE_Q4K_MAX_BLOCKS];
        q4k_decode_row_avx2(w0, nb, h0);
        q4k_decode_row_avx2(w1, nb, h1);
        q4k_unpack_nibbles_avx2(w0, nb, qbuf[0]);
        q4k_unpack_nibbles_avx2(w1, nb, qbuf[1]);
        const uint32_t * q0 = (const uint32_t *) qbuf[0];
        const uint32_t * q1 = (const uint32_t *) qbuf[1];
        for (int tb = 0; tb < x->ntb; ++tb) {
            const int       valid = ORE_MIN(ORE_FB, x->rows - tb * ORE_FB);
            const int8_t *  A     = x->q + (size_t) tb * n4 * 64;
            const int32_t * G     = x->gs + (size_t) tb * nb * 8 * ORE_FB;
            const float *   D     = x->d + (size_t) tb * nb * ORE_FB;
            __m256          s00 = _mm256_setzero_ps(), s01 = s00, s10 = s00, s11 = s00;
            for (int b = 0; b < nb; ++b) {
                __m256i S00 = _mm256_setzero_si256(), S01 = S00, S10 = S00, S11 = S00;
                for (int g = 0; g < 8; ++g) {
                    const int      c0  = b * 64 + g * 8;
                    const int8_t * Ag  = A + (size_t) c0 * 64;
                    __m256i        a00 = _mm256_setzero_si256(), a01 = a00, a10 = a00, a11 = a00;
                    for (int c = 0; c < 8; ++c) {
                        const __m256i wb0 = _mm256_set1_epi32((int) q0[c0 + c]);
                        const __m256i wb1 = _mm256_set1_epi32((int) q1[c0 + c]);
                        const __m256i x0  = _mm256_loadu_si256((const __m256i *) (Ag + c * 64));
                        a00               = _mm256_dpbusd_avx_epi32(a00, wb0, x0);
                        a10               = _mm256_dpbusd_avx_epi32(a10, wb1, x0);
                        if (valid > 8) {
                            const __m256i x1 = _mm256_loadu_si256((const __m256i *) (Ag + c * 64 + 32));
                            a01              = _mm256_dpbusd_avx_epi32(a01, wb0, x1);
                            a11              = _mm256_dpbusd_avx_epi32(a11, wb1, x1);
                        }
                    }
                    const __m256i sc0 = _mm256_set1_epi32((int) h0[b].sm[g]);
                    const __m256i sc1 = _mm256_set1_epi32((int) h1[b].sm[g]);
                    S00               = _mm256_add_epi32(S00, _mm256_mullo_epi32(a00, sc0));
                    S10               = _mm256_add_epi32(S10, _mm256_mullo_epi32(a10, sc1));
                    if (valid > 8) {
                        S01 = _mm256_add_epi32(S01, _mm256_mullo_epi32(a01, sc0));
                        S11 = _mm256_add_epi32(S11, _mm256_mullo_epi32(a11, sc1));
                    }
                }
                __m256i M00 = _mm256_setzero_si256(), M01 = M00, M10 = M00, M11 = M00;
                for (int g = 0; g < 8; ++g) {
                    const int32_t * Gg  = G + ((size_t) b * 8 + g) * ORE_FB;
                    const __m256i   g0  = _mm256_loadu_si256((const __m256i *) Gg);
                    const __m256i   mn0 = _mm256_set1_epi32((int) h0[b].sm[8 + g]);
                    const __m256i   mn1 = _mm256_set1_epi32((int) h1[b].sm[8 + g]);
                    M00                 = _mm256_add_epi32(M00, _mm256_mullo_epi32(g0, mn0));
                    M10                 = _mm256_add_epi32(M10, _mm256_mullo_epi32(g0, mn1));
                    if (valid > 8) {
                        const __m256i g1 = _mm256_loadu_si256((const __m256i *) (Gg + 8));
                        M01              = _mm256_add_epi32(M01, _mm256_mullo_epi32(g1, mn0));
                        M11              = _mm256_add_epi32(M11, _mm256_mullo_epi32(g1, mn1));
                    }
                }
                const float * Db  = D + (size_t) b * ORE_FB;
                const __m256  dx0 = _mm256_loadu_ps(Db);
                s00 = _mm256_fnmadd_ps(_mm256_mul_ps(dx0, _mm256_set1_ps(h0[b].dmin)), _mm256_cvtepi32_ps(M00), s00);
                s00 = _mm256_fmadd_ps(_mm256_mul_ps(dx0, _mm256_set1_ps(h0[b].d)), _mm256_cvtepi32_ps(S00), s00);
                s10 = _mm256_fnmadd_ps(_mm256_mul_ps(dx0, _mm256_set1_ps(h1[b].dmin)), _mm256_cvtepi32_ps(M10), s10);
                s10 = _mm256_fmadd_ps(_mm256_mul_ps(dx0, _mm256_set1_ps(h1[b].d)), _mm256_cvtepi32_ps(S10), s10);
                if (valid > 8) {
                    const __m256 dx1 = _mm256_loadu_ps(Db + 8);
                    s01 = _mm256_fnmadd_ps(_mm256_mul_ps(dx1, _mm256_set1_ps(h0[b].dmin)), _mm256_cvtepi32_ps(M01), s01);
                    s01 = _mm256_fmadd_ps(_mm256_mul_ps(dx1, _mm256_set1_ps(h0[b].d)), _mm256_cvtepi32_ps(S01), s01);
                    s11 = _mm256_fnmadd_ps(_mm256_mul_ps(dx1, _mm256_set1_ps(h1[b].dmin)), _mm256_cvtepi32_ps(M11), s11);
                    s11 = _mm256_fmadd_ps(_mm256_mul_ps(dx1, _mm256_set1_ps(h1[b].d)), _mm256_cvtepi32_ps(S11), s11);
                }
            }
            float o0[16], o1[16];
            _mm256_storeu_ps(o0, s00);
            _mm256_storeu_ps(o1, s10);
            if (valid > 8) {
                _mm256_storeu_ps(o0 + 8, s01);
                _mm256_storeu_ps(o1 + 8, s11);
            }
            float * yr = y + (size_t) tb * ORE_FB * ystride + r;
            for (int f = 0; f < valid; ++f) {
                yr[(size_t) f * ystride] = o0[f];
                if (pair) yr[(size_t) f * ystride + 1] = o1[f];
            }
        }
    }
}

ORE_AVXVNNI
static void gemm_q3k_avxvnni(const uint8_t * w, int n_in, int r0, int r1, const ore_qact * x, float * y,
                             size_t ystride) {
    const int nb = n_in / 256;
    if (nb > ORE_Q4K_MAX_BLOCKS || !x->q3s) {
        ore_gemm_q3k_generic(w, n_in, r0, r1, x, y, ystride);
        return;
    }
    const size_t  rb     = (size_t) nb * ORE_Q3K_BYTES;
    const size_t  n4     = (size_t) n_in / 4;
    const __m256i ones16 = _mm256_set1_epi16(1);
    uint8_t       qbuf[2][ORE_Q4K_MAX_COLS];
    int16_t       scbuf[2][ORE_Q4K_MAX_BLOCKS * 16];
    float         dbuf[2][ORE_Q4K_MAX_BLOCKS];
    for (int r = r0; r < r1; r += 2) {
        const int pair = r + 1 < r1;
        q3k_unpack_row_avx2(w + (size_t) r * rb, nb, qbuf[0], scbuf[0], dbuf[0]);
        q3k_unpack_row_avx2(w + (size_t) (pair ? r + 1 : r) * rb, nb, qbuf[1], scbuf[1], dbuf[1]);
        const uint32_t * q0 = (const uint32_t *) qbuf[0];
        const uint32_t * q1 = (const uint32_t *) qbuf[1];
        for (int tb = 0; tb < x->ntb; ++tb) {
            const int       valid = ORE_MIN(ORE_FB, x->rows - tb * ORE_FB);
            const int8_t *  A     = x->q + (size_t) tb * n4 * 64;
            const float *   D     = x->d + (size_t) tb * nb * ORE_FB;
            const int16_t * SX    = x->q3s + (size_t) tb * (size_t) nb * 16 * 32;
            __m256          s00 = _mm256_setzero_ps(), s01 = s00, s10 = s00, s11 = s00;
            for (int b = 0; b < nb; ++b) {
                __m256i S00 = _mm256_setzero_si256(), S01 = S00, S10 = S00, S11 = S00;
                for (int g = 0; g < 16; ++g) {
                    const int      c0  = b * 64 + g * 4;
                    const int8_t * Ag  = A + (size_t) c0 * 64;
                    __m256i        a00 = _mm256_setzero_si256(), a01 = a00, a10 = a00, a11 = a00;
                    for (int c = 0; c < 4; ++c) {
                        const __m256i wb0 = _mm256_set1_epi32((int) q0[c0 + c]);
                        const __m256i wb1 = _mm256_set1_epi32((int) q1[c0 + c]);
                        const __m256i x0  = _mm256_loadu_si256((const __m256i *) (Ag + c * 64));
                        a00               = _mm256_dpbusd_avx_epi32(a00, wb0, x0);
                        a10               = _mm256_dpbusd_avx_epi32(a10, wb1, x0);
                        if (valid > 8) {
                            const __m256i x1 = _mm256_loadu_si256((const __m256i *) (Ag + c * 64 + 32));
                            a01              = _mm256_dpbusd_avx_epi32(a01, wb0, x1);
                            a11              = _mm256_dpbusd_avx_epi32(a11, wb1, x1);
                        }
                    }
                    const __m256i sx0 = _mm256_madd_epi16(
                        _mm256_loadu_si256((const __m256i *) (SX + (size_t) (b * 16 + g) * 32)), ones16);
                    const __m256i k0 = _mm256_set1_epi32((int) scbuf[0][b * 16 + g]);
                    const __m256i k1 = _mm256_set1_epi32((int) scbuf[1][b * 16 + g]);
                    S00              = _mm256_add_epi32(S00, _mm256_mullo_epi32(_mm256_sub_epi32(a00, sx0), k0));
                    S10              = _mm256_add_epi32(S10, _mm256_mullo_epi32(_mm256_sub_epi32(a10, sx0), k1));
                    if (valid > 8) {
                        const __m256i sx1 = _mm256_madd_epi16(
                            _mm256_loadu_si256((const __m256i *) (SX + (size_t) (b * 16 + g) * 32 + 16)), ones16);
                        S01 = _mm256_add_epi32(S01, _mm256_mullo_epi32(_mm256_sub_epi32(a01, sx1), k0));
                        S11 = _mm256_add_epi32(S11, _mm256_mullo_epi32(_mm256_sub_epi32(a11, sx1), k1));
                    }
                }
                const float * Db  = D + (size_t) b * ORE_FB;
                const __m256  dx0 = _mm256_loadu_ps(Db);
                const __m256  fd0 = _mm256_set1_ps(dbuf[0][b]), fd1 = _mm256_set1_ps(dbuf[1][b]);
                s00 = _mm256_fmadd_ps(_mm256_cvtepi32_ps(S00), _mm256_mul_ps(dx0, fd0), s00);
                s10 = _mm256_fmadd_ps(_mm256_cvtepi32_ps(S10), _mm256_mul_ps(dx0, fd1), s10);
                if (valid > 8) {
                    const __m256 dx1 = _mm256_loadu_ps(Db + 8);
                    s01 = _mm256_fmadd_ps(_mm256_cvtepi32_ps(S01), _mm256_mul_ps(dx1, fd0), s01);
                    s11 = _mm256_fmadd_ps(_mm256_cvtepi32_ps(S11), _mm256_mul_ps(dx1, fd1), s11);
                }
            }
            float o0[16], o1[16];
            _mm256_storeu_ps(o0, s00);
            _mm256_storeu_ps(o1, s10);
            if (valid > 8) {
                _mm256_storeu_ps(o0 + 8, s01);
                _mm256_storeu_ps(o1 + 8, s11);
            }
            float * yr = y + (size_t) tb * ORE_FB * ystride + r;
            for (int f = 0; f < valid; ++f) {
                yr[(size_t) f * ystride] = o0[f];
                if (pair) yr[(size_t) f * ystride + 1] = o1[f];
            }
        }
    }
}

ORE_AVXVNNI
static void gemv_q80_avxvnni(const uint8_t * w, int rows, int cols, const int8_t * xq, const float * xd, float * y) {
    const int     nb      = cols / ORE_Q80_BLOCK;
    const size_t  rstride = (size_t) nb * ORE_Q80_BYTES;
    const __m256i zero    = _mm256_setzero_si256();
    for (int r = 0; r < rows; r += 4) {
        const int       nr  = ORE_MIN(4, rows - r);
        const uint8_t * w0  = w + (size_t) r * rstride;
        const uint8_t * w1  = w + (size_t) (r + ORE_MIN(1, nr - 1)) * rstride;
        const uint8_t * w2  = w + (size_t) (r + ORE_MIN(2, nr - 1)) * rstride;
        const uint8_t * w3  = w + (size_t) (r + ORE_MIN(3, nr - 1)) * rstride;
        __m128          acc = _mm_setzero_ps();
        for (int b = 0; b < nb; ++b) {
            const __m256i   xv = _mm256_loadu_si256((const __m256i *) (xq + (size_t) b * 32));
            const size_t    bo = (size_t) b * ORE_Q80_BYTES;
            const uint8_t * b0 = w0 + bo, *b1 = w1 + bo, *b2 = w2 + bo, *b3 = w3 + bo;
            const __m256i   v0 = _mm256_loadu_si256((const __m256i *) (b0 + 2));
            const __m256i   v1 = _mm256_loadu_si256((const __m256i *) (b1 + 2));
            const __m256i   v2 = _mm256_loadu_si256((const __m256i *) (b2 + 2));
            const __m256i   v3 = _mm256_loadu_si256((const __m256i *) (b3 + 2));
            const __m256i   p0 = _mm256_dpbusd_avx_epi32(zero, _mm256_abs_epi8(v0), _mm256_sign_epi8(xv, v0));
            const __m256i   p1 = _mm256_dpbusd_avx_epi32(zero, _mm256_abs_epi8(v1), _mm256_sign_epi8(xv, v1));
            const __m256i   p2 = _mm256_dpbusd_avx_epi32(zero, _mm256_abs_epi8(v2), _mm256_sign_epi8(xv, v2));
            const __m256i   p3 = _mm256_dpbusd_avx_epi32(zero, _mm256_abs_epi8(v3), _mm256_sign_epi8(xv, v3));
            const __m256i   h01   = _mm256_hadd_epi32(p0, p1);
            const __m256i   h23   = _mm256_hadd_epi32(p2, p3);
            const __m256i   h0123 = _mm256_hadd_epi32(h01, h23);
            const __m128i   s4    = _mm_add_epi32(_mm256_castsi256_si128(h0123), _mm256_extracti128_si256(h0123, 1));
            const __m128i   hf    = _mm_setr_epi16((short) ore_rd16(b0), (short) ore_rd16(b1),
                                                   (short) ore_rd16(b2), (short) ore_rd16(b3), 0, 0, 0, 0);
            const __m128    dw    = _mm_mul_ps(_mm_cvtph_ps(hf), _mm_set1_ps(xd[b]));
            acc                   = _mm_fmadd_ps(dw, _mm_cvtepi32_ps(s4), acc);
        }
        float out[4];
        _mm_storeu_ps(out, acc);
        y[r] = out[0];
        if (nr > 1) y[r + 1] = out[1];
        if (nr > 2) y[r + 2] = out[2];
        if (nr > 3) y[r + 3] = out[3];
    }
}

ORE_AVXVNNI
static void gemv_q6k_avxvnni(const uint8_t * w, int r0, int r1, int n_in, const int8_t * xq, const float * xd, float * y) {
    const int nb = n_in / ORE_Q6K_BLOCK;
    if (nb > ORE_Q4K_MAX_BLOCKS) {
        ore_gemv_q6k_generic(w, r0, r1, n_in, xq, xd, y);
        return;
    }
    const size_t  rstride = (size_t) nb * ORE_Q6K_BYTES;
    const __m256i m0f     = _mm256_set1_epi8(0x0f);
    const __m256i m03     = _mm256_set1_epi8(0x03);
    const __m256i ones8   = _mm256_set1_epi8(1);
    const __m256i zero    = _mm256_setzero_si256();
    int32_t       sx32[ORE_Q4K_MAX_BLOCKS * 16];
    for (int i = 0; i < nb * 8; ++i) {
        const __m256i xv  = _mm256_loadu_si256((const __m256i *) (xq + (size_t) i * 32));
        const __m256i p32 = _mm256_dpbusd_avx_epi32(zero, ones8, xv);
        __m128i       lo  = _mm256_castsi256_si128(p32);
        __m128i       hi  = _mm256_extracti128_si256(p32, 1);
        lo                = _mm_add_epi32(lo, _mm_srli_si128(lo, 8));
        lo                = _mm_add_epi32(lo, _mm_srli_si128(lo, 4));
        hi                = _mm_add_epi32(hi, _mm_srli_si128(hi, 8));
        hi                = _mm_add_epi32(hi, _mm_srli_si128(hi, 4));
        sx32[2 * i]       = _mm_cvtsi128_si32(lo) * 32;
        sx32[2 * i + 1]   = _mm_cvtsi128_si32(hi) * 32;
    }
    for (int r = r0; r < r1; r += 4) {
        const int       nr  = ORE_MIN(4, r1 - r);
        const uint8_t * w0  = w + (size_t) r * rstride;
        const uint8_t * w1  = w + (size_t) (r + ORE_MIN(1, nr - 1)) * rstride;
        const uint8_t * w2  = w + (size_t) (r + ORE_MIN(2, nr - 1)) * rstride;
        const uint8_t * w3  = w + (size_t) (r + ORE_MIN(3, nr - 1)) * rstride;
        __m128          acc = _mm_setzero_ps();
        for (int kb = 0; kb < nb; ++kb) {
            const size_t    bo = (size_t) kb * ORE_Q6K_BYTES;
            const uint8_t * b0 = w0 + bo, *b1 = w1 + bo, *b2 = w2 + bo, *b3 = w3 + bo;
            const __m128i   hf = _mm_setr_epi16((short) ore_rd16(b0 + 208), (short) ore_rd16(b1 + 208),
                                                (short) ore_rd16(b2 + 208), (short) ore_rd16(b3 + 208), 0, 0, 0, 0);
            const __m128    vd = _mm_cvtph_ps(hf);
            const int8_t *  s0 = (const int8_t *) (b0 + 192);
            const int8_t *  s1 = (const int8_t *) (b1 + 192);
            const int8_t *  s2 = (const int8_t *) (b2 + 192);
            const int8_t *  s3 = (const int8_t *) (b3 + 192);
            const float *   xdp = xd + (size_t) kb * 8;
            for (int g = 0; g < 8; ++g) {
                const __m256i xv = _mm256_loadu_si256((const __m256i *) (xq + ((size_t) kb * 8 + g) * 32));
                const __m256i p0 = _mm256_dpbusd_avx_epi32(zero, q6k_unpack_g_u6(b0, g, m0f, m03), xv);
                const __m256i p1 = _mm256_dpbusd_avx_epi32(zero, q6k_unpack_g_u6(b1, g, m0f, m03), xv);
                const __m256i p2 = _mm256_dpbusd_avx_epi32(zero, q6k_unpack_g_u6(b2, g, m0f, m03), xv);
                const __m256i p3 = _mm256_dpbusd_avx_epi32(zero, q6k_unpack_g_u6(b3, g, m0f, m03), xv);
                const __m256i h01   = _mm256_hadd_epi32(p0, p1);
                const __m256i h23   = _mm256_hadd_epi32(p2, p3);
                const __m256i h0123 = _mm256_hadd_epi32(h01, h23);
                const __m128i lo4   = _mm_sub_epi32(_mm256_castsi256_si128(h0123),
                                                    _mm_set1_epi32(sx32[kb * 16 + 2 * g]));
                const __m128i hi4   = _mm_sub_epi32(_mm256_extracti128_si256(h0123, 1),
                                                    _mm_set1_epi32(sx32[kb * 16 + 2 * g + 1]));
                const __m128i sc_lo = _mm_setr_epi32(s0[2 * g], s1[2 * g], s2[2 * g], s3[2 * g]);
                const __m128i sc_hi = _mm_setr_epi32(s0[2 * g + 1], s1[2 * g + 1], s2[2 * g + 1], s3[2 * g + 1]);
                const __m128i dot4  = _mm_add_epi32(_mm_mullo_epi32(sc_lo, lo4), _mm_mullo_epi32(sc_hi, hi4));
                acc                 = _mm_add_ps(acc, _mm_mul_ps(_mm_mul_ps(vd, _mm_set1_ps(xdp[g])),
                                                                 _mm_cvtepi32_ps(dot4)));
            }
        }
        float out[4];
        _mm_storeu_ps(out, acc);
        y[r] = out[0];
        if (nr > 1) y[r + 1] = out[1];
        if (nr > 2) y[r + 2] = out[2];
        if (nr > 3) y[r + 3] = out[3];
    }
}

const ore_kernels ore_kernels_avxvnni = {
    "avxvnni",
    quantize_q8k_avx2,
    quantize_q80_avx2,
    gemm_q4k_avxvnni,
    gemm_q80_avxvnni,
    gemm_f32_avx2,
    layer_norm_avx2,
    silu_avx2,
    glu_avx2,
    softmax_avx2,
    log_sum_exp_avx2,
    dwconv_bn_silu_avx2,
    dwconv_bias_avx2,
    gemv_f32_avx2,
    gemv_q80_avxvnni,
    gemv_q80_nvec_avx2,
    q3k_to_q80_avx2,
    gemm_q3k_avxvnni,
    gemv_q3k_avx2,
    gemv_q4k_avx2,
    sigmoid_avx2,
    rms_norm_avx2,
    dwconv_bias_rows_avx2,
    dwconv_bn_silu_rows_avx2,
    attend_f32_avx2,
    pack16_avx2,
    gemv_q6k_avxvnni,
    gemm_q6k_avx2,
    sgemm_nn_avx2,
    q8_pack_b_avx2,
    q8_gemm_avxvnni,
    lstm_gates_avx2,
    tanh_bias_avx2,
    silu_mul_avx2,
    add_scaled_avx2,
    rope_neox_avx2,
    argmax_f32_avx2,
    conv_epilogue_avx2,
    fddt_proj4_avx2,
    lora_down_avx2,
    lora_up_add_avx2,
};
#else
const ore_kernels ore_kernels_avxvnni = {
    "avxvnni",
    quantize_q8k_avx2,
    quantize_q80_avx2,
    gemm_q4k_avx2,
    gemm_q80_avx2,
    gemm_f32_avx2,
    layer_norm_avx2,
    silu_avx2,
    glu_avx2,
    softmax_avx2,
    log_sum_exp_avx2,
    dwconv_bn_silu_avx2,
    dwconv_bias_avx2,
    gemv_f32_avx2,
    gemv_q80_avx2,
    gemv_q80_nvec_avx2,
    q3k_to_q80_avx2,
    gemm_q3k_avx2,
    gemv_q3k_avx2,
    gemv_q4k_avx2,
    sigmoid_avx2,
    rms_norm_avx2,
    dwconv_bias_rows_avx2,
    dwconv_bn_silu_rows_avx2,
    attend_f32_avx2,
    pack16_avx2,
    gemv_q6k_avx2,
    gemm_q6k_avx2,
    sgemm_nn_avx2,
    q8_pack_b_avx2,
    q8_gemm_avx2,
    lstm_gates_avx2,
    tanh_bias_avx2,
    silu_mul_avx2,
    add_scaled_avx2,
    rope_neox_avx2,
    argmax_f32_avx2,
    conv_epilogue_avx2,
    fddt_proj4_avx2,
    lora_down_avx2,
    lora_up_add_avx2,
};
#endif
#else  // ORE_DESKTOP_X86
const ore_kernels ore_kernels_avx2 = {
    "avx2",
    quantize_q8k_avx2,
    quantize_q80_avx2,
    gemm_q4k_avx2,
    gemm_q80_avx2,
    gemm_f32_avx2,
    layer_norm_avx2,
    silu_avx2,
    glu_avx2,
    softmax_avx2,
    log_sum_exp_avx2,
    dwconv_bn_silu_avx2,
    dwconv_bias_avx2,
    gemv_f32_avx2,
    gemv_q80_avx2,
    gemv_q80_nvec_avx2,
    q3k_to_q80_avx2,
    gemm_q3k_avx2,
    gemv_q3k_avx2,
    gemv_q4k_avx2,
    sigmoid_avx2,
    rms_norm_avx2,
    dwconv_bias_rows_avx2,
    dwconv_bn_silu_rows_avx2,
    attend_f32_avx2,
    pack16_avx2,
    ORE_GENERIC_EXTRAS,
    lora_down_avx2,
    lora_up_add_avx2,
};
#endif  // ORE_DESKTOP_X86

// ---- AVX-512 with VNNI ------------------------------------------------------
//
// AMD from Zen 4 (2022) and Intel from Ice Lake (2019) where it is present. One
// instruction multiplies four 8-bit weights by four columns of all sixteen
// frames of a block and adds the products into sixteen 32-bit sums. That
// instruction takes four or five cycles to give its result back, so eight
// weight rows are worked on at once to keep the processor busy. The integers
// and the order of the float additions are the same as in every other table.
// The element-wise steps are the AVX2 ones.

#if defined(_MSC_VER)
#define ORE_AVX512
#else
#define ORE_AVX512 __attribute__((target("avx512f,avx512bw,avx512vl,avx512vnni,avx2,fma,f16c")))
#endif

ORE_AVX512
static void gemm_q4k_avx512(const uint8_t * w, int n_in, int r0, int r1, const ore_qact * x, float * y,
                            size_t ystride) {
    const int    nb = n_in / 256;
    const size_t rb = (size_t) nb * ORE_Q4K_BYTES;
    const size_t n4 = (size_t) n_in / 4;
    for (int r = r0; r < r1; r += 8) {
        const int       nr = ORE_MIN(8, r1 - r);
        const uint8_t * wr[8];
        ore_q4k_hdr     h[8][ORE_Q4K_MAX_BLOCKS];
        for (int i = 0; i < 8; ++i) {
            wr[i] = w + (size_t) (r + ORE_MIN(i, nr - 1)) * rb;  // past the end: the last row again
            ore_q4k_decode_row(wr[i], nb, h[i]);
        }
        for (int tb = 0; tb < x->ntb; ++tb) {
            const int8_t *  A = x->q + (size_t) tb * n4 * 64;
            const int32_t * G = x->gs + (size_t) tb * nb * 8 * ORE_FB;
            const float *   D = x->d + (size_t) tb * nb * ORE_FB;
            __m512          s0 = _mm512_setzero_ps(), s1 = s0, s2 = s0, s3 = s0, s4 = s0, s5 = s0, s6 = s0, s7 = s0;
            for (int b = 0; b < nb; ++b) {
                const size_t qo = (size_t) b * ORE_Q4K_BYTES + 16;
                __m512i      S0 = _mm512_setzero_si512(), S1 = S0, S2 = S0, S3 = S0, S4 = S0, S5 = S0, S6 = S0, S7 = S0;
                for (int g = 0; g < 8; ++g) {
                    // Groups 2j and 2j + 1 are the low and high halves of the same 32 bytes.
                    const size_t    po = qo + (size_t) (g >> 1) * 32;
                    const int       sh = (g & 1) * 4;
                    const int8_t *  Ag = A + ((size_t) b * 64 + (size_t) g * 8) * 64;
                    const uint8_t * p0 = wr[0] + po;
                    const uint8_t * p1 = wr[1] + po;
                    const uint8_t * p2 = wr[2] + po;
                    const uint8_t * p3 = wr[3] + po;
                    const uint8_t * p4 = wr[4] + po;
                    const uint8_t * p5 = wr[5] + po;
                    const uint8_t * p6 = wr[6] + po;
                    const uint8_t * p7 = wr[7] + po;
                    __m512i a0 = _mm512_setzero_si512(), a1 = a0, a2 = a0, a3 = a0, a4 = a0, a5 = a0, a6 = a0, a7 = a0;
                    for (int c = 0; c < 8; ++c) {
                        const __m512i xv = _mm512_loadu_si512((const void *) (Ag + c * 64));
                        uint32_t      v;
                        memcpy(&v, p0 + 4 * c, 4);
                        a0 = _mm512_dpbusd_epi32(a0, _mm512_set1_epi32((int) ((v >> sh) & 0x0f0f0f0fu)), xv);
                        memcpy(&v, p1 + 4 * c, 4);
                        a1 = _mm512_dpbusd_epi32(a1, _mm512_set1_epi32((int) ((v >> sh) & 0x0f0f0f0fu)), xv);
                        memcpy(&v, p2 + 4 * c, 4);
                        a2 = _mm512_dpbusd_epi32(a2, _mm512_set1_epi32((int) ((v >> sh) & 0x0f0f0f0fu)), xv);
                        memcpy(&v, p3 + 4 * c, 4);
                        a3 = _mm512_dpbusd_epi32(a3, _mm512_set1_epi32((int) ((v >> sh) & 0x0f0f0f0fu)), xv);
                        memcpy(&v, p4 + 4 * c, 4);
                        a4 = _mm512_dpbusd_epi32(a4, _mm512_set1_epi32((int) ((v >> sh) & 0x0f0f0f0fu)), xv);
                        memcpy(&v, p5 + 4 * c, 4);
                        a5 = _mm512_dpbusd_epi32(a5, _mm512_set1_epi32((int) ((v >> sh) & 0x0f0f0f0fu)), xv);
                        memcpy(&v, p6 + 4 * c, 4);
                        a6 = _mm512_dpbusd_epi32(a6, _mm512_set1_epi32((int) ((v >> sh) & 0x0f0f0f0fu)), xv);
                        memcpy(&v, p7 + 4 * c, 4);
                        a7 = _mm512_dpbusd_epi32(a7, _mm512_set1_epi32((int) ((v >> sh) & 0x0f0f0f0fu)), xv);
                    }
                    S0 = _mm512_add_epi32(S0, _mm512_mullo_epi32(a0, _mm512_set1_epi32((int) h[0][b].sm[g])));
                    S1 = _mm512_add_epi32(S1, _mm512_mullo_epi32(a1, _mm512_set1_epi32((int) h[1][b].sm[g])));
                    S2 = _mm512_add_epi32(S2, _mm512_mullo_epi32(a2, _mm512_set1_epi32((int) h[2][b].sm[g])));
                    S3 = _mm512_add_epi32(S3, _mm512_mullo_epi32(a3, _mm512_set1_epi32((int) h[3][b].sm[g])));
                    S4 = _mm512_add_epi32(S4, _mm512_mullo_epi32(a4, _mm512_set1_epi32((int) h[4][b].sm[g])));
                    S5 = _mm512_add_epi32(S5, _mm512_mullo_epi32(a5, _mm512_set1_epi32((int) h[5][b].sm[g])));
                    S6 = _mm512_add_epi32(S6, _mm512_mullo_epi32(a6, _mm512_set1_epi32((int) h[6][b].sm[g])));
                    S7 = _mm512_add_epi32(S7, _mm512_mullo_epi32(a7, _mm512_set1_epi32((int) h[7][b].sm[g])));
                }
                __m512i M0 = _mm512_setzero_si512(), M1 = M0, M2 = M0, M3 = M0, M4 = M0, M5 = M0, M6 = M0, M7 = M0;
                for (int g = 0; g < 8; ++g) {
                    const __m512i gv = _mm512_loadu_si512((const void *) (G + ((size_t) b * 8 + g) * ORE_FB));
                    M0 = _mm512_add_epi32(M0, _mm512_mullo_epi32(gv, _mm512_set1_epi32((int) h[0][b].sm[8 + g])));
                    M1 = _mm512_add_epi32(M1, _mm512_mullo_epi32(gv, _mm512_set1_epi32((int) h[1][b].sm[8 + g])));
                    M2 = _mm512_add_epi32(M2, _mm512_mullo_epi32(gv, _mm512_set1_epi32((int) h[2][b].sm[8 + g])));
                    M3 = _mm512_add_epi32(M3, _mm512_mullo_epi32(gv, _mm512_set1_epi32((int) h[3][b].sm[8 + g])));
                    M4 = _mm512_add_epi32(M4, _mm512_mullo_epi32(gv, _mm512_set1_epi32((int) h[4][b].sm[8 + g])));
                    M5 = _mm512_add_epi32(M5, _mm512_mullo_epi32(gv, _mm512_set1_epi32((int) h[5][b].sm[8 + g])));
                    M6 = _mm512_add_epi32(M6, _mm512_mullo_epi32(gv, _mm512_set1_epi32((int) h[6][b].sm[8 + g])));
                    M7 = _mm512_add_epi32(M7, _mm512_mullo_epi32(gv, _mm512_set1_epi32((int) h[7][b].sm[8 + g])));
                }
                const __m512 dx = _mm512_loadu_ps(D + (size_t) b * ORE_FB);
                s0 = _mm512_fnmadd_ps(_mm512_mul_ps(dx, _mm512_set1_ps(h[0][b].dmin)), _mm512_cvtepi32_ps(M0), s0);
                s0 = _mm512_fmadd_ps(_mm512_mul_ps(dx, _mm512_set1_ps(h[0][b].d)), _mm512_cvtepi32_ps(S0), s0);
                s1 = _mm512_fnmadd_ps(_mm512_mul_ps(dx, _mm512_set1_ps(h[1][b].dmin)), _mm512_cvtepi32_ps(M1), s1);
                s1 = _mm512_fmadd_ps(_mm512_mul_ps(dx, _mm512_set1_ps(h[1][b].d)), _mm512_cvtepi32_ps(S1), s1);
                s2 = _mm512_fnmadd_ps(_mm512_mul_ps(dx, _mm512_set1_ps(h[2][b].dmin)), _mm512_cvtepi32_ps(M2), s2);
                s2 = _mm512_fmadd_ps(_mm512_mul_ps(dx, _mm512_set1_ps(h[2][b].d)), _mm512_cvtepi32_ps(S2), s2);
                s3 = _mm512_fnmadd_ps(_mm512_mul_ps(dx, _mm512_set1_ps(h[3][b].dmin)), _mm512_cvtepi32_ps(M3), s3);
                s3 = _mm512_fmadd_ps(_mm512_mul_ps(dx, _mm512_set1_ps(h[3][b].d)), _mm512_cvtepi32_ps(S3), s3);
                s4 = _mm512_fnmadd_ps(_mm512_mul_ps(dx, _mm512_set1_ps(h[4][b].dmin)), _mm512_cvtepi32_ps(M4), s4);
                s4 = _mm512_fmadd_ps(_mm512_mul_ps(dx, _mm512_set1_ps(h[4][b].d)), _mm512_cvtepi32_ps(S4), s4);
                s5 = _mm512_fnmadd_ps(_mm512_mul_ps(dx, _mm512_set1_ps(h[5][b].dmin)), _mm512_cvtepi32_ps(M5), s5);
                s5 = _mm512_fmadd_ps(_mm512_mul_ps(dx, _mm512_set1_ps(h[5][b].d)), _mm512_cvtepi32_ps(S5), s5);
                s6 = _mm512_fnmadd_ps(_mm512_mul_ps(dx, _mm512_set1_ps(h[6][b].dmin)), _mm512_cvtepi32_ps(M6), s6);
                s6 = _mm512_fmadd_ps(_mm512_mul_ps(dx, _mm512_set1_ps(h[6][b].d)), _mm512_cvtepi32_ps(S6), s6);
                s7 = _mm512_fnmadd_ps(_mm512_mul_ps(dx, _mm512_set1_ps(h[7][b].dmin)), _mm512_cvtepi32_ps(M7), s7);
                s7 = _mm512_fmadd_ps(_mm512_mul_ps(dx, _mm512_set1_ps(h[7][b].d)), _mm512_cvtepi32_ps(S7), s7);
            }
            float o[8][16];
            _mm512_storeu_ps(o[0], s0);
            _mm512_storeu_ps(o[1], s1);
            _mm512_storeu_ps(o[2], s2);
            _mm512_storeu_ps(o[3], s3);
            _mm512_storeu_ps(o[4], s4);
            _mm512_storeu_ps(o[5], s5);
            _mm512_storeu_ps(o[6], s6);
            _mm512_storeu_ps(o[7], s7);
            const int valid = ORE_MIN(ORE_FB, x->rows - tb * ORE_FB);
            for (int i = 0; i < nr; ++i) {
                float * yr = y + (size_t) tb * ORE_FB * ystride + r + i;
                for (int f = 0; f < valid; ++f) yr[(size_t) f * ystride] = o[i][f];
            }
        }
    }
}

// signed * signed through the unsigned * signed instruction: |w| times x with
// w's sign.
ORE_AVX512
static void gemm_q80_avx512(const uint8_t * w, int n_in, int r0, int r1, const ore_qact * x, float * y,
                            size_t ystride) {
    const int     nb   = n_in / 32;
    const size_t  rb   = (size_t) nb * ORE_Q80_BYTES;
    const size_t  n4   = (size_t) n_in / 4;
    const __m512i zero = _mm512_setzero_si512();
    for (int r = r0; r < r1; r += 8) {
        const int       nr = ORE_MIN(8, r1 - r);
        const uint8_t * wr[8];
        for (int i = 0; i < 8; ++i) wr[i] = w + (size_t) (r + ORE_MIN(i, nr - 1)) * rb;
        for (int tb = 0; tb < x->ntb; ++tb) {
            const int8_t * A = x->q + (size_t) tb * n4 * 64;
            const float *  D = x->d + (size_t) tb * nb * ORE_FB;
            __m512         s0 = _mm512_setzero_ps(), s1 = s0, s2 = s0, s3 = s0, s4 = s0, s5 = s0, s6 = s0, s7 = s0;
            for (int b = 0; b < nb; ++b) {
                const size_t ko = (size_t) b * ORE_Q80_BYTES;
                const uint8_t * k0 = wr[0] + ko;
                const uint8_t * k1 = wr[1] + ko;
                const uint8_t * k2 = wr[2] + ko;
                const uint8_t * k3 = wr[3] + ko;
                const uint8_t * k4 = wr[4] + ko;
                const uint8_t * k5 = wr[5] + ko;
                const uint8_t * k6 = wr[6] + ko;
                const uint8_t * k7 = wr[7] + ko;
                __m512i a0 = zero, a1 = zero, a2 = zero, a3 = zero, a4 = zero, a5 = zero, a6 = zero, a7 = zero;
                for (int c = 0; c < 8; ++c) {
                    const __m512i xv = _mm512_loadu_si512((const void *) (A + ((size_t) b * 8 + c) * 64));
                    uint32_t      v;
                    __m512i       wb;
                    memcpy(&v, k0 + 2 + 4 * c, 4);
                    wb = _mm512_set1_epi32((int) v);
                    a0 = _mm512_dpbusd_epi32(a0, _mm512_abs_epi8(wb),
                                             _mm512_mask_sub_epi8(xv, _mm512_movepi8_mask(wb), zero, xv));
                    memcpy(&v, k1 + 2 + 4 * c, 4);
                    wb = _mm512_set1_epi32((int) v);
                    a1 = _mm512_dpbusd_epi32(a1, _mm512_abs_epi8(wb),
                                             _mm512_mask_sub_epi8(xv, _mm512_movepi8_mask(wb), zero, xv));
                    memcpy(&v, k2 + 2 + 4 * c, 4);
                    wb = _mm512_set1_epi32((int) v);
                    a2 = _mm512_dpbusd_epi32(a2, _mm512_abs_epi8(wb),
                                             _mm512_mask_sub_epi8(xv, _mm512_movepi8_mask(wb), zero, xv));
                    memcpy(&v, k3 + 2 + 4 * c, 4);
                    wb = _mm512_set1_epi32((int) v);
                    a3 = _mm512_dpbusd_epi32(a3, _mm512_abs_epi8(wb),
                                             _mm512_mask_sub_epi8(xv, _mm512_movepi8_mask(wb), zero, xv));
                    memcpy(&v, k4 + 2 + 4 * c, 4);
                    wb = _mm512_set1_epi32((int) v);
                    a4 = _mm512_dpbusd_epi32(a4, _mm512_abs_epi8(wb),
                                             _mm512_mask_sub_epi8(xv, _mm512_movepi8_mask(wb), zero, xv));
                    memcpy(&v, k5 + 2 + 4 * c, 4);
                    wb = _mm512_set1_epi32((int) v);
                    a5 = _mm512_dpbusd_epi32(a5, _mm512_abs_epi8(wb),
                                             _mm512_mask_sub_epi8(xv, _mm512_movepi8_mask(wb), zero, xv));
                    memcpy(&v, k6 + 2 + 4 * c, 4);
                    wb = _mm512_set1_epi32((int) v);
                    a6 = _mm512_dpbusd_epi32(a6, _mm512_abs_epi8(wb),
                                             _mm512_mask_sub_epi8(xv, _mm512_movepi8_mask(wb), zero, xv));
                    memcpy(&v, k7 + 2 + 4 * c, 4);
                    wb = _mm512_set1_epi32((int) v);
                    a7 = _mm512_dpbusd_epi32(a7, _mm512_abs_epi8(wb),
                                             _mm512_mask_sub_epi8(xv, _mm512_movepi8_mask(wb), zero, xv));
                }
                const __m512 dx = _mm512_loadu_ps(D + (size_t) b * ORE_FB);
                s0 = _mm512_fmadd_ps(_mm512_cvtepi32_ps(a0),
                                     _mm512_mul_ps(dx, _mm512_set1_ps(ore_f16_to_f32(ore_rd16(k0)))), s0);
                s1 = _mm512_fmadd_ps(_mm512_cvtepi32_ps(a1),
                                     _mm512_mul_ps(dx, _mm512_set1_ps(ore_f16_to_f32(ore_rd16(k1)))), s1);
                s2 = _mm512_fmadd_ps(_mm512_cvtepi32_ps(a2),
                                     _mm512_mul_ps(dx, _mm512_set1_ps(ore_f16_to_f32(ore_rd16(k2)))), s2);
                s3 = _mm512_fmadd_ps(_mm512_cvtepi32_ps(a3),
                                     _mm512_mul_ps(dx, _mm512_set1_ps(ore_f16_to_f32(ore_rd16(k3)))), s3);
                s4 = _mm512_fmadd_ps(_mm512_cvtepi32_ps(a4),
                                     _mm512_mul_ps(dx, _mm512_set1_ps(ore_f16_to_f32(ore_rd16(k4)))), s4);
                s5 = _mm512_fmadd_ps(_mm512_cvtepi32_ps(a5),
                                     _mm512_mul_ps(dx, _mm512_set1_ps(ore_f16_to_f32(ore_rd16(k5)))), s5);
                s6 = _mm512_fmadd_ps(_mm512_cvtepi32_ps(a6),
                                     _mm512_mul_ps(dx, _mm512_set1_ps(ore_f16_to_f32(ore_rd16(k6)))), s6);
                s7 = _mm512_fmadd_ps(_mm512_cvtepi32_ps(a7),
                                     _mm512_mul_ps(dx, _mm512_set1_ps(ore_f16_to_f32(ore_rd16(k7)))), s7);
            }
            float o[8][16];
            _mm512_storeu_ps(o[0], s0);
            _mm512_storeu_ps(o[1], s1);
            _mm512_storeu_ps(o[2], s2);
            _mm512_storeu_ps(o[3], s3);
            _mm512_storeu_ps(o[4], s4);
            _mm512_storeu_ps(o[5], s5);
            _mm512_storeu_ps(o[6], s6);
            _mm512_storeu_ps(o[7], s7);
            const int valid = ORE_MIN(ORE_FB, x->rows - tb * ORE_FB);
            for (int i = 0; i < nr; ++i) {
                float * yr = y + (size_t) tb * ORE_FB * ystride + r + i;
                for (int f = 0; f < valid; ++f) yr[(size_t) f * ystride] = o[i][f];
            }
        }
    }
}

// Six weight rows against a block of 16 frames in one register each.
ORE_AVX512
static void gemm_f32_avx512(const void * w, int w_is_f16, size_t wstride, int n_in, int r0, int r1, const float * xp,
                            int rows, float * y, size_t ystride, float * scratch) {
    const int ntb = ore_frame_blocks(rows);
    for (int r = r0; r < r1; r += 6) {
        const int     nr = ORE_MIN(6, r1 - r);
        const float * wr[6];
        for (int i = 0; i < 6; ++i) {
            const int ri = r + ORE_MIN(i, nr - 1);
            if (w_is_f16) {
                const uint16_t * hw  = (const uint16_t *) w + (size_t) ri * wstride;
                float *          dst = scratch + (size_t) i * n_in;
                int              k   = 0;
                for (; k + 8 <= n_in; k += 8) {
                    _mm256_storeu_ps(dst + k, _mm256_cvtph_ps(_mm_loadu_si128((const __m128i *) (hw + k))));
                }
                for (; k < n_in; ++k) dst[k] = ore_f16_to_f32(hw[k]);
                wr[i] = dst;
            } else {
                wr[i] = (const float *) w + (size_t) ri * wstride;
            }
        }
        const float * w0 = wr[0], *w1 = wr[1], *w2 = wr[2], *w3 = wr[3], *w4 = wr[4], *w5 = wr[5];
        for (int tb = 0; tb < ntb; ++tb) {
            const float * xb = xp + (size_t) tb * n_in * ORE_FB;
            __m512        c0 = _mm512_setzero_ps(), c1 = c0, c2 = c0, c3 = c0, c4 = c0, c5 = c0;
            for (int k = 0; k < n_in; ++k) {
                const __m512 xk = _mm512_loadu_ps(xb + (size_t) k * ORE_FB);
                c0 = _mm512_fmadd_ps(_mm512_set1_ps(w0[k]), xk, c0);
                c1 = _mm512_fmadd_ps(_mm512_set1_ps(w1[k]), xk, c1);
                c2 = _mm512_fmadd_ps(_mm512_set1_ps(w2[k]), xk, c2);
                c3 = _mm512_fmadd_ps(_mm512_set1_ps(w3[k]), xk, c3);
                c4 = _mm512_fmadd_ps(_mm512_set1_ps(w4[k]), xk, c4);
                c5 = _mm512_fmadd_ps(_mm512_set1_ps(w5[k]), xk, c5);
            }
            float o[6][16];
            _mm512_storeu_ps(o[0], c0);
            _mm512_storeu_ps(o[1], c1);
            _mm512_storeu_ps(o[2], c2);
            _mm512_storeu_ps(o[3], c3);
            _mm512_storeu_ps(o[4], c4);
            _mm512_storeu_ps(o[5], c5);
            const int valid = ORE_MIN(ORE_FB, rows - tb * ORE_FB);
            for (int i = 0; i < nr; ++i) {
                float * yr = y + (size_t) tb * ORE_FB * ystride + r + i;
                for (int f = 0; f < valid; ++f) yr[(size_t) f * ystride] = o[i][f];
            }
        }
    }
}

ORE_AVX512
static void gemv_q80_nvec_avx512(const uint8_t * w, int rows, int cols, int n_vec, const int8_t * const * xq,
                                 const float * const * xd, float * const * y) {
    if (n_vec <= 0 || rows <= 0) return;
    if (n_vec == 1) {
        gemv_q80_avx2(w, rows, cols, xq[0], xd[0], y[0]);
        return;
    }
    const int     nb      = cols / ORE_Q80_BLOCK;
    const size_t  rstride = (size_t) nb * ORE_Q80_BYTES;
    const __m256i zero256 = _mm256_setzero_si256();
    for (int v0 = 0; v0 < n_vec; v0 += 4) {
        const int nv = ORE_MIN(4, n_vec - v0);
        if (nv == 1) {
            gemv_q80_avx2(w, rows, cols, xq[v0], xd[v0], y[v0]);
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
            __m128          acc0 = _mm_setzero_ps();
            __m128          acc1 = _mm_setzero_ps();
            __m128          acc2 = _mm_setzero_ps();
            __m128          acc3 = _mm_setzero_ps();
            for (int b = 0; b < nb; ++b) {
                const size_t  xo  = (size_t) b * 32;
                const size_t  bo  = (size_t) b * ORE_Q80_BYTES;
                const __m256i xv0 = _mm256_loadu_si256((const __m256i *) (xq0 + xo));
                const __m256i xv1 = _mm256_loadu_si256((const __m256i *) (xq1 + xo));
                const __m256i xv2 = _mm256_loadu_si256((const __m256i *) (xq2 + xo));
                const __m256i xv3 = _mm256_loadu_si256((const __m256i *) (xq3 + xo));
                const __m128  dx4 = _mm_set_ps(xd3[b], xd2[b], xd1[b], xd0[b]);
#define ORE_AVX512_Q80_ROW4(W, ACC)                                                                           \
    do {                                                                                                      \
        const uint8_t * blk   = (W) + bo;                                                                     \
        const float     dw    = ore_f16_to_f32(ore_rd16(blk));                                                \
        const __m256i   wv    = _mm256_loadu_si256((const __m256i *) (blk + 2));                              \
        const __m256i   aw    = _mm256_abs_epi8(wv);                                                          \
        const __mmask32 wneg  = _mm256_movepi8_mask(wv);                                                      \
        const __m256i   p0    = _mm256_dpbusd_epi32(zero256, aw, _mm256_mask_sub_epi8(xv0, wneg, zero256, xv0)); \
        const __m256i   p1    = _mm256_dpbusd_epi32(zero256, aw, _mm256_mask_sub_epi8(xv1, wneg, zero256, xv1)); \
        const __m256i   p2    = _mm256_dpbusd_epi32(zero256, aw, _mm256_mask_sub_epi8(xv2, wneg, zero256, xv2)); \
        const __m256i   p3    = _mm256_dpbusd_epi32(zero256, aw, _mm256_mask_sub_epi8(xv3, wneg, zero256, xv3)); \
        const __m256i   p01   = _mm256_hadd_epi32(p0, p1);                                                    \
        const __m256i   p23   = _mm256_hadd_epi32(p2, p3);                                                    \
        const __m256i   s0123 = _mm256_hadd_epi32(p01, p23);                                                  \
        const __m128i   s4    = _mm_add_epi32(_mm256_castsi256_si128(s0123), _mm256_extracti128_si256(s0123, 1)); \
        const __m128    d4    = _mm_mul_ps(_mm_set1_ps(dw), dx4);                                             \
        (ACC)                 = _mm_fmadd_ps(d4, _mm_cvtepi32_ps(s4), (ACC));                                 \
    } while (0)
                ORE_AVX512_Q80_ROW4(w0, acc0);
                ORE_AVX512_Q80_ROW4(w1, acc1);
                ORE_AVX512_Q80_ROW4(w2, acc2);
                ORE_AVX512_Q80_ROW4(w3, acc3);
#undef ORE_AVX512_Q80_ROW4
            }
            float o[4][4];
            _mm_storeu_ps(o[0], acc0);
            _mm_storeu_ps(o[1], acc1);
            _mm_storeu_ps(o[2], acc2);
            _mm_storeu_ps(o[3], acc3);
            for (int i = 0; i < nr; ++i) {
                y0[r + i] = o[i][0];
                y1[r + i] = o[i][1];
                if (y2) y2[r + i] = o[i][2];
                if (y3) y3[r + i] = o[i][3];
            }
        }
    }
}

#if ORE_DESKTOP_X86
ORE_NOINLINE ORE_AVX512
static void q8_8x16_avx512(int nr, int k4, const uint32_t * const a[8], const int8_t * bp, const float * as,
                           const float * bs, const int32_t * bsum, float * c, int lc, int fresh) {
    __m512i c0 = _mm512_setzero_si512(), c1 = c0, c2 = c0, c3 = c0;
    __m512i c4 = c0, c5 = c0, c6 = c0, c7 = c0;
    const uint32_t * a0 = a[0], *a1 = a[1], *a2 = a[2], *a3 = a[3];
    const uint32_t * a4 = a[4], *a5 = a[5], *a6 = a[6], *a7 = a[7];
    for (int l = 0; l < k4; ++l) {
        const __m512i bv = _mm512_loadu_si512((const void *) (bp + (size_t) l * 64));
        c0 = _mm512_dpbusd_epi32(c0, _mm512_set1_epi32((int) a0[l]), bv);
        c1 = _mm512_dpbusd_epi32(c1, _mm512_set1_epi32((int) a1[l]), bv);
        c2 = _mm512_dpbusd_epi32(c2, _mm512_set1_epi32((int) a2[l]), bv);
        c3 = _mm512_dpbusd_epi32(c3, _mm512_set1_epi32((int) a3[l]), bv);
        c4 = _mm512_dpbusd_epi32(c4, _mm512_set1_epi32((int) a4[l]), bv);
        c5 = _mm512_dpbusd_epi32(c5, _mm512_set1_epi32((int) a5[l]), bv);
        c6 = _mm512_dpbusd_epi32(c6, _mm512_set1_epi32((int) a6[l]), bv);
        c7 = _mm512_dpbusd_epi32(c7, _mm512_set1_epi32((int) a7[l]), bv);
    }
    const __m512i off = _mm512_slli_epi32(_mm512_loadu_si512((const void *) bsum), 7);
    const __m512  vbs = _mm512_loadu_ps(bs);
#define ORE_Q8512_STORE(ROW, CV)                                                                         \
    do {                                                                                                 \
        const __m512 sc  = _mm512_mul_ps(_mm512_set1_ps(as[ROW]), vbs);                                  \
        const __m512 v   = _mm512_mul_ps(_mm512_cvtepi32_ps(_mm512_sub_epi32((CV), off)), sc);           \
        float *      dst = c + (size_t) (ROW) * (size_t) lc;                                             \
        if (fresh) _mm512_storeu_ps(dst, v);                                                             \
        else _mm512_storeu_ps(dst, _mm512_add_ps(_mm512_loadu_ps(dst), v));                              \
    } while (0)
    ORE_Q8512_STORE(0, c0);
    if (nr > 1) ORE_Q8512_STORE(1, c1);
    if (nr > 2) ORE_Q8512_STORE(2, c2);
    if (nr > 3) ORE_Q8512_STORE(3, c3);
    if (nr > 4) ORE_Q8512_STORE(4, c4);
    if (nr > 5) ORE_Q8512_STORE(5, c5);
    if (nr > 6) ORE_Q8512_STORE(6, c6);
    if (nr > 7) ORE_Q8512_STORE(7, c7);
#undef ORE_Q8512_STORE
}

ORE_AVX512
static void q8_gemm_avx512(int m, int n, int k, const float * a, int la, const int8_t * bq, const float * bscale,
                           const int32_t * bsum, float * c, int lc, int fresh, uint8_t * aq_buf, float * ascale_buf) {
    if (m <= 0 || n <= 0 || k <= 0) return;
    q8_quantize_rows_u8_avx2(a, la, m, k, aq_buf, ascale_buf);
    const int k4 = k / 4;
    for (int mc = 0; mc < m; mc += 32) {
        const int m_end = ORE_MIN(mc + 32, m);
        for (int j0 = 0; j0 < n; j0 += 16) {
            const int8_t * bp = bq + (size_t) (j0 / 16) * (size_t) k4 * 64u;
            for (int i0 = mc; i0 < m_end; i0 += 8) {
                const int        nr = ORE_MIN(8, m_end - i0);
                const uint32_t * ap[8];
                for (int r = 0; r < 8; ++r) {
                    ap[r] = (const uint32_t *) (aq_buf + (size_t) (i0 + ORE_MIN(r, nr - 1)) * (size_t) k);
                }
                q8_8x16_avx512(nr, k4, ap, bp, ascale_buf + i0, bscale + j0, bsum + j0,
                               c + (size_t) i0 * (size_t) lc + j0, lc, fresh);
            }
        }
    }
}

ORE_AVX512
static void gemm_q3k_avx512(const uint8_t * w, int n_in, int r0, int r1, const ore_qact * x, float * y,
                            size_t ystride) {
    const int nb = n_in / 256;
    if (nb > ORE_Q4K_MAX_BLOCKS || !x->q3s) {
        ore_gemm_q3k_generic(w, n_in, r0, r1, x, y, ystride);
        return;
    }
    const size_t  rb     = (size_t) nb * ORE_Q3K_BYTES;
    const size_t  n4     = (size_t) n_in / 4;
    const __m512i ones16 = _mm512_set1_epi16(1);
    uint8_t       qbuf[8][ORE_Q4K_MAX_COLS];
    int16_t       scbuf[8][ORE_Q4K_MAX_BLOCKS * 16];
    float         dbuf[8][ORE_Q4K_MAX_BLOCKS];
    for (int r = r0; r < r1; r += 8) {
        const int        nr = ORE_MIN(8, r1 - r);
        const uint32_t * qr[8];
        for (int i = 0; i < 8; ++i) {
            const int ri = r + ORE_MIN(i, nr - 1);
            q3k_unpack_row_avx2(w + (size_t) ri * rb, nb, qbuf[i], scbuf[i], dbuf[i]);
            qr[i] = (const uint32_t *) qbuf[i];
        }
        const uint32_t * q0 = qr[0], *q1 = qr[1], *q2 = qr[2], *q3 = qr[3];
        const uint32_t * q4 = qr[4], *q5 = qr[5], *q6 = qr[6], *q7 = qr[7];
        for (int tb = 0; tb < x->ntb; ++tb) {
            const int       valid = ORE_MIN(ORE_FB, x->rows - tb * ORE_FB);
            const int8_t *  A     = x->q + (size_t) tb * n4 * 64;
            const float *   D     = x->d + (size_t) tb * nb * ORE_FB;
            const int16_t * SX    = x->q3s + (size_t) tb * (size_t) nb * 16 * 32;
            __m512          s0 = _mm512_setzero_ps(), s1 = s0, s2 = s0, s3 = s0;
            __m512          s4 = s0, s5 = s0, s6 = s0, s7 = s0;
            for (int b = 0; b < nb; ++b) {
                __m512i S0 = _mm512_setzero_si512(), S1 = S0, S2 = S0, S3 = S0;
                __m512i S4 = S0, S5 = S0, S6 = S0, S7 = S0;
                for (int g = 0; g < 16; ++g) {
                    const int      c0 = b * 64 + g * 4;
                    const int8_t * Ag = A + (size_t) c0 * 64;
                    __m512i        a0 = _mm512_setzero_si512(), a1 = a0, a2 = a0, a3 = a0;
                    __m512i        a4 = a0, a5 = a0, a6 = a0, a7 = a0;
                    for (int c = 0; c < 4; ++c) {
                        const __m512i xv = _mm512_loadu_si512((const void *) (Ag + c * 64));
                        a0 = _mm512_dpbusd_epi32(a0, _mm512_set1_epi32((int) q0[c0 + c]), xv);
                        a1 = _mm512_dpbusd_epi32(a1, _mm512_set1_epi32((int) q1[c0 + c]), xv);
                        a2 = _mm512_dpbusd_epi32(a2, _mm512_set1_epi32((int) q2[c0 + c]), xv);
                        a3 = _mm512_dpbusd_epi32(a3, _mm512_set1_epi32((int) q3[c0 + c]), xv);
                        a4 = _mm512_dpbusd_epi32(a4, _mm512_set1_epi32((int) q4[c0 + c]), xv);
                        a5 = _mm512_dpbusd_epi32(a5, _mm512_set1_epi32((int) q5[c0 + c]), xv);
                        a6 = _mm512_dpbusd_epi32(a6, _mm512_set1_epi32((int) q6[c0 + c]), xv);
                        a7 = _mm512_dpbusd_epi32(a7, _mm512_set1_epi32((int) q7[c0 + c]), xv);
                    }
                    const __m512i sx = _mm512_madd_epi16(
                        _mm512_loadu_si512((const void *) (SX + (size_t) (b * 16 + g) * 32)), ones16);
                    S0 = _mm512_add_epi32(S0, _mm512_mullo_epi32(_mm512_sub_epi32(a0, sx), _mm512_set1_epi32((int) scbuf[0][b * 16 + g])));
                    S1 = _mm512_add_epi32(S1, _mm512_mullo_epi32(_mm512_sub_epi32(a1, sx), _mm512_set1_epi32((int) scbuf[1][b * 16 + g])));
                    S2 = _mm512_add_epi32(S2, _mm512_mullo_epi32(_mm512_sub_epi32(a2, sx), _mm512_set1_epi32((int) scbuf[2][b * 16 + g])));
                    S3 = _mm512_add_epi32(S3, _mm512_mullo_epi32(_mm512_sub_epi32(a3, sx), _mm512_set1_epi32((int) scbuf[3][b * 16 + g])));
                    S4 = _mm512_add_epi32(S4, _mm512_mullo_epi32(_mm512_sub_epi32(a4, sx), _mm512_set1_epi32((int) scbuf[4][b * 16 + g])));
                    S5 = _mm512_add_epi32(S5, _mm512_mullo_epi32(_mm512_sub_epi32(a5, sx), _mm512_set1_epi32((int) scbuf[5][b * 16 + g])));
                    S6 = _mm512_add_epi32(S6, _mm512_mullo_epi32(_mm512_sub_epi32(a6, sx), _mm512_set1_epi32((int) scbuf[6][b * 16 + g])));
                    S7 = _mm512_add_epi32(S7, _mm512_mullo_epi32(_mm512_sub_epi32(a7, sx), _mm512_set1_epi32((int) scbuf[7][b * 16 + g])));
                }
                const __m512 dx = _mm512_loadu_ps(D + (size_t) b * ORE_FB);
                s0 = _mm512_fmadd_ps(_mm512_cvtepi32_ps(S0), _mm512_mul_ps(dx, _mm512_set1_ps(dbuf[0][b])), s0);
                s1 = _mm512_fmadd_ps(_mm512_cvtepi32_ps(S1), _mm512_mul_ps(dx, _mm512_set1_ps(dbuf[1][b])), s1);
                s2 = _mm512_fmadd_ps(_mm512_cvtepi32_ps(S2), _mm512_mul_ps(dx, _mm512_set1_ps(dbuf[2][b])), s2);
                s3 = _mm512_fmadd_ps(_mm512_cvtepi32_ps(S3), _mm512_mul_ps(dx, _mm512_set1_ps(dbuf[3][b])), s3);
                s4 = _mm512_fmadd_ps(_mm512_cvtepi32_ps(S4), _mm512_mul_ps(dx, _mm512_set1_ps(dbuf[4][b])), s4);
                s5 = _mm512_fmadd_ps(_mm512_cvtepi32_ps(S5), _mm512_mul_ps(dx, _mm512_set1_ps(dbuf[5][b])), s5);
                s6 = _mm512_fmadd_ps(_mm512_cvtepi32_ps(S6), _mm512_mul_ps(dx, _mm512_set1_ps(dbuf[6][b])), s6);
                s7 = _mm512_fmadd_ps(_mm512_cvtepi32_ps(S7), _mm512_mul_ps(dx, _mm512_set1_ps(dbuf[7][b])), s7);
            }
            float o[8][16];
            _mm512_storeu_ps(o[0], s0);
            _mm512_storeu_ps(o[1], s1);
            _mm512_storeu_ps(o[2], s2);
            _mm512_storeu_ps(o[3], s3);
            _mm512_storeu_ps(o[4], s4);
            _mm512_storeu_ps(o[5], s5);
            _mm512_storeu_ps(o[6], s6);
            _mm512_storeu_ps(o[7], s7);
            for (int i = 0; i < nr; ++i) {
                float * yr = y + (size_t) tb * ORE_FB * ystride + r + i;
                for (int f = 0; f < valid; ++f) yr[(size_t) f * ystride] = o[i][f];
            }
        }
    }
}

ORE_AVX512
static void gemv_q80_avx512(const uint8_t * w, int rows, int cols, const int8_t * xq, const float * xd, float * y) {
    const int     nb      = cols / ORE_Q80_BLOCK;
    const size_t  rstride = (size_t) nb * ORE_Q80_BYTES;
    const __m256i zero    = _mm256_setzero_si256();
    for (int r = 0; r < rows; r += 4) {
        const int       nr  = ORE_MIN(4, rows - r);
        const uint8_t * w0  = w + (size_t) r * rstride;
        const uint8_t * w1  = w + (size_t) (r + ORE_MIN(1, nr - 1)) * rstride;
        const uint8_t * w2  = w + (size_t) (r + ORE_MIN(2, nr - 1)) * rstride;
        const uint8_t * w3  = w + (size_t) (r + ORE_MIN(3, nr - 1)) * rstride;
        __m128          acc = _mm_setzero_ps();
        for (int b = 0; b < nb; ++b) {
            const __m256i   xv = _mm256_loadu_si256((const __m256i *) (xq + (size_t) b * 32));
            const size_t    bo = (size_t) b * ORE_Q80_BYTES;
            const uint8_t * b0 = w0 + bo, *b1 = w1 + bo, *b2 = w2 + bo, *b3 = w3 + bo;
            const __m256i   v0 = _mm256_loadu_si256((const __m256i *) (b0 + 2));
            const __m256i   v1 = _mm256_loadu_si256((const __m256i *) (b1 + 2));
            const __m256i   v2 = _mm256_loadu_si256((const __m256i *) (b2 + 2));
            const __m256i   v3 = _mm256_loadu_si256((const __m256i *) (b3 + 2));
            const __m256i   p0 = _mm256_dpbusd_epi32(zero, _mm256_abs_epi8(v0), _mm256_sign_epi8(xv, v0));
            const __m256i   p1 = _mm256_dpbusd_epi32(zero, _mm256_abs_epi8(v1), _mm256_sign_epi8(xv, v1));
            const __m256i   p2 = _mm256_dpbusd_epi32(zero, _mm256_abs_epi8(v2), _mm256_sign_epi8(xv, v2));
            const __m256i   p3 = _mm256_dpbusd_epi32(zero, _mm256_abs_epi8(v3), _mm256_sign_epi8(xv, v3));
            const __m256i   h01   = _mm256_hadd_epi32(p0, p1);
            const __m256i   h23   = _mm256_hadd_epi32(p2, p3);
            const __m256i   h0123 = _mm256_hadd_epi32(h01, h23);
            const __m128i   s4    = _mm_add_epi32(_mm256_castsi256_si128(h0123), _mm256_extracti128_si256(h0123, 1));
            const __m128i   hf    = _mm_setr_epi16((short) ore_rd16(b0), (short) ore_rd16(b1),
                                                   (short) ore_rd16(b2), (short) ore_rd16(b3), 0, 0, 0, 0);
            const __m128    dw    = _mm_mul_ps(_mm_cvtph_ps(hf), _mm_set1_ps(xd[b]));
            acc                   = _mm_fmadd_ps(dw, _mm_cvtepi32_ps(s4), acc);
        }
        float out[4];
        _mm_storeu_ps(out, acc);
        y[r] = out[0];
        if (nr > 1) y[r + 1] = out[1];
        if (nr > 2) y[r + 2] = out[2];
        if (nr > 3) y[r + 3] = out[3];
    }
}

ORE_AVX512
static void gemv_q6k_avx512(const uint8_t * w, int r0, int r1, int n_in, const int8_t * xq, const float * xd, float * y) {
    const int nb = n_in / ORE_Q6K_BLOCK;
    if (nb > ORE_Q4K_MAX_BLOCKS) {
        ore_gemv_q6k_generic(w, r0, r1, n_in, xq, xd, y);
        return;
    }
    const size_t  rstride = (size_t) nb * ORE_Q6K_BYTES;
    const __m256i m0f     = _mm256_set1_epi8(0x0f);
    const __m256i m03     = _mm256_set1_epi8(0x03);
    const __m256i ones8   = _mm256_set1_epi8(1);
    const __m256i zero    = _mm256_setzero_si256();
    int32_t       sx32[ORE_Q4K_MAX_BLOCKS * 16];
    for (int i = 0; i < nb * 8; ++i) {
        const __m256i xv  = _mm256_loadu_si256((const __m256i *) (xq + (size_t) i * 32));
        const __m256i p32 = _mm256_dpbusd_epi32(zero, ones8, xv);
        __m128i       lo  = _mm256_castsi256_si128(p32);
        __m128i       hi  = _mm256_extracti128_si256(p32, 1);
        lo                = _mm_add_epi32(lo, _mm_srli_si128(lo, 8));
        lo                = _mm_add_epi32(lo, _mm_srli_si128(lo, 4));
        hi                = _mm_add_epi32(hi, _mm_srli_si128(hi, 8));
        hi                = _mm_add_epi32(hi, _mm_srli_si128(hi, 4));
        sx32[2 * i]       = _mm_cvtsi128_si32(lo) * 32;
        sx32[2 * i + 1]   = _mm_cvtsi128_si32(hi) * 32;
    }
    for (int r = r0; r < r1; r += 4) {
        const int       nr  = ORE_MIN(4, r1 - r);
        const uint8_t * w0  = w + (size_t) r * rstride;
        const uint8_t * w1  = w + (size_t) (r + ORE_MIN(1, nr - 1)) * rstride;
        const uint8_t * w2  = w + (size_t) (r + ORE_MIN(2, nr - 1)) * rstride;
        const uint8_t * w3  = w + (size_t) (r + ORE_MIN(3, nr - 1)) * rstride;
        __m128          acc = _mm_setzero_ps();
        for (int kb = 0; kb < nb; ++kb) {
            const size_t    bo  = (size_t) kb * ORE_Q6K_BYTES;
            const uint8_t * b0  = w0 + bo, *b1 = w1 + bo, *b2 = w2 + bo, *b3 = w3 + bo;
            const __m128i   hf  = _mm_setr_epi16((short) ore_rd16(b0 + 208), (short) ore_rd16(b1 + 208),
                                                 (short) ore_rd16(b2 + 208), (short) ore_rd16(b3 + 208), 0, 0, 0, 0);
            const __m128    vd  = _mm_cvtph_ps(hf);
            const int8_t *  s0  = (const int8_t *) (b0 + 192);
            const int8_t *  s1  = (const int8_t *) (b1 + 192);
            const int8_t *  s2  = (const int8_t *) (b2 + 192);
            const int8_t *  s3  = (const int8_t *) (b3 + 192);
            const float *   xdp = xd + (size_t) kb * 8;
            for (int g = 0; g < 8; ++g) {
                const __m256i xv = _mm256_loadu_si256((const __m256i *) (xq + ((size_t) kb * 8 + g) * 32));
                const __m256i p0 = _mm256_dpbusd_epi32(zero, q6k_unpack_g_u6(b0, g, m0f, m03), xv);
                const __m256i p1 = _mm256_dpbusd_epi32(zero, q6k_unpack_g_u6(b1, g, m0f, m03), xv);
                const __m256i p2 = _mm256_dpbusd_epi32(zero, q6k_unpack_g_u6(b2, g, m0f, m03), xv);
                const __m256i p3 = _mm256_dpbusd_epi32(zero, q6k_unpack_g_u6(b3, g, m0f, m03), xv);
                const __m256i h01   = _mm256_hadd_epi32(p0, p1);
                const __m256i h23   = _mm256_hadd_epi32(p2, p3);
                const __m256i h0123 = _mm256_hadd_epi32(h01, h23);
                const __m128i lo4   = _mm_sub_epi32(_mm256_castsi256_si128(h0123),
                                                    _mm_set1_epi32(sx32[kb * 16 + 2 * g]));
                const __m128i hi4   = _mm_sub_epi32(_mm256_extracti128_si256(h0123, 1),
                                                    _mm_set1_epi32(sx32[kb * 16 + 2 * g + 1]));
                const __m128i sc_lo = _mm_setr_epi32(s0[2 * g], s1[2 * g], s2[2 * g], s3[2 * g]);
                const __m128i sc_hi = _mm_setr_epi32(s0[2 * g + 1], s1[2 * g + 1], s2[2 * g + 1], s3[2 * g + 1]);
                const __m128i dot4  = _mm_add_epi32(_mm_mullo_epi32(sc_lo, lo4), _mm_mullo_epi32(sc_hi, hi4));
                acc                 = _mm_add_ps(acc, _mm_mul_ps(_mm_mul_ps(vd, _mm_set1_ps(xdp[g])),
                                                                 _mm_cvtepi32_ps(dot4)));
            }
        }
        float out[4];
        _mm_storeu_ps(out, acc);
        y[r] = out[0];
        if (nr > 1) y[r + 1] = out[1];
        if (nr > 2) y[r + 2] = out[2];
        if (nr > 3) y[r + 3] = out[3];
    }
}

const ore_kernels ore_kernels_avx512 = {
    "avx512",
    quantize_q8k_avx2,
    quantize_q80_avx2,
    gemm_q4k_avx512,
    gemm_q80_avx512,
    gemm_f32_avx512,
    layer_norm_avx2,
    silu_avx2,
    glu_avx2,
    softmax_avx2,
    log_sum_exp_avx2,
    dwconv_bn_silu_avx2,
    dwconv_bias_avx2,
    gemv_f32_avx2,
    gemv_q80_avx512,
    gemv_q80_nvec_avx512,
    q3k_to_q80_avx2,
    gemm_q3k_avx512,
    gemv_q3k_avx2,
    gemv_q4k_avx2,
    sigmoid_avx2,
    rms_norm_avx2,
    dwconv_bias_rows_avx2,
    dwconv_bn_silu_rows_avx2,
    attend_f32_avx2,
    pack16_avx2,
    gemv_q6k_avx512,
    gemm_q6k_avx2,
    sgemm_nn_avx2,
    q8_pack_b_avx2,
    q8_gemm_avx512,
    lstm_gates_avx2,
    tanh_bias_avx2,
    silu_mul_avx2,
    add_scaled_avx2,
    rope_neox_avx2,
    argmax_f32_avx2,
    conv_epilogue_avx2,
    fddt_proj4_avx2,
    lora_down_avx2,
    lora_up_add_avx2,
};

// The same table with the 256-bit float product, for processors that run a
// 512-bit instruction as two 256-bit halves (AMD's Zen 4). The 512-bit float
// kernel gains nothing there, and as MSVC compiles it, it is slower: 33
// against 43 billion multiply-adds a second on an EPYC 9V74.
const ore_kernels ore_kernels_avx512_f256 = {
    "avx512+avx2",
    quantize_q8k_avx2,
    quantize_q80_avx2,
    gemm_q4k_avx512,
    gemm_q80_avx512,
    gemm_f32_avx2,
    layer_norm_avx2,
    silu_avx2,
    glu_avx2,
    softmax_avx2,
    log_sum_exp_avx2,
    dwconv_bn_silu_avx2,
    dwconv_bias_avx2,
    gemv_f32_avx2,
    gemv_q80_avx512,
    gemv_q80_nvec_avx512,
    q3k_to_q80_avx2,
    gemm_q3k_avx512,
    gemv_q3k_avx2,
    gemv_q4k_avx2,
    sigmoid_avx2,
    rms_norm_avx2,
    dwconv_bias_rows_avx2,
    dwconv_bn_silu_rows_avx2,
    attend_f32_avx2,
    pack16_avx2,
    gemv_q6k_avx512,
    gemm_q6k_avx2,
    sgemm_nn_avx2,
    q8_pack_b_avx2,
    q8_gemm_avx512,
    lstm_gates_avx2,
    tanh_bias_avx2,
    silu_mul_avx2,
    add_scaled_avx2,
    rope_neox_avx2,
    argmax_f32_avx2,
    conv_epilogue_avx2,
    fddt_proj4_avx2,
    lora_down_avx2,
    lora_up_add_avx2,
};
#else  // ORE_DESKTOP_X86
const ore_kernels ore_kernels_avx512 = {
    "avx512",
    quantize_q8k_avx2,
    quantize_q80_avx2,
    gemm_q4k_avx512,
    gemm_q80_avx512,
    gemm_f32_avx512,
    layer_norm_avx2,
    silu_avx2,
    glu_avx2,
    softmax_avx2,
    log_sum_exp_avx2,
    dwconv_bn_silu_avx2,
    dwconv_bias_avx2,
    gemv_f32_avx2,
    gemv_q80_avx2,
    gemv_q80_nvec_avx512,
    q3k_to_q80_avx2,
    gemm_q3k_avx2,
    gemv_q3k_avx2,
    gemv_q4k_avx2,
    sigmoid_avx2,
    rms_norm_avx2,
    dwconv_bias_rows_avx2,
    dwconv_bn_silu_rows_avx2,
    attend_f32_avx2,
    pack16_avx2,
    ORE_GENERIC_EXTRAS,
    lora_down_avx2,
    lora_up_add_avx2,
};

// The same table with the 256-bit float product, for processors that run a
// 512-bit instruction as two 256-bit halves (AMD's Zen 4). The 512-bit float
// kernel gains nothing there, and as MSVC compiles it, it is slower: 33
// against 43 billion multiply-adds a second on an EPYC 9V74.
const ore_kernels ore_kernels_avx512_f256 = {
    "avx512+avx2",
    quantize_q8k_avx2,
    quantize_q80_avx2,
    gemm_q4k_avx512,
    gemm_q80_avx512,
    gemm_f32_avx2,
    layer_norm_avx2,
    silu_avx2,
    glu_avx2,
    softmax_avx2,
    log_sum_exp_avx2,
    dwconv_bn_silu_avx2,
    dwconv_bias_avx2,
    gemv_f32_avx2,
    gemv_q80_avx2,
    gemv_q80_nvec_avx512,
    q3k_to_q80_avx2,
    gemm_q3k_avx2,
    gemv_q3k_avx2,
    gemv_q4k_avx2,
    sigmoid_avx2,
    rms_norm_avx2,
    dwconv_bias_rows_avx2,
    dwconv_bn_silu_rows_avx2,
    attend_f32_avx2,
    pack16_avx2,
    ORE_GENERIC_EXTRAS,
    lora_down_avx2,
    lora_up_add_avx2,
};
#endif  // ORE_DESKTOP_X86

#endif  // ORE_X86
