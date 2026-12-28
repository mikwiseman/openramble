// test_mics_prior.c - Comprehensive C test suite for:
//   1. Dead-code bug fix: cfg->prior guides MVDR even when fddt_4xT / frame_marks != NULL
//   2. Full-band 1,025-bin quiet-learned owner RTF prior (ore_mics_rtf_prior):
//      - quiet-take enrollment, frequency taper (<1.5 kHz high, >2-3 kHz tapering),
//        Welford inter-take variance damping, faulty-take rejection
//      - noisy cafe marks SNR & owner voice preservation
//      - inverted Voice Lock marks MPDR rescue
//      - reversed/mismatched prior safety guard
//   3. Cold-start frame-0 streaming (ore_mics_set_rtf_prior & ore_mics_live_set_rtf_prior)
//      + memory budget (< 2 MB / < 5 MB)
//   4. 10s Apple Silicon runtime benchmark (< 30 ms) + API/NaN safety
#include "../include/ore.h"
#include "../include/ore_mics.h"

#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#ifndef M_PI
#define M_PI 3.14159265358979323846
#endif

static int g_checks   = 0;
static int g_failures = 0;

#define CHECK(cond, ...)                    \
    do {                                    \
        ++g_checks;                         \
        if (!(cond)) {                      \
            printf("FAILED: " __VA_ARGS__); \
            printf("\n");                   \
            ++g_failures;                   \
        }                                   \
    } while (0)

#if defined(__SANITIZE_ADDRESS__)
#define ORE_MICS_UNDER_ASAN 1
#elif defined(__has_feature)
#if __has_feature(address_sanitizer)
#define ORE_MICS_UNDER_ASAN 1
#else
#define ORE_MICS_UNDER_ASAN 0
#endif
#else
#define ORE_MICS_UNDER_ASAN 0
#endif

#if defined(__APPLE__) && defined(__aarch64__) && !ORE_MICS_UNDER_ASAN
#define CHECK_SPEED(cond, ...) CHECK(cond, __VA_ARGS__)
#else
#define CHECK_SPEED(cond, ...)           \
    do {                                 \
        if (!(cond)) {                   \
            printf("not judged here: "); \
            printf(__VA_ARGS__);         \
            printf("\n");                \
        }                                \
    } while (0)
#endif

static double now_cpu_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts);
    return (double) ts.tv_sec * 1000.0 + (double) ts.tv_nsec * 1e-6;
}

typedef struct {
    uint64_t s;
} rng_t;

static uint64_t rng_next(rng_t * r) {
    uint64_t z = (r->s += 0x9e3779b97f4a7c15ULL);
    z          = (z ^ (z >> 30)) * 0xbf58476d1ce4e5b9ULL;
    z          = (z ^ (z >> 27)) * 0x94d049bb133111ebULL;
    return z ^ (z >> 31);
}

static float rng_u(rng_t * r) {
    return (float) ((double) (rng_next(r) >> 11) * (1.0 / 9007199254740992.0));
}

static float rng_g(rng_t * r) {
    float u1 = rng_u(r);
    float u2 = rng_u(r);
    if (u1 < 1e-7f) u1 = 1e-7f;
    return sqrtf(-2.0f * logf(u1)) * cosf((float) (2.0 * M_PI) * u2);
}

// Fractional-delay filter (16-tap windowed sinc) + gain accumulation.
static void apply_frac_delay(const float * in, float * out, int n, float delay_smp, float gain) {
    const int half = 8;
    for (int i = 0; i < n; ++i) {
        const float center = (float) i - delay_smp;
        const int   k0     = (int) floorf(center) - half + 1;
        const int   k1     = k0 + 2 * half;
        float       acc    = 0.0f;
        for (int k = k0; k < k1; ++k) {
            if (k < 0 || k >= n) continue;
            const float t = center - (float) k;
            const float w = 0.5f * (1.0f + cosf((float) M_PI * t / (float) (half + 1)));
            float       s = 1.0f;
            if (fabsf(t) > 1e-6f) {
                const float pt = (float) M_PI * t;
                s              = sinf(pt) / pt;
            }
            acc += in[k] * s * w;
        }
        out[i] += gain * acc;
    }
}

// Applies a tiny high-pass-only jitter (simulating >2.5 kHz head tilt diffraction).
static void add_hf_jitter(const float * in, float * out, int n, float amp) {
    float lp = 0.0f;
    for (int i = 0; i < n; ++i) {
        lp = 0.72f * lp + 0.28f * in[i];
        const float hf = in[i] - lp;
        out[i] += amp * hf;
    }
}

typedef struct {
    float a1, a2, b0, z1, z2;
} fformant_t;

static void fformant_set(fformant_t * f, float sr, float fc, float bw) {
    const float r = expf(-(float) M_PI * bw / sr);
    f->a1         = -2.0f * r * cosf(2.0f * (float) M_PI * fc / sr);
    f->a2         = r * r;
    f->b0         = 1.0f - r;
}

static float fformant_step(fformant_t * f, float x) {
    const float y = f->b0 * x - f->a1 * f->z1 - f->a2 * f->z2;
    f->z2         = f->z1;
    f->z1         = y;
    return y;
}

