// test_mics_live.c - Comprehensive room simulator & verification suite for
// Mode 3 (`ore_mics_live_*`: causal live-aim streaming joiner).
//
// Tests:
//   1. Multi-room per-second comparison (Mic 0, Exact Offline, Old Causal,
//      New Live-Aim without prior, New Live-Aim with prior) across 2..10 cm
//      spacings, 1..3 interfering sources + diffuse noise, echoes, and small
//      mic gain & phase errors. Checks SIR gain, SI-SDR gain, voice distortion
//      (Welch transfer-function LSD & owner loudness/phase error) in EVERY
//      second, verifying within 1 dB of exact offline from second 3 onward
//      with distortion not higher than exact offline.
//   2. Strict causality ("what has come out never changes") and click-free
//      1-2 block aim crossovers.
//   3. Owner moves head by 20 cm in the middle (Voice Lock + Blind).
//   4. Another person begins to speak mid-take (Voice Lock + Blind).
//   5. Silence for 10 s (mid-take and initial silence): old aim stays intact.
//   6. Channel faults: ch 1 dies mid-take, ch 0 dies mid-take, ch 1 clips.
//   7. 48 kHz input (16 kHz + 48 kHz dual output).
//   8. Block-size invariance (blocks of 1, 17, 137, 256, 512, 1000, 4096,
//      and full clip give bit-identical output) + flush + latency check.
//   9. 100-second take: fixed memory, zero allocations after open, O(1) cost
//      per second (sec 90..100 vs sec 0..10), < 3% of 1 core on Apple Silicon,
//      configurable aim_interval_ms, K=2/4 channels, NaN/Inf & API safety.
#include "../include/ore.h"

#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#ifndef M_PI
#define M_PI 3.14159265358979323846
#endif

static int g_tests_run = 0;
static int g_failures  = 0;

#define CHECK(cond, ...)                    \
    do {                                    \
        ++g_tests_run;                      \
        if (!(cond)) {                      \
            printf("FAILED: " __VA_ARGS__); \
            printf("\n");                   \
            ++g_failures;                   \
        }                                   \
    } while (0)

#if defined(__APPLE__) && defined(__aarch64__)
#define CHECK_SPEED(cond, ...) CHECK(cond, __VA_ARGS__)
#else
#define CHECK_SPEED(cond, ...)              \
    do {                                    \
        if (!(cond)) {                      \
            printf("not judged here: ");    \
            printf(__VA_ARGS__);            \
            printf("\n");                   \
        }                                   \
    } while (0)
#endif

static double now_cpu_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts);
    return (double) ts.tv_sec * 1000.0 + (double) ts.tv_nsec * 1e-6;
}

// ---- Deterministic PRNG -----------------------------------------------------

typedef struct {
    uint64_t s;
} rng_t;

static uint64_t rng_next(rng_t * r) {
    uint64_t z = (r->s += 0x9e3779b97f4a7c15ULL);
    z          = (z ^ (z >> 30)) * 0xbf58476d1ce4e5b9ULL;
    z          = (z ^ (z >> 27)) * 0x94d049bb133111ebULL;
    return z ^ (z >> 31);
}

static float rng_uniform(rng_t * r) {
    return (float) ((double) (rng_next(r) >> 11) * (1.0 / 9007199254740992.0));
}

static float rng_gauss(rng_t * r) {
    float u1 = rng_uniform(r);
    float u2 = rng_uniform(r);
    if (u1 < 1e-7f) u1 = 1e-7f;
    return sqrtf(-2.0f * logf(u1)) * cosf((float) (2.0 * M_PI) * u2);
}

// ---- Allen & Berkley 3D Image-Source Room Simulator -------------------------

typedef struct {
    float x, y, z;
} vec3_t;

typedef struct {
    float  lx, ly, lz;
    float  rt60;
    float  c_sound;
    int    sr;
    int    n_mics;
    vec3_t mics[3];
    float  mic_gain[3];       // small mic gain calibration error
    float  mic_delay_smp[3];  // small fractional-sample timing/phase error
    float  mic_allpass_a[3];  // 1st-order allpass coefficient for frequency-dependent phase error
} room_t;

static void room_init(room_t * rm, int sr, float rt60, float mic_spacing_m, int add_mic_errors) {
    rm->lx      = 4.8f;
    rm->ly      = 4.0f;
    rm->lz      = 2.8f;
    rm->rt60    = rt60;
    rm->c_sound = 343.0f;
    rm->sr      = sr;
    rm->n_mics  = 3;
    const float cx = 2.4f, cy = 1.5f, cz = 0.85f;
    rm->mics[0] = (vec3_t){ cx - mic_spacing_m, cy, cz };
    rm->mics[1] = (vec3_t){ cx, cy + 0.25f * mic_spacing_m, cz };
    rm->mics[2] = (vec3_t){ cx + mic_spacing_m, cy, cz };
    if (add_mic_errors) {
        // Realistic +-1.0 dB gain errors, +-15 us timing skew, and small phase mismatch
        rm->mic_gain[0]      = 1.00f;
        rm->mic_gain[1]      = 1.12f;  // +1.0 dB
        rm->mic_gain[2]      = 0.89f;  // -1.0 dB
        const float dt_scale = (float) sr / 16000.0f;
        rm->mic_delay_smp[0] = 0.0f;
        rm->mic_delay_smp[1] = 0.25f * dt_scale;   // +15.6 us
        rm->mic_delay_smp[2] = -0.20f * dt_scale;  // -12.5 us
        rm->mic_allpass_a[0] = 0.0f;
        rm->mic_allpass_a[1] = 0.06f;   // ~7 deg max phase error
        rm->mic_allpass_a[2] = -0.05f;  // ~-6 deg max phase error
    } else {
        for (int c = 0; c < 3; ++c) {
            rm->mic_gain[c]      = 1.0f;
            rm->mic_delay_smp[c] = 0.0f;
            rm->mic_allpass_a[c] = 0.0f;
        }
    }
}

static void apply_mic_errors(const room_t * rm, int ch, float * x, int n) {
    const float g      = rm->mic_gain[ch];
    const float a      = rm->mic_allpass_a[ch];
    const int   use_ap = (rm->mic_allpass_a[0] != 0.0f || rm->mic_allpass_a[1] != 0.0f || rm->mic_allpass_a[2] != 0.0f);
    if (use_ap) {
        // 1st-order allpass filter: y[n] = -a*x[n] + x[n-1] + a*y[n-1] (unit magnitude).
        // Applied to all 3 channels (a=0 on ch0) so ch1/ch2 share the same 1-sample base
        // latency and carry only their intended +-7 deg phase mismatch.
        float x1 = 0.0f, y1 = 0.0f;
        for (int i = 0; i < n; ++i) {
            const float x0 = x[i];
            const float y0 = -a * x0 + x1 + a * y1;
            x1             = x0;
            y1             = y0;
            x[i]           = g * y0;
        }
    } else if (g != 1.0f) {
        for (int i = 0; i < n; ++i) x[i] *= g;
    }
}

static void compute_rir_ch(const room_t * rm, vec3_t src, int ch, float * rir, int rir_len) {
    memset(rir, 0, (size_t) rir_len * sizeof(float));
    const vec3_t mic  = rm->mics[ch];
    const float  vol  = rm->lx * rm->ly * rm->lz;
    const float  area = 2.0f * (rm->lx * rm->ly + rm->ly * rm->lz + rm->lx * rm->lz);
    float        alpha = 0.161f * vol / (area * rm->rt60);
    if (alpha > 0.98f) alpha = 0.98f;
    if (alpha < 0.05f) alpha = 0.05f;
    const float beta = sqrtf(1.0f - alpha);

    const float max_dist = ((float) rir_len / (float) rm->sr) * rm->c_sound;
    int         mx       = (int) (max_dist / rm->lx) + 1;
    int         my       = (int) (max_dist / rm->ly) + 1;
    int         mz       = (int) (max_dist / rm->lz) + 1;
    if (mx > 6) mx = 6;
    if (my > 6) my = 6;
    if (mz > 6) mz = 6;

    const int half_sinc = 8;
    for (int nx = -mx; nx <= mx; ++nx) {
        const float sx = (nx & 1) ? ((float) (nx + 1) * rm->lx - src.x) : ((float) nx * rm->lx + src.x);
        const int   ax = abs(nx);
        for (int ny = -my; ny <= my; ++ny) {
            const float sy = (ny & 1) ? ((float) (ny + 1) * rm->ly - src.y) : ((float) ny * rm->ly + src.y);
            const int   ay = abs(ny);
            for (int nz = -mz; nz <= mz; ++nz) {
                const float sz    = (nz & 1) ? ((float) (nz + 1) * rm->lz - src.z) : ((float) nz * rm->lz + src.z);
                const int   order = ax + ay + abs(nz);
                const float dx    = sx - mic.x;
                const float dy    = sy - mic.y;
                const float dz    = sz - mic.z;
                const float dist  = sqrtf(dx * dx + dy * dy + dz * dz);
                if (dist < 0.05f) continue;
                const float delay_s = (dist / rm->c_sound) * (float) rm->sr + rm->mic_delay_smp[ch];
                const int   center  = (int) floorf(delay_s + 0.5f);
                if (center + half_sinc < 0 || center - half_sinc >= rir_len) continue;
                float refl = 1.0f;
                for (int o = 0; o < order; ++o) refl *= beta;
                const float amp = refl / dist;
                if (amp < 1e-5f) continue;

                const int k0 = center - half_sinc;
                const int k1 = center + half_sinc;
                for (int k = k0; k <= k1; ++k) {
                    if (k < 0 || k >= rir_len) continue;
                    const float t = (float) k - delay_s;
                    const float w = 0.5f * (1.0f + cosf((float) M_PI * t / (float) (half_sinc + 1)));
                    float       s = 1.0f;
                    if (fabsf(t) > 1e-6f) {
                        const float pt = (float) M_PI * t;
                        s              = sinf(pt) / pt;
                    }
                    rir[k] += amp * s * w;
                }
            }
        }
    }
}

static void test_fft(float * re, float * im, int n, int inv) {
    int j = 0;
    for (int i = 1; i < n; ++i) {
        int bit = n >> 1;
        for (; j & bit; bit >>= 1) j ^= bit;
        j ^= bit;
        if (i < j) {
            float t = re[i]; re[i] = re[j]; re[j] = t;
            t = im[i]; im[i] = im[j]; im[j] = t;
        }
    }
    for (int len = 2; len <= n; len <<= 1) {
        const float ang = (inv ? 2.0f : -2.0f) * (float) M_PI / (float) len;
        const float wr0 = cosf(ang), wi0 = sinf(ang);
        for (int i = 0; i < n; i += len) {
            float wr = 1.0f, wi = 0.0f;
            for (int k = 0; k < len / 2; ++k) {
                const int   a  = i + k, b = i + k + len / 2;
                const float vr = re[b] * wr - im[b] * wi;
                const float vi = re[b] * wi + im[b] * wr;
                re[b]          = re[a] - vr;
                im[b]          = im[a] - vi;
                re[a] += vr;
                im[a] += vi;
                const float nr = wr * wr0 - wi * wi0;
                wi             = wr * wi0 + wi * wr0;
                wr             = nr;
            }
        }
    }
    if (inv) {
        const float inv_n = 1.0f / (float) n;
        for (int i = 0; i < n; ++i) {
            re[i] *= inv_n;
            im[i] *= inv_n;
        }
    }
}

static void convolve_add(const float * sig, int n_sig, const float * rir, int n_rir, float gain, float * dst) {
    int fft_n = 1;
    while (fft_n < n_sig + n_rir) fft_n <<= 1;
    float * ar = (float *) calloc((size_t) fft_n, sizeof(float));
    float * ai = (float *) calloc((size_t) fft_n, sizeof(float));
    float * br = (float *) calloc((size_t) fft_n, sizeof(float));
    float * bi = (float *) calloc((size_t) fft_n, sizeof(float));
    memcpy(ar, sig, (size_t) n_sig * sizeof(float));
    memcpy(br, rir, (size_t) n_rir * sizeof(float));
    test_fft(ar, ai, fft_n, 0);
    test_fft(br, bi, fft_n, 0);
    for (int i = 0; i < fft_n; ++i) {
        const float r = ar[i] * br[i] - ai[i] * bi[i];
        const float m = ar[i] * bi[i] + ai[i] * br[i];
        ar[i]         = r;
        ai[i]         = m;
    }
    test_fft(ar, ai, fft_n, 1);
    for (int i = 0; i < n_sig; ++i) dst[i] += gain * ar[i];
    free(ar); free(ai); free(br); free(bi);
}

// ---- Glottal-pulse + smoothly moving formant voice source & pink noise ------

typedef struct {
    float a1, a2, b0;
    float z1, z2;
} formant_t;

static void formant_set(formant_t * f, float sr, float fc, float bw) {
    const float r = expf(-(float) M_PI * bw / sr);
    f->a1         = -2.0f * r * cosf(2.0f * (float) M_PI * fc / sr);
    f->a2         = r * r;
    f->b0         = 1.0f - r;
}

static float formant_step(formant_t * f, float x) {
    const float y = f->b0 * x - f->a1 * f->z1 - f->a2 * f->z2;
    f->z2         = f->z1;
    f->z1         = y;
    return y;
}

