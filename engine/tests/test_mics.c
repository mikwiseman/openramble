// test_mics.c - Made-up reverberant room simulator (Allen-Berkley image method)
// and verification suite for ore_mics.h/.c.
//
// Tests written BEFORE implementation:
//   1. Image-source room (RT60 = 0.3 s and 0.6 s, 3 mics 3..10 cm apart, owner
//      at 50 cm in front, stranger at 90 degrees, diffuse noise from everywhere):
//      gain in dB against stranger and diffuse noise (streaming + offline,
//      Voice Lock 0.5 s lagged marks + blind mode without voice sample).
//   2. Quiet room (echo 0.3..0.6 s): no harm, near-zero spectral distortion.
//   3. Moving head: owner azimuth sweeps smoothly while stranger & noise play.
//   4. Dead channel (channel 1 dead, channel 0 dead, channels 1+2 dead).
//   5. Clipped channel (channel 1 clipped, channel 0 clipped).
//   6. Channel that starts late (channel 2 silent for 1.5 s then turns on): no clicks.
//   7. 48 kHz dual output (16 kHz + 48 kHz): gain, quiet-room fidelity, no clicks.
//   8. Remembered owner direction prior between takes: faster warmup on take 2.
//   9. Voice Lock likeness test (80-bin log-mel cosine similarity + made-up
//      "today's channel" EQ coloration filter).
//  10. Resource & timing budgets: streaming RAM < 2 MB, streaming CPU < 1% of
//      one core, offline 10 s < 30 ms (both judged on Apple silicon only), zero-allocation streaming contract.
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

// The speed limits are the Mac app's, which joins microphones on Apple silicon only.
// On other processors, and on a shared cloud machine, the time is printed, not judged.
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

// ---- Deterministic PRNG (xoshiro256** / splitmix64) -------------------------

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
    float  c_sound;  // 343.0 m/s
    int    sr;
    int    n_mics;
    vec3_t mics[3];
} room_t;

static void room_init(room_t * rm, int sr, float rt60, float mic_spacing_m) {
    rm->lx      = 4.6f;
    rm->ly      = 3.8f;
    rm->lz      = 2.7f;
    rm->rt60    = rt60;
    rm->c_sound = 343.0f;
    rm->sr      = sr;
    rm->n_mics  = 3;
    // Center of MacBook array on a desk at (2.3, 1.5, 0.85)
    const float cx = 2.3f, cy = 1.5f, cz = 0.85f;
    // MacBook Pro 3-mic geometry: linear/slight-L along laptop edge, spacing 3..10 cm
    rm->mics[0] = (vec3_t){ cx - mic_spacing_m, cy, cz };
    rm->mics[1] = (vec3_t){ cx, cy + 0.25f * mic_spacing_m, cz };
    rm->mics[2] = (vec3_t){ cx + mic_spacing_m, cy, cz };
}

// Computes exact fractional-delay room impulse response from `src` to `mic`
// using the 3D image-source method with a 16-tap Hann-windowed sinc kernel.
static void compute_rir(const room_t * rm, vec3_t src, vec3_t mic, float * rir, int rir_len) {
    memset(rir, 0, (size_t) rir_len * sizeof(float));
    const float vol   = rm->lx * rm->ly * rm->lz;
    const float area  = 2.0f * (rm->lx * rm->ly + rm->ly * rm->lz + rm->lx * rm->lz);
    float       alpha = 0.161f * vol / (area * rm->rt60);
    if (alpha > 0.98f) alpha = 0.98f;
    if (alpha < 0.05f) alpha = 0.05f;
    const float beta = sqrtf(1.0f - alpha);

    // Maximum image order covering the RIR length
    const float max_dist = ((float) rir_len / (float) rm->sr) * rm->c_sound;
    int         mx       = (int) (max_dist / rm->lx) + 1;
    int         my       = (int) (max_dist / rm->ly) + 1;
    int         mz       = (int) (max_dist / rm->lz) + 1;
    if (mx > 7) mx = 7;
    if (my > 7) my = 7;
    if (mz > 7) mz = 7;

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
                const float delay_s = (dist / rm->c_sound) * (float) rm->sr;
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

// Fast radix-2 FFT for test convolution & mel analysis.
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
    free(ar);
    free(ai);
    free(br);
    free(bi);
}

// ---- Realistic speech-like formant source & pink diffuse noise --------------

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

// Synthesizes a realistic multi-formant speech-like waveform with active
// intervals `[seg_start[k], seg_end[k])` in seconds, time-varying pitch &
// vowel formants, and occasional fricative bursts.
static void synth_speech(
    float * out, int n, int sr, float base_f0, float formant_scale,
    const float * seg_start, const float * seg_end, int n_seg, rng_t * rng) {
    memset(out, 0, (size_t) n * sizeof(float));
    formant_t f1 = { 0 }, f2 = { 0 }, f3 = { 0 };
    float     phase  = 0.0f;
    float     prev_g = 0.0f;
    const float vowels[4][3] = {
        { 730.0f, 1090.0f, 2440.0f },  // /a/
        { 270.0f, 2290.0f, 3010.0f },  // /i/
        { 530.0f, 1840.0f, 2480.0f },  // /e/
        { 300.0f,  870.0f, 2240.0f },  // /u/
    };
    const int syl_len = (int) (0.18f * (float) sr);
    for (int i = 0; i < n; ++i) {
        const float t = (float) i / (float) sr;
        float       env = 0.0f;
        for (int s = 0; s < n_seg; ++s) {
            if (t >= seg_start[s] && t < seg_end[s]) {
                float e = 1.0f;
                if (t - seg_start[s] < 0.03f) e = (t - seg_start[s]) / 0.03f;
                if (seg_end[s] - t < 0.03f) {
                    float e2 = (seg_end[s] - t) / 0.03f;
                    if (e2 < e) e = e2;
                }
                // Syllable envelope (3.8 Hz modulation)
                const float syl = 0.35f + 0.65f * (0.5f - 0.5f * cosf(2.0f * (float) M_PI * 3.8f * (t - seg_start[s])));
                env = e * syl;
                break;
            }
        }
        if (i % syl_len == 0) {
            const int v = (i / syl_len + (int) (base_f0 * 0.1f)) & 3;
            formant_set(&f1, (float) sr, vowels[v][0] * formant_scale, 70.0f);
            formant_set(&f2, (float) sr, vowels[v][1] * formant_scale, 110.0f);
            formant_set(&f3, (float) sr, vowels[v][2] * formant_scale, 160.0f);
        }
        const float f0 = base_f0 * (1.0f + 0.12f * sinf(2.0f * (float) M_PI * 1.3f * t));
        phase += f0 / (float) sr;
        if (phase >= 1.0f) phase -= 1.0f;
        // Glottal pulse train (rich harmonics) + slight aspiration noise
        const float glot = (phase < 0.08f ? 1.0f : -0.087f) + 0.15f * rng_gauss(rng);
        // Pre-differentiate glottal pulse for realistic -6 dB/oct speech tilt
        const float exc = glot - 0.85f * prev_g;
        prev_g          = glot;
        const float v_out = 0.55f * formant_step(&f1, exc)
                          + 0.32f * formant_step(&f2, exc)
                          + 0.18f * formant_step(&f3, exc);
        out[i] = env * v_out;
    }
    // Normalize active RMS to 0.10
    double sq = 0.0;
    int    cnt = 0;
    for (int i = 0; i < n; ++i) {
        if (fabsf(out[i]) > 1e-5f) {
            sq += (double) out[i] * (double) out[i];
            ++cnt;
        }
    }
    if (cnt > 0) {
        const float scale = 0.10f / (sqrtf((float) (sq / (double) cnt)) + 1e-9f);
        for (int i = 0; i < n; ++i) out[i] *= scale;
    }
}

// Realistic room/cafe speech-band diffuse pink noise (high-passed above ~220 Hz
// to match real MacBook MEMS roll-off and speech/ASR band rather than 7 Hz rumble).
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

// ---- Metrics ----------------------------------------------------------------

static float slice_rms(const float * x, int a, int b) {
    if (b <= a) return 0.0f;
    double sq = 0.0;
    for (int i = a; i < b; ++i) sq += (double) x[i] * (double) x[i];
    return sqrtf((float) (sq / (double) (b - a)));
}

