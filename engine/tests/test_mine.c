// test_mine.c - Comprehensive unit, property, precision, end-to-end Eyes/tap,
// and performance tests for ore_mine (in/FORM.md: D=512+1, K<=256, 1 or 2 taps,
// personal copy of mouth.eyes, max_age_days, S precision comparison).
#include "../include/ore.h"
#include "../src/ore_eyes_internal.h"
#include "../src/ore_internal.h"

#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#if defined(__APPLE__)
#include <mach/mach.h>
#endif

#if !defined(_WIN32)
#include <sys/stat.h>
#include <unistd.h>
#endif

extern ore_session * ore_session_open_kernels(const ore_model * model, int threads, const char * kernels);

static int g_checks = 0;
static int g_fails  = 0;

#define CHECK(cond, ...)                    \
    do {                                    \
        ++g_checks;                         \
        if (!(cond)) {                      \
            printf("FAILED: " __VA_ARGS__); \
            printf("\n");                   \
            ++g_fails;                      \
        }                                   \
    } while (0)

// Deterministic PRNG (xorshift64*)
static uint64_t rng_next(uint64_t * s) {
    uint64_t x = *s;
    x ^= x >> 12;
    x ^= x << 25;
    x ^= x >> 27;
    *s = x;
    return x * 2685821657736338717ULL;
}

static float rng_uniform(uint64_t * s) {
    return (float) ((rng_next(s) >> 40) * (1.0 / 16777216.0)) * 2.0f - 1.0f;
}

static float rng_gauss(uint64_t * s) {
    float sum = 0.0f;
    for (int i = 0; i < 6; ++i) sum += rng_uniform(s);
    return sum * 0.70710678f;
}

static double now_cpu_ms(void) {
#if defined(CLOCK_THREAD_CPUTIME_ID)
    struct timespec t;
    clock_gettime(CLOCK_THREAD_CPUTIME_ID, &t);
    return (double) t.tv_sec * 1e3 + (double) t.tv_nsec * 1e-6;
#else
    return (double) clock() * 1000.0 / (double) CLOCKS_PER_SEC;
#endif
}

static double now_wall_ms(void) {
#if !defined(_WIN32)
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return (double) t.tv_sec * 1e3 + (double) t.tv_nsec * 1e-6;
#else
    return now_cpu_ms();
#endif
}

static uint64_t current_phys_footprint_bytes(void) {
#if defined(__APPLE__)
    task_vm_info_data_t    info;
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    if (task_info(mach_task_self(), TASK_VM_INFO, (task_info_t) &info, &count) == KERN_SUCCESS) {
        return (uint64_t) info.phys_footprint;
    }
#endif
    return 0;
}

static size_t file_size_bytes(const char * path) {
    FILE * f = fopen(path, "rb");
    if (!f) return 0;
    fseek(f, 0, SEEK_END);
    const long sz = ftell(f);
    fclose(f);
    return sz > 0 ? (size_t) sz : 0;
}

static uint8_t * read_all_bytes(const char * path, size_t * out_sz) {
    *out_sz = 0;
    FILE * f = fopen(path, "rb");
    if (!f) return NULL;
    fseek(f, 0, SEEK_END);
    const long sz = ftell(f);
    fseek(f, 0, SEEK_SET);
    if (sz <= 0) {
        fclose(f);
        return NULL;
    }
    uint8_t * b = (uint8_t *) malloc((size_t) sz);
    if (!b || fread(b, 1, (size_t) sz, f) != (size_t) sz) {
        free(b);
        fclose(f);
        return NULL;
    }
    fclose(f);
    *out_sz = (size_t) sz;
    return b;
}

static int write_all_bytes(const char * path, const void * data, size_t sz) {
    FILE * f = fopen(path, "wb");
    if (!f) return 0;
    const size_t nw = fwrite(data, 1, sz, f);
    fclose(f);
    return nw == sz;
}

static void make_dir_p(const char * path) {
#if !defined(_WIN32)
    mkdir(path, 0755);
#else
    (void) path;
#endif
}

// Compute exact sum_t ||z(t) - (W h(t) + b)||^2 directly in double precision.
static double direct_sse(const float * h, const float * z, const float * W, const float * b, int n_steps, int D,
                         int K) {
    double sse = 0.0;
    for (int t = 0; t < n_steps; ++t) {
        const float * ht = h + (size_t) t * (size_t) D;
        const float * zt = z + (size_t) t * (size_t) K;
        for (int k = 0; k < K; ++k) {
            const float * Wk = W + (size_t) k * (size_t) D;
            double        pr = b ? (double) b[k] : 0.0;
            for (int d = 0; d < D; ++d) pr += (double) Wk[d] * (double) ht[d];
            const double diff = (double) zt[k] - pr;
            sse += diff * diff;
        }
    }
    return sse;
}

static double direct_sse_theta(const float * h, const float * mean, const float * z, const double * Theta, int n_steps,
                               int D, int K) {
    const int Da  = D + 1;
    double    sse = 0.0;
    for (int t = 0; t < n_steps; ++t) {
        const float * ht = h + (size_t) t * (size_t) D;
        const float * zt = z + (size_t) t * (size_t) K;
        for (int k = 0; k < K; ++k) {
            const double * Tk = Theta + (size_t) k * (size_t) Da;
            double         pr = Tk[D];
            for (int d = 0; d < D; ++d) pr += Tk[d] * ((double) ht[d] - (mean ? (double) mean[d] : 0.0));
            const double diff = (double) zt[k] - pr;
            sse += diff * diff;
        }
    }
    return sse;
}

static ore_mine_form * make_form_2tap(int D, int K, int layer0, int src0, int out0, int layer1, int src1, int out1,
                                      int dtype, float lambda, uint32_t min_steps, uint32_t max_age_days,
                                      float judge_margin, float half_life_s, const float * mean, const float * W0,
                                      const float * b0, uint64_t * rng, float ** out_W_tap0, float ** out_W_tap1) {
    float * wt0 = (float *) malloc((size_t) out0 * (size_t) src0 * sizeof(float));
    float * wt1 = (float *) malloc((size_t) out1 * (size_t) src1 * sizeof(float));
    for (size_t i = 0; i < (size_t) out0 * (size_t) src0; ++i) wt0[i] = 0.1f * rng_uniform(rng);
    for (size_t i = 0; i < (size_t) out1 * (size_t) src1; ++i) wt1[i] = 0.1f * rng_uniform(rng);

    ore_mine_form_spec spec;
    memset(&spec, 0, sizeof(spec));
    spec.D                 = D;
    spec.K                 = K;
    spec.n_taps            = 2;
    spec.taps[0].layer     = layer0;
    spec.taps[0].src_dim   = src0;
    spec.taps[0].out_dim   = out0;
    spec.taps[0].W         = wt0;
    spec.taps[1].layer     = layer1;
    spec.taps[1].src_dim   = src1;
    spec.taps[1].out_dim   = out1;
    spec.taps[1].W         = wt1;
    spec.dtype             = dtype;
    spec.lambda            = lambda;
    spec.min_steps         = min_steps;
    spec.max_age_days      = max_age_days;
    spec.judge_margin      = judge_margin;
    spec.half_life_seconds = half_life_s;
    spec.step_ms           = 80.0f;
    spec.holdout_every     = 5;
    spec.min_val_steps     = 1;
    spec.with_crc          = 1;
    spec.mean              = mean;
    spec.W0                = W0;
    spec.b0                = b0;

    const size_t sz = ore_mine_form_pack_size(&spec);
    if (sz == 0) {
        free(wt0);
        free(wt1);
        return NULL;
    }
    uint8_t * buf     = (uint8_t *) malloc(sz);
    size_t    written = 0;
    const ore_status st = ore_mine_form_pack(&spec, buf, sz, &written);
    ore_mine_form *  f  = (st == ORE_OK && written == sz) ? ore_mine_form_open_memory(buf, sz, NULL) : NULL;
    free(buf);
    if (out_W_tap0) *out_W_tap0 = wt0; else free(wt0);
    if (out_W_tap1) *out_W_tap1 = wt1; else free(wt1);
    return f;
}

static ore_mine_form * make_form_1tap(int D, int K, int layer0, int src0, int dtype, float lambda, uint32_t min_steps,
                                      uint32_t max_age_days, float judge_margin, float half_life_s, const float * mean,
                                      const float * W0, const float * b0, uint64_t * rng, int with_proj) {
    float * wt0 = NULL;
    if (with_proj) {
        wt0 = (float *) malloc((size_t) K * (size_t) src0 * sizeof(float));
        for (size_t i = 0; i < (size_t) K * (size_t) src0; ++i) wt0[i] = 0.1f * rng_uniform(rng);
    }
    ore_mine_form_spec spec;
    memset(&spec, 0, sizeof(spec));
    spec.D                 = D;
    spec.K                 = K;
    spec.n_taps            = 1;
    spec.taps[0].layer     = layer0;
    spec.taps[0].src_dim   = with_proj ? src0 : K;
    spec.taps[0].out_dim   = K;
    spec.taps[0].W         = wt0;
    spec.dtype             = dtype;
    spec.lambda            = lambda;
    spec.min_steps         = min_steps;
    spec.max_age_days      = max_age_days;
    spec.judge_margin      = judge_margin;
    spec.half_life_seconds = half_life_s;
    spec.step_ms           = 80.0f;
    spec.holdout_every     = 5;
    spec.min_val_steps     = 1;
    spec.with_crc          = 1;
    spec.mean              = mean;
    spec.W0                = W0;
    spec.b0                = b0;

    const size_t sz = ore_mine_form_pack_size(&spec);
    if (sz == 0) {
        free(wt0);
        return NULL;
    }
    uint8_t * buf     = (uint8_t *) malloc(sz);
    size_t    written = 0;
    const ore_status st = ore_mine_form_pack(&spec, buf, sz, &written);
    ore_mine_form *  f  = (st == ORE_OK && written == sz) ? ore_mine_form_open_memory(buf, sz, NULL) : NULL;
    free(buf);
    free(wt0);
    return f;
}

// ---- Test 1: ORMINE01 1-tap & 2-tap pack/open/validation/corruption ---------

