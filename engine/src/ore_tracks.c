// ore_tracks.c - Blind two-track spatial voice separator (AuxIVA).
//
// Plain C11 + ARM64 NEON, zero external dependencies, zero network/OS/env
// surface, zero mutable global state. Matches the exact 16 kHz, 1024-sample
// square-root Hann, 256-sample hop, 2-PCA, 12-iteration AuxIVA + equal-residual
// formulation in codex/separate/split.py and codex/track-native/aux.cpp, while
// remaining strictly within engine/scripts/check-symbols.sh.
#include "ore_tracks.h"

#include "ore_base.h"

#include <stdlib.h>

#if ORE_ARM64
#include <arm_neon.h>
#endif

#ifndef M_PI
#define M_PI 3.14159265358979323846
#endif

enum {
    TRK_N         = 1024,
    TRK_HALF      = 512,
    TRK_H         = 256,
    TRK_F         = 513,
    TRK_K         = 12,
    TRK_JACOBI_SW = 12,
};

static const double k_tracks_reg         = 0.0001;
static const double k_tracks_floor_power = 0.002;

typedef struct {
    double re;
    double im;
} trk_c;

typedef struct {
    trk_c a;
    trk_c b;
} trk_row;

typedef struct {
    double xx;
    double yy;
    double xy_r;
    double xy_i;
} trk_cov;

typedef struct {
    trk_c   u[9];   // column-major 3x3 Hermitian covariance / eigenvectors
    double  e[3];   // ascending eigenvalues e[0] <= e[1] <= e[2]
    trk_row back;
    trk_row w[2];
} trk_bin;

// Bit-level finite checks avoid pulling in unexpected libm helper symbols.
ORE_INLINE int trk_isfinite_f(float x) {
    uint32_t u;
    memcpy(&u, &x, sizeof(u));
    return (u & 0x7f800000u) != 0x7f800000u;
}

ORE_INLINE int trk_isfinite_d(double x) {
    uint64_t u;
    memcpy(&u, &x, sizeof(u));
    return (u & 0x7ff0000000000000ULL) != 0x7ff0000000000000ULL;
}

ORE_INLINE trk_c trk_c_make(double r, double i) {
    trk_c z = { r, i };
    return z;
}

ORE_INLINE trk_c trk_c_add(trk_c a, trk_c b) {
    return trk_c_make(a.re + b.re, a.im + b.im);
}

ORE_INLINE trk_c trk_c_sub(trk_c a, trk_c b) {
    return trk_c_make(a.re - b.re, a.im - b.im);
}

ORE_INLINE trk_c trk_c_neg(trk_c a) {
    return trk_c_make(-a.re, -a.im);
}

ORE_INLINE trk_c trk_c_conj(trk_c a) {
    return trk_c_make(a.re, -a.im);
}

ORE_INLINE trk_c trk_c_scale(trk_c a, double s) {
    return trk_c_make(a.re * s, a.im * s);
}

ORE_INLINE trk_c trk_c_mul(trk_c a, trk_c b) {
    return trk_c_make(a.re * b.re - a.im * b.im, a.re * b.im + a.im * b.re);
}

ORE_INLINE trk_c trk_c_mul_conj(trk_c a, trk_c b) {
    // a * conj(b)
    return trk_c_make(a.re * b.re + a.im * b.im, a.im * b.re - a.re * b.im);
}

ORE_INLINE trk_c trk_c_div(trk_c a, trk_c b) {
    // Smith-style scaled complex division prevents overflow/underflow.
    const double br = fabs(b.re), bi = fabs(b.im);
    if (br >= bi) {
        const double r = b.im / b.re;
        const double d = b.re + b.im * r;
        return trk_c_make((a.re + a.im * r) / d, (a.im - a.re * r) / d);
    } else {
        const double r = b.re / b.im;
        const double d = b.im + b.re * r;
        return trk_c_make((a.re * r + a.im) / d, (a.im * r - a.re) / d);
    }
}

ORE_INLINE double trk_c_norm(trk_c a) {
    return a.re * a.re + a.im * a.im;
}

ORE_INLINE trk_cov trk_powers(trk_c a, trk_c b) {
    const trk_c z = trk_c_mul_conj(a, b);
    trk_cov     c = { trk_c_norm(a), trk_c_norm(b), z.re, z.im };
    return c;
}

ORE_INLINE trk_cov trk_energy(trk_row a) {
    const trk_cov s = trk_powers(a.a, a.b);
    trk_cov       e = { s.xx, s.yy, 2.0 * s.xy_r, -2.0 * s.xy_i };
    return e;
}

// ---- Double-precision 1024-point Real FFT (via 512-point split radix-2) ----

typedef struct {
    uint16_t bitrev[TRK_HALF];
    double   tw_re[TRK_HALF];      // stages half = 1, 2, 4, ..., 256 -> offset half + k
    double   tw_im[TRK_HALF];
    double   rfft_re[TRK_HALF / 2];
    double   rfft_im[TRK_HALF / 2];
    double   win[TRK_N];
    double   win_sum;
} trk_fft_plan;