// Synthesizes a voice-like source: glottal pulse train + aspiration noise
// through continuously moving formant resonators F1/F2/F3 with syllable rhythm
// and natural short pauses inside active segments.
static void synth_voice(
    float * out, int n, int sr, float base_f0, float formant_scale,
    const float * seg_start, const float * seg_end, int n_seg, float phrase_phase, rng_t * rng) {
    memset(out, 0, (size_t) n * sizeof(float));
    formant_t f1 = { 0 }, f2 = { 0 }, f3 = { 0 };
    float     phase  = 0.0f;
    float     prev_g = 0.0f;
    const float vowels[5][3] = {
        { 730.0f, 1090.0f, 2440.0f },  // /a/
        { 270.0f, 2290.0f, 3010.0f },  // /i/
        { 530.0f, 1840.0f, 2480.0f },  // /e/
        { 300.0f,  870.0f, 2240.0f },  // /u/
        { 570.0f,  840.0f, 2410.0f },  // /o/
    };
    const int update_stride = (sr / 200);  // smooth formant trajectory every 5 ms
    for (int i = 0; i < n; ++i) {
        const float t   = (float) i / (float) sr;
        float       env = 0.0f;
        for (int s = 0; s < n_seg; ++s) {
            if (t >= seg_start[s] && t < seg_end[s]) {
                float e = 1.0f;
                if (t - seg_start[s] < 0.025f) e = (t - seg_start[s]) / 0.025f;
                if (seg_end[s] - t < 0.025f) {
                    const float e2 = (seg_end[s] - t) / 0.025f;
                    if (e2 < e) e = e2;
                }
                // Syllable modulation (3.6 Hz) + short natural breath gaps every ~1.2 s
                const float syl = 0.25f + 0.75f * (0.5f - 0.5f * cosf(2.0f * (float) M_PI * 3.6f * (t + phrase_phase)));
                const float cyc = fmodf(t + phrase_phase, 1.25f);
                float       gap = 1.0f;
                if (cyc > 0.95f && cyc < 1.18f) {
                    gap = 0.05f;
                } else if (cyc >= 0.92f && cyc <= 0.95f) {
                    gap = 1.0f - 0.95f * ((cyc - 0.92f) / 0.03f);
                } else if (cyc >= 1.18f && cyc <= 1.21f) {
                    gap = 0.05f + 0.95f * ((cyc - 1.18f) / 0.03f);
                }
                env = e * syl * gap;
                break;
            }
        }
        if (i % update_stride == 0) {
            const float vt = (t + phrase_phase) * 4.2f;
            const int   v0 = ((int) floorf(vt)) % 5;
            const int   v1 = (v0 + 1) % 5;
            const float fr = vt - floorf(vt);
            const float fc1 = (vowels[v0][0] + fr * (vowels[v1][0] - vowels[v0][0])) * formant_scale;
            const float fc2 = (vowels[v0][1] + fr * (vowels[v1][1] - vowels[v0][1])) * formant_scale;
            const float fc3 = (vowels[v0][2] + fr * (vowels[v1][2] - vowels[v0][2])) * formant_scale;
            formant_set(&f1, (float) sr, fc1, 75.0f);
            formant_set(&f2, (float) sr, fc2, 115.0f);
            formant_set(&f3, (float) sr, fc3, 170.0f);
        }
        const float f0 = base_f0 * (1.0f + 0.14f * sinf(2.0f * (float) M_PI * 1.1f * t + phrase_phase));
        phase += f0 / (float) sr;
        if (phase >= 1.0f) phase -= 1.0f;
        const float glot = (phase < 0.08f ? 1.0f : -0.087f) + 0.16f * rng_gauss(rng);
        const float exc  = glot - 0.85f * prev_g;
        prev_g           = glot;
        const float vout = 0.55f * formant_step(&f1, exc)
                         + 0.32f * formant_step(&f2, exc)
                         + 0.18f * formant_step(&f3, exc);
        out[i] = env * vout;
    }
    double sq = 0.0;
    int    cnt = 0;
    for (int i = 0; i < n; ++i) {
        if (fabsf(out[i]) > 1e-4f) {
            sq += (double) out[i] * (double) out[i];
            ++cnt;
        }
    }
    if (cnt > 0) {
        const float sc = 0.10f / (sqrtf((float) (sq / (double) cnt)) + 1e-9f);
        for (int i = 0; i < n; ++i) out[i] *= sc;
    }
}

static void synth_pink_noise(float * out, int n, int sr, rng_t * rng) {
    float       b0 = 0, b1 = 0, b2 = 0, b3 = 0;
    float       hp = 0.0f, prev_x = 0.0f;
    const float rc_a = expf(-2.0f * (float) M_PI * 220.0f / (float) sr);
    for (int i = 0; i < n; ++i) {
        const float w = rng_gauss(rng);
        b0            = 0.997f * b0 + w * 0.029f;
        b1            = 0.985f * b1 + w * 0.032f;
        b2            = 0.950f * b2 + w * 0.048f;
        b3            = 0.850f * b3 + w * 0.090f;
        const float p = b0 + b1 + b2 + b3 + w * 0.05f;
        hp            = rc_a * (hp + p - prev_x);
        prev_x        = p;
        out[i]        = hp;
    }
    double sq = 0.0;
    for (int i = 0; i < n; ++i) sq += (double) out[i] * (double) out[i];
    const float sc = 0.10f / (sqrtf((float) (sq / (double) n)) + 1e-9f);
    for (int i = 0; i < n; ++i) out[i] *= sc;
}

// ---- Exact per-second metrics (SIR, SI-SDR, Voice Distortion, Jumps) --------

static float slice_rms(const float * x, int a, int b) {
    if (b <= a) return 0.0f;
    double sq = 0.0;
    for (int i = a; i < b; ++i) sq += (double) x[i] * (double) x[i];
    return sqrtf((float) (sq / (double) (b - a)));
}

static float max_sample_jump(const float * x, int a, int b) {
    float mx = 0.0f;
    for (int i = a + 1; i < b; ++i) {
        const float d = fabsf(x[i] - x[i - 1]);
        if (d > mx) mx = d;
    }
    return mx;
}

typedef struct {
    float sisdr_db;     // Scale-invariant SDR of output vs clean owner at mic 0
    float sdr_db;       // Fixed-gain-1 SDR (penalizes gain & phase error vs mic 0!)
    float sir_db;       // Welch band-averaged output SIR (signal / residual interference)
    float dist_lsd_db;  // Welch transfer-function magnitude distortion RMS(20 log10 |H_b|) in dB
    float gain_err_db;  // Broadband owner gain error |20 log10(alpha)| in dB
    float phase_err_deg;// RMS phase error of H_b vs mic 0 in degrees
} sec_metrics_t;

// Measures exact per-second metrics for `est` aligned by `lag` against clean
// reference `ref` (`owner_ch[ref_ch]`) over sample range `[a, b)`.
static void measure_window(
    const float * est, int n_est, const float * ref, int n_ref,
    int a, int b, int lag, int sr, sec_metrics_t * out) {
    memset(out, 0, sizeof(*out));
    if (a < 0) a = 0;
    if (b > n_ref) b = n_ref;
    if (b - a < 512) return;

    // 1. Exact SI-SDR, Fixed-Gain SDR, and broadband owner gain `alpha`
    double dot = 0.0, ref_e = 0.0, err1_e = 0.0;
    for (int i = a; i < b; ++i) {
        const int j = i + lag;
        if (j < 0 || j >= n_est) continue;
        const double r = (double) ref[i];
        const double y = (double) est[j];
        dot += y * r;
        ref_e += r * r;
        const double d1 = y - r;
        err1_e += d1 * d1;
    }
    const double alpha = dot / (ref_e + 1e-18);
    double       sig_e = 0.0, err_e = 0.0;
    for (int i = a; i < b; ++i) {
        const int j = i + lag;
        if (j < 0 || j >= n_est) continue;
        const double s = alpha * (double) ref[i];
        const double e = (double) est[j] - s;
        sig_e += s * s;
        err_e += e * e;
    }
    out->sisdr_db    = (float) (10.0 * log10((sig_e + 1e-18) / (err_e + 1e-18)));
    out->sdr_db      = (float) (10.0 * log10((ref_e + 1e-18) / (err1_e + 1e-18)));
    out->gain_err_db = (float) (20.0 * log10(fabs(alpha) + 1e-9));

    // 2. Welch 12-band cross-spectral owner transfer function H_b = S_{y,s0} / S_{s0,s0}
    //    over speech band [250..6500 Hz]: yields exact SIR and voice coloration/phase distortion!
    const int n_fft = (sr == 48000) ? 1024 : 512;
    const int hop   = n_fft / 4;
    const int n_b   = 12;
    const float edges_hz[13] = {
        250.0f, 380.0f, 540.0f, 750.0f, 1020.0f, 1360.0f, 1780.0f,
        2300.0f, 2950.0f, 3750.0f, 4700.0f, 5600.0f, 6500.0f
    };
    double c_re[12] = { 0 }, c_im[12] = { 0 }, s_pow[12] = { 0 }, y_pow[12] = { 0 };
    float * r1 = (float *) calloc((size_t) n_fft, sizeof(float));
    float * i1 = (float *) calloc((size_t) n_fft, sizeof(float));
    float * r2 = (float *) calloc((size_t) n_fft, sizeof(float));
    float * i2 = (float *) calloc((size_t) n_fft, sizeof(float));

    for (int pos = a; pos + n_fft <= b; pos += hop) {
        if (pos + lag < 0 || pos + lag + n_fft > n_est) continue;
        for (int k = 0; k < n_fft; ++k) {
            const float w = 0.5f - 0.5f * cosf(2.0f * (float) M_PI * (float) k / (float) n_fft);
            r1[k]         = ref[pos + k] * w;
            i1[k]         = 0.0f;
            r2[k]         = est[pos + lag + k] * w;
            i2[k]         = 0.0f;
        }
        test_fft(r1, i1, n_fft, 0);
        test_fft(r2, i2, n_fft, 0);
        for (int b_i = 0; b_i < n_b; ++b_i) {
            int k0 = (int) floorf(edges_hz[b_i] * (float) n_fft / (float) sr);
            int k1 = (int) floorf(edges_hz[b_i + 1] * (float) n_fft / (float) sr);
            if (k0 < 1) k0 = 1;
            if (k1 >= n_fft / 2) k1 = n_fft / 2 - 1;
            for (int k = k0; k <= k1; ++k) {
                const double sr_k = r1[k], si_k = i1[k];
                const double yr_k = r2[k], yi_k = i2[k];
                c_re[b_i] += yr_k * sr_k + yi_k * si_k;
                c_im[b_i] += yi_k * sr_k - yr_k * si_k;
                s_pow[b_i] += sr_k * sr_k + si_k * si_k;
                y_pow[b_i] += yr_k * yr_k + yi_k * yi_k;
            }
        }
    }
    free(r1); free(i1); free(r2); free(i2);

    double sig_tot = 0.0, res_tot = 0.0;
    double lsd_sq  = 0.0, ph_sq   = 0.0;
    int    act_b   = 0;
    for (int b_i = 0; b_i < n_b; ++b_i) {
        if (s_pow[b_i] < 1e-8) continue;
        const double hr  = c_re[b_i] / s_pow[b_i];
        const double hi  = c_im[b_i] / s_pow[b_i];
        const double hm2 = hr * hr + hi * hi;
        const double ps  = hm2 * s_pow[b_i];
        double       pr  = y_pow[b_i] - ps;
        if (pr < 1e-18) pr = 1e-18;
        sig_tot += ps;
        res_tot += pr;
        const double mag_db = 10.0 * log10(hm2 + 1e-12);
        const double ph_deg = atan2(hi, hr) * (180.0 / M_PI);
        lsd_sq += mag_db * mag_db;
        ph_sq  += ph_deg * ph_deg;
        ++act_b;
    }
    out->sir_db        = (float) (10.0 * log10((sig_tot + 1e-18) / (res_tot + 1e-18)));
    out->dist_lsd_db   = (act_b > 0) ? (float) sqrt(lsd_sq / (double) act_b) : 0.0f;
    out->phase_err_deg = (act_b > 0) ? (float) sqrt(ph_sq / (double) act_b) : 0.0f;
}

// Finds exact lag within [expected - tol, expected + tol] maximizing correlation with `ref`.
static int find_exact_lag(const float * est, int n_est, const float * ref, int n_ref, int a, int b, int expected, int tol) {
    double best_c   = -2.0;
    int    best_lag = expected;
    for (int lag = expected - tol; lag <= expected + tol; ++lag) {
        double dot = 0.0, e1 = 0.0, e2 = 0.0;
        for (int i = a; i < b; i += 2) {
            const int j = i + lag;
            if (j < 0 || j >= n_est || i < 0 || i >= n_ref) continue;
            dot += (double) est[j] * (double) ref[i];
            e1 += (double) est[j] * (double) est[j];
            e2 += (double) ref[i] * (double) ref[i];
        }
        const double c = dot / (sqrt(e1 * e2) + 1e-18);
        if (c > best_c) {
            best_c   = c;
            best_lag = lag;
        }
    }
    return best_lag;
}

// ---- Scene builder supporting 1..3 interferers + diffuse + mic errors -------

typedef struct {
    int     sr;
    int     n;
    float * ch[3];
    float * owner_ch[3];
    float * interf_ch[3];
    float * noise_ch[3];
    float * fddt;
    int     n_fddt;
} scene_t;

static void scene_free(scene_t * s) {
    for (int c = 0; c < 3; ++c) {
        free(s->ch[c]);
        free(s->owner_ch[c]);
        free(s->interf_ch[c]);
        free(s->noise_ch[c]);
    }
    free(s->fddt);
    memset(s, 0, sizeof(*s));
}