static void test_form_format_and_taps(const char * tmpdir) {
    uint64_t rng = 0x1122334455667788ULL;
    enum { D = 32, K = 16, SRC0 = 40, SRC1 = 48 };
    float mean[D], W0[K * D], b0[K];
    for (int i = 0; i < D; ++i) mean[i] = 0.5f * rng_uniform(&rng);
    for (int i = 0; i < K * D; ++i) W0[i] = 0.2f * rng_uniform(&rng);
    for (int i = 0; i < K; ++i) b0[i] = 0.1f * rng_uniform(&rng);

    // 2-tap form (F16 weights + CRC)
    float * wt0 = NULL, * wt1 = NULL;
    ore_mine_form * f2 = make_form_2tap(D, K, 16, SRC0, 8, ORE_MINE_LAYER_FINAL, SRC1, 8, ORE_MINE_F16, 4.0f, 100, 90,
                                        0.02f, 1800.0f, mean, W0, b0, &rng, &wt0, &wt1);
    CHECK(f2 != NULL, "2-tap F16 form opens");
    if (f2) {
        CHECK(ore_mine_form_dim(f2) == D, "form D");
        CHECK(ore_mine_form_aug_dim(f2) == D + 1, "form D_aug");
        CHECK(ore_mine_form_target_dim(f2) == K, "form K");
        CHECK(ore_mine_form_tap_count(f2) == 2, "form n_taps == 2");
        CHECK(ore_mine_form_tap_layer(f2, 0) == 16, "tap 0 layer == 16");
        CHECK(ore_mine_form_tap_layer(f2, 1) == ORE_MINE_LAYER_FINAL, "tap 1 layer == FINAL");
        CHECK(ore_mine_form_tap_src_dim(f2, 0) == SRC0 && ore_mine_form_tap_out_dim(f2, 0) == 8, "tap 0 dims");
        CHECK(ore_mine_form_tap_src_dim(f2, 1) == SRC1 && ore_mine_form_tap_out_dim(f2, 1) == 8, "tap 1 dims");
        CHECK(ore_mine_form_min_steps(f2) == 100, "min_steps == 100");
        CHECK(ore_mine_form_max_age_days(f2) == 90, "max_age_days == 90");
        CHECK(ore_mine_form_has_prior(f2) == 1, "has_prior == 1");
        CHECK(fabsf(ore_mine_form_mean(f2)[3] - mean[3]) < 1e-6f, "mean preserved");

        // Project 2 taps and verify concatenated output matches manual matvec
        enum { N = 7 };
        float src_a[N * SRC0], src_b[N * SRC1], out_z[N * K];
        for (int i = 0; i < N * SRC0; ++i) src_a[i] = rng_uniform(&rng);
        for (int i = 0; i < N * SRC1; ++i) src_b[i] = rng_uniform(&rng);
        const float * srcs[2] = { src_a, src_b };
        const int     dims[2] = { SRC0, SRC1 };
        CHECK(ore_mine_form_project_taps(f2, srcs, dims, 2, N, out_z) == ORE_OK, "project 2 taps OK");
        // Wrong tap count / wrong dim must fail
        CHECK(ore_mine_form_project_taps(f2, srcs, dims, 1, N, out_z) == ORE_ERR_INVALID, "wrong tap count rejected");
        const int bad_dims[2] = { SRC0 - 1, SRC1 };
        CHECK(ore_mine_form_project_taps(f2, srcs, bad_dims, 2, N, out_z) == ORE_ERR_INVALID, "wrong src dim rejected");

        float max_diff = 0.0f;
        for (int t = 0; t < N; ++t) {
            for (int r = 0; r < 8; ++r) {
                float acc = 0.0f;
                for (int c = 0; c < SRC0; ++c) acc += wt0[r * SRC0 + c] * src_a[t * SRC0 + c];
                const float d = fabsf(acc - out_z[t * K + r]);
                if (d > max_diff) max_diff = d;
            }
            for (int r = 0; r < 8; ++r) {
                float acc = 0.0f;
                for (int c = 0; c < SRC1; ++c) acc += wt1[r * SRC1 + c] * src_b[t * SRC1 + c];
                const float d = fabsf(acc - out_z[t * K + 8 + r]);
                if (d > max_diff) max_diff = d;
            }
        }
        CHECK(max_diff < 5e-3f, "2-tap F16 projection matches reference (max_diff=%.5f)", max_diff);
        ore_mine_form_close(f2);
    }
    free(wt0);
    free(wt1);

    // 1-tap form (F32, NO embedded prior — prior will come from mouth.eyes!)
    ore_mine_form * f1 = make_form_1tap(D, K, ORE_MINE_LAYER_FINAL, SRC0, ORE_MINE_F32, 3.0f, 50, 0, 0.01f, 0.0f, mean,
                                        NULL, NULL, &rng, 1);
    CHECK(f1 != NULL, "1-tap form without embedded prior opens");
    if (f1) {
        CHECK(ore_mine_form_tap_count(f1) == 1, "1-tap n_taps == 1");
        CHECK(ore_mine_form_has_prior(f1) == 0, "1-tap has_prior == 0");
        ore_mine_sums * tr = ore_mine_sums_new(D, K);
        const char *    er = NULL;
        CHECK(ore_mine_solve(f1, tr, &er) == NULL, "solve without prior fails honestly when form has no prior");
        ore_mine_sums_free(tr);
        ore_mine_form_close(f1);
    }

    // Corrupt / truncated / CRC flip tests on disk
    ore_mine_form_spec sp;
    memset(&sp, 0, sizeof(sp));
    sp.D               = D;
    sp.K               = K;
    sp.n_taps          = 1;
    sp.taps[0].layer   = ORE_MINE_LAYER_FINAL;
    sp.taps[0].src_dim = K;
    sp.taps[0].out_dim = K;
    sp.dtype           = ORE_MINE_F32;
    sp.lambda          = 2.0f;
    sp.step_ms         = 80.0f;
    sp.holdout_every   = 5;
    sp.with_crc        = 1;
    sp.mean            = mean;
    sp.W0              = W0;
    sp.b0              = b0;

    const size_t sz = ore_mine_form_pack_size(&sp);
    uint8_t *    fb = (uint8_t *) malloc(sz);
    size_t       wr = 0;
    CHECK(ore_mine_form_pack(&sp, fb, sz, &wr) == ORE_OK && wr == sz, "pack disk form");

    char fpath[512];
    snprintf(fpath, sizeof(fpath), "%s/test.ormine", tmpdir);
    CHECK(write_all_bytes(fpath, fb, sz), "write form to disk");
    const char *    err = NULL;
    ore_mine_form * fd  = ore_mine_form_open(fpath, &err);
    CHECK(fd != NULL, "open form from disk");
    ore_mine_form_close(fd);

    // Flip a byte in data region -> CRC mismatch
    fb[sz - 5] ^= 0x40;
    CHECK(ore_mine_form_open_memory(fb, sz, &err) == NULL, "corrupt CRC rejected");
    fb[sz - 5] ^= 0x40;
    // Truncated -> rejected
    CHECK(ore_mine_form_open_memory(fb, sz - 16, &err) == NULL, "truncated form rejected");
    // Bad magic -> rejected
    fb[0] = 'X';
    CHECK(ore_mine_form_open_memory(fb, sz, &err) == NULL, "bad magic rejected");
    fb[0] = 'O';
    // Non-zero reserved byte -> rejected
    fb[100] = 1;
    CHECK(ore_mine_form_open_memory(fb, sz, &err) == NULL, "non-zero reserved rejected");
    free(fb);
}

// ---- Test 2: Made-up persons, exact sums SSE, judge rollback, max_age_days --

static void test_made_up_persons_and_judge(void) {
    uint64_t rng = 0xABCDEF0123456789ULL;
    enum { D = 48, K = 24, N_TR = 400, N_VL = 120 };

    float mean[D], W0[K * D], b0[K], W_true[K * D], b_true[K], W_wrong[K * D], b_wrong[K];
    for (int i = 0; i < D; ++i) mean[i] = 1.25f * rng_uniform(&rng);
    for (int i = 0; i < K * D; ++i) {
        W0[i]      = 0.15f * rng_uniform(&rng);
        W_true[i]  = W0[i] + 0.35f * rng_uniform(&rng);
        W_wrong[i] = -W_true[i] + 0.5f * rng_uniform(&rng);
    }
    for (int k = 0; k < K; ++k) {
        b0[k]      = 0.2f * rng_uniform(&rng);
        b_true[k]  = b0[k] + 0.6f * rng_uniform(&rng);
        b_wrong[k] = -b_true[k] - 0.8f;
    }

    ore_mine_form * form = make_form_1tap(D, K, ORE_MINE_LAYER_FINAL, K, ORE_MINE_F32, 1.0f, 300, 30, 0.05f, 0.0f,
                                          mean, W0, b0, &rng, 0);
    CHECK(form != NULL, "made-up person form created");

    // Zero-step solve must recover exact (W0, b0) with centered coordinates!
    ore_mine_sums * empty_tr = ore_mine_sums_new(D, K);
    ore_mine_map *  m_zero   = ore_mine_solve(form, empty_tr, NULL);
    CHECK(m_zero != NULL, "0-step solve succeeds");
    if (m_zero) {
        float max_w = 0.0f, max_b = 0.0f;
        for (int i = 0; i < K * D; ++i) {
            const float d = fabsf(ore_mine_map_weights_f32(m_zero)[i] - W0[i]);
            if (d > max_w) max_w = d;
        }
        for (int k = 0; k < K; ++k) {
            const float d = fabsf(ore_mine_map_bias_f32(m_zero)[k] - b0[k]);
            if (d > max_b) max_b = d;
        }
        CHECK(max_w < 1e-6f && max_b < 1e-5f, "0-step solve recovers exact shipped W0/b0 (dw=%.2e db=%.2e)", max_w,
              max_b);
        ore_mine_map_close(m_zero);
    }
    ore_mine_sums_free(empty_tr);

    // Generate training & held-out steps from true person + noise
    float * h_tr = (float *) malloc((size_t) N_TR * D * sizeof(float));
    float * z_tr = (float *) malloc((size_t) N_TR * K * sizeof(float));
    float * h_vl = (float *) malloc((size_t) N_VL * D * sizeof(float));
    float * z_vl = (float *) malloc((size_t) N_VL * K * sizeof(float));
    for (int t = 0; t < N_TR; ++t) {
        for (int d = 0; d < D; ++d) h_tr[t * D + d] = mean[d] + rng_gauss(&rng);
        for (int k = 0; k < K; ++k) {
            float acc = b_true[k];
            for (int d = 0; d < D; ++d) acc += W_true[k * D + d] * h_tr[t * D + d];
            z_tr[t * K + k] = acc + 0.05f * rng_gauss(&rng);
        }
    }
    for (int t = 0; t < N_VL; ++t) {
        for (int d = 0; d < D; ++d) h_vl[t * D + d] = mean[d] + rng_gauss(&rng);
        for (int k = 0; k < K; ++k) {
            float acc = b_true[k];
            for (int d = 0; d < D; ++d) acc += W_true[k * D + d] * h_vl[t * D + d];
            z_vl[t * K + k] = acc + 0.05f * rng_gauss(&rng);
        }
    }

    const int32_t   day0 = 20447;
    ore_mine_sums * tr   = ore_mine_sums_new(D, K);
    ore_mine_sums * vl   = ore_mine_sums_new(D, K);
    // First add fewer than min_steps (100 < 300) -> judge must refuse!
    CHECK(ore_mine_sums_add(tr, mean, h_tr, z_tr, 100, NULL, day0) == ORE_OK, "add 100 train steps");
    CHECK(ore_mine_sums_add(vl, mean, h_vl, z_vl, N_VL, NULL, day0) == ORE_OK, "add val steps");

    ore_mine_map *        m_early = ore_mine_solve(form, tr, NULL);
    ore_mine_judge_result jr;
    CHECK(m_early != NULL && ore_mine_judge(form, tr, vl, m_early, day0, &jr) == ORE_OK, "judge early");
    CHECK(jr.use_personal == 0, "refuses before min_steps (total=%.0f < 300)", jr.total_eff_steps);
    ore_mine_map_close(m_early);

    // Add remaining 300 train steps -> total = 520 >= 300 -> must recover person & accept!
    CHECK(ore_mine_sums_add(tr, mean, h_tr + 100 * D, z_tr + 100 * K, N_TR - 100, NULL, day0) == ORE_OK,
          "add remaining train steps");
    ore_mine_map * m_good = ore_mine_solve(form, tr, NULL);
    CHECK(m_good != NULL && ore_mine_judge(form, tr, vl, m_good, day0, &jr) == ORE_OK, "judge full");
    CHECK(jr.use_personal == 1 && jr.rel_gain > 0.80, "accepts learned person (rel_gain=%.4f)", jr.rel_gain);

    // Verify sums-only SSE matches brute-force direct SSE to < 1e-8!
    const double exact_prior = direct_sse(h_vl, z_vl, W0, b0, N_VL, D, K);
    const double exact_pers  = direct_sse_theta(h_vl, mean, z_vl, ore_mine_map_theta(m_good), N_VL, D, K);
    CHECK(fabs(jr.err_prior - exact_prior) < 1e-6 * (1.0 + exact_prior),
          "sums err_prior matches direct (%.6f vs %.6f)", jr.err_prior, exact_prior);
    CHECK(fabs(jr.err_personal - exact_pers) < 1e-6 * (1.0 + exact_pers),
          "sums err_personal matches direct (%.6f vs %.6f)", jr.err_personal, exact_pers);

    // Verify recovery of W_true and b_true
    double err_w = 0.0, norm_w = 0.0, err_b = 0.0, norm_b = 0.0;
    for (int i = 0; i < K * D; ++i) {
        const double diff = (double) ore_mine_map_weights_f32(m_good)[i] - (double) W_true[i];
        err_w += diff * diff;
        norm_w += (double) W_true[i] * (double) W_true[i];
    }
    for (int k = 0; k < K; ++k) {
        const double diff = (double) ore_mine_map_bias_f32(m_good)[k] - (double) b_true[k];
        err_b += diff * diff;
        norm_b += (double) b_true[k] * (double) b_true[k];
    }
    const double rel_w = sqrt(err_w / norm_w);
    const double rel_b = sqrt(err_b / norm_b);
    CHECK(rel_w < 0.05 && rel_b < 0.05, "recovers true affine map (rel_w=%.4f rel_b=%.4f)", rel_w, rel_b);

    // Oldest age (max_age_days == 30): day0 + 30 OK, day0 + 31 expired -> use_personal == 0!
    CHECK(ore_mine_judge(form, tr, vl, m_good, day0 + 30, &jr) == ORE_OK && jr.use_personal == 1 && jr.is_expired == 0,
          "age 30 days still valid");
    CHECK(ore_mine_judge(form, tr, vl, m_good, day0 + 31, &jr) == ORE_OK && jr.use_personal == 0 && jr.is_expired == 1,
          "age 31 days (> max_age_days=30) expires cleanly");
    ore_mine_map_close(m_good);

    // Poison training sums with harmful data -> judge MUST revert immediately!
    float * z_bad = (float *) malloc((size_t) (N_TR * 4) * K * sizeof(float));
    float * h_bad = (float *) malloc((size_t) (N_TR * 4) * D * sizeof(float));
    for (int t = 0; t < N_TR * 4; ++t) {
        for (int d = 0; d < D; ++d) h_bad[t * D + d] = mean[d] + rng_gauss(&rng);
        for (int k = 0; k < K; ++k) {
            float acc = b_wrong[k];
            for (int d = 0; d < D; ++d) acc += W_wrong[k * D + d] * h_bad[t * D + d];
            z_bad[t * K + k] = acc;
        }
    }
    CHECK(ore_mine_sums_add(tr, mean, h_bad, z_bad, N_TR * 4, NULL, day0) == ORE_OK, "add harmful train steps");
    ore_mine_map * m_bad = ore_mine_solve(form, tr, NULL);
    CHECK(m_bad != NULL && ore_mine_judge(form, tr, vl, m_bad, day0, &jr) == ORE_OK, "judge harmful map");
    CHECK(jr.use_personal == 0 && jr.err_personal > jr.err_prior,
          "judge refuses harmful lesson and reverts (err=%.1f > prior=%.1f)", jr.err_personal, jr.err_prior);
    ore_mine_map_close(m_bad);

    free(h_tr);
    free(z_tr);
    free(h_vl);
    free(z_vl);
    free(h_bad);
    free(z_bad);
    ore_mine_sums_free(tr);
    ore_mine_sums_free(vl);
    ore_mine_form_close(form);
}

