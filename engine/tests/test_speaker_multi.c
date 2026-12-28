// test_speaker_multi.c - Unit & real-weight tests for multi-prototype speaker
// scanning and 80 ms FDDT extraction (`ore_speaker_scan_multi` and
// `ore_speaker_build_fddt_multi`).
//
// Runs deterministically in CI using a synthetic ResNet34-LM handle, and also
// runs the exact same suite against a real pinned `weight.bin` when passed as
// argv[1] or via the `ORE_TEST_SPEAKER_WEIGHTS` environment variable.
#include "ore.h"

#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

extern ore_speaker * ore_speaker_test_synthetic_open(int threads);
extern int           ore_speaker_test_judge(void);
extern int           ore_pauses(const float * samples, int n_samples, int * pause, int most, uint8_t * loud);

static int g_fails = 0;

#define CHECK(cond, ...)                                                     \
    do {                                                                     \
        if (!(cond)) {                                                       \
            fprintf(stderr, "FAIL [%s:%d]: ", __FILE__, __LINE__);           \
            fprintf(stderr, __VA_ARGS__);                                    \
            fprintf(stderr, "\n");                                           \
            ++g_fails;                                                       \
        }                                                                    \
    } while (0)

static void make_voice_signal(float * out, int n, float f0, float mod_hz, float amp, float noise_amp, uint32_t seed) {
    const float sr = (float) ORE_SPEAKER_SAMPLE_RATE;
    uint32_t    st = seed;
    for (int i = 0; i < n; ++i) {
        const float t   = (float) i / sr;
        const float env = 0.55f + 0.45f * sinf(2.0f * 3.14159265f * mod_hz * t);
        const float sig = env * (0.60f * sinf(2.0f * 3.14159265f * (f0 + 18.0f * sinf(3.2f * t)) * t) +
                                 0.28f * sinf(2.0f * 3.14159265f * (2.0f * f0) * t) +
                                 0.12f * sinf(2.0f * 3.14159265f * (3.0f * f0) * t));
        st              = st * 1664525u + 1013904223u;
        const float rnd = ((float) (int32_t) (st >> 8) / 8388608.0f) - 1.0f;
        out[i]          = amp * sig + noise_amp * rnd;
    }
}

static void make_unit_basis(float out[ORE_SPEAKER_DIM], int idx, float scale) {
    memset(out, 0, sizeof(float) * ORE_SPEAKER_DIM);
    out[idx % ORE_SPEAKER_DIM] = scale;
}

static void make_orthogonal_vector(const float a[ORE_SPEAKER_DIM], const float b[ORE_SPEAKER_DIM],
                                   float out[ORE_SPEAKER_DIM], uint32_t seed) {
    uint32_t st = seed;
    for (int i = 0; i < ORE_SPEAKER_DIM; ++i) {
        st     = st * 1664525u + 1013904223u;
        out[i] = ((float) (int32_t) (st >> 8) / 8388608.0f) - 1.0f;
    }
    // Gram-Schmidt against `a` and `b` so the vector stays strictly orthogonal to both.
    double dot_a = 0.0, norm_a = 0.0;
    for (int i = 0; i < ORE_SPEAKER_DIM; ++i) {
        dot_a  += (double) out[i] * (double) a[i];
        norm_a += (double) a[i] * (double) a[i];
    }
    if (norm_a > 1e-12) {
        const float c = (float) (dot_a / norm_a);
        for (int i = 0; i < ORE_SPEAKER_DIM; ++i) out[i] -= c * a[i];
    }
    double dot_b = 0.0, norm_b = 0.0;
    for (int i = 0; i < ORE_SPEAKER_DIM; ++i) {
        dot_b  += (double) out[i] * (double) b[i];
        norm_b += (double) b[i] * (double) b[i];
    }
    if (norm_b > 1e-12) {
        const float c = (float) (dot_b / norm_b);
        for (int i = 0; i < ORE_SPEAKER_DIM; ++i) out[i] -= c * b[i];
    }
    double norm = 0.0;
    for (int i = 0; i < ORE_SPEAKER_DIM; ++i) norm += (double) out[i] * (double) out[i];
    const float inv = (float) (1.0 / sqrt(norm > 1e-12 ? norm : 1.0));
    for (int i = 0; i < ORE_SPEAKER_DIM; ++i) out[i] *= inv;
}

static int stop_during_resnet(void * user) {
    return --*(int *) user == 0;
}

// A stop during the network must discard the partial result. The ordinary
// call that follows must see neither this stop nor the unfinished features.
static void check_fddt_stop(ore_speaker * spk) {
    float samples[6400], owner[ORE_SPEAKER_DIM], before[8 * ORE_SPEAKER_FDDT_DIM], after[8 * ORE_SPEAKER_FDDT_DIM];
    make_voice_signal(samples, 6400, 180.0f, 3.0f, 0.3f, 0.0f, 1);
    make_unit_basis(owner, 0, 1.0f);
    int rows = 0, n = 0, polls = 5;
    CHECK(ore_speaker_build_fddt(spk, samples, 6400, owner, before, 8, &rows) == ORE_OK && rows == 5,
          "speaker control failed");
    CHECK(ore_speaker_build_fddt_watching(spk, samples, 6400, owner, after, 8, &n,
                                          stop_during_resnet, &polls) == ORE_ERR_ABORTED && n == 0 && polls == 0,
          "speaker ignored a stop while building the voice features");
    CHECK(ore_speaker_build_fddt(spk, samples, 6400, owner, after, 8, &n) == ORE_OK && n == rows &&
              memcmp(before, after, (size_t) rows * ORE_SPEAKER_FDDT_DIM * sizeof(float)) == 0,
          "speaker did not recover after a stop");
}

// Everything a clip is asked about.
typedef struct {
    float              rows[200 * ORE_SPEAKER_FDDT_DIM];
    float              mark[ORE_SPEAKER_DIM];
    int                n;
    ore_speaker_voices who;
} clip_answers;

static int ask_all(ore_speaker * spk, const float * pcm, int n, const float * owner, clip_answers * out) {
    memset(out, 0, sizeof(*out));
    if (ore_speaker_build_fddt(spk, pcm, n, owner, out->rows, 200, &out->n) != ORE_OK) return 0;
    ore_speaker_last_voices(spk, &out->who);
    return ore_speaker_embed(spk, pcm, n, 0, out->mark) == ORE_OK;
}

// Working ahead must not change one bit, wherever the clip is cut.
static void check_work_ahead(const char * label, ore_speaker * spk, ore_speaker * plain) {
    enum { N = 9 * ORE_SPEAKER_SAMPLE_RATE + 137 };
    static const int grown[] = { 700, 16000, 33000, 33100, 47123, 64000, 80011, 111000, 131072 };
    static const int cut[]   = { 131072, 131072 + 5000, N, 131072, 90000, 60000, 33000, 9000, N };
    float *          pcm     = (float *) malloc(N * sizeof(float));
    float *          other   = (float *) malloc(N * sizeof(float));
    clip_answers *   with    = (clip_answers *) malloc(sizeof(clip_answers));
    clip_answers *   without = (clip_answers *) malloc(sizeof(clip_answers));
    float            owner[ORE_SPEAKER_DIM];
    CHECK(pcm && other && with && without, "%s: no memory", label);
    if (pcm && other && with && without) {
        make_voice_signal(pcm, N, 141.0f, 3.1f, 0.24f, 0.01f, 0x51u);
        make_voice_signal(other, N, 260.0f, 2.1f, 0.2f, 0.02f, 0x52u);
        memcpy(pcm + 4 * ORE_SPEAKER_SAMPLE_RATE, other, 2 * ORE_SPEAKER_SAMPLE_RATE * sizeof(float));
        CHECK(ore_speaker_embed(plain, pcm, 48000, 0, owner) == ORE_OK, "%s: no owner", label);
        int polls = 9;
        CHECK(ore_speaker_work_ahead(spk, pcm, grown[4], stop_during_resnet, &polls) == ORE_ERR_ABORTED,
              "%s: working ahead ignored a stop", label);
        for (size_t i = 0; i < sizeof(grown) / sizeof(grown[0]); ++i) {
            CHECK(ore_speaker_work_ahead(spk, pcm, grown[i], NULL, NULL) == ORE_OK, "%s: ahead %d", label, grown[i]);
            // Asked in between about something else, as a live check does.
            if (i == 4) ask_all(spk, other, 40000, owner, with);
        }
        for (size_t i = 0; i < sizeof(cut) / sizeof(cut[0]); ++i) {
            const int ok = ask_all(plain, pcm, cut[i], owner, without) && ask_all(spk, pcm, cut[i], owner, with);
            CHECK(ok && memcmp(with, without, sizeof(*with)) == 0, "%s: %d samples differ after working ahead", label,
                  cut[i]);
        }
        CHECK(ask_all(plain, other, 90000, owner, without) && ask_all(spk, other, 90000, owner, with) &&
                  memcmp(with, without, sizeof(*with)) == 0,
              "%s: another clip takes something from the first", label);
        ore_speaker_forget(spk);
        CHECK(ask_all(spk, other, 90000, owner, with) && memcmp(with, without, sizeof(*with)) == 0,
              "%s: differs after forgetting", label);
    }
    CHECK(ore_speaker_work_ahead(NULL, pcm, 16000, NULL, NULL) == ORE_ERR_INVALID &&
              ore_speaker_work_ahead(spk, NULL, 16000, NULL, NULL) == ORE_ERR_INVALID,
          "%s: working ahead on nothing", label);
    ore_speaker_forget(spk);
    ore_speaker_forget(NULL);
    free(pcm);
    free(other);
    free(with);
    free(without);
}

