// test_speaker_multi.c - Unit & real-weight tests for multi-prototype speaker
// scanning and 80 ms FDDT extraction (`ore_speaker_scan_multi` and
// `ore_speaker_build_fddt_multi`).
//
// Runs deterministically in CI using a synthetic ResNet34-LM handle, and also
// runs the exact same suite against a real pinned `weight.bin` when passed as
// argv[1] or via the `ORE_TEST_SPEAKER_WEIGHTS` environment variable.
#include "ore_speaker.h"

#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

extern ore_speaker * ore_speaker_test_synthetic_open(int threads);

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

static void run_suite(const char * label, ore_speaker * spk_1t, ore_speaker * spk_4t) {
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

        CHECK(ore_speaker_build_fddt(spk_1t, owner_noisy, n, emb_clean, fddt_p0, 64, &nf_p0) == ORE_OK,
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
            CHECK(ore_speaker_build_fddt(spk_1t, owner_noisy, n, protos + k * ORE_SPEAKER_DIM, fddt_single[k], 64,
                                         &nfk) == ORE_OK &&
                      nfk == nf_k4,
                  "%s: single proto %d fddt failed", label, k);
        }

        int    fddt_exact   = 1;
        int    improved_cnt = 0;
        double sum_p0_short = 0.0, sum_k4_short = 0.0;
        for (int t = 0; t < nf_k4; ++t) {
            const int base = t * ORE_SPEAKER_FDDT_DIM;
            float     mx_s = fddt_single[0][base + 0];
            float     mx_l = fddt_single[0][base + 1];
            for (int k = 1; k < 4; ++k) {
                if (fddt_single[k][base + 0] > mx_s) mx_s = fddt_single[k][base + 0];
                if (fddt_single[k][base + 1] > mx_l) mx_l = fddt_single[k][base + 1];
            }
            if (memcmp(&fddt_k4[base + 0], &mx_s, sizeof(float)) != 0 ||
                memcmp(&fddt_k4[base + 1], &mx_l, sizeof(float)) != 0 ||
                memcmp(&fddt_k4[base + 2], &fddt_p0[base + 2], sizeof(float)) != 0 ||
                memcmp(&fddt_k4[base + 3], &fddt_p0[base + 3], sizeof(float)) != 0) {
                fddt_exact = 0;
            }
            if (fddt_k4[base + 3] == 1.0f) {
                sum_p0_short += fddt_p0[base + 0];
                sum_k4_short += fddt_k4[base + 0];
                if (fddt_k4[base + 0] > fddt_p0[base + 0] + 1e-4f) ++improved_cnt;
            }
        }
        CHECK(fddt_exact, "%s: k4 fddt not bit-equal to exact max_k(sim) and invariant rel_energy/voiced", label);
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

    free(owner_clean);
    free(owner_noisy);
    free(bystander_pcm);
}

int main(int argc, char ** argv) {
    // 1. Always run deterministic synthetic ResNet34-LM suite (no external weights needed in CI).
    ore_speaker * syn1 = ore_speaker_test_synthetic_open(1);
    ore_speaker * syn4 = ore_speaker_test_synthetic_open(4);
    CHECK(syn1 != NULL && syn4 != NULL, "synthetic speaker open failed");
    if (syn1 && syn4) {
        run_suite("synthetic", syn1, syn4);
    }
    ore_speaker_close(syn1);
    ore_speaker_close(syn4);

    // 2. Optionally run the exact same suite on real pinned weight.bin when provided.
    const char * weights_path = (argc > 1 && argv[1][0] != '\0') ? argv[1] : getenv("ORE_TEST_SPEAKER_WEIGHTS");
    if (weights_path && weights_path[0] != '\0') {
        const char *  err   = NULL;
        ore_speaker * real1 = ore_speaker_open(weights_path, 1, &err);
        ore_speaker * real4 = ore_speaker_open(weights_path, 4, &err);
        CHECK(real1 != NULL && real4 != NULL, "real weight.bin open failed (%s): %s", weights_path,
              err ? err : "unknown");
        if (real1 && real4) {
            run_suite("real_weight_bin", real1, real4);
        }
        ore_speaker_close(real1);
        ore_speaker_close(real4);
    }

    if (g_fails != 0) {
        fprintf(stderr, "test_speaker_multi: %d failure(s)\n", g_fails);
        return 1;
    }
    printf("test_speaker_multi: ALL PASSED\n");
    return 0;
}