static void trk_fft_init(trk_fft_plan * p) {
    for (int i = 0; i < TRK_HALF; ++i) {
        int x = i, r = 0;
        for (int b = 0; b < 9; ++b) {
            r = (r << 1) | (x & 1);
            x >>= 1;
        }
        p->bitrev[i] = (uint16_t) r;
    }
    p->tw_re[0] = 1.0;
    p->tw_im[0] = 0.0;
    for (int half = 1; half < TRK_HALF; half <<= 1) {
        const double step = -M_PI / (double) half;
        for (int k = 0; k < half; ++k) {
            p->tw_re[half + k] = cos(step * (double) k);
            p->tw_im[half + k] = sin(step * (double) k);
        }
    }
    for (int k = 0; k < TRK_HALF / 2; ++k) {
        const double ang = -2.0 * M_PI * (double) k / (double) TRK_N;
        p->rfft_re[k]    = cos(ang);
        p->rfft_im[k]    = sin(ang);
    }
    double sum = 0.0;
    for (int i = 0; i < TRK_N; ++i) {
        p->win[i] = sin(M_PI * (double) i / (double) TRK_N);
        sum += p->win[i];
    }
    p->win_sum = sum;
}

static void trk_cfft512(const trk_fft_plan * p, double * ORE_RESTRICT re, double * ORE_RESTRICT im) {
    for (int i = 0; i < TRK_HALF; ++i) {
        const int j = (int) p->bitrev[i];
        if (i < j) {
            double tr = re[i]; re[i] = re[j]; re[j] = tr;
            double ti = im[i]; im[i] = im[j]; im[j] = ti;
        }
    }
    // Stage 1: half = 1
    for (int i = 0; i < TRK_HALF; i += 2) {
        const double ur = re[i], ui = im[i];
        const double vr = re[i + 1], vi = im[i + 1];
        re[i]     = ur + vr;
        im[i]     = ui + vi;
        re[i + 1] = ur - vr;
        im[i + 1] = ui - vi;
    }
    // Stage 2: half = 2 (twiddles (1, 0) and (0, -1))
    for (int i = 0; i < TRK_HALF; i += 4) {
        double ur = re[i], ui = im[i], vr = re[i + 2], vi = im[i + 2];
        re[i]     = ur + vr;
        im[i]     = ui + vi;
        re[i + 2] = ur - vr;
        im[i + 2] = ui - vi;

        ur        = re[i + 1];
        ui        = im[i + 1];
        vr        = im[i + 3];
        vi        = -re[i + 3];
        re[i + 1] = ur + vr;
        im[i + 1] = ui + vi;
        re[i + 3] = ur - vr;
        im[i + 3] = ui - vi;
    }
    // Stages 3..9: half = 4, 8, ..., 256
    for (int half = 4; half < TRK_HALF; half <<= 1) {
        const int      step = half << 1;
        const double * wr   = p->tw_re + half;
        const double * wi   = p->tw_im + half;
        for (int i = 0; i < TRK_HALF; i += step) {
            double * ar = re + i;
            double * ai = im + i;
            double * br = re + i + half;
            double * bi = im + i + half;
#if ORE_ARM64
            for (int k = 0; k < half; k += 2) {
                const float64x2_t w_r = vld1q_f64(wr + k);
                const float64x2_t w_i = vld1q_f64(wi + k);
                const float64x2_t b_r = vld1q_f64(br + k);
                const float64x2_t b_i = vld1q_f64(bi + k);
                const float64x2_t u_r = vld1q_f64(ar + k);
                const float64x2_t u_i = vld1q_f64(ai + k);
                const float64x2_t v_r = vfmsq_f64(vmulq_f64(b_r, w_r), b_i, w_i);
                const float64x2_t v_i = vfmaq_f64(vmulq_f64(b_r, w_i), b_i, w_r);
                vst1q_f64(ar + k, vaddq_f64(u_r, v_r));
                vst1q_f64(ai + k, vaddq_f64(u_i, v_i));
                vst1q_f64(br + k, vsubq_f64(u_r, v_r));
                vst1q_f64(bi + k, vsubq_f64(u_i, v_i));
            }
#else
            for (int k = 0; k < half; ++k) {
                const double w_r = wr[k], w_i = wi[k];
                const double b_r = br[k], b_i = bi[k];
                const double u_r = ar[k], u_i = ai[k];
                const double v_r = b_r * w_r - b_i * w_i;
                const double v_i = b_r * w_i + b_i * w_r;
                ar[k]            = u_r + v_r;
                ai[k]            = u_i + v_i;
                br[k]            = u_r - v_r;
                bi[k]            = u_i - v_i;
            }
#endif
        }
    }
}

// Forward 1024-pt real FFT from packed even/odd arrays `re[512], im[512]` into
// strided column `dst[k * stride]`, k = 0..512.
static void trk_rfft1024_col(
    const trk_fft_plan * p,
    double * ORE_RESTRICT re,
    double * ORE_RESTRICT im,
    trk_c * ORE_RESTRICT  dst,
    int                   stride) {
    trk_cfft512(p, re, im);

    const double z0r = re[0], z0i = im[0];
    dst[0]               = trk_c_make(z0r + z0i, 0.0);
    dst[TRK_HALF * stride] = trk_c_make(z0r - z0i, 0.0);

    const int q          = TRK_HALF / 2;  // 256
    dst[q * stride]      = trk_c_make(re[q], -im[q]);

    for (int k = 1; k < q; ++k) {
        const int    m   = TRK_HALF - k;
        const double zkr = re[k], zki = im[k];
        const double zmr = re[m], zmi = im[m];
        const double er  = 0.5 * (zkr + zmr);
        const double ei  = 0.5 * (zki - zmi);
        const double or_ = 0.5 * (zki + zmi);
        const double oi  = -0.5 * (zkr - zmr);
        const double wr  = p->rfft_re[k];
        const double wi  = p->rfft_im[k];
        const double tr  = wr * or_ - wi * oi;
        const double ti  = wr * oi + wi * or_;
        dst[k * stride]  = trk_c_make(er + tr, ei + ti);
        dst[m * stride]  = trk_c_make(er - tr, -(ei - ti));
    }
}