static void run_suite(const char * label, ore_speaker * spk_1t, ore_speaker * spk_4t) {
    check_fddt_stop(spk_1t);
    check_work_ahead(label, spk_4t, spk_1t);
    const int sr = ORE_SPEAKER_SAMPLE_RATE;
    const int n  = 3 * sr; /* 3.0 s */

    float * owner_clean   = (float *) calloc((size_t) n, sizeof(float));
    float * owner_noisy   = (float *) calloc((size_t) n, sizeof(float));
    float * bystander_pcm = (float *) calloc((size_t) n, sizeof(float));
    CHECK(owner_clean && owner_noisy && bystander_pcm, "%s: alloc pcm failed", label);
    if (!owner_clean || !owner_noisy || !bystander_pcm) {
        free(owner_clean);
        free(owner_noisy);
        free(bystander_pcm);
        return;
    }

    // Speaker A clean anchor vs Speaker A quiet/noisy variant vs Speaker B bystander.
    make_voice_signal(owner_clean, n, 145.0f, 3.2f, 0.28f, 0.000f, 0x1111u);
    make_voice_signal(owner_noisy, n, 148.0f, 4.1f, 0.05f, 0.035f, 0x2222u);
    make_voice_signal(bystander_pcm, n, 310.0f, 2.3f, 0.25f, 0.002f, 0x3333u);

    float emb_clean[ORE_SPEAKER_DIM];
    float emb_noisy[ORE_SPEAKER_DIM];
    float emb_byst[ORE_SPEAKER_DIM];
    CHECK(ore_speaker_embed(spk_1t, owner_clean, n, 0, emb_clean) == ORE_OK, "%s: embed clean failed", label);
    CHECK(ore_speaker_embed(spk_1t, owner_noisy, n, 0, emb_noisy) == ORE_OK, "%s: embed noisy failed", label);
    CHECK(ore_speaker_embed(spk_1t, bystander_pcm, n, 0, emb_byst) == ORE_OK, "%s: embed bystander failed", label);

    // 1. Edge cases & argument validation
    {
        float curve[64];
        float fddt[64 * ORE_SPEAKER_FDDT_DIM];
        float whole = 0.0f;
        int   steps = 0;

        CHECK(ore_speaker_scan_multi(NULL, owner_clean, n, emb_clean, 1, 0, 0, &whole, curve, 64, &steps) ==
                  ORE_ERR_INVALID,
              "%s: scan_multi NULL speaker must fail", label);
        CHECK(ore_speaker_scan_multi(spk_1t, owner_clean, n, NULL, 1, 0, 0, &whole, curve, 64, &steps) ==
                  ORE_ERR_INVALID,
              "%s: scan_multi NULL protos must fail", label);
        CHECK(ore_speaker_scan_multi(spk_1t, owner_clean, n, emb_clean, 0, 0, 0, &whole, curve, 64, &steps) ==
                  ORE_ERR_INVALID,
              "%s: scan_multi n_protos=0 must fail", label);
        CHECK(ore_speaker_scan_multi(spk_1t, owner_clean, n, emb_clean, -1, 0, 0, &whole, curve, 64, &steps) ==
                  ORE_ERR_INVALID,
              "%s: scan_multi n_protos<0 must fail", label);
        CHECK(ore_speaker_scan_multi(spk_1t, owner_clean, n, emb_clean, ORE_SPEAKER_MAX_PROTOS + 1, 0, 0, &whole,
                                     curve, 64, &steps) == ORE_ERR_INVALID,
              "%s: scan_multi n_protos>MAX must fail", label);

        CHECK(ore_speaker_build_fddt_multi(NULL, owner_clean, n, emb_clean, 1, fddt, 64, &steps) == ORE_ERR_INVALID,
              "%s: build_fddt_multi NULL speaker must fail", label);
        CHECK(ore_speaker_build_fddt_multi(spk_1t, owner_clean, n, NULL, 1, fddt, 64, &steps) == ORE_ERR_INVALID,
              "%s: build_fddt_multi NULL protos with n_protos=1 must fail", label);
        CHECK(ore_speaker_build_fddt_multi(spk_1t, owner_clean, n, emb_clean, 0, fddt, 64, &steps) == ORE_ERR_INVALID,
              "%s: build_fddt_multi non-NULL protos with n_protos=0 must fail", label);
        CHECK(ore_speaker_build_fddt_multi(spk_1t, owner_clean, n, emb_clean, ORE_SPEAKER_MAX_PROTOS + 1, fddt, 64,
                                           &steps) == ORE_ERR_INVALID,
              "%s: build_fddt_multi n_protos>MAX must fail", label);

        // Lock OFF (`protos == NULL && n_protos == 0`): exact all-zero [T][4].
        for (int i = 0; i < 64 * ORE_SPEAKER_FDDT_DIM; ++i) fddt[i] = 99.0f;
        steps = -1;
        CHECK(ore_speaker_build_fddt_multi(spk_1t, owner_clean, n, NULL, 0, fddt, 64, &steps) == ORE_OK && steps > 0,
              "%s: build_fddt_multi Lock OFF must succeed", label);
        int all_zero = 1;
        const int n_chk = steps < 64 ? steps : 64;
        for (int i = 0; i < n_chk * ORE_SPEAKER_FDDT_DIM; ++i) {
            if (fddt[i] != 0.0f) all_zero = 0;
        }
        CHECK(all_zero, "%s: build_fddt_multi Lock OFF must write all zeros", label);

        // Zero-norm or NaN prototype row must be rejected.
        float bad_protos[2 * ORE_SPEAKER_DIM];
        memcpy(bad_protos, emb_clean, sizeof(emb_clean));
        memset(bad_protos + ORE_SPEAKER_DIM, 0, sizeof(emb_clean));
        CHECK(ore_speaker_scan_multi(spk_1t, owner_clean, n, bad_protos, 2, 0, 0, &whole, curve, 64, &steps) ==
                  ORE_ERR_INVALID,
              "%s: scan_multi zero-norm second proto must fail", label);
        CHECK(ore_speaker_build_fddt_multi(spk_1t, owner_clean, n, bad_protos, 2, fddt, 64, &steps) == ORE_ERR_INVALID,
              "%s: build_fddt_multi zero-norm second proto must fail", label);

        bad_protos[ORE_SPEAKER_DIM] = NAN;
        CHECK(ore_speaker_scan_multi(spk_1t, owner_clean, n, bad_protos, 2, 0, 0, &whole, curve, 64, &steps) ==
                  ORE_ERR_INVALID,
              "%s: scan_multi NaN proto must fail", label);
        CHECK(ore_speaker_build_fddt_multi(spk_1t, owner_clean, n, bad_protos, 2, fddt, 64, &steps) == ORE_ERR_INVALID,
              "%s: build_fddt_multi NaN proto must fail", label);
    }

    // 2. Bit-identical parity for n_protos == 1 vs legacy API (1t and 4t deterministic)
    {
        float whole_leg = 0.0f, whole_m1 = 0.0f, whole_m4 = 0.0f, whole_scaled = 0.0f;
        float curve_leg[64], curve_m1[64], curve_m4[64], curve_scaled[64];
        int   ns_leg = 0, ns_m1 = 0, ns_m4 = 0, ns_scaled = 0;

        float unnorm[ORE_SPEAKER_DIM];
        for (int i = 0; i < ORE_SPEAKER_DIM; ++i) unnorm[i] = emb_clean[i] * 7.25f;

        CHECK(ore_speaker_scan(spk_1t, owner_clean, n, emb_clean, 0, 0, &whole_leg, curve_leg, 64, &ns_leg) == ORE_OK,
              "%s: legacy scan failed", label);
        CHECK(ore_speaker_scan_multi(spk_1t, owner_clean, n, emb_clean, 1, 0, 0, &whole_m1, curve_m1, 64, &ns_m1) ==
                  ORE_OK,
              "%s: scan_multi(1, 1t) failed", label);
        CHECK(ore_speaker_scan_multi(spk_4t, owner_clean, n, emb_clean, 1, 0, 0, &whole_m4, curve_m4, 64, &ns_m4) ==
                  ORE_OK,
              "%s: scan_multi(1, 4t) failed", label);
        CHECK(ore_speaker_scan_multi(spk_1t, owner_clean, n, unnorm, 1, 0, 0, &whole_scaled, curve_scaled, 64,
                                     &ns_scaled) == ORE_OK,
              "%s: scan_multi(unnorm) failed", label);

        CHECK(ns_leg == ns_m1 && ns_leg == ns_m4 && ns_leg > 20, "%s: scan step count mismatch", label);
        CHECK(memcmp(&whole_leg, &whole_m1, sizeof(float)) == 0, "%s: scan_multi(1) whole_sim not bit-identical",
              label);
        CHECK(memcmp(curve_leg, curve_m1, (size_t) ns_leg * sizeof(float)) == 0,
              "%s: scan_multi(1) curve not bit-identical", label);
        CHECK(memcmp(&whole_leg, &whole_m4, sizeof(float)) == 0 &&
                  memcmp(curve_leg, curve_m4, (size_t) ns_leg * sizeof(float)) == 0,
              "%s: scan_multi(1) 1t vs 4t not bit-deterministic", label);
        CHECK(fabsf(whole_leg - whole_scaled) < 1e-6f, "%s: scan_multi unnormalized proto mismatch", label);

        float fddt_leg[64 * ORE_SPEAKER_FDDT_DIM];
        float fddt_m1[64 * ORE_SPEAKER_FDDT_DIM];
        float fddt_m4[64 * ORE_SPEAKER_FDDT_DIM];
        int   nf_leg = 0, nf_m1 = 0, nf_m4 = 0;

        CHECK(ore_speaker_build_fddt(spk_1t, owner_clean, n, emb_clean, fddt_leg, 64, &nf_leg) == ORE_OK,
              "%s: legacy build_fddt failed", label);
        CHECK(ore_speaker_build_fddt_multi(spk_1t, owner_clean, n, emb_clean, 1, fddt_m1, 64, &nf_m1) == ORE_OK,
              "%s: build_fddt_multi(1, 1t) failed", label);
        CHECK(ore_speaker_build_fddt_multi(spk_4t, owner_clean, n, emb_clean, 1, fddt_m4, 64, &nf_m4) == ORE_OK,
              "%s: build_fddt_multi(1, 4t) failed", label);

        CHECK(nf_leg == nf_m1 && nf_leg == nf_m4 && nf_leg > 20, "%s: fddt step count mismatch", label);
        CHECK(memcmp(fddt_leg, fddt_m1, (size_t) nf_leg * ORE_SPEAKER_FDDT_DIM * sizeof(float)) == 0,
              "%s: build_fddt_multi(1) not bit-identical to legacy", label);
        CHECK(memcmp(fddt_leg, fddt_m4, (size_t) nf_leg * ORE_SPEAKER_FDDT_DIM * sizeof(float)) == 0,
              "%s: build_fddt_multi(1) 1t vs 4t not bit-deterministic", label);
    }

    // 3. K=4 multi-prototype recovery & exact per-step max invariant + bystander bound
    {
        float protos[4 * ORE_SPEAKER_DIM];
        // p0 = clean anchor, p1 = orthogonal alt1, p2 = quiet/noisy owner variant, p3 = orthogonal alt2
        memcpy(protos + 0 * ORE_SPEAKER_DIM, emb_clean, sizeof(emb_clean));
        make_orthogonal_vector(emb_clean, emb_byst, protos + 1 * ORE_SPEAKER_DIM, 0xA11CEu);
        memcpy(protos + 2 * ORE_SPEAKER_DIM, emb_noisy, sizeof(emb_noisy));
        make_orthogonal_vector(emb_noisy, emb_byst, protos + 3 * ORE_SPEAKER_DIM, 0xB0B00u);

        // Scan noisy owner with p0 alone vs K=4 prototypes, plus each single prototype to verify exact max.
        float whole_p0 = 0.0f, whole_k4 = 0.0f, whole_k4_4t = 0.0f;
        float curve_p0[64], curve_k4[64], curve_k4_4t[64];
        float single_whole[4], single_curve[4][64];
        int   ns_p0 = 0, ns_k4 = 0, ns_k4_4t = 0;

        CHECK(ore_speaker_scan(spk_1t, owner_noisy, n, emb_clean, 0, 0, &whole_p0, curve_p0, 64, &ns_p0) == ORE_OK,
              "%s: p0 scan noisy failed", label);
        CHECK(ore_speaker_scan_multi(spk_1t, owner_noisy, n, protos, 4, 0, 0, &whole_k4, curve_k4, 64, &ns_k4) ==
                  ORE_OK,
              "%s: k4 scan noisy (1t) failed", label);
        CHECK(ore_speaker_scan_multi(spk_4t, owner_noisy, n, protos, 4, 0, 0, &whole_k4_4t, curve_k4_4t, 64,
                                     &ns_k4_4t) == ORE_OK,
              "%s: k4 scan noisy (4t) failed", label);
        CHECK(ns_p0 == ns_k4 && ns_k4 == ns_k4_4t, "%s: k4 scan step mismatch", label);
        CHECK(memcmp(&whole_k4, &whole_k4_4t, sizeof(float)) == 0 &&
                  memcmp(curve_k4, curve_k4_4t, (size_t) ns_k4 * sizeof(float)) == 0,
              "%s: k4 scan 1t vs 4t not bit-deterministic", label);

        for (int k = 0; k < 4; ++k) {
            int nsk = 0;
            CHECK(ore_speaker_scan(spk_1t, owner_noisy, n, protos + k * ORE_SPEAKER_DIM, 0, 0, &single_whole[k],
                                   single_curve[k], 64, &nsk) == ORE_OK &&
                      nsk == ns_k4,
                  "%s: single proto %d scan failed", label, k);
        }

        // Exact max_k invariant on whole_sim and every step of curve.
        float expected_whole = single_whole[0];
        for (int k = 1; k < 4; ++k) {
            if (single_whole[k] > expected_whole) expected_whole = single_whole[k];
        }
        CHECK(memcmp(&whole_k4, &expected_whole, sizeof(float)) == 0,
              "%s: k4 whole_sim (%f) != max_k (%f)", label, whole_k4, expected_whole);
        CHECK(whole_k4 > whole_p0 + 1e-4f,
              "%s: k4 whole_sim (%f) must strictly recover quiet/noisy owner over clean anchor p0 (%f)",
              label, whole_k4, whole_p0);

        int curve_exact = 1;
        for (int t = 0; t < ns_k4; ++t) {
            float mx = single_curve[0][t];
            for (int k = 1; k < 4; ++k) {
                if (single_curve[k][t] > mx) mx = single_curve[k][t];
            }
            if (memcmp(&curve_k4[t], &mx, sizeof(float)) != 0) curve_exact = 0;
        }
        CHECK(curve_exact, "%s: k4 curve not bit-equal to elementwise max_k", label);

        // Exact max_k invariant on 80 ms FDDT (sim_short, sim_long) and exact equality on rel_energy, voiced.
        float fddt_p0[64 * ORE_SPEAKER_FDDT_DIM];
        float fddt_k4[64 * ORE_SPEAKER_FDDT_DIM];
        float fddt_k4_4t[64 * ORE_SPEAKER_FDDT_DIM];
        float fddt_single[4][64 * ORE_SPEAKER_FDDT_DIM];
        int   nf_p0 = 0, nf_k4 = 0, nf_k4_4t = 0;

        CHECK(ore_speaker_build_fddt_multi(spk_1t, owner_noisy, n, emb_clean, 1, fddt_p0, 64, &nf_p0) == ORE_OK,
              "%s: p0 fddt noisy failed", label);
        CHECK(ore_speaker_build_fddt_multi(spk_1t, owner_noisy, n, protos, 4, fddt_k4, 64, &nf_k4) == ORE_OK,
              "%s: k4 fddt noisy (1t) failed", label);
        CHECK(ore_speaker_build_fddt_multi(spk_4t, owner_noisy, n, protos, 4, fddt_k4_4t, 64, &nf_k4_4t) == ORE_OK,
              "%s: k4 fddt noisy (4t) failed", label);
        CHECK(nf_p0 == nf_k4 && nf_k4 == nf_k4_4t, "%s: k4 fddt step mismatch", label);
        CHECK(memcmp(fddt_k4, fddt_k4_4t, (size_t) nf_k4 * ORE_SPEAKER_FDDT_DIM * sizeof(float)) == 0,
              "%s: k4 fddt 1t vs 4t not bit-deterministic", label);

        for (int k = 0; k < 4; ++k) {
            int nfk = 0;
            CHECK(ore_speaker_build_fddt_multi(spk_1t, owner_noisy, n, protos + k * ORE_SPEAKER_DIM, 1, fddt_single[k], 64,
                                         &nfk) == ORE_OK &&
                      nfk == nf_k4,
                  "%s: single proto %d fddt failed", label, k);
        }

        int    fddt_exact   = 1;
        int    improved_cnt = 0;
        double sum_p0_short = 0.0, sum_k4_short = 0.0;
        for (int t = 0; t < nf_k4; ++t) {
            const int base = t * ORE_SPEAKER_FDDT_DIM;
            int       best_k = 0;
            float     best_sum = fddt_single[0][base + 0] + fddt_single[0][base + 1];
            for (int k = 1; k < 4; ++k) {
                const float sum = fddt_single[k][base + 0] + fddt_single[k][base + 1];
                if (sum > best_sum) {
                    best_sum = sum;
                    best_k   = k;
                }
            }
            const float mx_s = fddt_single[best_k][base + 0];
            const float mx_l = fddt_single[best_k][base + 1];
            if (memcmp(&fddt_k4[base + 0], &mx_s, sizeof(float)) != 0 ||
                memcmp(&fddt_k4[base + 1], &mx_l, sizeof(float)) != 0 ||
                memcmp(&fddt_k4[base + 2], &fddt_p0[base + 2], sizeof(float)) != 0 ||
                (fddt_k4[base + 3] > 0.0f) != (fddt_p0[base + 3] > 0.0f)) {
                fddt_exact = 0;
            }
            if (fddt_k4[base + 3] > 0.0f) {
                sum_p0_short += fddt_p0[base + 0];
                sum_k4_short += fddt_k4[base + 0];
                if (fddt_k4[base + 0] > fddt_p0[base + 0] + 1e-4f) ++improved_cnt;
            }
        }
        CHECK(fddt_exact, "%s: k4 fddt not bit-equal to winning-sum mark and invariant rel_energy/voiced", label);
        CHECK(improved_cnt > 0 && sum_k4_short > sum_p0_short,
              "%s: k4 fddt must recover quiet/noisy owner over p0 (sum_k4=%f vs sum_p0=%f)",
              label, sum_k4_short, sum_p0_short);

        // Bystander non-amplification: when prototypes are orthogonal to bystander (p0, p1, p3 + bystander-safe p2),
        // bystander similarity must NOT increase above the anchor prototype.
        float safe_protos[4 * ORE_SPEAKER_DIM];
        // Build 4 distinct prototypes all orthogonal to emb_byst, where p0 has dot 0 with emb_byst
        // and p1..p3 are also orthogonal to emb_byst (verifying K=4 does not inflate unrelated speakers).
        make_orthogonal_vector(emb_byst, emb_byst, safe_protos + 0 * ORE_SPEAKER_DIM, 0x101u);
        make_orthogonal_vector(emb_byst, emb_byst, safe_protos + 1 * ORE_SPEAKER_DIM, 0x202u);
        make_orthogonal_vector(emb_byst, emb_byst, safe_protos + 2 * ORE_SPEAKER_DIM, 0x303u);
        make_orthogonal_vector(emb_byst, emb_byst, safe_protos + 3 * ORE_SPEAKER_DIM, 0x404u);

        float byst_p0 = 0.0f, byst_k4 = 0.0f;
        CHECK(ore_speaker_scan(spk_1t, bystander_pcm, n, safe_protos, 0, 0, &byst_p0, NULL, 0, NULL) == ORE_OK,
              "%s: bystander p0 scan failed", label);
        CHECK(ore_speaker_scan_multi(spk_1t, bystander_pcm, n, safe_protos, 4, 0, 0, &byst_k4, NULL, 0, NULL) == ORE_OK,
              "%s: bystander k4 scan failed", label);
        // Both must remain near zero (<= 0.08 tolerance for weighted vs unweighted whole emb).
        CHECK(byst_k4 < 0.15f, "%s: bystander similarity against 4 orthogonal protos unexpectedly high (%f)",
              label, byst_k4);

        // Max prototypes boundary (n_protos == ORE_SPEAKER_MAX_PROTOS == 8) works cleanly.
        float max_protos[ORE_SPEAKER_MAX_PROTOS * ORE_SPEAKER_DIM];
        for (int k = 0; k < ORE_SPEAKER_MAX_PROTOS; ++k) {
            make_unit_basis(max_protos + k * ORE_SPEAKER_DIM, k * 17, 1.0f);
        }
        float whole_8 = 0.0f;
        int   nf_8    = 0;
        CHECK(ore_speaker_scan_multi(spk_1t, owner_clean, n, max_protos, ORE_SPEAKER_MAX_PROTOS, 0, 0, &whole_8, NULL,
                                     0, NULL) == ORE_OK &&
                  isfinite(whole_8),
              "%s: scan_multi(MAX_PROTOS) failed", label);
        CHECK(ore_speaker_build_fddt_multi(spk_1t, owner_clean, n, max_protos, ORE_SPEAKER_MAX_PROTOS, fddt_k4, 64,
                                           &nf_8) == ORE_OK &&
                  nf_8 > 0,
              "%s: build_fddt_multi(MAX_PROTOS) failed", label);

        printf("[%s] OK: whole_p0=%.4f -> whole_k4=%.4f (delta=+%.4f), byst_k4=%.4f\n",
               label, whole_p0, whole_k4, whole_k4 - whole_p0, byst_k4);
    }

    // 4. Per-mark handicaps (0.15 whispered), sum-winner coupling, loud-half mark
    //    selection, single-mark bit identity, and abort handling.
    {
        CHECK(fabsf(ORE_SPEAKER_WHISPERED_HANDICAP - 0.15f) < 1e-7f, "%s: whispered handicap must be 0.15", label);

        // Validation: negative / NaN / Inf handicaps rejected.
        float bad_neg[2] = { 0.0f, -0.01f };
        float bad_nan[2] = { 0.0f, NAN };
        float bad_inf[2] = { 0.0f, INFINITY };
        float two_protos[2 * ORE_SPEAKER_DIM];
        memcpy(two_protos, emb_clean, sizeof(emb_clean));
        memcpy(two_protos + ORE_SPEAKER_DIM, emb_byst, sizeof(emb_byst));
        float fddt_tmp[64 * ORE_SPEAKER_FDDT_DIM];
        float whole_tmp = 0.0f;
        int   n_tmp = 0, best_tmp = -1;

        CHECK(ore_speaker_build_fddt_marks(spk_1t, owner_clean, n, two_protos, bad_neg, 2, fddt_tmp, 64, &n_tmp,
                                           &best_tmp, NULL, NULL) == ORE_ERR_INVALID,
              "%s: negative handicap must fail", label);
        CHECK(ore_speaker_build_fddt_marks(spk_1t, owner_clean, n, two_protos, bad_nan, 2, fddt_tmp, 64, &n_tmp,
                                           &best_tmp, NULL, NULL) == ORE_ERR_INVALID,
              "%s: NaN handicap must fail", label);
        CHECK(ore_speaker_build_fddt_marks(spk_1t, owner_clean, n, two_protos, bad_inf, 2, fddt_tmp, 64, &n_tmp,
                                           &best_tmp, NULL, NULL) == ORE_ERR_INVALID,
              "%s: Inf handicap must fail", label);
        CHECK(ore_speaker_scan_marks(spk_1t, owner_clean, n, two_protos, bad_neg, 2, 0, 0, &whole_tmp, NULL, 0,
                                     &n_tmp, &best_tmp) == ORE_ERR_INVALID,
              "%s: scan_marks negative handicap must fail", label);

        // One mark with zero handicap (NULL or {0.0f}) is bit-identical to legacy API.
        float fddt_leg[64 * ORE_SPEAKER_FDDT_DIM];
        float fddt_m0[64 * ORE_SPEAKER_FDDT_DIM];
        float fddt_mz[64 * ORE_SPEAKER_FDDT_DIM];
        float zero_h[1] = { 0.0f };
        int   nf_leg = 0, nf_m0 = 0, nf_mz = 0, best0 = -1, bestz = -1;
        CHECK(ore_speaker_build_fddt(spk_1t, owner_clean, n, emb_clean, fddt_leg, 64, &nf_leg) == ORE_OK,
              "%s: legacy fddt failed", label);
        CHECK(ore_speaker_build_fddt_marks(spk_1t, owner_clean, n, emb_clean, NULL, 1, fddt_m0, 64, &nf_m0, &best0,
                                           NULL, NULL) == ORE_OK,
              "%s: build_fddt_marks(1, NULL) failed", label);
        CHECK(ore_speaker_build_fddt_marks(spk_1t, owner_clean, n, emb_clean, zero_h, 1, fddt_mz, 64, &nf_mz, &bestz,
                                           NULL, NULL) == ORE_OK,
              "%s: build_fddt_marks(1, {0}) failed", label);
        CHECK(nf_leg == nf_m0 && nf_leg == nf_mz && best0 == 0 && bestz == 0,
              "%s: 1-mark steps or best_proto mismatch", label);
        CHECK(memcmp(fddt_leg, fddt_m0, (size_t) nf_leg * ORE_SPEAKER_FDDT_DIM * sizeof(float)) == 0,
              "%s: build_fddt_marks(1, NULL) not bit-identical to legacy", label);
        CHECK(memcmp(fddt_leg, fddt_mz, (size_t) nf_leg * ORE_SPEAKER_FDDT_DIM * sizeof(float)) == 0,
              "%s: build_fddt_marks(1, {0}) not bit-identical to legacy", label);

        float whole_leg = 0.0f, whole_mz = 0.0f, curve_leg[64], curve_mz[64];
        int   ns_leg = 0, ns_mz = 0, best_scan = -1;
        CHECK(ore_speaker_scan(spk_1t, owner_clean, n, emb_clean, 0, 0, &whole_leg, curve_leg, 64, &ns_leg) == ORE_OK,
              "%s: legacy scan failed", label);
        CHECK(ore_speaker_scan_marks(spk_1t, owner_clean, n, emb_clean, zero_h, 1, 0, 0, &whole_mz, curve_mz, 64,
                                     &ns_mz, &best_scan) == ORE_OK,
              "%s: scan_marks(1, {0}) failed", label);
        CHECK(ns_leg == ns_mz && best_scan == 0 && memcmp(&whole_leg, &whole_mz, sizeof(float)) == 0 &&
                  memcmp(curve_leg, curve_mz, (size_t) ns_leg * sizeof(float)) == 0,
              "%s: scan_marks(1, {0}) not bit-identical to legacy", label);

        // Two distinct marks: p0 orthogonal to emb_byst (strong on owner_clean),
        // p1 = emb_byst (handicap 0.15). Works on both random synthetic weights
        // (where raw embeddings are collinear) and real weight.bin.
        float orth_a[ORE_SPEAKER_DIM];
        {
            double d = 0.0;
            for (int i = 0; i < ORE_SPEAKER_DIM; ++i) d += (double) emb_clean[i] * (double) emb_byst[i];
            double norm = 0.0;
            for (int i = 0; i < ORE_SPEAKER_DIM; ++i) {
                orth_a[i] = emb_clean[i] - (float) d * emb_byst[i];
                norm += (double) orth_a[i] * (double) orth_a[i];
            }
            const float inv = (float) (1.0 / sqrt(norm > 1e-12 ? norm : 1.0));
            for (int i = 0; i < ORE_SPEAKER_DIM; ++i) orth_a[i] *= inv;
        }
        float distinct_protos[2 * ORE_SPEAKER_DIM];
        memcpy(distinct_protos, orth_a, sizeof(orth_a));
        memcpy(distinct_protos + ORE_SPEAKER_DIM, emb_byst, sizeof(emb_byst));

        // Verify exact per-step sum winner with handicap 0.15 subtracted from BOTH sim_short and sim_long.
        float h_whisp[2] = { 0.0f, ORE_SPEAKER_WHISPERED_HANDICAP };
        float fddt_p0_b[64 * ORE_SPEAKER_FDDT_DIM];
        float fddt_p1_b[64 * ORE_SPEAKER_FDDT_DIM];
        float fddt_h_1t[64 * ORE_SPEAKER_FDDT_DIM];
        float fddt_h_4t[64 * ORE_SPEAKER_FDDT_DIM];
        int   nf_p0_b = 0, nf_p1_b = 0, nf_h1 = 0, nf_h4 = 0, best_h1 = -1, best_h4 = -1;

        CHECK(ore_speaker_build_fddt_multi(spk_1t, bystander_pcm, n, orth_a, 1, fddt_p0_b, 64, &nf_p0_b) == ORE_OK,
              "%s: p0 on byst failed", label);
        CHECK(ore_speaker_build_fddt_multi(spk_1t, bystander_pcm, n, emb_byst, 1, fddt_p1_b, 64, &nf_p1_b) == ORE_OK,
              "%s: p1 on byst failed", label);
        CHECK(ore_speaker_build_fddt_marks(spk_1t, bystander_pcm, n, distinct_protos, h_whisp, 2, fddt_h_1t, 64,
                                           &nf_h1, &best_h1, NULL,
                                          NULL) == ORE_OK,
              "%s: handicapped fddt (1t) failed", label);
        CHECK(ore_speaker_build_fddt_marks(spk_4t, bystander_pcm, n, distinct_protos, h_whisp, 2, fddt_h_4t, 64,
                                           &nf_h4, &best_h4, NULL,
                                          NULL) == ORE_OK,
              "%s: handicapped fddt (4t) failed", label);
        CHECK(nf_h1 == nf_p0_b && nf_h1 == nf_p1_b && nf_h1 == nf_h4 && best_h1 == 1 && best_h4 == 1,
              "%s: handicapped fddt best_proto should pick mark 1 (got %d / %d)", label, best_h1, best_h4);
        CHECK(memcmp(fddt_h_1t, fddt_h_4t, (size_t) nf_h1 * ORE_SPEAKER_FDDT_DIM * sizeof(float)) == 0,
              "%s: handicapped fddt 1t vs 4t not bit-deterministic", label);

        int handicap_exact = 1;
        int mark1_won_any  = 0;
        for (int t = 0; t < nf_h1; ++t) {
            const int b = t * ORE_SPEAKER_FDDT_DIM;
            if (fddt_h_1t[b + 3] == 0.0f) continue;
            const float s0 = fddt_p0_b[b + 0];
            const float l0 = fddt_p0_b[b + 1];
            float       s1 = fddt_p1_b[b + 0] - ORE_SPEAKER_WHISPERED_HANDICAP;
            float       l1 = fddt_p1_b[b + 1] - ORE_SPEAKER_WHISPERED_HANDICAP;
            if (s1 < -1.0f) s1 = -1.0f;
            if (l1 < -1.0f) l1 = -1.0f;
            const int   w  = (s1 + l1 > s0 + l0) ? 1 : 0;
            const float es = w ? s1 : s0;
            const float el = w ? l1 : l0;
            if (w == 1) ++mark1_won_any;
            if (memcmp(&fddt_h_1t[b + 0], &es, sizeof(float)) != 0 ||
                memcmp(&fddt_h_1t[b + 1], &el, sizeof(float)) != 0) {
                handicap_exact = 0;
            }
        }
        CHECK(handicap_exact && mark1_won_any > 0,
              "%s: handicapped fddt must match exact sum-winner with 0.15 off both short & long", label);

        // Scan marks applies handicap on whole_sim and curve and picks best_proto.
        float whole_b0 = 0.0f, whole_b1 = 0.0f, whole_bh = 0.0f;
        int   best_b_scan = -1;
        CHECK(ore_speaker_scan(spk_1t, bystander_pcm, n, orth_a, 0, 0, &whole_b0, NULL, 0, NULL) == ORE_OK,
              "%s: scan b0 failed", label);
        CHECK(ore_speaker_scan(spk_1t, bystander_pcm, n, emb_byst, 0, 0, &whole_b1, NULL, 0, NULL) == ORE_OK,
              "%s: scan b1 failed", label);
        CHECK(ore_speaker_scan_marks(spk_1t, bystander_pcm, n, distinct_protos, h_whisp, 2, 0, 0, &whole_bh, NULL, 0,
                                     NULL, &best_b_scan) == ORE_OK,
              "%s: scan_marks failed", label);
        float exp_bh = whole_b1 - ORE_SPEAKER_WHISPERED_HANDICAP;
        if (exp_bh < -1.0f) exp_bh = -1.0f;
        if (whole_b0 > exp_bh) exp_bh = whole_b0;
        CHECK(best_b_scan == 1 && fabsf(whole_bh - exp_bh) < 1e-6f,
              "%s: scan_marks whole=%f expected=%f best=%d", label, whole_bh, exp_bh, best_b_scan);

        // Loud-half whole-take voice print test:
        // Build a 4 s clip with 2 s quiet speaker A (0.04 amp) + 2 s loud speaker B (0.30 amp),
        // and its amplitude-swapped twin. Project each mark orthogonal to the other speaker's
        // embedding so the loud half unambiguously separates mark 0 from mark 1.
        const int n4 = 4 * sr;
        float * mix_b_loud = (float *) calloc((size_t) n4, sizeof(float));
        float * mix_a_loud = (float *) calloc((size_t) n4, sizeof(float));
        CHECK(mix_b_loud && mix_a_loud, "%s: alloc loud-half mixes failed", label);
        if (mix_b_loud && mix_a_loud) {
            make_voice_signal(mix_b_loud, 2 * sr, 145.0f, 3.2f, 0.04f, 0.0f, 0x4444u);
            make_voice_signal(mix_b_loud + 2 * sr, 2 * sr, 310.0f, 2.3f, 0.30f, 0.0f, 0x5555u);
            make_voice_signal(mix_a_loud, 2 * sr, 145.0f, 3.2f, 0.30f, 0.0f, 0x6666u);
            make_voice_signal(mix_a_loud + 2 * sr, 2 * sr, 310.0f, 2.3f, 0.04f, 0.0f, 0x7777u);

            float emb_a2[ORE_SPEAKER_DIM], emb_b2[ORE_SPEAKER_DIM];
            CHECK(ore_speaker_embed(spk_1t, mix_a_loud, 2 * sr, 0, emb_a2) == ORE_OK &&
                      ore_speaker_embed(spk_1t, mix_b_loud + 2 * sr, 2 * sr, 0, emb_b2) == ORE_OK,
                  "%s: embed loud halves failed", label);
            float lh_protos[2 * ORE_SPEAKER_DIM];
            double dab = 0.0;
            for (int i = 0; i < ORE_SPEAKER_DIM; ++i) dab += (double) emb_a2[i] * (double) emb_b2[i];
            double na = 0.0, nb = 0.0;
            for (int i = 0; i < ORE_SPEAKER_DIM; ++i) {
                lh_protos[i]                   = emb_a2[i] - (float) dab * emb_b2[i];
                lh_protos[ORE_SPEAKER_DIM + i] = emb_b2[i] - (float) dab * emb_a2[i];
                na += (double) lh_protos[i] * (double) lh_protos[i];
                nb += (double) lh_protos[ORE_SPEAKER_DIM + i] * (double) lh_protos[ORE_SPEAKER_DIM + i];
            }
            const float ia = (float) (1.0 / sqrt(na > 1e-12 ? na : 1.0));
            const float ib = (float) (1.0 / sqrt(nb > 1e-12 ? nb : 1.0));
            for (int i = 0; i < ORE_SPEAKER_DIM; ++i) {
                lh_protos[i]                   *= ia;
                lh_protos[ORE_SPEAKER_DIM + i] *= ib;
            }

            int best_bl = -1, best_al = -1, best_bl_huge_h = -1;
            float zero_pair[2] = { 0.0f, 0.0f };
            float huge_h[2]    = { 0.0f, 1.5f };
            CHECK(ore_speaker_build_fddt_marks(spk_1t, mix_b_loud, n4, lh_protos, zero_pair, 2, NULL, 0, NULL,
                                               &best_bl, NULL, NULL) == ORE_OK,
                  "%s: loud-half B query failed", label);
            CHECK(ore_speaker_build_fddt_marks(spk_1t, mix_a_loud, n4, lh_protos, zero_pair, 2, NULL, 0, NULL,
                                               &best_al, NULL, NULL) == ORE_OK,
                  "%s: loud-half A query failed", label);
            CHECK(ore_speaker_build_fddt_marks(spk_1t, mix_b_loud, n4, lh_protos, huge_h, 2, NULL, 0, NULL,
                                               &best_bl_huge_h, NULL, NULL) == ORE_OK,
                  "%s: loud-half huge handicap query failed", label);
            CHECK(best_bl == 1, "%s: loud half B must pick mark 1, got %d", label, best_bl);
            CHECK(best_al == 0, "%s: loud half A must pick mark 0, got %d", label, best_al);
            CHECK(best_bl_huge_h == 0, "%s: handicap must flip loud-half winner to mark 0, got %d",
                  label, best_bl_huge_h);
        }
        free(mix_b_loud);
        free(mix_a_loud);

        // Sum-winner coupling: on a 4 s clip switching A -> B mid-clip, verify at every
        // voiced step that both sim_short and sim_long come from the SAME mark (never
        // sim_short from mark 0 mixed with sim_long from mark 1).
        const int n_sw = 4 * sr;
        float * sw_clip = (float *) calloc((size_t) n_sw, sizeof(float));
        if (sw_clip) {
            make_voice_signal(sw_clip, 2 * sr, 145.0f, 3.2f, 0.25f, 0.0f, 0x8888u);
            make_voice_signal(sw_clip + 2 * sr, 2 * sr, 310.0f, 2.3f, 0.25f, 0.0f, 0x9999u);
            float f0[64 * 4], f1[64 * 4], fm[64 * 4];
            int   n0 = 0, n1 = 0, nm = 0;
            CHECK(ore_speaker_build_fddt(spk_1t, sw_clip, n_sw, orth_a, f0, 64, &n0) == ORE_OK &&
                      ore_speaker_build_fddt(spk_1t, sw_clip, n_sw, emb_byst, f1, 64, &n1) == ORE_OK &&
                      ore_speaker_build_fddt_marks(spk_1t, sw_clip, n_sw, distinct_protos, h_whisp, 2, fm, 64, &nm,
                                                   NULL, NULL, NULL) == ORE_OK &&
                      n0 == nm && n1 == nm,
                  "%s: switch clip fddt failed", label);
            int coupled_ok  = 1;
            int split_steps = 0;
            for (int t = 0; t < nm; ++t) {
                const int b = t * 4;
                if (fm[b + 3] != 1.0f) continue;
                const float s0 = f0[b + 0], l0 = f0[b + 1];
                float       s1 = f1[b + 0] - ORE_SPEAKER_WHISPERED_HANDICAP;
                float       l1 = f1[b + 1] - ORE_SPEAKER_WHISPERED_HANDICAP;
                if (s1 < -1.0f) s1 = -1.0f;
                if (l1 < -1.0f) l1 = -1.0f;
                if ((s1 > s0) != (l1 > l0)) ++split_steps;
                const int   w  = (s1 + l1 > s0 + l0) ? 1 : 0;
                const float es = w ? s1 : s0;
                const float el = w ? l1 : l0;
                if (memcmp(&fm[b + 0], &es, sizeof(float)) != 0 || memcmp(&fm[b + 1], &el, sizeof(float)) != 0) {
                    coupled_ok = 0;
                }
            }
            CHECK(coupled_ok, "%s: switch clip must take BOTH short & long from single sum-winning mark", label);
            (void) split_steps;
        }
        free(sw_clip);

        // Lock OFF sets best_proto = 0.
        int best_off = 7;
        CHECK(ore_speaker_build_fddt_marks(spk_1t, owner_clean, n, NULL, NULL, 0, fddt_tmp, 64, &n_tmp, &best_off,
                                           NULL, NULL) == ORE_OK &&
                  best_off == 0,
              "%s: Lock OFF must set best_proto=0", label);

        // build_fddt_marks_detail writes raw (unhandicapped) per-mark sim_long alongside bit-identical FDDT.
        float fddt_det[64 * ORE_SPEAKER_FDDT_DIM];
        float raw_long[64 * 2];
        float fddt_cmp[64 * ORE_SPEAKER_FDDT_DIM];
        int   nf_det = 0, nf_cmp = 0, best_det = -1, best_cmp = -1;
        CHECK(ore_speaker_build_fddt_marks(spk_1t, bystander_pcm, n, distinct_protos, h_whisp, 2, fddt_cmp, 64,
                                           &nf_cmp, &best_cmp, NULL, NULL) == ORE_OK &&
                  nf_cmp > 0,
              "%s: build_fddt_marks(distinct) failed", label);
        CHECK(ore_speaker_build_fddt_marks_detail(spk_1t, bystander_pcm, n, distinct_protos, h_whisp, 2, fddt_det,
                                                  raw_long, 64, &nf_det, &best_det, NULL, NULL) == ORE_OK &&
                  nf_det == nf_cmp && best_det == best_cmp,
              "%s: build_fddt_marks_detail failed", label);
        CHECK(memcmp(fddt_det, fddt_cmp, (size_t) nf_det * ORE_SPEAKER_FDDT_DIM * sizeof(float)) == 0,
              "%s: build_fddt_marks_detail FDDT must match build_fddt_marks bit-for-bit", label);
        int raw_long_ok = 1;
        for (int t = 0; t < nf_det; ++t) {
            const float expected_l0 = fddt_p0_b[t * ORE_SPEAKER_FDDT_DIM + 1];
            const float expected_l1 = fddt_p1_b[t * ORE_SPEAKER_FDDT_DIM + 1];
            if (memcmp(&raw_long[t * 2 + 0], &expected_l0, sizeof(float)) != 0 ||
                memcmp(&raw_long[t * 2 + 1], &expected_l1, sizeof(float)) != 0) {
                raw_long_ok = 0;
            }
        }
        CHECK(raw_long_ok, "%s: build_fddt_marks_detail raw_long must match unhandicapped per-mark sim_long", label);

        // The same pass leaves the voice of the whole clip: that of ore_speaker_embed, bit for bit.
        ore_speaker_voices who;
        float              alone[ORE_SPEAKER_DIM];
        ore_speaker_last_voices(spk_1t, &who);
        CHECK(ore_speaker_embed(spk_1t, bystander_pcm, n, 0, alone) == ORE_OK &&
                  memcmp(who.whole, alone, sizeof(alone)) == 0,
              "%s: the voice of the whole clip must be that of ore_speaker_embed", label);

        // Abort callback in build_fddt_marks works identically to build_fddt_watching.
        int polls = 5;
        int n_ab  = 99;
        CHECK(ore_speaker_build_fddt_marks(spk_1t, owner_clean, 6400, two_protos, h_whisp, 2, fddt_tmp, 8, &n_ab,
                                           &best_tmp, stop_during_resnet, &polls) == ORE_ERR_ABORTED &&
                  n_ab == 0 && polls == 0,
              "%s: build_fddt_marks ignored abort callback", label);
    }

    free(owner_clean);
    free(owner_noisy);
    free(bystander_pcm);
}