// Finds best small-lag alignment (within [-max_lag, max_lag]) of `est` to `ref`
// and computes Scale-Invariant SDR in dB over [a, b).
static float compute_sisdr_aligned(const float * est, const float * ref, int n, int a, int b, int max_lag, int * out_lag) {
    double best_corr = -1.0;
    int    best_lag  = 0;
    for (int lag = -max_lag; lag <= max_lag; ++lag) {
        double dot = 0.0, e1 = 0.0, e2 = 0.0;
        for (int i = a; i < b; ++i) {
            const int j = i + lag;
            if (j < 0 || j >= n) continue;
            dot += (double) est[j] * (double) ref[i];
            e1 += (double) est[j] * (double) est[j];
            e2 += (double) ref[i] * (double) ref[i];
        }
        const double c = dot / (sqrt(e1 * e2) + 1e-18);
        if (c > best_corr) {
            best_corr = c;
            best_lag  = lag;
        }
    }
    if (out_lag) *out_lag = best_lag;

    double dot = 0.0, ref_e = 0.0;
    for (int i = a; i < b; ++i) {
        const int j = i + best_lag;
        if (j < 0 || j >= n) continue;
        dot += (double) est[j] * (double) ref[i];
        ref_e += (double) ref[i] * (double) ref[i];
    }
    const double alpha = dot / (ref_e + 1e-18);
    double       sig_e = 0.0, err_e = 0.0;
    for (int i = a; i < b; ++i) {
        const int j = i + best_lag;
        if (j < 0 || j >= n) continue;
        const double s = alpha * (double) ref[i];
        const double e = (double) est[j] - s;
        sig_e += s * s;
        err_e += e * e;
    }
    return (float) (10.0 * log10((sig_e + 1e-18) / (err_e + 1e-18)));
}

// Computes exact active-owner vs interference-only SNR (dB) on a mixed signal.
// owner_on: [a0, b0), interf_only: [a1, b1).
static float compute_segment_snr_db(const float * x, int a0, int b0, int a1, int b1) {
    const float p_on  = slice_rms(x, a0, b0);
    const float p_off = slice_rms(x, a1, b1);
    return 20.0f * log10f((p_on + 1e-9f) / (p_off + 1e-9f));
}

// Maximum sample-to-sample jump in a signal (click detector).
static float max_sample_jump(const float * x, int a, int b) {
    float mx = 0.0f;
    for (int i = a + 1; i < b; ++i) {
        const float d = fabsf(x[i] - x[i - 1]);
        if (d > mx) mx = d;
    }
    return mx;
}

// Computes 80-bin log-mel mean vector (matching WeSpeaker frontend 20..7600 Hz)
// and returns cosine similarity and log-spectral distance (dB) between two clips.
static void compare_mel_likeness(const float * a, const float * b, int n, int lag, float * out_cos, float * out_lsd_db) {
    const int n_fft = 512, hop = 160, n_bins = 257, n_mels = 80;
    float     mel_a[80] = { 0 }, mel_b[80] = { 0 };
    int       n_frames = 0;

    float f_lo = 2595.0f * log10f(1.0f + 20.0f / 700.0f);
    float f_hi = 2595.0f * log10f(1.0f + 7600.0f / 700.0f);
    float hz[82];
    for (int m = 0; m < n_mels + 2; ++m) {
        const float mel = f_lo + (f_hi - f_lo) * (float) m / (float) (n_mels + 1);
        hz[m]           = 700.0f * (powf(10.0f, mel / 2595.0f) - 1.0f);
    }

    float re1[512], im1[512], re2[512], im2[512];
    for (int pos = 0; pos + n_fft <= n; pos += hop) {
        if (pos + lag < 0 || pos + lag + n_fft > n) continue;
        double e = 0.0;
        for (int k = 0; k < n_fft; ++k) {
            const float w = 0.5f - 0.5f * cosf(2.0f * (float) M_PI * (float) k / (float) (n_fft - 1));
            re1[k]        = a[pos + k] * w;
            im1[k]        = 0.0f;
            re2[k]        = b[pos + lag + k] * w;
            im2[k]        = 0.0f;
            e += (double) a[pos + k] * (double) a[pos + k];
        }
        if (e / (double) n_fft < 1e-6) continue;  // skip silent frames
        test_fft(re1, im1, n_fft, 0);
        test_fft(re2, im2, n_fft, 0);
        for (int m = 0; m < n_mels; ++m) {
            double s1 = 0.0, s2 = 0.0;
            for (int k = 0; k < n_bins; ++k) {
                const float f = (float) k * 16000.0f / (float) n_fft;
                float       w = 0.0f;
                if (f >= hz[m] && f <= hz[m + 1]) {
                    w = (f - hz[m]) / (hz[m + 1] - hz[m] + 1e-9f);
                } else if (f > hz[m + 1] && f <= hz[m + 2]) {
                    w = (hz[m + 2] - f) / (hz[m + 2] - hz[m + 1] + 1e-9f);
                }
                if (w > 0.0f) {
                    s1 += (double) w * (double) (re1[k] * re1[k] + im1[k] * im1[k]);
                    s2 += (double) w * (double) (re2[k] * re2[k] + im2[k] * im2[k]);
                }
            }
            mel_a[m] += logf((float) s1 + 1e-8f);
            mel_b[m] += logf((float) s2 + 1e-8f);
        }
        ++n_frames;
    }
    if (n_frames == 0) {
        *out_cos    = 0.0f;
        *out_lsd_db = 99.0f;
        return;
    }
    // CMVN-centered cosine similarity (exact WeSpeaker style: remove mean across bands or frames)
    double mean_a = 0.0, mean_b = 0.0;
    for (int m = 0; m < n_mels; ++m) {
        mel_a[m] /= (float) n_frames;
        mel_b[m] /= (float) n_frames;
        mean_a += mel_a[m];
        mean_b += mel_b[m];
    }
    mean_a /= (double) n_mels;
    mean_b /= (double) n_mels;
    double dot = 0.0, na = 0.0, nb = 0.0, lsd = 0.0;
    for (int m = 0; m < n_mels; ++m) {
        const double da = (double) mel_a[m] - mean_a;
        const double db = (double) mel_b[m] - mean_b;
        dot += da * db;
        na += da * da;
        nb += db * db;
        const double diff_db = (da - db) * (10.0 / log(10.0));
        lsd += diff_db * diff_db;
    }
    *out_cos    = (float) (dot / (sqrt(na * nb) + 1e-18));
    *out_lsd_db = (float) sqrt(lsd / (double) n_mels);
}

// ---- Room scene builder -----------------------------------------------------

typedef struct {
    int     sr;
    int     n;
    float * ch[3];
    float * owner_ch[3];
    float * stranger_ch[3];
    float * noise_ch[3];
    float * fddt;      // [n_fddt * 4] simulated Voice Lock FDDT rows
    int     n_fddt;
} scene_t;

static void scene_free(scene_t * s) {
    for (int c = 0; c < 3; ++c) {
        free(s->ch[c]);
        free(s->owner_ch[c]);
        free(s->stranger_ch[c]);
        free(s->noise_ch[c]);
    }
    free(s->fddt);
    memset(s, 0, sizeof(*s));
}