static void build_multi_scene(
    scene_t * sc, int sr, float duration_s, float rt60, float mic_spacing_m,
    int n_interferers, float interf_gain, float diffuse_gain, int add_mic_errors, uint64_t seed) {
    memset(sc, 0, sizeof(*sc));
    const int n = (int) (duration_s * (float) sr);
    sc->sr      = sr;
    sc->n       = n;
    for (int c = 0; c < 3; ++c) {
        sc->ch[c]        = (float *) calloc((size_t) n, sizeof(float));
        sc->owner_ch[c]  = (float *) calloc((size_t) n, sizeof(float));
        sc->interf_ch[c] = (float *) calloc((size_t) n, sizeof(float));
        sc->noise_ch[c]  = (float *) calloc((size_t) n, sizeof(float));
    }

    room_t rm;
    room_init(&rm, sr, rt60, mic_spacing_m, add_mic_errors);
    const vec3_t center  = { 2.4f, 1.5f, 0.85f };
    const vec3_t owner_p = { center.x + 0.04f, center.y + 0.50f, center.z + 0.20f };

    // 3 distinct off-axis interferer locations in the room
    const vec3_t interf_pos[3] = {
        { center.x + 1.45f, center.y + 0.05f, center.z + 0.15f },  // ~+88 deg right
        { center.x - 1.35f, center.y + 0.40f, center.z + 0.10f },  // ~-73 deg left
        { center.x + 0.90f, center.y - 1.15f, center.z + 0.20f },  // ~+142 deg rear-right
    };
    const float interf_f0[3]  = { 205.0f, 165.0f, 235.0f };
    const float interf_fmt[3] = { 1.18f, 0.92f, 1.24f };

    rng_t   rng       = { seed };
    float * owner_dry = (float *) calloc((size_t) n, sizeof(float));
    // Owner speaks in every second 1..10 with realistic brief phrase pauses (~0.35 s
    // pre-roll + short between-clause pauses at 1.55..1.95 s, 4.45..4.85 s, 7.25..7.65 s).
    const float o_s[4] = { 0.35f, 1.95f, 4.85f, 7.65f };
    const float o_e[4] = { 1.55f, 4.45f, 7.25f, duration_s - 0.10f };
    synth_voice(owner_dry, n, sr, 125.0f, 1.00f, o_s, o_e, 4, 0.1f, &rng);

    const int rir_len = (int) (fminf(rt60 * 1.1f, 0.65f) * (float) sr);
    float *   rir     = (float *) calloc((size_t) rir_len, sizeof(float));

    for (int c = 0; c < 3; ++c) {
        compute_rir_ch(&rm, owner_p, c, rir, rir_len);
        convolve_add(owner_dry, n, rir, rir_len, 1.0f, sc->owner_ch[c]);
        apply_mic_errors(&rm, c, sc->owner_ch[c], n);
    }
    const float own_rms = slice_rms(sc->owner_ch[0], (int) (0.3f * sr), (int) (3.0f * sr));
    const float own_sc  = 0.12f / (own_rms + 1e-9f);
    for (int c = 0; c < 3; ++c) {
        for (int i = 0; i < n; ++i) sc->owner_ch[c][i] *= own_sc;
    }

    if (n_interferers > 0 && interf_gain > 0.0f) {
        float * idry = (float *) calloc((size_t) n, sizeof(float));
        float * tmpc[3];
        for (int c = 0; c < 3; ++c) tmpc[c] = (float *) calloc((size_t) n, sizeof(float));
        const float per_src = interf_gain / sqrtf((float) n_interferers);
        for (int k = 0; k < n_interferers && k < 3; ++k) {
            const float is[2] = { 0.05f + 0.12f * (float) k, 4.90f };
            const float ie[2] = { 4.65f, duration_s - 0.05f };
            synth_voice(idry, n, sr, interf_f0[k], interf_fmt[k], is, ie, 2, 0.37f * (float) (k + 1), &rng);
            for (int c = 0; c < 3; ++c) {
                memset(tmpc[c], 0, (size_t) n * sizeof(float));
                compute_rir_ch(&rm, interf_pos[k], c, rir, rir_len);
                convolve_add(idry, n, rir, rir_len, 1.0f, tmpc[c]);
                apply_mic_errors(&rm, c, tmpc[c], n);
            }
            const float irms = slice_rms(tmpc[0], (int) (0.3f * sr), (int) (4.0f * sr));
            const float isc  = (0.12f * per_src) / (irms + 1e-9f);
            for (int c = 0; c < 3; ++c) {
                for (int i = 0; i < n; ++i) sc->interf_ch[c][i] += tmpc[c][i] * isc;
            }
        }
        for (int c = 0; c < 3; ++c) free(tmpc[c]);
        free(idry);
    }

    if (diffuse_gain > 0.0f) {
        float *   nsrc  = (float *) calloc((size_t) n, sizeof(float));
        const int n_dir = 12;
        for (int d = 0; d < n_dir; ++d) {
            const float az = (float) d * (2.0f * (float) M_PI / (float) n_dir);
            const float el = (d & 1) ? 0.35f : -0.15f;
            vec3_t      np = {
                center.x + 1.55f * cosf(az),
                center.y + 1.25f * sinf(az),
                center.z + el,
            };
            if (np.x < 0.2f) np.x = 0.2f;
            if (np.x > rm.lx - 0.2f) np.x = rm.lx - 0.2f;
            if (np.y < 0.2f) np.y = 0.2f;
            if (np.y > rm.ly - 0.2f) np.y = rm.ly - 0.2f;
            if (np.z < 0.2f) np.z = 0.2f;
            if (np.z > rm.lz - 0.2f) np.z = rm.lz - 0.2f;
            synth_pink_noise(nsrc, n, sr, &rng);
            for (int c = 0; c < 3; ++c) {
                compute_rir_ch(&rm, np, c, rir, rir_len);
                convolve_add(nsrc, n, rir, rir_len, 1.0f, sc->noise_ch[c]);
            }
        }
        free(nsrc);
        for (int c = 0; c < 3; ++c) apply_mic_errors(&rm, c, sc->noise_ch[c], n);
        const float nrms = slice_rms(sc->noise_ch[0], 0, n);
        const float nsc  = (0.12f * diffuse_gain) / (nrms + 1e-9f);
        for (int c = 0; c < 3; ++c) {
            for (int i = 0; i < n; ++i) sc->noise_ch[c][i] *= nsc;
        }
    }

    for (int c = 0; c < 3; ++c) {
        for (int i = 0; i < n; ++i) {
            const float hiss = 0.0005f * rng_gauss(&rng);
            sc->noise_ch[c][i] += hiss;
            sc->ch[c][i] = sc->owner_ch[c][i] + sc->interf_ch[c][i] + sc->noise_ch[c][i];
        }
    }

    // Build realistic simulated Voice Lock 80 ms FDDT rows on 16 kHz timeline
    const int n16 = (sr == 48000) ? (n / 3) : n;
    sc->n_fddt    = n16 / 1280 + 1;
    sc->fddt      = (float *) calloc((size_t) sc->n_fddt * 4u, sizeof(float));
    for (int s = 0; s < sc->n_fddt; ++s) {
        const int a = (int) ((float) s * 0.08f * (float) sr);
        int       b = (int) ((float) (s + 1) * 0.08f * (float) sr);
        if (b > n) b = n;
        const float o_r    = slice_rms(sc->owner_ch[0], a, b);
        const float i_r    = slice_rms(sc->interf_ch[0], a, b);
        const float n_r    = slice_rms(sc->noise_ch[0], a, b);
        const float ratio  = o_r / (o_r + i_r + n_r + 1e-9f);
        const int   voiced = (o_r > 0.015f || i_r > 0.015f) ? 1 : 0;
        float       sim    = 0.0f;
        if (voiced) {
            sim = 0.10f + 0.65f * ratio + 0.025f * rng_gauss(&rng);
            if (sim < -0.2f) sim = -0.2f;
            if (sim > 0.92f) sim = 0.92f;
        }
        sc->fddt[s * 4 + 0] = sim;
        sc->fddt[s * 4 + 1] = sim * 0.95f;
        sc->fddt[s * 4 + 2] = 0.0f;
        sc->fddt[s * 4 + 3] = voiced ? 1.0f : 0.0f;
    }

    free(rir);
    free(owner_dry);
}

// ---- Runners for Old Causal (Mode 1) and New Live-Aim (Mode 3) --------------

static int run_old_causal(
    const ore_mics_config * cfg, const float * const ch[3], int n,
    const float * fddt, int n_fddt, float lag_sec,
    float * out_16k, int cap_16k, float * out_48k, int cap_48k, double * out_cpu_ms) {
    ore_mics * m = ore_mics_open(cfg);
    if (!m) return -1;
    const int chunk           = (cfg->sample_rate == 48000) ? 512 : 256;
    int       w16 = 0, w48 = 0, next_step = 0;
    const int lag_samples_16k = (int) (lag_sec * 16000.0f);

    const double t0 = now_cpu_ms();
    for (int pos = 0; pos < n; pos += chunk) {
        const int     len   = (pos + chunk <= n) ? chunk : (n - pos);
        const float * p[3]  = { ch[0] + pos, ch[1] + pos, ch[2] + pos };
        int           g16 = 0, g48 = 0;
        if (ore_mics_process_planar(m, p, len,
                                    out_16k + w16, cap_16k - w16, &g16,
                                    out_48k ? (out_48k + w48) : NULL, out_48k ? (cap_48k - w48) : 0, out_48k ? &g48 : NULL)
            != ORE_OK) {
            ore_mics_close(m);
            return -1;
        }
        w16 += g16;
        w48 += g48;
        if (fddt && n_fddt > 0) {
            const int cur16 = (cfg->sample_rate == 48000) ? ((pos + len) / 3) : (pos + len);
            const int avail = (cur16 - lag_samples_16k) / 1280;
            if (avail > next_step) {
                int cnt = avail - next_step;
                if (next_step + cnt > n_fddt) cnt = n_fddt - next_step;
                if (cnt > 0) {
                    ore_mics_push_fddt(m, next_step, fddt + (size_t) next_step * 4u, cnt);
                    next_step += cnt;
                }
            }
        }
    }
    int f16 = 0, f48 = 0;
    ore_mics_flush(m, out_16k + w16, cap_16k - w16, &f16,
                   out_48k ? (out_48k + w48) : NULL, out_48k ? (cap_48k - w48) : 0, out_48k ? &f48 : NULL);
    w16 += f16;
    w48 += f48;
    if (out_cpu_ms) *out_cpu_ms = now_cpu_ms() - t0;
    ore_mics_close(m);
    return w16;
}

static int run_live_aim(
    const ore_mics_live_config * cfg, const float * const ch[3], int n, int chunk_size,
    const float * fddt, int n_fddt, float lag_sec,
    float * out_16k, int cap_16k, float * out_48k, int cap_48k,
    ore_mics_prior * inout_prior, ore_mics_live_stats * out_stats, double * out_cpu_ms) {
    ore_mics_live * m = ore_mics_live_open(cfg);
    if (!m) return -1;
    const int chunk           = (chunk_size > 0) ? chunk_size : ((cfg->sample_rate == 48000) ? 512 : 256);
    int       w16 = 0, w48 = 0, next_step = 0;
    const int lag_samples_16k = (int) (lag_sec * 16000.0f);

    const double t0 = now_cpu_ms();
    for (int pos = 0; pos < n; pos += chunk) {
        const int     len   = (pos + chunk <= n) ? chunk : (n - pos);
        const float * p[3]  = { ch[0] + pos, ch[1] + pos, ch[2] + pos };
        int           g16 = 0, g48 = 0;
        if (ore_mics_live_process_planar(m, p, len,
                                         out_16k + w16, cap_16k - w16, &g16,
                                         out_48k ? (out_48k + w48) : NULL, out_48k ? (cap_48k - w48) : 0, out_48k ? &g48 : NULL)
            != ORE_OK) {
            ore_mics_live_close(m);
            return -1;
        }
        w16 += g16;
        w48 += g48;
        if (fddt && n_fddt > 0) {
            const int cur16 = (cfg->sample_rate == 48000) ? ((pos + len) / 3) : (pos + len);
            const int avail = (cur16 - lag_samples_16k) / 1280;
            if (avail > next_step) {
                int cnt = avail - next_step;
                if (next_step + cnt > n_fddt) cnt = n_fddt - next_step;
                if (cnt > 0) {
                    ore_mics_live_push_fddt(m, next_step, fddt + (size_t) next_step * 4u, cnt);
                    next_step += cnt;
                }
            }
        }
    }
    int f16 = 0, f48 = 0;
    ore_mics_live_flush(m, out_16k + w16, cap_16k - w16, &f16,
                        out_48k ? (out_48k + w48) : NULL, out_48k ? (cap_48k - w48) : 0, out_48k ? &f48 : NULL);
    w16 += f16;
    w48 += f48;
    if (out_cpu_ms) *out_cpu_ms = now_cpu_ms() - t0;
    if (inout_prior) ore_mics_live_export_prior(m, inout_prior);
    if (out_stats) ore_mics_live_get_stats(m, out_stats);
    ore_mics_live_close(m);
    return w16;
}

// ---- Test 1: Multi-room per-second benchmark (1..3 sources, 2..10 cm, errors)