// ---- Test 3: Changed face (fading), merge & masks, NEON vs generic parity ---

static void test_fade_merge_and_neon_parity(void) {
    uint64_t rng = 0x55AA55AA12349876ULL;
    enum { D = 32, K = 16, N = 200 };
    float mean[D], W0[K * D], b0[K], Wa[K * D], ba[K], Wb[K * D], bb[K];
    for (int i = 0; i < D; ++i) mean[i] = 0.3f * rng_uniform(&rng);
    for (int i = 0; i < K * D; ++i) {
        W0[i] = 0.1f * rng_uniform(&rng);
        Wa[i] = W0[i] + 0.5f * rng_uniform(&rng);
        Wb[i] = W0[i] - 0.5f * rng_uniform(&rng);
    }
    for (int k = 0; k < K; ++k) {
        b0[k] = 0.0f;
        ba[k] = 0.4f * rng_uniform(&rng);
        bb[k] = -0.4f * rng_uniform(&rng);
    }
    ore_mine_form * form = make_form_1tap(D, K, ORE_MINE_LAYER_FINAL, K, ORE_MINE_F32, 0.5f, 50, 0, 0.02f, 20.0f, mean,
                                          W0, b0, &rng, 0);
    ore_mine_sums * tr   = ore_mine_sums_new(D, K);
    ore_mine_sums * vl   = ore_mine_sums_new(D, K);
    float           h[N * D], za[N * K], zb[N * K];
    for (int t = 0; t < N; ++t) {
        for (int d = 0; d < D; ++d) h[t * D + d] = mean[d] + rng_gauss(&rng);
        for (int k = 0; k < K; ++k) {
            float sa = ba[k], sb = bb[k];
            for (int d = 0; d < D; ++d) {
                sa += Wa[k * D + d] * h[t * D + d];
                sb += Wb[k * D + d] * h[t * D + d];
            }
            za[t * K + k] = sa;
            zb[t * K + k] = sb;
        }
    }
    // Learn face A
    CHECK(ore_mine_sums_add(tr, mean, h, za, N, NULL, 20447) == ORE_OK, "add face A train");
    CHECK(ore_mine_sums_add(vl, mean, h, za, 40, NULL, 20447) == ORE_OK, "add face A val");
    // Face changes (beard/glasses/lighting): fade over several half-lives while adding face B
    for (int rep = 0; rep < 8; ++rep) {
        CHECK(ore_mine_sums_fade(tr, 20.0, 16.0) == ORE_OK, "fade train");
        CHECK(ore_mine_sums_fade(vl, 20.0, 16.0) == ORE_OK, "fade val");
        CHECK(ore_mine_sums_add(tr, mean, h, zb, N, NULL, 20448 + rep) == ORE_OK, "add face B train");
        CHECK(ore_mine_sums_add(vl, mean, h, zb, 40, NULL, 20448 + rep) == ORE_OK, "add face B val");
    }
    ore_mine_map *        mb = ore_mine_solve(form, tr, NULL);
    ore_mine_judge_result jr;
    CHECK(mb != NULL && ore_mine_judge(form, tr, vl, mb, 20460, &jr) == ORE_OK && jr.use_personal == 1,
          "fading adapts cleanly to changed face (gain=%.4f)", jr.rel_gain);
    ore_mine_map_close(mb);
    ore_mine_sums_free(tr);
    ore_mine_sums_free(vl);
    ore_mine_form_close(form);

    // Mask + merge equivalence + NEON vs generic parity on awkward non-multiples!
    enum { DP = 73, KP = 45, S0 = 67, S1 = 59, NP = 131 };
    float * m_p  = (float *) malloc(DP * sizeof(float));
    float * w0_p = (float *) malloc(KP * DP * sizeof(float));
    float * b0_p = (float *) malloc(KP * sizeof(float));
    float * hp   = (float *) malloc(NP * DP * sizeof(float));
    float * t0p  = (float *) malloc(NP * S0 * sizeof(float));
    float * t1p  = (float *) malloc(NP * S1 * sizeof(float));
    uint8_t mask[NP];
    for (int i = 0; i < DP; ++i) m_p[i] = 0.4f * rng_uniform(&rng);
    for (int i = 0; i < KP * DP; ++i) w0_p[i] = 0.2f * rng_uniform(&rng);
    for (int i = 0; i < KP; ++i) b0_p[i] = 0.1f * rng_uniform(&rng);
    for (int i = 0; i < NP * DP; ++i) hp[i] = rng_gauss(&rng);
    for (int i = 0; i < NP * S0; ++i) t0p[i] = rng_gauss(&rng);
    for (int i = 0; i < NP * S1; ++i) t1p[i] = rng_gauss(&rng);
    for (int t = 0; t < NP; ++t) mask[t] = (t % 3 != 0) ? 1u : 0u;

    ore_mine_form * fp = make_form_2tap(DP, KP, 4, S0, 22, ORE_MINE_LAYER_FINAL, S1, 23, ORE_MINE_F32, 3.0f, 10, 0,
                                        0.01f, 0.0f, m_p, w0_p, b0_p, &rng, NULL, NULL);
    float *         zp_gen  = (float *) malloc(NP * KP * sizeof(float));
    float *         zp_neon = (float *) malloc(NP * KP * sizeof(float));
    const float *   tsrcs[2] = { t0p, t1p };
    const int       tdims[2] = { S0, S1 };

    ore_mine_set_kernel_mode(ORE_MINE_KERNEL_GENERIC);
    CHECK(ore_mine_form_project_taps(fp, tsrcs, tdims, 2, NP, zp_gen) == ORE_OK, "generic 2-tap project");
    ore_mine_sums * sg = ore_mine_sums_new(DP, KP);
    CHECK(ore_mine_sums_add(sg, m_p, hp, zp_gen, NP, mask, 20447) == ORE_OK, "generic sums_add");
    ore_mine_map * mg  = ore_mine_solve(fp, sg, NULL);
    double         eg  = 0.0;
    CHECK(mg && ore_mine_eval_error(sg, ore_mine_map_theta(mg), DP + 1, KP, &eg) == ORE_OK, "generic solve/eval");
    float * pg = (float *) malloc(NP * KP * sizeof(float));
    CHECK(ore_mine_map_predict(mg, hp, NP, DP, pg, KP) == ORE_OK, "generic predict");

    ore_mine_set_kernel_mode(ORE_MINE_KERNEL_NEON);
    CHECK(ore_mine_form_project_taps(fp, tsrcs, tdims, 2, NP, zp_neon) == ORE_OK, "neon 2-tap project");
    // Also test split + merge against single pass!
    ore_mine_sums * sn1 = ore_mine_sums_new(DP, KP);
    ore_mine_sums * sn2 = ore_mine_sums_new(DP, KP);
    CHECK(ore_mine_sums_add(sn1, m_p, hp, zp_neon, 61, mask, 20447) == ORE_OK, "neon sums_add part 1");
    CHECK(ore_mine_sums_add(sn2, m_p, hp + 61 * DP, zp_neon + 61 * KP, NP - 61, mask + 61, 20447) == ORE_OK,
          "neon sums_add part 2");
    CHECK(ore_mine_sums_merge(sn1, sn2) == ORE_OK, "sums merge");
    ore_mine_map * mn = ore_mine_solve(fp, sn1, NULL);
    double         en = 0.0;
    CHECK(mn && ore_mine_eval_error(sn1, ore_mine_map_theta(mn), DP + 1, KP, &en) == ORE_OK, "neon solve/eval");
    float * pn = (float *) malloc(NP * KP * sizeof(float));
    CHECK(ore_mine_map_predict(mn, hp, NP, DP, pn, KP) == ORE_OK, "neon predict");
    ore_mine_set_kernel_mode(ORE_MINE_KERNEL_AUTO);

    float max_proj = 0.0f, max_w = 0.0f, max_pred = 0.0f;
    for (int i = 0; i < NP * KP; ++i) {
        const float d1 = fabsf(zp_gen[i] - zp_neon[i]);
        const float d2 = fabsf(pg[i] - pn[i]);
        if (d1 > max_proj) max_proj = d1;
        if (d2 > max_pred) max_pred = d2;
    }
    for (int i = 0; i < KP * DP; ++i) {
        const float d = fabsf(ore_mine_map_weights_f32(mg)[i] - ore_mine_map_weights_f32(mn)[i]);
        if (d > max_w) max_w = d;
    }
    CHECK(max_proj < 1e-5f, "NEON vs generic 2-tap project <= 1e-5 (got %.2e)", max_proj);
    CHECK(max_w < 1e-5f, "NEON+merge vs generic solve <= 1e-5 (got %.2e)", max_w);
    CHECK(max_pred < 1e-5f, "NEON vs generic predict <= 1e-5 (got %.2e)", max_pred);
    CHECK(fabs(eg - en) < 1e-5 * (1.0 + fabs(eg)), "NEON vs generic eval_error <= 1e-5 (%.6f vs %.6f)", eg, en);

    free(m_p); free(w0_p); free(b0_p); free(hp); free(t0p); free(t1p);
    free(zp_gen); free(zp_neon); free(pg); free(pn);
    ore_mine_map_close(mg); ore_mine_map_close(mn);
    ore_mine_sums_free(sg); ore_mine_sums_free(sn1); ore_mine_sums_free(sn2);
    ore_mine_form_close(fp);
}

// ---- Test 4: S precision experiment (in/FORM.md: double vs float vs Kahan) --