// Unnormalized inverse 1024-pt real FFT from strided column `src[k * stride]`
// into packed even/odd `re[512], im[512]` (output is 512 * true IDFT, so caller
// multiplies by `1/512` via `gain = chan[0] * win_sum / 512.0`).
static void trk_irfft1024_col(
    const trk_fft_plan *  p,
    const trk_c * ORE_RESTRICT src,
    int                   stride,
    double * ORE_RESTRICT re,
    double * ORE_RESTRICT im) {
    const double x0  = src[0].re;
    const double xN  = src[TRK_HALF * stride].re;
    re[0]            = 0.5 * (x0 + xN);
    im[0]            = -0.5 * (x0 - xN);  // pre-conjugated for forward cfft512

    const int   q    = TRK_HALF / 2;  // 256
    const trk_c xq   = src[q * stride];
    re[q]            = xq.re;
    im[q]            = xq.im;  // conj(xq.re, -xq.im) = (xq.re, +xq.im)

    for (int k = 1; k < q; ++k) {
        const int    m   = TRK_HALF - k;
        const trk_c  xk  = src[k * stride];
        const trk_c  xm  = src[m * stride];
        const double er  = 0.5 * (xk.re + xm.re);
        const double ei  = 0.5 * (xk.im - xm.im);
        const double dr  = 0.5 * (xk.re - xm.re);
        const double di  = 0.5 * (xk.im + xm.im);
        // W_conj = (rfft_re[k], -rfft_im[k]); i * W_conj * d
        const double wr  = p->rfft_re[k];
        const double wi  = -p->rfft_im[k];
        const double or_ = wr * dr - wi * di;
        const double oi  = wr * di + wi * dr;
        const double ir  = -oi;
        const double ii  = or_;
        // Store conj(Z[k]) and conj(Z[m]) directly so forward cfft512 computes conj(ifft)!
        re[k]            = er + ir;
        im[k]            = -(ei + ii);
        re[m]            = er - ir;
        im[m]            = ei - ii;
    }

    trk_cfft512(p, re, im);
    // Conjugate back: real output of odd indices is -im[k] -> wait:
    // If Z_packed = x_even + i * x_odd, then conj(IFFT(Z)) = x_even - i * x_odd,
    // and forward FFT of conj(Z) gives sum_k conj(Z_k) exp(-i 2pi k n / M)
    // = conj(sum_k Z_k exp(+i 2pi k n / M)) = x_even - i * x_odd!
    // So even sample is re[k] and odd sample is -im[k].
    for (int k = 0; k < TRK_HALF; ++k) {
        im[k] = -im[k];
    }
}