static void synth_voice(float * out, int n, int sr, float f0, const float * seg_a, const float * seg_b, int n_seg, rng_t * rng) {
    memset(out, 0, (size_t) n * sizeof(float));
    fformant_t f1 = { 0 }, f2 = { 0 }, f3 = { 0 };
    const float vw[4][3] = {
        { 720.0f, 1120.0f, 2450.0f },
        { 290.0f, 2250.0f, 2950.0f },
        { 520.0f, 1820.0f, 2500.0f },
        { 340.0f,  900.0f, 2200.0f },
    };
    float ph = 0.0f, prev = 0.0f;
    const int syl = (int) (0.17f * (float) sr);
    for (int i = 0; i < n; ++i) {
        const float t = (float) i / (float) sr;
        float env = 0.0f;
        for (int s = 0; s < n_seg; ++s) {
            if (t >= seg_a[s] && t < seg_b[s]) {
                float e = 1.0f;
                if (t - seg_a[s] < 0.025f) e = (t - seg_a[s]) / 0.025f;
                if (seg_b[s] - t < 0.025f) {
                    float e2 = (seg_b[s] - t) / 0.025f;
                    if (e2 < e) e = e2;
                }
                const float mod = 0.4f + 0.6f * (0.5f - 0.5f * cosf(2.0f * (float) M_PI * 3.6f * (t - seg_a[s])));
                env = e * mod;
                break;
            }
        }
        if (i % syl == 0) {
            const int vi = (i / syl) & 3;
            fformant_set(&f1, (float) sr, vw[vi][0], 80.0f);
            fformant_set(&f2, (float) sr, vw[vi][1], 110.0f);
            fformant_set(&f3, (float) sr, vw[vi][2], 140.0f);
        }
        const float fi = f0 * (1.0f + 0.07f * sinf(2.0f * (float) M_PI * 1.4f * t));
        ph += fi / (float) sr;
        if (ph >= 1.0f) ph -= 1.0f;
        const float gl = (ph < 0.08f) ? 1.0f : -0.09f;
        const float ex = (gl - 0.92f * prev) + 0.08f * rng_g(rng);
        prev           = gl;
        const float y  = 0.55f * fformant_step(&f1, ex) + 0.35f * fformant_step(&f2, ex) + 0.20f * fformant_step(&f3, ex);
        out[i]         = 0.14f * env * y;
    }
}

static float sisdr_db(const float * est, const float * ref, int a, int b) {
    double dot = 0.0, rr = 0.0;
    for (int i = a; i < b; ++i) {
        dot += (double) est[i] * (double) ref[i];
        rr  += (double) ref[i] * (double) ref[i];
    }
    const double alpha = dot / (rr + 1e-18);
    double num = 0.0, den = 0.0;
    for (int i = a; i < b; ++i) {
        const double t = alpha * (double) ref[i];
        const double e = (double) est[i] - t;
        num += t * t;
        den += e * e;
    }
    return 10.0f * log10f((float) ((num + 1e-18) / (den + 1e-18)));
}

// Measures owner preservation (dB vs mic0) via least-squares projection onto clean owner.
static float owner_gain_db(const float * est, const float * own_ref, int a, int b) {
    double dot = 0.0, rr = 0.0;
    for (int i = a; i < b; ++i) {
        dot += (double) est[i] * (double) own_ref[i];
        rr  += (double) own_ref[i] * (double) own_ref[i];
    }
    const double g = fabs(dot / (rr + 1e-18));
    return 20.0f * log10f((float) (g + 1e-12));
}

// ---- Test 1: Dead-code bug fix (cfg->prior with FDDT & frame_marks) ---------