static void test_precision_experiment(const char * tmpdir) {
    // Directly answers in/FORM.md: "S in double or float with a compensated sum: decide by a test."
    // Simulates 15,000 steps across 150 takes (100 steps/take) with realistic conditioning
    // (large DC offset + correlated modes, condition number ~1e4) and save/reload every take.
    uint64_t rng = 0x9988776655443322ULL;
    enum { D = 64, Da = 65, K = 32, TAKES = 150, PER_TAKE = 100 };
    const size_t n_tri = (size_t) Da * (size_t) (Da + 1) / 2u;

    float mean[D], W0[K * D], b0[K], W_true[K * D], b_true[K], scales[D];
    for (int d = 0; d < D; ++d) {
        mean[d]   = 2.0f * rng_uniform(&rng);
        scales[d] = (d < 8) ? 25.0f : ((d < 24) ? 1.0f : 0.05f);  // 500x singular spread -> 2.5e5 Gram spread!
    }
    for (int i = 0; i < K * D; ++i) {
        W0[i]     = 0.1f * rng_uniform(&rng);
        W_true[i] = W0[i] + 0.25f * rng_uniform(&rng);
    }
    for (int k = 0; k < K; ++k) {
        b0[k]     = 0.1f * rng_uniform(&rng);
        b_true[k] = b0[k] + 0.3f * rng_uniform(&rng);
    }

    ore_mine_form * form = make_form_1tap(D, K, ORE_MINE_LAYER_FINAL, K, ORE_MINE_F32, 0.25f, 10, 0, 0.0f, 0.0f, mean,
                                          W0, b0, &rng, 0);

    // Reference: pure double, no disk quantization
    ore_mine_sums * ref_sums   = ore_mine_sums_new(D, K);
    ore_mine_sums * f32t_sums  = ore_mine_sums_new(D, K);  // S=f64, T=f32 on disk
    ore_mine_sums * f64t_sums  = ore_mine_sums_new(D, K);  // S=f64, T=f64 on disk
    float *         S_f32      = (float *) calloc(n_tri, sizeof(float));
    float *         S_kahan    = (float *) calloc(n_tri, sizeof(float));
    float *         C_kahan    = (float *) calloc(n_tri, sizeof(float));

    char path_f32t[512], path_f64t[512];
    snprintf(path_f32t, sizeof(path_f32t), "%s/prec_f32t.ormsum", tmpdir);
    snprintf(path_f64t, sizeof(path_f64t), "%s/prec_f64t.ormsum", tmpdir);

    float * h = (float *) malloc((size_t) PER_TAKE * D * sizeof(float));
    float * z = (float *) malloc((size_t) PER_TAKE * K * sizeof(float));
    float   x[Da];

    for (int tk = 0; tk < TAKES; ++tk) {
        for (int t = 0; t < PER_TAKE; ++t) {
            for (int d = 0; d < D; ++d) h[t * D + d] = mean[d] + scales[d] * rng_gauss(&rng);
            for (int k = 0; k < K; ++k) {
                float acc = b_true[k];
                for (int d = 0; d < D; ++d) acc += W_true[k * D + d] * h[t * D + d];
                z[t * K + k] = acc + 0.02f * rng_gauss(&rng);
            }
            for (int d = 0; d < D; ++d) x[d] = h[t * D + d] - mean[d];
            x[D] = 1.0f;
            size_t idx = 0;
            for (int i = 0; i < Da; ++i) {
                const float xi = x[i];
                for (int j = i; j < Da; ++j, ++idx) {
                    const float prod = xi * x[j];
                    // Naive float32
                    S_f32[idx] += prod;
                    // Kahan compensated float32 (8 bytes/elem, same size as double)
                    const float yk  = prod - C_kahan[idx];
                    const float tkv = S_kahan[idx] + yk;
                    C_kahan[idx]    = (tkv - S_kahan[idx]) - yk;
                    S_kahan[idx]    = tkv;
                }
            }
        }
        CHECK(ore_mine_sums_add(ref_sums, mean, h, z, PER_TAKE, NULL, 20447) == ORE_OK, "prec ref add");
        CHECK(ore_mine_sums_add(f32t_sums, mean, h, z, PER_TAKE, NULL, 20447) == ORE_OK, "prec f32t add");
        CHECK(ore_mine_sums_add(f64t_sums, mean, h, z, PER_TAKE, NULL, 20447) == ORE_OK, "prec f64t add");

        // Reload every take from disk to measure real incremental persistence drift!
        CHECK(ore_mine_store_save_ex(path_f32t, ore_mine_form_crc32(form), 0, 1, (uint64_t) (tk + 1), f32t_sums, NULL) ==
                  ORE_OK,
              "prec save f32t");
        ore_mine_sums_free(f32t_sums);
        f32t_sums = ore_mine_sums_load(path_f32t, ore_mine_form_crc32(form), NULL);
        CHECK(f32t_sums != NULL, "prec reload f32t");

        CHECK(ore_mine_store_save_ex(path_f64t, ore_mine_form_crc32(form), 0, 0, (uint64_t) (tk + 1), f64t_sums, NULL) ==
                  ORE_OK,
              "prec save f64t");
        ore_mine_sums_free(f64t_sums);
        f64t_sums = ore_mine_sums_load(path_f64t, ore_mine_form_crc32(form), NULL);
        CHECK(f64t_sums != NULL, "prec reload f64t");
    }

    // Compare S relative Frobenius error for naive float32 vs Kahan float32 vs double
    // Access reference S by saving/reading ref_sums payload via path_f64t (exact double copy)
    size_t    raw_sz  = 0;
    uint8_t * raw_buf = read_all_bytes(path_f64t, &raw_sz);
    CHECK(raw_buf != NULL && raw_sz >= 64 + 8 + n_tri * sizeof(double), "read exact double S");
    const double * S_ref = (const double *) (raw_buf + 64 + 8);
    double         err_f32 = 0.0, err_kahan = 0.0, norm_s = 0.0;
    for (size_t i = 0; i < n_tri; ++i) {
        const double sr = S_ref[i];
        const double d1 = (double) S_f32[i] - sr;
        const double d2 = (double) S_kahan[i] - sr;
        err_f32 += d1 * d1;
        err_kahan += d2 * d2;
        norm_s += sr * sr;
    }
    const double rel_s_f32   = sqrt(err_f32 / norm_s);
    const double rel_s_kahan = sqrt(err_kahan / norm_s);

    // Compare solved weights across: ref (f64/f64), S=f64+T=f32 (150 reloads), S=f64+T=f64 (150 reloads)
    ore_mine_map * m_ref  = ore_mine_solve(form, ref_sums, NULL);
    ore_mine_map * m_f32t = ore_mine_solve(form, f32t_sums, NULL);
    ore_mine_map * m_f64t = ore_mine_solve(form, f64t_sums, NULL);
    CHECK(m_ref && m_f32t && m_f64t, "precision solves succeed");
    double dw_f32t = 0.0, dw_f64t = 0.0, nw = 0.0;
    for (int i = 0; i < K * D; ++i) {
        const double wr = ore_mine_map_weights_f32(m_ref)[i];
        const double e1 = (double) ore_mine_map_weights_f32(m_f32t)[i] - wr;
        const double e2 = (double) ore_mine_map_weights_f32(m_f64t)[i] - wr;
        dw_f32t += e1 * e1;
        dw_f64t += e2 * e2;
        nw += wr * wr;
    }
    const double rel_w_f32t = sqrt(dw_f32t / nw);
    const double rel_w_f64t = sqrt(dw_f64t / nw);

    printf("PRECISION_TEST (15000 steps, 150 reloads, Gram spread 2.5e5): "
           "S_f32_naive_rel=%.2e (4B/el) S_f32_kahan_rel=%.2e (8B/el) S_f64_rel=0.00e+00 (8B/el) | "
           "W_rel(S_f64+T_f32)=%.2e W_rel(S_f64+T_f64)=%.2e\n",
           rel_s_f32, rel_s_kahan, rel_w_f32t, rel_w_f64t);

    // Prove S in double strictly beats naive float32, equals Kahan's 8 B/elem footprint, and S_f64+T_f32 keeps W error < 1e-4!
    CHECK(rel_s_f32 > rel_s_kahan, "naive float32 S degrades more than compensated sum");
    CHECK(rel_w_f32t < 1e-4, "S=f64 + T=f32 keeps solved W within 1e-4 over 150 reloads (got %.2e)", rel_w_f32t);
    CHECK(rel_w_f64t < 1e-12, "S=f64 + T=f64 is exact to double precision (got %.2e)", rel_w_f64t);

    free(raw_buf); free(h); free(z); free(S_f32); free(S_kahan); free(C_kahan);
    ore_mine_map_close(m_ref); ore_mine_map_close(m_f32t); ore_mine_map_close(m_f64t);
    ore_mine_sums_free(ref_sums); ore_mine_sums_free(f32t_sums); ore_mine_sums_free(f64t_sums);
    ore_mine_form_close(form);
}

// ---- Test 5: NaN / broken files / non-PSD / Byte-level privacy property -----

static void test_errors_and_privacy_property(const char * tmpdir) {
    uint64_t rng = 0xDEADBEEFCAFEBABEULL;
    enum { D = 24, K = 12 };
    float mean[D], W0[K * D], b0[K];
    for (int i = 0; i < D; ++i) mean[i] = 0.0f;
    for (int i = 0; i < K * D; ++i) W0[i] = 0.1f * rng_uniform(&rng);
    for (int k = 0; k < K; ++k) b0[k] = 0.0f;

    ore_mine_form * form = make_form_1tap(D, K, ORE_MINE_LAYER_FINAL, K, ORE_MINE_F32, 2.0f, 5, 0, 0.01f, 0.0f, mean,
                                          W0, b0, &rng, 0);
    ore_mine_sums * tr   = ore_mine_sums_new(D, K);
    ore_mine_sums * vl   = ore_mine_sums_new(D, K);

    float h[10 * D], z[10 * K];
    for (int i = 0; i < 10 * D; ++i) h[i] = rng_gauss(&rng);
    for (int i = 0; i < 10 * K; ++i) z[i] = rng_gauss(&rng);
    CHECK(ore_mine_sums_add(tr, mean, h, z, 5, NULL, 20447) == ORE_OK, "add valid steps");
    CHECK(ore_mine_sums_add(vl, mean, h + 5 * D, z + 5 * K, 5, NULL, 20447) == ORE_OK, "add valid val steps");

    // NaN injection must fail atomically without altering existing step count!
    const uint64_t before = ore_mine_sums_total_steps(tr);
    h[2 * D + 3]          = NAN;
    CHECK(ore_mine_sums_add(tr, mean, h, z, 5, NULL, 20447) == ORE_ERR_INVALID, "NaN in h rejected");
    CHECK(ore_mine_sums_total_steps(tr) == before, "NaN rejection is atomic");
    h[2 * D + 3] = 0.5f;
    z[1 * K + 1] = INFINITY;
    CHECK(ore_mine_sums_add(tr, mean, h, z, 5, NULL, 20447) == ORE_ERR_INVALID, "Inf in z rejected");
    CHECK(ore_mine_sums_total_steps(tr) == before, "Inf rejection is atomic");
    z[1 * K + 1] = 0.5f;

    // Save store and verify byte-level privacy property
    char spath[512];
    snprintf(spath, sizeof(spath), "%s/privacy.ormsum", tmpdir);
    CHECK(ore_mine_store_save(spath, ore_mine_form_crc32(form), 1, 7, tr, vl) == ORE_OK, "save store");

    size_t    fsz  = 0;
    uint8_t * raw  = read_all_bytes(spath, &fsz);
    const int Da   = D + 1;
    const size_t one_bytes = 8u + ((size_t) Da * (size_t) (Da + 1) / 2u) * 8u + (size_t) Da * (size_t) K * 4u;
    const size_t exp_sz    = 64u + one_bytes + 16u + one_bytes;
    CHECK(raw != NULL && fsz == exp_sz, "ORMSUM01 exact byte count (%zu == %zu)", fsz, exp_sz);
    CHECK(memcmp(raw, "ORMSUM01", 8) == 0, "ORMSUM01 magic");
    int32_t stored_day = 0, stored_old = 0;
    memcpy(&stored_day, raw + 24, 4);
    memcpy(&stored_old, raw + 28, 4);
    CHECK(stored_day == 20447 && stored_old == 20447, "only integer UTC calendar day stored (never time of day)");
    // Ensure zero uninitialized padding/sentinel leakage in header reserved bytes [60..63]
    uint32_t res = 1;
    memcpy(&res, raw + 60, 4);
    CHECK(res == 0u, "header reserved zeroed");

    // Round-trip load
    int             is_w = 0;
    uint64_t        tk   = 0;
    ore_mine_sums * ltr = NULL, * lvl = NULL;
    const char *    err = NULL;
    CHECK(ore_mine_store_load(spath, ore_mine_form_crc32(form), &is_w, &tk, &ltr, &lvl, &err) == ORE_OK,
          "reload store");
    CHECK(is_w == 1 && tk == 7 && ore_mine_sums_total_steps(ltr) == 5 && ore_mine_sums_total_steps(lvl) == 5,
          "reloaded metadata exact");
    ore_mine_sums_free(ltr);
    ore_mine_sums_free(lvl);

    // Wrong form CRC -> rejected
    CHECK(ore_mine_store_load(spath, ore_mine_form_crc32(form) ^ 1u, NULL, NULL, &ltr, &lvl, &err) == ORE_ERR_INVALID,
          "mismatched form CRC rejected");

    // Flip 1 byte in payload -> CRC mismatch
    raw[fsz - 3] ^= 0x80;
    CHECK(write_all_bytes(spath, raw, fsz), "write corrupted store");
    CHECK(ore_mine_store_load(spath, ore_mine_form_crc32(form), NULL, NULL, &ltr, &lvl, &err) == ORE_ERR_INVALID,
          "corrupted checksum rejected");

    // Truncated -> rejected
    CHECK(write_all_bytes(spath, raw, fsz - 12), "write truncated store");
    CHECK(ore_mine_store_load(spath, ore_mine_form_crc32(form), NULL, NULL, &ltr, &lvl, &err) == ORE_ERR_INVALID,
          "truncated store rejected");

    // Non-PSD S matrix (crafted negative diagonal inside valid CRC file) -> Cholesky must fail honestly!
    raw[fsz - 3] ^= 0x80;  // restore
    double neg_diag = -1e6;
    memcpy(raw + 64 + 8, &neg_diag, 8);  // S[0][0] = -1e6 -> S + lambda*I not PSD!
    // Recompute payload CRC32 manually using ore_mine_store_save isn't needed; verify via direct load if CRC updated:
    // Actually compute IEEE CRC32 inline to craft a checksum-valid adversarial file!
    uint32_t crc = 0xffffffffu;
    for (size_t i = 64; i < fsz; ++i) {
        crc ^= raw[i];
        for (int b = 0; b < 8; ++b) crc = (crc >> 1) ^ (0xedb88320u & (uint32_t) (-(int32_t) (crc & 1u)));
    }
    crc ^= 0xffffffffu;
    memcpy(raw + 56, &crc, 4);
    CHECK(write_all_bytes(spath, raw, fsz), "write adversarial non-PSD store");
    CHECK(ore_mine_store_load(spath, ore_mine_form_crc32(form), NULL, NULL, &ltr, &lvl, &err) == ORE_OK,
          "adversarial file loads");
    CHECK(ore_mine_solve(form, ltr, &err) == NULL, "Cholesky fails honestly on non-PSD S");
    ore_mine_sums_free(ltr);
    ore_mine_sums_free(lvl);

    free(raw);
    ore_mine_sums_free(tr);
    ore_mine_sums_free(vl);
    ore_mine_form_close(form);
}

