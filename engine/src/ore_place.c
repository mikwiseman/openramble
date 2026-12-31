// ore_place.c - Learned 3-microphone place (seat steering + spatial reference)
// and per-80ms acoustic & 3-mic spatial signs over PersonsQuarter.
//
// Plain C11, zero external dependencies, no global mutable state, no malloc in
// inner loops, allowed math symbols only (check-symbols.sh clean).
#include "ore_place_internal.h"

#include <math.h>
#include <stdlib.h>
#include <string.h>

#define PLC_PI          3.14159265358979323846
#define PLC_INV_LN10    0.43429448190325182765
#define PLC_FFT_48K     1024
#define PLC_BINS_48K    (PLC_FFT_48K / 2 + 1)
#define PLC_FFT_16K     512
#define PLC_HOP_16K     128
#define PLC_BINS_16K    ORE_SEAT_BINS
#define PLC_MAX_TAKES   8
#define PLC_MAX_N48     (120 * 48000)
#define PLC_FILE_VER    1u
#define PLC_HDR_BYTES   56u
#define PLC_PACKED_BIN  27u  /* 4-byte float32 scale + 23-byte 9x20-bit signed fixed point */

static const uint8_t PLC_MAGIC[8] = { 'O', 'R', 'E', 'P', 'L', 'C', '0', '1' };

// ---- SHA-256 (FIPS 180-4) ---------------------------------------------------

static const uint32_t plc_sha_k[64] = {
    0x428a2f98u, 0x71374491u, 0xb5c0fbcfu, 0xe9b5dba5u, 0x3956c25bu, 0x59f111f1u, 0x923f82a4u, 0xab1c5ed5u,
    0xd807aa98u, 0x12835b01u, 0x243185beu, 0x550c7dc3u, 0x72be5d74u, 0x80deb1feu, 0x9bdc06a7u, 0xc19bf174u,
    0xe49b69c1u, 0xefbe4786u, 0x0fc19dc6u, 0x240ca1ccu, 0x2de92c6fu, 0x4a7484aau, 0x5cb0a9dcu, 0x76f988dau,
    0x983e5152u, 0xa831c66du, 0xb00327c8u, 0xbf597fc7u, 0xc6e00bf3u, 0xd5a79147u, 0x06ca6351u, 0x14292967u,
    0x27b70a85u, 0x2e1b2138u, 0x4d2c6dfcu, 0x53380d13u, 0x650a7354u, 0x766a0abbu, 0x81c2c92eu, 0x92722c85u,
    0xa2bfe8a1u, 0xa81a664bu, 0xc24b8b70u, 0xc76c51a3u, 0xd192e819u, 0xd6990624u, 0xf40e3585u, 0x106aa070u,
    0x19a4c116u, 0x1e376c08u, 0x2748774cu, 0x34b0bcb5u, 0x391c0cb3u, 0x4ed8aa4au, 0x5b9cca4fu, 0x682e6ff3u,
    0x748f82eeu, 0x78a5636fu, 0x84c87814u, 0x8cc70208u, 0x90befffau, 0xa4506cebu, 0xbef9a3f7u, 0xc67178f2u
};

static uint32_t plc_rotr(uint32_t x, unsigned n) { return (x >> n) | (x << (32u - n)); }

static void plc_sha_block(uint32_t st[8], const uint8_t blk[64]) {
    uint32_t w[64];
    for (int i = 0; i < 16; ++i) {
        w[i] = ((uint32_t) blk[i * 4] << 24) | ((uint32_t) blk[i * 4 + 1] << 16) |
               ((uint32_t) blk[i * 4 + 2] << 8) | (uint32_t) blk[i * 4 + 3];
    }
    for (int i = 16; i < 64; ++i) {
        const uint32_t s0 = plc_rotr(w[i - 15], 7) ^ plc_rotr(w[i - 15], 18) ^ (w[i - 15] >> 3);
        const uint32_t s1 = plc_rotr(w[i - 2], 17) ^ plc_rotr(w[i - 2], 19) ^ (w[i - 2] >> 10);
        w[i] = w[i - 16] + s0 + w[i - 7] + s1;
    }
    uint32_t a = st[0], b = st[1], c = st[2], d = st[3], e = st[4], f = st[5], g = st[6], h = st[7];
    for (int i = 0; i < 64; ++i) {
        const uint32_t S1 = plc_rotr(e, 6) ^ plc_rotr(e, 11) ^ plc_rotr(e, 25);
        const uint32_t ch = (e & f) ^ ((~e) & g);
        const uint32_t t1 = h + S1 + ch + plc_sha_k[i] + w[i];
        const uint32_t S0 = plc_rotr(a, 2) ^ plc_rotr(a, 13) ^ plc_rotr(a, 22);
        const uint32_t mj = (a & b) ^ (a & c) ^ (b & c);
        const uint32_t t2 = S0 + mj;
        h = g; g = f; f = e; e = d + t1;
        d = c; c = b; b = a; a = t1 + t2;
    }
    st[0] += a; st[1] += b; st[2] += c; st[3] += d;
    st[4] += e; st[5] += f; st[6] += g; st[7] += h;
}

void ore_place_sha256(const uint8_t * data, size_t len, uint8_t out[32]) {
    uint32_t st[8] = {
        0x6a09e667u, 0xbb67ae85u, 0x3c6ef372u, 0xa54ff53au,
        0x510e527fu, 0x9b05688cu, 0x1f83d9abu, 0x5be0cd19u
    };
    size_t off = 0;
    while (off + 64u <= len) { plc_sha_block(st, data + off); off += 64u; }
    uint8_t tail[128];
    memset(tail, 0, sizeof(tail));
    const size_t rem = len - off;
    if (rem > 0u) memcpy(tail, data + off, rem);
    tail[rem] = 0x80u;
    const size_t pad = (rem < 56u) ? 64u : 128u;
    const uint64_t bits = (uint64_t) len * 8u;
    for (int i = 0; i < 8; ++i) tail[pad - 8u + (size_t) i] = (uint8_t) (bits >> (56 - 8 * i));
    plc_sha_block(st, tail);
    if (pad == 128u) plc_sha_block(st, tail + 64);
    for (int i = 0; i < 8; ++i) {
        out[i * 4]     = (uint8_t) (st[i] >> 24);
        out[i * 4 + 1] = (uint8_t) (st[i] >> 16);
        out[i * 4 + 2] = (uint8_t) (st[i] >> 8);
        out[i * 4 + 3] = (uint8_t) st[i];
    }
}

// ---- Basic DSP helpers (exact sim7.c formulas) ------------------------------

static double plc_sinc(double x) {
    if (fabs(x) < 1e-12) return 1.0;
    const double px = PLC_PI * x;
    return sin(px) / px;
}

static void plc_init_ref45(float k45[45]) {
    double s = 0.0;
    for (int i = 0; i < 45; ++i) {
        const double w = 0.42 - 0.5 * cos(2.0 * PLC_PI * i / 44.0) + 0.08 * cos(4.0 * PLC_PI * i / 44.0);
        const float tap = (float) (0.3 * plc_sinc(0.3 * (double) (i - 22)) * w);
        k45[i] = tap;
        s += (double) tap;
    }
    const float inv = 1.0f / (float) s;
    for (int i = 0; i < 45; ++i) k45[i] *= inv;
}

void ore_place_decimate48(const float * x48, int n48, float * y16) {
    if (!x48 || !y16 || n48 < 3) return;
    float k45[45];
    plc_init_ref45(k45);
    const int n16 = n48 / 3;
    for (int j = 0; j < n16; ++j) {
        const int center = j * 3;
        float acc = 0.0f;
        if (center >= 22 && center + 22 < n48) {
            const float * p = x48 + center - 22;
            for (int k = 0; k < 45; ++k) acc += p[k] * k45[k];
        } else {
            for (int k = 0; k < 45; ++k) {
                const int idx = center + k - 22;
                if (idx >= 0 && idx < n48) acc += x48[idx] * k45[k];
            }
        }
        y16[j] = acc;
    }
}