static void test_dead_code_prior_with_fddt(void) {
    printf("=== Test 1 (RED->GREEN): cfg->prior active when fddt_4xT / frame_marks != NULL ===\n");
    const int sr = 16000;
    const int n  = 4 * sr;
    rng_t rng    = { 0x123456789abcdef0ULL };

    float * q_src = (float *) calloc((size_t) n, sizeof(float));
    float * q_ch[3];
    for (int c = 0; c < 3; ++c) q_ch[c] = (float *) calloc((size_t) n, sizeof(float));
    const float qa[2] = { 0.4f, 2.2f }, qb[2] = { 1.8f, 3.6f };
    synth_voice(q_src, n, sr, 130.0f, qa, qb, 2, &rng);
    const float own_d[3] = { 0.0f, 0.48f, -0.35f };
    const float own_g[3] = { 1.0f, 0.72f, 1.04f };
    for (int c = 0; c < 3; ++c) {
        apply_frac_delay(q_src, q_ch[c], n, own_d[c], own_g[c]);
        for (int i = 0; i < n; ++i) q_ch[c][i] += 0.0004f * rng_g(&rng);
    }

    const int n_fddt = n / 1280;
    float * q_fddt   = (float *) calloc((size_t) n_fddt * 4u, sizeof(float));
    for (int s = 0; s < n_fddt; ++s) {
        const float t  = ((float) s + 0.5f) * 0.08f;
        const int   on = (t >= 0.4f && t < 1.8f) || (t >= 2.2f && t < 3.6f);
        q_fddt[s * 4 + 0] = on ? 0.85f : 0.05f;
        q_fddt[s * 4 + 1] = on ? 0.82f : 0.05f;
        q_fddt[s * 4 + 2] = on ? 1.0f : 0.1f;
        q_fddt[s * 4 + 3] = on ? 1.0f : 0.0f;
    }

    ore_mics_prior prior;
    ore_mics_prior_init(&prior, 3);
    ore_mics_offline_config qcfg = { sr, 3, 0, 0, NULL };
    float * q_out = (float *) calloc((size_t) n, sizeof(float));
    int q_nout = 0;
    const float * q_ptrs[3] = { q_ch[0], q_ch[1], q_ch[2] };
    CHECK(ore_mics_join_offline(&qcfg, q_ptrs, n, q_fddt, n_fddt, q_out, &q_nout, NULL, &prior) == ORE_OK,
          "quiet take offline join failed");
    CHECK(ore_mics_prior_is_valid(&prior, 3) == 1, "exported compact prior invalid");

    float * own_src = (float *) calloc((size_t) n, sizeof(float));
    float * str_src = (float *) calloc((size_t) n, sizeof(float));
    float * own_ch[3], * mix_ch[3];
    for (int c = 0; c < 3; ++c) {
        own_ch[c] = (float *) calloc((size_t) n, sizeof(float));
        mix_ch[c] = (float *) calloc((size_t) n, sizeof(float));
    }
    const float oa[2] = { 0.8f, 2.3f }, ob[2] = { 1.9f, 3.5f };
    const float sa[2] = { 0.0f, 1.5f }, sb[2] = { 1.3f, 3.9f };
    synth_voice(own_src, n, sr, 132.0f, oa, ob, 2, &rng);
    synth_voice(str_src, n, sr, 195.0f, sa, sb, 2, &rng);

    const float str_d[3] = { 0.0f, -1.60f, -3.20f };
    const float str_g[3] = { 1.0f, 1.15f, 0.85f };
    for (int c = 0; c < 3; ++c) {
        apply_frac_delay(own_src, own_ch[c], n, own_d[c], own_g[c]);
        memcpy(mix_ch[c], own_ch[c], (size_t) n * sizeof(float));
        apply_frac_delay(str_src, mix_ch[c], n, str_d[c], str_g[c] * 1.15f);
        for (int i = 0; i < n; ++i) mix_ch[c][i] += 0.008f * rng_g(&rng);
    }

    float * noisy_fddt = (float *) calloc((size_t) n_fddt * 4u, sizeof(float));
    for (int s = 0; s < n_fddt; ++s) {
        const float t      = ((float) s + 0.5f) * 0.08f;
        const int   own_on = (t >= 0.8f && t < 1.9f) || (t >= 2.3f && t < 3.5f);
        const float sim    = own_on ? (0.38f + 0.06f * rng_g(&rng)) : (0.34f + 0.08f * rng_g(&rng));
        noisy_fddt[s * 4 + 0] = sim;
        noisy_fddt[s * 4 + 1] = sim;
        noisy_fddt[s * 4 + 2] = 0.8f;
        noisy_fddt[s * 4 + 3] = 1.0f;
    }

    float * out_no_prior   = (float *) calloc((size_t) n, sizeof(float));
    float * out_with_prior = (float *) calloc((size_t) n, sizeof(float));
    int n_no = 0, n_yes = 0;
    const float * m_ptrs[3] = { mix_ch[0], mix_ch[1], mix_ch[2] };

    ore_mics_offline_config cfg_no  = { sr, 3, 0, 0, NULL };
    ore_mics_offline_config cfg_yes = { sr, 3, 0, 0, &prior };
    CHECK(ore_mics_join_offline(&cfg_no,  m_ptrs, n, noisy_fddt, n_fddt, out_no_prior,   &n_no,  NULL, NULL) == ORE_OK,
          "offline no-prior failed");
    CHECK(ore_mics_join_offline(&cfg_yes, m_ptrs, n, noisy_fddt, n_fddt, out_with_prior, &n_yes, NULL, NULL) == ORE_OK,
          "offline with-prior failed");

    float max_diff = 0.0f;
    for (int i = 0; i < n; ++i) {
        const float d = fabsf(out_with_prior[i] - out_no_prior[i]);
        if (d > max_diff) max_diff = d;
    }
    const float base_sdr = sisdr_db(mix_ch[0],      own_ch[0], (int) (0.8f * sr), (int) (3.5f * sr));
    const float no_sdr   = sisdr_db(out_no_prior,   own_ch[0], (int) (0.8f * sr), (int) (3.5f * sr));
    const float yes_sdr  = sisdr_db(out_with_prior, own_ch[0], (int) (0.8f * sr), (int) (3.5f * sr));
    printf("  FDDT: max_diff=%.5f | SI-SDR: mic0=%.2f, no_prior=%.2f (%+.2f), with_prior=%.2f (%+.2f)\n",
           max_diff, base_sdr, no_sdr, no_sdr - base_sdr, yes_sdr, yes_sdr - base_sdr);
    CHECK(max_diff > 1e-4f, "cfg->prior ignored when fddt_4xT != NULL");
    CHECK(yes_sdr > no_sdr + 0.5f, "cfg->prior did not improve noisy-marks SI-SDR");

    // Also verify ore_mics_join_offline_marks uses cfg->prior!
    const int T_f = n / ORE_MICS_HOP_SIZE + 1;
    float * fmarks = (float *) calloc((size_t) T_f, sizeof(float));
    for (int t = 0; t < T_f; ++t) {
        const float sec = (float) t * ((float) ORE_MICS_HOP_SIZE / (float) sr);
        fmarks[t] = ((sec >= 0.8f && sec < 1.9f) || (sec >= 2.3f && sec < 3.5f)) ? 0.62f : 0.45f;
    }
    CHECK(ore_mics_join_offline_marks(&cfg_no,  m_ptrs, n, fmarks, T_f, out_no_prior,   &n_no,  NULL, NULL) == ORE_OK, "marks no-prior failed");
    CHECK(ore_mics_join_offline_marks(&cfg_yes, m_ptrs, n, fmarks, T_f, out_with_prior, &n_yes, NULL, NULL) == ORE_OK, "marks with-prior failed");
    float m_diff = 0.0f;
    for (int i = 0; i < n; ++i) {
        const float d = fabsf(out_with_prior[i] - out_no_prior[i]);
        if (d > m_diff) m_diff = d;
    }
    printf("  frame_marks: max_diff=%.5f\n", m_diff);
    CHECK(m_diff > 1e-4f, "cfg->prior ignored when frame_marks != NULL");

    free(fmarks); free(q_src); free(q_fddt); free(q_out);
    free(own_src); free(str_src); free(noisy_fddt);
    free(out_no_prior); free(out_with_prior);
    for (int c = 0; c < 3; ++c) {
        free(q_ch[c]); free(own_ch[c]); free(mix_ch[c]);
    }
}

