// ore_mics.c - Multi-microphone streaming & offline spatial beamformer.
//
// Plain C11, zero external dependencies, zero network/OS/env surface.
// Allowed external math symbols match engine/scripts/check-symbols.sh strictly
// (sinf, cosf, atan2f, expf, logf, sqrtf, fabsf, floorf — no powf/log10f/fmaxf).
#include "ore_mics.h"

#include "ore_base.h"

#include <stdlib.h>

#if ORE_ARM64
#include <arm_neon.h>
#endif

#ifndef M_PI
#define M_PI 3.14159265358979323846
#endif

// ---- Constants & helper math ------------------------------------------------

enum {
    MICS_FFT_N       = ORE_MICS_FFT_SIZE,     // 2048
    MICS_FFT_HALF    = ORE_MICS_FFT_SIZE / 2, // 1024
    MICS_HOP         = ORE_MICS_HOP_SIZE,     // 512
    MICS_BINS        = ORE_MICS_N_BINS,       // 1025
    MICS_RING_FRAMES = 32,                    // 32 * 32 ms = 1.024 s history for lagged Voice Lock
    MICS_FIR_TAPS    = 45,                    // 3:1 / 1:3 linear-phase polyphase FIR (15 taps/phase)
    MICS_FIR_HALF    = 22,                    // exact group delay in 48 kHz samples
    MICS_D48_STFT    = (MICS_FFT_N - MICS_HOP) * 3, // 4608 samples @ 48 kHz
    MICS_CACGMM_DEF  = 5,                     // default offline EM rounds (converges in 5 w/ energy gating)
};

ORE_INLINE float mics_minf(float a, float b) { return a < b ? a : b; }
ORE_INLINE float mics_maxf(float a, float b) { return a > b ? a : b; }
ORE_INLINE float mics_clampf(float x, float lo, float hi) {
    return x < lo ? lo : (x > hi ? hi : x);
}

ORE_INLINE int mics_isfinite(float x) {
    uint32_t u;
    memcpy(&u, &x, 4);
    return (u & 0x7f800000u) != 0x7f800000u;
}

ORE_INLINE float mics_sanitize(float x) {
    return mics_isfinite(x) ? x : 0.0f;
}

// Log-spaced anchor frequencies (Hz) for compact 16-band RTF device prior.
static const float k_prior_hz[ORE_MICS_PRIOR_BANDS] = {
    125.0f,  165.0f,  218.0f,  288.0f,
    380.0f,  502.0f,  664.0f,  877.0f,
    1159.0f, 1532.0f, 2025.0f, 2676.0f,
    3536.0f, 4674.0f, 6176.0f, 7600.0f,
};

// ---- Fast vectorized logf / expf for NEON cACGMM hot loop -------------------

#if ORE_ARM64
// Fast 4-wide natural log on x > 0 (relative accuracy ~2e-5, zero libm calls).
ORE_INLINE float32x4_t neon_logf4(float32x4_t x) {
    const float32x4_t vmin = vdupq_n_f32(1e-30f);
    x                      = vmaxq_f32(x, vmin);
    int32x4_t   xi         = vreinterpretq_s32_f32(x);
    int32x4_t   e          = vsubq_s32(vshrq_n_s32(xi, 23), vdupq_n_s32(127));
    int32x4_t   mi         = vorrq_s32(vandq_s32(xi, vdupq_n_s32(0x007fffff)), vdupq_n_s32(0x3f800000));
    float32x4_t m          = vreinterpretq_f32_s32(mi);
    // Reduce m in [1, 2) to [sqrt(0.5), sqrt(2)) for tight polynomial fit.
    uint32x4_t  gt         = vcgtq_f32(m, vdupq_n_f32(1.41421356f));
    m                      = vbslq_f32(gt, vmulq_n_f32(m, 0.5f), m);
    e                      = vsubq_s32(e, vreinterpretq_s32_u32(gt));  // gt is -1 when true -> +1
    float32x4_t f          = vsubq_f32(m, vdupq_n_f32(1.0f));
    // Odd/even minimax polynomial for log(1 + f) on [-0.293, 0.414]
    float32x4_t p          = vdupq_n_f32(-0.142857f);
    p                      = vfmaq_f32(vdupq_n_f32(0.166667f), p, f);
    p                      = vfmaq_f32(vdupq_n_f32(-0.200000f), p, f);
    p                      = vfmaq_f32(vdupq_n_f32(0.250000f), p, f);
    p                      = vfmaq_f32(vdupq_n_f32(-0.3333333f), p, f);
    p                      = vfmaq_f32(vdupq_n_f32(0.5000000f), p, f);
    p                      = vfmaq_f32(vdupq_n_f32(-1.0000000f), p, f);
    // log(1+f) = f - f^2*(0.5 - f*(1/3 - ...)) = -f * p
    float32x4_t log_m      = vnegq_f32(vmulq_f32(f, p));
    return vfmaq_f32(log_m, vcvtq_f32_s32(e), vdupq_n_f32(0.69314718f));
}

// Fast 4-wide exp on x clamped to [-60, 60] (relative accuracy ~1e-5).
ORE_INLINE float32x4_t neon_expf4(float32x4_t x) {
    x                      = vminq_f32(vmaxq_f32(x, vdupq_n_f32(-60.0f)), vdupq_n_f32(60.0f));
    const float32x4_t inv_ln2 = vdupq_n_f32(1.44269504f);
    const float32x4_t ln2_hi  = vdupq_n_f32(0.69314575f);
    const float32x4_t ln2_lo  = vdupq_n_f32(1.42860677e-6f);
    float32x4_t       kf      = vrndnq_f32(vmulq_f32(x, inv_ln2));
    int32x4_t         ki      = vcvtq_s32_f32(kf);
    float32x4_t       r       = vfmsq_f32(vfmsq_f32(x, kf, ln2_hi), kf, ln2_lo);
    float32x4_t       p       = vdupq_n_f32(1.0f / 120.0f);
    p                         = vfmaq_f32(vdupq_n_f32(1.0f / 24.0f), p, r);
    p                         = vfmaq_f32(vdupq_n_f32(1.0f / 6.0f), p, r);
    p                         = vfmaq_f32(vdupq_n_f32(0.5f), p, r);
    p                         = vfmaq_f32(vdupq_n_f32(1.0f), p, r);
    p                         = vfmaq_f32(vdupq_n_f32(1.0f), p, r);
    int32x4_t         scale_i = vshlq_n_s32(vaddq_s32(ki, vdupq_n_s32(127)), 23);
    return vmulq_f32(p, vreinterpretq_f32_s32(scale_i));
}
#endif

// ---- Fast 2048-point Real FFT (via 1024-point split-array radix-2 FFT) ------

typedef struct {
    uint16_t bitrev[MICS_FFT_HALF];
    float    tw_re[MICS_FFT_HALF];       // complex 1024-FFT twiddles (stages packed)
    float    tw_im[MICS_FFT_HALF];
    float    rfft_re[MICS_FFT_HALF / 2]; // real-FFT unpack twiddles cos/sin(2*pi*k/2048)
    float    rfft_im[MICS_FFT_HALF / 2];
    float    hann[MICS_FFT_N];           // periodic Hann window (COLA sum of squares = 1.5 at 75% overlap)
} mics_fft_plan;

static void mics_fft_plan_init(mics_fft_plan * p) {
    // 10-bit bit-reversal for M = 1024
    for (int i = 0; i < MICS_FFT_HALF; ++i) {
        int x = i, r = 0;
        for (int b = 0; b < 10; ++b) {
            r = (r << 1) | (x & 1);
            x >>= 1;
        }
        p->bitrev[i] = (uint16_t) r;
    }
    // Packed twiddles: stage len = 2, 4, ..., 1024 -> offset = len/2, count = len/2
    // Total entries = 1 + 2 + 4 + ... + 512 = 1023 < 1024.
    p->tw_re[0] = 1.0f;
    p->tw_im[0] = 0.0f;
    for (int half = 1; half < MICS_FFT_HALF; half <<= 1) {
        const double step = -M_PI / (double) half;
        for (int k = 0; k < half; ++k) {
            p->tw_re[half + k] = (float) cos(step * (double) k);
            p->tw_im[half + k] = (float) sin(step * (double) k);
        }
    }
    // Real-FFT post/pre twiddles: exp(-j * 2*pi * k / 2048) for k = 0..511
    for (int k = 0; k < MICS_FFT_HALF / 2; ++k) {
        const double ang = -2.0 * M_PI * (double) k / (double) MICS_FFT_N;
        p->rfft_re[k]    = (float) cos(ang);
        p->rfft_im[k]    = (float) sin(ang);
    }
    // Periodic Hann window (matches scipy.signal.windows.hann(N, sym=False) used by scipy.signal.stft)
    for (int n = 0; n < MICS_FFT_N; ++n) {
        p->hann[n] = 0.5f - 0.5f * (float) cos(2.0 * M_PI * (double) n / (double) MICS_FFT_N);
    }
}

// In-place forward 1024-point complex FFT on split arrays `re[1024], im[1024]`.
static void mics_cfft1024(const mics_fft_plan * p, float * ORE_RESTRICT re, float * ORE_RESTRICT im) {
    // Bit-reverse permutation
    for (int i = 0; i < MICS_FFT_HALF; ++i) {
        const int j = (int) p->bitrev[i];
        if (i < j) {
            float tr = re[i]; re[i] = re[j]; re[j] = tr;
            float ti = im[i]; im[i] = im[j]; im[j] = ti;
        }
    }
    // Stage 1: half = 1 (twiddle = 1 + 0i)
    for (int i = 0; i < MICS_FFT_HALF; i += 2) {
        const float ur = re[i], ui = im[i];
        const float vr = re[i + 1], vi = im[i + 1];
        re[i]     = ur + vr;
        im[i]     = ui + vi;
        re[i + 1] = ur - vr;
        im[i + 1] = ui - vi;
    }
    // Stage 2: half = 2 (twiddles = (1,0), (0,-1))
    for (int i = 0; i < MICS_FFT_HALF; i += 4) {
        float ur = re[i], ui = im[i], vr = re[i + 2], vi = im[i + 2];
        re[i]     = ur + vr;
        im[i]     = ui + vi;
        re[i + 2] = ur - vr;
        im[i + 2] = ui - vi;

        ur = re[i + 1]; ui = im[i + 1];
        // v * (-j) = (vi, -vr)
        vr = im[i + 3]; vi = -re[i + 3];
        re[i + 1] = ur + vr;
        im[i + 1] = ui + vi;
        re[i + 3] = ur - vr;
        im[i + 3] = ui - vi;
    }
    // Stages 3..10: half = 4, 8, ..., 512 (NEON 4-wide when ORE_ARM64!)
    for (int half = 4; half < MICS_FFT_HALF; half <<= 1) {
        const int     step = half << 1;
        const float * wr   = p->tw_re + half;
        const float * wi   = p->tw_im + half;
        for (int i = 0; i < MICS_FFT_HALF; i += step) {
            float * ar = re + i;
            float * ai = im + i;
            float * br = re + i + half;
            float * bi = im + i + half;
#if ORE_ARM64
            for (int k = 0; k < half; k += 4) {
                const float32x4_t w_r = vld1q_f32(wr + k);
                const float32x4_t w_i = vld1q_f32(wi + k);
                const float32x4_t b_r = vld1q_f32(br + k);
                const float32x4_t b_i = vld1q_f32(bi + k);
                const float32x4_t u_r = vld1q_f32(ar + k);
                const float32x4_t u_i = vld1q_f32(ai + k);
                const float32x4_t v_r = vfmsq_f32(vmulq_f32(b_r, w_r), b_i, w_i);
                const float32x4_t v_i = vfmaq_f32(vmulq_f32(b_r, w_i), b_i, w_r);
                vst1q_f32(ar + k, vaddq_f32(u_r, v_r));
                vst1q_f32(ai + k, vaddq_f32(u_i, v_i));
                vst1q_f32(br + k, vsubq_f32(u_r, v_r));
                vst1q_f32(bi + k, vsubq_f32(u_i, v_i));
            }
#else
            for (int k = 0; k < half; ++k) {
                const float w_r = wr[k], w_i = wi[k];
                const float b_r = br[k], b_i = bi[k];
                const float u_r = ar[k], u_i = ai[k];
                const float v_r = b_r * w_r - b_i * w_i;
                const float v_i = b_r * w_i + b_i * w_r;
                ar[k]           = u_r + v_r;
                ai[k]           = u_i + v_i;
                br[k]           = u_r - v_r;
                bi[k]           = u_i - v_i;
            }
#endif
        }
    }
}

// Forward 2048-point real FFT: real windowed input `x[2048]` -> `out_re[1025], out_im[1025]`.
// Uses caller-provided scratch `tmp_re[1024], tmp_im[1024]`.
static void mics_rfft2048(
    const mics_fft_plan * p, const float * ORE_RESTRICT x,
    float * ORE_RESTRICT out_re, float * ORE_RESTRICT out_im,
    float * ORE_RESTRICT tmp_re, float * ORE_RESTRICT tmp_im) {
    for (int k = 0; k < MICS_FFT_HALF; ++k) {
        tmp_re[k] = x[2 * k];
        tmp_im[k] = x[2 * k + 1];
    }
    mics_cfft1024(p, tmp_re, tmp_im);

    const float z0r = tmp_re[0], z0i = tmp_im[0];
    out_re[0]             = z0r + z0i;
    out_im[0]             = 0.0f;
    out_re[MICS_FFT_HALF] = z0r - z0i;
    out_im[MICS_FFT_HALF] = 0.0f;

    const int q = MICS_FFT_HALF / 2;  // 512
    out_re[q]   = tmp_re[q];
    out_im[q]   = -tmp_im[q];

    for (int k = 1; k < q; ++k) {
        const int   nk  = MICS_FFT_HALF - k;
        const float zr  = tmp_re[k], zi = tmp_im[k];
        const float nzr = tmp_re[nk], nzi = tmp_im[nk];
        const float er  = 0.5f * (zr + nzr);
        const float ei  = 0.5f * (zi - nzi);
        const float or_ = 0.5f * (zi + nzi);
        const float oi  = 0.5f * (nzr - zr);
        const float wr  = p->rfft_re[k], wi = p->rfft_im[k];
        const float tr  = or_ * wr - oi * wi;
        const float ti  = or_ * wi + oi * wr;
        out_re[k]       = er + tr;
        out_im[k]       = ei + ti;
        out_re[nk]      = er - tr;
        out_im[nk]      = ti - ei;
    }
}

// Inverse 2048-point real FFT: `in_re[1025], in_im[1025]` -> real `out[2048]` (scaled by 1/2048).
static void mics_irfft2048(
    const mics_fft_plan * p, const float * ORE_RESTRICT in_re, const float * ORE_RESTRICT in_im,
    float * ORE_RESTRICT out,
    float * ORE_RESTRICT tmp_re, float * ORE_RESTRICT tmp_im) {
    const float x0 = in_re[0], xh = in_re[MICS_FFT_HALF];
    // Conjugate into forward CFFT to compute IFFT: IFFT(Z) = conj(FFT(conj(Z))) / M
    tmp_re[0] = 0.5f * (x0 + xh);
    tmp_im[0] = -0.5f * (x0 - xh);

    const int q = MICS_FFT_HALF / 2;  // 512
    tmp_re[q]   = in_re[q];
    tmp_im[q]   = in_im[q];

    for (int k = 1; k < q; ++k) {
        const int   nk  = MICS_FFT_HALF - k;
        const float xr  = in_re[k], xi = in_im[k];
        const float nxr = in_re[nk], nxi = in_im[nk];
        const float er  = 0.5f * (xr + nxr);
        const float ei  = 0.5f * (xi - nxi);
        const float dr  = 0.5f * (xr - nxr);
        const float di  = 0.5f * (xi + nxi);
        // Multiply (dr + j*di) by conj(rfft[k]) = (wr, -wi) -> o = (tr, ti)
        const float wr  = p->rfft_re[k], wi = p->rfft_im[k];
        const float tr  = dr * wr + di * wi;
        const float ti  = di * wr - dr * wi;
        // Z[k] = E + j*O = (er - ti) + j*(ei + tr); store conj(Z[k]) for forward FFT
        tmp_re[k]  = er - ti;
        tmp_im[k]  = -(ei + tr);
        // Z[nk] = conj(E - j*O) = (er + ti) + j*(-ei + tr); store conj(Z[nk])
        tmp_re[nk] = er + ti;
        tmp_im[nk] = ei - tr;
    }

    mics_cfft1024(p, tmp_re, tmp_im);

    const float inv_m = 1.0f / (float) MICS_FFT_HALF;
    for (int k = 0; k < MICS_FFT_HALF; ++k) {
        out[2 * k]     = tmp_re[k] * inv_m;
        out[2 * k + 1] = -tmp_im[k] * inv_m;
    }
}

// ---- 48 kHz <-> 16 kHz Linear-Phase Polyphase 3:1 FIR -----------------------

typedef struct {
    // 45-tap symmetric lowpass prototype, fc = 7200 Hz @ 48 kHz (Blackman window).
    // Decimation: h_dec[0..44] sums to 1.0.
    // Interpolation: 3 polyphase branches h_int[phase][0..14], each sums to 1.0.
    float h_dec[MICS_FIR_TAPS];
    float h_int[3][MICS_FIR_TAPS / 3];
} mics_fir3;

static void mics_fir3_init(mics_fir3 * f) {
    const float fc  = 7200.0f / 48000.0f;  // 0.15 cycles/sample
    double      sum = 0.0;
    for (int n = 0; n < MICS_FIR_TAPS; ++n) {
        const double m = (double) (n - MICS_FIR_HALF);
        const double s = (m == 0.0) ? (2.0 * (double) fc) : (sin(2.0 * M_PI * (double) fc * m) / (M_PI * m));
        const double w = 0.42 - 0.50 * cos(2.0 * M_PI * (double) n / (double) (MICS_FIR_TAPS - 1))
                         + 0.08 * cos(4.0 * M_PI * (double) n / (double) (MICS_FIR_TAPS - 1));
        f->h_dec[n] = (float) (s * w);
        sum += (double) f->h_dec[n];
    }
    const float inv_sum = 1.0f / (float) sum;
    for (int n = 0; n < MICS_FIR_TAPS; ++n) f->h_dec[n] *= inv_sum;

    // Polyphase interpolation branches (each normalized to exact DC gain 1.0)
    for (int ph = 0; ph < 3; ++ph) {
        double psum = 0.0;
        for (int k = 0; k < MICS_FIR_TAPS / 3; ++k) {
            const float v  = f->h_dec[k * 3 + ph];
            f->h_int[ph][k] = v;
            psum += (double) v;
        }
        const float pscale = 1.0f / (float) psum;
        for (int k = 0; k < MICS_FIR_TAPS / 3; ++k) f->h_int[ph][k] *= pscale;
    }
}

// ---- Compact Hermitian KxK algebra (K = 2, 3, 4; fast path for K = 3) -------

// Compact 3x3 Hermitian matrix: 9 floats (d0, d1, d2, a01r, a01i, a02r, a02i, a12r, a12i).
typedef struct {
    float d0, d1, d2;
    float a01r, a01i;
    float a02r, a02i;
    float a12r, a12i;
} herm3_t;

// Lower-triangular Cholesky factor L of 3x3 Hermitian A = L * L^H.
typedef struct {
    float r0, r1, r2;  // 1/l00, 1/l11, 1/l22
    float l10r, l10i;
    float l20r, l20i;
    float l21r, l21i;
    float logdet;
} chol3_t;

ORE_INLINE int chol3_factor(const herm3_t * a, chol3_t * l) {
    if (!(a->d0 > 1e-30f)) return 0;
    const float l00 = sqrtf(a->d0);
    const float r0  = 1.0f / l00;
    // Lower triangle: a10 = conj(a01), a20 = conj(a02), a21 = conj(a12)
    const float l10r = a->a01r * r0;
    const float l10i = -a->a01i * r0;
    const float l20r = a->a02r * r0;
    const float l20i = -a->a02i * r0;

    const float t1 = a->d1 - (l10r * l10r + l10i * l10i);
    if (!(t1 > 1e-30f)) return 0;
    const float l11 = sqrtf(t1);
    const float r1  = 1.0f / l11;
    // l21 = (a21 - l20 * conj(l10)) / l11
    const float l21r = (a->a12r - (l20r * l10r + l20i * l10i)) * r1;
    const float l21i = (-a->a12i - (l20i * l10r - l20r * l10i)) * r1;

    const float t2 = a->d2 - (l20r * l20r + l20i * l20i + l21r * l21r + l21i * l21i);
    if (!(t2 > 1e-30f)) return 0;
    const float l22 = sqrtf(t2);
    const float r2  = 1.0f / l22;

    l->r0     = r0;
    l->r1     = r1;
    l->r2     = r2;
    l->l10r   = l10r;
    l->l10i   = l10i;
    l->l20r   = l20r;
    l->l20i   = l20i;
    l->l21r   = l21r;
    l->l21i   = l21i;
    l->logdet = 2.0f * (logf(l00) + logf(l11) + logf(l22));
    return 1;
}

// Computes q = u^H A^{-1} u = ||L^{-1} u||^2 for one 3-vector.
ORE_INLINE float chol3_quad(const chol3_t * l, float u0r, float u0i, float u1r, float u1i, float u2r, float u2i) {
    const float y0r = u0r * l->r0;
    const float y0i = u0i * l->r0;
    const float y1r = (u1r - (l->l10r * y0r - l->l10i * y0i)) * l->r1;
    const float y1i = (u1i - (l->l10r * y0i + l->l10i * y0r)) * l->r1;
    const float y2r = (u2r - (l->l20r * y0r - l->l20i * y0i) - (l->l21r * y1r - l->l21i * y1i)) * l->r2;
    const float y2i = (u2i - (l->l20r * y0i + l->l20i * y0r) - (l->l21r * y1i + l->l21i * y1r)) * l->r2;
    const float q   = y0r * y0r + y0i * y0i + y1r * y1r + y1i * y1i + y2r * y2r + y2i * y2i;
    return q > 1e-9f ? q : 1e-9f;
}

// Solves A * x = b using Cholesky factor L of A = L * L^H.
ORE_INLINE void chol3_solve(
    const chol3_t * l,
    float b0r, float b0i, float b1r, float b1i, float b2r, float b2i,
    float * x0r, float * x0i, float * x1r, float * x1i, float * x2r, float * x2i) {
    // Forward substitution: L * y = b
    const float y0r = b0r * l->r0;
    const float y0i = b0i * l->r0;
    const float y1r = (b1r - (l->l10r * y0r - l->l10i * y0i)) * l->r1;
    const float y1i = (b1i - (l->l10r * y0i + l->l10i * y0r)) * l->r1;
    const float y2r = (b2r - (l->l20r * y0r - l->l20i * y0i) - (l->l21r * y1r - l->l21i * y1i)) * l->r2;
    const float y2i = (b2i - (l->l20r * y0i + l->l20i * y0r) - (l->l21r * y1i + l->l21i * y1r)) * l->r2;
    // Back substitution: L^H * x = y (conj(l_ij) on upper triangle)
    const float s2r = y2r * l->r2;
    const float s2i = y2i * l->r2;
    const float s1r = (y1r - (l->l21r * s2r + l->l21i * s2i)) * l->r1;
    const float s1i = (y1i - (l->l21r * s2i - l->l21i * s2r)) * l->r1;
    const float s0r = (y0r - (l->l10r * s1r + l->l10i * s1i) - (l->l20r * s2r + l->l20i * s2i)) * l->r0;
    const float s0i = (y0i - (l->l10r * s1i - l->l10i * s1r) - (l->l20r * s2i - l->l20i * s2r)) * l->r0;
    *x0r = s0r; *x0i = s0i;
    *x1r = s1r; *x1i = s1i;
    *x2r = s2r; *x2i = s2i;
}

// Exact Hermitian quadratic form w^H * M * w over active `mask` channels
// (where `M[i,j] = E[Z_i conj(Z_j)]`, so `a01 = M[0,1] = a01r + j*a01i`).
ORE_INLINE float herm3_quad_form(const herm3_t * m, int mask, const float wr[3], const float wi[3]) {
    const float p0 = (mask & 1) ? (wr[0] * wr[0] + wi[0] * wi[0]) : 0.0f;
    const float p1 = (mask & 2) ? (wr[1] * wr[1] + wi[1] * wi[1]) : 0.0f;
    const float p2 = (mask & 4) ? (wr[2] * wr[2] + wi[2] * wi[2]) : 0.0f;
    float       q  = p0 * m->d0 + p1 * m->d1 + p2 * m->d2;
    if ((mask & 3) == 3) {
        const float t01r = wr[0] * wr[1] + wi[0] * wi[1];
        const float t01i = wr[0] * wi[1] - wi[0] * wr[1];
        q += 2.0f * (m->a01r * t01r - m->a01i * t01i);
    }
    if ((mask & 5) == 5) {
        const float t02r = wr[0] * wr[2] + wi[0] * wi[2];
        const float t02i = wr[0] * wi[2] - wi[0] * wr[2];
        q += 2.0f * (m->a02r * t02r - m->a02i * t02i);
    }
    if ((mask & 6) == 6) {
        const float t12r = wr[1] * wr[2] + wi[1] * wi[2];
        const float t12i = wr[1] * wi[2] - wi[1] * wr[2];
        q += 2.0f * (m->a12r * t12r - m->a12i * t12i);
    }
    return (q > 0.0f) ? q : 0.0f;
}

// Generic Hermitian Cholesky for K <= 4 (used when channels != 3, e.g. 2 or 4).
static int cholK_factor(int K, const float * Ar, const float * Ai, float * Lr, float * Li, float * out_logdet) {
    memset(Lr, 0, (size_t) (K * K) * sizeof(float));
    memset(Li, 0, (size_t) (K * K) * sizeof(float));
    float ld = 0.0f;
    for (int i = 0; i < K; ++i) {
        for (int j = 0; j < i; ++j) {
            float sr = Ar[i * K + j], si = Ai[i * K + j];
            for (int k = 0; k < j; ++k) {
                sr -= Lr[i * K + k] * Lr[j * K + k] + Li[i * K + k] * Li[j * K + k];
                si -= Li[i * K + k] * Lr[j * K + k] - Lr[i * K + k] * Li[j * K + k];
            }
            const float inv = 1.0f / Lr[j * K + j];
            Lr[i * K + j]   = sr * inv;
            Li[i * K + j]   = si * inv;
        }
        float diag = Ar[i * K + i];
        for (int k = 0; k < i; ++k) {
            diag -= Lr[i * K + k] * Lr[i * K + k] + Li[i * K + k] * Li[i * K + k];
        }
        if (!(diag > 1e-30f)) return 0;
        const float lii = sqrtf(diag);
        Lr[i * K + i]   = lii;
        Li[i * K + i]   = 0.0f;
        ld += 2.0f * logf(lii);
    }
    if (out_logdet) *out_logdet = ld;
    return 1;
}

static void cholK_solve(
    int K, const float * Lr, const float * Li,
    const float * br, const float * bi, float * xr, float * xi) {
    float yr[ORE_MICS_MAX_CHANNELS], yi[ORE_MICS_MAX_CHANNELS];
    for (int i = 0; i < K; ++i) {
        float sr = br[i], si = bi[i];
        for (int k = 0; k < i; ++k) {
            sr -= Lr[i * K + k] * yr[k] - Li[i * K + k] * yi[k];
            si -= Lr[i * K + k] * yi[k] + Li[i * K + k] * yr[k];
        }
        const float inv = 1.0f / Lr[i * K + i];
        yr[i]           = sr * inv;
        yi[i]           = si * inv;
    }
    for (int i = K - 1; i >= 0; --i) {
        float sr = yr[i], si = yi[i];
        for (int k = i + 1; k < K; ++k) {
            // L^H[i,k] = conj(L[k,i])
            sr -= Lr[k * K + i] * xr[k] + Li[k * K + i] * xi[k];
            si -= Lr[k * K + i] * xi[k] - Li[k * K + i] * xr[k];
        }
        const float inv = 1.0f / Lr[i * K + i];
        xr[i]           = sr * inv;
        xi[i]           = si * inv;
    }
}

// Solves Souden reference-channel MVDR for 3 channels:
//   P = (Phi_nn + reg * I)^{-1} * Phi_ss
//   W = P[:, ref] / Re(tr(P))
// Applies active channel mask, quiet-room protection, and WNG bound.
static void solve_souden_mvdr3(
    const herm3_t * phi_s_in, const herm3_t * phi_n_in,
    int active_mask, int ref, float wng_max,
    float w_re[3], float w_im[3]) {
    // Default honest fallback: plain reference channel.
    w_re[0] = w_re[1] = w_re[2] = 0.0f;
    w_im[0] = w_im[1] = w_im[2] = 0.0f;
    if (ref < 0 || ref >= 3) ref = 0;
    w_re[ref] = 1.0f;

    const int n_active = ((active_mask & 1) ? 1 : 0) + ((active_mask & 2) ? 1 : 0) + ((active_mask & 4) ? 1 : 0);
    if (n_active < 2 || !(active_mask & (1 << ref))) return;

    // Mask inactive channels out of phi_s (zero their rows/cols) and out of off-diags of phi_n.
    herm3_t ps = *phi_s_in;
    herm3_t pn = *phi_n_in;
    const float m0 = (active_mask & 1) ? 1.0f : 0.0f;
    const float m1 = (active_mask & 2) ? 1.0f : 0.0f;
    const float m2 = (active_mask & 4) ? 1.0f : 0.0f;
    ps.d0 *= m0; ps.d1 *= m1; ps.d2 *= m2;
    ps.a01r *= m0 * m1; ps.a01i *= m0 * m1;
    ps.a02r *= m0 * m2; ps.a02i *= m0 * m2;
    ps.a12r *= m1 * m2; ps.a12i *= m1 * m2;

    pn.d0 *= m0; pn.d1 *= m1; pn.d2 *= m2;
    pn.a01r *= m0 * m1; pn.a01i *= m0 * m1;
    pn.a02r *= m0 * m2; pn.a02i *= m0 * m2;
    pn.a12r *= m1 * m2; pn.a12i *= m1 * m2;

    const float tr_s = ps.d0 + ps.d1 + ps.d2;
    const float tr_n = pn.d0 + pn.d1 + pn.d2;
    if (!(tr_s > 1e-18f)) return;

    const float size_s = tr_s / (float) n_active;
    const float size_n = tr_n / (float) n_active;
    // Quiet-room protection: if noise power is tiny relative to owner (> 25 dB SNR),
    // add mild isotropic loading proportional to owner power so reverb leakage in Phi_nn
    // can never cancel the owner, smoothly turning MVDR into distortionless delay-and-sum.
    float base_load = 1e-3f * size_n + 1e-14f;
    if (tr_n < 0.004f * tr_s) {
        const float quiet_load = 0.04f * size_s;
        if (quiet_load > base_load) base_load = quiet_load;
    }

    // Build columns of Phi_ss (Hermitian: col0 = [d0, conj(a01), conj(a02)], etc.)
    const float s_col_r[3][3] = {
        { ps.d0,   ps.a01r, ps.a02r },
        { ps.a01r, ps.d1,   ps.a12r },
        { ps.a02r, ps.a12r, ps.d2   },
    };
    const float s_col_i[3][3] = {
        { 0.0f,     -ps.a01i, -ps.a02i },
        { ps.a01i,   0.0f,    -ps.a12i },
        { ps.a02i,   ps.a12i,  0.0f    },
    };

    float load_mult = 1.0f;
    for (int attempt = 0; attempt < 4; ++attempt) {
        const float load = base_load * load_mult;
        herm3_t     r    = pn;
        r.d0             = (active_mask & 1) ? (pn.d0 + load) : 1.0f;
        r.d1             = (active_mask & 2) ? (pn.d1 + load) : 1.0f;
        r.d2             = (active_mask & 4) ? (pn.d2 + load) : 1.0f;

        chol3_t L;
        if (!chol3_factor(&r, &L)) {
            load_mult *= 10.0f;
            continue;
        }
        float p_r[3][3], p_i[3][3];
        for (int c = 0; c < 3; ++c) {
            chol3_solve(&L,
                        s_col_r[c][0], s_col_i[c][0],
                        s_col_r[c][1], s_col_i[c][1],
                        s_col_r[c][2], s_col_i[c][2],
                        &p_r[c][0], &p_i[c][0],
                        &p_r[c][1], &p_i[c][1],
                        &p_r[c][2], &p_i[c][2]);
        }
        const float trP = p_r[0][0] + p_r[1][1] + p_r[2][2];
        if (!(trP > 1e-12f) || !mics_isfinite(trP)) {
            load_mult *= 10.0f;
            continue;
        }
        const float inv_tr = 1.0f / (trP + 1e-12f);

        // Coherence-adaptive WNG ceiling: allow superdirective nulling (up to wng_max)
        // when noise is directional (high inter-mic coherence), and cap tighter (~4.0)
        // when noise is spatially diffuse so estimation variance never amplifies diffuse noise.
        float max_coh2 = 0.0f;
        if ((active_mask & 3) == 3 && pn.d0 * pn.d1 > 1e-24f) {
            const float c2 = (pn.a01r * pn.a01r + pn.a01i * pn.a01i) / (pn.d0 * pn.d1);
            if (c2 > max_coh2) max_coh2 = c2;
        }
        if ((active_mask & 5) == 5 && pn.d0 * pn.d2 > 1e-24f) {
            const float c2 = (pn.a02r * pn.a02r + pn.a02i * pn.a02i) / (pn.d0 * pn.d2);
            if (c2 > max_coh2) max_coh2 = c2;
        }
        if ((active_mask & 6) == 6 && pn.d1 * pn.d2 > 1e-24f) {
            const float c2 = (pn.a12r * pn.a12r + pn.a12i * pn.a12i) / (pn.d1 * pn.d2);
            if (c2 > max_coh2) max_coh2 = c2;
        }
        const float coh_t   = mics_clampf((max_coh2 - 0.30f) / 0.45f, 0.0f, 1.0f);
        const float eff_wng = 4.0f + coh_t * (wng_max - 4.0f);

        float wr[3], wi[3];
        float wng = 0.0f;
        int   ok  = 1;
        for (int c = 0; c < 3; ++c) {
            if (active_mask & (1 << c)) {
                wr[c] = p_r[ref][c] * inv_tr;
                wi[c] = p_i[ref][c] * inv_tr;
            } else {
                wr[c] = 0.0f;
                wi[c] = 0.0f;
            }
            if (!mics_isfinite(wr[c]) || !mics_isfinite(wi[c])) ok = 0;
            wng += wr[c] * wr[c] + wi[c] * wi[c];
        }
        if (!ok) {
            load_mult *= 10.0f;
            continue;
        }
        if (wng <= eff_wng || attempt == 3) {
            if (wng > eff_wng) {
                const float blend = sqrtf(eff_wng / (wng + 1e-9f));
                for (int c = 0; c < 3; ++c) {
                    const float er = (c == ref) ? 1.0f : 0.0f;
                    wr[c]          = er + blend * (wr[c] - er);
                    wi[c]          = blend * wi[c];
                }
            }
            for (int c = 0; c < 3; ++c) {
                w_re[c] = wr[c];
                w_im[c] = wi[c];
            }
            return;
        }
        load_mult *= 8.0f;
    }
}

// Generic K-channel Souden MVDR for K = 2 or 4.
static void solve_souden_mvdrK(
    int K, const float * ps_r, const float * ps_i, const float * pn_r, const float * pn_i,
    int active_mask, int ref, float wng_max, float * w_re, float * w_im) {
    for (int c = 0; c < K; ++c) {
        w_re[c] = (c == ref) ? 1.0f : 0.0f;
        w_im[c] = 0.0f;
    }
    int n_active = 0;
    for (int c = 0; c < K; ++c) {
        if (active_mask & (1 << c)) ++n_active;
    }
    if (n_active < 2 || !(active_mask & (1 << ref))) return;

    float tr_s = 0.0f, tr_n = 0.0f;
    for (int c = 0; c < K; ++c) {
        if (active_mask & (1 << c)) {
            tr_s += ps_r[c * K + c];
            tr_n += pn_r[c * K + c];
        }
    }
    if (!(tr_s > 1e-18f)) return;
    float base_load = 1e-3f * (tr_n / (float) n_active) + 1e-14f;
    if (tr_n < 0.004f * tr_s) {
        const float ql = 0.04f * (tr_s / (float) n_active);
        if (ql > base_load) base_load = ql;
    }

    float rr[16], ri[16], lr[16], li[16], pr[16], pi[16];
    float load_mult = 1.0f;
    for (int attempt = 0; attempt < 4; ++attempt) {
        const float load = base_load * load_mult;
        for (int i = 0; i < K; ++i) {
            const int ai = (active_mask & (1 << i)) != 0;
            for (int j = 0; j < K; ++j) {
                const int aj = (active_mask & (1 << j)) != 0;
                if (i == j) {
                    rr[i * K + j] = ai ? (pn_r[i * K + i] + load) : 1.0f;
                    ri[i * K + j] = 0.0f;
                } else {
                    rr[i * K + j] = (ai && aj) ? pn_r[i * K + j] : 0.0f;
                    ri[i * K + j] = (ai && aj) ? pn_i[i * K + j] : 0.0f;
                }
            }
        }
        if (!cholK_factor(K, rr, ri, lr, li, NULL)) {
            load_mult *= 10.0f;
            continue;
        }
        float trP = 0.0f;
        for (int c = 0; c < K; ++c) {
            float br[ORE_MICS_MAX_CHANNELS], bi[ORE_MICS_MAX_CHANNELS];
            float xr[ORE_MICS_MAX_CHANNELS], xi[ORE_MICS_MAX_CHANNELS];
            const int ac = (active_mask & (1 << c)) != 0;
            for (int i = 0; i < K; ++i) {
                const int ai = (active_mask & (1 << i)) != 0;
                br[i]        = (ai && ac) ? ps_r[i * K + c] : 0.0f;
                bi[i]        = (ai && ac) ? ps_i[i * K + c] : 0.0f;
            }
            cholK_solve(K, lr, li, br, bi, xr, xi);
            for (int i = 0; i < K; ++i) {
                pr[i * K + c] = xr[i];
                pi[i * K + c] = xi[i];
            }
            trP += xr[c];
        }
        if (!(trP > 1e-12f) || !mics_isfinite(trP)) {
            load_mult *= 10.0f;
            continue;
        }
        const float inv_tr = 1.0f / (trP + 1e-12f);
        float       wng    = 0.0f;
        float       wr[ORE_MICS_MAX_CHANNELS], wi[ORE_MICS_MAX_CHANNELS];
        for (int i = 0; i < K; ++i) {
            wr[i] = (active_mask & (1 << i)) ? (pr[i * K + ref] * inv_tr) : 0.0f;
            wi[i] = (active_mask & (1 << i)) ? (pi[i * K + ref] * inv_tr) : 0.0f;
            wng += wr[i] * wr[i] + wi[i] * wi[i];
        }
        if (wng <= wng_max || attempt == 3) {
            if (wng > wng_max) {
                const float blend = sqrtf(wng_max / (wng + 1e-9f));
                for (int i = 0; i < K; ++i) {
                    const float er = (i == ref) ? 1.0f : 0.0f;
                    wr[i]          = er + blend * (wr[i] - er);
                    wi[i]          = blend * wi[i];
                }
            }
            for (int i = 0; i < K; ++i) {
                w_re[i] = wr[i];
                w_im[i] = wi[i];
            }
            return;
        }
        load_mult *= 8.0f;
    }
}

// ---- Public prior & FDDT helpers --------------------------------------------

void ore_mics_prior_init(ore_mics_prior * prior, int channels) {
    if (!prior) return;
    memset(prior, 0, sizeof(*prior));
    if (channels < 2 || channels > ORE_MICS_MAX_CHANNELS) channels = ORE_MICS_DEFAULT_CHANNELS;
    prior->magic      = ORE_MICS_PRIOR_MAGIC;
    prior->version    = ORE_MICS_PRIOR_VERSION;
    prior->channels   = channels;
    prior->n_bands    = ORE_MICS_PRIOR_BANDS;
    prior->confidence = 0.0f;
    prior->takes      = 0.0f;
    for (int b = 0; b < ORE_MICS_PRIOR_BANDS; ++b) prior->rtf_re[b][0] = 1.0f;
    for (int c = 0; c < channels; ++c) prior->gain_ratio[c] = 1.0f;
}

int ore_mics_prior_is_valid(const ore_mics_prior * prior, int channels) {
    if (!prior) return 0;
    if (prior->magic != ORE_MICS_PRIOR_MAGIC || prior->version != ORE_MICS_PRIOR_VERSION) return 0;
    if (prior->channels != channels || prior->n_bands != ORE_MICS_PRIOR_BANDS) return 0;
    if (!mics_isfinite(prior->confidence) || prior->confidence <= 0.0f || prior->confidence > 1.01f) return 0;
    if (!mics_isfinite(prior->takes) || prior->takes <= 0.0f) return 0;
    for (int c = 0; c < channels; ++c) {
        if (!mics_isfinite(prior->tdoa_sec[c]) || fabsf(prior->tdoa_sec[c]) > 0.005f) return 0;
        if (!mics_isfinite(prior->gain_ratio[c]) || prior->gain_ratio[c] <= 0.05f || prior->gain_ratio[c] > 20.0f) return 0;
        for (int b = 0; b < ORE_MICS_PRIOR_BANDS; ++b) {
            if (!mics_isfinite(prior->rtf_re[b][c]) || !mics_isfinite(prior->rtf_im[b][c])) return 0;
        }
    }
    return 1;
}

float ore_mics_mark_from_fddt_row(float sim_short, float sim_long, float rel_energy, float voiced) {
    (void) rel_energy;
    if (!(voiced > 0.0f) || !mics_isfinite(sim_short) || !mics_isfinite(sim_long)) return 0.02f;
    const float like = mics_maxf(sim_short, sim_long);
    const float arg  = mics_clampf(-(like - 0.35f) / 0.08f, -20.0f, 20.0f);
    return 1.0f / (1.0f + expf(arg));
}

// Voice Lock's likeness is taken over 0.64 to 1.6 s, so its marks run on through the
// pauses and over the room before the first word; in noise every step is `voiced`.
// Taken as they are, the room is learned as the owner. So a mark counts by how far its
// own moment stands over the quiet ones: `snr` = speech-band energy over that floor.
// Half a mark is left in the quietest moments: with less, an owner who moves his head
// under a loud stranger is lost.
static float mark_loudness(float snr) {
    return 0.5f + 0.5f * mics_clampf((snr - 1.25f) / 3.5f, 0.0f, 1.0f);
}

// Evaluates interpolated prior steering vector d_prior(f) [0..K-1] at frequency `hz`.
static void eval_prior_rtf(const ore_mics_prior * p, int K, float hz, float * dr, float * di) {
    dr[0] = 1.0f;
    di[0] = 0.0f;
    int b0 = 0;
    while (b0 < ORE_MICS_PRIOR_BANDS - 2 && hz > k_prior_hz[b0 + 1]) ++b0;
    const int   b1 = b0 + 1;
    const float t  = mics_clampf((hz - k_prior_hz[b0]) / (k_prior_hz[b1] - k_prior_hz[b0] + 1e-6f), 0.0f, 1.0f);
    // Interpolate residual RTF (with broadband linear phase removed, then re-applied)
    // so phase never wraps or cancels between anchor bands!
    for (int c = 1; c < K; ++c) {
        const float ph0 = 2.0f * (float) M_PI * k_prior_hz[b0] * p->tdoa_sec[c];
        const float ph1 = 2.0f * (float) M_PI * k_prior_hz[b1] * p->tdoa_sec[c];
        // Remove linear phase from stored RTF anchors: res = rtf * exp(+j*2*pi*f*tau)
        const float c0 = cosf(ph0), s0 = sinf(ph0);
        const float c1 = cosf(ph1), s1 = sinf(ph1);
        const float r0r = p->rtf_re[b0][c] * c0 - p->rtf_im[b0][c] * s0;
        const float r0i = p->rtf_re[b0][c] * s0 + p->rtf_im[b0][c] * c0;
        const float r1r = p->rtf_re[b1][c] * c1 - p->rtf_im[b1][c] * s1;
        const float r1i = p->rtf_re[b1][c] * s1 + p->rtf_im[b1][c] * c1;
        const float rr  = r0r + t * (r1r - r0r);
        const float ri  = r0i + t * (r1i - r0i);
        // Re-apply exact linear phase exp(-j*2*pi*hz*tau)
        const float ph  = -2.0f * (float) M_PI * hz * p->tdoa_sec[c];
        const float cp  = cosf(ph), sp = sinf(ph);
        dr[c]           = rr * cp - ri * sp;
        di[c]           = rr * sp + ri * cp;
    }
}

// ---- Full-band 1,025-bin RTF prior helpers ----------------------------------

static float rtf_freq_base_weight(float hz) {
    if (hz < 80.0f || hz >= 7500.0f) return 0.0f;
    if (hz < 300.0f) return 0.98f;
    if (hz < 1000.0f) return 0.92f;
    if (hz < 1500.0f) return 0.92f - 0.12f * ((hz - 1000.0f) / 500.0f);
    if (hz < 3000.0f) return 0.80f - 0.35f * ((hz - 1500.0f) / 1500.0f);
    return 0.45f - 0.30f * ((hz - 3000.0f) / 4500.0f);
}

void ore_mics_rtf_prior_init(ore_mics_rtf_prior * prior, int channels) {
    if (!prior) return;
    memset(prior, 0, sizeof(*prior));
    if (channels < 2 || channels > ORE_MICS_MAX_CHANNELS) channels = ORE_MICS_DEFAULT_CHANNELS;
    prior->magic      = ORE_MICS_RTF_PRIOR_MAGIC;
    prior->version    = ORE_MICS_RTF_PRIOR_VERSION;
    prior->channels   = channels;
    prior->n_bins     = ORE_MICS_N_BINS;
    prior->confidence = 0.0f;
    prior->takes      = 0.0f;
    for (int c = 0; c < channels; ++c) prior->gain_ratio[c] = 1.0f;
    for (int f = 0; f < ORE_MICS_N_BINS; ++f) {
        for (int c = 0; c < channels; ++c) prior->rtf_re[f][c] = 1.0f;
    }
}

int ore_mics_rtf_prior_is_valid(const ore_mics_rtf_prior * prior, int channels) {
    if (!prior) return 0;
    if (prior->magic != ORE_MICS_RTF_PRIOR_MAGIC || prior->version != ORE_MICS_RTF_PRIOR_VERSION) return 0;
    if (prior->channels != channels || prior->n_bins != ORE_MICS_N_BINS) return 0;
    if (!mics_isfinite(prior->confidence) || prior->confidence <= 0.0f || prior->confidence > 1.01f) return 0;
    if (!mics_isfinite(prior->takes) || prior->takes <= 0.0f) return 0;
    for (int c = 0; c < channels; ++c) {
        if (!mics_isfinite(prior->tdoa_sec[c]) || fabsf(prior->tdoa_sec[c]) > 0.005f) return 0;
        if (!mics_isfinite(prior->gain_ratio[c]) || prior->gain_ratio[c] <= 0.05f || prior->gain_ratio[c] > 20.0f) return 0;
    }
    int any_lam = 0;
    for (int f = 0; f < ORE_MICS_N_BINS; ++f) {
        if (!mics_isfinite(prior->lambda[f]) || prior->lambda[f] < 0.0f || prior->lambda[f] > 1.01f) return 0;
        if (prior->lambda[f] > 1e-4f) any_lam = 1;
        for (int c = 0; c < channels; ++c) {
            if (!mics_isfinite(prior->rtf_re[f][c]) || !mics_isfinite(prior->rtf_im[f][c])) return 0;
        }
    }
    return any_lam;
}

int ore_mics_rtf_prior_to_compact(const ore_mics_rtf_prior * full, ore_mics_prior * out_compact) {
    if (!full || !out_compact) return 0;
    const int K = full->channels;
    if (!ore_mics_rtf_prior_is_valid(full, K)) return 0;
    ore_mics_prior_init(out_compact, K);
    out_compact->confidence = mics_clampf(full->confidence, 0.05f, 1.0f);
    out_compact->takes      = full->takes;
    for (int c = 0; c < K; ++c) {
        out_compact->tdoa_sec[c]   = full->tdoa_sec[c];
        out_compact->gain_ratio[c] = full->gain_ratio[c];
    }
    for (int b = 0; b < ORE_MICS_PRIOR_BANDS; ++b) {
        int fc = (int) (k_prior_hz[b] * (float) MICS_FFT_N / 16000.0f + 0.5f);
        if (fc < 1) fc = 1;
        if (fc >= MICS_BINS) fc = MICS_BINS - 1;
        out_compact->rtf_re[b][0] = 1.0f;
        out_compact->rtf_im[b][0] = 0.0f;
        for (int c = 1; c < K; ++c) {
            out_compact->rtf_re[b][c] = full->rtf_re[fc][c];
            out_compact->rtf_im[b][c] = full->rtf_im[fc][c];
        }
    }
    return 1;
}

// Populates unified per-bin dense prior tables `d_re[F*K], d_im[F*K], lam[F]`
// from either a dense 1,025-bin `rtf_prior` (preferred) or compact 16-band `compact`.
// Returns 1 if a valid prior was loaded, 0 otherwise.
static int build_dense_prior_table(
    int K, const ore_mics_prior * compact, const ore_mics_rtf_prior * rtf_prior,
    float * d_re, float * d_im, float * lam, int * out_is_dense) {
    if (out_is_dense) *out_is_dense = 0;
    if (rtf_prior && ore_mics_rtf_prior_is_valid(rtf_prior, K)) {
        for (int f = 0; f < MICS_BINS; ++f) {
            lam[f] = mics_clampf(rtf_prior->lambda[f], 0.0f, 0.98f);
            for (int c = 0; c < K; ++c) {
                d_re[f * K + c] = rtf_prior->rtf_re[f][c];
                d_im[f * K + c] = rtf_prior->rtf_im[f][c];
            }
        }
        if (out_is_dense) *out_is_dense = 1;
        return 1;
    }
    if (compact && ore_mics_prior_is_valid(compact, K)) {
        const float conf = mics_clampf(compact->confidence, 0.1f, 1.0f);
        for (int f = 0; f < MICS_BINS; ++f) {
            const float hz = (float) f * (16000.0f / (float) MICS_FFT_N);
            float       dr[ORE_MICS_MAX_CHANNELS], di[ORE_MICS_MAX_CHANNELS];
            eval_prior_rtf(compact, K, hz, dr, di);
            for (int c = 0; c < K; ++c) {
                d_re[f * K + c] = dr[c];
                d_im[f * K + c] = di[c];
            }
            const float hi_taper = (hz > 2000.0f) ? 0.55f : 1.0f;
            lam[f]               = mics_clampf(rtf_freq_base_weight(hz) * conf * 0.72f * hi_taper, 0.0f, 0.85f);
        }
        return 1;
    }
    return 0;
}

// Builds frame-0 distortionless minimum-WNG matched-filter (delay-and-sum)
// beamformer weights directly from a dense 1,025-bin `(d_re, d_im, lam)` prior
// for cold-start streaming: w_c = (d_c * conj(d_ref)) / ||d||^2 (exact w^H d = d_ref).
static void build_prior_das_weights(
    int K, int mask, int ref,
    const float * d_re, const float * d_im, const float * lam,
    const float gain_ratio[ORE_MICS_MAX_CHANNELS],
    float * out_re, float * out_im) {
    (void) gain_ratio;
    for (int f = 0; f < MICS_BINS; ++f) {
        for (int c = 0; c < K; ++c) {
            out_re[f * K + c] = (c == ref) ? 1.0f : 0.0f;
            out_im[f * K + c] = 0.0f;
        }
    }
    int n_act = 0;
    for (int c = 0; c < K; ++c) {
        if (mask & (1 << c)) ++n_act;
    }
    if (n_act < 2 || !(mask & (1 << ref))) return;

    for (int f = 0; f < MICS_BINS; ++f) {
        const float lf = mics_clampf(lam[f], 0.0f, 0.98f);
        if (lf <= 1e-4f) continue;
        const float dr_ref = d_re[f * K + ref], di_ref = d_im[f * K + ref];
        const float ref_n2 = dr_ref * dr_ref + di_ref * di_ref;
        if (ref_n2 < 0.02f) continue;
        float denom = 0.0f;
        for (int c = 0; c < K; ++c) {
            if (!(mask & (1 << c))) continue;
            const float dr = d_re[f * K + c], di = d_im[f * K + c];
            denom += dr * dr + di * di;
        }
        if (denom < 1e-9f) continue;
        const float inv_den = 1.0f / denom;
        float       wr[ORE_MICS_MAX_CHANNELS], wi[ORE_MICS_MAX_CHANNELS];
        float       wng = 0.0f;
        for (int c = 0; c < K; ++c) {
            if (mask & (1 << c)) {
                const float dr = d_re[f * K + c], di = d_im[f * K + c];
                // d_c * conj(d_ref) = (dr + j*di) * (dr_ref - j*di_ref)
                const float nr = dr * dr_ref + di * di_ref;
                const float ni = di * dr_ref - dr * di_ref;
                wr[c]          = nr * inv_den;
                wi[c]          = ni * inv_den;
                wng += wr[c] * wr[c] + wi[c] * wi[c];
            } else {
                wr[c] = wi[c] = 0.0f;
            }
        }
        if (wng > 8.0f) {
            const float sc = sqrtf(8.0f / wng);
            for (int c = 0; c < K; ++c) {
                const float er = (c == ref) ? 1.0f : 0.0f;
                wr[c]          = er + sc * (wr[c] - er);
                wi[c]          = sc * wi[c];
            }
        }
        for (int c = 0; c < K; ++c) {
            const float er    = (c == ref) ? 1.0f : 0.0f;
            out_re[f * K + c] = er + lf * (wr[c] - er);
            out_im[f * K + c] = lf * wi[c];
        }
    }
}

// Principal unit eigenvector `v_dom` and principal eigenvalue `lam1` of a 3x3 Hermitian
// matrix `m` masked to `mask` via 8 power iterations.
static int herm3_principal_eigvec(
    const herm3_t * m, int mask, float vr[3], float vi[3], float * out_lam1) {
    const float m0 = (mask & 1) ? 1.0f : 0.0f;
    const float m1 = (mask & 2) ? 1.0f : 0.0f;
    const float m2 = (mask & 4) ? 1.0f : 0.0f;
    const float d[3] = { m->d0 * m0, m->d1 * m1, m->d2 * m2 };
    int best_c = 0;
    if (d[1] > d[best_c]) best_c = 1;
    if (d[2] > d[best_c]) best_c = 2;
    if (!(d[best_c] > 1e-24f)) return 0;

    // Initialize from column `best_c` of Hermitian M (M[i, j] = conj(M[j, i]))
    const float mr[3][3] = {
        { d[0],                 m->a01r * m0 * m1,  m->a02r * m0 * m2 },
        { m->a01r * m0 * m1,    d[1],               m->a12r * m1 * m2 },
        { m->a02r * m0 * m2,    m->a12r * m1 * m2,  d[2]              },
    };
    const float mi[3][3] = {
        { 0.0f,                 m->a01i * m0 * m1,  m->a02i * m0 * m2 },
        { -m->a01i * m0 * m1,   0.0f,               m->a12i * m1 * m2 },
        { -m->a02i * m0 * m2,   -m->a12i * m1 * m2, 0.0f              },
    };
    for (int i = 0; i < 3; ++i) {
        vr[i] = mr[i][best_c];
        vi[i] = mi[i][best_c];
    }
    float n2 = vr[0]*vr[0] + vi[0]*vi[0] + vr[1]*vr[1] + vi[1]*vi[1] + vr[2]*vr[2] + vi[2]*vi[2];
    if (!(n2 > 1e-30f)) return 0;
    float inv = 1.0f / sqrtf(n2);
    for (int i = 0; i < 3; ++i) { vr[i] *= inv; vi[i] *= inv; }

    float lam1 = 0.0f;
    for (int it = 0; it < 8; ++it) {
        float nr[3] = { 0, 0, 0 }, ni[3] = { 0, 0, 0 };
        for (int i = 0; i < 3; ++i) {
            for (int j = 0; j < 3; ++j) {
                nr[i] += mr[i][j] * vr[j] - mi[i][j] * vi[j];
                ni[i] += mr[i][j] * vi[j] + mi[i][j] * vr[j];
            }
        }
        const float nn = nr[0]*nr[0] + ni[0]*ni[0] + nr[1]*nr[1] + ni[1]*ni[1] + nr[2]*nr[2] + ni[2]*ni[2];
        if (!(nn > 1e-30f)) break;
        lam1 = sqrtf(nn);
        inv  = 1.0f / lam1;
        for (int i = 0; i < 3; ++i) { vr[i] = nr[i] * inv; vi[i] = ni[i] * inv; }
    }
    if (out_lam1) *out_lam1 = lam1;
    return 1;
}

// Adds rank-1 `strength * d d^H` into 3x3 Hermitian target covariance `ps`.
ORE_INLINE void herm3_add_rank1(herm3_t * ps, float strength, const float dr[3], const float di[3]) {
    ps->d0   += strength * (dr[0] * dr[0] + di[0] * di[0]);
    ps->d1   += strength * (dr[1] * dr[1] + di[1] * di[1]);
    ps->d2   += strength * (dr[2] * dr[2] + di[2] * di[2]);
    ps->a01r += strength * (dr[0] * dr[1] + di[0] * di[1]);
    ps->a01i += strength * (di[0] * dr[1] - dr[0] * di[1]);
    ps->a02r += strength * (dr[0] * dr[2] + di[0] * di[2]);
    ps->a02i += strength * (di[0] * dr[2] - dr[0] * di[2]);
    ps->a12r += strength * (dr[1] * dr[2] + di[1] * di[2]);
    ps->a12i += strength * (di[1] * dr[2] - dr[1] * di[2]);
}

// ---- GCC-PHAT front-hemisphere / nearness analyzer (for blind mode) ---------

// Evaluates GCC-PHAT between outer healthy channels `ca` and `cb` over 300..3500 Hz.
// Uses a fine 33-lag grid (40 us spacing) with parabolic sub-lag refinement so even
// 3 cm mic arrays cleanly distinguish front (0 us) from 90-deg side (>= 170 us).
static float compute_gcc_phat(
    const float * z_re, const float * z_im, int K, int ca, int cb, float * out_tau) {
    const int   k_lo    = 38;
    const int   k_hi    = 448;
    const int   n_lags  = 33;  // -0.64 ms .. +0.64 ms in 40 us steps
    const float lag_dt  = 0.00004f;
    float       pr[206], pi[206];
    int         cnt     = 0;
    for (int f = k_lo; f <= k_hi; f += 2) {
        const float ar = z_re[f * K + ca], ai = z_im[f * K + ca];
        const float br = z_re[f * K + cb], bi = z_im[f * K + cb];
        const float cr = ar * br + ai * bi;
        const float ci = ai * br - ar * bi;
        const float mg = sqrtf(cr * cr + ci * ci) + 1e-12f;
        pr[cnt]        = cr / mg;
        pi[cnt]        = ci / mg;
        ++cnt;
    }
    if (cnt == 0) {
        *out_tau = 0.0f;
        return 0.0f;
    }
    const float df    = 2.0f * (16000.0f / (float) MICS_FFT_N);
    const float f0    = (float) k_lo * (16000.0f / (float) MICS_FFT_N);
    float       vals[33];
    int         best_i = n_lags / 2;
    float       best_v = -2.0f;
    for (int li = 0; li < n_lags; ++li) {
        const float tau = (float) (li - n_lags / 2) * lag_dt;
        const float a0  = 2.0f * (float) M_PI * f0 * tau;
        const float da  = 2.0f * (float) M_PI * df * tau;
        const float cd  = cosf(da), sd = sinf(da);
        float       cr  = cosf(a0), ci = sinf(a0);
        float       sum = 0.0f;
        for (int i = 0; i < cnt; ++i) {
            sum += pr[i] * cr - pi[i] * ci;
            const float ncr = cr * cd - ci * sd;
            ci              = cr * sd + ci * cd;
            cr              = ncr;
        }
        const float val = sum / (float) cnt;
        vals[li]        = val;
        if (val > best_v) {
            best_v = val;
            best_i = li;
        }
    }
    float best_t = (float) (best_i - n_lags / 2) * lag_dt;
    if (best_i > 0 && best_i < n_lags - 1) {
        const float y0 = vals[best_i - 1], y1 = vals[best_i], y2 = vals[best_i + 1];
        const float denom = y0 - 2.0f * y1 + y2;
        if (fabsf(denom) > 1e-6f) {
            const float delta = mics_clampf(0.5f * (y0 - y2) / denom, -0.5f, 0.5f);
            best_t += delta * lag_dt;
        }
    }
    *out_tau = best_t;
    return mics_clampf(best_v, 0.0f, 1.0f);
}

// =============================================================================
// 1. CAUSAL STREAMING JOINER (single allocation < 2 MB, zero alloc after open)
// =============================================================================

struct ore_mics {
    size_t          total_bytes;
    int             sample_rate;
    int             channels;
    int             want_48k_out;
    int             has_prior;
    int             has_rtf_prior;
    ore_mics_prior  prior;
    float *         rtf_d_re;         // [MICS_BINS * K] dense 1025-bin owner RTF
    float *         rtf_d_im;         // [MICS_BINS * K]
    float *         rtf_lam;          // [MICS_BINS] per-bin reliability weight [0..1]
    float           rtf_gain[ORE_MICS_MAX_CHANNELS];

    mics_fft_plan   fft;
    mics_fir3       fir3;

    // 48 kHz -> 16 kHz decimation state (per channel, 45-tap shift register + phase)
    float           dec_hist[ORE_MICS_MAX_CHANNELS][MICS_FIR_TAPS];
    int             dec_phase;
    // 48 kHz output reconstruction state (1:3 interpolation + aligned HP residual delay)
    float           int_hist[MICS_FIR_TAPS / 3];
    float           ref_lp_hist[MICS_FIR_TAPS / 3];
    float           ref_48_hist[MICS_FIR_TAPS];
    float           ref_48_delay[MICS_FIR_HALF * 2 + 4];
    int             ref_48_delay_pos;
    float           hp_ring[MICS_D48_STFT];
    int             hp_ring_pos;
    float           hi_gain_smooth;

    // 16 kHz STFT analysis/synthesis buffers
    float           in_buf[ORE_MICS_MAX_CHANNELS][MICS_FFT_N];
    int             in_fill;          // samples currently queued toward next hop (0..MICS_HOP)
    float           ola_buf[MICS_FFT_N];
    int64_t         samples_in_16k;
    int             frames_processed;

    // Per-channel health & fault tracking
    float           ch_rms_ema[ORE_MICS_MAX_CHANNELS];
    float           ch_clip_ema[ORE_MICS_MAX_CHANNELS];
    int             ch_dead[ORE_MICS_MAX_CHANNELS];
    int             ch_clipped[ORE_MICS_MAX_CHANNELS];
    int             ch_ever_alive[ORE_MICS_MAX_CHANNELS];
    int             active_mask;
    int             ref_channel;
    float           noise_floor_sp;
    float           speech_peak_sp;

    // Causal statistics (compact 3x3 Hermitian for K == 3, or generic K*K for K != 3)
    // Layout: for K == 3, we use herm3_t arrays directly (1025 * 9 * 4 = 36.9 KB each).
    herm3_t *       phi_ss3;          // [MICS_BINS]
    herm3_t *       phi_nn3;          // [MICS_BINS]
    herm3_t *       b0_3;             // [MICS_BINS] causal cACGMM class 0 (owner)
    herm3_t *       b1_3;             // [MICS_BINS] causal cACGMM class 1 (room/stranger)
    float *         w_sum_s;          // [MICS_BINS] effective owner frame weight
    float *         w_sum_n;          // [MICS_BINS] effective room frame weight
    float *         b0_sum;           // [MICS_BINS]
    float *         b1_sum;           // [MICS_BINS]
    float *         w_cur_re;         // [MICS_BINS * K]
    float *         w_cur_im;         // [MICS_BINS * K]
    float *         w_tgt_re;         // [MICS_BINS * K]
    float *         w_tgt_im;         // [MICS_BINS * K]
    // Generic K != 3 fallback covariance storage (NULL when K == 3)
    float *         phi_ssK_r;
    float *         phi_ssK_i;
    float *         phi_nnK_r;
    float *         phi_nnK_i;

    // Ring buffer of past STFT frames for late Voice Lock marks (up to 1.024 s lag!)
    // ring_z_re[slot * MICS_BINS * K + f * K + c]
    float *         ring_z_re;
    float *         ring_z_im;
    int             ring_frame_idx[MICS_RING_FRAMES];
    int             ring_active_mask[MICS_RING_FRAMES];
    int             ring_vl_applied[MICS_RING_FRAMES];
    float           ring_blind_p[MICS_RING_FRAMES];
    float           ring_loud[MICS_RING_FRAMES];  // mark_loudness of the frame
    int             used_voice_lock;
    int             vl_replayed_once;
    int             prev_stats_mask;

    // Blind near-voice anchor tracking
    float           anchor_tau;
    float           anchor_conf;
    float           owner_frames_acc;
    float           owner_frames_total;
    float           room_frames_acc;

    // Pre-allocated per-frame FFT scratch (zero stack overflow, zero heap alloc)
    float           fft_win[MICS_FFT_N];
    float           fft_tmp_re[MICS_FFT_HALF];
    float           fft_tmp_im[MICS_FFT_HALF];
    float           cur_z_re[MICS_BINS * ORE_MICS_MAX_CHANNELS];
    float           cur_z_im[MICS_BINS * ORE_MICS_MAX_CHANNELS];
    float           y_re[MICS_BINS];
    float           y_im[MICS_BINS];
};

static size_t align64(size_t n) { return (n + 63u) & ~(size_t) 63u; }

static void streaming_seed_from_prior(ore_mics * m) {
    const int K = m->channels;
    for (int f = 0; f < MICS_BINS; ++f) {
        m->w_sum_s[f] = 0.0f;
        m->w_sum_n[f] = 0.0f;
        m->b0_sum[f]  = 0.0f;
        m->b1_sum[f]  = 0.0f;
        for (int c = 0; c < K; ++c) {
            m->w_cur_re[f * K + c] = (c == 0) ? 1.0f : 0.0f;
            m->w_cur_im[f * K + c] = 0.0f;
            m->w_tgt_re[f * K + c] = (c == 0) ? 1.0f : 0.0f;
            m->w_tgt_im[f * K + c] = 0.0f;
        }
    }
    if (K == 3) {
        memset(m->phi_ss3, 0, sizeof(herm3_t) * MICS_BINS);
        memset(m->phi_nn3, 0, sizeof(herm3_t) * MICS_BINS);
        memset(m->b0_3, 0, sizeof(herm3_t) * MICS_BINS);
        memset(m->b1_3, 0, sizeof(herm3_t) * MICS_BINS);
        for (int f = 0; f < MICS_BINS; ++f) {
            // Isotropic initialization for B0, B1
            m->b0_3[f].d0 = m->b0_3[f].d1 = m->b0_3[f].d2 = 1.0f;
            m->b1_3[f].d0 = m->b1_3[f].d1 = m->b1_3[f].d2 = 1.0f;
            m->b0_sum[f]  = 1.0f;
            m->b1_sum[f]  = 1.0f;
        }
        if (m->has_prior) {
            // Seed B0 and mild Phi_ss direction from remembered device prior!
            const float w_prior = 4.0f * mics_clampf(m->prior.confidence, 0.25f, 1.0f);
            for (int f = 0; f < MICS_BINS; ++f) {
                const float hz = (float) f * (16000.0f / (float) MICS_FFT_N);
                float       dr[ORE_MICS_MAX_CHANNELS], di[ORE_MICS_MAX_CHANNELS];
                eval_prior_rtf(&m->prior, 3, hz, dr, di);
                const float n2  = dr[0] * dr[0] + di[0] * di[0] + dr[1] * dr[1] + di[1] * di[1]
                                  + dr[2] * dr[2] + di[2] * di[2] + 1e-9f;
                const float inv = 1.0f / sqrtf(n2);
                const float u0r = dr[0] * inv, u0i = di[0] * inv;
                const float u1r = dr[1] * inv, u1i = di[1] * inv;
                const float u2r = dr[2] * inv, u2i = di[2] * inv;
                // Rank-1 + small diagonal for directional model B0
                m->b0_3[f].d0   = w_prior * (3.0f * (u0r * u0r + u0i * u0i) + 0.08f);
                m->b0_3[f].d1   = w_prior * (3.0f * (u1r * u1r + u1i * u1i) + 0.08f);
                m->b0_3[f].d2   = w_prior * (3.0f * (u2r * u2r + u2i * u2i) + 0.08f);
                m->b0_3[f].a01r = w_prior * 3.0f * (u0r * u1r + u0i * u1i);
                m->b0_3[f].a01i = w_prior * 3.0f * (u0i * u1r - u0r * u1i);
                m->b0_3[f].a02r = w_prior * 3.0f * (u0r * u2r + u0i * u2i);
                m->b0_3[f].a02i = w_prior * 3.0f * (u0i * u2r - u0r * u2i);
                m->b0_3[f].a12r = w_prior * 3.0f * (u1r * u2r + u1i * u2i);
                m->b0_3[f].a12i = w_prior * 3.0f * (u1i * u2r - u1r * u2i);
                m->b0_sum[f]    = w_prior;
            }
            m->anchor_tau  = m->prior.tdoa_sec[2];
            m->anchor_conf = 0.6f * m->prior.confidence;
        }
    } else {
        const size_t nmat = (size_t) MICS_BINS * (size_t) (K * K);
        memset(m->phi_ssK_r, 0, nmat * sizeof(float));
        memset(m->phi_ssK_i, 0, nmat * sizeof(float));
        memset(m->phi_nnK_r, 0, nmat * sizeof(float));
        memset(m->phi_nnK_i, 0, nmat * sizeof(float));
    }
}

void ore_mics_reset(ore_mics * m, const ore_mics_prior * prior) {
    if (!m) return;
    memset(m->dec_hist, 0, sizeof(m->dec_hist));
    m->dec_phase = 0;
    memset(m->int_hist, 0, sizeof(m->int_hist));
    memset(m->ref_lp_hist, 0, sizeof(m->ref_lp_hist));
    memset(m->ref_48_hist, 0, sizeof(m->ref_48_hist));
    memset(m->ref_48_delay, 0, sizeof(m->ref_48_delay));
    m->ref_48_delay_pos = 0;
    memset(m->hp_ring, 0, sizeof(m->hp_ring));
    m->hp_ring_pos    = 0;
    m->hi_gain_smooth = 1.0f;

    memset(m->in_buf, 0, sizeof(m->in_buf));
    m->in_fill          = 0;
    memset(m->ola_buf, 0, sizeof(m->ola_buf));
    m->samples_in_16k   = 0;
    m->frames_processed = 0;

    for (int c = 0; c < ORE_MICS_MAX_CHANNELS; ++c) {
        m->ch_rms_ema[c]    = 0.0f;
        m->ch_clip_ema[c]   = 0.0f;
        m->ch_dead[c]       = 0;
        m->ch_clipped[c]    = 0;
        m->ch_ever_alive[c] = 0;
    }
    m->active_mask      = (1 << m->channels) - 1;
    m->ref_channel      = 0;
    m->noise_floor_sp   = 0.0f;
    m->speech_peak_sp   = 0.0f;
    m->used_voice_lock    = 0;
    m->vl_replayed_once   = 0;
    m->prev_stats_mask    = (1 << m->channels) - 1;
    m->anchor_tau         = 0.0f;
    m->anchor_conf        = 0.0f;
    m->owner_frames_acc   = 0.0f;
    m->owner_frames_total = 0.0f;
    m->room_frames_acc    = 0.0f;

    for (int s = 0; s < MICS_RING_FRAMES; ++s) {
        m->ring_frame_idx[s]   = -1;
        m->ring_active_mask[s] = 0;
        m->ring_vl_applied[s]  = 0;
        m->ring_blind_p[s]     = 0.5f;
    }

    if (prior && ore_mics_prior_is_valid(prior, m->channels)) {
        m->has_prior = 1;
        m->prior     = *prior;
    } else {
        m->has_prior = 0;
        ore_mics_prior_init(&m->prior, m->channels);
    }
    m->has_rtf_prior = 0;
    for (int c = 0; c < ORE_MICS_MAX_CHANNELS; ++c) m->rtf_gain[c] = 1.0f;
    streaming_seed_from_prior(m);
}

ore_mics * ore_mics_open(const ore_mics_config * cfg) {
    if (!cfg) return NULL;
    if (cfg->sample_rate != 16000 && cfg->sample_rate != 48000) return NULL;
    const int K = (cfg->channels == 0) ? ORE_MICS_DEFAULT_CHANNELS : cfg->channels;
    if (K < 2 || K > ORE_MICS_MAX_CHANNELS) return NULL;

    // Compute exact single-block size so all allocations happen ONCE here (< 2 MB).
    size_t off = align64(sizeof(struct ore_mics));
    size_t off_phi_ss3 = 0, off_phi_nn3 = 0, off_b0_3 = 0, off_b1_3 = 0;
    size_t off_ssK_r = 0, off_ssK_i = 0, off_nnK_r = 0, off_nnK_i = 0;
    if (K == 3) {
        off_phi_ss3 = off; off += align64(sizeof(herm3_t) * MICS_BINS);
        off_phi_nn3 = off; off += align64(sizeof(herm3_t) * MICS_BINS);
        off_b0_3    = off; off += align64(sizeof(herm3_t) * MICS_BINS);
        off_b1_3    = off; off += align64(sizeof(herm3_t) * MICS_BINS);
    } else {
        const size_t msz = sizeof(float) * (size_t) MICS_BINS * (size_t) (K * K);
        off_ssK_r = off; off += align64(msz);
        off_ssK_i = off; off += align64(msz);
        off_nnK_r = off; off += align64(msz);
        off_nnK_i = off; off += align64(msz);
    }
    const size_t off_ws    = off; off += align64(sizeof(float) * MICS_BINS);
    const size_t off_wn    = off; off += align64(sizeof(float) * MICS_BINS);
    const size_t off_b0s   = off; off += align64(sizeof(float) * MICS_BINS);
    const size_t off_b1s   = off; off += align64(sizeof(float) * MICS_BINS);
    const size_t w_sz      = sizeof(float) * (size_t) MICS_BINS * (size_t) K;
    const size_t off_wcr   = off; off += align64(w_sz);
    const size_t off_wci   = off; off += align64(w_sz);
    const size_t off_wtr   = off; off += align64(w_sz);
    const size_t off_wti   = off; off += align64(w_sz);
    const size_t ring_sz   = sizeof(float) * (size_t) MICS_RING_FRAMES * (size_t) MICS_BINS * (size_t) K;
    const size_t off_rzr   = off; off += align64(ring_sz);
    const size_t off_rzi   = off; off += align64(ring_sz);
    const size_t off_rdr   = off; off += align64(w_sz);
    const size_t off_rdi   = off; off += align64(w_sz);
    const size_t off_rlam  = off; off += align64(sizeof(float) * MICS_BINS);

    uint8_t * block = (uint8_t *) ore_alloc(off);
    if (!block) return NULL;

    ore_mics * m    = (ore_mics *) block;
    m->total_bytes  = off;
    m->sample_rate  = cfg->sample_rate;
    m->channels     = K;
    m->want_48k_out = (cfg->sample_rate == 48000 && cfg->want_48k_out) ? 1 : 0;

    if (K == 3) {
        m->phi_ss3 = (herm3_t *) (block + off_phi_ss3);
        m->phi_nn3 = (herm3_t *) (block + off_phi_nn3);
        m->b0_3    = (herm3_t *) (block + off_b0_3);
        m->b1_3    = (herm3_t *) (block + off_b1_3);
    } else {
        m->phi_ssK_r = (float *) (block + off_ssK_r);
        m->phi_ssK_i = (float *) (block + off_ssK_i);
        m->phi_nnK_r = (float *) (block + off_nnK_r);
        m->phi_nnK_i = (float *) (block + off_nnK_i);
    }
    m->w_sum_s   = (float *) (block + off_ws);
    m->w_sum_n   = (float *) (block + off_wn);
    m->b0_sum    = (float *) (block + off_b0s);
    m->b1_sum    = (float *) (block + off_b1s);
    m->w_cur_re  = (float *) (block + off_wcr);
    m->w_cur_im  = (float *) (block + off_wci);
    m->w_tgt_re  = (float *) (block + off_wtr);
    m->w_tgt_im  = (float *) (block + off_wti);
    m->ring_z_re = (float *) (block + off_rzr);
    m->ring_z_im = (float *) (block + off_rzi);
    m->rtf_d_re  = (float *) (block + off_rdr);
    m->rtf_d_im  = (float *) (block + off_rdi);
    m->rtf_lam   = (float *) (block + off_rlam);

    mics_fft_plan_init(&m->fft);
    mics_fir3_init(&m->fir3);
    ore_mics_reset(m, cfg->prior);
    return m;
}

void ore_mics_close(ore_mics * m) {
    if (!m) return;
    ore_free(m);
}

size_t ore_mics_memory_bytes(const ore_mics * m) { return m ? m->total_bytes : 0; }

int ore_mics_latency_samples_16k(const ore_mics * m) {
    if (!m) return 0;
    return MICS_FFT_N - MICS_HOP;  // 1536 samples (96 ms)
}

static void streaming_clear_cov_stats(ore_mics * m) {
    const int K = m->channels;
    if (K == 3) {
        memset(m->phi_ss3, 0, sizeof(herm3_t) * MICS_BINS);
        memset(m->phi_nn3, 0, sizeof(herm3_t) * MICS_BINS);
        memset(m->b0_3, 0, sizeof(herm3_t) * MICS_BINS);
        memset(m->b1_3, 0, sizeof(herm3_t) * MICS_BINS);
        for (int f = 0; f < MICS_BINS; ++f) {
            m->w_sum_s[f] = 0.0f;
            m->w_sum_n[f] = 0.0f;
            m->b0_3[f].d0 = m->b0_3[f].d1 = m->b0_3[f].d2 = 1.0f;
            m->b1_3[f].d0 = m->b1_3[f].d1 = m->b1_3[f].d2 = 1.0f;
            m->b0_sum[f]  = 1.0f;
            m->b1_sum[f]  = 1.0f;
        }
    } else {
        const size_t nmat = (size_t) MICS_BINS * (size_t) (K * K);
        memset(m->phi_ssK_r, 0, nmat * sizeof(float));
        memset(m->phi_ssK_i, 0, nmat * sizeof(float));
        memset(m->phi_nnK_r, 0, nmat * sizeof(float));
        memset(m->phi_nnK_i, 0, nmat * sizeof(float));
        for (int f = 0; f < MICS_BINS; ++f) {
            m->w_sum_s[f] = 0.0f;
            m->w_sum_n[f] = 0.0f;
        }
    }
    m->owner_frames_acc = 0.0f;
    m->room_frames_acc  = 0.0f;
}

// Updates causal cACGMM + Souden covariances for one STFT frame `z_re/z_im` with
// scalar owner probability `mark_p` in [0.001, 0.999] and active channel bitmask.
static void streaming_update_stats_frame(
    ore_mics * m, const float * z_re, const float * z_im, int active_mask, float mark_p) {
    // If a previously dead/clipped channel just became active in the statistics
    // timeline (whether blind or lagged Voice Lock!), reset covariance accumulators
    // so all active channels share the exact same denominator (zero bias!).
    if ((active_mask & ~m->prev_stats_mask) != 0 && (m->owner_frames_acc + m->room_frames_acc) > 1.0f) {
        streaming_clear_cov_stats(m);
    }
    m->prev_stats_mask = active_mask;

    const int   K      = m->channels;
    const float mp     = mics_clampf(mark_p, 0.002f, 0.998f);
    const float mn     = 1.0f - mp;
    // Exponential forgetting per 32 ms frame: ~1.2 s time constant for owner (tracks
    // head movement cleanly!), ~2.0 s for room/stranger (stable nulling!).
    const float lam_s  = 0.974f;
    const float lam_n  = 0.984f;
    const float lam_b0 = 0.970f;
    const float lam_b1 = 0.980f;

    m->owner_frames_acc   = m->owner_frames_acc * lam_s + mp;
    m->owner_frames_total += mp;
    m->room_frames_acc    = m->room_frames_acc * lam_n + mn;

    if (K == 3) {
        const float m0 = (active_mask & 1) ? 1.0f : 0.0f;
        const float m1 = (active_mask & 2) ? 1.0f : 0.0f;
        const float m2 = (active_mask & 4) ? 1.0f : 0.0f;
        const int   n_act = (active_mask & 1) + ((active_mask >> 1) & 1) + ((active_mask >> 2) & 1);
        const float Kf = (float) ORE_MAX(n_act, 1);

        for (int f = 0; f < MICS_BINS; ++f) {
            const float z0r = z_re[f * 3 + 0] * m0, z0i = z_im[f * 3 + 0] * m0;
            const float z1r = z_re[f * 3 + 1] * m1, z1i = z_im[f * 3 + 1] * m1;
            const float z2r = z_re[f * 3 + 2] * m2, z2i = z_im[f * 3 + 2] * m2;
            const float p0  = z0r * z0r + z0i * z0i;
            const float p1  = z1r * z1r + z1i * z1i;
            const float p2  = z2r * z2r + z2i * z2i;
            const float psum = p0 + p1 + p2;
            if (!(psum > 1e-18f)) continue;

            // Normalize to complex unit vector u = z / ||z|| for causal cACGMM
            const float inv_n = 1.0f / sqrtf(psum + 1e-24f);
            const float u0r = z0r * inv_n, u0i = z0i * inv_n;
            const float u1r = z1r * inv_n, u1i = z1i * inv_n;
            const float u2r = z2r * inv_n, u2i = z2i * inv_n;

            float g0 = mp;
            float q0 = 1.0f, q1 = 1.0f;
            if (n_act >= 2 && m->b0_sum[f] > 2.0f && m->b1_sum[f] > 2.0f) {
                herm3_t b0 = m->b0_3[f];
                herm3_t b1 = m->b1_3[f];
                const float inv0 = 1.0f / (m->b0_sum[f] + 1e-6f);
                const float inv1 = 1.0f / (m->b1_sum[f] + 1e-6f);
                b0.d0 = (active_mask & 1) ? (b0.d0 * inv0 + 1e-4f) : 1.0f;
                b0.d1 = (active_mask & 2) ? (b0.d1 * inv0 + 1e-4f) : 1.0f;
                b0.d2 = (active_mask & 4) ? (b0.d2 * inv0 + 1e-4f) : 1.0f;
                b0.a01r *= inv0 * m0 * m1; b0.a01i *= inv0 * m0 * m1;
                b0.a02r *= inv0 * m0 * m2; b0.a02i *= inv0 * m0 * m2;
                b0.a12r *= inv0 * m1 * m2; b0.a12i *= inv0 * m1 * m2;

                b1.d0 = (active_mask & 1) ? (b1.d0 * inv1 + 1e-4f) : 1.0f;
                b1.d1 = (active_mask & 2) ? (b1.d1 * inv1 + 1e-4f) : 1.0f;
                b1.d2 = (active_mask & 4) ? (b1.d2 * inv1 + 1e-4f) : 1.0f;
                b1.a01r *= inv1 * m0 * m1; b1.a01i *= inv1 * m0 * m1;
                b1.a02r *= inv1 * m0 * m2; b1.a02i *= inv1 * m0 * m2;
                b1.a12r *= inv1 * m1 * m2; b1.a12i *= inv1 * m1 * m2;

                chol3_t L0, L1;
                if (chol3_factor(&b0, &L0) && chol3_factor(&b1, &L1)) {
                    q0 = chol3_quad(&L0, u0r, u0i, u1r, u1i, u2r, u2i);
                    q1 = chol3_quad(&L1, u0r, u0i, u1r, u1i, u2r, u2i);
                    const float ll0 = logf(mp + 1e-6f) - L0.logdet - Kf * logf(q0);
                    const float ll1 = logf(mn + 1e-6f) - L1.logdet - Kf * logf(q1);
                    const float d   = mics_clampf(ll0 - ll1, -12.0f, 12.0f);
                    g0              = 1.0f / (1.0f + expf(-d));
                }
            }
            const float g1 = 1.0f - g0;

            // Update causal directional matrices B0, B1
            const float wb0 = Kf * g0 / (q0 + 1e-3f);
            const float wb1 = Kf * g1 / (q1 + 1e-3f);
            const float u00 = u0r * u0r + u0i * u0i;
            const float u11 = u1r * u1r + u1i * u1i;
            const float u22 = u2r * u2r + u2i * u2i;
            const float u01r = u0r * u1r + u0i * u1i, u01i = u0i * u1r - u0r * u1i;
            const float u02r = u0r * u2r + u0i * u2i, u02i = u0i * u2r - u0r * u2i;
            const float u12r = u1r * u2r + u1i * u2i, u12i = u1i * u2r - u1r * u2i;

            herm3_t * B0 = &m->b0_3[f];
            B0->d0   = B0->d0 * lam_b0 + wb0 * u00;
            B0->d1   = B0->d1 * lam_b0 + wb0 * u11;
            B0->d2   = B0->d2 * lam_b0 + wb0 * u22;
            B0->a01r = B0->a01r * lam_b0 + wb0 * u01r;
            B0->a01i = B0->a01i * lam_b0 + wb0 * u01i;
            B0->a02r = B0->a02r * lam_b0 + wb0 * u02r;
            B0->a02i = B0->a02i * lam_b0 + wb0 * u02i;
            B0->a12r = B0->a12r * lam_b0 + wb0 * u12r;
            B0->a12i = B0->a12i * lam_b0 + wb0 * u12i;
            m->b0_sum[f] = m->b0_sum[f] * lam_b0 + g0;

            herm3_t * B1 = &m->b1_3[f];
            B1->d0   = B1->d0 * lam_b1 + wb1 * u00;
            B1->d1   = B1->d1 * lam_b1 + wb1 * u11;
            B1->d2   = B1->d2 * lam_b1 + wb1 * u22;
            B1->a01r = B1->a01r * lam_b1 + wb1 * u01r;
            B1->a01i = B1->a01i * lam_b1 + wb1 * u01i;
            B1->a02r = B1->a02r * lam_b1 + wb1 * u02r;
            B1->a02i = B1->a02i * lam_b1 + wb1 * u02i;
            B1->a12r = B1->a12r * lam_b1 + wb1 * u12r;
            B1->a12i = B1->a12i * lam_b1 + wb1 * u12i;
            m->b1_sum[f] = m->b1_sum[f] * lam_b1 + g1;

            // Update Souden covariance matrices: Phi_ss weighted by G0 * mark, Phi_nn by G1 * (1 - mark)
            const float ws   = g0 * mp;
            const float wn   = g1 * mn;
            const float z01r = z0r * z1r + z0i * z1i, z01i = z0i * z1r - z0r * z1i;
            const float z02r = z0r * z2r + z0i * z2i, z02i = z0i * z2r - z0r * z2i;
            const float z12r = z1r * z2r + z1i * z2i, z12i = z1i * z2r - z1r * z2i;

            herm3_t * PS = &m->phi_ss3[f];
            PS->d0   = PS->d0 * lam_s + ws * p0;
            PS->d1   = PS->d1 * lam_s + ws * p1;
            PS->d2   = PS->d2 * lam_s + ws * p2;
            PS->a01r = PS->a01r * lam_s + ws * z01r;
            PS->a01i = PS->a01i * lam_s + ws * z01i;
            PS->a02r = PS->a02r * lam_s + ws * z02r;
            PS->a02i = PS->a02i * lam_s + ws * z02i;
            PS->a12r = PS->a12r * lam_s + ws * z12r;
            PS->a12i = PS->a12i * lam_s + ws * z12i;
            m->w_sum_s[f] = m->w_sum_s[f] * lam_s + ws;

            herm3_t * PN = &m->phi_nn3[f];
            PN->d0   = PN->d0 * lam_n + wn * p0;
            PN->d1   = PN->d1 * lam_n + wn * p1;
            PN->d2   = PN->d2 * lam_n + wn * p2;
            PN->a01r = PN->a01r * lam_n + wn * z01r;
            PN->a01i = PN->a01i * lam_n + wn * z01i;
            PN->a02r = PN->a02r * lam_n + wn * z02r;
            PN->a02i = PN->a02i * lam_n + wn * z02i;
            PN->a12r = PN->a12r * lam_n + wn * z12r;
            PN->a12i = PN->a12i * lam_n + wn * z12i;
            m->w_sum_n[f] = m->w_sum_n[f] * lam_n + wn;
        }
    } else {
        for (int f = 0; f < MICS_BINS; ++f) {
            float * psr = m->phi_ssK_r + (size_t) f * (size_t) (K * K);
            float * psi = m->phi_ssK_i + (size_t) f * (size_t) (K * K);
            float * pnr = m->phi_nnK_r + (size_t) f * (size_t) (K * K);
            float * pni = m->phi_nnK_i + (size_t) f * (size_t) (K * K);
            for (int i = 0; i < K; ++i) {
                const float zr_i = (active_mask & (1 << i)) ? z_re[f * K + i] : 0.0f;
                const float zi_i = (active_mask & (1 << i)) ? z_im[f * K + i] : 0.0f;
                for (int j = 0; j < K; ++j) {
                    const float zr_j = (active_mask & (1 << j)) ? z_re[f * K + j] : 0.0f;
                    const float zi_j = (active_mask & (1 << j)) ? z_im[f * K + j] : 0.0f;
                    const float cr   = zr_i * zr_j + zi_i * zi_j;
                    const float ci   = zi_i * zr_j - zr_i * zi_j;
                    const int   idx  = i * K + j;
                    psr[idx]         = psr[idx] * lam_s + mp * cr;
                    psi[idx]         = psi[idx] * lam_s + mp * ci;
                    pnr[idx]         = pnr[idx] * lam_n + mn * cr;
                    pni[idx]         = pni[idx] * lam_n + mn * ci;
                }
            }
            m->w_sum_s[f] = m->w_sum_s[f] * lam_s + mp;
            m->w_sum_n[f] = m->w_sum_n[f] * lam_n + mn;
        }
    }
}

// Re-solves target MVDR weights across all bins using current normalized covariances.
static void streaming_solve_weights(ore_mics * m) {
    const int K   = m->channels;
    const int ref = m->ref_channel;
    const int msk = m->active_mask;

    if (K == 3) {
        for (int f = 0; f < MICS_BINS; ++f) {
            const float ws = m->w_sum_s[f];
            const float wn = m->w_sum_n[f];
            float       wr[3] = { 0.0f, 0.0f, 0.0f };
            float       wi[3] = { 0.0f, 0.0f, 0.0f };
            wr[ref]           = 1.0f;

            // Smooth warmup confidence: starts at 0 (pure mic 0!), ramps to 1 once
            // enough owner and room/noise frames have been observed.
            const float rtf_l = m->has_rtf_prior ? m->rtf_lam[f] : 0.0f;
            float conf = mics_minf(ws / 2.5f, wn / 2.5f);
            // If we have a remembered prior and room statistics are ready, allow
            // early prior-guided beamforming after just ~150 ms of room!
            if (m->has_rtf_prior && rtf_l > 0.05f && wn >= 1.5f) {
                const float c_rtf = mics_minf(1.0f, wn / 2.5f) * rtf_l;
                if (c_rtf > conf) conf = c_rtf;
            } else if (m->has_prior && ws < 2.0f && wn >= 2.0f) {
                conf = mics_minf(1.0f, wn / 3.0f) * m->prior.confidence;
            }
            conf = mics_clampf(conf, 0.0f, 1.0f);

            if (conf > 0.01f) {
                herm3_t ps, pn;
                const float inv_n = 1.0f / (wn + 1e-6f);
                pn.d0   = m->phi_nn3[f].d0 * inv_n;
                pn.d1   = m->phi_nn3[f].d1 * inv_n;
                pn.d2   = m->phi_nn3[f].d2 * inv_n;
                pn.a01r = m->phi_nn3[f].a01r * inv_n;
                pn.a01i = m->phi_nn3[f].a01i * inv_n;
                pn.a02r = m->phi_nn3[f].a02r * inv_n;
                pn.a02i = m->phi_nn3[f].a02i * inv_n;
                pn.a12r = m->phi_nn3[f].a12r * inv_n;
                pn.a12i = m->phi_nn3[f].a12i * inv_n;

                if (ws >= 0.5f) {
                    const float inv_s = 1.0f / (ws + 1e-6f);
                    ps.d0   = m->phi_ss3[f].d0 * inv_s;
                    ps.d1   = m->phi_ss3[f].d1 * inv_s;
                    ps.d2   = m->phi_ss3[f].d2 * inv_s;
                    ps.a01r = m->phi_ss3[f].a01r * inv_s;
                    ps.a01i = m->phi_ss3[f].a01i * inv_s;
                    ps.a02r = m->phi_ss3[f].a02r * inv_s;
                    ps.a02i = m->phi_ss3[f].a02i * inv_s;
                    ps.a12r = m->phi_ss3[f].a12r * inv_s;
                    ps.a12i = m->phi_ss3[f].a12i * inv_s;
                } else {
                    memset(&ps, 0, sizeof(ps));
                }

                // Fuse dense 1,025-bin RTF prior persistently, or compact 16-band prior during warmup
                if (m->has_rtf_prior && rtf_l > 1e-4f) {
                    const float dr[3] = { m->rtf_d_re[f * 3 + 0], m->rtf_d_re[f * 3 + 1], m->rtf_d_re[f * 3 + 2] };
                    const float di[3] = { m->rtf_d_im[f * 3 + 0], m->rtf_d_im[f * 3 + 1], m->rtf_d_im[f * 3 + 2] };
                    const float dn2   = dr[0]*dr[0] + di[0]*di[0] + dr[1]*dr[1] + di[1]*di[1] + dr[2]*dr[2] + di[2]*di[2] + 1e-12f;
                    const float tr_s  = ps.d0 + ps.d1 + ps.d2;
                    const float tr_n  = pn.d0 + pn.d1 + pn.d2;
                    const float sc    = (tr_s > 1e-14f ? tr_s : mics_maxf(tr_n, 1e-8f)) / dn2;
                    const float pw    = mics_minf(rtf_l / mics_maxf(1.0f - rtf_l, 0.05f), 16.0f) * sc;
                    herm3_add_rank1(&ps, pw, dr, di);
                    const float r_load = 0.012f * rtf_l * (tr_n / 3.0f);
                    pn.d0 += r_load; pn.d1 += r_load; pn.d2 += r_load;
                } else if (m->has_prior && ws < 8.0f) {
                    const float hz    = (float) f * (16000.0f / (float) MICS_FFT_N);
                    float       dr[4], di[4];
                    eval_prior_rtf(&m->prior, 3, hz, dr, di);
                    const float pw    = mics_maxf(pn.d0 + pn.d1 + pn.d2, 1e-8f) * (1.0f - ws / 8.0f) * m->prior.confidence;
                    herm3_add_rank1(&ps, pw, dr, di);
                }

                solve_souden_mvdr3(&ps, &pn, msk, ref, 30.0f, wr, wi);
                // Blend between baseline (frame-0 DAS if dense prior, else plain ref) and MVDR by `conf`
                if (m->has_rtf_prior && rtf_l > 0.05f && conf < 0.99f) {
                    for (int c = 0; c < 3; ++c) {
                        const float br = m->w_tgt_re[f * 3 + c];
                        const float bi = m->w_tgt_im[f * 3 + c];
                        wr[c]          = br + conf * (wr[c] - br);
                        wi[c]          = bi + conf * (wi[c] - bi);
                    }
                } else {
                    for (int c = 0; c < 3; ++c) {
                        const float er = (c == ref) ? 1.0f : 0.0f;
                        wr[c]          = er + conf * (wr[c] - er);
                        wi[c]          = conf * wi[c];
                    }
                }
            } else if (m->has_rtf_prior && rtf_l > 0.05f) {
                // Keep frame-0 cold-start RTF weights until room statistics warm up
                continue;
            }
            for (int c = 0; c < 3; ++c) {
                m->w_tgt_re[f * 3 + c] = wr[c];
                m->w_tgt_im[f * 3 + c] = wi[c];
            }
        }
    } else {
        for (int f = 0; f < MICS_BINS; ++f) {
            const float ws = m->w_sum_s[f];
            const float wn = m->w_sum_n[f];
            float       conf = mics_clampf(mics_minf(ws / 2.5f, wn / 2.5f), 0.0f, 1.0f);
            float       wr[ORE_MICS_MAX_CHANNELS], wi[ORE_MICS_MAX_CHANNELS];
            for (int c = 0; c < K; ++c) {
                wr[c] = (c == ref) ? 1.0f : 0.0f;
                wi[c] = 0.0f;
            }
            if (conf > 0.01f) {
                float psr[16], psi[16], pnr[16], pni[16];
                const float inv_s = 1.0f / (ws + 1e-6f);
                const float inv_n = 1.0f / (wn + 1e-6f);
                const size_t off  = (size_t) f * (size_t) (K * K);
                for (int i = 0; i < K * K; ++i) {
                    psr[i] = m->phi_ssK_r[off + (size_t) i] * inv_s;
                    psi[i] = m->phi_ssK_i[off + (size_t) i] * inv_s;
                    pnr[i] = m->phi_nnK_r[off + (size_t) i] * inv_n;
                    pni[i] = m->phi_nnK_i[off + (size_t) i] * inv_n;
                }
                solve_souden_mvdrK(K, psr, psi, pnr, pni, msk, ref, 20.0f, wr, wi);
                for (int c = 0; c < K; ++c) {
                    const float er = (c == ref) ? 1.0f : 0.0f;
                    wr[c]          = er + conf * (wr[c] - er);
                    wi[c]          = conf * wi[c];
                }
            }
            for (int c = 0; c < K; ++c) {
                m->w_tgt_re[f * K + c] = wr[c];
                m->w_tgt_im[f * K + c] = wi[c];
            }
        }
    }
}

// Speech-band energy of the newest frame over the tracked noise floor.
static float streaming_track_snr(ore_mics * m, const float * z_re, const float * z_im) {
    const int K   = m->channels;
    const int ref = m->ref_channel;
    // Speech band: 250..3500 Hz -> bins 32..448
    double e_sp = 0.0;
    for (int f = 32; f <= 448; ++f) {
        const float r = z_re[f * K + ref], i = z_im[f * K + ref];
        e_sp += (double) (r * r + i * i);
    }
    const float sp = (float) e_sp;
    if (m->frames_processed == 0) {
        m->noise_floor_sp = sp;
        m->speech_peak_sp = sp;
    } else {
        // Fast downward, slow upward noise floor tracker
        if (sp < m->noise_floor_sp) {
            m->noise_floor_sp = 0.70f * m->noise_floor_sp + 0.30f * sp;
        } else {
            m->noise_floor_sp = 0.992f * m->noise_floor_sp + 0.008f * sp;
        }
        if (sp > m->speech_peak_sp) {
            m->speech_peak_sp = 0.70f * m->speech_peak_sp + 0.30f * sp;
        } else {
            m->speech_peak_sp = 0.995f * m->speech_peak_sp + 0.005f * sp;
        }
    }
    return sp / (m->noise_floor_sp + 1e-12f);
}

// Estimates immediate blind owner probability for the newest frame when Voice Lock
// marks are absent: combines speech-band energy over noise floor (`snr_lin`), GCC-PHAT
// nearness & front-hemisphere TDOA, and optional remembered device prior!
static float streaming_blind_mark(ore_mics * m, const float * z_re, const float * z_im, float snr_lin) {
    const int K = m->channels;

    // 1. Prior spatial match (if we have a remembered owner direction for this Mac!)
    // Use 900..3800 Hz (bins 115..486) where array spacing has real angular selectivity
    // so an off-axis stranger at low frequencies cannot match the owner prior!
    float prior_align = 0.5f;
    if (m->has_prior && K >= 2) {
        double cos_sum = 0.0;
        int    cnt     = 0;
        for (int f = 115; f <= 486; f += 6) {
            const float hz = (float) f * (16000.0f / (float) MICS_FFT_N);
            float       dr[ORE_MICS_MAX_CHANNELS], di[ORE_MICS_MAX_CHANNELS];
            eval_prior_rtf(&m->prior, K, hz, dr, di);
            float dot_r = 0.0f, dot_i = 0.0f, nd = 0.0f, nz = 0.0f;
            for (int c = 0; c < K; ++c) {
                if (!(m->active_mask & (1 << c))) continue;
                const float zr = z_re[f * K + c], zi = z_im[f * K + c];
                dot_r += dr[c] * zr + di[c] * zi;
                dot_i += dr[c] * zi - di[c] * zr;
                nd += dr[c] * dr[c] + di[c] * di[c];
                nz += zr * zr + zi * zi;
            }
            if (nd > 1e-9f && nz > 1e-18f) {
                cos_sum += (double) ((dot_r * dot_r + dot_i * dot_i) / (nd * nz));
                ++cnt;
            }
        }
        if (cnt > 0) prior_align = (float) (cos_sum / (double) cnt);
    }

    // 2. GCC-PHAT near-field directness & front-hemisphere check between outer healthy mics
    int ca = -1, cb = -1;
    for (int c = 0; c < K; ++c) {
        if (m->active_mask & (1 << c)) {
            if (ca < 0) ca = c;
            cb = c;
        }
    }
    float gcc_peak = 0.0f, tau = 0.0f;
    if (ca >= 0 && cb > ca) {
        gcc_peak = compute_gcc_phat(z_re, z_im, K, ca, cb, &tau);
    }

    // Near-front owner sits roughly broadside (|tau| <= 80 us); stranger at 90 deg
    // has much larger |tau| (for d = 3..10 cm, 2d/c = 175..583 us!).
    const float target_tau = (m->anchor_conf > 0.25f) ? m->anchor_tau : 0.0f;
    const float dtau       = fabsf(tau - target_tau);
    const float dir_score  = expf(-(dtau * dtau) / (2.0f * 0.000055f * 0.000055f));
    const float lvl_score  = mics_clampf((snr_lin - 1.25f) / 3.5f, 0.0f, 1.0f);
    const float near_score = mics_clampf((gcc_peak - 0.10f) / 0.22f, 0.0f, 1.0f);

    // Update blind key-down anchor direction when a strong near-front voice is heard
    if (gcc_peak > 0.22f && fabsf(tau) <= 0.00009f && snr_lin > 1.8f) {
        const float a  = (m->anchor_conf < 0.3f) ? 0.35f : 0.08f;
        m->anchor_tau  = m->anchor_tau + a * (tau - m->anchor_tau);
        m->anchor_conf = mics_minf(1.0f, m->anchor_conf + 0.12f);
    }

    float p = 0.03f + 0.90f * dir_score * near_score * (0.35f + 0.65f * lvl_score);
    if (m->has_prior) {
        const float p_prior = mics_clampf((prior_align - 0.68f) / 0.24f, 0.0f, 1.0f);
        p                   = 0.03f + 0.92f * (0.45f * p_prior + 0.55f * dir_score * near_score) * (0.35f + 0.65f * lvl_score);
    }
    // Always penalize clearly off-axis coherent speakers (stranger at 90 deg!)
    if (gcc_peak > 0.15f && dtau > 0.000085f) {
        p *= 0.06f;
    }
    return mics_clampf(p, 0.02f, 0.96f);
}

// Processes one complete 16 kHz STFT hop (512 samples) from `m->in_buf`.
// Writes `MICS_HOP` (512) mono 16 kHz output samples into `out_hop_16k`.
// When `is_flush` is nonzero, skips health/statistics updates so synthetic
// zero-padded flush frames never corrupt channel health, ref_channel, or priors.
static void streaming_step_hop(ore_mics * m, float out_hop_16k[MICS_HOP], int is_flush) {
    const int K = m->channels;

    // 1. Per-channel health analysis on the newly arrived 512-sample hop tail
    int any_late_wake = 0;
    if (!is_flush) {
        float hop_rms[ORE_MICS_MAX_CHANNELS] = { 0 };
        float max_rms                        = 0.0f;
        int   prev_dead[ORE_MICS_MAX_CHANNELS];
        for (int c = 0; c < K; ++c) {
            prev_dead[c] = m->ch_dead[c];
            const float * hop   = m->in_buf[c] + (MICS_FFT_N - MICS_HOP);
            double        sq    = 0.0;
            int           clips = 0;
            for (int i = 0; i < MICS_HOP; ++i) {
                const float v  = hop[i];
                const float av = fabsf(v);
                sq += (double) v * (double) v;
                if (av >= 0.985f) {
                    ++clips;
                } else if (i >= 2 && av > 0.18f && fabsf(v - hop[i - 1]) < 1e-6f && fabsf(v - hop[i - 2]) < 1e-6f) {
                    ++clips;
                }
            }
            hop_rms[c] = sqrtf((float) (sq / (double) MICS_HOP));
            if (hop_rms[c] > max_rms) max_rms = hop_rms[c];
            const float clip_frac = (float) clips / (float) MICS_HOP;
            m->ch_rms_ema[c]  = (m->frames_processed == 0) ? hop_rms[c] : (0.85f * m->ch_rms_ema[c] + 0.15f * hop_rms[c]);
            m->ch_clip_ema[c] = (clip_frac > m->ch_clip_ema[c]) ? (0.50f * m->ch_clip_ema[c] + 0.50f * clip_frac)
                                                                : (0.94f * m->ch_clip_ema[c] + 0.06f * clip_frac);
        }

        float max_ema = 0.0f;
        for (int c = 0; c < K; ++c) {
            if (m->ch_rms_ema[c] > max_ema) max_ema = m->ch_rms_ema[c];
        }

        int new_mask = 0;
        for (int c = 0; c < K; ++c) {
            const int is_dead = (hop_rms[c] < 1e-7f) || (max_ema > 1e-4f && m->ch_rms_ema[c] < 1e-3f * max_ema);
            const int is_clip = (m->ch_clip_ema[c] > 0.015f);
            m->ch_dead[c]     = is_dead;
            m->ch_clipped[c]  = is_clip;
            if (!is_dead && !is_clip) new_mask |= (1 << c);
            if (!is_dead) m->ch_ever_alive[c] = 1;
            if (prev_dead[c] && !is_dead && m->frames_processed > 2) any_late_wake = 1;
        }
        int new_ref = 0;
        if (!(new_mask & 1)) {
            for (int c = 1; c < K; ++c) {
                if (new_mask & (1 << c)) {
                    new_ref = c;
                    break;
                }
            }
        }
        m->active_mask = new_mask;
        m->ref_channel = new_ref;

        // When a late-starting channel wakes up, reset covariances cleanly so ALL active
        // channels accumulate on the exact same denominator (no artificial noise-floor mismatch!),
        // while keeping `w_cur` intact so the transition into 3-mic weights is 100% click-free.
        if (any_late_wake) {
            if (K == 3) {
                memset(m->phi_ss3, 0, sizeof(herm3_t) * MICS_BINS);
                memset(m->phi_nn3, 0, sizeof(herm3_t) * MICS_BINS);
                memset(m->b0_3, 0, sizeof(herm3_t) * MICS_BINS);
                memset(m->b1_3, 0, sizeof(herm3_t) * MICS_BINS);
                for (int f = 0; f < MICS_BINS; ++f) {
                    m->w_sum_s[f] = 0.0f;
                    m->w_sum_n[f] = 0.0f;
                    m->b0_3[f].d0 = m->b0_3[f].d1 = m->b0_3[f].d2 = 1.0f;
                    m->b1_3[f].d0 = m->b1_3[f].d1 = m->b1_3[f].d2 = 1.0f;
                    m->b0_sum[f]  = 1.0f;
                    m->b1_sum[f]  = 1.0f;
                }
            } else {
                const size_t nmat = (size_t) MICS_BINS * (size_t) (K * K);
                memset(m->phi_ssK_r, 0, nmat * sizeof(float));
                memset(m->phi_ssK_i, 0, nmat * sizeof(float));
                memset(m->phi_nnK_r, 0, nmat * sizeof(float));
                memset(m->phi_nnK_i, 0, nmat * sizeof(float));
                for (int f = 0; f < MICS_BINS; ++f) {
                    m->w_sum_s[f] = 0.0f;
                    m->w_sum_n[f] = 0.0f;
                }
            }
            m->owner_frames_acc = 0.0f;
            m->room_frames_acc  = 0.0f;
        }
    }
    const int new_ref = m->ref_channel;

    // 2. Windowed 2048-pt real FFT for each channel -> interleaved-by-channel cur_z[f*K + c]
    float bin_re[MICS_BINS], bin_im[MICS_BINS];
    for (int c = 0; c < K; ++c) {
        const float * src = m->in_buf[c];
        const float * w   = m->fft.hann;
#if ORE_ARM64
        for (int i = 0; i < MICS_FFT_N; i += 4) {
            vst1q_f32(m->fft_win + i, vmulq_f32(vld1q_f32(src + i), vld1q_f32(w + i)));
        }
#else
        for (int i = 0; i < MICS_FFT_N; ++i) m->fft_win[i] = src[i] * w[i];
#endif
        mics_rfft2048(&m->fft, m->fft_win, bin_re, bin_im, m->fft_tmp_re, m->fft_tmp_im);
        for (int f = 0; f < MICS_BINS; ++f) {
            m->cur_z_re[f * K + c] = bin_re[f];
            m->cur_z_im[f * K + c] = bin_im[f];
        }
    }

    if (!is_flush) {
        // 3. Store frame in ring buffer for late Voice Lock marks (up to 1.024 s lag)
        const int    frame_idx = m->frames_processed;
        const int    slot      = frame_idx & (MICS_RING_FRAMES - 1);
        const size_t stride    = (size_t) MICS_BINS * (size_t) K;
        memcpy(m->ring_z_re + (size_t) slot * stride, m->cur_z_re, stride * sizeof(float));
        memcpy(m->ring_z_im + (size_t) slot * stride, m->cur_z_im, stride * sizeof(float));
        m->ring_frame_idx[slot]   = frame_idx;
        m->ring_active_mask[slot] = m->active_mask;
        m->ring_vl_applied[slot]  = 0;
        const float snr_lin       = streaming_track_snr(m, m->cur_z_re, m->cur_z_im);
        m->ring_loud[slot]        = mark_loudness(snr_lin);

        // Skip blind GCC-PHAT computation once Voice Lock is actively supervising -> halves CPU!
        if (!m->used_voice_lock) {
            const float blind_p   = streaming_blind_mark(m, m->cur_z_re, m->cur_z_im, snr_lin);
            m->ring_blind_p[slot] = blind_p;
            streaming_update_stats_frame(m, m->cur_z_re, m->cur_z_im, m->active_mask, blind_p);
            if ((frame_idx & 1) == 0 || frame_idx < 8) {
                streaming_solve_weights(m);
            }
        } else if (new_ref != 0 && (frame_idx & 1) == 0) {
            streaming_solve_weights(m);
        }
    }

    // 5. Smooth beamformer weights toward target (click-free!) and apply Y = sum_c conj(W_c) * Z_c
    const float alpha_w = 0.22f;
    const float one_m_a = 1.0f - alpha_w;
    double      hi_y_e  = 0.0, hi_r_e = 0.0;

    if (K == 3) {
        for (int f = 0; f < MICS_BINS; ++f) {
            const int b = f * 3;
            float yr = 0.0f, yi = 0.0f;
            for (int c = 0; c < 3; ++c) {
                const float wr = m->w_cur_re[b + c] * one_m_a + m->w_tgt_re[b + c] * alpha_w;
                const float wi = m->w_cur_im[b + c] * one_m_a + m->w_tgt_im[b + c] * alpha_w;
                m->w_cur_re[b + c] = wr;
                m->w_cur_im[b + c] = wi;
                const float zr = m->cur_z_re[b + c];
                const float zi = m->cur_z_im[b + c];
                // conj(W) * Z = (wr - j*wi) * (zr + j*zi) = (wr*zr + wi*zi) + j*(wr*zi - wi*zr)
                yr += wr * zr + wi * zi;
                yi += wr * zi - wi * zr;
            }
            m->y_re[f] = yr;
            m->y_im[f] = yi;
            if (f >= 700 && f <= 960) {  // 5.5..7.5 kHz for smooth 48 kHz upper-band gain
                hi_y_e += (double) (yr * yr + yi * yi);
                const float rr = m->cur_z_re[b + new_ref], ri = m->cur_z_im[b + new_ref];
                hi_r_e += (double) (rr * rr + ri * ri);
            }
        }
    } else {
        for (int f = 0; f < MICS_BINS; ++f) {
            const int b = f * K;
            float yr = 0.0f, yi = 0.0f;
            for (int c = 0; c < K; ++c) {
                const float wr = m->w_cur_re[b + c] * one_m_a + m->w_tgt_re[b + c] * alpha_w;
                const float wi = m->w_cur_im[b + c] * one_m_a + m->w_tgt_im[b + c] * alpha_w;
                m->w_cur_re[b + c] = wr;
                m->w_cur_im[b + c] = wi;
                const float zr = m->cur_z_re[b + c];
                const float zi = m->cur_z_im[b + c];
                yr += wr * zr + wi * zi;
                yi += wr * zi - wi * zr;
            }
            m->y_re[f] = yr;
            m->y_im[f] = yi;
            if (f >= 700 && f <= 960) {
                hi_y_e += (double) (yr * yr + yi * yi);
                const float rr = m->cur_z_re[b + new_ref], ri = m->cur_z_im[b + new_ref];
                hi_r_e += (double) (rr * rr + ri * ri);
            }
        }
    }

    if (hi_r_e > 1e-12) {
        const float g_hi  = mics_clampf(sqrtf((float) (hi_y_e / (hi_r_e + 1e-12))), 0.15f, 1.0f);
        m->hi_gain_smooth = 0.75f * m->hi_gain_smooth + 0.25f * g_hi;
    }

    // 6. Inverse 2048-pt real FFT + Hann synthesis window + COLA (1/1.5) overlap-add
    mics_irfft2048(&m->fft, m->y_re, m->y_im, m->fft_win, m->fft_tmp_re, m->fft_tmp_im);
    const float cola_inv = 2.0f / 3.0f;  // exact 1/1.5 for 75%-overlap Hann^2
    const float * w      = m->fft.hann;
#if ORE_ARM64
    const float32x4_t vc = vdupq_n_f32(cola_inv);
    for (int i = 0; i < MICS_FFT_N; i += 4) {
        float32x4_t s = vmulq_f32(vmulq_f32(vld1q_f32(m->fft_win + i), vld1q_f32(w + i)), vc);
        vst1q_f32(m->ola_buf + i, vaddq_f32(vld1q_f32(m->ola_buf + i), s));
    }
#else
    for (int i = 0; i < MICS_FFT_N; ++i) {
        m->ola_buf[i] += m->fft_win[i] * w[i] * cola_inv;
    }
#endif
    memcpy(out_hop_16k, m->ola_buf, sizeof(float) * MICS_HOP);
    memmove(m->ola_buf, m->ola_buf + MICS_HOP, sizeof(float) * (MICS_FFT_N - MICS_HOP));
    memset(m->ola_buf + (MICS_FFT_N - MICS_HOP), 0, sizeof(float) * MICS_HOP);

    // Shift analysis input buffers left by one hop
    for (int c = 0; c < K; ++c) {
        memmove(m->in_buf[c], m->in_buf[c] + MICS_HOP, sizeof(float) * (MICS_FFT_N - MICS_HOP));
    }
    if (!is_flush) m->frames_processed += 1;
}

// Interpolates one 16 kHz sample `s16` into 3 samples @ 48 kHz and adds aligned HP residual.
ORE_INLINE void streaming_emit_48k_triplet(
    ore_mics * m, float s16, float * out_48k, int cap_48k, int * w48) {
    const int B = MICS_FIR_TAPS / 3;  // 15
    memmove(m->int_hist + 1, m->int_hist, (size_t) (B - 1) * sizeof(float));
    m->int_hist[0] = s16;
    for (int ph = 0; ph < 3; ++ph) {
        float lo = 0.0f;
        const float * h = m->fir3.h_int[ph];
        for (int k = 0; k < B; ++k) lo += h[k] * m->int_hist[k];
        const float hp = m->hp_ring[m->hp_ring_pos];
        if (out_48k && *w48 < cap_48k) {
            out_48k[*w48] = lo + m->hi_gain_smooth * hp;
            *w48 += 1;
        }
        m->hp_ring_pos = (m->hp_ring_pos + 1 == MICS_D48_STFT) ? 0 : (m->hp_ring_pos + 1);
    }
}

// Pushes one 48 kHz frame of K channels into the 3:1 decimator; when phase hits 2,
// produces one 16 kHz sample per channel and updates the 48 kHz HP residual ring.
static int streaming_push_48k_frame(
    ore_mics * m, const float sample_k[ORE_MICS_MAX_CHANNELS], float out_16k_k[ORE_MICS_MAX_CHANNELS]) {
    const int K = m->channels;
    for (int c = 0; c < K; ++c) {
        memmove(m->dec_hist[c] + 1, m->dec_hist[c], (MICS_FIR_TAPS - 1) * sizeof(float));
        m->dec_hist[c][0] = sample_k[c];
    }
    if (m->want_48k_out) {
        const float ref_s = sample_k[m->ref_channel];
        memmove(m->ref_48_hist + 1, m->ref_48_hist, (MICS_FIR_TAPS - 1) * sizeof(float));
        m->ref_48_hist[0] = ref_s;
        m->ref_48_delay[m->ref_48_delay_pos] = ref_s;
        m->ref_48_delay_pos = (m->ref_48_delay_pos + 1) % (MICS_FIR_HALF * 2 + 1);
    }
    m->dec_phase += 1;
    if (m->dec_phase < 3) return 0;
    m->dec_phase = 0;

    const float * h = m->fir3.h_dec;
    for (int c = 0; c < K; ++c) {
        float acc = 0.0f;
        const float * x = m->dec_hist[c];
#if ORE_ARM64
        float32x4_t v0 = vdupq_n_f32(0.0f), v1 = vdupq_n_f32(0.0f);
        for (int k = 0; k < 40; k += 8) {
            v0 = vfmaq_f32(v0, vld1q_f32(h + k), vld1q_f32(x + k));
            v1 = vfmaq_f32(v1, vld1q_f32(h + k + 4), vld1q_f32(x + k + 4));
        }
        acc = vaddvq_f32(vaddq_f32(v0, v1));
        for (int k = 40; k < MICS_FIR_TAPS; ++k) acc += h[k] * x[k];
#else
        for (int k = 0; k < MICS_FIR_TAPS; ++k) acc += h[k] * x[k];
#endif
        out_16k_k[c] = acc;
    }

    if (m->want_48k_out) {
        // Compute LP(ref_48) and push HP(ref_48) = ref_48[n - 44] - interp3(decim3(ref_48))
        // into the STFT-aligned HP ring buffer.
        const int B = MICS_FIR_TAPS / 3;
        memmove(m->ref_lp_hist + 1, m->ref_lp_hist, (size_t) (B - 1) * sizeof(float));
        m->ref_lp_hist[0] = out_16k_k[m->ref_channel];
        const int dlen = MICS_FIR_HALF * 2 + 1;
        for (int ph = 0; ph < 3; ++ph) {
            float lp = 0.0f;
            const float * hi = m->fir3.h_int[ph];
            for (int k = 0; k < B; ++k) lp += hi[k] * m->ref_lp_hist[k];
            // Delayed original ref_48 by 44 - (2 - ph) samples
            const int back = (MICS_FIR_HALF * 2) - (2 - ph);
            int       idx  = m->ref_48_delay_pos - 1 - back;
            while (idx < 0) idx += dlen;
            const float hp = m->ref_48_delay[idx % dlen] - lp;
            // Write into hp_ring at current write position (exact 4608 samples ahead of read)
            const int wpos = (m->hp_ring_pos + (m->in_fill * 3 + ph)) % MICS_D48_STFT;
            m->hp_ring[wpos] = hp;
        }
    }
    return 1;
}

static ore_status streaming_process_common(
    ore_mics * m, const float * in_interleaved, const float * const * in_planar, int n_frames,
    float * out_16k, int cap_16k, int * out_n_16k,
    float * out_48k, int cap_48k, int * out_n_48k) {
    if (out_n_16k) *out_n_16k = 0;
    if (out_n_48k) *out_n_48k = 0;
    if (!m || n_frames < 0) return ORE_ERR_INVALID;
    if (n_frames == 0) return ORE_OK;
    if (!in_interleaved && !in_planar) return ORE_ERR_INVALID;
    if (!out_16k || cap_16k < 0) return ORE_ERR_INVALID;

    const int K   = m->channels;
    int       w16 = 0;
    int       w48 = 0;
    float     hop_out[MICS_HOP];

    for (int i = 0; i < n_frames; ++i) {
        float s_in[ORE_MICS_MAX_CHANNELS];
        if (in_interleaved) {
            for (int c = 0; c < K; ++c) s_in[c] = mics_sanitize(in_interleaved[(size_t) i * (size_t) K + (size_t) c]);
        } else {
            for (int c = 0; c < K; ++c) s_in[c] = mics_sanitize(in_planar[c][i]);
        }

        float s16[ORE_MICS_MAX_CHANNELS];
        if (m->sample_rate == 48000) {
            if (!streaming_push_48k_frame(m, s_in, s16)) continue;
        } else {
            for (int c = 0; c < K; ++c) s16[c] = s_in[c];
        }

        const int pos = (MICS_FFT_N - MICS_HOP) + m->in_fill;
        for (int c = 0; c < K; ++c) m->in_buf[c][pos] = s16[c];
        m->in_fill += 1;
        m->samples_in_16k += 1;

        if (m->in_fill == MICS_HOP) {
            m->in_fill = 0;
            streaming_step_hop(m, hop_out, 0);
            const int copy = ORE_MIN(MICS_HOP, cap_16k - w16);
            if (copy > 0) {
                memcpy(out_16k + w16, hop_out, (size_t) copy * sizeof(float));
                w16 += copy;
            }
            if (m->want_48k_out && out_48k) {
                for (int j = 0; j < MICS_HOP; ++j) {
                    streaming_emit_48k_triplet(m, hop_out[j], out_48k, cap_48k, &w48);
                }
            }
        }
    }

    if (out_n_16k) *out_n_16k = w16;
    if (out_n_48k) *out_n_48k = w48;
    return ORE_OK;
}

ore_status ore_mics_process_interleaved(
    ore_mics * m, const float * in_interleaved, int n_frames,
    float * out_16k, int cap_16k, int * out_n_16k,
    float * out_48k, int cap_48k, int * out_n_48k) {
    return streaming_process_common(m, in_interleaved, NULL, n_frames,
                                    out_16k, cap_16k, out_n_16k, out_48k, cap_48k, out_n_48k);
}

ore_status ore_mics_process_planar(
    ore_mics * m, const float * const * in_planar, int n_frames,
    float * out_16k, int cap_16k, int * out_n_16k,
    float * out_48k, int cap_48k, int * out_n_48k) {
    return streaming_process_common(m, NULL, in_planar, n_frames,
                                    out_16k, cap_16k, out_n_16k, out_48k, cap_48k, out_n_48k);
}

ore_status ore_mics_flush(
    ore_mics * m, float * out_16k, int cap_16k, int * out_n_16k,
    float * out_48k, int cap_48k, int * out_n_48k) {
    if (out_n_16k) *out_n_16k = 0;
    if (out_n_48k) *out_n_48k = 0;
    if (!m || !out_16k || cap_16k < 0) return ORE_ERR_INVALID;

    // Push zero tail of (MICS_FFT_N - MICS_HOP + remaining) samples to drain exact OLA tail.
    const int rem_in   = m->in_fill;
    const int tail_16k = (MICS_FFT_N - MICS_HOP) + (rem_in > 0 ? (MICS_HOP - rem_in) : 0);
    const int K        = m->channels;
    float     zeros[ORE_MICS_MAX_CHANNELS] = { 0 };
    int       w16 = 0, w48 = 0;
    float     hop_out[MICS_HOP];

    const int n_steps = (m->sample_rate == 48000) ? (tail_16k * 3) : tail_16k;
    for (int i = 0; i < n_steps; ++i) {
        float s16[ORE_MICS_MAX_CHANNELS] = { 0 };
        if (m->sample_rate == 48000) {
            if (!streaming_push_48k_frame(m, zeros, s16)) continue;
        }
        const int pos = (MICS_FFT_N - MICS_HOP) + m->in_fill;
        for (int c = 0; c < K; ++c) m->in_buf[c][pos] = 0.0f;
        m->in_fill += 1;
        if (m->in_fill == MICS_HOP) {
            m->in_fill = 0;
            streaming_step_hop(m, hop_out, 1);
            const int copy = ORE_MIN(MICS_HOP, cap_16k - w16);
            if (copy > 0) {
                memcpy(out_16k + w16, hop_out, (size_t) copy * sizeof(float));
                w16 += copy;
            }
            if (m->want_48k_out && out_48k) {
                for (int j = 0; j < MICS_HOP; ++j) {
                    streaming_emit_48k_triplet(m, hop_out[j], out_48k, cap_48k, &w48);
                }
            }
        }
    }
    if (out_n_16k) *out_n_16k = w16;
    if (out_n_48k) *out_n_48k = w48;
    return ORE_OK;
}

ore_status ore_mics_push_mark(
    ore_mics * m, int64_t start_sample_16k, int64_t end_sample_16k, float owner_prob) {
    if (!m || end_sample_16k <= start_sample_16k || !mics_isfinite(owner_prob)) return ORE_ERR_INVALID;
    const float p = mics_clampf(owner_prob, 0.002f, 0.998f);

    // First Voice Lock mark in this take: reset blind statistics cleanly (preserving
    // any device prior) so an early stranger cannot pollute Voice-Lock-supervised stats,
    // and let the buffered 1.024 s ring frames be replayed with real Voice Lock marks!
    if (!m->used_voice_lock) {
        m->used_voice_lock    = 1;
        m->vl_replayed_once   = 1;
        m->owner_frames_total = 0.0f;
        streaming_clear_cov_stats(m);
    }

    // Find all buffered STFT frames whose center lies in [start_sample_16k, end_sample_16k).
    // Frame `fidx` has its window ending at `(fidx + 1) * MICS_HOP`, center at `(fidx + 1)*H - N/2`.
    // In causal streaming, the hop pushed at frame `fidx` corresponds to samples
    // `[fidx * H, (fidx + 1) * H)` of the 16 kHz input stream!
    const size_t stride = (size_t) MICS_BINS * (size_t) m->channels;
    int          updated = 0;
    // Process in chronological order
    const int oldest = ORE_MAX(0, m->frames_processed - MICS_RING_FRAMES);
    for (int fidx = oldest; fidx < m->frames_processed; ++fidx) {
        const int slot = fidx & (MICS_RING_FRAMES - 1);
        if (m->ring_frame_idx[slot] != fidx || m->ring_vl_applied[slot]) continue;
        const int64_t center = (int64_t) fidx * MICS_HOP + MICS_HOP / 2;
        if (center >= start_sample_16k && center < end_sample_16k) {
            const float * zr = m->ring_z_re + (size_t) slot * stride;
            const float * zi = m->ring_z_im + (size_t) slot * stride;
            streaming_update_stats_frame(m, zr, zi, m->ring_active_mask[slot], p * m->ring_loud[slot]);
            m->ring_vl_applied[slot] = 1;
            ++updated;
        }
    }
    if (updated > 0) {
        streaming_solve_weights(m);
    }
    return ORE_OK;
}

ore_status ore_mics_push_fddt(ore_mics * m, int first_step, const float * fddt_4xT, int n_steps) {
    if (!m || first_step < 0 || n_steps < 0 || (!fddt_4xT && n_steps > 0)) return ORE_ERR_INVALID;
    for (int s = 0; s < n_steps; ++s) {
        const float * row = fddt_4xT + (size_t) s * 4u;
        const float   p   = ore_mics_mark_from_fddt_row(row[0], row[1], row[2], row[3]);
        const int64_t a   = (int64_t) (first_step + s) * 1280;
        const int64_t b   = a + 1280;
        ore_mics_push_mark(m, a, b, p);
    }
    return ORE_OK;
}

// Extracts 16-band RTF + broadband TDOA/gain from a 3x3 or KxK Phi_ss table and blends into `inout_prior`.
static int export_prior_from_phi_ss3(
    const herm3_t * phi_ss, const float * w_sum_s, float owner_frames, ore_mics_prior * inout_prior) {
    if (!inout_prior || owner_frames < 8.0f) return 0;

    // Estimate broadband TDOA and gain ratio of ch 1, 2 relative to ch 0 from 300..2500 Hz
    float tdoa[ORE_MICS_MAX_CHANNELS] = { 0 };
    float gain[ORE_MICS_MAX_CHANNELS] = { 1.0f, 1.0f, 1.0f, 1.0f };
    double p0_tot = 0.0, p1_tot = 0.0, p2_tot = 0.0;
    for (int f = 38; f <= 320; ++f) {
        if (w_sum_s[f] < 1.0f) continue;
        p0_tot += (double) phi_ss[f].d0;
        p1_tot += (double) phi_ss[f].d1;
        p2_tot += (double) phi_ss[f].d2;
    }
    if (p0_tot < 1e-12 || p1_tot < 1e-12 || p2_tot < 1e-12) return 0;
    gain[1] = mics_clampf(sqrtf((float) (p1_tot / p0_tot)), 0.1f, 10.0f);
    gain[2] = mics_clampf(sqrtf((float) (p2_tot / p0_tot)), 0.1f, 10.0f);

    // Phase-slope TDOA from adjacent bins: sum_f conj(h(f)) * h(f+1)
    for (int c = 1; c < 3; ++c) {
        double sr = 0.0, si = 0.0;
        for (int f = 38; f < 320; ++f) {
            if (w_sum_s[f] < 1.0f || w_sum_s[f + 1] < 1.0f) continue;
            // h_c(f) = Phi_ss[c, 0] / Phi_ss[0, 0] = conj(a0c) / d0
            const float h0r = (c == 1 ? phi_ss[f].a01r : phi_ss[f].a02r) / (phi_ss[f].d0 + 1e-12f);
            const float h0i = -(c == 1 ? phi_ss[f].a01i : phi_ss[f].a02i) / (phi_ss[f].d0 + 1e-12f);
            const float h1r = (c == 1 ? phi_ss[f + 1].a01r : phi_ss[f + 1].a02r) / (phi_ss[f + 1].d0 + 1e-12f);
            const float h1i = -(c == 1 ? phi_ss[f + 1].a01i : phi_ss[f + 1].a02i) / (phi_ss[f + 1].d0 + 1e-12f);
            sr += (double) (h0r * h1r + h0i * h1i);
            si += (double) (h0r * h1i - h0i * h1r);
        }
        const float dphi = atan2f((float) si, (float) sr);
        const float df   = 16000.0f / (float) MICS_FFT_N;
        tdoa[c]          = mics_clampf(-dphi / (2.0f * (float) M_PI * df), -0.002f, 0.002f);
    }

    float rtf_re[ORE_MICS_PRIOR_BANDS][ORE_MICS_MAX_CHANNELS];
    float rtf_im[ORE_MICS_PRIOR_BANDS][ORE_MICS_MAX_CHANNELS];
    memset(rtf_re, 0, sizeof(rtf_re));
    memset(rtf_im, 0, sizeof(rtf_im));
    for (int b = 0; b < ORE_MICS_PRIOR_BANDS; ++b) {
        const float hz = k_prior_hz[b];
        int         fc = (int) (hz * (float) MICS_FFT_N / 16000.0f + 0.5f);
        if (fc < 1) fc = 1;
        if (fc >= MICS_BINS) fc = MICS_BINS - 1;
        const int   lo = ORE_MAX(1, fc - 2);
        const int   hi = ORE_MIN(MICS_BINS - 1, fc + 2);
        double d0s = 0.0, a01r = 0.0, a01i = 0.0, a02r = 0.0, a02i = 0.0;
        for (int f = lo; f <= hi; ++f) {
            d0s += (double) phi_ss[f].d0;
            a01r += (double) phi_ss[f].a01r;
            a01i += (double) phi_ss[f].a01i;
            a02r += (double) phi_ss[f].a02r;
            a02i += (double) phi_ss[f].a02i;
        }
        rtf_re[b][0] = 1.0f;
        rtf_im[b][0] = 0.0f;
        if (d0s > 1e-14) {
            // h_c = Phi_ss[c, 0] / Phi_ss[0, 0] = conj(a0c) / d0
            rtf_re[b][1] = (float) (a01r / d0s);
            rtf_im[b][1] = (float) (-a01i / d0s);
            rtf_re[b][2] = (float) (a02r / d0s);
            rtf_im[b][2] = (float) (-a02i / d0s);
        } else {
            rtf_re[b][1] = 1.0f;
            rtf_re[b][2] = 1.0f;
        }
    }

    const float new_conf = mics_clampf(owner_frames / 30.0f, 0.2f, 1.0f);
    if (!ore_mics_prior_is_valid(inout_prior, 3)) {
        ore_mics_prior_init(inout_prior, 3);
        inout_prior->confidence = new_conf;
        inout_prior->takes      = 1.0f;
        for (int c = 0; c < 3; ++c) {
            inout_prior->tdoa_sec[c]   = tdoa[c];
            inout_prior->gain_ratio[c] = gain[c];
            for (int b = 0; b < ORE_MICS_PRIOR_BANDS; ++b) {
                inout_prior->rtf_re[b][c] = rtf_re[b][c];
                inout_prior->rtf_im[b][c] = rtf_im[b][c];
            }
        }
    } else {
        const float alpha       = 0.35f;
        inout_prior->takes      = mics_minf(inout_prior->takes + 1.0f, 1000.0f);
        inout_prior->confidence = mics_minf(1.0f, inout_prior->confidence * (1.0f - alpha) + new_conf * alpha + 0.10f);
        for (int c = 0; c < 3; ++c) {
            inout_prior->tdoa_sec[c]   += alpha * (tdoa[c] - inout_prior->tdoa_sec[c]);
            inout_prior->gain_ratio[c] += alpha * (gain[c] - inout_prior->gain_ratio[c]);
            for (int b = 0; b < ORE_MICS_PRIOR_BANDS; ++b) {
                inout_prior->rtf_re[b][c] += alpha * (rtf_re[b][c] - inout_prior->rtf_re[b][c]);
                inout_prior->rtf_im[b][c] += alpha * (rtf_im[b][c] - inout_prior->rtf_im[b][c]);
            }
        }
    }
    return 1;
}

int ore_mics_export_prior(const ore_mics * m, ore_mics_prior * inout_prior) {
    if (!m || !inout_prior || m->channels != 3) return 0;
    if ((m->active_mask & 7) != 7) return 0;  // don't poison device prior with dead/clipped take!
    return export_prior_from_phi_ss3(m->phi_ss3, m->w_sum_s, m->owner_frames_total, inout_prior);
}

void ore_mics_get_stats(const ore_mics * m, ore_mics_stats * out) {
    if (!out) return;
    memset(out, 0, sizeof(*out));
    if (!m) return;
    out->active_channels_mask = m->active_mask;
    out->ref_channel          = m->ref_channel;
    out->used_voice_lock      = m->used_voice_lock;
    out->frames_processed     = m->frames_processed;
    out->owner_frames         = m->owner_frames_acc;
    out->room_frames          = m->room_frames_acc;
    for (int c = 0; c < ORE_MICS_MAX_CHANNELS; ++c) {
        out->channel_dead[c]    = m->ch_dead[c];
        out->channel_clipped[c] = m->ch_clipped[c];
    }
}

void ore_mics_set_rtf_prior(ore_mics * m, const ore_mics_rtf_prior * rtf_prior) {
    if (!m) return;
    const int K = m->channels;
    if (!rtf_prior || !ore_mics_rtf_prior_is_valid(rtf_prior, K)) {
        m->has_rtf_prior = 0;
        return;
    }
    for (int f = 0; f < MICS_BINS; ++f) {
        m->rtf_lam[f] = mics_clampf(rtf_prior->lambda[f], 0.0f, 0.98f);
        for (int c = 0; c < K; ++c) {
            m->rtf_d_re[f * K + c] = rtf_prior->rtf_re[f][c];
            m->rtf_d_im[f * K + c] = rtf_prior->rtf_im[f][c];
        }
    }
    for (int c = 0; c < K; ++c) m->rtf_gain[c] = rtf_prior->gain_ratio[c];
    m->has_rtf_prior = 1;
    if (K >= 3) {
        m->anchor_tau  = rtf_prior->tdoa_sec[2];
        m->anchor_conf = 0.7f * rtf_prior->confidence;
    }
    // Seed causal cACGMM B0 from dense 1,025-bin RTF when starting fresh
    if (K == 3 && m->frames_processed == 0) {
        for (int f = 0; f < MICS_BINS; ++f) {
            const float lf = m->rtf_lam[f];
            if (lf < 0.05f) continue;
            const float w_pr = 4.0f * lf;
            const float d0r = m->rtf_d_re[f * 3 + 0], d0i = m->rtf_d_im[f * 3 + 0];
            const float d1r = m->rtf_d_re[f * 3 + 1], d1i = m->rtf_d_im[f * 3 + 1];
            const float d2r = m->rtf_d_re[f * 3 + 2], d2i = m->rtf_d_im[f * 3 + 2];
            const float n2  = d0r*d0r + d0i*d0i + d1r*d1r + d1i*d1i + d2r*d2r + d2i*d2i + 1e-9f;
            const float inv = 1.0f / sqrtf(n2);
            const float u[3]  = { d0r * inv, d1r * inv, d2r * inv };
            const float ui[3] = { d0i * inv, d1i * inv, d2i * inv };
            m->b0_3[f].d0   = w_pr * (3.0f * (u[0]*u[0] + ui[0]*ui[0]) + 0.08f);
            m->b0_3[f].d1   = w_pr * (3.0f * (u[1]*u[1] + ui[1]*ui[1]) + 0.08f);
            m->b0_3[f].d2   = w_pr * (3.0f * (u[2]*u[2] + ui[2]*ui[2]) + 0.08f);
            m->b0_3[f].a01r = w_pr * 3.0f * (u[0]*u[1] + ui[0]*ui[1]);
            m->b0_3[f].a01i = w_pr * 3.0f * (ui[0]*u[1] - u[0]*ui[1]);
            m->b0_3[f].a02r = w_pr * 3.0f * (u[0]*u[2] + ui[0]*ui[2]);
            m->b0_3[f].a02i = w_pr * 3.0f * (ui[0]*u[2] - u[0]*ui[2]);
            m->b0_3[f].a12r = w_pr * 3.0f * (u[1]*u[2] + ui[1]*ui[2]);
            m->b0_3[f].a12i = w_pr * 3.0f * (ui[1]*u[2] - u[1]*ui[2]);
            m->b0_sum[f]    = w_pr;
        }
    }
    // Cold-start frame-0 distortionless weights immediately active!
    build_prior_das_weights(K, m->active_mask, m->ref_channel,
                            m->rtf_d_re, m->rtf_d_im, m->rtf_lam, m->rtf_gain,
                            m->w_tgt_re, m->w_tgt_im);
    if (m->frames_processed == 0) {
        const size_t w_sz = sizeof(float) * (size_t) MICS_BINS * (size_t) K;
        memcpy(m->w_cur_re, m->w_tgt_re, w_sz);
        memcpy(m->w_cur_im, m->w_tgt_im, w_sz);
    }
}

// =============================================================================
// 2. EXACT OFFLINE SECOND PASS (cACGMM + Souden MVDR, < 30 ms for 10 s w/ NEON)
// =============================================================================

// Decimates one 48 kHz planar channel to 16 kHz with exact zero-phase-centered
// alignment (compensating the 22-sample group delay).
static void offline_decimate_3x(const mics_fir3 * fir, const float * in48, int n48, float * out16, int n16) {
    const float * h = fir->h_dec;
    for (int i = 0; i < n16; ++i) {
        const int center = i * 3;
        float     acc    = 0.0f;
        const int k0     = center - MICS_FIR_HALF;
        if (k0 >= 0 && k0 + MICS_FIR_TAPS <= n48) {
            const float * x = in48 + k0;
#if ORE_ARM64
            float32x4_t v0 = vdupq_n_f32(0.0f), v1 = vdupq_n_f32(0.0f);
            for (int k = 0; k < 40; k += 8) {
                v0 = vfmaq_f32(v0, vld1q_f32(h + k), vld1q_f32(x + k));
                v1 = vfmaq_f32(v1, vld1q_f32(h + k + 4), vld1q_f32(x + k + 4));
            }
            acc = vaddvq_f32(vaddq_f32(v0, v1));
            for (int k = 40; k < MICS_FIR_TAPS; ++k) acc += h[k] * x[k];
#else
            for (int k = 0; k < MICS_FIR_TAPS; ++k) acc += h[k] * x[k];
#endif
        } else {
            for (int k = 0; k < MICS_FIR_TAPS; ++k) {
                const int idx = k0 + k;
                if (idx >= 0 && idx < n48) acc += h[k] * in48[idx];
            }
        }
        out16[i] = acc;
    }
}

// Enrolls one quiet multi-channel take (16 kHz or 48 kHz planar) into a full-band
// 1,025-bin `ore_mics_rtf_prior` using energy-based in-take pause subtraction,
// 3-bin cross-spectral smoothing, and exact weighted Welford inter-take variance.
int ore_mics_rtf_prior_enroll(
    ore_mics_rtf_prior *  inout_prior,
    int                   sample_rate,
    int                   channels,
    const float * const * in_planar,
    int                   n_samples) {
    if (!inout_prior || !in_planar || n_samples <= 0) return 0;
    if (sample_rate != 16000 && sample_rate != 48000) return 0;
    const int K = (channels == 0) ? ORE_MICS_DEFAULT_CHANNELS : channels;
    if (K < 2 || K > ORE_MICS_MAX_CHANNELS) return 0;
    for (int c = 0; c < K; ++c) {
        if (!in_planar[c]) return 0;
    }

    const int n16 = (sample_rate == 48000) ? (n_samples / 3) : n_samples;
    if (n16 < MICS_FFT_N + MICS_HOP * 7) return 0;

    mics_fft_plan fft;
    mics_fir3     fir;
    mics_fft_plan_init(&fft);
    mics_fir3_init(&fir);

    float * ch16[ORE_MICS_MAX_CHANNELS] = { NULL };
    for (int c = 0; c < K; ++c) {
        ch16[c] = (float *) ore_alloc((size_t) n16 * sizeof(float));
        if (!ch16[c]) {
            for (int j = 0; j < c; ++j) ore_free(ch16[j]);
            return 0;
        }
        if (sample_rate == 48000) {
            offline_decimate_3x(&fir, in_planar[c], n_samples, ch16[c], n16);
        } else {
            for (int i = 0; i < n16; ++i) ch16[c][i] = mics_sanitize(in_planar[c][i]);
        }
    }

    // Reject takes with any dead or heavily clipped channel so prior is never poisoned.
    float ch_rms[ORE_MICS_MAX_CHANNELS] = { 0 };
    float max_rms = 0.0f;
    int   healthy = 1;
    for (int c = 0; c < K; ++c) {
        double sq = 0.0;
        int clips = 0;
        for (int i = 0; i < n16; ++i) {
            const float v  = ch16[c][i];
            const float av = fabsf(v);
            sq += (double) v * (double) v;
            if (av >= 0.985f) ++clips;
        }
        ch_rms[c] = sqrtf((float) (sq / (double) n16));
        if (ch_rms[c] > max_rms) max_rms = ch_rms[c];
        if ((float) clips / (float) n16 > 0.012f) healthy = 0;
    }
    if (max_rms < 1e-5f) healthy = 0;
    for (int c = 0; c < K; ++c) {
        if (ch_rms[c] < 1e-6f || ch_rms[c] < 1e-3f * max_rms) healthy = 0;
    }
    if (!healthy) {
        for (int c = 0; c < K; ++c) ore_free(ch16[c]);
        return 0;
    }

    // Interior STFT frames (matching learn.py: full 2048-sample windows inside [0..n16))
    const int n_frames = (n16 - MICS_FFT_N) / MICS_HOP + 1;
    if (n_frames < 8) {
        for (int c = 0; c < K; ++c) ore_free(ch16[c]);
        return 0;
    }

    float * sp_pow  = (float *) ore_alloc((size_t) n_frames * sizeof(float));
    float * sp_sort = (float *) ore_alloc((size_t) n_frames * sizeof(float));
    float * s_re    = (float *) ore_alloc((size_t) MICS_BINS * (size_t) K * sizeof(float));
    float * s_im    = (float *) ore_alloc((size_t) MICS_BINS * (size_t) K * sizeof(float));
    float * n_re    = (float *) ore_alloc((size_t) MICS_BINS * (size_t) K * sizeof(float));
    float * n_im    = (float *) ore_alloc((size_t) MICS_BINS * (size_t) K * sizeof(float));
    if (!sp_pow || !sp_sort || !s_re || !s_im || !n_re || !n_im) {
        ore_free(sp_pow); ore_free(sp_sort); ore_free(s_re); ore_free(s_im); ore_free(n_re); ore_free(n_im);
        for (int c = 0; c < K; ++c) ore_free(ch16[c]);
        return 0;
    }

    float win_buf[MICS_FFT_N];
    float tmp_re[MICS_FFT_HALF], tmp_im[MICS_FFT_HALF];
    float bin_re[ORE_MICS_MAX_CHANNELS][MICS_BINS];
    float bin_im[ORE_MICS_MAX_CHANNELS][MICS_BINS];

    // Pass 1: channel-0 speech-band power (120..3500 Hz -> bins 15..448) for in-take pauses
    for (int t = 0; t < n_frames; ++t) {
        const float * x = ch16[0] + t * MICS_HOP;
        for (int i = 0; i < MICS_FFT_N; ++i) win_buf[i] = x[i] * fft.hann[i];
        mics_rfft2048(&fft, win_buf, bin_re[0], bin_im[0], tmp_re, tmp_im);
        double sum = 0.0;
        for (int f = 15; f <= 448; ++f) {
            sum += (double) (bin_re[0][f] * bin_re[0][f] + bin_im[0][f] * bin_im[0][f]);
        }
        sp_pow[t]  = (float) (sum / 434.0);
        sp_sort[t] = sp_pow[t];
    }

    // Insertion/selection sort for 20th and 75th quantiles
    for (int i = 0; i < n_frames - 1; ++i) {
        int m = i;
        for (int j = i + 1; j < n_frames; ++j) {
            if (sp_sort[j] < sp_sort[m]) m = j;
        }
        const float sw = sp_sort[i]; sp_sort[i] = sp_sort[m]; sp_sort[m] = sw;
    }
    const float lo = sp_sort[(int) ((float) (n_frames - 1) * 0.20f)];
    const float hi = sp_sort[(int) ((float) (n_frames - 1) * 0.75f)];
    if (!(hi > 4.0f * lo) || !(hi > 1e-14f)) {
        ore_free(sp_pow); ore_free(sp_sort); ore_free(s_re); ore_free(s_im); ore_free(n_re); ore_free(n_im);
        for (int c = 0; c < K; ++c) ore_free(ch16[c]);
        return 0;
    }

    // Pass 2: accumulate column-0 cross-spectra E_talk[Z_c * conj(Z_0)] and E_pause[Z_c * conj(Z_0)]
    double w_talk_sum  = 0.0;
    double w_pause_sum = 0.0;
    for (int t = 0; t < n_frames; ++t) {
        const float wt = mics_clampf((sp_pow[t] - lo) / (hi - lo + 1e-18f), 0.0f, 1.0f);
        const float wp = (sp_pow[t] <= lo) ? 1.0f : 0.0f;
        if (wt <= 1e-5f && wp <= 1e-5f) continue;
        w_talk_sum  += (double) wt;
        w_pause_sum += (double) wp;
        for (int c = 0; c < K; ++c) {
            const float * x = ch16[c] + t * MICS_HOP;
            for (int i = 0; i < MICS_FFT_N; ++i) win_buf[i] = x[i] * fft.hann[i];
            mics_rfft2048(&fft, win_buf, bin_re[c], bin_im[c], tmp_re, tmp_im);
        }
        for (int f = 0; f < MICS_BINS; ++f) {
            const float z0r = bin_re[0][f], z0i = bin_im[0][f];
            for (int c = 0; c < K; ++c) {
                const float zcr = bin_re[c][f], zci = bin_im[c][f];
                // Z_c * conj(Z_0)
                const float cr  = zcr * z0r + zci * z0i;
                const float ci  = zci * z0r - zcr * z0i;
                if (wt > 1e-5f) {
                    s_re[f * K + c] += wt * cr;
                    s_im[f * K + c] += wt * ci;
                }
                if (wp > 1e-5f) {
                    n_re[f * K + c] += wp * cr;
                    n_im[f * K + c] += wp * ci;
                }
            }
        }
    }

    if (w_talk_sum < 2.0 || w_pause_sum < 1.0) {
        ore_free(sp_pow); ore_free(sp_sort); ore_free(s_re); ore_free(s_im); ore_free(n_re); ore_free(n_im);
        for (int c = 0; c < K; ++c) ore_free(ch16[c]);
        return 0;
    }

    const float inv_t = 1.0f / (float) w_talk_sum;
    const float inv_p = 1.0f / (float) w_pause_sum;
    for (int f = 0; f < MICS_BINS; ++f) {
        for (int c = 0; c < K; ++c) {
            s_re[f * K + c] = s_re[f * K + c] * inv_t - n_re[f * K + c] * inv_p;
            s_im[f * K + c] = s_im[f * K + c] * inv_t - n_im[f * K + c] * inv_p;
        }
        n_re[f * K + 0] *= inv_p;
    }

    // Initialize prior if uninitialized / mismatched channels
    if (inout_prior->magic != ORE_MICS_RTF_PRIOR_MAGIC || inout_prior->version != ORE_MICS_RTF_PRIOR_VERSION
        || inout_prior->channels != K || inout_prior->n_bins != MICS_BINS) {
        ore_mics_rtf_prior_init(inout_prior, K);
    }

    // 3-bin cross-spectral smoothing (never phase-averaging across wide bands!) +
    // exact online weighted Welford inter-take mean & variance update.
    int valid_bins = 0;
    for (int f = 0; f < MICS_BINS; ++f) {
        const int fp = (f > 0) ? (f - 1) : 0;
        const int fn = (f + 1 < MICS_BINS) ? (f + 1) : (MICS_BINS - 1);
        float vr[ORE_MICS_MAX_CHANNELS], vi[ORE_MICS_MAX_CHANNELS];
        for (int c = 0; c < K; ++c) {
            vr[c] = 0.25f * s_re[fp * K + c] + 0.50f * s_re[f * K + c] + 0.25f * s_re[fn * K + c];
            vi[c] = 0.25f * s_im[fp * K + c] + 0.50f * s_im[f * K + c] + 0.25f * s_im[fn * K + c];
        }
        const float energy = mics_maxf(0.0f, vr[0]);
        const float nd0    = mics_maxf(0.0f, n_re[f * K + 0]);
        float       w_new  = energy / (energy + 3.0f * nd0 + 1e-16f);
        float       dr[ORE_MICS_MAX_CHANNELS], di[ORE_MICS_MAX_CHANNELS];
        dr[0] = 1.0f;
        di[0] = 0.0f;
        int plausible = (energy > 1e-16f);
        for (int c = 1; c < K; ++c) {
            dr[c] = vr[c] / (energy + 1e-20f);
            di[c] = vi[c] / (energy + 1e-20f);
            const float mg = sqrtf(dr[c] * dr[c] + di[c] * di[c]);
            if (!mics_isfinite(mg) || mg < 0.18f || mg > 3.0f) plausible = 0;
        }
        if (!plausible) {
            w_new = 0.0f;
        }
        if (w_new > 1e-4f) {
            ++valid_bins;
            const float w_old = inout_prior->sum_w[f];
            const float w_tot = w_old + w_new;
            if (w_old <= 1e-9f) {
                inout_prior->rtf_re[f][0] = 1.0f;
                inout_prior->rtf_im[f][0] = 0.0f;
                for (int c = 1; c < K; ++c) {
                    inout_prior->rtf_re[f][c] = dr[c];
                    inout_prior->rtf_im[f][c] = di[c];
                }
                inout_prior->m2[f]       = 0.0f;
                inout_prior->variance[f] = 0.0f;
            } else {
                const float ratio  = w_new / w_tot;
                float       spread = 0.0f;
                for (int c = 1; c < K; ++c) {
                    const float d1r = dr[c] - inout_prior->rtf_re[f][c];
                    const float d1i = di[c] - inout_prior->rtf_im[f][c];
                    inout_prior->rtf_re[f][c] += ratio * d1r;
                    inout_prior->rtf_im[f][c] += ratio * d1i;
                    const float d2r = dr[c] - inout_prior->rtf_re[f][c];
                    const float d2i = di[c] - inout_prior->rtf_im[f][c];
                    spread += (d1r * d2r + d1i * d2i);
                }
                spread /= (float) (K - 1);
                if (spread < 0.0f) spread = 0.0f;
                inout_prior->m2[f]       += w_new * spread;
                inout_prior->variance[f]  = inout_prior->m2[f] / w_tot;
            }
            inout_prior->sum_w[f] = w_tot;
            if (w_new > 0.10f && inout_prior->bin_takes[f] < 65000u) {
                inout_prior->bin_takes[f] += 1u;
            }
        }
    }

    ore_free(sp_pow); ore_free(sp_sort); ore_free(s_re); ore_free(s_im); ore_free(n_re); ore_free(n_im);
    for (int c = 0; c < K; ++c) ore_free(ch16[c]);

    if (valid_bins < 16) return 0;

    inout_prior->takes = mics_minf(inout_prior->takes + 1.0f, 10000.0f);
    // Recompute per-bin reliability weight lambda(f) = base(f) * mean_w / (1 + var / 0.025)
    double conf_sum = 0.0;
    int    conf_cnt = 0;
    for (int f = 0; f < MICS_BINS; ++f) {
        const float hz     = (float) f * (16000.0f / (float) MICS_FFT_N);
        const float base   = rtf_freq_base_weight(hz);
        const float mean_w = mics_clampf(inout_prior->sum_w[f] / mics_maxf(1.0f, inout_prior->takes), 0.0f, 1.0f);
        const float vdamp  = 1.0f / (1.0f + inout_prior->variance[f] / 0.025f);
        const float sdisc  = (inout_prior->bin_takes[f] < 2u) ? 0.65f : 1.0f;
        const float lf     = mics_clampf(base * mean_w * vdamp * sdisc, 0.0f, 0.98f);
        inout_prior->lambda[f] = lf;
        if (f >= 20 && f <= 192) {  // ~156..1500 Hz broadband reliability summary
            conf_sum += (double) lf;
            ++conf_cnt;
        }
    }
    inout_prior->confidence = (conf_cnt > 0) ? mics_clampf((float) (conf_sum / (double) conf_cnt), 0.05f, 1.0f) : 0.0f;

    // Update broadband gain_ratio and direct-path TDOA from learned RTF (300..2500 Hz)
    inout_prior->gain_ratio[0] = 1.0f;
    inout_prior->tdoa_sec[0]   = 0.0f;
    for (int c = 1; c < K; ++c) {
        double gsum = 0.0, gw = 0.0;
        double sr = 0.0, si = 0.0;
        for (int f = 38; f < 320; ++f) {
            const float w = inout_prior->lambda[f];
            if (w < 0.05f) continue;
            const float r0 = inout_prior->rtf_re[f][c], i0 = inout_prior->rtf_im[f][c];
            gsum += (double) w * (double) sqrtf(r0 * r0 + i0 * i0);
            gw   += (double) w;
            if (inout_prior->lambda[f + 1] >= 0.05f) {
                const float r1 = inout_prior->rtf_re[f + 1][c], i1 = inout_prior->rtf_im[f + 1][c];
                // conj(d(f)) * d(f+1) = exp(-j*2*pi*df*tau)
                sr += (double) w * (double) (r0 * r1 + i0 * i1);
                si += (double) w * (double) (r0 * i1 - i0 * r1);
            }
        }
        if (gw > 0.1) {
            inout_prior->gain_ratio[c] = mics_clampf((float) (gsum / gw), 0.18f, 3.0f);
        }
        if (sr * sr + si * si > 1e-12) {
            const float df = 16000.0f / (float) MICS_FFT_N;
            const float dp = atan2f((float) si, (float) sr);
            inout_prior->tdoa_sec[c] = mics_clampf(-dp / (2.0f * (float) M_PI * df), -0.002f, 0.002f);
        }
    }
    return 1;
}

// Reconstructs zero-lag 48 kHz mono output from beamformed `y16[n16]` + high-band
// residual of `ref48[n48]` gated by `y16/ref16` envelope.
static void offline_reconstruct_48k(
    const mics_fir3 * fir, const float * y16, const float * ref16, const float * ref48,
    int n16, int n48, float * out48) {
    const int B    = MICS_FIR_TAPS / 3;  // 15
    const int half = B / 2;              // 7
    float     hi_g = 1.0f;
    for (int i = 0; i < n16; ++i) {
        // Smooth local upper-band/broadband gain estimate every 16 samples (1 ms)
        if ((i & 15) == 0) {
            const int a = ORE_MAX(0, i - 64);
            const int b = ORE_MIN(n16, i + 64);
            float     ey = 0.0f, er = 0.0f;
            for (int j = a; j < b; ++j) {
                ey += y16[j] * y16[j];
                er += ref16[j] * ref16[j];
            }
            const float g = mics_clampf(sqrtf((ey + 1e-10f) / (er + 1e-10f)), 0.15f, 1.0f);
            hi_g          = 0.7f * hi_g + 0.3f * g;
        }
        for (int ph = 0; ph < 3; ++ph) {
            const int dst = i * 3 + ph;
            if (dst >= n48) break;
            const float * h  = fir->h_int[ph];
            float         yo = 0.0f, ro = 0.0f;
            for (int k = 0; k < B; ++k) {
                const int src = i + half - k;
                if (src >= 0 && src < n16) {
                    yo += h[k] * y16[src];
                    ro += h[k] * ref16[src];
                }
            }
            const float hp = ref48[dst] - ro;
            out48[dst]     = yo + hi_g * hp;
        }
    }
    for (int dst = n16 * 3; dst < n48; ++dst) out48[dst] = ref48[dst] * hi_g;
}

// Fast 4-wide reciprocal via NEON estimate + 1 Newton-Raphson refinement (~22-bit accuracy).
#if ORE_ARM64
ORE_INLINE float32x4_t neon_rcp4(float32x4_t x) {
    float32x4_t r = vrecpeq_f32(x);
    r             = vmulq_f32(r, vrecpsq_f32(x, r));
    return r;
}
#endif

// Offline 3-channel exact cACGMM (`directions`) on per-bin SoA arrays!
// Layout of `z_re`, `z_im`: `[F][3][T_pad]` contiguous along time `t` for NEON!
// `marks_t` is [T_pad] (shared across frequencies), avoiding a 1.3 MB [F][T_pad] copy!
// Writes refined owner posterior `G0[F][T_pad]` (in [0, 1]).
// Uses per-bin soft energy gating (`e_wt`) so silent/self-noise bins cannot flood
// class 1 with unit-norm isotropic noise, plus a fused k=0/k=1 NEON M-step.
static void offline_cacgmm3(
    const float * z_re, const float * z_im, const uint8_t * frame_mask,
    int F, int T, int T_pad, int rounds, const float * marks_t, float * G0) {
    const size_t ft_sz = (size_t) F * (size_t) T_pad;
    float * u_re    = (float *) ore_alloc(ft_sz * 3u * sizeof(float));
    float * u_im    = (float *) ore_alloc(ft_sz * 3u * sizeof(float));
    float * e_wt    = (float *) ore_alloc(ft_sz * sizeof(float));
    float * inv_q0  = (float *) ore_alloc(ft_sz * sizeof(float));
    float * inv_q1  = (float *) ore_alloc(ft_sz * sizeof(float));
    float * g0_t    = (float *) ore_alloc((size_t) T_pad * sizeof(float));
    float * g1_t    = (float *) ore_alloc((size_t) T_pad * sizeof(float));
    float * t_valid = (float *) ore_alloc((size_t) T_pad * sizeof(float));
    float * e_sum_f = (float *) ore_alloc((size_t) F * sizeof(float));
    if (!u_re || !u_im || !e_wt || !inv_q0 || !inv_q1 || !g0_t || !g1_t || !t_valid || !e_sum_f) {
        ore_free(u_re); ore_free(u_im); ore_free(e_wt); ore_free(inv_q0); ore_free(inv_q1);
        ore_free(g0_t); ore_free(g1_t); ore_free(t_valid); ore_free(e_sum_f);
        for (int f = 0; f < F; ++f) {
            memcpy(G0 + (size_t) f * (size_t) T_pad, marks_t, (size_t) T * sizeof(float));
        }
        return;
    }

    // Majority active channel mask across frames (so a late-starting channel's initial
    // zero frames do not distort B's 3-channel spatial statistics!).
    int mask_counts[8] = { 0 };
    for (int t = 0; t < T; ++t) mask_counts[frame_mask[t] & 7] += 1;
    int global_mask = 7;
    int best_mc     = -1;
    for (int m = 1; m < 8; ++m) {
        if (mask_counts[m] > best_mc) {
            best_mc     = mask_counts[m];
            global_mask = m;
        }
    }
    int n_valid_t = 0;
    for (int t = 0; t < T; ++t) {
        const int ok = ((frame_mask[t] & global_mask) == global_mask);
        t_valid[t]   = ok ? 1.0f : 0.0f;
        if (ok) ++n_valid_t;
    }
    for (int t = T; t < T_pad; ++t) t_valid[t] = 0.0f;
    if (n_valid_t < 4) {
        n_valid_t = T;
        for (int t = 0; t < T; ++t) t_valid[t] = 1.0f;
    }

    // Spatial acoustic band: ~94 Hz .. 7500 Hz (bins 12..960). Outside this band,
    // either wavelength > 3.6 m (no spatial cues) or attenuated by 7.2 kHz LPF.
    const int f_lo = 12;
    const int f_hi = ORE_MIN(F - 1, 960);

    // 1. Precompute masked unit vectors U = Z / (||Z|| + 1e-12), soft energy gate e_wt,
    //    initialize G0 and inv_q = 1 (NEON 4-wide!).
    const float gm0    = (global_mask & 1) ? 1.0f : 0.0f;
    const float gm1    = (global_mask & 2) ? 1.0f : 0.0f;
    const float gm2    = (global_mask & 4) ? 1.0f : 0.0f;
    const float inv_nv = 0.01f / (float) n_valid_t;
    for (int f = 0; f < F; ++f) {
        float * gf = G0 + (size_t) f * (size_t) T_pad;
        if (f < f_lo || f > f_hi) {
            for (int t = 0; t < T; ++t) gf[t] = mics_clampf(marks_t[t], 1e-3f, 0.999f);
            for (int t = T; t < T_pad; ++t) gf[t] = 0.0f;
            e_sum_f[f] = 1.0f;
            continue;
        }
        const size_t  fbase = (size_t) f * 3u * (size_t) T_pad;
        const float * zr0   = z_re + fbase + 0u * (size_t) T_pad;
        const float * zr1   = z_re + fbase + 1u * (size_t) T_pad;
        const float * zr2   = z_re + fbase + 2u * (size_t) T_pad;
        const float * zi0   = z_im + fbase + 0u * (size_t) T_pad;
        const float * zi1   = z_im + fbase + 1u * (size_t) T_pad;
        const float * zi2   = z_im + fbase + 2u * (size_t) T_pad;
        float *       ur0   = u_re + fbase + 0u * (size_t) T_pad;
        float *       ur1   = u_re + fbase + 1u * (size_t) T_pad;
        float *       ur2   = u_re + fbase + 2u * (size_t) T_pad;
        float *       ui0   = u_im + fbase + 0u * (size_t) T_pad;
        float *       ui1   = u_im + fbase + 1u * (size_t) T_pad;
        float *       ui2   = u_im + fbase + 2u * (size_t) T_pad;
        float *       ewf   = e_wt + (size_t) f * (size_t) T_pad;
        float *       iq0f  = inv_q0 + (size_t) f * (size_t) T_pad;
        float *       iq1f  = inv_q1 + (size_t) f * (size_t) T_pad;

        float mean_p = 0.0f;
#if ORE_ARM64
        const float32x4_t vgm0 = vdupq_n_f32(gm0), vgm1 = vdupq_n_f32(gm1), vgm2 = vdupq_n_f32(gm2);
        const float32x4_t veps = vdupq_n_f32(1e-24f);
        const float32x4_t vone = vdupq_n_f32(1.0f);
        float32x4_t       vmp  = vdupq_n_f32(0.0f);
        for (int t = 0; t < T_pad; t += 4) {
            const float32x4_t r0 = vmulq_f32(vld1q_f32(zr0 + t), vgm0);
            const float32x4_t i0 = vmulq_f32(vld1q_f32(zi0 + t), vgm0);
            const float32x4_t r1 = vmulq_f32(vld1q_f32(zr1 + t), vgm1);
            const float32x4_t i1 = vmulq_f32(vld1q_f32(zi1 + t), vgm1);
            const float32x4_t r2 = vmulq_f32(vld1q_f32(zr2 + t), vgm2);
            const float32x4_t i2 = vmulq_f32(vld1q_f32(zi2 + t), vgm2);
            float32x4_t       vp = vfmaq_f32(vmulq_f32(r0, r0), i0, i0);
            vp                   = vfmaq_f32(vfmaq_f32(vp, r1, r1), i1, i1);
            vp                   = vfmaq_f32(vfmaq_f32(vp, r2, r2), i2, i2);
            const float32x4_t inv = neon_rcp4(vsqrtq_f32(vaddq_f32(vp, veps)));
            vst1q_f32(ur0 + t, vmulq_f32(r0, inv)); vst1q_f32(ui0 + t, vmulq_f32(i0, inv));
            vst1q_f32(ur1 + t, vmulq_f32(r1, inv)); vst1q_f32(ui1 + t, vmulq_f32(i1, inv));
            vst1q_f32(ur2 + t, vmulq_f32(r2, inv)); vst1q_f32(ui2 + t, vmulq_f32(i2, inv));
            vst1q_f32(ewf + t, vp);
            vmp = vfmaq_f32(vmp, vp, vld1q_f32(t_valid + t));
            vst1q_f32(gf + t, vld1q_f32(marks_t + t));
            vst1q_f32(iq0f + t, vone);
            vst1q_f32(iq1f + t, vone);
        }
        mean_p = vaddvq_f32(vmp);
        const float32x4_t vthr = vdupq_n_f32(mean_p * inv_nv + 1e-18f);
        float32x4_t       ves  = vdupq_n_f32(0.0f);
        for (int t = 0; t < T_pad; t += 4) {
            const float32x4_t vp = vld1q_f32(ewf + t);
            const float32x4_t vw = vmulq_f32(vld1q_f32(t_valid + t), vmulq_f32(vp, neon_rcp4(vaddq_f32(vp, vthr))));
            vst1q_f32(ewf + t, vw);
            ves = vaddq_f32(ves, vw);
        }
        e_sum_f[f] = vaddvq_f32(ves) + 1e-9f;
#else
        for (int t = 0; t < T; ++t) {
            const float r0  = zr0[t] * gm0, i0 = zi0[t] * gm0;
            const float r1  = zr1[t] * gm1, i1 = zi1[t] * gm1;
            const float r2  = zr2[t] * gm2, i2 = zi2[t] * gm2;
            const float p   = r0 * r0 + i0 * i0 + r1 * r1 + i1 * i1 + r2 * r2 + i2 * i2;
            const float inv = 1.0f / (sqrtf(p) + 1e-12f);
            ur0[t] = r0 * inv; ui0[t] = i0 * inv;
            ur1[t] = r1 * inv; ui1[t] = i1 * inv;
            ur2[t] = r2 * inv; ui2[t] = i2 * inv;
            ewf[t] = p;
            mean_p += p * t_valid[t];
            gf[t]   = mics_clampf(marks_t[t], 1e-3f, 0.999f);
            iq0f[t] = 1.0f;
            iq1f[t] = 1.0f;
        }
        const float thresh = mean_p * inv_nv + 1e-18f;
        float       esum   = 0.0f;
        for (int t = 0; t < T; ++t) {
            const float p = ewf[t];
            const float w = t_valid[t] * (p / (p + thresh));
            ewf[t]        = w;
            esum += w;
        }
        e_sum_f[f] = esum + 1e-9f;
#endif
        for (int t = T; t < T_pad; ++t) {
            ur0[t] = ui0[t] = ur1[t] = ui1[t] = ur2[t] = ui2[t] = 0.0f;
            ewf[t]  = 0.0f;
            gf[t]   = 0.0f;
            iq0f[t] = 0.0f;
            iq1f[t] = 0.0f;
        }
    }

    const int   n_glob = (global_mask & 1) + ((global_mask >> 1) & 1) + ((global_mask >> 2) & 1);
    const float Kf     = (float) ORE_MAX(n_glob, 1);
    const float inv_Fb = 1.0f / (float) (f_hi - f_lo + 1);

    for (int round = 0; round < rounds; ++round) {
        memset(g0_t, 0, (size_t) T_pad * sizeof(float));
        for (int f = f_lo; f <= f_hi; ++f) {
            const float * gf = G0 + (size_t) f * (size_t) T_pad;
#if ORE_ARM64
            for (int t = 0; t < T_pad; t += 4) {
                vst1q_f32(g0_t + t, vaddq_f32(vld1q_f32(g0_t + t), vld1q_f32(gf + t)));
            }
#else
            for (int t = 0; t < T; ++t) g0_t[t] += gf[t];
#endif
        }
        for (int t = 0; t < T; ++t) {
            g0_t[t] *= inv_Fb;
            g1_t[t] = 1.0f - g0_t[t];
        }
        for (int t = T; t < T_pad; ++t) g0_t[t] = g1_t[t] = 0.0f;

        for (int f = f_lo; f <= f_hi; ++f) {
            const size_t  fbase = (size_t) f * 3u * (size_t) T_pad;
            const float * ur0   = u_re + fbase + 0u * (size_t) T_pad;
            const float * ur1   = u_re + fbase + 1u * (size_t) T_pad;
            const float * ur2   = u_re + fbase + 2u * (size_t) T_pad;
            const float * ui0   = u_im + fbase + 0u * (size_t) T_pad;
            const float * ui1   = u_im + fbase + 1u * (size_t) T_pad;
            const float * ui2   = u_im + fbase + 2u * (size_t) T_pad;
            const float * ewf   = e_wt + (size_t) f * (size_t) T_pad;
            float *       gf    = G0 + (size_t) f * (size_t) T_pad;
            float *       iq0f  = inv_q0 + (size_t) f * (size_t) T_pad;
            float *       iq1f  = inv_q1 + (size_t) f * (size_t) T_pad;

            // Fused M-step: compute U*U^H outer product ONCE per frame for both k=0 and k=1!
            float gsum0 = 0.0f, gsum1 = 0.0f;
            float a00 = 0.0f, a11 = 0.0f, a22 = 0.0f, a01r = 0.0f, a01i = 0.0f, a02r = 0.0f, a02i = 0.0f, a12r = 0.0f, a12i = 0.0f;
            float b00 = 0.0f, b11 = 0.0f, b22 = 0.0f, b01r = 0.0f, b01i = 0.0f, b02r = 0.0f, b02i = 0.0f, b12r = 0.0f, b12i = 0.0f;

#if ORE_ARM64
            float32x4_t vg0  = vdupq_n_f32(0.0f), vg1  = vdupq_n_f32(0.0f);
            float32x4_t va00 = vdupq_n_f32(0.0f), va11 = vdupq_n_f32(0.0f), va22 = vdupq_n_f32(0.0f);
            float32x4_t va01r = vdupq_n_f32(0.0f), va01i = vdupq_n_f32(0.0f);
            float32x4_t va02r = vdupq_n_f32(0.0f), va02i = vdupq_n_f32(0.0f);
            float32x4_t va12r = vdupq_n_f32(0.0f), va12i = vdupq_n_f32(0.0f);
            float32x4_t vb00 = vdupq_n_f32(0.0f), vb11 = vdupq_n_f32(0.0f), vb22 = vdupq_n_f32(0.0f);
            float32x4_t vb01r = vdupq_n_f32(0.0f), vb01i = vdupq_n_f32(0.0f);
            float32x4_t vb02r = vdupq_n_f32(0.0f), vb02i = vdupq_n_f32(0.0f);
            float32x4_t vb12r = vdupq_n_f32(0.0f), vb12i = vdupq_n_f32(0.0f);
            const float32x4_t vone = vdupq_n_f32(1.0f);
            for (int t = 0; t < T_pad; t += 4) {
                const float32x4_t ev   = vld1q_f32(ewf + t);
                const float32x4_t gv   = vld1q_f32(gf + t);
                const float32x4_t gk0  = vmulq_f32(gv, ev);
                const float32x4_t gk1  = vmulq_f32(vsubq_f32(vone, gv), ev);
                vg0                    = vaddq_f32(vg0, gk0);
                vg1                    = vaddq_f32(vg1, gk1);
                const float32x4_t w0   = vmulq_f32(gk0, vld1q_f32(iq0f + t));
                const float32x4_t w1   = vmulq_f32(gk1, vld1q_f32(iq1f + t));
                const float32x4_t r0   = vld1q_f32(ur0 + t), i0 = vld1q_f32(ui0 + t);
                const float32x4_t r1   = vld1q_f32(ur1 + t), i1 = vld1q_f32(ui1 + t);
                const float32x4_t r2   = vld1q_f32(ur2 + t), i2 = vld1q_f32(ui2 + t);
                const float32x4_t p0   = vfmaq_f32(vmulq_f32(r0, r0), i0, i0);
                const float32x4_t p1   = vfmaq_f32(vmulq_f32(r1, r1), i1, i1);
                const float32x4_t p2   = vfmaq_f32(vmulq_f32(r2, r2), i2, i2);
                const float32x4_t c01r = vfmaq_f32(vmulq_f32(r0, r1), i0, i1);
                const float32x4_t c01i = vfmsq_f32(vmulq_f32(i0, r1), r0, i1);
                const float32x4_t c02r = vfmaq_f32(vmulq_f32(r0, r2), i0, i2);
                const float32x4_t c02i = vfmsq_f32(vmulq_f32(i0, r2), r0, i2);
                const float32x4_t c12r = vfmaq_f32(vmulq_f32(r1, r2), i1, i2);
                const float32x4_t c12i = vfmsq_f32(vmulq_f32(i1, r2), r1, i2);
                va00  = vfmaq_f32(va00, w0, p0);   va11  = vfmaq_f32(va11, w0, p1);   va22  = vfmaq_f32(va22, w0, p2);
                va01r = vfmaq_f32(va01r, w0, c01r); va01i = vfmaq_f32(va01i, w0, c01i);
                va02r = vfmaq_f32(va02r, w0, c02r); va02i = vfmaq_f32(va02i, w0, c02i);
                va12r = vfmaq_f32(va12r, w0, c12r); va12i = vfmaq_f32(va12i, w0, c12i);
                vb00  = vfmaq_f32(vb00, w1, p0);   vb11  = vfmaq_f32(vb11, w1, p1);   vb22  = vfmaq_f32(vb22, w1, p2);
                vb01r = vfmaq_f32(vb01r, w1, c01r); vb01i = vfmaq_f32(vb01i, w1, c01i);
                vb02r = vfmaq_f32(vb02r, w1, c02r); vb02i = vfmaq_f32(vb02i, w1, c02i);
                vb12r = vfmaq_f32(vb12r, w1, c12r); vb12i = vfmaq_f32(vb12i, w1, c12i);
            }
            gsum0 = vaddvq_f32(vg0); gsum1 = vaddvq_f32(vg1);
            a00  = vaddvq_f32(va00);  a11  = vaddvq_f32(va11);  a22  = vaddvq_f32(va22);
            a01r = vaddvq_f32(va01r); a01i = vaddvq_f32(va01i);
            a02r = vaddvq_f32(va02r); a02i = vaddvq_f32(va02i);
            a12r = vaddvq_f32(va12r); a12i = vaddvq_f32(va12i);
            b00  = vaddvq_f32(vb00);  b11  = vaddvq_f32(vb11);  b22  = vaddvq_f32(vb22);
            b01r = vaddvq_f32(vb01r); b01i = vaddvq_f32(vb01i);
            b02r = vaddvq_f32(vb02r); b02i = vaddvq_f32(vb02i);
            b12r = vaddvq_f32(vb12r); b12i = vaddvq_f32(vb12i);
#else
            for (int t = 0; t < T; ++t) {
                const float ev   = ewf[t];
                const float gk0  = gf[t] * ev;
                const float gk1  = (1.0f - gf[t]) * ev;
                gsum0 += gk0;
                gsum1 += gk1;
                const float w0   = gk0 * iq0f[t];
                const float w1   = gk1 * iq1f[t];
                const float r0   = ur0[t], i0 = ui0[t];
                const float r1   = ur1[t], i1 = ui1[t];
                const float r2   = ur2[t], i2 = ui2[t];
                const float p0   = r0 * r0 + i0 * i0;
                const float p1   = r1 * r1 + i1 * i1;
                const float p2   = r2 * r2 + i2 * i2;
                const float c01r = r0 * r1 + i0 * i1, c01i = i0 * r1 - r0 * i1;
                const float c02r = r0 * r2 + i0 * i2, c02i = i0 * r2 - r0 * i2;
                const float c12r = r1 * r2 + i1 * i2, c12i = i1 * r2 - r1 * i2;
                a00 += w0 * p0; a11 += w0 * p1; a22 += w0 * p2;
                a01r += w0 * c01r; a01i += w0 * c01i; a02r += w0 * c02r; a02i += w0 * c02i; a12r += w0 * c12r; a12i += w0 * c12i;
                b00 += w1 * p0; b11 += w1 * p1; b22 += w1 * p2;
                b01r += w1 * c01r; b01i += w1 * c01i; b02r += w1 * c02r; b02i += w1 * c02i; b12r += w1 * c12r; b12i += w1 * c12i;
            }
#endif
            const float inv_es = 1.0f / e_sum_f[f];
            const float mg0    = gsum0 * inv_es;
            const float mg1    = gsum1 * inv_es;
            const float sc0    = Kf / (gsum0 + 1e-9f);
            const float sc1    = Kf / (gsum1 + 1e-9f);
            herm3_t     B0, B1;
            B0.d0   = (global_mask & 1) ? (a00 * sc0 + 1e-4f) : 1.0f;
            B0.d1   = (global_mask & 2) ? (a11 * sc0 + 1e-4f) : 1.0f;
            B0.d2   = (global_mask & 4) ? (a22 * sc0 + 1e-4f) : 1.0f;
            B0.a01r = a01r * sc0; B0.a01i = a01i * sc0;
            B0.a02r = a02r * sc0; B0.a02i = a02i * sc0;
            B0.a12r = a12r * sc0; B0.a12i = a12i * sc0;

            B1.d0   = (global_mask & 1) ? (b00 * sc1 + 1e-4f) : 1.0f;
            B1.d1   = (global_mask & 2) ? (b11 * sc1 + 1e-4f) : 1.0f;
            B1.d2   = (global_mask & 4) ? (b22 * sc1 + 1e-4f) : 1.0f;
            B1.a01r = b01r * sc1; B1.a01i = b01i * sc1;
            B1.a02r = b02r * sc1; B1.a02i = b02i * sc1;
            B1.a12r = b12r * sc1; B1.a12i = b12i * sc1;

            chol3_t L[2];
            if (!chol3_factor(&B0, &L[0]) || !chol3_factor(&B1, &L[1])) continue;

            const float w_mg0    = 0.25f * mg0 + 1e-9f;
            const float w_mg1    = 0.25f * mg1 + 1e-9f;
            const float d_logdet = L[1].logdet - L[0].logdet;
            const float * mf     = marks_t;

#if ORE_ARM64
            const float32x4_t v_r0_0   = vdupq_n_f32(L[0].r0),   v_r1_0   = vdupq_n_f32(L[0].r1),   v_r2_0   = vdupq_n_f32(L[0].r2);
            const float32x4_t v_l10r_0 = vdupq_n_f32(L[0].l10r), v_l10i_0 = vdupq_n_f32(L[0].l10i);
            const float32x4_t v_l20r_0 = vdupq_n_f32(L[0].l20r), v_l20i_0 = vdupq_n_f32(L[0].l20i);
            const float32x4_t v_l21r_0 = vdupq_n_f32(L[0].l21r), v_l21i_0 = vdupq_n_f32(L[0].l21i);

            const float32x4_t v_r0_1   = vdupq_n_f32(L[1].r0),   v_r1_1   = vdupq_n_f32(L[1].r1),   v_r2_1   = vdupq_n_f32(L[1].r2);
            const float32x4_t v_l10r_1 = vdupq_n_f32(L[1].l10r), v_l10i_1 = vdupq_n_f32(L[1].l10i);
            const float32x4_t v_l20r_1 = vdupq_n_f32(L[1].l20r), v_l20i_1 = vdupq_n_f32(L[1].l20i);
            const float32x4_t v_l21r_1 = vdupq_n_f32(L[1].l21r), v_l21i_1 = vdupq_n_f32(L[1].l21i);

            const float32x4_t v_qmin = vdupq_n_f32(1e-9f);
            const float32x4_t v_Kf   = vdupq_n_f32(Kf);
            const float32x4_t v_dld  = vdupq_n_f32(d_logdet);
            const float32x4_t v_wmg0 = vdupq_n_f32(w_mg0);
            const float32x4_t v_wmg1 = vdupq_n_f32(w_mg1);
            const float32x4_t v_gtw  = vdupq_n_f32(0.30f);
            const float32x4_t v_mw   = vdupq_n_f32(0.45f);
            const float32x4_t v_one  = vdupq_n_f32(1.0f);

            for (int t = 0; t < T_pad; t += 4) {
                const float32x4_t r0 = vld1q_f32(ur0 + t), i0 = vld1q_f32(ui0 + t);
                const float32x4_t r1 = vld1q_f32(ur1 + t), i1 = vld1q_f32(ui1 + t);
                const float32x4_t r2 = vld1q_f32(ur2 + t), i2 = vld1q_f32(ui2 + t);

                const float32x4_t y0r0 = vmulq_f32(r0, v_r0_0);
                const float32x4_t y0i0 = vmulq_f32(i0, v_r0_0);
                const float32x4_t y1r0 = vmulq_f32(vsubq_f32(r1, vfmsq_f32(vmulq_f32(v_l10r_0, y0r0), v_l10i_0, y0i0)), v_r1_0);
                const float32x4_t y1i0 = vmulq_f32(vsubq_f32(i1, vfmaq_f32(vmulq_f32(v_l10r_0, y0i0), v_l10i_0, y0r0)), v_r1_0);
                const float32x4_t t2r0 = vsubq_f32(vsubq_f32(r2, vfmsq_f32(vmulq_f32(v_l20r_0, y0r0), v_l20i_0, y0i0)),
                                                   vfmsq_f32(vmulq_f32(v_l21r_0, y1r0), v_l21i_0, y1i0));
                const float32x4_t t2i0 = vsubq_f32(vsubq_f32(i2, vfmaq_f32(vmulq_f32(v_l20r_0, y0i0), v_l20i_0, y0r0)),
                                                   vfmaq_f32(vmulq_f32(v_l21r_0, y1i0), v_l21i_0, y1r0));
                const float32x4_t y2r0 = vmulq_f32(t2r0, v_r2_0);
                const float32x4_t y2i0 = vmulq_f32(t2i0, v_r2_0);
                float32x4_t       vq0  = vfmaq_f32(vmulq_f32(y0r0, y0r0), y0i0, y0i0);
                vq0                    = vfmaq_f32(vfmaq_f32(vq0, y1r0, y1r0), y1i0, y1i0);
                vq0                    = vmaxq_f32(vfmaq_f32(vfmaq_f32(vq0, y2r0, y2r0), y2i0, y2i0), v_qmin);
                const float32x4_t viq0 = neon_rcp4(vq0);
                vst1q_f32(iq0f + t, viq0);

                const float32x4_t y0r1 = vmulq_f32(r0, v_r0_1);
                const float32x4_t y0i1 = vmulq_f32(i0, v_r0_1);
                const float32x4_t y1r1 = vmulq_f32(vsubq_f32(r1, vfmsq_f32(vmulq_f32(v_l10r_1, y0r1), v_l10i_1, y0i1)), v_r1_1);
                const float32x4_t y1i1 = vmulq_f32(vsubq_f32(i1, vfmaq_f32(vmulq_f32(v_l10r_1, y0i1), v_l10i_1, y0r1)), v_r1_1);
                const float32x4_t t2r1 = vsubq_f32(vsubq_f32(r2, vfmsq_f32(vmulq_f32(v_l20r_1, y0r1), v_l20i_1, y0i1)),
                                                   vfmsq_f32(vmulq_f32(v_l21r_1, y1r1), v_l21i_1, y1i1));
                const float32x4_t t2i1 = vsubq_f32(vsubq_f32(i2, vfmaq_f32(vmulq_f32(v_l20r_1, y0i1), v_l20i_1, y0r1)),
                                                   vfmaq_f32(vmulq_f32(v_l21r_1, y1i1), v_l21i_1, y1r1));
                const float32x4_t y2r1 = vmulq_f32(t2r1, v_r2_1);
                const float32x4_t y2i1 = vmulq_f32(t2i1, v_r2_1);
                float32x4_t       vq1  = vfmaq_f32(vmulq_f32(y0r1, y0r1), y0i1, y0i1);
                vq1                    = vfmaq_f32(vfmaq_f32(vq1, y1r1, y1r1), y1i1, y1i1);
                vq1                    = vmaxq_f32(vfmaq_f32(vfmaq_f32(vq1, y2r1, y2r1), y2i1, y2i1), v_qmin);
                const float32x4_t viq1 = neon_rcp4(vq1);
                vst1q_f32(iq1f + t, viq1);

                const float32x4_t vm0   = vld1q_f32(mf + t);
                const float32x4_t vm1   = vsubq_f32(v_one, vm0);
                const float32x4_t sh0   = vfmaq_f32(vfmaq_f32(v_wmg0, v_gtw, vld1q_f32(g0_t + t)), v_mw, vm0);
                const float32x4_t sh1   = vfmaq_f32(vfmaq_f32(v_wmg1, v_gtw, vld1q_f32(g1_t + t)), v_mw, vm1);
                const float32x4_t ratio = vmulq_f32(sh0, neon_rcp4(sh1));
                const float32x4_t qrat  = vmulq_f32(vq1, viq0);
                // Combine log(ratio) + Kf*log(qrat) into a single neon_logf4 when n_glob == 3!
                float32x4_t delta;
                if (n_glob == 3) {
                    const float32x4_t q2 = vmulq_f32(qrat, qrat);
                    delta                = vaddq_f32(v_dld, neon_logf4(vmulq_f32(ratio, vmulq_f32(q2, qrat))));
                } else {
                    delta = vfmaq_f32(vaddq_f32(neon_logf4(ratio), v_dld), v_Kf, neon_logf4(qrat));
                }
                const float32x4_t post = neon_rcp4(vaddq_f32(v_one, neon_expf4(vnegq_f32(delta))));
                vst1q_f32(gf + t, post);
            }
            for (int t = T; t < T_pad; ++t) gf[t] = 0.0f;
#else
            for (int t = 0; t < T; ++t) {
                const float vq0 = chol3_quad(&L[0], ur0[t], ui0[t], ur1[t], ui1[t], ur2[t], ui2[t]);
                const float vq1 = chol3_quad(&L[1], ur0[t], ui0[t], ur1[t], ui1[t], ur2[t], ui2[t]);
                iq0f[t]         = 1.0f / vq0;
                iq1f[t]         = 1.0f / vq1;
                const float m0  = mf[t];
                const float sh0 = w_mg0 + 0.30f * g0_t[t] + 0.45f * m0;
                const float sh1 = w_mg1 + 0.30f * g1_t[t] + 0.45f * (1.0f - m0);
                const float d   = mics_clampf(logf(sh0 / sh1) + d_logdet + Kf * logf(vq1 / vq0), -25.0f, 25.0f);
                gf[t]           = 1.0f / (1.0f + expf(-d));
            }
#endif
        }
    }

    ore_free(u_re);
    ore_free(u_im);
    ore_free(e_wt);
    ore_free(inv_q0);
    ore_free(inv_q1);
    ore_free(g0_t);
    ore_free(g1_t);
    ore_free(t_valid);
    ore_free(e_sum_f);
}

// Weighs Voice Lock's marks [0..T-1] by the loudness of their own moment (`mark_loudness`),
// over the 20th percentile of the take's speech-band energy.
static void offline_weigh_marks(
    const float * z_re, const float * z_im, int K, int T, int T_pad, int ref, float * marks_t) {
    float * e = (float *) ore_alloc((size_t) T * 2u * sizeof(float));
    if (!e) return;
    float * s = e + T;
    memset(e, 0, (size_t) T * sizeof(float));
    for (int f = 32; f <= 448; ++f) {  // 250..3500 Hz
        const size_t base = ((size_t) f * (size_t) K + (size_t) ref) * (size_t) T_pad;
        for (int t = 0; t < T; ++t) e[t] += z_re[base + (size_t) t] * z_re[base + (size_t) t] + z_im[base + (size_t) t] * z_im[base + (size_t) t];
    }
    memcpy(s, e, (size_t) T * sizeof(float));
    for (int i = 0; i <= T / 5; ++i) {
        int m = i;
        for (int j = i + 1; j < T; ++j) {
            if (s[j] < s[m]) m = j;
        }
        const float sw = s[i]; s[i] = s[m]; s[m] = sw;
    }
    const float nf = s[T / 5] + 1e-12f;
    for (int t = 0; t < T; ++t) marks_t[t] = mics_clampf(marks_t[t] * mark_loudness(e[t] / nf), 1e-3f, 0.999f);
    ore_free(e);
}

// Builds initial scalar per-frame blind marks [0..T-1] for the offline pass when
// no Voice Lock FDDT or external marks are given.
static void offline_build_blind_marks(
    const float * z_re, const float * z_im, const uint8_t * frame_mask,
    int K, int T, int T_pad, int ref, const ore_mics_prior * prior, float * marks_t) {
    float * sp_e = (float *) ore_alloc((size_t) T * sizeof(float));
    float * sp_s = (float *) ore_alloc((size_t) T * sizeof(float));
    float * gcc  = (float *) ore_alloc((size_t) T * sizeof(float));
    float * taus = (float *) ore_alloc((size_t) T * sizeof(float));
    if (!sp_e || !sp_s || !gcc || !taus) {
        for (int t = 0; t < T; ++t) marks_t[t] = 0.5f;
        ore_free(sp_e); ore_free(sp_s); ore_free(gcc); ore_free(taus);
        return;
    }

    // Speech band 250..3500 Hz -> bins 32..448
    float tmp_z_re[MICS_BINS * ORE_MICS_MAX_CHANNELS];
    float tmp_z_im[MICS_BINS * ORE_MICS_MAX_CHANNELS];
    for (int t = 0; t < T; ++t) {
        double e = 0.0;
        for (int f = 32; f <= 448; ++f) {
            const size_t idx = ((size_t) f * (size_t) K + (size_t) ref) * (size_t) T_pad + (size_t) t;
            const float  r   = z_re[idx], im = z_im[idx];
            e += (double) (r * r + im * im);
        }
        sp_e[t] = (float) e;
        sp_s[t] = (float) e;

        int ca = -1, cb = -1;
        for (int c = 0; c < K; ++c) {
            if (frame_mask[t] & (1 << c)) {
                if (ca < 0) ca = c;
                cb = c;
            }
        }
        if (ca >= 0 && cb > ca) {
            for (int f = 38; f <= 448; f += 2) {
                for (int c = 0; c < K; ++c) {
                    const size_t idx   = ((size_t) f * (size_t) K + (size_t) c) * (size_t) T_pad + (size_t) t;
                    tmp_z_re[f * K + c] = z_re[idx];
                    tmp_z_im[f * K + c] = z_im[idx];
                }
            }
            gcc[t] = compute_gcc_phat(tmp_z_re, tmp_z_im, K, ca, cb, &taus[t]);
        } else {
            gcc[t]  = 0.0f;
            taus[t] = 0.0f;
        }
    }

    // Find 20th-percentile speech-band energy as noise floor (partial selection sort)
    for (int i = 0; i < T - 1; ++i) {
        int m = i;
        for (int j = i + 1; j < T; ++j) {
            if (sp_s[j] < sp_s[m]) m = j;
        }
        float sw = sp_s[i]; sp_s[i] = sp_s[m]; sp_s[m] = sw;
    }
    const float nf = sp_s[T / 5] + 1e-12f;

    // Estimate anchor owner TDOA: weighted average of loud, coherent, near-front frames
    float anchor_tau = 0.0f;
    float w_tot      = 0.0f;
    if (prior && ore_mics_prior_is_valid(prior, K) && K >= 3) {
        anchor_tau = prior->tdoa_sec[2];
        w_tot      = 1.0f;
    } else {
        for (int t = 0; t < T; ++t) {
            if (gcc[t] > 0.22f && fabsf(taus[t]) <= 0.00009f && sp_e[t] > 1.8f * nf) {
                const float w = gcc[t] * logf(sp_e[t] / nf + 1.0f);
                anchor_tau += w * taus[t];
                w_tot += w;
            }
        }
        if (w_tot > 0.0f) anchor_tau /= w_tot;
    }

    const int has_prior = (prior && ore_mics_prior_is_valid(prior, K)) ? 1 : 0;
    for (int t = 0; t < T; ++t) {
        const float dtau  = fabsf(taus[t] - anchor_tau);
        const float dir_s = expf(-(dtau * dtau) / (2.0f * 0.000055f * 0.000055f));
        const float snr   = sp_e[t] / nf;
        const float lvl   = mics_clampf((snr - 1.25f) / 3.5f, 0.0f, 1.0f);
        const float near  = mics_clampf((gcc[t] - 0.10f) / 0.22f, 0.0f, 1.0f);
        float       p     = 0.03f + 0.92f * dir_s * near * (0.35f + 0.65f * lvl);
        if (gcc[t] > 0.15f && dtau > 0.000085f) p *= 0.06f;
        if (has_prior) {
            double cos_sum = 0.0;
            int    cnt     = 0;
            for (int f = 32; f <= 448; f += 8) {
                const float hz = (float) f * (16000.0f / (float) MICS_FFT_N);
                float       dr[ORE_MICS_MAX_CHANNELS], di[ORE_MICS_MAX_CHANNELS];
                eval_prior_rtf(prior, K, hz, dr, di);
                float dot_r = 0.0f, dot_i = 0.0f, nd = 0.0f, nz = 0.0f;
                for (int c = 0; c < K; ++c) {
                    if (!(frame_mask[t] & (1 << c))) continue;
                    const size_t idx = ((size_t) f * (size_t) K + (size_t) c) * (size_t) T_pad + (size_t) t;
                    const float  zr  = z_re[idx], zi = z_im[idx];
                    dot_r += dr[c] * zr + di[c] * zi;
                    dot_i += dr[c] * zi - di[c] * zr;
                    nd += dr[c] * dr[c] + di[c] * di[c];
                    nz += zr * zr + zi * zi;
                }
                if (nd > 1e-9f && nz > 1e-18f) {
                    cos_sum += (double) ((dot_r * dot_r + dot_i * dot_i) / (nd * nz));
                    ++cnt;
                }
            }
            if (cnt > 0) {
                const float pa = mics_clampf(((float) (cos_sum / (double) cnt) - 0.55f) / 0.30f, 0.0f, 1.0f);
                p              = 0.65f * pa * (0.35f + 0.65f * lvl) + 0.35f * p;
            }
        }
        marks_t[t] = mics_clampf(p, 0.01f, 0.98f);
    }

    ore_free(sp_e);
    ore_free(sp_s);
    ore_free(gcc);
    ore_free(taus);
}

// Core offline implementation supporting FDDT rows, explicit frame marks,
// and dense 1,025-bin RTF prior fusion.
static ore_status offline_join_core(
    const ore_mics_offline_config * cfg,
    const ore_mics_rtf_prior *      rtf_prior,
    const float * const *           in_planar,
    int                             n_samples,
    const float *                   fddt_4xT,
    int                             n_fddt,
    const float *                   frame_marks,
    int                             n_frame_marks,
    float *                         out_16k,
    int *                           out_n_16k,
    float *                         out_48k,
    ore_mics_prior *                inout_prior) {
    if (out_n_16k) *out_n_16k = 0;
    if (!cfg || !in_planar || !out_16k || n_samples < 0) return ORE_ERR_INVALID;
    if (cfg->sample_rate != 16000 && cfg->sample_rate != 48000) return ORE_ERR_INVALID;
    const int K = (cfg->channels == 0) ? ORE_MICS_DEFAULT_CHANNELS : cfg->channels;
    if (K < 2 || K > ORE_MICS_MAX_CHANNELS) return ORE_ERR_INVALID;
    for (int c = 0; c < K; ++c) {
        if (!in_planar[c]) return ORE_ERR_INVALID;
    }

    const int n16 = (cfg->sample_rate == 48000) ? (n_samples / 3) : n_samples;
    if (n16 <= 0) {
        if (out_n_16k) *out_n_16k = 0;
        return ORE_OK;
    }

    mics_fft_plan fft;
    mics_fir3     fir;
    mics_fft_plan_init(&fft);
    mics_fir3_init(&fir);

    // 1. Prepare clean sanitized 16 kHz planar buffers
    float * ch16[ORE_MICS_MAX_CHANNELS] = { NULL };
    for (int c = 0; c < K; ++c) {
        ch16[c] = (float *) ore_alloc((size_t) n16 * sizeof(float));
        if (!ch16[c]) {
            for (int j = 0; j < c; ++j) ore_free(ch16[j]);
            return ORE_ERR_MEMORY;
        }
        if (cfg->sample_rate == 48000) {
            offline_decimate_3x(&fir, in_planar[c], n_samples, ch16[c], n16);
        } else {
            for (int i = 0; i < n16; ++i) ch16[c][i] = mics_sanitize(in_planar[c][i]);
        }
    }

    // Short take (< 2 hops): honest fallback to reference channel
    if (n16 < MICS_HOP * 2) {
        memcpy(out_16k, ch16[0], (size_t) n16 * sizeof(float));
        if (out_n_16k) *out_n_16k = n16;
        if (out_48k && cfg->sample_rate == 48000) {
            memcpy(out_48k, in_planar[0], (size_t) n_samples * sizeof(float));
        }
        for (int c = 0; c < K; ++c) ore_free(ch16[c]);
        return ORE_OK;
    }

    // 2. Centered zero-padded STFT (matching scipy.signal.stft boundary="zeros", padded=True!)
    const int T     = n16 / MICS_HOP + 1;
    const int T_pad = (T + 3) & ~3;
    const int F     = MICS_BINS;
    const int pad   = MICS_FFT_N / 2;  // 1024

    // Per-frame active channel health mask (catches dead, clipped, AND late-starting channels!)
    uint8_t * frame_mask = (uint8_t *) ore_alloc((size_t) T_pad);
    float *   z_re       = (float *) ore_alloc((size_t) F * (size_t) K * (size_t) T_pad * sizeof(float));
    float *   z_im       = (float *) ore_alloc((size_t) F * (size_t) K * (size_t) T_pad * sizeof(float));
    float *   G0         = (float *) ore_alloc((size_t) F * (size_t) T_pad * sizeof(float));
    float *   y_re       = (float *) ore_alloc((size_t) F * (size_t) T_pad * sizeof(float));
    float *   y_im       = (float *) ore_alloc((size_t) F * (size_t) T_pad * sizeof(float));
    float *   marks_t    = (float *) ore_alloc((size_t) T_pad * sizeof(float));
    if (!frame_mask || !z_re || !z_im || !G0 || !y_re || !y_im || !marks_t) {
        ore_free(frame_mask); ore_free(z_re); ore_free(z_im);
        ore_free(G0); ore_free(y_re); ore_free(y_im); ore_free(marks_t);
        for (int c = 0; c < K; ++c) ore_free(ch16[c]);
        return ORE_ERR_MEMORY;
    }

    // Channel whole-clip RMS & clip statistics
    float ch_tot_rms[ORE_MICS_MAX_CHANNELS]  = { 0 };
    float ch_tot_clip[ORE_MICS_MAX_CHANNELS] = { 0 };
    float max_tot_rms                        = 0.0f;
    for (int c = 0; c < K; ++c) {
        double sq    = 0.0;
        int    clips = 0;
        for (int i = 0; i < n16; ++i) {
            const float v  = ch16[c][i];
            const float av = fabsf(v);
            sq += (double) v * (double) v;
            if (av >= 0.985f) {
                ++clips;
            } else if (i >= 2 && av > 0.18f && fabsf(v - ch16[c][i - 1]) < 1e-6f && fabsf(v - ch16[c][i - 2]) < 1e-6f) {
                ++clips;
            }
        }
        ch_tot_rms[c]  = sqrtf((float) (sq / (double) n16));
        ch_tot_clip[c] = (float) clips / (float) n16;
        if (ch_tot_rms[c] > max_tot_rms) max_tot_rms = ch_tot_rms[c];
    }

    int global_healthy_mask = 0;
    for (int c = 0; c < K; ++c) {
        const int dead = (ch_tot_rms[c] < 1e-6f) || (max_tot_rms > 1e-4f && ch_tot_rms[c] < 1e-3f * max_tot_rms);
        const int clip = (ch_tot_clip[c] > 0.012f);
        if (!dead && !clip) global_healthy_mask |= (1 << c);
    }

    int ref = 0;
    if (!(global_healthy_mask & 1)) {
        for (int c = 1; c < K; ++c) {
            if (global_healthy_mask & (1 << c)) {
                ref = c;
                break;
            }
        }
    }

    int n_healthy_glob = 0;
    for (int c = 0; c < K; ++c) {
        if (global_healthy_mask & (1 << c)) ++n_healthy_glob;
    }

    // Honest failure / single-healthy-channel fallback: copy cleanest reference channel directly!
    if (n_healthy_glob < 2) {
        memcpy(out_16k, ch16[ref], (size_t) n16 * sizeof(float));
        if (out_n_16k) *out_n_16k = n16;
        if (out_48k && cfg->sample_rate == 48000) {
            memcpy(out_48k, in_planar[ref], (size_t) n_samples * sizeof(float));
        }
        ore_free(frame_mask); ore_free(z_re); ore_free(z_im);
        ore_free(G0); ore_free(y_re); ore_free(y_im); ore_free(marks_t);
        for (int c = 0; c < K; ++c) ore_free(ch16[c]);
        return ORE_OK;
    }

    // Compute per-frame health mask & forward STFT (8-frame cache-blocked transpose!)
    float win_buf[MICS_FFT_N];
    float tmp_re[MICS_FFT_HALF], tmp_im[MICS_FFT_HALF];
    float blk_re[8][MICS_BINS], blk_im[8][MICS_BINS];
    float frm_rms_all[8][ORE_MICS_MAX_CHANNELS];

    for (int t0 = 0; t0 < T; t0 += 8) {
        const int tb = ORE_MIN(8, T - t0);
        for (int b = 0; b < tb; ++b) {
            frame_mask[t0 + b] = (uint8_t) global_healthy_mask;
            for (int c = 0; c < K; ++c) frm_rms_all[b][c] = 0.0f;
        }
        for (int c = 0; c < K; ++c) {
            for (int b = 0; b < tb; ++b) {
                const int     t     = t0 + b;
                const int     start = t * MICS_HOP - pad;
                const float * src   = ch16[c];
                const float * hw    = fft.hann;
                float         sq    = 0.0f;
                int           clips = 0;
                if (start >= 0 && start + MICS_FFT_N <= n16) {
                    const float * x = src + start;
#if ORE_ARM64
                    float32x4_t vsq = vdupq_n_f32(0.0f);
                    const float32x4_t vlim = vdupq_n_f32(0.985f);
                    uint32x4_t  vclip = vdupq_n_u32(0);
                    for (int k = 0; k < MICS_FFT_N; k += 4) {
                        const float32x4_t vx = vld1q_f32(x + k);
                        vst1q_f32(win_buf + k, vmulq_f32(vx, vld1q_f32(hw + k)));
                        vsq   = vfmaq_f32(vsq, vx, vx);
                        vclip = vsubq_u32(vclip, vcgeq_f32(vabsq_f32(vx), vlim));
                    }
                    sq    = vaddvq_f32(vsq);
                    clips = (int) vaddvq_u32(vclip);
#else
                    for (int k = 0; k < MICS_FFT_N; ++k) {
                        const float v = x[k];
                        win_buf[k]    = v * hw[k];
                        sq += v * v;
                        if (fabsf(v) >= 0.985f) ++clips;
                    }
#endif
                } else {
                    for (int k = 0; k < MICS_FFT_N; ++k) {
                        const int   si = start + k;
                        const float v  = (si >= 0 && si < n16) ? src[si] : 0.0f;
                        win_buf[k]     = v * hw[k];
                        sq += v * v;
                        if (fabsf(v) >= 0.985f) ++clips;
                    }
                }
                frm_rms_all[b][c] = sqrtf(sq * (1.0f / (float) MICS_FFT_N));
                if (clips > MICS_FFT_N / 50) frame_mask[t] &= (uint8_t) ~(1 << c);
                mics_rfft2048(&fft, win_buf, blk_re[b], blk_im[b], tmp_re, tmp_im);
            }
            // Contiguous 8-float store per frequency bin (8x fewer cache misses!)
            for (int f = 0; f < F; ++f) {
                const size_t base = ((size_t) f * (size_t) K + (size_t) c) * (size_t) T_pad + (size_t) t0;
                float *      dr   = z_re + base;
                float *      di   = z_im + base;
                for (int b = 0; b < tb; ++b) {
                    dr[b] = blk_re[b][f];
                    di[b] = blk_im[b][f];
                }
            }
        }
        for (int b = 0; b < tb; ++b) {
            float frm_max = 0.0f;
            for (int c = 0; c < K; ++c) {
                if (frm_rms_all[b][c] > frm_max) frm_max = frm_rms_all[b][c];
            }
            for (int c = 0; c < K; ++c) {
                if (frm_rms_all[b][c] < 1e-7f || (frm_max > 1e-4f && frm_rms_all[b][c] < 1e-3f * frm_max)) {
                    frame_mask[t0 + b] &= (uint8_t) ~(1 << c);
                }
            }
        }
    }

    // 3. Build initial marks on STFT grid [0..T-1]
    if (fddt_4xT && n_fddt > 0) {
        // Exact match to count.py `lock_marks`:
        //   at = t * H / 1280 - 0.5, linearly interpolated over 80 ms steps
        for (int t = 0; t < T; ++t) {
            const float at = (float) t * ((float) MICS_HOP / 1280.0f) - 0.5f;
            float       p;
            if (at <= 0.0f) {
                p = ore_mics_mark_from_fddt_row(fddt_4xT[0], fddt_4xT[1], fddt_4xT[2], fddt_4xT[3]);
            } else if (at >= (float) (n_fddt - 1)) {
                const float * r = fddt_4xT + (size_t) (n_fddt - 1) * 4u;
                p               = ore_mics_mark_from_fddt_row(r[0], r[1], r[2], r[3]);
            } else {
                const int     i0 = (int) floorf(at);
                const float   fr = at - (float) i0;
                const float * r0 = fddt_4xT + (size_t) i0 * 4u;
                const float * r1 = fddt_4xT + (size_t) (i0 + 1) * 4u;
                const float   p0 = ore_mics_mark_from_fddt_row(r0[0], r0[1], r0[2], r0[3]);
                const float   p1 = ore_mics_mark_from_fddt_row(r1[0], r1[1], r1[2], r1[3]);
                p                = p0 + fr * (p1 - p0);
            }
            marks_t[t] = mics_clampf(p, 1e-3f, 0.999f);
        }
        offline_weigh_marks(z_re, z_im, K, T, T_pad, ref, marks_t);
    } else if (frame_marks && n_frame_marks > 0) {
        for (int t = 0; t < T; ++t) {
            const int idx = (t < n_frame_marks) ? t : (n_frame_marks - 1);
            marks_t[t]    = mics_clampf(mics_sanitize(frame_marks[idx]), 1e-3f, 0.999f);
        }
    } else {
        offline_build_blind_marks(z_re, z_im, frame_mask, K, T, T_pad, ref, cfg->prior, marks_t);
    }

    for (int t = T; t < T_pad; ++t) marks_t[t] = 0.0f;

    // 4. cACGMM spatial clustering (`directions`)
    const int rounds = (cfg->cacgmm_rounds > 0) ? cfg->cacgmm_rounds : MICS_CACGMM_DEF;
    if (K == 3) {
        offline_cacgmm3(z_re, z_im, frame_mask, F, T, T_pad, rounds, marks_t, G0);
    } else {
        for (int f = 0; f < F; ++f) {
            memcpy(G0 + (size_t) f * (size_t) T_pad, marks_t, (size_t) T * sizeof(float));
        }
    }

    // 5. Check for head movement & late-channel changes across the take (for K == 3).
    //    If head moved significantly OR channel health changed mid-take (e.g. late-starting ch),
    //    localize Phi_ss / active mask smoothly into time segments so stationary takes get
    //    exact global Souden MVDR while moving-head / late-channel takes stay locked!
    int       need_time_local = 0;
    int       head_moved      = 0;
    const int min_local_T     = 80;  // >= ~2.5 s
    if (K == 3 && T >= min_local_T) {
        int mask_changes = 0;
        for (int t = 1; t < T; ++t) {
            if (frame_mask[t] != frame_mask[0]) ++mask_changes;
        }
        if (mask_changes >= 8) need_time_local = 1;

        if (!need_time_local && cfg->enable_head_track) {
            // Check 1st-half vs 2nd-half steering vector coherence over 375..2000 Hz
            // (below spatial aliasing even for 10 cm spacing, so stationary reverb
            // does not false-trigger while real head movement drops coherence sharply).
            const int mid = T / 2;
            double    dot_sum = 0.0;
            int       cnt     = 0;
            for (int f = 48; f <= 256; f += 6) {
                const size_t  fbase = (size_t) f * 3u * (size_t) T_pad;
                const float * gf    = G0 + (size_t) f * (size_t) T_pad;
                float         h_r[2][3] = { { 0 } }, h_i[2][3] = { { 0 } };
                float         d0[2] = { 0, 0 };
                for (int half = 0; half < 2; ++half) {
                    const int t0 = half == 0 ? 0 : mid;
                    const int t1 = half == 0 ? mid : T;
                    for (int t = t0; t < t1; ++t) {
                        const float w = gf[t] * marks_t[t];
                        if (w < 0.1f) continue;
                        const float rr = z_re[fbase + (size_t) ref * (size_t) T_pad + (size_t) t];
                        const float ri = z_im[fbase + (size_t) ref * (size_t) T_pad + (size_t) t];
                        d0[half] += w * (rr * rr + ri * ri);
                        for (int c = 0; c < 3; ++c) {
                            const float cr = z_re[fbase + (size_t) c * (size_t) T_pad + (size_t) t];
                            const float ci = z_im[fbase + (size_t) c * (size_t) T_pad + (size_t) t];
                            h_r[half][c] += w * (cr * rr + ci * ri);
                            h_i[half][c] += w * (ci * rr - cr * ri);
                        }
                    }
                }
                if (d0[0] > 1e-8f && d0[1] > 1e-8f) {
                    float dr = 0.0f, di = 0.0f, n0 = 0.0f, n1 = 0.0f;
                    for (int c = 0; c < 3; ++c) {
                        dr += h_r[0][c] * h_r[1][c] + h_i[0][c] * h_i[1][c];
                        di += h_i[0][c] * h_r[1][c] - h_r[0][c] * h_i[1][c];
                        n0 += h_r[0][c] * h_r[0][c] + h_i[0][c] * h_i[0][c];
                        n1 += h_r[1][c] * h_r[1][c] + h_i[1][c] * h_i[1][c];
                    }
                    if (n0 > 1e-18f && n1 > 1e-18f) {
                        dot_sum += (double) ((dr * dr + di * di) / (n0 * n1));
                        ++cnt;
                    }
                }
            }
            if (cnt > 8 && (dot_sum / (double) cnt) < 0.50) {
                need_time_local = 1;
                head_moved      = 1;
            }
        }
    }

    // 6. Build unified dense per-bin owner prior table if either `rtf_prior` or `cfg->prior` is valid.
    //    Unlike the old dead-code bug (where cfg->prior was only consulted in the blind else-branch),
    //    this fuses the owner RTF prior directly into MVDR target covariance even when FDDT or
    //    frame_marks are supplied!
    float * p_dr = NULL;
    float * p_di = NULL;
    float * p_lam = NULL;
    int     has_any_prior = 0;
    int     has_dense_rtf = 0;
    if ((rtf_prior && ore_mics_rtf_prior_is_valid(rtf_prior, K))
        || (cfg->prior && ore_mics_prior_is_valid(cfg->prior, K))) {
        p_dr  = (float *) ore_alloc((size_t) F * (size_t) K * sizeof(float));
        p_di  = (float *) ore_alloc((size_t) F * (size_t) K * sizeof(float));
        p_lam = (float *) ore_alloc((size_t) F * sizeof(float));
        if (p_dr && p_di && p_lam) {
            has_any_prior = build_dense_prior_table(K, cfg->prior, rtf_prior, p_dr, p_di, p_lam, &has_dense_rtf);
        }
    }

    // 7. Compute Souden MVDR weights (+ prior covariance fusion) & apply to Z -> Y
    herm3_t * export_ps  = NULL;
    float *   export_ws  = NULL;
    float     owner_tot  = 0.0f;
    for (int t = 0; t < T; ++t) owner_tot += marks_t[t];
    if (inout_prior && K == 3) {
        export_ps = (herm3_t *) ore_alloc(sizeof(herm3_t) * MICS_BINS);
        export_ws = (float *) ore_alloc(sizeof(float) * MICS_BINS);
    }

    if (K == 3 && !need_time_local) {
        // When no prior is supplied, stay single-pass & L1-cache-hot (zero extra
        // buffers, zero second scan over z_re/z_im). When a prior IS supplied,
        // accumulate Phi_ss/Phi_nn and baseline MVDR weights once so we can run
        // the broadband inverted-marks check, prior covariance fusion, and
        // Track K's 4-band evidence drop guard before applying weights.
        herm3_t * ps_all   = NULL;
        herm3_t * pn_all   = NULL;
        float *   w_base_r = NULL;
        float *   w_base_i = NULL;
        float *   w_use_r  = NULL;
        float *   w_use_i  = NULL;
        if (has_any_prior) {
            ps_all   = (herm3_t *) ore_alloc(sizeof(herm3_t) * (size_t) F);
            pn_all   = (herm3_t *) ore_alloc(sizeof(herm3_t) * (size_t) F);
            w_base_r = (float *) ore_alloc((size_t) F * 3u * sizeof(float));
            w_base_i = (float *) ore_alloc((size_t) F * 3u * sizeof(float));
            w_use_r  = (float *) ore_alloc((size_t) F * 3u * sizeof(float));
            w_use_i  = (float *) ore_alloc((size_t) F * 3u * sizeof(float));
            if (!ps_all || !pn_all || !w_base_r || !w_base_i || !w_use_r || !w_use_i) {
                ore_free(w_base_r); ore_free(w_base_i); ore_free(w_use_r); ore_free(w_use_i);
                ore_free(ps_all); ore_free(pn_all);
                ore_free(p_dr); ore_free(p_di); ore_free(p_lam);
                ore_free(export_ps); ore_free(export_ws);
                ore_free(frame_mask); ore_free(z_re); ore_free(z_im);
                ore_free(G0); ore_free(y_re); ore_free(y_im); ore_free(marks_t);
                for (int c = 0; c < K; ++c) ore_free(ch16[c]);
                return ORE_ERR_MEMORY;
            }
        }

        for (int f = 0; f < F; ++f) {
            const size_t  fbase = (size_t) f * 3u * (size_t) T_pad;
            const float * r0    = z_re + fbase + 0u * (size_t) T_pad;
            const float * r1    = z_re + fbase + 1u * (size_t) T_pad;
            const float * r2    = z_re + fbase + 2u * (size_t) T_pad;
            const float * i0    = z_im + fbase + 0u * (size_t) T_pad;
            const float * i1    = z_im + fbase + 1u * (size_t) T_pad;
            const float * i2    = z_im + fbase + 2u * (size_t) T_pad;
            const float * gf    = G0 + (size_t) f * (size_t) T_pad;

            herm3_t ps = { 0 }, pn = { 0 };
            float   ws_sum = 0.0f, wn_sum = 0.0f;
#if ORE_ARM64
            float32x4_t vwss = vdupq_n_f32(0.0f), vwns = vdupq_n_f32(0.0f);
            float32x4_t s00 = vdupq_n_f32(0.0f), s11 = vdupq_n_f32(0.0f), s22 = vdupq_n_f32(0.0f);
            float32x4_t s01r = vdupq_n_f32(0.0f), s01i = vdupq_n_f32(0.0f);
            float32x4_t s02r = vdupq_n_f32(0.0f), s02i = vdupq_n_f32(0.0f);
            float32x4_t s12r = vdupq_n_f32(0.0f), s12i = vdupq_n_f32(0.0f);
            float32x4_t n00 = vdupq_n_f32(0.0f), n11 = vdupq_n_f32(0.0f), n22 = vdupq_n_f32(0.0f);
            float32x4_t n01r = vdupq_n_f32(0.0f), n01i = vdupq_n_f32(0.0f);
            float32x4_t n02r = vdupq_n_f32(0.0f), n02i = vdupq_n_f32(0.0f);
            float32x4_t n12r = vdupq_n_f32(0.0f), n12i = vdupq_n_f32(0.0f);
            const float32x4_t vone = vdupq_n_f32(1.0f);
            const int         T4   = T & ~3;
            for (int t = 0; t < T4; t += 4) {
                const float32x4_t vg   = vld1q_f32(gf + t);
                const float32x4_t vm   = vld1q_f32(marks_t + t);
                const float32x4_t vws  = vmulq_f32(vg, vm);
                const float32x4_t vwn  = vmulq_f32(vsubq_f32(vone, vg), vsubq_f32(vone, vm));
                vwss                   = vaddq_f32(vwss, vws);
                vwns                   = vaddq_f32(vwns, vwn);
                const float32x4_t a0r  = vld1q_f32(r0 + t), a0i = vld1q_f32(i0 + t);
                const float32x4_t a1r  = vld1q_f32(r1 + t), a1i = vld1q_f32(i1 + t);
                const float32x4_t a2r  = vld1q_f32(r2 + t), a2i = vld1q_f32(i2 + t);
                const float32x4_t p0   = vfmaq_f32(vmulq_f32(a0r, a0r), a0i, a0i);
                const float32x4_t p1   = vfmaq_f32(vmulq_f32(a1r, a1r), a1i, a1i);
                const float32x4_t p2   = vfmaq_f32(vmulq_f32(a2r, a2r), a2i, a2i);
                const float32x4_t c01r = vfmaq_f32(vmulq_f32(a0r, a1r), a0i, a1i);
                const float32x4_t c01i = vfmsq_f32(vmulq_f32(a0i, a1r), a0r, a1i);
                const float32x4_t c02r = vfmaq_f32(vmulq_f32(a0r, a2r), a0i, a2i);
                const float32x4_t c02i = vfmsq_f32(vmulq_f32(a0i, a2r), a0r, a2i);
                const float32x4_t c12r = vfmaq_f32(vmulq_f32(a1r, a2r), a1i, a2i);
                const float32x4_t c12i = vfmsq_f32(vmulq_f32(a1i, a2r), a1r, a2i);
                s00  = vfmaq_f32(s00, vws, p0);   s11  = vfmaq_f32(s11, vws, p1);   s22  = vfmaq_f32(s22, vws, p2);
                s01r = vfmaq_f32(s01r, vws, c01r); s01i = vfmaq_f32(s01i, vws, c01i);
                s02r = vfmaq_f32(s02r, vws, c02r); s02i = vfmaq_f32(s02i, vws, c02i);
                s12r = vfmaq_f32(s12r, vws, c12r); s12i = vfmaq_f32(s12i, vws, c12i);
                n00  = vfmaq_f32(n00, vwn, p0);   n11  = vfmaq_f32(n11, vwn, p1);   n22  = vfmaq_f32(n22, vwn, p2);
                n01r = vfmaq_f32(n01r, vwn, c01r); n01i = vfmaq_f32(n01i, vwn, c01i);
                n02r = vfmaq_f32(n02r, vwn, c02r); n02i = vfmaq_f32(n02i, vwn, c02i);
                n12r = vfmaq_f32(n12r, vwn, c12r); n12i = vfmaq_f32(n12i, vwn, c12i);
            }
            ws_sum = vaddvq_f32(vwss); wn_sum = vaddvq_f32(vwns);
            ps.d0 = vaddvq_f32(s00); ps.d1 = vaddvq_f32(s11); ps.d2 = vaddvq_f32(s22);
            ps.a01r = vaddvq_f32(s01r); ps.a01i = vaddvq_f32(s01i);
            ps.a02r = vaddvq_f32(s02r); ps.a02i = vaddvq_f32(s02i);
            ps.a12r = vaddvq_f32(s12r); ps.a12i = vaddvq_f32(s12i);
            pn.d0 = vaddvq_f32(n00); pn.d1 = vaddvq_f32(n11); pn.d2 = vaddvq_f32(n22);
            pn.a01r = vaddvq_f32(n01r); pn.a01i = vaddvq_f32(n01i);
            pn.a02r = vaddvq_f32(n02r); pn.a02i = vaddvq_f32(n02i);
            pn.a12r = vaddvq_f32(n12r); pn.a12i = vaddvq_f32(n12i);
            for (int t = T4; t < T; ++t) {
#else
            for (int t = 0; t < T; ++t) {
#endif
                const float ws = gf[t] * marks_t[t];
                const float wn = (1.0f - gf[t]) * (1.0f - marks_t[t]);
                ws_sum += ws;
                wn_sum += wn;
                const float a0r = r0[t], a0i = i0[t];
                const float a1r = r1[t], a1i = i1[t];
                const float a2r = r2[t], a2i = i2[t];
                const float p0  = a0r * a0r + a0i * a0i;
                const float p1  = a1r * a1r + a1i * a1i;
                const float p2  = a2r * a2r + a2i * a2i;
                const float c01r = a0r * a1r + a0i * a1i, c01i = a0i * a1r - a0r * a1i;
                const float c02r = a0r * a2r + a0i * a2i, c02i = a0i * a2r - a0r * a2i;
                const float c12r = a1r * a2r + a1i * a2i, c12i = a1i * a2r - a1r * a2i;
                ps.d0 += ws * p0; ps.d1 += ws * p1; ps.d2 += ws * p2;
                ps.a01r += ws * c01r; ps.a01i += ws * c01i;
                ps.a02r += ws * c02r; ps.a02i += ws * c02i;
                ps.a12r += ws * c12r; ps.a12i += ws * c12i;

                pn.d0 += wn * p0; pn.d1 += wn * p1; pn.d2 += wn * p2;
                pn.a01r += wn * c01r; pn.a01i += wn * c01i;
                pn.a02r += wn * c02r; pn.a02i += wn * c02i;
                pn.a12r += wn * c12r; pn.a12i += wn * c12i;
            }
            const float inv_s = 1.0f / (ws_sum + 1e-9f);
            const float inv_n = 1.0f / (wn_sum + 1e-9f);
            ps.d0 *= inv_s; ps.d1 *= inv_s; ps.d2 *= inv_s;
            ps.a01r *= inv_s; ps.a01i *= inv_s; ps.a02r *= inv_s; ps.a02i *= inv_s; ps.a12r *= inv_s; ps.a12i *= inv_s;
            pn.d0 *= inv_n; pn.d1 *= inv_n; pn.d2 *= inv_n;
            pn.a01r *= inv_n; pn.a01i *= inv_n; pn.a02r *= inv_n; pn.a02i *= inv_n; pn.a12r *= inv_n; pn.a12i *= inv_n;

            if (export_ps) {
                export_ps[f] = ps;
                export_ws[f] = ws_sum;
            }

            float wr[3], wi[3];
            solve_souden_mvdr3(&ps, &pn, global_healthy_mask, ref, 60.0f, wr, wi);

            if (!has_any_prior) {
                float * yr = y_re + (size_t) f * (size_t) T_pad;
                float * yi = y_im + (size_t) f * (size_t) T_pad;
#if ORE_ARM64
                const float32x4_t vw0r = vdupq_n_f32(wr[0]), vw0i = vdupq_n_f32(wi[0]);
                const float32x4_t vw1r = vdupq_n_f32(wr[1]), vw1i = vdupq_n_f32(wi[1]);
                const float32x4_t vw2r = vdupq_n_f32(wr[2]), vw2i = vdupq_n_f32(wi[2]);
                for (int t = 0; t < T_pad; t += 4) {
                    const float32x4_t a0r = vld1q_f32(r0 + t), a0i = vld1q_f32(i0 + t);
                    const float32x4_t a1r = vld1q_f32(r1 + t), a1i = vld1q_f32(i1 + t);
                    const float32x4_t a2r = vld1q_f32(r2 + t), a2i = vld1q_f32(i2 + t);
                    float32x4_t tr = vfmaq_f32(vmulq_f32(vw0r, a0r), vw0i, a0i);
                    float32x4_t ti = vfmsq_f32(vmulq_f32(vw0r, a0i), vw0i, a0r);
                    tr             = vfmaq_f32(vfmaq_f32(tr, vw1r, a1r), vw1i, a1i);
                    ti             = vfmsq_f32(vfmaq_f32(ti, vw1r, a1i), vw1i, a1r);
                    tr             = vfmaq_f32(vfmaq_f32(tr, vw2r, a2r), vw2i, a2i);
                    ti             = vfmsq_f32(vfmaq_f32(ti, vw2r, a2i), vw2i, a2r);
                    vst1q_f32(yr + t, tr);
                    vst1q_f32(yi + t, ti);
                }
#else
                for (int t = 0; t < T; ++t) {
                    yr[t] = (wr[0] * r0[t] + wi[0] * i0[t]) + (wr[1] * r1[t] + wi[1] * i1[t]) + (wr[2] * r2[t] + wi[2] * i2[t]);
                    yi[t] = (wr[0] * i0[t] - wi[0] * r0[t]) + (wr[1] * i1[t] - wi[1] * r1[t]) + (wr[2] * i2[t] - wi[2] * r2[t]);
                }
#endif
            } else {
                ps_all[f] = ps;
                pn_all[f] = pn;
                for (int c = 0; c < 3; ++c) {
                    w_base_r[f * 3 + c] = wr[c];
                    w_base_i[f * 3 + c] = wi[c];
                    w_use_r[f * 3 + c]  = wr[c];
                    w_use_i[f * 3 + c]  = wi[c];
                }
            }
        }

        if (has_any_prior) {
            // Broadband prior-vs-marks consistency check (300..2000 Hz):
            //  - Detects inverted Voice Lock marks (owner direction `d` ended up in Phi_nn
            //    and baseline MVDR puts a deep null on `d`) -> exact MPDR rescue!
            //  - Detects grossly mismatched prior / reversed channels -> gentle damping.
            int   marks_inverted = 0;
            float mismatch_scale = 1.0f;
            {
                double es_sum = 0.0, en_sum = 0.0, dom_sum = 0.0, gb_sum = 0.0;
                int    cnt = 0;
                for (int f = 38; f <= 256; ++f) {
                    if (p_lam[f] < 0.08f) continue;
                    const float tr_s = ((global_healthy_mask & 1) ? ps_all[f].d0 : 0.0f)
                                       + ((global_healthy_mask & 2) ? ps_all[f].d1 : 0.0f)
                                       + ((global_healthy_mask & 4) ? ps_all[f].d2 : 0.0f);
                    const float tr_n = ((global_healthy_mask & 1) ? pn_all[f].d0 : 0.0f)
                                       + ((global_healthy_mask & 2) ? pn_all[f].d1 : 0.0f)
                                       + ((global_healthy_mask & 4) ? pn_all[f].d2 : 0.0f);
                    if (tr_s <= 1e-16f || tr_n <= 1e-16f) continue;
                    float ur[3], ui[3];
                    float dn2 = 0.0f;
                    for (int c = 0; c < 3; ++c) {
                        ur[c] = (global_healthy_mask & (1 << c)) ? p_dr[f * 3 + c] : 0.0f;
                        ui[c] = (global_healthy_mask & (1 << c)) ? p_di[f * 3 + c] : 0.0f;
                        dn2 += ur[c] * ur[c] + ui[c] * ui[c];
                    }
                    if (dn2 <= 1e-12f) continue;
                    const float inv_d = 1.0f / sqrtf(dn2);
                    for (int c = 0; c < 3; ++c) { ur[c] *= inv_d; ui[c] *= inv_d; }
                    es_sum += (double) (herm3_quad_form(&ps_all[f], global_healthy_mask, ur, ui) / tr_s);
                    en_sum += (double) (herm3_quad_form(&pn_all[f], global_healthy_mask, ur, ui) / tr_n);
                    float vr[3], vi[3], lam1 = 0.0f;
                    if (herm3_principal_eigvec(&ps_all[f], global_healthy_mask, vr, vi, &lam1)) {
                        dom_sum += (double) (lam1 / tr_s);
                    }
                    // Measure baseline MVDR power gain |w_base^H d|^2 / |d_ref|^2 on the owner prior direction
                    const float * wbr = w_base_r + f * 3;
                    const float * wbi = w_base_i + f * 3;
                    float hr = 0.0f, hi = 0.0f;
                    for (int c = 0; c < 3; ++c) {
                        if (!(global_healthy_mask & (1 << c))) continue;
                        const float dr = p_dr[f * 3 + c], di = p_di[f * 3 + c];
                        hr += wbr[c] * dr + wbi[c] * di;
                        hi += wbr[c] * di - wbi[c] * dr;
                    }
                    const float ref_n2 = p_dr[f * 3 + ref] * p_dr[f * 3 + ref] + p_di[f * 3 + ref] * p_di[f * 3 + ref];
                    const float gb     = (ref_n2 > 1e-6f) ? mics_clampf((hr * hr + hi * hi) / ref_n2, 0.0f, 4.0f) : 1.0f;
                    gb_sum += (double) gb;
                    ++cnt;
                }
                if (cnt >= 8) {
                    const float avg_es  = (float) (es_sum / (double) cnt);
                    const float avg_en  = (float) (en_sum / (double) cnt);
                    const float avg_dom = (float) (dom_sum / (double) cnt);
                    const float avg_gb  = (float) (gb_sum / (double) cnt);
                    if ((avg_en > avg_es + 0.12f && avg_en > 0.60f)
                        || (avg_en > avg_es + 0.03f && avg_en > 0.45f && avg_gb < 0.25f)) {
                        marks_inverted = 1;
                    } else if (avg_es < 0.40f && avg_en < 0.55f && avg_dom > 0.72f) {
                        mismatch_scale = mics_clampf((avg_es - 0.25f) / 0.15f, 0.0f, 1.0f);
                    }
                }
            }

            const int n_act_g = ((global_healthy_mask & 1) ? 1 : 0) + ((global_healthy_mask & 2) ? 1 : 0)
                                + ((global_healthy_mask & 4) ? 1 : 0);

            for (int f = 0; f < F; ++f) {
                const float * wr  = w_base_r + f * 3;
                const float * wi  = w_base_i + f * 3;
                const float   lam = p_lam[f] * (marks_inverted ? 1.0f : mismatch_scale);
                if (marks_inverted) {
                    // When marks are inverted, `ps_all` holds the interferer/stranger that
                    // fooled Voice Lock and `pn_all` holds the owner (+ overlap), so baseline
                    // `wr` actively nulls the owner. Swap target/interference roles and fuse
                    // the dense owner RTF prior `d(f)` directly into Souden MVDR across all
                    // 1,025 bins (`pn_all` preserves full-band owner covariance even > 2.5 kHz!).
                    herm3_t ps_use = pn_all[f];
                    herm3_t pn_use = ps_all[f];
                    const float tr_r = ((global_healthy_mask & 1) ? pn_use.d0 : 0.0f)
                                       + ((global_healthy_mask & 2) ? pn_use.d1 : 0.0f)
                                       + ((global_healthy_mask & 4) ? pn_use.d2 : 0.0f);
                    const float tr_o = ((global_healthy_mask & 1) ? ps_use.d0 : 0.0f)
                                       + ((global_healthy_mask & 2) ? ps_use.d1 : 0.0f)
                                       + ((global_healthy_mask & 4) ? ps_use.d2 : 0.0f);
                    const float dr[3] = { p_dr[f * 3 + 0], p_dr[f * 3 + 1], p_dr[f * 3 + 2] };
                    const float di[3] = { p_di[f * 3 + 0], p_di[f * 3 + 1], p_di[f * 3 + 2] };
                    float       dn2   = 0.0f;
                    for (int c = 0; c < 3; ++c) {
                        if (global_healthy_mask & (1 << c)) dn2 += dr[c] * dr[c] + di[c] * di[c];
                    }
                    if (lam > 1e-4f && dn2 > 1e-9f) {
                        const float sc  = (tr_o > 1e-16f ? tr_o : mics_maxf(tr_r, 1e-12f)) / dn2;
                        const float str = mics_minf(lam / mics_maxf(1.0f - lam, 0.04f), 20.0f) * sc;
                        herm3_add_rank1(&ps_use, str, dr, di);
                    }
                    const float load_r = 0.005f * (tr_r / (float) ORE_MAX(n_act_g, 1));
                    pn_use.d0 += load_r; pn_use.d1 += load_r; pn_use.d2 += load_r;
                    float wf_r[3], wf_i[3];
                    solve_souden_mvdr3(&ps_use, &pn_use, global_healthy_mask, ref, 60.0f, wf_r, wf_i);
                    for (int c = 0; c < 3; ++c) {
                        w_use_r[f * 3 + c] = wf_r[c];
                        w_use_i[f * 3 + c] = wf_i[c];
                    }
                } else if (lam > 1e-4f) {
                    const float dr[3] = { p_dr[f * 3 + 0], p_dr[f * 3 + 1], p_dr[f * 3 + 2] };
                    const float di[3] = { p_di[f * 3 + 0], p_di[f * 3 + 1], p_di[f * 3 + 2] };
                    float       dn2   = 0.0f;
                    for (int c = 0; c < 3; ++c) {
                        if (global_healthy_mask & (1 << c)) dn2 += dr[c] * dr[c] + di[c] * di[c];
                    }
                    if (dn2 > 1e-9f) {
                        herm3_t ps_use = ps_all[f];
                        herm3_t pn_use = pn_all[f];
                        const float tr_s = ((global_healthy_mask & 1) ? ps_use.d0 : 0.0f)
                                           + ((global_healthy_mask & 2) ? ps_use.d1 : 0.0f)
                                           + ((global_healthy_mask & 4) ? ps_use.d2 : 0.0f);
                        const float tr_n = ((global_healthy_mask & 1) ? pn_use.d0 : 0.0f)
                                           + ((global_healthy_mask & 2) ? pn_use.d1 : 0.0f)
                                           + ((global_healthy_mask & 4) ? pn_use.d2 : 0.0f);
                        // Direct MVDR target covariance fusion: Phi_ss_fused = Phi_ss_marks + lambda(f) * d d^H
                        const float scale = (tr_s > 1e-16f ? tr_s : mics_maxf(tr_n, 1e-12f)) / dn2;
                        const float str   = mics_minf(lam / mics_maxf(1.0f - lam, 0.04f), 20.0f) * scale;
                        herm3_add_rank1(&ps_use, str, dr, di);
                        const float load_n = 0.012f * lam * (tr_n / (float) ORE_MAX(n_act_g, 1));
                        pn_use.d0 += load_n; pn_use.d1 += load_n; pn_use.d2 += load_n;
                        float wf_r[3], wf_i[3];
                        solve_souden_mvdr3(&ps_use, &pn_use, global_healthy_mask, ref, 60.0f, wf_r, wf_i);
                        for (int c = 0; c < 3; ++c) {
                            w_use_r[f * 3 + c] = wr[c] + lam * (wf_r[c] - wr[c]);
                            w_use_i[f * 3 + c] = wi[c] + lam * (wf_i[c] - wi[c]);
                        }
                    }
                }
            }

            // Track K band-level speech-evidence drop guard (when marks are not inverted):
            // if a band has clear observed speech evidence and the prior-fused weights drop
            // observed `w^H (Phi_ss - Phi_nn) w` by > 1 dB (mismatched/reversed prior or moved
            // head), revert that band cleanly to `w_base`.
            if (!marks_inverted) {
                static const int k_gb_lo[4] = {  10,  38, 128, 384 };  // 80, 300, 1000, 3000 Hz
                static const int k_gb_hi[4] = {  37, 127, 383, 960 };  // ..300, ..1000, ..3000, ..7500 Hz
                for (int bi = 0; bi < 4; ++bi) {
                    double e_old = 0.0, e_new = 0.0, n_ref = 0.0;
                    for (int f = k_gb_lo[bi]; f <= k_gb_hi[bi] && f < F; ++f) {
                        const float * wbr = w_base_r + f * 3;
                        const float * wbi = w_base_i + f * 3;
                        const float * wur = w_use_r + f * 3;
                        const float * wui = w_use_i + f * 3;
                        e_old += (double) herm3_quad_form(&ps_all[f], global_healthy_mask, wbr, wbi)
                                 - (double) herm3_quad_form(&pn_all[f], global_healthy_mask, wbr, wbi);
                        e_new += (double) herm3_quad_form(&ps_all[f], global_healthy_mask, wur, wui)
                                 - (double) herm3_quad_form(&pn_all[f], global_healthy_mask, wur, wui);
                        n_ref += (double) ((ref == 0) ? pn_all[f].d0 : (ref == 1 ? pn_all[f].d1 : pn_all[f].d2));
                    }
                    const double thr = (0.001 * n_ref > 1e-15) ? (0.001 * n_ref) : 1e-15;
                    if (e_old > thr && e_new < e_old * 0.79432823) {
                        for (int f = k_gb_lo[bi]; f <= k_gb_hi[bi] && f < F; ++f) {
                            for (int c = 0; c < 3; ++c) {
                                w_use_r[f * 3 + c] = w_base_r[f * 3 + c];
                                w_use_i[f * 3 + c] = w_base_i[f * 3 + c];
                            }
                        }
                    }
                }
            }

            for (int f = 0; f < F; ++f) {
                const size_t  fbase = (size_t) f * 3u * (size_t) T_pad;
                const float * r0    = z_re + fbase + 0u * (size_t) T_pad;
                const float * r1    = z_re + fbase + 1u * (size_t) T_pad;
                const float * r2    = z_re + fbase + 2u * (size_t) T_pad;
                const float * i0    = z_im + fbase + 0u * (size_t) T_pad;
                const float * i1    = z_im + fbase + 1u * (size_t) T_pad;
                const float * i2    = z_im + fbase + 2u * (size_t) T_pad;
                const float * wr    = w_use_r + f * 3;
                const float * wi    = w_use_i + f * 3;

                float * yr = y_re + (size_t) f * (size_t) T_pad;
                float * yi = y_im + (size_t) f * (size_t) T_pad;
#if ORE_ARM64
                const float32x4_t vw0r = vdupq_n_f32(wr[0]), vw0i = vdupq_n_f32(wi[0]);
                const float32x4_t vw1r = vdupq_n_f32(wr[1]), vw1i = vdupq_n_f32(wi[1]);
                const float32x4_t vw2r = vdupq_n_f32(wr[2]), vw2i = vdupq_n_f32(wi[2]);
                for (int t = 0; t < T_pad; t += 4) {
                    const float32x4_t a0r = vld1q_f32(r0 + t), a0i = vld1q_f32(i0 + t);
                    const float32x4_t a1r = vld1q_f32(r1 + t), a1i = vld1q_f32(i1 + t);
                    const float32x4_t a2r = vld1q_f32(r2 + t), a2i = vld1q_f32(i2 + t);
                    float32x4_t tr = vfmaq_f32(vmulq_f32(vw0r, a0r), vw0i, a0i);
                    float32x4_t ti = vfmsq_f32(vmulq_f32(vw0r, a0i), vw0i, a0r);
                    tr             = vfmaq_f32(vfmaq_f32(tr, vw1r, a1r), vw1i, a1i);
                    ti             = vfmsq_f32(vfmaq_f32(ti, vw1r, a1i), vw1i, a1r);
                    tr             = vfmaq_f32(vfmaq_f32(tr, vw2r, a2r), vw2i, a2i);
                    ti             = vfmsq_f32(vfmaq_f32(ti, vw2r, a2i), vw2i, a2r);
                    vst1q_f32(yr + t, tr);
                    vst1q_f32(yi + t, ti);
                }
#else
                for (int t = 0; t < T; ++t) {
                    yr[t] = (wr[0] * r0[t] + wi[0] * i0[t]) + (wr[1] * r1[t] + wi[1] * i1[t]) + (wr[2] * r2[t] + wi[2] * i2[t]);
                    yi[t] = (wr[0] * i0[t] - wi[0] * r0[t]) + (wr[1] * i1[t] - wi[1] * r1[t]) + (wr[2] * i2[t] - wi[2] * r2[t]);
                }
#endif
            }
            ore_free(w_base_r);
            ore_free(w_base_i);
            ore_free(w_use_r);
            ore_free(w_use_i);
            ore_free(ps_all);
            ore_free(pn_all);
        }
    } else if (K == 3 && need_time_local) {
        // Time-localized Souden MVDR for moving head or late-starting channels:
        // Precompute temporal Gaussian weights ONCE outside the frequency loop!
        const int blk_step = 32;
        const int n_blks   = (T + blk_step - 1) / blk_step + 1;
        float *   w_blk_r  = (float *) ore_alloc((size_t) n_blks * 3u * sizeof(float));
        float *   w_blk_i  = (float *) ore_alloc((size_t) n_blks * 3u * sizeof(float));
        float *   tw_mat   = (float *) ore_alloc((size_t) n_blks * (size_t) T * sizeof(float));
        if (!w_blk_r || !w_blk_i || !tw_mat) {
            ore_free(w_blk_r); ore_free(w_blk_i); ore_free(tw_mat);
            ore_free(p_dr); ore_free(p_di); ore_free(p_lam);
            ore_free(export_ps); ore_free(export_ws);
            ore_free(frame_mask); ore_free(z_re); ore_free(z_im);
            ore_free(G0); ore_free(y_re); ore_free(y_im); ore_free(marks_t);
            for (int c = 0; c < K; ++c) ore_free(ch16[c]);
            return ORE_ERR_MEMORY;
        }
        const float sigma     = head_moved ? 28.0f : 120.0f;
        const float inv_2sig2 = 1.0f / (2.0f * sigma * sigma);
        for (int b = 0; b < n_blks; ++b) {
            const int tc   = ORE_MIN(b * blk_step, T - 1);
            const int bmsk = (int) frame_mask[tc];
            for (int t = 0; t < T; ++t) {
                if ((frame_mask[t] & bmsk) != bmsk) {
                    tw_mat[(size_t) b * (size_t) T + (size_t) t] = 0.0f;
                } else {
                    const float dt = (float) (t - tc);
                    tw_mat[(size_t) b * (size_t) T + (size_t) t] = expf(-dt * dt * inv_2sig2);
                }
            }
        }

        for (int f = 0; f < F; ++f) {
            const size_t  fbase = (size_t) f * 3u * (size_t) T_pad;
            const float * r0    = z_re + fbase + 0u * (size_t) T_pad;
            const float * r1    = z_re + fbase + 1u * (size_t) T_pad;
            const float * r2    = z_re + fbase + 2u * (size_t) T_pad;
            const float * i0    = z_im + fbase + 0u * (size_t) T_pad;
            const float * i1    = z_im + fbase + 1u * (size_t) T_pad;
            const float * i2    = z_im + fbase + 2u * (size_t) T_pad;
            const float * gf    = G0 + (size_t) f * (size_t) T_pad;

            for (int b = 0; b < n_blks; ++b) {
                const int     tc   = ORE_MIN(b * blk_step, T - 1);
                const int     bmsk = (int) frame_mask[tc];
                const float * twb  = tw_mat + (size_t) b * (size_t) T;
                int           bref = ref;
                if (!(bmsk & (1 << bref))) {
                    bref = 0;
                    for (int c = 0; c < 3; ++c) {
                        if (bmsk & (1 << c)) { bref = c; break; }
                    }
                }
                herm3_t ps = { 0 }, pn = { 0 };
                float   ws_sum = 0.0f, wn_sum = 0.0f;
                for (int t = 0; t < T; ++t) {
                    const float tw = twb[t];
                    if (tw == 0.0f) continue;
                    const float ws = tw * gf[t] * marks_t[t];
                    const float wn = (0.25f + 0.75f * tw) * (1.0f - gf[t]) * (1.0f - marks_t[t]);
                    if (ws < 1e-5f && wn < 1e-5f) continue;
                    ws_sum += ws;
                    wn_sum += wn;
                    const float a0r = r0[t], a0i = i0[t];
                    const float a1r = r1[t], a1i = i1[t];
                    const float a2r = r2[t], a2i = i2[t];
                    const float p0  = a0r * a0r + a0i * a0i;
                    const float p1  = a1r * a1r + a1i * a1i;
                    const float p2  = a2r * a2r + a2i * a2i;
                    const float c01r = a0r * a1r + a0i * a1i, c01i = a0i * a1r - a0r * a1i;
                    const float c02r = a0r * a2r + a0i * a2i, c02i = a0i * a2r - a0r * a2i;
                    const float c12r = a1r * a2r + a1i * a2i, c12i = a1i * a2r - a1r * a2i;
                    ps.d0 += ws * p0; ps.d1 += ws * p1; ps.d2 += ws * p2;
                    ps.a01r += ws * c01r; ps.a01i += ws * c01i;
                    ps.a02r += ws * c02r; ps.a02i += ws * c02i;
                    ps.a12r += ws * c12r; ps.a12i += ws * c12i;

                    pn.d0 += wn * p0; pn.d1 += wn * p1; pn.d2 += wn * p2;
                    pn.a01r += wn * c01r; pn.a01i += wn * c01i;
                    pn.a02r += wn * c02r; pn.a02i += wn * c02i;
                    pn.a12r += wn * c12r; pn.a12i += wn * c12i;
                }
                const float inv_s = 1.0f / (ws_sum + 1e-9f);
                const float inv_n = 1.0f / (wn_sum + 1e-9f);
                ps.d0 *= inv_s; ps.d1 *= inv_s; ps.d2 *= inv_s;
                ps.a01r *= inv_s; ps.a01i *= inv_s; ps.a02r *= inv_s; ps.a02i *= inv_s; ps.a12r *= inv_s; ps.a12i *= inv_s;
                pn.d0 *= inv_n; pn.d1 *= inv_n; pn.d2 *= inv_n;
                pn.a01r *= inv_n; pn.a01i *= inv_n; pn.a02r *= inv_n; pn.a02i *= inv_n; pn.a12r *= inv_n; pn.a12i *= inv_n;

                float wr[3], wi[3];
                solve_souden_mvdr3(&ps, &pn, bmsk, bref, 25.0f, wr, wi);
                if (has_any_prior && !head_moved && p_lam[f] > 1e-4f) {
                    const float lam   = p_lam[f];
                    const float dr[3] = { p_dr[f * 3 + 0], p_dr[f * 3 + 1], p_dr[f * 3 + 2] };
                    const float di[3] = { p_di[f * 3 + 0], p_di[f * 3 + 1], p_di[f * 3 + 2] };
                    float dn2 = 0.0f, tr_s = 0.0f, tr_n = 0.0f;
                    int   nb_act = 0;
                    for (int c = 0; c < 3; ++c) {
                        if (bmsk & (1 << c)) {
                            dn2 += dr[c]*dr[c] + di[c]*di[c];
                            tr_s += (c == 0) ? ps.d0 : (c == 1 ? ps.d1 : ps.d2);
                            tr_n += (c == 0) ? pn.d0 : (c == 1 ? pn.d1 : pn.d2);
                            ++nb_act;
                        }
                    }
                    if (nb_act >= 2 && dn2 > 1e-9f) {
                        herm3_t ps_f = ps;
                        herm3_t pn_f = pn;
                        const float sc  = (tr_s > 1e-16f ? tr_s : mics_maxf(tr_n, 1e-12f)) / dn2;
                        const float str = mics_minf(lam / mics_maxf(1.0f - lam, 0.04f), 20.0f) * sc;
                        herm3_add_rank1(&ps_f, str, dr, di);
                        const float ld = 0.012f * lam * (tr_n / (float) nb_act);
                        pn_f.d0 += ld; pn_f.d1 += ld; pn_f.d2 += ld;
                        float wf_r[3], wf_i[3];
                        solve_souden_mvdr3(&ps_f, &pn_f, bmsk, bref, 25.0f, wf_r, wf_i);
                        for (int c = 0; c < 3; ++c) {
                            wr[c] = wr[c] + lam * (wf_r[c] - wr[c]);
                            wi[c] = wi[c] + lam * (wf_i[c] - wi[c]);
                        }
                    }
                }
                for (int c = 0; c < 3; ++c) {
                    w_blk_r[b * 3 + c] = wr[c];
                    w_blk_i[b * 3 + c] = wi[c];
                }
            }

            float * yr = y_re + (size_t) f * (size_t) T_pad;
            float * yi = y_im + (size_t) f * (size_t) T_pad;
            for (int t = 0; t < T; ++t) {
                const int   b0   = t / blk_step;
                const int   b1   = ORE_MIN(b0 + 1, n_blks - 1);
                const float fr   = (float) (t - b0 * blk_step) / (float) blk_step;
                float       sumr = 0.0f, sumi = 0.0f;
                const float ar[3] = { r0[t], r1[t], r2[t] };
                const float ai[3] = { i0[t], i1[t], i2[t] };
                for (int c = 0; c < 3; ++c) {
                    const float wr = w_blk_r[b0 * 3 + c] + fr * (w_blk_r[b1 * 3 + c] - w_blk_r[b0 * 3 + c]);
                    const float wi = w_blk_i[b0 * 3 + c] + fr * (w_blk_i[b1 * 3 + c] - w_blk_i[b0 * 3 + c]);
                    sumr += wr * ar[c] + wi * ai[c];
                    sumi += wr * ai[c] - wi * ar[c];
                }
                yr[t] = sumr;
                yi[t] = sumi;
            }
        }
        ore_free(tw_mat);
        ore_free(w_blk_r);
        ore_free(w_blk_i);
    } else {
        // Generic K = 2 or 4 offline Souden MVDR (+ optional prior fusion)
        for (int f = 0; f < F; ++f) {
            const float * gf = G0 + (size_t) f * (size_t) T_pad;
            float psr[16] = { 0 }, psi[16] = { 0 }, pnr[16] = { 0 }, pni[16] = { 0 };
            float ws_sum = 0.0f, wn_sum = 0.0f;
            for (int t = 0; t < T; ++t) {
                const float ws = gf[t] * marks_t[t];
                const float wn = (1.0f - gf[t]) * (1.0f - marks_t[t]);
                ws_sum += ws; wn_sum += wn;
                for (int i = 0; i < K; ++i) {
                    const size_t ii  = ((size_t) f * (size_t) K + (size_t) i) * (size_t) T_pad + (size_t) t;
                    const float  ari = z_re[ii], aii = z_im[ii];
                    for (int j = 0; j < K; ++j) {
                        const size_t jj  = ((size_t) f * (size_t) K + (size_t) j) * (size_t) T_pad + (size_t) t;
                        const float  arj = z_re[jj], aij = z_im[jj];
                        const float  cr  = ari * arj + aii * aij;
                        const float  ci  = aii * arj - ari * aij;
                        psr[i * K + j] += ws * cr;
                        psi[i * K + j] += ws * ci;
                        pnr[i * K + j] += wn * cr;
                        pni[i * K + j] += wn * ci;
                    }
                }
            }
            const float inv_s = 1.0f / (ws_sum + 1e-9f);
            const float inv_n = 1.0f / (wn_sum + 1e-9f);
            for (int i = 0; i < K * K; ++i) {
                psr[i] *= inv_s; psi[i] *= inv_s; pnr[i] *= inv_n; pni[i] *= inv_n;
            }
            float wr[ORE_MICS_MAX_CHANNELS], wi[ORE_MICS_MAX_CHANNELS];
            solve_souden_mvdrK(K, psr, psi, pnr, pni, global_healthy_mask, ref, 30.0f, wr, wi);
            if (has_any_prior && p_lam[f] > 1e-4f) {
                const float lam = p_lam[f];
                float dn2 = 0.0f, tr_s = 0.0f, tr_n = 0.0f;
                for (int c = 0; c < K; ++c) {
                    if (global_healthy_mask & (1 << c)) {
                        const float dr = p_dr[f * K + c], di = p_di[f * K + c];
                        dn2  += dr * dr + di * di;
                        tr_s += psr[c * K + c];
                        tr_n += pnr[c * K + c];
                    }
                }
                if (dn2 > 1e-9f) {
                    float psf_r[16], psf_i[16], pnf_r[16], pnf_i[16];
                    memcpy(psf_r, psr, (size_t) (K * K) * sizeof(float));
                    memcpy(psf_i, psi, (size_t) (K * K) * sizeof(float));
                    memcpy(pnf_r, pnr, (size_t) (K * K) * sizeof(float));
                    memcpy(pnf_i, pni, (size_t) (K * K) * sizeof(float));
                    const float sc  = (tr_s > 1e-16f ? tr_s : mics_maxf(tr_n, 1e-12f)) / dn2;
                    const float str = mics_minf(lam / mics_maxf(1.0f - lam, 0.04f), 20.0f) * sc;
                    for (int i = 0; i < K; ++i) {
                        for (int j = 0; j < K; ++j) {
                            const float dri = p_dr[f * K + i], dii = p_di[f * K + i];
                            const float drj = p_dr[f * K + j], dij = p_di[f * K + j];
                            psf_r[i * K + j] += str * (dri * drj + dii * dij);
                            psf_i[i * K + j] += str * (dii * drj - dri * dij);
                        }
                        pnf_r[i * K + i] += 0.012f * lam * (tr_n / (float) K);
                    }
                    float wfr[ORE_MICS_MAX_CHANNELS], wfi[ORE_MICS_MAX_CHANNELS];
                    solve_souden_mvdrK(K, psf_r, psf_i, pnf_r, pnf_i, global_healthy_mask, ref, 30.0f, wfr, wfi);
                    for (int c = 0; c < K; ++c) {
                        wr[c] = wr[c] + lam * (wfr[c] - wr[c]);
                        wi[c] = wi[c] + lam * (wfi[c] - wi[c]);
                    }
                }
            }
            float * yr = y_re + (size_t) f * (size_t) T_pad;
            float * yi = y_im + (size_t) f * (size_t) T_pad;
            for (int t = 0; t < T; ++t) {
                float sr = 0.0f, si = 0.0f;
                for (int c = 0; c < K; ++c) {
                    const size_t idx = ((size_t) f * (size_t) K + (size_t) c) * (size_t) T_pad + (size_t) t;
                    sr += wr[c] * z_re[idx] + wi[c] * z_im[idx];
                    si += wr[c] * z_im[idx] - wi[c] * z_re[idx];
                }
                yr[t] = sr;
                yi[t] = si;
            }
        }
    }

    ore_free(p_dr);
    ore_free(p_di);
    ore_free(p_lam);

    if (export_ps && (global_healthy_mask & 7) == 7 && !need_time_local) {
        export_prior_from_phi_ss3(export_ps, export_ws, owner_tot, inout_prior);
    }
    ore_free(export_ps);
    ore_free(export_ws);

    // 7. Inverse STFT (overlap-add with exact COLA norm, removing zero-padding `pad`)
    const int synth_len = (T - 1) * MICS_HOP + MICS_FFT_N;
    float *   ola       = (float *) ore_alloc((size_t) synth_len * sizeof(float));
    float *   w_norm    = (float *) ore_alloc((size_t) synth_len * sizeof(float));
    if (!ola || !w_norm) {
        ore_free(ola); ore_free(w_norm);
        ore_free(frame_mask); ore_free(z_re); ore_free(z_im);
        ore_free(G0); ore_free(y_re); ore_free(y_im); ore_free(marks_t);
        for (int c = 0; c < K; ++c) ore_free(ch16[c]);
        return ORE_ERR_MEMORY;
    }

    for (int t0 = 0; t0 < T; t0 += 8) {
        const int tb = ORE_MIN(8, T - t0);
        for (int f = 0; f < F; ++f) {
            const float * sr = y_re + (size_t) f * (size_t) T_pad + (size_t) t0;
            const float * si = y_im + (size_t) f * (size_t) T_pad + (size_t) t0;
            for (int b = 0; b < tb; ++b) {
                blk_re[b][f] = sr[b];
                blk_im[b][f] = si[b];
            }
        }
        for (int b = 0; b < tb; ++b) {
            mics_irfft2048(&fft, blk_re[b], blk_im[b], win_buf, tmp_re, tmp_im);
            const int     off = (t0 + b) * MICS_HOP;
            const float * w   = fft.hann;
#if ORE_ARM64
            for (int k = 0; k < MICS_FFT_N; k += 4) {
                const float32x4_t vw = vld1q_f32(w + k);
                const float32x4_t vx = vld1q_f32(win_buf + k);
                vst1q_f32(ola + off + k, vfmaq_f32(vld1q_f32(ola + off + k), vx, vw));
                vst1q_f32(w_norm + off + k, vfmaq_f32(vld1q_f32(w_norm + off + k), vw, vw));
            }
#else
            for (int k = 0; k < MICS_FFT_N; ++k) {
                ola[off + k]    += win_buf[k] * w[k];
                w_norm[off + k] += w[k] * w[k];
            }
#endif
        }
    }

    int any_nan = 0;
    for (int i = 0; i < n16; ++i) {
        const float denom = w_norm[pad + i];
        const float val   = (denom > 1e-8f) ? (ola[pad + i] / denom) : ch16[ref][i];
        if (!mics_isfinite(val)) {
            any_nan = 1;
            break;
        }
        out_16k[i] = val;
    }
    if (any_nan) {
        // Honest failure fallback: plain reference channel.
        memcpy(out_16k, ch16[ref], (size_t) n16 * sizeof(float));
    }
    if (out_n_16k) *out_n_16k = n16;

    if (out_48k && cfg->sample_rate == 48000) {
        offline_reconstruct_48k(&fir, out_16k, ch16[ref], in_planar[ref], n16, n_samples, out_48k);
    }

    ore_free(ola);
    ore_free(w_norm);
    ore_free(frame_mask);
    ore_free(z_re);
    ore_free(z_im);
    ore_free(G0);
    ore_free(y_re);
    ore_free(y_im);
    ore_free(marks_t);
    for (int c = 0; c < K; ++c) ore_free(ch16[c]);
    return ORE_OK;
}

ore_status ore_mics_join_offline(
    const ore_mics_offline_config * cfg, const float * const * in_planar, int n_samples,
    const float * fddt_4xT, int n_fddt, float * out_16k, int * out_n_16k,
    float * out_48k, ore_mics_prior * inout_prior) {
    return offline_join_core(cfg, NULL, in_planar, n_samples, fddt_4xT, n_fddt, NULL, 0,
                             out_16k, out_n_16k, out_48k, inout_prior);
}

ore_status ore_mics_join_offline_marks(
    const ore_mics_offline_config * cfg, const float * const * in_planar, int n_samples,
    const float * frame_marks, int n_frame_marks, float * out_16k, int * out_n_16k,
    float * out_48k, ore_mics_prior * inout_prior) {
    return offline_join_core(cfg, NULL, in_planar, n_samples, NULL, 0, frame_marks, n_frame_marks,
                             out_16k, out_n_16k, out_48k, inout_prior);
}

ore_status ore_mics_join_offline_ex(
    const ore_mics_offline_ex_config * cfg, const float * const * in_planar, int n_samples,
    const float * fddt_4xT, int n_fddt, const float * frame_marks, int n_frame_marks,
    float * out_16k, int * out_n_16k, float * out_48k,
    ore_mics_prior * inout_prior) {
    if (!cfg) {
        if (out_n_16k) *out_n_16k = 0;
        return ORE_ERR_INVALID;
    }
    ore_mics_offline_config base_cfg;
    base_cfg.sample_rate       = cfg->sample_rate;
    base_cfg.channels          = cfg->channels;
    base_cfg.cacgmm_rounds     = cfg->cacgmm_rounds;
    base_cfg.enable_head_track = cfg->enable_head_track;
    base_cfg.prior             = cfg->prior;
    return offline_join_core(&base_cfg, cfg->rtf_prior, in_planar, n_samples,
                             fddt_4xT, n_fddt, frame_marks, n_frame_marks,
                             out_16k, out_n_16k, out_48k, inout_prior);
}

ore_status ore_mics_join_offline_interleaved(
    const ore_mics_offline_config * cfg, const float * in_interleaved, int n_samples,
    const float * fddt_4xT, int n_fddt, float * out_16k, int * out_n_16k,
    float * out_48k, ore_mics_prior * inout_prior) {
    if (!cfg || !in_interleaved || n_samples < 0) return ORE_ERR_INVALID;
    const int K = (cfg->channels == 0) ? ORE_MICS_DEFAULT_CHANNELS : cfg->channels;
    if (K < 2 || K > ORE_MICS_MAX_CHANNELS) return ORE_ERR_INVALID;
    float * planar[ORE_MICS_MAX_CHANNELS] = { NULL };
    for (int c = 0; c < K; ++c) {
        planar[c] = (float *) ore_alloc((size_t) ORE_MAX(n_samples, 1) * sizeof(float));
        if (!planar[c]) {
            for (int j = 0; j < c; ++j) ore_free(planar[j]);
            return ORE_ERR_MEMORY;
        }
    }
    for (int i = 0; i < n_samples; ++i) {
        const size_t base = (size_t) i * (size_t) K;
        for (int c = 0; c < K; ++c) planar[c][i] = in_interleaved[base + (size_t) c];
    }
    const float * cplanar[ORE_MICS_MAX_CHANNELS] = { planar[0], planar[1], planar[2], planar[3] };
    const ore_status rc = offline_join_core(cfg, NULL, cplanar, n_samples, fddt_4xT, n_fddt, NULL, 0,
                                            out_16k, out_n_16k, out_48k, inout_prior);
    for (int c = 0; c < K; ++c) ore_free(planar[c]);
    return rc;
}

// =============================================================================
// 3. CAUSAL LIVE-AIM STREAMING JOINER
//    (incremental exact cACGMM + Souden MVDR aim updated once per interval,
//     O(1) cost and fixed memory up to 100+ s, zero allocations after open)
// =============================================================================

enum {
    LIVE_HIST_BINS     = 64,
    LIVE_VL_LAG_FRAMES = 36,  // ~1.15 s margin for lagged Voice Lock marks
    LIVE_XFADE_BLOCKS  = 2,   // smooth 2-hop (64 ms) crossover between aims
    LIVE_MARK_Q_CAP    = 128, // circular queue of recent pushed marks (handles 0-lag & pre-pushed)
    LIVE_HP_RING_LEN   = MICS_D48_STFT + MICS_HOP * 3,  // 4608 delay + 1536 write-ahead = 6144
    LIVE_DEC_DELAY_16K = MICS_FIR_HALF / 3,             // 7 samples @ 16 kHz (~0.46 ms FIR group delay)
    LIVE_RAW_BLOCKS    = 376,                           // >= 12.0 s @ 16 kHz even across partial hops (192,512 smp)
    LIVE_RAW_CAP_16K   = LIVE_RAW_BLOCKS * MICS_HOP,    // 192,512 samples (> 12.0 s)
    LIVE_HEAD_BLOCKS   = 98,                            // pinned first 3.136 s (50,176 smp, covers [0, 48800) + OLA on >12 s takes)
    LIVE_HEAD_CAP_16K  = LIVE_HEAD_BLOCKS * MICS_HOP,   // 50,176 samples
};

typedef struct {
    int64_t start_16k;
    int64_t end_16k;
    float   prob;
    uint8_t voiced;  // 0=unknown, 1=unvoiced, 2=voiced
} live_mark_entry;

struct ore_mics_live {
    size_t          total_bytes;
    int             sample_rate;
    int             channels;
    int             want_48k_out;
    int             aim_interval_ms;
    int             aim_frames;        // hops between scheduled aim updates
    int             cacgmm_rounds;     // EM rounds per chunk update
    int             ring_cap;          // fixed STFT history capacity (frames)
    int             chunk_cap;         // max frames per incremental update
    int             chunk_pad;         // chunk_cap rounded up to multiple of 4

    int             has_prior;
    int             has_rtf_prior;
    int             prior_seeded;      // 1 while prior contributes to B0/Phi_ss warmup
    int             using_prior;       // 1 while prior aim is active before live aim takes over
    ore_mics_prior  prior;
    float *         rtf_d_re;          // [MICS_BINS * K] dense 1025-bin owner RTF
    float *         rtf_d_im;          // [MICS_BINS * K]
    float *         rtf_lam;           // [MICS_BINS]
    float           rtf_gain[ORE_MICS_MAX_CHANNELS];

    mics_fft_plan   fft;
    mics_fir3       fir3;

    // 48 kHz <-> 16 kHz linear-phase polyphase resampler state (matches Mode 1)
    float           dec_hist[ORE_MICS_MAX_CHANNELS][MICS_FIR_TAPS];
    int             dec_phase;
    int64_t         dec_total_16k;
    int             dec_skip_rem;
    float           int_hist[MICS_FIR_TAPS / 3];
    float           ref_lp_hist[MICS_FIR_TAPS / 3];
    float           ref_48_hist[MICS_FIR_TAPS];
    float           ref_48_delay[MICS_FIR_HALF * 2 + 4];
    int             ref_48_delay_pos;
    float           hp_ring[LIVE_HP_RING_LEN];
    int             hp_ring_pos;
    float           hi_gain_q[4];
    float           hi_gain_smooth;

    // 16 kHz STFT analysis/synthesis buffers
    float           in_buf[ORE_MICS_MAX_CHANNELS][MICS_FFT_N];
    int             in_fill;
    float           ola_buf[MICS_FFT_N];
    int64_t         samples_in_16k;
    int             frames_processed;
    int             next_update_frame;
    int             stats_committed_frame;

    // Per-channel health & fault state
    float           ch_rms_ema[ORE_MICS_MAX_CHANNELS];
    float           ch_clip_ema[ORE_MICS_MAX_CHANNELS];
    float           ch_rel_ema[ORE_MICS_MAX_CHANNELS];
    int             ch_rel_count;
    int             knock_hold_hops;
    uint8_t         ref_pipe[4];      // exact time-aligned ref channel for each 512-smp slot of in_buf
    int             ch_dead[ORE_MICS_MAX_CHANNELS];
    int             ch_clipped[ORE_MICS_MAX_CHANNELS];
    int             active_mask;
    int             ref_channel;
    int             last_healthy_ref;
    int             stats_mask;
    int             subset_mask_chunks;
    int             subset_mask_val;

    // Cumulative 64-bin log-energy histogram for exact O(1) noise-floor percentile
    uint32_t        energy_hist[LIVE_HIST_BINS];
    uint32_t        energy_hist_total;

    // Voice Lock & blind anchor tracking
    int             used_voice_lock;
    float           anchor_tau;
    float           anchor_tau_num;
    float           anchor_tau_den;
    float           max_seen_tau;
    float           owner_gcc_ema;
    float           owner_eff_frames;
    float           room_eff_frames;
    float           owner_frames_total;
    live_mark_entry mark_q[LIVE_MARK_Q_CAP];
    int             mark_q_head;
    int             mark_q_count;

    // Aim update certainty & crossover state
    int             aim_updates;
    int             aim_kept;
    int             head_shifts;
    int             have_live_aim;
    int             aim_is_nonref;
    float           aim_certainty;
    int             xfade_step;       // 0..LIVE_XFADE_BLOCKS (== LIVE_XFADE_BLOCKS when steady)
    uint32_t        w_seq;            // even=stable, odd=writer updating w_next/active_mask/ref_channel

    // Voice Lock recency, safety-net monitoring & fast recovery state
    int64_t         last_vl_mark_end_16k;
    int64_t         last_vl_push_16k;
    float           last_vl_mark_prob;
    int             marks_dirty;
    int             safety_under_hops;
    int             safety_boost_hops;
    int             safety_stale_hops;
    int             safety_cooldown_hops;
    int             fast_reaim_pending;
    int             last_shift_check_frame;
    int             safety_fallbacks;
    int             output_bypassed;       // 1 = live output faded to ref while aim keeps learning
    float           bypass_gain;           // 0.0 (aim) .. 1.0 (plain ref), 2-hop (64 ms) crossfade
    int             consecutive_bypasses;  // >= 2 promotes bypass to hard stats reset
    int             bypass_healthy_hops;   // consecutive owner hops where y_aim looks healthy
    int             bypass_still_bad_hops; // consecutive owner hops where y_aim stays suppressed while bypassed
    int             aim_stand_frame;       // frame when aim timer started (0 or last head shift / reset)

    // Accumulated incremental exact statistics (O(1) memory, never recounted from start)
    herm3_t *       s_b0_acc3;        // [MICS_BINS] trace-normalized cACGMM class 0 (owner)
    herm3_t *       s_b1_acc3;        // [MICS_BINS] trace-normalized cACGMM class 1 (room)
    herm3_t *       phi_ss_acc3;      // [MICS_BINS] Souden owner covariance sum
    herm3_t *       phi_nn_acc3;      // [MICS_BINS] Souden room/interferer covariance sum
    float *         d_b0_acc;         // [MICS_BINS]
    float *         d_b1_acc;         // [MICS_BINS]
    float *         e_sum_acc;        // [MICS_BINS]
    float *         ws_acc;           // [MICS_BINS]
    float *         wn_acc;           // [MICS_BINS]
    float *         power_sum_acc;    // [MICS_BINS] cumulative valid power per bin for e_wt
    int             power_cnt_acc;
    // Generic K != 3 fallback covariance accumulators (NULL when K == 3)
    float *         phi_ssK_r;
    float *         phi_ssK_i;
    float *         phi_nnK_r;
    float *         phi_nnK_i;

    // Per-frequency aim weights (previous, next, active, candidate) [MICS_BINS * K]
    float *         w_prev_re;
    float *         w_prev_im;
    float *         w_next_re;
    float *         w_next_im;
    float *         w_cur_re;
    float *         w_cur_im;
    float *         w_cand_re;
    float *         w_cand_im;

    // Fixed ring buffer of recent STFT frames [ring_cap][MICS_BINS * K]
    float *         ring_z_re;
    float *         ring_z_im;
    int *           ring_frame_idx;
    uint8_t *       ring_mask;
    float *         ring_sp_e;
    float *         ring_gcc_peak;
    float *         ring_gcc_tau;
    float *         ring_vl_mark;     // < 0.0f when no Voice Lock mark received yet
    uint8_t *       ring_vl_voiced;   // 0=unknown, 1=unvoiced, 2=voiced
    float *         ring_y_e;         // joined speech-band energy for safety-net check
    float *         ring_ref_e;       // reference speech-band energy for safety-net check
    float *         ring_p75_ratio;   // 75th-percentile speech subband gain |Y|^2/|Z_ref|^2
    uint8_t *       ring_aim_active;  // 1 when non-reference aim was applied on this hop

    // Pre-allocated chunk workspace for O(1) incremental cACGMM + Souden (zero alloc after open)
    float *         z_soa_re;         // [MICS_BINS * K * chunk_pad]
    float *         z_soa_im;         // [MICS_BINS * K * chunk_pad]
    float *         e_wt;             // [MICS_BINS * chunk_pad]     (K == 3 only)
    float *         inv_q0;           // [MICS_BINS * chunk_pad]     (K == 3 only)
    float *         inv_q1;           // [MICS_BINS * chunk_pad]     (K == 3 only)
    float *         G0;               // [MICS_BINS * chunk_pad]
    float *         chunk_marks;      // [chunk_pad]
    float *         chunk_valid;      // [chunk_pad]
    float *         g0_t;             // [chunk_pad]
    float *         g1_t;             // [chunk_pad]
    float *         e_sum_chunk;      // [MICS_BINS]

    // 12-second raw 16 kHz multi-channel ring + pinned first 3.1 s head buffer
    // for zero-alloc look-back re-filtering (block-floating-point int16_t: 96 dB dynamic range)
    int16_t *       raw_ring;         // [LIVE_RAW_CAP_16K * K]
    float *         raw_blk_scale;    // [LIVE_RAW_BLOCKS]
    int *           raw_blk_idx;      // [LIVE_RAW_BLOCKS] (-1 if empty)
    uint8_t *       raw_blk_mask;     // [LIVE_RAW_BLOCKS] healthy channel mask on that hop
    uint8_t *       raw_blk_ref;      // [LIVE_RAW_BLOCKS] reference channel on that hop
    int16_t *       head_raw_ring;    // [LIVE_HEAD_CAP_16K * K] pinned hops [0..LIVE_HEAD_BLOCKS)
    float *         head_blk_scale;   // [LIVE_HEAD_BLOCKS]
    int *           head_blk_idx;     // [LIVE_HEAD_BLOCKS] (-1 if empty)
    uint8_t *       head_blk_mask;    // [LIVE_HEAD_BLOCKS]
    uint8_t *       head_blk_ref;     // [LIVE_HEAD_BLOCKS]
    int             raw_archived_hops;// count of completed hops archived in raw_ring

    // Per-hop scratch (zero stack overflow, zero heap alloc)
    float           fft_win[MICS_FFT_N];
    float           fft_tmp_re[MICS_FFT_HALF];
    float           fft_tmp_im[MICS_FFT_HALF];
    float           cur_z_re[MICS_BINS * ORE_MICS_MAX_CHANNELS];
    float           cur_z_im[MICS_BINS * ORE_MICS_MAX_CHANNELS];
    float           y_re[MICS_BINS];
    float           y_im[MICS_BINS];
};

static void live_hist_add(ore_mics_live * m, float sp_e) {
    if (!(sp_e > 1e-11f)) return;
    if (!mics_isfinite(sp_e)) {
        m->energy_hist[LIVE_HIST_BINS - 1] += 1u;
        m->energy_hist_total += 1u;
        return;
    }
    const float lg  = logf(sp_e);
    const float pos = floorf((lg + 25.0f) * ((float) LIVE_HIST_BINS / 40.0f));
    int         bin = pos < 0.0f ? 0 : (pos >= (float) LIVE_HIST_BINS ? LIVE_HIST_BINS - 1 : (int) pos);
    m->energy_hist[bin] += 1u;
    m->energy_hist_total += 1u;
}

static float live_hist_percentile(const ore_mics_live * m, float frac) {
    if (m->energy_hist_total == 0u) return 1e-10f;
    uint32_t target = (uint32_t) ((float) m->energy_hist_total * frac);
    if (target < 1u) target = 1u;
    uint32_t acc = 0u;
    for (int b = 0; b < LIVE_HIST_BINS; ++b) {
        acc += m->energy_hist[b];
        if (acc >= target) {
            const float lg = -25.0f + ((float) b + 0.5f) * (40.0f / (float) LIVE_HIST_BINS);
            return expf(lg);
        }
    }
    return expf(15.0f);
}

static void live_set_plain_ref_weights(int K, int ref, float * w_re, float * w_im) {
    for (int f = 0; f < MICS_BINS; ++f) {
        for (int c = 0; c < K; ++c) {
            w_re[f * K + c] = (c == ref) ? 1.0f : 0.0f;
            w_im[f * K + c] = 0.0f;
        }
    }
}

// Builds distortionless isotropic MVDR aim `d_prior / ||d_prior||^2` (referenced
// to `ref` across healthy `mask` channels) from a dense `rtf_prior` or compact `ore_mics_prior`.
static void live_build_prior_aim(
    const ore_mics_live * m, int mask, int ref, float * out_re, float * out_im) {
    const int K = m->channels;
    live_set_plain_ref_weights(K, ref, out_re, out_im);
    if (m->has_rtf_prior) {
        build_prior_das_weights(K, mask, ref, m->rtf_d_re, m->rtf_d_im, m->rtf_lam,
                                m->rtf_gain, out_re, out_im);
        return;
    }
    if (!m->has_prior) return;
    int n_act = 0;
    for (int c = 0; c < K; ++c) {
        if (mask & (1 << c)) ++n_act;
    }
    if (n_act < 2 || !(mask & (1 << ref))) return;

    const float conf = mics_clampf(m->prior.confidence, 0.0f, 1.0f);
    if (K == 3) {
        const float g0 = 1.0f;
        const float g1 = mics_clampf(m->prior.gain_ratio[1], 0.2f, 5.0f);
        const float g2 = mics_clampf(m->prior.gain_ratio[2], 0.2f, 5.0f);
        herm3_t     diag_n;
        memset(&diag_n, 0, sizeof(diag_n));
        diag_n.d0 = g0 * g0;
        diag_n.d1 = g1 * g1;
        diag_n.d2 = g2 * g2;
        for (int f = 0; f < MICS_BINS; ++f) {
            const float hz = (float) f * (16000.0f / (float) MICS_FFT_N);
            float       dr[ORE_MICS_MAX_CHANNELS], di[ORE_MICS_MAX_CHANNELS];
            eval_prior_rtf(&m->prior, 3, hz, dr, di);
            herm3_t ps;
            ps.d0   = dr[0] * dr[0] + di[0] * di[0];
            ps.d1   = dr[1] * dr[1] + di[1] * di[1];
            ps.d2   = dr[2] * dr[2] + di[2] * di[2];
            ps.a01r = dr[0] * dr[1] + di[0] * di[1];
            ps.a01i = di[0] * dr[1] - dr[0] * di[1];
            ps.a02r = dr[0] * dr[2] + di[0] * di[2];
            ps.a02i = di[0] * dr[2] - dr[0] * di[2];
            ps.a12r = dr[1] * dr[2] + di[1] * di[2];
            ps.a12i = di[1] * dr[2] - dr[1] * di[2];
            float wr[3], wi[3];
            solve_souden_mvdr3(&ps, &diag_n, mask, ref, 12.0f, wr, wi);
            for (int c = 0; c < 3; ++c) {
                const float er    = (c == ref) ? 1.0f : 0.0f;
                out_re[f * 3 + c] = er + conf * (wr[c] - er);
                out_im[f * 3 + c] = conf * wi[c];
            }
        }
    } else {
        float eye_r[16] = { 0 }, eye_i[16] = { 0 };
        for (int c = 0; c < K; ++c) eye_r[c * K + c] = 1.0f;
        for (int f = 0; f < MICS_BINS; ++f) {
            const float hz = (float) f * (16000.0f / (float) MICS_FFT_N);
            float       dr[ORE_MICS_MAX_CHANNELS], di[ORE_MICS_MAX_CHANNELS];
            eval_prior_rtf(&m->prior, K, hz, dr, di);
            float psr[16] = { 0 }, psi[16] = { 0 };
            for (int i = 0; i < K; ++i) {
                for (int j = 0; j < K; ++j) {
                    psr[i * K + j] = dr[i] * dr[j] + di[i] * di[j];
                    psi[i * K + j] = di[i] * dr[j] - dr[i] * di[j];
                }
            }
            float wr[ORE_MICS_MAX_CHANNELS], wi[ORE_MICS_MAX_CHANNELS];
            solve_souden_mvdrK(K, psr, psi, eye_r, eye_i, mask, ref, 12.0f, wr, wi);
            for (int c = 0; c < K; ++c) {
                const float er    = (c == ref) ? 1.0f : 0.0f;
                out_re[f * K + c] = er + conf * (wr[c] - er);
                out_im[f * K + c] = conf * wi[c];
            }
        }
    }
}

static int live_weights_are_nonref(const float * w_re, const float * w_im, int K, int ref) {
    for (int f = 32; f <= 448; f += 4) {
        for (int c = 0; c < K; ++c) {
            const float er = (c == ref) ? 1.0f : 0.0f;
            if (fabsf(w_re[f * K + c] - er) > 0.03f || fabsf(w_im[f * K + c]) > 0.03f) return 1;
        }
    }
    return 0;
}

static void live_begin_crossfade(ore_mics_live * m, const float * cand_re, const float * cand_im) {
    const size_t n = (size_t) MICS_BINS * (size_t) m->channels;
    memcpy(m->w_prev_re, m->w_cur_re, n * sizeof(float));
    memcpy(m->w_prev_im, m->w_cur_im, n * sizeof(float));
    __atomic_add_fetch(&m->w_seq, 1u, __ATOMIC_ACQ_REL);
    memcpy(m->w_next_re, cand_re, n * sizeof(float));
    memcpy(m->w_next_im, cand_im, n * sizeof(float));
    __atomic_add_fetch(&m->w_seq, 1u, __ATOMIC_RELEASE);
    m->xfade_step    = 0;
    m->aim_is_nonref = live_weights_are_nonref(cand_re, cand_im, m->channels, m->ref_channel);
}

static void live_clear_owner_stats(ore_mics_live * m) {
    const int K = m->channels;
    if (K == 3) {
        memset(m->s_b0_acc3, 0, sizeof(herm3_t) * MICS_BINS);
        memset(m->phi_ss_acc3, 0, sizeof(herm3_t) * MICS_BINS);
    } else {
        const size_t nmat = (size_t) MICS_BINS * (size_t) (K * K);
        memset(m->phi_ssK_r, 0, nmat * sizeof(float));
        memset(m->phi_ssK_i, 0, nmat * sizeof(float));
    }
    memset(m->d_b0_acc, 0, sizeof(float) * MICS_BINS);
    memset(m->ws_acc, 0, sizeof(float) * MICS_BINS);
    m->owner_eff_frames = 0.0f;
    m->prior_seeded     = 0;
}

static void live_clear_all_stats(ore_mics_live * m) {
    const int K = m->channels;
    if (K == 3) {
        memset(m->s_b0_acc3, 0, sizeof(herm3_t) * MICS_BINS);
        memset(m->s_b1_acc3, 0, sizeof(herm3_t) * MICS_BINS);
        memset(m->phi_ss_acc3, 0, sizeof(herm3_t) * MICS_BINS);
        memset(m->phi_nn_acc3, 0, sizeof(herm3_t) * MICS_BINS);
    } else {
        const size_t nmat = (size_t) MICS_BINS * (size_t) (K * K);
        memset(m->phi_ssK_r, 0, nmat * sizeof(float));
        memset(m->phi_ssK_i, 0, nmat * sizeof(float));
        memset(m->phi_nnK_r, 0, nmat * sizeof(float));
        memset(m->phi_nnK_i, 0, nmat * sizeof(float));
    }
    memset(m->d_b0_acc, 0, sizeof(float) * MICS_BINS);
    memset(m->d_b1_acc, 0, sizeof(float) * MICS_BINS);
    memset(m->e_sum_acc, 0, sizeof(float) * MICS_BINS);
    memset(m->ws_acc, 0, sizeof(float) * MICS_BINS);
    memset(m->wn_acc, 0, sizeof(float) * MICS_BINS);
    memset(m->power_sum_acc, 0, sizeof(float) * MICS_BINS);
    m->power_cnt_acc    = 0;
    m->owner_eff_frames = 0.0f;
    m->room_eff_frames  = 0.0f;
    m->prior_seeded     = 0;
}

static void live_seed_b0_from_prior(ore_mics_live * m) {
    // Do NOT inject a synthetic isotropic matrix into s_b0_acc3 (which would create
    // an asymmetric logdet bias against class 0 in cACGMM!). Instead mark prior_seeded
    // so W_prior guides early seconds and prior blends smoothly into Phi_ss during warmup.
    if (!m->has_prior || m->channels != 3) return;
    m->prior_seeded = 1;
}

// Mode-3 distortionless GEV/Souden MVDR solver for 3 channels:
// Computes both exact Souden MVDR and the principal generalized-eigenvector
// (rank-1 distortionless MVDR, immune to Souden's `SNR/(SNR+K)` speech-attenuation
// bias in double-talk), blending smoothly by generalized output SNR excess `rho`
// under the same coherence-adaptive WNG ceiling as Mode 2.
static void live_solve_mvdr3(
    const herm3_t * phi_s_in, const herm3_t * phi_n_in,
    int active_mask, int ref, float wng_max,
    float w_re[3], float w_im[3]) {
    w_re[0] = w_re[1] = w_re[2] = 0.0f;
    w_im[0] = w_im[1] = w_im[2] = 0.0f;
    if (ref < 0 || ref >= 3) ref = 0;
    w_re[ref] = 1.0f;

    const int n_active = ((active_mask & 1) ? 1 : 0) + ((active_mask & 2) ? 1 : 0) + ((active_mask & 4) ? 1 : 0);
    if (n_active < 2 || !(active_mask & (1 << ref))) return;

    herm3_t ps = *phi_s_in;
    herm3_t pn = *phi_n_in;
    const float m0 = (active_mask & 1) ? 1.0f : 0.0f;
    const float m1 = (active_mask & 2) ? 1.0f : 0.0f;
    const float m2 = (active_mask & 4) ? 1.0f : 0.0f;
    ps.d0 *= m0; ps.d1 *= m1; ps.d2 *= m2;
    ps.a01r *= m0 * m1; ps.a01i *= m0 * m1;
    ps.a02r *= m0 * m2; ps.a02i *= m0 * m2;
    ps.a12r *= m1 * m2; ps.a12i *= m1 * m2;

    pn.d0 *= m0; pn.d1 *= m1; pn.d2 *= m2;
    pn.a01r *= m0 * m1; pn.a01i *= m0 * m1;
    pn.a02r *= m0 * m2; pn.a02i *= m0 * m2;
    pn.a12r *= m1 * m2; pn.a12i *= m1 * m2;

    const float tr_s = ps.d0 + ps.d1 + ps.d2;
    const float tr_n = pn.d0 + pn.d1 + pn.d2;
    if (!(tr_s > 1e-18f)) return;

    const float size_s = tr_s / (float) n_active;
    const float size_n = tr_n / (float) n_active;
    float base_load    = 1e-3f * size_n + 1e-14f;
    if (tr_n < 0.004f * tr_s) {
        const float quiet_load = 0.04f * size_s;
        if (quiet_load > base_load) base_load = quiet_load;
    }

    const float s_col_r[3][3] = {
        { ps.d0,   ps.a01r, ps.a02r },
        { ps.a01r, ps.d1,   ps.a12r },
        { ps.a02r, ps.a12r, ps.d2   },
    };
    const float s_col_i[3][3] = {
        { 0.0f,     -ps.a01i, -ps.a02i },
        { ps.a01i,   0.0f,    -ps.a12i },
        { ps.a02i,   ps.a12i,  0.0f    },
    };

    float max_coh2 = 0.0f;
    if ((active_mask & 3) == 3 && pn.d0 * pn.d1 > 1e-24f) {
        const float c2 = (pn.a01r * pn.a01r + pn.a01i * pn.a01i) / (pn.d0 * pn.d1);
        if (c2 > max_coh2) max_coh2 = c2;
    }
    if ((active_mask & 5) == 5 && pn.d0 * pn.d2 > 1e-24f) {
        const float c2 = (pn.a02r * pn.a02r + pn.a02i * pn.a02i) / (pn.d0 * pn.d2);
        if (c2 > max_coh2) max_coh2 = c2;
    }
    if ((active_mask & 6) == 6 && pn.d1 * pn.d2 > 1e-24f) {
        const float c2 = (pn.a12r * pn.a12r + pn.a12i * pn.a12i) / (pn.d1 * pn.d2);
        if (c2 > max_coh2) max_coh2 = c2;
    }
    const float coh_t   = mics_clampf((max_coh2 - 0.30f) / 0.45f, 0.0f, 1.0f);
    const float eff_wng = 4.0f + coh_t * (wng_max - 4.0f);

    float load_mult = 1.0f;
    for (int attempt = 0; attempt < 4; ++attempt) {
        const float load = base_load * load_mult;
        herm3_t     r    = pn;
        r.d0             = (active_mask & 1) ? (pn.d0 + load) : 1.0f;
        r.d1             = (active_mask & 2) ? (pn.d1 + load) : 1.0f;
        r.d2             = (active_mask & 4) ? (pn.d2 + load) : 1.0f;

        chol3_t L;
        if (!chol3_factor(&r, &L)) {
            load_mult *= 10.0f;
            continue;
        }

        // 1. Forward-solve Y = L^{-1} * Phi_ss (3 columns) and back-solve P = L^{-H} * Y
        float yr[3][3], yi[3][3];
        float p_r[3][3], p_i[3][3];
        for (int c = 0; c < 3; ++c) {
            const float b0r = s_col_r[c][0], b0i = s_col_i[c][0];
            const float b1r = s_col_r[c][1], b1i = s_col_i[c][1];
            const float b2r = s_col_r[c][2], b2i = s_col_i[c][2];
            const float y0r = b0r * L.r0;
            const float y0i = b0i * L.r0;
            const float y1r = (b1r - (L.l10r * y0r - L.l10i * y0i)) * L.r1;
            const float y1i = (b1i - (L.l10r * y0i + L.l10i * y0r)) * L.r1;
            const float y2r = (b2r - (L.l20r * y0r - L.l20i * y0i) - (L.l21r * y1r - L.l21i * y1i)) * L.r2;
            const float y2i = (b2i - (L.l20r * y0i + L.l20i * y0r) - (L.l21r * y1i + L.l21i * y1r)) * L.r2;
            yr[c][0] = y0r; yi[c][0] = y0i;
            yr[c][1] = y1r; yi[c][1] = y1i;
            yr[c][2] = y2r; yi[c][2] = y2i;

            const float s2r = y2r * L.r2;
            const float s2i = y2i * L.r2;
            const float s1r = (y1r - (L.l21r * s2r + L.l21i * s2i)) * L.r1;
            const float s1i = (y1i - (L.l21r * s2i - L.l21i * s2r)) * L.r1;
            const float s0r = (y0r - (L.l10r * s1r + L.l10i * s1i) - (L.l20r * s2r + L.l20i * s2i)) * L.r0;
            const float s0i = (y0i - (L.l10r * s1i - L.l10i * s1r) - (L.l20r * s2i - L.l20i * s2r)) * L.r0;
            p_r[c][0] = s0r; p_i[c][0] = s0i;
            p_r[c][1] = s1r; p_i[c][1] = s1i;
            p_r[c][2] = s2r; p_i[c][2] = s2i;
        }
        const float trP = p_r[0][0] + p_r[1][1] + p_r[2][2];
        if (!(trP > 1e-12f) || !mics_isfinite(trP)) {
            load_mult *= 10.0f;
            continue;
        }
        const float inv_tr = 1.0f / (trP + 1e-12f);
        float ws_r[3], ws_i[3];
        float wng_s = 0.0f;
        int   ok_s  = 1;
        for (int c = 0; c < 3; ++c) {
            if (active_mask & (1 << c)) {
                ws_r[c] = p_r[ref][c] * inv_tr;
                ws_i[c] = p_i[ref][c] * inv_tr;
            } else {
                ws_r[c] = ws_i[c] = 0.0f;
            }
            if (!mics_isfinite(ws_r[c]) || !mics_isfinite(ws_i[c])) { ok_s = 0; break; }
            wng_s += ws_r[c] * ws_r[c] + ws_i[c] * ws_i[c];
        }
        if (!ok_s || wng_s > eff_wng) {
            load_mult *= 10.0f;
            continue;
        }

        // 2. Whitened Hermitian H = L^{-1} Phi_ss L^{-H}: col i of H = L^{-1} conj(row i of Y)
        float hr[3][3], hi[3][3];
        for (int i = 0; i < 3; ++i) {
            const float b0r = yr[0][i], b0i = -yi[0][i];
            const float b1r = yr[1][i], b1i = -yi[1][i];
            const float b2r = yr[2][i], b2i = -yi[2][i];
            const float h0r = b0r * L.r0;
            const float h0i = b0i * L.r0;
            const float h1r = (b1r - (L.l10r * h0r - L.l10i * h0i)) * L.r1;
            const float h1i = (b1i - (L.l10r * h0i + L.l10i * h0r)) * L.r1;
            const float h2r = (b2r - (L.l20r * h0r - L.l20i * h0i) - (L.l21r * h1r - L.l21i * h1i)) * L.r2;
            const float h2i = (b2i - (L.l20r * h0i + L.l20i * h0r) - (L.l21r * h1i + L.l21i * h1r)) * L.r2;
            hr[i][0] = h0r; hi[i][0] = h0i;
            hr[i][1] = h1r; hi[i][1] = h1i;
            hr[i][2] = h2r; hi[i][2] = h2i;
        }
        hr[0][1] = 0.5f * (hr[0][1] + hr[1][0]); hr[1][0] = hr[0][1];
        hi[0][1] = 0.5f * (hi[0][1] - hi[1][0]); hi[1][0] = -hi[0][1];
        hr[0][2] = 0.5f * (hr[0][2] + hr[2][0]); hr[2][0] = hr[0][2];
        hi[0][2] = 0.5f * (hi[0][2] - hi[2][0]); hi[2][0] = -hi[0][2];
        hr[1][2] = 0.5f * (hr[1][2] + hr[2][1]); hr[2][1] = hr[1][2];
        hi[1][2] = 0.5f * (hi[1][2] - hi[2][1]); hi[2][1] = -hi[1][2];
        hi[0][0] = hi[1][1] = hi[2][2] = 0.0f;

        // 3. Principal eigenvector v1 of H via 6 power iterations (starting from Y[:, ref])
        float vr[3] = { yr[ref][0], yr[ref][1], yr[ref][2] };
        float vi[3] = { yi[ref][0], yi[ref][1], yi[ref][2] };
        float vn2   = vr[0]*vr[0]+vi[0]*vi[0]+vr[1]*vr[1]+vi[1]*vi[1]+vr[2]*vr[2]+vi[2]*vi[2];
        if (!(vn2 > 1e-24f)) {
            vr[0] = m0; vr[1] = m1; vr[2] = m2;
            vi[0] = vi[1] = vi[2] = 0.0f;
            vn2 = m0 + m1 + m2;
        }
        float inv_vn = 1.0f / sqrtf(vn2);
        for (int k = 0; k < 3; ++k) { vr[k] *= inv_vn; vi[k] *= inv_vn; }

        float lam1 = 0.0f;
        for (int it = 0; it < 6; ++it) {
            float nr[3] = { 0, 0, 0 }, ni[3] = { 0, 0, 0 };
            for (int r_i = 0; r_i < 3; ++r_i) {
                for (int c_i = 0; c_i < 3; ++c_i) {
                    nr[r_i] += hr[c_i][r_i] * vr[c_i] - hi[c_i][r_i] * vi[c_i];
                    ni[r_i] += hr[c_i][r_i] * vi[c_i] + hi[c_i][r_i] * vr[c_i];
                }
            }
            const float n2 = nr[0]*nr[0]+ni[0]*ni[0]+nr[1]*nr[1]+ni[1]*ni[1]+nr[2]*nr[2]+ni[2]*ni[2];
            if (!(n2 > 1e-24f)) break;
            lam1 = sqrtf(n2);
            const float inv = 1.0f / lam1;
            for (int k = 0; k < 3; ++k) { vr[k] = nr[k] * inv; vi[k] = ni[k] * inv; }
        }

        // Exact Souden (2010) trace-bias correction: in double-talk, tr(Phi_nn^{-1} Phi_yy)
        // includes (n_active - 1) noise eigenvalues, biasing |H(f)| below 1 by SNR/(SNR+K).
        // Subtracting a bounded fraction of the excess noise trace on speech-bearing bins
        // (rho > 0.5) preserves the exact Souden null direction (zero SIR loss!) while
        // restoring distortionless unity gain on the owner's voice!
        const float trH      = hr[0][0] + hr[1][1] + hr[2][2];
        const float noise_ev = mics_maxf(0.0f, (trH - lam1) / (float) (n_active - 1));
        const float rho      = (lam1 / (noise_ev + 1e-12f)) - 1.0f;
        const float corr_g   = 0.36f * mics_clampf((rho - 0.5f) / 2.2f, 0.0f, 1.0f);
        float       denom    = trH - corr_g * mics_maxf(0.0f, trH - lam1);
        float       scale    = (denom > 0.35f * trH) ? (trH / denom) : 1.0f;
        if (scale > 1.24f) scale = 1.24f;
        const float max_sc   = sqrtf((1.8f * eff_wng) / (wng_s + 1e-9f));
        if (scale > max_sc) scale = mics_maxf(1.0f, max_sc);

        for (int c = 0; c < 3; ++c) {
            w_re[c] = ws_r[c] * scale;
            w_im[c] = ws_i[c] * scale;
        }
        return;
    }
}

ORE_INLINE int live_aim_stands(const ore_mics_live * m) {
    return m->have_live_aim
           && !m->fast_reaim_pending
           && (m->frames_processed - m->aim_stand_frame) >= 150
           && m->owner_eff_frames >= 12.0f
           && m->room_eff_frames >= 6.0f;
}

// Solves candidate Souden/GEV MVDR weights into `out_re, out_im` for `(mask, ref)`
// from the current accumulated `Phi_ss_acc, Phi_nn_acc` (and optional prior).
// Returns 1 if a valid beamformed aim was produced, 0 if fallen back to plain `ref`.
// If `out_g_own` is non-NULL, writes predicted owner power preservation `(w^H Phi_ss w)/Phi_ss[ref,ref]`.
static int live_solve_aim(
    const ore_mics_live * m, int mask, int ref, int allow_prior_only,
    float wng_max, float * out_re, float * out_im, float * out_g_own, float * out_pred_snr) {
    const int K = m->channels;
    live_set_plain_ref_weights(K, ref, out_re, out_im);
    if (out_g_own) *out_g_own = 1.0f;
    if (out_pred_snr) *out_pred_snr = 1.0f;

    int n_act = 0;
    for (int c = 0; c < K; ++c) {
        if (mask & (1 << c)) ++n_act;
    }
    if (n_act < 2 || !(mask & (1 << ref))) return 0;

    const int use_live_s  = (m->owner_eff_frames >= 4.0f);
    const int has_any_pr  = (m->has_rtf_prior || m->has_prior);
    const int use_prior_s = (!use_live_s && allow_prior_only && has_any_pr && m->prior_seeded);
    const int use_live_n  = (m->room_eff_frames >= 3.0f);
    if (!use_live_n) {
        if (has_any_pr && m->prior_seeded && allow_prior_only) {
            live_build_prior_aim(m, mask, ref, out_re, out_im);
            return 1;
        }
        return 0;
    }
    if (!use_live_s && !use_prior_s) return 0;

    if (K == 3) {
        // 1. Quiet-room guard: when broadband room noise beside the owner is very low
        //    (SNR >= ~21 dB, nsr <= 0.008), joining brings negligible gain while risking
        //    self-cancellation drops -> stay at plain reference.
        float q_keep = 1.0f;
        if (use_live_s && use_live_n) {
            double tot_ps = 0.0, tot_pn = 0.0;
            for (int f = 32; f <= 448; ++f) {
                const float ws = m->ws_acc[f];
                const float wn = m->wn_acc[f];
                if (!(ws > 1.0f) || !(wn > 1.0f)) continue;
                const herm3_t * ps0 = &m->phi_ss_acc3[f];
                const herm3_t * pn0 = &m->phi_nn_acc3[f];
                const float tr_s = ((mask & 1) ? ps0->d0 : 0.0f) + ((mask & 2) ? ps0->d1 : 0.0f) + ((mask & 4) ? ps0->d2 : 0.0f);
                const float tr_n = ((mask & 1) ? pn0->d0 : 0.0f) + ((mask & 2) ? pn0->d1 : 0.0f) + ((mask & 4) ? pn0->d2 : 0.0f);
                tot_ps += (double) (tr_s / (ws + 1e-9f));
                tot_pn += (double) (tr_n / (wn + 1e-9f));
            }
            if (tot_ps > 1e-12) {
                float eff_nsr = (float) (tot_pn / (tot_ps + 1e-18));
                // Also inspect the voice-lock-independent room noise floor (p10 / p85 of
                // speech-band energy) while warming up or staying at reference so Voice Lock
                // leaking owner speech into Phi_nn in a quiet room stays at reference; once
                // an active noisy-room aim stands (>= 5 s), brief quiet lulls never damp it.
                if (m->energy_hist_total >= 48u && (!live_aim_stands(m) || !m->aim_is_nonref)) {
                    const float p10      = live_hist_percentile(m, 0.10f);
                    const float p85      = live_hist_percentile(m, 0.85f);
                    const float true_nsr = p10 / (p85 + 1e-18f);
                    if (true_nsr < eff_nsr) eff_nsr = true_nsr;
                }
                q_keep = mics_clampf((eff_nsr - 0.0045f) / 0.0065f, 0.0f, 1.0f);
            }
        }
        if (q_keep <= 0.02f) {
            return 1;  // plain reference weights already set; stay distortionless in quiet rooms
        }

        double ps_ref_sum = 0.0, pn_ref_sum = 0.0, ps_out_sum = 0.0, pn_out_sum = 0.0;
        for (int f = 0; f < MICS_BINS; ++f) {
            const float ws = m->ws_acc[f];
            const float wn = m->wn_acc[f];
            if (!(wn > 1e-4f)) continue;

            herm3_t pn = m->phi_nn_acc3[f];
            const float inv_n = 1.0f / (wn + 1e-9f);
            pn.d0 *= inv_n; pn.d1 *= inv_n; pn.d2 *= inv_n;
            pn.a01r *= inv_n; pn.a01i *= inv_n;
            pn.a02r *= inv_n; pn.a02i *= inv_n;
            pn.a12r *= inv_n; pn.a12i *= inv_n;

            herm3_t ps;
            memset(&ps, 0, sizeof(ps));
            if (use_live_s && ws > 1e-4f) {
                const float inv_s = 1.0f / (ws + 1e-9f);
                ps.d0   = m->phi_ss_acc3[f].d0 * inv_s;
                ps.d1   = m->phi_ss_acc3[f].d1 * inv_s;
                ps.d2   = m->phi_ss_acc3[f].d2 * inv_s;
                ps.a01r = m->phi_ss_acc3[f].a01r * inv_s;
                ps.a01i = m->phi_ss_acc3[f].a01i * inv_s;
                ps.a02r = m->phi_ss_acc3[f].a02r * inv_s;
                ps.a02i = m->phi_ss_acc3[f].a02i * inv_s;
                ps.a12r = m->phi_ss_acc3[f].a12r * inv_s;
                ps.a12i = m->phi_ss_acc3[f].a12i * inv_s;
            }
            const herm3_t ps_live = ps;
            if (m->has_rtf_prior && m->prior_seeded && m->rtf_lam[f] > 1e-4f) {
                const float lf    = m->rtf_lam[f];
                const float dr[3] = { m->rtf_d_re[f * 3 + 0], m->rtf_d_re[f * 3 + 1], m->rtf_d_re[f * 3 + 2] };
                const float di[3] = { m->rtf_d_im[f * 3 + 0], m->rtf_d_im[f * 3 + 1], m->rtf_d_im[f * 3 + 2] };
                const float dn2   = dr[0]*dr[0] + di[0]*di[0] + dr[1]*dr[1] + di[1]*di[1] + dr[2]*dr[2] + di[2]*di[2] + 1e-12f;
                const float ref_p = use_live_s
                    ? mics_maxf((ps.d0 + ps.d1 + ps.d2), (pn.d0 + pn.d1 + pn.d2) * 0.33f)
                    : mics_maxf(pn.d0 + pn.d1 + pn.d2, 1e-8f);
                const float pw    = mics_minf(lf / mics_maxf(1.0f - lf, 0.05f), 16.0f) * (ref_p / dn2);
                herm3_add_rank1(&ps, pw, dr, di);
                const float ld = 0.012f * lf * ((pn.d0 + pn.d1 + pn.d2) * 0.3333333f);
                pn.d0 += ld; pn.d1 += ld; pn.d2 += ld;
            } else if (m->has_prior && m->prior_seeded && ws < 12.0f) {
                const float hz = (float) f * (16000.0f / (float) MICS_FFT_N);
                float       dr[ORE_MICS_MAX_CHANNELS], di[ORE_MICS_MAX_CHANNELS];
                eval_prior_rtf(&m->prior, 3, hz, dr, di);
                const float blend = (1.0f - ws / 12.0f) * m->prior.confidence;
                const float ref_p = use_live_s
                    ? mics_maxf((ps.d0 + ps.d1 + ps.d2) * 0.33f, (pn.d0 + pn.d1 + pn.d2) * 0.33f)
                    : mics_maxf((pn.d0 + pn.d1 + pn.d2) * 0.33f, 1e-8f);
                const float pw    = ref_p * blend;
                herm3_add_rank1(&ps, pw, dr, di);
            }

            float wr[3], wi[3];
            live_solve_mvdr3(&ps, &pn, mask, ref, wng_max, wr, wi);
            for (int c = 0; c < 3; ++c) {
                out_re[f * 3 + c] = wr[c];
                out_im[f * 3 + c] = wi[c];
            }
            if (use_live_s && f >= 32 && f <= 448 && ws > 1.0f && wn > 1.0f) {
                const float pr_s = (ref == 0) ? ps_live.d0 : ((ref == 1) ? ps_live.d1 : ps_live.d2);
                const float pr_n = (ref == 0) ? pn.d0 : ((ref == 1) ? pn.d1 : pn.d2);
                ps_ref_sum += (double) pr_s;
                pn_ref_sum += (double) pr_n;
                ps_out_sum += (double) herm3_quad_form(&ps_live, mask, wr, wi);
                pn_out_sum += (double) herm3_quad_form(&pn, mask, wr, wi);
            }
        }

        // 2. Early-take / post-turn self-leak guard: during the first ~5 s (and 5 s after
        //    a head turn/reset) when Voice Lock marks can leak owner speech into Phi_nn,
        //    blend back to ref if spatial SNR benefit is low. Once the aim stands (>= 5 s
        //    with mature owner+room stats), match the full MVDR aim with zero dB cost!
        float gain_keep = 1.0f;
        if (use_live_s && use_live_n && ps_ref_sum > 1e-12 && pn_ref_sum > 1e-12) {
            const float g_own         = (float) (ps_out_sum / (ps_ref_sum + 1e-18));
            const float g_noi         = (float) (pn_out_sum / (pn_ref_sum + 1e-18));
            const float pred_snr_gain = g_own / (g_noi + 1e-12f);
            if (out_g_own) *out_g_own = g_own;
            if (out_pred_snr) *out_pred_snr = pred_snr_gain;
            if (!live_aim_stands(m)) {
                gain_keep = mics_clampf((pred_snr_gain - 1.15f) / 0.25f, 0.0f, 1.0f);
                if (g_own < 0.62f && pred_snr_gain < 1.70f) {
                    const float o_keep = mics_clampf((g_own - 0.40f) / 0.22f, 0.0f, 1.0f);
                    if (o_keep < gain_keep) gain_keep = o_keep;
                }
            }
        }
        const float aim_keep = mics_minf(q_keep, gain_keep);
        if (aim_keep < 0.999f) {
            for (int f = 0; f < MICS_BINS; ++f) {
                for (int c = 0; c < 3; ++c) {
                    const float er    = (c == ref) ? 1.0f : 0.0f;
                    out_re[f * 3 + c] = er + aim_keep * (out_re[f * 3 + c] - er);
                    out_im[f * 3 + c] = aim_keep * out_im[f * 3 + c];
                }
            }
        }
    } else {
        for (int f = 0; f < MICS_BINS; ++f) {
            const float ws = m->ws_acc[f];
            const float wn = m->wn_acc[f];
            if (!(ws > 1e-4f) || !(wn > 1e-4f)) continue;
            const float  inv_s = 1.0f / (ws + 1e-9f);
            const float  inv_n = 1.0f / (wn + 1e-9f);
            const size_t off   = (size_t) f * (size_t) (K * K);
            float        psr[16], psi[16], pnr[16], pni[16];
            for (int i = 0; i < K * K; ++i) {
                psr[i] = m->phi_ssK_r[off + (size_t) i] * inv_s;
                psi[i] = m->phi_ssK_i[off + (size_t) i] * inv_s;
                pnr[i] = m->phi_nnK_r[off + (size_t) i] * inv_n;
                pni[i] = m->phi_nnK_i[off + (size_t) i] * inv_n;
            }
            float wr[ORE_MICS_MAX_CHANNELS], wi[ORE_MICS_MAX_CHANNELS];
            solve_souden_mvdrK(K, psr, psi, pnr, pni, mask, ref, wng_max, wr, wi);
            for (int c = 0; c < K; ++c) {
                out_re[f * K + c] = wr[c];
                out_im[f * K + c] = wi[c];
            }
        }
    }
    return 1;
}

void ore_mics_live_reset(ore_mics_live * m, const ore_mics_prior * prior) {
    if (!m) return;
    memset(m->dec_hist, 0, sizeof(m->dec_hist));
    m->dec_phase     = 0;
    m->dec_total_16k = 0;
    m->dec_skip_rem  = (m->sample_rate == 48000) ? LIVE_DEC_DELAY_16K : 0;
    memset(m->int_hist, 0, sizeof(m->int_hist));
    memset(m->ref_lp_hist, 0, sizeof(m->ref_lp_hist));
    memset(m->ref_48_hist, 0, sizeof(m->ref_48_hist));
    memset(m->ref_48_delay, 0, sizeof(m->ref_48_delay));
    m->ref_48_delay_pos = 0;
    memset(m->hp_ring, 0, sizeof(m->hp_ring));
    m->hp_ring_pos    = 0;
    m->hi_gain_q[0] = m->hi_gain_q[1] = m->hi_gain_q[2] = m->hi_gain_q[3] = 1.0f;
    m->hi_gain_smooth = 1.0f;

    memset(m->in_buf, 0, sizeof(m->in_buf));
    m->in_fill               = 0;
    memset(m->ola_buf, 0, sizeof(m->ola_buf));
    m->samples_in_16k        = 0;
    m->frames_processed      = 0;
    m->next_update_frame     = m->aim_frames;
    m->stats_committed_frame = 0;

    for (int c = 0; c < ORE_MICS_MAX_CHANNELS; ++c) {
        m->ch_rms_ema[c]  = 0.0f;
        m->ch_clip_ema[c] = 0.0f;
        m->ch_rel_ema[c]  = 1.0f;
        m->ch_dead[c]     = 0;
        m->ch_clipped[c]  = 0;
    }
    m->ch_rel_count       = 0;
    m->knock_hold_hops    = 0;
    m->ref_pipe[0] = m->ref_pipe[1] = m->ref_pipe[2] = m->ref_pipe[3] = 0;
    m->active_mask        = (1 << m->channels) - 1;
    m->ref_channel        = 0;
    m->last_healthy_ref   = 0;
    m->stats_mask         = 0;
    m->subset_mask_chunks = 0;
    m->subset_mask_val    = 0;

    memset(m->energy_hist, 0, sizeof(m->energy_hist));
    m->energy_hist_total  = 0u;

    m->used_voice_lock    = 0;
    m->anchor_tau         = 0.0f;
    m->anchor_tau_num     = 0.0f;
    m->anchor_tau_den     = 0.0f;
    m->max_seen_tau       = 0.0f;
    m->owner_gcc_ema      = 0.0f;
    m->owner_frames_total = 0.0f;
    m->mark_q_head        = 0;
    m->mark_q_count       = 0;

    m->aim_updates            = 0;
    m->aim_kept               = 0;
    m->head_shifts            = 0;
    m->have_live_aim          = 0;
    m->aim_is_nonref          = 0;
    m->aim_certainty          = 0.0f;
    m->xfade_step             = LIVE_XFADE_BLOCKS;
    m->last_vl_mark_end_16k   = -1;
    m->last_vl_push_16k       = -1;
    m->last_vl_mark_prob      = 0.0f;
    m->marks_dirty            = 0;
    m->safety_under_hops      = 0;
    m->safety_boost_hops      = 0;
    m->safety_stale_hops      = 0;
    m->safety_cooldown_hops   = 0;
    m->fast_reaim_pending     = 0;
    m->last_shift_check_frame = 0;
    m->safety_fallbacks       = 0;
    m->output_bypassed        = 0;
    m->bypass_gain            = 0.0f;
    m->consecutive_bypasses   = 0;
    m->bypass_healthy_hops    = 0;
    m->bypass_still_bad_hops  = 0;
    m->aim_stand_frame        = 0;

    for (int s = 0; s < m->ring_cap; ++s) {
        m->ring_frame_idx[s]  = -1;
        m->ring_mask[s]       = 0;
        m->ring_sp_e[s]       = 0.0f;
        m->ring_gcc_peak[s]   = 0.0f;
        m->ring_gcc_tau[s]    = 0.0f;
        m->ring_vl_mark[s]    = -1.0f;
        m->ring_vl_voiced[s]  = 0;
        m->ring_y_e[s]        = 0.0f;
        m->ring_ref_e[s]      = 0.0f;
        m->ring_p75_ratio[s]  = 1.0f;
        m->ring_aim_active[s] = 0;
    }
    for (int b = 0; b < LIVE_RAW_BLOCKS; ++b) {
        m->raw_blk_scale[b] = 0.0f;
        m->raw_blk_idx[b]   = -1;
        m->raw_blk_mask[b]  = (uint8_t) ((1 << m->channels) - 1);
        m->raw_blk_ref[b]   = 0;
    }
    for (int b = 0; b < LIVE_HEAD_BLOCKS; ++b) {
        m->head_blk_scale[b] = 0.0f;
        m->head_blk_idx[b]   = -1;
        m->head_blk_mask[b]  = (uint8_t) ((1 << m->channels) - 1);
        m->head_blk_ref[b]   = 0;
    }
    m->raw_archived_hops = 0;

    live_clear_all_stats(m);
    m->has_rtf_prior = 0;
    for (int c = 0; c < ORE_MICS_MAX_CHANNELS; ++c) m->rtf_gain[c] = 1.0f;

    if (prior && ore_mics_prior_is_valid(prior, m->channels)) {
        m->has_prior   = 1;
        m->prior       = *prior;
        m->using_prior = 1;
        const float pt = (m->channels >= 3) ? m->prior.tdoa_sec[2] : m->prior.tdoa_sec[1];
        // Note: compute_gcc_phat(0, 2) returns -tdoa_sec[2]; guard against reverberant phase-slope priors.
        if (fabsf(pt) <= 0.00045f) {
            m->anchor_tau     = -pt;
            m->anchor_tau_num = -pt * 2.0f;
            m->anchor_tau_den = 2.0f;
        }
        live_seed_b0_from_prior(m);
        live_build_prior_aim(m, m->active_mask, m->ref_channel, m->w_cur_re, m->w_cur_im);
        m->aim_is_nonref = live_weights_are_nonref(m->w_cur_re, m->w_cur_im, m->channels, m->ref_channel);
        m->aim_certainty = 0.18f * mics_clampf(m->prior.confidence, 0.2f, 1.0f);
    } else {
        m->has_prior   = 0;
        m->using_prior = 0;
        ore_mics_prior_init(&m->prior, m->channels);
        live_set_plain_ref_weights(m->channels, 0, m->w_cur_re, m->w_cur_im);
    }
    const size_t wn = (size_t) MICS_BINS * (size_t) m->channels;
    __atomic_add_fetch(&m->w_seq, 1u, __ATOMIC_ACQ_REL);
    memcpy(m->w_prev_re, m->w_cur_re, wn * sizeof(float));
    memcpy(m->w_prev_im, m->w_cur_im, wn * sizeof(float));
    memcpy(m->w_next_re, m->w_cur_re, wn * sizeof(float));
    memcpy(m->w_next_im, m->w_cur_im, wn * sizeof(float));
    __atomic_add_fetch(&m->w_seq, 1u, __ATOMIC_RELEASE);
}

ore_mics_live * ore_mics_live_open(const ore_mics_live_config * cfg) {
    if (!cfg) return NULL;
    if (cfg->sample_rate != 16000 && cfg->sample_rate != 48000) return NULL;
    const int K = (cfg->channels == 0) ? ORE_MICS_DEFAULT_CHANNELS : cfg->channels;
    if (K < 2 || K > ORE_MICS_MAX_CHANNELS) return NULL;
    if (cfg->aim_interval_ms < 0 || cfg->cacgmm_rounds < 0) return NULL;

    int aim_ms = (cfg->aim_interval_ms == 0) ? 1000 : cfg->aim_interval_ms;
    if (aim_ms < 250) aim_ms = 250;
    if (aim_ms > 4000) aim_ms = 4000;
    int aim_frames = (int) (((int64_t) aim_ms * 16000 + 256000) / 512000);
    if (aim_frames < 8) aim_frames = 8;
    if (aim_frames > 125) aim_frames = 125;

    const int rounds    = (cfg->cacgmm_rounds == 0) ? MICS_CACGMM_DEF : ORE_MIN(cfg->cacgmm_rounds, 12);
    const int ring_cap  = aim_frames + LIVE_VL_LAG_FRAMES + 4;
    const int chunk_cap = aim_frames + 4;
    const int chunk_pad = (chunk_cap + 3) & ~3;

    // Single contiguous allocation: fixed memory for 100+ s takes, zero alloc after open.
    size_t off = align64(sizeof(struct ore_mics_live));
    size_t off_sb0 = 0, off_sb1 = 0, off_pss3 = 0, off_pnn3 = 0;
    size_t off_ssKr = 0, off_ssKi = 0, off_nnKr = 0, off_nnKi = 0;
    if (K == 3) {
        off_sb0  = off; off += align64(sizeof(herm3_t) * MICS_BINS);
        off_sb1  = off; off += align64(sizeof(herm3_t) * MICS_BINS);
        off_pss3 = off; off += align64(sizeof(herm3_t) * MICS_BINS);
        off_pnn3 = off; off += align64(sizeof(herm3_t) * MICS_BINS);
    } else {
        const size_t msz = sizeof(float) * (size_t) MICS_BINS * (size_t) (K * K);
        off_ssKr = off; off += align64(msz);
        off_ssKi = off; off += align64(msz);
        off_nnKr = off; off += align64(msz);
        off_nnKi = off; off += align64(msz);
    }
    const size_t fbin_sz = sizeof(float) * MICS_BINS;
    const size_t off_db0 = off; off += align64(fbin_sz);
    const size_t off_db1 = off; off += align64(fbin_sz);
    const size_t off_es  = off; off += align64(fbin_sz);
    const size_t off_ws  = off; off += align64(fbin_sz);
    const size_t off_wn  = off; off += align64(fbin_sz);
    const size_t off_ps  = off; off += align64(fbin_sz);
    const size_t off_esc = off; off += align64(fbin_sz);

    const size_t w_sz    = sizeof(float) * (size_t) MICS_BINS * (size_t) K;
    const size_t off_wpr = off; off += align64(w_sz);
    const size_t off_wpi = off; off += align64(w_sz);
    const size_t off_wnr = off; off += align64(w_sz);
    const size_t off_wni = off; off += align64(w_sz);
    const size_t off_wcr = off; off += align64(w_sz);
    const size_t off_wci = off; off += align64(w_sz);
    const size_t off_wdr = off; off += align64(w_sz);
    const size_t off_wdi = off; off += align64(w_sz);

    const size_t ring_z_sz = sizeof(float) * (size_t) ring_cap * (size_t) MICS_BINS * (size_t) K;
    const size_t off_rzr   = off; off += align64(ring_z_sz);
    const size_t off_rzi   = off; off += align64(ring_z_sz);
    const size_t off_ridx  = off; off += align64(sizeof(int) * (size_t) ring_cap);
    const size_t off_rmsk  = off; off += align64(sizeof(uint8_t) * (size_t) ring_cap);
    const size_t off_rspe  = off; off += align64(sizeof(float) * (size_t) ring_cap);
    const size_t off_rgp   = off; off += align64(sizeof(float) * (size_t) ring_cap);
    const size_t off_rgt   = off; off += align64(sizeof(float) * (size_t) ring_cap);
    const size_t off_rvl   = off; off += align64(sizeof(float) * (size_t) ring_cap);
    const size_t off_rvv   = off; off += align64(sizeof(uint8_t) * (size_t) ring_cap);
    const size_t off_rye   = off; off += align64(sizeof(float) * (size_t) ring_cap);
    const size_t off_rre   = off; off += align64(sizeof(float) * (size_t) ring_cap);
    const size_t off_rp75  = off; off += align64(sizeof(float) * (size_t) ring_cap);
    const size_t off_ract  = off; off += align64(sizeof(uint8_t) * (size_t) ring_cap);

    const size_t soa_sz   = sizeof(float) * (size_t) MICS_BINS * (size_t) K * (size_t) chunk_pad;
    const size_t ft_sz    = sizeof(float) * (size_t) MICS_BINS * (size_t) chunk_pad;
    const size_t off_zsr  = off; off += align64(soa_sz);
    const size_t off_zsi  = off; off += align64(soa_sz);
    size_t off_ew = 0, off_iq0 = 0, off_iq1 = 0;
    if (K == 3) {
        off_ew  = off; off += align64(ft_sz);
        off_iq0 = off; off += align64(ft_sz);
        off_iq1 = off; off += align64(ft_sz);
    }
    const size_t off_g0   = off; off += align64(ft_sz);
    const size_t cp_sz    = sizeof(float) * (size_t) chunk_pad;
    const size_t off_cmk  = off; off += align64(cp_sz);
    const size_t off_cvl  = off; off += align64(cp_sz);
    const size_t off_g0t  = off; off += align64(cp_sz);
    const size_t off_g1t  = off; off += align64(cp_sz);
    const size_t off_raw  = off; off += align64(sizeof(int16_t) * (size_t) LIVE_RAW_CAP_16K * (size_t) K);
    const size_t off_rbs  = off; off += align64(sizeof(float) * (size_t) LIVE_RAW_BLOCKS);
    const size_t off_rbi  = off; off += align64(sizeof(int) * (size_t) LIVE_RAW_BLOCKS);
    const size_t off_rbm  = off; off += align64(sizeof(uint8_t) * (size_t) LIVE_RAW_BLOCKS);
    const size_t off_rbr  = off; off += align64(sizeof(uint8_t) * (size_t) LIVE_RAW_BLOCKS);
    const size_t off_hraw = off; off += align64(sizeof(int16_t) * (size_t) LIVE_HEAD_CAP_16K * (size_t) K);
    const size_t off_hbs  = off; off += align64(sizeof(float) * (size_t) LIVE_HEAD_BLOCKS);
    const size_t off_hbi  = off; off += align64(sizeof(int) * (size_t) LIVE_HEAD_BLOCKS);
    const size_t off_hbm  = off; off += align64(sizeof(uint8_t) * (size_t) LIVE_HEAD_BLOCKS);
    const size_t off_hbr  = off; off += align64(sizeof(uint8_t) * (size_t) LIVE_HEAD_BLOCKS);
    const size_t off_rdr  = off; off += align64(w_sz);
    const size_t off_rdi  = off; off += align64(w_sz);
    const size_t off_rlam = off; off += align64(fbin_sz);

    uint8_t * block = (uint8_t *) ore_alloc(off);
    if (!block) return NULL;

    ore_mics_live * m  = (ore_mics_live *) block;
    m->total_bytes     = off;
    m->sample_rate     = cfg->sample_rate;
    m->channels        = K;
    m->want_48k_out    = (cfg->sample_rate == 48000 && cfg->want_48k_out) ? 1 : 0;
    m->aim_interval_ms = aim_ms;
    m->aim_frames      = aim_frames;
    m->cacgmm_rounds   = rounds;
    m->ring_cap        = ring_cap;
    m->chunk_cap       = chunk_cap;
    m->chunk_pad       = chunk_pad;

    if (K == 3) {
        m->s_b0_acc3   = (herm3_t *) (block + off_sb0);
        m->s_b1_acc3   = (herm3_t *) (block + off_sb1);
        m->phi_ss_acc3 = (herm3_t *) (block + off_pss3);
        m->phi_nn_acc3 = (herm3_t *) (block + off_pnn3);
    } else {
        m->phi_ssK_r = (float *) (block + off_ssKr);
        m->phi_ssK_i = (float *) (block + off_ssKi);
        m->phi_nnK_r = (float *) (block + off_nnKr);
        m->phi_nnK_i = (float *) (block + off_nnKi);
    }
    m->d_b0_acc       = (float *) (block + off_db0);
    m->d_b1_acc       = (float *) (block + off_db1);
    m->e_sum_acc      = (float *) (block + off_es);
    m->ws_acc         = (float *) (block + off_ws);
    m->wn_acc         = (float *) (block + off_wn);
    m->power_sum_acc  = (float *) (block + off_ps);
    m->e_sum_chunk    = (float *) (block + off_esc);

    m->w_prev_re      = (float *) (block + off_wpr);
    m->w_prev_im      = (float *) (block + off_wpi);
    m->w_next_re      = (float *) (block + off_wnr);
    m->w_next_im      = (float *) (block + off_wni);
    m->w_cur_re       = (float *) (block + off_wcr);
    m->w_cur_im       = (float *) (block + off_wci);
    m->w_cand_re      = (float *) (block + off_wdr);
    m->w_cand_im      = (float *) (block + off_wdi);

    m->ring_z_re      = (float *) (block + off_rzr);
    m->ring_z_im      = (float *) (block + off_rzi);
    m->ring_frame_idx = (int *) (block + off_ridx);
    m->ring_mask      = (uint8_t *) (block + off_rmsk);
    m->ring_sp_e      = (float *) (block + off_rspe);
    m->ring_gcc_peak  = (float *) (block + off_rgp);
    m->ring_gcc_tau   = (float *) (block + off_rgt);
    m->ring_vl_mark   = (float *) (block + off_rvl);
    m->ring_vl_voiced = (uint8_t *) (block + off_rvv);
    m->ring_y_e       = (float *) (block + off_rye);
    m->ring_ref_e     = (float *) (block + off_rre);
    m->ring_p75_ratio = (float *) (block + off_rp75);
    m->ring_aim_active = (uint8_t *) (block + off_ract);

    m->z_soa_re       = (float *) (block + off_zsr);
    m->z_soa_im       = (float *) (block + off_zsi);
    if (K == 3) {
        m->e_wt   = (float *) (block + off_ew);
        m->inv_q0 = (float *) (block + off_iq0);
        m->inv_q1 = (float *) (block + off_iq1);
    }
    m->G0            = (float *) (block + off_g0);
    m->chunk_marks   = (float *) (block + off_cmk);
    m->chunk_valid   = (float *) (block + off_cvl);
    m->g0_t          = (float *) (block + off_g0t);
    m->g1_t          = (float *) (block + off_g1t);
    m->raw_ring       = (int16_t *) (block + off_raw);
    m->raw_blk_scale  = (float *) (block + off_rbs);
    m->raw_blk_idx    = (int *) (block + off_rbi);
    m->raw_blk_mask   = (uint8_t *) (block + off_rbm);
    m->raw_blk_ref    = (uint8_t *) (block + off_rbr);
    m->head_raw_ring  = (int16_t *) (block + off_hraw);
    m->head_blk_scale = (float *) (block + off_hbs);
    m->head_blk_idx   = (int *) (block + off_hbi);
    m->head_blk_mask  = (uint8_t *) (block + off_hbm);
    m->head_blk_ref   = (uint8_t *) (block + off_hbr);
    m->rtf_d_re       = (float *) (block + off_rdr);
    m->rtf_d_im       = (float *) (block + off_rdi);
    m->rtf_lam        = (float *) (block + off_rlam);

    mics_fft_plan_init(&m->fft);
    mics_fir3_init(&m->fir3);
    ore_mics_live_reset(m, cfg->prior);
    return m;
}

void ore_mics_live_close(ore_mics_live * m) {
    if (!m) return;
    ore_free(m);
}

size_t ore_mics_live_memory_bytes(const ore_mics_live * m) { return m ? m->total_bytes : 0; }

int ore_mics_live_latency_samples_16k(const ore_mics_live * m) {
    if (!m) return 0;
    return MICS_FFT_N - MICS_HOP;  // 1536 samples (96 ms), identical to Mode 1
}

// Evaluates steering-vector coherence between the current chunk's high-SNR owner
// bins (`marks > 0.50` and owner power > noise power) and accumulated `Phi_ss_acc3`
// (or `prior`) to detect owner head movements (20 cm+) or a stale prior before cACGMM runs.
// Returns 1 if a genuine owner direction shift is detected.
static int live_detect_head_shift3(
    const ore_mics_live * m, int Tc, int T_pad, int mask, int ref, int strict, int * out_collides_nn) {
    if (out_collides_nn) *out_collides_nn = 0;
    const int have_acc = (m->owner_eff_frames >= 12.0f);
    if (!have_acc && !(m->has_prior && m->prior_seeded)) return 0;

    int strong_cnt = 0;
    const float mark_thr = strict ? 0.50f : 0.42f;
    for (int t = 0; t < Tc; ++t) {
        if (m->chunk_valid[t] > 0.5f && m->chunk_marks[t] > mark_thr) ++strong_cnt;
    }
    if (strong_cnt < (strict ? 12 : 6)) return 0;

    double coh_lo_sum = 0.0, coh_hi_sum = 0.0, src_coh_sum = 0.0, nn_coh_sum = 0.0;
    double inv_ss_sum = 0.0, inv_nn_sum = 0.0;
    int    n_lo = 0, n_hi = 0, n_src = 0, n_nn = 0, n_inv = 0;

    for (int f = 48; f <= 448; f += 4) {
        const size_t  fbase = (size_t) f * 3u * (size_t) T_pad;
        const float * r0    = m->z_soa_re + fbase + 0u * (size_t) T_pad;
        const float * r1    = m->z_soa_re + fbase + 1u * (size_t) T_pad;
        const float * r2    = m->z_soa_re + fbase + 2u * (size_t) T_pad;
        const float * i0    = m->z_soa_im + fbase + 0u * (size_t) T_pad;
        const float * i1    = m->z_soa_im + fbase + 1u * (size_t) T_pad;
        const float * i2    = m->z_soa_im + fbase + 2u * (size_t) T_pad;

        float hr[3] = { 0, 0, 0 }, hi[3] = { 0, 0, 0 };
        float dref = 0.0f, trc = 0.0f, wtot = 0.0f;
        for (int t = 0; t < Tc; ++t) {
            if (m->chunk_valid[t] < 0.5f || m->chunk_marks[t] <= mark_thr) continue;
            const float w     = m->chunk_marks[t];
            const float ar[3] = { r0[t], r1[t], r2[t] };
            const float ai[3] = { i0[t], i1[t], i2[t] };
            const float rr    = ar[ref], ri = ai[ref];
            dref += w * (rr * rr + ri * ri);
            wtot += w;
            for (int c = 0; c < 3; ++c) {
                if (!(mask & (1 << c))) continue;
                trc += w * (ar[c] * ar[c] + ai[c] * ai[c]);
                hr[c] += w * (ar[c] * rr + ai[c] * ri);
                hi[c] += w * (ai[c] * rr - ar[c] * ri);
            }
        }
        if (!(dref > 1e-8f) || !(trc > 1e-8f) || !(wtot > 2.0f)) continue;

        const float nh      = hr[0] * hr[0] + hi[0] * hi[0] + hr[1] * hr[1] + hi[1] * hi[1] + hr[2] * hr[2] + hi[2] * hi[2];
        const float bin_coh = nh / (dref * trc + 1e-18f);

        // Inversion / owner-in-Phi_nn check across ALL moderate-power speech bins
        // (cannot rely on avg_chk_p >= 1.35 * avg_nn_p when the owner was mistakenly put
        // into Phi_nn at the start, because avg_nn_p IS the owner's own voice power!).
        if (have_acc && out_collides_nn && m->ws_acc[f] > 4.0f && m->wn_acc[f] > 4.0f && nh > 1e-18f) {
            const herm3_t * ps = &m->phi_ss_acc3[f];
            const herm3_t * pn = &m->phi_nn_acc3[f];
            const float tr_s   = ((mask & 1) ? ps->d0 : 0.0f) + ((mask & 2) ? ps->d1 : 0.0f) + ((mask & 4) ? ps->d2 : 0.0f);
            const float tr_n   = ((mask & 1) ? pn->d0 : 0.0f) + ((mask & 2) ? pn->d1 : 0.0f) + ((mask & 4) ? pn->d2 : 0.0f);
            const float avg_chk_p = trc / wtot;
            const float avg_nn_p  = tr_n / (m->wn_acc[f] + 1e-9f);
            if (tr_s > 1e-18f && tr_n > 1e-18f && avg_chk_p >= 0.55f * avg_nn_p) {
                inv_ss_sum += (double) (herm3_quad_form(ps, mask, hr, hi) / (nh * tr_s + 1e-24f));
                inv_nn_sum += (double) (herm3_quad_form(pn, mask, hr, hi) / (nh * tr_n + 1e-24f));
                ++n_inv;
            }
        }

        // Prefer high-SNR formant bins where owner clearly exceeds accumulated noise power;
        // only bypass for clean single-source bins (bin_coh >= 0.84).
        if (m->wn_acc[f] > 4.0f && bin_coh < 0.84f) {
            const float avg_chk_p = trc / wtot;
            const float avg_nn_p  = (m->phi_nn_acc3[f].d0 + m->phi_nn_acc3[f].d1 + m->phi_nn_acc3[f].d2)
                                    / (m->wn_acc[f] + 1e-9f);
            if (avg_chk_p < 1.35f * avg_nn_p) continue;
        }

        if (f <= 256) {
            src_coh_sum += (double) bin_coh;
            ++n_src;
        }

        // Check whether this new owner direction collides with accumulated Phi_nn
        if (out_collides_nn && m->wn_acc[f] > 4.0f) {
            const herm3_t * pn = &m->phi_nn_acc3[f];
            float nr0[3] = { 0, 0, 0 }, ni0[3] = { 0, 0, 0 };
            if (ref == 0) {
                nr0[0] = pn->d0;   ni0[0] = 0.0f;
                nr0[1] = pn->a01r; ni0[1] = -pn->a01i;
                nr0[2] = pn->a02r; ni0[2] = -pn->a02i;
            } else if (ref == 1) {
                nr0[0] = pn->a01r; ni0[0] = pn->a01i;
                nr0[1] = pn->d1;   ni0[1] = 0.0f;
                nr0[2] = pn->a12r; ni0[2] = -pn->a12i;
            } else {
                nr0[0] = pn->a02r; ni0[0] = pn->a02i;
                nr0[1] = pn->a12r; ni0[1] = pn->a12i;
                nr0[2] = pn->d2;   ni0[2] = 0.0f;
            }
            for (int c = 0; c < 3; ++c) {
                if (!(mask & (1 << c))) { nr0[c] = 0.0f; ni0[c] = 0.0f; }
            }
            const float nn_norm = nr0[0]*nr0[0]+ni0[0]*ni0[0]+nr0[1]*nr0[1]+ni0[1]*ni0[1]+nr0[2]*nr0[2]+ni0[2]*ni0[2];
            if (nn_norm > 1e-18f && nh > 1e-18f) {
                float cr = 0.0f, ci = 0.0f;
                for (int c = 0; c < 3; ++c) {
                    cr += hr[c] * nr0[c] + hi[c] * ni0[c];
                    ci += hi[c] * nr0[c] - hr[c] * ni0[c];
                }
                nn_coh_sum += (double) ((cr * cr + ci * ci) / (nh * nn_norm + 1e-24f));
                ++n_nn;
            }
        }

        float ar0[3] = { 0, 0, 0 }, ai0[3] = { 0, 0, 0 };
        if (have_acc) {
            const herm3_t * ps = &m->phi_ss_acc3[f];
            if (ref == 0) {
                ar0[0] = ps->d0;   ai0[0] = 0.0f;
                ar0[1] = ps->a01r; ai0[1] = -ps->a01i;
                ar0[2] = ps->a02r; ai0[2] = -ps->a02i;
            } else if (ref == 1) {
                ar0[0] = ps->a01r; ai0[0] = ps->a01i;
                ar0[1] = ps->d1;   ai0[1] = 0.0f;
                ar0[2] = ps->a12r; ai0[2] = -ps->a12i;
            } else {
                ar0[0] = ps->a02r; ai0[0] = ps->a02i;
                ar0[1] = ps->a12r; ai0[1] = ps->a12i;
                ar0[2] = ps->d2;   ai0[2] = 0.0f;
            }
            for (int c = 0; c < 3; ++c) {
                if (!(mask & (1 << c))) { ar0[c] = 0.0f; ai0[c] = 0.0f; }
            }
        } else {
            const float hz = (float) f * (16000.0f / (float) MICS_FFT_N);
            float       dr[ORE_MICS_MAX_CHANNELS], di[ORE_MICS_MAX_CHANNELS];
            eval_prior_rtf(&m->prior, 3, hz, dr, di);
            for (int c = 0; c < 3; ++c) {
                ar0[c] = (mask & (1 << c)) ? dr[c] : 0.0f;
                ai0[c] = (mask & (1 << c)) ? di[c] : 0.0f;
            }
        }

        const float na = ar0[0] * ar0[0] + ai0[0] * ai0[0] + ar0[1] * ar0[1] + ai0[1] * ai0[1]
                         + ar0[2] * ar0[2] + ai0[2] * ai0[2];
        if (!(na > 1e-18f) || !(nh > 1e-18f)) continue;
        float dr = 0.0f, di = 0.0f;
        for (int c = 0; c < 3; ++c) {
            dr += hr[c] * ar0[c] + hi[c] * ai0[c];
            di += hi[c] * ar0[c] - hr[c] * ai0[c];
        }
        const double coh = (double) ((dr * dr + di * di) / (nh * na + 1e-24f));
        if (f <= 256) {
            coh_lo_sum += coh;
            ++n_lo;
        }
        if (f >= 192) {
            coh_hi_sum += coh;
            ++n_hi;
        }
    }

    if (n_lo < 5 || n_src < 5) return 0;
    const double src_coh = src_coh_sum / (double) n_src;
    const double coh_lo  = coh_lo_sum / (double) n_lo;
    const double coh_hi  = (n_hi >= 4) ? (coh_hi_sum / (double) n_hi) : coh_lo;

    const double min_src = strict ? 0.72 : 0.45;
    const double max_lo  = strict ? 0.52 : 0.72;
    const double max_hi  = strict ? 0.32 : 0.60;
    const int shifted    = (src_coh > min_src && (coh_lo < max_lo || (!strict && coh_hi < max_hi))) ? 1 : 0;
    if (shifted && out_collides_nn && m->room_eff_frames >= 6.0f && n_nn >= 4) {
        const int col_nn = ((nn_coh_sum / (double) n_nn) > 0.58) ? 1 : 0;
        const int ray_nn = (n_inv >= 6 && (inv_nn_sum / (double) n_inv) > (inv_ss_sum / (double) n_inv) + 0.08) ? 1 : 0;
        *out_collides_nn = (col_nn || ray_nn) ? 1 : 0;
    }
    return shifted;
}

static void live_bin_unit_vecs3(
    const ore_mics_live * m, int f, int Tc, int T_pad, float gm0, float gm1, float gm2,
    float ur0[132], float ur1[132], float ur2[132],
    float ui0[132], float ui1[132], float ui2[132]) {
    const size_t  fbase = (size_t) f * 3u * (size_t) T_pad;
    const float * zr0   = m->z_soa_re + fbase + 0u * (size_t) T_pad;
    const float * zr1   = m->z_soa_re + fbase + 1u * (size_t) T_pad;
    const float * zr2   = m->z_soa_re + fbase + 2u * (size_t) T_pad;
    const float * zi0   = m->z_soa_im + fbase + 0u * (size_t) T_pad;
    const float * zi1   = m->z_soa_im + fbase + 1u * (size_t) T_pad;
    const float * zi2   = m->z_soa_im + fbase + 2u * (size_t) T_pad;
#if ORE_ARM64
    const float32x4_t vgm0 = vdupq_n_f32(gm0), vgm1 = vdupq_n_f32(gm1), vgm2 = vdupq_n_f32(gm2);
    const float32x4_t veps = vdupq_n_f32(1e-24f);
    for (int t = 0; t < T_pad; t += 4) {
        const float32x4_t r0  = vmulq_f32(vld1q_f32(zr0 + t), vgm0);
        const float32x4_t i0  = vmulq_f32(vld1q_f32(zi0 + t), vgm0);
        const float32x4_t r1  = vmulq_f32(vld1q_f32(zr1 + t), vgm1);
        const float32x4_t i1  = vmulq_f32(vld1q_f32(zi1 + t), vgm1);
        const float32x4_t r2  = vmulq_f32(vld1q_f32(zr2 + t), vgm2);
        const float32x4_t i2  = vmulq_f32(vld1q_f32(zi2 + t), vgm2);
        float32x4_t       vp  = vfmaq_f32(vmulq_f32(r0, r0), i0, i0);
        vp                    = vfmaq_f32(vfmaq_f32(vp, r1, r1), i1, i1);
        vp                    = vfmaq_f32(vfmaq_f32(vp, r2, r2), i2, i2);
        const float32x4_t inv = neon_rcp4(vsqrtq_f32(vaddq_f32(vp, veps)));
        vst1q_f32(ur0 + t, vmulq_f32(r0, inv)); vst1q_f32(ui0 + t, vmulq_f32(i0, inv));
        vst1q_f32(ur1 + t, vmulq_f32(r1, inv)); vst1q_f32(ui1 + t, vmulq_f32(i1, inv));
        vst1q_f32(ur2 + t, vmulq_f32(r2, inv)); vst1q_f32(ui2 + t, vmulq_f32(i2, inv));
    }
#else
    for (int t = 0; t < Tc; ++t) {
        const float r0  = zr0[t] * gm0, i0 = zi0[t] * gm0;
        const float r1  = zr1[t] * gm1, i1 = zi1[t] * gm1;
        const float r2  = zr2[t] * gm2, i2 = zi2[t] * gm2;
        const float p   = r0 * r0 + i0 * i0 + r1 * r1 + i1 * i1 + r2 * r2 + i2 * i2;
        const float inv = 1.0f / (sqrtf(p) + 1e-12f);
        ur0[t] = r0 * inv; ui0[t] = i0 * inv;
        ur1[t] = r1 * inv; ui1[t] = i1 * inv;
        ur2[t] = r2 * inv; ui2[t] = i2 * inv;
    }
#endif
    for (int t = Tc; t < T_pad; ++t) {
        ur0[t] = ui0[t] = ur1[t] = ui1[t] = ur2[t] = ui2[t] = 0.0f;
    }
}

// Incremental exact 3-channel cACGMM over one new chunk of `Tc` frames (`T_pad` padded),
// combining accumulated past sufficient statistics (`s_b0_acc3`, `s_b1_acc3`, `d_b0_acc`,
// `d_b1_acc`, `e_sum_acc`) with the new chunk in O(Tc) cost per second!
// Maintains exact canonical trace normalization `tr(S_Bk_acc) == D_Bk_acc` and `tr(Bk) == Kf`.
static void live_cacgmm3_chunk(
    ore_mics_live * m, int Tc, int T_pad, int mask, int chunk_has_owner, int chunk_has_room) {
    const int   F     = MICS_BINS;
    const int   f_lo  = 12;
    const int   f_hi  = ORE_MIN(F - 1, 960);
    const float gm0   = (mask & 1) ? 1.0f : 0.0f;
    const float gm1   = (mask & 2) ? 1.0f : 0.0f;
    const float gm2   = (mask & 4) ? 1.0f : 0.0f;
    const int   n_act = (mask & 1) + ((mask >> 1) & 1) + ((mask >> 2) & 1);
    const float Kf    = (float) ORE_MAX(n_act, 1);

    int chunk_valid_cnt = 0;
    for (int t = 0; t < Tc; ++t) {
        if (m->chunk_valid[t] > 0.5f) ++chunk_valid_cnt;
    }
    if (chunk_valid_cnt == 0) return;

    m->power_cnt_acc += chunk_valid_cnt;
    const float inv_pcnt = 0.01f / (float) m->power_cnt_acc;

    // 1. Precompute cumulative soft energy gate e_wt, init G0 & iq
    float init_g0_tot = 0.0f, init_g1_tot = 0.0f;
    for (int f = 0; f < F; ++f) {
        float * gf = m->G0 + (size_t) f * (size_t) T_pad;
        if (f < f_lo || f > f_hi) {
            for (int t = 0; t < Tc; ++t) gf[t] = mics_clampf(m->chunk_marks[t], 1e-3f, 0.999f);
            for (int t = Tc; t < T_pad; ++t) gf[t] = 0.0f;
            m->e_sum_chunk[f] = 0.0f;
            continue;
        }
        const size_t  fbase = (size_t) f * 3u * (size_t) T_pad;
        const float * zr0   = m->z_soa_re + fbase + 0u * (size_t) T_pad;
        const float * zr1   = m->z_soa_re + fbase + 1u * (size_t) T_pad;
        const float * zr2   = m->z_soa_re + fbase + 2u * (size_t) T_pad;
        const float * zi0   = m->z_soa_im + fbase + 0u * (size_t) T_pad;
        const float * zi1   = m->z_soa_im + fbase + 1u * (size_t) T_pad;
        const float * zi2   = m->z_soa_im + fbase + 2u * (size_t) T_pad;
        float *       ewf   = m->e_wt + (size_t) f * (size_t) T_pad;
        float *       iq0f  = m->inv_q0 + (size_t) f * (size_t) T_pad;
        float *       iq1f  = m->inv_q1 + (size_t) f * (size_t) T_pad;

        float chk_p = 0.0f;
#if ORE_ARM64
        const float32x4_t vgm0 = vdupq_n_f32(gm0), vgm1 = vdupq_n_f32(gm1), vgm2 = vdupq_n_f32(gm2);
        const float32x4_t vone = vdupq_n_f32(1.0f);
        float32x4_t       vmp  = vdupq_n_f32(0.0f);
        for (int t = 0; t < T_pad; t += 4) {
            const float32x4_t r0 = vmulq_f32(vld1q_f32(zr0 + t), vgm0);
            const float32x4_t i0 = vmulq_f32(vld1q_f32(zi0 + t), vgm0);
            const float32x4_t r1 = vmulq_f32(vld1q_f32(zr1 + t), vgm1);
            const float32x4_t i1 = vmulq_f32(vld1q_f32(zi1 + t), vgm1);
            const float32x4_t r2 = vmulq_f32(vld1q_f32(zr2 + t), vgm2);
            const float32x4_t i2 = vmulq_f32(vld1q_f32(zi2 + t), vgm2);
            float32x4_t       vp = vfmaq_f32(vmulq_f32(r0, r0), i0, i0);
            vp                   = vfmaq_f32(vfmaq_f32(vp, r1, r1), i1, i1);
            vp                   = vfmaq_f32(vfmaq_f32(vp, r2, r2), i2, i2);
            vst1q_f32(ewf + t, vp);
            vmp = vfmaq_f32(vmp, vp, vld1q_f32(m->chunk_valid + t));
            vst1q_f32(gf + t, vld1q_f32(m->chunk_marks + t));
            vst1q_f32(iq0f + t, vone);
            vst1q_f32(iq1f + t, vone);
        }
        chk_p = vaddvq_f32(vmp);
        m->power_sum_acc[f] += chk_p;
        const float32x4_t vthr = vdupq_n_f32(m->power_sum_acc[f] * inv_pcnt + 1e-18f);
        float32x4_t       ves  = vdupq_n_f32(0.0f);
        for (int t = 0; t < T_pad; t += 4) {
            const float32x4_t vp = vld1q_f32(ewf + t);
            const float32x4_t vw = vmulq_f32(vld1q_f32(m->chunk_valid + t),
                                             vmulq_f32(vp, neon_rcp4(vaddq_f32(vp, vthr))));
            vst1q_f32(ewf + t, vw);
            ves = vaddq_f32(ves, vw);
        }
        m->e_sum_chunk[f] = vaddvq_f32(ves);
#else
        for (int t = 0; t < Tc; ++t) {
            const float r0 = zr0[t] * gm0, i0 = zi0[t] * gm0;
            const float r1 = zr1[t] * gm1, i1 = zi1[t] * gm1;
            const float r2 = zr2[t] * gm2, i2 = zi2[t] * gm2;
            const float p  = r0 * r0 + i0 * i0 + r1 * r1 + i1 * i1 + r2 * r2 + i2 * i2;
            ewf[t]         = p;
            chk_p += p * m->chunk_valid[t];
            gf[t]   = mics_clampf(m->chunk_marks[t], 1e-3f, 0.999f);
            iq0f[t] = 1.0f;
            iq1f[t] = 1.0f;
        }
        m->power_sum_acc[f] += chk_p;
        const float thresh = m->power_sum_acc[f] * inv_pcnt + 1e-18f;
        float       esum   = 0.0f;
        for (int t = 0; t < Tc; ++t) {
            const float p = ewf[t];
            const float w = m->chunk_valid[t] * (p / (p + thresh));
            ewf[t]        = w;
            esum += w;
        }
        m->e_sum_chunk[f] = esum;
#endif
        for (int t = Tc; t < T_pad; ++t) {
            ewf[t] = 0.0f; gf[t] = 0.0f; iq0f[t] = 0.0f; iq1f[t] = 0.0f;
        }
        if (f == 128) {
            for (int t = 0; t < Tc; ++t) {
                init_g0_tot += gf[t] * ewf[t];
                init_g1_tot += (1.0f - gf[t]) * ewf[t];
            }
        }
    }

    // Only run 2-class cACGMM EM once both classes have non-degenerate support across
    // the take so far (prevents fitting B0/B1 to a tiny stub chunk!).
    const float tot_sup0 = m->d_b0_acc[128] + init_g0_tot;
    const float tot_sup1 = m->d_b1_acc[128] + init_g1_tot;
    const int   run_em   = (n_act >= 2 && tot_sup0 >= 5.0f && tot_sup1 >= 5.0f);
    const float inv_Fb   = 1.0f / (float) (f_hi - f_lo + 1);
    const float min_prev = mics_minf(m->d_b0_acc[128], m->d_b1_acc[128]);
    // Gentle early round ramp: avoid overfitting/swapping on the very first 1 s chunk
    // before accumulated support stabilizes, then run full exact EM rounds.
    const int   eff_rounds = (min_prev < 8.0f && Tc < 64) ? ORE_MIN(m->cacgmm_rounds, 2)
                             : m->cacgmm_rounds;
    // Exact cumulative sufficient statistics with very gentle long-horizon saturation
    // (tau = 60 s, applied only to active classes): preserves early clean room pauses
    // identically to exact batch offline while keeping float32 sums bounded over 100+ s
    // and applying zero decay during silence or absent-class chunks.
    const float chunk_sec = (float) chunk_valid_cnt * ((float) MICS_HOP / 16000.0f);
    const float lam_b0    = chunk_has_owner ? expf(-chunk_sec / 60.0f) : 1.0f;
    const float lam_b1    = chunk_has_room  ? expf(-chunk_sec / 60.0f) : 1.0f;
    const float lam_e     = (chunk_has_owner || chunk_has_room) ? mics_maxf(lam_b0, lam_b1) : 1.0f;

    if (run_em) {
        for (int round = 0; round < eff_rounds; ++round) {
            memset(m->g0_t, 0, (size_t) T_pad * sizeof(float));
            for (int f = f_lo; f <= f_hi; ++f) {
                const float * gf = m->G0 + (size_t) f * (size_t) T_pad;
#if ORE_ARM64
                for (int t = 0; t < T_pad; t += 4) {
                    vst1q_f32(m->g0_t + t, vaddq_f32(vld1q_f32(m->g0_t + t), vld1q_f32(gf + t)));
                }
#else
                for (int t = 0; t < Tc; ++t) m->g0_t[t] += gf[t];
#endif
            }
            for (int t = 0; t < Tc; ++t) {
                m->g0_t[t] *= inv_Fb;
                m->g1_t[t] = 1.0f - m->g0_t[t];
            }
            for (int t = Tc; t < T_pad; ++t) m->g0_t[t] = m->g1_t[t] = 0.0f;

            for (int f = f_lo; f <= f_hi; ++f) {
                float ur0[132], ur1[132], ur2[132], ui0[132], ui1[132], ui2[132];
                live_bin_unit_vecs3(m, f, Tc, T_pad, gm0, gm1, gm2, ur0, ur1, ur2, ui0, ui1, ui2);
                const float * ewf   = m->e_wt + (size_t) f * (size_t) T_pad;
                float *       gf    = m->G0 + (size_t) f * (size_t) T_pad;
                float *       iq0f  = m->inv_q0 + (size_t) f * (size_t) T_pad;
                float *       iq1f  = m->inv_q1 + (size_t) f * (size_t) T_pad;

                float gsum0 = 0.0f, gsum1 = 0.0f;
                float a00 = 0.0f, a11 = 0.0f, a22 = 0.0f, a01r = 0.0f, a01i = 0.0f, a02r = 0.0f, a02i = 0.0f, a12r = 0.0f, a12i = 0.0f;
                float b00 = 0.0f, b11 = 0.0f, b22 = 0.0f, b01r = 0.0f, b01i = 0.0f, b02r = 0.0f, b02i = 0.0f, b12r = 0.0f, b12i = 0.0f;

#if ORE_ARM64
                float32x4_t vg0  = vdupq_n_f32(0.0f), vg1  = vdupq_n_f32(0.0f);
                float32x4_t va00 = vdupq_n_f32(0.0f), va11 = vdupq_n_f32(0.0f), va22 = vdupq_n_f32(0.0f);
                float32x4_t va01r = vdupq_n_f32(0.0f), va01i = vdupq_n_f32(0.0f);
                float32x4_t va02r = vdupq_n_f32(0.0f), va02i = vdupq_n_f32(0.0f);
                float32x4_t va12r = vdupq_n_f32(0.0f), va12i = vdupq_n_f32(0.0f);
                float32x4_t vb00 = vdupq_n_f32(0.0f), vb11 = vdupq_n_f32(0.0f), vb22 = vdupq_n_f32(0.0f);
                float32x4_t vb01r = vdupq_n_f32(0.0f), vb01i = vdupq_n_f32(0.0f);
                float32x4_t vb02r = vdupq_n_f32(0.0f), vb02i = vdupq_n_f32(0.0f);
                float32x4_t vb12r = vdupq_n_f32(0.0f), vb12i = vdupq_n_f32(0.0f);
                const float32x4_t vone = vdupq_n_f32(1.0f);
                for (int t = 0; t < T_pad; t += 4) {
                    const float32x4_t ev   = vld1q_f32(ewf + t);
                    const float32x4_t gv   = vld1q_f32(gf + t);
                    const float32x4_t gk0  = vmulq_f32(gv, ev);
                    const float32x4_t gk1  = vmulq_f32(vsubq_f32(vone, gv), ev);
                    vg0                    = vaddq_f32(vg0, gk0);
                    vg1                    = vaddq_f32(vg1, gk1);
                    const float32x4_t w0   = vmulq_f32(gk0, vld1q_f32(iq0f + t));
                    const float32x4_t w1   = vmulq_f32(gk1, vld1q_f32(iq1f + t));
                    const float32x4_t r0   = vld1q_f32(ur0 + t), i0 = vld1q_f32(ui0 + t);
                    const float32x4_t r1   = vld1q_f32(ur1 + t), i1 = vld1q_f32(ui1 + t);
                    const float32x4_t r2   = vld1q_f32(ur2 + t), i2 = vld1q_f32(ui2 + t);
                    const float32x4_t p0   = vfmaq_f32(vmulq_f32(r0, r0), i0, i0);
                    const float32x4_t p1   = vfmaq_f32(vmulq_f32(r1, r1), i1, i1);
                    const float32x4_t p2   = vfmaq_f32(vmulq_f32(r2, r2), i2, i2);
                    const float32x4_t c01r = vfmaq_f32(vmulq_f32(r0, r1), i0, i1);
                    const float32x4_t c01i = vfmsq_f32(vmulq_f32(i0, r1), r0, i1);
                    const float32x4_t c02r = vfmaq_f32(vmulq_f32(r0, r2), i0, i2);
                    const float32x4_t c02i = vfmsq_f32(vmulq_f32(i0, r2), r0, i2);
                    const float32x4_t c12r = vfmaq_f32(vmulq_f32(r1, r2), i1, i2);
                    const float32x4_t c12i = vfmsq_f32(vmulq_f32(i1, r2), r1, i2);
                    va00  = vfmaq_f32(va00, w0, p0);   va11  = vfmaq_f32(va11, w0, p1);   va22  = vfmaq_f32(va22, w0, p2);
                    va01r = vfmaq_f32(va01r, w0, c01r); va01i = vfmaq_f32(va01i, w0, c01i);
                    va02r = vfmaq_f32(va02r, w0, c02r); va02i = vfmaq_f32(va02i, w0, c02i);
                    va12r = vfmaq_f32(va12r, w0, c12r); va12i = vfmaq_f32(va12i, w0, c12i);
                    vb00  = vfmaq_f32(vb00, w1, p0);   vb11  = vfmaq_f32(vb11, w1, p1);   vb22  = vfmaq_f32(vb22, w1, p2);
                    vb01r = vfmaq_f32(vb01r, w1, c01r); vb01i = vfmaq_f32(vb01i, w1, c01i);
                    vb02r = vfmaq_f32(vb02r, w1, c02r); vb02i = vfmaq_f32(vb02i, w1, c02i);
                    vb12r = vfmaq_f32(vb12r, w1, c12r); vb12i = vfmaq_f32(vb12i, w1, c12i);
                }
                gsum0 = vaddvq_f32(vg0); gsum1 = vaddvq_f32(vg1);
                a00  = vaddvq_f32(va00);  a11  = vaddvq_f32(va11);  a22  = vaddvq_f32(va22);
                a01r = vaddvq_f32(va01r); a01i = vaddvq_f32(va01i);
                a02r = vaddvq_f32(va02r); a02i = vaddvq_f32(va02i);
                a12r = vaddvq_f32(va12r); a12i = vaddvq_f32(va12i);
                b00  = vaddvq_f32(vb00);  b11  = vaddvq_f32(vb11);  b22  = vaddvq_f32(vb22);
                b01r = vaddvq_f32(vb01r); b01i = vaddvq_f32(vb01i);
                b02r = vaddvq_f32(vb02r); b02i = vaddvq_f32(vb02i);
                b12r = vaddvq_f32(vb12r); b12i = vaddvq_f32(vb12i);
#else
                for (int t = 0; t < Tc; ++t) {
                    const float ev   = ewf[t];
                    const float gk0  = gf[t] * ev;
                    const float gk1  = (1.0f - gf[t]) * ev;
                    gsum0 += gk0;
                    gsum1 += gk1;
                    const float w0   = gk0 * iq0f[t];
                    const float w1   = gk1 * iq1f[t];
                    const float r0   = ur0[t], i0 = ui0[t];
                    const float r1   = ur1[t], i1 = ui1[t];
                    const float r2   = ur2[t], i2 = ui2[t];
                    const float p0   = r0 * r0 + i0 * i0;
                    const float p1   = r1 * r1 + i1 * i1;
                    const float p2   = r2 * r2 + i2 * i2;
                    const float c01r = r0 * r1 + i0 * i1, c01i = i0 * r1 - r0 * i1;
                    const float c02r = r0 * r2 + i0 * i2, c02i = i0 * r2 - r0 * i2;
                    const float c12r = r1 * r2 + i1 * i2, c12i = i1 * r2 - r1 * i2;
                    a00 += w0 * p0; a11 += w0 * p1; a22 += w0 * p2;
                    a01r += w0 * c01r; a01i += w0 * c01i; a02r += w0 * c02r; a02i += w0 * c02i; a12r += w0 * c12r; a12i += w0 * c12i;
                    b00 += w1 * p0; b11 += w1 * p1; b22 += w1 * p2;
                    b01r += w1 * c01r; b01i += w1 * c01i; b02r += w1 * c02r; b02i += w1 * c02i; b12r += w1 * c12r; b12i += w1 * c12i;
                }
#endif
                // Canonical trace normalization so chunk & accumulated sufficient stats share exact scale
                const float tra   = a00 + a11 + a22;
                const float trb   = b00 + b11 + b22;
                const float nrm_a = (tra > 1e-12f && chunk_has_owner) ? (gsum0 / tra) : 0.0f;
                const float nrm_b = (trb > 1e-12f && chunk_has_room)  ? (gsum1 / trb) : 0.0f;
                const float tg0   = m->d_b0_acc[f] * lam_b0 + (chunk_has_owner ? gsum0 : 0.0f);
                const float tg1   = m->d_b1_acc[f] * lam_b1 + (chunk_has_room  ? gsum1 : 0.0f);
                // Per-bin non-degeneracy guard: never run 2-class E-step at a bin with < 3
                // effective frames in either class (prevents singular rank-1 logdet explosion!).
                if (tg0 < 3.0f || tg1 < 3.0f) continue;

                const float tes   = m->e_sum_acc[f] * lam_e + m->e_sum_chunk[f] + 1e-9f;
                const float mg0   = mics_clampf(tg0 / tes, 0.01f, 0.99f);
                const float mg1   = mics_clampf(tg1 / tes, 0.01f, 0.99f);

                const herm3_t * sa = &m->s_b0_acc3[f];
                const herm3_t * sb = &m->s_b1_acc3[f];
                const float sc0    = Kf / (tg0 + 1e-9f);
                const float sc1    = Kf / (tg1 + 1e-9f);

                herm3_t B0, B1;
                B0.d0   = (mask & 1) ? ((sa->d0 * lam_b0 + a00 * nrm_a) * sc0 + 1e-4f) : 1.0f;
                B0.d1   = (mask & 2) ? ((sa->d1 * lam_b0 + a11 * nrm_a) * sc0 + 1e-4f) : 1.0f;
                B0.d2   = (mask & 4) ? ((sa->d2 * lam_b0 + a22 * nrm_a) * sc0 + 1e-4f) : 1.0f;
                B0.a01r = (sa->a01r * lam_b0 + a01r * nrm_a) * sc0 * gm0 * gm1;
                B0.a01i = (sa->a01i * lam_b0 + a01i * nrm_a) * sc0 * gm0 * gm1;
                B0.a02r = (sa->a02r * lam_b0 + a02r * nrm_a) * sc0 * gm0 * gm2;
                B0.a02i = (sa->a02i * lam_b0 + a02i * nrm_a) * sc0 * gm0 * gm2;
                B0.a12r = (sa->a12r * lam_b0 + a12r * nrm_a) * sc0 * gm1 * gm2;
                B0.a12i = (sa->a12i * lam_b0 + a12i * nrm_a) * sc0 * gm1 * gm2;

                B1.d0   = (mask & 1) ? ((sb->d0 * lam_b1 + b00 * nrm_b) * sc1 + 1e-4f) : 1.0f;
                B1.d1   = (mask & 2) ? ((sb->d1 * lam_b1 + b11 * nrm_b) * sc1 + 1e-4f) : 1.0f;
                B1.d2   = (mask & 4) ? ((sb->d2 * lam_b1 + b22 * nrm_b) * sc1 + 1e-4f) : 1.0f;
                B1.a01r = (sb->a01r * lam_b1 + b01r * nrm_b) * sc1 * gm0 * gm1;
                B1.a01i = (sb->a01i * lam_b1 + b01i * nrm_b) * sc1 * gm0 * gm1;
                B1.a02r = (sb->a02r * lam_b1 + b02r * nrm_b) * sc1 * gm0 * gm2;
                B1.a02i = (sb->a02i * lam_b1 + b02i * nrm_b) * sc1 * gm0 * gm2;
                B1.a12r = (sb->a12r * lam_b1 + b12r * nrm_b) * sc1 * gm1 * gm2;
                B1.a12i = (sb->a12i * lam_b1 + b12i * nrm_b) * sc1 * gm1 * gm2;

                chol3_t L[2];
                if (!chol3_factor(&B0, &L[0]) || !chol3_factor(&B1, &L[1])) continue;

                const float   w_mg0    = 0.25f * mg0 + 1e-9f;
                const float   w_mg1    = 0.25f * mg1 + 1e-9f;
                const float   d_logdet = L[1].logdet - L[0].logdet;
                const float * mf       = m->chunk_marks;

#if ORE_ARM64
                const float32x4_t v_r0_0   = vdupq_n_f32(L[0].r0),   v_r1_0   = vdupq_n_f32(L[0].r1),   v_r2_0   = vdupq_n_f32(L[0].r2);
                const float32x4_t v_l10r_0 = vdupq_n_f32(L[0].l10r), v_l10i_0 = vdupq_n_f32(L[0].l10i);
                const float32x4_t v_l20r_0 = vdupq_n_f32(L[0].l20r), v_l20i_0 = vdupq_n_f32(L[0].l20i);
                const float32x4_t v_l21r_0 = vdupq_n_f32(L[0].l21r), v_l21i_0 = vdupq_n_f32(L[0].l21i);

                const float32x4_t v_r0_1   = vdupq_n_f32(L[1].r0),   v_r1_1   = vdupq_n_f32(L[1].r1),   v_r2_1   = vdupq_n_f32(L[1].r2);
                const float32x4_t v_l10r_1 = vdupq_n_f32(L[1].l10r), v_l10i_1 = vdupq_n_f32(L[1].l10i);
                const float32x4_t v_l20r_1 = vdupq_n_f32(L[1].l20r), v_l20i_1 = vdupq_n_f32(L[1].l20i);
                const float32x4_t v_l21r_1 = vdupq_n_f32(L[1].l21r), v_l21i_1 = vdupq_n_f32(L[1].l21i);

                const float32x4_t v_qmin = vdupq_n_f32(1e-9f);
                const float32x4_t v_Kf   = vdupq_n_f32(Kf);
                const float32x4_t v_dld  = vdupq_n_f32(d_logdet);
                const float32x4_t v_wmg0 = vdupq_n_f32(w_mg0);
                const float32x4_t v_wmg1 = vdupq_n_f32(w_mg1);
                const float32x4_t v_gtw  = vdupq_n_f32(0.30f);
                const float32x4_t v_mw   = vdupq_n_f32(0.45f);
                const float32x4_t v_one  = vdupq_n_f32(1.0f);

                for (int t = 0; t < T_pad; t += 4) {
                    const float32x4_t r0 = vld1q_f32(ur0 + t), i0 = vld1q_f32(ui0 + t);
                    const float32x4_t r1 = vld1q_f32(ur1 + t), i1 = vld1q_f32(ui1 + t);
                    const float32x4_t r2 = vld1q_f32(ur2 + t), i2 = vld1q_f32(ui2 + t);

                    const float32x4_t y0r0 = vmulq_f32(r0, v_r0_0);
                    const float32x4_t y0i0 = vmulq_f32(i0, v_r0_0);
                    const float32x4_t y1r0 = vmulq_f32(vsubq_f32(r1, vfmsq_f32(vmulq_f32(v_l10r_0, y0r0), v_l10i_0, y0i0)), v_r1_0);
                    const float32x4_t y1i0 = vmulq_f32(vsubq_f32(i1, vfmaq_f32(vmulq_f32(v_l10r_0, y0i0), v_l10i_0, y0r0)), v_r1_0);
                    const float32x4_t t2r0 = vsubq_f32(vsubq_f32(r2, vfmsq_f32(vmulq_f32(v_l20r_0, y0r0), v_l20i_0, y0i0)),
                                                       vfmsq_f32(vmulq_f32(v_l21r_0, y1r0), v_l21i_0, y1i0));
                    const float32x4_t t2i0 = vsubq_f32(vsubq_f32(i2, vfmaq_f32(vmulq_f32(v_l20r_0, y0i0), v_l20i_0, y0r0)),
                                                       vfmaq_f32(vmulq_f32(v_l21r_0, y1i0), v_l21i_0, y1r0));
                    const float32x4_t y2r0 = vmulq_f32(t2r0, v_r2_0);
                    const float32x4_t y2i0 = vmulq_f32(t2i0, v_r2_0);
                    float32x4_t       vq0  = vfmaq_f32(vmulq_f32(y0r0, y0r0), y0i0, y0i0);
                    vq0                    = vfmaq_f32(vfmaq_f32(vq0, y1r0, y1r0), y1i0, y1i0);
                    vq0                    = vmaxq_f32(vfmaq_f32(vfmaq_f32(vq0, y2r0, y2r0), y2i0, y2i0), v_qmin);
                    const float32x4_t viq0 = neon_rcp4(vq0);
                    vst1q_f32(iq0f + t, viq0);

                    const float32x4_t y0r1 = vmulq_f32(r0, v_r0_1);
                    const float32x4_t y0i1 = vmulq_f32(i0, v_r0_1);
                    const float32x4_t y1r1 = vmulq_f32(vsubq_f32(r1, vfmsq_f32(vmulq_f32(v_l10r_1, y0r1), v_l10i_1, y0i1)), v_r1_1);
                    const float32x4_t y1i1 = vmulq_f32(vsubq_f32(i1, vfmaq_f32(vmulq_f32(v_l10r_1, y0i1), v_l10i_1, y0r1)), v_r1_1);
                    const float32x4_t t2r1 = vsubq_f32(vsubq_f32(r2, vfmsq_f32(vmulq_f32(v_l20r_1, y0r1), v_l20i_1, y0i1)),
                                                       vfmsq_f32(vmulq_f32(v_l21r_1, y1r1), v_l21i_1, y1i1));
                    const float32x4_t t2i1 = vsubq_f32(vsubq_f32(i2, vfmaq_f32(vmulq_f32(v_l20r_1, y0i1), v_l20i_1, y0r1)),
                                                       vfmaq_f32(vmulq_f32(v_l21r_1, y1i1), v_l21i_1, y1r1));
                    const float32x4_t y2r1 = vmulq_f32(t2r1, v_r2_1);
                    const float32x4_t y2i1 = vmulq_f32(t2i1, v_r2_1);
                    float32x4_t       vq1  = vfmaq_f32(vmulq_f32(y0r1, y0r1), y0i1, y0i1);
                    vq1                    = vfmaq_f32(vfmaq_f32(vq1, y1r1, y1r1), y1i1, y1i1);
                    vq1                    = vmaxq_f32(vfmaq_f32(vfmaq_f32(vq1, y2r1, y2r1), y2i1, y2i1), v_qmin);
                    const float32x4_t viq1 = neon_rcp4(vq1);
                    vst1q_f32(iq1f + t, viq1);

                    const float32x4_t vm0   = vld1q_f32(mf + t);
                    const float32x4_t vm1   = vsubq_f32(v_one, vm0);
                    const float32x4_t sh0   = vfmaq_f32(vfmaq_f32(v_wmg0, v_gtw, vld1q_f32(m->g0_t + t)), v_mw, vm0);
                    const float32x4_t sh1   = vfmaq_f32(vfmaq_f32(v_wmg1, v_gtw, vld1q_f32(m->g1_t + t)), v_mw, vm1);
                    const float32x4_t ratio = vmulq_f32(sh0, neon_rcp4(sh1));
                    const float32x4_t qrat  = vmulq_f32(vq1, viq0);
                    float32x4_t       delta;
                    if (n_act == 3) {
                        const float32x4_t q2 = vmulq_f32(qrat, qrat);
                        delta                = vaddq_f32(v_dld, neon_logf4(vmulq_f32(ratio, vmulq_f32(q2, qrat))));
                    } else {
                        delta = vfmaq_f32(vaddq_f32(neon_logf4(ratio), v_dld), v_Kf, neon_logf4(qrat));
                    }
                    const float32x4_t post = neon_rcp4(vaddq_f32(v_one, neon_expf4(vnegq_f32(delta))));
                    vst1q_f32(gf + t, post);
                }
                for (int t = Tc; t < T_pad; ++t) gf[t] = 0.0f;
#else
                for (int t = 0; t < Tc; ++t) {
                    const float vq0 = chol3_quad(&L[0], ur0[t], ui0[t], ur1[t], ui1[t], ur2[t], ui2[t]);
                    const float vq1 = chol3_quad(&L[1], ur0[t], ui0[t], ur1[t], ui1[t], ur2[t], ui2[t]);
                    iq0f[t]         = 1.0f / vq0;
                    iq1f[t]         = 1.0f / vq1;
                    const float m0  = mf[t];
                    const float sh0 = w_mg0 + 0.30f * m->g0_t[t] + 0.45f * m0;
                    const float sh1 = w_mg1 + 0.30f * m->g1_t[t] + 0.45f * (1.0f - m0);
                    const float d   = mics_clampf(logf(sh0 / sh1) + d_logdet + Kf * logf(vq1 / vq0), -25.0f, 25.0f);
                    gf[t]           = 1.0f / (1.0f + expf(-d));
                }
#endif
                // Exact pure-spatial permutation alignment check on the final EM round:
                // Using the pure spatial posterior `p_sp = sigmoid(d_logdet + K*log(q1/q0))`
                // (without marks baked in), check correlation against broadband owner activity
                // `ref_t = 0.5*marks + 0.5*g0_t`. If strongly negative, B0 and B1 inverted
                // at this bin (e.g. from vowel-formant sparsity in an early 1 s chunk):
                // swap B0<->B1 in the accumulators, clear corrupted Phi_ss/Phi_nn at this bin,
                // and recompute G0 with the corrected class ordering!
                if (round == eff_rounds - 1) {
                    float sw = 0.0f, sp_s = 0.0f, sr_s = 0.0f, spr_s = 0.0f, spp_s = 0.0f, srr_s = 0.0f;
                    for (int t = 0; t < Tc; ++t) {
                        const float ev = ewf[t];
                        if (ev <= 1e-6f) continue;
                        const float vq0  = 1.0f / (iq0f[t] + 1e-12f);
                        const float vq1  = 1.0f / (iq1f[t] + 1e-12f);
                        const float dsp  = mics_clampf(d_logdet + Kf * logf((vq1 + 1e-12f) / (vq0 + 1e-12f)), -12.0f, 12.0f);
                        const float psp  = 1.0f / (1.0f + expf(-dsp));
                        const float reft = 0.5f * mf[t] + 0.5f * m->g0_t[t];
                        sw    += ev;
                        sp_s  += ev * psp;
                        sr_s  += ev * reft;
                        spr_s += ev * psp * reft;
                        spp_s += ev * psp * psp;
                        srr_s += ev * reft * reft;
                    }
                    if (sw > 2.0f) {
                        const float inv_sw = 1.0f / sw;
                        const float mp     = sp_s * inv_sw;
                        const float mr     = sr_s * inv_sw;
                        const float cov    = spr_s * inv_sw - mp * mr;
                        const float vp     = mics_maxf(0.0f, spp_s * inv_sw - mp * mp);
                        const float vr     = mics_maxf(0.0f, srr_s * inv_sw - mr * mr);
                        if (vr > 0.018f && vp > 0.012f && cov < -0.32f * sqrtf(vp * vr)) {
                            // Swap cACGMM accumulators at bin `f` (exact!)
                            const herm3_t tmpS = m->s_b0_acc3[f];
                            m->s_b0_acc3[f]    = m->s_b1_acc3[f];
                            m->s_b1_acc3[f]    = tmpS;
                            const float tmpD   = m->d_b0_acc[f];
                            m->d_b0_acc[f]     = m->d_b1_acc[f];
                            m->d_b1_acc[f]     = tmpD;
                            // Heavily discount corrupted past Souden covariances at this swapped bin
                            m->phi_ss_acc3[f].d0   *= 0.15f; m->phi_ss_acc3[f].d1   *= 0.15f; m->phi_ss_acc3[f].d2   *= 0.15f;
                            m->phi_ss_acc3[f].a01r *= 0.15f; m->phi_ss_acc3[f].a01i *= 0.15f;
                            m->phi_ss_acc3[f].a02r *= 0.15f; m->phi_ss_acc3[f].a02i *= 0.15f;
                            m->phi_ss_acc3[f].a12r *= 0.15f; m->phi_ss_acc3[f].a12i *= 0.15f;
                            m->phi_nn_acc3[f].d0   *= 0.15f; m->phi_nn_acc3[f].d1   *= 0.15f; m->phi_nn_acc3[f].d2   *= 0.15f;
                            m->phi_nn_acc3[f].a01r *= 0.15f; m->phi_nn_acc3[f].a01i *= 0.15f;
                            m->phi_nn_acc3[f].a02r *= 0.15f; m->phi_nn_acc3[f].a02i *= 0.15f;
                            m->phi_nn_acc3[f].a12r *= 0.15f; m->phi_nn_acc3[f].a12i *= 0.15f;
                            m->ws_acc[f]           *= 0.15f;
                            m->wn_acc[f]           *= 0.15f;
                            // Recompute exact E-step with swapped L[1] (owner) and L[0] (room)
                            const float sw_dld = -d_logdet;
                            for (int t = 0; t < Tc; ++t) {
                                const float old_iq0 = iq0f[t];
                                const float old_iq1 = iq1f[t];
                                iq0f[t]             = old_iq1;
                                iq1f[t]             = old_iq0;
                                const float nq0     = 1.0f / (iq0f[t] + 1e-12f);
                                const float nq1     = 1.0f / (iq1f[t] + 1e-12f);
                                const float m0      = mf[t];
                                const float sh0     = w_mg0 + 0.30f * m->g0_t[t] + 0.45f * m0;
                                const float sh1     = w_mg1 + 0.30f * m->g1_t[t] + 0.45f * (1.0f - m0);
                                const float dd      = mics_clampf(logf(sh0 / sh1) + sw_dld + Kf * logf(nq1 / nq0), -25.0f, 25.0f);
                                gf[t]               = 1.0f / (1.0f + expf(-dd));
                            }
                        }
                    }
                }
            }
        }
    }

    // 2. Commit converged chunk sufficient statistics!
    for (int f = f_lo; f <= f_hi; ++f) {
        float ur0[132], ur1[132], ur2[132], ui0[132], ui1[132], ui2[132];
        live_bin_unit_vecs3(m, f, Tc, T_pad, gm0, gm1, gm2, ur0, ur1, ur2, ui0, ui1, ui2);
        const float * ewf   = m->e_wt + (size_t) f * (size_t) T_pad;
        const float * gf    = m->G0 + (size_t) f * (size_t) T_pad;
        const float * iq0f  = m->inv_q0 + (size_t) f * (size_t) T_pad;
        const float * iq1f  = m->inv_q1 + (size_t) f * (size_t) T_pad;

        float gsum0 = 0.0f, gsum1 = 0.0f;
        float a00 = 0.0f, a11 = 0.0f, a22 = 0.0f, a01r = 0.0f, a01i = 0.0f, a02r = 0.0f, a02i = 0.0f, a12r = 0.0f, a12i = 0.0f;
        float b00 = 0.0f, b11 = 0.0f, b22 = 0.0f, b01r = 0.0f, b01i = 0.0f, b02r = 0.0f, b02i = 0.0f, b12r = 0.0f, b12i = 0.0f;
        for (int t = 0; t < Tc; ++t) {
            const float ev   = ewf[t];
            const float gk0  = gf[t] * ev;
            const float gk1  = (1.0f - gf[t]) * ev;
            gsum0 += gk0;
            gsum1 += gk1;
            const float w0   = gk0 * iq0f[t];
            const float w1   = gk1 * iq1f[t];
            const float r0   = ur0[t], i0 = ui0[t];
            const float r1   = ur1[t], i1 = ui1[t];
            const float r2   = ur2[t], i2 = ui2[t];
            const float p0   = r0 * r0 + i0 * i0;
            const float p1   = r1 * r1 + i1 * i1;
            const float p2   = r2 * r2 + i2 * i2;
            const float c01r = r0 * r1 + i0 * i1, c01i = i0 * r1 - r0 * i1;
            const float c02r = r0 * r2 + i0 * i2, c02i = i0 * r2 - r0 * i2;
            const float c12r = r1 * r2 + i1 * i2, c12i = i1 * r2 - r1 * i2;
            if (chunk_has_owner) {
                a00 += w0 * p0; a11 += w0 * p1; a22 += w0 * p2;
                a01r += w0 * c01r; a01i += w0 * c01i; a02r += w0 * c02r; a02i += w0 * c02i; a12r += w0 * c12r; a12i += w0 * c12i;
            }
            if (chunk_has_room) {
                b00 += w1 * p0; b11 += w1 * p1; b22 += w1 * p2;
                b01r += w1 * c01r; b01i += w1 * c01i; b02r += w1 * c02r; b02i += w1 * c02i; b12r += w1 * c12r; b12i += w1 * c12i;
            }
        }
        if (chunk_has_owner) {
            const float tra = a00 + a11 + a22;
            if (tra > 1e-12f) {
                const float s = gsum0 / tra;
                m->s_b0_acc3[f].d0   = m->s_b0_acc3[f].d0 * lam_b0 + a00 * s;
                m->s_b0_acc3[f].d1   = m->s_b0_acc3[f].d1 * lam_b0 + a11 * s;
                m->s_b0_acc3[f].d2   = m->s_b0_acc3[f].d2 * lam_b0 + a22 * s;
                m->s_b0_acc3[f].a01r = m->s_b0_acc3[f].a01r * lam_b0 + a01r * s;
                m->s_b0_acc3[f].a01i = m->s_b0_acc3[f].a01i * lam_b0 + a01i * s;
                m->s_b0_acc3[f].a02r = m->s_b0_acc3[f].a02r * lam_b0 + a02r * s;
                m->s_b0_acc3[f].a02i = m->s_b0_acc3[f].a02i * lam_b0 + a02i * s;
                m->s_b0_acc3[f].a12r = m->s_b0_acc3[f].a12r * lam_b0 + a12r * s;
                m->s_b0_acc3[f].a12i = m->s_b0_acc3[f].a12i * lam_b0 + a12i * s;
                m->d_b0_acc[f]       = m->d_b0_acc[f] * lam_b0 + gsum0;
            }
        }
        if (chunk_has_room) {
            const float trb = b00 + b11 + b22;
            if (trb > 1e-12f) {
                const float s = gsum1 / trb;
                m->s_b1_acc3[f].d0   = m->s_b1_acc3[f].d0 * lam_b1 + b00 * s;
                m->s_b1_acc3[f].d1   = m->s_b1_acc3[f].d1 * lam_b1 + b11 * s;
                m->s_b1_acc3[f].d2   = m->s_b1_acc3[f].d2 * lam_b1 + b22 * s;
                m->s_b1_acc3[f].a01r = m->s_b1_acc3[f].a01r * lam_b1 + b01r * s;
                m->s_b1_acc3[f].a01i = m->s_b1_acc3[f].a01i * lam_b1 + b01i * s;
                m->s_b1_acc3[f].a02r = m->s_b1_acc3[f].a02r * lam_b1 + b02r * s;
                m->s_b1_acc3[f].a02i = m->s_b1_acc3[f].a02i * lam_b1 + b02i * s;
                m->s_b1_acc3[f].a12r = m->s_b1_acc3[f].a12r * lam_b1 + b12r * s;
                m->s_b1_acc3[f].a12i = m->s_b1_acc3[f].a12i * lam_b1 + b12i * s;
                m->d_b1_acc[f]       = m->d_b1_acc[f] * lam_b1 + gsum1;
            }
        }
        m->e_sum_acc[f] = m->e_sum_acc[f] * lam_e + m->e_sum_chunk[f];
    }
}

// Processes one chunk of uncommitted STFT frames [t_start .. t_end) into the
// accumulated exact statistics, checks certainty, and updates the live aim if surer.
static void live_process_chunk(ore_mics_live * m, int t_start, int t_end) {
    const int Tc = t_end - t_start;
    if (Tc <= 0 || Tc > m->chunk_cap) return;
    const int K     = m->channels;
    const int T_pad = (Tc + 3) & ~3;

    // 1. Majority healthy channel mask & silence check for this chunk
    int   mask_counts[16] = { 0 };
    float max_sp_e        = 0.0f;
    for (int i = 0; i < Tc; ++i) {
        const int slot = (t_start + i) % m->ring_cap;
        if (m->ring_frame_idx[slot] != t_start + i) continue;
        mask_counts[m->ring_mask[slot] & 15] += 1;
        if (m->ring_sp_e[slot] > max_sp_e) max_sp_e = m->ring_sp_e[slot];
    }
    if (max_sp_e < 1e-10f) {
        // Pure silence chunk: keep accumulated statistics & active aim unchanged.
        m->aim_kept += 1;
        return;
    }

    int chunk_mask = 0, best_mc = -1;
    for (int msk = 1; msk < (1 << K); ++msk) {
        if (mask_counts[msk] > best_mc) {
            best_mc    = mask_counts[msk];
            chunk_mask = msk;
        }
    }
    int n_act_chk = 0;
    for (int c = 0; c < K; ++c) {
        if (chunk_mask & (1 << c)) ++n_act_chk;
    }
    if (n_act_chk < 2) {
        m->aim_kept += 1;
        return;
    }

    // Track channel-mask stability: once full-channel stats are established, keep them
    // frozen during transient channel faults (live_step_hop already serves the healthy
    // subset in real time!) so recovery restores full multi-mic stats immediately.
    if (m->stats_mask == 0) {
        m->stats_mask = chunk_mask;
    } else if (chunk_mask != m->stats_mask) {
        if ((chunk_mask & ~m->stats_mask) != 0) {
            live_clear_all_stats(m);
            m->stats_mask         = chunk_mask;
            m->subset_mask_chunks = 0;
            m->aim_certainty      = 0.0f;
            m->have_live_aim      = 0;
        } else {
            if (m->owner_eff_frames >= 10.0f) {
                // Keep established full-channel stats frozen while fault lasts.
                m->aim_kept += 1;
                return;
            }
            if (m->subset_mask_val == chunk_mask) {
                m->subset_mask_chunks += 1;
            } else {
                m->subset_mask_val    = chunk_mask;
                m->subset_mask_chunks = 1;
            }
            if (m->subset_mask_chunks < 2) {
                m->aim_kept += 1;
                return;
            }
            m->stats_mask         = chunk_mask;
            m->subset_mask_chunks = 0;
        }
    } else {
        m->subset_mask_chunks = 0;
    }

    int chunk_ref = 0;
    if (!(chunk_mask & 1)) {
        for (int c = 1; c < K; ++c) {
            if (chunk_mask & (1 << c)) { chunk_ref = c; break; }
        }
    }

    // 2. Build validity & per-frame initial owner marks `chunk_marks[0..Tc-1]`
    const float nf = live_hist_percentile(m, m->energy_hist_total < 48u ? 0.14f : 0.20f) + 1e-12f;
    int         n_valid = 0;
    for (int i = 0; i < Tc; ++i) {
        const int slot = (t_start + i) % m->ring_cap;
        const int ok   = (m->ring_frame_idx[slot] == t_start + i)
                         && ((m->ring_mask[slot] & chunk_mask) == chunk_mask)
                         && (m->ring_sp_e[slot] > 1e-11f);
        m->chunk_valid[i] = ok ? 1.0f : 0.0f;
        if (ok) ++n_valid;
    }
    for (int i = Tc; i < T_pad; ++i) {
        m->chunk_valid[i] = 0.0f;
        m->chunk_marks[i] = 0.0f;
    }
    if (n_valid < 2) {
        m->aim_kept += 1;
        return;
    }

    int blind_shift_approved = 0;
    if (m->used_voice_lock) {
        for (int i = 0; i < Tc; ++i) {
            const int   slot = (t_start + i) % m->ring_cap;
            const float raw  = (m->ring_vl_mark[slot] >= 0.0f) ? m->ring_vl_mark[slot] : 0.02f;
            const float snr  = m->ring_sp_e[slot] / nf;
            m->chunk_marks[i] = mics_clampf(raw * mark_loudness(snr), 1e-3f, 0.999f);
        }
    } else {
        // Blind mode: track max coherent |tau|, continuously refine anchor_tau across the take
        // (matching offline_build_blind_marks — never locking prematurely on 3 noisy frames!).
        for (int i = 0; i < Tc; ++i) {
            if (m->chunk_valid[i] < 0.5f) continue;
            const int   slot = (t_start + i) % m->ring_cap;
            const float gp   = m->ring_gcc_peak[slot];
            const float tau  = m->ring_gcc_tau[slot];
            const float snr  = m->ring_sp_e[slot] / nf;
            if (gp > 0.16f && fabsf(tau) > m->max_seen_tau) {
                m->max_seen_tau = mics_minf(fabsf(tau), 0.00064f);
            }
            if (gp > 0.22f && fabsf(tau) <= 0.00009f && snr > 1.5f) {
                const float w = gp * logf(snr + 1.0f);
                m->anchor_tau_num += w * tau;
                m->anchor_tau_den += w;
                if (m->anchor_tau_den > 0.0f) m->anchor_tau = m->anchor_tau_num / m->anchor_tau_den;
            }
        }

        // Check if an established blind owner moved head within the front cone
        // (while the old anchor direction went silent in this chunk).
        if (m->owner_eff_frames >= 12.0f) {
            const float front_lim = (m->max_seen_tau > 0.00009f)
                ? mics_clampf(0.55f * m->max_seen_tau, 0.000075f, 0.00028f)
                : 0.00014f;
            int   old_hits = 0, cand_cnt = 0;
            float cand_sum = 0.0f, cand_sq = 0.0f;
            const float min_gp = mics_maxf(0.18f, 0.62f * m->owner_gcc_ema);
            for (int i = 0; i < Tc; ++i) {
                if (m->chunk_valid[i] < 0.5f) continue;
                const int   slot = (t_start + i) % m->ring_cap;
                const float gp   = m->ring_gcc_peak[slot];
                const float tau  = m->ring_gcc_tau[slot];
                const float snr  = m->ring_sp_e[slot] / nf;
                if (gp > 0.18f && fabsf(tau - m->anchor_tau) <= 0.000055f && snr > 1.4f) {
                    ++old_hits;
                } else if (gp >= min_gp && snr > 1.4f && fabsf(tau) <= front_lim) {
                    cand_sum += tau;
                    cand_sq += tau * tau;
                    ++cand_cnt;
                }
            }
            if (cand_cnt >= 6 && cand_cnt >= 3 * old_hits) {
                const float mean_t = cand_sum / (float) cand_cnt;
                const float var_t  = mics_maxf(0.0f, cand_sq / (float) cand_cnt - mean_t * mean_t);
                if (fabsf(mean_t - m->anchor_tau) > 0.000040f && sqrtf(var_t) < 0.000055f) {
                    m->anchor_tau        = mean_t;
                    m->anchor_tau_num    = mean_t * 3.0f;
                    m->anchor_tau_den    = 3.0f;
                    blind_shift_approved = 1;
                }
            }
        }

        const int early_take = (m->energy_hist_total <= (uint32_t) (m->aim_frames * 2));
        for (int i = 0; i < Tc; ++i) {
            const int   slot = (t_start + i) % m->ring_cap;
            const float gp   = m->ring_gcc_peak[slot];
            const float tau  = m->ring_gcc_tau[slot];
            const float snr  = m->ring_sp_e[slot] / nf;
            const float dtau = fabsf(tau - m->anchor_tau);
            const float dir_s = expf(-(dtau * dtau) / (2.0f * 0.000055f * 0.000055f));
            float       lvl   = mics_clampf((snr - 1.25f) / 3.5f, 0.0f, 1.0f);
            const float near  = mics_clampf((gp - 0.10f) / 0.22f, 0.0f, 1.0f);
            // Continuous first-second speech guard: if strongly coherent & front-aligned,
            // don't drop mark to 0.35 just because owner hasn't paused yet.
            if (early_take && dir_s * near > 0.65f && m->ring_sp_e[slot] > 1e-8f && lvl < 0.50f) {
                lvl = 0.50f;
            }
            float p = 0.03f + 0.92f * dir_s * near * (0.35f + 0.65f * lvl);
            if (gp > 0.15f && dtau > 0.000085f) p *= 0.06f;

            // Spatial alignment boost from remembered prior (before live owner is learned)
            if (m->has_prior && m->prior_seeded && m->owner_eff_frames < 12.0f) {
                const size_t  stride = (size_t) MICS_BINS * (size_t) K;
                const float * zr     = m->ring_z_re + (size_t) slot * stride;
                const float * zi     = m->ring_z_im + (size_t) slot * stride;
                double        csum   = 0.0;
                int           ccnt   = 0;
                for (int f = 64; f <= 448; f += 8) {
                    const float hz = (float) f * (16000.0f / (float) MICS_FFT_N);
                    float       dr[ORE_MICS_MAX_CHANNELS], di[ORE_MICS_MAX_CHANNELS];
                    eval_prior_rtf(&m->prior, K, hz, dr, di);
                    float dot_r = 0.0f, dot_i = 0.0f, nd = 0.0f, nz = 0.0f;
                    for (int c = 0; c < K; ++c) {
                        if (!(chunk_mask & (1 << c))) continue;
                        const float vr = zr[f * K + c], vi = zi[f * K + c];
                        dot_r += dr[c] * vr + di[c] * vi;
                        dot_i += dr[c] * vi - di[c] * vr;
                        nd += dr[c] * dr[c] + di[c] * di[c];
                        nz += vr * vr + vi * vi;
                    }
                    if (nd > 1e-9f && nz > 1e-18f) {
                        csum += (double) ((dot_r * dot_r + dot_i * dot_i) / (nd * nz));
                        ++ccnt;
                    }
                }
                if (ccnt > 0) {
                    const float pa = mics_clampf(((float) (csum / (double) ccnt) - 0.42f) / 0.35f, 0.0f, 1.0f);
                    // Only refine blind marks gently with prior alignment; never crush a
                    // confident GCC-PHAT front voice under 0 dB double-talk noise.
                    const float p_pr = pa * (0.35f + 0.65f * lvl);
                    p                = 0.35f * p_pr + 0.65f * p;
                }
            }
            m->chunk_marks[i] = mics_clampf(p, 0.01f, 0.98f);
            if (m->chunk_valid[i] > 0.5f && p > 0.65f && gp > 0.18f) {
                m->owner_gcc_ema = (m->owner_gcc_ema <= 0.0f) ? gp : (0.90f * m->owner_gcc_ema + 0.10f * gp);
            }
        }
    }

    // 3. Transpose chunk STFT frames from ring into SoA [F][K][T_pad]
    const size_t ring_stride = (size_t) MICS_BINS * (size_t) K;
    for (int f = 0; f < MICS_BINS; ++f) {
        for (int c = 0; c < K; ++c) {
            const size_t dst_off = ((size_t) f * (size_t) K + (size_t) c) * (size_t) T_pad;
            float *      dr      = m->z_soa_re + dst_off;
            float *      di      = m->z_soa_im + dst_off;
            for (int i = 0; i < Tc; ++i) {
                const int    slot = (t_start + i) % m->ring_cap;
                const size_t src  = (size_t) slot * ring_stride + (size_t) (f * K + c);
                dr[i]             = m->ring_z_re[src];
                di[i]             = m->ring_z_im[src];
            }
            for (int i = Tc; i < T_pad; ++i) {
                dr[i] = 0.0f;
                di[i] = 0.0f;
            }
        }
    }

    // 4. Detect established owner head movement before accumulating into Phi_ss_acc
    //    (never wipe live warmup stats against a prior; prior blends out naturally by ws>=12).
    int head_moved_now = 0;
    if (K == 3 && m->owner_eff_frames >= 12.0f && (m->used_voice_lock || blind_shift_approved)) {
        int collides_nn = 0;
        if (live_detect_head_shift3(m, Tc, T_pad, chunk_mask, chunk_ref, 0, &collides_nn)) {
            // Under Voice Lock, also check whether the old aim (built from old Phi_nn) was
            // actively suppressing the newly owner-marked frames (> ~2.6 dB). If so, the new
            // owner collides with old Phi_nn (e.g., wrong initial marks put owner into Phi_nn)
            // and both Phi_ss and Phi_nn must be cleared so right marks heal within 1 s.
            if (!collides_nn && m->used_voice_lock && m->have_live_aim && m->aim_is_nonref) {
                double oy = 0.0, or_e = 0.0;
                int    ocnt = 0;
                for (int i = 0; i < Tc; ++i) {
                    if (m->chunk_valid[i] < 0.5f || m->chunk_marks[i] <= 0.42f) continue;
                    const int slot = (t_start + i) % m->ring_cap;
                    if (m->ring_frame_idx[slot] == t_start + i && m->ring_aim_active[slot] && m->ring_ref_e[slot] > 1e-6f) {
                        oy   += (double) m->ring_y_e[slot];
                        or_e += (double) m->ring_ref_e[slot];
                        ++ocnt;
                    }
                }
                if (ocnt >= 4 && or_e > 1e-6 && (oy / or_e) < 0.55) {
                    collides_nn = 1;
                }
            }
            if (collides_nn) {
                live_clear_all_stats(m);
                live_set_plain_ref_weights(K, chunk_ref, m->w_cand_re, m->w_cand_im);
                live_begin_crossfade(m, m->w_cand_re, m->w_cand_im);
                m->have_live_aim      = 0;
                m->using_prior        = 0;
                m->output_bypassed    = 0;
                m->fast_reaim_pending = 1;
            } else {
                live_clear_owner_stats(m);
            }
            m->head_shifts  += 1;
            m->aim_stand_frame = m->frames_processed;
            m->aim_certainty = 0.0f;
            head_moved_now   = 1;
        }
    }

    // 4b. Inverted-aim contrast check under Voice Lock: works even while owner_eff_frames
    //     is only 4..12 (e.g. short inverted start locked Phi_ss onto a stranger and Phi_nn
    //     onto the owner). Only triggers when owner-marked frames are significantly MORE
    //     attenuated than room/stranger-marked frames (bb_hi < 0.55 && bb_hi < 0.75 * bb_lo),
    //     which never holds on a correctly aimed room (where bb_hi > bb_lo).
    if (!head_moved_now && !live_aim_stands(m) && m->used_voice_lock && m->have_live_aim && m->aim_is_nonref
        && m->owner_eff_frames >= 4.0f) {
        int oldest = m->frames_processed - m->ring_cap;
        if (oldest < 0) oldest = 0;
        int scan_a = t_end - 48;
        if (scan_a < oldest) scan_a = oldest;
        double hi_y = 0.0, hi_r = 0.0, lo_y = 0.0, lo_r = 0.0;
        int    n_hi = 0, n_lo = 0;
        for (int f = scan_a; f < t_end; ++f) {
            const int slot = f % m->ring_cap;
            if (m->ring_frame_idx[slot] != f || !m->ring_aim_active[slot] || m->ring_ref_e[slot] <= 1e-6f) continue;
            const float raw = m->ring_vl_mark[slot];
            if (raw >= 0.45f) {
                hi_y += (double) m->ring_y_e[slot];
                hi_r += (double) m->ring_ref_e[slot];
                ++n_hi;
            } else if (raw >= 0.0f && raw <= 0.25f) {
                lo_y += (double) m->ring_y_e[slot];
                lo_r += (double) m->ring_ref_e[slot];
                ++n_lo;
            }
        }
        if (n_hi >= 6 && n_lo >= 4 && hi_r > 1e-6 && lo_r > 1e-6) {
            const double bb_hi = hi_y / hi_r;
            const double bb_lo = lo_y / lo_r;
            if (bb_hi < 0.55 && bb_hi < 0.75 * bb_lo) {
                live_clear_all_stats(m);
                live_set_plain_ref_weights(K, chunk_ref, m->w_cand_re, m->w_cand_im);
                live_begin_crossfade(m, m->w_cand_re, m->w_cand_im);
                m->have_live_aim      = 0;
                m->using_prior        = 0;
                m->output_bypassed    = 0;
                m->aim_certainty      = 0.0f;
                m->fast_reaim_pending = 1;
                m->head_shifts       += 1;
                m->aim_stand_frame    = m->frames_processed;
                head_moved_now        = 1;
            }
        }
    }

    // Determine whether this chunk genuinely contains owner and/or room evidence
    float chk_mark_sum = 0.0f, chk_non_sum = 0.0f;
    for (int i = 0; i < Tc; ++i) {
        if (m->chunk_valid[i] < 0.5f) continue;
        chk_mark_sum += m->chunk_marks[i];
        chk_non_sum  += (1.0f - m->chunk_marks[i]);
    }
    const int chunk_has_owner = (chk_mark_sum >= 1.5f);
    const int chunk_has_room  = (chk_non_sum >= 1.5f);

    // 5. Incremental exact cACGMM on this chunk (K == 3), or direct marks for K != 3
    if (K == 3) {
        live_cacgmm3_chunk(m, Tc, T_pad, chunk_mask, chunk_has_owner, chunk_has_room);
    } else {
        for (int f = 0; f < MICS_BINS; ++f) {
            float * gf = m->G0 + (size_t) f * (size_t) T_pad;
            for (int i = 0; i < Tc; ++i) gf[i] = m->chunk_marks[i];
            for (int i = Tc; i < T_pad; ++i) gf[i] = 0.0f;
        }
    }

    // 6. Accumulate Souden covariances Phi_ss_acc & Phi_nn_acc across all 1025 bins
    //    with the same 60 s long-horizon saturation (exact cumulative average over
    //    typical 10..30 s takes, zero decay during silence or absent-class chunks).
    const float chunk_sec = (float) n_valid * ((float) MICS_HOP / 16000.0f);
    const float lam_ss    = chunk_has_owner ? expf(-chunk_sec / 60.0f) : 1.0f;
    const float lam_nn    = chunk_has_room  ? expf(-chunk_sec / 60.0f) : 1.0f;
    if (K == 3) {
        double ws_sp_sum = 0.0, wn_sp_sum = 0.0;
        int    sp_cnt    = 0;
        for (int f = 0; f < MICS_BINS; ++f) {
            const size_t  fbase = (size_t) f * 3u * (size_t) T_pad;
            const float * r0    = m->z_soa_re + fbase + 0u * (size_t) T_pad;
            const float * r1    = m->z_soa_re + fbase + 1u * (size_t) T_pad;
            const float * r2    = m->z_soa_re + fbase + 2u * (size_t) T_pad;
            const float * i0    = m->z_soa_im + fbase + 0u * (size_t) T_pad;
            const float * i1    = m->z_soa_im + fbase + 1u * (size_t) T_pad;
            const float * i2    = m->z_soa_im + fbase + 2u * (size_t) T_pad;
            const float * gf    = m->G0 + (size_t) f * (size_t) T_pad;

            herm3_t ps = { 0 }, pn = { 0 };
            float   ws_sum = 0.0f, wn_sum = 0.0f;
#if ORE_ARM64
            float32x4_t vwss = vdupq_n_f32(0.0f), vwns = vdupq_n_f32(0.0f);
            float32x4_t s00 = vdupq_n_f32(0.0f), s11 = vdupq_n_f32(0.0f), s22 = vdupq_n_f32(0.0f);
            float32x4_t s01r = vdupq_n_f32(0.0f), s01i = vdupq_n_f32(0.0f);
            float32x4_t s02r = vdupq_n_f32(0.0f), s02i = vdupq_n_f32(0.0f);
            float32x4_t s12r = vdupq_n_f32(0.0f), s12i = vdupq_n_f32(0.0f);
            float32x4_t n00 = vdupq_n_f32(0.0f), n11 = vdupq_n_f32(0.0f), n22 = vdupq_n_f32(0.0f);
            float32x4_t n01r = vdupq_n_f32(0.0f), n01i = vdupq_n_f32(0.0f);
            float32x4_t n02r = vdupq_n_f32(0.0f), n02i = vdupq_n_f32(0.0f);
            float32x4_t n12r = vdupq_n_f32(0.0f), n12i = vdupq_n_f32(0.0f);
            const float32x4_t vone = vdupq_n_f32(1.0f);
            for (int t = 0; t < T_pad; t += 4) {
                const float32x4_t vv   = vld1q_f32(m->chunk_valid + t);
                const float32x4_t vg   = vld1q_f32(gf + t);
                const float32x4_t vm   = vld1q_f32(m->chunk_marks + t);
                const float32x4_t vws  = vmulq_f32(vv, vmulq_f32(vg, vm));
                const float32x4_t vwn  = vmulq_f32(vv, vmulq_f32(vsubq_f32(vone, vg), vsubq_f32(vone, vm)));
                vwss                   = vaddq_f32(vwss, vws);
                vwns                   = vaddq_f32(vwns, vwn);
                const float32x4_t a0r  = vld1q_f32(r0 + t), a0i = vld1q_f32(i0 + t);
                const float32x4_t a1r  = vld1q_f32(r1 + t), a1i = vld1q_f32(i1 + t);
                const float32x4_t a2r  = vld1q_f32(r2 + t), a2i = vld1q_f32(i2 + t);
                const float32x4_t p0   = vfmaq_f32(vmulq_f32(a0r, a0r), a0i, a0i);
                const float32x4_t p1   = vfmaq_f32(vmulq_f32(a1r, a1r), a1i, a1i);
                const float32x4_t p2   = vfmaq_f32(vmulq_f32(a2r, a2r), a2i, a2i);
                const float32x4_t c01r = vfmaq_f32(vmulq_f32(a0r, a1r), a0i, a1i);
                const float32x4_t c01i = vfmsq_f32(vmulq_f32(a0i, a1r), a0r, a1i);
                const float32x4_t c02r = vfmaq_f32(vmulq_f32(a0r, a2r), a0i, a2i);
                const float32x4_t c02i = vfmsq_f32(vmulq_f32(a0i, a2r), a0r, a2i);
                const float32x4_t c12r = vfmaq_f32(vmulq_f32(a1r, a2r), a1i, a2i);
                const float32x4_t c12i = vfmsq_f32(vmulq_f32(a1i, a2r), a1r, a2i);
                s00  = vfmaq_f32(s00, vws, p0);   s11  = vfmaq_f32(s11, vws, p1);   s22  = vfmaq_f32(s22, vws, p2);
                s01r = vfmaq_f32(s01r, vws, c01r); s01i = vfmaq_f32(s01i, vws, c01i);
                s02r = vfmaq_f32(s02r, vws, c02r); s02i = vfmaq_f32(s02i, vws, c02i);
                s12r = vfmaq_f32(s12r, vws, c12r); s12i = vfmaq_f32(s12i, vws, c12i);
                n00  = vfmaq_f32(n00, vwn, p0);   n11  = vfmaq_f32(n11, vwn, p1);   n22  = vfmaq_f32(n22, vwn, p2);
                n01r = vfmaq_f32(n01r, vwn, c01r); n01i = vfmaq_f32(n01i, vwn, c01i);
                n02r = vfmaq_f32(n02r, vwn, c02r); n02i = vfmaq_f32(n02i, vwn, c02i);
                n12r = vfmaq_f32(n12r, vwn, c12r); n12i = vfmaq_f32(n12i, vwn, c12i);
            }
            ws_sum = vaddvq_f32(vwss); wn_sum = vaddvq_f32(vwns);
            ps.d0 = vaddvq_f32(s00); ps.d1 = vaddvq_f32(s11); ps.d2 = vaddvq_f32(s22);
            ps.a01r = vaddvq_f32(s01r); ps.a01i = vaddvq_f32(s01i);
            ps.a02r = vaddvq_f32(s02r); ps.a02i = vaddvq_f32(s02i);
            ps.a12r = vaddvq_f32(s12r); ps.a12i = vaddvq_f32(s12i);
            pn.d0 = vaddvq_f32(n00); pn.d1 = vaddvq_f32(n11); pn.d2 = vaddvq_f32(n22);
            pn.a01r = vaddvq_f32(n01r); pn.a01i = vaddvq_f32(n01i);
            pn.a02r = vaddvq_f32(n02r); pn.a02i = vaddvq_f32(n02i);
            pn.a12r = vaddvq_f32(n12r); pn.a12i = vaddvq_f32(n12i);
#else
            for (int t = 0; t < Tc; ++t) {
                const float vv = m->chunk_valid[t];
                const float ws = vv * gf[t] * m->chunk_marks[t];
                const float wn = vv * (1.0f - gf[t]) * (1.0f - m->chunk_marks[t]);
                ws_sum += ws;
                wn_sum += wn;
                const float a0r = r0[t], a0i = i0[t];
                const float a1r = r1[t], a1i = i1[t];
                const float a2r = r2[t], a2i = i2[t];
                const float p0  = a0r * a0r + a0i * a0i;
                const float p1  = a1r * a1r + a1i * a1i;
                const float p2  = a2r * a2r + a2i * a2i;
                const float c01r = a0r * a1r + a0i * a1i, c01i = a0i * a1r - a0r * a1i;
                const float c02r = a0r * a2r + a0i * a2i, c02i = a0i * a2r - a0r * a2i;
                const float c12r = a1r * a2r + a1i * a2i, c12i = a1i * a2r - a1r * a2i;
                ps.d0 += ws * p0; ps.d1 += ws * p1; ps.d2 += ws * p2;
                ps.a01r += ws * c01r; ps.a01i += ws * c01i;
                ps.a02r += ws * c02r; ps.a02i += ws * c02i;
                ps.a12r += ws * c12r; ps.a12i += ws * c12i;
                pn.d0 += wn * p0; pn.d1 += wn * p1; pn.d2 += wn * p2;
                pn.a01r += wn * c01r; pn.a01i += wn * c01i;
                pn.a02r += wn * c02r; pn.a02i += wn * c02i;
                pn.a12r += wn * c12r; pn.a12i += wn * c12i;
            }
#endif
            if (chunk_has_owner) {
                m->phi_ss_acc3[f].d0   = m->phi_ss_acc3[f].d0 * lam_ss + ps.d0;
                m->phi_ss_acc3[f].d1   = m->phi_ss_acc3[f].d1 * lam_ss + ps.d1;
                m->phi_ss_acc3[f].d2   = m->phi_ss_acc3[f].d2 * lam_ss + ps.d2;
                m->phi_ss_acc3[f].a01r = m->phi_ss_acc3[f].a01r * lam_ss + ps.a01r;
                m->phi_ss_acc3[f].a01i = m->phi_ss_acc3[f].a01i * lam_ss + ps.a01i;
                m->phi_ss_acc3[f].a02r = m->phi_ss_acc3[f].a02r * lam_ss + ps.a02r;
                m->phi_ss_acc3[f].a02i = m->phi_ss_acc3[f].a02i * lam_ss + ps.a02i;
                m->phi_ss_acc3[f].a12r = m->phi_ss_acc3[f].a12r * lam_ss + ps.a12r;
                m->phi_ss_acc3[f].a12i = m->phi_ss_acc3[f].a12i * lam_ss + ps.a12i;
                m->ws_acc[f]           = m->ws_acc[f] * lam_ss + ws_sum;
            }
            if (chunk_has_room) {
                m->phi_nn_acc3[f].d0   = m->phi_nn_acc3[f].d0 * lam_nn + pn.d0;
                m->phi_nn_acc3[f].d1   = m->phi_nn_acc3[f].d1 * lam_nn + pn.d1;
                m->phi_nn_acc3[f].d2   = m->phi_nn_acc3[f].d2 * lam_nn + pn.d2;
                m->phi_nn_acc3[f].a01r = m->phi_nn_acc3[f].a01r * lam_nn + pn.a01r;
                m->phi_nn_acc3[f].a01i = m->phi_nn_acc3[f].a01i * lam_nn + pn.a01i;
                m->phi_nn_acc3[f].a02r = m->phi_nn_acc3[f].a02r * lam_nn + pn.a02r;
                m->phi_nn_acc3[f].a02i = m->phi_nn_acc3[f].a02i * lam_nn + pn.a02i;
                m->phi_nn_acc3[f].a12r = m->phi_nn_acc3[f].a12r * lam_nn + pn.a12r;
                m->phi_nn_acc3[f].a12i = m->phi_nn_acc3[f].a12i * lam_nn + pn.a12i;
                m->wn_acc[f]           = m->wn_acc[f] * lam_nn + wn_sum;
            }
            if (f >= 32 && f <= 448) {
                ws_sp_sum += (double) m->ws_acc[f];
                wn_sp_sum += (double) m->wn_acc[f];
                ++sp_cnt;
            }
        }
        m->owner_eff_frames = (sp_cnt > 0) ? (float) (ws_sp_sum / (double) sp_cnt) : 0.0f;
        m->room_eff_frames  = (sp_cnt > 0) ? (float) (wn_sp_sum / (double) sp_cnt) : 0.0f;
    } else {
        double ws_sp_sum = 0.0, wn_sp_sum = 0.0;
        int    sp_cnt    = 0;
        for (int f = 0; f < MICS_BINS; ++f) {
            const float * gf  = m->G0 + (size_t) f * (size_t) T_pad;
            const size_t  off = (size_t) f * (size_t) (K * K);
            float         ws_sum = 0.0f, wn_sum = 0.0f;
            for (int t = 0; t < Tc; ++t) {
                const float vv = m->chunk_valid[t];
                const float ws = vv * gf[t] * m->chunk_marks[t];
                const float wn = vv * (1.0f - gf[t]) * (1.0f - m->chunk_marks[t]);
                ws_sum += ws; wn_sum += wn;
                for (int i = 0; i < K; ++i) {
                    const size_t ii  = ((size_t) f * (size_t) K + (size_t) i) * (size_t) T_pad + (size_t) t;
                    const float  ari = m->z_soa_re[ii], aii = m->z_soa_im[ii];
                    for (int j = 0; j < K; ++j) {
                        const size_t jj  = ((size_t) f * (size_t) K + (size_t) j) * (size_t) T_pad + (size_t) t;
                        const float  arj = m->z_soa_re[jj], aij = m->z_soa_im[jj];
                        const float  cr  = ari * arj + aii * aij;
                        const float  ci  = aii * arj - ari * aij;
                        if (chunk_has_owner) {
                            m->phi_ssK_r[off + (size_t) (i * K + j)] += ws * cr;
                            m->phi_ssK_i[off + (size_t) (i * K + j)] += ws * ci;
                        }
                        if (chunk_has_room) {
                            m->phi_nnK_r[off + (size_t) (i * K + j)] += wn * cr;
                            m->phi_nnK_i[off + (size_t) (i * K + j)] += wn * ci;
                        }
                    }
                }
            }
            if (chunk_has_owner) m->ws_acc[f] += ws_sum;
            if (chunk_has_room)  m->wn_acc[f] += wn_sum;
            if (f >= 32 && f <= 448) {
                ws_sp_sum += (double) m->ws_acc[f];
                wn_sp_sum += (double) m->wn_acc[f];
                ++sp_cnt;
            }
        }
        m->owner_eff_frames = (sp_cnt > 0) ? (float) (ws_sp_sum / (double) sp_cnt) : 0.0f;
        m->room_eff_frames  = (sp_cnt > 0) ? (float) (wn_sp_sum / (double) sp_cnt) : 0.0f;
    }
    if (chunk_has_owner) m->owner_frames_total += chk_mark_sum;

    // 7. Certainty gate: only replace active aim if the new aim is genuinely surer!
    // Never replace with a degraded aim when current live health has a dead/clipped channel
    // that disagrees with stats_mask, or when little voice/room has arrived.
    if ((m->active_mask & m->stats_mask) != m->stats_mask) {
        m->aim_kept += 1;
        return;
    }
    const float ws_eff = m->owner_eff_frames;
    const float wn_eff = m->room_eff_frames;

    if (ws_eff >= 4.0f && wn_eff >= 3.0f) {
        const float n_eff    = (2.0f * ws_eff * wn_eff) / (ws_eff + wn_eff + 1e-6f);
        const float new_cert = n_eff / (n_eff + 12.0f);
        const int   accept   = head_moved_now
                               || (!m->have_live_aim && new_cert > m->aim_certainty)
                               || (new_cert > m->aim_certainty + 1e-4f)
                               || (m->have_live_aim && (chunk_has_owner || chunk_has_room) && new_cert >= m->aim_certainty - 0.015f);
        if (accept) {
            const float eff_wng = 30.0f + 30.0f * mics_clampf((n_eff - 4.0f) / 16.0f, 0.0f, 1.0f);
            float       g_own = 1.0f, pred_snr = 1.0f;
            if (live_solve_aim(m, m->active_mask, m->ref_channel, 0, eff_wng,
                               m->w_cand_re, m->w_cand_im, &g_own, &pred_snr)) {
                // If an early Voice-Lock beamformer collapses to zero spatial benefit
                // (g_own < 0.50 and pred_snr < 1.22), Phi_ss and Phi_nn contain the same
                // speaker (wrong initial marks flipped to right marks): reset & re-seed!
                if (!head_moved_now && !live_aim_stands(m) && m->used_voice_lock
                    && m->have_live_aim && m->aim_is_nonref && chunk_has_owner
                    && g_own < 0.50f && pred_snr < 1.22f) {
                    live_clear_all_stats(m);
                    live_set_plain_ref_weights(K, chunk_ref, m->w_cand_re, m->w_cand_im);
                    live_begin_crossfade(m, m->w_cand_re, m->w_cand_im);
                    m->have_live_aim      = 0;
                    m->using_prior        = 0;
                    m->output_bypassed    = 0;
                    m->aim_certainty      = 0.0f;
                    m->fast_reaim_pending = 1;
                    m->head_shifts       += 1;
                    m->aim_stand_frame    = m->frames_processed;
                    if (K == 3) {
                        live_cacgmm3_chunk(m, Tc, T_pad, chunk_mask, chunk_has_owner, chunk_has_room);
                        double ws_sp = 0.0, wn_sp = 0.0;
                        int    sc    = 0;
                        for (int f = 0; f < MICS_BINS; ++f) {
                            const size_t  fb = (size_t) f * 3u * (size_t) T_pad;
                            const float * r0 = m->z_soa_re + fb + 0u * (size_t) T_pad;
                            const float * r1 = m->z_soa_re + fb + 1u * (size_t) T_pad;
                            const float * r2 = m->z_soa_re + fb + 2u * (size_t) T_pad;
                            const float * i0 = m->z_soa_im + fb + 0u * (size_t) T_pad;
                            const float * i1 = m->z_soa_im + fb + 1u * (size_t) T_pad;
                            const float * i2 = m->z_soa_im + fb + 2u * (size_t) T_pad;
                            const float * gf = m->G0 + (size_t) f * (size_t) T_pad;
                            float         ws = 0.0f, wn = 0.0f;
                            for (int t = 0; t < Tc; ++t) {
                                const float vv  = m->chunk_valid[t];
                                const float w0  = vv * gf[t] * m->chunk_marks[t];
                                const float w1  = vv * (1.0f - gf[t]) * (1.0f - m->chunk_marks[t]);
                                ws += w0; wn += w1;
                                const float a0r = r0[t], a0i = i0[t];
                                const float a1r = r1[t], a1i = i1[t];
                                const float a2r = r2[t], a2i = i2[t];
                                const float p0  = a0r * a0r + a0i * a0i;
                                const float p1  = a1r * a1r + a1i * a1i;
                                const float p2  = a2r * a2r + a2i * a2i;
                                const float c01r = a0r * a1r + a0i * a1i, c01i = a0i * a1r - a0r * a1i;
                                const float c02r = a0r * a2r + a0i * a2i, c02i = a0i * a2r - a0r * a2i;
                                const float c12r = a1r * a2r + a1i * a2i, c12i = a1i * a2r - a1r * a2i;
                                if (chunk_has_owner) {
                                    m->phi_ss_acc3[f].d0 += w0 * p0; m->phi_ss_acc3[f].d1 += w0 * p1; m->phi_ss_acc3[f].d2 += w0 * p2;
                                    m->phi_ss_acc3[f].a01r += w0 * c01r; m->phi_ss_acc3[f].a01i += w0 * c01i;
                                    m->phi_ss_acc3[f].a02r += w0 * c02r; m->phi_ss_acc3[f].a02i += w0 * c02i;
                                    m->phi_ss_acc3[f].a12r += w0 * c12r; m->phi_ss_acc3[f].a12i += w0 * c12i;
                                }
                                if (chunk_has_room) {
                                    m->phi_nn_acc3[f].d0 += w1 * p0; m->phi_nn_acc3[f].d1 += w1 * p1; m->phi_nn_acc3[f].d2 += w1 * p2;
                                    m->phi_nn_acc3[f].a01r += w1 * c01r; m->phi_nn_acc3[f].a01i += w1 * c01i;
                                    m->phi_nn_acc3[f].a02r += w1 * c02r; m->phi_nn_acc3[f].a02i += w1 * c02i;
                                    m->phi_nn_acc3[f].a12r += w1 * c12r; m->phi_nn_acc3[f].a12i += w1 * c12i;
                                }
                            }
                            if (chunk_has_owner) m->ws_acc[f] = ws;
                            if (chunk_has_room)  m->wn_acc[f] = wn;
                            if (f >= 32 && f <= 448) { ws_sp += (double) m->ws_acc[f]; wn_sp += (double) m->wn_acc[f]; ++sc; }
                        }
                        m->owner_eff_frames = (sc > 0) ? (float) (ws_sp / (double) sc) : 0.0f;
                        m->room_eff_frames  = (sc > 0) ? (float) (wn_sp / (double) sc) : 0.0f;
                    }
                    return;
                }
                live_begin_crossfade(m, m->w_cand_re, m->w_cand_im);
                if (new_cert > m->aim_certainty) m->aim_certainty = new_cert;
                m->using_prior   = 0;
                m->have_live_aim = 1;
                m->aim_updates  += 1;
                return;
            }
        }
    } else if ((m->has_rtf_prior || m->has_prior) && m->prior_seeded && wn_eff >= 4.0f) {
        // Prior-guided early MVDR: combines remembered owner direction with live room noise
        const float p_conf = m->has_rtf_prior ? 0.90f : m->prior.confidence;
        const float p_cert = (0.18f + 0.17f * mics_minf(1.0f, wn_eff / 15.0f)) * p_conf;
        if (p_cert > m->aim_certainty + 1e-3f) {
            if (live_solve_aim(m, m->active_mask, m->ref_channel, 1, 25.0f, m->w_cand_re, m->w_cand_im, NULL, NULL)) {
                live_begin_crossfade(m, m->w_cand_re, m->w_cand_im);
                m->aim_certainty = p_cert;
                m->using_prior   = 1;
                m->aim_updates  += 1;
                return;
            }
        }
    }
    m->aim_kept += 1;
}

static void live_scheduled_update(ore_mics_live * m) {
    int oldest = m->frames_processed - m->ring_cap;
    if (oldest < 0) oldest = 0;
    int t_start = m->stats_committed_frame;
    if (t_start < oldest) t_start = oldest;

    int t_end = t_start;
    if (!m->used_voice_lock) {
        // Before the first Voice Lock marks can arrive (~1.3 s), stay at the reference
        // microphone instead of letting a cold blind aim turn an off-center owner down.
        // Pure blind takes (no marks ever) still wake at 1.536 s with the full 0..1.5 s
        // ring buffered, preserving full gain from second 2 onward.
        if (!m->has_prior && m->frames_processed < 48) {
            m->aim_kept += 1;
            return;
        }
        t_end = m->frames_processed;
    } else {
        // Find the latest frame that has received a Voice Lock mark; fill any isolated
        // unaligned gap frame with the nearest known mark so cursor never deadlocks.
        int last_marked = -1;
        int pos_marks   = 0;
        for (int f = t_start; f < m->frames_processed; ++f) {
            const int slot = f % m->ring_cap;
            if (m->ring_frame_idx[slot] == f && m->ring_vl_mark[slot] >= 0.0f) {
                last_marked = f;
                if (m->ring_vl_mark[slot] >= 0.35f) ++pos_marks;
            }
        }
        // Marks against the owner from an initial look covering < 2 s of sound are too
        // short to be trusted for pushing anything down; marks for the owner count at once.
        if (m->last_vl_mark_end_16k < 30720 && m->owner_eff_frames < 4.0f && pos_marks < 2) {
            if (last_marked >= t_start) m->stats_committed_frame = last_marked + 1;
            m->aim_kept += 1;
            return;
        }
        if (last_marked >= t_start) {
            t_end = last_marked + 1;
            float prev_p = 0.02f;
            for (int f = t_start; f < t_end; ++f) {
                const int slot = f % m->ring_cap;
                if (m->ring_frame_idx[slot] == f) {
                    if (m->ring_vl_mark[slot] >= 0.0f) prev_p = m->ring_vl_mark[slot];
                    else m->ring_vl_mark[slot] = prev_p;
                }
            }
        } else if ((m->frames_processed - t_start) >= m->ring_cap - 4) {
            m->stats_committed_frame = m->frames_processed - m->ring_cap / 2;
            m->aim_kept += 1;
            return;
        }
    }
    if (t_end <= t_start) {
        m->aim_kept += 1;
        return;
    }

    while (t_start < t_end) {
        const int rem = t_end - t_start;
        int       len = (rem > m->chunk_cap) ? ((rem + 1) / 2) : rem;
        if (len > m->chunk_cap) len = m->chunk_cap;
        live_process_chunk(m, t_start, t_start + len);
        t_start += len;
    }
    m->stats_committed_frame = t_end;
}

static void live_safety_reset_to_ref(ore_mics_live * m, int rewind_frame, int wait_for_fresh_marks) {
    const int K   = m->channels;
    const int ref = m->ref_channel;
    live_set_plain_ref_weights(K, ref, m->w_cand_re, m->w_cand_im);
    if (m->bypass_gain >= 0.99f) {
        // Output is already at 100% plain reference: swap weights seamlessly with zero jump!
        const size_t n = (size_t) MICS_BINS * (size_t) K;
        memcpy(m->w_cur_re, m->w_cand_re, n * sizeof(float));
        memcpy(m->w_cur_im, m->w_cand_im, n * sizeof(float));
        memcpy(m->w_prev_re, m->w_cand_re, n * sizeof(float));
        memcpy(m->w_prev_im, m->w_cand_im, n * sizeof(float));
        __atomic_add_fetch(&m->w_seq, 1u, __ATOMIC_ACQ_REL);
        memcpy(m->w_next_re, m->w_cand_re, n * sizeof(float));
        memcpy(m->w_next_im, m->w_cand_im, n * sizeof(float));
        __atomic_add_fetch(&m->w_seq, 1u, __ATOMIC_RELEASE);
        m->xfade_step = LIVE_XFADE_BLOCKS;
    } else {
        live_begin_crossfade(m, m->w_cand_re, m->w_cand_im);
    }
    live_clear_all_stats(m);
    m->have_live_aim         = 0;
    m->using_prior           = 0;
    m->aim_is_nonref         = 0;
    m->aim_certainty         = 0.0f;
    m->output_bypassed       = 0;
    m->bypass_gain           = 0.0f;
    m->consecutive_bypasses  = 0;
    m->bypass_healthy_hops   = 0;
    m->bypass_still_bad_hops = 0;
    m->safety_under_hops     = 0;
    m->safety_boost_hops     = 0;
    m->safety_stale_hops     = 0;
    m->safety_cooldown_hops  = 4;
    m->safety_fallbacks     += 1;
    m->aim_stand_frame       = m->frames_processed;

    int oldest = m->frames_processed - m->ring_cap;
    if (oldest < 0) oldest = 0;
    if (wait_for_fresh_marks) {
        m->stats_committed_frame = m->frames_processed;
        m->fast_reaim_pending    = 0;
    } else {
        if (rewind_frame < oldest) rewind_frame = oldest;
        if (rewind_frame > m->frames_processed) rewind_frame = m->frames_processed;
        m->stats_committed_frame = rewind_frame;
        m->fast_reaim_pending    = 1;
        const int soon           = m->frames_processed + ORE_MIN(m->aim_frames, 16);
        if (soon < m->next_update_frame) m->next_update_frame = soon;
    }
}

// Soft output-only safety fallback: fades emitted live audio to plain reference
// within 2 hops (64 ms) while keeping accumulated Phi_ss / Phi_nn and learned aim
// intact so the joiner continues learning for live resume and look-back. If a second
// consecutive trigger happens (meaning the learned stats themselves are wrong),
// promotes automatically to a full hard reset (`live_safety_reset_to_ref`).
static void live_safety_trigger(ore_mics_live * m, int rewind_frame) {
    if (m->consecutive_bypasses >= 1) {
        live_safety_reset_to_ref(m, rewind_frame, 0);
        return;
    }
    m->output_bypassed       = 1;
    if (m->bypass_gain < 0.25f) m->bypass_gain = 0.25f;
    m->consecutive_bypasses += 1;
    m->bypass_healthy_hops   = 0;
    m->bypass_still_bad_hops = 0;
    m->safety_under_hops     = 0;
    m->safety_boost_hops     = 0;
    m->safety_cooldown_hops  = 0;
    m->safety_fallbacks     += 1;
}

// Checks newly arrived Voice Lock marks for retroactive owner attenuation (> 3 dB),
// fast recovery after fallback, and sub-0.5 s direction-shift notice.
static void live_check_marks_and_fast_shift(ore_mics_live * m) {
    const int fnow = m->frames_processed;
    if (fnow <= 0) return;
    int oldest = fnow - m->ring_cap;
    if (oldest < 0) oldest = 0;

    // 1. Retroactive safety-net check when new Voice Lock marks arrive
    if (m->marks_dirty && m->used_voice_lock) {
        m->marks_dirty = 0;
        if (m->aim_is_nonref && m->safety_cooldown_hops == 0) {
            int scan_start = fnow - 48;
            if (scan_start < oldest) scan_start = oldest;
            int run = 0, quiet_gap = 0, run_start = -1;
            int triggered = 0, best_start = scan_start;
            for (int f = scan_start; f < fnow; ++f) {
                const int slot = f % m->ring_cap;
                if (m->ring_frame_idx[slot] != f) { run = 0; quiet_gap = 0; continue; }
                const float mk = m->ring_vl_mark[slot];
                if (mk < 0.0f) continue;
                if (m->ring_aim_active[slot] && mk >= 0.45f && m->ring_ref_e[slot] > 1e-6f) {
                    if (m->ring_p75_ratio[slot] < 0.14f && m->ring_y_e[slot] < 0.5012f * m->ring_ref_e[slot]) {
                        if (run == 0) run_start = f;
                        run += 1;
                        quiet_gap = 0;
                        if (run >= 5 && (fnow - f) <= 28) {
                            triggered  = 1;
                            best_start = run_start;
                        }
                    } else if (m->ring_p75_ratio[slot] >= 0.24f || m->ring_y_e[slot] >= 0.6310f * m->ring_ref_e[slot]) {
                        run = 0;
                        quiet_gap = 0;
                    } else {
                        if (run > 0) run -= 1;
                    }
                } else if (mk < 0.30f) {
                    run = 0;
                    quiet_gap = 0;
                } else {
                    quiet_gap += 1;
                    if (quiet_gap > 2) { run = 0; quiet_gap = 0; }
                }
            }
            // Check inverted-aim contrast FIRST over recent 1.5 s window (works even while
            // owner_eff_frames is 4..12) so an inverted early aim resets immediately!
            if (!live_aim_stands(m) && m->have_live_aim && m->owner_eff_frames >= 4.0f) {
                double hi_y = 0.0, hi_r = 0.0, lo_y = 0.0, lo_r = 0.0;
                int    n_hi = 0, n_lo = 0, first_good = scan_start;
                for (int f = scan_start; f < fnow; ++f) {
                    const int slot = f % m->ring_cap;
                    if (m->ring_frame_idx[slot] != f || !m->ring_aim_active[slot] || m->ring_ref_e[slot] <= 1e-6f) continue;
                    const float mk = m->ring_vl_mark[slot];
                    if (mk >= 0.45f) {
                        if (n_hi == 0) first_good = f;
                        hi_y += (double) m->ring_y_e[slot];
                        hi_r += (double) m->ring_ref_e[slot];
                        ++n_hi;
                    } else if (mk >= 0.0f && mk <= 0.25f) {
                        lo_y += (double) m->ring_y_e[slot];
                        lo_r += (double) m->ring_ref_e[slot];
                        ++n_lo;
                    }
                }
                if (n_hi >= 6 && n_lo >= 4 && hi_r > 1e-6 && lo_r > 1e-6) {
                    const double bb_hi = hi_y / hi_r;
                    const double bb_lo = lo_y / lo_r;
                    if (bb_hi < 0.55 && bb_hi < 0.75 * bb_lo) {
                        live_safety_reset_to_ref(m, first_good, 0);
                        live_scheduled_update(m);
                        m->next_update_frame = fnow + m->aim_frames;
                        if (m->have_live_aim) m->fast_reaim_pending = 0;
                        return;
                    }
                }
            }

            if (triggered && !m->output_bypassed && !live_aim_stands(m)) {
                live_safety_trigger(m, best_start);
                if (!m->output_bypassed) {
                    // Hard reset happened: immediately re-aim if enough newly marked clean frames sit in ring
                    int avail_marked = 0;
                    for (int f = best_start; f < fnow; ++f) {
                        const int slot = f % m->ring_cap;
                        if (m->ring_frame_idx[slot] == f && m->ring_vl_mark[slot] >= 0.0f) ++avail_marked;
                    }
                    if (avail_marked >= 12) {
                        live_scheduled_update(m);
                        m->next_update_frame = fnow + m->aim_frames;
                        if (m->have_live_aim) m->fast_reaim_pending = 0;
                    }
                }
                return;
            }
        }

        // Fast recovery after hard fallback (>= 12 frames); normal startup keeps
        // today's exact aim_interval_ms learning cadence.
        if (m->fast_reaim_pending) {
            int t0 = m->stats_committed_frame;
            if (t0 < oldest) t0 = oldest;
            int avail_marked = 0;
            int pos_marked   = 0;
            for (int f = t0; f < fnow; ++f) {
                const int slot = f % m->ring_cap;
                if (m->ring_frame_idx[slot] == f && m->ring_vl_mark[slot] >= 0.0f) {
                    ++avail_marked;
                    if (m->ring_vl_mark[slot] >= 0.45f) ++pos_marked;
                }
            }
            const int ready_early = (m->last_vl_mark_end_16k >= 30720) || (pos_marked >= 2);
            if (avail_marked >= 12 && ready_early) {
                live_scheduled_update(m);
                m->next_update_frame = fnow + m->aim_frames;
                if (m->have_live_aim) m->fast_reaim_pending = 0;
                return;
            }
        }
    }

    // 2. Fast recovery in blind mode after safety-net reset (0.5 s)
    if (m->fast_reaim_pending && !m->used_voice_lock) {
        if ((fnow - m->stats_committed_frame) >= 16) {
            live_scheduled_update(m);
            m->next_update_frame  = fnow + m->aim_frames;
            m->fast_reaim_pending = 0;
            return;
        }
    }

    // 3. Sub-0.5 s direction-shift check (runs every 8 hops = 256 ms on established aim,
    //    never during a transient channel fault so established full-channel stats stay frozen!)
    if (m->channels == 3 && m->have_live_aim && m->owner_eff_frames >= 12.0f
        && (m->stats_mask == 0 || m->active_mask == m->stats_mask)
        && m->safety_cooldown_hops == 0 && (fnow - m->last_shift_check_frame) >= 8) {
        m->last_shift_check_frame = fnow;
        if (m->used_voice_lock) {
            // Check recent newly-marked confirmed owner frames without waiting for 1 s cadence
            int scan_a = fnow - 24;
            if (scan_a < oldest) scan_a = oldest;
            if (scan_a < m->stats_committed_frame - 8) scan_a = ORE_MAX(oldest, m->stats_committed_frame - 8);
            int scan_b = fnow;
            if (scan_b - scan_a > m->chunk_cap) scan_a = scan_b - m->chunk_cap;
            const int Tc = scan_b - scan_a;
            if (Tc >= 12) {
                const int T_pad  = (Tc + 3) & ~3;
                const int mask   = m->active_mask;
                const int ref    = m->ref_channel;
                const float nf   = live_hist_percentile(m, m->energy_hist_total < 48u ? 0.14f : 0.20f) + 1e-12f;
                int strong_own   = 0;
                int first_strong = scan_a;
                for (int i = 0; i < Tc; ++i) {
                    const int slot = (scan_a + i) % m->ring_cap;
                    const int ok   = (m->ring_frame_idx[slot] == scan_a + i)
                                     && ((m->ring_mask[slot] & mask) == mask)
                                     && (m->ring_sp_e[slot] > 1e-11f)
                                     && (m->ring_vl_mark[slot] >= 0.0f);
                    m->chunk_valid[i] = ok ? 1.0f : 0.0f;
                    if (ok) {
                        const float snr = m->ring_sp_e[slot] / nf;
                        const float p   = mics_clampf(m->ring_vl_mark[slot] * mark_loudness(snr), 1e-3f, 0.999f);
                        m->chunk_marks[i] = p;
                        if (p > 0.50f) {
                            if (strong_own == 0) first_strong = scan_a + i;
                            ++strong_own;
                        }
                    } else {
                        m->chunk_marks[i] = 0.0f;
                    }
                }
                for (int i = Tc; i < T_pad; ++i) { m->chunk_valid[i] = 0.0f; m->chunk_marks[i] = 0.0f; }
                if (strong_own >= 12) {
                    const size_t ring_stride = (size_t) MICS_BINS * 3u;
                    for (int f = 48; f <= 448; f += 4) {
                        for (int c = 0; c < 3; ++c) {
                            const size_t dst_off = ((size_t) f * 3u + (size_t) c) * (size_t) T_pad;
                            float * dr = m->z_soa_re + dst_off;
                            float * di = m->z_soa_im + dst_off;
                            for (int i = 0; i < Tc; ++i) {
                                const int    slot = (scan_a + i) % m->ring_cap;
                                const size_t src  = (size_t) slot * ring_stride + (size_t) (f * 3 + c);
                                dr[i] = m->ring_z_re[src];
                                di[i] = m->ring_z_im[src];
                            }
                        }
                    }
                    int collides_nn = 0;
                    if (live_detect_head_shift3(m, Tc, T_pad, mask, ref, 1, &collides_nn)) {
                        if (!collides_nn && m->have_live_aim && m->aim_is_nonref) {
                            double oy = 0.0, or_e = 0.0;
                            int    ocnt = 0;
                            for (int i = 0; i < Tc; ++i) {
                                if (m->chunk_valid[i] < 0.5f || m->chunk_marks[i] <= 0.45f) continue;
                                const int slot = (scan_a + i) % m->ring_cap;
                                if (m->ring_frame_idx[slot] == scan_a + i && m->ring_aim_active[slot] && m->ring_ref_e[slot] > 1e-6f) {
                                    oy   += (double) m->ring_y_e[slot];
                                    or_e += (double) m->ring_ref_e[slot];
                                    ++ocnt;
                                }
                            }
                            if (ocnt >= 4 && or_e > 1e-6 && (oy / or_e) < 0.55) {
                                collides_nn = 1;
                            }
                        }
                        m->head_shifts += 1;
                        m->aim_stand_frame = fnow;
                        m->last_shift_check_frame = fnow + 16;
                        if (collides_nn) {
                            live_safety_reset_to_ref(m, first_strong, 0);
                            live_scheduled_update(m);
                            m->next_update_frame = fnow + m->aim_frames;
                        } else {
                            live_clear_owner_stats(m);
                            m->aim_certainty         = 0.0f;
                            m->stats_committed_frame = first_strong;
                            live_scheduled_update(m);
                            m->next_update_frame = fnow + m->aim_frames;
                        }
                    }
                }
            }
        } else if ((fnow - m->stats_committed_frame) >= 16) {
            // Blind mode: check front-cone direction shift every 0.5 s without perturbing steady-state cadence
            const float nf        = live_hist_percentile(m, m->energy_hist_total < 48u ? 0.14f : 0.20f) + 1e-12f;
            const float front_lim = (m->max_seen_tau > 0.00009f)
                ? mics_clampf(0.55f * m->max_seen_tau, 0.000075f, 0.00028f)
                : 0.00014f;
            const float min_gp = mics_maxf(0.18f, 0.62f * m->owner_gcc_ema);
            int   old_hits = 0, cand_cnt = 0;
            float cand_sum = 0.0f, cand_sq = 0.0f;
            const int scan_a = ORE_MAX(oldest, fnow - 16);
            for (int f = scan_a; f < fnow; ++f) {
                const int slot = f % m->ring_cap;
                if (m->ring_frame_idx[slot] != f || m->ring_sp_e[slot] <= 1e-11f) continue;
                const float gp  = m->ring_gcc_peak[slot];
                const float tau = m->ring_gcc_tau[slot];
                const float snr = m->ring_sp_e[slot] / nf;
                if (gp > 0.18f && fabsf(tau - m->anchor_tau) <= 0.000055f && snr > 1.4f) {
                    ++old_hits;
                } else if (gp >= min_gp && snr > 1.4f && fabsf(tau) <= front_lim) {
                    cand_sum += tau;
                    cand_sq  += tau * tau;
                    ++cand_cnt;
                }
            }
            if (cand_cnt >= 6 && cand_cnt >= 3 * old_hits) {
                const float mean_t = cand_sum / (float) cand_cnt;
                const float var_t  = mics_maxf(0.0f, cand_sq / (float) cand_cnt - mean_t * mean_t);
                if (fabsf(mean_t - m->anchor_tau) > 0.000040f && sqrtf(var_t) < 0.000055f) {
                    live_scheduled_update(m);
                    m->next_update_frame = fnow + m->aim_frames;
                }
            }
        }
    }
}

// Archives the `real_len` samples [0..real_len) of the latest hop in `in_buf` into
// the 12-second block-floating-point int16_t raw ring for look-back re-filtering.
static void live_archive_raw_hop(
    ore_mics_live * m, int hop_idx, int real_len, uint8_t rec_mask, uint8_t rec_ref) {
    if (real_len <= 0 || hop_idx < 0) return;
    const int K     = m->channels;
    const int bslot = hop_idx % LIVE_RAW_BLOCKS;
    float     peak  = 0.0f;
    for (int c = 0; c < K; ++c) {
        const float * src = m->in_buf[c] + (MICS_FFT_N - MICS_HOP);
        for (int i = 0; i < real_len; ++i) {
            const float av = fabsf(src[i]);
            if (av > peak) peak = av;
        }
    }
    const float sc     = (peak > 1e-12f) ? (peak / 32767.0f) : 0.0f;
    const float inv_sc = (peak > 1e-12f) ? (32767.0f / peak) : 0.0f;
    m->raw_blk_scale[bslot] = sc;
    m->raw_blk_idx[bslot]   = hop_idx;
    m->raw_blk_mask[bslot]  = rec_mask;
    m->raw_blk_ref[bslot]   = rec_ref;
    int16_t * dst = m->raw_ring + ((size_t) bslot * (size_t) MICS_HOP) * (size_t) K;
    for (int i = 0; i < MICS_HOP; ++i) {
        for (int c = 0; c < K; ++c) {
            if (i < real_len && inv_sc > 0.0f) {
                const float v = m->in_buf[c][(MICS_FFT_N - MICS_HOP) + i] * inv_sc;
                int         q = (int) floorf(v + 0.5f);
                if (q > 32767) q = 32767;
                if (q < -32767) q = -32767;
                dst[(size_t) i * (size_t) K + (size_t) c] = (int16_t) q;
            } else {
                dst[(size_t) i * (size_t) K + (size_t) c] = 0;
            }
        }
    }
    if (hop_idx < LIVE_HEAD_BLOCKS) {
        m->head_blk_scale[hop_idx] = sc;
        m->head_blk_idx[hop_idx]   = hop_idx;
        m->head_blk_mask[hop_idx]  = rec_mask;
        m->head_blk_ref[hop_idx]   = rec_ref;
        int16_t * hdst = m->head_raw_ring + ((size_t) hop_idx * (size_t) MICS_HOP) * (size_t) K;
        memcpy(hdst, dst, (size_t) MICS_HOP * (size_t) K * sizeof(int16_t));
    }
    if (hop_idx + 1 > m->raw_archived_hops) m->raw_archived_hops = hop_idx + 1;
}

// Hard +3 dB per-hop output cap over the reference microphone (mic 0 when healthy),
// enforced per acoustic band (<100, 100..300, 300..3500, >3500 Hz) so neither any band
// nor the broadband hop sum can ever exceed +3 dB over mic 0 (live or looked back).
static void live_cap_hop_output_3db(
    float y_re[MICS_BINS], float y_im[MICS_BINS],
    const float * ref_re, const float * ref_im, int stride) {
    static const int k_band_lo[4] = {   0,  13,  39, 449 };
    static const int k_band_hi[4] = {  12,  38, 448, MICS_BINS - 1 };
    const double max_pow_ratio    = 1.95;  // +2.90 dB (guarantees <= +3.0 dB after Hann OLA)
    for (int bi = 0; bi < 4; ++bi) {
        const int lo = k_band_lo[bi];
        const int hi = k_band_hi[bi];
        double ey = 0.0, er = 0.0;
        for (int f = lo; f <= hi; ++f) {
            const float yr = y_re[f], yi = y_im[f];
            const float rr = ref_re[f * stride], ri = ref_im[f * stride];
            ey += (double) (yr * yr + yi * yi);
            er += (double) (rr * rr + ri * ri);
        }
        if (ey > max_pow_ratio * er && ey > 1e-18) {
            const float sc = sqrtf((float) ((max_pow_ratio * er) / ey));
            for (int f = lo; f <= hi; ++f) {
                y_re[f] *= sc;
                y_im[f] *= sc;
            }
        }
    }
}

// Time-domain 512-sample hop cap: guarantees the emitted 512-sample hop can never
// exceed +3 dB over the exact time-aligned reference hop (even across abrupt quiet-to-loud
// STFT window boundaries or decaying knock tails).
static void live_cap_time_hop_3db(float * out_hop, const float * ref_hop, int n) {
    double ey = 0.0, er = 0.0;
    for (int i = 0; i < n; ++i) {
        const float y = out_hop[i];
        const float r = ref_hop[i];
        ey += (double) y * (double) y;
        er += (double) r * (double) r;
    }
    if (ey > 1.95 * er && ey > 1e-12) {
        const float sc = sqrtf((float) ((1.95 * er) / ey));
        for (int i = 0; i < n; ++i) out_hop[i] *= sc;
    }
}

// Measures channel RMS, trailing-half RMS (to catch mid-hop or 48 kHz FIR-tail channel death),
// and clipping fraction strictly over the `real_len` real samples [0..real_len) of the latest hop.
static void live_measure_hop_channels(
    const ore_mics_live * m, int real_len,
    float hop_rms[ORE_MICS_MAX_CHANNELS], float tail_rms[ORE_MICS_MAX_CHANNELS],
    float clip_frac_out[ORE_MICS_MAX_CHANNELS], float * out_hop_max, float * out_tail_max) {
    const int K       = m->channels;
    float     hop_max = 0.0f, tail_max = 0.0f;
    const int t0      = (real_len >= 48) ? (real_len / 2) : 0;
    const int tlen    = real_len - t0;
    for (int c = 0; c < K; ++c) {
        const float * hop   = m->in_buf[c] + (MICS_FFT_N - MICS_HOP);
        double        sq    = 0.0;
        double        tsq   = 0.0;
        int           clips = 0;
        for (int i = 0; i < real_len; ++i) {
            const float v  = hop[i];
            const float av = fabsf(v);
            sq += (double) v * (double) v;
            if (i >= t0) tsq += (double) v * (double) v;
            if (av >= 0.985f) {
                ++clips;
            } else if (i >= 2 && av > 0.18f && fabsf(v - hop[i - 1]) < 1e-6f && fabsf(v - hop[i - 2]) < 1e-6f) {
                ++clips;
            }
        }
        hop_rms[c]       = (real_len > 0) ? sqrtf((float) (sq / (double) real_len)) : 0.0f;
        tail_rms[c]      = (real_len >= 48 && tlen > 0) ? sqrtf((float) (tsq / (double) tlen)) : hop_rms[c];
        clip_frac_out[c] = (real_len > 0) ? ((float) clips / (float) real_len) : 0.0f;
        if (hop_rms[c] > hop_max) hop_max = hop_rms[c];
        if (tail_rms[c] > tail_max) tail_max = tail_rms[c];
    }
    *out_hop_max  = hop_max;
    *out_tail_max = tail_max;
}

// Processes one 16 kHz STFT hop (512 samples) in Mode 3.
// `real_len` is the number of real samples [0..MICS_HOP] in the incoming hop
// (MICS_HOP during normal streaming, 1..MICS_HOP-1 on a final partial flush hop,
//  0 on pure zero-padding OLA flush hops).
static void live_step_hop(ore_mics_live * m, float out_hop_16k[MICS_HOP], int real_len, int is_flush) {
    const int K = m->channels;

    // 0. Check newly arrived Voice Lock marks & fast head-shift notice before applying aim
    if (!is_flush) {
        live_check_marks_and_fast_shift(m);
    }

    // 1. Immediate per-channel health, knock & fault detection strictly over `real_len` real samples.
    //    Exact digital silence in all channels (e.g. an app-inserted pause) freezes all channel
    //    health, aim weights, learned stats, and safety-net state so no time passes there.
    int hop_knock           = 0;
    int hop_digital_silence = 0;
    if (real_len > 0) {
        float hop_rms[ORE_MICS_MAX_CHANNELS]   = { 0 };
        float tail_rms[ORE_MICS_MAX_CHANNELS]  = { 0 };
        float clip_frac[ORE_MICS_MAX_CHANNELS] = { 0 };
        float hop_max = 0.0f, tail_max = 0.0f;
        live_measure_hop_channels(m, real_len, hop_rms, tail_rms, clip_frac, &hop_max, &tail_max);

        if (hop_max < 1e-7f && tail_max < 1e-7f) {
            hop_digital_silence = 1;
        } else {
            // Single-microphone case knock detector: where ONE non-clipping channel suddenly jumps
            // >= +12 dB (4.0x RMS over the hop, trailing half, or any 8 ms quarter) over its usual
            // distance (ratio) to microphone 0, exclude it from dead-channel thresholds, skip
            // learning from this hop & its overlapping STFT frames, and pass mic 0 on (live & look-back).
            // Sustained hard-clipping (clip_frac > 0.025) stays on the 2-mic clipped-channel fault path.
            int knock_mask = 0;
            int n_knock    = 0;
            if (hop_rms[0] >= 1e-7f) {
                const float r0  = hop_rms[0];
                const float tr0 = (real_len >= 48 && tail_rms[0] >= 1e-7f) ? tail_rms[0] : r0;
                for (int c = 1; c < K; ++c) {
                    if (clip_frac[c] > 0.025f) continue;
                    const float usual = mics_clampf(m->ch_rel_ema[c], 0.125f, 8.0f);
                    int         sp    = ((hop_rms[c] > 1e-4f) && (hop_rms[c] >= 4.0f * usual * r0))
                                        || ((real_len >= 48) && (tail_rms[c] > 1e-4f) && (tail_rms[c] >= 4.0f * usual * tr0));
                    if (!sp && real_len >= 128) {
                        const float * s0 = m->in_buf[0] + (MICS_FFT_N - MICS_HOP);
                        const float * sc = m->in_buf[c] + (MICS_FFT_N - MICS_HOP);
                        for (int q = 0; q + 128 <= real_len; q += 128) {
                            double sq0 = 0.0, sqc = 0.0;
                            for (int i = 0; i < 128; ++i) {
                                sq0 += (double) s0[q + i] * (double) s0[q + i];
                                sqc += (double) sc[q + i] * (double) sc[q + i];
                            }
                            const float qr0 = sqrtf((float) (sq0 * (1.0 / 128.0)));
                            const float qrc = sqrtf((float) (sqc * (1.0 / 128.0)));
                            if (qr0 >= 1e-7f && qrc > 1e-4f && qrc >= 4.0f * usual * qr0) {
                                sp = 1;
                                break;
                            }
                        }
                    }
                    if (sp) {
                        knock_mask |= (1 << c);
                        ++n_knock;
                    }
                }
            }
            if (n_knock == 1 && (K >= 3 || m->ch_rms_ema[0] <= 1e-6f || hop_rms[0] >= 0.05f * m->ch_rms_ema[0])) {
                hop_knock          = 1;
                m->knock_hold_hops = 4;  // cover this hop + 3 trailing overlapping 2048-pt Hann windows
                hop_max            = 0.0f;
                tail_max           = 0.0f;
                for (int c = 0; c < K; ++c) {
                    if (knock_mask & (1 << c)) continue;
                    if (hop_rms[c] > hop_max) hop_max = hop_rms[c];
                    if (tail_rms[c] > tail_max) tail_max = tail_rms[c];
                }
            }

            int any_clip_now[ORE_MICS_MAX_CHANNELS] = { 0 };
            for (int c = 0; c < K; ++c) {
                if (hop_knock && (knock_mask & (1 << c))) continue;
                any_clip_now[c] = (clip_frac[c] > 0.025f);
                if (!is_flush || real_len >= 64) {
                    m->ch_rms_ema[c]  = (m->frames_processed == 0) ? hop_rms[c] : (0.85f * m->ch_rms_ema[c] + 0.15f * hop_rms[c]);
                    m->ch_clip_ema[c] = (clip_frac[c] > m->ch_clip_ema[c]) ? (0.50f * m->ch_clip_ema[c] + 0.50f * clip_frac[c])
                                                                           : (0.78f * m->ch_clip_ema[c] + 0.22f * clip_frac[c]);
                }
            }

            float max_ema = 0.0f;
            for (int c = 0; c < K; ++c) {
                if (m->ch_rms_ema[c] > max_ema) max_ema = m->ch_rms_ema[c];
            }

            int new_mask = 0;
            for (int c = 0; c < K; ++c) {
                if (hop_knock && (knock_mask & (1 << c))) {
                    if (!m->ch_dead[c] && !m->ch_clipped[c]) new_mask |= (1 << c);
                    continue;
                }
                int is_dead = (hop_rms[c] < 1e-7f)
                              || (hop_max > 1e-3f && hop_rms[c] < 2e-3f * hop_max)
                              || (max_ema > 1e-4f && m->ch_rms_ema[c] < 1e-3f * max_ema);
                if (real_len >= 48 && tail_max > 1e-4f && tail_rms[c] < 2e-3f * tail_max) {
                    is_dead = 1;
                }
                const int is_clip = any_clip_now[c] || (m->ch_clip_ema[c] > 0.015f);
                m->ch_dead[c]     = is_dead;
                m->ch_clipped[c]  = is_clip;
                if (!is_dead && !is_clip) new_mask |= (1 << c);
            }
            // Preserve last_healthy_ref whenever all channels drop out (e.g. silence or flush fault)
            int new_ref = m->last_healthy_ref;
            if (new_mask != 0) {
                new_ref = 0;
                if (!(new_mask & 1)) {
                    for (int c = 1; c < K; ++c) {
                        if (new_mask & (1 << c)) { new_ref = c; break; }
                    }
                }
                m->last_healthy_ref = new_ref;
            }

            // Update usual per-channel RMS ratio relative to mic 0 on clean non-knock hops
            if (!hop_knock && m->knock_hold_hops == 0 && (!is_flush || real_len >= 64)
                && (new_mask & 1) && hop_rms[0] > 1e-5f) {
                const float alpha_r = (m->ch_rel_count < 8) ? 0.35f : 0.06f;
                for (int c = 1; c < K; ++c) {
                    if ((new_mask & (1 << c)) && hop_rms[c] > 1e-5f) {
                        const float ratio = mics_clampf(hop_rms[c] / hop_rms[0], 0.125f, 8.0f);
                        m->ch_rel_ema[c]  = (m->ch_rel_count == 0) ? ratio
                                            : ((1.0f - alpha_r) * m->ch_rel_ema[c] + alpha_r * ratio);
                    }
                }
                if (m->ch_rel_count < 1000) m->ch_rel_count += 1;
            }

            // Instant fault-safe re-projection: if a channel just died, clipped, or recovered,
            // immediately re-solve on the healthy subset from already-accumulated clean stats
            // (or prior / plain ref) and crossfade smoothly within 2 blocks — zero clicks,
            // zero clipped leakage, and exact distortionless reference to `new_ref`!
            if (!hop_knock && (new_mask != m->active_mask || new_ref != m->ref_channel)) {
                m->active_mask = new_mask;
                m->ref_channel = new_ref;
                if (m->have_live_aim && new_mask != 0) {
                    live_solve_aim(m, new_mask, new_ref, 0, 30.0f, m->w_cand_re, m->w_cand_im, NULL, NULL);
                } else if (m->using_prior && (m->has_prior || m->has_rtf_prior) && new_mask != 0) {
                    live_build_prior_aim(m, new_mask, new_ref, m->w_cand_re, m->w_cand_im);
                } else {
                    live_set_plain_ref_weights(K, new_ref, m->w_cand_re, m->w_cand_im);
                }
                live_begin_crossfade(m, m->w_cand_re, m->w_cand_im);
            }
        }
        // Archive raw hop AFTER health/knock check: knocked hops record mask=1, ref=0 so
        // look-back automatically passes mic 0 across all 4 overlapping Hann windows!
        const uint8_t rec_mask = hop_knock ? 1u : (uint8_t) m->active_mask;
        const uint8_t rec_ref  = hop_knock ? 0u : (uint8_t) m->ref_channel;
        if (!is_flush) {
            live_archive_raw_hop(m, m->frames_processed, MICS_HOP, rec_mask, rec_ref);
        } else {
            live_archive_raw_hop(m, m->raw_archived_hops, real_len, rec_mask, rec_ref);
        }
    }
    const int knock_active = (m->knock_hold_hops > 0);
    const int ref          = knock_active ? 0 : m->ref_channel;
    m->ref_pipe[3]         = (uint8_t) ref;

    // 2. Forward 2048-pt windowed real FFT for each channel
    float bin_re[MICS_BINS], bin_im[MICS_BINS];
    for (int c = 0; c < K; ++c) {
        const float * src = m->in_buf[c];
        const float * w   = m->fft.hann;
#if ORE_ARM64
        for (int i = 0; i < MICS_FFT_N; i += 4) {
            vst1q_f32(m->fft_win + i, vmulq_f32(vld1q_f32(src + i), vld1q_f32(w + i)));
        }
#else
        for (int i = 0; i < MICS_FFT_N; ++i) m->fft_win[i] = src[i] * w[i];
#endif
        mics_rfft2048(&m->fft, m->fft_win, bin_re, bin_im, m->fft_tmp_re, m->fft_tmp_im);
        for (int f = 0; f < MICS_BINS; ++f) {
            m->cur_z_re[f * K + c] = bin_re[f];
            m->cur_z_im[f * K + c] = bin_im[f];
        }
    }

    // 3. Advance smooth 2-block crossover (if active) and apply Y = sum_c conj(W_c) * Z_c
    if (m->xfade_step < LIVE_XFADE_BLOCKS) {
        m->xfade_step += 1;
        const float  beta  = (float) m->xfade_step / (float) LIVE_XFADE_BLOCKS;
        const float  om_b  = 1.0f - beta;
        const size_t total = (size_t) MICS_BINS * (size_t) K;
        if (m->xfade_step >= LIVE_XFADE_BLOCKS) {
            memcpy(m->w_cur_re, m->w_next_re, total * sizeof(float));
            memcpy(m->w_cur_im, m->w_next_im, total * sizeof(float));
        } else {
            for (size_t idx = 0; idx < total; ++idx) {
                m->w_cur_re[idx] = om_b * m->w_prev_re[idx] + beta * m->w_next_re[idx];
                m->w_cur_im[idx] = om_b * m->w_prev_im[idx] + beta * m->w_next_im[idx];
            }
        }
    }

    // Advance soft output-only safety bypass crossfade (2 hops = 64 ms)
    if (m->output_bypassed) {
        m->bypass_gain += 0.5f;
        if (m->bypass_gain > 1.0f) m->bypass_gain = 1.0f;
    } else if (m->bypass_gain > 0.0f) {
        m->bypass_gain -= 0.5f;
        if (m->bypass_gain < 0.0f) m->bypass_gain = 0.0f;
    }

    double hi_y_e = 0.0, hi_r_e = 0.0;
    double sp_y_e = 0.0, sp_r_e = 0.0;
    int    nonfinite_y = 0;
    if (K == 3) {
        for (int f = 0; f < MICS_BINS; ++f) {
            const int   b  = f * 3;
            const float yr = (m->w_cur_re[b + 0] * m->cur_z_re[b + 0] + m->w_cur_im[b + 0] * m->cur_z_im[b + 0])
                           + (m->w_cur_re[b + 1] * m->cur_z_re[b + 1] + m->w_cur_im[b + 1] * m->cur_z_im[b + 1])
                           + (m->w_cur_re[b + 2] * m->cur_z_re[b + 2] + m->w_cur_im[b + 2] * m->cur_z_im[b + 2]);
            const float yi = (m->w_cur_re[b + 0] * m->cur_z_im[b + 0] - m->w_cur_im[b + 0] * m->cur_z_re[b + 0])
                           + (m->w_cur_re[b + 1] * m->cur_z_im[b + 1] - m->w_cur_im[b + 1] * m->cur_z_re[b + 1])
                           + (m->w_cur_re[b + 2] * m->cur_z_im[b + 2] - m->w_cur_im[b + 2] * m->cur_z_re[b + 2]);
            if (!mics_isfinite(yr) || !mics_isfinite(yi)) nonfinite_y = 1;
            m->y_re[f] = yr;
            m->y_im[f] = yi;
            if (f >= 16 && f <= 640) {
                const float yp = yr * yr + yi * yi;
                const float rr = m->cur_z_re[b + ref], ri = m->cur_z_im[b + ref];
                const float rp = rr * rr + ri * ri;
                hi_r_e += (double) rp;
                if (f >= 32 && f <= 448) {
                    sp_y_e += (double) yp;
                    sp_r_e += (double) rp;
                }
            }
        }
    } else {
        for (int f = 0; f < MICS_BINS; ++f) {
            const int b  = f * K;
            float     yr = 0.0f, yi = 0.0f;
            for (int c = 0; c < K; ++c) {
                const float wr = m->w_cur_re[b + c], wi = m->w_cur_im[b + c];
                const float zr = m->cur_z_re[b + c], zi = m->cur_z_im[b + c];
                yr += wr * zr + wi * zi;
                yi += wr * zi - wi * zr;
            }
            if (!mics_isfinite(yr) || !mics_isfinite(yi)) nonfinite_y = 1;
            m->y_re[f] = yr;
            m->y_im[f] = yi;
            if (f >= 16 && f <= 640) {
                const float yp = yr * yr + yi * yi;
                const float rr = m->cur_z_re[b + ref], ri = m->cur_z_im[b + ref];
                const float rp = rr * rr + ri * ri;
                hi_r_e += (double) rp;
                if (f >= 32 && f <= 448) {
                    sp_y_e += (double) yp;
                    sp_r_e += (double) rp;
                }
            }
        }
    }

    // Measure harmonic-peak preservation strictly on the learned aim `m->y_re/im`
    // BEFORE blending with soft output bypass `bypass_gain`, so the safety net can
    // continue monitoring whether the learned aim itself has recovered!
    const float bb_ratio = (sp_r_e > 1e-12) ? (float) (sp_y_e / sp_r_e) : 1.0f;
    const float mean_rp  = (float) (sp_r_e / 417.0);
    const float peak_thr = 2.0f * mean_rp;
    int         n_peaks  = 0;
    int         n_ok3    = 0;
    if (sp_r_e > 1e-12 && !nonfinite_y) {
        for (int f = 32; f <= 448; ++f) {
            const float rr = m->cur_z_re[f * K + ref], ri = m->cur_z_im[f * K + ref];
            const float rp = rr * rr + ri * ri;
            if (rp > peak_thr && rp > 1e-12f) {
                ++n_peaks;
                const float yp = m->y_re[f] * m->y_re[f] + m->y_im[f] * m->y_im[f];
                if (yp >= 0.5012f * rp) ++n_ok3;
            }
        }
    }
    const float peak_ok_frac = (n_peaks > 0) ? ((float) n_ok3 / (float) n_peaks)
                                             : ((bb_ratio >= 0.5012f) ? 1.0f : 0.0f);

    // Apply single-mic knock bypass (pass mic 0 directly), soft output bypass blend,
    // and hard +3 dB per-hop cap over reference mic before IFFT & 48 kHz high-band tracker.
    if (knock_active && !nonfinite_y) {
        for (int f = 0; f < MICS_BINS; ++f) {
            m->y_re[f] = m->cur_z_re[f * K + 0];
            m->y_im[f] = m->cur_z_im[f * K + 0];
        }
    } else if (!nonfinite_y) {
        if (m->bypass_gain > 0.0f) {
            const float bg   = m->bypass_gain;
            const float om_g = 1.0f - bg;
            for (int f = 0; f < MICS_BINS; ++f) {
                const float rr = m->cur_z_re[f * K + ref];
                const float ri = m->cur_z_im[f * K + ref];
                m->y_re[f]     = om_g * m->y_re[f] + bg * rr;
                m->y_im[f]     = om_g * m->y_im[f] + bg * ri;
            }
        }
        live_cap_hop_output_3db(m->y_re, m->y_im, m->cur_z_re + ref, m->cur_z_im + ref, K);
    }
    if (!nonfinite_y) {
        for (int f = 16; f <= 640; ++f) {
            hi_y_e += (double) (m->y_re[f] * m->y_re[f] + m->y_im[f] * m->y_im[f]);
        }
    }
    if (hi_r_e > 1e-12 && !nonfinite_y) {
        const float g_hi  = mics_clampf(sqrtf((float) (hi_y_e / (hi_r_e + 1e-12))), 0.15f, 1.0f);
        m->hi_gain_q[0]   = m->hi_gain_q[1];
        m->hi_gain_q[1]   = m->hi_gain_q[2];
        m->hi_gain_q[2]   = g_hi;
        m->hi_gain_smooth = 0.45f * m->hi_gain_smooth + 0.55f * m->hi_gain_q[0];
    }

    // 4. Inverse 2048-pt real FFT + Hann synthesis + COLA (2/3) overlap-add
    //    If any numerical fault occurred (especially while flushing), substitute the
    //    exact time-aligned last healthy reference samples directly from in_buf!
    if (!nonfinite_y) {
        mics_irfft2048(&m->fft, m->y_re, m->y_im, m->fft_win, m->fft_tmp_re, m->fft_tmp_im);
        const float   cola_inv = 2.0f / 3.0f;
        const float * w        = m->fft.hann;
#if ORE_ARM64
        const float32x4_t vc = vdupq_n_f32(cola_inv);
        for (int i = 0; i < MICS_FFT_N; i += 4) {
            float32x4_t s = vmulq_f32(vmulq_f32(vld1q_f32(m->fft_win + i), vld1q_f32(w + i)), vc);
            vst1q_f32(m->ola_buf + i, vaddq_f32(vld1q_f32(m->ola_buf + i), s));
        }
#else
        for (int i = 0; i < MICS_FFT_N; ++i) {
            m->ola_buf[i] += m->fft_win[i] * w[i] * cola_inv;
        }
#endif
        memcpy(out_hop_16k, m->ola_buf, sizeof(float) * MICS_HOP);
        for (int i = 0; i < MICS_HOP; ++i) {
            if (!mics_isfinite(out_hop_16k[i])) { nonfinite_y = 1; break; }
        }
        if (!nonfinite_y) {
            const int cap_ref = (m->ref_pipe[0] < (uint8_t) K) ? (int) m->ref_pipe[0] : 0;
            live_cap_time_hop_3db(out_hop_16k, m->in_buf[cap_ref], MICS_HOP);
        }
        memmove(m->ola_buf, m->ola_buf + MICS_HOP, sizeof(float) * (MICS_FFT_N - MICS_HOP));
        memset(m->ola_buf + (MICS_FFT_N - MICS_HOP), 0, sizeof(float) * MICS_HOP);
    }
    if (nonfinite_y) {
        const int h_ref = (m->last_healthy_ref >= 0 && m->last_healthy_ref < K) ? m->last_healthy_ref : 0;
        for (int i = 0; i < MICS_HOP; ++i) out_hop_16k[i] = mics_sanitize(m->in_buf[h_ref][i]);
        memset(m->ola_buf, 0, sizeof(m->ola_buf));
        live_set_plain_ref_weights(K, h_ref, m->w_cur_re, m->w_cur_im);
        memcpy(m->w_prev_re, m->w_cur_re, (size_t) MICS_BINS * (size_t) K * sizeof(float));
        memcpy(m->w_prev_im, m->w_cur_im, (size_t) MICS_BINS * (size_t) K * sizeof(float));
        __atomic_add_fetch(&m->w_seq, 1u, __ATOMIC_ACQ_REL);
        memcpy(m->w_next_re, m->w_cur_re, (size_t) MICS_BINS * (size_t) K * sizeof(float));
        memcpy(m->w_next_im, m->w_cur_im, (size_t) MICS_BINS * (size_t) K * sizeof(float));
        __atomic_add_fetch(&m->w_seq, 1u, __ATOMIC_RELEASE);
        m->xfade_step      = LIVE_XFADE_BLOCKS;
        m->aim_is_nonref   = 0;
        m->output_bypassed = 0;
        m->bypass_gain     = 0.0f;
    }

    for (int c = 0; c < K; ++c) {
        memmove(m->in_buf[c], m->in_buf[c] + MICS_HOP, sizeof(float) * (MICS_FFT_N - MICS_HOP));
    }
    m->ref_pipe[0] = m->ref_pipe[1];
    m->ref_pipe[1] = m->ref_pipe[2];
    m->ref_pipe[2] = m->ref_pipe[3];

    // 5. Record frame into fixed ring, evaluate continuous safety net & run scheduled re-aim
    if (!is_flush) {
        const int    fidx   = m->frames_processed;
        const int    slot   = fidx % m->ring_cap;
        const size_t stride = (size_t) MICS_BINS * (size_t) K;
        memcpy(m->ring_z_re + (size_t) slot * stride, m->cur_z_re, stride * sizeof(float));
        memcpy(m->ring_z_im + (size_t) slot * stride, m->cur_z_im, stride * sizeof(float));
        m->ring_frame_idx[slot] = fidx;
        m->ring_mask[slot]      = knock_active ? 0u : (uint8_t) m->active_mask;
        m->ring_vl_mark[slot]   = -1.0f;
        m->ring_vl_voiced[slot] = 0;
        if (m->used_voice_lock && m->mark_q_count > 0) {
            const int64_t center = (fidx > 1) ? ((int64_t) (fidx - 1) * MICS_HOP) : 0;
            for (int qi = 0; qi < m->mark_q_count; ++qi) {
                const int idx = (m->mark_q_head - 1 - qi + LIVE_MARK_Q_CAP) % LIVE_MARK_Q_CAP;
                if (center >= m->mark_q[idx].start_16k && center < m->mark_q[idx].end_16k) {
                    m->ring_vl_mark[slot]   = m->mark_q[idx].prob;
                    m->ring_vl_voiced[slot] = m->mark_q[idx].voiced;
                    break;
                }
            }
        }

        m->ring_sp_e[slot]       = hop_digital_silence ? 0.0f : (float) sp_r_e;
        m->ring_y_e[slot]        = (float) sp_y_e;
        m->ring_ref_e[slot]      = (float) sp_r_e;
        m->ring_p75_ratio[slot]  = peak_ok_frac;
        m->ring_aim_active[slot] = (uint8_t) ((!knock_active && !hop_digital_silence && m->aim_is_nonref) ? 1 : 0);
        if (!hop_digital_silence) live_hist_add(m, (float) sp_r_e);

        if (!m->used_voice_lock) {
            int ca = -1, cb = -1;
            for (int c = 0; c < K; ++c) {
                if (m->active_mask & (1 << c)) {
                    if (ca < 0) ca = c;
                    cb = c;
                }
            }
            if (ca >= 0 && cb > ca && sp_r_e > 1e-11) {
                m->ring_gcc_peak[slot] = compute_gcc_phat(m->cur_z_re, m->cur_z_im, K, ca, cb, &m->ring_gcc_tau[slot]);
            } else {
                m->ring_gcc_peak[slot] = 0.0f;
                m->ring_gcc_tau[slot]  = 0.0f;
            }
        } else {
            m->ring_gcc_peak[slot] = 0.0f;
            m->ring_gcc_tau[slot]  = 0.0f;
        }

        // Continuous safety net: compare joined sound vs reference microphone on owner-likely blocks
        if (knock_active || hop_digital_silence) {
            // Do not learn from or advance safety-net state during case-knock or digital-silence hops
        } else if (m->safety_cooldown_hops > 0) {
            m->safety_cooldown_hops -= 1;
        } else if (m->aim_is_nonref) {
            const float   nf             = live_hist_percentile(m, m->energy_hist_total < 48u ? 0.14f : 0.20f) + 1e-12f;
            const int     acoustic_voiced = (sp_r_e > 1e-6)
                                            && (m->energy_hist_total < 24u || (float) sp_r_e > 1.35f * nf);
            const int64_t hop_end_16k    = (int64_t) (fidx + 1) * MICS_HOP;
            const int64_t mark_age_16k   = (m->last_vl_mark_end_16k >= 0)
                                           ? (hop_end_16k - m->last_vl_mark_end_16k)
                                           : hop_end_16k;
            const int64_t since_push_16k = (m->last_vl_push_16k >= 0)
                                           ? (hop_end_16k - m->last_vl_push_16k)
                                           : hop_end_16k;
            int reset_now = 0;

            // (A) Stale Voice Lock marks (> 1.5 s both behind audio AND since last mark push)
            //     while the aim still pushes sound down. Checking since_push_16k avoids false
            //     resets when healthy 1 s Voice Lock requests take 0.5..0.6 s on an 8 s window.
            if (m->used_voice_lock && mark_age_16k > 24000 && since_push_16k > 24000) {
                if (sp_r_e > 1e-6 && bb_ratio < 0.85f) {
                    m->safety_stale_hops += 1;
                    if (m->safety_stale_hops >= 2) {
                        live_safety_reset_to_ref(m, fidx + 1, 1);
                        reset_now = 1;
                    }
                }
            } else {
                m->safety_stale_hops = 0;
            }

            // (B) Owner-likely speech safety net:
            //     - First ~5 s (and 5 s after any turn/reset): full net (-3 dB & <14% peaks).
            //     - Once aim stands (>= 5 s, mature owner+room stats): net turns off for normal
            //       speech (matching full room quieting!), keeping only catastrophic null (-6 dB
            //       & <8% peaks) and excessive boost (> +2.5 dB) guards, which re-arm the net!
            //     - Under Voice Lock, never blame MVDR for suppressing a pause/stranger during
            //       normal <= 0.6 s mark lag (time-aligned marks_dirty checks those hops cleanly).
            if (!reset_now) {
                const int standing = live_aim_stands(m);
                if (standing && m->output_bypassed) {
                    m->output_bypassed       = 0;
                    m->consecutive_bypasses  = 0;
                    m->bypass_still_bad_hops = 0;
                }
                int owner_likely = 0;
                if (m->used_voice_lock) {
                    const float mk = m->ring_vl_mark[slot];
                    if (mk >= 0.0f) {
                        owner_likely = (mk >= 0.45f) && (sp_r_e > 1e-6)
                                       && (m->ring_vl_voiced[slot] != 1);
                    } else if (mark_age_16k > 9600) {
                        // Marks lagged > 0.6 s or missing: rely on voiced activity
                        owner_likely = acoustic_voiced;
                    }
                } else {
                    // Blind mode: protect coherent near-field front-cone speech; never trip on
                    // diffuse noise, off-axis strangers, or colliding opposite-side interferers!
                    const float gp        = m->ring_gcc_peak[slot];
                    const float tau       = m->ring_gcc_tau[slot];
                    const float front_lim = (m->max_seen_tau > 0.00009f)
                        ? mics_clampf(0.55f * m->max_seen_tau, 0.000075f, 0.00028f)
                        : 0.00014f;
                    owner_likely = acoustic_voiced && (gp >= 0.18f) && (fabsf(tau) <= front_lim);
                }

                const float under_bb = standing ? 0.2512f : 0.5012f;  // -6.0 dB when standing, -3.0 dB early/post-turn
                const float under_pk = standing ? 0.08f   : 0.14f;

                if (m->output_bypassed) {
                    // While live output is softly bypassed to reference mic, keep watching the
                    // learned aim `y_aim`: auto-resume if it looks cleanly healthy again, or
                    // promote to hard stats reset if `y_aim` stays persistently bad (> 0.25 s).
                    if (owner_likely) {
                        if (bb_ratio >= 0.62f && bb_ratio <= 1.45f && peak_ok_frac >= 0.24f) {
                            m->bypass_healthy_hops  += 1;
                            m->bypass_still_bad_hops = 0;
                            if (m->bypass_healthy_hops >= 4 && mark_age_16k <= 24000) {
                                m->output_bypassed      = 0;
                                m->bypass_healthy_hops  = 0;
                                m->consecutive_bypasses = 0;
                            }
                        } else if ((bb_ratio < under_bb && peak_ok_frac < under_pk) || bb_ratio > 1.778f) {
                            m->bypass_healthy_hops   = 0;
                            m->bypass_still_bad_hops += 1;
                            if (m->bypass_still_bad_hops >= 8) {
                                live_safety_reset_to_ref(m, fidx - 8, 0);
                            }
                        }
                    }
                } else {
                    if (owner_likely) {
                        if (bb_ratio < under_bb && peak_ok_frac < under_pk) {
                            m->safety_under_hops   += 1;
                            m->bypass_healthy_hops  = 0;
                        } else if (bb_ratio >= 0.6310f || peak_ok_frac >= 0.24f) {
                            m->safety_under_hops = 0;
                            if (m->consecutive_bypasses > 0) {
                                m->bypass_healthy_hops += 1;
                                if (m->bypass_healthy_hops >= 8) {
                                    m->consecutive_bypasses = 0;
                                    m->bypass_healthy_hops  = 0;
                                }
                            }
                        } else if (m->safety_under_hops > 0) {
                            m->safety_under_hops -= 1;
                        }

                        if (bb_ratio > 1.778f) {
                            m->safety_boost_hops += 1;
                        } else if (bb_ratio <= 1.412f) {
                            m->safety_boost_hops = 0;
                        }
                    } else {
                        if (m->used_voice_lock && m->ring_vl_mark[slot] >= 0.0f && m->ring_vl_mark[slot] < 0.30f) {
                            m->safety_under_hops = 0;
                            m->safety_boost_hops = 0;
                        } else {
                            if (m->safety_under_hops > 0 && sp_r_e > 1e-6
                                && (bb_ratio >= 0.6310f || peak_ok_frac >= 0.24f)) {
                                m->safety_under_hops -= 1;
                            }
                            if (m->safety_boost_hops > 0 && sp_r_e > 1e-6 && bb_ratio <= 1.412f) {
                                m->safety_boost_hops -= 1;
                            }
                        }
                    }

                    if (m->safety_under_hops >= 5) {
                        if (standing) m->aim_stand_frame = fidx;
                        live_safety_trigger(m, fidx - 5);
                    } else if (m->safety_boost_hops >= 5) {
                        if (standing) m->aim_stand_frame = fidx;
                        live_safety_trigger(m, fidx - 5);
                    }
                }
            }
        } else {
            m->safety_under_hops = 0;
            m->safety_boost_hops = 0;
            m->safety_stale_hops = 0;
        }

        m->frames_processed += 1;
        if (m->frames_processed >= m->next_update_frame) {
            live_scheduled_update(m);
            m->next_update_frame += m->aim_frames;
        }
    }
    if (m->knock_hold_hops > 0) m->knock_hold_hops -= 1;
}

ORE_INLINE void live_emit_48k_triplet(
    ore_mics_live * m, float s16, float * out_48k, int cap_48k, int * w48) {
    const int B = MICS_FIR_TAPS / 3;
    memmove(m->int_hist + 1, m->int_hist, (size_t) (B - 1) * sizeof(float));
    m->int_hist[0] = s16;
    for (int ph = 0; ph < 3; ++ph) {
        float         lo = 0.0f;
        const float * h  = m->fir3.h_int[ph];
        for (int k = 0; k < B; ++k) lo += h[k] * m->int_hist[k];
        const float hp = m->hp_ring[m->hp_ring_pos];
        if (out_48k && *w48 < cap_48k) {
            out_48k[*w48] = lo + m->hi_gain_smooth * hp;
            *w48 += 1;
        }
        m->hp_ring_pos = (m->hp_ring_pos + 1 == LIVE_HP_RING_LEN) ? 0 : (m->hp_ring_pos + 1);
    }
}

static int live_push_48k_frame(
    ore_mics_live * m, const float sample_k[ORE_MICS_MAX_CHANNELS],
    float out_16k_k[ORE_MICS_MAX_CHANNELS], int emit_hp) {
    const int K = m->channels;
    for (int c = 0; c < K; ++c) {
        memmove(m->dec_hist[c] + 1, m->dec_hist[c], (MICS_FIR_TAPS - 1) * sizeof(float));
        m->dec_hist[c][0] = sample_k[c];
    }
    if (m->want_48k_out) {
        const float ref_s = sample_k[m->ref_channel];
        memmove(m->ref_48_hist + 1, m->ref_48_hist, (MICS_FIR_TAPS - 1) * sizeof(float));
        m->ref_48_hist[0]                    = ref_s;
        m->ref_48_delay[m->ref_48_delay_pos] = ref_s;
        m->ref_48_delay_pos                  = (m->ref_48_delay_pos + 1) % (MICS_FIR_HALF * 2 + 1);
    }
    m->dec_phase += 1;
    if (m->dec_phase < 3) return 0;
    m->dec_phase = 0;

    const float * h = m->fir3.h_dec;
    for (int c = 0; c < K; ++c) {
        float         acc = 0.0f;
        const float * x   = m->dec_hist[c];
#if ORE_ARM64
        float32x4_t v0 = vdupq_n_f32(0.0f), v1 = vdupq_n_f32(0.0f);
        for (int k = 0; k < 40; k += 8) {
            v0 = vfmaq_f32(v0, vld1q_f32(h + k), vld1q_f32(x + k));
            v1 = vfmaq_f32(v1, vld1q_f32(h + k + 4), vld1q_f32(x + k + 4));
        }
        acc = vaddvq_f32(vaddq_f32(v0, v1));
        for (int k = 40; k < MICS_FIR_TAPS; ++k) acc += h[k] * x[k];
#else
        for (int k = 0; k < MICS_FIR_TAPS; ++k) acc += h[k] * x[k];
#endif
        out_16k_k[c] = acc;
    }

    if (m->want_48k_out) {
        const int B = MICS_FIR_TAPS / 3;
        memmove(m->ref_lp_hist + 1, m->ref_lp_hist, (size_t) (B - 1) * sizeof(float));
        m->ref_lp_hist[0] = out_16k_k[m->ref_channel];
        if (emit_hp) {
            const int dlen = MICS_FIR_HALF * 2 + 1;
            for (int ph = 0; ph < 3; ++ph) {
                float         lp = 0.0f;
                const float * hi = m->fir3.h_int[ph];
                for (int k = 0; k < B; ++k) lp += hi[k] * m->ref_lp_hist[k];
                // Exact chronological match to `lp` (delay 44 - ph relative to current sample `3m + 2`)
                const int back = (MICS_FIR_HALF * 2) - ph;
                int       idx  = m->ref_48_delay_pos - 1 - back;
                while (idx < 0) idx += dlen;
                const float hp   = m->ref_48_delay[idx % dlen] - lp;
                const int   wpos = (m->hp_ring_pos + MICS_D48_STFT + (m->in_fill * 3 + ph)) % LIVE_HP_RING_LEN;
                m->hp_ring[wpos] = hp;
            }
        }
    }
    return 1;
}

static ore_status live_process_common(
    ore_mics_live * m, const float * in_interleaved, const float * const * in_planar, int n_frames,
    float * out_16k, int cap_16k, int * out_n_16k,
    float * out_48k, int cap_48k, int * out_n_48k) {
    if (out_n_16k) *out_n_16k = 0;
    if (out_n_48k) *out_n_48k = 0;
    if (!m || n_frames < 0) return ORE_ERR_INVALID;
    if (n_frames == 0) return ORE_OK;
    if (!in_interleaved && !in_planar) return ORE_ERR_INVALID;
    if (!out_16k || cap_16k < 0) return ORE_ERR_INVALID;

    const int K   = m->channels;
    int       w16 = 0;
    int       w48 = 0;
    float     hop_out[MICS_HOP];

    for (int i = 0; i < n_frames; ++i) {
        float s_in[ORE_MICS_MAX_CHANNELS];
        if (in_interleaved) {
            for (int c = 0; c < K; ++c) s_in[c] = mics_sanitize(in_interleaved[(size_t) i * (size_t) K + (size_t) c]);
        } else {
            for (int c = 0; c < K; ++c) s_in[c] = mics_sanitize(in_planar[c][i]);
        }

        float s16[ORE_MICS_MAX_CHANNELS];
        if (m->sample_rate == 48000) {
            if (!live_push_48k_frame(m, s_in, s16, m->dec_skip_rem == 0)) continue;
            m->dec_total_16k += 1;
            if (m->dec_skip_rem > 0) {
                m->dec_skip_rem -= 1;
                continue;
            }
        } else {
            for (int c = 0; c < K; ++c) s16[c] = s_in[c];
        }

        const int pos = (MICS_FFT_N - MICS_HOP) + m->in_fill;
        for (int c = 0; c < K; ++c) m->in_buf[c][pos] = s16[c];
        m->in_fill += 1;
        m->samples_in_16k += 1;

        if (m->in_fill == MICS_HOP) {
            m->in_fill = 0;
            live_step_hop(m, hop_out, MICS_HOP, 0);
            const int copy = ORE_MIN(MICS_HOP, cap_16k - w16);
            if (copy > 0) {
                memcpy(out_16k + w16, hop_out, (size_t) copy * sizeof(float));
                w16 += copy;
            }
            if (m->want_48k_out && out_48k) {
                for (int j = 0; j < MICS_HOP; ++j) {
                    live_emit_48k_triplet(m, hop_out[j], out_48k, cap_48k, &w48);
                }
            }
        }
    }

    if (out_n_16k) *out_n_16k = w16;
    if (out_n_48k) *out_n_48k = w48;
    return ORE_OK;
}

ore_status ore_mics_live_process_interleaved(
    ore_mics_live * m, const float * in_interleaved, int n_frames,
    float * out_16k, int cap_16k, int * out_n_16k,
    float * out_48k, int cap_48k, int * out_n_48k) {
    return live_process_common(m, in_interleaved, NULL, n_frames,
                               out_16k, cap_16k, out_n_16k, out_48k, cap_48k, out_n_48k);
}

ore_status ore_mics_live_process_planar(
    ore_mics_live * m, const float * const * in_planar, int n_frames,
    float * out_16k, int cap_16k, int * out_n_16k,
    float * out_48k, int cap_48k, int * out_n_48k) {
    return live_process_common(m, NULL, in_planar, n_frames,
                               out_16k, cap_16k, out_n_16k, out_48k, cap_48k, out_n_48k);
}

ore_status ore_mics_live_flush(
    ore_mics_live * m, float * out_16k, int cap_16k, int * out_n_16k,
    float * out_48k, int cap_48k, int * out_n_48k) {
    if (out_n_16k) *out_n_16k = 0;
    if (out_n_48k) *out_n_48k = 0;
    if (!m || !out_16k || cap_16k < 0) return ORE_ERR_INVALID;

    const int K = m->channels;
    float     zeros[ORE_MICS_MAX_CHANNELS] = { 0 };
    int       w16 = 0, w48 = 0;
    float     hop_out[MICS_HOP];

    // 1. At 48 kHz, drain the 45-tap FIR filter's 0.46 ms (7-sample @ 16 kHz) delay
    //    into `in_buf` using the real filtered samples (never discarding them as zeros!).
    if (m->sample_rate == 48000 && m->dec_total_16k > m->samples_in_16k) {
        while (m->samples_in_16k < m->dec_total_16k) {
            float s16[ORE_MICS_MAX_CHANNELS] = { 0 };
            if (!live_push_48k_frame(m, zeros, s16, m->dec_skip_rem == 0)) continue;
            if (m->dec_skip_rem > 0) {
                m->dec_skip_rem -= 1;
                continue;
            }
            const int pos = (MICS_FFT_N - MICS_HOP) + m->in_fill;
            for (int c = 0; c < K; ++c) m->in_buf[c][pos] = s16[c];
            m->in_fill += 1;
            m->samples_in_16k += 1;
            if (m->in_fill == MICS_HOP) {
                m->in_fill = 0;
                live_step_hop(m, hop_out, MICS_HOP, 1);
                const int copy = ORE_MIN(MICS_HOP, cap_16k - w16);
                if (copy > 0) {
                    memcpy(out_16k + w16, hop_out, (size_t) copy * sizeof(float));
                    w16 += copy;
                }
                if (m->want_48k_out && out_48k) {
                    for (int j = 0; j < MICS_HOP; ++j) {
                        live_emit_48k_triplet(m, hop_out[j], out_48k, cap_48k, &w48);
                    }
                }
            }
        }
    }

    // 2. Drain any final partial hop (checking health strictly on its `rem_in` real samples!)
    //    followed by the 3 pure zero-padding OLA tail hops (1536 samples = 96 ms).
    const int rem_in   = m->in_fill;
    const int tail_16k = (MICS_FFT_N - MICS_HOP) + (rem_in > 0 ? (MICS_HOP - rem_in) : 0);
    int       part_rem = rem_in;
    for (int step = 0; step < tail_16k; ++step) {
        if (m->sample_rate == 48000) {
            float s16[ORE_MICS_MAX_CHANNELS] = { 0 };
            while (!live_push_48k_frame(m, zeros, s16, 1)) {}
        }
        const int pos = (MICS_FFT_N - MICS_HOP) + m->in_fill;
        for (int c = 0; c < K; ++c) m->in_buf[c][pos] = 0.0f;
        m->in_fill += 1;
        if (m->in_fill == MICS_HOP) {
            m->in_fill = 0;
            live_step_hop(m, hop_out, part_rem, 1);
            part_rem = 0;
            const int copy = ORE_MIN(MICS_HOP, cap_16k - w16);
            if (copy > 0) {
                memcpy(out_16k + w16, hop_out, (size_t) copy * sizeof(float));
                w16 += copy;
            }
            if (m->want_48k_out && out_48k) {
                for (int j = 0; j < MICS_HOP; ++j) {
                    live_emit_48k_triplet(m, hop_out[j], out_48k, cap_48k, &w48);
                }
            }
        }
    }
    if (out_n_16k) *out_n_16k = w16;
    if (out_n_48k) *out_n_48k = w48;
    return ORE_OK;
}

static ore_status live_push_mark_ex(
    ore_mics_live * m, int64_t start_sample_16k, int64_t end_sample_16k, float owner_prob, uint8_t voiced) {
    if (!m || end_sample_16k <= start_sample_16k || !mics_isfinite(owner_prob)) return ORE_ERR_INVALID;
    const float p = mics_clampf(owner_prob, 0.002f, 0.998f);

    // First Voice Lock mark in this take: clear any blind statistics so an early
    // off-axis speaker cannot pollute supervised stats, and rewind commit cursor
    // to replay all still-buffered ring frames with real Voice Lock marks.
    if (!m->used_voice_lock) {
        m->used_voice_lock    = 1;
        m->owner_frames_total = 0.0f;
        m->safety_under_hops  = 0;
        m->safety_boost_hops  = 0;
        m->safety_stale_hops  = 0;
        if (m->stats_committed_frame > 0) {
            live_clear_all_stats(m);
            if (m->has_rtf_prior) m->prior_seeded = 1;
            else if (m->has_prior) live_seed_b0_from_prior(m);
            int oldest = m->frames_processed - m->ring_cap;
            if (oldest < 0) oldest = 0;
            m->stats_committed_frame = oldest;
            m->have_live_aim         = 0;
            m->aim_certainty         = m->has_rtf_prior ? 0.20f : (m->has_prior ? (0.18f * mics_clampf(m->prior.confidence, 0.2f, 1.0f)) : 0.0f);
            // Never let a discarded blind aim keep suppressing the owner while supervised stats warm up!
            if (m->aim_is_nonref) {
                if (m->has_rtf_prior || m->has_prior) {
                    live_build_prior_aim(m, m->active_mask, m->ref_channel, m->w_cand_re, m->w_cand_im);
                    m->using_prior = 1;
                } else {
                    live_set_plain_ref_weights(m->channels, m->ref_channel, m->w_cand_re, m->w_cand_im);
                    m->using_prior = 0;
                }
                live_begin_crossfade(m, m->w_cand_re, m->w_cand_im);
            }
        }
    }

    if (end_sample_16k >= m->last_vl_mark_end_16k) {
        m->last_vl_mark_end_16k = end_sample_16k;
        m->last_vl_mark_prob    = p;
    }
    m->last_vl_push_16k = m->samples_in_16k;
    m->marks_dirty = 1;

    // Record mark in circular queue so zero-lag or pre-pushed marks match upcoming hops
    m->mark_q[m->mark_q_head].start_16k = start_sample_16k;
    m->mark_q[m->mark_q_head].end_16k   = end_sample_16k;
    m->mark_q[m->mark_q_head].prob      = p;
    m->mark_q[m->mark_q_head].voiced    = voiced;
    m->mark_q_head                      = (m->mark_q_head + 1) % LIVE_MARK_Q_CAP;
    if (m->mark_q_count < LIVE_MARK_Q_CAP) m->mark_q_count += 1;

    // Match STFT frames whose exact Hann-window acoustic center `(fidx - 1) * H`
    // falls within `[start_sample_16k, end_sample_16k)` (aligned with offline STFT!).
    int oldest = m->frames_processed - m->ring_cap;
    if (oldest < 0) oldest = 0;
    for (int fidx = oldest; fidx < m->frames_processed; ++fidx) {
        const int slot = fidx % m->ring_cap;
        if (m->ring_frame_idx[slot] != fidx) continue;
        const int64_t center = (fidx > 1) ? ((int64_t) (fidx - 1) * MICS_HOP) : 0;
        if (center >= start_sample_16k && center < end_sample_16k) {
            m->ring_vl_mark[slot]   = p;
            m->ring_vl_voiced[slot] = voiced;
        }
    }
    return ORE_OK;
}

ore_status ore_mics_live_push_mark(
    ore_mics_live * m, int64_t start_sample_16k, int64_t end_sample_16k, float owner_prob) {
    const uint8_t voiced = (mics_isfinite(owner_prob) && owner_prob > 0.35f) ? 2u : 0u;
    return live_push_mark_ex(m, start_sample_16k, end_sample_16k, owner_prob, voiced);
}

ore_status ore_mics_live_push_fddt(ore_mics_live * m, int first_step, const float * fddt_4xT, int n_steps) {
    if (!m || first_step < 0 || n_steps < 0 || (!fddt_4xT && n_steps > 0)) return ORE_ERR_INVALID;
    for (int s = 0; s < n_steps; ++s) {
        const float * row    = fddt_4xT + (size_t) s * 4u;
        const float   p      = ore_mics_mark_from_fddt_row(row[0], row[1], row[2], row[3]);
        const uint8_t voiced = (mics_isfinite(row[3]) && row[3] > 0.0f) ? 2u : 1u;
        const int64_t a      = (int64_t) (first_step + s) * 1280;
        const int64_t b      = a + 1280;
        live_push_mark_ex(m, a, b, p, voiced);
    }
    return ORE_OK;
}

// Extracts 16-band RTF + direct-path GCC-PHAT TDOA + gain ratios from Phi_ss_acc3.
// Using GCC-PHAT on Phi_ss[0, c] recovers the true direct-path TDOA (~0..300 us)
// cleanly even in strong reverb (avoiding reverberant phase-slope bias).
static int live_export_prior_from_phi_ss3(
    const herm3_t * phi_ss, const float * w_sum_s, float owner_frames, ore_mics_prior * inout_prior) {
    if (!inout_prior || owner_frames < 8.0f) return 0;

    float  tdoa[ORE_MICS_MAX_CHANNELS] = { 0 };
    float  gain[ORE_MICS_MAX_CHANNELS] = { 1.0f, 1.0f, 1.0f, 1.0f };
    double p0_tot = 0.0, p1_tot = 0.0, p2_tot = 0.0;
    for (int f = 38; f <= 320; ++f) {
        if (w_sum_s[f] < 1.0f) continue;
        p0_tot += (double) phi_ss[f].d0;
        p1_tot += (double) phi_ss[f].d1;
        p2_tot += (double) phi_ss[f].d2;
    }
    if (p0_tot < 1e-12 || p1_tot < 1e-12 || p2_tot < 1e-12) return 0;
    gain[1] = mics_clampf(sqrtf((float) (p1_tot / p0_tot)), 0.1f, 10.0f);
    gain[2] = mics_clampf(sqrtf((float) (p2_tot / p0_tot)), 0.1f, 10.0f);

    // Direct-path GCC-PHAT TDOA of channel c relative to channel 0 over 300..3500 Hz
    for (int c = 1; c < 3; ++c) {
        const int   k_lo   = 38;
        const int   k_hi   = 448;
        const int   n_lags = 33;
        const float lag_dt = 0.00004f;
        float       pr[206], pi[206];
        int         cnt    = 0;
        for (int f = k_lo; f <= k_hi; f += 2) {
            const float cr = (c == 1) ? phi_ss[f].a01r : phi_ss[f].a02r;
            const float ci = (c == 1) ? phi_ss[f].a01i : phi_ss[f].a02i;
            const float mg = sqrtf(cr * cr + ci * ci) + 1e-18f;
            pr[cnt]        = cr / mg;
            pi[cnt]        = ci / mg;
            ++cnt;
        }
        if (cnt > 0) {
            const float df = 2.0f * (16000.0f / (float) MICS_FFT_N);
            const float f0 = (float) k_lo * (16000.0f / (float) MICS_FFT_N);
            float       vals[33];
            int         best_i = n_lags / 2;
            float       best_v = -2.0f;
            for (int li = 0; li < n_lags; ++li) {
                const float tau = (float) (li - n_lags / 2) * lag_dt;
                // a0c = Z0 * conj(Zc) = |Z0|^2 * exp(+j*2*pi*f*tau_c) -> correlate with exp(-j*2*pi*f*tau)
                const float a0  = -2.0f * (float) M_PI * f0 * tau;
                const float da  = -2.0f * (float) M_PI * df * tau;
                const float cd  = cosf(da), sd = sinf(da);
                float       cr  = cosf(a0), ci = sinf(a0);
                float       sum = 0.0f;
                for (int i = 0; i < cnt; ++i) {
                    sum += pr[i] * cr - pi[i] * ci;
                    const float ncr = cr * cd - ci * sd;
                    ci              = cr * sd + ci * cd;
                    cr              = ncr;
                }
                const float val = sum / (float) cnt;
                vals[li]        = val;
                if (val > best_v) {
                    best_v = val;
                    best_i = li;
                }
            }
            float best_t = (float) (best_i - n_lags / 2) * lag_dt;
            if (best_i > 0 && best_i < n_lags - 1) {
                const float y0 = vals[best_i - 1], y1 = vals[best_i], y2 = vals[best_i + 1];
                const float denom = y0 - 2.0f * y1 + y2;
                if (fabsf(denom) > 1e-6f) {
                    best_t += mics_clampf(0.5f * (y0 - y2) / denom, -0.5f, 0.5f) * lag_dt;
                }
            }
            tdoa[c] = mics_clampf(best_t, -0.001f, 0.001f);
        }
    }

    float rtf_re[ORE_MICS_PRIOR_BANDS][ORE_MICS_MAX_CHANNELS];
    float rtf_im[ORE_MICS_PRIOR_BANDS][ORE_MICS_MAX_CHANNELS];
    memset(rtf_re, 0, sizeof(rtf_re));
    memset(rtf_im, 0, sizeof(rtf_im));
    for (int b = 0; b < ORE_MICS_PRIOR_BANDS; ++b) {
        const float hz = k_prior_hz[b];
        int         fc = (int) (hz * (float) MICS_FFT_N / 16000.0f + 0.5f);
        if (fc < 1) fc = 1;
        if (fc >= MICS_BINS) fc = MICS_BINS - 1;
        const int   lo = ORE_MAX(1, fc - 2);
        const int   hi = ORE_MIN(MICS_BINS - 1, fc + 2);
        double d0s = 0.0, a01r = 0.0, a01i = 0.0, a02r = 0.0, a02i = 0.0;
        for (int f = lo; f <= hi; ++f) {
            d0s += (double) phi_ss[f].d0;
            a01r += (double) phi_ss[f].a01r;
            a01i += (double) phi_ss[f].a01i;
            a02r += (double) phi_ss[f].a02r;
            a02i += (double) phi_ss[f].a02i;
        }
        rtf_re[b][0] = 1.0f;
        rtf_im[b][0] = 0.0f;
        if (d0s > 1e-14) {
            rtf_re[b][1] = (float) (a01r / d0s);
            rtf_im[b][1] = (float) (-a01i / d0s);
            rtf_re[b][2] = (float) (a02r / d0s);
            rtf_im[b][2] = (float) (-a02i / d0s);
        } else {
            rtf_re[b][1] = 1.0f;
            rtf_re[b][2] = 1.0f;
        }
    }

    const float new_conf = mics_clampf(owner_frames / 30.0f, 0.2f, 1.0f);
    if (!ore_mics_prior_is_valid(inout_prior, 3)) {
        ore_mics_prior_init(inout_prior, 3);
        inout_prior->confidence = new_conf;
        inout_prior->takes      = 1.0f;
        for (int c = 0; c < 3; ++c) {
            inout_prior->tdoa_sec[c]   = tdoa[c];
            inout_prior->gain_ratio[c] = gain[c];
            for (int b = 0; b < ORE_MICS_PRIOR_BANDS; ++b) {
                inout_prior->rtf_re[b][c] = rtf_re[b][c];
                inout_prior->rtf_im[b][c] = rtf_im[b][c];
            }
        }
    } else {
        const float alpha       = 0.35f;
        inout_prior->takes      = mics_minf(inout_prior->takes + 1.0f, 1000.0f);
        inout_prior->confidence = mics_minf(1.0f, inout_prior->confidence * (1.0f - alpha) + new_conf * alpha + 0.10f);
        for (int c = 0; c < 3; ++c) {
            inout_prior->tdoa_sec[c]   += alpha * (tdoa[c] - inout_prior->tdoa_sec[c]);
            inout_prior->gain_ratio[c] += alpha * (gain[c] - inout_prior->gain_ratio[c]);
            for (int b = 0; b < ORE_MICS_PRIOR_BANDS; ++b) {
                inout_prior->rtf_re[b][c] += alpha * (rtf_re[b][c] - inout_prior->rtf_re[b][c]);
                inout_prior->rtf_im[b][c] += alpha * (rtf_im[b][c] - inout_prior->rtf_im[b][c]);
            }
        }
    }
    return 1;
}

int ore_mics_live_export_prior(const ore_mics_live * m, ore_mics_prior * inout_prior) {
    if (!m || !inout_prior || m->channels != 3) return 0;
    if ((m->active_mask & 7) != 7 || (m->stats_mask & 7) != 7) return 0;
    return live_export_prior_from_phi_ss3(m->phi_ss_acc3, m->ws_acc, m->owner_frames_total, inout_prior);
}

void ore_mics_live_get_stats(const ore_mics_live * m, ore_mics_live_stats * out) {
    if (!out) return;
    memset(out, 0, sizeof(*out));
    if (!m) return;
    out->active_channels_mask = m->active_mask;
    out->ref_channel          = m->ref_channel;
    out->used_voice_lock      = m->used_voice_lock;
    out->frames_processed     = m->frames_processed;
    out->aim_updates          = m->aim_updates;
    out->aim_kept             = m->aim_kept;
    out->using_prior          = m->using_prior;
    out->head_shifts          = m->head_shifts;
    out->owner_frames         = m->owner_eff_frames;
    out->room_frames          = m->room_eff_frames;
    out->aim_certainty        = m->aim_certainty;
    for (int c = 0; c < ORE_MICS_MAX_CHANNELS; ++c) {
        out->channel_dead[c]    = m->ch_dead[c];
        out->channel_clipped[c] = m->ch_clipped[c];
    }

    // Preview partial-hop channel health (read-only) so a caller querying stats right
    // before flush sees a newly-dead channel and picks the surviving healthy reference!
    if (m->in_fill >= 32) {
        const int K = m->channels;
        float     hop_rms[ORE_MICS_MAX_CHANNELS]   = { 0 };
        float     tail_rms[ORE_MICS_MAX_CHANNELS]  = { 0 };
        float     clip_frac[ORE_MICS_MAX_CHANNELS] = { 0 };
        float     hop_max = 0.0f, tail_max = 0.0f;
        live_measure_hop_channels(m, m->in_fill, hop_rms, tail_rms, clip_frac, &hop_max, &tail_max);
        if (hop_max > 1e-4f) {
            int p_mask = 0;
            int p_dead[ORE_MICS_MAX_CHANNELS] = { 0 };
            int p_clip[ORE_MICS_MAX_CHANNELS] = { 0 };
            for (int c = 0; c < K; ++c) {
                int d = (hop_rms[c] < 1e-7f) || (hop_rms[c] < 2e-3f * hop_max);
                if (m->in_fill >= 48 && tail_max > 1e-4f && tail_rms[c] < 2e-3f * tail_max) d = 1;
                const int cl = (clip_frac[c] > 0.025f) || (m->ch_clip_ema[c] > 0.015f);
                p_dead[c]    = d;
                p_clip[c]    = cl;
                if (!d && !cl) p_mask |= (1 << c);
            }
            if (p_mask != 0 && p_mask != out->active_channels_mask) {
                int p_ref = 0;
                if (!(p_mask & 1)) {
                    for (int c = 1; c < K; ++c) {
                        if (p_mask & (1 << c)) { p_ref = c; break; }
                    }
                }
                out->active_channels_mask = p_mask;
                out->ref_channel          = p_ref;
                for (int c = 0; c < K; ++c) {
                    out->channel_dead[c]    = p_dead[c];
                    out->channel_clipped[c] = p_clip[c];
                }
            }
        }
    }
}

void ore_mics_live_set_rtf_prior(ore_mics_live * m, const ore_mics_rtf_prior * rtf_prior) {
    if (!m) return;
    const int K = m->channels;
    if (!rtf_prior || !ore_mics_rtf_prior_is_valid(rtf_prior, K)) {
        m->has_rtf_prior = 0;
        return;
    }
    for (int f = 0; f < MICS_BINS; ++f) {
        m->rtf_lam[f] = mics_clampf(rtf_prior->lambda[f], 0.0f, 0.98f);
        for (int c = 0; c < K; ++c) {
            m->rtf_d_re[f * K + c] = rtf_prior->rtf_re[f][c];
            m->rtf_d_im[f * K + c] = rtf_prior->rtf_im[f][c];
        }
    }
    for (int c = 0; c < K; ++c) m->rtf_gain[c] = rtf_prior->gain_ratio[c];
    m->has_rtf_prior = 1;
    m->prior_seeded  = 1;
    const float pt   = (K >= 3) ? rtf_prior->tdoa_sec[2] : rtf_prior->tdoa_sec[1];
    if (fabsf(pt) <= 0.00045f && m->frames_processed == 0) {
        m->anchor_tau     = -pt;
        m->anchor_tau_num = -pt * 2.0f;
        m->anchor_tau_den = 2.0f;
    }
    // Cold-start frame-0 distortionless weights immediately active!
    if (m->frames_processed == 0 && !m->have_live_aim) {
        live_build_prior_aim(m, m->active_mask, m->ref_channel, m->w_cur_re, m->w_cur_im);
        const size_t wn = (size_t) MICS_BINS * (size_t) K;
        __atomic_add_fetch(&m->w_seq, 1u, __ATOMIC_ACQ_REL);
        memcpy(m->w_prev_re, m->w_cur_re, wn * sizeof(float));
        memcpy(m->w_prev_im, m->w_cur_im, wn * sizeof(float));
        memcpy(m->w_next_re, m->w_cur_re, wn * sizeof(float));
        memcpy(m->w_next_im, m->w_cur_im, wn * sizeof(float));
        __atomic_add_fetch(&m->w_seq, 1u, __ATOMIC_RELEASE);
        m->xfade_step    = LIVE_XFADE_BLOCKS;
        m->using_prior   = 1;
        m->aim_is_nonref = live_weights_are_nonref(m->w_cur_re, m->w_cur_im, K, m->ref_channel);
        m->aim_certainty = 0.22f * mics_clampf(rtf_prior->confidence, 0.2f, 1.0f);
    }
}

ORE_INLINE float live_read_raw_sample(
    const ore_mics_live * m, int64_t t, int c, int64_t raw_start, int64_t raw_end, int use_head) {
    if (t < 0 || t >= raw_end) return 0.0f;
    const int64_t archived_end = (int64_t) m->raw_archived_hops * MICS_HOP;
    if (use_head) {
        if (t >= LIVE_HEAD_CAP_16K) return 0.0f;
        if (t < archived_end) {
            const int hop = (int) (t / MICS_HOP);
            const int off = (int) (t - (int64_t) hop * MICS_HOP);
            if (hop < LIVE_HEAD_BLOCKS && m->head_blk_idx[hop] == hop) {
                const size_t idx = ((size_t) hop * (size_t) MICS_HOP + (size_t) off) * (size_t) m->channels + (size_t) c;
                return (float) m->head_raw_ring[idx] * m->head_blk_scale[hop];
            }
            return 0.0f;
        }
    } else {
        if (t < raw_start) return 0.0f;
        if (t < archived_end) {
            const int hop   = (int) (t / MICS_HOP);
            const int off   = (int) (t - (int64_t) hop * MICS_HOP);
            const int bslot = hop % LIVE_RAW_BLOCKS;
            if (m->raw_blk_idx[bslot] != hop) return 0.0f;
            const size_t idx = ((size_t) bslot * (size_t) MICS_HOP + (size_t) off) * (size_t) m->channels + (size_t) c;
            return (float) m->raw_ring[idx] * m->raw_blk_scale[bslot];
        }
    }
    // Uncommitted tail still sitting in full float32 inside in_buf!
    const int64_t tail_base = (int64_t) m->frames_processed * MICS_HOP;
    const int64_t tail_off  = t - tail_base;
    if (tail_off >= 0 && tail_off < m->in_fill) {
        return m->in_buf[c][(MICS_FFT_N - MICS_HOP) + (int) tail_off];
    }
    return 0.0f;
}

// Copies a consistent snapshot of target weights `w_next` and reference channel
// without locking or mutating `m` (lock-free seqlock against live_begin_crossfade).
static void live_snapshot_weights(
    const ore_mics_live * m, float w_re[MICS_BINS * ORE_MICS_MAX_CHANNELS],
    float w_im[MICS_BINS * ORE_MICS_MAX_CHANNELS], int * out_ref, int * out_used_mask) {
    const int    K     = m->channels;
    const size_t bytes = (size_t) MICS_BINS * (size_t) K * sizeof(float);
    int          ref   = 0;
    for (int attempt = 0; attempt < 64; ++attempt) {
        const uint32_t s0 = __atomic_load_n(&m->w_seq, __ATOMIC_ACQUIRE);
        if (s0 & 1u) continue;
        memcpy(w_re, m->w_next_re, bytes);
        memcpy(w_im, m->w_next_im, bytes);
        ref = m->ref_channel;
        __atomic_thread_fence(__ATOMIC_ACQUIRE);
        const uint32_t s1 = __atomic_load_n(&m->w_seq, __ATOMIC_ACQUIRE);
        if (s0 == s1) break;
    }
    if (ref < 0 || ref >= K) ref = 0;
    int used_mask = 0;
    for (int b = 0; b < MICS_BINS; b += 4) {
        for (int c = 0; c < K; ++c) {
            if (fabsf(w_re[b * K + c]) > 1e-4f || fabsf(w_im[b * K + c]) > 1e-4f) used_mask |= (1 << c);
        }
    }
    if (used_mask == 0) used_mask = (1 << ref);
    *out_ref       = ref;
    *out_used_mask = used_mask;
}

ore_status ore_mics_live_lookback(
    const ore_mics_live * m,
    int64_t               start_sample_16k,
    int64_t               end_sample_16k,
    float *               out_16k,
    int                   cap_16k,
    int *                 out_n_16k) {
    if (out_n_16k) *out_n_16k = 0;
    if (!m || !out_16k || cap_16k < 0) return ORE_ERR_INVALID;
    if (start_sample_16k < 0 || end_sample_16k < start_sample_16k) return ORE_ERR_INVALID;
    if (end_sample_16k == start_sample_16k) return ORE_OK;

    const int64_t raw_end   = m->samples_in_16k;
    int64_t       raw_start = 0;
    if (m->raw_archived_hops > LIVE_RAW_BLOCKS) {
        raw_start = (int64_t) (m->raw_archived_hops - LIVE_RAW_BLOCKS) * MICS_HOP;
    }
    const int in_ring = (start_sample_16k >= raw_start && end_sample_16k <= raw_end);
    const int in_head = (!in_ring && start_sample_16k >= 0 && end_sample_16k <= raw_end
                         && end_sample_16k <= (int64_t) LIVE_HEAD_CAP_16K);
    if (!in_ring && !in_head) return ORE_ERR_INVALID;
    const int64_t req_len = end_sample_16k - start_sample_16k;
    if (req_len > (int64_t) cap_16k) return ORE_ERR_INVALID;

    const int     K    = m->channels;
    const float * hann = m->fft.hann;
    const float   cola = 2.0f / 3.0f;

    // Local snapshot of current target weights (zero heap allocation, const `m` untouched!)
    float w_re[MICS_BINS * ORE_MICS_MAX_CHANNELS];
    float w_im[MICS_BINS * ORE_MICS_MAX_CHANNELS];
    int   cur_ref     = 0;
    int   w_used_mask = 0;
    live_snapshot_weights(m, w_re, w_im, &cur_ref, &w_used_mask);

    float fft_win[MICS_FFT_N];
    float tmp_re[MICS_FFT_HALF];
    float tmp_im[MICS_FFT_HALF];
    float bin_re[MICS_BINS];
    float bin_im[MICS_BINS];
    float ref_re[MICS_BINS];
    float ref_im[MICS_BINS];
    float y_re[MICS_BINS];
    float y_im[MICS_BINS];
    float ola[MICS_FFT_N];
    memset(ola, 0, sizeof(ola));

    const int64_t h0 = start_sample_16k / MICS_HOP;
    const int64_t h1 = (end_sample_16k + MICS_HOP - 1) / MICS_HOP;
    int           written = 0;

    // Exact same 512-sample hop grid as live_step_hop:
    // frame `f` reads [f*512 - 1536 .. f*512 + 511] and completes aligned block `f - 3`.
    for (int64_t f = h0; f <= h1 + 2; ++f) {
        const int64_t win_start = f * MICS_HOP - (MICS_FFT_N - MICS_HOP);
        // Channel fault protection: if any hop in this STFT window had a dead/clipped mic
        // that `w` depends on, do NOT bring that faulty mic in — use the hop's healthy ref!
        int win_fault = 0;
        int win_ref   = cur_ref;
        for (int64_t hh = f - 3; hh <= f; ++hh) {
            if (hh < 0 || hh >= m->raw_archived_hops) continue;
            if (in_head) {
                if (hh < LIVE_HEAD_BLOCKS && m->head_blk_idx[hh] == (int) hh) {
                    const int hmask = (int) m->head_blk_mask[hh];
                    if (hmask != 0 && (hmask & w_used_mask) != w_used_mask) {
                        win_fault = 1;
                        win_ref   = (int) m->head_blk_ref[hh];
                    }
                }
            } else {
                const int bslot = (int) (hh % LIVE_RAW_BLOCKS);
                if (m->raw_blk_idx[bslot] == (int) hh) {
                    const int hmask = (int) m->raw_blk_mask[bslot];
                    if (hmask != 0 && (hmask & w_used_mask) != w_used_mask) {
                        win_fault = 1;
                        win_ref   = (int) m->raw_blk_ref[bslot];
                    }
                }
            }
        }
        if (win_ref < 0 || win_ref >= K) win_ref = 0;

        memset(y_re, 0, sizeof(y_re));
        memset(y_im, 0, sizeof(y_im));

        if (win_fault) {
            for (int i = 0; i < MICS_FFT_N; ++i) {
                fft_win[i] = live_read_raw_sample(m, win_start + i, win_ref, raw_start, raw_end, in_head) * hann[i];
            }
            mics_rfft2048(&m->fft, fft_win, y_re, y_im, tmp_re, tmp_im);
        } else {
            for (int c = 0; c < K; ++c) {
                for (int i = 0; i < MICS_FFT_N; ++i) {
                    fft_win[i] = live_read_raw_sample(m, win_start + i, c, raw_start, raw_end, in_head) * hann[i];
                }
                mics_rfft2048(&m->fft, fft_win, bin_re, bin_im, tmp_re, tmp_im);
                if (c == cur_ref) {
                    memcpy(ref_re, bin_re, sizeof(ref_re));
                    memcpy(ref_im, bin_im, sizeof(ref_im));
                }
                for (int b = 0; b < MICS_BINS; ++b) {
                    const float wr = w_re[b * K + c];
                    const float wi = w_im[b * K + c];
                    const float zr = bin_re[b];
                    const float zi = bin_im[b];
                    y_re[b] += wr * zr + wi * zi;
                    y_im[b] += wr * zi - wi * zr;
                }
            }
            live_cap_hop_output_3db(y_re, y_im, ref_re, ref_im, 1);
        }

        mics_irfft2048(&m->fft, y_re, y_im, fft_win, tmp_re, tmp_im);
        for (int i = 0; i < MICS_FFT_N; ++i) {
            ola[i] += fft_win[i] * hann[i] * cola;
        }

        const int64_t out_h = f - 3;
        if (out_h >= h0 && out_h < h1) {
            const int64_t blk_a = out_h * MICS_HOP;
            const int64_t blk_b = blk_a + MICS_HOP;
            int           cap_r = cur_ref;
            if (out_h >= 0 && out_h < m->raw_archived_hops) {
                if (in_head && out_h < LIVE_HEAD_BLOCKS && m->head_blk_idx[out_h] == (int) out_h) {
                    cap_r = (int) m->head_blk_ref[out_h];
                } else {
                    const int bslot = (int) (out_h % LIVE_RAW_BLOCKS);
                    if (m->raw_blk_idx[bslot] == (int) out_h) cap_r = (int) m->raw_blk_ref[bslot];
                }
            }
            if (cap_r < 0 || cap_r >= K) cap_r = 0;
            float ref_hop[MICS_HOP];
            for (int i = 0; i < MICS_HOP; ++i) {
                ref_hop[i] = live_read_raw_sample(m, blk_a + i, cap_r, raw_start, raw_end, in_head);
            }
            live_cap_time_hop_3db(ola, ref_hop, MICS_HOP);
            const int64_t cp_a = (blk_a > start_sample_16k) ? blk_a : start_sample_16k;
            const int64_t cp_b = (blk_b < end_sample_16k) ? blk_b : end_sample_16k;
            for (int64_t t = cp_a; t < cp_b; ++t) {
                out_16k[written++] = ola[(int) (t - blk_a)];
            }
        }
        memmove(ola, ola + MICS_HOP, sizeof(float) * (MICS_FFT_N - MICS_HOP));
        memset(ola + (MICS_FFT_N - MICS_HOP), 0, sizeof(float) * MICS_HOP);
    }

    if (out_n_16k) *out_n_16k = written;
    return ORE_OK;
}

ore_status ore_mics_live_filter_planar(
    const ore_mics_live * m,
    const float * const * in_planar_16k,
    int                   n_samples_16k,
    float *               out_16k,
    int                   cap_16k,
    int *                 out_n_16k) {
    if (out_n_16k) *out_n_16k = 0;
    if (!m || !in_planar_16k || !out_16k || n_samples_16k < 0 || cap_16k < n_samples_16k) return ORE_ERR_INVALID;
    if (n_samples_16k == 0) return ORE_OK;
    const int K = m->channels;
    for (int c = 0; c < K; ++c) {
        if (!in_planar_16k[c]) return ORE_ERR_INVALID;
    }

    // Lock-free consistent snapshot of current target weights (`w_next`); `m` is untouched.
    float w_re[MICS_BINS * ORE_MICS_MAX_CHANNELS];
    float w_im[MICS_BINS * ORE_MICS_MAX_CHANNELS];
    int   cur_ref     = 0;
    int   w_used_mask = 0;
    live_snapshot_weights(m, w_re, w_im, &cur_ref, &w_used_mask);

    const float * hann = m->fft.hann;
    const float   cola = 2.0f / 3.0f;

    float fft_win[MICS_FFT_N];
    float tmp_re[MICS_FFT_HALF];
    float tmp_im[MICS_FFT_HALF];
    float bin_re[MICS_BINS];
    float bin_im[MICS_BINS];
    float ref_re[MICS_BINS];
    float ref_im[MICS_BINS];
    float y_re[MICS_BINS];
    float y_im[MICS_BINS];
    float ola[MICS_FFT_N];
    memset(ola, 0, sizeof(ola));

    const int n_hops = (n_samples_16k + MICS_HOP - 1) / MICS_HOP;
    int       written = 0;
    int       last_good_ref = cur_ref;
    float     ch_rel_ema[ORE_MICS_MAX_CHANNELS] = { 1.0f, 1.0f, 1.0f, 1.0f };
    int       ch_rel_cnt = 0;
    float     ch0_rms_ema = 0.0f;
    // Keep health of the last 4 hops to guard overlapping 2048-sample STFT windows
    uint8_t   hop_mask_ring[4] = { (uint8_t) ((1 << K) - 1), (uint8_t) ((1 << K) - 1),
                                   (uint8_t) ((1 << K) - 1), (uint8_t) ((1 << K) - 1) };
    uint8_t   hop_ref_ring[4]  = { (uint8_t) cur_ref, (uint8_t) cur_ref, (uint8_t) cur_ref, (uint8_t) cur_ref };

    for (int f = 0; f <= n_hops + 2; ++f) {
        // Evaluate channel health & single-mic knock on the newly entering hop `f`
        const int h_start = f * MICS_HOP;
        const int h_end   = (h_start + MICS_HOP <= n_samples_16k) ? (h_start + MICS_HOP) : n_samples_16k;
        const int h_len   = (h_end > h_start) ? (h_end - h_start) : 0;
        if (h_len > 0) {
            float     rms[ORE_MICS_MAX_CHANNELS]   = { 0 };
            float     trms[ORE_MICS_MAX_CHANNELS]  = { 0 };
            float     max_r = 0.0f, max_tr = 0.0f;
            int       clips[ORE_MICS_MAX_CHANNELS] = { 0 };
            const int t0   = (h_len >= 48) ? (h_len / 2) : 0;
            const int tlen = h_len - t0;
            for (int c = 0; c < K; ++c) {
                const float * s   = in_planar_16k[c] + h_start;
                double        sq  = 0.0;
                double        tsq = 0.0;
                for (int i = 0; i < h_len; ++i) {
                    const float v  = mics_sanitize(s[i]);
                    const float av = fabsf(v);
                    sq += (double) v * (double) v;
                    if (i >= t0) tsq += (double) v * (double) v;
                    if (av >= 0.985f) {
                        ++clips[c];
                    } else if (i >= 2 && av > 0.18f && fabsf(v - s[i - 1]) < 1e-6f && fabsf(v - s[i - 2]) < 1e-6f) {
                        ++clips[c];
                    }
                }
                rms[c]  = sqrtf((float) (sq / (double) h_len));
                trms[c] = (h_len >= 48 && tlen > 0) ? sqrtf((float) (tsq / (double) tlen)) : rms[c];
                if (rms[c] > max_r) max_r = rms[c];
                if (trms[c] > max_tr) max_tr = trms[c];
            }
            int n_knock = 0;
            if (rms[0] >= 1e-7f) {
                const float r0  = rms[0];
                const float tr0 = (h_len >= 48 && trms[0] >= 1e-7f) ? trms[0] : r0;
                for (int c = 1; c < K; ++c) {
                    if (((float) clips[c] / (float) h_len) > 0.025f) continue;
                    const float usual = mics_clampf(ch_rel_ema[c], 0.125f, 8.0f);
                    int         sp    = ((rms[c] > 1e-4f) && (rms[c] >= 4.0f * usual * r0))
                                        || ((h_len >= 48) && (trms[c] > 1e-4f) && (trms[c] >= 4.0f * usual * tr0));
                    if (!sp && h_len >= 128) {
                        const float * s0 = in_planar_16k[0] + h_start;
                        const float * sc = in_planar_16k[c] + h_start;
                        for (int q = 0; q + 128 <= h_len; q += 128) {
                            double sq0 = 0.0, sqc = 0.0;
                            for (int i = 0; i < 128; ++i) {
                                const float v0 = mics_sanitize(s0[q + i]);
                                const float vc = mics_sanitize(sc[q + i]);
                                sq0 += (double) v0 * (double) v0;
                                sqc += (double) vc * (double) vc;
                            }
                            const float qr0 = sqrtf((float) (sq0 * (1.0 / 128.0)));
                            const float qrc = sqrtf((float) (sqc * (1.0 / 128.0)));
                            if (qr0 >= 1e-7f && qrc > 1e-4f && qrc >= 4.0f * usual * qr0) {
                                sp = 1;
                                break;
                            }
                        }
                    }
                    if (sp) ++n_knock;
                }
            }
            const int hop_knock = (n_knock == 1 && (K >= 3 || ch0_rms_ema <= 1e-6f || rms[0] >= 0.05f * ch0_rms_ema)) ? 1 : 0;
            if (hop_knock) {
                hop_mask_ring[f & 3] = 1u;
                hop_ref_ring[f & 3]  = 0u;
            } else {
                int hmask = 0;
                for (int c = 0; c < K; ++c) {
                    int dead = (max_r > 1e-4f && (rms[c] < 1e-7f || rms[c] < 2e-3f * max_r));
                    if (h_len >= 48 && max_tr > 1e-4f && trms[c] < 2e-3f * max_tr) dead = 1;
                    const int clip = ((float) clips[c] / (float) h_len) > 0.025f;
                    if (!dead && !clip) hmask |= (1 << c);
                }
                int href = last_good_ref;
                if (hmask != 0) {
                    href = 0;
                    if (!(hmask & 1)) {
                        for (int c = 1; c < K; ++c) {
                            if (hmask & (1 << c)) { href = c; break; }
                        }
                    }
                    last_good_ref = href;
                }
                if (h_len >= 64 && (hmask & 1) && rms[0] > 1e-5f) {
                    ch0_rms_ema = (ch_rel_cnt == 0) ? rms[0] : (0.85f * ch0_rms_ema + 0.15f * rms[0]);
                    const float alpha_r = (ch_rel_cnt < 8) ? 0.35f : 0.06f;
                    for (int c = 1; c < K; ++c) {
                        if ((hmask & (1 << c)) && rms[c] > 1e-5f) {
                            const float ratio = mics_clampf(rms[c] / rms[0], 0.125f, 8.0f);
                            ch_rel_ema[c]     = (ch_rel_cnt == 0) ? ratio
                                                : ((1.0f - alpha_r) * ch_rel_ema[c] + alpha_r * ratio);
                        }
                    }
                    if (ch_rel_cnt < 1000) ++ch_rel_cnt;
                }
                hop_mask_ring[f & 3] = (uint8_t) hmask;
                hop_ref_ring[f & 3]  = (uint8_t) href;
            }
        } else {
            hop_mask_ring[f & 3] = (uint8_t) ((1 << K) - 1);
            hop_ref_ring[f & 3]  = (uint8_t) last_good_ref;
        }

        int win_fault = 0;
        int win_ref   = last_good_ref;
        for (int j = 0; j < 4; ++j) {
            const int hh = f - j;
            if (hh < 0 || hh >= n_hops) continue;
            const int hm = (int) hop_mask_ring[hh & 3];
            if (hm != 0 && (hm & w_used_mask) != w_used_mask) {
                win_fault = 1;
                win_ref   = (int) hop_ref_ring[hh & 3];
            }
        }
        if (win_ref < 0 || win_ref >= K) win_ref = 0;

        const int win_start = f * MICS_HOP - (MICS_FFT_N - MICS_HOP);
        memset(y_re, 0, sizeof(y_re));
        memset(y_im, 0, sizeof(y_im));

        if (win_fault) {
            const float * src = in_planar_16k[win_ref];
            for (int i = 0; i < MICS_FFT_N; ++i) {
                const int idx = win_start + i;
                fft_win[i]    = (idx >= 0 && idx < n_samples_16k) ? (mics_sanitize(src[idx]) * hann[i]) : 0.0f;
            }
            mics_rfft2048(&m->fft, fft_win, y_re, y_im, tmp_re, tmp_im);
        } else {
            for (int c = 0; c < K; ++c) {
                const float * src = in_planar_16k[c];
                for (int i = 0; i < MICS_FFT_N; ++i) {
                    const int idx = win_start + i;
                    fft_win[i]    = (idx >= 0 && idx < n_samples_16k) ? (mics_sanitize(src[idx]) * hann[i]) : 0.0f;
                }
                mics_rfft2048(&m->fft, fft_win, bin_re, bin_im, tmp_re, tmp_im);
                if (c == cur_ref) {
                    memcpy(ref_re, bin_re, sizeof(ref_re));
                    memcpy(ref_im, bin_im, sizeof(ref_im));
                }
                for (int b = 0; b < MICS_BINS; ++b) {
                    const float wr = w_re[b * K + c];
                    const float wi = w_im[b * K + c];
                    const float zr = bin_re[b];
                    const float zi = bin_im[b];
                    y_re[b] += wr * zr + wi * zi;
                    y_im[b] += wr * zi - wi * zr;
                }
            }
            live_cap_hop_output_3db(y_re, y_im, ref_re, ref_im, 1);
        }

        mics_irfft2048(&m->fft, y_re, y_im, fft_win, tmp_re, tmp_im);
        for (int i = 0; i < MICS_FFT_N; ++i) {
            ola[i] += fft_win[i] * hann[i] * cola;
        }

        const int out_h = f - 3;
        if (out_h >= 0 && out_h < n_hops) {
            const int blk_a = out_h * MICS_HOP;
            int       copy  = n_samples_16k - blk_a;
            if (copy > MICS_HOP) copy = MICS_HOP;
            if (copy > 0) {
                int cap_r = (int) hop_ref_ring[out_h & 3];
                if (cap_r < 0 || cap_r >= K) cap_r = 0;
                float         ref_hop[MICS_HOP];
                const float * rsrc = in_planar_16k[cap_r] + blk_a;
                for (int i = 0; i < copy; ++i) ref_hop[i] = mics_sanitize(rsrc[i]);
                live_cap_time_hop_3db(ola, ref_hop, copy);
                memcpy(out_16k + written, ola, (size_t) copy * sizeof(float));
                written += copy;
            }
        }
        memmove(ola, ola + MICS_HOP, sizeof(float) * (MICS_FFT_N - MICS_HOP));
        memset(ola + (MICS_FFT_N - MICS_HOP), 0, sizeof(float) * MICS_HOP);
    }

    if (out_n_16k) *out_n_16k = written;
    return ORE_OK;
}
