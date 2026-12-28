// test_speaker_step_marks.c - Tests for ore_speaker_step_marks (CPU, Metal,
// thread determinism, parity vs 256-unit-vector research method, edge cases).
//
// Runs deterministically using synthetic ResNet34-LM weights, and also checks
// real pinned speaker-weight.bin when passed as argv[1].
#include "ore.h"
#include "ore_speaker.h"

#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

extern ore_speaker * ore_speaker_test_synthetic_open(int threads);

static int g_checks = 0;
static int g_fails  = 0;

#define CHECK(cond, ...)                                           \
    do {                                                           \
        ++g_checks;                                                \
        if (!(cond)) {                                             \
            fprintf(stderr, "FAIL [%s:%d]: ", __FILE__, __LINE__); \
            fprintf(stderr, __VA_ARGS__);                          \
            fprintf(stderr, "\n");                                 \
            ++g_fails;                                             \
        }                                                          \
    } while (0)

static void make_voice(float * out, int n, float f0, float amp, uint32_t seed) {
    uint32_t st = seed;
    for (int i = 0; i < n; ++i) {
        const float t   = (float) i / 16000.0f;
        const float env = (i >= n / 6 && i < 5 * n / 6) ? (0.55f + 0.45f * sinf(18.0f * t)) : 0.0f;
        const float sig = env * (0.60f * sinf(2.0f * 3.14159265f * f0 * t) +
                                 0.30f * sinf(4.0f * 3.14159265f * f0 * t) +
                                 0.10f * sinf(6.0f * 3.14159265f * f0 * t));
        st              = st * 1664525u + 1013904223u;
        const float rnd = ((float) (int32_t) (st >> 8) / 8388608.0f) - 1.0f;
        out[i]          = amp * sig + (env > 0.0f ? 0.01f * rnd : 0.0f);
    }
}

static int stop_countdown(void * user) {
    return --(*(int *) user) == 0;
}

// Reference research extraction: 32 calls of 8 unit-basis vectors via
// ore_speaker_build_fddt_marks_detail.
static int extract_research_marks(ore_speaker * spk, const float * pcm, int n,
                                  float * out_marks, int max_steps, int * out_T) {
    float P[8 * ORE_SPEAKER_DIM];
    float H[8] = { 0 };
    float * ftmp = (float *) malloc((size_t) max_steps * 4u * sizeof(float));
    float * rtmp = (float *) malloc((size_t) max_steps * 8u * sizeof(float));
    if (!ftmp || !rtmp) { free(ftmp); free(rtmp); return 0; }
    int T = 0;
    for (int base = 0; base < ORE_SPEAKER_DIM; base += 8) {
        memset(P, 0, sizeof(P));
        for (int j = 0; j < 8; ++j) P[j * ORE_SPEAKER_DIM + base + j] = 1.0f;
        int t2 = 0;
        if (ore_speaker_build_fddt_marks_detail(spk, pcm, n, P, H, 8, ftmp, rtmp, max_steps,
                                                &t2, NULL, NULL, NULL) != ORE_OK) {
            free(ftmp); free(rtmp); return 0;
        }
        if (base == 0) T = t2;
        const int nw = t2 < max_steps ? t2 : max_steps;
        for (int t = 0; t < nw; ++t) {
            for (int j = 0; j < 8; ++j) {
                out_marks[(size_t) t * ORE_SPEAKER_DIM + base + j] = rtmp[(size_t) t * 8u + j];
            }
        }
    }
    free(ftmp);
    free(rtmp);
    *out_T = T;
    return 1;
}