void ore_place_raise(const float * in, float * out, int n) {
    if (!in || !out || n <= 0) return;
    for (int i = 0; i < n; ++i) {
        const float v  = in[i] * 28.0f;
        const float av = fabsf(v);
        const float q  = av - 0.7f;
        if (q <= 0.0f) {
            out[i] = v;
        } else {
            const float mag = 0.7f + 0.3f * tanhf(q / 0.3f);
            out[i] = (v >= 0.0f) ? mag : -mag;
        }
    }
}

void ore_place_give_way(const float * beam, const float * first, float * out, int n) {
    if (!beam || !first || !out || n <= 0) return;
    const int nb = (n + 63) / 64;
    float * vb   = (float *) calloc((size_t) (nb + 3), sizeof(float));
    float * vf   = (float *) calloc((size_t) (nb + 3), sizeof(float));
    float * hb   = (float *) calloc((size_t) nb, sizeof(float));
    float * hf   = (float *) calloc((size_t) nb, sizeof(float));
    uint8_t * hz = (uint8_t *) calloc((size_t) (nb + 3), 1);
    float * fac  = (float *) malloc((size_t) nb * sizeof(float));
    if (!vb || !vf || !hb || !hf || !hz || !fac) {
        memcpy(out, first, (size_t) n * sizeof(float));
        free(vb); free(vf); free(hb); free(hf); free(hz); free(fac);
        return;
    }
    for (int b = 0; b < nb; ++b) {
        const int i0 = b * 64, i1 = (i0 + 64 < n) ? (i0 + 64) : n;
        const float inv = 1.0f / (float) (i1 - i0);
        float sb = 0.0f, sf = 0.0f;
        for (int i = i0; i < i1; ++i) { sb += beam[i] * beam[i]; sf += first[i] * first[i]; }
        vb[b + 3] = sb * inv;
        vf[b + 3] = sf * inv;
    }
    int any = 0;
    for (int b = 0; b < nb; ++b) {
        hb[b] = vb[b] + vb[b + 1] + vb[b + 2] + vb[b + 3];
        hf[b] = vf[b] + vf[b + 1] + vf[b + 2] + vf[b + 3];
        const float lim = 2.0f * hf[b] + 1e-9f;
        if (hb[b] > lim) {
            hz[b]  = 1u;
            fac[b] = sqrtf(lim / hb[b]);
            any    = 1;
        } else {
            fac[b] = 1.0f;
        }
    }
    if (!any) {
        memcpy(out, beam, (size_t) n * sizeof(float));
    } else {
        float v = 0.0f;
        for (int b = 0; b < nb; ++b) {
            const int gives = hz[b] || hz[b + 1] || hz[b + 2] || hz[b + 3];
            const int i0 = b * 64, i1 = (i0 + 64 < n) ? (i0 + 64) : n;
            const float step = (gives ? 1.0f : -1.0f) / 160.0f;
            for (int i = i0; i < i1; ++i) {
                v += step;
                if (v < 0.0f) v = 0.0f;
                if (v > 1.0f) v = 1.0f;
                out[i] = beam[i] * fac[b] * (1.0f - v) + first[i] * v;
            }
        }
    }
    free(vb); free(vf); free(hb); free(hf); free(hz); free(fac);
}

// ---- Radix-2 FFTs (float for signs, double for place.py STFT) ---------------

static void fft_radix2_f(float * re, float * im, int n, int inverse) {
    int j = 0;
    for (int i = 1; i < n; ++i) {
        int bit = n >> 1;
        for (; j & bit; bit >>= 1) j ^= bit;
        j ^= bit;
        if (i < j) {
            float tr = re[i]; re[i] = re[j]; re[j] = tr;
            float ti = im[i]; im[i] = im[j]; im[j] = ti;
        }
    }
    const double sign = inverse ? 2.0 * PLC_PI : -2.0 * PLC_PI;
    for (int len = 2; len <= n; len <<= 1) {
        const int half = len >> 1;
        const double ang = sign / (double) len;
        const float wlr = (float) cos(ang), wli = (float) sin(ang);
        for (int i = 0; i < n; i += len) {
            float wr = 1.0f, wi = 0.0f;
            for (int k = 0; k < half; ++k) {
                const int u = i + k, v = u + half;
                const float tr = wr * re[v] - wi * im[v];
                const float ti = wr * im[v] + wi * re[v];
                re[v] = re[u] - tr; im[v] = im[u] - ti;
                re[u] += tr;        im[u] += ti;
                const float nwr = wr * wlr - wi * wli;
                wi = wr * wli + wi * wlr;
                wr = nwr;
            }
        }
    }
    if (inverse) {
        const float inv = 1.0f / (float) n;
        for (int i = 0; i < n; ++i) { re[i] *= inv; im[i] *= inv; }
    }
}

static void fft512_d(double re[512], double im[512], const double tw_r[256], const double tw_i[256], const int rev[512]) {
    for (int i = 0; i < 512; ++i) {
        const int j = rev[i];
        if (j > i) {
            double a = re[i], b = im[i];
            re[i] = re[j]; im[i] = im[j];
            re[j] = a;     im[j] = b;
        }
    }
    for (int len = 2; len <= 512; len <<= 1) {
        const int half = len >> 1, step = 512 / len;
        for (int i = 0; i < 512; i += len) {
            for (int k = 0; k < half; ++k) {
                const double wr = tw_r[k * step], wi = tw_i[k * step];
                const int u = i + k, v = u + half;
                const double tr = wr * re[v] - wi * im[v];
                const double ti = wr * im[v] + wi * re[v];
                re[v] = re[u] - tr; im[v] = im[u] - ti;
                re[u] += tr;        im[u] += ti;
            }
        }
    }
}

static int cmp_float_asc(const void * a, const void * b) {
    const float x = *(const float *) a, y = *(const float *) b;
    return (x > y) - (x < y);
}

static int cmp_double_asc(const void * a, const void * b) {
    const double x = *(const double *) a, y = *(const double *) b;
    return (x > y) - (x < y);
}

// ---- 3x3 Hermitian Jacobi eigensolver (simple, unconditionally stable) ------