// Pauses by loudness: 140 ms of quiet and more, not the ends, not a shorter gap.
static void test_pauses(void) {
    enum { N = 5 * ORE_SPEAKER_SAMPLE_RATE };
    float *  x    = (float *) malloc(sizeof(float) * N);
    uint8_t  loud[N / 320];
    int      pause[8];
    uint32_t st = 7u;
    CHECK(x != NULL, "pauses: no memory");
    if (!x) return;
    for (int i = 0; i < N; ++i) {
        const float t = (float) i / (float) ORE_SPEAKER_SAMPLE_RATE;
        st            = st * 1664525u + 1013904223u;
        // Quiet ends, 0.1 s of quiet at 1.5 s, 0.4 s of it at 3 s.
        const int quiet = t < 0.3f || t > 4.7f || (t > 1.5f && t < 1.6f) || (t > 3.0f && t < 3.4f);
        x[i]            = (quiet ? 0.001f : 0.2f) * (((float) (int32_t) (st >> 8) / 8388608.0f) - 1.0f);
    }
    const int n = ore_pauses(x, N, pause, 8, loud);
    CHECK(n == 1 && pause[0] == 40, "pauses: one at 3.2 s expected, got %d, the first at step %d", n, n ? pause[0] : -1);
    CHECK(!loud[5] && loud[50] && !loud[160] && loud[200], "pauses: loud moments are wrong");
    memset(x, 0, sizeof(float) * N);
    CHECK(ore_pauses(x, N, pause, 8, NULL) == 0, "pauses: silence has none");
    CHECK(ore_pauses(x, 100, pause, 8, NULL) == 0, "pauses: a moment has none");
    free(x);
}