// ---- Test 6: End-to-end ore_eyes h capture + personal mouth.eyes copy -------

typedef struct {
    uint8_t * p;
    size_t    len, cap;
} bytebuf;

static void bb_push(bytebuf * b, const void * data, size_t n) {
    if (b->len + n > b->cap) {
        size_t cap = b->cap ? b->cap * 2u : 4096u;
        while (cap < b->len + n) cap *= 2u;
        uint8_t * np = (uint8_t *) realloc(b->p, cap);
        if (!np) abort();
        b->p   = np;
        b->cap = cap;
    }
    if (data) memcpy(b->p + b->len, data, n);
    else memset(b->p + b->len, 0, n);
    b->len += n;
}
static void bb_u8(bytebuf * b, uint8_t v) { bb_push(b, &v, 1); }
static void bb_u32(bytebuf * b, uint32_t v) { bb_push(b, &v, 4); }
static void bb_i32(bytebuf * b, int32_t v) { bb_push(b, &v, 4); }
static void bb_u64(bytebuf * b, uint64_t v) { bb_push(b, &v, 8); }
static void bb_f32(bytebuf * b, float v) { bb_push(b, &v, 4); }
static void bb_str(bytebuf * b, const char * s) {
    const size_t n = strlen(s);
    bb_u64(b, (uint64_t) n);
    bb_push(b, s, n);
}
static void bb_kv_str(bytebuf * b, const char * k, const char * v) { bb_str(b, k); bb_u32(b, 8); bb_str(b, v); }
static void bb_kv_u32(bytebuf * b, const char * k, uint32_t v) { bb_str(b, k); bb_u32(b, 4); bb_u32(b, v); }
static void bb_kv_i32(bytebuf * b, const char * k, int32_t v) { bb_str(b, k); bb_u32(b, 5); bb_i32(b, v); }
static void bb_kv_f32(bytebuf * b, const char * k, float v) { bb_str(b, k); bb_u32(b, 6); bb_f32(b, v); }
static void bb_kv_bool(bytebuf * b, const char * k, int v) { bb_str(b, k); bb_u32(b, 7); bb_u8(b, v ? 1u : 0u); }

static int write_synth_eyes(const char * path, int D_out, uint64_t * rng) {
    const int C[3] = { 16, 16, 32 };
    const int N[3] = { 1, 1, 1 };
    const int K[3] = { 3, 3, 3 };
    const int TB   = 1;

    typedef struct {
        char   name[32];
        int    ndim;
        int    shape[3];
        size_t off;
        size_t numel;
    } et_t;
    et_t   ts[64];
    int    nt      = 0;
    size_t cur_off = 0;

#define ADD_ET(NM, ND, S0, S1, S2)                                                                        \
    do {                                                                                                  \
        et_t * _e = &ts[nt++];                                                                            \
        snprintf(_e->name, sizeof _e->name, "%s", (NM));                                                  \
        _e->ndim     = (ND);                                                                              \
        _e->shape[0] = (S0); _e->shape[1] = (S1); _e->shape[2] = (S2);                                    \
        size_t _n    = (size_t) (S0) * ((ND) >= 2 ? (size_t) (S1) : 1u) * ((ND) >= 3 ? (size_t) (S2) : 1u); \
        _e->off      = cur_off;                                                                           \
        _e->numel    = _n;                                                                                \
        cur_off += (_n * 4u + 63u) & ~(size_t) 63u;                                                       \
    } while (0)

    ADD_ET("stem.w", 2, C[0], 80, 0);
    ADD_ET("stem.b", 1, C[0], 0, 0);
    ADD_ET("down1.w", 2, C[1], 4 * C[0], 0);
    ADD_ET("down1.b", 1, C[1], 0, 0);
    ADD_ET("down2.w", 2, C[2], 9 * C[1], 0);
    ADD_ET("down2.b", 1, C[2], 0, 0);
    for (int g = 0; g < 3; ++g) {
        for (int bi = 0; bi < N[g]; ++bi) {
            char n[32];
            snprintf(n, sizeof n, "s%d.%d.dw.w", g, bi); ADD_ET(n, 3, K[g], K[g], C[g]);
            snprintf(n, sizeof n, "s%d.%d.dw.b", g, bi); ADD_ET(n, 1, C[g], 0, 0);
            snprintf(n, sizeof n, "s%d.%d.up.w", g, bi); ADD_ET(n, 2, 3 * C[g], C[g], 0);
            snprintf(n, sizeof n, "s%d.%d.up.b", g, bi); ADD_ET(n, 1, 3 * C[g], 0, 0);
            snprintf(n, sizeof n, "s%d.%d.dn.w", g, bi); ADD_ET(n, 2, C[g], 3 * C[g], 0);
            snprintf(n, sizeof n, "s%d.%d.dn.b", g, bi); ADD_ET(n, 1, C[g], 0, 0);
        }
    }
    ADD_ET("look.w", 3, 5, 5, C[2]);
    ADD_ET("look.b", 1, C[2], 0, 0);
    ADD_ET("proj.w", 2, D_out, C[2], 0);
    ADD_ET("proj.b", 1, D_out, 0, 0);
    ADD_ET("half.w", 2, D_out, 2 * D_out, 0);
    ADD_ET("half.b", 1, D_out, 0, 0);
    for (int bi = 0; bi < TB; ++bi) {
        char n[32];
        snprintf(n, sizeof n, "t.%d.dw.w", bi); ADD_ET(n, 2, 9, D_out, 0);
        snprintf(n, sizeof n, "t.%d.dw.b", bi); ADD_ET(n, 1, D_out, 0, 0);
        snprintf(n, sizeof n, "t.%d.up.w", bi); ADD_ET(n, 2, 3 * D_out, D_out, 0);
        snprintf(n, sizeof n, "t.%d.up.b", bi); ADD_ET(n, 1, 3 * D_out, 0, 0);
        snprintf(n, sizeof n, "t.%d.dn.w", bi); ADD_ET(n, 2, D_out, 3 * D_out, 0);
        snprintf(n, sizeof n, "t.%d.dn.b", bi); ADD_ET(n, 1, D_out, 0, 0);
    }
#undef ADD_ET

    char   json[8192];
    size_t jpos = (size_t) snprintf(json, sizeof(json),
                                    "{\"C\":[%d,%d,%d],\"N\":[%d,%d,%d],\"K\":[%d,%d,%d],\"D\":%d,\"TB\":%d,\"t\":[",
                                    C[0], C[1], C[2], N[0], N[1], N[2], K[0], K[1], K[2], D_out, TB);
    for (int i = 0; i < nt; ++i) {
        if (i > 0) jpos += (size_t) snprintf(json + jpos, sizeof(json) - jpos, ",");
        if (ts[i].ndim == 1) {
            jpos += (size_t) snprintf(json + jpos, sizeof(json) - jpos, "{\"n\":\"%s\",\"s\":[%d],\"o\":%zu}",
                                      ts[i].name, ts[i].shape[0], ts[i].off);
        } else if (ts[i].ndim == 2) {
            jpos += (size_t) snprintf(json + jpos, sizeof(json) - jpos, "{\"n\":\"%s\",\"s\":[%d,%d],\"o\":%zu}",
                                      ts[i].name, ts[i].shape[0], ts[i].shape[1], ts[i].off);
        } else {
            jpos += (size_t) snprintf(json + jpos, sizeof(json) - jpos, "{\"n\":\"%s\",\"s\":[%d,%d,%d],\"o\":%zu}",
                                      ts[i].name, ts[i].shape[0], ts[i].shape[1], ts[i].shape[2], ts[i].off);
        }
    }
    jpos += (size_t) snprintf(json + jpos, sizeof(json) - jpos, "]}");

    const size_t blob_base = ((12u + jpos + 63u) / 64u) * 64u;
    const size_t total     = blob_base + cur_off;
    uint8_t *    buf       = (uint8_t *) calloc(1, total);
    memcpy(buf, "EYES0001", 8);
    const uint32_t jlen32 = (uint32_t) jpos;
    memcpy(buf + 8, &jlen32, 4);
    memcpy(buf + 12, json, jpos);

    for (int i = 0; i < nt; ++i) {
        float * dst = (float *) (buf + blob_base + ts[i].off);
        for (size_t k = 0; k < ts[i].numel; ++k) dst[k] = 0.08f * rng_uniform(rng);
    }
    const int ok = write_all_bytes(path, buf, total);
    free(buf);
    return ok;
}