void ore_place_herm3_top_eigvec(const double h[9], double out_re[3], double out_im[3], double * out_eval) {
    double ar[3][3] = {
        { h[0], h[3], h[5] },
        { h[3], h[1], h[7] },
        { h[5], h[7], h[2] }
    };
    double ai[3][3] = {
        {  0.0,  h[4],  h[6] },
        { -h[4], 0.0,   h[8] },
        { -h[6], -h[8], 0.0  }
    };
    double vr[3][3] = { { 1, 0, 0 }, { 0, 1, 0 }, { 0, 0, 1 } };
    double vi[3][3] = { { 0, 0, 0 }, { 0, 0, 0 }, { 0, 0, 0 } };

    for (int i = 0; i < 9; ++i) {
        if (!isfinite(h[i])) {
            out_re[0] = 1.0; out_re[1] = 0.0; out_re[2] = 0.0;
            out_im[0] = 0.0; out_im[1] = 0.0; out_im[2] = 0.0;
            if (out_eval) *out_eval = 0.0;
            return;
        }
    }

    static const int pairs[3][2] = { { 0, 1 }, { 0, 2 }, { 1, 2 } };
    for (int sweep = 0; sweep < 30; ++sweep) {
        double off_max = 0.0;
        for (int idx = 0; idx < 3; ++idx) {
            const int p = pairs[idx][0], q = pairs[idx][1];
            const double zr = ar[p][q], zi = ai[p][q];
            const double r = sqrt(zr * zr + zi * zi);
            if (r > off_max) off_max = r;
            const double scale = fabs(ar[p][p]) + fabs(ar[q][q]) + 1e-30;
            if (r <= 1e-15 * scale) continue;

            // Phase u = z / r; rotate columns (p,q) by U = [[c, -s*u], [s*conj(u), c]]
            // Off-diagonal becomes u * (r*(c^2 - s^2) + c*s*(b - a)) = 0 => t^2 - 2*tau*t - 1 = 0
            const double ur = zr / r, ui = zi / r;
            const double tau = (ar[q][q] - ar[p][p]) / (2.0 * r);
            const double t   = (tau >= 0.0 ? -1.0 : 1.0) / (fabs(tau) + sqrt(1.0 + tau * tau));
            const double c   = 1.0 / sqrt(1.0 + t * t);
            const double s   = t * c;

            // Apply A <- U^H A U
            const int k = 3 - p - q;
            const double app = ar[p][p], aqq = ar[q][q];
            ar[p][p] = c * c * app + s * s * aqq + 2.0 * c * s * r;
            ar[q][q] = s * s * app + c * c * aqq - 2.0 * c * s * r;
            ar[p][q] = ar[q][p] = 0.0;
            ai[p][q] = ai[q][p] = 0.0;

            // Row k: a'_{kp} = c*a_{kp} + s*conj(u)*a_{kq}; a'_{kq} = -s*u*a_{kp} + c*a_{kq}
            const double kpr = ar[k][p], kpi = ai[k][p];
            const double kqr = ar[k][q], kqi = ai[k][q];
            const double cu_qr = ur * kqr + ui * kqi;
            const double cu_qi = ur * kqi - ui * kqr;
            const double u_pr  = ur * kpr - ui * kpi;
            const double u_pi  = ur * kpi + ui * kpr;
            ar[k][p] = c * kpr + s * cu_qr; ai[k][p] = c * kpi + s * cu_qi;
            ar[k][q] = -s * u_pr + c * kqr; ai[k][q] = -s * u_pi + c * kqi;
            ar[p][k] = ar[k][p]; ai[p][k] = -ai[k][p];
            ar[q][k] = ar[k][q]; ai[q][k] = -ai[k][q];

            // Accumulate V <- V U (same column combination on each row i)
            for (int i = 0; i < 3; ++i) {
                const double vpr = vr[i][p], vpi = vi[i][p];
                const double vqr = vr[i][q], vqi = vi[i][q];
                const double cu_vqr = ur * vqr + ui * vqi;
                const double cu_vqi = ur * vqi - ui * vqr;
                const double u_vpr  = ur * vpr - ui * vpi;
                const double u_vpi  = ur * vpi + ui * vpr;
                vr[i][p] = c * vpr + s * cu_vqr; vi[i][p] = c * vpi + s * cu_vqi;
                vr[i][q] = -s * u_vpr + c * vqr; vi[i][q] = -s * u_vpi + c * vqi;
            }
        }
        const double diag_scale = fabs(ar[0][0]) + fabs(ar[1][1]) + fabs(ar[2][2]) + 1e-30;
        if (off_max <= 1e-14 * diag_scale) break;
    }

    int best = 0;
    if (ar[1][1] > ar[best][best]) best = 1;
    if (ar[2][2] > ar[best][best]) best = 2;

    double nrm = 0.0;
    for (int i = 0; i < 3; ++i) {
        out_re[i] = vr[i][best];
        out_im[i] = vi[i][best];
        nrm += out_re[i] * out_re[i] + out_im[i] * out_im[i];
    }
    if (nrm <= 1e-30 || !isfinite(nrm)) {
        out_re[0] = 1.0; out_re[1] = 0.0; out_re[2] = 0.0;
        out_im[0] = 0.0; out_im[1] = 0.0; out_im[2] = 0.0;
    } else {
        const double inv = 1.0 / sqrt(nrm);
        for (int i = 0; i < 3; ++i) { out_re[i] *= inv; out_im[i] *= inv; }
    }
    if (out_eval) *out_eval = ar[best][best];
}

// ---- Spatial signs (cleaned from in/signs.c, check-symbols.sh safe) ---------

typedef struct {
    double p[3][PLC_BINS_48K];
    double c01_r[PLC_BINS_48K], c01_i[PLC_BINS_48K];
    double c02_r[PLC_BINS_48K], c02_i[PLC_BINS_48K];
    double c12_r[PLC_BINS_48K], c12_i[PLC_BINS_48K];
    int    frames;
} plc_csd;

static void plc_make_hann_sym(float * w, int n) {
    for (int i = 0; i < n; ++i) w[i] = (float) (0.5 - 0.5 * cos(2.0 * PLC_PI * (double) i / (double) (n - 1)));
}

static void plc_init_rtf_bands(int lo_bin[ORE_PLACE_RTF_BANDS], int hi_bin[ORE_PLACE_RTF_BANDS]) {
    const double f0 = 800.0, f1 = 6000.0, df = 48000.0 / (double) PLC_FFT_48K;
    const double lratio = log(f1 / f0);
    for (int b = 0; b < ORE_PLACE_RTF_BANDS; ++b) {
        const double a = f0 * exp(lratio * (double) b / (double) ORE_PLACE_RTF_BANDS);
        const double c = f0 * exp(lratio * (double) (b + 1) / (double) ORE_PLACE_RTF_BANDS);
        int i0 = (int) floor(a / df);
        int i1 = (int) ceil(c / df);
        if (i0 < 1) i0 = 1;
        if (i1 <= i0) i1 = i0 + 1;
        if (i1 >= PLC_BINS_48K) i1 = PLC_BINS_48K - 1;
        lo_bin[b] = i0;
        hi_bin[b] = i1;
    }
}

static void plc_nominal_front_ref(ore_place_sref * ref) {
    memset(ref, 0, sizeof(*ref));
    ref->valid     = 1;
    ref->tdoa01_us = -22.0f;
    ref->tdoa02_us = -11.0f;
    int lo[ORE_PLACE_RTF_BANDS], hi[ORE_PLACE_RTF_BANDS];
    plc_init_rtf_bands(lo, hi);
    const double df = 48000.0 / (double) PLC_FFT_48K;
    const double tau[3] = { 0.0, -22e-6, -11e-6 };
    const double nrm = 1.0 / sqrt(3.0);
    for (int b = 0; b < ORE_PLACE_RTF_BANDS; ++b) {
        const double fc = 0.5 * (double) (lo[b] + hi[b]) * df;
        for (int c = 0; c < 3; ++c) {
            const double ph = -2.0 * PLC_PI * fc * tau[c];
            ref->rtf_re[b][c] = (float) (nrm * cos(ph));
            ref->rtf_im[b][c] = (float) (nrm * sin(ph));
        }
    }
}

static float plc_gcc_phat_lag_us(const double * cr, const double * ci, int b_lo, int b_hi) {
    float re[PLC_FFT_48K], im[PLC_FFT_48K];
    memset(re, 0, sizeof(re));
    memset(im, 0, sizeof(im));
    for (int k = b_lo; k <= b_hi; ++k) {
        const double mag = sqrt(cr[k] * cr[k] + ci[k] * ci[k]) + 1e-12;
        const float pr = (float) (cr[k] / mag);
        const float pi = (float) (ci[k] / mag);
        re[k] = pr; im[k] = pi;
        if (k > 0 && k < PLC_FFT_48K / 2) {
            re[PLC_FFT_48K - k] = pr;
            im[PLC_FFT_48K - k] = -pi;
        }
    }
    fft_radix2_f(re, im, PLC_FFT_48K, 1);
    const int max_lag = 12;
    int best_lag = 0;
    float best_val = -1e30f;
    for (int lag = -max_lag; lag <= max_lag; ++lag) {
        const int idx = (lag < 0) ? (PLC_FFT_48K + lag) : lag;
        if (re[idx] > best_val) { best_val = re[idx]; best_lag = lag; }
    }
    const int i_m = (best_lag - 1 < 0) ? (PLC_FFT_48K + best_lag - 1) : (best_lag - 1);
    const int i_0 = (best_lag < 0) ? (PLC_FFT_48K + best_lag) : best_lag;
    const int i_p = (best_lag + 1 < 0) ? (PLC_FFT_48K + best_lag + 1) : (best_lag + 1);
    const float y_m = re[i_m], y_0 = re[i_0], y_p = re[i_p];
    const float denom = y_m - 2.0f * y_0 + y_p;
    float delta = (fabsf(denom) > 1e-12f) ? 0.5f * (y_m - y_p) / denom : 0.0f;
    if (delta > 0.5f) delta = 0.5f;
    if (delta < -0.5f) delta = -0.5f;
    return ((float) best_lag + delta) * (1e6f / 48000.0f);
}