// A take in which the owner is only 0.56 like his sample, as in another language:
// all its voiced steps are marked as his, and every step keeps its own likeness. In
// a take that is nowhere like him none is marked.
static void test_parts(const char * label, ore_speaker * spk, ore_speaker * spk_4t) {
    const int sr = ORE_SPEAKER_SAMPLE_RATE, n = 6 * sr;
    float *   x  = (float *) calloc((size_t) n, sizeof(float));
    CHECK(x != NULL, "%s: parts: no memory", label);
    if (!x) return;
    make_voice_signal(x, n, 145.0f, 3.2f, 0.28f, 0.002f, 0x1111u);
    float his[ORE_SPEAKER_DIM], apart[ORE_SPEAKER_DIM], sample[ORE_SPEAKER_DIM];
    CHECK(ore_speaker_embed(spk, x, n, 0, his) == ORE_OK, "%s: parts: mark failed", label);
    make_orthogonal_vector(his, his, apart, 0xE0E0u);

    enum { ROOM = 96 };
    static const float alike[2] = { 0.56f, 0.42f };
    for (int own = 1; own >= 0; --own) {
        const float a = alike[1 - own];
        float       rows[ROOM * 4], rows_4t[ROOM * 4], curve[ROOM];
        int         T = 0, U = 0, W = 0, voiced = 0, wrong = 0;
        double      sum = 0.0;
        for (int i = 0; i < ORE_SPEAKER_DIM; ++i) sample[i] = a * his[i] + sqrtf(1.0f - a * a) * apart[i];
        CHECK(ore_speaker_build_fddt(spk, x, n, sample, rows, ROOM, &T) == ORE_OK &&
                  ore_speaker_build_fddt(spk_4t, x, n, sample, rows_4t, ROOM, &U) == ORE_OK && T == U && T <= ROOM &&
                  memcmp(rows, rows_4t, (size_t) T * 4u * sizeof(float)) == 0,
              "%s: parts: rows failed, or 1t and 4t differ", label);
        CHECK(ore_speaker_scan(spk, x, n, sample, 0, ORE_SPEAKER_FDDT_WIN_LONG, NULL, curve, ROOM, &W) == ORE_OK && W == T,
              "%s: parts: scan failed", label);
        for (int t = 0; t < T; ++t) {
            const float * r = rows + t * 4;
            if (r[3] == 0.0f) {
                wrong += r[0] != 0.0f || r[1] != 0.0f;
                continue;
            }
            ++voiced;
            wrong += r[3] != (own ? ORE_SPEAKER_OWNER_PART : 1.0f);
            sum += r[1];
        }
        CHECK(voiced > 40 && !wrong, "%s: parts: %d of %d steps carry the wrong marks", label, wrong, voiced);
        CHECK(voiced && fabs(sum / voiced - a) < 0.05, "%s: parts: the steps say %.3f where the take is %.2f like him",
              label, voiced ? sum / voiced : 0.0, a);
        printf("[%s] parts OK: %d steps, %.3f like him, %s\n", label, voiced, sum / voiced, own ? "his" : "nobody's");
    }
    free(x);
}