// ---- Exact 3x3 Hermitian Eigensolver (Complex Cyclic Jacobi) ----------------
//
// Input: `u` holds the lower triangle of a 3x3 column-major Hermitian matrix
//   u[0]=a00, u[1]=a10, u[2]=a20, u[4]=a11, u[5]=a21, u[8]=a22.
// Output:
//   `e[0] <= e[1] <= e[2]` ascending real eigenvalues,
//   `u[col*3 + row]` overwritten with orthonormal eigenvectors matching `zheev_`.
// Returns 1 on success, 0 if any non-finite value is encountered.
static int trk_eigh3(trk_c u[9], double e[3]) {
    double d[3] = { u[0].re, u[4].re, u[8].re };
    // Upper-triangle off-diagonals: a01 = conj(a10), a02 = conj(a20), a12 = conj(a21).
    trk_c  a01  = trk_c_conj(u[1]);
    trk_c  a02  = trk_c_conj(u[2]);
    trk_c  a12  = trk_c_conj(u[5]);

    if (!trk_isfinite_d(d[0]) || !trk_isfinite_d(d[1]) || !trk_isfinite_d(d[2]) ||
        !trk_isfinite_d(a01.re) || !trk_isfinite_d(a01.im) ||
        !trk_isfinite_d(a02.re) || !trk_isfinite_d(a02.im) ||
        !trk_isfinite_d(a12.re) || !trk_isfinite_d(a12.im)) {
        return 0;
    }

    // Eigenvector matrix V = I (column-major: V[col*3 + row])
    trk_c v[9];
    memset(v, 0, sizeof(v));
    v[0].re = 1.0;
    v[4].re = 1.0;
    v[8].re = 1.0;

    static const int pairs[3][2] = { { 0, 1 }, { 0, 2 }, { 1, 2 } };
    for (int sweep = 0; sweep < TRK_JACOBI_SW; ++sweep) {
        const double off_norm = trk_c_norm(a01) + trk_c_norm(a02) + trk_c_norm(a12);
        const double diag_norm = d[0] * d[0] + d[1] * d[1] + d[2] * d[2];
        if (off_norm <= 1e-30 * (diag_norm + 1e-300)) break;

        for (int idx = 0; idx < 3; ++idx) {
            const int p = pairs[idx][0];
            const int q = pairs[idx][1];
            trk_c *   apq_ptr = (idx == 0) ? &a01 : (idx == 1 ? &a02 : &a12);
            const trk_c apq   = *apq_ptr;
            const double r2   = trk_c_norm(apq);
            const double thresh = 1e-30 * (fabs(d[p]) + fabs(d[q]));
            if (r2 <= thresh * thresh) continue;

            const double r   = sqrt(r2);
            const trk_c  ph  = trk_c_scale(apq, 1.0 / r);  // |ph| = 1
            const trk_c  phc = trk_c_conj(ph);

            const double tau = (d[q] - d[p]) / (2.0 * r);
            const double t   = (tau >= 0.0)
                                   ? (1.0 / (tau + sqrt(1.0 + tau * tau)))
                                   : (-1.0 / (-tau + sqrt(1.0 + tau * tau)));
            const double c   = 1.0 / sqrt(1.0 + t * t);
            const double s   = t * c;
            const trk_c  su  = trk_c_scale(ph, s);
            const trk_c  suc = trk_c_scale(phc, s);

            d[p] -= t * r;
            d[q] += t * r;
            *apq_ptr = trk_c_make(0.0, 0.0);

            // Update the remaining 2 off-diagonal entries touching (p, q).
            if (idx == 0) {
                // p=0, q=1, k=2: A[0,2]=a02, A[1,2]=a12 -> A[2,0]=conj(a02), A[2,1]=conj(a12)
                // A'[2,0] = c*A[2,0] - suc*A[2,1] => A'[0,2] = c*a02 - su*a12
                // A'[2,1] = su*A[2,0] + c*A[2,1]  => A'[1,2] = suc*a02 + c*a12
                const trk_c n02 = trk_c_sub(trk_c_scale(a02, c), trk_c_mul(su, a12));
                const trk_c n12 = trk_c_add(trk_c_mul(suc, a02), trk_c_scale(a12, c));
                a02 = n02;
                a12 = n12;
            } else if (idx == 1) {
                // p=0, q=2, k=1: A[1,0]=conj(a01), A[1,2]=a12
                // A'[1,0] = c*conj(a01) - suc*a12 => A'[0,1] = c*a01 - su*conj(a12)
                // A'[1,2] = su*conj(a01) + c*a12
                const trk_c n01 = trk_c_sub(trk_c_scale(a01, c), trk_c_mul(su, trk_c_conj(a12)));
                const trk_c n12 = trk_c_add(trk_c_mul(su, trk_c_conj(a01)), trk_c_scale(a12, c));
                a01 = n01;
                a12 = n12;
            } else {
                // p=1, q=2, k=0: A[0,1]=a01, A[0,2]=a02
                // A'[0,1] = c*a01 - suc*a02
                // A'[0,2] = su*a01 + c*a02
                const trk_c n01 = trk_c_sub(trk_c_scale(a01, c), trk_c_mul(suc, a02));
                const trk_c n02 = trk_c_add(trk_c_mul(su, a01), trk_c_scale(a02, c));
                a01 = n01;
                a02 = n02;
            }

            // Update eigenvector columns p and q: V' = V * G.
            for (int row = 0; row < 3; ++row) {
                const trk_c vp = v[p * 3 + row];
                const trk_c vq = v[q * 3 + row];
                v[p * 3 + row] = trk_c_sub(trk_c_scale(vp, c), trk_c_mul(suc, vq));
                v[q * 3 + row] = trk_c_add(trk_c_mul(su, vp), trk_c_scale(vq, c));
            }
        }
    }

    if (!trk_isfinite_d(d[0]) || !trk_isfinite_d(d[1]) || !trk_isfinite_d(d[2])) {
        return 0;
    }

    // Sort eigenvalues ascending and permute eigenvector columns accordingly.
    int ord[3] = { 0, 1, 2 };
    if (d[ord[0]] > d[ord[1]]) { int tmp = ord[0]; ord[0] = ord[1]; ord[1] = tmp; }
    if (d[ord[1]] > d[ord[2]]) { int tmp = ord[1]; ord[1] = ord[2]; ord[2] = tmp; }
    if (d[ord[0]] > d[ord[1]]) { int tmp = ord[0]; ord[0] = ord[1]; ord[1] = tmp; }

    for (int col = 0; col < 3; ++col) {
        const int src = ord[col];
        e[col]        = d[src];
        u[col * 3 + 0] = v[src * 3 + 0];
        u[col * 3 + 1] = v[src * 3 + 1];
        u[col * 3 + 2] = v[src * 3 + 2];
    }
    return 1;
}

// ---- AuxIVA 2-source update & NEON sufficient statistics --------------------

ORE_INLINE trk_row trk_update_row(trk_row other, trk_cov sums, double scale) {
    const double xx = sums.xx * scale + k_tracks_reg;
    const double yy = sums.yy * scale + k_tracks_reg;
    const trk_c  xy = trk_c_make(sums.xy_r * scale, sums.xy_i * scale);
    const trk_c  h0 = trk_c_add(trk_c_mul(other.a, xy), trk_c_scale(other.b, yy));
    const trk_c  h1 = trk_c_neg(trk_c_add(trk_c_scale(other.a, xx), trk_c_mul(other.b, trk_c_conj(xy))));
    const double s  = xx * trk_c_norm(h0) + yy * trk_c_norm(h1)
                      + 2.0 * trk_c_mul(trk_c_mul(trk_c_conj(h0), xy), h1).re;
    const double g  = 1.0 / sqrt(s > 1e-16 ? s : 1e-16);
    trk_row      r  = { trk_c_scale(trk_c_conj(h0), g), trk_c_scale(trk_c_conj(h1), g) };
    return r;
}