static void plc_accum_48k_span(const float * const * pcm48, int start, int end, const float * hann, plc_csd * acc) {
    const int N = PLC_FFT_48K, hop = N / 2;
    float xr[3][PLC_FFT_48K], xi[3][PLC_FFT_48K];
    for (int pos = start; pos + N <= end; pos += hop) {
        for (int c = 0; c < 3; ++c) {
            const float * src = pcm48[c] + pos;
            for (int i = 0; i < N; ++i) {
                xr[c][i] = src[i] * hann[i];
                xi[c][i] = 0.0f;
            }
            fft_radix2_f(xr[c], xi[c], N, 0);
        }
        for (int k = 0; k < PLC_BINS_48K; ++k) {
            const double r0 = xr[0][k], i0 = xi[0][k];
            const double r1 = xr[1][k], i1 = xi[1][k];
            const double r2 = xr[2][k], i2 = xi[2][k];
            acc->p[0][k] += r0 * r0 + i0 * i0;
            acc->p[1][k] += r1 * r1 + i1 * i1;
            acc->p[2][k] += r2 * r2 + i2 * i2;
            acc->c01_r[k] += r1 * r0 + i1 * i0;
            acc->c01_i[k] += i1 * r0 - r1 * i0;
            acc->c02_r[k] += r2 * r0 + i2 * i0;
            acc->c02_i[k] += i2 * r0 - r2 * i0;
            acc->c12_r[k] += r2 * r1 + i2 * i1;
            acc->c12_i[k] += i2 * r1 - r2 * i1;
        }
        acc->frames++;
    }
}

void ore_place_learn_sref(const float * const raw48[3], int n48, ore_place_sref * out_ref) {
    memset(out_ref, 0, sizeof(*out_ref));
    if (!raw48 || !raw48[0] || !raw48[1] || !raw48[2] || n48 < PLC_FFT_48K) {
        plc_nominal_front_ref(out_ref);
        return;
    }
    float hann[PLC_FFT_48K];
    plc_make_hann_sym(hann, PLC_FFT_48K);
    plc_csd * acc = (plc_csd *) calloc(1, sizeof(plc_csd));
    if (!acc) { plc_nominal_front_ref(out_ref); return; }

    const int step48 = 3840;
    const int n_steps = n48 / step48;
    if (n_steps < 1) {
        plc_accum_48k_span(raw48, 0, n48, hann, acc);
    } else {
        float * e = (float *) malloc((size_t) n_steps * 2u * sizeof(float));
        if (!e) { free(acc); plc_nominal_front_ref(out_ref); return; }
        float * s = e + n_steps;
        for (int t = 0; t < n_steps; ++t) {
            double ss = 0.0;
            const float * p0 = raw48[0] + t * step48;
            for (int i = 0; i < step48; ++i) ss += (double) p0[i] * (double) p0[i];
            e[t] = s[t] = (float) (ss / (double) step48);
        }
        qsort(s, (size_t) n_steps, sizeof(float), cmp_float_asc);
        const float cut = s[n_steps / 3];
        for (int t = 0; t < n_steps; ++t) {
            if (e[t] >= cut) plc_accum_48k_span(raw48, t * step48, (t + 1) * step48, hann, acc);
        }
        free(e);
    }

    const double df = 48000.0 / (double) PLC_FFT_48K;
    const int b_300 = (int) ceil(300.0 / df), b_6000 = (int) floor(6000.0 / df);
    double e0 = 1e-20, e1 = 1e-20, e2 = 1e-20;
    for (int k = b_300; k <= b_6000; ++k) {
        e0 += acc->p[0][k];
        e1 += acc->p[1][k];
        e2 += acc->p[2][k];
    }
    out_ref->ild01_db  = (float) (10.0 * PLC_INV_LN10 * log(e0 / e1));
    out_ref->ild02_db  = (float) (10.0 * PLC_INV_LN10 * log(e0 / e2));
    out_ref->tdoa01_us = plc_gcc_phat_lag_us(acc->c01_r, acc->c01_i, b_300, b_6000);
    out_ref->tdoa02_us = plc_gcc_phat_lag_us(acc->c02_r, acc->c02_i, b_300, b_6000);

    int lo[ORE_PLACE_RTF_BANDS], hi[ORE_PLACE_RTF_BANDS];
    plc_init_rtf_bands(lo, hi);
    for (int b = 0; b < ORE_PLACE_RTF_BANDS; ++b) {
        double s00 = 1e-20, s10r = 0.0, s10i = 0.0, s20r = 0.0, s20i = 0.0;
        for (int k = lo[b]; k < hi[b]; ++k) {
            s00  += acc->p[0][k];
            s10r += acc->c01_r[k]; s10i += acc->c01_i[k];
            s20r += acc->c02_r[k]; s20i += acc->c02_i[k];
        }
        const double d1r = s10r / s00, d1i = s10i / s00;
        const double d2r = s20r / s00, d2i = s20i / s00;
        const double nrm = sqrt(1.0 + d1r * d1r + d1i * d1i + d2r * d2r + d2i * d2i) + 1e-12;
        out_ref->rtf_re[b][0] = (float) (1.0 / nrm); out_ref->rtf_im[b][0] = 0.0f;
        out_ref->rtf_re[b][1] = (float) (d1r / nrm); out_ref->rtf_im[b][1] = (float) (d1i / nrm);
        out_ref->rtf_re[b][2] = (float) (d2r / nrm); out_ref->rtf_im[b][2] = (float) (d2i / nrm);
    }
    out_ref->valid = 1;
    free(acc);
}

static int plc_select_quarter(const float * score, int n_steps, uint8_t * mask) {
    if (n_steps <= 0 || !score) return 0;
    float * srt = (float *) malloc((size_t) n_steps * sizeof(float));
    if (!srt) return 0;
    for (int i = 0; i < n_steps; ++i) srt[i] = isfinite(score[i]) ? score[i] : -1e9f;
    qsort(srt, (size_t) n_steps, sizeof(float), cmp_float_asc);
    int keep = (n_steps + 3) / 4;
    if (keep < 1) keep = 1;
    const float cut = srt[n_steps - keep];
    free(srt);
    int cnt = 0;
    for (int i = 0; i < n_steps; ++i) {
        const float v = isfinite(score[i]) ? score[i] : -1e9f;
        mask[i] = (v >= cut) ? 1u : 0u;
        cnt += mask[i];
    }
    return cnt;
}