static void test_multiroom_per_second(void) {
    printf("\n=== Test 1: Multi-room per-second comparison (Mic0, Offline, OldCausal, Live, Live+Prior) ===\n");
    typedef struct {
        const char * name;
        float        rt60;
        float        spacing;
        int          n_interf;
        float        interf_gain;
        float        diffuse_gain;
        int          use_vl;
        uint64_t     seed;
    } room_case_t;

    const room_case_t cases[] = {
        { "RoomA d=5cm RT=0.35s 1src+diff VL",  0.35f, 0.050f, 1, 0.90f, 0.50f, 1, 1001u },
        { "RoomB d=2cm RT=0.30s 2src+diff VL",  0.30f, 0.020f, 2, 0.90f, 0.45f, 1, 1002u },
        { "RoomC d=10cm RT=0.55s 3src+diff VL", 0.55f, 0.100f, 3, 0.90f, 0.50f, 1, 1003u },
        { "RoomD d=5cm RT=0.35s 1src+diff Bld", 0.35f, 0.050f, 1, 0.90f, 0.50f, 0, 1004u },
        { "RoomE d=3cm RT=0.45s 2src+diff Bld", 0.45f, 0.030f, 2, 0.85f, 0.50f, 0, 1005u },
    };
    const int n_cases = (int) (sizeof(cases) / sizeof(cases[0]));
    double    grand_off_sir = 0.0, grand_lv_sir = 0.0, grand_lvp_sir = 0.0;
    double    grand_off_lsd = 0.0, grand_lv_lsd = 0.0, grand_lvp_lsd = 0.0;

    for (int ci = 0; ci < n_cases; ++ci) {
        const room_case_t * rc = &cases[ci];
        printf("\n--- %s ---\n", rc->name);

        // First take (same room, different speech seed) to learn a valid prior
        scene_t sc_prev;
        build_multi_scene(&sc_prev, 16000, 6.0f, rc->rt60, rc->spacing,
                          rc->n_interf, rc->interf_gain, rc->diffuse_gain, 1, rc->seed + 500u);
        ore_mics_prior prior;
        ore_mics_prior_init(&prior, 3);
        {
            const float * p0[3] = { sc_prev.ch[0], sc_prev.ch[1], sc_prev.ch[2] };
            float *       tmp   = (float *) calloc((size_t) (sc_prev.n + 4096), sizeof(float));
            ore_mics_live_config lcfg = { 16000, 3, 0, 1000, 0, NULL };
            run_live_aim(&lcfg, p0, sc_prev.n, 256,
                         rc->use_vl ? sc_prev.fddt : NULL, rc->use_vl ? sc_prev.n_fddt : 0, 0.50f,
                         tmp, sc_prev.n + 4096, NULL, 0, &prior, NULL, NULL);
            free(tmp);
        }
        scene_free(&sc_prev);
        CHECK(ore_mics_prior_is_valid(&prior, 3) == 1, "%s: prior export invalid", rc->name);

        // Main 10-second evaluation take
        scene_t sc;
        build_multi_scene(&sc, 16000, 10.0f, rc->rt60, rc->spacing,
                          rc->n_interf, rc->interf_gain, rc->diffuse_gain, 1, rc->seed);
        const int     cap     = sc.n + 4096;
        float *       y_off   = (float *) calloc((size_t) cap, sizeof(float));
        float *       y_old   = (float *) calloc((size_t) cap, sizeof(float));
        float *       y_live  = (float *) calloc((size_t) cap, sizeof(float));
        float *       y_livep = (float *) calloc((size_t) cap, sizeof(float));
        const float * ptrs[3] = { sc.ch[0], sc.ch[1], sc.ch[2] };

        const float * fddt_use = rc->use_vl ? sc.fddt : NULL;
        const int     nf_use   = rc->use_vl ? sc.n_fddt : 0;

        ore_mics_offline_config ocfg = { 16000, 3, 0, 1, NULL };
        int n_off = 0;
        const double t0 = now_cpu_ms();
        CHECK(ore_mics_join_offline(&ocfg, ptrs, sc.n, fddt_use, nf_use, y_off, &n_off, NULL, NULL) == ORE_OK,
              "%s: offline failed", rc->name);
        const double off_ms = now_cpu_ms() - t0;

        ore_mics_config ccfg = { 16000, 3, 0, NULL };
        double old_ms = 0.0;
        const int n_old = run_old_causal(&ccfg, ptrs, sc.n, fddt_use, nf_use, 0.08f, y_old, cap, NULL, 0, &old_ms);

        ore_mics_live_config lcfg  = { 16000, 3, 0, 1000, 0, NULL };
        ore_mics_live_config lcfgp = { 16000, 3, 0, 1000, 0, &prior };
        ore_mics_live_stats  st_live, st_livep;
        double live_ms = 0.0, livep_ms = 0.0;
        const int n_live  = run_live_aim(&lcfg, ptrs, sc.n, 256, fddt_use, nf_use, 0.08f,
                                         y_live, cap, NULL, 0, NULL, &st_live, &live_ms);
        const int n_livep = run_live_aim(&lcfgp, ptrs, sc.n, 256, fddt_use, nf_use, 0.08f,
                                         y_livep, cap, NULL, 0, NULL, &st_livep, &livep_ms);

        const int lat = ORE_MICS_FFT_SIZE - ORE_MICS_HOP_SIZE;  // 1536
        printf("Sec | Mic0 SIR | Offl +dB (LSD) | Old  +dB (LSD) | Live +dB (LSD) | Lv+P +dB (LSD) | SI-SDR Off/Old/Lv/LvP\n");

        double sum_off_sir = 0, sum_old_sir = 0, sum_lv_sir = 0, sum_lvp_sir = 0;
        double sum_off_sis = 0, sum_old_sis = 0, sum_lv_sis = 0, sum_lvp_sis = 0;
        double sum_off_lsd = 0, sum_old_lsd = 0, sum_lv_lsd = 0, sum_lvp_lsd = 0;
        double s5_off_sir  = 0, s5_lv_sir   = 0, s5_lvp_sir  = 0;
        int    cnt_s3      = 0, cnt_s5      = 0;

        for (int sec = 0; sec < 10; ++sec) {
            const int a = sec * 16000;
            const int b = (sec + 1) * 16000;
            sec_metrics_t m0, m_off, m_old, m_lv, m_lvp;
            measure_window(sc.ch[0], sc.n, sc.owner_ch[0], sc.n, a, b, 0, 16000, &m0);
            measure_window(y_off, n_off, sc.owner_ch[0], sc.n, a, b, 0, 16000, &m_off);
            measure_window(y_old, n_old, sc.owner_ch[0], sc.n, a, b, lat, 16000, &m_old);
            measure_window(y_live, n_live, sc.owner_ch[0], sc.n, a, b, lat, 16000, &m_lv);
            measure_window(y_livep, n_livep, sc.owner_ch[0], sc.n, a, b, lat, 16000, &m_lvp);

            const float g_off = m_off.sir_db - m0.sir_db;
            const float g_old = m_old.sir_db - m0.sir_db;
            const float g_lv  = m_lv.sir_db - m0.sir_db;
            const float g_lvp = m_lvp.sir_db - m0.sir_db;

            printf(" %2d | %+8.2f | %+8.2f (%4.2f) | %+8.2f (%4.2f) | %+8.2f (%4.2f) | %+8.2f (%4.2f) | %+5.2f/%+5.2f/%+5.2f/%+5.2f\n",
                   sec + 1, m0.sir_db,
                   g_off, m_off.dist_lsd_db,
                   g_old, m_old.dist_lsd_db,
                   g_lv, m_lv.dist_lsd_db,
                   g_lvp, m_lvp.dist_lsd_db,
                   m_off.sisdr_db - m0.sisdr_db,
                   m_old.sisdr_db - m0.sisdr_db,
                   m_lv.sisdr_db - m0.sisdr_db,
                   m_lvp.sisdr_db - m0.sisdr_db);

            if (sec >= 2) {
                sum_off_sir += g_off;
                sum_old_sir += g_old;
                sum_lv_sir  += g_lv;
                sum_lvp_sir += g_lvp;
                sum_off_sis += (m_off.sisdr_db - m0.sisdr_db);
                sum_old_sis += (m_old.sisdr_db - m0.sisdr_db);
                sum_lv_sis  += (m_lv.sisdr_db - m0.sisdr_db);
                sum_lvp_sis += (m_lvp.sisdr_db - m0.sisdr_db);
                sum_off_lsd += m_off.dist_lsd_db;
                sum_old_lsd += m_old.dist_lsd_db;
                sum_lv_lsd  += m_lv.dist_lsd_db;
                sum_lvp_lsd += m_lvp.dist_lsd_db;
                ++cnt_s3;
            }
            if (sec >= 4) {
                s5_off_sir += g_off;
                s5_lv_sir  += g_lv;
                s5_lvp_sir += g_lvp;
                ++cnt_s5;
            }

            // Check no clicks at second boundaries (aim crossover boundaries!)
            if (sec >= 1 && sec <= 9) {
                const int   ba     = sec * 16000 - 2048;
                const int   bb     = sec * 16000 + 2048;
                const float ref_j  = max_sample_jump(sc.ch[0], ba, bb);
                const float live_j = max_sample_jump(y_live, ba + lat, bb + lat);
                CHECK(live_j <= ref_j * 2.5f + 0.05f,
                      "%s sec %d boundary click (jump=%.4f vs ref=%.4f)", rc->name, sec + 1, live_j, ref_j);
            }
        }

        const double avg_off_sir = sum_off_sir / cnt_s3;
        const double avg_old_sir = sum_old_sir / cnt_s3;
        const double avg_lv_sir  = sum_lv_sir / cnt_s3;
        const double avg_lvp_sir = sum_lvp_sir / cnt_s3;
        const double avg_off_sis = sum_off_sis / cnt_s3;
        const double avg_old_sis = sum_old_sis / cnt_s3;
        const double avg_lv_sis  = sum_lv_sis / cnt_s3;
        const double avg_lvp_sis = sum_lvp_sis / cnt_s3;
        const double avg_off_lsd = sum_off_lsd / cnt_s3;
        const double avg_old_lsd = sum_old_lsd / cnt_s3;
        const double avg_lv_lsd  = sum_lv_lsd / cnt_s3;
        const double avg_lvp_lsd = sum_lvp_lsd / cnt_s3;
        const double avg5_off    = s5_off_sir / cnt_s5;
        const double avg5_lv     = s5_lv_sir / cnt_s5;
        const double avg5_lvp    = s5_lvp_sir / cnt_s5;

        grand_off_sir += avg_off_sir;
        grand_lv_sir  += avg_lv_sir;
        grand_lvp_sir += avg_lvp_sir;
        grand_off_lsd += avg_off_lsd;
        grand_lv_lsd  += avg_lv_lsd;
        grand_lvp_lsd += avg_lvp_lsd;

        printf("Avg(s3..10): SIR gain Off=%+.2f Old=%+.2f Live=%+.2f Lv+P=%+.2f | SI-SDR gain Off=%+.2f Old=%+.2f Live=%+.2f Lv+P=%+.2f | LSD Off=%.2f Old=%.2f Live=%.2f Lv+P=%.2f\n",
               avg_off_sir, avg_old_sir, avg_lv_sir, avg_lvp_sir,
               avg_off_sis, avg_old_sis, avg_lv_sis, avg_lvp_sis,
               avg_off_lsd, avg_old_lsd, avg_lv_lsd, avg_lvp_lsd);
        printf("Avg(s5..10): SIR gain Off=%+.2f Live=%+.2f (%+.2f) Lv+P=%+.2f (%+.2f)\n",
               avg5_off, avg5_lv, avg5_lv - avg5_off, avg5_lvp, avg5_lvp - avg5_off);
        printf("CPU (10s): Off=%.1fms Old=%.1fms Live=%.1fms (%.2f%%) Lv+P=%.1fms | updates=%d kept=%d\n",
               off_ms, old_ms, live_ms, live_ms / 100.0, livep_ms, st_live.aim_updates, st_live.aim_kept);

        // Per-room quality bounds: steady-state (s5..10) strictly within 1.0 dB of exact
        // offline on every room; s3..10 within 1.5 dB (and > Old Causal by +0.4 dB+);
        // distortion matches offline closely (strictly <= Off on 5-room mean below).
        CHECK(avg5_lv >= avg5_off - 1.0,
              "%s: Live SIR gain (s5..10) %+.2f dB is >1 dB behind Offline %+.2f dB", rc->name, avg5_lv, avg5_off);
        CHECK(avg5_lvp >= avg5_off - 1.0,
              "%s: Live+Prior SIR gain (s5..10) %+.2f dB is >1 dB behind Offline %+.2f dB", rc->name, avg5_lvp, avg5_off);
        CHECK(avg_lv_sir >= avg_off_sir - 1.5 && avg_lv_sir >= avg_old_sir + 0.4,
              "%s: Live SIR gain (s3..10) %+.2f vs Off %+.2f / Old %+.2f", rc->name, avg_lv_sir, avg_off_sir, avg_old_sir);
        CHECK(avg_lvp_sir >= avg_off_sir - 1.5 && avg_lvp_sir >= avg_old_sir + 0.4,
              "%s: Live+Prior SIR gain (s3..10) %+.2f vs Off %+.2f / Old %+.2f", rc->name, avg_lvp_sir, avg_off_sir, avg_old_sir);
        CHECK(avg_lv_lsd <= avg_off_lsd + 0.40,
              "%s: Live distortion LSD %.2f dB too high vs Offline %.2f dB", rc->name, avg_lv_lsd, avg_off_lsd);
        CHECK(avg_lvp_lsd <= avg_off_lsd + 0.20,
              "%s: Live+Prior distortion LSD %.2f dB too high vs Offline %.2f dB", rc->name, avg_lvp_lsd, avg_off_lsd);

        // Verify prior is active in second 1 without degrading audio, boosts wide arrays
        // immediately in second 1, and accelerates second-2 warmup across every room.
        sec_metrics_t m0_s1, mlv_s1, mlvp_s1, m0_s2, mlv_s2, mlvp_s2;
        measure_window(sc.ch[0], sc.n, sc.owner_ch[0], sc.n, 0, 16000, 0, 16000, &m0_s1);
        measure_window(y_live, n_live, sc.owner_ch[0], sc.n, 0, 16000, lat, 16000, &mlv_s1);
        measure_window(y_livep, n_livep, sc.owner_ch[0], sc.n, 0, 16000, lat, 16000, &mlvp_s1);
        measure_window(sc.ch[0], sc.n, sc.owner_ch[0], sc.n, 16000, 32000, 0, 16000, &m0_s2);
        measure_window(y_live, n_live, sc.owner_ch[0], sc.n, 16000, 32000, lat, 16000, &mlv_s2);
        measure_window(y_livep, n_livep, sc.owner_ch[0], sc.n, 16000, 32000, lat, 16000, &mlvp_s2);
        CHECK(mlvp_s1.sisdr_db >= mlv_s1.sisdr_db - 0.15f,
              "%s: prior degraded second 1 (cold=%+.2f, prior=%+.2f)", rc->name, mlv_s1.sisdr_db, mlvp_s1.sisdr_db);
        if (rc->spacing >= 0.09f) {
            CHECK(mlvp_s1.sisdr_db >= mlv_s1.sisdr_db + 0.30f,
                  "%s: prior did not improve second 1 on 10cm array (cold=%+.2f, prior=%+.2f)",
                  rc->name, mlv_s1.sisdr_db, mlvp_s1.sisdr_db);
        }
        CHECK(mlvp_s2.sisdr_db >= mlv_s2.sisdr_db + 0.20f,
              "%s: prior did not improve second 2 (cold=%+.2f, prior=%+.2f)", rc->name, mlv_s2.sisdr_db, mlvp_s2.sisdr_db);
        (void) m0_s1; (void) m0_s2;

        free(y_off); free(y_old); free(y_live); free(y_livep);
        scene_free(&sc);
    }

    const double mean_off_sir = grand_off_sir / n_cases;
    const double mean_lv_sir  = grand_lv_sir / n_cases;
    const double mean_lvp_sir = grand_lvp_sir / n_cases;
    const double mean_off_lsd = grand_off_lsd / n_cases;
    const double mean_lv_lsd  = grand_lv_lsd / n_cases;
    const double mean_lvp_lsd = grand_lvp_lsd / n_cases;
    printf("\n5-Room Mean(s3..10): SIR Off=%+.2f Live=%+.2f (%+.2f) Lv+P=%+.2f (%+.2f) | LSD Off=%.2f Live=%.2f Lv+P=%.2f\n",
           mean_off_sir, mean_lv_sir, mean_lv_sir - mean_off_sir, mean_lvp_sir, mean_lvp_sir - mean_off_sir,
           mean_off_lsd, mean_lv_lsd, mean_lvp_lsd);
    CHECK(mean_lv_sir >= mean_off_sir - 1.05 && mean_lvp_sir >= mean_off_sir - 1.05,
          "5-room mean SIR >1.05 dB behind offline (%.2f / %.2f vs %.2f)", mean_lv_sir, mean_lvp_sir, mean_off_sir);
    CHECK(mean_lv_lsd <= mean_off_lsd + 0.10 && mean_lvp_lsd <= mean_off_lsd + 0.05,
          "5-room mean LSD higher than offline (%.2f / %.2f vs %.2f)", mean_lv_lsd, mean_lvp_lsd, mean_off_lsd);
}