ORE_INLINE void trk_accumulate(
    const double * ORE_RESTRICT p,
    int                         stride,
    int                         width,
    const trk_row *             rows,
    double * ORE_RESTRICT       low,
    double * ORE_RESTRICT       high) {
    const trk_cov u = trk_energy(rows[0]);
    const trk_cov v = trk_energy(rows[1]);
#if ORE_ARM64
    for (int j = 0; j < width; j += 2) {
        const float64x2_t x = vld1q_f64(p + j);
        const float64x2_t y = vld1q_f64(p + stride + j);
        const float64x2_t r = vld1q_f64(p + stride * 2 + j);
        const float64x2_t i = vld1q_f64(p + stride * 3 + j);
        float64x2_t       a = vfmaq_n_f64(vld1q_f64(low + j), x, u.xx);
        float64x2_t       b = vfmaq_n_f64(vld1q_f64(high + j), x, v.xx);
        a                   = vfmaq_n_f64(a, y, u.yy);
        b                   = vfmaq_n_f64(b, y, v.yy);
        a                   = vfmaq_n_f64(a, r, u.xy_r);
        b                   = vfmaq_n_f64(b, r, v.xy_r);
        vst1q_f64(low + j, vfmaq_n_f64(a, i, u.xy_i));
        vst1q_f64(high + j, vfmaq_n_f64(b, i, v.xy_i));
    }
#else
    for (int j = 0; j < width; ++j) {
        low[j]  += p[j] * u.xx + p[stride + j] * u.yy + p[2 * stride + j] * u.xy_r + p[3 * stride + j] * u.xy_i;
        high[j] += p[j] * v.xx + p[stride + j] * v.yy + p[2 * stride + j] * v.xy_r + p[3 * stride + j] * v.xy_i;
    }
#endif
}

ORE_INLINE void trk_weighted(
    const double * ORE_RESTRICT p,
    int                         stride,
    int                         width,
    const double * ORE_RESTRICT low,
    const double * ORE_RESTRICT high,
    trk_cov *                   u,
    trk_cov *                   v) {
#if ORE_ARM64
    float64x2_t ax = vdupq_n_f64(0.0), ay = ax, ar = ax, ai = ax;
    float64x2_t bx = ax, by = ax, br = ax, bi = ax;
    for (int j = 0; j < width; j += 2) {
        const float64x2_t a = vld1q_f64(low + j);
        const float64x2_t b = vld1q_f64(high + j);
        const float64x2_t x = vld1q_f64(p + j);
        const float64x2_t y = vld1q_f64(p + stride + j);
        const float64x2_t r = vld1q_f64(p + 2 * stride + j);
        const float64x2_t i = vld1q_f64(p + 3 * stride + j);
        ax                  = vfmaq_f64(ax, a, x);
        bx                  = vfmaq_f64(bx, b, x);
        ay                  = vfmaq_f64(ay, a, y);
        by                  = vfmaq_f64(by, b, y);
        ar                  = vfmaq_f64(ar, a, r);
        br                  = vfmaq_f64(br, b, r);
        ai                  = vfmaq_f64(ai, a, i);
        bi                  = vfmaq_f64(bi, b, i);
    }
    u->xx   = vaddvq_f64(ax);
    u->yy   = vaddvq_f64(ay);
    u->xy_r = vaddvq_f64(ar);
    u->xy_i = vaddvq_f64(ai);
    v->xx   = vaddvq_f64(bx);
    v->yy   = vaddvq_f64(by);
    v->xy_r = vaddvq_f64(br);
    v->xy_i = vaddvq_f64(bi);
#else
    double a[4] = { 0, 0, 0, 0 }, b[4] = { 0, 0, 0, 0 };
    for (int i = 0; i < 4; ++i) {
        const double * row = p + (size_t) i * (size_t) stride;
        for (int j = 0; j < width; ++j) {
            a[i] += row[j] * low[j];
            b[i] += row[j] * high[j];
        }
    }
    u->xx   = a[0];
    u->yy   = a[1];
    u->xy_r = a[2];
    u->xy_i = a[3];
    v->xx   = b[0];
    v->yy   = b[1];
    v->xy_r = b[2];
    v->xy_i = b[3];
#endif
}

// ---- Core solver ------------------------------------------------------------

static int trk_overlap(const void *a, size_t na, const void *b, size_t nb) {
    const uintptr_t x = (uintptr_t) a, y = (uintptr_t) b;
    return x <= y ? y - x < na : x - y < nb;
}