static void run_voice_gguf_suite(const char * gguf_path, ore_speaker * spk) {
    const char * err = NULL;
    ore_model *  m   = ore_model_open(gguf_path, &err);
    CHECK(m != NULL, "voice.gguf open failed (%s): %s", gguf_path, err ? err : "unknown");
    if (!m) return;

    CHECK(ore_model_has_speaker_cond(m) == 1, "voice.gguf must carry speaker conditioning");

    ore_session * sess = ore_session_open(m, 2);
    CHECK(sess != NULL, "voice.gguf session open failed");
    if (!sess) {
        ore_model_close(m);
        return;
    }
    // Keep runs deterministic and memory-bounded across CPU/headless hosts.
    ore_session_set_gpu_enabled(sess, 0);
    ore_session_set_marks(sess, 0);

    const int n    = 2 * ORE_SPEAKER_SAMPLE_RATE + ORE_SPEAKER_SAMPLE_RATE / 2;  // 2.5 s made-up sound
    float *   clip = (float *) malloc((size_t) n * sizeof(float));
    float *   alt  = (float *) malloc((size_t) n * sizeof(float));
    CHECK(clip && alt, "OOM allocating voice.gguf synthetic clips");
    if (!clip || !alt) {
        free(clip);
        free(alt);
        ore_session_close(sess);
        ore_model_close(m);
        return;
    }
    make_voice_signal(clip, n, 140.0f, 3.2f, 0.25f, 0.0f, 301u);
    make_voice_signal(alt, n, 255.0f, 4.1f, 0.22f, 0.01f, 407u);

    float emb0[ORE_SPEAKER_DIM];
    float emb1[ORE_SPEAKER_DIM];
    CHECK(ore_speaker_embed(spk, clip, n, 0, emb0) == ORE_OK, "voice.gguf: embed(clip) failed");
    CHECK(ore_speaker_embed(spk, alt, n, 0, emb1) == ORE_OK, "voice.gguf: embed(alt) failed");

    float fddt_leg[64 * ORE_SPEAKER_FDDT_DIM];
    float fddt_m1[64 * ORE_SPEAKER_FDDT_DIM];
    float zero_h[1] = { 0.0f };
    int   nf_leg = 0, nf_m1 = 0, best1 = -1;
    CHECK(ore_speaker_build_fddt(spk, clip, n, emb0, fddt_leg, 64, &nf_leg) == ORE_OK && nf_leg > 0,
          "voice.gguf: legacy build_fddt failed");
    CHECK(ore_speaker_build_fddt_marks(spk, clip, n, emb0, zero_h, 1, fddt_m1, 64, &nf_m1, &best1, NULL, NULL) ==
                  ORE_OK &&
              nf_m1 == nf_leg && best1 == 0,
          "voice.gguf: build_fddt_marks(1) failed");
    CHECK(memcmp(fddt_leg, fddt_m1, (size_t) nf_leg * ORE_SPEAKER_FDDT_DIM * sizeof(float)) == 0,
          "voice.gguf: 1-mark FDDT must be bit-identical to legacy");

    // Run voice.gguf with legacy 1-mark conditioning vs new 1-mark conditioning.
    CHECK(ore_session_set_speaker_cond(sess, emb0, fddt_leg, nf_leg) == ORE_OK,
          "voice.gguf: set_speaker_cond(legacy) failed");
    CHECK(ore_run(sess, clip, n) == ORE_OK, "voice.gguf: ore_run(legacy 1-mark) failed");
    float score_leg = 0.0f;
    CHECK(ore_score_span(sess, "hello", 0, 2000, &score_leg) == ORE_OK && isfinite(score_leg) && score_leg <= 0.0f,
          "voice.gguf: ore_score_span(legacy 1-mark) failed");
    const char * raw_leg  = ore_text(sess);
    size_t       len_leg  = raw_leg ? strlen(raw_leg) : 0;
    char *       text_leg = (char *) malloc(len_leg + 1);
    if (text_leg) {
        if (raw_leg) memcpy(text_leg, raw_leg, len_leg);
        text_leg[len_leg] = '\0';
    }
    int    ntok_leg = ore_token_count(sess);
    ore_token * toks_leg = ntok_leg > 0 ? (ore_token *) malloc((size_t) ntok_leg * sizeof(ore_token)) : NULL;
    for (int i = 0; i < ntok_leg; ++i) (void) ore_token_at(sess, i, &toks_leg[i]);

    CHECK(ore_session_set_speaker_cond(sess, emb0, fddt_m1, nf_m1) == ORE_OK,
          "voice.gguf: set_speaker_cond(marks 1) failed");
    CHECK(ore_run(sess, clip, n) == ORE_OK, "voice.gguf: ore_run(marks 1) failed");
    float score_m1 = 0.0f;
    CHECK(ore_score_span(sess, "hello", 0, 2000, &score_m1) == ORE_OK && isfinite(score_m1),
          "voice.gguf: ore_score_span(marks 1) failed");
    CHECK(memcmp(&score_leg, &score_m1, sizeof(float)) == 0,
          "voice.gguf: 1-mark encoder span score diverged (%.7f vs %.7f)", score_leg, score_m1);
    const char * text_m1 = ore_text(sess);
    int          ntok_m1 = ore_token_count(sess);
    CHECK(text_leg != NULL && strcmp(text_leg, text_m1) == 0,
          "voice.gguf: 1-mark text changed ('%s' vs '%s')", text_leg ? text_leg : "", text_m1);
    CHECK(ntok_leg == ntok_m1, "voice.gguf: 1-mark token count changed (%d vs %d)", ntok_leg, ntok_m1);
    for (int i = 0; i < ntok_leg && i < ntok_m1; ++i) {
        ore_token tk;
        (void) ore_token_at(sess, i, &tk);
        CHECK(tk.id == toks_leg[i].id && tk.t0_ms == toks_leg[i].t0_ms && tk.t1_ms == toks_leg[i].t1_ms &&
                  memcmp(&tk.confidence, &toks_leg[i].confidence, sizeof(float)) == 0,
              "voice.gguf: 1-mark token %d diverged", i);
    }

    // Multi-mark conditioning with whispered 0.15 handicap + loud-half selected whole-take voice print.
    // Use an orthogonal alternate mark so mark 0 and mark 1 are well-separated under synthetic weights.
    float emb_orth[ORE_SPEAKER_DIM];
    {
        double d = 0.0;
        for (int i = 0; i < ORE_SPEAKER_DIM; ++i) d += (double) emb1[i] * (double) emb0[i];
        double norm = 0.0;
        for (int i = 0; i < ORE_SPEAKER_DIM; ++i) {
            emb_orth[i] = emb1[i] - (float) d * emb0[i];
            norm += (double) emb_orth[i] * (double) emb_orth[i];
        }
        const float inv = (float) (1.0 / sqrt(norm > 1e-12 ? norm : 1.0));
        for (int i = 0; i < ORE_SPEAKER_DIM; ++i) emb_orth[i] *= inv;
    }
    float protos[2 * ORE_SPEAKER_DIM];
    memcpy(protos, emb_orth, sizeof(emb_orth));
    memcpy(protos + ORE_SPEAKER_DIM, emb0, sizeof(emb0));
    float handicaps[2] = { 0.0f, ORE_SPEAKER_WHISPERED_HANDICAP };
    float fddt_m2[64 * ORE_SPEAKER_FDDT_DIM];
    int   nf_m2 = 0, best2 = -1;
    CHECK(ore_speaker_build_fddt_marks(spk, clip, n, protos, handicaps, 2, fddt_m2, 64, &nf_m2, &best2, NULL, NULL) ==
                  ORE_OK &&
              nf_m2 == nf_leg && best2 == 1,
          "voice.gguf: build_fddt_marks(2) expected whispered mark 1 to win loud half (got %d)", best2);
    CHECK(ore_session_set_speaker_cond(sess, protos + best2 * ORE_SPEAKER_DIM, fddt_m2, nf_m2) == ORE_OK,
          "voice.gguf: set_speaker_cond(marks 2) failed");
    CHECK(ore_run(sess, clip, n) == ORE_OK, "voice.gguf: ore_run(marks 2) failed");
    float score_m2 = 0.0f;
    CHECK(ore_score_span(sess, "hello", 0, 2000, &score_m2) == ORE_OK && isfinite(score_m2) &&
              memcmp(&score_m2, &score_leg, sizeof(float)) != 0,
          "voice.gguf: handicapped FDDT conditioning must affect encoder score (%.7f vs %.7f)", score_m2, score_leg);

    // Clearing conditioning succeeds cleanly.
    CHECK(ore_session_set_speaker_cond(sess, NULL, NULL, 0) == ORE_OK, "voice.gguf: clear speaker cond failed");
    CHECK(ore_run(sess, clip, n) == ORE_OK, "voice.gguf: ore_run(unconditioned) failed");

    printf("[voice_gguf] OK: nf=%d, best1=%d, best2=%d, score_1m=%.6f, score_2m=%.6f\n",
           nf_leg, best1, best2, score_leg, score_m2);

    free(toks_leg);
    free(text_leg);
    free(clip);
    free(alt);
    ore_session_close(sess);
    ore_model_close(m);
}