static void test_eyes_half_in_and_personal_copy(const char * tmpdir) {
    uint64_t rng = 0xCAFEBABE13579BDFULL;
    enum { D_OUT = 32, D_IN = 64, FRAMES = 24, STEPS = 12 };

    char shipped_path[512], personal_path[512], personal_e1[512];
    snprintf(shipped_path, sizeof(shipped_path), "%s/shipped_mouth.eyes", tmpdir);
    snprintf(personal_path, sizeof(personal_path), "%s/personal_mouth.eyes", tmpdir);
    snprintf(personal_e1, sizeof(personal_e1), "%s/personal_mouth.eyes.e1", tmpdir);
    CHECK(write_synth_eyes(shipped_path, D_OUT, &rng), "write synthetic shipped mouth.eyes");

    size_t    shipped_sz_before = 0;
    uint8_t * shipped_before    = read_all_bytes(shipped_path, &shipped_sz_before);
    CHECK(shipped_before != NULL && shipped_sz_before > 0, "read shipped snapshot");

    // Generate 24 synthetic 88x88 mouth frames (2 unseen in the middle -> 1 unseen step)
    uint8_t * px   = (uint8_t *) malloc((size_t) FRAMES * 88u * 88u);
    uint8_t   seen[FRAMES];
    for (int f = 0; f < FRAMES; ++f) {
        seen[f] = (f == 10 || f == 11) ? 0u : 1u;  // step 5 unseen
        for (int p = 0; p < 88 * 88; ++p) px[(size_t) f * 88u * 88u + (size_t) p] = (uint8_t) ((f * 13 + p * 7) & 255);
    }

    // 1. Default (capture_half_in == 0): zero capture, half_in returns 0
    char   err[128] = { 0 };
    void * eh       = ore_eyes_open_opts(shipped_path, "generic", 0, 0, err, sizeof(err));
    CHECK(eh != NULL, "open shipped eyes (generic raw)");
    CHECK(ore_eyes_dim(eh) == D_OUT && ore_eyes_half_in_dim(eh) == D_IN, "eyes dims (D_out=%d D_in=%d)",
          ore_eyes_dim(eh), ore_eyes_half_in_dim(eh));
    float out_base[STEPS * D_OUT];
    float h_cap[STEPS * D_IN];
    CHECK(ore_eyes_begin(eh) == 0 && ore_eyes_feed(eh, px, seen, FRAMES) == 0, "feed shipped eyes");
    CHECK(ore_eyes_finish(eh, out_base, STEPS) == STEPS, "finish shipped eyes");
    CHECK(ore_eyes_half_in(eh, h_cap, STEPS) == 0, "half_in off returns 0");

    // 2. Enable capture_half_in: outputs match baseline bit-for-bit, h matches half.w*h+half.b!
    ore_eyes_set_capture_half_in(eh, 1);
    float out_with_tap[STEPS * D_OUT];
    CHECK(ore_eyes_begin(eh) == 0 && ore_eyes_feed(eh, px, seen, FRAMES) == 0, "feed with capture_half_in");
    CHECK(ore_eyes_finish(eh, out_with_tap, STEPS) == STEPS, "finish with capture_half_in");
    CHECK(ore_eyes_half_in(eh, h_cap, STEPS - 1) == -1, "small buffer fails honestly without loss");
    CHECK(ore_eyes_half_in(eh, h_cap, STEPS) == STEPS, "read captured h (%d steps)", STEPS);
    CHECK(memcmp(out_base, out_with_tap, sizeof(out_base)) == 0, "capture_half_in does not alter outputs");

    // Step 5 (unseen) must be all zeros in h_cap
    float unseen_max = 0.0f;
    for (int d = 0; d < D_IN; ++d) {
        if (fabsf(h_cap[5 * D_IN + d]) > unseen_max) unseen_max = fabsf(h_cap[5 * D_IN + d]);
    }
    CHECK(unseen_max == 0.0f, "unseen step zeroed in captured h");

    // Read shipped half.w / half.b directly via ore_mine_eyes_read_half and verify exact match!
    float        W_ship[D_OUT * D_IN], b_ship[D_OUT];
    const char * merr = NULL;
    CHECK(ore_mine_eyes_read_half(shipped_path, D_IN, D_OUT, W_ship, b_ship, &merr) == ORE_OK, "read shipped half");
    float max_half_err = 0.0f;
    for (int s = 0; s < STEPS; ++s) {
        if (s == 5) continue;
        for (int k = 0; k < D_OUT; ++k) {
            float acc = b_ship[k];
            for (int d = 0; d < D_IN; ++d) acc += W_ship[k * D_IN + d] * h_cap[s * D_IN + d];
            const float diff = fabsf(acc - out_with_tap[s * D_OUT + k]);
            if (diff > max_half_err) max_half_err = diff;
        }
    }
    CHECK(max_half_err < 1e-5f, "W_ship * h + b_ship == ore_eyes_finish (max_err=%.2e)", max_half_err);
    ore_eyes_close(eh);

    // 3. Train a personal half layer targeting synthetic teacher z = W_target * h + b_target
    float mean[D_IN], W_targ[D_OUT * D_IN], b_targ[D_OUT];
    for (int d = 0; d < D_IN; ++d) mean[d] = 0.2f * rng_uniform(&rng);
    for (int i = 0; i < D_OUT * D_IN; ++i) W_targ[i] = W_ship[i] + 0.35f * rng_uniform(&rng);
    for (int k = 0; k < D_OUT; ++k) b_targ[k] = b_ship[k] + 0.4f * rng_uniform(&rng);

    ore_mine_form * form = make_form_1tap(D_IN, D_OUT, ORE_MINE_LAYER_FINAL, D_OUT, ORE_MINE_F32, 0.2f, 8, 0, 0.05f,
                                          0.0f, mean, NULL, NULL, &rng, 0);
    ore_mine_sums * tr   = ore_mine_sums_new(D_IN, D_OUT);
    ore_mine_sums * vl   = ore_mine_sums_new(D_IN, D_OUT);

    // Build synthetic training & val steps (using real captured h + extra variations)
    enum { EXTRA = 200 };
    float * h_syn = (float *) malloc((size_t) EXTRA * D_IN * sizeof(float));
    float * z_syn = (float *) malloc((size_t) EXTRA * D_OUT * sizeof(float));
    for (int t = 0; t < EXTRA; ++t) {
        for (int d = 0; d < D_IN; ++d) h_syn[t * D_IN + d] = h_cap[(t % STEPS) * D_IN + d] + 0.5f * rng_gauss(&rng);
        for (int k = 0; k < D_OUT; ++k) {
            float acc = b_targ[k];
            for (int d = 0; d < D_IN; ++d) acc += W_targ[k * D_IN + d] * h_syn[t * D_IN + d];
            z_syn[t * D_OUT + k] = acc;
        }
    }
    CHECK(ore_mine_sums_add(tr, mean, h_syn, z_syn, 160, NULL, 20447) == ORE_OK, "add eyes train sums");
    CHECK(ore_mine_sums_add(vl, mean, h_syn + 160 * D_IN, z_syn + 160 * D_OUT, 40, NULL, 20447) == ORE_OK,
          "add eyes val sums");

    ore_mine_map *        pmap = ore_mine_solve_for_eyes(form, tr, shipped_path, &merr);
    ore_mine_judge_result jr;
    CHECK(pmap != NULL && ore_mine_judge(form, tr, vl, pmap, 20447, &jr) == ORE_OK && jr.use_personal == 1,
          "personal half layer beats shipped half (rel_gain=%.4f)", jr.rel_gain);

    // Refusing to overwrite shipped mouth.eyes directly!
    CHECK(ore_mine_eyes_write_personal(shipped_path, shipped_path, pmap, &merr) == ORE_ERR_INVALID,
          "refuses to overwrite shipped mouth.eyes");

    // Write personal copy atomically!
    CHECK(ore_mine_eyes_write_personal(shipped_path, personal_path, pmap, &merr) == ORE_OK,
          "write personal mouth.eyes copy");
    CHECK(file_size_bytes(personal_path) == shipped_sz_before,
          "personal copy has IDENTICAL byte size (%zu == %zu)", file_size_bytes(personal_path), shipped_sz_before);

    // Verify shipped mouth.eyes is BYTE-FOR-BYTE UNTOUCHED!
    size_t    shipped_sz_after = 0;
    uint8_t * shipped_after    = read_all_bytes(shipped_path, &shipped_sz_after);
    CHECK(shipped_after && shipped_sz_after == shipped_sz_before &&
              memcmp(shipped_before, shipped_after, shipped_sz_before) == 0,
          "shipped mouth.eyes is byte-for-byte untouched");
    free(shipped_after);
    free(shipped_before);

    // Open personal mouth.eyes with BOTH raw generic AND default compact (.e1) backend!
    void * peh_raw = ore_eyes_open_opts(personal_path, "generic", 0, 0, err, sizeof(err));
    CHECK(peh_raw != NULL, "open personal eyes (raw generic)");
    ore_eyes_set_capture_half_in(peh_raw, 1);
    float out_pers_raw[STEPS * D_OUT], h_pers[STEPS * D_IN], pred_ref[STEPS * D_OUT];
    CHECK(ore_eyes_begin(peh_raw) == 0 && ore_eyes_feed(peh_raw, px, seen, FRAMES) == 0 &&
              ore_eyes_finish(peh_raw, out_pers_raw, STEPS) == STEPS &&
              ore_eyes_half_in(peh_raw, h_pers, STEPS) == STEPS,
          "run personal eyes (raw generic)");
    ore_eyes_close(peh_raw);

    // h from personal mouth.eyes MUST be IDENTICAL to h from shipped mouth.eyes!
    CHECK(memcmp(h_cap, h_pers, sizeof(h_cap)) == 0, "h is bit-for-bit invariant between shipped and personal eyes");

    // Outputs of personal mouth.eyes MUST match ore_mine_map_predict(pmap, h_cap)!
    CHECK(ore_mine_map_predict(pmap, h_cap, STEPS, D_IN, pred_ref, D_OUT) == ORE_OK, "predict reference");
    float max_raw_err = 0.0f, diff_from_shipped = 0.0f;
    for (int s = 0; s < STEPS; ++s) {
        if (s == 5) continue;
        for (int k = 0; k < D_OUT; ++k) {
            const float e = fabsf(out_pers_raw[s * D_OUT + k] - pred_ref[s * D_OUT + k]);
            const float d = fabsf(out_pers_raw[s * D_OUT + k] - out_base[s * D_OUT + k]);
            if (e > max_raw_err) max_raw_err = e;
            if (d > diff_from_shipped) diff_from_shipped = d;
        }
    }
    CHECK(max_raw_err < 1e-5f, "personal eyes output == W_new*h + b_new (max_err=%.2e)", max_raw_err);
    CHECK(diff_from_shipped > 0.05f, "personal eyes output actually changed (max_delta=%.4f)", diff_from_shipped);

    // Also test default production open (auto backend + compact .e1 cache)!
    void * peh_fast = ore_eyes_open(personal_path, err, sizeof(err));
    CHECK(peh_fast != NULL, "open personal eyes via default production ore_eyes_open");
#if !defined(_WIN32)
    {
        struct stat pst, est;
        CHECK(stat(personal_path, &pst) == 0 && (pst.st_mode & 0777) == 0600,
              "personal eyes must be mode 0600 (got %04o)", (unsigned) (pst.st_mode & 0777));
        CHECK(stat(personal_e1, &est) == 0 && (est.st_mode & 0777) == 0600,
              "personal .e1 cache must be mode 0600 (got %04o)", (unsigned) (est.st_mode & 0777));
    }
#endif
    float out_pers_fast[STEPS * D_OUT];
    CHECK(ore_eyes_begin(peh_fast) == 0 && ore_eyes_feed(peh_fast, px, seen, FRAMES) == 0 &&
              ore_eyes_finish(peh_fast, out_pers_fast, STEPS) == STEPS,
          "run personal eyes via production backend");
    ore_eyes_close(peh_fast);

    // Verify fast compact output tracks personal raw output closely (s10/FP16 quantization tolerance)
    float max_fast_err = 0.0f;
    for (int s = 0; s < STEPS; ++s) {
        if (s == 5) continue;
        for (int k = 0; k < D_OUT; ++k) {
            const float e = fabsf(out_pers_fast[s * D_OUT + k] - out_pers_raw[s * D_OUT + k]);
            if (e > max_fast_err) max_fast_err = e;
        }
    }
    CHECK(max_fast_err < 0.05f, "production compact personal eyes matches raw personal eyes (max_err=%.4f)",
          max_fast_err);

    // Verify deleting personal eyes + .e1 cleanly restores shipped file!
#if !defined(_WIN32)
    unlink(personal_path);
    unlink(personal_e1);
#endif
    CHECK(file_size_bytes(personal_path) == 0 && file_size_bytes(shipped_path) > 0,
          "deleting personal copy leaves shipped file intact");

    free(px); free(h_syn); free(z_syn);
    ore_mine_map_close(pmap);
    ore_mine_sums_free(tr); ore_mine_sums_free(vl);
    ore_mine_form_close(form);
}

// ---- Test 7: 1-tap & 2-tap zero-cost encoder taps (CPU + Metal) -------------

typedef struct {
    char      name[96];
    uint32_t  type;
    uint32_t  n_dims;
    uint64_t  dims[4];
    uint8_t * data;
    size_t    bytes;
} gg_tensor;

static void gg_add_f32(gg_tensor * arr, int * nt, const char * name, uint32_t nd, uint64_t d0, uint64_t d1,
                       uint64_t d2, uint64_t d3, const float * vals) {
    gg_tensor * t = &arr[(*nt)++];
    memset(t, 0, sizeof(*t));
    snprintf(t->name, sizeof t->name, "%s", name);
    t->type    = ORE_T_F32;
    t->n_dims  = nd;
    t->dims[0] = d0; t->dims[1] = d1; t->dims[2] = d2; t->dims[3] = d3;
    uint64_t n = 1;
    for (uint32_t i = 0; i < nd; ++i) n *= t->dims[i];
    t->bytes = (size_t) n * sizeof(float);
    t->data  = (uint8_t *) calloc(1, t->bytes);
    if (vals) memcpy(t->data, vals, t->bytes);
}