static ore_tracks_status trk_solve(
    const float * const ch[3],
    int32_t             n,
    double *            out0,
    double *            out1,
    ore_tracks_report * rep) {
    if (!ch[0] || !ch[1] || !ch[2] || !out0 || !out1 || out0 == out1 || n < 0) {
        return ORE_TRACKS_INVALID;
    }
    if (n < ORE_TRACKS_MIN_SAMPLES || n > ORE_TRACKS_MAX_SAMPLES) {
        // Still validate finiteness on invalid durations only if caller passed valid lengths;
        // match aux.cpp exact status precedence (duration before sample scan).
        return ORE_TRACKS_DURATION;
    }

    const size_t in_bytes = (size_t) n * sizeof(float), out_bytes = (size_t) n * sizeof(double);
    if (trk_overlap(out0, out_bytes, out1, out_bytes)) return ORE_TRACKS_INVALID;
    for (int c = 0; c < 3; ++c) {
        if (trk_overlap(ch[c], in_bytes, out0, out_bytes) ||
            trk_overlap(ch[c], in_bytes, out1, out_bytes)) return ORE_TRACKS_INVALID;
    }

    double chan[3] = { 0.0, 0.0, 0.0 };
    for (int c = 0; c < 3; ++c) {
        double        s   = 0.0;
        const float * src = ch[c];
        for (int32_t i = 0; i < n; ++i) {
            const float v = src[i];
            if (!trk_isfinite_f(v)) return ORE_TRACKS_INVALID;
            // Same float multiplication and double reduction as split.py / aux.cpp.
            s += (double) (v * v);
        }
        if (!trk_isfinite_d(s)) return ORE_TRACKS_INVALID;
        chan[c] = sqrt(s / (double) n);
    }
    double lo = chan[0], hi = chan[0];
    for (int c = 1; c < 3; ++c) {
        if (chan[c] < lo) lo = chan[c];
        if (chan[c] > hi) hi = chan[c];
    }
    if (lo < 1e-5 || lo < 0.12 * hi) return ORE_TRACKS_LEVEL;

    const int    frames = (n + TRK_H - 1) / TRK_H + 1;
    const int    width  = (frames + 1) & ~1;
    const int    stride = ((width + 7) / 8) * 8 + 2;
    const size_t cells  = (size_t) TRK_F * (size_t) stride;
    rep->frames         = frames;

    ore_tracks_status status   = ORE_TRACKS_MEMORY;
    trk_fft_plan *    plan     = (trk_fft_plan *) ore_alloc(sizeof(trk_fft_plan));
    trk_c *           z[3]     = { NULL, NULL, NULL };
    trk_bin *         bins     = NULL;
    int *             active   = NULL;
    double *          moments  = NULL;
    double *          low      = NULL;
    double *          high     = NULL;

    if (!plan) goto done;
    trk_fft_init(plan);

    for (int c = 0; c < 3; ++c) {
        z[c] = (trk_c *) ore_alloc(cells * sizeof(trk_c));
        if (!z[c]) goto done;
    }
    bins = (trk_bin *) ore_alloc((size_t) TRK_F * sizeof(trk_bin));
    if (!bins) goto done;

    rep->workspace_bytes = 3 * (uint64_t) (cells * sizeof(trk_c))
                           + (uint64_t) (TRK_F * sizeof(trk_bin));

    // Forward STFT for all 3 channels.
    double re[TRK_HALF];
    double im[TRK_HALF];
    for (int c = 0; c < 3; ++c) {
        const double  scale = 1.0 / (chan[c] * plan->win_sum);
        const float * src   = ch[c];
        for (int j = 0; j < frames; ++j) {
            const int origin = j * TRK_H - TRK_N / 2;
            for (int i = 0; i < TRK_N; i += 2) {
                const int t0 = origin + i;
                const int t1 = t0 + 1;
                re[i / 2]    = ((uint32_t) t0 < (uint32_t) n) ? ((double) src[t0] * scale * plan->win[i]) : 0.0;
                im[i / 2]    = ((uint32_t) t1 < (uint32_t) n) ? ((double) src[t1] * scale * plan->win[i + 1]) : 0.0;
            }
            trk_rfft1024_col(plan, re, im, z[c] + j, stride);
        }
    }

    // 3x3 Hermitian covariance + eigendecomposition per frequency bin.
    double       top        = 0.0;
    double       second     = 0.0;
    double       peak_power = 0.0;
    const double inv_frames = 1.0 / (double) frames;
    for (int k = 0; k < TRK_F; ++k) {
        trk_bin * bin = &bins[k];
        bin->w[0].a   = trk_c_make(1.0, 0.0);
        bin->w[0].b   = trk_c_make(0.0, 0.0);
        bin->w[1].a   = trk_c_make(0.0, 0.0);
        bin->w[1].b   = trk_c_make(1.0, 0.0);
        trk_c * u     = bin->u;
        const int row_base = k * stride;
        for (int j = row_base; j < row_base + frames; ++j) {
            const trk_c  a  = z[0][j];
            const trk_c  b  = z[1][j];
            const trk_c  c_ = z[2][j];
            const double aa = trk_c_norm(a);
            const double bb = trk_c_norm(b);
            const double cc = trk_c_norm(c_);
            if (aa > peak_power) peak_power = aa;
            if (bb > peak_power) peak_power = bb;
            if (cc > peak_power) peak_power = cc;
            u[0].re += aa;
            u[4].re += bb;
            u[8].re += cc;
            u[1]     = trk_c_add(u[1], trk_c_mul_conj(b, a));
            u[2]     = trk_c_add(u[2], trk_c_mul_conj(c_, a));
            u[5]     = trk_c_add(u[5], trk_c_mul_conj(c_, b));
        }
        for (int q = 0; q < 9; ++q) {
            u[q] = trk_c_scale(u[q], inv_frames);
        }
        if (!trk_eigh3(u, bin->e) || !trk_isfinite_d(bin->e[1]) || !trk_isfinite_d(bin->e[2])) {
            status = ORE_TRACKS_DECOMPOSITION;
            goto done;
        }
        top += bin->e[2];
        second += bin->e[1];
    }
    if (second < top * 1e-5) {
        status = ORE_TRACKS_RANK;
        goto done;
    }

    // Active bin selection + 2-component PCA whitening.
    const double smallest = (peak_power * 1e-12 > 1e-22) ? (peak_power * 1e-12) : 1e-22;
    active = (int *) ore_alloc((size_t) TRK_F * sizeof(int));
    if (!active) {
        status = ORE_TRACKS_MEMORY;
        goto done;
    }
    int n_active = 0;
    for (int k = 0; k < TRK_F; ++k) {
        trk_bin *    bin = &bins[k];
        const double p   = bin->e[2] > smallest ? bin->e[2] : smallest;
        const double q   = bin->e[1] > smallest ? bin->e[1] : smallest;
        const int    row_base = k * stride;
        if (p <= 100.0 * smallest || q <= p * 1e-6) {
            memset(z[0] + row_base, 0, (size_t) frames * sizeof(trk_c));
            continue;
        }
        active[n_active++] = k;
        const double su    = sqrt(p);
        const double sv    = sqrt(q);
        bin->back.a        = trk_c_scale(bin->u[6], su);
        bin->back.b        = trk_c_scale(bin->u[3], sv);

        trk_c basis[2][3];
        for (int c = 0; c < 3; ++c) {
            basis[0][c] = trk_c_scale(trk_c_conj(bin->u[6 + c]), 1.0 / su);
            basis[1][c] = trk_c_scale(trk_c_conj(bin->u[3 + c]), 1.0 / sv);
        }
        for (int j = row_base; j < row_base + frames; ++j) {
            const trk_c a = z[0][j], b = z[1][j], c_ = z[2][j];
            z[0][j] = trk_c_add(
                trk_c_add(trk_c_mul(basis[0][0], a), trk_c_mul(basis[0][1], b)),
                trk_c_mul(basis[0][2], c_));
            z[1][j] = trk_c_add(
                trk_c_add(trk_c_mul(basis[1][0], a), trk_c_mul(basis[1][1], b)),
                trk_c_mul(basis[1][2], c_));
        }
    }
    rep->active_bins = n_active;
    if (n_active < TRK_F / 10) {
        status = ORE_TRACKS_BANDWIDTH;
        goto done;
    }

    // Release 3rd channel spectrum before allocating moment workspace (matching aux.cpp peak RAM).
    ore_free(z[2]);
    z[2] = NULL;

    // Precompute 4 real quadratic moments per active bin and run 12 AuxIVA updates.
    const size_t moment_elems = (size_t) n_active * 4u * (size_t) stride;
    moments = (double *) ore_alloc(moment_elems * sizeof(double));
    low     = (double *) ore_alloc((size_t) width * sizeof(double));
    high    = (double *) ore_alloc((size_t) width * sizeof(double));
    if (!moments || !low || !high) {
        status = ORE_TRACKS_MEMORY;
        goto done;
    }
    {
        const uint64_t phase2_bytes = 2 * (uint64_t) (cells * sizeof(trk_c))
                                      + (uint64_t) (TRK_F * sizeof(trk_bin))
                                      + (uint64_t) (TRK_F * sizeof(int))
                                      + (uint64_t) ((moment_elems + 2u * (size_t) width) * sizeof(double));
        if (phase2_bytes > rep->workspace_bytes) rep->workspace_bytes = phase2_bytes;
    }

    for (int q = 0; q < n_active; ++q) {
        double *  pm     = moments + (size_t) q * 4u * (size_t) stride;
        const int offset = active[q] * stride;
        for (int j = 0; j < frames; ++j) {
            const trk_cov row  = trk_powers(z[0][offset + j], z[1][offset + j]);
            pm[j]              = row.xx;
            pm[stride + j]     = row.yy;
            pm[2 * stride + j] = row.xy_r;
            pm[3 * stride + j] = row.xy_i;
        }
    }

    const double inv_active = 1.0 / (double) n_active;
    for (int r = 0; r < TRK_K; ++r) {
        memset(low, 0, (size_t) width * sizeof(double));
        memset(high, 0, (size_t) width * sizeof(double));
        for (int q = 0; q < n_active; ++q) {
            trk_accumulate(
                moments + (size_t) q * 4u * (size_t) stride,
                stride, width, bins[active[q]].w, low, high);
        }
        for (int j = 0; j < width; ++j) {
            const double lv = low[j] * inv_active;
            const double hv = high[j] * inv_active;
            low[j]          = 1.0 / (lv > k_tracks_floor_power ? lv : k_tracks_floor_power);
            high[j]         = 1.0 / (hv > k_tracks_floor_power ? hv : k_tracks_floor_power);
        }
        for (int q = 0; q < n_active; ++q) {
            trk_cov p0, p1;
            trk_weighted(
                moments + (size_t) q * 4u * (size_t) stride,
                stride, width, low, high, &p0, &p1);
            trk_row * w = bins[active[q]].w;
            w[0]        = trk_update_row(w[1], p0, inv_frames);
            w[1]        = trk_update_row(w[0], p1, inv_frames);
        }
    }

    ore_free(moments);
    ore_free(low);
    ore_free(high);
    moments = low = high = NULL;

    // Project onto channel 0 difference spectrum; shared residual cancels.
    for (int q = 0; q < n_active; ++q) {
        const int       k     = active[q];
        const trk_bin * bin   = &bins[k];
        const trk_row   left  = bin->w[0];
        const trk_row   right = bin->w[1];
        const trk_c     det   = trk_c_sub(trk_c_mul(left.a, right.b), trk_c_mul(left.b, right.a));
        const double    dn    = trk_c_norm(det);
        if (!trk_isfinite_d(dn) || dn < 1e-16) {
            status = ORE_TRACKS_SINGULAR;
            goto done;
        }
        const trk_c i0 = trk_c_div(
            trk_c_sub(trk_c_mul(bin->back.a, right.b), trk_c_mul(bin->back.b, right.a)), det);
        const trk_c i1 = trk_c_div(
            trk_c_sub(trk_c_mul(bin->back.b, left.a), trk_c_mul(bin->back.a, left.b)), det);
        const trk_c m0 = trk_c_sub(trk_c_mul(i0, left.a), trk_c_mul(i1, right.a));
        const trk_c m1 = trk_c_sub(trk_c_mul(i0, left.b), trk_c_mul(i1, right.b));
        const int   row_base = k * stride;
        for (int j = row_base; j < row_base + frames; ++j) {
            z[0][j] = trk_c_add(trk_c_mul(m0, z[0][j]), trk_c_mul(m1, z[1][j]));
        }
    }

    // Single inverse STFT of the track difference, with squared-window OLA normalization.
    memset(out0, 0, (size_t) n * sizeof(double));
    memset(out1, 0, (size_t) n * sizeof(double));
    for (int j = 0; j < frames; ++j) {
        trk_irfft1024_col(plan, z[0] + j, stride, re, im);
        const int start = j * TRK_H - TRK_N / 2;
        const int first = (-start > 0) ? -start : 0;
        const int last  = (n - start < TRK_N) ? (n - start) : TRK_N;
        for (int i = first; i < last; ++i) {
            const double y = (i & 1) ? im[i / 2] : re[i / 2];
            const double w = plan->win[i];
            out0[start + i] += y * w;
            out1[start + i] += w * w;
        }
    }

    // Reconstruct exact sum-preserving pair: track0 = (mic0 + delta)/2, track1 = mic0 - track0.
    // `trk_irfft1024_col` returns 512 * true IDFT, so dividing by 512 (= TRK_HALF) restores scale.
    const double  gain = chan[0] * plan->win_sum / (double) TRK_HALF;
    const float * mic0 = ch[0];
    for (int32_t j = 0; j < n; ++j) {
        const double orig  = (double) mic0[j];
        const double delta = out0[j] * gain / out1[j];
        if (!trk_isfinite_d(delta)) {
            status = ORE_TRACKS_SINGULAR;
            goto done;
        }
        double a = 0.5 * (orig + delta);
        double b = orig - a;
        if (a + b != orig) {
            ++rep->adjusted_samples;
            a = (double) (float) a;
            b = orig - a;
        }
        const double se = fabs((a + b) - orig);
        if (se > rep->sum_error) rep->sum_error = se;
        const double aa = fabs(a), bb = fabs(b);
        const double pk = aa > bb ? aa : bb;
        if (pk > rep->peak) rep->peak = pk;
        out0[j] = a;
        out1[j] = b;
    }

    if (rep->peak > 1.5) {
        status = ORE_TRACKS_CLIP;
        goto done;
    }
    if (rep->sum_error != 0.0) {
        status = ORE_TRACKS_SUM;
        goto done;
    }
    status = ORE_TRACKS_OK;

done:
    ore_free(high);
    ore_free(low);
    ore_free(moments);
    ore_free(active);
    ore_free(bins);
    ore_free(z[2]);
    ore_free(z[1]);
    ore_free(z[0]);
    ore_free(plan);
    return status;
}