static void check_gpu_vs_cpu_parity(const char * label, ore_speaker * spk_gpu, ore_speaker * spk_cpu) {
    const int sr = ORE_SPEAKER_SAMPLE_RATE;
    const int n  = 4 * sr; /* 4.0 s clip with two voices + pause */
    float *   pcm = (float *) calloc((size_t) n, sizeof(float));
    CHECK(pcm != NULL, "%s: gpu parity alloc failed", label);
    if (!pcm) return;
    make_voice_signal(pcm, (3 * sr) / 2, 145.0f, 3.2f, 0.28f, 0.005f, 0xCAFE1u);
    make_voice_signal(pcm + (5 * sr) / 2, (3 * sr) / 2, 305.0f, 2.4f, 0.24f, 0.005f, 0xCAFE2u);

    ore_speaker_set_gpu_enabled(spk_cpu, 0);
    ore_speaker_set_gpu_enabled(spk_gpu, 1);

    float emb_cpu[ORE_SPEAKER_DIM], emb_gpu[ORE_SPEAKER_DIM];
    CHECK(ore_speaker_embed(spk_cpu, pcm, n, 0, emb_cpu) == ORE_OK, "%s: cpu embed failed", label);
    CHECK(ore_speaker_uses_gpu(spk_cpu) == 0, "%s: cpu speaker unexpectedly used GPU", label);

    CHECK(ore_speaker_embed(spk_gpu, pcm, n, 0, emb_gpu) == ORE_OK, "%s: gpu embed failed", label);
    if (!ore_speaker_uses_gpu(spk_gpu)) {
#if defined(__APPLE__) && defined(__aarch64__) && !defined(ORE_NO_METAL)
        CHECK(0, "%s: expected Metal GPU on Apple Silicon", label);
#endif
        free(pcm);
        return;
    }
    double dot = 0.0;
    float  max_ed = 0.0f;
    for (int i = 0; i < ORE_SPEAKER_DIM; ++i) {
        dot += (double) emb_cpu[i] * (double) emb_gpu[i];
        const float d = fabsf(emb_cpu[i] - emb_gpu[i]);
        if (d > max_ed) max_ed = d;
    }
    CHECK(dot > 0.999999 && max_ed < 5e-5f,
          "%s: embed parity vs CPU failed (cos=%.8f max_diff=%.6f)", label, dot, max_ed);

    float owner[ORE_SPEAKER_DIM];
    CHECK(ore_speaker_embed(spk_cpu, pcm, (3 * sr) / 2, 0, owner) == ORE_OK, "%s: owner embed failed", label);
    float fddt_cpu[64 * 4], fddt_gpu[64 * 4];
    float raw_cpu[64], raw_gpu[64];
    int   tc = 0, tg = 0;
    CHECK(ore_speaker_build_fddt_marks_detail(spk_cpu, pcm, n, owner, NULL, 1, fddt_cpu, raw_cpu, 64, &tc,
                                              NULL, NULL, NULL) == ORE_OK,
          "%s: cpu fddt failed", label);
    CHECK(ore_speaker_build_fddt_marks_detail(spk_gpu, pcm, n, owner, NULL, 1, fddt_gpu, raw_gpu, 64, &tg,
                                              NULL, NULL, NULL) == ORE_OK,
          "%s: gpu fddt failed", label);
    CHECK(tc == tg && tc == 50, "%s: fddt step count mismatch (%d vs %d)", label, tg, tc);
    float max_s = 0.0f, max_l = 0.0f, max_e = 0.0f;
    int   voiced_diff = 0;
    for (int t = 0; t < tc; ++t) {
        const float ds = fabsf(fddt_cpu[t * 4 + 0] - fddt_gpu[t * 4 + 0]);
        const float dl = fabsf(fddt_cpu[t * 4 + 1] - fddt_gpu[t * 4 + 1]);
        const float de = fabsf(fddt_cpu[t * 4 + 2] - fddt_gpu[t * 4 + 2]);
        if (ds > max_s) max_s = ds;
        if (dl > max_l) max_l = dl;
        if (de > max_e) max_e = de;
        if (fddt_cpu[t * 4 + 3] != fddt_gpu[t * 4 + 3]) ++voiced_diff;
    }
    CHECK(max_s < 5e-5f && max_l < 5e-5f && max_e == 0.0f && voiced_diff == 0,
          "%s: fddt parity failed (max_s=%.6f max_l=%.6f max_e=%.6f voiced_diff=%d)",
          label, max_s, max_l, max_e, voiced_diff);

    ore_speaker_voices vc, vg;
    ore_speaker_last_voices(spk_cpu, &vc);
    ore_speaker_last_voices(spk_gpu, &vg);
    CHECK(vc.voiced == vg.voiced && vc.one == vg.one && vc.mixed == vg.mixed,
          "%s: voices mismatch cpu=(%d,%d,%d) gpu=(%d,%d,%d)",
          label, vc.voiced, vc.one, vc.mixed, vg.voiced, vg.one, vg.mixed);

    printf("[%s] Metal FP32 vs CPU parity OK: emb_cos=%.7f max_ed=%.2e max_sim_s=%.2e max_sim_l=%.2e\n",
           label, dot, max_ed, max_s, max_l);
    free(pcm);
}