static void check_suite(const char * label, ore_speaker * spk1, ore_speaker * spk4) {
    // A take can be cancelled before the first block arrives.
    CHECK(ore_speaker_work_ahead(spk1, NULL, 0, NULL, NULL) == ORE_OK, "%s: empty prefix", label);
    ore_speaker_forget(spk1);
    enum { N = 16000 * 3, MAX_T = 64 };
    float * pcm = (float *) malloc((size_t) N * sizeof(float));
    float * ref_marks = (float *) malloc((size_t) MAX_T * ORE_SPEAKER_DIM * sizeof(float));
    float * got_marks = (float *) malloc((size_t) MAX_T * ORE_SPEAKER_DIM * sizeof(float));
    float * got_marks4 = (float *) malloc((size_t) MAX_T * ORE_SPEAKER_DIM * sizeof(float));
    float * marks_gpu = (float *) malloc((size_t) MAX_T * ORE_SPEAKER_DIM * sizeof(float));
    float * ref_fddt = (float *) malloc((size_t) MAX_T * 4u * sizeof(float));
    float * got_fddt = (float *) malloc((size_t) MAX_T * 4u * sizeof(float));
    float * got_fddt0 = (float *) malloc((size_t) MAX_T * 4u * sizeof(float));
    float * fddt_gpu = (float *) malloc((size_t) MAX_T * 4u * sizeof(float));
    CHECK(pcm && ref_marks && got_marks && got_marks4 && marks_gpu &&
          ref_fddt && got_fddt && got_fddt0 && fddt_gpu, "%s: alloc", label);
    if (!pcm || !ref_marks || !got_marks || !got_marks4 || !marks_gpu ||
        !ref_fddt || !got_fddt || !got_fddt0 || !fddt_gpu) return;

    make_voice(pcm, N, 175.0f, 0.25f, 0x1234u);

    float protos[2 * ORE_SPEAKER_DIM];
    float handicaps[2] = { 0.0f, ORE_SPEAKER_WHISPERED_HANDICAP };
    CHECK(ore_speaker_embed(spk1, pcm, N, 0, protos) == ORE_OK, "%s: embed p0", label);
    float pcm2[16000];
    make_voice(pcm2, 16000, 290.0f, 0.22f, 0x5678u);
    CHECK(ore_speaker_embed(spk1, pcm2, 16000, 0, protos + ORE_SPEAKER_DIM) == ORE_OK, "%s: embed p1", label);

    // 1. CPU parity against 256-unit-vector research method + FDDT parity
    ore_speaker_set_gpu_enabled(spk1, 0);
    ore_speaker_set_gpu_enabled(spk4, 0);

    int T_ref = 0, T_fddt = 0, T_got = 0, T_got4 = 0, T_no_p = 0;
    CHECK(extract_research_marks(spk1, pcm, N, ref_marks, MAX_T, &T_ref), "%s: research marks", label);
    CHECK(ore_speaker_build_fddt_marks(spk1, pcm, N, protos, handicaps, 2, ref_fddt, MAX_T,
                                       &T_fddt, NULL, NULL, NULL) == ORE_OK, "%s: ref fddt", label);
    CHECK(T_ref > 10 && T_ref == T_fddt, "%s: step count mismatch (%d vs %d)", label, T_ref, T_fddt);

    CHECK(ore_speaker_step_marks(spk1, pcm, N, got_marks, got_fddt, protos, handicaps, 2,
                                 MAX_T, &T_got, NULL, NULL) == ORE_OK, "%s: step_marks 1t", label);
    CHECK(T_got == T_ref, "%s: T_got %d != T_ref %d", label, T_got, T_ref);

    float max_mdiff = 0.0f, max_fdiff = 0.0f;
    int voiced_steps = 0, unvoiced_steps = 0;
    for (int t = 0; t < T_ref; ++t) {
        for (int c = 0; c < 4; ++c) {
            float d = fabsf(got_fddt[t * 4 + c] - ref_fddt[t * 4 + c]);
            if (d > max_fdiff) max_fdiff = d;
        }
        const int vc = ref_fddt[t * 4 + 3] > 0.0f;
        if (vc) ++voiced_steps; else ++unvoiced_steps;
        double nrm = 0.0;
        for (int i = 0; i < ORE_SPEAKER_DIM; ++i) {
            float m = got_marks[t * ORE_SPEAKER_DIM + i];
            float d = fabsf(m - ref_marks[t * ORE_SPEAKER_DIM + i]);
            if (d > max_mdiff) max_mdiff = d;
            nrm += (double) m * m;
        }
        if (vc) CHECK(fabs(sqrt(nrm) - 1.0) < 1e-4, "%s: voiced step %d norm %.6f", label, t, sqrt(nrm));
        else    CHECK(nrm == 0.0, "%s: unvoiced step %d non-zero norm %.6g", label, t, nrm);
    }
    CHECK(voiced_steps > 5 && unvoiced_steps > 0, "%s: expected both voiced (%d) and unvoiced (%d) steps",
          label, voiced_steps, unvoiced_steps);
    CHECK(max_mdiff <= 1e-5f, "%s: CPU marks max diff %.3e > 1e-5", label, max_mdiff);
    CHECK(max_fdiff <= 1e-5f, "%s: CPU fddt max diff %.3e > 1e-5", label, max_fdiff);

    // 2. Thread determinism (1t vs 4t)
    CHECK(ore_speaker_step_marks(spk4, pcm, N, got_marks4, NULL, NULL, NULL, 0,
                                 MAX_T, &T_got4, NULL, NULL) == ORE_OK, "%s: step_marks 4t", label);
    CHECK(T_got4 == T_got, "%s: 4t T mismatch", label);
    CHECK(memcmp(got_marks, got_marks4, (size_t) T_got * ORE_SPEAKER_DIM * sizeof(float)) == 0,
          "%s: 1t vs 4t marks not bit-identical", label);

    // 3. protos == NULL, n_protos == 0 with out_fddt != NULL: gives real rel_energy & voiced
    CHECK(ore_speaker_step_marks(spk1, pcm, N, got_marks4, got_fddt0, NULL, NULL, 0,
                                 MAX_T, &T_no_p, NULL, NULL) == ORE_OK, "%s: step_marks no-protos", label);
    CHECK(T_no_p == T_ref, "%s: no-protos T mismatch", label);
    CHECK(memcmp(got_marks, got_marks4, (size_t) T_ref * ORE_SPEAKER_DIM * sizeof(float)) == 0,
          "%s: no-protos marks differ from with-protos", label);
    for (int t = 0; t < T_ref; ++t) {
        CHECK(got_fddt0[t * 4 + 0] == 0.0f && got_fddt0[t * 4 + 1] == 0.0f, "%s: sim nonzero without protos", label);
        CHECK(fabsf(got_fddt0[t * 4 + 2] - ref_fddt[t * 4 + 2]) <= 1e-6f, "%s: rel_e mismatch", label);
        CHECK((got_fddt0[t * 4 + 3] > 0.0f) == (ref_fddt[t * 4 + 3] > 0.0f), "%s: voiced mismatch", label);
    }

    // Omitting the marks output must not turn a voiced take into silence.
    CHECK(ore_speaker_step_marks(spk1, pcm, N, NULL, fddt_gpu, NULL, NULL, 0,
                                 MAX_T, &T_no_p, NULL, NULL) == ORE_OK && T_no_p == T_ref,
          "%s: rows without marks", label);
    CHECK(memcmp(fddt_gpu, got_fddt0, (size_t) T_ref * 4 * sizeof(float)) == 0,
          "%s: omitting marks changed energy or voicing", label);

    // 4. Metal vs CPU parity (when GPU is available)
    ore_speaker_set_gpu_enabled(spk4, 1);
    int T_gpu = 0;
    CHECK(ore_speaker_step_marks(spk4, pcm, N, marks_gpu, fddt_gpu, protos, handicaps, 2,
                                 MAX_T, &T_gpu, NULL, NULL) == ORE_OK, "%s: step_marks gpu", label);
    CHECK(T_gpu == T_ref, "%s: gpu T mismatch", label);
    float max_gpu_m = 0.0f, max_gpu_f = 0.0f;
    for (int t = 0; t < T_ref; ++t) {
        for (int c = 0; c < 4; ++c) {
            float d = fabsf(fddt_gpu[t * 4 + c] - got_fddt[t * 4 + c]);
            if (d > max_gpu_f) max_gpu_f = d;
        }
        for (int i = 0; i < ORE_SPEAKER_DIM; ++i) {
            float d = fabsf(marks_gpu[t * ORE_SPEAKER_DIM + i] - got_marks[t * ORE_SPEAKER_DIM + i]);
            if (d > max_gpu_m) max_gpu_m = d;
        }
    }
    CHECK(max_gpu_m <= 1e-5f, "%s: GPU vs CPU marks max diff %.3e > 1e-5", label, max_gpu_m);
    CHECK(max_gpu_f <= 1e-5f, "%s: GPU vs CPU fddt max diff %.3e > 1e-5", label, max_gpu_f);
    // Also test Metal without protos (long-only fused batch)
    memset(marks_gpu, 0, (size_t) MAX_T * ORE_SPEAKER_DIM * sizeof(float));
    CHECK(ore_speaker_step_marks(spk4, pcm, N, marks_gpu, NULL, NULL, NULL, 0,
                                 MAX_T, &T_gpu, NULL, NULL) == ORE_OK, "%s: step_marks gpu no-protos", label);
    float max_gpu_m0 = 0.0f;
    for (int t = 0; t < T_ref * ORE_SPEAKER_DIM; ++t) {
        float d = fabsf(marks_gpu[t] - got_marks[t]);
        if (d > max_gpu_m0) max_gpu_m0 = d;
    }
    CHECK(max_gpu_m0 <= 1e-5f, "%s: GPU no-protos vs CPU marks max diff %.3e > 1e-5", label, max_gpu_m0);

    // 5. Truncation with max_steps < T (sentinel guard against overrun)
    {
        float guard_buf[11 * ORE_SPEAKER_DIM];
        for (int i = 0; i < 11 * ORE_SPEAKER_DIM; ++i) guard_buf[i] = 123.5f;
        int T_trunc = 0;
        CHECK(ore_speaker_step_marks(spk1, pcm, N, guard_buf, NULL, NULL, NULL, 0,
                                     10, &T_trunc, NULL, NULL) == ORE_OK && T_trunc == T_ref,
              "%s: truncated call failed", label);
        CHECK(memcmp(guard_buf, got_marks, 10u * ORE_SPEAKER_DIM * sizeof(float)) == 0,
              "%s: truncated prefix differs", label);
        CHECK(guard_buf[10 * ORE_SPEAKER_DIM] == 123.5f, "%s: wrote past max_steps", label);
    }

    // 6. Edge cases: silence, 0 samples, short 0.3s, NaN, abort, invalid args
    {
        float zeros[16000];
        memset(zeros, 0, sizeof(zeros));
        int Tz = -1;
        memset(got_marks4, 0x55, (size_t) MAX_T * ORE_SPEAKER_DIM * sizeof(float));
        memset(got_fddt0, 0x55, (size_t) MAX_T * 4u * sizeof(float));
        CHECK(ore_speaker_step_marks(spk1, zeros, 16000, got_marks4, got_fddt0, protos, handicaps, 2,
                                     MAX_T, &Tz, NULL, NULL) == ORE_OK && Tz > 0, "%s: silence", label);
        float zsum = 0.0f;
        for (int i = 0; i < Tz * ORE_SPEAKER_DIM; ++i) zsum += fabsf(got_marks4[i]);
        for (int i = 0; i < Tz * 4; ++i) zsum += fabsf(got_fddt0[i]);
        CHECK(zsum == 0.0f, "%s: silence output nonzero", label);

        int T0 = 99;
        CHECK(ore_speaker_step_marks(spk1, NULL, 0, got_marks4, NULL, NULL, NULL, 0,
                                     MAX_T, &T0, NULL, NULL) == ORE_OK && T0 == 0, "%s: 0 samples", label);

        int Tshort = 0;
        CHECK(ore_speaker_step_marks(spk1, pcm + N / 3, 4800, got_marks4, got_fddt0, NULL, NULL, 0,
                                     MAX_T, &Tshort, NULL, NULL) == ORE_OK && Tshort > 0, "%s: 0.3s clip", label);

        float bad[4000];
        make_voice(bad, 4000, 170.0f, 0.2f, 7u);
        bad[100] = NAN;
        CHECK(ore_speaker_step_marks(spk1, bad, 4000, got_marks4, NULL, NULL, NULL, 0,
                                     MAX_T, &Tshort, NULL, NULL) == ORE_ERR_INVALID, "%s: NaN rejected", label);

        CHECK(ore_speaker_step_marks(NULL, pcm, N, got_marks4, NULL, NULL, NULL, 0,
                                     MAX_T, &Tshort, NULL, NULL) == ORE_ERR_INVALID, "%s: NULL spk", label);
        CHECK(ore_speaker_step_marks(spk1, pcm, N, NULL, NULL, NULL, NULL, 0,
                                     MAX_T, &Tshort, NULL, NULL) == ORE_ERR_INVALID, "%s: both outputs NULL", label);
        float neg_h[1] = { -0.1f };
        CHECK(ore_speaker_step_marks(spk1, pcm, N, got_marks4, got_fddt0, protos, neg_h, 1,
                                     MAX_T, &Tshort, NULL, NULL) == ORE_ERR_INVALID, "%s: negative handicap", label);

        int polls = 5, Tab = 99;
        CHECK(ore_speaker_step_marks(spk1, pcm, N, got_marks4, got_fddt0, protos, handicaps, 2,
                                     MAX_T, &Tab, stop_countdown, &polls) == ORE_ERR_ABORTED && Tab == 0,
              "%s: abort failed", label);
        // Recovery after abort
        CHECK(ore_speaker_step_marks(spk1, pcm, N, got_marks4, got_fddt0, protos, handicaps, 2,
                                     MAX_T, &Tab, NULL, NULL) == ORE_OK && Tab == T_ref &&
              memcmp(got_marks4, got_marks, (size_t) T_ref * ORE_SPEAKER_DIM * sizeof(float)) == 0,
              "%s: recovery after abort failed", label);
    }

    printf("[%s] step_marks OK: T=%d (voiced=%d) cpu_diff=%.2e gpu_diff=%.2e (gpu=%d)\n",
           label, T_ref, voiced_steps, max_mdiff, max_gpu_m, ore_speaker_uses_gpu(spk4));

    free(pcm); free(ref_marks); free(got_marks); free(got_marks4); free(marks_gpu);
    free(ref_fddt); free(got_fddt); free(got_fddt0); free(fddt_gpu);
}

int main(int argc, char ** argv) {
    ore_speaker * s1 = ore_speaker_test_synthetic_open(1);
    ore_speaker * s4 = ore_speaker_test_synthetic_open(4);
    CHECK(s1 && s4, "synthetic speaker open");
    if (s1 && s4) check_suite("synthetic", s1, s4);
    ore_speaker_close(s1);
    ore_speaker_close(s4);

    const char * wpath = (argc > 1 && argv[1][0]) ? argv[1] : getenv("ORE_TEST_SPEAKER_WEIGHTS");
    if (wpath && wpath[0]) {
        const char * err = NULL;
        ore_speaker * r1 = ore_speaker_open(wpath, 1, &err);
        ore_speaker * r4 = ore_speaker_open(wpath, 4, &err);
        CHECK(r1 && r4, "real speaker open: %s", err ? err : "?");
        if (r1 && r4) check_suite("real", r1, r4);
        ore_speaker_close(r1);
        ore_speaker_close(r4);
    }

    if (g_fails == 0) printf("test_speaker_step_marks: ALL %d CHECKS PASSED\n", g_checks);
    else              fprintf(stderr, "test_speaker_step_marks: %d/%d FAILED\n", g_fails, g_checks);
    return g_fails ? 1 : 0;
}