void ore_place_measure_signs(
    const float *           pcm16_mono,
    int                     n16,
    const float * const *   pcm48,
    int                     n48,
    const float *           rank_score,
    const float *           rel_energy,
    int                     n_steps,
    const ore_place_sref *  ref,
    ore_place_signs *       out)
{
    (void) rel_energy;
    memset(out, 0, sizeof(*out));
    out->quarter_dbfs = -90.0f;
    out->n_steps = n_steps;
    if (!pcm16_mono || n16 <= 0 || !rank_score || n_steps <= 0) return;

    uint8_t * qmask = (uint8_t *) calloc((size_t) n_steps, 1);
    if (!qmask) return;
    out->q_steps = plc_select_quarter(rank_score, n_steps, qmask);

    const int step16 = 1280;
    double q_energy = 0.0;
    int q_samples = 0;

    float hann16[400];
    plc_make_hann_sym(hann16, 400);
    const int N16 = 512;
    const double df16 = 16000.0 / (double) N16;
    int n_low = 0, n_hi = 0, n_flat = 0;
    int low_b[64], hi_b[256], flat_b[256];
    for (int k = 0; k <= N16 / 2; ++k) {
        const double hz = k * df16;
        if (hz >= 80.0 && hz <= 450.0)    low_b[n_low++]   = k;
        if (hz >= 1500.0 && hz <= 6000.0) hi_b[n_hi++]     = k;
        if (hz >= 300.0 && hz <= 6000.0)  flat_b[n_flat++] = k;
    }

    double low_sum = 0.0, hi_sum = 0.0, flat_sum = 0.0;
    int fft_frames = 0;
    float re16[512], im16[512];

    for (int t = 0; t < n_steps; ++t) {
        if (!qmask[t]) continue;
        const int s0 = t * step16;
        const int s1 = (s0 + step16 < n16) ? (s0 + step16) : n16;
        if (s1 <= s0) continue;
        for (int i = s0; i < s1; ++i) q_energy += (double) pcm16_mono[i] * (double) pcm16_mono[i];
        q_samples += (s1 - s0);
        for (int pos = s0; pos + 400 <= s1; pos += 320) {
            for (int i = 0; i < 400; ++i) { re16[i] = pcm16_mono[pos + i] * hann16[i]; im16[i] = 0.0f; }
            for (int i = 400; i < N16; ++i) { re16[i] = 0.0f; im16[i] = 0.0f; }
            fft_radix2_f(re16, im16, N16, 0);
            for (int j = 0; j < n_low; ++j) {
                const int k = low_b[j];
                low_sum += (double) re16[k] * re16[k] + (double) im16[k] * im16[k] + 1e-12;
            }
            for (int j = 0; j < n_hi; ++j) {
                const int k = hi_b[j];
                hi_sum += (double) re16[k] * re16[k] + (double) im16[k] * im16[k] + 1e-12;
            }
            double lsum = 0.0, asum = 0.0;
            for (int j = 0; j < n_flat; ++j) {
                const int k = flat_b[j];
                const double pw = (double) re16[k] * re16[k] + (double) im16[k] * im16[k] + 1e-12;
                lsum += log(pw);
                asum += pw;
            }
            if (asum > 0.0) flat_sum += exp(lsum / (double) n_flat) / (asum / (double) n_flat);
            fft_frames++;
        }
    }
    if (q_samples > 0) {
        out->quarter_dbfs = (float) (10.0 * PLC_INV_LN10 * log(q_energy / (double) q_samples + 1e-12));
    }
    if (fft_frames > 0 && n_low > 0 && n_hi > 0) {
        const double lm = low_sum / ((double) fft_frames * n_low);
        const double hm = hi_sum / ((double) fft_frames * n_hi);
        out->voicing_ratio_db = (float) (10.0 * PLC_INV_LN10 * log((lm + 1e-12) / (hm + 1e-12)));
        out->flatness = (float) (flat_sum / (double) fft_frames);
    }

    if (pcm48 && pcm48[0] && pcm48[1] && pcm48[2] && n48 >= PLC_FFT_48K) {
        ore_place_sref nom_ref;
        const ore_place_sref * sref = (ref && ref->valid) ? ref : (plc_nominal_front_ref(&nom_ref), &nom_ref);

        float hann48[PLC_FFT_48K];
        plc_make_hann_sym(hann48, PLC_FFT_48K);
        plc_csd * acc = (plc_csd *) calloc(1, sizeof(plc_csd));
        if (!acc) { free(qmask); return; }

        const int step48 = 3840;
        const double df48 = 48000.0 / (double) PLC_FFT_48K;
        const int b_300  = (int) ceil(300.0 / df48);
        const int b_1000 = (int) ceil(1000.0 / df48);
        const int b_5500 = (int) floor(5500.0 / df48);
        const int b_6000 = (int) floor(6000.0 / df48);

        for (int t = 0; t < n_steps; ++t) {
            if (!qmask[t]) continue;
            const int a0 = t * step48;
            const int a1 = (a0 + step48 < n48) ? (a0 + step48) : n48;
            if (a1 - a0 >= PLC_FFT_48K) plc_accum_48k_span(pcm48, a0, a1, hann48, acc);
        }

        if (acc->frames > 0) {
            out->valid_3mic = 1;
            const float t01 = plc_gcc_phat_lag_us(acc->c01_r, acc->c01_i, b_300, b_6000);
            const float t02 = plc_gcc_phat_lag_us(acc->c02_r, acc->c02_i, b_300, b_6000);
            const float dt1 = t01 - sref->tdoa01_us, dt2 = t02 - sref->tdoa02_us;
            out->tdoa_dev_us = sqrtf(0.5f * (dt1 * dt1 + dt2 * dt2));

            double coh_hi_sum = 0.0;
            int n_hi_c = 0;
            for (int k = b_1000; k <= b_5500; ++k) {
                const double m01 = (acc->c01_r[k]*acc->c01_r[k] + acc->c01_i[k]*acc->c01_i[k]) / (acc->p[0][k]*acc->p[1][k] + 1e-24);
                const double m02 = (acc->c02_r[k]*acc->c02_r[k] + acc->c02_i[k]*acc->c02_i[k]) / (acc->p[0][k]*acc->p[2][k] + 1e-24);
                const double m12 = (acc->c12_r[k]*acc->c12_r[k] + acc->c12_i[k]*acc->c12_i[k]) / (acc->p[1][k]*acc->p[2][k] + 1e-24);
                double avg = (m01 + m02 + m12) / 3.0;
                if (avg > 1.0) avg = 1.0;
                coh_hi_sum += avg;
                n_hi_c++;
            }
            out->coh_hi = n_hi_c > 0 ? (float) (coh_hi_sum / n_hi_c) : 0.0f;

            int lo[ORE_PLACE_RTF_BANDS], hi[ORE_PLACE_RTF_BANDS];
            plc_init_rtf_bands(lo, hi);
            double front_pow = 1e-20, null_pow = 1e-20;

            for (int b = 0; b < ORE_PLACE_RTF_BANDS; ++b) {
                double s00 = 0.0, s11 = 0.0, s22 = 0.0;
                double s10r = 0.0, s10i = 0.0, s20r = 0.0, s20i = 0.0, s21r = 0.0, s21i = 0.0;
                for (int k = lo[b]; k < hi[b]; ++k) {
                    s00 += acc->p[0][k]; s11 += acc->p[1][k]; s22 += acc->p[2][k];
                    s10r += acc->c01_r[k]; s10i += acc->c01_i[k];
                    s20r += acc->c02_r[k]; s20i += acc->c02_i[k];
                    s21r += acc->c12_r[k]; s21i += acc->c12_i[k];
                }
                const double tr = s00 + s11 + s22 + 1e-20;
                double dr[3] = { sref->rtf_re[b][0], sref->rtf_re[b][1], sref->rtf_re[b][2] };
                double di[3] = { sref->rtf_im[b][0], sref->rtf_im[b][1], sref->rtf_im[b][2] };
                const double dn = sqrt(dr[0]*dr[0] + di[0]*di[0] + dr[1]*dr[1] + di[1]*di[1] + dr[2]*dr[2] + di[2]*di[2]);
                if (dn > 1e-12 && fabs(dn - 1.0) > 1e-6) {
                    for (int c = 0; c < 3; ++c) { dr[c] /= dn; di[c] /= dn; }
                }
                const double diag = (dr[0]*dr[0] + di[0]*di[0])*s00
                                  + (dr[1]*dr[1] + di[1]*di[1])*s11
                                  + (dr[2]*dr[2] + di[2]*di[2])*s22;
                const double u10r = dr[1]*dr[0] + di[1]*di[0], u10i = dr[1]*di[0] - di[1]*dr[0];
                const double u20r = dr[2]*dr[0] + di[2]*di[0], u20i = dr[2]*di[0] - di[2]*dr[0];
                const double u21r = dr[2]*dr[1] + di[2]*di[1], u21i = dr[2]*di[1] - di[2]*dr[1];
                const double cross = 2.0 * ((u10r*s10r - u10i*s10i) + (u20r*s20r - u20i*s20i) + (u21r*s21r - u21i*s21i));
                double pf = diag + cross;
                if (pf < 0.0) pf = 0.0;
                if (pf > tr)  pf = tr;
                front_pow += pf / tr;
                null_pow  += (tr - pf) / tr;
            }
            out->front_null_db = (float) (10.0 * PLC_INV_LN10 * log((front_pow + 1e-12) / (null_pow + 1e-12)));
        }
        free(acc);
    }
    free(qmask);
}

// ---- ore_place: newest-8 spoken takes (place.py learn + spatial ref) --------