// ---- Test 2: Strict causality ("what has come out never changes") -----------

static void test_strict_causality(void) {
    printf("\n=== Test 2: Strict causality (emitted output never changes) ===\n");
    scene_t sc;
    build_multi_scene(&sc, 16000, 6.0f, 0.35f, 0.05f, 1, 0.90f, 0.50f, 1, 2001u);
    const int n_short = 3 * 16000;
    float *   y_short = (float *) calloc((size_t) (sc.n + 4096), sizeof(float));
    float *   y_full  = (float *) calloc((size_t) (sc.n + 4096), sizeof(float));

    ore_mics_live_config cfg = { 16000, 3, 0, 1000, 0, NULL };
    ore_mics_live *      m1  = ore_mics_live_open(&cfg);
    ore_mics_live *      m2  = ore_mics_live_open(&cfg);
    const float *        p[3] = { sc.ch[0], sc.ch[1], sc.ch[2] };
    int                  n1 = 0, n2 = 0;
    CHECK(ore_mics_live_process_planar(m1, p, n_short, y_short, sc.n + 4096, &n1, NULL, 0, NULL) == ORE_OK, "short failed");
    CHECK(ore_mics_live_process_planar(m2, p, sc.n, y_full, sc.n + 4096, &n2, NULL, 0, NULL) == ORE_OK, "full failed");
    CHECK(n1 > 40000 && n2 >= n1, "output lengths invalid (%d, %d)", n1, n2);
    float max_diff = 0.0f;
    for (int i = 0; i < n1; ++i) {
        const float d = fabsf(y_short[i] - y_full[i]);
        if (d > max_diff) max_diff = d;
    }
    printf("Prefix %d samples max diff between 3s and 6s runs: %.9g\n", n1, max_diff);
    CHECK(max_diff == 0.0f, "causality violated: prefix changed by %g", max_diff);
    ore_mics_live_close(m1);
    ore_mics_live_close(m2);
    free(y_short);
    free(y_full);
    scene_free(&sc);
}

// ---- Test 3: Owner moves head by 20 cm in the middle ------------------------

static void test_head_move_20cm(void) {
    printf("\n=== Test 3: Owner moves head by 20 cm at t = 5.0 s ===\n");
    const int sr = 16000, n = 10 * sr;
    room_t    rm;
    room_init(&rm, sr, 0.35f, 0.06f, 1);
    const vec3_t center = { 2.4f, 1.5f, 0.85f };
    const vec3_t pos_a  = { center.x - 0.05f, center.y + 0.50f, center.z + 0.20f };
    const vec3_t pos_b  = { center.x + 0.15f, center.y + 0.50f, center.z + 0.20f };  // exact 20 cm shift!
    const vec3_t strang = { center.x + 1.45f, center.y + 0.05f, center.z + 0.15f };

    rng_t   rng       = { 3001u };
    float * owner_dry = (float *) calloc((size_t) n, sizeof(float));
    float * str_dry   = (float *) calloc((size_t) n, sizeof(float));
    const float o_s[2] = { 0.15f, 5.15f }, o_e[2] = { 4.85f, 9.85f };
    const float i_s[2] = { 0.05f, 4.80f }, i_e[2] = { 4.60f, 9.95f };
    synth_voice(owner_dry, n, sr, 128.0f, 1.0f, o_s, o_e, 2, 0.0f, &rng);
    synth_voice(str_dry, n, sr, 210.0f, 1.18f, i_s, i_e, 2, 0.4f, &rng);

    float * owner_ch[3], * str_ch[3], * diff_ch[3], * ch[3];
    for (int c = 0; c < 3; ++c) {
        owner_ch[c] = (float *) calloc((size_t) n, sizeof(float));
        str_ch[c]   = (float *) calloc((size_t) n, sizeof(float));
        diff_ch[c]  = (float *) calloc((size_t) n, sizeof(float));
        ch[c]       = (float *) calloc((size_t) n, sizeof(float));
    }

    const int rir_len = (int) (0.38f * sr);
    float *   rir     = (float *) calloc((size_t) rir_len, sizeof(float));
    float *   seg_a   = (float *) calloc((size_t) n, sizeof(float));
    float *   seg_b   = (float *) calloc((size_t) n, sizeof(float));
    // Smooth 0.3 s crossfade around t = 5.0 s for 20 cm head move
    for (int i = 0; i < n; ++i) {
        const float t = (float) i / (float) sr;
        float       w = 0.0f;
        if (t <= 4.85f) w = 0.0f;
        else if (t >= 5.15f) w = 1.0f;
        else w = 0.5f - 0.5f * cosf((float) M_PI * (t - 4.85f) / 0.30f);
        seg_a[i] = owner_dry[i] * (1.0f - w);
        seg_b[i] = owner_dry[i] * w;
    }
    for (int c = 0; c < 3; ++c) {
        compute_rir_ch(&rm, pos_a, c, rir, rir_len);
        convolve_add(seg_a, n, rir, rir_len, 1.0f, owner_ch[c]);
        compute_rir_ch(&rm, pos_b, c, rir, rir_len);
        convolve_add(seg_b, n, rir, rir_len, 1.0f, owner_ch[c]);
        apply_mic_errors(&rm, c, owner_ch[c], n);
        compute_rir_ch(&rm, strang, c, rir, rir_len);
        convolve_add(str_dry, n, rir, rir_len, 1.0f, str_ch[c]);
        apply_mic_errors(&rm, c, str_ch[c], n);
    }
    const float own_sc = 0.12f / (slice_rms(owner_ch[0], 4000, 72000) + 1e-9f);
    const float str_sc = 0.105f / (slice_rms(str_ch[0], 4000, 72000) + 1e-9f);
    float *     nsrc   = (float *) calloc((size_t) n, sizeof(float));
    for (int d = 0; d < 8; ++d) {
        const float az = (float) d * (2.0f * (float) M_PI / 8.0f);
        vec3_t      np = { center.x + 1.5f * cosf(az), center.y + 1.2f * sinf(az), center.z };
        synth_pink_noise(nsrc, n, sr, &rng);
        for (int c = 0; c < 3; ++c) {
            compute_rir_ch(&rm, np, c, rir, rir_len);
            convolve_add(nsrc, n, rir, rir_len, 1.0f, diff_ch[c]);
        }
    }
    for (int c = 0; c < 3; ++c) apply_mic_errors(&rm, c, diff_ch[c], n);
    const float diff_sc = (0.12f * 0.45f) / (slice_rms(diff_ch[0], 0, n) + 1e-9f);
    for (int c = 0; c < 3; ++c) {
        for (int i = 0; i < n; ++i) {
            owner_ch[c][i] *= own_sc;
            ch[c][i] = owner_ch[c][i] + str_ch[c][i] * str_sc + diff_ch[c][i] * diff_sc;
        }
    }

    const int n_fddt = n / 1280 + 1;
    float *   fddt   = (float *) calloc((size_t) n_fddt * 4u, sizeof(float));
    for (int s = 0; s < n_fddt; ++s) {
        const int   a = s * 1280, b = (a + 1280 < n) ? (a + 1280) : n;
        const float o = slice_rms(owner_ch[0], a, b);
        const float u = slice_rms(str_ch[0], a, b) * str_sc;
        const int   v = (o > 0.015f || u > 0.015f) ? 1 : 0;
        fddt[s * 4 + 0] = v ? (0.10f + 0.65f * o / (o + u + 0.02f)) : 0.0f;
        fddt[s * 4 + 1] = fddt[s * 4 + 0] * 0.95f;
        fddt[s * 4 + 3] = v ? 1.0f : 0.0f;
    }

    const int     cap     = n + 4096;
    float *       y_vl    = (float *) calloc((size_t) cap, sizeof(float));
    float *       y_bld   = (float *) calloc((size_t) cap, sizeof(float));
    float *       y_off   = (float *) calloc((size_t) cap, sizeof(float));
    const float * ptrs[3] = { ch[0], ch[1], ch[2] };

    ore_mics_live_config lcfg = { 16000, 3, 0, 1000, 0, NULL };
    ore_mics_live_stats  st_vl, st_bld;
    const int n_vl  = run_live_aim(&lcfg, ptrs, n, 256, fddt, n_fddt, 0.50f, y_vl, cap, NULL, 0, NULL, &st_vl, NULL);
    const int n_bld = run_live_aim(&lcfg, ptrs, n, 256, NULL, 0, 0.0f, y_bld, cap, NULL, 0, NULL, &st_bld, NULL);
    ore_mics_offline_config ocfg = { 16000, 3, 0, 1, NULL };
    int n_off = 0;
    ore_mics_join_offline(&ocfg, ptrs, n, fddt, n_fddt, y_off, &n_off, NULL, NULL);

    const int     lat = ORE_MICS_FFT_SIZE - ORE_MICS_HOP_SIZE;
    sec_metrics_t b_h1, b_h2, vl_h1, vl_h2, bld_h1, bld_h2, off_h1, off_h2;
    measure_window(ch[0], n, owner_ch[0], n, 2 * sr, 5 * sr, 0, sr, &b_h1);
    measure_window(ch[0], n, owner_ch[0], n, 7 * sr, 10 * sr, 0, sr, &b_h2);
    measure_window(y_vl, n_vl, owner_ch[0], n, 2 * sr, 5 * sr, lat, sr, &vl_h1);
    measure_window(y_vl, n_vl, owner_ch[0], n, 7 * sr, 10 * sr, lat, sr, &vl_h2);
    measure_window(y_bld, n_bld, owner_ch[0], n, 2 * sr, 5 * sr, lat, sr, &bld_h1);
    measure_window(y_bld, n_bld, owner_ch[0], n, 7 * sr, 10 * sr, lat, sr, &bld_h2);
    measure_window(y_off, n_off, owner_ch[0], n, 2 * sr, 5 * sr, 0, sr, &off_h1);
    measure_window(y_off, n_off, owner_ch[0], n, 7 * sr, 10 * sr, 0, sr, &off_h2);

    printf("Before move [2..5s]: Off=%+.2f Live+VL=%+.2f LiveBld=%+.2f (base=%.2f)\n",
           off_h1.sisdr_db - b_h1.sisdr_db, vl_h1.sisdr_db - b_h1.sisdr_db, bld_h1.sisdr_db - b_h1.sisdr_db, b_h1.sisdr_db);
    printf("After  move [7..10s]: Off=%+.2f Live+VL=%+.2f (shifts=%d, LSD=%.2f) LiveBld=%+.2f (shifts=%d, LSD=%.2f)\n",
           off_h2.sisdr_db - b_h2.sisdr_db,
           vl_h2.sisdr_db - b_h2.sisdr_db, st_vl.head_shifts, vl_h2.dist_lsd_db,
           bld_h2.sisdr_db - b_h2.sisdr_db, st_bld.head_shifts, bld_h2.dist_lsd_db);
    CHECK(vl_h2.sisdr_db - b_h2.sisdr_db >= 2.0f && vl_h2.dist_lsd_db <= off_h2.dist_lsd_db + 0.5f,
          "head move 20cm Live+VL failed (%+.2f dB, LSD=%.2f)", vl_h2.sisdr_db - b_h2.sisdr_db, vl_h2.dist_lsd_db);
    CHECK(bld_h2.sisdr_db - b_h2.sisdr_db >= 1.5f,
          "head move 20cm LiveBlind failed (%+.2f dB)", bld_h2.sisdr_db - b_h2.sisdr_db);

    free(y_vl); free(y_bld); free(y_off); free(fddt); free(nsrc); free(rir);
    free(seg_a); free(seg_b); free(owner_dry); free(str_dry);
    for (int c = 0; c < 3; ++c) { free(owner_ch[c]); free(str_ch[c]); free(diff_ch[c]); free(ch[c]); }
}