// ---- Test 2: Full-band 1,025-bin RTF prior enrollment, cafe & inverted marks -

static void test_dense_rtf_prior_and_inverted_marks(void) {
    printf("\n=== Test 2: 1,025-bin quiet-learned RTF prior (taper, variance, cafe, inverted marks, mismatch) ===\n");
    const int sr = 16000;
    const int n  = 4 * sr;
    rng_t rng    = { 0xCAFEBABE11223344ULL };

    const float own_d[3] = { 0.0f, 0.52f, -0.38f };
    const float own_g[3] = { 1.0f, 0.71f, 1.03f };

    ore_mics_rtf_prior rtf_clean;
    ore_mics_rtf_prior rtf_jitter;
    ore_mics_rtf_prior_init(&rtf_clean, 3);
    ore_mics_rtf_prior_init(&rtf_jitter, 3);
    CHECK(ore_mics_rtf_prior_is_valid(&rtf_clean, 3) == 0, "empty rtf_prior should be invalid");

    float * src = (float *) calloc((size_t) n, sizeof(float));
    float * ch[3];
    for (int c = 0; c < 3; ++c) ch[c] = (float *) calloc((size_t) n, sizeof(float));
    const float * ptrs[3] = { ch[0], ch[1], ch[2] };

    // Enroll 3 distinct quiet takes
    for (int tk = 0; tk < 3; ++tk) {
        const float sa[2] = { 0.5f + 0.1f * (float) tk, 2.2f };
        const float sb[2] = { 1.7f, 3.5f - 0.1f * (float) tk };
        synth_voice(src, n, sr, 125.0f + 12.0f * (float) tk, sa, sb, 2, &rng);
        for (int c = 0; c < 3; ++c) {
            memset(ch[c], 0, (size_t) n * sizeof(float));
            apply_frac_delay(src, ch[c], n, own_d[c], own_g[c]);
            for (int i = 0; i < n; ++i) ch[c][i] += 0.0003f * rng_g(&rng);
        }
        CHECK(ore_mics_rtf_prior_enroll(&rtf_clean, sr, 3, ptrs, n) == 1, "quiet enroll %d failed", tk);

        // Jittered prior: add significant high-freq variation across takes
        add_hf_jitter(src, ch[1], n, (tk - 1) * 0.65f);
        add_hf_jitter(src, ch[2], n, (1 - tk) * 0.55f);
        CHECK(ore_mics_rtf_prior_enroll(&rtf_jitter, sr, 3, ptrs, n) == 1, "jitter enroll %d failed", tk);
    }

    CHECK(ore_mics_rtf_prior_is_valid(&rtf_clean, 3) == 1, "enrolled rtf_prior invalid");
    CHECK(rtf_clean.takes == 3.0f, "expected 3 takes, got %.1f", rtf_clean.takes);

    // Verify faulty takes (dead mic or flat noise with no pauses) are rejected cleanly
    memset(ch[1], 0, (size_t) n * sizeof(float));
    CHECK(ore_mics_rtf_prior_enroll(&rtf_clean, sr, 3, ptrs, n) == 0, "dead mic should be rejected");
    for (int c = 0; c < 3; ++c) {
        for (int i = 0; i < n; ++i) ch[c][i] = 0.05f * rng_g(&rng);
    }
    CHECK(ore_mics_rtf_prior_enroll(&rtf_clean, sr, 3, ptrs, n) == 0, "flat noise should be rejected");
    CHECK(rtf_clean.takes == 3.0f, "rejected takes must not increment takes");

    // Verify frequency reliability taper (< 1.5 kHz high, > 3 kHz lower) + variance damping
    double lam_lo = 0.0, lam_hi = 0.0, lam_hi_jit = 0.0, var_hi_clean = 0.0, var_hi_jit = 0.0;
    int cnt_lo = 0, cnt_hi = 0;
    for (int f = 15; f <= 160; ++f) { lam_lo += rtf_clean.lambda[f]; ++cnt_lo; }
    for (int f = 384; f <= 896; ++f) {
        lam_hi += rtf_clean.lambda[f];
        lam_hi_jit += rtf_jitter.lambda[f];
        var_hi_clean += rtf_clean.variance[f];
        var_hi_jit += rtf_jitter.variance[f];
        ++cnt_hi;
    }
    lam_lo /= cnt_lo; lam_hi /= cnt_hi; lam_hi_jit /= cnt_hi;
    var_hi_clean /= cnt_hi; var_hi_jit /= cnt_hi;
    printf("  lambda taper: lo(120..1250Hz)=%.3f > hi(3..7kHz)=%.3f | jitter var: %.5f -> %.5f, lam_hi: %.3f -> %.3f\n",
           lam_lo, lam_hi, var_hi_clean, var_hi_jit, lam_hi, lam_hi_jit);
    CHECK(lam_lo > 0.65 && lam_lo > lam_hi * 2.0, "lambda did not taper properly with frequency");
    CHECK(var_hi_jit > var_hi_clean + 0.002 && lam_hi_jit < lam_hi, "inter-take variance did not damp lambda");

    ore_mics_prior compact_proj;
    CHECK(ore_mics_rtf_prior_to_compact(&rtf_clean, &compact_proj) == 1 && ore_mics_prior_is_valid(&compact_proj, 3) == 1,
          "to_compact projection failed");

    // Build tough noisy cafe mixture (owner + loud side talker + 2nd side noise + diffuse)
    float * own_src = (float *) calloc((size_t) n, sizeof(float));
    float * str_src = (float *) calloc((size_t) n, sizeof(float));
    float * own_ch[3], * mix_ch[3];
    for (int c = 0; c < 3; ++c) {
        own_ch[c] = (float *) calloc((size_t) n, sizeof(float));
        mix_ch[c] = (float *) calloc((size_t) n, sizeof(float));
    }
    const float oa[2] = { 0.7f, 2.2f }, ob[2] = { 1.9f, 3.6f };
    const float sa[2] = { 0.0f, 1.4f }, sb[2] = { 1.3f, 3.9f };
    synth_voice(own_src, n, sr, 134.0f, oa, ob, 2, &rng);
    synth_voice(str_src, n, sr, 205.0f, sa, sb, 2, &rng);
    const float str_d[3] = { 0.0f, -1.75f, -3.40f };
    const float str_g[3] = { 1.0f, 1.12f, 0.88f };
    for (int c = 0; c < 3; ++c) {
        apply_frac_delay(own_src, own_ch[c], n, own_d[c], own_g[c]);
        memcpy(mix_ch[c], own_ch[c], (size_t) n * sizeof(float));
        apply_frac_delay(str_src, mix_ch[c], n, str_d[c], str_g[c] * 1.30f);
        for (int i = 0; i < n; ++i) mix_ch[c][i] += 0.010f * rng_g(&rng);
    }

    const int n_fddt = n / 1280;
    float * noisy_fddt = (float *) calloc((size_t) n_fddt * 4u, sizeof(float));
    float * inv_fddt   = (float *) calloc((size_t) n_fddt * 4u, sizeof(float));
    float * good_fddt  = (float *) calloc((size_t) n_fddt * 4u, sizeof(float));
    for (int s = 0; s < n_fddt; ++s) {
        const float t  = ((float) s + 0.5f) * 0.08f;
        const int   on = (t >= 0.7f && t < 1.9f) || (t >= 2.2f && t < 3.6f);
        const float sn = on ? (0.37f + 0.06f * rng_g(&rng)) : (0.34f + 0.07f * rng_g(&rng));
        noisy_fddt[s * 4 + 0] = sn; noisy_fddt[s * 4 + 1] = sn; noisy_fddt[s * 4 + 2] = 0.8f; noisy_fddt[s * 4 + 3] = 1.0f;
        // 100% INVERTED marks: 0.90 on stranger/room, 0.05 on owner!
        const float si = on ? 0.05f : 0.90f;
        inv_fddt[s * 4 + 0]   = si; inv_fddt[s * 4 + 1]   = si; inv_fddt[s * 4 + 2]   = 1.0f; inv_fddt[s * 4 + 3]   = 1.0f;
        const float sg = on ? 0.88f : 0.05f;
        good_fddt[s * 4 + 0]  = sg; good_fddt[s * 4 + 1]  = sg; good_fddt[s * 4 + 2]  = 1.0f; good_fddt[s * 4 + 3]  = on ? 1.0f : 0.0f;
    }

    const float * mptrs[3] = { mix_ch[0], mix_ch[1], mix_ch[2] };
    float * y_base = (float *) calloc((size_t) n, sizeof(float));
    float * y_rtf  = (float *) calloc((size_t) n, sizeof(float));
    int n_b = 0, n_r = 0;

    // (A) Noisy cafe marks
    ore_mics_offline_ex_config ex_base = { sr, 3, 0, 0, NULL, NULL };
    ore_mics_offline_ex_config ex_rtf  = { sr, 3, 0, 0, NULL, &rtf_clean };
    ore_mics_join_offline_ex(&ex_base, mptrs, n, noisy_fddt, n_fddt, NULL, 0, y_base, &n_b, NULL, NULL);
    ore_mics_join_offline_ex(&ex_rtf,  mptrs, n, noisy_fddt, n_fddt, NULL, 0, y_rtf,  &n_r, NULL, NULL);

    const float mic0_sdr = sisdr_db(mix_ch[0], own_ch[0], (int) (0.7f * sr), (int) (3.6f * sr));
    const float base_sdr = sisdr_db(y_base,    own_ch[0], (int) (0.7f * sr), (int) (3.6f * sr));
    const float rtf_sdr  = sisdr_db(y_rtf,     own_ch[0], (int) (0.7f * sr), (int) (3.6f * sr));
    const float base_og  = owner_gain_db(y_base, own_ch[0], (int) (0.7f * sr), (int) (3.6f * sr));
    const float rtf_og   = owner_gain_db(y_rtf,  own_ch[0], (int) (0.7f * sr), (int) (3.6f * sr));
    printf("  Noisy cafe marks: mic0=%.2f dB | base=%.2f dB (own %+.2f dB) | rtf=%.2f dB (own %+.2f dB) | delta=%+.2f dB\n",
           mic0_sdr, base_sdr, base_og, rtf_sdr, rtf_og, rtf_sdr - base_sdr);
    CHECK(rtf_sdr > base_sdr + 1.5f, "dense rtf_prior did not substantially improve noisy-marks SI-SDR");
    CHECK(rtf_og > -2.0f, "dense rtf_prior lost too much owner voice (%+.2f dB)", rtf_og);

    // (B) Completely INVERTED Voice Lock marks -> MPDR rescue!
    ore_mics_join_offline_ex(&ex_base, mptrs, n, inv_fddt, n_fddt, NULL, 0, y_base, &n_b, NULL, NULL);
    ore_mics_join_offline_ex(&ex_rtf,  mptrs, n, inv_fddt, n_fddt, NULL, 0, y_rtf,  &n_r, NULL, NULL);
    const float ibase_sdr = sisdr_db(y_base, own_ch[0], (int) (0.7f * sr), (int) (3.6f * sr));
    const float irtf_sdr  = sisdr_db(y_rtf,  own_ch[0], (int) (0.7f * sr), (int) (3.6f * sr));
    const float ibase_og  = owner_gain_db(y_base, own_ch[0], (int) (0.7f * sr), (int) (3.6f * sr));
    const float irtf_og   = owner_gain_db(y_rtf,  own_ch[0], (int) (0.7f * sr), (int) (3.6f * sr));
    printf("  Inverted marks:   mic0=%.2f dB | base=%.2f dB (own %+.2f dB) | rtf=%.2f dB (own %+.2f dB) | rescue=%+.2f dB\n",
           mic0_sdr, ibase_sdr, ibase_og, irtf_sdr, irtf_og, irtf_sdr - ibase_sdr);
    CHECK(irtf_sdr > ibase_sdr + 6.0f, "dense rtf_prior did not rescue inverted Voice Lock marks");
    CHECK(irtf_sdr > mic0_sdr + 3.0f, "inverted marks rescue did not beat raw mic0");
    CHECK(irtf_og > -2.0f, "inverted marks rescue lost owner voice (%+.2f dB)", irtf_og);

    // (C) Grossly mismatched / reversed-channel prior with GOOD marks -> guard prevents harm!
    ore_mics_rtf_prior rtf_rev = rtf_clean;
    for (int f = 0; f < ORE_MICS_N_BINS; ++f) {
        // Flip signs of delays drastically (far side)
        const float hz = (float) f * (16000.0f / (float) ORE_MICS_FFT_SIZE);
        const float p1 = 2.0f * (float) M_PI * hz * (2.5f / 16000.0f);
        const float p2 = 2.0f * (float) M_PI * hz * (5.0f / 16000.0f);
        rtf_rev.rtf_re[f][1] = cosf(p1); rtf_rev.rtf_im[f][1] = -sinf(p1);
        rtf_rev.rtf_re[f][2] = cosf(p2); rtf_rev.rtf_im[f][2] = -sinf(p2);
    }
    ore_mics_offline_ex_config ex_rev = { sr, 3, 0, 0, NULL, &rtf_rev };
    ore_mics_join_offline_ex(&ex_base, mptrs, n, good_fddt, n_fddt, NULL, 0, y_base, &n_b, NULL, NULL);
    ore_mics_join_offline_ex(&ex_rev,  mptrs, n, good_fddt, n_fddt, NULL, 0, y_rtf,  &n_r, NULL, NULL);
    const float gbase_sdr = sisdr_db(y_base, own_ch[0], (int) (0.7f * sr), (int) (3.6f * sr));
    const float grev_sdr  = sisdr_db(y_rtf,  own_ch[0], (int) (0.7f * sr), (int) (3.6f * sr));
    printf("  Mismatch stress:  good-marks base=%.2f dB | wrong-prior=%.2f dB (diff=%+.2f dB)\n",
           gbase_sdr, grev_sdr, grev_sdr - gbase_sdr);
    CHECK(grev_sdr >= gbase_sdr - 1.5f, "mismatched prior severely degraded clean take (%+.2f dB)", grev_sdr - gbase_sdr);

    free(src); free(own_src); free(str_src);
    free(noisy_fddt); free(inv_fddt); free(good_fddt);
    free(y_base); free(y_rtf);
    for (int c = 0; c < 3; ++c) { free(ch[c]); free(own_ch[c]); free(mix_ch[c]); }
}