typedef struct {
    ore_place_sref sref;
    float          lesson_dbfs;
    double         dn[PLC_BINS_16K][9]; /* D / (trace(D) + 1e-20): [r00,r11,r22, r01r,r01i, r02r,r02i, r12r,r12i] */
} plc_take;

struct ore_place {
    int            n_takes;
    plc_take       takes[PLC_MAX_TAKES];
    ore_place_sref combined_ref;
    float          combined_lesson_dbfs;
    float          how_heard[PLC_BINS_16K][6];
};

static double plc_quantile_sorted(const double * sorted, int n, double q) {
    if (n <= 0) return 0.0;
    if (n == 1) return sorted[0];
    const double pos = q * (double) (n - 1);
    const int i0 = (int) floor(pos);
    const int i1 = (i0 + 1 < n) ? (i0 + 1) : (n - 1);
    return sorted[i0] + (pos - (double) i0) * (sorted[i1] - sorted[i0]);
}

// Port of in/place.py `learn` per-take matrix D / (trace(D) + 1e-20).
static int plc_compute_take_dn(const float * const raw16[3], int n16, double out_dn[PLC_BINS_16K][9]) {
    const int n_frames = (n16 + PLC_HOP_16K - 1) / PLC_HOP_16K + 1;
    if (n_frames < 2) return 0;

    double tw_r[256], tw_i[256], win[512];
    int rev[512];
    for (int i = 0; i < 256; ++i) {
        tw_r[i] = cos(-2.0 * PLC_PI * (double) i / 512.0);
        tw_i[i] = sin(-2.0 * PLC_PI * (double) i / 512.0);
    }
    for (int i = 0; i < 512; ++i) {
        win[i] = (0.5 - 0.5 * cos(2.0 * PLC_PI * (double) i / 512.0)) / 256.0;
        int r = 0;
        for (int b = 0; b < 9; ++b) if ((i >> b) & 1) r |= 256 >> b;
        rev[i] = r;
    }

    // Store STFT X[f][t][3][2] in float to stay compact (~6 MB for 15 s)
    float * X = (float *) malloc((size_t) PLC_BINS_16K * (size_t) n_frames * 6u * sizeof(float));
    double * E = (double *) malloc((size_t) PLC_BINS_16K * (size_t) n_frames * sizeof(double));
    double * tmp = (double *) malloc((size_t) n_frames * sizeof(double));
    if (!X || !E || !tmp) { free(X); free(E); free(tmp); return 0; }

    double re[512], im[512];
    for (int t = 0; t < n_frames; ++t) {
        const int base = t * PLC_HOP_16K - 256;
        for (int m = 0; m < 3; ++m) {
            const float * src = raw16[m];
            for (int i = 0; i < 512; ++i) {
                const int idx = base + i;
                re[i] = (idx >= 0 && idx < n16) ? (double) src[idx] * win[i] : 0.0;
                im[i] = 0.0;
            }
            fft512_d(re, im, tw_r, tw_i, rev);
            for (int f = 0; f < PLC_BINS_16K; ++f) {
                float * dst = X + ((size_t) f * (size_t) n_frames + (size_t) t) * 6u + (size_t) m * 2u;
                dst[0] = (float) re[f];
                dst[1] = (float) im[f];
            }
        }
        for (int f = 0; f < PLC_BINS_16K; ++f) {
            const float * p = X + ((size_t) f * (size_t) n_frames + (size_t) t) * 6u;
            E[(size_t) f * (size_t) n_frames + (size_t) t] =
                (double) p[0]*p[0] + (double) p[1]*p[1] +
                (double) p[2]*p[2] + (double) p[3]*p[3] +
                (double) p[4]*p[4] + (double) p[5]*p[5];
        }
    }

    for (int f = 0; f < PLC_BINS_16K; ++f) {
        const double * ef = E + (size_t) f * (size_t) n_frames;
        memcpy(tmp, ef, (size_t) n_frames * sizeof(double));
        qsort(tmp, (size_t) n_frames, sizeof(double), cmp_double_asc);
        const double q70 = plc_quantile_sorted(tmp, n_frames, 0.7);
        const double q20 = plc_quantile_sorted(tmp, n_frames, 0.2);

        double chi[9] = { 0 }, clo[9] = { 0 };
        int n_hi = 0, n_lo = 0;
        const float * Xf = X + (size_t) f * (size_t) n_frames * 6u;
        for (int t = 0; t < n_frames; ++t) {
            const int is_hi = (ef[t] >= q70);
            const int is_lo = (ef[t] <= q20);
            if (!is_hi && !is_lo) continue;
            const float * p = Xf + (size_t) t * 6u;
            const double r0 = p[0], i0 = p[1], r1 = p[2], i1 = p[3], r2 = p[4], i2 = p[5];
            const double v[9] = {
                r0*r0 + i0*i0, r1*r1 + i1*i1, r2*r2 + i2*i2,
                r0*r1 + i0*i1, i0*r1 - r0*i1,
                r0*r2 + i0*i2, i0*r2 - r0*i2,
                r1*r2 + i1*i2, i1*r2 - r1*i2
            };
            if (is_hi) { for (int j = 0; j < 9; ++j) chi[j] += v[j]; ++n_hi; }
            if (is_lo) { for (int j = 0; j < 9; ++j) clo[j] += v[j]; ++n_lo; }
        }
        double D[9];
        const double inv_hi = n_hi > 0 ? (1.0 / (double) n_hi) : 0.0;
        const double inv_lo = n_lo > 0 ? (1.0 / (double) n_lo) : 0.0;
        for (int j = 0; j < 9; ++j) D[j] = chi[j] * inv_hi - clo[j] * inv_lo;
        const double inv_tr = 1.0 / (D[0] + D[1] + D[2] + 1e-20);
        for (int j = 0; j < 9; ++j) out_dn[f][j] = D[j] * inv_tr;
    }

    free(X); free(E); free(tmp);
    return 1;
}

static float plc_compute_lesson_dbfs(const float * raw16_0, int n16) {
    float * raised = (float *) malloc((size_t) n16 * sizeof(float));
    if (!raised) return -20.0f;
    ore_place_raise(raw16_0, raised, n16);
    const int step16 = 1280;
    const int n_steps = n16 / step16;
    double ss_active = 0.0;
    int n_active = 0;
    if (n_steps < 1) {
        for (int i = 0; i < n16; ++i) ss_active += (double) raised[i] * raised[i];
        n_active = n16;
    } else {
        float * e = (float *) malloc((size_t) n_steps * 2u * sizeof(float));
        if (!e) { free(raised); return -20.0f; }
        float * s = e + n_steps;
        for (int t = 0; t < n_steps; ++t) {
            double ss = 0.0;
            const float * p = raised + t * step16;
            for (int i = 0; i < step16; ++i) ss += (double) p[i] * p[i];
            e[t] = s[t] = (float) (ss / (double) step16);
        }
        qsort(s, (size_t) n_steps, sizeof(float), cmp_float_asc);
        const float cut = s[n_steps / 3];
        for (int t = 0; t < n_steps; ++t) {
            if (e[t] >= cut) {
                const float * p = raised + t * step16;
                for (int i = 0; i < step16; ++i) ss_active += (double) p[i] * p[i];
                n_active += step16;
            }
        }
        free(e);
    }
    free(raised);
    if (n_active <= 0) return -20.0f;
    return (float) (10.0 * PLC_INV_LN10 * log(ss_active / (double) n_active + 1e-12));
}