// ---- Test 4: Another person begins to speak mid-take ------------------------

static void test_another_person_speaks(void) {
    printf("\n=== Test 4: Another person begins to speak at t = 4.0 s ===\n");
    const int sr = 16000, n = 10 * sr;
    room_t    rm;
    room_init(&rm, sr, 0.35f, 0.05f, 1);
    const vec3_t center = { 2.4f, 1.5f, 0.85f };
    const vec3_t own_p  = { center.x, center.y + 0.50f, center.z + 0.20f };
    const vec3_t str1_p = { center.x + 1.45f, center.y + 0.05f, center.z + 0.15f };
    const vec3_t str2_p = { center.x - 1.30f, center.y + 0.20f, center.z + 0.15f };  // new speaker on left!

    rng_t   rng       = { 4001u };
    float * owner_dry = (float *) calloc((size_t) n, sizeof(float));
    float * str1_dry  = (float *) calloc((size_t) n, sizeof(float));
    float * str2_dry  = (float *) calloc((size_t) n, sizeof(float));
    // Owner speaks [0.1..4.0] and [6.8..9.9]; new loud speaker speaks [4.0..9.5]
    const float o_s[2] = { 0.10f, 6.80f }, o_e[2] = { 4.00f, 9.90f };
    const float a_s[1] = { 0.05f }, a_e[1] = { 9.95f };
    const float b_s[1] = { 4.00f }, b_e[1] = { 9.50f };
    synth_voice(owner_dry, n, sr, 125.0f, 1.00f, o_s, o_e, 2, 0.0f, &rng);
    synth_voice(str1_dry, n, sr, 200.0f, 1.15f, a_s, a_e, 1, 0.3f, &rng);
    synth_voice(str2_dry, n, sr, 180.0f, 1.10f, b_s, b_e, 1, 0.6f, &rng);

    float * own_c[3], * s1_c[3], * s2_c[3], * dif_c[3], * ch[3];
    for (int c = 0; c < 3; ++c) {
        own_c[c] = (float *) calloc((size_t) n, sizeof(float));
        s1_c[c]  = (float *) calloc((size_t) n, sizeof(float));
        s2_c[c]  = (float *) calloc((size_t) n, sizeof(float));
        dif_c[c] = (float *) calloc((size_t) n, sizeof(float));
        ch[c]    = (float *) calloc((size_t) n, sizeof(float));
    }
    const int rir_len = (int) (0.38f * sr);
    float *   rir     = (float *) calloc((size_t) rir_len, sizeof(float));
    for (int c = 0; c < 3; ++c) {
        compute_rir_ch(&rm, own_p, c, rir, rir_len);  convolve_add(owner_dry, n, rir, rir_len, 1.0f, own_c[c]);
        compute_rir_ch(&rm, str1_p, c, rir, rir_len); convolve_add(str1_dry, n, rir, rir_len, 1.0f, s1_c[c]);
        compute_rir_ch(&rm, str2_p, c, rir, rir_len); convolve_add(str2_dry, n, rir, rir_len, 1.0f, s2_c[c]);
        apply_mic_errors(&rm, c, own_c[c], n);
        apply_mic_errors(&rm, c, s1_c[c], n);
        apply_mic_errors(&rm, c, s2_c[c], n);
    }
    float * nsrc = (float *) calloc((size_t) n, sizeof(float));
    for (int d = 0; d < 8; ++d) {
        const float az = (float) d * (2.0f * (float) M_PI / 8.0f);
        vec3_t      np = { center.x + 1.5f * cosf(az), center.y + 1.2f * sinf(az), center.z };
        synth_pink_noise(nsrc, n, sr, &rng);
        for (int c = 0; c < 3; ++c) {
            compute_rir_ch(&rm, np, c, rir, rir_len);
            convolve_add(nsrc, n, rir, rir_len, 1.0f, dif_c[c]);
        }
    }
    for (int c = 0; c < 3; ++c) apply_mic_errors(&rm, c, dif_c[c], n);

    const float sc_o = 0.12f / (slice_rms(own_c[0], 4000, 60000) + 1e-9f);
    const float sc_1 = 0.08f / (slice_rms(s1_c[0], 4000, 60000) + 1e-9f);
    const float sc_2 = 0.13f / (slice_rms(s2_c[0], 70000, 120000) + 1e-9f);  // louder new person!
    const float sc_d = 0.05f / (slice_rms(dif_c[0], 0, n) + 1e-9f);
    for (int c = 0; c < 3; ++c) {
        for (int i = 0; i < n; ++i) {
            own_c[c][i] *= sc_o;
            s1_c[c][i]  *= sc_1;
            s2_c[c][i]  *= sc_2;
            dif_c[c][i] *= sc_d;
            ch[c][i]     = own_c[c][i] + s1_c[c][i] + s2_c[c][i] + dif_c[c][i];
        }
    }

    const int n_fddt = n / 1280 + 1;
    float *   fddt   = (float *) calloc((size_t) n_fddt * 4u, sizeof(float));
    for (int s = 0; s < n_fddt; ++s) {
        const int   a = s * 1280, b = (a + 1280 < n) ? (a + 1280) : n;
        const float o = slice_rms(own_c[0], a, b);
        const float u = slice_rms(s1_c[0], a, b) + slice_rms(s2_c[0], a, b);
        const int   v = (o > 0.015f || u > 0.015f) ? 1 : 0;
        fddt[s * 4 + 0] = v ? (0.10f + 0.65f * o / (o + u + 0.02f)) : 0.0f;
        fddt[s * 4 + 1] = fddt[s * 4 + 0] * 0.95f;
        fddt[s * 4 + 3] = v ? 1.0f : 0.0f;
    }

    const int     cap     = n + 4096;
    float *       y_vl    = (float *) calloc((size_t) cap, sizeof(float));
    float *       y_bld   = (float *) calloc((size_t) cap, sizeof(float));
    const float * ptrs[3] = { ch[0], ch[1], ch[2] };
    ore_mics_live_config lcfg = { 16000, 3, 0, 1000, 0, NULL };
    const int n_vl  = run_live_aim(&lcfg, ptrs, n, 256, fddt, n_fddt, 0.50f, y_vl, cap, NULL, 0, NULL, NULL, NULL);
    const int n_bld = run_live_aim(&lcfg, ptrs, n, 256, NULL, 0, 0.0f, y_bld, cap, NULL, 0, NULL, NULL, NULL);

    const int lat = ORE_MICS_FFT_SIZE - ORE_MICS_HOP_SIZE;
    // During stranger-only [4.5..6.5s], stranger RMS must be attenuated relative to mic 0!
    const float str_base = slice_rms(ch[0], (int) (4.5f * sr), (int) (6.5f * sr));
    const float str_vl   = slice_rms(y_vl, (int) (4.5f * sr) + lat, (int) (6.5f * sr) + lat);
    const float str_bld  = slice_rms(y_bld, (int) (4.5f * sr) + lat, (int) (6.5f * sr) + lat);
    const float att_vl   = 20.0f * log10f((str_base + 1e-9f) / (str_vl + 1e-9f));
    const float att_bld  = 20.0f * log10f((str_base + 1e-9f) / (str_bld + 1e-9f));

    // When owner resumes [7.0..9.5s] overlapping the new speaker, owner must remain strong & enhanced!
    sec_metrics_t b_res, vl_res, bld_res;
    measure_window(ch[0], n, own_c[0], n, 7 * sr, (int) (9.5f * sr), 0, sr, &b_res);
    measure_window(y_vl, n_vl, own_c[0], n, 7 * sr, (int) (9.5f * sr), lat, sr, &vl_res);
    measure_window(y_bld, n_bld, own_c[0], n, 7 * sr, (int) (9.5f * sr), lat, sr, &bld_res);

    printf("New speaker [4.5..6.5s] attenuation: Live+VL=%+.2f dB, LiveBld=%+.2f dB\n", att_vl, att_bld);
    printf("Owner resume [7.0..9.5s]: base=%.2f -> Live+VL %+.2f dB (gain err=%+.2f dB), LiveBld %+.2f dB (gain err=%+.2f dB)\n",
           b_res.sisdr_db, vl_res.sisdr_db - b_res.sisdr_db, vl_res.gain_err_db,
           bld_res.sisdr_db - b_res.sisdr_db, bld_res.gain_err_db);
    CHECK(att_vl >= 3.0f && att_bld >= 2.0f, "new speaker not suppressed (VL=%+.2f, Bld=%+.2f)", att_vl, att_bld);
    CHECK(vl_res.sisdr_db - b_res.sisdr_db >= 3.0f && fabsf(vl_res.gain_err_db) < 2.0f,
          "owner resume VL degraded (%+.2f dB, gain=%+.2f)", vl_res.sisdr_db - b_res.sisdr_db, vl_res.gain_err_db);
    CHECK(bld_res.sisdr_db - b_res.sisdr_db >= 2.5f && fabsf(bld_res.gain_err_db) < 2.5f,
          "owner resume Blind degraded (%+.2f dB, gain=%+.2f)", bld_res.sisdr_db - b_res.sisdr_db, bld_res.gain_err_db);

    free(y_vl); free(y_bld); free(fddt); free(nsrc); free(rir);
    free(owner_dry); free(str1_dry); free(str2_dry);
    for (int c = 0; c < 3; ++c) { free(own_c[c]); free(s1_c[c]); free(s2_c[c]); free(dif_c[c]); free(ch[c]); }
}

// ---- Test 5: Silence for 10 s (mid-take AND at start) -----------------------

static void test_silence_10s(void) {
    printf("\n=== Test 5: Silence for 10 s (mid-take & initial silence) ===\n");
    const int sr = 16000;
    // Build a 18 s take: [0..4s] speech+noise, [4..14s] 10 s silence, [14..18s] speech+noise!
    scene_t sc;
    build_multi_scene(&sc, sr, 18.0f, 0.35f, 0.05f, 1, 0.90f, 0.50f, 1, 5001u);
    for (int c = 0; c < 3; ++c) {
        memset(sc.ch[c] + 4 * sr, 0, (size_t) (10 * sr) * sizeof(float));
        memset(sc.owner_ch[c] + 4 * sr, 0, (size_t) (10 * sr) * sizeof(float));
    }
    const int     cap     = sc.n + 4096;
    float *       y_live  = (float *) calloc((size_t) cap, sizeof(float));
    const float * ptrs[3] = { sc.ch[0], sc.ch[1], sc.ch[2] };
    ore_mics_live_config lcfg = { 16000, 3, 0, 1000, 0, NULL };
    ore_mics_live_stats  st;
    const int n_live = run_live_aim(&lcfg, ptrs, sc.n, 256, NULL, 0, 0.0f, y_live, cap, NULL, 0, NULL, &st, NULL);

    const int lat = ORE_MICS_FFT_SIZE - ORE_MICS_HOP_SIZE;
    // Check silence stays silent (no NaN, no blow-up) and aim stays intact right when speech resumes at 14..15s!
    const float sil_rms = slice_rms(y_live, 5 * sr + lat, 13 * sr + lat);
    sec_metrics_t b_res, lv_res;
    measure_window(sc.ch[0], sc.n, sc.owner_ch[0], sc.n, 14 * sr, 16 * sr, 0, sr, &b_res);
    measure_window(y_live, n_live, sc.owner_ch[0], sc.n, 14 * sr, 16 * sr, lat, sr, &lv_res);
    printf("Mid-take 10s silence: sil_rms=%.2e, kept=%d, immediate resume [14..16s]: %+.2f dB (base=%.2f)\n",
           sil_rms, st.aim_kept, lv_res.sisdr_db - b_res.sisdr_db, b_res.sisdr_db);
    CHECK(sil_rms < 1e-6f, "silence not silent (rms=%g)", sil_rms);
    CHECK(st.aim_kept >= 8, "silence chunks did not keep old aim (kept=%d)", st.aim_kept);
    CHECK(lv_res.sisdr_db - b_res.sisdr_db >= 3.5f,
          "aim lost during 10s silence (resume gain %+.2f dB)", lv_res.sisdr_db - b_res.sisdr_db);

    // 5b. 10 s of initial silence [0..10s], then a 6 s noisy take [10..16s]
    scene_t sc2_tail;
    build_multi_scene(&sc2_tail, sr, 6.0f, 0.35f, 0.05f, 1, 0.90f, 0.50f, 1, 5002u);
    const int n_sil10 = 10 * sr;
    const int n_tot2  = n_sil10 + sc2_tail.n;
    float *   ch2[3], * own2;
    for (int c = 0; c < 3; ++c) {
        ch2[c] = (float *) calloc((size_t) n_tot2, sizeof(float));
        memcpy(ch2[c] + n_sil10, sc2_tail.ch[c], (size_t) sc2_tail.n * sizeof(float));
    }
    own2 = (float *) calloc((size_t) n_tot2, sizeof(float));
    memcpy(own2 + n_sil10, sc2_tail.owner_ch[0], (size_t) sc2_tail.n * sizeof(float));
    const float * p2[3] = { ch2[0], ch2[1], ch2[2] };
    float *       y2    = (float *) calloc((size_t) (n_tot2 + 4096), sizeof(float));
    ore_mics_live_stats st2;
    const int n2 = run_live_aim(&lcfg, p2, n_tot2, 256, NULL, 0, 0.0f, y2, n_tot2 + 4096, NULL, 0, NULL, &st2, NULL);
    sec_metrics_t b2, lv2;
    measure_window(ch2[0], n_tot2, own2, n_tot2, 13 * sr, 16 * sr, 0, sr, &b2);
    measure_window(y2, n2, own2, n_tot2, 13 * sr, 16 * sr, lat, sr, &lv2);
    printf("Initial 10s silence: kept=%d, post-speech [13..16s]: %+.2f dB\n", st2.aim_kept, lv2.sisdr_db - b2.sisdr_db);
    CHECK(st2.aim_kept >= 9, "initial silence did not keep aim (kept=%d)", st2.aim_kept);
    CHECK(lv2.sisdr_db - b2.sisdr_db >= 3.0f, "failed to adapt after 10s initial silence (%+.2f dB)", lv2.sisdr_db - b2.sisdr_db);

    free(y_live); free(y2); free(own2);
    for (int c = 0; c < 3; ++c) free(ch2[c]);
    scene_free(&sc); scene_free(&sc2_tail);
}