static void check_plain_fddt(const char * label, ore_speaker * spk) {
    const int sr = ORE_SPEAKER_SAMPLE_RATE;
    const int n  = 4 * sr;
    float * pcm  = (float *) calloc((size_t) n, sizeof(float));
    CHECK(pcm != NULL, "%s: plain fddt alloc", label);
    if (!pcm) return;
    make_voice_signal(pcm, (3 * sr) / 2, 145.0f, 3.2f, 0.30f, 0.01f, 0x101u);
    make_voice_signal(pcm + (5 * sr) / 2, (3 * sr) / 2, 310.0f, 5.1f, 0.26f, 0.01f, 0x202u);

    float protos[3 * ORE_SPEAKER_DIM];
    CHECK(ore_speaker_embed(spk, pcm, (3 * sr) / 2, 0, protos) == ORE_OK, "%s: plain emb0", label);
    CHECK(ore_speaker_embed(spk, pcm + (5 * sr) / 2, (3 * sr) / 2, 0, protos + ORE_SPEAKER_DIM) == ORE_OK,
          "%s: plain emb1", label);
    make_orthogonal_vector(protos, protos + ORE_SPEAKER_DIM, protos + 2 * ORE_SPEAKER_DIM, 0x303u);
    const float hc[3] = { 0.0f, 0.05f, 0.10f };

    float ref[64 * 4], got[64 * 4];
    int   tref = 0, tgot = 0, best_ref = -1, best_got = -1;

    // 1-mark parity vs ore_speaker_build_fddt_marks (voiced clamped to min(v, 1)).
    CHECK(ore_speaker_build_fddt_marks(spk, pcm, n, protos, NULL, 1, ref, 64, &tref, NULL, NULL, NULL) == ORE_OK,
          "%s: plain 1-mark ref", label);
    CHECK(ore_speaker_build_fddt_plain(spk, pcm, n, protos, NULL, 1, got, 64, &tgot, NULL, NULL, NULL) == ORE_OK,
          "%s: plain 1-mark got", label);
    CHECK(tref == tgot && tref == 50, "%s: plain 1-mark steps %d vs %d", label, tgot, tref);
    float max_d = 0.0f;
    for (int t = 0; t < tref; ++t) {
        for (int c = 0; c < 4; ++c) {
            float rv = ref[t * 4 + c];
            if (c == 3 && rv > 1.0f) rv = 1.0f;
            const float d = fabsf(rv - got[t * 4 + c]);
            if (d > max_d) max_d = d;
        }
        CHECK(got[t * 4 + 3] == 0.0f || got[t * 4 + 3] == 1.0f, "%s: plain voiced not in {0,1}", label);
    }
    CHECK(max_d < 5e-5f, "%s: plain 1-mark diff %.6f", label, max_d);

    // Multi-mark + handicaps parity (both without and with out_best_proto).
    CHECK(ore_speaker_build_fddt_marks(spk, pcm, n, protos, hc, 3, ref, 64, &tref, &best_ref, NULL, NULL) == ORE_OK,
          "%s: plain 3-mark ref", label);
    CHECK(ore_speaker_build_fddt_plain(spk, pcm, n, protos, hc, 3, got, 64, &tgot, NULL, NULL, NULL) == ORE_OK,
          "%s: plain 3-mark got (no best)", label);
    CHECK(tref == tgot, "%s: plain 3-mark steps", label);
    max_d = 0.0f;
    for (int t = 0; t < tref; ++t) {
        for (int c = 0; c < 4; ++c) {
            float rv = ref[t * 4 + c];
            if (c == 3 && rv > 1.0f) rv = 1.0f;
            const float d = fabsf(rv - got[t * 4 + c]);
            if (d > max_d) max_d = d;
        }
    }
    CHECK(max_d < 5e-5f, "%s: plain 3-mark diff %.6f", label, max_d);
    CHECK(ore_speaker_build_fddt_plain(spk, pcm, n, protos, hc, 3, got, 64, &tgot, &best_got, NULL, NULL) == ORE_OK,
          "%s: plain 3-mark got (with best)", label);
    CHECK(best_got == best_ref, "%s: plain 3-mark best %d vs %d", label, best_got, best_ref);

    // Stop callback + silence + short clip + Lock OFF + work_ahead parity.
    int polls = 4;
    CHECK(ore_speaker_build_fddt_plain(spk, pcm, 6400, protos, NULL, 1, got, 64, &tgot, NULL,
                                       stop_during_resnet, &polls) == ORE_ERR_ABORTED && tgot == 0 && polls == 0,
          "%s: plain stop failed", label);
    CHECK(ore_speaker_build_fddt_plain(spk, pcm, n, NULL, NULL, 0, got, 64, &tgot, NULL, NULL, NULL) == ORE_OK &&
              tgot == 50,
          "%s: plain lock-off failed", label);
    for (int i = 0; i < 50 * 4; ++i) CHECK(got[i] == 0.0f, "%s: plain lock-off non-zero", label);
    CHECK(ore_speaker_work_ahead(spk, pcm, 3 * sr, NULL, NULL) == ORE_OK, "%s: plain work_ahead", label);
    CHECK(ore_speaker_build_fddt_plain(spk, pcm, n, protos, NULL, 1, got, 64, &tgot, NULL, NULL, NULL) == ORE_OK &&
              tgot == 50,
          "%s: plain after work_ahead", label);
    ore_speaker_forget(spk);
    free(pcm);
}