static void plc_rebuild(ore_place * p) {
    memset(&p->combined_ref, 0, sizeof(p->combined_ref));
    memset(p->how_heard, 0, sizeof(p->how_heard));
    p->combined_lesson_dbfs = -20.0f;
    if (p->n_takes <= 0) return;

    // 1. Combined spatial reference: exact on 1 take; mean of unit-normalized 16-band RTFs on > 1
    if (p->n_takes == 1) {
        p->combined_ref         = p->takes[0].sref;
        p->combined_lesson_dbfs = p->takes[0].lesson_dbfs;
    } else {
        const double inv = 1.0 / (double) p->n_takes;
        double i01 = 0.0, i02 = 0.0, t01 = 0.0, t02 = 0.0, ld = 0.0;
        double rre[ORE_PLACE_RTF_BANDS][3] = { { 0 } };
        double rim[ORE_PLACE_RTF_BANDS][3] = { { 0 } };
        for (int k = 0; k < p->n_takes; ++k) {
            const ore_place_sref * r = &p->takes[k].sref;
            i01 += r->ild01_db;  i02 += r->ild02_db;
            t01 += r->tdoa01_us; t02 += r->tdoa02_us;
            ld  += p->takes[k].lesson_dbfs;
            for (int b = 0; b < ORE_PLACE_RTF_BANDS; ++b) {
                double n2 = 0.0;
                for (int c = 0; c < 3; ++c) n2 += (double) r->rtf_re[b][c]*r->rtf_re[b][c] + (double) r->rtf_im[b][c]*r->rtf_im[b][c];
                const double un = n2 > 1e-24 ? (1.0 / sqrt(n2)) : 0.0;
                for (int c = 0; c < 3; ++c) {
                    rre[b][c] += (double) r->rtf_re[b][c] * un;
                    rim[b][c] += (double) r->rtf_im[b][c] * un;
                }
            }
        }
        p->combined_ref.valid     = 1;
        p->combined_ref.ild01_db  = (float) (i01 * inv);
        p->combined_ref.ild02_db  = (float) (i02 * inv);
        p->combined_ref.tdoa01_us = (float) (t01 * inv);
        p->combined_ref.tdoa02_us = (float) (t02 * inv);
        p->combined_lesson_dbfs   = (float) (ld * inv);
        for (int b = 0; b < ORE_PLACE_RTF_BANDS; ++b) {
            for (int c = 0; c < 3; ++c) {
                p->combined_ref.rtf_re[b][c] = (float) (rre[b][c] * inv);
                p->combined_ref.rtf_im[b][c] = (float) (rim[b][c] * inv);
            }
        }
    }

    // 2. Combined how_heard[257][6] from sum of per-take normalized D matrices (exact place.py)
    double dr[PLC_BINS_16K][3], di[PLC_BINS_16K][3];
    for (int f = 0; f < PLC_BINS_16K; ++f) {
        double R[9] = { 0 };
        for (int k = 0; k < p->n_takes; ++k)
            for (int j = 0; j < 9; ++j) R[j] += p->takes[k].dn[f][j];
        double vr[3], vi[3];
        ore_place_herm3_top_eigvec(R, vr, vi, NULL);
        // Canonicalize global phase so v[0] is real >= 0 before adding 1e-12
        const double m0 = sqrt(vr[0]*vr[0] + vi[0]*vi[0]);
        if (m0 > 1e-15) {
            const double pr = vr[0] / m0, pi = vi[0] / m0;
            for (int c = 0; c < 3; ++c) {
                const double nr = vr[c] * pr + vi[c] * pi;
                const double ni = vi[c] * pr - vr[c] * pi;
                vr[c] = nr; vi[c] = ni;
            }
        }
        const double d0r = vr[0] + 1e-12, d0i = vi[0];
        const double d0n = d0r * d0r + d0i * d0i;
        for (int c = 0; c < 3; ++c) {
            double xr = (vr[c] * d0r + vi[c] * d0i) / d0n;
            double xi = (vi[c] * d0r - vr[c] * d0i) / d0n;
            const double mag = sqrt(xr * xr + xi * xi);
            double clipped = mag;
            if (clipped < 0.35) clipped = 0.35;
            if (clipped > 2.8)  clipped = 2.8;
            if (mag > 1e-15) {
                const double sc = clipped / mag;
                xr *= sc; xi *= sc;
            } else {
                xr = clipped; xi = 0.0;
            }
            dr[f][c] = xr;
            di[f][c] = xi;
        }
    }
    // 3-bin smoothing: (d[f-1] + 2*d[f] + d[f+1])/4, d[0]=d[1], d[256]=d[255]
    for (int f = 1; f < PLC_BINS_16K - 1; ++f) {
        for (int c = 0; c < 3; ++c) {
            p->how_heard[f][2 * c]     = (float) (0.25 * (dr[f - 1][c] + 2.0 * dr[f][c] + dr[f + 1][c]));
            p->how_heard[f][2 * c + 1] = (float) (0.25 * (di[f - 1][c] + 2.0 * di[f][c] + di[f + 1][c]));
        }
    }
    memcpy(p->how_heard[0], p->how_heard[1], sizeof(p->how_heard[0]));
    memcpy(p->how_heard[PLC_BINS_16K - 1], p->how_heard[PLC_BINS_16K - 2], sizeof(p->how_heard[0]));
}

ore_place * ore_place_open(void) {
    return (ore_place *) calloc(1, sizeof(ore_place));
}

void ore_place_close(ore_place * p) {
    free(p);
}

int ore_place_takes(const ore_place * p) {
    return p ? p->n_takes : 0;
}

int ore_place_get_ref(const ore_place * p, ore_place_sref * out_ref, float * out_lesson_dbfs) {
    if (!p || p->n_takes <= 0) return 0;
    if (out_ref) *out_ref = p->combined_ref;
    if (out_lesson_dbfs) *out_lesson_dbfs = p->combined_lesson_dbfs;
    return 1;
}

int ore_place_get_how_heard(const ore_place * p, float out_how_heard[ORE_SEAT_BINS][6]) {
    if (!p || p->n_takes <= 0 || !out_how_heard) return 0;
    memcpy(out_how_heard, p->how_heard, sizeof(p->how_heard));
    return 1;
}

ore_status ore_place_add(ore_place * p, const float * const raw48[3], int n48) {
    if (!p || !raw48 || !raw48[0] || !raw48[1] || !raw48[2] || n48 < PLC_FFT_48K || n48 > PLC_MAX_N48) {
        return ORE_ERR_INVALID;
    }
    int reference_live = 0;
    for (int c = 0; c < 3; ++c) {
        const float * x = raw48[c];
        for (int i = 0; i < n48; ++i) {
            if (!isfinite(x[i])) return ORE_ERR_INVALID;
            if (c == 0 && x[i] != 0.0f) reference_live = 1;
        }
    }
    if (!reference_live) return ORE_ERR_INVALID;

    const int n16 = n48 / 3;
    float * r16 = (float *) malloc((size_t) n16 * 3u * sizeof(float));
    if (!r16) return ORE_ERR_MEMORY;
    const float * cr16[3] = { r16, r16 + n16, r16 + 2 * n16 };
    for (int c = 0; c < 3; ++c) ore_place_decimate48(raw48[c], n48, r16 + (size_t) c * (size_t) n16);

    plc_take * tk = (plc_take *) calloc(1, sizeof(plc_take));
    if (!tk) { free(r16); return ORE_ERR_MEMORY; }

    if (!plc_compute_take_dn(cr16, n16, tk->dn)) {
        free(tk); free(r16); return ORE_ERR_MEMORY;
    }
    ore_place_learn_sref(raw48, n48, &tk->sref);
    tk->lesson_dbfs = plc_compute_lesson_dbfs(cr16[0], n16);
    free(r16);

    int take_ok = isfinite(tk->sref.ild01_db) && isfinite(tk->sref.ild02_db) &&
                  isfinite(tk->sref.tdoa01_us) && isfinite(tk->sref.tdoa02_us) &&
                  isfinite(tk->lesson_dbfs);
    for (int b = 0; take_ok && b < ORE_PLACE_RTF_BANDS; ++b) {
        for (int c = 0; c < 3; ++c) {
            if (!isfinite(tk->sref.rtf_re[b][c]) || !isfinite(tk->sref.rtf_im[b][c])) {
                take_ok = 0;
                break;
            }
        }
    }
    for (int f = 0; take_ok && f < PLC_BINS_16K; ++f) {
        double mx = 0.0;
        for (int i = 0; i < 9; ++i) {
            if (!isfinite(tk->dn[f][i])) { take_ok = 0; break; }
            const double a = fabs(tk->dn[f][i]);
            if (a > mx) mx = a;
        }
        if (take_ok && !isfinite((float) mx)) take_ok = 0;
    }
    if (!take_ok) {
        free(tk);
        return ORE_ERR_INVALID;
    }

    if (p->n_takes < PLC_MAX_TAKES) {
        p->takes[p->n_takes++] = *tk;
    } else {
        memmove(&p->takes[0], &p->takes[1], (PLC_MAX_TAKES - 1) * sizeof(plc_take));
        p->takes[PLC_MAX_TAKES - 1] = *tk;
    }
    free(tk);
    plc_rebuild(p);
    return ORE_OK;
}