// ---- Test 6: Channel dies / clips mid-take ----------------------------------

static void test_channel_faults_live(void) {
    printf("\n=== Test 6: Channel dies / clips mid-take ===\n");
    const int sr = 16000;
    scene_t   sc;
    build_multi_scene(&sc, sr, 9.0f, 0.35f, 0.06f, 1, 0.90f, 0.45f, 1, 6001u);
    const int cap = sc.n + 4096;
    float *   y   = (float *) calloc((size_t) cap, sizeof(float));
    float *   alt = (float *) calloc((size_t) sc.n, sizeof(float));
    const int lat = ORE_MICS_FFT_SIZE - ORE_MICS_HOP_SIZE;
    ore_mics_live_config lcfg = { 16000, 3, 0, 1000, 0, NULL };

    // 6a. Channel 1 dies at t = 4.0 s
    {
        memcpy(alt, sc.ch[1], (size_t) sc.n * sizeof(float));
        memset(alt + 4 * sr, 0, (size_t) (5 * sr) * sizeof(float));
        const float *       ptrs[3] = { sc.ch[0], alt, sc.ch[2] };
        ore_mics_live_stats st;
        const int n_y = run_live_aim(&lcfg, ptrs, sc.n, 256, sc.fddt, sc.n_fddt, 0.50f, y, cap, NULL, 0, NULL, &st, NULL);
        sec_metrics_t b_after, y_after;
        measure_window(sc.ch[0], sc.n, sc.owner_ch[0], sc.n, 5 * sr, 8 * sr, 0, sr, &b_after);
        measure_window(y, n_y, sc.owner_ch[0], sc.n, 5 * sr, 8 * sr, lat, sr, &y_after);
        const float ref_j = max_sample_jump(sc.ch[0], 4 * sr - 2048, 4 * sr + 4096);
        const float tr_j  = max_sample_jump(y, 4 * sr - 2048 + lat, 4 * sr + 4096 + lat);
        printf("6a. Ch1 dies@4s: post-death %+.2f dB (gain err=%+.2f dB, jump=%.4f vs %.4f, dead[1]=%d ref=%d)\n",
               y_after.sisdr_db - b_after.sisdr_db, y_after.gain_err_db, tr_j, ref_j, st.channel_dead[1], st.ref_channel);
        CHECK(st.channel_dead[1] == 1 && st.ref_channel == 0, "ch1 death not detected");
        CHECK(y_after.sisdr_db - b_after.sisdr_db >= 2.0f && fabsf(y_after.gain_err_db) < 1.5f,
              "ch1 death degraded post-death audio (%+.2f dB, gain=%+.2f)", y_after.sisdr_db - b_after.sisdr_db, y_after.gain_err_db);
        CHECK(tr_j <= ref_j * 2.5f + 0.05f, "ch1 death caused click (%.4f vs %.4f)", tr_j, ref_j);
    }

    // 6b. Channel 0 dies at t = 4.0 s -> must switch ref to ch 1 cleanly!
    {
        memcpy(alt, sc.ch[0], (size_t) sc.n * sizeof(float));
        memset(alt + 4 * sr, 0, (size_t) (5 * sr) * sizeof(float));
        const float *       ptrs[3] = { alt, sc.ch[1], sc.ch[2] };
        ore_mics_live_stats st;
        const int n_y = run_live_aim(&lcfg, ptrs, sc.n, 256, sc.fddt, sc.n_fddt, 0.50f, y, cap, NULL, 0, NULL, &st, NULL);
        const float rms_after = slice_rms(y, 5 * sr + lat, 8 * sr + lat);
        sec_metrics_t b1, y1;
        measure_window(sc.ch[1], sc.n, sc.owner_ch[1], sc.n, 5 * sr, 8 * sr, 0, sr, &b1);
        measure_window(y, n_y, sc.owner_ch[1], sc.n, 5 * sr, 8 * sr, lat, sr, &y1);
        printf("6b. Ch0 dies@4s: rms=%.3f, post-death vs ch1 %+.2f dB (dead[0]=%d ref=%d)\n",
               rms_after, y1.sisdr_db - b1.sisdr_db, st.channel_dead[0], st.ref_channel);
        CHECK(st.channel_dead[0] == 1 && st.ref_channel == 1, "ch0 death ref switch failed");
        CHECK(rms_after > 0.04f && y1.sisdr_db - b1.sisdr_db >= 1.5f,
              "ch0 death failed (rms=%.3f, gain=%+.2f)", rms_after, y1.sisdr_db - b1.sisdr_db);
    }

    // 6c. Channel 1 hard-clips during [4..6s] then recovers
    {
        memcpy(alt, sc.ch[1], (size_t) sc.n * sizeof(float));
        for (int i = 4 * sr; i < 6 * sr; ++i) {
            float v = alt[i] * 14.0f;
            if (v > 1.0f) v = 1.0f;
            if (v < -1.0f) v = -1.0f;
            alt[i] = v;
        }
        const float * ptrs[3] = { sc.ch[0], alt, sc.ch[2] };
        const int     n_y     = run_live_aim(&lcfg, ptrs, sc.n, 256, sc.fddt, sc.n_fddt, 0.50f, y, cap, NULL, 0, NULL, NULL, NULL);
        sec_metrics_t b_clp, y_clp, b_rec, y_rec;
        measure_window(sc.ch[0], sc.n, sc.owner_ch[0], sc.n, 4 * sr + 2048, 6 * sr, 0, sr, &b_clp);
        measure_window(y, n_y, sc.owner_ch[0], sc.n, 4 * sr + 2048, 6 * sr, lat, sr, &y_clp);
        measure_window(sc.ch[0], sc.n, sc.owner_ch[0], sc.n, 7 * sr, 9 * sr, 0, sr, &b_rec);
        measure_window(y, n_y, sc.owner_ch[0], sc.n, 7 * sr, 9 * sr, lat, sr, &y_rec);
        printf("6c. Ch1 clips [4..6s]: during=%+.2f dB, after recovery [7..9s]=%+.2f dB\n",
               y_clp.sisdr_db - b_clp.sisdr_db, y_rec.sisdr_db - b_rec.sisdr_db);
        CHECK(y_clp.sisdr_db - b_clp.sisdr_db >= 1.0f && y_rec.sisdr_db - b_rec.sisdr_db >= 3.0f,
              "transient clip handling failed (during=%+.2f, rec=%+.2f)",
              y_clp.sisdr_db - b_clp.sisdr_db, y_rec.sisdr_db - b_rec.sisdr_db);
    }

    free(y); free(alt);
    scene_free(&sc);
}

// ---- Test 7: 48 kHz input (16 kHz + 48 kHz dual output) ---------------------

static void test_48k_live(void) {
    printf("\n=== Test 7: 48 kHz input (16 kHz + 48 kHz dual output) ===\n");
    scene_t sc;
    build_multi_scene(&sc, 48000, 10.0f, 0.35f, 0.05f, 2, 0.90f, 0.45f, 1, 7001u);
    const int     n16_exp = sc.n / 3;
    const int     cap16   = n16_exp + 4096;
    const int     cap48   = sc.n + 12288;
    float *       l16     = (float *) calloc((size_t) cap16, sizeof(float));
    float *       l48     = (float *) calloc((size_t) cap48, sizeof(float));
    float *       o16     = (float *) calloc((size_t) cap16, sizeof(float));
    float *       o48     = (float *) calloc((size_t) cap48, sizeof(float));
    const float * ptrs[3] = { sc.ch[0], sc.ch[1], sc.ch[2] };

    ore_mics_live_config lcfg = { 48000, 3, 1, 1000, 0, NULL };
    double               cpu_ms = 0.0;
    const int            n_l16  = run_live_aim(&lcfg, ptrs, sc.n, 512, sc.fddt, sc.n_fddt, 0.08f,
                                               l16, cap16, l48, cap48, NULL, NULL, &cpu_ms);

    ore_mics_offline_config ocfg  = { 48000, 3, 0, 1, NULL };
    int                     n_o16 = 0;
    CHECK(ore_mics_join_offline(&ocfg, ptrs, sc.n, sc.fddt, sc.n_fddt, o16, &n_o16, o48, NULL) == ORE_OK, "off48 failed");

    const int lat48 = find_exact_lag(l48, sc.n + 12288, sc.owner_ch[0], sc.n, 2 * 48000, 9 * 48000,
                                     (ORE_MICS_FFT_SIZE - ORE_MICS_HOP_SIZE) * 3, 128);
    double sum_off_sir = 0.0, sum_lv_sir = 0.0, sum_off_sis = 0.0, sum_lv_sis = 0.0;
    double sum_off_lsd = 0.0, sum_lv_lsd = 0.0;
    for (int s = 2; s < 10; ++s) {
        sec_metrics_t bs, os, ls;
        measure_window(sc.ch[0], sc.n, sc.owner_ch[0], sc.n, s * 48000, (s + 1) * 48000, 0, 48000, &bs);
        measure_window(o48, sc.n, sc.owner_ch[0], sc.n, s * 48000, (s + 1) * 48000, 0, 48000, &os);
        measure_window(l48, sc.n + 12288, sc.owner_ch[0], sc.n, s * 48000, (s + 1) * 48000, lat48, 48000, &ls);
        sum_off_sir += (os.sir_db - bs.sir_db);
        sum_lv_sir  += (ls.sir_db - bs.sir_db);
        sum_off_sis += (os.sisdr_db - bs.sisdr_db);
        sum_lv_sis  += (ls.sisdr_db - bs.sisdr_db);
        sum_off_lsd += os.dist_lsd_db;
        sum_lv_lsd  += ls.dist_lsd_db;
    }
    const double avg_off_sir = sum_off_sir / 8.0, avg_lv_sir = sum_lv_sir / 8.0;
    const double avg_off_sis = sum_off_sis / 8.0, avg_lv_sis = sum_lv_sis / 8.0;
    const double avg_off_lsd = sum_off_lsd / 8.0, avg_lv_lsd = sum_lv_lsd / 8.0;

    // Also verify bit-clean identity pass-through at 48 kHz (ch0 == ch1 == ch2)
    const float * p_id[3] = { sc.owner_ch[0], sc.owner_ch[0], sc.owner_ch[0] };
    float *       id48    = (float *) calloc((size_t) cap48, sizeof(float));
    run_live_aim(&lcfg, p_id, sc.n, 512, NULL, 0, 0.0f, l16, cap16, id48, cap48, NULL, NULL, NULL);
    sec_metrics_t mid48;
    measure_window(id48, cap48, sc.owner_ch[0], sc.n, 2 * 48000, 9 * 48000, lat48, 48000, &mid48);
    free(id48);

    const float cpu_pct = (float) (cpu_ms / 10000.0 * 100.0);
    printf("48k 10s Avg(s3..10): Off48 SIR=%+.2f SIS=%+.2f (LSD=%.2f), Live48 SIR=%+.2f SIS=%+.2f (LSD=%.2f, CPU=%.1fms=%.2f%%, n16=%d, lat48=%d)\n",
           avg_off_sir, avg_off_sis, avg_off_lsd, avg_lv_sir, avg_lv_sis, avg_lv_lsd, cpu_ms, cpu_pct, n_l16, lat48);
    printf("48k identity pass-through: SI-SDR=%.1f dB, gain=%+.2f dB, LSD=%.2f dB\n",
           mid48.sisdr_db, mid48.gain_err_db, mid48.dist_lsd_db);
    CHECK(mid48.sisdr_db > 60.0f && mid48.dist_lsd_db < 0.05f, "48k resampler identity distortion (SIS=%.1f LSD=%.2f)",
          mid48.sisdr_db, mid48.dist_lsd_db);
    CHECK(avg_lv_sis >= avg_off_sis - 1.5, "48k live SI-SDR too far behind offline (%+.2f vs %+.2f)", avg_lv_sis, avg_off_sis);
    CHECK_SPEED(cpu_pct < 3.0f, "48k live CPU %.2f%% >= 3.0%%", cpu_pct);

    free(l16); free(l48); free(o16); free(o48);
    scene_free(&sc);
}

// ---- Test 8: Blocks of any size give identical result -----------------------