ore_tracks_status ore_tracks_split(
    const float *       xyz,
    int32_t             n,
    double *            out,
    ore_tracks_report * report) {
    ore_tracks_report local;
    memset(&local, 0, sizeof(local));
    ore_tracks_status status;
    if (!xyz || !out || n < 0) {
        status = ORE_TRACKS_INVALID;
    } else if (n < ORE_TRACKS_MIN_SAMPLES || n > ORE_TRACKS_MAX_SAMPLES) {
        status = ORE_TRACKS_DURATION;
    } else {
        const float * const ch[3] = { xyz, xyz + n, xyz + (size_t) 2 * (size_t) n };
        status = trk_solve(ch, n, out, out + n, &local);
    }
    if (report) *report = local;
    return status;
}

ore_tracks_status ore_tracks_split_planar(
    const float * const * in_planar,
    int32_t               n,
    double *              out_track0,
    double *              out_track1,
    ore_tracks_report *   report) {
    ore_tracks_report local;
    memset(&local, 0, sizeof(local));
    ore_tracks_status status;
    if (!in_planar || !out_track0 || !out_track1 || out_track0 == out_track1 || n < 0) {
        status = ORE_TRACKS_INVALID;
    } else if (n < ORE_TRACKS_MIN_SAMPLES || n > ORE_TRACKS_MAX_SAMPLES) {
        status = ORE_TRACKS_DURATION;
    } else {
        const float * const ch[3] = { in_planar[0], in_planar[1], in_planar[2] };
        status = trk_solve(ch, n, out_track0, out_track1, &local);
    }
    if (report) *report = local;
    return status;
}