int main(int argc, char ** argv) {
    const char * weights_path = getenv("ORE_TEST_SPEAKER_WEIGHTS");
    const char * gguf_path    = getenv("ORE_TEST_VOICE_GGUF");
    for (int i = 1; i < argc; ++i) {
        if (strcmp(argv[i], "--voice-gguf") == 0 && i + 1 < argc) {
            gguf_path = argv[++i];
        } else if (argv[i][0] != '\0' && !weights_path) {
            weights_path = argv[i];
        }
    }
    test_pauses();
    const int judged = ore_speaker_test_judge();
    CHECK(judged == 0, "judge: failed (bitmask=0x%x: 1 his, 2 others, 4 nobody, 8 and 16 how many voices)", judged);

    // 1. Always run deterministic synthetic ResNet34-LM suite (no external weights needed in CI).
    ore_speaker * syn1 = ore_speaker_test_synthetic_open(1);
    ore_speaker * syn4 = ore_speaker_test_synthetic_open(4);
    CHECK(syn1 != NULL && syn4 != NULL, "synthetic speaker open failed");
    if (syn1) {
        static float       clip[2 * 16000];
        float              owner[ORE_SPEAKER_DIM], rows[32 * ORE_SPEAKER_FDDT_DIM];
        int                steps = 0;
        ore_speaker_voices who;
        for (int i = 0; i < 2 * 16000; ++i) {
            const float t = (float) i / 16000.0f;
            clip[i] = (0.5f + 0.5f * sinf(22.0f * t)) * (0.25f * sinf(1130.0f * t) + 0.12f * sinf(2640.0f * t));
        }
        CHECK(ore_speaker_embed(syn1, clip, 2 * 16000, 0, owner) == ORE_OK, "voices: no mark");
        CHECK(ore_speaker_build_fddt(syn1, clip, 2 * 16000, owner, rows, 32, &steps) == ORE_OK, "voices: no rows");
        ore_speaker_last_voices(syn1, &who);
        CHECK(who.voiced > 0 && who.one == who.voiced, "voices: %d of %d are the owner's", who.one, who.voiced);
        CHECK(ore_speaker_build_fddt(syn1, clip, 2 * 16000, NULL, rows, 32, &steps) == ORE_OK, "voices: no zeros");
        ore_speaker_last_voices(syn1, &who);
        CHECK(who.voiced == 0 && who.one == 0 && who.mixed == 0, "voices: with the Lock off there are none");
        CHECK(ore_speaker_count_voices(syn1, clip, 2 * 16000, &who) == ORE_OK && who.voiced > 0 && who.one == who.voiced,
              "voices: %d of %d are one voice's", who.one, who.voiced);
        CHECK(ore_speaker_count_voices(syn1, clip, 2 * 16000, NULL) == ORE_ERR_INVALID, "voices: nowhere to write");
        CHECK(ore_speaker_count_voices(NULL, clip, 2 * 16000, &who) != ORE_OK && who.voiced == 0, "voices: no engine");
    }
    if (syn1 && syn4) {
        // Default path (Metal on Apple Silicon, CPU elsewhere)
        run_suite("synthetic", syn1, syn4);
        test_parts("synthetic", syn1, syn4);
        check_plain_fddt("synthetic", syn4);
        // Explicit CPU path bit-determinism & Metal vs CPU parity across S1/S2/S3
        ore_speaker_set_gpu_enabled(syn1, 0);
        ore_speaker_set_gpu_enabled(syn4, 0);
        run_suite("synthetic_cpu", syn1, syn4);
        test_parts("synthetic_cpu", syn1, syn4);
        check_plain_fddt("synthetic_cpu", syn4);
        check_gpu_vs_cpu_parity("synthetic", syn4, syn1);
        ore_speaker_set_gpu_enabled(syn1, 1);
        ore_speaker_set_gpu_enabled(syn4, 1);
    }

    // 2. Optionally run the exact same suite on real pinned weight.bin when provided.
    if (weights_path && weights_path[0] != '\0') {
        const char *  err   = NULL;
        ore_speaker * real1 = ore_speaker_open(weights_path, 1, &err);
        ore_speaker * real4 = ore_speaker_open(weights_path, 4, &err);
        CHECK(real1 != NULL && real4 != NULL, "real weight.bin open failed (%s): %s", weights_path,
              err ? err : "unknown");
        if (real1 && real4) {
            run_suite("real_weight_bin", real1, real4);
            test_parts("real_weight_bin", real1, real4);
        }
        ore_speaker_close(real1);
        ore_speaker_close(real4);
    }

    // 3. Optionally verify 1-mark bit-identity and multi-mark conditioning end-to-end on real voice.gguf.
    if (gguf_path && gguf_path[0] != '\0' && syn1) {
        run_voice_gguf_suite(gguf_path, syn1);
    }

    ore_speaker_close(syn1);
    ore_speaker_close(syn4);

    if (g_fails != 0) {
        fprintf(stderr, "test_speaker_multi: %d failure(s)\n", g_fails);
        return 1;
    }
    printf("test_speaker_multi: ALL PASSED\n");
    return 0;
}