// ---- Test 3: Cold-start frame-0 streaming + memory budgets ------------------

static void test_cold_start_streaming(void) {
    printf("\n=== Test 3: Cold-start frame-0 streaming (Mode 1 & Mode 3) + RAM budgets ===\n");
    const int sr = 16000;
    const int n  = 3 * sr;
    rng_t rng    = { 0xABCD0123456789EFULL };

    const float own_d[3] = { 0.0f, 0.45f, -0.30f };
    const float own_g[3] = { 1.0f, 0.75f, 1.02f };

    // Learn dense RTF prior from 2 quiet takes
    ore_mics_rtf_prior rtf;
    ore_mics_rtf_prior_init(&rtf, 3);
    float * tmp_s = (float *) calloc((size_t) n, sizeof(float));
    float * qch[3];
    for (int c = 0; c < 3; ++c) qch[c] = (float *) calloc((size_t) n, sizeof(float));
    const float * qptrs[3] = { qch[0], qch[1], qch[2] };
    for (int tk = 0; tk < 2; ++tk) {
        const float qa[2] = { 0.4f, 1.7f }, qb[2] = { 1.3f, 2.7f };
        synth_voice(tmp_s, n, sr, 130.0f + 10.0f * (float) tk, qa, qb, 2, &rng);
        for (int c = 0; c < 3; ++c) {
            memset(qch[c], 0, (size_t) n * sizeof(float));
            apply_frac_delay(tmp_s, qch[c], n, own_d[c], own_g[c]);
            for (int i = 0; i < n; ++i) qch[c][i] += 0.0003f * rng_g(&rng);
        }
        CHECK(ore_mics_rtf_prior_enroll(&rtf, sr, 3, qptrs, n) == 1, "streaming prior enroll %d failed", tk);
    }

    // Immediate-start noisy take: owner speaks right at t=0.05s with loud side interferer + NO marks!
    float * own_s = (float *) calloc((size_t) n, sizeof(float));
    float * str_s = (float *) calloc((size_t) n, sizeof(float));
    float * own_ch[3], * mix_ch[3];
    for (int c = 0; c < 3; ++c) {
        own_ch[c] = (float *) calloc((size_t) n, sizeof(float));
        mix_ch[c] = (float *) calloc((size_t) n, sizeof(float));
    }
    const float oa[1] = { 0.05f }, ob[1] = { 2.8f };
    const float sa[1] = { 0.00f }, sb[1] = { 2.9f };
    synth_voice(own_s, n, sr, 135.0f, oa, ob, 1, &rng);
    synth_voice(str_s, n, sr, 190.0f, sa, sb, 1, &rng);
    const float str_d[3] = { 0.0f, -2.1f, -4.2f };
    for (int c = 0; c < 3; ++c) {
        apply_frac_delay(own_s, own_ch[c], n, own_d[c], own_g[c]);
        memcpy(mix_ch[c], own_ch[c], (size_t) n * sizeof(float));
        apply_frac_delay(str_s, mix_ch[c], n, str_d[c], 1.10f);
        for (int i = 0; i < n; ++i) mix_ch[c][i] += 0.006f * rng_g(&rng);
    }

    // Mode 1 streaming: cold vs frame-0 RTF prior
    ore_mics_config cfg1 = { sr, 3, 0, NULL };
    ore_mics * m_cold = ore_mics_open(&cfg1);
    ore_mics * m_warm = ore_mics_open(&cfg1);
    CHECK(m_cold && m_warm, "ore_mics_open failed");
    const size_t mem1 = ore_mics_memory_bytes(m_warm);
    printf("  Mode 1 RAM: %zu B (%.2f MB)\n", mem1, (double) mem1 / (1024.0 * 1024.0));
    CHECK(mem1 < 2u * 1024u * 1024u, "Mode 1 memory %zu >= 2 MB", mem1);
    ore_mics_set_rtf_prior(m_warm, &rtf);

    const int cap = n + 4096;
    float * y_cold = (float *) calloc((size_t) cap, sizeof(float));
    float * y_warm = (float *) calloc((size_t) cap, sizeof(float));
    int wc = 0, ww = 0, fc = 0, fw = 0;
    const float * mptrs[3] = { mix_ch[0], mix_ch[1], mix_ch[2] };
    ore_mics_process_planar(m_cold, mptrs, n, y_cold, cap, &wc, NULL, 0, NULL);
    ore_mics_flush(m_cold, y_cold + wc, cap - wc, &fc, NULL, 0, NULL);
    ore_mics_process_planar(m_warm, mptrs, n, y_warm, cap, &ww, NULL, 0, NULL);
    ore_mics_flush(m_warm, y_warm + ww, cap - ww, &fw, NULL, 0, NULL);

    const int lat = ore_mics_latency_samples_16k(m_warm);
    const float m0_early = sisdr_db(mix_ch[0], own_ch[0], 1600, 9600);
    const float s1_cold  = sisdr_db(y_cold + lat, own_ch[0], 1600, 9600);
    const float s1_warm  = sisdr_db(y_warm + lat, own_ch[0], 1600, 9600);
    printf("  Mode 1 frame-0 [0.1..0.6s]: mic0=%.2f dB, cold=%.2f dB, rtf_prior=%.2f dB (%+.2f vs cold)\n",
           m0_early, s1_cold, s1_warm, s1_warm - s1_cold);
    CHECK(s1_warm > s1_cold + 0.5f && s1_warm > m0_early + 0.5f, "Mode 1 frame-0 RTF prior did not help cold-start");

    // Mode 3 live streaming: cold vs frame-0 RTF prior
    ore_mics_live_config cfg3 = { sr, 3, 0, 1000, 0, NULL };
    ore_mics_live * l_cold = ore_mics_live_open(&cfg3);
    ore_mics_live * l_warm = ore_mics_live_open(&cfg3);
    CHECK(l_cold && l_warm, "ore_mics_live_open failed");
    const size_t mem3 = ore_mics_live_memory_bytes(l_warm);
    printf("  Mode 3 RAM: %zu B (%.2f MB)\n", mem3, (double) mem3 / (1024.0 * 1024.0));
    CHECK(mem3 < 5u * 1024u * 1024u, "Mode 3 memory %zu >= 5 MB", mem3);
    ore_mics_live_set_rtf_prior(l_warm, &rtf);

    memset(y_cold, 0, (size_t) cap * sizeof(float));
    memset(y_warm, 0, (size_t) cap * sizeof(float));
    wc = ww = fc = fw = 0;
    ore_mics_live_process_planar(l_cold, mptrs, n, y_cold, cap, &wc, NULL, 0, NULL);
    ore_mics_live_flush(l_cold, y_cold + wc, cap - wc, &fc, NULL, 0, NULL);
    ore_mics_live_process_planar(l_warm, mptrs, n, y_warm, cap, &ww, NULL, 0, NULL);
    ore_mics_live_flush(l_warm, y_warm + ww, cap - ww, &fw, NULL, 0, NULL);

    const float s3_cold = sisdr_db(y_cold + lat, own_ch[0], 1600, 9600);
    const float s3_warm = sisdr_db(y_warm + lat, own_ch[0], 1600, 9600);
    printf("  Mode 3 frame-0 [0.1..0.6s]: mic0=%.2f dB, cold=%.2f dB, rtf_prior=%.2f dB (%+.2f vs cold)\n",
           m0_early, s3_cold, s3_warm, s3_warm - s3_cold);
    CHECK(s3_warm > s3_cold + 0.5f && s3_warm > m0_early + 0.5f, "Mode 3 frame-0 RTF prior did not help cold-start");

    // A microphone that falls silent and comes back leaves the learned aim as good as it was.
    float * y_back = (float *) calloc((size_t) cap, sizeof(float));
    for (int i = sr * 9 / 10; i < sr * 11 / 10; ++i) mix_ch[2][i] = 0.0f;
    ore_mics_live_reset(l_warm, NULL);
    ore_mics_live_set_rtf_prior(l_warm, &rtf);
    int wb = 0, fb = 0;
    ore_mics_live_process_planar(l_warm, mptrs, n, y_back, cap, &wb, NULL, 0, NULL);
    ore_mics_live_flush(l_warm, y_back + wb, cap - wb, &fb, NULL, 0, NULL);
    const float s_same = sisdr_db(y_warm + lat, own_ch[0], sr * 3 / 2, sr * 5 / 2);
    const float s_back = sisdr_db(y_back + lat, own_ch[0], sr * 3 / 2, sr * 5 / 2);
    printf("  Mode 3 after a dropout [1.5..2.5s]: undisturbed=%.2f dB, microphone back=%.2f dB\n", s_same, s_back);
    CHECK(s_back > s_same - 0.3f, "the learned aim was lost when a microphone came back");
    free(y_back);

    ore_mics_close(m_cold); ore_mics_close(m_warm);
    ore_mics_live_close(l_cold); ore_mics_live_close(l_warm);
    free(tmp_s); free(own_s); free(str_s); free(y_cold); free(y_warm);
    for (int c = 0; c < 3; ++c) { free(qch[c]); free(own_ch[c]); free(mix_ch[c]); }
}