// Builds a standard 10-second made-up room scene:
//   - Owner at 50 cm directly in front of MacBook: speaks in [1.2, 4.4] and [5.8, 9.0]
//   - Stranger at 90 degrees (1.4 m to the right): speaks in [0.1, 3.8] and [4.6, 8.6]
//   - Diffuse noise from 12 directions around the room (everywhere) throughout [0, 10]
//   - Simulated Voice Lock FDDT rows on 80 ms grid (matching ore_speaker_build_fddt)
static void build_scene(
    scene_t * sc, int sr, float duration_s, float rt60, float mic_spacing_m,
    float stranger_gain, float diffuse_gain, float self_noise_gain, uint64_t seed) {
    memset(sc, 0, sizeof(*sc));
    const int n = (int) (duration_s * (float) sr);
    sc->sr      = sr;
    sc->n       = n;
    for (int c = 0; c < 3; ++c) {
        sc->ch[c]          = (float *) calloc((size_t) n, sizeof(float));
        sc->owner_ch[c]    = (float *) calloc((size_t) n, sizeof(float));
        sc->stranger_ch[c] = (float *) calloc((size_t) n, sizeof(float));
        sc->noise_ch[c]    = (float *) calloc((size_t) n, sizeof(float));
    }

    room_t rm;
    room_init(&rm, sr, rt60, mic_spacing_m);
    const vec3_t center   = { 2.3f, 1.5f, 0.85f };
    const vec3_t owner_p  = { center.x, center.y + 0.50f, center.z + 0.20f };  // 50 cm in front
    const vec3_t strang_p = { center.x + 1.40f, center.y, center.z + 0.15f };  // 90 deg right

    rng_t rng = { seed };
    float * owner_dry  = (float *) calloc((size_t) n, sizeof(float));
    float * strang_dry = (float *) calloc((size_t) n, sizeof(float));
    const float o_s[2] = { 1.2f, 5.8f }, o_e[2] = { 4.4f, 9.0f };
    const float i_s[2] = { 0.1f, 4.6f }, i_e[2] = { 3.8f, 8.6f };
    synth_speech(owner_dry, n, sr, 125.0f, 1.00f, o_s, o_e, 2, &rng);
    synth_speech(strang_dry, n, sr, 205.0f, 1.18f, i_s, i_e, 2, &rng);

    const int rir_len = (int) (fminf(rt60 * 1.1f, 0.70f) * (float) sr);
    float *   rir     = (float *) calloc((size_t) rir_len, sizeof(float));

    for (int c = 0; c < 3; ++c) {
        compute_rir(&rm, owner_p, rm.mics[c], rir, rir_len);
        convolve_add(owner_dry, n, rir, rir_len, 1.0f, sc->owner_ch[c]);
    }
    // Scale owner so ch[0] active RMS is ~0.12
    const int own_lo = (int) (1.4f * sr) < n ? (int) (1.4f * sr) : 0;
    const int own_hi = (int) (4.2f * sr) < n ? (int) (4.2f * sr) : n;
    const float own_rms = slice_rms(sc->owner_ch[0], own_lo, own_hi);
    const float own_sc  = 0.12f / (own_rms + 1e-9f);
    for (int c = 0; c < 3; ++c) {
        for (int i = 0; i < n; ++i) sc->owner_ch[c][i] *= own_sc;
    }

    if (stranger_gain > 0.0f) {
        for (int c = 0; c < 3; ++c) {
            compute_rir(&rm, strang_p, rm.mics[c], rir, rir_len);
            convolve_add(strang_dry, n, rir, rir_len, 1.0f, sc->stranger_ch[c]);
        }
        const int str_lo = (int) (0.3f * sr) < n ? (int) (0.3f * sr) : 0;
        const int str_hi = (int) (3.5f * sr) < n ? (int) (3.5f * sr) : n;
        const float str_rms = slice_rms(sc->stranger_ch[0], str_lo, str_hi);
        const float str_sc  = (0.12f * stranger_gain) / (str_rms + 1e-9f);
        for (int c = 0; c < 3; ++c) {
            for (int i = 0; i < n; ++i) sc->stranger_ch[c][i] *= str_sc;
        }
    }

    if (diffuse_gain > 0.0f) {
        float * nsrc = (float *) calloc((size_t) n, sizeof(float));
        const int n_dir = 12;
        for (int d = 0; d < n_dir; ++d) {
            const float az = (float) d * (2.0f * (float) M_PI / (float) n_dir);
            const float el = ((d & 1) ? 0.35f : -0.15f);
            vec3_t      np = {
                center.x + 1.5f * cosf(az),
                center.y + 1.2f * sinf(az),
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
                compute_rir(&rm, np, rm.mics[c], rir, rir_len);
                convolve_add(nsrc, n, rir, rir_len, 1.0f, sc->noise_ch[c]);
            }
        }
        free(nsrc);
        const float n_rms = slice_rms(sc->noise_ch[0], 0, n);
        const float n_sc  = (0.12f * diffuse_gain) / (n_rms + 1e-9f);
        for (int c = 0; c < 3; ++c) {
            for (int i = 0; i < n; ++i) sc->noise_ch[c][i] *= n_sc;
        }
    }

    // Mix + uncorrelated mic self-noise
    for (int c = 0; c < 3; ++c) {
        for (int i = 0; i < n; ++i) {
            const float hiss = self_noise_gain * rng_gauss(&rng);
            sc->noise_ch[c][i] += hiss;
            sc->ch[c][i] = sc->owner_ch[c][i] + sc->stranger_ch[c][i] + sc->noise_ch[c][i];
        }
    }

    // Build realistic simulated Voice Lock 80 ms FDDT rows on 16 kHz timeline
    const int n16 = (sr == 48000) ? (n / 3) : n;
    sc->n_fddt    = n16 / 1280 + 1;
    sc->fddt      = (float *) calloc((size_t) sc->n_fddt * 4u, sizeof(float));
    for (int s = 0; s < sc->n_fddt; ++s) {
        const float t0 = (float) s * 0.08f;
        const float t1 = t0 + 0.08f;
        const int   a  = (int) (t0 * (float) sr);
        int         b  = (int) (t1 * (float) sr);
        if (b > n) b = n;
        const float o_e_rms = slice_rms(sc->owner_ch[0], a, b);
        const float i_e_rms = slice_rms(sc->stranger_ch[0], a, b);
        const float n_e_rms = slice_rms(sc->noise_ch[0], a, b);
        const float tot     = o_e_rms + i_e_rms + n_e_rms + 1e-9f;
        const float ratio   = o_e_rms / tot;
        const int   voiced  = (o_e_rms > 0.015f || i_e_rms > 0.015f) ? 1 : 0;
        // Realistic imperfect Voice Lock cosine similarity: ~0.68 when owner dominates,
        // ~0.48 during heavy double-talk, ~0.12 when stranger dominates, 0 when unvoiced.
        float sim = 0.0f;
        if (voiced) {
            sim = 0.12f + 0.62f * ratio + 0.03f * rng_gauss(&rng);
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
    free(strang_dry);
}

// Helper: runs streaming joiner in realistic chunks (512 samples @ input rate)
// with optional 0.5 s lagged Voice Lock FDDT pushes.
static int run_streaming(
    const ore_mics_config * cfg, const float * const ch[3], int n,
    const float * fddt, int n_fddt, float lag_sec,
    float * out_16k, int cap_16k, float * out_48k, int cap_48k,
    ore_mics_prior * inout_prior, ore_mics_stats * out_stats, double * out_cpu_ms) {
    ore_mics * m = ore_mics_open(cfg);
    if (!m) return -1;
    const int chunk = (cfg->sample_rate == 48000) ? 512 : 256;
    int       w16   = 0;
    int       w48   = 0;
    int       next_step = 0;
    const int lag_samples_16k = (int) (lag_sec * 16000.0f);

    const double t0 = now_cpu_ms();
    for (int pos = 0; pos < n; pos += chunk) {
        const int    len    = (pos + chunk <= n) ? chunk : (n - pos);
        const float * p[3]  = { ch[0] + pos, ch[1] + pos, ch[2] + pos };
        int          got16  = 0, got48 = 0;
        const ore_status rc = ore_mics_process_planar(
            m, p, len,
            out_16k + w16, cap_16k - w16, &got16,
            out_48k ? (out_48k + w48) : NULL, out_48k ? (cap_48k - w48) : 0, out_48k ? &got48 : NULL);
        if (rc != ORE_OK) {
            ore_mics_close(m);
            return -1;
        }
        w16 += got16;
        w48 += got48;

        // Push lagged Voice Lock FDDT rows once audio has passed step_end + lag
        if (fddt && n_fddt > 0) {
            const int cur16 = (cfg->sample_rate == 48000) ? ((pos + len) / 3) : (pos + len);
            const int avail_steps = (cur16 - lag_samples_16k) / 1280;
            if (avail_steps > next_step) {
                int to_push = avail_steps - next_step;
                if (next_step + to_push > n_fddt) to_push = n_fddt - next_step;
                if (to_push > 0) {
                    ore_mics_push_fddt(m, next_step, fddt + next_step * 4, to_push);
                    next_step += to_push;
                }
            }
        }
    }
    int f16 = 0, f48 = 0;
    ore_mics_flush(
        m,
        out_16k + w16, cap_16k - w16, &f16,
        out_48k ? (out_48k + w48) : NULL, out_48k ? (cap_48k - w48) : 0, out_48k ? &f48 : NULL);
    w16 += f16;
    w48 += f48;
    const double t1 = now_cpu_ms();
    if (out_cpu_ms) *out_cpu_ms = t1 - t0;
    if (inout_prior) ore_mics_export_prior(m, inout_prior);
    if (out_stats) ore_mics_get_stats(m, out_stats);
    ore_mics_close(m);
    return w16;
}

// ---- Test 1: Reverberant rooms (owner + stranger @ 90 deg + diffuse noise) --

static void test_reverberant_rooms(void) {
    printf("\n=== Test 1: Reverberant rooms (owner@50cm, stranger@90deg, diffuse noise) ===\n");
    const float rts[2]      = { 0.30f, 0.60f };
    const float spacings[3] = { 0.03f, 0.05f, 0.10f };

    printf("%-22s | %7s | %8s | %8s | %8s | %8s | %7s\n",
           "Room (RT60, spacing)", "Mic0 dB", "Strm+VL", "StrmBld", "Offl+VL", "OfflBld", "Offl ms");
    for (int ri = 0; ri < 2; ++ri) {
        for (int si = 0; si < 3; ++si) {
            scene_t sc;
            build_scene(&sc, 16000, 10.0f, rts[ri], spacings[si], 0.90f, 0.55f, 0.0005f,
                        1000u + (uint64_t) (ri * 10 + si));
            const int cap = sc.n + 4096;
            float * y_strm_vl  = (float *) calloc((size_t) cap, sizeof(float));
            float * y_strm_bld = (float *) calloc((size_t) cap, sizeof(float));
            float * y_off_vl   = (float *) calloc((size_t) cap, sizeof(float));
            float * y_off_bld  = (float *) calloc((size_t) cap, sizeof(float));
            const float * ptrs[3] = { sc.ch[0], sc.ch[1], sc.ch[2] };

            ore_mics_config scfg = { 16000, 3, 0, NULL };
            double cpu_vl = 0.0, cpu_bld = 0.0;
            const int n_svl  = run_streaming(&scfg, ptrs, sc.n, sc.fddt, sc.n_fddt, 0.50f,
                                             y_strm_vl, cap, NULL, 0, NULL, NULL, &cpu_vl);
            const int n_sbld = run_streaming(&scfg, ptrs, sc.n, NULL, 0, 0.0f,
                                             y_strm_bld, cap, NULL, 0, NULL, NULL, &cpu_bld);

            ore_mics_offline_config ocfg = { 16000, 3, 0, 1, NULL };
            int n_ovl = 0, n_obld = 0;
            const double t0 = now_cpu_ms();
            const ore_status r_ovl = ore_mics_join_offline(&ocfg, ptrs, sc.n, sc.fddt, sc.n_fddt,
                                                           y_off_vl, &n_ovl, NULL, NULL);
            const double off_ms = now_cpu_ms() - t0;
            const ore_status r_obld = ore_mics_join_offline(&ocfg, ptrs, sc.n, NULL, 0,
                                                            y_off_bld, &n_obld, NULL, NULL);

            CHECK(n_svl >= sc.n - 512 && n_sbld >= sc.n - 512, "streaming output truncated");
            CHECK(r_ovl == ORE_OK && n_ovl == sc.n, "offline VL failed");
            CHECK(r_obld == ORE_OK && n_obld == sc.n, "offline blind failed");

            // Evaluate SI-SDR over the steady take [2.0s .. 9.0s] (after warmup)
            const int a = 2 * 16000, b = 9 * 16000;
            int       lag0 = 0, lag1 = 0, lag2 = 0, lag3 = 0, lag4 = 0;
            const float base_db = compute_sisdr_aligned(sc.ch[0], sc.owner_ch[0], sc.n, a, b, 64, &lag0);
            const float svl_db  = compute_sisdr_aligned(y_strm_vl, sc.owner_ch[0], n_svl, a, b, 2560, &lag1);
            const float sbld_db = compute_sisdr_aligned(y_strm_bld, sc.owner_ch[0], n_sbld, a, b, 2560, &lag2);
            const float ovl_db  = compute_sisdr_aligned(y_off_vl, sc.owner_ch[0], n_ovl, a, b, 256, &lag3);
            const float obld_db = compute_sisdr_aligned(y_off_bld, sc.owner_ch[0], n_obld, a, b, 256, &lag4);

            // Also measure stranger+noise suppression directly on stranger-only pause [4.7s .. 5.6s]
            // vs owner-active segment [6.2s .. 8.5s]
            const float snr_base = compute_segment_snr_db(sc.ch[0], 99200, 136000, 75200, 89600);
            const float snr_svl  = compute_segment_snr_db(y_strm_vl, 99200 + lag1, 136000 + lag1,
                                                          75200 + lag1, 89600 + lag1);
            const float snr_ovl  = compute_segment_snr_db(y_off_vl, 99200 + lag3, 136000 + lag3,
                                                          75200 + lag3, 89600 + lag3);

            printf("RT=%.2fs d=%4.1fcm       | %+7.2f | %+8.2f | %+8.2f | %+8.2f | %+8.2f | %6.1fms  (segSNR: %+.1f -> strm %+.1f, offl %+.1f)\n",
                   rts[ri], spacings[si] * 100.0f, base_db, svl_db - base_db, sbld_db - base_db,
                   ovl_db - base_db, obld_db - base_db, off_ms, snr_base, snr_svl - snr_base, snr_ovl - snr_base);

            const float min_strm = (rts[ri] > 0.45f || spacings[si] < 0.04f) ? 1.5f : 2.0f;
            const float min_offl = (rts[ri] > 0.45f || spacings[si] < 0.04f) ? 1.8f : 3.0f;
            CHECK(svl_db - base_db >= min_strm,
                  "RT=%.2f d=%.2f: streaming+VL SI-SDR gain %.2f dB < %.1f dB", rts[ri], spacings[si], svl_db - base_db, min_strm);
            CHECK(ovl_db - base_db >= min_offl,
                  "RT=%.2f d=%.2f: offline+VL SI-SDR gain %.2f dB < %.1f dB", rts[ri], spacings[si], ovl_db - base_db, min_offl);
            CHECK(sbld_db - base_db >= 1.0f,
                  "RT=%.2f d=%.2f: streaming blind SI-SDR gain %.2f dB < 1.0 dB", rts[ri], spacings[si], sbld_db - base_db);
            CHECK(obld_db - base_db >= 1.5f,
                  "RT=%.2f d=%.2f: offline blind SI-SDR gain %.2f dB < 1.5 dB", rts[ri], spacings[si], obld_db - base_db);
            CHECK_SPEED(off_ms < 30.0,
                  "RT=%.2f d=%.2f: offline 10s CPU %.2f ms >= 30 ms", rts[ri], spacings[si], off_ms);
            CHECK_SPEED(cpu_vl < 100.0,
                  "RT=%.2f d=%.2f: streaming 10s CPU %.2f ms >= 100 ms (1%% of 1 core)", rts[ri], spacings[si], cpu_vl);

            free(y_strm_vl);
            free(y_strm_bld);
            free(y_off_vl);
            free(y_off_bld);
            scene_free(&sc);
        }
    }

    // Separate breakdown: stranger-only @ 90 deg vs diffuse-only from everywhere (RT60=0.35s, d=5cm)
    printf("\n--- Interference breakdown (RT=0.35s, d=5.0cm) ---\n");
    const char * kind_names[2] = { "Stranger@90deg alone", "Diffuse-12dir alone " };
    const float  str_g[2]      = { 1.00f, 0.00f };
    const float  dif_g[2]      = { 0.00f, 0.85f };
    for (int k = 0; k < 2; ++k) {
        scene_t sc;
        build_scene(&sc, 16000, 10.0f, 0.35f, 0.05f, str_g[k], dif_g[k], 0.0005f, 1500u + (uint64_t) k);
        const int cap = sc.n + 4096;
        float * ys = (float *) calloc((size_t) cap, sizeof(float));
        float * yo = (float *) calloc((size_t) cap, sizeof(float));
        const float * ptrs[3] = { sc.ch[0], sc.ch[1], sc.ch[2] };
        ore_mics_config scfg = { 16000, 3, 0, NULL };
        int n_s = run_streaming(&scfg, ptrs, sc.n, sc.fddt, sc.n_fddt, 0.50f, ys, cap, NULL, 0, NULL, NULL, NULL);
        ore_mics_offline_config ocfg = { 16000, 3, 0, 1, NULL };
        int n_o = 0;
        ore_mics_join_offline(&ocfg, ptrs, sc.n, sc.fddt, sc.n_fddt, yo, &n_o, NULL, NULL);
        const int a = 2 * 16000, b = 9 * 16000;
        const float b_db = compute_sisdr_aligned(sc.ch[0], sc.owner_ch[0], sc.n, a, b, 64, NULL);
        const float s_db = compute_sisdr_aligned(ys, sc.owner_ch[0], n_s, a, b, 2560, NULL);
        const float o_db = compute_sisdr_aligned(yo, sc.owner_ch[0], n_o, a, b, 256, NULL);
        printf("%-22s | base %+6.2f dB -> strm %+6.2f dB, offl %+6.2f dB\n",
               kind_names[k], b_db, s_db - b_db, o_db - b_db);
        CHECK(s_db - b_db >= (k == 0 ? 3.5f : 1.0f), "%s streaming gain too low (%+.2f dB)", kind_names[k], s_db - b_db);
        CHECK(o_db - b_db >= (k == 0 ? 4.5f : 1.2f), "%s offline gain too low (%+.2f dB)", kind_names[k], o_db - b_db);
        free(ys);
        free(yo);
        scene_free(&sc);
    }
}

// ---- Test 2: Quiet room (no harm!) ------------------------------------------

static void test_quiet_room(void) {
    printf("\n=== Test 2: Quiet room (echo 0.45 s, no stranger, tiny hiss) ===\n");
    scene_t sc;
    build_scene(&sc, 16000, 6.0f, 0.45f, 0.05f, 0.0f, 0.0f, 0.0002f, 2001u);
    const int     cap     = sc.n + 4096;
    float *       y_strm  = (float *) calloc((size_t) cap, sizeof(float));
    float *       y_off   = (float *) calloc((size_t) cap, sizeof(float));
    const float * ptrs[3] = { sc.ch[0], sc.ch[1], sc.ch[2] };

    ore_mics_config scfg = { 16000, 3, 0, NULL };
    const int n_strm = run_streaming(&scfg, ptrs, sc.n, sc.fddt, sc.n_fddt, 0.50f,
                                     y_strm, cap, NULL, 0, NULL, NULL, NULL);
    ore_mics_offline_config ocfg = { 16000, 3, 0, 1, NULL };
    int n_off = 0;
    ore_mics_join_offline(&ocfg, ptrs, sc.n, sc.fddt, sc.n_fddt, y_off, &n_off, NULL, NULL);

    int lag_s = 0, lag_o = 0;
    const float sdr_strm = compute_sisdr_aligned(y_strm, sc.owner_ch[0], n_strm, 20000, 70000, 2560, &lag_s);
    const float sdr_off  = compute_sisdr_aligned(y_off, sc.owner_ch[0], n_off, 20000, 70000, 256, &lag_o);
    float cos_s = 0, lsd_s = 0, cos_o = 0, lsd_o = 0;
    compare_mel_likeness(sc.owner_ch[0] + 20000, y_strm + 20000, 50000, lag_s, &cos_s, &lsd_s);
    compare_mel_likeness(sc.owner_ch[0] + 20000, y_off + 20000, 50000, lag_o, &cos_o, &lsd_o);

    printf("Quiet room: streaming SI-SDR=%.2f dB (mel cos=%.4f, LSD=%.2f dB); offline SI-SDR=%.2f dB (mel cos=%.4f, LSD=%.2f dB)\n",
           sdr_strm, cos_s, lsd_s, sdr_off, cos_o, lsd_o);
    CHECK(sdr_strm >= 18.0f, "quiet room streaming degraded owner (SI-SDR=%.2f dB)", sdr_strm);
    CHECK(sdr_off >= 18.0f, "quiet room offline degraded owner (SI-SDR=%.2f dB)", sdr_off);
    CHECK(cos_s >= 0.990f && cos_o >= 0.990f, "quiet room distorted mel envelope (cos=%.4f / %.4f)", cos_s, cos_o);

    free(y_strm);
    free(y_off);
    scene_free(&sc);
}

// ---- Test 3: Moving head ----------------------------------------------------

static void test_moving_head(void) {
    printf("\n=== Test 3: Moving head (owner sweeps -30 deg -> +35 deg, stranger @ 90 deg) ===\n");
    const int sr = 16000, n = 8 * sr;
    room_t    rm;
    room_init(&rm, sr, 0.35f, 0.06f);
    const vec3_t center   = { 2.3f, 1.5f, 0.85f };
    const vec3_t strang_p = { center.x + 1.40f, center.y, center.z + 0.15f };

    rng_t   rng       = { 3001u };
    float * owner_dry = (float *) calloc((size_t) n, sizeof(float));
    float * str_dry   = (float *) calloc((size_t) n, sizeof(float));
    const float o_s[2] = { 0.8f, 4.4f }, o_e[2] = { 3.8f, 7.6f };
    const float i_s[2] = { 0.1f, 3.6f }, i_e[2] = { 3.3f, 7.8f };
    synth_speech(owner_dry, n, sr, 130.0f, 1.0f, o_s, o_e, 2, &rng);
    synth_speech(str_dry, n, sr, 210.0f, 1.18f, i_s, i_e, 2, &rng);

    float * owner_ch[3];
    float * ch[3];
    for (int c = 0; c < 3; ++c) {
        owner_ch[c] = (float *) calloc((size_t) n, sizeof(float));
        ch[c]       = (float *) calloc((size_t) n, sizeof(float));
    }

    // 4 smooth cross-faded head positions across [-30 deg, -10 deg, +15 deg, +35 deg]
    const int   n_pos      = 4;
    const float az_deg[4]  = { -30.0f, -10.0f, 15.0f, 35.0f };
    const int   rir_len    = (int) (0.38f * sr);
    float *     rir        = (float *) calloc((size_t) rir_len, sizeof(float));
    float *     seg_owner  = (float *) calloc((size_t) n, sizeof(float));
    float *     tmp_conv   = (float *) calloc((size_t) n, sizeof(float));
    for (int p = 0; p < n_pos; ++p) {
        const float az = az_deg[p] * (float) M_PI / 180.0f;
        vec3_t      op = { center.x + 0.50f * sinf(az), center.y + 0.50f * cosf(az), center.z + 0.20f };
        // Smooth raised-cosine partition of unity over time
        const float t_center = ((float) p + 0.5f) * (8.0f / (float) n_pos);
        const float half_w   = 8.0f / (float) n_pos;
        for (int i = 0; i < n; ++i) {
            const float t = (float) i / (float) sr;
            float       w = 0.0f;
            if (p == 0 && t < t_center) w = 1.0f;
            else if (p == n_pos - 1 && t > t_center) w = 1.0f;
            else {
                const float d = fabsf(t - t_center) / half_w;
                if (d < 1.0f) w = 0.5f * (1.0f + cosf((float) M_PI * d));
            }
            seg_owner[i] = owner_dry[i] * w;
        }
        for (int c = 0; c < 3; ++c) {
            compute_rir(&rm, op, rm.mics[c], rir, rir_len);
            memset(tmp_conv, 0, (size_t) n * sizeof(float));
            convolve_add(seg_owner, n, rir, rir_len, 1.0f, tmp_conv);
            for (int i = 0; i < n; ++i) owner_ch[c][i] += tmp_conv[i];
        }
    }
    const float own_sc = 0.12f / (slice_rms(owner_ch[0], 16000, 56000) + 1e-9f);
    for (int c = 0; c < 3; ++c) {
        for (int i = 0; i < n; ++i) owner_ch[c][i] *= own_sc;
    }

    // Add stranger + properly scaled diffuse pink noise (0.45x owner RMS)
    float * str_ch[3];
    float * diff_ch[3];
    for (int c = 0; c < 3; ++c) {
        str_ch[c]  = (float *) calloc((size_t) n, sizeof(float));
        diff_ch[c] = (float *) calloc((size_t) n, sizeof(float));
        compute_rir(&rm, strang_p, rm.mics[c], rir, rir_len);
        convolve_add(str_dry, n, rir, rir_len, 1.0f, str_ch[c]);
    }
    const float str_sc = 0.11f / (slice_rms(str_ch[0], 4000, 50000) + 1e-9f);
    float *     nsrc   = (float *) calloc((size_t) n, sizeof(float));
    for (int d = 0; d < 8; ++d) {
        const float az = (float) d * (2.0f * (float) M_PI / 8.0f);
        vec3_t      np = { center.x + 1.4f * cosf(az), center.y + 1.1f * sinf(az), center.z };
        synth_pink_noise(nsrc, n, sr, &rng);
        for (int c = 0; c < 3; ++c) {
            compute_rir(&rm, np, rm.mics[c], rir, rir_len);
            convolve_add(nsrc, n, rir, rir_len, 1.0f, diff_ch[c]);
        }
    }
    const float diff_sc = (0.12f * 0.45f) / (slice_rms(diff_ch[0], 0, n) + 1e-9f);
    for (int c = 0; c < 3; ++c) {
        for (int i = 0; i < n; ++i) ch[c][i] = owner_ch[c][i] + str_ch[c][i] * str_sc + diff_ch[c][i] * diff_sc;
    }

    // Build FDDT rows
    const int n_fddt = n / 1280 + 1;
    float *   fddt   = (float *) calloc((size_t) n_fddt * 4u, sizeof(float));
    for (int s = 0; s < n_fddt; ++s) {
        const int a = s * 1280;
        const int b = (a + 1280 < n) ? (a + 1280) : n;
        const float o = slice_rms(owner_ch[0], a, b);
        const float u = slice_rms(str_ch[0], a, b) * str_sc;
        const int   v = (o > 0.015f || u > 0.015f) ? 1 : 0;
        fddt[s * 4 + 0] = v ? (0.12f + 0.65f * o / (o + u + 0.02f)) : 0.0f;
        fddt[s * 4 + 1] = fddt[s * 4 + 0] * 0.95f;
        fddt[s * 4 + 3] = v ? 1.0f : 0.0f;
    }

    const int     cap     = n + 4096;
    float *       y_strm  = (float *) calloc((size_t) cap, sizeof(float));
    float *       y_off   = (float *) calloc((size_t) cap, sizeof(float));
    const float * ptrs[3] = { ch[0], ch[1], ch[2] };

    ore_mics_config scfg = { 16000, 3, 0, NULL };
    const int n_strm = run_streaming(&scfg, ptrs, n, fddt, n_fddt, 0.50f, y_strm, cap, NULL, 0, NULL, NULL, NULL);
    ore_mics_offline_config ocfg = { 16000, 3, 0, 1, NULL };
    int n_off = 0;
    ore_mics_join_offline(&ocfg, ptrs, n, fddt, n_fddt, y_off, &n_off, NULL, NULL);

    const float base_db = compute_sisdr_aligned(ch[0], owner_ch[0], n, 16000, 120000, 64, NULL);
    const float strm_db = compute_sisdr_aligned(y_strm, owner_ch[0], n_strm, 16000, 120000, 2560, NULL);
    const float off_db  = compute_sisdr_aligned(y_off, owner_ch[0], n_off, 16000, 120000, 256, NULL);
    // Also verify second half (after head moved +65 deg) didn't cancel the owner!
    const float base_h2 = compute_sisdr_aligned(ch[0], owner_ch[0], n, 72000, 120000, 64, NULL);
    const float strm_h2 = compute_sisdr_aligned(y_strm, owner_ch[0], n_strm, 72000, 120000, 2560, NULL);
    const float off_h2  = compute_sisdr_aligned(y_off, owner_ch[0], n_off, 72000, 120000, 256, NULL);

    printf("Moving head: base=%.2f dB -> strm %+.2f dB, offl %+.2f dB (2nd half: base=%.2f -> strm %+.2f, offl %+.2f)\n",
           base_db, strm_db - base_db, off_db - base_db, base_h2, strm_h2 - base_h2, off_h2 - base_h2);
    CHECK(strm_db - base_db >= 1.5f && strm_h2 - base_h2 >= 1.0f,
          "moving head streaming failed (overall %+.2f, h2 %+.2f)", strm_db - base_db, strm_h2 - base_h2);
    CHECK(off_db - base_db >= 2.0f && off_h2 - base_h2 >= 1.0f,
          "moving head offline failed (overall %+.2f, h2 %+.2f)", off_db - base_db, off_h2 - base_h2);

    free(y_strm); free(y_off); free(fddt); free(nsrc); free(rir); free(seg_owner); free(tmp_conv);
    free(owner_dry); free(str_dry);
    for (int c = 0; c < 3; ++c) { free(owner_ch[c]); free(str_ch[c]); free(diff_ch[c]); free(ch[c]); }
}

// ---- Test 4: Dead channels, Clipped channels, Late-starting channel ---------

static void test_faulty_channels(void) {
    printf("\n=== Test 4: Dead channel, clipped channel, late-starting channel ===\n");
    scene_t sc;
    build_scene(&sc, 16000, 8.0f, 0.35f, 0.06f, 0.85f, 0.45f, 0.0005f, 4001u);
    const int cap = sc.n + 4096;
    float *   y_s = (float *) calloc((size_t) cap, sizeof(float));
    float *   y_o = (float *) calloc((size_t) cap, sizeof(float));
    float *   alt = (float *) calloc((size_t) sc.n, sizeof(float));

    const float base_ch0 = compute_sisdr_aligned(sc.ch[0], sc.owner_ch[0], sc.n, 24000, 120000, 64, NULL);
    const float base_ch1 = compute_sisdr_aligned(sc.ch[1], sc.owner_ch[1], sc.n, 24000, 120000, 64, NULL);
    ore_mics_config         scfg = { 16000, 3, 0, NULL };
    ore_mics_offline_config ocfg = { 16000, 3, 0, 1, NULL };

    // 4a. Channel 1 dead (all zeros)
    {
        memset(alt, 0, (size_t) sc.n * sizeof(float));
        const float * ptrs[3] = { sc.ch[0], alt, sc.ch[2] };
        ore_mics_stats st;
        int n_s = run_streaming(&scfg, ptrs, sc.n, sc.fddt, sc.n_fddt, 0.50f, y_s, cap, NULL, 0, NULL, &st, NULL);
        int n_o = 0;
        ore_mics_join_offline(&ocfg, ptrs, sc.n, sc.fddt, sc.n_fddt, y_o, &n_o, NULL, NULL);
        const float ds = compute_sisdr_aligned(y_s, sc.owner_ch[0], n_s, 24000, 120000, 2560, NULL) - base_ch0;
        const float do_ = compute_sisdr_aligned(y_o, sc.owner_ch[0], n_o, 24000, 120000, 256, NULL) - base_ch0;
        printf("4a. Ch1 dead: strm %+.2f dB, offl %+.2f dB (dead[1]=%d ref=%d)\n", ds, do_, st.channel_dead[1], st.ref_channel);
        CHECK(st.channel_dead[1] == 1 && st.ref_channel == 0, "ch1 dead detection failed");
        CHECK(ds >= 1.0f && do_ >= 1.5f, "ch1 dead gain too low (strm %+.2f, offl %+.2f)", ds, do_);
    }

    // 4b. Channel 0 dead (all zeros) -> must switch ref to healthy channel, NOT output silence!
    {
        memset(alt, 0, (size_t) sc.n * sizeof(float));
        const float * ptrs[3] = { alt, sc.ch[1], sc.ch[2] };
        ore_mics_stats st;
        int n_s = run_streaming(&scfg, ptrs, sc.n, sc.fddt, sc.n_fddt, 0.50f, y_s, cap, NULL, 0, NULL, &st, NULL);
        int n_o = 0;
        ore_mics_join_offline(&ocfg, ptrs, sc.n, sc.fddt, sc.n_fddt, y_o, &n_o, NULL, NULL);
        const float rms_s = slice_rms(y_s, 24000, 120000);
        const float rms_o = slice_rms(y_o, 24000, 120000);
        const float ds    = compute_sisdr_aligned(y_s, sc.owner_ch[1], n_s, 24000, 120000, 2560, NULL) - base_ch1;
        const float do_   = compute_sisdr_aligned(y_o, sc.owner_ch[1], n_o, 24000, 120000, 256, NULL) - base_ch1;
        printf("4b. Ch0 dead: rms_s=%.3f rms_o=%.3f, strm %+.2f dB, offl %+.2f dB (dead[0]=%d ref=%d)\n",
               rms_s, rms_o, ds, do_, st.channel_dead[0], st.ref_channel);
        CHECK(st.channel_dead[0] == 1 && st.ref_channel != 0, "ch0 dead ref switch failed");
        CHECK(rms_s > 0.03f && rms_o > 0.03f, "ch0 dead output was silent");
        CHECK(ds >= 0.5f && do_ >= 1.0f, "ch0 dead gain failed (strm %+.2f, offl %+.2f)", ds, do_);
    }

    // 4c. Channels 1 & 2 both dead -> honest fallback to channel 0
    {
        memset(alt, 0, (size_t) sc.n * sizeof(float));
        const float * ptrs[3] = { sc.ch[0], alt, alt };
        int n_s = run_streaming(&scfg, ptrs, sc.n, sc.fddt, sc.n_fddt, 0.50f, y_s, cap, NULL, 0, NULL, NULL, NULL);
        int n_o = 0;
        ore_mics_join_offline(&ocfg, ptrs, sc.n, sc.fddt, sc.n_fddt, y_o, &n_o, NULL, NULL);
        const float match_s = compute_sisdr_aligned(y_s, sc.ch[0], n_s, 24000, 120000, 2560, NULL);
        const float match_o = compute_sisdr_aligned(y_o, sc.ch[0], n_o, 24000, 120000, 256, NULL);
        printf("4c. Ch1+2 dead (fallback=ch0): strm match=%.1f dB, offl match=%.1f dB\n", match_s, match_o);
        CHECK(match_s >= 25.0f && match_o >= 25.0f, "fallback to ch0 not faithful (%.1f / %.1f dB)", match_s, match_o);
    }

    // 4d. Channel 1 severely clipped (overdriven 10x and hard-clipped to +-1.0)
    {
        for (int i = 0; i < sc.n; ++i) {
            float v = sc.ch[1][i] * 12.0f;
            if (v > 1.0f) v = 1.0f;
            if (v < -1.0f) v = -1.0f;
            alt[i] = v;
        }
        const float * ptrs[3] = { sc.ch[0], alt, sc.ch[2] };
        ore_mics_stats st;
        int n_s = run_streaming(&scfg, ptrs, sc.n, sc.fddt, sc.n_fddt, 0.50f, y_s, cap, NULL, 0, NULL, &st, NULL);
        int n_o = 0;
        ore_mics_join_offline(&ocfg, ptrs, sc.n, sc.fddt, sc.n_fddt, y_o, &n_o, NULL, NULL);
        const float ds  = compute_sisdr_aligned(y_s, sc.owner_ch[0], n_s, 24000, 120000, 2560, NULL) - base_ch0;
        const float do_ = compute_sisdr_aligned(y_o, sc.owner_ch[0], n_o, 24000, 120000, 256, NULL) - base_ch0;
        printf("4d. Ch1 clipped: strm %+.2f dB, offl %+.2f dB (clipped[1]=%d)\n", ds, do_, st.channel_clipped[1]);
        CHECK(ds >= 0.5f && do_ >= 1.0f, "ch1 clipped poisoned beamformer (strm %+.2f, offl %+.2f)", ds, do_);
    }

    // 4e. Channel 2 starts late (exact zeros for first 2.0 s, then turns on abruptly!)
    {
        memcpy(alt, sc.ch[2], (size_t) sc.n * sizeof(float));
        memset(alt, 0, (size_t) (2 * 16000) * sizeof(float));
        const float * ptrs[3] = { sc.ch[0], sc.ch[1], alt };
        int n_s = run_streaming(&scfg, ptrs, sc.n, sc.fddt, sc.n_fddt, 0.50f, y_s, cap, NULL, 0, NULL, NULL, NULL);
        int n_o = 0;
        ore_mics_join_offline(&ocfg, ptrs, sc.n, sc.fddt, sc.n_fddt, y_o, &n_o, NULL, NULL);
        int lag_s = 0;
        const float ds_late = compute_sisdr_aligned(y_s, sc.owner_ch[0], n_s, 48000, 120000, 2560, &lag_s) - base_ch0;
        const float do_late = compute_sisdr_aligned(y_o, sc.owner_ch[0], n_o, 48000, 120000, 256, NULL) - base_ch0;
        // Check around transition at t=2.0 s (+lag) for absence of clicks vs normal speech jumps
        const float ref_jump   = max_sample_jump(sc.ch[0], 24000, 40000);
        const float trans_jump = max_sample_jump(y_s, 28000 + lag_s, 36000 + lag_s);
        printf("4e. Ch2 starts late@2s: strm %+.2f dB, offl %+.2f dB (jump=%.4f vs ref=%.4f)\n",
               ds_late, do_late, trans_jump, ref_jump);
        CHECK(ds_late >= 1.0f && do_late >= 1.5f, "late channel gain failed (strm %+.2f, offl %+.2f)", ds_late, do_late);
        CHECK(trans_jump <= ref_jump * 2.5f + 0.05f, "late channel caused click (jump=%.4f vs ref=%.4f)", trans_jump, ref_jump);
    }

    free(alt);
    free(y_s);
    free(y_o);
    scene_free(&sc);
}

// ---- Test 5: 48 kHz dual output (16 kHz + 48 kHz) & CPU/memory budgets ------

static void test_48k_and_budgets(void) {
    printf("\n=== Test 5: 48 kHz dual output (16 kHz + 48 kHz), memory < 2 MB, CPU < 1%% ===\n");
    scene_t sc;
    build_scene(&sc, 48000, 10.0f, 0.35f, 0.05f, 0.90f, 0.50f, 0.0005f, 5001u);

    ore_mics_config scfg = { 48000, 3, 1, NULL };
    ore_mics *      probe = ore_mics_open(&scfg);
    CHECK(probe != NULL, "48k open failed");
    const size_t mem = ore_mics_memory_bytes(probe);
    ore_mics_close(probe);
    printf("Streaming memory footprint (48k dual-out): %zu bytes (%.2f MB)\n", mem, (double) mem / (1024.0 * 1024.0));
    CHECK(mem > 0 && mem < 2u * 1024u * 1024u, "streaming memory %zu >= 2 MB", mem);

    const int n16_exp = sc.n / 3;
    const int cap16   = n16_exp + 4096;
    const int cap48   = sc.n + 12288;
    float *   y16     = (float *) calloc((size_t) cap16, sizeof(float));
    float *   y48     = (float *) calloc((size_t) cap48, sizeof(float));
    float *   o16     = (float *) calloc((size_t) cap16, sizeof(float));
    float *   o48     = (float *) calloc((size_t) cap48, sizeof(float));
    const float * ptrs[3] = { sc.ch[0], sc.ch[1], sc.ch[2] };

    double cpu_ms = 0.0;
    const int n_s16 = run_streaming(&scfg, ptrs, sc.n, sc.fddt, sc.n_fddt, 0.50f,
                                    y16, cap16, y48, cap48, NULL, NULL, &cpu_ms);

    ore_mics_offline_config ocfg = { 48000, 3, 0, 1, NULL };
    int n_o16 = 0;
    const double t0 = now_cpu_ms();
    const ore_status rc = ore_mics_join_offline(&ocfg, ptrs, sc.n, sc.fddt, sc.n_fddt, o16, &n_o16, o48, NULL);
    const double off48_ms = now_cpu_ms() - t0;

    CHECK(rc == ORE_OK && n_o16 == n16_exp, "offline 48k failed");
    const float base48 = compute_sisdr_aligned(sc.ch[0], sc.owner_ch[0], sc.n, 2 * 48000, 9 * 48000, 128, NULL);
    const float strm48 = compute_sisdr_aligned(y48, sc.owner_ch[0], sc.n, 2 * 48000, 9 * 48000, 8192, NULL);
    const float off48  = compute_sisdr_aligned(o48, sc.owner_ch[0], sc.n, 2 * 48000, 9 * 48000, 512, NULL);
    const float cpu_pct = (float) (cpu_ms / 10000.0 * 100.0);

    printf("48k 10s take: base=%.2f dB -> strm48 %+.2f dB (CPU %.1f ms = %.2f%% of 1 core), offl48 %+.2f dB (%.1f ms), n16=%d\n",
           base48, strm48 - base48, cpu_ms, cpu_pct, off48 - base48, off48_ms, n_s16);
    CHECK(strm48 - base48 >= 1.5f, "48k streaming gain too low (%+.2f dB)", strm48 - base48);
    CHECK(off48 - base48 >= 2.5f, "48k offline gain too low (%+.2f dB)", off48 - base48);
    CHECK_SPEED(cpu_pct < 1.0f, "48k streaming CPU %.2f%% >= 1.0%%", cpu_pct);

    // Check quiet 48k room preserves full bandwidth without clicks
    scene_t qsc;
    build_scene(&qsc, 48000, 3.0f, 0.30f, 0.05f, 0.0f, 0.0f, 0.0001f, 5002u);
    const float * qptrs[3] = { qsc.ch[0], qsc.ch[1], qsc.ch[2] };
    run_streaming(&scfg, qptrs, qsc.n, qsc.fddt, qsc.n_fddt, 0.50f, y16, cap16, y48, cap48, NULL, NULL, NULL);
    const float q48 = compute_sisdr_aligned(y48, qsc.owner_ch[0], qsc.n, 48000, 120000, 8192, NULL);
    printf("Quiet 48k room fidelity: SI-SDR=%.2f dB\n", q48);
    CHECK(q48 >= 15.0f, "quiet 48k room degraded (SI-SDR=%.2f dB)", q48);

    free(y16); free(y48); free(o16); free(o48);
    scene_free(&sc);
    scene_free(&qsc);
}

// ---- Test 6: Remembered per-device direction prior between takes ------------

static void test_remembered_prior(void) {
    printf("\n=== Test 6: Remembered owner direction prior between takes ===\n");
    scene_t sc1, sc2;
    build_scene(&sc1, 16000, 6.0f, 0.35f, 0.06f, 0.90f, 0.50f, 0.0005f, 6001u);
    // Take 2: same room & owner position, owner speaks almost right away at 0.3 s!
    build_scene(&sc2, 16000, 4.0f, 0.35f, 0.06f, 0.90f, 0.50f, 0.0005f, 6002u);

    ore_mics_prior prior;
    ore_mics_prior_init(&prior, 3);
    const int     cap = sc1.n + 4096;
    float *       y1  = (float *) calloc((size_t) cap, sizeof(float));
    float *       y2a = (float *) calloc((size_t) cap, sizeof(float));
    float *       y2b = (float *) calloc((size_t) cap, sizeof(float));
    const float * p1[3] = { sc1.ch[0], sc1.ch[1], sc1.ch[2] };
    const float * p2[3] = { sc2.ch[0], sc2.ch[1], sc2.ch[2] };

    ore_mics_config cfg1 = { 16000, 3, 0, NULL };
    run_streaming(&cfg1, p1, sc1.n, sc1.fddt, sc1.n_fddt, 0.50f, y1, cap, NULL, 0, &prior, NULL, NULL);
    CHECK(ore_mics_prior_is_valid(&prior, 3) == 1, "exported prior is invalid");

    // Take 2 without prior vs with prior (blind early segment [1.2s .. 2.2s], no VL!)
    ore_mics_config cfg2_no  = { 16000, 3, 0, NULL };
    ore_mics_config cfg2_yes = { 16000, 3, 0, &prior };
    const int n_no  = run_streaming(&cfg2_no, p2, sc2.n, NULL, 0, 0.0f, y2a, cap, NULL, 0, NULL, NULL, NULL);
    const int n_yes = run_streaming(&cfg2_yes, p2, sc2.n, NULL, 0, 0.0f, y2b, cap, NULL, 0, NULL, NULL, NULL);

    // Measure FIRST 0.6 s of owner speech [1.2..1.8s] to verify prior accelerates warmup!
    const float base_early = compute_sisdr_aligned(sc2.ch[0], sc2.owner_ch[0], sc2.n, 19200, 28800, 64, NULL);
    const float no_early   = compute_sisdr_aligned(y2a, sc2.owner_ch[0], n_no, 19200, 28800, 2560, NULL);
    const float yes_early  = compute_sisdr_aligned(y2b, sc2.owner_ch[0], n_yes, 19200, 28800, 2560, NULL);

    printf("Prior warmup [1.2..1.8s] blind: base=%.2f dB, cold %+.2f dB, warm-prior %+.2f dB (prior conf=%.2f, sizeof=%zu B)\n",
           base_early, no_early - base_early, yes_early - base_early, prior.confidence, sizeof(prior));
    CHECK(yes_early >= no_early && yes_early - base_early >= 1.5f,
          "remembered prior did not help early warmup (cold %+.2f, warm %+.2f)", no_early - base_early, yes_early - base_early);

    free(y1); free(y2a); free(y2b);
    scene_free(&sc1);
    scene_free(&sc2);
}

// ---- Test 7: Voice Lock likeness / made-up coloration filter test -----------

static void test_voice_lock_likeness(void) {
    printf("\n=== Test 7: Voice Lock likeness (made-up coloration filter test) ===\n");
    // Simulate "today's channel" EQ coloration (+3 dB low-mid bump around 250 Hz,
    // -4 dB high-shelf roll-off above 3 kHz, matching why.py observations) vs raw mic 0
    // vs joined output in noise.
    scene_t sc;
    build_scene(&sc, 16000, 8.0f, 0.40f, 0.05f, 0.85f, 0.50f, 0.0005f, 7001u);
    const int cap = sc.n + 4096;
    float *   y_off = (float *) calloc((size_t) cap, sizeof(float));
    float *   today_owner = (float *) calloc((size_t) sc.n, sizeof(float));
    const float * ptrs[3] = { sc.ch[0], sc.ch[1], sc.ch[2] };

    ore_mics_offline_config ocfg = { 16000, 3, 0, 1, NULL };
    int n_off = 0;
    ore_mics_join_offline(&ocfg, ptrs, sc.n, sc.fddt, sc.n_fddt, y_off, &n_off, NULL, NULL);

    // Simple 1-pole low-pass coloration representing "today's channel" voice sample EQ
    float z = 0.0f;
    for (int i = 0; i < sc.n; ++i) {
        z              = 0.65f * sc.owner_ch[0][i] + 0.35f * z;
        today_owner[i] = z;
    }

    float cos_raw_vs_clean = 0, lsd_raw = 0;
    float cos_join_vs_clean = 0, lsd_join = 0;
    float cos_raw_vs_today = 0, lsd_rt = 0;
    float cos_join_vs_today = 0, lsd_jt = 0;
    compare_mel_likeness(sc.owner_ch[0] + 24000, sc.ch[0] + 24000, 44000, 0, &cos_raw_vs_clean, &lsd_raw);
    compare_mel_likeness(sc.owner_ch[0] + 24000, y_off + 24000, 44000, 0, &cos_join_vs_clean, &lsd_join);
    compare_mel_likeness(today_owner + 24000, sc.ch[0] + 24000, 44000, 0, &cos_raw_vs_today, &lsd_rt);
    compare_mel_likeness(today_owner + 24000, y_off + 24000, 44000, 0, &cos_join_vs_today, &lsd_jt);

    printf("vs clean mic0:  noisy mic0 cos=%.4f (LSD=%.2f dB) -> joined cos=%.4f (LSD=%.2f dB)\n",
           cos_raw_vs_clean, lsd_raw, cos_join_vs_clean, lsd_join);
    printf("vs today-EQ:    noisy mic0 cos=%.4f (LSD=%.2f dB) -> joined cos=%.4f (LSD=%.2f dB)\n",
           cos_raw_vs_today, lsd_rt, cos_join_vs_today, lsd_jt);
    CHECK(cos_join_vs_clean >= cos_raw_vs_clean, "joined hurt likeness to clean mic0");
    CHECK(cos_join_vs_today >= cos_raw_vs_today - 0.01f && cos_join_vs_today >= 0.85f,
          "joined hurt likeness to today-EQ voice sample (%.4f vs %.4f)", cos_join_vs_today, cos_raw_vs_today);

    free(y_off);
    free(today_owner);
    scene_free(&sc);
}

// ---- Test 8: Edge cases, invalid arguments, NaN/Inf safety ------------------

static void test_api_safety(void) {
    printf("\n=== Test 8: API safety, invalid args, non-finite inputs ===\n");
    CHECK(ore_mics_open(NULL) == NULL, "open(NULL) should return NULL");
    ore_mics_config bad = { 44100, 3, 0, NULL };
    CHECK(ore_mics_open(&bad) == NULL, "unsupported rate should return NULL");
    ore_mics_config badc = { 16000, 1, 0, NULL };
    CHECK(ore_mics_open(&badc) == NULL, "1 channel should return NULL");

    ore_mics_config ok = { 16000, 3, 0, NULL };
    ore_mics *      m  = ore_mics_open(&ok);
    CHECK(m != NULL, "valid open failed");
    float in[3 * 512];
    float out[1024];
    for (int i = 0; i < 3 * 512; ++i) in[i] = 0.01f * sinf((float) i * 0.1f);
    in[100] = NAN;
    in[200] = INFINITY;
    int got = 0;
    CHECK(ore_mics_process_interleaved(m, in, 512, out, 1024, &got, NULL, 0, NULL) == ORE_OK,
          "process with NaN failed");
    int all_finite = 1;
    for (int i = 0; i < got; ++i) {
        if (!isfinite(out[i])) all_finite = 0;
    }
    CHECK(all_finite, "non-finite sample leaked into output");
    ore_mics_close(m);
}

int main(void) {
    test_api_safety();
    test_reverberant_rooms();
    test_quiet_room();
    test_moving_head();
    test_faulty_channels();
    test_48k_and_budgets();
    test_remembered_prior();
    test_voice_lock_likeness();

    printf("\ntest_mics: %d checks, %d failures\n", g_tests_run, g_failures);
    return g_failures == 0 ? 0 : 1;
}