// ---- Serialization (fixed ORE_PLACE_BYTES = 65536, little-endian, SHA-256) --

static void wr_u32(uint8_t * p, uint32_t v) {
    p[0] = (uint8_t) v; p[1] = (uint8_t) (v >> 8);
    p[2] = (uint8_t) (v >> 16); p[3] = (uint8_t) (v >> 24);
}
static uint32_t rd_u32(const uint8_t * p) {
    return (uint32_t) p[0] | ((uint32_t) p[1] << 8) | ((uint32_t) p[2] << 16) | ((uint32_t) p[3] << 24);
}
static void wr_f32(uint8_t * p, float v) {
    uint32_t u; memcpy(&u, &v, 4); wr_u32(p, u);
}
static float rd_f32(const uint8_t * p) {
    uint32_t u = rd_u32(p); float v; memcpy(&v, &u, 4); return v;
}

// Pack 9 doubles into float32 scale (4 B) + 9 signed 20-bit ints (23 B = 184 bits >= 180 bits).
static void pack_dn_bin(const double dn[9], uint8_t out[PLC_PACKED_BIN]) {
    double mx = 0.0;
    for (int i = 0; i < 9; ++i) {
        const double a = fabs(dn[i]);
        if (a > mx) mx = a;
    }
    const float sc = (float) mx;
    wr_f32(out, sc);
    memset(out + 4, 0, 23);
    if (sc <= 0.0f) return;
    const double inv = 524287.0 / (double) sc;
    uint32_t bit = 0;
    for (int i = 0; i < 9; ++i) {
        int32_t q = (int32_t) llround(dn[i] * inv);
        if (q >  524287) q =  524287;
        if (q < -524287) q = -524287;
        uint32_t u = (uint32_t) q & 0xFFFFFu;
        for (uint32_t b = 0; b < 20u; ++b, ++bit) {
            if ((u >> b) & 1u) out[4u + (bit >> 3)] |= (uint8_t) (1u << (bit & 7u));
        }
    }
}

static int unpack_dn_bin(const uint8_t in[PLC_PACKED_BIN], double dn[9]) {
    const float sc = rd_f32(in);
    if (!isfinite(sc) || sc < 0.0f) return 0;
    if (sc == 0.0f) { memset(dn, 0, 9 * sizeof(double)); return 1; }
    const double step = (double) sc / 524287.0;
    uint32_t bit = 0;
    for (int i = 0; i < 9; ++i) {
        uint32_t u = 0;
        for (uint32_t b = 0; b < 20u; ++b, ++bit) {
            if ((in[4u + (bit >> 3)] >> (bit & 7u)) & 1u) u |= (1u << b);
        }
        int32_t q = (u & 0x80000u) ? (int32_t) (u | 0xFFF00000u) : (int32_t) u;
        dn[i] = (double) q * step;
    }
    return 1;
}

ore_status ore_place_write(const ore_place * p, void * out) {
    if (!p || !out || p->n_takes < 0 || p->n_takes > PLC_MAX_TAKES) return ORE_ERR_INVALID;
    uint8_t * buf = (uint8_t *) out;
    memset(buf, 0, ORE_PLACE_BYTES);
    memcpy(buf, PLC_MAGIC, 8);
    wr_u32(buf + 8,  PLC_FILE_VER);
    wr_u32(buf + 12, (uint32_t) ORE_PLACE_BYTES);
    wr_u32(buf + 16, (uint32_t) p->n_takes);
    wr_u32(buf + 20, 0u);

    uint8_t * cur = buf + PLC_HDR_BYTES;
    for (int k = 0; k < p->n_takes; ++k) {
        const plc_take * tk = &p->takes[k];
        wr_f32(cur, tk->sref.ild01_db);  cur += 4;
        wr_f32(cur, tk->sref.ild02_db);  cur += 4;
        wr_f32(cur, tk->sref.tdoa01_us); cur += 4;
        wr_f32(cur, tk->sref.tdoa02_us); cur += 4;
        for (int b = 0; b < ORE_PLACE_RTF_BANDS; ++b) {
            for (int c = 0; c < 3; ++c) {
                wr_f32(cur, tk->sref.rtf_re[b][c]); cur += 4;
                wr_f32(cur, tk->sref.rtf_im[b][c]); cur += 4;
            }
        }
        wr_f32(cur, tk->lesson_dbfs); cur += 4;
        for (int f = 0; f < PLC_BINS_16K; ++f) {
            pack_dn_bin(tk->dn[f], cur);
            cur += PLC_PACKED_BIN;
        }
    }
    ore_place_sha256(buf + PLC_HDR_BYTES, ORE_PLACE_BYTES - PLC_HDR_BYTES, buf + 24);
    return ORE_OK;
}

ore_place * ore_place_read(const void * bytes, size_t n) {
    if (!bytes || n != ORE_PLACE_BYTES) return NULL;
    const uint8_t * buf = (const uint8_t *) bytes;
    if (memcmp(buf, PLC_MAGIC, 8) != 0) return NULL;
    if (rd_u32(buf + 8) != PLC_FILE_VER) return NULL;
    if (rd_u32(buf + 12) != (uint32_t) ORE_PLACE_BYTES) return NULL;
    const uint32_t nt = rd_u32(buf + 16);
    if (nt > PLC_MAX_TAKES) return NULL;
    if (rd_u32(buf + 20) != 0u) return NULL;

    uint8_t digest[32];
    ore_place_sha256(buf + PLC_HDR_BYTES, ORE_PLACE_BYTES - PLC_HDR_BYTES, digest);
    uint8_t diff = 0;
    for (int i = 0; i < 32; ++i) diff |= (uint8_t) (digest[i] ^ buf[24 + i]);
    if (diff != 0) return NULL;

    ore_place * p = ore_place_open();
    if (!p) return NULL;
    p->n_takes = (int) nt;

    const uint8_t * cur = buf + PLC_HDR_BYTES;
    for (int k = 0; k < p->n_takes; ++k) {
        plc_take * tk = &p->takes[k];
        tk->sref.valid     = 1;
        tk->sref.ild01_db  = rd_f32(cur); cur += 4;
        tk->sref.ild02_db  = rd_f32(cur); cur += 4;
        tk->sref.tdoa01_us = rd_f32(cur); cur += 4;
        tk->sref.tdoa02_us = rd_f32(cur); cur += 4;
        if (!isfinite(tk->sref.ild01_db) || !isfinite(tk->sref.ild02_db) ||
            !isfinite(tk->sref.tdoa01_us) || !isfinite(tk->sref.tdoa02_us)) {
            ore_place_close(p); return NULL;
        }
        for (int b = 0; b < ORE_PLACE_RTF_BANDS; ++b) {
            for (int c = 0; c < 3; ++c) {
                tk->sref.rtf_re[b][c] = rd_f32(cur); cur += 4;
                tk->sref.rtf_im[b][c] = rd_f32(cur); cur += 4;
                if (!isfinite(tk->sref.rtf_re[b][c]) || !isfinite(tk->sref.rtf_im[b][c])) {
                    ore_place_close(p); return NULL;
                }
            }
        }
        tk->lesson_dbfs = rd_f32(cur); cur += 4;
        if (!isfinite(tk->lesson_dbfs)) { ore_place_close(p); return NULL; }
        for (int f = 0; f < PLC_BINS_16K; ++f) {
            if (!unpack_dn_bin(cur, tk->dn[f])) { ore_place_close(p); return NULL; }
            cur += PLC_PACKED_BIN;
        }
    }
    plc_rebuild(p);
    return p;
}