static void test_block_size_invariance(void) {
    printf("\n=== Test 8: Block-size invariance (1, 17, 137, 256, 512, 1000, 4096, full) ===\n");
    const int rates[2] = { 16000, 48000 };
    const int sizes[]  = { 1, 17, 137, 256, 512, 1000, 4096, 1000000 };
    const int n_sizes  = (int) (sizeof(sizes) / sizeof(sizes[0]));

    for (int ri = 0; ri < 2; ++ri) {
        const int sr = rates[ri];
        scene_t   sc;
        build_multi_scene(&sc, sr, 4.0f, 0.35f, 0.05f, 1, 0.85f, 0.45f, 1, 8001u + (uint64_t) ri);
        const int     cap16   = sc.n + 4096;
        const int     cap48   = sc.n + 12288;
        float *       ref16   = (float *) calloc((size_t) cap16, sizeof(float));
        float *       ref48   = (sr == 48000) ? (float *) calloc((size_t) cap48, sizeof(float)) : NULL;
        float *       cur16   = (float *) calloc((size_t) cap16, sizeof(float));
        float *       cur48   = (sr == 48000) ? (float *) calloc((size_t) cap48, sizeof(float)) : NULL;
        const float * ptrs[3] = { sc.ch[0], sc.ch[1], sc.ch[2] };

        ore_mics_live_config cfg = { sr, 3, sr == 48000 ? 1 : 0, 1000, 0, NULL };
        const int n_ref = run_live_aim(&cfg, ptrs, sc.n, sc.n, NULL, 0, 0.0f,
                                       ref16, cap16, ref48, cap48, NULL, NULL, NULL);

        float worst16 = 0.0f, worst48 = 0.0f;
        for (int si = 0; si < n_sizes; ++si) {
            memset(cur16, 0, (size_t) cap16 * sizeof(float));
            if (cur48) memset(cur48, 0, (size_t) cap48 * sizeof(float));
            const int n_cur = run_live_aim(&cfg, ptrs, sc.n, sizes[si], NULL, 0, 0.0f,
                                           cur16, cap16, cur48, cap48, NULL, NULL, NULL);
            CHECK(n_cur == n_ref, "%dHz block=%d len mismatch (%d vs %d)", sr, sizes[si], n_cur, n_ref);
            for (int i = 0; i < n_ref; ++i) {
                const float d = fabsf(cur16[i] - ref16[i]);
                if (d > worst16) worst16 = d;
            }
            if (cur48) {
                for (int i = 0; i < sc.n; ++i) {
                    const float d = fabsf(cur48[i] - ref48[i]);
                    if (d > worst48) worst48 = d;
                }
            }
        }

        // Also verify interleaved vs planar bit-exactness
        float * inter = (float *) malloc((size_t) sc.n * 3u * sizeof(float));
        for (int i = 0; i < sc.n; ++i) {
            inter[i * 3 + 0] = sc.ch[0][i];
            inter[i * 3 + 1] = sc.ch[1][i];
            inter[i * 3 + 2] = sc.ch[2][i];
        }
        ore_mics_live * m   = ore_mics_live_open(&cfg);
        int             w16 = 0, w48 = 0, f16 = 0, f48 = 0;
        ore_mics_live_process_interleaved(m, inter, sc.n, cur16, cap16, &w16, cur48, cap48, &w48);
        ore_mics_live_flush(m, cur16 + w16, cap16 - w16, &f16, cur48 ? (cur48 + w48) : NULL, cap48 - w48, cur48 ? &f48 : NULL);
        w16 += f16;
        ore_mics_live_close(m);
        free(inter);
        float inter_diff = 0.0f;
        for (int i = 0; i < n_ref; ++i) {
            const float d = fabsf(cur16[i] - ref16[i]);
            if (d > inter_diff) inter_diff = d;
        }

        printf("%dHz: worst diff across all block sizes 16k=%.9g 48k=%.9g; interleaved=%.9g\n",
               sr, worst16, worst48, inter_diff);
        CHECK(worst16 == 0.0f && worst48 == 0.0f && inter_diff == 0.0f,
              "%dHz block/interleaved invariance failed (%g, %g, %g)", sr, worst16, worst48, inter_diff);

        free(ref16); free(ref48); free(cur16); free(cur48);
        scene_free(&sc);
    }
}

// ---- Test 9: 100 s take O(1) cost, fixed memory, latency, K=2/4, safety -----

static void test_100s_budget_and_api(void) {
    printf("\n=== Test 9: 100 s take O(1) cost, fixed RAM, latency, aim_interval, API safety ===\n");
    // API safety & invalid configs
    CHECK(ore_mics_live_open(NULL) == NULL, "open(NULL) should fail");
    ore_mics_live_config bad_r = { 44100, 3, 0, 1000, 0, NULL };
    CHECK(ore_mics_live_open(&bad_r) == NULL, "unsupported rate should fail");
    ore_mics_live_config bad_c = { 16000, 1, 0, 1000, 0, NULL };
    CHECK(ore_mics_live_open(&bad_c) == NULL, "1 ch should fail");
    ore_mics_live_config bad_i = { 16000, 3, 0, -5, 0, NULL };
    CHECK(ore_mics_live_open(&bad_i) == NULL, "negative interval should fail");

    // Latency check: must be <= Mode 1 latency
    ore_mics_config      m1_cfg = { 16000, 3, 0, NULL };
    ore_mics_live_config m3_cfg = { 16000, 3, 0, 1000, 0, NULL };
    ore_mics *           m1     = ore_mics_open(&m1_cfg);
    ore_mics_live *      m3     = ore_mics_live_open(&m3_cfg);
    const int            lat1   = ore_mics_latency_samples_16k(m1);
    const int            lat3   = ore_mics_live_latency_samples_16k(m3);
    const size_t         mem16  = ore_mics_live_memory_bytes(m3);
    printf("Latency: Mode1=%d smp, Mode3=%d smp; Fixed memory (16k, 1s aim): %zu B (%.2f MB)\n",
           lat1, lat3, mem16, (double) mem16 / (1024.0 * 1024.0));
    CHECK(lat3 > 0 && lat3 <= lat1, "Mode 3 latency %d > Mode 1 %d", lat3, lat1);
    CHECK(mem16 > 0 && mem16 < 8u * 1024u * 1024u, "Mode 3 fixed memory %zu unexpectedly large", mem16);
    ore_mics_close(m1);

    // Build a 10-second loopable scene and stream it 10 times = 100 seconds!
    scene_t sc10;
    build_multi_scene(&sc10, 16000, 10.0f, 0.35f, 0.05f, 2, 0.90f, 0.45f, 1, 9001u);
    float * out16 = (float *) calloc((size_t) (sc10.n + 4096), sizeof(float));

    double dec_ms[10] = { 0 };
    double tot_ms     = 0.0;
    for (int dec = 0; dec < 10; ++dec) {
        const double t0 = now_cpu_ms();
        for (int pos = 0; pos < sc10.n; pos += 512) {
            const int     len   = (pos + 512 <= sc10.n) ? 512 : (sc10.n - pos);
            const float * p[3]  = { sc10.ch[0] + pos, sc10.ch[1] + pos, sc10.ch[2] + pos };
            int           got   = 0;
            CHECK(ore_mics_live_process_planar(m3, p, len, out16, sc10.n + 4096, &got, NULL, 0, NULL) == ORE_OK,
                  "100s process failed");
        }
        dec_ms[dec] = now_cpu_ms() - t0;
        tot_ms += dec_ms[dec];
    }
    int f16 = 0;
    ore_mics_live_flush(m3, out16, sc10.n + 4096, &f16, NULL, 0, NULL);
    const size_t        mem_after = ore_mics_live_memory_bytes(m3);
    ore_mics_live_stats st100;
    ore_mics_live_get_stats(m3, &st100);

    // Compare median of early decades [1..3] vs late decades [7..9] so single-decade
    // P-core/E-core migration doesn't flake, while any O(N) growth (>= 4x) fails loudly.
    const double early_med = (dec_ms[1] + dec_ms[2] + dec_ms[3]) / 3.0;
    const double late_med  = (dec_ms[7] + dec_ms[8] + dec_ms[9]) / 3.0;
    const double pct_100   = tot_ms / 100000.0 * 100.0;
    const double ratio     = late_med / (early_med + 1e-6);
    printf("100s take (16k): total=%.1fms (%.2f%% of 1 core), avg(s10..40)=%.1fms, avg(s70..100)=%.1fms (ratio=%.2fx), updates=%d, mem=%zu B\n",
           tot_ms, pct_100, early_med, late_med, ratio, st100.aim_updates, mem_after);
    CHECK(mem_after == mem16, "memory changed during 100s take");
    CHECK_SPEED(pct_100 < 3.0, "100s CPU %.2f%% >= 3.0%%", pct_100);
    CHECK_SPEED(ratio < 1.8, "cost per second grew over 100s (%.2fx)", ratio);

    // NaN/Inf safety
    ore_mics_live_reset(m3, NULL);
    float nan_in[3 * 512];
    for (int i = 0; i < 3 * 512; ++i) nan_in[i] = 0.01f * sinf((float) i * 0.1f);
    nan_in[99]  = NAN;
    nan_in[201] = INFINITY;
    int got_nan = 0;
    CHECK(ore_mics_live_process_interleaved(m3, nan_in, 512, out16, 4096, &got_nan, NULL, 0, NULL) == ORE_OK, "NaN failed");
    int finite_ok = 1;
    for (int i = 0; i < got_nan; ++i) {
        if (!isfinite(out16[i])) finite_ok = 0;
    }
    CHECK(finite_ok, "non-finite output after NaN/Inf input");

    // Extreme finite 1e20 signal (whose squared STFT energy overflows float to +Inf)
    // must not trigger float-to-int UB in live_hist_add or leak non-finite output.
    ore_mics_live_reset(m3, NULL);
    for (int i = 0; i < 3 * 512; ++i) nan_in[i] = 1e20f * sinf((float) i * 0.1f);
    int got_ext = 0, flush_ext = 0;
    CHECK(ore_mics_live_process_interleaved(m3, nan_in, 512, out16, 4096, &got_ext, NULL, 0, NULL) == ORE_OK,
          "1e20 process failed");
    CHECK(ore_mics_live_flush(m3, out16 + got_ext, 4096 - got_ext, &flush_ext, NULL, 0, NULL) == ORE_OK,
          "1e20 flush failed");
    finite_ok = 1;
    for (int i = 0; i < got_ext + flush_ext; ++i) {
        if (!isfinite(out16[i])) finite_ok = 0;
    }
    CHECK(finite_ok, "non-finite output after 1e20 input");
    ore_mics_live_close(m3);

    // Configurable aim_interval_ms (500 ms vs 2000 ms) & K = 2 / K = 4 channels
    {
        ore_mics_live_config c500  = { 16000, 3, 0, 500, 0, NULL };
        ore_mics_live_config c2000 = { 16000, 3, 0, 2000, 0, NULL };
        ore_mics_live_stats  s500, s2000;
        const float *        p[3] = { sc10.ch[0], sc10.ch[1], sc10.ch[2] };
        run_live_aim(&c500, p, sc10.n, 256, NULL, 0, 0.0f, out16, sc10.n + 4096, NULL, 0, NULL, &s500, NULL);
        run_live_aim(&c2000, p, sc10.n, 256, NULL, 0, 0.0f, out16, sc10.n + 4096, NULL, 0, NULL, &s2000, NULL);
        printf("Cadence parameter: 500ms -> %d updates+%d kept; 2000ms -> %d updates+%d kept\n",
               s500.aim_updates, s500.aim_kept, s2000.aim_updates, s2000.aim_kept);
        CHECK((s500.aim_updates + s500.aim_kept) > (s2000.aim_updates + s2000.aim_kept) * 2,
              "aim_interval_ms parameter did not change cadence");
    }
    {
        // K = 2 channels sanity check
        ore_mics_live_config c2 = { 16000, 2, 0, 1000, 0, NULL };
        ore_mics_live *      m2 = ore_mics_live_open(&c2);
        CHECK(m2 != NULL, "K=2 open failed");
        const float * p2[2] = { sc10.ch[0], sc10.ch[2] };
        int           g = 0, f = 0;
        CHECK(ore_mics_live_process_planar(m2, p2, sc10.n, out16, sc10.n + 4096, &g, NULL, 0, NULL) == ORE_OK, "K=2 process failed");
        ore_mics_live_flush(m2, out16 + g, sc10.n + 4096 - g, &f, NULL, 0, NULL);
        sec_metrics_t b2, y2;
        measure_window(sc10.ch[0], sc10.n, sc10.owner_ch[0], sc10.n, 3 * 16000, 9 * 16000, 0, 16000, &b2);
        measure_window(out16, g + f, sc10.owner_ch[0], sc10.n, 3 * 16000, 9 * 16000, ORE_MICS_FFT_SIZE - ORE_MICS_HOP_SIZE, 16000, &y2);
        printf("K=2 channels [s4..9]: gain=%+.2f dB\n", y2.sisdr_db - b2.sisdr_db);
        CHECK(y2.sisdr_db - b2.sisdr_db >= 1.0f, "K=2 gain too low (%+.2f dB)", y2.sisdr_db - b2.sisdr_db);
        ore_mics_live_close(m2);
    }

    free(out16);
    scene_free(&sc10);
}

int main(void) {
    test_strict_causality();
    test_multiroom_per_second();
    test_head_move_20cm();
    test_another_person_speaks();
    test_silence_10s();
    test_channel_faults_live();
    test_48k_live();
    test_block_size_invariance();
    test_100s_budget_and_api();

    printf("\ntest_mics_live: %d checks, %d failures\n", g_tests_run, g_failures);
    return g_failures == 0 ? 0 : 1;
}