static int write_synth_gguf(const char * path) {
    enum { NL = 4, D = 64, NH = 2, DFF = 128, KK = 3, NMEL = 16, SC = 32, PH = 16, JH = 16, PV = 4, ND = 2 };
    gg_tensor * ts = (gg_tensor *) calloc(256, sizeof(gg_tensor));
    int         nt = 0;

    float ones_d[D], ones_sc[SC];
    for (int i = 0; i < D; ++i) ones_d[i] = 1.0f;
    for (int i = 0; i < SC; ++i) ones_sc[i] = 1.0f;

    float c0w[9 * SC], c3w[SC * SC], pre_w[(SC * (NMEL / 8)) * D], pre_b[D];
    for (int i = 0; i < 9 * SC; ++i) c0w[i] = 0.04f * sinf((float) (i + 1) * 0.31f);
    for (int i = 0; i < SC * SC; ++i) c3w[i] = (i % (SC + 1) == 0) ? 0.35f : 0.015f * cosf((float) (i + 1) * 0.17f);
    for (int i = 0; i < SC * (NMEL / 8) * D; ++i) pre_w[i] = 0.08f * sinf((float) (i + 1) * 0.13f);
    for (int i = 0; i < D; ++i) pre_b[i] = 0.03f * (float) ((i % 7) - 3);

    gg_add_f32(ts, &nt, "enc.pre_encode.conv.0.weight", 4, 3, 3, 1, SC, c0w);
    gg_add_f32(ts, &nt, "enc.pre_encode.conv.0.bias", 1, SC, 0, 0, 0, ones_sc);
    gg_add_f32(ts, &nt, "enc.pre_encode.conv.2.weight", 4, 3, 3, 1, SC, c0w);
    gg_add_f32(ts, &nt, "enc.pre_encode.conv.2.bias", 1, SC, 0, 0, 0, ones_sc);
    gg_add_f32(ts, &nt, "enc.pre_encode.conv.3.weight", 4, 1, 1, SC, SC, c3w);
    gg_add_f32(ts, &nt, "enc.pre_encode.conv.3.bias", 1, SC, 0, 0, 0, NULL);
    gg_add_f32(ts, &nt, "enc.pre_encode.conv.5.weight", 4, 3, 3, 1, SC, c0w);
    gg_add_f32(ts, &nt, "enc.pre_encode.conv.5.bias", 1, SC, 0, 0, 0, ones_sc);
    gg_add_f32(ts, &nt, "enc.pre_encode.conv.6.weight", 4, 1, 1, SC, SC, c3w);
    gg_add_f32(ts, &nt, "enc.pre_encode.conv.6.bias", 1, SC, 0, 0, 0, NULL);
    gg_add_f32(ts, &nt, "enc.pre_encode.out.weight", 2, SC * (NMEL / 8), D, 0, 0, pre_w);
    gg_add_f32(ts, &nt, "enc.pre_encode.out.bias", 1, D, 0, 0, 0, pre_b);

    float w_dff[D * DFF], w_d[D * D], w_2d[D * 2 * D], dw[KK * D];
    for (int i = 0; i < D * DFF; ++i) w_dff[i] = 0.03f * sinf((float) (i + 1) * 0.19f);
    for (int i = 0; i < D * D; ++i) w_d[i] = 0.04f * cosf((float) (i + 1) * 0.23f);
    for (int i = 0; i < D * 2 * D; ++i) w_2d[i] = 0.025f * sinf((float) (i + 1) * 0.29f);
    for (int i = 0; i < KK * D; ++i) dw[i] = 0.15f * cosf((float) (i + 1) * 0.41f);

    for (int l = 0; l < NL; ++l) {
        char n[96];
#define BN(s) (snprintf(n, sizeof n, "enc.blocks.%d." s, l), n)
        gg_add_f32(ts, &nt, BN("norm_ff1.weight"), 1, D, 0, 0, 0, ones_d);
        gg_add_f32(ts, &nt, BN("norm_ff1.bias"), 1, D, 0, 0, 0, NULL);
        gg_add_f32(ts, &nt, BN("ff1.linear1.weight"), 2, D, DFF, 0, 0, w_dff);
        gg_add_f32(ts, &nt, BN("ff1.linear2.weight"), 2, DFF, D, 0, 0, w_dff);
        gg_add_f32(ts, &nt, BN("norm_attn.weight"), 1, D, 0, 0, 0, ones_d);
        gg_add_f32(ts, &nt, BN("norm_attn.bias"), 1, D, 0, 0, 0, NULL);
        gg_add_f32(ts, &nt, BN("attn.linear_q.weight"), 2, D, D, 0, 0, w_d);
        gg_add_f32(ts, &nt, BN("attn.linear_k.weight"), 2, D, D, 0, 0, w_d);
        gg_add_f32(ts, &nt, BN("attn.linear_v.weight"), 2, D, D, 0, 0, w_d);
        gg_add_f32(ts, &nt, BN("attn.linear_out.weight"), 2, D, D, 0, 0, w_d);
        gg_add_f32(ts, &nt, BN("attn.linear_pos.weight"), 2, D, D, 0, 0, w_d);
        gg_add_f32(ts, &nt, BN("attn.pos_bias_u"), 2, D / NH, NH, 0, 0, NULL);
        gg_add_f32(ts, &nt, BN("attn.pos_bias_v"), 2, D / NH, NH, 0, 0, NULL);
        gg_add_f32(ts, &nt, BN("norm_conv.weight"), 1, D, 0, 0, 0, ones_d);
        gg_add_f32(ts, &nt, BN("norm_conv.bias"), 1, D, 0, 0, 0, NULL);
        gg_add_f32(ts, &nt, BN("conv.pointwise1.weight"), 3, 1, D, 2 * D, 0, w_2d);
        gg_add_f32(ts, &nt, BN("conv.pointwise2.weight"), 3, 1, D, D, 0, w_d);
        gg_add_f32(ts, &nt, BN("conv.depthwise.weight"), 3, KK, 1, D, 0, dw);
        gg_add_f32(ts, &nt, BN("conv.bn.weight"), 1, D, 0, 0, 0, ones_d);
        gg_add_f32(ts, &nt, BN("conv.bn.bias"), 1, D, 0, 0, 0, NULL);
        gg_add_f32(ts, &nt, BN("conv.bn.running_mean"), 1, D, 0, 0, 0, NULL);
        gg_add_f32(ts, &nt, BN("conv.bn.running_var"), 1, D, 0, 0, 0, ones_d);
        gg_add_f32(ts, &nt, BN("norm_ff2.weight"), 1, D, 0, 0, 0, ones_d);
        gg_add_f32(ts, &nt, BN("norm_ff2.bias"), 1, D, 0, 0, 0, NULL);
        gg_add_f32(ts, &nt, BN("ff2.linear1.weight"), 2, D, DFF, 0, 0, w_dff);
        gg_add_f32(ts, &nt, BN("ff2.linear2.weight"), 2, DFF, D, 0, 0, w_dff);
        gg_add_f32(ts, &nt, BN("norm_out.weight"), 1, D, 0, 0, 0, ones_d);
        gg_add_f32(ts, &nt, BN("norm_out.bias"), 1, D, 0, 0, 0, NULL);
#undef BN
    }

    float enc_w[D * JH], out_w[JH * (PV + ND)], out_b[PV + ND];
    for (int i = 0; i < D * JH; ++i) enc_w[i] = 0.25f * sinf((float) (i + 1) * 0.27f);
    for (int i = 0; i < JH * (PV + ND); ++i) out_w[i] = 0.30f * cosf((float) (i + 1) * 0.19f);
    out_b[0] = 0.4f; out_b[1] = 0.35f; out_b[2] = 0.3f; out_b[3] = 0.2f; out_b[4] = 0.0f; out_b[5] = 2.0f;

    gg_add_f32(ts, &nt, "pred.embed.weight", 2, PH, PV, 0, 0, NULL);
    gg_add_f32(ts, &nt, "pred.lstm.0.Wx", 2, PH, 4 * PH, 0, 0, NULL);
    gg_add_f32(ts, &nt, "pred.lstm.0.Wh", 2, PH, 4 * PH, 0, 0, NULL);
    gg_add_f32(ts, &nt, "pred.lstm.0.bias", 1, 4 * PH, 0, 0, 0, NULL);
    gg_add_f32(ts, &nt, "joint.enc.weight", 2, D, JH, 0, 0, enc_w);
    gg_add_f32(ts, &nt, "joint.enc.bias", 1, JH, 0, 0, 0, NULL);
    gg_add_f32(ts, &nt, "joint.pred.weight", 2, PH, JH, 0, 0, NULL);
    gg_add_f32(ts, &nt, "joint.pred.bias", 1, JH, 0, 0, 0, NULL);
    gg_add_f32(ts, &nt, "joint.out.weight", 2, JH, PV + ND, 0, 0, out_w);
    gg_add_f32(ts, &nt, "joint.out.bias", 1, PV + ND, 0, 0, 0, out_b);

    bytebuf  kv   = { 0 };
    uint64_t n_kv = 0;
    bb_kv_str(&kv, "general.architecture", "parakeet"); ++n_kv;
    bb_kv_str(&kv, "stt.parakeet.head_kind", "tdt"); ++n_kv;
    bb_kv_str(&kv, "stt.parakeet.encoder.att_context_style", "regular"); ++n_kv;
    bb_kv_str(&kv, "stt.parakeet.encoder.conv_norm_type", "batch_norm"); ++n_kv;
    bb_kv_str(&kv, "stt.parakeet.joint.activation", "relu"); ++n_kv;
    bb_kv_str(&kv, "stt.frontend.type", "mel"); ++n_kv;
    bb_kv_str(&kv, "stt.frontend.window", "hann"); ++n_kv;
    bb_kv_str(&kv, "stt.frontend.normalize", "per_feature"); ++n_kv;
    bb_kv_u32(&kv, "stt.parakeet.encoder.n_layers", NL); ++n_kv;
    bb_kv_u32(&kv, "stt.parakeet.encoder.d_model", D); ++n_kv;
    bb_kv_u32(&kv, "stt.parakeet.encoder.n_heads", NH); ++n_kv;
    bb_kv_u32(&kv, "stt.parakeet.encoder.d_ff", DFF); ++n_kv;
    bb_kv_u32(&kv, "stt.parakeet.encoder.conv_kernel", KK); ++n_kv;
    bb_kv_u32(&kv, "stt.parakeet.encoder.subsampling_factor", 8); ++n_kv;
    bb_kv_u32(&kv, "stt.parakeet.encoder.subsampling_channels", SC); ++n_kv;
    bb_kv_bool(&kv, "stt.parakeet.encoder.use_bias", 0); ++n_kv;
    bb_kv_bool(&kv, "stt.parakeet.encoder.xscaling", 0); ++n_kv;
    bb_kv_i32(&kv, "stt.parakeet.encoder.att_context_left", -1); ++n_kv;
    bb_kv_i32(&kv, "stt.parakeet.encoder.att_context_right", -1); ++n_kv;
    bb_kv_u32(&kv, "stt.parakeet.predictor.hidden", PH); ++n_kv;
    bb_kv_u32(&kv, "stt.parakeet.predictor.n_layers", 1); ++n_kv;
    bb_kv_u32(&kv, "stt.parakeet.predictor.vocab", PV); ++n_kv;
    bb_kv_u32(&kv, "stt.parakeet.joint.hidden", JH); ++n_kv;
    bb_kv_u32(&kv, "stt.parakeet.joint.num_extra_outputs", ND); ++n_kv;
    bb_kv_u32(&kv, "tokenizer.ggml.blank_token_id", PV - 1); ++n_kv;
    bb_kv_u32(&kv, "stt.frontend.num_mels", NMEL); ++n_kv;
    bb_kv_u32(&kv, "stt.frontend.sample_rate", 16000); ++n_kv;
    bb_kv_u32(&kv, "stt.frontend.n_fft", 512); ++n_kv;
    bb_kv_u32(&kv, "stt.frontend.win_length", 400); ++n_kv;
    bb_kv_u32(&kv, "stt.frontend.hop_length", 160); ++n_kv;
    bb_kv_f32(&kv, "stt.frontend.f_min", 0.0f); ++n_kv;
    bb_kv_f32(&kv, "stt.frontend.f_max", 8000.0f); ++n_kv;
    bb_kv_f32(&kv, "stt.frontend.pre_emphasis", 0.97f); ++n_kv;
    bb_kv_f32(&kv, "stt.frontend.dither", 0.0f); ++n_kv;
    bb_str(&kv, "stt.parakeet.tdt.durations");
    bb_u32(&kv, 9); bb_u32(&kv, 4); bb_u64(&kv, ND); bb_u32(&kv, 0); bb_u32(&kv, 1); ++n_kv;
    bb_str(&kv, "tokenizer.ggml.tokens");
    bb_u32(&kv, 9); bb_u32(&kv, 8); bb_u64(&kv, PV);
    bb_str(&kv, "\xe2\x96\x81hello");
    bb_str(&kv, "\xe2\x96\x81world");
    bb_str(&kv, "\xe2\x96\x81yes");
    bb_str(&kv, "<blk>");
    ++n_kv;

    bytebuf b = { 0 };
    bb_push(&b, "GGUF", 4);
    bb_u32(&b, 3);
    bb_u64(&b, (uint64_t) nt);
    bb_u64(&b, n_kv);
    bb_push(&b, kv.p, kv.len);
    free(kv.p);

    uint64_t off = 0;
    for (int i = 0; i < nt; ++i) {
        bb_str(&b, ts[i].name);
        bb_u32(&b, ts[i].n_dims);
        for (uint32_t d = 0; d < ts[i].n_dims; ++d) bb_u64(&b, ts[i].dims[d]);
        bb_u32(&b, ts[i].type);
        bb_u64(&b, off);
        off += (ts[i].bytes + 31u) & ~(size_t) 31u;
    }
    while (b.len & 31u) bb_u8(&b, 0);
    for (int i = 0; i < nt; ++i) {
        bb_push(&b, ts[i].data, ts[i].bytes);
        while (b.len & 31u) bb_u8(&b, 0);
        free(ts[i].data);
    }
    free(ts);
    const int ok = write_all_bytes(path, b.p, b.len);
    free(b.p);
    return ok;
}