// ---- Test 4: 10s Runtime Benchmark on Apple Silicon + API/NaN safety --------

static void test_benchmark_10s_and_safety(void) {
    printf("\n=== Test 4: 10s Apple Silicon runtime benchmark (<30 ms) + API/NaN safety ===\n");
    const int sr = 16000;
    const int n  = 10 * sr;
    rng_t rng    = { 0x13579BDF2468ACE0ULL };

    float * src = (float *) calloc((size_t) n, sizeof(float));
    float * ch[3];
    for (int c = 0; c < 3; ++c) ch[c] = (float *) calloc((size_t) n, sizeof(float));
    const float sa[3] = { 0.8f, 4.0f, 7.0f }, sb[3] = { 3.2f, 6.2f, 9.5f };
    synth_voice(src, n, sr, 130.0f, sa, sb, 3, &rng);
    for (int c = 0; c < 3; ++c) {
        apply_frac_delay(src, ch[c], n, (float) c * 0.3f, 1.0f);
        for (int i = 0; i < n; ++i) ch[c][i] += 0.0005f * rng_g(&rng);
    }
    const float * ptrs[3] = { ch[0], ch[1], ch[2] };

    ore_mics_rtf_prior rtf;
    ore_mics_rtf_prior_init(&rtf, 3);
    CHECK(ore_mics_rtf_prior_enroll(&rtf, sr, 3, ptrs, 4 * sr) == 1, "bench enroll failed");
    for (int c = 0; c < 3; ++c) {
        for (int i = 0; i < n; ++i) ch[c][i] += 0.005f * rng_g(&rng);
    }

    const int n_fddt = n / 1280;
    float * fddt = (float *) calloc((size_t) n_fddt * 4u, sizeof(float));
    for (int s = 0; s < n_fddt; ++s) {
        const float t = ((float) s + 0.5f) * 0.08f;
        const int on  = (t >= 0.8f && t < 3.2f) || (t >= 4.0f && t < 6.2f) || (t >= 7.0f && t < 9.5f);
        fddt[s * 4 + 0] = on ? 0.80f : 0.10f;
        fddt[s * 4 + 1] = on ? 0.80f : 0.10f;
        fddt[s * 4 + 2] = 1.0f;
        fddt[s * 4 + 3] = on ? 1.0f : 0.0f;
    }

    float * out = (float *) calloc((size_t) n, sizeof(float));
    int nout = 0;
    ore_mics_offline_ex_config cfg = { sr, 3, 0, 1, NULL, &rtf };

    // Warmup + best of 3 runs
    ore_mics_join_offline_ex(&cfg, ptrs, n, fddt, n_fddt, NULL, 0, out, &nout, NULL, NULL);
    double best_ms = 1e9;
    for (int r = 0; r < 3; ++r) {
        const double t0 = now_cpu_ms();
        CHECK(ore_mics_join_offline_ex(&cfg, ptrs, n, fddt, n_fddt, NULL, 0, out, &nout, NULL, NULL) == ORE_OK,
              "10s bench failed");
        const double dt = now_cpu_ms() - t0;
        if (dt < best_ms) best_ms = dt;
    }
    printf("  10s 16kHz 3-mic offline_ex (with 1025-bin RTF prior): %.2f ms\n", best_ms);
    CHECK_SPEED(best_ms < 30.0, "10s offline_ex too slow: %.2f ms >= 30 ms", best_ms);

    // Invalid args & NaN/Inf safety
    CHECK(ore_mics_join_offline_ex(NULL, ptrs, n, NULL, 0, NULL, 0, out, &nout, NULL, NULL) == ORE_ERR_INVALID,
          "NULL cfg should fail");
    ch[0][100] = NAN;
    ch[1][200] = INFINITY;
    CHECK(ore_mics_join_offline_ex(&cfg, ptrs, 3 * sr, fddt, (3 * sr) / 1280, NULL, 0, out, &nout, NULL, NULL) == ORE_OK,
          "offline_ex with NaN/Inf failed");
    int finite_ok = 1;
    for (int i = 0; i < nout; ++i) {
        if (!isfinite(out[i])) finite_ok = 0;
    }
    CHECK(finite_ok && nout == 3 * sr, "non-finite offline_ex output on NaN/Inf input");

    free(src); free(fddt); free(out);
    for (int c = 0; c < 3; ++c) free(ch[c]);
}

int main(void) {
    test_dead_code_prior_with_fddt();
    test_dense_rtf_prior_and_inverted_marks();
    test_cold_start_streaming();
    test_benchmark_10s_and_safety();

    printf("\ntest_mics_prior: %d checks, %d failures\n", g_checks, g_failures);
    return g_failures == 0 ? 0 : 1;
}