static void test_encoder_two_taps_cpu_and_metal(const char * tmpdir) {
    char mpath[512];
    snprintf(mpath, sizeof(mpath), "%s/synth_taps.gguf", tmpdir);
    CHECK(write_synth_gguf(mpath), "write synth GGUF for 2-tap test");

    const char * err = NULL;
    ore_model *  m   = ore_model_open(mpath, &err);
    CHECK(m != NULL, "open synth GGUF (%s)", err ? err : "ok");
    if (!m) return;

    enum { NSAMP = 16000 };
    float * audio = (float *) malloc(NSAMP * sizeof(float));
    for (int i = 0; i < NSAMP; ++i) audio[i] = 0.25f * sinf((float) i * 0.09f) + 0.12f * cosf((float) i * 0.21f);

    ore_session * scpu = ore_session_open_kernels(m, 1, "generic");
    CHECK(scpu != NULL, "open CPU session");
    CHECK(ore_session_enc_tap_count(scpu) == 0, "taps off by default");
    CHECK(ore_run(scpu, audio, NSAMP) == ORE_OK, "CPU baseline run");
    int tf = 0, td = 0;
    CHECK(ore_session_enc_tap_at(scpu, 0, &tf, &td) == NULL, "tap NULL when off");

    // Enable 2 taps: layer 1 AND FINAL (layer 3)
    const int layers2[2] = { 1, ORE_ENC_TAP_FINAL };
    CHECK(ore_session_set_enc_taps(scpu, layers2, 2) == ORE_OK, "set 2 taps on CPU");
    CHECK(ore_session_enc_tap_count(scpu) == 2, "tap count == 2");
    CHECK(ore_run(scpu, audio, NSAMP) == ORE_OK, "CPU 2-tap run");

    int           f0 = 0, d0 = 0, f1 = 0, d1 = 0;
    const float * c0 = ore_session_enc_tap_at(scpu, 0, &f0, &d0);
    const float * c1 = ore_session_enc_tap_at(scpu, 1, &f1, &d1);
    CHECK(c0 != NULL && c1 != NULL && f0 > 0 && f0 == f1 && d0 == 64 && d1 == 64,
          "CPU 2 taps populated (T=%d d0=%d d1=%d)", f0, d0, d1);

    // Layer 1 and layer 3 outputs must differ!
    float layer_diff = 0.0f;
    for (int i = 0; i < f0 * d0; ++i) {
        const float df = fabsf(c0[i] - c1[i]);
        if (df > layer_diff) layer_diff = df;
    }
    CHECK(layer_diff > 1e-4f, "tap 0 (layer 1) and tap 1 (final) are distinct (diff=%.4f)", layer_diff);

    // Feed both taps into ore_mine_form_project_taps (2-tap form)!
    uint64_t        rng   = 0x4242424242424242ULL;
    ore_mine_form * f2    = make_form_2tap(32, 32, 1, 64, 16, ORE_MINE_LAYER_FINAL, 64, 16, ORE_MINE_F32, 1.0f, 5, 0,
                                           0.0f, 0.0f, NULL, NULL, NULL, &rng, NULL, NULL);
    float *         out_z = (float *) malloc((size_t) f0 * 32u * sizeof(float));
    const float *   tptrs[2] = { c0, c1 };
    const int       tdims[2] = { d0, d1 };
    CHECK(ore_mine_form_project_taps(f2, tptrs, tdims, 2, f0, out_z) == ORE_OK, "2-tap CPU -> project_taps OK");
    free(out_z);
    ore_mine_form_close(f2);

    // Also test Metal 2-tap parity when available
#if defined(__APPLE__)
    ore_session * smtl = ore_session_open_kernels(m, 1, "metal");
    if (smtl) {
        CHECK(ore_session_set_enc_taps(smtl, layers2, 2) == ORE_OK, "set 2 taps on Metal");
        CHECK(ore_run(smtl, audio, NSAMP) == ORE_OK, "Metal 2-tap run");
        int           mf0 = 0, md0 = 0, mf1 = 0, md1 = 0;
        const float * m0 = ore_session_enc_tap_at(smtl, 0, &mf0, &md0);
        const float * m1 = ore_session_enc_tap_at(smtl, 1, &mf1, &md1);
        CHECK(m0 != NULL && m1 != NULL && mf0 == f0 && md0 == d0 && mf1 == f1 && md1 == d1,
              "Metal 2 taps populated (T=%d d=%d)", mf0, md0);
        if (m0 && m1) {
            float max0 = 0.0f, max1 = 0.0f;
            for (int i = 0; i < f0 * d0; ++i) {
                const float e0 = fabsf(m0[i] - c0[i]);
                const float e1 = fabsf(m1[i] - c1[i]);
                if (e0 > max0) max0 = e0;
                if (e1 > max1) max1 = e1;
            }
            CHECK(max0 < 0.05f && max1 < 0.05f, "Metal vs CPU 2-tap parity (max0=%.4f max1=%.4f)", max0, max1);
        }
        // Turn taps off -> returns NULL
        CHECK(ore_session_set_enc_taps(smtl, NULL, 0) == ORE_OK && ore_session_enc_tap_count(smtl) == 0,
              "disable taps on Metal");
        ore_session_close(smtl);
    }
#endif

    // Reject out-of-range layer index or > 2 taps
    const int bad_layers[3] = { 0, 1, 2 };
    CHECK(ore_session_set_enc_taps(scpu, bad_layers, 3) == ORE_ERR_INVALID, "3 taps rejected");
    const int oob_layer = 99;
    CHECK(ore_session_set_enc_taps(scpu, &oob_layer, 1) == ORE_ERR_INVALID, "OOB layer rejected");

    ore_session_close(scpu);
    ore_model_close(m);
    free(audio);
}

// ---- Test 8: Performance & Memory Benchmarks (D=512+1, K=256, 1 & 2 taps) ---

static void bench_one(const char * tmpdir, int D, int K, int n_taps, int src_dim) {
    uint64_t rng = 0x1020304050607080ULL ^ (uint64_t) (D * 131 + K * 17 + n_taps);
    float *  mean = (float *) malloc((size_t) D * sizeof(float));
    float *  W0   = (float *) malloc((size_t) K * (size_t) D * sizeof(float));
    float *  b0   = (float *) malloc((size_t) K * sizeof(float));
    for (int i = 0; i < D; ++i) mean[i] = 0.25f * rng_uniform(&rng);
    for (int i = 0; i < K * D; ++i) W0[i] = 0.05f * rng_uniform(&rng);
    for (int k = 0; k < K; ++k) b0[k] = 0.0f;

    ore_mine_form * form = (n_taps == 2)
                               ? make_form_2tap(D, K, 16, src_dim, K / 2, ORE_MINE_LAYER_FINAL, src_dim, K - K / 2,
                                                ORE_MINE_F32, 5.0f, 100, 90, 0.01f, 3600.0f, mean, W0, b0, &rng, NULL,
                                                NULL)
                               : make_form_1tap(D, K, ORE_MINE_LAYER_FINAL, src_dim, ORE_MINE_F32, 5.0f, 100, 90, 0.01f,
                                                3600.0f, mean, W0, b0, &rng, 1);

    enum { N_STEPS = 125 };  // 10.0 seconds of speech at 80 ms/step
    float * h   = (float *) malloc((size_t) N_STEPS * (size_t) D * sizeof(float));
    float * t0  = (float *) malloc((size_t) N_STEPS * (size_t) src_dim * sizeof(float));
    float * t1  = (n_taps == 2) ? (float *) malloc((size_t) N_STEPS * (size_t) src_dim * sizeof(float)) : NULL;
    float * z   = (float *) malloc((size_t) N_STEPS * (size_t) K * sizeof(float));
    float * prd = (float *) malloc((size_t) N_STEPS * (size_t) K * sizeof(float));
    for (size_t i = 0; i < (size_t) N_STEPS * (size_t) D; ++i) h[i] = rng_gauss(&rng);
    for (size_t i = 0; i < (size_t) N_STEPS * (size_t) src_dim; ++i) t0[i] = rng_gauss(&rng);
    if (t1) {
        for (size_t i = 0; i < (size_t) N_STEPS * (size_t) src_dim; ++i) t1[i] = rng_gauss(&rng);
    }

    ore_mine_sums * tr = ore_mine_sums_new(D, K);
    ore_mine_sums * vl = ore_mine_sums_new(D, K);

    const float * tptrs[2] = { t0, t1 };
    const int     tdims[2] = { src_dim, src_dim };

    // Warmup
    ore_mine_form_project_taps(form, tptrs, tdims, n_taps, N_STEPS, z);
    ore_mine_sums_add(vl, mean, h, z, N_STEPS, NULL, 20447);

    // Measure 10 s lesson step (project + sums_add)
    const double c0 = now_cpu_ms();
    const double w0 = now_wall_ms();
    ore_mine_form_project_taps(form, tptrs, tdims, n_taps, N_STEPS, z);
    ore_mine_sums_add(tr, mean, h, z, N_STEPS, NULL, 20447);
    const double lesson_cpu_ms_per_s  = (now_cpu_ms() - c0) / 10.0;
    const double lesson_wall_ms_per_s = (now_wall_ms() - w0) / 10.0;

    // Measure Cholesky solve
    const double   sc0 = now_wall_ms();
    ore_mine_map * map = ore_mine_solve(form, tr, NULL);
    const double   solve_ms = now_wall_ms() - sc0;

    // Measure judge
    ore_mine_judge_result jr;
    const double          jc0 = now_wall_ms();
    ore_mine_judge(form, tr, vl, map, 20447, &jr);
    const double judge_ms = now_wall_ms() - jc0;

    // Measure predict (10 s batch)
    const double pc0 = now_wall_ms();
    ore_mine_map_predict(map, h, N_STEPS, D, prd, K);
    const double pred_ms = now_wall_ms() - pc0;

    // Measure single-bucket & dual-bucket ORMSUM01 disk sizes
    char p_one[512], p_both[512];
    snprintf(p_one, sizeof(p_one), "%s/bench_one_%d_%d_%d.ormsum", tmpdir, D, K, n_taps);
    snprintf(p_both, sizeof(p_both), "%s/bench_both_%d_%d_%d.ormsum", tmpdir, D, K, n_taps);
    ore_mine_store_save(p_one, ore_mine_form_crc32(form), 0, 1, tr, NULL);
    ore_mine_store_save(p_both, ore_mine_form_crc32(form), 0, 1, tr, vl);
    const double one_kb  = (double) file_size_bytes(p_one) / 1024.0;
    const double both_kb = (double) file_size_bytes(p_both) / 1024.0;

    printf("BENCH [%s] D=%d(+1) K=%d taps=%d src=%d: lesson=%.3f ms/s cpu (%.3f wall) | "
           "solve=%.2f ms | judge=%.2f ms | pred(10s)=%.3f ms | one_bucket=%.1f KB (train+val=%.1f KB)\n",
           ore_mine_kernel_name(), D, K, n_taps, src_dim, lesson_cpu_ms_per_s, lesson_wall_ms_per_s, solve_ms,
           judge_ms, pred_ms, one_kb, both_kb);

    CHECK(lesson_cpu_ms_per_s < 5.0, "lesson < 5 ms/s cpu (got %.3f ms/s)", lesson_cpu_ms_per_s);
    if (D <= 256) {
        CHECK(solve_ms < 50.0, "solve(D=%d) < 50 ms (got %.2f ms)", D, solve_ms);
    } else {
        CHECK(solve_ms < 1000.0, "solve(D=%d) < 1000 ms (got %.2f ms)", D, solve_ms);
    }

    ore_mine_map_close(map);
    ore_mine_sums_free(tr); ore_mine_sums_free(vl);
    ore_mine_form_close(form);
    free(mean); free(W0); free(b0); free(h); free(t0); free(t1); free(z); free(prd);
}

int main(int argc, char ** argv) {
    int          bench_only = 0;
    const char * tmpdir     = "/tmp/ore_mine_test";
    for (int i = 1; i < argc; ++i) {
        if (strcmp(argv[i], "--bench") == 0) bench_only = 1;
        else tmpdir = argv[i];
    }
    make_dir_p(tmpdir);

    if (!bench_only) {
        test_form_format_and_taps(tmpdir);
        test_made_up_persons_and_judge();
        test_fade_merge_and_neon_parity();
        test_precision_experiment(tmpdir);
        test_errors_and_privacy_property(tmpdir);
        test_eyes_half_in_and_personal_copy(tmpdir);
        test_encoder_two_taps_cpu_and_metal(tmpdir);
    }

    // Benchmark exact in/FORM.md configurations + D=256 baseline!
    bench_one(tmpdir, 512, 256, 2, 1024);
    bench_one(tmpdir, 512, 256, 1, 1024);
    bench_one(tmpdir, 256, 256, 1, 1024);

    const uint64_t fp = current_phys_footprint_bytes();
    if (fp > 0) printf("MEM phys_footprint=%.2f MB\n", (double) fp / (1024.0 * 1024.0));

    printf("test_mine: %d checks, %d failed\n", g_checks, g_fails);
    return g_fails == 0 ? 0 : 1;
}
